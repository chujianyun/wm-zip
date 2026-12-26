import Foundation
import Darwin

// MARK: - 线程安全取消令牌

/// 跨线程安全共享的任务取消标志，替代非同步裸 Bool。
final class CancellationToken {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    func reset() {
        lock.lock()
        cancelled = false
        lock.unlock()
    }
}

// MARK: - 崩溃/强杀残留登记与启动自清理

/// 持久化登记的一条同目录隐藏暂存会话记录。
struct StagingRecord: Codable, Equatable {
    let id: String
    let stagingDirPath: String
    let targetDirPath: String
    let pid: Int32
    let processStartTime: TimeInterval?
    let createdAt: TimeInterval
}

/// 暂存目录元数据登记簿：负责原子持久化登记并在下次启动时通过三道防误删锁清理孤儿临时目录。
final class StagingRegistry {
    static let shared = StagingRegistry()

    private static let orphanExpireDays: TimeInterval = 30 * 24 * 3600
    private let queue = DispatchQueue(label: "com.wuming.litezip.staging-registry")
    let registryFileURL: URL

    init(registryFileURL: URL? = nil) {
        if let registryFileURL {
            self.registryFileURL = registryFileURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
            self.registryFileURL = appSupport
                .appendingPathComponent("com.wuming.litezip", isDirectory: true)
                .appendingPathComponent("staging-registry.json")
        }
    }

    func register(_ record: StagingRecord) {
        queue.sync {
            var records = loadUnsafe()
            records.removeAll { $0.id == record.id }
            records.append(record)
            saveUnsafe(records)
        }
    }

    func unregister(id: String) {
        queue.sync {
            var records = loadUnsafe()
            let before = records.count
            records.removeAll { $0.id == id }
            if records.count != before {
                saveUnsafe(records)
            }
        }
    }

    func allRecords() -> [StagingRecord] {
        queue.sync { loadUnsafe() }
    }

    /// 清理已退出进程遗留的孤儿暂存目录。
    /// 防误删三道锁：
    /// 1) 严格校验目录名匹配 `.wmzip-tmp-<UUID>` 且位于登记的父目录下（不跟随符号链接）；
    /// 2) 校验 PID：当前进程 PID 跳过；存活且未复用的其他进程跳过；
    /// 3) 外接卷未挂载保护：目标父目录不存在时保留记录（超过 30 天自动过期），待卷重新挂载后清理。
    @discardableResult
    func cleanupOrphans(now: Date = Date()) -> Int {
        queue.sync {
            let fm = FileManager.default
            let records = loadUnsafe()
            guard !records.isEmpty else { return 0 }

            var remaining: [StagingRecord] = []
            var cleanedCount = 0
            let currentPID = getpid()

            for record in records {
                let stagingURL = URL(fileURLWithPath: record.stagingDirPath).standardizedFileURL
                let targetURL = URL(fileURLWithPath: record.targetDirPath).standardizedFileURL

                // 锁 1：严格前缀 + UUID 格式校验，防止外部篡改登记文件导致误删任意目录
                guard AtomicStagingSession.isExactStagingDirectoryName(stagingURL.lastPathComponent),
                      stagingURL.deletingLastPathComponent().standardizedFileURL.path == targetURL.path else {
                    // 非法记录直接剔除，绝不触碰文件系统
                    continue
                }

                // 锁 2：存活进程保护
                if record.pid == currentPID {
                    remaining.append(record)
                    continue
                }
                if Self.isProcessAlive(pid: record.pid, expectedStartTime: record.processStartTime) {
                    remaining.append(record)
                    continue
                }

                // 锁 3：外接卷未挂载保护
                var targetIsDir: ObjCBool = false
                if !fm.fileExists(atPath: targetURL.path, isDirectory: &targetIsDir) {
                    if now.timeIntervalSince1970 - record.createdAt < Self.orphanExpireDays {
                        remaining.append(record)
                    }
                    continue
                }

                var isDir: ObjCBool = false
                if fm.fileExists(atPath: stagingURL.path, isDirectory: &isDir) {
                    // 仅删除普通目录，拒绝误删符号链接
                    let attrs = try? fm.attributesOfItem(atPath: stagingURL.path)
                    let fileType = attrs?[.type] as? FileAttributeType
                    if isDir.boolValue && fileType == .typeDirectory {
                        if (try? fm.removeItem(at: stagingURL)) != nil {
                            cleanedCount += 1
                        } else {
                            // 删除失败（如暂时无权限），保留记录待下次尝试
                            remaining.append(record)
                        }
                    }
                }
            }

            if remaining != records {
                saveUnsafe(remaining)
            }
            return cleanedCount
        }
    }

