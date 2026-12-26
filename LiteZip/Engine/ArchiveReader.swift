import Foundation
import UniformTypeIdentifiers
import ZIPFoundation
import Darwin

// MARK: - 归档格式识别与公共模型

/// 统一归档格式支持（压缩仍专注标准 `.zip`；只读解压覆盖常见多格式）。
enum ArchiveFormatSupport {
    private static let compoundExtensions = [".tar.gz", ".tar.bz2", ".tar.xz"]
    private static let singleExtensions: Set<String> = [
        "zip", "rar", "7z", "tar", "tgz", "tbz2", "txz", "gz", "bz2", "xz"
    ]
    private static let singleStreamExtensions: Set<String> = ["gz", "bz2", "xz"]

    /// 判断本地 URL 是否为受支持的归档文件（自动排除文件夹）。
    static func isSupportedArchiveURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let rv = try? url.resourceValues(forKeys: [.isDirectoryKey])
        if rv?.isDirectory == true { return false }
        let lowerName = url.lastPathComponent.lowercased()
        for compound in compoundExtensions where lowerName.hasSuffix(compound) {
            return true
        }
        return singleExtensions.contains(url.pathExtension.lowercased())
    }

    static func isZipURL(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let rv = try? url.resourceValues(forKeys: [.isDirectoryKey])
        if rv?.isDirectory == true { return false }
        return url.pathExtension.lowercased() == "zip"
    }

    /// 判断是否为单文件压缩流（如 `.gz` / `.bz2` / `.xz`，且非 `.tar.*`）。
    static func isSingleCompressedStreamURL(_ url: URL) -> Bool {
        let lowerName = url.lastPathComponent.lowercased()
        for compound in compoundExtensions where lowerName.hasSuffix(compound) {
            return false
        }
        return singleStreamExtensions.contains(url.pathExtension.lowercased())
    }

    /// 剥离复合扩展名（`.tar.gz` / `.tar.bz2` / `.tar.xz`）或单层扩展名，得到用于建目录的归档基名。
    static func archiveStem(for url: URL) -> String {
        let name = url.lastPathComponent
        let lower = name.lowercased()
        for compound in compoundExtensions where lower.hasSuffix(compound) {
            let trimmed = String(name.dropLast(compound.count))
            return trimmed.isEmpty ? name : trimmed
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? name : stem
    }

    /// NSOpenPanel 在解压模式下可选的归档类型清单。
    static var openPanelContentTypes: [UTType] {
        var types: [UTType] = [.zip, .gzip, .bz2, .archive]
        if let tar = UTType("public.tar-archive") { types.append(tar) }
        for ext in ["rar", "7z", "tar", "tgz", "tbz2", "txz", "xz"] {
            if let t = UTType(filenameExtension: ext) {
                types.append(t)
            }
        }
        var seen = Set<String>()
        return types.filter { seen.insert($0.identifier).inserted }
    }
}

// MARK: - 安全限制与批量结果模型

/// 解压安全边界配置（Zip Bomb 防护 + 磁盘空间预检）。
struct ExtractSecurityLimits {
    var maxEntryCount: Int = 100_000
    var maxTotalUncompressedBytes: UInt64 = 32 * 1024 * 1024 * 1024
    var maxCompressionRatio: Double = 200.0
    var checkDiskSpace: Bool = true

    static let `default` = ExtractSecurityLimits()
}

/// 单个压缩包原子解压的结果回执。
struct ExtractResult {
    let archiveURL: URL
    let outputURL: URL
    let desiredName: String
    let renamedDueToConflict: Bool
    let fixedGarbledCount: Int
    let extractedFileCount: Int
}

/// 批量解压中的单个失败记录。
struct BatchExtractFailure {
    let archiveURL: URL
    let errorDescription: String
}

/// 批量解压汇总回执（单包失败不阻断其余包）。
struct BatchExtractSummary {
    let succeeded: [ExtractResult]
    let failed: [BatchExtractFailure]
    let wasCancelled: Bool
}

// MARK: - 统一归档读取协议

enum ArchiveEntryKind: Equatable {
    case file
    case directory
    case symlink
    case other
}

/// 统一归档条目元数据（兼容 ZIPFoundation 与 libarchive）。
struct RawArchiveEntry {
    let rawPathBytes: Data
    let utf8Path: String?
    let isUTF8Native: Bool
    let kind: ArchiveEntryKind
    let uncompressedSize: UInt64
    let symlinkTarget: String?
    let posixPermissions: UInt16?
    let modificationDate: Date?
    let isEncrypted: Bool

