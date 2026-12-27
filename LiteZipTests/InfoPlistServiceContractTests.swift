import XCTest
import UniformTypeIdentifiers
@testable import LiteZip

/// 阶段 A 契约测试：验证 Info.plist 的 NSServices、UTImportedTypeDeclarations 与 CFBundleDocumentTypes 配置。
final class InfoPlistServiceContractTests: XCTestCase {
    private var info: [String: Any]!
    private var tempDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let bundle = Bundle(for: AppState.self)
        info = try XCTUnwrap(bundle.infoDictionary, "无法读取主应用 Info.plist")
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("litezip-plist-contract-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let tempDir {
            try? FileManager.default.removeItem(at: tempDir)
        }
        try super.tearDownWithError()
    }

    func testNSServicesContainsBothCompressAndExtractServices() throws {
        let services = try XCTUnwrap(info["NSServices"] as? [[String: Any]], "Info.plist 缺少 NSServices")

        let compress = try XCTUnwrap(
            services.first { ($0["NSMessage"] as? String) == "compressWithLiteZip" },
            "NSServices 应保留 compressWithLiteZip 压缩服务"
        )
        let compressMenuItem = compress["NSMenuItem"] as? [String: String]
        XCTAssertEqual(compressMenuItem?["default"], "使用轻压压缩")
        XCTAssertEqual(compress["NSPortName"] as? String, "LiteZip")
        let compressContext = try XCTUnwrap(
            compress["NSRequiredContext"] as? [String: Any],
            "compressWithLiteZip 必须保留 NSRequiredContext"
        )
        XCTAssertTrue(compressContext.isEmpty, "compressWithLiteZip 的 NSRequiredContext 应为空字典以默认启用")
        let compressSendTypes = Set(compress["NSSendTypes"] as? [String] ?? [])
        let compressSendFileTypes = Set(compress["NSSendFileTypes"] as? [String] ?? [])
        XCTAssertTrue(
            compressSendTypes.contains("public.file-url") || compressSendFileTypes.contains("public.item"),
            "compressWithLiteZip 应保持支持任意文件与文件夹"
        )

        let extract = try XCTUnwrap(
            services.first { ($0["NSMessage"] as? String) == "extractWithLiteZip" },
            "NSServices 必须声明 extractWithLiteZip 解压服务"
        )
        let menuItem = extract["NSMenuItem"] as? [String: String]
        XCTAssertEqual(menuItem?["default"], "使用轻压解压")
        XCTAssertEqual(extract["NSPortName"] as? String, "LiteZip")

        // 关键回归护栏：extractWithLiteZip 不得声明 NSSendTypes（否则与 NSSendFileTypes 呈 OR 短路，导致文件夹和普通文件也展示解压服务）
        XCTAssertNil(
            extract["NSSendTypes"],
            "extractWithLiteZip 不得包含 NSSendTypes，否则访达会对任意文件/文件夹展示「使用轻压解压」"
        )

        // 必须保留空字典 NSRequiredContext，否则 macOS 默认禁用该服务
        let extractContext = try XCTUnwrap(
            extract["NSRequiredContext"] as? [String: Any],
            "extractWithLiteZip 必须保留 NSRequiredContext 字典"
        )
        XCTAssertTrue(extractContext.isEmpty, "extractWithLiteZip 的 NSRequiredContext 应为空字典")

        // 不强设容易与 Finder 冲突的默认 NSKeyEquivalent
        let keyEquiv = extract["NSKeyEquivalent"] as? [String: String]
        XCTAssertTrue(keyEquiv == nil || keyEquiv?.isEmpty == true, "不应强设易与 Finder 冲突的默认 NSKeyEquivalent")

        let sendFileTypes = Set(extract["NSSendFileTypes"] as? [String] ?? [])
        XCTAssertFalse(
            sendFileTypes.contains("public.archive"),
            "extractWithLiteZip 的 NSSendFileTypes 不应包含过宽的 public.archive（否则会误放行 .dmg/.pkg/.iso/.bin）"
        )

        let expectedExactUTIs: Set<String> = [
            "public.zip-archive",
            "com.pkware.zip-archive",
            "com.rarlab.rar-archive",
            "org.7-zip.7-zip-archive",
            "public.tar-archive",
            "org.gnu.gnu-zip-archive",
            "org.gnu.gnu-zip-tar-archive",
            "public.bzip2-archive",
            "public.tar-bzip2-archive",
            "org.tukaani.xz-archive",
            "org.tukaani.tar-xz-archive"
        ]
        XCTAssertEqual(
            sendFileTypes,
            expectedExactUTIs,
            "extractWithLiteZip 的 NSSendFileTypes 应精确等于 11 个受支持归档 UTI"
        )
    }

    func testExtractServiceMatchesOnlySupportedArchivesUnderRealUTTypeHierarchy() throws {
        let services = try XCTUnwrap(info["NSServices"] as? [[String: Any]], "Info.plist 缺少 NSServices")
        let extract = try XCTUnwrap(
            services.first { ($0["NSMessage"] as? String) == "extractWithLiteZip" },
            "NSServices 必须声明 extractWithLiteZip 解压服务"
        )

        let sendTypes = Set(extract["NSSendTypes"] as? [String] ?? [])
        let shortCircuitsAllFiles = sendTypes.contains("public.file-url") || sendTypes.contains("NSFilenamesPboardType")

        let sendFileTypeIDs = extract["NSSendFileTypes"] as? [String] ?? []
        let declaredUTTypes = sendFileTypeIDs.compactMap { UTType($0) }
        XCTAssertEqual(declaredUTTypes.count, sendFileTypeIDs.count, "所有声明的 NSSendFileTypes 均应能解析为有效 UTType")

        func matchesExtractService(url: URL) throws -> Bool {
            if shortCircuitsAllFiles {
                return true
            }
            let contentType = try XCTUnwrap(
                try url.resourceValues(forKeys: [.contentTypeKey]).contentType,
                "无法获取 \(url.lastPathComponent) 的 UTType"
            )
            return declaredUTTypes.contains { declared in
                contentType.conforms(to: declared)
            }
        }

        // 1. 文件夹与非压缩文件（含遵循 public.archive 但轻压不支持的 dmg/pkg/iso/bin）均不得匹配
        let folderURL = tempDir.appendingPathComponent("Buddy 应用", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        XCTAssertFalse(try matchesExtractService(url: folderURL), "普通文件夹不应匹配 extractWithLiteZip")

        let nonArchiveNames = [
            "notes.txt", "doc.pdf", "photo.png", "report.docx",
            "installer.dmg", "setup.pkg", "disc.iso", "legacy.bin"
        ]
        for name in nonArchiveNames {
            let fileURL = tempDir.appendingPathComponent(name)
            try Data("placeholder".utf8).write(to: fileURL)
            XCTAssertFalse(
                try matchesExtractService(url: fileURL),
                "非受支持压缩包 \(name) 不应匹配 extractWithLiteZip"
            )
        }

        // 2. 全部 13 种受支持压缩包格式均必须匹配
        let supportedArchiveNames = [
            "a.zip", "b.rar", "c.7z", "d.tar",
            "e.tar.gz", "f.tgz", "g.tar.bz2", "h.tbz2",
            "i.tar.xz", "j.txz", "k.gz", "l.bz2", "m.xz"
        ]
        for name in supportedArchiveNames {
            let fileURL = tempDir.appendingPathComponent(name)
            try Data("placeholder".utf8).write(to: fileURL)
            XCTAssertTrue(
                try matchesExtractService(url: fileURL),
                "受支持压缩包 \(name) 必须匹配 extractWithLiteZip"
            )
        }
    }

    func testUTImportedTypeDeclarationsRegisterRar7zXzAndTxzUnderPublicArchive() throws {
        let imported = try XCTUnwrap(
            info["UTImportedTypeDeclarations"] as? [[String: Any]],
            "Info.plist 必须声明 UTImportedTypeDeclarations 以防止纯净 macOS 下 .rar/.7z/.xz/.txz 退化为 dyn.*"
        )

        func assertImported(uti: String, ext: String) {
            let entry = imported.first { ($0["UTTypeIdentifier"] as? String) == uti }
            XCTAssertNotNil(entry, "UTImportedTypeDeclarations 缺少 \(uti)")
            let conforms = Set(entry?["UTTypeConformsTo"] as? [String] ?? [])
            XCTAssertTrue(conforms.contains("public.archive"), "\(uti) 必须遵循 public.archive")
            XCTAssertTrue(conforms.contains("public.data"), "\(uti) 必须遵循 public.data")
            let tagSpec = entry?["UTTypeTagSpecification"] as? [String: Any]
            let exts = (tagSpec?["public.filename-extension"] as? [String]) ?? []
            XCTAssertTrue(exts.contains(ext), "\(uti) 的扩展名标签必须包含 \(ext)")
        }

        assertImported(uti: "com.rarlab.rar-archive", ext: "rar")
        assertImported(uti: "org.7-zip.7-zip-archive", ext: "7z")
        assertImported(uti: "org.tukaani.xz-archive", ext: "xz")
        assertImported(uti: "org.tukaani.tar-xz-archive", ext: "txz")
    }

    func testCFBundleDocumentTypesSupportsMultiFormatOpenWith() throws {
        let docTypes = try XCTUnwrap(
            info["CFBundleDocumentTypes"] as? [[String: Any]],
            "Info.plist 缺少 CFBundleDocumentTypes"
        )
        let allExts = Set(docTypes.flatMap { ($0["CFBundleTypeExtensions"] as? [String]) ?? [] }.map { $0.lowercased() })
        let allUTIs = Set(docTypes.flatMap { ($0["LSItemContentTypes"] as? [String]) ?? [] })

        for ext in ["zip", "rar", "7z", "tar", "tgz", "gz", "bz2", "xz"] {
            XCTAssertTrue(allExts.contains(ext), "CFBundleDocumentTypes 应包含扩展名 .\(ext)")
        }
        for uti in ["public.zip-archive", "com.rarlab.rar-archive", "org.7-zip.7-zip-archive", "public.tar-archive"] {
            XCTAssertTrue(allUTIs.contains(uti), "CFBundleDocumentTypes 应包含 UTI \(uti)")
        }
    }

    func testFolderUsageDescriptionsAreDeclared() throws {
        let requiredKeys = [
            "NSDocumentsFolderUsageDescription",
            "NSDesktopFolderUsageDescription",
            "NSDownloadsFolderUsageDescription",
            "NSRemovableVolumesUsageDescription"
        ]
        for key in requiredKeys {
            let value = (info[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(value.isEmpty, "Info.plist 必须声明受保护目录用途说明键 \(key)")
        }
    }
}
