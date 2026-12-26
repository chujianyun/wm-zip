import SwiftUI
import AppKit

/// 接管双击 .zip、右键「打开方式 → 轻压」、拖到 Dock 图标以及访达「服务 → 使用轻压压缩」。
final class LiteZipAppDelegate: NSObject, NSApplicationDelegate {
    weak var state: AppState? {
        didSet { flushPendingURLs() }
    }
    private var pendingURLs: [URL] = []
    private var activeServiceJobs: [UUID: AppState] = [:]

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = self
        ServiceJobStore.shared.onIdleCheck = { [weak self] in
            self?.terminateIfIdleBackgroundService()
        }
        // 启动后异步清理上次崩溃或强杀遗留的孤儿暂存目录（不阻塞主界面启动）
        DispatchQueue.global(qos: .utility).async {
            StagingRegistry.shared.cleanupOrphans()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !urls.isEmpty else { return }
        if let state {
            DispatchQueue.main.async {
                state.handleExternalOpen(urls: urls)
                NSApp.activate(ignoringOtherApps: true)
            }
        } else {
            pendingURLs.append(contentsOf: urls)
        }
    }

    private func flushPendingURLs() {
        guard let state, !pendingURLs.isEmpty else { return }
        let urls = pendingURLs
        pendingURLs.removeAll()
        DispatchQueue.main.async {
            state.handleExternalOpen(urls: urls)
        }
    }

    static func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var candidates: [URL] = []
        let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
        if let paths = pasteboard.propertyList(forType: filenamesType) as? [String], !paths.isEmpty {
            candidates = paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) }
        } else if let urls = pasteboard.readObjects(forClasses: [NSURL.self],
                                                    options: [.urlReadingFileURLsOnly: true]) as? [URL] {
            candidates = urls
        }

        var seen = Set<URL>()
        return candidates.filter { url in
            guard url.isFileURL else { return false }
            return seen.insert(url.standardizedFileURL).inserted
        }
    }

    @objc(compressWithLiteZip:userData:error:)
    func compressWithLiteZip(_ pasteboard: NSPasteboard,
                             userData: String?,
                             error: AutoreleasingUnsafeMutablePointer<NSString?>) {
        let urls = Self.extractFileURLs(from: pasteboard)
        guard !urls.isEmpty else {
            error.pointee = "没有收到可压缩的本地文件或文件夹。"
            return
        }

        launchServiceCompress(urls: urls)
    }

    /// 启动访达右键后台压缩任务并展示轻量级非激活悬浮进度窗。
    func launchServiceCompress(urls: [URL]) {
        let jobID = UUID()
        let job = AppState()
        let plan = job.planServiceCompress(urls: urls)
        let desiredName = plan?.desiredName ?? "归档"
        let destDisplay = plan?.saveDir.displayPath ?? ""

        let hudItem = ServiceJobItem(
            id: jobID,
            desiredArchiveName: desiredName,
            destinationDisplayPath: destDisplay
        )
        activeServiceJobs[jobID] = job

        Task { @MainActor in
            ServiceJobStore.shared.addJob(hudItem)
        }

        let progressLock = NSLock()
        var lastEmit = Date.distantPast
        let token = hudItem.cancelToken

        job.startServiceCompress(
            urls: urls,
            progress: { p, name in
                progressLock.lock()
                let now = Date()
                let shouldEmit = p >= 0.99 || now.timeIntervalSince(lastEmit) >= 0.04
                if shouldEmit { lastEmit = now }
                progressLock.unlock()
                guard shouldEmit else { return }

                Task { @MainActor in
                    ServiceJobStore.shared.updateProgress(id: jobID, progress: p, statusText: name)
                }
            },
            isCancelled: { token.isCancelled }
        ) { [weak self] result in
            self?.activeServiceJobs.removeValue(forKey: jobID)
            switch result {
            case .success(let compressResult):
                Task { @MainActor in
                    ServiceJobStore.shared.completeJob(id: jobID, result: compressResult)
                }
                NSWorkspace.shared.activateFileViewerSelecting([compressResult.outputURL])
            case .failure(let err):
                if case ZipEngine.EngineError.cancelled = err {
                    Task { @MainActor in
                        ServiceJobStore.shared.markCancelled(id: jobID)
                    }
                } else {
                    Task { @MainActor in
                        ServiceJobStore.shared.markFailed(id: jobID, message: err.localizedDescription)
                    }
                    NSApp.activate(ignoringOtherApps: true)
                    let alert = NSAlert()
                    alert.messageText = "使用轻压压缩失败"
                    alert.informativeText = err.localizedDescription
                    alert.runModal()
                }
            }
            self?.terminateIfIdleBackgroundService()
        }
    }

    private func terminateIfIdleBackgroundService() {
        let hasVisibleMainWindow = NSApp.windows.contains { win in
            !(win is NSPanel) && (win.isVisible || win.isMiniaturized)
        }
        if activeServiceJobs.isEmpty,
           !ServiceJobStore.shared.hasAnyJobs,
           state == nil,
           !hasVisibleMainWindow {
            NSApp.terminate(nil)
        }
    }
}