    /// 使用指定编码解码原始路径（保留包内混合 UTF-8 / 传统编码的逐条回退策略）。
    func decodedPath(using encoding: String.Encoding) -> String {
        let raw: String
        if isUTF8Native, let utf8 = utf8Path, !utf8.isEmpty {
            raw = utf8
        } else if !rawPathBytes.isEmpty, let legacy = String(data: rawPathBytes, encoding: encoding), !legacy.isEmpty {
            raw = legacy
        } else if let utf8 = utf8Path, !utf8.isEmpty {
            raw = utf8
        } else if !rawPathBytes.isEmpty, let fallback = String(data: rawPathBytes, encoding: .utf8), !fallback.isEmpty {
            raw = fallback
        } else {
            raw = String(data: rawPathBytes, encoding: .isoLatin1) ?? ""
        }
        return Self.normalizeRelativePath(raw)
    }

    /// 经典 ISO-Latin-1 乱码样式（仅对非 UTF-8 原生编码条目呈现“修复前 → 修复后”对照，避免合法 UTF-8 误报为乱码修复）。
    var garbledDisplayPath: String {
        if isUTF8Native, let utf8 = utf8Path, !utf8.isEmpty {
            return Self.normalizeRelativePath(utf8)
        }
        if !rawPathBytes.isEmpty, let latin1 = String(data: rawPathBytes, encoding: .isoLatin1), !latin1.isEmpty {
            return Self.normalizeRelativePath(latin1)
        }
        return Self.normalizeRelativePath(utf8Path ?? "")
    }

    private static func normalizeRelativePath(_ path: String) -> String {
        var p = path.replacingOccurrences(of: "\\", with: "/")
        while p.hasPrefix("./") {
            p.removeFirst(2)
        }
        return p
    }
}

/// 统一只读归档解码协议：`.zip` 走 ZIPFoundation，其余格式走 macOS 原生 `libarchive`。
protocol ArchiveReader {
    var archiveURL: URL { get }
    func listEntries(limits: ExtractSecurityLimits) throws -> [RawArchiveEntry]
    func extractEntries(
        into stagingRoot: URL,
        encoding: String.Encoding,
        excludeJunk: Bool,
        conflict: ConflictPolicy,
        limits: ExtractSecurityLimits,
        progress: @escaping (Double, String) -> Void,
        isCancelled: @escaping () -> Bool
    ) throws -> Int
}

enum ArchiveReaderFactory {
    static func makeReader(for url: URL) throws -> ArchiveReader {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ZipEngine.EngineError.unreadable
        }
        if ArchiveFormatSupport.isZipURL(url) {
            return try ZipFoundationArchiveReader(url: url)
        }
        return LibArchiveReader(url: url)
    }
}

// MARK: - 共享安全校验辅助（Symlink 逃逸 & Zip Bomb & 磁盘空间）

enum ArchiveSecurityGuard {
    /// 校验条目数、总解压字节数与磁盘空间。
    static func preflightCheck(
        entries: [RawArchiveEntry],
        archiveURL: URL,
        destinationDir: URL,
        limits: ExtractSecurityLimits
    ) throws {
        if entries.count > limits.maxEntryCount {
            throw ZipEngine.EngineError.zipBomb("归档包含 \(entries.count) 个条目，超过安全上限 \(limits.maxEntryCount)")
        }
        var totalBytes: UInt64 = 0
        for e in entries {
            if e.isEncrypted {
                throw ZipEngine.EngineError.encryptedArchive
            }
            let (next, overflow) = totalBytes.addingReportingOverflow(e.uncompressedSize)
            if overflow || next > limits.maxTotalUncompressedBytes {
                throw ZipEngine.EngineError.zipBomb("预计解压体积超过安全上限")
            }
            totalBytes = next
        }

        if limits.checkDiskSpace, totalBytes > 0 {
            let rv = try? destinationDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
            let available: Int64? = rv?.volumeAvailableCapacityForImportantUsage ?? rv?.volumeAvailableCapacity.map { Int64($0) }
            if let avail = available, avail > 0 {
                // 预留 5% 或至少 16 MB 缓冲，避免把系统盘写满
                let safeAvail = UInt64(max(0, avail - max(16 * 1024 * 1024, avail / 20)))
                if totalBytes > safeAvail {
                    throw ZipEngine.EngineError.diskFull
                }
            }
        }
    }

    /// 流式写入字节校验：防止伪造头部的 Zip Bomb 绕过前置检查。
    static func checkStreamingBudget(
        actualBytesWritten: UInt64,
        archiveFileSize: UInt64,
        limits: ExtractSecurityLimits
    ) throws {
        if actualBytesWritten > limits.maxTotalUncompressedBytes {
            throw ZipEngine.EngineError.zipBomb("实际解压体积超过安全上限")
        }
        // 仅当实际写入超过 10 MB 后再检查膨胀率，避免小体积高压缩比正常文本误报
        if actualBytesWritten > 10 * 1024 * 1024, archiveFileSize > 0 {
            let ratio = Double(actualBytesWritten) / Double(archiveFileSize)
            if ratio > limits.maxCompressionRatio {
                throw ZipEngine.EngineError.zipBomb("检测到异常压缩膨胀比（\(Int(ratio))x）")
            }
        }
    }