    // MARK: - 进程存活探测（含 PID 复用防护）

    static func currentProcessStartTime() -> TimeInterval? {
        processStartTime(for: getpid())
    }

    private static func processStartTime(for pid: Int32) -> TimeInterval? {
        var info = proc_bsdinfo()
        let size = MemoryLayout<proc_bsdinfo>.stride
        let ret = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(size))
        guard ret == size else { return nil }
        return TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1_000_000.0
    }

    static func isProcessAlive(pid: Int32, expectedStartTime: TimeInterval?) -> Bool {
        guard pid > 0 else { return false }
        let res = kill(pid, 0)
        if res != 0 && errno == ESRCH {
            return false
        }
        // res == 0 或 EPERM 表示该 PID 当前存在；若记录了启动时间戳，校验是否被新进程复用
        if let expected = expectedStartTime, let actual = processStartTime(for: pid) {
            if abs(actual - expected) > 2.0 {
                return false
            }
        }
        return true
    }

    // MARK: - 持久化读写

    private func loadUnsafe() -> [StagingRecord] {
        guard let data = try? Data(contentsOf: registryFileURL),
              let decoded = try? JSONDecoder().decode([StagingRecord].self, from: data) else {
            return []
        }
        return decoded
    }

    private func saveUnsafe(_ records: [StagingRecord]) {
        let fm = FileManager.default
        let dir = registryFileURL.deletingLastPathComponent()
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if records.isEmpty {
            try? fm.removeItem(at: registryFileURL)
            return
        }
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: registryFileURL, options: .atomic)
        }
    }
}

// MARK: - 同目录隐藏暂存 + 内核级原子排他发布

/// 方案二核心：在目标目录同层级创建隐藏临时目录 `.wmzip-tmp-<UUID>/`，
/// 写入内部非 `.zip` 暂存文件，校验完毕后通过 `renamex_np(RENAME_EXCL)` 原子排他移出并自动顺延防覆盖。
final class AtomicStagingSession {
    static let tempDirPrefix = ".wmzip-tmp-"

    enum StagingError: LocalizedError {
        case destinationNotWritable(String)
        case commitFailed(String)
        case exhaustedUniqueNames(String)
        case integrityCheckFailed(String)

        var errorDescription: String? {
            switch self {
            case .destinationNotWritable(let path):
                return "目标目录没有写入权限，请更换保存位置：\(path)"
            case .commitFailed(let detail):
                return "无法安全落盘压缩包：\(detail)"
            case .exhaustedUniqueNames(let name):
                return "目标目录同名压缩包过多，无法生成可用文件名：\(name)"
            case .integrityCheckFailed(let detail):
                return "压缩包落盘前校验未通过，已中止发布：\(detail)"
            }
        }
    }

    struct StagedOutput {
        let stagedURL: URL
        /// 包含点号的扩展名，如 `.zip`、`.z01`
        let fileExtensionWithDot: String
    }

    struct CommitResult {
        let finalURL: URL
        let desiredFileName: String
        let renamedDueToConflict: Bool
    }

    let id: UUID
    let canonicalDestDir: URL
    let stagingDirURL: URL
    private let registry: StagingRegistry
    private var committed = false
    private var aborted = false

