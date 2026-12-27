import Foundation
import ZIPFoundation

/// 压缩/解压引擎。
/// - 压缩：使用自研流式 `ZipWriter`。默认写标准 ZIP（Deflate + UTF-8 文件名，非 ASCII 名置 UTF-8 标志位），
///   各系统解压均不乱码；也可手动选 GBK，兼容旧版中文 Windows。
/// - 解压/检测：使用 ZIPFoundation 的读取能力，按指定编码正确解码文件名，修复乱码，并做 Zip Slip 安全校验。
final class ZipEngine {
    static let shared = ZipEngine()
    private init() {}

    enum EngineError: LocalizedError {
        case cancelled
        case unreadable
        case empty
        case pathTraversal(String)
        case diskFull
        case zipBomb(String)
        case encryptedArchive
        case unsupportedFeature(String)
        case permissionDenied(String)

        var errorDescription: String? {
            switch self {
            case .cancelled:
                return "已取消操作，临时文件已清理，目标目录无残留"
            case .unreadable:
                return "无法读取该压缩包（可能已损坏、带密码加密或格式不支持）"
            case .empty:
                return "没有可处理的内容"
            case .pathTraversal(let p):
                return "检测到不安全的路径穿越条目，已中止解压：\(p)"
            case .diskFull:
                return "目标磁盘空间不足，已自动清理临时文件"
            case .zipBomb(let detail):
                return "检测到异常膨胀的压缩包，已中止解压：\(detail)"
            case .encryptedArchive:
                return "该压缩包已设置密码加密，暂不支持解压加密压缩包"
            case .unsupportedFeature(let detail):
                return "该压缩包包含暂不支持的压缩特性：\(detail)"
            case .permissionDenied(let path):
                return "没有权限访问「\(path)」，请在「系统设置 → 隐私与安全性 → 文件与文件夹」中允许「轻压」访问对应目录后重试。"
            }
        }
    }