    /// 校验符号链接条目目标是否严格位于 `rootDir` 内部，阻断指向外部目录的 Symlink 逃逸。
    static func validateSymlink(linkPath: String, target: String, under rootDir: URL) throws -> URL {
        let linkURL = try ZipEngine.validatedDestination(for: linkPath, under: rootDir)
        if target.isEmpty || target.hasPrefix("/") || target.hasPrefix("\\") {
            throw ZipEngine.EngineError.pathTraversal("\(linkPath) -> \(target)")
        }
        let normalizedTarget = target.replacingOccurrences(of: "\\", with: "/")
        let canonicalRoot = rootDir.resolvingSymlinksInPath().standardizedFileURL
        let rootPrefix = canonicalRoot.path.hasSuffix("/") ? canonicalRoot.path : canonicalRoot.path + "/"
        let resolvedTarget = linkURL.deletingLastPathComponent()
            .appendingPathComponent(normalizedTarget)
            .standardizedFileURL
        guard resolvedTarget.path == canonicalRoot.path || resolvedTarget.path.hasPrefix(rootPrefix) else {
            throw ZipEngine.EngineError.pathTraversal("\(linkPath) -> \(target)")
        }
        return linkURL
    }

    /// 校验从 `rootDir` 到 `destination` 路径上的所有已存在中间节点均不是符号链接（防止两阶段 Symlink 穿透写入）。
    static func ensureNoIntermediateSymlink(to destination: URL, under rootDir: URL, originalPath: String) throws {
        let canonicalRoot = rootDir.resolvingSymlinksInPath().standardizedFileURL
        let rootPath = canonicalRoot.path
        let destPath = destination.standardizedFileURL.path
        guard destPath == rootPath || destPath.hasPrefix(rootPath + "/") else {
            throw ZipEngine.EngineError.pathTraversal(originalPath)
        }
        let rel = String(destPath.dropFirst(rootPath.count))
        let components = rel.split(separator: "/")
        var cursor = canonicalRoot
        for comp in components {
            cursor.appendPathComponent(String(comp))
            var st = stat()
            if lstat(cursor.path, &st) == 0 {
                if (st.st_mode & S_IFMT) == S_IFLNK {
                    throw ZipEngine.EngineError.pathTraversal(originalPath)
                }
            } else {
                // 后续路径尚未创建，无需继续检测
                break
            }
        }
    }
}

// MARK: - ZIP 读取器（基于 ZIPFoundation，保留完整编码修复与 64 KB 流式安全提取）

final class ZipFoundationArchiveReader: ArchiveReader {
    let archiveURL: URL
    private let archive: Archive

    init(url: URL) throws {
        guard let archive = try? Archive(url: url, accessMode: .read, pathEncoding: nil) else {
            throw ZipEngine.EngineError.unreadable
        }
        self.archiveURL = url
        self.archive = archive
    }

    func listEntries(limits: ExtractSecurityLimits) throws -> [RawArchiveEntry] {
        var result: [RawArchiveEntry] = []
        for entry in archive {
            if result.count >= limits.maxEntryCount {
                throw ZipEngine.EngineError.zipBomb("归档条目数超过安全上限 \(limits.maxEntryCount)")
            }
            let defaultPath = entry.path
            let utf8Path = entry.path(using: .utf8)
            let isUTF8Native = !utf8Path.isEmpty && (defaultPath == utf8Path)
            // 使用 ISO-Latin-1 无损提取原始字节（每个字节 0x00...0xFF 1:1 映射）
            let latin1 = entry.path(using: .isoLatin1)
            let rawBytes = latin1.data(using: .isoLatin1) ?? Data(defaultPath.utf8)

            let kind: ArchiveEntryKind
            switch entry.type {
            case .directory: kind = .directory
            case .symlink:   kind = .symlink
            case .file:      kind = .file
            }

            let perms = (entry.fileAttributes[.posixPermissions] as? NSNumber)?.uint16Value
            let modDate = entry.fileAttributes[.modificationDate] as? Date

            result.append(RawArchiveEntry(
                rawPathBytes: rawBytes,
                utf8Path: utf8Path.isEmpty ? nil : utf8Path,
                isUTF8Native: isUTF8Native,
                kind: kind,
                uncompressedSize: entry.uncompressedSize,
                symlinkTarget: nil,
                posixPermissions: perms,
                modificationDate: modDate,
                isEncrypted: false
            ))
        }
        return result
    }

