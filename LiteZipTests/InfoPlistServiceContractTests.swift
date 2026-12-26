import XCTest
@testable import LiteZip

/// 阶段 A 契约测试：验证 Info.plist 的 NSServices、UTImportedTypeDeclarations 与 CFBundleDocumentTypes 配置。
final class InfoPlistServiceContractTests: XCTestCase {
    private var info: [String: Any]!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let bundle = Bundle(for: AppState.self)
        info = try XCTUnwrap(bundle.infoDictionary, "无法读取主应用 Info.plist")
    }

    func testNSServicesContainsBothCompressAndExtractServices() throws {
        let services = try XCTUnwrap(info["NSServices"] as? [[String: Any]], "Info.plist 缺少 NSServices")

        let compress = services.first { ($0["NSMessage"] as? String) == "compressWithLiteZip" }
        XCTAssertNotNil(compress, "NSServices 应保留 compressWithLiteZip 压缩服务")

        let extract = try XCTUnwrap(
            services.first { ($0["NSMessage"] as? String) == "extractWithLiteZip" },
            "NSServices 必须声明 extractWithLiteZip 解压服务"
        )
        let menuItem = extract["NSMenuItem"] as? [String: String]
        XCTAssertEqual(menuItem?["default"], "使用轻压解压")
        XCTAssertEqual(extract["NSPortName"] as? String, "LiteZip")

        let sendTypes = Set(extract["NSSendTypes"] as? [String] ?? [])
        XCTAssertTrue(sendTypes.contains("public.file-url"), "解压服务应声明 public.file-url")
        XCTAssertTrue(sendTypes.contains("NSFilenamesPboardType"), "解压服务应声明 NSFilenamesPboardType")

        // 不强设容易与 Finder 冲突的默认 NSKeyEquivalent
        let keyEquiv = extract["NSKeyEquivalent"] as? [String: String]
        XCTAssertTrue(keyEquiv == nil || keyEquiv?.isEmpty == true, "不应强设易与 Finder 冲突的默认 NSKeyEquivalent")

        let sendFileTypes = Set(extract["NSSendFileTypes"] as? [String] ?? [])
        let requiredUTIs: Set<String> = [
            "public.zip-archive",
            "com.rarlab.rar-archive",
            "org.7-zip.7-zip-archive",
            "public.tar-archive",
            "org.gnu.gnu-zip-archive",
            "public.bzip2-archive",
            "org.tukaani.xz-archive",
            "public.archive"
        ]
        for uti in requiredUTIs {
            XCTAssertTrue(
                sendFileTypes.contains(uti),
                "extractWithLiteZip 的 NSSendFileTypes 必须包含 \(uti)，实际为：\(sendFileTypes)"
            )
        }
    }

    func testUTImportedTypeDeclarationsRegisterRarAnd7zUnderPublicArchive() throws {
        let imported = try XCTUnwrap(
            info["UTImportedTypeDeclarations"] as? [[String: Any]],
            "Info.plist 必须声明 UTImportedTypeDeclarations 以防止纯净 macOS 下 .rar/.7z 退化为 dyn.*"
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
}