    /// 识别任意 `.wmzip-tmp-*` 暂存目录名（用于遍历扫描时无条件排除，防自包含）。
    static func isStagingDirectoryName(_ name: String) -> Bool {
        name.hasPrefix(tempDirPrefix)
    }

    /// 严格校验 `.wmzip-tmp-<UUID>` 完整格式（用于孤儿清理防误删）。
    static func isExactStagingDirectoryName(_ name: String) -> Bool {
        guard name.hasPrefix(tempDirPrefix) else { return false }
        let suffix = String(name.dropFirst(tempDirPrefix.count))
        return UUID(uuidString: suffix) != nil
    }

    init(destinationDirectory: URL, registry: StagingRegistry = .shared) throws {
        let fm = FileManager.default
        let resolvedDest = Self.canonicalizeDestination(destinationDirectory)

        do {
            try fm.createDirectory(at: resolvedDest, withIntermediateDirectories: true)
        } catch {
            throw Self.mapWritePermissionError(error, path: resolvedDest.path)
        }

        // 目录可能刚被创建，再次解析符号链接确保同卷
        let finalDest = resolvedDest.resolvingSymlinksInPath().standardizedFileURL
        let sessionID = UUID()
        let tempDir = finalDest.appendingPathComponent("\(Self.tempDirPrefix)\(sessionID.uuidString)", isDirectory: true)

        do {
            try fm.createDirectory(at: tempDir, withIntermediateDirectories: false)
        } catch {
            throw Self.mapWritePermissionError(error, path: finalDest.path)
        }

        self.id = sessionID
        self.canonicalDestDir = finalDest
        self.stagingDirURL = tempDir
        self.registry = registry

        let record = StagingRecord(
            id: sessionID.uuidString,
            stagingDirPath: tempDir.path,
            targetDirPath: finalDest.path,
            pid: getpid(),
            processStartTime: StagingRegistry.currentProcessStartTime(),
            createdAt: Date().timeIntervalSince1970
        )

        // 写入本地 .meta.json（失败不影响主流程，仅作排障与双重标记）
        if let metaData = try? JSONEncoder().encode(record) {
            try? metaData.write(to: tempDir.appendingPathComponent(".meta.json"), options: .atomic)
        }
        registry.register(record)
    }

    deinit {
        if !committed && !aborted {
            abort()
        }
    }

    /// 返回隐藏暂存目录内的临时文件路径（默认非 `.zip` 后缀，防云盘提前扫描与 ⌘⇧. 误打开）。
    func stagedFileURL(name: String = "payload.part") -> URL {
        stagingDirURL.appendingPathComponent(name)
    }

    /// 校验单个 ZIP 暂存文件完整性（大小一致、至少 22 字节、末尾 EOCD 签名合法）。
    static func verifyZipPayload(at url: URL, expectedByteSize: UInt64) throws {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let actualSize = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        guard actualSize >= 22, actualSize == expectedByteSize else {
            throw StagingError.integrityCheckFailed("实际大小 \(actualSize) 字节与写入预期 \(expectedByteSize) 字节不符")
        }
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        try fh.seek(toOffset: actualSize - 22)
        let tail = try fh.read(upToCount: 4) ?? Data()
        let expectedSig = Data([0x50, 0x4B, 0x05, 0x06]) // 0x06054b50 little-endian
        guard tail == expectedSig else {
            throw StagingError.integrityCheckFailed("未检测到合法的 ZIP 结束目录签名（EOCD）")
        }
    }

    /// 提交单个暂存产物至目标目录（自动顺延防覆盖）。
    func commitSingle(stagedFileURL: URL, desiredStem: String, fileExtension: String = "zip") throws -> CommitResult {
        let dotExt = fileExtension.hasPrefix(".") ? fileExtension : "." + fileExtension
        let results = try commitGroup(
            stagedOutputs: [StagedOutput(stagedURL: stagedFileURL, fileExtensionWithDot: dotExt)],
            desiredStem: desiredStem
        )
        guard let first = results.first else {
            throw StagingError.commitFailed("未找到待提交产物")
        }
        return first
    }