    func extractEntries(
        into stagingRoot: URL,
        encoding: String.Encoding,
        excludeJunk: Bool,
        conflict: ConflictPolicy,
        limits: ExtractSecurityLimits,
        progress: @escaping (Double, String) -> Void,
        isCancelled: @escaping () -> Bool
    ) throws -> Int {
        let fm = FileManager.default
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        let archiveFileSize = UInt64((try? archiveURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let allEntries = Array(archive)
        if allEntries.count > limits.maxEntryCount {
            throw ZipEngine.EngineError.zipBomb("归档包含 \(allEntries.count) 个条目，超过安全上限 \(limits.maxEntryCount)")
        }

        // 过滤有效条目并做前置总大小校验
        var targets: [(entry: Entry, relPath: String)] = []
        var totalDeclaredBytes: UInt64 = 0
        for e in allEntries {
            let utf8 = e.path(using: .utf8)
            let decoded: String
            if !utf8.isEmpty && e.path == utf8 {
                decoded = utf8
            } else {
                let legacy = e.path(using: encoding)
                decoded = !legacy.isEmpty ? legacy : (utf8.isEmpty ? e.path : utf8)
            }
            var rel = decoded.replacingOccurrences(of: "\\", with: "/")
            while rel.hasPrefix("./") { rel.removeFirst(2) }
            if rel.isEmpty { continue }
            if excludeJunk && ZipEngine.isJunkPath(rel) { continue }

            let (next, overflow) = totalDeclaredBytes.addingReportingOverflow(e.uncompressedSize)
            if overflow || next > limits.maxTotalUncompressedBytes {
                throw ZipEngine.EngineError.zipBomb("预计解压体积超过安全上限")
            }
            totalDeclaredBytes = next
            targets.append((e, rel))
        }

        var actualWritten: UInt64 = 0
        var extractedFileCount = 0

        for (entry, rel) in targets {
            if isCancelled() { throw ZipEngine.EngineError.cancelled }
            var dest = try ZipEngine.validatedDestination(for: rel, under: stagingRoot)
            try ArchiveSecurityGuard.ensureNoIntermediateSymlink(to: dest, under: stagingRoot, originalPath: rel)

            progress(totalDeclaredBytes > 0 ? min(0.99, Double(actualWritten) / Double(totalDeclaredBytes)) : 0.0, rel)

            switch entry.type {
            case .directory:
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                continue

            case .symlink:
                var targetData = Data()
                _ = try archive.extract(entry, bufferSize: 4096) { chunk in
                    if targetData.count + chunk.count > 8192 {
                        throw ZipEngine.EngineError.pathTraversal(rel)
                    }
                    targetData.append(chunk)
                }
                let targetStr = String(data: targetData, encoding: .utf8) ?? ""
                let safeLinkURL = try ArchiveSecurityGuard.validateSymlink(linkPath: rel, target: targetStr, under: stagingRoot)
                try fm.createDirectory(at: safeLinkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: safeLinkURL.path) {
                    try fm.removeItem(at: safeLinkURL)
                }
                try fm.createSymbolicLink(atPath: safeLinkURL.path, withDestinationPath: targetStr)
                continue

            case .file:
                let parentDir = dest.deletingLastPathComponent()
                try fm.createDirectory(at: parentDir, withIntermediateDirectories: true)
                try ArchiveSecurityGuard.ensureNoIntermediateSymlink(to: dest, under: stagingRoot, originalPath: rel)

                if fm.fileExists(atPath: dest.path) {
                    switch conflict {
                    case .skip:
                        actualWritten += entry.uncompressedSize
                        continue
                    case .overwrite:
                        try fm.removeItem(at: dest)
                    case .rename:
                        dest = ZipEngine.uniqueURL(for: dest)
                    }
                }

                guard fm.createFile(atPath: dest.path, contents: nil) else {
                    throw ZipEngine.EngineError.unreadable
                }
                let fh = try FileHandle(forWritingTo: dest)
                do {
                    _ = try archive.extract(entry, bufferSize: 65_536) { chunk in
                        if isCancelled() {
                            throw ZipEngine.EngineError.cancelled
                        }
                        actualWritten += UInt64(chunk.count)
                        try ArchiveSecurityGuard.checkStreamingBudget(
                            actualBytesWritten: actualWritten,
                            archiveFileSize: archiveFileSize,
                            limits: limits
                        )
                        try fh.write(contentsOf: chunk)
                        if totalDeclaredBytes > 0 {
                            progress(min(0.99, Double(actualWritten) / Double(totalDeclaredBytes)), rel)
                        }
                    }
                    try fh.close()
                } catch {
                    try? fh.close()
                    try? fm.removeItem(at: dest)
                    if error is ZipEngine.EngineError {
                        throw error
                    }
                    // 检查 ZIP 加密位或损坏错误
                    if Self.looksLikeEncryptedZip(url: archiveURL) {
                        throw ZipEngine.EngineError.encryptedArchive
                    }
                    throw error
                }

                // 恢复合理权限与修改时间（保证属主可读写，防止只读文件阻断后续清理）
                var attrs: [FileAttributeKey: Any] = [:]
                if let perms = (entry.fileAttributes[.posixPermissions] as? NSNumber)?.uint16Value, perms > 0 {
                    attrs[.posixPermissions] = NSNumber(value: (perms & 0o777) | 0o600)
                }
                if let mod = entry.fileAttributes[.modificationDate] as? Date {
                    attrs[.modificationDate] = mod
                }
                if !attrs.isEmpty {
                    try? fm.setAttributes(attrs, ofItemAtPath: dest.path)
                }
                extractedFileCount += 1
            }
        }
        return extractedFileCount
    }

    /// 检查 ZIP 本地文件头通用标志位 bit 0（加密标志），给出更友好的中文加密提示。
    private static func looksLikeEncryptedZip(url: URL) -> Bool {
        guard let fh = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? fh.close() }
        guard let head = try? fh.read(upToCount: 8), head.count >= 8 else { return false }
        // PK\x03\x04 + version(2) + flags(2)
        guard head[0] == 0x50, head[1] == 0x4B, head[2] == 0x03, head[3] == 0x04 else { return false }
        let flags = UInt16(head[6]) | (UInt16(head[7]) << 8)
        return (flags & 0x0001) != 0
    }
}

// MARK: - 原生 libarchive 只读解码器（支持 RAR / RAR5 / 7z / TAR / GZ / BZ2 / XZ）

/// 动态加载 macOS 系统内置 `/usr/lib/libarchive.2.dylib`，零第三方外置依赖。
private final class LibArchiveAPI {
    static let shared: LibArchiveAPI? = LibArchiveAPI()

