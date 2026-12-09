import Foundation
import ZIPFoundation

/// 压缩/解压引擎。
/// - 压缩：使用自研 `ZipWriter`。默认写标准 ZIP（Deflate + UTF-8 文件名，非 ASCII 名置 UTF-8 标志位），
///   各系统解压均不乱码；也可手动选 GBK，兼容旧版中文 Windows。
/// - 解压/检测：使用 ZIPFoundation 的读取能力，按指定编码正确解码文件名，修复乱码。
final class ZipEngine {
    static let shared = ZipEngine()
    private init() {}

    enum EngineError: LocalizedError {
        case cancelled
        case unreadable
        case empty
        var errorDescription: String? {
            switch self {
            case .cancelled: return "已取消"
            case .unreadable: return "无法读取该压缩包（可能已损坏或格式不支持）"
            case .empty: return "没有可处理的内容"
            }
        }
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
        if real.count == 1 { return real[0].name }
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
                  progress: @escaping (Double) -> Void,
                  isCancelled: @escaping () -> Bool) throws -> URL {
        // 1) 收集待写入条目
        var pending: [Pending] = []
        let fm = FileManager.default
        for item in items {
            if excludeJunk && (item.isJunk || Self.isJunkName(item.name)) { continue }
            if item.isDirectory {
                // 统一解析符号链接（/tmp -> /private/tmp），避免前缀匹配失败导致结构被压平
                let base = item.url.resolvingSymlinksInPath()
                let basePath = base.path
                let rootName = item.url.lastPathComponent
                pending.append(Pending(archivePath: rootName + "/", fileURL: item.url, isDirectory: true))
                guard let en = fm.enumerator(at: base,
                                           includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey],
                                           options: [],
                                           errorHandler: nil) else { continue }
                for case let u as URL in en {
                    let uPath = u.resolvingSymlinksInPath().path
                    guard uPath.hasPrefix(basePath) else { continue }
                    var rel = String(uPath.dropFirst(basePath.count))
                    while rel.hasPrefix("/") { rel.removeFirst() }
                    if rel.isEmpty { continue }
                    let isDir = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                    let ap = rootName + "/" + rel + (isDir ? "/" : "")
                    if excludeJunk && Self.isJunkPath(ap) { continue }
                    pending.append(Pending(archivePath: ap, fileURL: u, isDirectory: isDir))
                }
            } else {
                pending.append(Pending(archivePath: item.name, fileURL: item.url, isDirectory: false))
            }
        }
        let fileEntries = pending.filter { !$0.isDirectory }
        guard !pending.isEmpty else { throw EngineError.empty }

        // 2) 决定编码：auto → UTF-8（非 ASCII 名置 UTF-8 标志位，纯 ASCII 名与标准 ZIP 一致不置位）。
        //    这是跨系统最稳的选择：macOS / Linux / iOS / Win10+ 都能正确解出中文名；
        //    GBK 仅作为「旧版 Windows」兼容选项，由用户手动选择。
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