@main
struct LiteZipApp: App {
    @NSApplicationDelegateAdaptor(LiteZipAppDelegate.self) private var appDelegate
    @StateObject private var state = AppState()

    init() {
        // 界面是固定浅色设计（白色卡片 + 深色文字）。系统处于深色模式时，
        // 原生控件文字会变成白色而“隐形”，因此整个应用固定为浅色外观。
        NSApplication.shared.appearance = NSAppearance(named: .aqua)
    }

    private var isEditingTextField: Bool {
        NSApp.keyWindow?.firstResponder is NSTextView
    }

    var body: some Scene {
        WindowGroup("轻压") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 720, idealWidth: 780, minHeight: 580, idealHeight: 650)
                .onAppear {
                    appDelegate.state = state
                }
                .onOpenURL { url in
                    state.handleExternalOpen(urls: [url])
                }
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .commands {
            CommandGroup(after: .appInfo) {
                Button("设置…") { state.showSettings = true }
                    .keyboardShortcut(",", modifiers: [.command])
            }

            CommandGroup(replacing: .newItem) {
                Button("选择文件…") { state.pickFiles() }
                    .keyboardShortcut("o", modifiers: [.command])
                    .disabled(state.isProcessing)
            }

            CommandGroup(replacing: .pasteboard) {
                Button("粘贴") {
                    if isEditingTextField {
                        NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
                    } else {
                        state.pasteFromClipboard()
                    }
                }
                .keyboardShortcut("v", modifiers: [.command])

                Button("复制") {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("c", modifiers: [.command])

                Button("剪切") {
                    NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("x", modifiers: [.command])

                Button("全选") {
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                }
                .keyboardShortcut("a", modifiers: [.command])
            }

            CommandMenu("操作") {
                Button("切换到压缩文件") {
                    guard !state.isProcessing else { return }
                    withAnimation(.easeOut(duration: 0.16)) { state.mode = .compress }
                }
                .keyboardShortcut("1", modifiers: [.command])

                Button("切换到解压文件") {
                    guard !state.isProcessing else { return }
                    withAnimation(.easeOut(duration: 0.16)) { state.mode = .extract }
                }
                .keyboardShortcut("2", modifiers: [.command])

                Divider()

                Button(state.mode == .compress ? "开始压缩" : "开始解压") {
                    state.startPrimaryAction()
                }
                .keyboardShortcut(.return, modifiers: [.command])
                .disabled(state.isProcessing || (state.mode == .compress ? state.outputPlan == nil : state.extractArchiveURL == nil))

                Button("清空列表") {
                    guard !isEditingTextField, !state.isProcessing else { return }
                    if state.mode == .compress {
                        state.clearCompress()
                    } else {
                        state.resetExtract()
                    }
                }
                .keyboardShortcut(.delete, modifiers: [.command])
                .disabled(state.isProcessing)

                if state.isProcessing {
                    Divider()
                    Button("取消当前任务") {
                        state.cancel()
                    }
                    .keyboardShortcut(.escape, modifiers: [])
                }
            }
        }
    }
}