    typealias ReadNewFn = @convention(c) () -> OpaquePointer?
    typealias ReadFreeFn = @convention(c) (OpaquePointer?) -> Int32
    typealias ReadSimpleFn = @convention(c) (OpaquePointer?) -> Int32
    typealias ReadOpenFilenameFn = @convention(c) (OpaquePointer?, UnsafePointer<CChar>, Int) -> Int32
    typealias ReadNextHeaderFn = @convention(c) (OpaquePointer?, UnsafeMutablePointer<OpaquePointer?>) -> Int32
    typealias ReadDataFn = @convention(c) (OpaquePointer?, UnsafeMutableRawPointer?, Int) -> Int
    typealias EntryCStringFn = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?
    typealias EntryFileTypeFn = @convention(c) (OpaquePointer?) -> UInt32
    typealias EntrySizeFn = @convention(c) (OpaquePointer?) -> Int64
    typealias EntryIntFn = @convention(c) (OpaquePointer?) -> Int32
    typealias EntryPermFn = @convention(c) (OpaquePointer?) -> UInt16
    typealias EntryTimeFn = @convention(c) (OpaquePointer?) -> Int
    typealias ErrorStringFn = @convention(c) (OpaquePointer?) -> UnsafePointer<CChar>?

    private let handle: UnsafeMutableRawPointer
    let readNew: ReadNewFn
    let readFree: ReadFreeFn
    let supportFilterAll: ReadSimpleFn
    let supportFormatAll: ReadSimpleFn
    let supportFormatRaw: ReadSimpleFn
    let openFilename: ReadOpenFilenameFn
    let nextHeader: ReadNextHeaderFn
    let readData: ReadDataFn
    let readDataSkip: ReadSimpleFn
    let entryPathname: EntryCStringFn
    let entryPathnameUTF8: EntryCStringFn
    let entryFileType: EntryFileTypeFn
    let entrySize: EntrySizeFn
    let entrySymlink: EntryCStringFn
    let entryHardlink: EntryCStringFn
    let entryIsEncrypted: EntryIntFn
    let hasEncryptedEntries: EntryIntFn
    let entryPerm: EntryPermFn
    let entryMtime: EntryTimeFn
    let entryMtimeIsSet: EntryIntFn
    let errorString: ErrorStringFn
    let filterCount: EntryIntFn

