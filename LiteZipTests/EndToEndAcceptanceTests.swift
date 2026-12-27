import XCTest
import AppKit
import SwiftUI
import ZIPFoundation
@testable import LiteZip

/// 端到端集成测试：验证主窗口 AppState 全流程 + 访达右键服务 ServiceProgressPanel 浮窗全流程。
/// 当环境变量 LITEZIP_E2E_SCREENSHOT_DIR 被设置时，自动保存各关键状态的真实渲染截图供验收报告使用。
@MainActor
final class EndToEndAcceptanceTests: XCTestCase {
    private var e2eDir: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("litezip-e2e-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        e2eDir = base.resolvingSymlinksInPath()
    }

    override func tearDownWithError() throws {
        // 清理浮窗状态
        for job in ServiceJobStore.shared.jobs {
            ServiceJobStore.shared.dismissJob(id: job.id)
        }
        if let e2eDir {
            try? FileManager.default.removeItem(at: e2eDir)
        }
        try super.tearDownWithError()
    }

    private func makeLargeFolder(name: String, fileCount: Int, megabytesPerFile: Int) throws -> URL {
        let dir = e2eDir.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // 半随机可压缩块，保证 Deflate 真实工作且耗时可控
        var chunk = Data(capacity: 1024 * 1024)
        for i in 0..<(1024 * 1024) {
            chunk.append(UInt8(((i * 17) ^ (i >> 5)) & 0xFF))
        }
        for idx in 1...fileCount {
            let fileURL = dir.appendingPathComponent("交付素材_\(idx).dat")
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
            let fh = try FileHandle(forWritingTo: fileURL)
            for _ in 0..<megabytesPerFile {
                try fh.write(contentsOf: chunk)
            }
            try fh.close()
        }
        return dir
    }