    /// 成组提交暂存产物（兼容单 `.zip` 与未来扩展分卷如 `.z01` + `.zip`，保证整组编号一致且原子防覆盖）。
    func commitGroup(stagedOutputs: [StagedOutput], desiredStem: String) throws -> [CommitResult] {
        guard !stagedOutputs.isEmpty else {
            throw StagingError.commitFailed("没有待发布的压缩产物")
        }
        let cleanStem = Self.sanitizeArchiveStem(desiredStem)
        let maxAttempts = 10_000

        for attempt in 1...maxAttempts {
            let candidateStem = attempt == 1 ? cleanStem : "\(cleanStem) \(attempt)"
            var movedPairs: [(staged: URL, target: URL, desiredName: String)] = []
            var hitConflict = false

            for output in stagedOutputs {
                let desiredName = cleanStem + output.fileExtensionWithDot
                let finalName = candidateStem + output.fileExtensionWithDot
                let targetURL = canonicalDestDir.appendingPathComponent(finalName)

                let outcome = try Self.atomicMoveExclusive(
                    from: output.stagedURL,
                    to: targetURL,
                    destinationDir: canonicalDestDir
                )
                switch outcome {
                case .moved:
                    movedPairs.append((staged: output.stagedURL, target: targetURL, desiredName: desiredName))
                case .alreadyExists:
                    hitConflict = true
                }
                if hitConflict { break }
            }

            if hitConflict {
                // 分卷组中某个后缀发生冲突时，回滚本轮已移出项，递增编号重试
                for pair in movedPairs.reversed() {
                    try? FileManager.default.moveItem(at: pair.target, to: pair.staged)
                }
                continue
            }

            // 全部产物已原子发布，立即清理隐藏目录并摘除登记
            committed = true
            try? FileManager.default.removeItem(at: stagingDirURL)
            registry.unregister(id: id.uuidString)

            return movedPairs.map { pair in
                CommitResult(
                    finalURL: pair.target,
                    desiredFileName: pair.desiredName,
                    renamedDueToConflict: pair.target.lastPathComponent != pair.desiredName
                )
            }
        }

        throw StagingError.exhaustedUniqueNames(cleanStem)
    }

    /// 原子提交暂存目录（用于解压产出的文件夹或单文件）：目标重名自动顺延（如 `合同` → `合同 2`），绝不覆盖或混写。
    func commitDirectory(stagedItemURL: URL, desiredName: String) throws -> CommitResult {
        let cleanName = Self.sanitizeOutputName(desiredName)
        let maxAttempts = 10_000
        var isDirFlag: ObjCBool = false
        let isDir = FileManager.default.fileExists(atPath: stagedItemURL.path, isDirectory: &isDirFlag) && isDirFlag.boolValue

        for attempt in 1...maxAttempts {
            let finalName: String
            if attempt == 1 {
                finalName = cleanName
            } else if !isDir {
                let ns = cleanName as NSString
                let ext = ns.pathExtension
                let stem = ns.deletingPathExtension
                finalName = ext.isEmpty ? "\(cleanName) \(attempt)" : "\(stem) \(attempt).\(ext)"
            } else {
                finalName = "\(cleanName) \(attempt)"
            }
            let targetURL = canonicalDestDir.appendingPathComponent(finalName, isDirectory: isDir)
            let outcome = try Self.atomicMoveExclusive(
                from: stagedItemURL,
                to: targetURL,
                destinationDir: canonicalDestDir,
                isDirectory: isDir
            )
            switch outcome {
            case .moved:
                committed = true
                try? FileManager.default.removeItem(at: stagingDirURL)
                registry.unregister(id: id.uuidString)
                return CommitResult(
                    finalURL: targetURL,
                    desiredFileName: cleanName,
                    renamedDueToConflict: targetURL.lastPathComponent != cleanName
                )
            case .alreadyExists:
                continue
            }
        }
        throw StagingError.exhaustedUniqueNames(cleanName)
    }