    private init?() {
        guard let h = dlopen("/usr/lib/libarchive.2.dylib", RTLD_LAZY | RTLD_LOCAL) else {
            return nil
        }
        func load<T>(_ name: String) -> T? {
            guard let sym = dlsym(h, name) else { return nil }
            return unsafeBitCast(sym, to: T.self)
        }
        guard let readNew: ReadNewFn = load("archive_read_new"),
              let readFree: ReadFreeFn = load("archive_read_free"),
              let supportFilterAll: ReadSimpleFn = load("archive_read_support_filter_all"),
              let supportFormatAll: ReadSimpleFn = load("archive_read_support_format_all"),
              let supportFormatRaw: ReadSimpleFn = load("archive_read_support_format_raw"),
              let openFilename: ReadOpenFilenameFn = load("archive_read_open_filename"),
              let nextHeader: ReadNextHeaderFn = load("archive_read_next_header"),
              let readData: ReadDataFn = load("archive_read_data"),
              let readDataSkip: ReadSimpleFn = load("archive_read_data_skip"),
              let entryPathname: EntryCStringFn = load("archive_entry_pathname"),
              let entryPathnameUTF8: EntryCStringFn = load("archive_entry_pathname_utf8"),
              let entryFileType: EntryFileTypeFn = load("archive_entry_filetype"),
              let entrySize: EntrySizeFn = load("archive_entry_size"),
              let entrySymlink: EntryCStringFn = load("archive_entry_symlink"),
              let entryHardlink: EntryCStringFn = load("archive_entry_hardlink"),
              let entryIsEncrypted: EntryIntFn = load("archive_entry_is_encrypted"),
              let hasEncryptedEntries: EntryIntFn = load("archive_read_has_encrypted_entries"),
              let entryPerm: EntryPermFn = load("archive_entry_perm"),
              let entryMtime: EntryTimeFn = load("archive_entry_mtime"),
              let entryMtimeIsSet: EntryIntFn = load("archive_entry_mtime_is_set"),
              let errorString: ErrorStringFn = load("archive_error_string"),
              let filterCount: EntryIntFn = load("archive_filter_count") else {
            dlclose(h)
            return nil
        }
        self.handle = h
        self.readNew = readNew
        self.readFree = readFree
        self.supportFilterAll = supportFilterAll
        self.supportFormatAll = supportFormatAll
        self.supportFormatRaw = supportFormatRaw
        self.openFilename = openFilename
        self.nextHeader = nextHeader
        self.readData = readData
        self.readDataSkip = readDataSkip
        self.entryPathname = entryPathname
        self.entryPathnameUTF8 = entryPathnameUTF8
        self.entryFileType = entryFileType
        self.entrySize = entrySize
        self.entrySymlink = entrySymlink
        self.entryHardlink = entryHardlink
        self.entryIsEncrypted = entryIsEncrypted
        self.hasEncryptedEntries = hasEncryptedEntries
        self.entryPerm = entryPerm
        self.entryMtime = entryMtime
        self.entryMtimeIsSet = entryMtimeIsSet
        self.errorString = errorString
        self.filterCount = filterCount
    }
}

final class LibArchiveReader: ArchiveReader {
    let archiveURL: URL

    private static let archiveEOF: Int32 = 1
    private static let archiveOK: Int32 = 0
    private static let archiveWarn: Int32 = -20

    private static let aeIFMT: UInt32 = 0o170000
    private static let aeIFREG: UInt32 = 0o100000
    private static let aeIFDIR: UInt32 = 0o040000
    private static let aeIFLNK: UInt32 = 0o120000

    init(url: URL) {
        self.archiveURL = url
    }

    private func openLibArchive(api: LibArchiveAPI, rawMode: Bool) throws -> OpaquePointer {
        guard let a = api.readNew() else {
            throw ZipEngine.EngineError.unreadable
        }
        _ = api.supportFilterAll(a)
        if rawMode {
            _ = api.supportFormatRaw(a)
        } else {
            _ = api.supportFormatAll(a)
        }
        let rc = archiveURL.path.withCString { cPath in
            api.openFilename(a, cPath, 65_536)
        }
        if rc != Self.archiveOK && rc != Self.archiveWarn {
            let err = Self.mapLibArchiveError(api: api, archive: a)
            _ = api.readFree(a)
            throw err
        }
        if rawMode && api.filterCount(a) <= 1 {
            // 未检测到任何有效压缩滤镜（如 gzip/bzip2/xz），拒绝把普通垃圾文件当作原始流打开
            _ = api.readFree(a)
            throw ZipEngine.EngineError.unreadable
        }
        return a
    }

    private static func mapLibArchiveError(api: LibArchiveAPI, archive: OpaquePointer) -> ZipEngine.EngineError {
        let msg = api.errorString(archive).map { String(cString: $0) } ?? ""
        let lower = msg.lowercased()
        if lower.contains("passphrase") || lower.contains("encrypt") || lower.contains("password") {
            return .encryptedArchive
        }
        if lower.contains("ppmd") || lower.contains("unsupported") || lower.contains("not supported") || lower.contains("multivolume") {
            return .unsupportedFeature(msg.isEmpty ? "不支持的压缩算法或分卷格式" : msg)
        }
        return .unreadable
    }