    /// 识别文件系统读/写权限拒绝错误（含 TCC 拦截、POSIX EACCES/EPERM 与 Cocoa 权限错误）。
    static func isPermissionError(_ error: Error) -> Bool {
        if case EngineError.permissionDenied = error {
            return true
        }
        if case AtomicStagingSession.StagingError.destinationNotWritable = error {
            return true
        }
        let nsErr = error as NSError
        if nsErr.domain == NSCocoaErrorDomain &&
            (nsErr.code == NSFileReadNoPermissionError || nsErr.code == NSFileWriteNoPermissionError) {
            return true
        }
        if nsErr.domain == NSPOSIXErrorDomain &&
            (nsErr.code == Int(EACCES) || nsErr.code == Int(EPERM)) {
            return true
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }

    struct CompressResult {
        let outputURL: URL
        let desiredFileName: String
        let renamedDueToConflict: Bool
    }

    // MARK: - 垃圾文件判定

    static let junkNames: Set<String> = [".DS_Store", "Thumbs.db", ".AppleDouble", ".Spotlight-V100", ".Trashes", ".fseventsd"]
    static func isJunkName(_ name: String) -> Bool {
        name == "__MACOSX" || name.hasPrefix("._") || junkNames.contains(name)
    }
    /// 路径中任一组成部分是垃圾文件即视为垃圾
    static func isJunkPath(_ path: String) -> Bool {
        path.split(separator: "/").contains { isJunkName(String($0)) }
    }

    // MARK: - 压缩

    private struct Pending {
        let archivePath: String
        let fileURL: URL?
        let isDirectory: Bool
    }

    /// 依据所选条目推断默认压缩包名
    func defaultArchiveName(for items: [CompressItem]) -> String {
        let real = items.filter { !$0.isJunk }
        if real.count == 1 {
            let item = real[0]
            if item.isDirectory { return item.name }
            let stem = item.url.deletingPathExtension().lastPathComponent
            return stem.isEmpty ? item.name : stem
        }
        let folders = Set(real.map { $0.url.deletingLastPathComponent().lastPathComponent })
        if folders.count == 1, let f = folders.first, !f.isEmpty { return f }
        let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd HH.mm"
        return "归档 \(df.string(from: Date()))"
    }

    func compress(items: [CompressItem],
                  to destDir: URL,
                  archiveName: String,
                  encodingOption: EncodingOption,
                  excludeJunk: Bool,
                  level: CompressionLevel = .standard,
                  progress: @escaping (Double, String) -> Void,
                  isCancelled: @escaping () -> Bool) throws -> URL {
        try compressDetailed(
            items: items,
            to: destDir,
            archiveName: archiveName,
            encodingOption: encodingOption,
            excludeJunk: excludeJunk,
            level: level,
            progress: progress,
            isCancelled: isCancelled
        ).outputURL
    }

    func compressDetailed(items: [CompressItem],
                          to destDir: URL,
                          archiveName: String,
                          encodingOption: EncodingOption,
                          excludeJunk: Bool,
                          level: CompressionLevel = .standard,
                          progress: @escaping (Double, String) -> Void,
                          isCancelled: @escaping () -> Bool) throws -> CompressResult {
        guard !items.isEmpty else { throw EngineError.empty }
        if isCancelled() { throw EngineError.cancelled }

        // 0) 前置写权限校验 & 同目录隐藏暂存目录创建（只读目录在扫描大文件前立即失败）
        let session = try AtomicStagingSession(destinationDirectory: destDir)
        let stagingDirCanonicalPath = session.stagingDirURL.resolvingSymlinksInPath().standardizedFileURL.path
        var writer: ZipWriter?

        do {
            // 1) 收集待写入条目（无条件跳过任意 .wmzip-tmp-* 暂存目录，彻底杜绝自包含）
            var pending: [Pending] = []
            let fm = FileManager.default
            for item in items {
                if isCancelled() { throw EngineError.cancelled }
                if AtomicStagingSession.isStagingDirectoryName(item.name) { continue }
                if excludeJunk && (item.isJunk || Self.isJunkName(item.name)) { continue }
                if item.isDirectory {
                    // 统一解析符号链接（/tmp -> /private/tmp），避免前缀匹配失败导致结构被压平
                    let base = item.url.resolvingSymlinksInPath().standardizedFileURL
                    let basePath = base.path
                    if basePath == stagingDirCanonicalPath { continue }
                    let rootName = item.url.lastPathComponent
                    progress(0.0, "正在扫描：\(rootName)…")
                    // 先校验根目录本身可读，防止根目录无权限时 enumerator 直接返回空序列导致静默漏文件
                    do {
                        _ = try fm.contentsOfDirectory(atPath: basePath)
                    } catch {
                        if Self.isPermissionError(error) {
                            throw EngineError.permissionDenied(item.url.displayPath)
                        }
                        throw error
                    }
                    pending.append(Pending(archivePath: rootName + "/", fileURL: item.url, isDirectory: true))
                    var enumerationError: Error?
                    guard let en = fm.enumerator(at: base,
                                                 includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                                 options: [],
                                                 errorHandler: { failedURL, err in
                                                     let failedName = failedURL.lastPathComponent
                                                     if AtomicStagingSession.isStagingDirectoryName(failedName) {
                                                         return true
                                                     }
                                                     if excludeJunk && Self.isJunkName(failedName) {
                                                         return true
                                                     }
                                                     if Self.isPermissionError(err) {
                                                         enumerationError = EngineError.permissionDenied(failedURL.displayPath)
                                                     } else {
                                                         enumerationError = err
                                                     }
                                                     return false
                                                 }) else {
                        throw EngineError.permissionDenied(item.url.displayPath)
                    }
                    for case let u as URL in en {
                        if isCancelled() { throw EngineError.cancelled }
                        if let enumErr = enumerationError { throw enumErr }
                        let lastComp = u.lastPathComponent
                        let uCanonical = u.resolvingSymlinksInPath().standardizedFileURL
                        let uPath = uCanonical.path
                        if AtomicStagingSession.isStagingDirectoryName(lastComp) || uPath == stagingDirCanonicalPath {
                            en.skipDescendants()
                            continue
                        }
                        guard uPath.hasPrefix(basePath) else { continue }
                        var rel = String(uPath.dropFirst(basePath.count))
                        while rel.hasPrefix("/") { rel.removeFirst() }
                        if rel.isEmpty { continue }
                        let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                        let ap = rootName + "/" + rel + (isDir ? "/" : "")
                        if excludeJunk && Self.isJunkPath(ap) {
                            if isDir { en.skipDescendants() }
                            continue
                        }
                        if isDir {
                            progress(0.0, "正在扫描：\(ap)")
                        }
                        pending.append(Pending(archivePath: ap, fileURL: u, isDirectory: isDir))
                    }
                    if let enumErr = enumerationError {
                        throw enumErr
                    }
                } else {
                    progress(0.0, "正在扫描：\(item.name)…")
                    pending.append(Pending(archivePath: item.name, fileURL: item.url, isDirectory: false))
                }
            }
            let fileEntries = pending.filter { !$0.isDirectory }
            guard !pending.isEmpty else { throw EngineError.empty }

            // 2) 决定编码：auto → UTF-8（非 ASCII 名置 UTF-8 标志位，纯 ASCII 名与标准 ZIP 一致不置位）。
            let resolved = encodingOption.writeEncoding

            // 3) 计算总字节数用于进度
            var totalBytes: Int64 = 0
            var sizes: [String: Int64] = [:]
            for e in fileEntries {
                guard let u = e.fileURL else { continue }
                let s = (try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize.map { Int64($0) } ?? 0
                sizes[e.archivePath] = s
                totalBytes += s
            }

            // 4) 流式写入隐藏临时目录内的非 .zip 暂存文件（payload.part）
            let stagedPayloadURL = session.stagedFileURL(name: "payload.part")
            let zipWriter = try ZipWriter(url: stagedPayloadURL, encoding: resolved, level: level)
            writer = zipWriter

            var done: Int64 = 0
            for e in pending {
                if isCancelled() { throw EngineError.cancelled }
                var attrs: [FileAttributeKey: Any] = [:]
                if let u = e.fileURL { attrs = (try? fm.attributesOfItem(atPath: u.path)) ?? [:] }
                let mod = (attrs[.modificationDate] as? Date) ?? Date()
                let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value ?? (e.isDirectory ? 0o755 : 0o644)
                if e.isDirectory {
                    progress(totalBytes > 0 ? min(0.99, Double(done) / Double(totalBytes)) : 0.0, e.archivePath)
                    try zipWriter.addDirectory(path: e.archivePath, modDate: mod, permissions: perms)
                } else if let u = e.fileURL {
                    let expected = sizes[e.archivePath] ?? 0
                    var reportedForFile: Int64 = 0
                    progress(totalBytes > 0 ? min(0.99, Double(done) / Double(totalBytes)) : 0.0, e.archivePath)
                    try zipWriter.addFile(path: e.archivePath, fileURL: u, modDate: mod, permissions: perms,
                                          onReadBytes: { delta in
                                              if delta > 0 {
                                                  reportedForFile += delta
                                                  let current = min(done + reportedForFile, done + expected)
                                                  let p = totalBytes > 0 ? min(0.99, Double(current) / Double(totalBytes)) : 0.99
                                                  progress(p, e.archivePath)
                                              }
                                          },
                                          isCancelled: isCancelled)
                    done += expected
                    progress(totalBytes > 0 ? min(0.99, Double(done) / Double(totalBytes)) : 0.99, e.archivePath)
                }
            }

            // 5) 写入 Central Directory + EOCD、刷盘关闭并校验完整性
            progress(0.99, "正在写入归档索引并安全落盘…")
            let summary = try zipWriter.finish()
            try AtomicStagingSession.verifyZipPayload(at: stagedPayloadURL, expectedByteSize: summary.bytesWritten)

            // 6) 同卷原子排他移出（目标重名自动顺延，绝不覆盖已有文件）
            let commit = try session.commitSingle(stagedFileURL: stagedPayloadURL, desiredStem: archiveName, fileExtension: "zip")
            progress(1.0, commit.finalURL.lastPathComponent)
            return CompressResult(
                outputURL: commit.finalURL,
                desiredFileName: commit.desiredFileName,
                renamedDueToConflict: commit.renamedDueToConflict
            )
        } catch {
            writer?.abortAndClose()
            session.abort()
            if case ZipWriter.ZipError.cancelled = error {
                throw EngineError.cancelled
            }
            if Self.isDiskFullError(error) {
                throw EngineError.diskFull
            }
            throw error
        }
    }

    private static func isDiskFullError(_ error: Error) -> Bool {
        let nsErr = error as NSError
        if nsErr.domain == NSCocoaErrorDomain && nsErr.code == NSFileWriteOutOfSpaceError {
            return true
        }
        if nsErr.domain == NSPOSIXErrorDomain && nsErr.code == Int(ENOSPC) {
            return true
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isDiskFullError(underlying)
        }
        return false
    }

    // MARK: - 编码自动检测（兼容 ZIP 与 libarchive 多格式归档）

    func detectEncoding(_ url: URL) -> DetectionResult {
        guard let reader = try? ArchiveReaderFactory.makeReader(for: url),
              let entries = try? reader.listEntries(limits: .default) else {
            return DetectionResult(option: .utf8, label: "UTF-8", confidence: "无法识别")
        }
        return detectEncoding(for: entries)
    }

    func detectEncoding(for entries: [RawArchiveEntry]) -> DetectionResult {
        guard !entries.isEmpty else { return DetectionResult(option: .utf8, label: "UTF-8", confidence: "空包") }

        var utf8OK = true
        var hasNonASCII = false
        for e in entries {
            if e.isUTF8Native, let u = e.utf8Path {
                if u.unicodeScalars.contains(where: { $0.value > 0x7F }) { hasNonASCII = true }
                continue
            }
            if !e.rawPathBytes.isEmpty {
                if let u = String(data: e.rawPathBytes, encoding: .utf8) {
                    if u.unicodeScalars.contains(where: { $0.value > 0x7F }) { hasNonASCII = true }
                } else {
                    utf8OK = false
                    hasNonASCII = true
                }
            }
        }
        if !hasNonASCII { return DetectionResult(option: .utf8, label: "ASCII / UTF-8", confidence: "自动识别") }
        if utf8OK { return DetectionResult(option: .utf8, label: "UTF-8", confidence: "自动识别") }

        let candidates: [(String.Encoding, EncodingOption, String)] = [
            (.liteZipGB18030, .windows, "GBK（简体中文）"),
            (.liteZipBig5, .big5, "Big5（繁体中文）"),
            (.liteZipShiftJIS, .shiftJIS, "Shift-JIS（日文）"),
            (.liteZipEUCKR, .eucKR, "EUC-KR（韩文）")
        ]
        var best = candidates[0]
        var bestScore = Int.min
        for c in candidates {
            let s = scoreRaw(entries, encoding: c.0)
            if s > bestScore { bestScore = s; best = c }
        }
        return DetectionResult(option: best.1, label: best.2, confidence: "自动识别")
    }

    private func scoreRaw(_ entries: [RawArchiveEntry], encoding: String.Encoding) -> Int {
        var s = 0
        for e in entries {
            if e.isUTF8Native { continue }
            guard let p = String(data: e.rawPathBytes, encoding: encoding), !p.isEmpty else {
                s -= 1000
                continue
            }
            for sc in p.unicodeScalars {
                if UnicodeProbe.isCJK(sc) { s += 4 }
                else if UnicodeProbe.isMojibake(sc) { s -= 6 }
                else if UnicodeProbe.isControl(sc) { s -= 6 }
                else { s += 1 }
            }
        }
        return s
    }

    /// 把编码选项解析为实际使用的 String.Encoding（auto 会触发检测）
    func resolveEncoding(_ url: URL, option: EncodingOption) -> (String.Encoding, DetectionResult) {
        if option != .auto {
            let det = DetectionResult(option: option, label: option.displayName, confidence: "手动指定")
            return (option.stringEncoding ?? .utf8, det)
        }
        let det = detectEncoding(url)
        return (det.option.stringEncoding ?? .utf8, det)
    }

    private func resolveEncoding(for entries: [RawArchiveEntry], option: EncodingOption) -> (String.Encoding, DetectionResult) {
        if option != .auto {
            let det = DetectionResult(option: option, label: option.displayName, confidence: "手动指定")
            return (option.stringEncoding ?? .utf8, det)
        }
        let det = detectEncoding(for: entries)
        return (det.option.stringEncoding ?? .utf8, det)
    }

    // MARK: - 解压预览与智能防套娃规划

    func preview(_ url: URL, encodingOption: EncodingOption) throws -> (entries: [ExtractEntry], detection: DetectionResult) {
        let reader = try ArchiveReaderFactory.makeReader(for: url)
        let rawEntries = try reader.listEntries(limits: .default)
        let (enc, det) = resolveEncoding(for: rawEntries, option: encodingOption)
        var list: [ExtractEntry] = []
        for e in rawEntries {
            let fixed = e.decodedPath(using: enc)
            if fixed.isEmpty { continue }
            let garbled = e.garbledDisplayPath
            let isDir = e.kind == .directory
            list.append(ExtractEntry(garbledPath: garbled,
                                     fixedPath: fixed,
                                     isDirectory: isDir,
                                     byteSize: e.uncompressedSize,
                                     isJunk: Self.isJunkPath(fixed)))
        }
        return (list, det)
    }

    /// 精确统计解压包内的文件数、文件夹数、跳过的垃圾数和有效字节数
    static func stats(for entries: [ExtractEntry], ignoreJunk: Bool) -> ExtractStats {
        var files = 0
        var dirs = 0
        var skipped = 0
        var bytes: UInt64 = 0
        for e in entries {
            if ignoreJunk && e.isJunk {
                skipped += 1
                continue
            }
            if e.isDirectory {
                dirs += 1
            } else {
                files += 1
                bytes += e.byteSize
            }
        }
        return ExtractStats(fileCount: files, directoryCount: dirs, skippedJunkCount: skipped, totalBytes: bytes)
    }

    /// 计算智能防套娃解压方案：
    /// - 若开启 `smartNoNesting`，且所有有效条目均归属于同一个顶层文件夹（例如 `华东客户交付/...`），
    ///   则直接解压到 `baseDir`（避免套娃成 `华东客户交付/华东客户交付/`），完成后打开 `baseDir/华东客户交付/`；
    /// - 否则自动在 `baseDir` 下新建 `<压缩包名>/` 目录承载散文件。
    static func planExtractDestination(archiveURL: URL,
                                       entries: [ExtractEntry],
                                       ignoreJunk: Bool,
                                       smartNoNesting: Bool,
                                       customBaseDir: URL?) -> ExtractPlan {
        let baseDir = customBaseDir ?? archiveURL.deletingLastPathComponent()
        let isCustom = (customBaseDir != nil)
        let stem = ArchiveFormatSupport.archiveStem(for: archiveURL)
        let subfolder = baseDir.appendingPathComponent(stem.isEmpty ? "解压输出" : stem, isDirectory: true)

        if smartNoNesting {
            let active = entries.filter { !(ignoreJunk && $0.isJunk) }
            if !active.isEmpty {
                var topComponents: Set<String> = []
                var hasSubPathOrDir = false
                var hasUnsafeRoot = false
                for e in active {
                    let trimmed = e.fixedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    let parts = trimmed.split(separator: "/").map(String.init)
                    guard let first = parts.first, !first.isEmpty else { continue }
                    if first == "." || first == ".." {
                        hasUnsafeRoot = true
                        break
                    }
                    topComponents.insert(first)
                    if e.isDirectory || parts.count > 1 {
                        hasSubPathOrDir = true
                    }
                }
                if !hasUnsafeRoot && topComponents.count == 1 && hasSubPathOrDir, let rootName = topComponents.first {
                    let reveal = baseDir.appendingPathComponent(rootName, isDirectory: true)
                    return ExtractPlan(extractRoot: baseDir,
                                       revealURL: reveal,
                                       willCreateSubfolder: false,
                                       singleRootName: rootName,
                                       isCustomOverride: isCustom)
                }
            }
        }

        return ExtractPlan(extractRoot: subfolder,
                           revealURL: subfolder,
                           willCreateSubfolder: true,
                           singleRootName: nil,
                           isCustomOverride: isCustom)
    }

    // MARK: - Zip Slip 路径穿越校验

    /// 验证相对路径解析后仍严格位于 `rootDir` 内，拦截 `/etc/...` 或 `../../...` 恶意路径。
    static func validatedDestination(for relativePath: String, under rootDir: URL) throws -> URL {
        if relativePath.hasPrefix("/") || relativePath.hasPrefix("\\") {
            throw EngineError.pathTraversal(relativePath)
        }
        let normalizedRel = relativePath.replacingOccurrences(of: "\\", with: "/")
        let components = normalizedRel.split(separator: "/", omittingEmptySubsequences: false)
        if components.contains("..") {
            throw EngineError.pathTraversal(relativePath)
        }

        let canonicalRoot = rootDir.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let candidate = canonicalRoot.appendingPathComponent(normalizedRel).standardizedFileURL
        guard candidate.path == canonicalRoot.path || candidate.path.hasPrefix(rootPrefix) else {
            throw EngineError.pathTraversal(relativePath)
        }
        return candidate
    }

    // MARK: - 解压（多格式、原子暂存、目录级顺延、安全防护与批量调度）

    func extract(_ url: URL,
                 to destDir: URL,
                 encodingOption: EncodingOption,
                 excludeJunk: Bool,
                 conflict: ConflictPolicy,
                 progress: @escaping (Double, String) -> Void,
                 isCancelled: @escaping () -> Bool) throws -> URL {
        let reader = try ArchiveReaderFactory.makeReader(for: url)
        let rawEntries = try reader.listEntries(limits: .default)
        try ArchiveSecurityGuard.preflightCheck(entries: rawEntries, archiveURL: url, destinationDir: destDir, limits: .default)
        let (enc, _) = resolveEncoding(for: rawEntries, option: encodingOption)
        _ = try reader.extractEntries(
            into: destDir,
            encoding: enc,
            excludeJunk: excludeJunk,
            conflict: conflict,
            limits: .default,
            progress: progress,
            isCancelled: isCancelled
        )
        progress(1.0, url.lastPathComponent)
        return destDir
    }

    /// 原子解压单个归档（支持 zip / rar / 7z / tar.* / gz / bz2 / xz）：
    /// 1. 在目标目录同层级 `.wmzip-tmp-<UUID>/content/` 内完成流式解压与安全校验；
    /// 2. 遵循智能防套娃规则（单顶层目录直出，散文件按归档基名建目录）；
    /// 3. 目录级重名自动顺延（如 `合同` → `合同 2`），防止 `合同.zip` 与 `合同.rar` 混写；
    /// 4. 任何取消或失败即时清理 `.wmzip-tmp-*`，目标目录零残留。
    func extractAtomic(_ url: URL,
                       customBaseDir: URL? = nil,
                       encodingOption: EncodingOption,
                       excludeJunk: Bool,
                       smartNoNesting: Bool,
                       conflict: ConflictPolicy,
                       limits: ExtractSecurityLimits = .default,
                       progress: @escaping (Double, String) -> Void,
                       isCancelled: @escaping () -> Bool) throws -> ExtractResult {
        if isCancelled() { throw EngineError.cancelled }

        let reader = try ArchiveReaderFactory.makeReader(for: url)
        let rawEntries = try reader.listEntries(limits: limits)
        let baseDir = customBaseDir ?? url.deletingLastPathComponent()
        try ArchiveSecurityGuard.preflightCheck(entries: rawEntries, archiveURL: url, destinationDir: baseDir, limits: limits)

        let (enc, _) = resolveEncoding(for: rawEntries, option: encodingOption)
        var previewEntries: [ExtractEntry] = []
        var fixedGarbledCount = 0
        for e in rawEntries {
            let fixed = e.decodedPath(using: enc)
            if fixed.isEmpty { continue }
            let garbled = e.garbledDisplayPath
            let isJunk = Self.isJunkPath(fixed)
            if !isJunk || !excludeJunk {
                if garbled != fixed { fixedGarbledCount += 1 }
            }
            previewEntries.append(ExtractEntry(
                garbledPath: garbled,
                fixedPath: fixed,
                isDirectory: e.kind == .directory,
                byteSize: e.uncompressedSize,
                isJunk: isJunk
            ))
        }

        let plan = Self.planExtractDestination(
            archiveURL: url,
            entries: previewEntries,
            ignoreJunk: excludeJunk,
            smartNoNesting: smartNoNesting,
            customBaseDir: customBaseDir
        )

        let session = try AtomicStagingSession(destinationDirectory: baseDir)
        let stagingContentRoot = session.stagingDirURL.appendingPathComponent("content", isDirectory: true)

        do {
            try FileManager.default.createDirectory(at: stagingContentRoot, withIntermediateDirectories: true)
            let extractedCount = try reader.extractEntries(
                into: stagingContentRoot,
                encoding: enc,
                excludeJunk: excludeJunk,
                conflict: conflict,
                limits: limits,
                progress: progress,
                isCancelled: isCancelled
            )

            if isCancelled() { throw EngineError.cancelled }

            // 若为单文件压缩流（如 foo.txt.gz 解出单个 foo.txt）且启用了 smartNoNesting，检查暂存目录内实际内容
            let fm = FileManager.default
            let stagedTopItems = (try? fm.contentsOfDirectory(at: stagingContentRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [])) ?? []
            guard !stagedTopItems.isEmpty else {
                throw EngineError.empty
            }

            let commitSource: URL
            let desiredName: String

            if !plan.willCreateSubfolder,
               let singleRoot = plan.singleRootName,
               fm.fileExists(atPath: stagingContentRoot.appendingPathComponent(singleRoot).path) {
                commitSource = stagingContentRoot.appendingPathComponent(singleRoot)
                desiredName = singleRoot
            } else if ArchiveFormatSupport.isSingleCompressedStreamURL(url),
                      stagedTopItems.count == 1 {
                commitSource = stagedTopItems[0]
                desiredName = stagedTopItems[0].lastPathComponent
            } else {
                commitSource = stagingContentRoot
                let stem = ArchiveFormatSupport.archiveStem(for: url)
                desiredName = stem.isEmpty ? "解压输出" : stem
            }

            // 当用户显式选择覆盖/跳过且目标目录已存在时，按文件级合并；默认 .rename 走目录级原子顺延绝不混写
            let desiredTargetURL = session.canonicalDestDir.appendingPathComponent(AtomicStagingSession.sanitizeOutputName(desiredName))
            if conflict != .rename, fm.fileExists(atPath: desiredTargetURL.path) {
                try Self.mergeStagedOutput(from: commitSource, to: desiredTargetURL, conflict: conflict)
                session.abort()
                progress(1.0, desiredTargetURL.lastPathComponent)
                return ExtractResult(
                    archiveURL: url,
                    outputURL: desiredTargetURL,
                    desiredName: desiredName,
                    renamedDueToConflict: false,
                    fixedGarbledCount: fixedGarbledCount,
                    extractedFileCount: extractedCount
                )
            }

            let commit = try session.commitDirectory(stagedItemURL: commitSource, desiredName: desiredName)
            progress(1.0, commit.finalURL.lastPathComponent)
            return ExtractResult(
                archiveURL: url,
                outputURL: commit.finalURL,
                desiredName: commit.desiredFileName,
                renamedDueToConflict: commit.renamedDueToConflict,
                fixedGarbledCount: fixedGarbledCount,
                extractedFileCount: extractedCount
            )
        } catch {
            session.abort()
            if Self.isDiskFullError(error) {
                throw EngineError.diskFull
            }
            throw error
        }
    }

    /// 合并暂存目录到已有目录（仅用于用户显式选择 overwrite / skip 策略时，仍确保中途取消或失败零残留）。
    private static func mergeStagedOutput(from src: URL, to dst: URL, conflict: ConflictPolicy) throws {
        let fm = FileManager.default
        var srcIsDir: ObjCBool = false
        guard fm.fileExists(atPath: src.path, isDirectory: &srcIsDir) else { return }

        if !srcIsDir.boolValue {
            if fm.fileExists(atPath: dst.path) {
                if conflict == .skip { return }
                try fm.removeItem(at: dst)
            }
            try fm.moveItem(at: src, to: dst)
            return
        }

        try fm.createDirectory(at: dst, withIntermediateDirectories: true)
        let children = try fm.contentsOfDirectory(at: src, includingPropertiesForKeys: nil, options: [])
        for child in children {
            let childDst = dst.appendingPathComponent(child.lastPathComponent)
            try mergeStagedOutput(from: child, to: childDst, conflict: conflict)
        }
    }

    /// 批量原子解压多个压缩包：逐包顺序执行并汇报整体进度，单包失败不阻断其余包。
    func extractBatch(archives: [URL],
                      customBaseDir: URL? = nil,
                      encodingOption: EncodingOption,
                      excludeJunk: Bool,
                      smartNoNesting: Bool,
                      conflict: ConflictPolicy,
                      limits: ExtractSecurityLimits = .default,
                      progress: @escaping (Double, String) -> Void,
                      isCancelled: @escaping () -> Bool) -> BatchExtractSummary {
        guard !archives.isEmpty else {
            return BatchExtractSummary(succeeded: [], failed: [], wasCancelled: false)
        }

        let totalCount = archives.count
        var succeeded: [ExtractResult] = []
        var failed: [BatchExtractFailure] = []
        var wasCancelled = false

        for (index, archiveURL) in archives.enumerated() {
            if isCancelled() {
                wasCancelled = true
                break
            }
            let baseProgress = Double(index) / Double(totalCount)
            let span = 1.0 / Double(totalCount)
            let archivePrefix = totalCount > 1 ? "[\(index + 1)/\(totalCount)] \(archiveURL.lastPathComponent)" : archiveURL.lastPathComponent

            do {
                let res = try extractAtomic(
                    archiveURL,
                    customBaseDir: customBaseDir,
                    encodingOption: encodingOption,
                    excludeJunk: excludeJunk,
                    smartNoNesting: smartNoNesting,
                    conflict: conflict,
                    limits: limits,
                    progress: { subP, subName in
                        let overall = min(0.99, baseProgress + subP * span)
                        let label = totalCount > 1 ? "\(archivePrefix) · \(subName)" : subName
                        progress(overall, label)
                    },
                    isCancelled: isCancelled
                )
                succeeded.append(res)
            } catch EngineError.cancelled {
                wasCancelled = true
                break
            } catch {
                failed.append(BatchExtractFailure(
                    archiveURL: archiveURL,
                    errorDescription: error.localizedDescription
                ))
            }
        }

        if !wasCancelled {
            progress(1.0, succeeded.last?.outputURL.lastPathComponent ?? "")
        }
        return BatchExtractSummary(succeeded: succeeded, failed: failed, wasCancelled: wasCancelled)
    }

    /// 生成不冲突的文件名：name 2.ext / name 3.ext …
    static func uniqueURL(for url: URL) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { return url }
        let dir = url.deletingLastPathComponent()
        let stem = url.deletingPathExtension().lastPathComponent
        let ext = url.pathExtension
        var i = 2
        while true {
            let name = ext.isEmpty ? "\(stem) \(i)" : "\(stem) \(i).\(ext)"
            let cand = dir.appendingPathComponent(name)
            if !fm.fileExists(atPath: cand.path) { return cand }
            i += 1
        }
    }
}
