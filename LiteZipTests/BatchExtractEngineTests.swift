import XCTest
import ZIPFoundation
@testable import LiteZip

/// 阶段 B 批量解压引擎测试：多格式只读解压（zip/rar/7z/tar.*）、防套娃、目录级顺延、乱码修复、原子取消清理与部分失败隔离。
final class BatchExtractEngineTests: XCTestCase {
    private var workDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("litezip-batch-extract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        workDir = base.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        if let workDir {
            try? FileManager.default.removeItem(at: workDir)
        }
        try super.tearDownWithError()
    }

    // MARK: - 样本构造工具

    private func makeZip(named name: String, entries: [(String, Data)], encoding: EncodingOption = .utf8) throws -> URL {
        let srcDir = workDir.appendingPathComponent("src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: srcDir, withIntermediateDirectories: true)
        let outDir = workDir.appendingPathComponent("out-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        let zipURL = outDir.appendingPathComponent(name)
        let writer = try ZipWriter(url: zipURL, encoding: encoding.writeEncoding, level: .standard)
        for (relPath, data) in entries {
            let tmpFile = srcDir.appendingPathComponent(UUID().uuidString)
            try data.write(to: tmpFile)
            try writer.addFile(path: relPath, fileURL: tmpFile, modDate: Date(), permissions: 0o644)
        }
        _ = try writer.finish()
        return zipURL
    }

    private func makeBsdtarArchive(named name: String, formatFlags: [String], entries: [(String, Data)]) throws -> URL {
        let stage = workDir.appendingPathComponent("tar-src-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        var topNames: Set<String> = []
        for (rel, data) in entries {
            let target = stage.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: target)
            if let first = rel.split(separator: "/").first {
                topNames.insert(String(first))
            }
        }
        let archiveURL = workDir.appendingPathComponent(name)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/bsdtar")
        proc.arguments = ["-cf", archiveURL.path] + formatFlags + ["-C", stage.path] + Array(topNames).sorted()
        let errPipe = Pipe()
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let errText = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            XCTFail("bsdtar 生成测试样本失败：\(errText)")
        }
        return archiveURL
    }

    /// 构造标准最小合法 RAR4 归档（支持 STORE 储存模式与可选加密标志）
    private func makeSyntheticRAR4(named name: String, entryPath: String, content: Data, encrypted: Bool = false) throws -> URL {
        func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in data {
                crc ^= UInt32(byte)
                for _ in 0..<8 {
                    crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB8_8320 : (crc >> 1)
                }
            }
            return crc ^ 0xFFFF_FFFF
        }

        func appendUInt16(_ out: inout Data, _ v: UInt16) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }

        func appendUInt32(_ out: inout Data, _ v: UInt32) {
            var le = v.littleEndian
            withUnsafeBytes(of: &le) { out.append(contentsOf: $0) }
        }

        func rarBlock(type: UInt8, flags: UInt16, body: Data) -> Data {
            var hdrNoCRC = Data()
            hdrNoCRC.append(type)
            appendUInt16(&hdrNoCRC, flags)
            appendUInt16(&hdrNoCRC, UInt16(7 + body.count))
            hdrNoCRC.append(body)
            let headCRC = UInt16(crc32(hdrNoCRC) & 0xFFFF)
            var full = Data()
            appendUInt16(&full, headCRC)
            full.append(hdrNoCRC)
            return full
        }

        var rar = Data([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07, 0x00]) // Rar!\x1a\x07\x00
        rar.append(rarBlock(type: 0x73, flags: 0x0000, body: Data(repeating: 0, count: 6))) // MAIN_HEAD

        let nameBytes = Data(entryPath.utf8)
        var body = Data()
        appendUInt32(&body, UInt32(content.count))  // PACK_SIZE
        appendUInt32(&body, UInt32(content.count))  // UNP_SIZE
        body.append(3)                              // HOST_OS = Unix
        appendUInt32(&body, crc32(content))         // FILE_CRC
        appendUInt32(&body, 0x5021_0000)            // FTIME
        body.append(29)                             // UNP_VER
        body.append(0x30)                           // METHOD = STORE
        appendUInt16(&body, UInt16(nameBytes.count))
        appendUInt32(&body, 0o100644)               // ATTR
        body.append(nameBytes)

        var flags: UInt16 = 0x8000 // LONG_BLOCK
        if encrypted { flags |= 0x0004 } // LHD_PASSWORD
        rar.append(rarBlock(type: 0x74, flags: flags, body: body))
        rar.append(content)
        rar.append(rarBlock(type: 0x7B, flags: 0x4000, body: Data())) // ENDARC

        let url = workDir.appendingPathComponent(name)
        try rar.write(to: url)
        return url
    }

    // MARK: - 测试用例

    func testMultiFormatReadOnlyExtractionZipRar7zTarGz() throws {
        let dest = workDir.appendingPathComponent("multi_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let zipURL = try makeZip(named: "样本ZIP.zip", entries: [("单据ZIP/说明.txt", Data("zip-ok".utf8))])
        let rarURL = try makeSyntheticRAR4(named: "样本RAR.rar", entryPath: "单据RAR/hello.txt", content: Data("rar-ok".utf8))
        let sevenZURL = try makeBsdtarArchive(named: "样本7Z.7z", formatFlags: ["--format", "7zip"], entries: [("单据7Z/data.txt", Data("7z-ok".utf8))])
        let tarGzURL = try makeBsdtarArchive(named: "样本TAR.tar.gz", formatFlags: ["-z"], entries: [("单据TAR/info.txt", Data("targz-ok".utf8))])

        let summary = ZipEngine.shared.extractBatch(
            archives: [zipURL, rarURL, sevenZURL, tarGzURL],
            customBaseDir: dest,
            encodingOption: .auto,
            excludeJunk: true,
            smartNoNesting: true,
            conflict: .rename,
            progress: { _, _ in },
            isCancelled: { false }
        )

        XCTAssertTrue(summary.failed.isEmpty, "4 种格式批量解压应全部成功，失败项：\(summary.failed)")
        XCTAssertEqual(summary.succeeded.count, 4)

        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("单据ZIP/说明.txt")), "zip-ok")
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("单据RAR/hello.txt")), "rar-ok")
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("单据7Z/data.txt")), "7z-ok")
        XCTAssertEqual(try String(contentsOf: dest.appendingPathComponent("单据TAR/info.txt")), "targz-ok")
    }

    func testBatchExtractDirectoryLevelConflictAutoRenamesWithoutMixing() throws {
        let dest = workDir.appendingPathComponent("conflict_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        // 两个不同格式的同名包（散文件），应分别解压为 合同/ 与 合同 2/，绝不混写
        let aZip = try makeZip(named: "合同.zip", entries: [("a.txt", Data("from-zip".utf8)), ("b.txt", Data("from-zip-2".utf8))])
        let aTar = try makeBsdtarArchive(named: "合同.tar.gz", formatFlags: ["-z"], entries: [("c.txt", Data("from-tar".utf8)), ("d.txt", Data("from-tar-2".utf8))])

        let summary = ZipEngine.shared.extractBatch(
            archives: [aZip, aTar],
            customBaseDir: dest,
            encodingOption: .auto,
            excludeJunk: true,
            smartNoNesting: true,
            conflict: .rename,
            progress: { _, _ in },
            isCancelled: { false }
        )

        XCTAssertEqual(summary.succeeded.count, 2)
        XCTAssertTrue(summary.failed.isEmpty)
        let outputNames = Set(summary.succeeded.map { $0.outputURL.lastPathComponent })
        XCTAssertEqual(outputNames, Set(["合同", "合同 2"]), "同名归档批量解压应自动目录顺延，防止内容混写")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("合同/a.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("合同/c.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("合同 2/c.txt").path))
    }

    func testExtractAutoFixesGBKFilenamesAndFiltersJunk() throws {
        let dest = workDir.appendingPathComponent("gbk_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let zipURL = try makeZip(
            named: "中文GBK.zip",
            entries: [
                ("财务报表/收货单明细.txt", Data("ok".utf8)),
                ("财务报表/.DS_Store", Data("junk".utf8)),
                ("__MACOSX/._收货单明细.txt", Data("junk".utf8)),
                ("财务报表/Thumbs.db", Data("junk".utf8))
            ],
            encoding: .windows
        )

        let result = try ZipEngine.shared.extractAtomic(
            zipURL,
            customBaseDir: dest,
            encodingOption: .auto,
            excludeJunk: true,
            smartNoNesting: true,
            conflict: .rename,
            progress: { _, _ in },
            isCancelled: { false }
        )

        XCTAssertEqual(result.outputURL.lastPathComponent, "财务报表")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dest.appendingPathComponent("财务报表/收货单明细.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("财务报表/.DS_Store").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("财务报表/Thumbs.db").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dest.appendingPathComponent("__MACOSX").path))
    }

    func testExtractCancellationLeavesZeroPartialFolderAndZeroStagingResidue() throws {
        let dest = workDir.appendingPathComponent("cancel_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let payload = Data(repeating: 0x41, count: 512 * 1024)
        var entries: [(String, Data)] = []
        for i in 1...12 {
            entries.append(("大型资料/文件_\(i).bin", payload))
        }
        let zipURL = try makeZip(named: "大包.zip", entries: entries)

        var shouldCancel = false
        XCTAssertThrowsError(
            try ZipEngine.shared.extractAtomic(
                zipURL,
                customBaseDir: dest,
                encodingOption: .auto,
                excludeJunk: true,
                smartNoNesting: true,
                conflict: .rename,
                progress: { p, _ in
                    if p >= 0.15 { shouldCancel = true }
                },
                isCancelled: { shouldCancel }
            )
        ) { err in
            if case ZipEngine.EngineError.cancelled = err {
                // expected
            } else {
                XCTFail("期望 EngineError.cancelled，实际为：\(err)")
            }
        }

        let allItems = try FileManager.default.contentsOfDirectory(at: dest, includingPropertiesForKeys: nil, options: [])
        XCTAssertTrue(allItems.isEmpty, "取消解压后目标目录不得残留半成品目录或 .wmzip-tmp-*：\(allItems.map(\.lastPathComponent))")
    }

    func testBatchExtractIsolatesCorruptAndEncryptedArchives() throws {
        let dest = workDir.appendingPathComponent("partial_dest", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)

        let good1 = try makeZip(named: "正常1.zip", entries: [("正常1/a.txt", Data("1".utf8))])
        let corrupt = workDir.appendingPathComponent("损坏包.rar")
        try Data("NOT_A_VALID_ARCHIVE".utf8).write(to: corrupt)
        let encrypted = try makeSyntheticRAR4(named: "加密包.rar", entryPath: "secret/a.txt", content: Data("secret".utf8), encrypted: true)
        let good2 = try makeBsdtarArchive(named: "正常2.tar.gz", formatFlags: ["-z"], entries: [("正常2/b.txt", Data("2".utf8))])

        let summary = ZipEngine.shared.extractBatch(
            archives: [good1, corrupt, encrypted, good2],
            customBaseDir: dest,
            encodingOption: .auto,
            excludeJunk: true,
            smartNoNesting: true,
            conflict: .rename,
            progress: { _, _ in },
            isCancelled: { false }
        )

        XCTAssertEqual(summary.succeeded.count, 2, "2 个正常包应成功不受损坏/加密包影响")
        XCTAssertEqual(summary.failed.count, 2, "损坏包与加密包应被记录在失败列表")
        let encFail = summary.failed.first { $0.archiveURL.lastPathComponent == "加密包.rar" }
        XCTAssertTrue(encFail?.errorDescription.contains("密码") == true || encFail?.errorDescription.contains("加密") == true,
                      "加密包应返回清晰的中文加密提示，实际：\(encFail?.errorDescription ?? "nil")")
    }

    /// 可选真实样本批量验收：当设置环境变量 LITEZIP_REAL_SAMPLES_DIR 时，对其内全部归档执行一次性批量解压并核验中文名与无残留。
    func testOptionalRealSamplesDirectoryBatchExtract() throws {
        guard let dirPath = ProcessInfo.processInfo.environment["LITEZIP_REAL_SAMPLES_DIR"],
              !dirPath.isEmpty else {
            throw XCTSkip("未设置 LITEZIP_REAL_SAMPLES_DIR，跳过本地真实样本验收")
        }
        let dir = URL(fileURLWithPath: dirPath, isDirectory: true)
        let archives = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { ArchiveFormatSupport.isSupportedArchiveURL($0) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(archives.isEmpty, "真实样本目录中未找到归档文件")

        let summary = ZipEngine.shared.extractBatch(
            archives: archives,
            customBaseDir: dir,
            encodingOption: .auto,
            excludeJunk: true,
            smartNoNesting: true,
            conflict: .rename,
            progress: { _, _ in },
            isCancelled: { false }
        )

        XCTAssertFalse(summary.wasCancelled)
        XCTAssertTrue(summary.failed.isEmpty, "真实样本不应有失败项：\(summary.failed)")
        XCTAssertEqual(summary.succeeded.count, archives.count)

        for res in summary.succeeded {
            XCTAssertTrue(FileManager.default.fileExists(atPath: res.outputURL.path), "输出目录应存在：\(res.outputURL.path)")
            XCTAssertGreaterThan(res.extractedFileCount, 0, "每个样本应解出至少 1 个文件：\(res.archiveURL.lastPathComponent)")
            // 校验无同层套娃（如 A/A/）
            let childSameName = res.outputURL.appendingPathComponent(res.outputURL.lastPathComponent)
            XCTAssertFalse(FileManager.default.fileExists(atPath: childSameName.path), "不应出现同名套娃目录：\(childSameName.path)")
            // 校验无乱码替换符 U+FFFD
            if let en = FileManager.default.enumerator(at: res.outputURL, includingPropertiesForKeys: nil) {
                for case let u as URL in en {
                    XCTAssertFalse(u.lastPathComponent.contains("\u{FFFD}"), "文件名不应包含乱码替换符：\(u.path)")
                }
            }
            print("[REAL_SAMPLE_OK] \(res.archiveURL.lastPathComponent) -> \(res.outputURL.lastPathComponent)/ (\(res.extractedFileCount) files, renamed=\(res.renamedDueToConflict), fixedGarbled=\(res.fixedGarbledCount))")
        }

        let tmpLeftovers = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [])
            .filter { $0.lastPathComponent.hasPrefix(".wmzip-tmp-") }
        XCTAssertTrue(tmpLeftovers.isEmpty, "解压完成后不得残留 .wmzip-tmp-*：\(tmpLeftovers)")
    }
}