    private func readEntryMetadata(api: LibArchiveAPI, archive: OpaquePointer, entry: OpaquePointer, rawMode: Bool) -> RawArchiveEntry {
        let rawBytes: Data
        let utf8Path: String?
        let isUTF8Native: Bool

        if rawMode {
            let synthetic = ArchiveFormatSupport.archiveStem(for: archiveURL)
            rawBytes = Data(synthetic.utf8)
            utf8Path = synthetic
            isUTF8Native = true
        } else {
            let rawPtr = api.entryPathname(entry)
            let utf8Ptr = api.entryPathnameUTF8(entry)
            rawBytes = rawPtr.map { Data(bytes: $0, count: strlen($0)) } ?? Data()
            utf8Path = utf8Ptr.map { String(cString: $0) }
            if let u8 = utf8Path, !u8.isEmpty {
                // 若 rawBytes 本身就是合法 UTF-8 或为空，直接采用 UTF-8
                if rawBytes.isEmpty || String(data: rawBytes, encoding: .utf8) != nil {
                    isUTF8Native = true
                } else {
                    isUTF8Native = false
                }
            } else {
                isUTF8Native = false
            }
        }

        let ft = api.entryFileType(entry) & Self.aeIFMT
        let kind: ArchiveEntryKind
        if rawMode {
            kind = .file
        } else if ft == Self.aeIFDIR {
            kind = .directory
        } else if ft == Self.aeIFLNK {
            kind = .symlink
        } else if ft == Self.aeIFREG || ft == 0 {
            kind = .file
        } else {
            kind = .other
        }

        let rawSize = api.entrySize(entry)
        let size: UInt64 = rawSize > 0 ? UInt64(rawSize) : 0
        let symlinkTarget = api.entrySymlink(entry).map { String(cString: $0) }
        let perm = api.entryPerm(entry)
        let modDate: Date? = api.entryMtimeIsSet(entry) != 0 ? Date(timeIntervalSince1970: TimeInterval(api.entryMtime(entry))) : nil
        let encrypted = (api.entryIsEncrypted(entry) > 0) || (api.hasEncryptedEntries(archive) > 0)

        return RawArchiveEntry(
            rawPathBytes: rawBytes,
            utf8Path: utf8Path,
            isUTF8Native: isUTF8Native,
            kind: kind,
            uncompressedSize: size,
            symlinkTarget: symlinkTarget,
            posixPermissions: perm > 0 ? perm : nil,
            modificationDate: modDate,
            isEncrypted: encrypted
        )
    }

    private func shouldFallbackToRawMode() -> Bool {
        ArchiveFormatSupport.isSingleCompressedStreamURL(archiveURL)
    }

    func listEntries(limits: ExtractSecurityLimits) throws -> [RawArchiveEntry] {
        guard let api = LibArchiveAPI.shared else {
            throw ZipEngine.EngineError.unsupportedFeature("系统缺少 libarchive 运行库")
        }
        do {
            return try listEntriesInternal(api: api, rawMode: false, limits: limits)
        } catch let err as ZipEngine.EngineError {
            if case .unreadable = err, shouldFallbackToRawMode() {
                return try listEntriesInternal(api: api, rawMode: true, limits: limits)
            }
            throw err
        }
    }

    private func listEntriesInternal(api: LibArchiveAPI, rawMode: Bool, limits: ExtractSecurityLimits) throws -> [RawArchiveEntry] {
        let a = try openLibArchive(api: api, rawMode: rawMode)
        defer { _ = api.readFree(a) }

        var entries: [RawArchiveEntry] = []
        var entryPtr: OpaquePointer?

        while true {
            let rc = api.nextHeader(a, &entryPtr)
            if rc == Self.archiveEOF { break }
            if rc != Self.archiveOK && rc != Self.archiveWarn {
                throw Self.mapLibArchiveError(api: api, archive: a)
            }
            guard let entry = entryPtr else { continue }
            if entries.count >= limits.maxEntryCount {
                throw ZipEngine.EngineError.zipBomb("归档条目数超过安全上限 \(limits.maxEntryCount)")
            }
            let meta = readEntryMetadata(api: api, archive: a, entry: entry, rawMode: rawMode)
            if meta.isEncrypted {
                throw ZipEngine.EngineError.encryptedArchive
            }
            entries.append(meta)
            _ = api.readDataSkip(a)
        }
        guard !entries.isEmpty else {
            throw ZipEngine.EngineError.unreadable
        }
        return entries
    }

