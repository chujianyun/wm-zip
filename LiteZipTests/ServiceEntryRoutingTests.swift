import XCTest
import AppKit
@testable import LiteZip

/// 阶段 A 路由与入口测试：验证 NSServices 解压回调、剪贴板多文件解析与外部打开多包路由。
final class ServiceEntryRoutingTests: XCTestCase {
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("litezip-routing-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testAppDelegateRespondsToExtractServiceSelector() {
        let sel = Selector(("extractWithLiteZip:userData:error:"))
        XCTAssertTrue(
            LiteZipAppDelegate.instancesRespond(to: sel),
            "LiteZipAppDelegate 必须实现 @objc(extractWithLiteZip:userData:error:)"
        )
    }

    func testArchiveFormatRecognitionAndCompoundStem() throws {
        let supportedNames = [
            "a.zip", "b.rar", "c.7z", "d.tar",
            "e.tar.gz", "f.tgz", "g.tar.bz2", "h.tbz2",
            "i.tar.xz", "j.txz", "k.gz", "l.bz2", "m.xz"
        ]
        for name in supportedNames {
            let fileURL = tempDir.appendingPathComponent(name)
            try Data("placeholder".utf8).write(to: fileURL)
            XCTAssertTrue(ArchiveFormatSupport.isSupportedArchiveURL(fileURL), "\(name) 应被识别为受支持的归档格式")
        }

        let unsupportedNames = ["photo.jpg", "doc.pdf", "notes.txt"]
        for name in unsupportedNames {
            let fileURL = tempDir.appendingPathComponent(name)
            try Data("placeholder".utf8).write(to: fileURL)
            XCTAssertFalse(ArchiveFormatSupport.isSupportedArchiveURL(fileURL), "\(name) 不应被误判为归档格式")
        }

        let dirURL = tempDir.appendingPathComponent("fake.zip", isDirectory: true)
        try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
        XCTAssertFalse(ArchiveFormatSupport.isSupportedArchiveURL(dirURL), "名为 .zip 的目录不应被识别为归档文件")

        XCTAssertEqual(ArchiveFormatSupport.archiveStem(for: tempDir.appendingPathComponent("release.tar.gz")), "release")
        XCTAssertEqual(ArchiveFormatSupport.archiveStem(for: tempDir.appendingPathComponent("backup.tar.bz2")), "backup")
        XCTAssertEqual(ArchiveFormatSupport.archiveStem(for: tempDir.appendingPathComponent("pkg.tar.xz")), "pkg")
        XCTAssertEqual(ArchiveFormatSupport.archiveStem(for: tempDir.appendingPathComponent("客户资料.rar")), "客户资料")
    }

    func testExtractFileURLsDeduplicatesMultiFilePasteboard() throws {
        let f1 = tempDir.appendingPathComponent("海川.zip")
        let f2 = tempDir.appendingPathComponent("华川.rar")
        try Data().write(to: f1)
        try Data().write(to: f2)

        let pb = NSPasteboard.withUniqueName()
        defer { pb.releaseGlobally() }
        pb.declareTypes([NSPasteboard.PasteboardType("NSFilenamesPboardType")], owner: nil)
        pb.setPropertyList([f1.path, f2.path, f1.path], forType: NSPasteboard.PasteboardType("NSFilenamesPboardType"))

        let urls = LiteZipAppDelegate.extractFileURLs(from: pb)
        XCTAssertEqual(urls.map(\.standardizedFileURL), [f1.standardizedFileURL, f2.standardizedFileURL])
    }

    func testHandleExternalOpenPreservesMultipleArchivesWithoutDropping() throws {
        let zip1 = tempDir.appendingPathComponent("包1.zip")
        let rar2 = tempDir.appendingPathComponent("包2.rar")
        try Data().write(to: zip1)
        try Data().write(to: rar2)

        let state = AppState()
        state.handleExternalOpen(urls: [zip1, rar2])

        XCTAssertEqual(state.mode, .extract, "全部为压缩包时应切换到解压模式")
        XCTAssertEqual(
            state.extractQueueURLs.map(\.standardizedFileURL),
            [zip1.standardizedFileURL, rar2.standardizedFileURL],
            "多压缩包打开时不应静默丢弃第 2 个及以后的压缩包"
        )
    }

    func testHandleExternalOpenRoutesMixedArchivesAndRegularFilesToCompress() throws {
        let zip1 = tempDir.appendingPathComponent("包1.zip")
        let img = tempDir.appendingPathComponent("图.jpg")
        try Data().write(to: zip1)
        try Data().write(to: img)

        let state = AppState()
        state.handleExternalOpen(urls: [zip1, img])

        XCTAssertEqual(state.mode, .compress, "混合压缩包与普通文件通过外部打开时应路由到压缩模式")
        XCTAssertEqual(state.compressItems.count, 2)
    }
}
