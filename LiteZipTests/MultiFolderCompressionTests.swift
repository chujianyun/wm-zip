import XCTest
import ZIPFoundation
@testable import LiteZip

/// 多选文件夹与深层嵌套目录压缩回归测试：
/// 覆盖多选同级文件夹 + 3 层嵌套中文子目录完整打包、扫描期进度反馈、以及无权限嵌套子目录不得静默丢文件。
final class MultiFolderCompressionTests: XCTestCase {
    private var workDir: URL!
    private var chmodLockedDirs: [URL] = []

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("litezip-multifolder-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        workDir = base.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        for locked in chmodLockedDirs.reversed() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
        }
        chmodLockedDirs.removeAll()

        if let workDir {
            if let enumerator = FileManager.default.enumerator(at: workDir, includingPropertiesForKeys: nil) {
                for case let url as URL in enumerator {
                    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
                }
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: workDir.path)
            try? FileManager.default.removeItem(at: workDir)
        }
        try super.tearDownWithError()
    }

    private func writeFile(_ content: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
    }

    /// 场景 1：多选同级文件夹 + 3 层嵌套中文子目录完整压缩、扫描进度反馈与零残留
    func testMultiFolderAndThreeLevelNestedChineseDirectoriesCompressCompletely() throws {
        let parentDir = workDir.appendingPathComponent("2026年12月26日第一次陪跑", isDirectory: true)
        let folderA = parentDir.appendingPathComponent("01_课程讲义", isDirectory: true)
        let folderB = parentDir.appendingPathComponent("02_实战案例", isDirectory: true)
        let folderC = parentDir.appendingPathComponent("03_课后作业", isDirectory: true)

        try writeFile("讲义-第一层", at: folderA.appendingPathComponent("大纲/模块一/第一课/核心笔记.txt"))
        try writeFile("案例-三层嵌套", at: folderB.appendingPathComponent("华东客户/2026Q4/最终版/方案说明.md"))
        try writeFile("作业-三层嵌套", at: folderC.appendingPathComponent("学员提交/第一组/附件/反馈清单.csv"))
        try writeFile("junk", at: folderA.appendingPathComponent("大纲/.DS_Store"))

        let appState = AppState()
        let plan = try XCTUnwrap(appState.planServiceCompress(urls: [folderA, folderB, folderC]))
        XCTAssertEqual(plan.desiredName, "2026年12月26日第一次陪跑")
        XCTAssertEqual(plan.saveDir.standardizedFileURL.path, parentDir.standardizedFileURL.path)
        XCTAssertEqual(plan.effective.count, 3)

        var reportedStatusTexts: [String] = []
        let result = try ZipEngine.shared.compressDetailed(
            items: plan.effective,
            to: plan.saveDir,
            archiveName: plan.desiredName,
            encodingOption: .auto,
            excludeJunk: true,
            level: .standard,
            progress: { _, status in
                reportedStatusTexts.append(status)
            },
            isCancelled: { false }
        )

        XCTAssertEqual(result.outputURL.lastPathComponent, "2026年12月26日第一次陪跑.zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: result.outputURL.path))

        // 验证扫描期上报了可读的扫描进度文案，避免长时间停在静态 0% 文案
        XCTAssertTrue(
            reportedStatusTexts.contains { $0.hasPrefix("正在扫描：") },
            "目录遍历阶段应上报「正在扫描：…」进度文案，实际记录：\(reportedStatusTexts.prefix(10))"
        )

        // 验证归档内 3 个文件夹及其 3 层嵌套中文文件全部完整保留且已过滤 .DS_Store
        let archive = try Archive(url: result.outputURL, accessMode: .read, pathEncoding: nil)
        let fileEntries = Set(archive.filter { $0.type == .file }.map(\.path))
        XCTAssertEqual(fileEntries, Set([
            "01_课程讲义/大纲/模块一/第一课/核心笔记.txt",
            "02_实战案例/华东客户/2026Q4/最终版/方案说明.md",
            "03_课后作业/学员提交/第一组/附件/反馈清单.csv"
        ]))

        // 验证父目录无 .wmzip-tmp-* 残留
        let leftovers = try FileManager.default.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: nil, options: [])
            .filter { $0.lastPathComponent.hasPrefix(".wmzip-tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "压缩完成后父目录不应残留 .wmzip-tmp-*")
    }

    /// 场景 2（关键回归）：嵌套子目录无读权限（chmod 000）时必须明确抛出权限错误并清理暂存目录，绝不静默跳过产出残缺 ZIP
    func testUnreadableNestedSubfolderThrowsPermissionErrorInsteadOfSilentSkip() throws {
        // root 用户绕过 POSIX 000 读权限检查，普通用户环境必执行
        if geteuid() == 0 {
            throw XCTSkip("当前为 root 用户，POSIX 000 权限限制不生效")
        }

        let parentDir = workDir.appendingPathComponent("权限回归目录", isDirectory: true)
        let folder1 = parentDir.appendingPathComponent("文件夹一", isDirectory: true)
        let lockedSubdir = folder1.appendingPathComponent("第二层/受限子目录", isDirectory: true)
        let folder2 = parentDir.appendingPathComponent("文件夹二", isDirectory: true)

        try writeFile("不应被静默丢失的机密内容", at: lockedSubdir.appendingPathComponent("重要资料.txt"))
        try writeFile("正常可见内容", at: folder2.appendingPathComponent("说明.txt"))

        // 将嵌套子目录设为不可读不可遍历（模拟 TCC 拦截或权限拒绝）
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedSubdir.path)
        chmodLockedDirs.append(lockedSubdir)

        let items = [
            CompressItem(id: UUID(), url: folder1, isDirectory: true, byteSize: nil, isJunk: false),
            CompressItem(id: UUID(), url: folder2, isDirectory: true, byteSize: nil, isJunk: false)
        ]

        var caughtError: Error?
        XCTAssertThrowsError(
            try ZipEngine.shared.compressDetailed(
                items: items,
                to: parentDir,
                archiveName: "权限测试包",
                encodingOption: .auto,
                excludeJunk: true,
                level: .standard,
                progress: { _, _ in },
                isCancelled: { false }
            ),
            "嵌套子目录无法读取时，绝对不能静默跳过并产出残缺 ZIP，必须明确抛出权限错误"
        ) { err in
            caughtError = err
        }

        let desc = caughtError?.localizedDescription ?? ""
        XCTAssertTrue(
            desc.contains("权限") || desc.contains("访问"),
            "错误文案应清晰说明权限/访问受限原因，实际：\(desc)"
        )

        // 失败后不得残留半成品 .zip 或 .wmzip-tmp-* 暂存目录
        let topEntries = try FileManager.default.contentsOfDirectory(at: parentDir, includingPropertiesForKeys: nil, options: [])
        XCTAssertFalse(
            topEntries.contains { $0.pathExtension.lowercased() == "zip" },
            "权限失败后不得在目标目录留下残缺 .zip"
        )
        XCTAssertFalse(
            topEntries.contains { $0.lastPathComponent.hasPrefix(".wmzip-tmp-") },
            "权限失败后必须即时清理 .wmzip-tmp-* 隐藏暂存目录"
        )
        if let err = caughtError {
            XCTAssertTrue(ZipEngine.isPermissionError(err), "捕获的错误应被识别为权限错误")
        }
    }

    /// 场景 3：验证 startServiceCompress 复用 precomputedPlan 不重复规划且权限错误识别准确
    func testServiceCompressReusesPrecomputedPlanAndDetectsPermissionErrors() throws {
        let parentDir = workDir.appendingPathComponent("复用规划目录", isDirectory: true)
        let dir1 = parentDir.appendingPathComponent("子目录A", isDirectory: true)
        let dir2 = parentDir.appendingPathComponent("子目录B", isDirectory: true)
        try writeFile("a", at: dir1.appendingPathComponent("a.txt"))
        try writeFile("b", at: dir2.appendingPathComponent("b.txt"))

        let appState = AppState()
        let plan = try XCTUnwrap(appState.planServiceCompress(urls: [dir1, dir2]))
        let exp = expectation(description: "service compress with precomputed plan")
        var compressResult: Result<ZipEngine.CompressResult, Error>?

        appState.startServiceCompress(
            urls: [dir1, dir2],
            precomputedPlan: plan,
            progress: { _, _ in },
            isCancelled: { false }
        ) { result in
            compressResult = result
            exp.fulfill()
        }

        wait(for: [exp], timeout: 10)
        let output = try XCTUnwrap(compressResult).get()
        XCTAssertEqual(output.outputURL.lastPathComponent, "复用规划目录.zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.outputURL.path))

        XCTAssertTrue(ZipEngine.isPermissionError(ZipEngine.EngineError.permissionDenied("~/Documents/test")))
        XCTAssertTrue(ZipEngine.isPermissionError(AtomicStagingSession.StagingError.destinationNotWritable("~/Documents")))
        XCTAssertTrue(ZipEngine.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        XCTAssertTrue(ZipEngine.isPermissionError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)))
        XCTAssertFalse(ZipEngine.isPermissionError(ZipEngine.EngineError.cancelled))
    }
}