    func extractEntries(
        into stagingRoot: URL,
        encoding: String.Encoding,
        excludeJunk: Bool,
        conflict: ConflictPolicy,
        limits: ExtractSecurityLimits,
        progress: @escaping (Double, String) -> Void,
        isCancelled: @escaping () -> Bool
    ) throws -> Int {
        guard let api = LibArchiveAPI.shared else {
            throw ZipEngine.EngineError.unsupportedFeature("系统缺少 libarchive 运行库")
        }
        // 先确定是常规归档还是单文件流，并拿到总字节用于进度展示
        var rawMode = false
        let previewEntries: [RawArchiveEntry]
        do {
            previewEntries = try listEntriesInternal(api: api, rawMode: false, limits: limits)
        } catch let err as ZipEngine.EngineError {
            if case .unreadable = err, shouldFallbackToRawMode() {
                rawMode = true
                previewEntries = try listEntriesInternal(api: api, rawMode: true, limits: limits)
            } else {
                throw err
            }
        }

        let totalDeclaredBytes = previewEntries.reduce(UInt64(0)) { acc, e in
            let p = e.decodedPath(using: encoding)
            if p.isEmpty || (excludeJunk && ZipEngine.isJunkPath(p)) { return acc }
            return acc &+ e.uncompressedSize
        }

        let fm = FileManager.default
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        let archiveFileSize = UInt64((try? archiveURL.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        let a = try openLibArchive(api: api, rawMode: rawMode)
        defer { _ = api.readFree(a) }

        let bufferSize = 65_536
        let rawBuffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: MemoryLayout<UInt8>.alignment)
        defer { rawBuffer.deallocate() }

        var entryPtr: OpaquePointer?
        var entryIndex = 0
        var actualWritten: UInt64 = 0
        var extractedFileCount = 0

        while true {
            if isCancelled() { throw ZipEngine.EngineError.cancelled }
            let rc = api.nextHeader(a, &entryPtr)
            if rc == Self.archiveEOF { break }
            if rc != Self.archiveOK && rc != Self.archiveWarn {
                throw Self.mapLibArchiveError(api: api, archive: a)
            }
            guard let entry = entryPtr else { continue }
            entryIndex += 1
            if entryIndex > limits.maxEntryCount {
                throw ZipEngine.EngineError.zipBomb("归档条目数超过安全上限 \(limits.maxEntryCount)")
            }

            let meta = readEntryMetadata(api: api, archive: a, entry: entry, rawMode: rawMode)
            if meta.isEncrypted {
                throw ZipEngine.EngineError.encryptedArchive
            }

            let rel = meta.decodedPath(using: encoding)
            if rel.isEmpty || (excludeJunk && ZipEngine.isJunkPath(rel)) {
                _ = api.readDataSkip(a)
                continue
            }

            var dest = try ZipEngine.validatedDestination(for: rel, under: stagingRoot)
            try ArchiveSecurityGuard.ensureNoIntermediateSymlink(to: dest, under: stagingRoot, originalPath: rel)

            // 校验硬链接安全性
            if let hardlinkPtr = api.entryHardlink(entry) {
                let hlTarget = String(cString: hardlinkPtr)
                let hlDest = try ZipEngine.validatedDestination(for: hlTarget, under: stagingRoot)
                try ArchiveSecurityGuard.ensureNoIntermediateSymlink(to: hlDest, under: stagingRoot, originalPath: hlTarget)
                if fm.fileExists(atPath: hlDest.path) {
                    try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    try fm.linkItem(at: hlDest, to: dest)
                }
                continue
            }

            progress(totalDeclaredBytes > 0 ? min(0.99, Double(actualWritten) / Double(totalDeclaredBytes)) : 0.0, rel)

            switch meta.kind {
            case .directory:
                try fm.createDirectory(at: dest, withIntermediateDirectories: true)
                continue

            case .symlink:
                let target = meta.symlinkTarget ?? ""
                let safeLinkURL = try ArchiveSecurityGuard.validateSymlink(linkPath: rel, target: target, under: stagingRoot)
                try fm.createDirectory(at: safeLinkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: safeLinkURL.path) {
                    try fm.removeItem(at: safeLinkURL)
                }
                try fm.createSymbolicLink(atPath: safeLinkURL.path, withDestinationPath: target)
                continue

            case .other:
                _ = api.readDataSkip(a)
                continue

            case .file:
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try ArchiveSecurityGuard.ensureNoIntermediateSymlink(to: dest, under: stagingRoot, originalPath: rel)

                if fm.fileExists(atPath: dest.path) {
                    switch conflict {
                    case .skip:
                        _ = api.readDataSkip(a)
                        actualWritten += meta.uncompressedSize
                        continue
                    case .overwrite:
                        try fm.removeItem(at: dest)
                    case .rename:
                        dest = ZipEngine.uniqueURL(for: dest)
                    }
                }

                guard fm.createFile(atPath: dest.path, contents: nil) else {
                    throw ZipEngine.EngineError.unreadable
                }
                let fh = try FileHandle(forWritingTo: dest)
                do {
                    while true {
                        if isCancelled() { throw ZipEngine.EngineError.cancelled }
                        let n = api.readData(a, rawBuffer, bufferSize)
                        if n == 0 { break }
                        if n < 0 {
                            throw Self.mapLibArchiveError(api: api, archive: a)
                        }
                        actualWritten += UInt64(n)
                        try ArchiveSecurityGuard.checkStreamingBudget(
                            actualBytesWritten: actualWritten,
                            archiveFileSize: archiveFileSize,
                            limits: limits
                        )
                        let chunk = Data(bytesNoCopy: rawBuffer, count: n, deallocator: .none)
                        try fh.write(contentsOf: chunk)
                        if totalDeclaredBytes > 0 {
                            progress(min(0.99, Double(actualWritten) / Double(totalDeclaredBytes)), rel)
                        }
                    }
                    try fh.close()
                } catch {
                    try? fh.close()
                    try? fm.removeItem(at: dest)
                    throw error
                }

                var attrs: [FileAttributeKey: Any] = [:]
                if let perms = meta.posixPermissions, perms > 0 {
                    attrs[.posixPermissions] = NSNumber(value: (perms & 0o777) | 0o600)
                }
                if let mod = meta.modificationDate {
                    attrs[.modificationDate] = mod
                }
                if !attrs.isEmpty {
                    try? fm.setAttributes(attrs, ofItemAtPath: dest.path)
                }
                extractedFileCount += 1
            }
        }
        return extractedFileCount
    }
}