    private func saveScreenshotIfRequested(window: NSWindow, filename: String) {
        guard let outDirPath = ProcessInfo.processInfo.environment["LITEZIP_E2E_SCREENSHOT_DIR"],
              !outDirPath.isEmpty else { return }
        let outDir = URL(fileURLWithPath: outDirPath, isDirectory: true)
        try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

        window.layoutIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        guard let img = FeedbackWindowCapture.capture(window: window),
              let tiff = img.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: outDir.appendingPathComponent(filename), options: .atomic)
    }

    /// E2E 1：主窗口真实大文件压缩（中途不可见 + 阶段提示 + 处理中锁定 + 重名顺延 Banner + 取消清理）
    func testE2E_MainWindowCompressionRenameAndCancelFlows() throws {
        let srcFolder = try makeLargeFolder(name: "华东客户交付", fileCount: 4, megabytesPerFile: 8)
        let destDir = e2eDir.appendingPathComponent("MainDest", isDirectory: true)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)

        let state = AppState()
        state.settings.autoOpenFolder = false // 测试期间不弹出访达干扰
        state.addCompressURLs([srcFolder])
        state.customCompressSaveDir = destDir
        state.updateCustomArchiveName("华东客户交付")

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 120, y: 120, width: 780, height: 640),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        hostWindow.title = "轻压"
        hostWindow.appearance = NSAppearance(named: .aqua)
        hostWindow.contentView = NSHostingView(rootView: ContentView().environmentObject(state))
        hostWindow.orderFront(nil)
        defer { hostWindow.orderOut(nil) }

        // 1) 启动主窗口压缩，并在中途注入同名文件 + 验证目标目录不可见 .zip + 截取压缩进行中画面
        let conflictZip = destDir.appendingPathComponent("华东客户交付.zip")
        let sentinel = Data("EXISTING_USER_ARCHIVE_DO_NOT_OVERWRITE".utf8)
        var capturedMidShot = false
        var sawHiddenTmpDir = false
        var sawNoVisibleZipDuringRun = false
        var injectedConflict = false

        state.startCompress()

        let startDeadline = Date().addingTimeInterval(30)
        while state.isProcessing && Date() < startDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            if state.progress > 0.05 && state.progress < 0.95 {
                let visible = (try? FileManager.default.contentsOfDirectory(
                    at: destDir,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                )) ?? []
                let hidden = (try? FileManager.default.contentsOfDirectory(
                    at: destDir,
                    includingPropertiesForKeys: nil,
                    options: []
                ).filter { $0.lastPathComponent.hasPrefix(".wmzip-tmp-") }) ?? []

                if !injectedConflict {
                    XCTAssertTrue(visible.filter { $0.pathExtension == "zip" }.isEmpty, "主窗口压缩进行中目标目录不应提前出现 .zip")
                    sawNoVisibleZipDuringRun = true
                }
                if !hidden.isEmpty {
                    sawHiddenTmpDir = true
                }
                if !capturedMidShot && state.progress >= 0.25 {
                    capturedMidShot = true
                    saveScreenshotIfRequested(window: hostWindow, filename: "01-main-window-compressing-atomic.png")
                }
                if !injectedConflict && state.progress >= 0.35 {
                    injectedConflict = true
                    try sentinel.write(to: conflictZip, options: .atomic)
                }
            }
        }

        XCTAssertFalse(state.isProcessing, "主窗口压缩应在超时前结束")
        XCTAssertTrue(sawNoVisibleZipDuringRun, "压缩进行中应确认目标目录无未完成 .zip")
        XCTAssertTrue(sawHiddenTmpDir, "压缩进行中应确认同目录存在 .wmzip-tmp-* 隐藏目录")
        XCTAssertFalse(state.bannerIsError, "主窗口压缩应成功：\(state.bannerText ?? "")")
        XCTAssertEqual(state.lastResultURL?.lastPathComponent, "华东客户交付 2.zip", "中途重名应自动顺延为 华东客户交付 2.zip")
        XCTAssertEqual(state.bannerNote, "目标目录已有同名文件，已自动顺延且未覆盖")
        XCTAssertEqual(try Data(contentsOf: conflictZip), sentinel, "原同名文件字节必须完整无损")

        // 验证生成压缩包真实可读
        let resultURL = try XCTUnwrap(state.lastResultURL)
        let archive = try Archive(url: resultURL, accessMode: .read, pathEncoding: nil)
        XCTAssertGreaterThanOrEqual(Array(archive).count, 5)

        // 截取主窗口重名顺延完成态
        saveScreenshotIfRequested(window: hostWindow, filename: "02-main-window-completed-conflict-renamed.png")

        // 2) 再次启动压缩并在中途取消，验证即时清理与取消文案
        state.startCompress()
        let cancelDeadline = Date().addingTimeInterval(15)
        var didCancel = false
        while state.isProcessing && Date() < cancelDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            if !didCancel && state.progress >= 0.15 {
                didCancel = true
                state.cancel()
            }
        }
        XCTAssertTrue(didCancel)
        XCTAssertTrue(state.bannerIsError)
        XCTAssertTrue(state.bannerText?.contains("临时文件已清理") == true, "取消后应提示临时文件已清理：\(state.bannerText ?? "")")
        let residualTmp = try FileManager.default.contentsOfDirectory(at: destDir, includingPropertiesForKeys: nil, options: [])
            .filter { $0.lastPathComponent.hasPrefix(".wmzip-tmp-") }
        XCTAssertTrue(residualTmp.isEmpty, "取消后不应残留任何 .wmzip-tmp-* 目录")

        saveScreenshotIfRequested(window: hostWindow, filename: "03-main-window-cancelled-cleaned.png")
    }

    /// E2E 2：访达右键服务轻量悬浮进度窗 ServiceProgressPanel（并发双任务 + 进度条 + 取消 + 完成态）
    func testE2E_FinderServiceFloatingHUDAndCancellation() throws {
        let folderA = try makeLargeFolder(name: "设计稿交付包", fileCount: 3, megabytesPerFile: 8)
        let folderB = try makeLargeFolder(name: "视频原始素材", fileCount: 4, megabytesPerFile: 8)

        let hudWindow = NSPanel(
            contentRect: NSRect(x: 900, y: 500, width: 376, height: 286),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        hudWindow.appearance = NSAppearance(named: .aqua)
        hudWindow.isOpaque = false
        hudWindow.backgroundColor = .clear
        hudWindow.contentView = NSHostingView(rootView: ServiceProgressHUDView(store: ServiceJobStore.shared))
        hudWindow.orderFront(nil)
        defer { hudWindow.orderOut(nil) }

        let jobA = ServiceJobItem(desiredArchiveName: "设计稿交付包", destinationDisplayPath: e2eDir.displayPath)
        let jobB = ServiceJobItem(desiredArchiveName: "视频原始素材", destinationDisplayPath: e2eDir.displayPath)
        ServiceJobStore.shared.addJob(jobA)
        ServiceJobStore.shared.addJob(jobB)

        let expA = expectation(description: "jobA finishes")
        let expB = expectation(description: "jobB cancels")

        let appA = AppState()
        appA.startServiceCompress(
            urls: [folderA],
            progress: { p, name in
                Task { @MainActor in
                    ServiceJobStore.shared.updateProgress(id: jobA.id, progress: p, statusText: name)
                }
            },
            isCancelled: { jobA.cancelToken.isCancelled }
        ) { result in
            if case .success(let res) = result {
                Task { @MainActor in
                    ServiceJobStore.shared.completeJob(id: jobA.id, result: res)
                    expA.fulfill()
                }
            } else {
                XCTFail("jobA 应压缩成功：\(result)")
                expA.fulfill()
            }
        }

        let appB = AppState()
        appB.startServiceCompress(
            urls: [folderB],
            progress: { p, name in
                Task { @MainActor in
                    ServiceJobStore.shared.updateProgress(id: jobB.id, progress: p, statusText: name)
                }
            },
            isCancelled: { jobB.cancelToken.isCancelled }
        ) { result in
            if case .failure(let err) = result, case ZipEngine.EngineError.cancelled = err {
                Task { @MainActor in
                    ServiceJobStore.shared.markCancelled(id: jobB.id)
                    expB.fulfill()
                }
            } else {
                XCTFail("jobB 应响应取消：\(result)")
                expB.fulfill()
            }
        }

        // 等待双任务均进入进行中并截取悬浮窗双任务实时进度画面
        let midDeadline = Date().addingTimeInterval(15)
        var capturedRunningHUD = false
        var cancelledB = false
        while (!capturedRunningHUD || !cancelledB) && Date() < midDeadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.03))
            if !capturedRunningHUD && jobA.progress >= 0.2 && jobB.progress >= 0.15 {
                capturedRunningHUD = true
                saveScreenshotIfRequested(window: hudWindow, filename: "04-service-hud-running-multijob.png")
            }
            if capturedRunningHUD && !cancelledB && jobB.progress >= 0.25 {
                cancelledB = true
                jobB.cancel()
            }
        }

        wait(for: [expA, expB], timeout: 25)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        // 截取完成态 + 取消无残留态浮窗画面
        saveScreenshotIfRequested(window: hudWindow, filename: "05-service-hud-completed-and-cancelled.png")

        // 验证文件系统：jobA 成品完好，jobB 无 .zip 且整个目录无 .wmzip-tmp-* 残留
        let zipA = e2eDir.appendingPathComponent("设计稿交付包.zip")
        let zipB = e2eDir.appendingPathComponent("视频原始素材.zip")
        XCTAssertTrue(FileManager.default.fileExists(atPath: zipA.path), "jobA 归档应已原子现身")
        XCTAssertFalse(FileManager.default.fileExists(atPath: zipB.path), "已取消的 jobB 不应留下任何 .zip")
        _ = try Archive(url: zipA, accessMode: .read, pathEncoding: nil)

        let leftovers = try FileManager.default.contentsOfDirectory(at: e2eDir, includingPropertiesForKeys: nil, options: [])
            .filter { $0.lastPathComponent.hasPrefix(".wmzip-tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "所有服务任务结束后不应有任何隐藏临时目录残留")
    }

    /// E2E 3：访达右键批量解压悬浮进度窗（多包解压进度 + 取消无残留 + 完成态 + 标题区分）
    func testE2E_FinderServiceBatchExtractHUDAndCancellation() throws {
        let srcA = try makeLargeFolder(name: "华东单据包", fileCount: 3, megabytesPerFile: 4)
        let srcB = try makeLargeFolder(name: "华南单据包", fileCount: 4, megabytesPerFile: 6)
        let archivesDir = e2eDir.appendingPathComponent("Archives", isDirectory: true)
        try FileManager.default.createDirectory(at: archivesDir, withIntermediateDirectories: true)

        let zipA = try ZipEngine.shared.compress(
            items: [CompressItem(id: UUID(), url: srcA, isDirectory: true, byteSize: nil, isJunk: false)],
            to: archivesDir,
            archiveName: "华东单据包",
            encodingOption: .auto,
            excludeJunk: true,
            level: .standard,
            progress: { _, _ in },
            isCancelled: { false }
        )
        let zipB = try ZipEngine.shared.compress(
            items: [CompressItem(id: UUID(), url: srcB, isDirectory: true, byteSize: nil, isJunk: false)],
            to: archivesDir,
            archiveName: "华南单据包",
            encodingOption: .auto,
            excludeJunk: true,
            level: .standard,
            progress: { _, _ in },
            isCancelled: { false }
        )

        let hudWindow = NSPanel(
            contentRect: NSRect(x: 900, y: 500, width: 376, height: 286),
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        hudWindow.appearance = NSAppearance(named: .aqua)
        hudWindow.isOpaque = false
        hudWindow.backgroundColor = .clear
        hudWindow.contentView = NSHostingView(rootView: ServiceProgressHUDView(store: ServiceJobStore.shared))
        hudWindow.orderFront(nil)
        defer { hudWindow.orderOut(nil) }

        let jobExtractOK = ServiceJobItem(
            kind: .extract,
            title: "华东单据包.zip",
            destinationDisplayPath: archivesDir.displayPath
        )
        let jobExtractCancel = ServiceJobItem(
            kind: .extract,
            title: "华南单据包.zip",
            destinationDisplayPath: archivesDir.displayPath
        )
        ServiceJobStore.shared.addJob(jobExtractOK)
        ServiceJobStore.shared.addJob(jobExtractCancel)

        XCTAssertEqual(ServiceJobStore.shared.panelHeaderTitle, "轻压 · 后台解压任务")

        let expOK = expectation(description: "extract OK finishes")
        let expCancel = expectation(description: "extract cancel finishes")

        let appOK = AppState()
        appOK.startServiceExtract(
            urls: [zipA],
            progress: { p, name in
                Task { @MainActor in
                    ServiceJobStore.shared.updateProgress(id: jobExtractOK.id, progress: p, statusText: name)
                }
            },
            isCancelled: { jobExtractOK.cancelToken.isCancelled }
        ) { summary in
            Task { @MainActor in
                if summary.succeeded.count == 1 && summary.failed.isEmpty {
                    ServiceJobStore.shared.completeExtractJob(id: jobExtractOK.id, summary: summary)
                } else {
                    XCTFail("jobExtractOK 应成功：\(summary.failed)")
                }
                expOK.fulfill()
            }
        }

        let appCancel = AppState()
        let cancelLock = NSLock()
        var triggeredCancel = false
        appCancel.startServiceExtract(
            urls: [zipB],
            progress: { p, name in
                cancelLock.lock()
                let shouldCancelNow = !triggeredCancel && p >= 0.1
                if shouldCancelNow {
                    triggeredCancel = true
                    jobExtractCancel.cancelToken.cancel()
                }
                cancelLock.unlock()
                Task { @MainActor in
                    if shouldCancelNow {
                        jobExtractCancel.cancel()
                    } else {
                        ServiceJobStore.shared.updateProgress(id: jobExtractCancel.id, progress: p, statusText: name)
                    }
                }
            },
            isCancelled: { jobExtractCancel.cancelToken.isCancelled }
        ) { summary in
            Task { @MainActor in
                if summary.wasCancelled {
                    ServiceJobStore.shared.markCancelled(id: jobExtractCancel.id)
                } else {
                    XCTFail("jobExtractCancel 应被取消")
                }
                expCancel.fulfill()
            }
        }

        wait(for: [expOK, expCancel], timeout: 25)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))

        saveScreenshotIfRequested(window: hudWindow, filename: "06-service-hud-extract-completed-and-cancelled.png")

        // 同时截取包含「访达右键与系统快捷键」引导的设置页画面（如开启截图目录）
        let settingsState = AppState()
        let settingsWindow = NSWindow(
            contentRect: NSRect(x: 200, y: 200, width: 530, height: 540),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        settingsWindow.appearance = NSAppearance(named: .aqua)
        settingsWindow.contentView = NSHostingView(rootView: SettingsView().environmentObject(settingsState))
        settingsWindow.orderFront(nil)
        settingsWindow.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        // 滚动到底部以完整展示「访达右键与系统快捷键」与「文件夹访问权限」卡片
        func scrollAllToBottom(_ view: NSView) {
            if let scrollView = view as? NSScrollView, let docView = scrollView.documentView {
                let targetY = docView.isFlipped ? max(0, docView.bounds.height - scrollView.contentView.bounds.height) : 0
                docView.scroll(NSPoint(x: 0, y: targetY))
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
            for sub in view.subviews {
                scrollAllToBottom(sub)
            }
        }
        if let root = settingsWindow.contentView {
            scrollAllToBottom(root)
        }
        saveScreenshotIfRequested(window: settingsWindow, filename: "07-settings-finder-shortcuts.png")
        settingsWindow.orderOut(nil)

        XCTAssertTrue(FileManager.default.fileExists(atPath: archivesDir.appendingPathComponent("华东单据包/交付素材_1.dat").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: archivesDir.appendingPathComponent("华南单据包").path), "取消的解压任务不应留下半成品目录")
        let leftovers = try FileManager.default.contentsOfDirectory(at: archivesDir, includingPropertiesForKeys: nil, options: [])
            .filter { $0.lastPathComponent.hasPrefix(".wmzip-tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "解压服务结束后不应残留 .wmzip-tmp-* 目录")
    }
}
