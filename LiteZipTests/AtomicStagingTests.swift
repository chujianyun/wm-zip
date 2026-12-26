import XCTest
import ZIPFoundation
@testable import LiteZip

/// TDD 单元测试套件：验证轻压（LiteZip）方案二（同目录隐藏临时目录 + 原子移出）的 6 大核心契约。
final class AtomicStagingTests: XCTestCase {
    private var sandboxDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("litezip-tdd-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        sandboxDir = base.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        if let sandboxDir {
            // 恢复只读测试目录的权限以便彻底清理
            if let enumerator = FileManager.default.enumerator(at: sandboxDir, includingPropertiesForKeys: nil) {
                for case let url as URL in enumerator {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                }
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sandboxDir.path)
            try? FileManager.default.removeItem(at: sandboxDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    private func makeSourceFiles(count: Int, bytesPerFile: Int, in dir: URL) throws -> [CompressItem] {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var items: [CompressItem] = []
        let pattern = Data((0..<4096).map { UInt8(($0 * 37 + 13) & 0xFF) })
        for i in 0..<count {
            let fileURL = dir.appendingPathComponent("测试文档_\(i).bin")
            var payload = Data(capacity: bytesPerFile)
            while payload.count < bytesPerFile {
                let remain = min(pattern.count, bytesPerFile - payload.count)
                payload.append(pattern.prefix(remain))
            }
            try payload.write(to: fileURL)
            items.append(CompressItem(
                id: UUID(),
                url: fileURL,
                isDirectory: false,
                byteSize: Int64(payload.count),
                isJunk: false
            ))
        }
        return items
    }

    private func visibleZipFiles(in dir: URL) throws -> [URL] {
        let entries = try FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        return entries.filter { $0.pathExtension.lowercased() == "zip" }
    }

    private func stagingTempDirs(in dir: URL) throws -> [URL] {
        let entries = try FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: nil,
            options: []
        )
        return entries.filter { $0.lastPathComponent.hasPrefix(".wmzip-tmp-") }
    }

    private func verifyArchiveReadableAndMatches(_ archiveURL: URL, expectedFiles: [String: Data]) throws {
        let archive = try Archive(url: archiveURL, accessMode: .read, pathEncoding: nil)
        var extracted: [String: Data] = [:]
        for entry in archive where entry.type == .file {
            var data = Data()
            _ = try archive.extract(entry) { chunk in
                data.append(chunk)
            }
            extracted[entry.path] = data
        }
        XCTAssertEqual(extracted.count, expectedFiles.count, "归档内文件数量应完全一致")
        for (name, expectedData) in expectedFiles {
            XCTAssertEqual(extracted[name], expectedData, "文件 \(name) 解压后字节与 CRC 应完全一致")
        }
    }

    // MARK: - 用例 1：压缩进行中目标目录顶层不可见半成品 .zip，完成后原子现身并校验通过

    func testCase1_ArchiveHiddenDuringCompressionAndAtomicallyVisibleAfterCommit() throws {
        let srcDir = sandboxDir.appendingPathComponent("src1", isDirectory: true)
        let destDir = sandboxDir.appendingPathComponent("dest1", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let items = try makeSourceFiles(count: 6, bytesPerFile: 512 * 1024, in: srcDir)
        var expected: [String: Data] = [:]
        for item in items {
            expected[item.name] = try Data(contentsOf: item.url)
        }

        var sawMidProgress = false
        var exposedZipNamesDuringProgress: [String] = []
        var sawHiddenStagingDirDuringProgress = false

        let outputURL = try ZipEngine.shared.compress(
            items: items,
            to: destDir,
            archiveName: "交付资料",
            encodingOption: .auto,
            excludeJunk: true,
            level: .standard,
            progress: { p, _ in
                if p > 0.0 && p < 1.0 {
                    sawMidProgress = true
                    let visible = (try? self.visibleZipFiles(in: destDir)) ?? []
                    if !visible.isEmpty {
                        exposedZipNamesDuringProgress.append(contentsOf: visible.map(\.lastPathComponent))
                    }
                    let hidden = (try? self.stagingTempDirs(in: destDir)) ?? []
                    if !hidden.isEmpty {
                        sawHiddenStagingDirDuringProgress = true
                    }
                }
            },
            isCancelled: { false }
        )

        XCTAssertTrue(sawMidProgress, "测试应观察到压缩中途进度回调")
        XCTAssertTrue(
            exposedZipNamesDuringProgress.isEmpty,
            "压缩进行中目标目录绝不能提前暴露未完成的 .zip，实际暴露了：\(Set(exposedZipNamesDuringProgress))"
        )
        XCTAssertTrue(
            sawHiddenStagingDirDuringProgress,
            "压缩进行中应在目标目录同层级使用 .wmzip-tmp-* 隐藏临时目录承载写入"
        )
        XCTAssertEqual(outputURL.lastPathComponent, "交付资料.zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outputURL.path))
        XCTAssertTrue(try stagingTempDirs(in: destDir).isEmpty, "完成后隐藏临时目录应已清理")
        try verifyArchiveReadableAndMatches(outputURL, expectedFiles: expected)
    }

    // MARK: - 用例 2：压缩中途目标目录新增同名文件时不覆盖，自动顺延编号

    func testCase2_MidwaySameNameConflictNeverOverwritesAndAutoRenames() throws {
        let srcDir = sandboxDir.appendingPathComponent("src2", isDirectory: true)
        let destDir = sandboxDir.appendingPathComponent("dest2", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let items = try makeSourceFiles(count: 6, bytesPerFile: 512 * 1024, in: srcDir)
        let sentinelData = Data("USER_ORIGINAL_IMPORTANT_ARCHIVE".utf8)
        let conflictingURL = destDir.appendingPathComponent("archive.zip")
        var injected = false

        let outputURL = try ZipEngine.shared.compress(
            items: items,
            to: destDir,
            archiveName: "archive",
            encodingOption: .auto,
            excludeJunk: true,
            level: .standard,
            progress: { p, _ in
                if !injected && p >= 0.25 && p < 0.99 {
                    injected = true
                    // 模拟用户在压缩中途向目标目录放入了同名 archive.zip
                    try? sentinelData.write(to: conflictingURL, options: .atomic)
                }
            },
            isCancelled: { false }
        )

        XCTAssertTrue(injected, "应在中途成功注入同名冲突文件")
        XCTAssertEqual(
            try Data(contentsOf: conflictingURL),
            sentinelData,
            "目标目录原有的同名文件绝不能被覆盖或破坏"
        )
        XCTAssertEqual(outputURL.lastPathComponent, "archive 2.zip", "发生重名冲突时应自动顺延为 archive 2.zip")
        _ = try Archive(url: outputURL, accessMode: .read, pathEncoding: nil)
        XCTAssertTrue(try stagingTempDirs(in: destDir).isEmpty)
    }

    // MARK: - 用例 3：中途取消即时清理无残留

    func testCase3_CancelMidwayCleansAllStagingArtifactsWithoutResidue() throws {
        let srcDir = sandboxDir.appendingPathComponent("src3", isDirectory: true)
        let destDir = sandboxDir.appendingPathComponent("dest3", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let items = try makeSourceFiles(count: 8, bytesPerFile: 512 * 1024, in: srcDir)
        var shouldCancel = false
        var sawStagingDuringRun = false

        XCTAssertThrowsError(
            try ZipEngine.shared.compress(
                items: items,
                to: destDir,
                archiveName: "cancel_test",
                encodingOption: .auto,
                excludeJunk: true,
                level: .standard,
                progress: { p, _ in
                    if p > 0.0 {
                        if !((try? self.stagingTempDirs(in: destDir)) ?? []).isEmpty {
                            sawStagingDuringRun = true
                        }
                    }
                    if p >= 0.2 {
                        shouldCancel = true
                    }
                },
                isCancelled: { shouldCancel }
            )
        ) { error in
            if case ZipEngine.EngineError.cancelled = error {
                // expected
            } else {
                XCTFail("期望抛出 EngineError.cancelled，实际为：\(error)")
            }
        }

        XCTAssertTrue(sawStagingDuringRun, "取消前应处于隐藏临时目录写入状态")
        XCTAssertTrue(try visibleZipFiles(in: destDir).isEmpty, "取消后目标目录不应存在任何 .zip")
        XCTAssertTrue(try stagingTempDirs(in: destDir).isEmpty, "取消后隐藏临时目录必须即时清理")
    }

    // MARK: - 用例 4：只读目录前置立判失败 & 中途读取失败即时清理零残留

    func testCase4_ReadOnlyDestinationFailsFastAndMidReadFailureLeavesNoResidue() throws {
        // 4A: 只读目标目录前置失败（不进入文件压缩进度）
        let srcDir = sandboxDir.appendingPathComponent("src4", isDirectory: true)
        let readOnlyDest = sandboxDir.appendingPathComponent("readonly_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: readOnlyDest, withIntermediateDirectories: true)
        let items = try makeSourceFiles(count: 3, bytesPerFile: 256 * 1024, in: srcDir)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: readOnlyDest.path)

        var progressCallsOnReadOnly = 0
        XCTAssertThrowsError(
            try ZipEngine.shared.compress(
                items: items,
                to: readOnlyDest,
                archiveName: "ro_test",
                encodingOption: .auto,
                excludeJunk: true,
                level: .standard,
                progress: { _, _ in progressCallsOnReadOnly += 1 },
                isCancelled: { false }
            )
        )
        XCTAssertEqual(progressCallsOnReadOnly, 0, "只读目录应在前置校验阶段立即失败，不应开始遍历压缩")

        // 4B: 中途源文件被删/不可读时立即清理临时目录零残留
        let dest4B = sandboxDir.appendingPathComponent("dest4b", isDirectory: true)
        try FileManager.default.createDirectory(at: dest4B, withIntermediateDirectories: true)
        let items4B = try makeSourceFiles(count: 4, bytesPerFile: 256 * 1024, in: sandboxDir.appendingPathComponent("src4b", isDirectory: true))
        var deletedLastSource = false

        XCTAssertThrowsError(
            try ZipEngine.shared.compress(
                items: items4B,
                to: dest4B,
                archiveName: "fail_midway",
                encodingOption: .auto,
                excludeJunk: true,
                level: .standard,
                progress: { p, _ in
                    if !deletedLastSource && p > 0.1 {
                        deletedLastSource = true
                        try? FileManager.default.removeItem(at: items4B.last!.url)
                    }
                },
                isCancelled: { false }
            )
        )
        XCTAssertTrue(try visibleZipFiles(in: dest4B).isEmpty, "中途失败后目标目录不应留存 .zip")
        XCTAssertTrue(try stagingTempDirs(in: dest4B).isEmpty, "中途失败后隐藏临时目录应即时清理")
    }

    // MARK: - 用例 5：崩溃/强杀残留启动自清理与三道防误删锁

    func testCase5_OrphanStagingDirCleanedOnLaunchAndProtectsLiveOrForeignDirs() throws {
        let destDir = sandboxDir.appendingPathComponent("dest5", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let deadID = UUID()
        let deadDir = destDir.appendingPathComponent(".wmzip-tmp-\(deadID.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: deadDir, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: deadDir.appendingPathComponent("payload.part"))

        let liveID = UUID()
        let liveDir = destDir.appendingPathComponent(".wmzip-tmp-\(liveID.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: liveDir, withIntermediateDirectories: true)
        try Data("active".utf8).write(to: liveDir.appendingPathComponent("payload.part"))

        let foreignDir = destDir.appendingPathComponent(".other-app-tmp", isDirectory: true)
        try FileManager.default.createDirectory(at: foreignDir, withIntermediateDirectories: true)

        // 写入模拟的应用登记文件，验证启动清理能识别死进程记录并保护存活 PID 与非本应用目录
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.wuming.litezip", isDirectory: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        let registryURL = appSupport.appendingPathComponent("staging-registry.json")
        let backupData = try? Data(contentsOf: registryURL)
        defer {
            if let backupData {
                try? backupData.write(to: registryURL, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: registryURL)
            }
        }

        let fakeRecords: [[String: Any]] = [
            [
                "id": deadID.uuidString,
                "stagingDirPath": deadDir.path,
                "targetDirPath": destDir.path,
                "pid": 999_999,
                "createdAt": Date().timeIntervalSince1970 - 3600
            ],
            [
                "id": liveID.uuidString,
                "stagingDirPath": liveDir.path,
                "targetDirPath": destDir.path,
                "pid": Int(getpid()),
                "createdAt": Date().timeIntervalSince1970
            ],
            [
                "id": UUID().uuidString,
                "stagingDirPath": foreignDir.path,
                "targetDirPath": destDir.path,
                "pid": 999_999,
                "createdAt": Date().timeIntervalSince1970 - 3600
            ]
        ]
        let raw = try JSONSerialization.data(withJSONObject: fakeRecords)
        try raw.write(to: registryURL, options: .atomic)

        let delegate = LiteZipAppDelegate()
        delegate.applicationDidFinishLaunching(Notification(name: NSApplication.didFinishLaunchingNotification))

        // 等待后台 .utility 队列完成启动清理
        let deadline = Date().addingTimeInterval(2.5)
        while FileManager.default.fileExists(atPath: deadDir.path) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        }

        XCTAssertFalse(FileManager.default.fileExists(atPath: deadDir.path), "已退出进程遗留的 .wmzip-tmp-* 临时目录应在启动时被自动清理")
        XCTAssertTrue(FileManager.default.fileExists(atPath: liveDir.path), "存活进程正在写入的临时目录绝不能被误删")
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignDir.path), "非 .wmzip-tmp-<UUID> 前缀的目录绝不能被误删")
    }

    // MARK: - 用例 6：同目录并发同名压缩无覆盖 & 目标目录重叠防自包含

    func testCase6_ConcurrentSameNameCompressionAndSelfInclusionGuard() throws {
        // 6A: 同目录并发执行 3 个同名压缩任务
        let srcDir = sandboxDir.appendingPathComponent("src6a", isDirectory: true)
        let destDir = sandboxDir.appendingPathComponent("dest6a", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let items = try makeSourceFiles(count: 4, bytesPerFile: 384 * 1024, in: srcDir)

        let group = DispatchGroup()
        let lock = NSLock()
        var outputs: [URL] = []
        var errors: [Error] = []

        for _ in 0..<3 {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                defer { group.leave() }
                do {
                    let url = try ZipEngine.shared.compress(
                        items: items,
                        to: destDir,
                        archiveName: "foo",
                        encodingOption: .auto,
                        excludeJunk: true,
                        level: .standard,
                        progress: { _, _ in },
                        isCancelled: { false }
                    )
                    lock.lock()
                    outputs.append(url)
                    lock.unlock()
                } catch {
                    lock.lock()
                    errors.append(error)
                    lock.unlock()
                }
            }
        }
        group.wait()

        XCTAssertTrue(errors.isEmpty, "并发同名压缩不应发生冲突失败：\(errors)")
        let names = Set(outputs.map(\.lastPathComponent))
        XCTAssertEqual(names, Set(["foo.zip", "foo 2.zip", "foo 3.zip"]), "并发同名压缩应原子顺延产出 3 个互不覆盖的归档")
        for out in outputs {
            _ = try Archive(url: out, accessMode: .read, pathEncoding: nil)
        }
        XCTAssertTrue(try stagingTempDirs(in: destDir).isEmpty)

        // 6B: 目标目录恰好位于待压缩文件夹内部（防自包含 .wmzip-tmp-*）
        let nestedRoot = sandboxDir.appendingPathComponent("SelfFolder", isDirectory: true)
        let innerDest = nestedRoot.appendingPathComponent("outputs", isDirectory: true)
        try FileManager.default.createDirectory(at: innerDest, withIntermediateDirectories: true)
        _ = try makeSourceFiles(count: 2, bytesPerFile: 128 * 1024, in: nestedRoot)

        let folderItem = CompressItem(id: UUID(), url: nestedRoot, isDirectory: true, byteSize: nil, isJunk: false)
        let nestedArchive = try ZipEngine.shared.compress(
            items: [folderItem],
            to: innerDest,
            archiveName: "self_pack",
            encodingOption: .auto,
            excludeJunk: false, // 即使关闭垃圾过滤，也必须排除 .wmzip-tmp-*
            level: .standard,
            progress: { _, _ in },
            isCancelled: { false }
        )

        let archive = try Archive(url: nestedArchive, accessMode: .read, pathEncoding: nil)
        let entryPaths = archive.map(\.path)
        XCTAssertFalse(
            entryPaths.contains { $0.contains(".wmzip-tmp-") || $0.contains("payload.part") },
            "归档内绝不能自包含 .wmzip-tmp-* 临时目录或暂存文件：\(entryPaths)"
        )
        XCTAssertTrue(try stagingTempDirs(in: innerDest).isEmpty)
    }

    // MARK: - 补充验证：多产物（分卷预留）成组原子顺延与未挂载外接卷记录保留

    func testExtra_GroupCommitRollbackOnPartialConflictAndUnmountedVolumeRetention() throws {
        let destDir = sandboxDir.appendingPathComponent("group_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        let isolatedRegistry = StagingRegistry(registryFileURL: sandboxDir.appendingPathComponent("isolated-reg.json"))

        // 模拟目标目录中 .zip 已存在，但 .z01 不存在 → 成组提交必须整组回滚并顺延为 "bundle 2.z01" & "bundle 2.zip"
        let existingZip = destDir.appendingPathComponent("bundle.zip")
        try Data("EXISTING".utf8).write(to: existingZip)

        let session = try AtomicStagingSession(destinationDirectory: destDir, registry: isolatedRegistry)
        let part1 = session.stagedFileURL(name: "p1.part")
        let part2 = session.stagedFileURL(name: "p2.part")
        try Data("PART1".utf8).write(to: part1)
        try Data("PART2".utf8).write(to: part2)

        let results = try session.commitGroup(
            stagedOutputs: [
                .init(stagedURL: part1, fileExtensionWithDot: ".z01"),
                .init(stagedURL: part2, fileExtensionWithDot: ".zip")
            ],
            desiredStem: "bundle"
        )

        XCTAssertEqual(results.map(\.finalURL.lastPathComponent), ["bundle 2.z01", "bundle 2.zip"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: destDir.appendingPathComponent("bundle.z01").path), "冲突回滚后不应残留孤立的 bundle.z01")
        XCTAssertEqual(try Data(contentsOf: existingZip), Data("EXISTING".utf8))
        XCTAssertTrue(isolatedRegistry.allRecords().isEmpty)

        // 模拟外接卷离线（目标目录当前不存在）→ 近期记录应保留待卷重新挂载后清理
        let unmountedID = UUID()
        let unmountedParent = sandboxDir.appendingPathComponent("unmounted_drive", isDirectory: true)
        let unmountedTmp = unmountedParent.appendingPathComponent(".wmzip-tmp-\(unmountedID.uuidString)", isDirectory: true)
        isolatedRegistry.register(StagingRecord(
            id: unmountedID.uuidString,
            stagingDirPath: unmountedTmp.path,
            targetDirPath: unmountedParent.path,
            pid: 999_998,
            processStartTime: nil,
            createdAt: Date().timeIntervalSince1970 - 60
        ))
        XCTAssertEqual(isolatedRegistry.cleanupOrphans(), 0)
        XCTAssertEqual(isolatedRegistry.allRecords().count, 1, "外接卷离线时应保留未过期登记记录")
    }
}
