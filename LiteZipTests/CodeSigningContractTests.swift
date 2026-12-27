import XCTest
import Security
@testable import LiteZip

/// 代码签名与权限说明契约测试：
/// 验证 App Bundle 具备完整 _CodeSignature/CodeResources、合法 Designated Requirement（供 macOS TCC 持久记权）、
/// Universal 双架构均已签名，以及 Info.plist 声明受保护目录用途说明。
/// 可通过环境变量 LITEZIP_VERIFY_APP_PATH 指定待验收的 Release Universal .app 路径。
final class CodeSigningContractTests: XCTestCase {

    private func targetAppBundleURL() throws -> URL {
        if let envPath = ProcessInfo.processInfo.environment["LITEZIP_VERIFY_APP_PATH"],
           !envPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let url = URL(fileURLWithPath: envPath, isDirectory: true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path), "LITEZIP_VERIFY_APP_PATH 指向的 App 不存在：\(envPath)")
            return url
        }
        return Bundle(for: AppState.self).bundleURL
    }

    private func runTool(_ path: String, arguments: [String]) throws -> (status: Int32, stdout: String, stderr: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: path)
        proc.arguments = arguments
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        proc.waitUntilExit()
        let stdout = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        let stderr = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        return (proc.terminationStatus, stdout, stderr)
    }

    func testAppBundleHasValidCodeSignatureAndDesignatedRequirement() throws {
        let appURL = try targetAppBundleURL()

        // 1) 必须包含完整的 _CodeSignature/CodeResources 封签资源，避免 SecStaticCodeCheckValidity 返回 -67056
        let codeResourcesURL = appURL.appendingPathComponent("Contents/_CodeSignature/CodeResources")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: codeResourcesURL.path),
            "App Bundle 缺少 Contents/_CodeSignature/CodeResources（未执行包级封签会导致 TCC 无法持久化授权）：\(appURL.path)"
        )

        // 2) Security.framework 静态代码校验必须返回 errSecSuccess (0)
        var staticCode: SecStaticCode?
        let createStatus = SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode)
        XCTAssertEqual(createStatus, errSecSuccess, "SecStaticCodeCreateWithPath 失败：\(createStatus)")
        let sc = try XCTUnwrap(staticCode)

        let validityStatus = SecStaticCodeCheckValidity(sc, [], nil)
        XCTAssertEqual(
            validityStatus,
            errSecSuccess,
            "SecStaticCodeCheckValidity 失败（status=\(validityStatus)，常见 -67056/-67062 说明包未完整封签）"
        )

        // 3) 必须能生成有效 Designated Requirement，否则 macOS tccd 无法将“允许”持久化写入 TCC.db
        var requirement: SecRequirement?
        let drStatus = SecCodeCopyDesignatedRequirement(sc, [], &requirement)
        XCTAssertEqual(
            drStatus,
            errSecSuccess,
            "SecCodeCopyDesignatedRequirement 失败（status=\(drStatus)，常见 -67062 会导致 TCC 连环弹窗）"
        )
        let req = try XCTUnwrap(requirement)
        var reqText: CFString?
        let reqStrStatus = SecRequirementCopyString(req, [], &reqText)
        XCTAssertEqual(reqStrStatus, errSecSuccess)
        let drString = (reqText as String?) ?? ""
        XCTAssertFalse(drString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "Designated Requirement 不应为空")

        // 4) 签名标识符必须绑定为 com.wuming.litezip（而非未绑定 Info.plist 时的裸可执行文件名 LiteZip）
        var infoCF: CFDictionary?
        let infoStatus = SecCodeCopySigningInformation(sc, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF)
        XCTAssertEqual(infoStatus, errSecSuccess)
        let info = (infoCF as? [String: Any]) ?? [:]
        let signingIdentifier = info[kSecCodeInfoIdentifier as String] as? String
        XCTAssertEqual(
            signingIdentifier,
            "com.wuming.litezip",
            "代码签名 Identifier 应绑定为 com.wuming.litezip，实际为：\(signingIdentifier ?? "nil")"
        )
    }

    func testAllExecutableArchitecturesAreSignedAndPassStrictCodesignVerify() throws {
        let appURL = try targetAppBundleURL()
        let executableURL = appURL.appendingPathComponent("Contents/MacOS/LiteZip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: executableURL.path), "缺少主可执行文件：\(executableURL.path)")

        // 严格整包校验与 Designated Requirement 导出
        let verifyRes = try runTool("/usr/bin/codesign", arguments: ["--verify", "--deep", "--strict", "--verbose=2", appURL.path])
        XCTAssertEqual(
            verifyRes.status,
            0,
            "codesign --verify --deep --strict 失败：\n\(verifyRes.stderr)"
        )

        let drRes = try runTool("/usr/bin/codesign", arguments: ["-d", "-r", "-", appURL.path])
        XCTAssertEqual(
            drRes.status,
            0,
            "codesign -d -r - 无法导出 Designated Requirement：\n\(drRes.stderr)"
        )
        XCTAssertTrue(
            drRes.stdout.contains("designated =>") || drRes.stderr.contains("designated =>"),
            "codesign -d -r - 应输出 designated => 规则，实际：\nstdout=\(drRes.stdout)\nstderr=\(drRes.stderr)"
        )

        // 枚举二进制中的全部架构（Debug 通常为 arm64，Universal Release 为 x86_64 arm64），逐个核验均已封签
        let lipoRes = try runTool("/usr/bin/lipo", arguments: ["-archs", executableURL.path])
        XCTAssertEqual(lipoRes.status, 0, "lipo -archs 执行失败：\(lipoRes.stderr)")
        let archs = lipoRes.stdout
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
        XCTAssertFalse(archs.isEmpty, "未能解析出可执行文件架构")

        for arch in archs {
            let sliceRes = try runTool("/usr/bin/codesign", arguments: ["-dvv", "--arch=\(arch)", appURL.path])
            XCTAssertEqual(
                sliceRes.status,
                0,
                "架构 \(arch) 未签名或签名损坏（Universal 包若遗漏 x86_64 封签会导致整包校验失败）：\n\(sliceRes.stderr)"
            )
            let combined = sliceRes.stdout + "\n" + sliceRes.stderr
            XCTAssertTrue(
                combined.contains("Identifier=com.wuming.litezip"),
                "架构 \(arch) 签名未绑定 Identifier=com.wuming.litezip：\n\(combined)"
            )
            XCTAssertFalse(
                combined.contains("Sealed Resources=none"),
                "架构 \(arch) 缺少 Sealed Resources：\n\(combined)"
            )
        }
    }

    func testTargetAppInfoPlistContainsProtectedFolderUsageDescriptions() throws {
        let appURL = try targetAppBundleURL()
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
            "无法解析 Info.plist：\(plistURL.path)"
        )

        let requiredKeys = [
            "NSDocumentsFolderUsageDescription",
            "NSDesktopFolderUsageDescription",
            "NSDownloadsFolderUsageDescription",
            "NSRemovableVolumesUsageDescription"
        ]
        for key in requiredKeys {
            let value = (plist[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            XCTAssertFalse(value.isEmpty, "Info.plist 缺少受保护目录用途说明键 \(key)")
        }
    }
}