    /// 取消或失败时即时清理整个隐藏暂存目录并摘除元数据登记。
    func abort() {
        guard !committed, !aborted else { return }
        aborted = true
        try? FileManager.default.removeItem(at: stagingDirURL)
        registry.unregister(id: id.uuidString)
    }

    // MARK: - 内核级排他移动与文件系统降级链

    private enum MoveOutcome {
        case moved
        case alreadyExists
    }

    private static func atomicMoveExclusive(from srcURL: URL, to dstURL: URL, destinationDir: URL, isDirectory: Bool = false) throws -> MoveOutcome {
        let fm = FileManager.default
        let srcFS = fm.fileSystemRepresentation(withPath: srcURL.path)
        let dstFS = fm.fileSystemRepresentation(withPath: dstURL.path)

        // 1) 首选 Darwin 原生 renamex_np(..., RENAME_EXCL)：APFS / HFS+ 内核级原子排他重命名
        if renamex_np(srcFS, dstFS, UInt32(RENAME_EXCL)) == 0 {
            return .moved
        }
        let firstErr = errno
        if firstErr == EEXIST {
            return .alreadyExists
        }

        // 2) 若卷不支持 RENAME_EXCL（部分 SMB / NFS / exFAT / FUSE），普通文件尝试硬链接 link + unlink；目录直接降级 Cocoa 移动
        if firstErr == ENOTSUP || firstErr == EINVAL || firstErr == ENOSYS {
            if isDirectory {
                return try fallbackCocoaMove(from: srcURL, to: dstURL)
            }
            if link(srcFS, dstFS) == 0 {
                _ = unlink(srcFS)
                return .moved
            }
            let linkErr = errno
            if linkErr == EEXIST {
                return .alreadyExists
            }
            // 3) exFAT/FAT32 等不支持硬链接时，降级至 FileManager.moveItem（遇已存在报错不覆盖）
            if linkErr == ENOTSUP || linkErr == EINVAL || linkErr == EPERM || linkErr == ENOSYS {
                return try fallbackCocoaMove(from: srcURL, to: dstURL)
            }
            throw StagingError.commitFailed(String(cString: strerror(linkErr)))
        }

        // 4) 极端跨文件系统（EXDEV）兜底：流式复制到目标目录同卷隐藏文件，再执行排他重命名
        if firstErr == EXDEV {
            let sibling = destinationDir.appendingPathComponent(".wmzip-xdev-\(UUID().uuidString).part")
            defer { try? fm.removeItem(at: sibling) }
            try fm.copyItem(at: srcURL, to: sibling)
            let sibFS = fm.fileSystemRepresentation(withPath: sibling.path)
            if renamex_np(sibFS, dstFS, UInt32(RENAME_EXCL)) == 0 {
                try? fm.removeItem(at: srcURL)
                return .moved
            }
            let xErr = errno
            if xErr == EEXIST {
                return .alreadyExists
            }
            if xErr == ENOTSUP || xErr == EINVAL || xErr == ENOSYS {
                let outcome = try fallbackCocoaMove(from: sibling, to: dstURL)
                if case .moved = outcome {
                    try? fm.removeItem(at: srcURL)
                }
                return outcome
            }
            throw StagingError.commitFailed(String(cString: strerror(xErr)))
        }

        throw StagingError.commitFailed(String(cString: strerror(firstErr)))
    }

