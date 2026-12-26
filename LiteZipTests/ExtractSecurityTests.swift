import XCTest
@testable import LiteZip

/// 阶段 B 安全边界测试：Zip Slip、Symlink 逃逸、Zip Bomb（条目数与解压总字节上限）。
final class ExtractSecurityTests: XCTestCase {
    private var workDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("litezip-security-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        workDir = base.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        if let workDir {
            try? FileManager.default.removeItem(at: workDir)
        }
        try super.tearDownWithError()
    }

    func testZipSlipPathTraversalRejected() {
        let root = workDir.appendingPathComponent("root", isDirectory: true)
        let malicious = [
            "../outside.txt",
            "a/../../outside.txt",
            "/etc/passwd",
            "\\Windows\\System32\\evil.dll"
        ]
        for path in malicious {
            XCTAssertThrowsError(try ZipEngine.validatedDestination(for: path, under: root)) { err in
                if case ZipEngine.EngineError.pathTraversal = err {
                    // expected
                } else {
                    XCTFail("期望 pathTraversal，实际：\(err)")
                }
            }
        }
    }

    func testSymlinkEscapeArchiveIsBlockedAndDoesNotWriteOutside() throws {
        // 用 bsdtar 构造包含外部符号链接 link -> outsideDir 的 tar 包，以及企图穿透写入的文件
        let outsideDir = workDir.appendingPathComponent("outside_secret", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let stage = workDir.appendingPathComponent("sym_stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let linkURL = stage.appendingPathComponent("escape_link")
        try FileManager.default.createSymbolicLink(at: linkURL, withDestinationURL: outsideDir)

        let tarURL = workDir.appendingPathComponent("symlink_escape.tar")
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        proc.arguments = ["-cf", tarURL.path, "-C", stage.path, "escape_link"]
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)

        let dest = workDir.appendingPathComponent("extract_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        XCTAssertThrowsError(
            try ZipEngine.shared.extractAtomic(
                tarURL,
                customBaseDir: dest,
                encodingOption: .auto,
                excludeJunk: true,
                smartNoNesting: true,
                conflict: .rename,
                progress: { _, _ in },
                isCancelled: { false }
            )
        ) { err in
            if case ZipEngine.EngineError.pathTraversal = err {
                // expected
            } else {
                XCTFail("外部符号链接逃逸应抛出 pathTraversal，实际：\(err)")
            }
        }

        // 确保未留残留文件
        let leftovers = try FileManager.default.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil, options: [])
        XCTAssertTrue(leftovers.isEmpty, "安全拦截后目标目录应零残留")
    }

    func testZipBombByteLimitAndEntryCountLimitAreEnforced() throws {
        // 构造一个 2 MB 高压缩率纯零字节 ZIP
        let srcFile = workDir.appendingPathComponent("zeros.bin")
        try Data(repeating: 0, count: 2 * 1024 * 1024).write(to: srcFile)
        let zipURL = workDir.appendingPathComponent("bomb.zip")
        let writer = try ZipWriter(url: zipURL, encoding: .utf8, level: .standard)
        try writer.addFile(path: "bomb/zeros.bin", fileURL: srcFile, modDate: Date(), permissions: 0o644)
        _ = try writer.finish()

        let dest = workDir.appendingPathComponent("bomb_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let strictLimits = ExtractSecurityLimits(
            maxEntryCount: 100,
            maxTotalUncompressedBytes: 512 * 1024, // 512 KB 上限，应拦截 2 MB 归档
            maxCompressionRatio: 1000,
            checkDiskSpace: true
        )

        XCTAssertThrowsError(
            try ZipEngine.shared.extractAtomic(
                zipURL,
                customBaseDir: dest,
                encodingOption: .auto,
                excludeJunk: true,
                smartNoNesting: true,
                conflict: .rename,
                limits: strictLimits,
                progress: { _, _ in },
                isCancelled: { false }
            )
        ) { err in
            if case ZipEngine.EngineError.zipBomb = err {
                // expected
            } else {
                XCTFail("超体积上限应抛出 EngineError.zipBomb，实际：\(err)")
            }
        }

        let leftovers = try FileManager.default.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil, options: [])
        XCTAssertTrue(leftovers.isEmpty, "Zip Bomb 拦截后应自动清理暂存目录，无残留")

        // 条目数上限测试
        let manyZip = workDir.appendingPathComponent("many.zip")
        let writer2 = try ZipWriter(url: manyZip, encoding: .utf8, level: .fast)
        let tiny = workDir.appendingPathComponent("tiny.txt")
        try Data("x".utf8).write(to: tiny)
        for i in 1...10 {
            try writer2.addFile(path: "many/f_\(i).txt", fileURL: tiny, modDate: Date(), permissions: 0o644)
        }
        _ = try writer2.finish()

        let countLimits = ExtractSecurityLimits(
            maxEntryCount: 5,
            maxTotalUncompressedBytes: 100 * 1024 * 1024,
            maxCompressionRatio: 1000,
            checkDiskSpace: true
        )

        XCTAssertThrowsError(
            try ZipEngine.shared.extractAtomic(
                manyZip,
                customBaseDir: dest,
                encodingOption: .auto,
                excludeJunk: true,
                smartNoNesting: true,
                conflict: .rename,
                limits: countLimits,
                progress: { _, _ in },
                isCancelled: { false }
            )
        ) { err in
            if case ZipEngine.EngineError.zipBomb = err {
                // expected
            } else {
                XCTFail("超条目数上限应抛出 EngineError.zipBomb，实际：\(err)")
            }
        }
    }
}