        // 4) 写入
        let destURL = destDir.appendingPathComponent(archiveName.hasSuffix(".zip") ? archiveName : archiveName + ".zip")
        try? fm.removeItem(at: destURL)
        let writer = try ZipWriter(url: destURL, encoding: resolved, level: level)
        var done: Int64 = 0
        do {
            for e in pending {
                if isCancelled() { throw EngineError.cancelled }
                var attrs: [FileAttributeKey: Any] = [:]
                if let u = e.fileURL { attrs = (try? fm.attributesOfItem(atPath: u.path)) ?? [:] }
                let mod = (attrs[.modificationDate] as? Date) ?? Date()
                let perms = (attrs[.posixPermissions] as? NSNumber)?.uint16Value ?? (e.isDirectory ? 0o755 : 0o644)
                if e.isDirectory {
                    try writer.addDirectory(path: e.archivePath, modDate: mod, permissions: perms)
                } else if let u = e.fileURL {
                    let data = (try? Data(contentsOf: u)) ?? Data()
                    try writer.addFile(path: e.archivePath, data: data, modDate: mod, permissions: perms)
                    done += sizes[e.archivePath] ?? 0
                    progress(totalBytes > 0 ? Double(done) / Double(totalBytes) : 1.0)
                }
            }
            try writer.finish()
        } catch {
            try? fm.removeItem(at: destURL)   // 失败/取消时清理半成品
            throw error
        }
        progress(1.0)
        return destURL
    }

    // MARK: - 编码自动检测

    /// 打开压缩包（只读）。失败返回 nil。
    private func openArchive(_ url: URL) -> Archive? {
        try? Archive(url: url, accessMode: .read, pathEncoding: nil)
    }

    func detectEncoding(_ url: URL) -> DetectionResult {
        guard let archive = openArchive(url) else { return DetectionResult(option: .utf8, label: "UTF-8", confidence: "无法识别") }
        let entries = Array(archive)
        guard !entries.isEmpty else { return DetectionResult(option: .utf8, label: "UTF-8", confidence: "空包") }

        // 是否含非 ASCII 名字；以及 UTF-8 是否可无损解码
        var utf8OK = true
        var hasNonASCII = false
        for e in entries {
            let u = e.path(using: .utf8)
            let fallback = e.path            // 默认（无标志位时按 CP437）
            if u.isEmpty && !fallback.isEmpty { utf8OK = false }
            if !u.isEmpty, u.unicodeScalars.contains(where: { $0.value > 0x7F }) { hasNonASCII = true }
            if fallback.unicodeScalars.contains(where: { $0.value > 0x7F }) { hasNonASCII = true }
        }
        if !hasNonASCII { return DetectionResult(option: .utf8, label: "ASCII / UTF-8", confidence: "自动识别") }
        if utf8OK { return DetectionResult(option: .utf8, label: "UTF-8", confidence: "自动识别") }

        // 传统编码打分
        let candidates: [(String.Encoding, EncodingOption, String)] = [
            (.liteZipGB18030, .windows, "GBK（简体中文）"),
            (.liteZipBig5, .big5, "Big5（繁体中文）"),
            (.liteZipShiftJIS, .shiftJIS, "Shift-JIS（日文）"),
            (.liteZipEUCKR, .eucKR, "EUC-KR（韩文）")
        ]
        var best = candidates[0]
        var bestScore = Int.min
        for c in candidates {
            let s = score(entries, encoding: c.0)
            if s > bestScore { bestScore = s; best = c }
        }
        return DetectionResult(option: best.1, label: best.2, confidence: "自动识别")
    }

    private func score(_ entries: [Entry], encoding: String.Encoding) -> Int {
        var s = 0
        for e in entries {
            let p = e.path(using: encoding)
            if p.isEmpty { s -= 1000; continue }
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

    // MARK: - 解压预览

    /// 逐条解码文件名。带 UTF-8 标志位的条目优先按 UTF-8 解码，
    /// 其余按检测出的传统编码解码——这样同一压缩包内混合编码（如 GBK + 少数回退 UTF-8 的条目）也不会出现乱码或丢条目。
    private func decodedPath(_ e: Entry, using enc: String.Encoding) -> String {
        let utf8 = e.path(using: .utf8)
        if !utf8.isEmpty, e.path == utf8 { return utf8 }   // 置了 UTF-8 标志位，或纯 ASCII
        let legacy = e.path(using: enc)
        if !legacy.isEmpty { return legacy }
        return utf8.isEmpty ? e.path : utf8
    }

    func preview(_ url: URL, encodingOption: EncodingOption) throws -> (entries: [ExtractEntry], detection: DetectionResult) {
        guard let archive = openArchive(url) else { throw EngineError.unreadable }
        let (enc, det) = resolveEncoding(url, option: encodingOption)
        var list: [ExtractEntry] = []
        for e in archive {
            let fixed = decodedPath(e, using: enc)
            if fixed.isEmpty { continue }
            let garbled = e.path(using: .isoLatin1)   // 经典乱码样式，用于"修复前"对照
            let isDir = e.type == .directory
            list.append(ExtractEntry(garbledPath: garbled,
                                     fixedPath: fixed,
                                     isDirectory: isDir,
                                     byteSize: e.uncompressedSize,
                                     isJunk: Self.isJunkPath(fixed)))
        }
        return (list, det)
    }

    // MARK: - 解压

    func extract(_ url: URL,
                 to destDir: URL,
                 encodingOption: EncodingOption,
                 excludeJunk: Bool,
                 conflict: ConflictPolicy,
                 progress: @escaping (Double) -> Void,
                 isCancelled: @escaping () -> Bool) throws -> URL {
        guard let archive = openArchive(url) else { throw EngineError.unreadable }
        let (enc, _) = resolveEncoding(url, option: encodingOption)
        let fm = FileManager.default
        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)

        let all = Array(archive)
        let targets = all.filter { e in
            let p = decodedPath(e, using: enc)
            if p.isEmpty { return false }
            if excludeJunk && Self.isJunkPath(p) { return false }
            return true
        }
        let totalBytes = targets.reduce(UInt64(0)) { $0 + $1.uncompressedSize }
        var done: UInt64 = 0

        for e in targets {
            if isCancelled() { throw EngineError.cancelled }
            let rel = decodedPath(e, using: enc)
            var dest = destDir.appendingPathComponent(rel)
            if e.type == .directory {
                try? fm.createDirectory(at: dest, withIntermediateDirectories: true)
                done += e.uncompressedSize
                progress(totalBytes > 0 ? Double(done) / Double(totalBytes) : 1.0)
                continue
            }
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fm.fileExists(atPath: dest.path) {
                switch conflict {
                case .skip:
                    done += e.uncompressedSize
                    progress(totalBytes > 0 ? Double(done) / Double(totalBytes) : 1.0)
                    continue
                case .overwrite:
                    try? fm.removeItem(at: dest)
                case .rename:
                    dest = Self.uniqueURL(for: dest)
                }
            }
            _ = try archive.extract(e, to: dest)
            done += e.uncompressedSize
            progress(totalBytes > 0 ? Double(done) / Double(totalBytes) : 1.0)
        }
        progress(1.0)
        return destDir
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