    private static func fallbackCocoaMove(from srcURL: URL, to dstURL: URL) throws -> MoveOutcome {
        let fm = FileManager.default
        if fm.fileExists(atPath: dstURL.path) {
            return .alreadyExists
        }
        do {
            try fm.moveItem(at: srcURL, to: dstURL)
            return .moved
        } catch let err as NSError {
            if err.domain == NSCocoaErrorDomain && err.code == NSFileWriteFileExistsError {
                return .alreadyExists
            }
            if err.domain == NSPOSIXErrorDomain && err.code == Int(EEXIST) {
                return .alreadyExists
            }
            throw StagingError.commitFailed(err.localizedDescription)
        }
    }

    // MARK: - 路径与文件名清洗工具

    private static func canonicalizeDestination(_ url: URL) -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            return url.resolvingSymlinksInPath().standardizedFileURL
        }
        // 目标目录尚不存在时，向上解析最近存在的祖先目录的符号链接
        var pending: [String] = []
        var cursor = url.standardizedFileURL
        while !fm.fileExists(atPath: cursor.path) {
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            pending.append(cursor.lastPathComponent)
            cursor = parent
        }
        var resolved = cursor.resolvingSymlinksInPath().standardizedFileURL
        for comp in pending.reversed() {
            resolved.appendPathComponent(comp, isDirectory: true)
        }
        return resolved.standardizedFileURL
    }

    static func sanitizeOutputName(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedScalars = s.unicodeScalars.map { scalar -> Character in
            if scalar == "/" || scalar == "\\" || scalar == ":" || scalar.value < 0x20 {
                return "-"
            }
            return Character(scalar)
        }
        s = String(cleanedScalars).trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix(".") {
            s.removeFirst()
        }
        if s.isEmpty {
            s = "解压输出"
        }
        if s.utf8.count > 200 {
            var trimmed = ""
            var byteCount = 0
            for ch in s {
                let len = String(ch).utf8.count
                if byteCount + len > 200 { break }
                trimmed.append(ch)
                byteCount += len
            }
            s = trimmed.isEmpty ? "解压输出" : trimmed
        }
        return s
    }

    static func sanitizeArchiveStem(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasSuffix(".zip") {
            s = String(s.dropLast(4))
        }
        // 清洗非法路径字符与控制字符
        let cleanedScalars = s.unicodeScalars.map { scalar -> Character in
            if scalar == "/" || scalar == "\\" || scalar == ":" || scalar.value < 0x20 {
                return "-"
            }
            return Character(scalar)
        }
        s = String(cleanedScalars).trimmingCharacters(in: .whitespacesAndNewlines)
        // 防止以点开头导致用户成品变成隐藏文件
        while s.hasPrefix(".") {
            s.removeFirst()
        }
        if s.isEmpty {
            s = "归档"
        }
        // 截断至 <= 200 UTF-8 字节，为 " 9999.zip" 预留空间，避免超过 255 字节文件系统上限
        if s.utf8.count > 200 {
            var trimmed = ""
            var byteCount = 0
            for ch in s {
                let len = String(ch).utf8.count
                if byteCount + len > 200 { break }
                trimmed.append(ch)
                byteCount += len
            }
            s = trimmed.isEmpty ? "归档" : trimmed
        }
        return s
    }

    private static func mapWritePermissionError(_ error: Error, path: String) -> Error {
        let nsErr = error as NSError
        if (nsErr.domain == NSCocoaErrorDomain &&
            (nsErr.code == NSFileWriteNoPermissionError || nsErr.code == NSFileWriteVolumeReadOnlyError)) ||
           (nsErr.domain == NSPOSIXErrorDomain &&
            (nsErr.code == Int(EACCES) || nsErr.code == Int(EROFS) || nsErr.code == Int(EPERM))) {
            return StagingError.destinationNotWritable(path.displayPath)
        }
        if let underlying = nsErr.userInfo[NSUnderlyingErrorKey] as? NSError,
           underlying.domain == NSPOSIXErrorDomain &&
           (underlying.code == Int(EACCES) || underlying.code == Int(EROFS) || underlying.code == Int(EPERM)) {
            return StagingError.destinationNotWritable(path.displayPath)
        }
        return error
    }
}
