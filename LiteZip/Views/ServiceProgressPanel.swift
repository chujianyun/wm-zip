import SwiftUI
import AppKit

// MARK: - 访达右键服务后台任务模型（支持压缩与解压）

enum ServiceJobKind: Equatable {
    case compress
    case extract
}

/// 单个访达右键后台任务（压缩或批量解压）的可观测状态。
final class ServiceJobItem: ObservableObject, Identifiable {
    enum State: Equatable {
        case running
        case finalizing
        case completed(outputURLs: [URL], renamedDueToConflict: Bool, detailText: String?)
        case cancelled
        case failed(String)
    }

    let id: UUID
    let kind: ServiceJobKind
    let desiredArchiveName: String
    let destinationDisplayPath: String
    let cancelToken = CancellationToken()

    @Published var progress: Double = 0
    @Published var statusText: String
    @Published var state: State = .running

    init(id: UUID = UUID(), kind: ServiceJobKind = .compress, desiredArchiveName: String, destinationDisplayPath: String) {
        self.id = id
        self.kind = kind
        self.desiredArchiveName = desiredArchiveName
        self.destinationDisplayPath = destinationDisplayPath
        self.statusText = kind == .compress ? "正在准备压缩任务…" : "正在准备解压任务…"
    }

    convenience init(id: UUID = UUID(), kind: ServiceJobKind, title: String, destinationDisplayPath: String) {
        self.init(id: id, kind: kind, desiredArchiveName: title, destinationDisplayPath: destinationDisplayPath)
    }

    var isActive: Bool {
        switch state {
        case .running, .finalizing: return true
        default: return false
        }
    }

    var displayTitle: String {
        if case .completed(let urls, _, _) = state, urls.count == 1, let first = urls.first {
            return first.lastPathComponent
        }
        if kind == .extract {
            return desiredArchiveName
        }
        return desiredArchiveName.lowercased().hasSuffix(".zip")
            ? desiredArchiveName
            : desiredArchiveName + ".zip"
    }

    func cancel() {
        guard isActive else { return }
        cancelToken.cancel()
        if Thread.isMainThread {
            statusText = "正在取消并清理临时文件…"
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.statusText = "正在取消并清理临时文件…"
            }
        }
    }
}

// MARK: - 访达右键服务悬浮面板状态中心

/// 管理所有通过访达右键服务触发的压缩/解压任务与轻量非激活浮窗，不常驻菜单栏。
final class ServiceJobStore: ObservableObject {
    static let shared = ServiceJobStore()

    @Published private(set) var jobs: [ServiceJobItem] = []

    /// 每次有任务完结或移除后回调，供 LiteZipAppDelegate 判断无主窗时是否自动退出。
    var onIdleCheck: (() -> Void)?

    private var dismissTimers: [UUID: DispatchWorkItem] = [:]
    private let panelController = ServiceProgressPanelController()

    private init() {}

    var panelHeaderTitle: String {
        let kinds = Set(jobs.map(\.kind))
        if kinds == [.extract] {
            return "轻压 · 后台解压任务"
        }
        if kinds == [.compress] || kinds.isEmpty {
            return "轻压 · 后台压缩任务"
        }
        return "轻压 · 后台任务"
    }

    var activeCount: Int {
        jobs.filter(\.isActive).count
    }

    var hasActiveJobs: Bool {
        activeCount > 0
    }

    var hasAnyJobs: Bool {
        !jobs.isEmpty
    }

    @MainActor
    func addJob(_ item: ServiceJobItem) {
        jobs.insert(item, at: 0)
        panelController.show(store: self)
    }

    @MainActor
    func updateProgress(id: UUID, progress: Double, statusText: String) {
        guard let item = jobs.first(where: { $0.id == id }), item.isActive else { return }
        item.progress = min(max(progress, 0), 1)
        if progress >= 0.99 {
            item.state = .finalizing
            let fallback = item.kind == .compress ? "正在写入归档索引并安全落盘…" : "正在校验并安全落盘解压结果…"
            item.statusText = statusText.isEmpty ? fallback : statusText
        } else {
            let fallback = item.kind == .compress ? "正在压缩…" : "正在解压…"
            item.statusText = statusText.isEmpty ? fallback : statusText
        }
    }

    @MainActor
    func completeJob(id: UUID, result: ZipEngine.CompressResult) {
        guard let item = jobs.first(where: { $0.id == id }) else { return }
        objectWillChange.send()
        item.progress = 1.0
        item.state = .completed(outputURLs: [result.outputURL], renamedDueToConflict: result.renamedDueToConflict, detailText: nil)
        item.statusText = "已安全落盘至 \(result.outputURL.displayPath)"
        scheduleAutoRemove(id: id, delay: 4.0)
    }

    @MainActor
    func completeExtractJob(id: UUID, summary: BatchExtractSummary) {
        guard let item = jobs.first(where: { $0.id == id }) else { return }
        objectWillChange.send()
        item.progress = 1.0
        let urls = summary.succeeded.map(\.outputURL)
        let anyRenamed = summary.succeeded.contains(where: \.renamedDueToConflict)
        let failCount = summary.failed.count
        let detail: String? = failCount > 0 ? "成功 \(summary.succeeded.count) 个，失败 \(failCount) 个" : nil
        item.state = .completed(outputURLs: urls, renamedDueToConflict: anyRenamed, detailText: detail)
        if summary.succeeded.count == 1, let single = summary.succeeded.first {
            item.statusText = "已解压至 \(single.outputURL.displayPath)"
        } else if failCount > 0 {
            item.statusText = "已解压 \(summary.succeeded.count) 个，\(failCount) 个失败"
        } else {
            item.statusText = "已完成 \(summary.succeeded.count) 个压缩包解压"
        }
        scheduleAutoRemove(id: id, delay: failCount > 0 ? 6.0 : 4.0)
    }

    @MainActor
    func markCancelled(id: UUID) {
        guard let item = jobs.first(where: { $0.id == id }) else { return }
        objectWillChange.send()
        item.state = .cancelled
        item.statusText = "已取消，隐藏临时目录已即时清理，目标目录无残留"
        scheduleAutoRemove(id: id, delay: 3.0)
    }

    @MainActor
    func markFailed(id: UUID, message: String) {
        guard let item = jobs.first(where: { $0.id == id }) else { return }
        objectWillChange.send()
        item.state = .failed(message)
        item.statusText = message
        scheduleAutoRemove(id: id, delay: 5.0)
    }

    @MainActor
    func dismissJob(id: UUID) {
        dismissTimers[id]?.cancel()
        dismissTimers.removeValue(forKey: id)
        jobs.removeAll { $0.id == id }
        if jobs.isEmpty {
            panelController.hide()
            onIdleCheck?()
        } else {
            panelController.resizeToFit(jobCount: jobs.count)
        }
    }

    @MainActor
    func dismissAllCompleted() {
        let finishedIDs = jobs.filter { !$0.isActive }.map(\.id)
        for id in finishedIDs {
            dismissTimers[id]?.cancel()
            dismissTimers.removeValue(forKey: id)
        }
        jobs.removeAll { !$0.isActive }
        if jobs.isEmpty {
            panelController.hide()
            onIdleCheck?()
        } else {
            panelController.resizeToFit(jobCount: jobs.count)
        }
    }

    @MainActor
    private func scheduleAutoRemove(id: UUID, delay: TimeInterval) {
        dismissTimers[id]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.dismissJob(id: id)
            }
        }
        dismissTimers[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
}

// MARK: - 非激活轻置顶 NSPanel 控制器

/// 使用 `.nonactivatingPanel` 避免抢占访达焦点，浅色外观与主窗口保持一致。
final class ServiceProgressPanelController {
    private var panel: NSPanel?
    private let panelWidth: CGFloat = 376

    @MainActor
    func show(store: ServiceJobStore) {
        if let existing = panel {
            resizeToFit(jobCount: store.jobs.count)
            existing.orderFront(nil)
            return
        }

        let contentView = ServiceProgressHUDView(store: store)
        let hosting = NSHostingView(rootView: contentView)
        hosting.translatesAutoresizingMaskIntoConstraints = false

        let initialHeight = desiredHeight(for: store.jobs.count)
        let rect = frameForTopRight(width: panelWidth, height: initialHeight)

        let p = NSPanel(
            contentRect: rect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        p.isFloatingPanel = true
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.isMovableByWindowBackground = true
        p.hidesOnDeactivate = false
        p.appearance = NSAppearance(named: .aqua)
        p.contentView = hosting

        self.panel = p
        p.orderFront(nil)
    }

    @MainActor
    func resizeToFit(jobCount: Int) {
        guard let panel else { return }
        let targetH = desiredHeight(for: jobCount)
        var frame = panel.frame
        let topY = frame.maxY
        frame.size.height = targetH
        frame.origin.y = topY - targetH
        panel.setFrame(frame, display: true, animate: true)
    }

    @MainActor
    func hide() {
        panel?.orderOut(nil)
        panel = nil
    }

    private func desiredHeight(for jobCount: Int) -> CGFloat {
        let clamped = max(1, min(jobCount, 3))
        return 46 + CGFloat(clamped) * 114 + 12
    }

    private func frameForTopRight(width: CGFloat, height: CGFloat) -> NSRect {
        let screenFrame = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let margin: CGFloat = 20
        let x = screenFrame.maxX - width - margin
        let y = screenFrame.maxY - height - margin
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

// MARK: - SwiftUI 浮窗内容视图

struct ServiceProgressHUDView: View {
    @ObservedObject var store: ServiceJobStore

    var body: some View {
        VStack(spacing: 0) {
            // 顶栏
            HStack(spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(LinearGradient(colors: [Theme.accent, Theme.accentDark],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                    Text("轻")
                        .font(.system(size: 11, weight: .heavy))
                        .foregroundColor(.white)
                }
                .frame(width: 22, height: 22)

                Text(store.panelHeaderTitle)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(Theme.textPrimary)

                Spacer(minLength: 8)

                Text(statusBadgeText)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundColor(Theme.accentDark)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(Theme.accentSoft))

                if !store.hasActiveJobs {
                    Button {
                        store.dismissAllCompleted()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Theme.textTertiary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("关闭浮窗")
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(
                LinearGradient(colors: [Theme.accentTint, Color(red: 0.973, green: 0.990, blue: 0.992)],
                               startPoint: .top, endPoint: .bottom)
            )

            Rectangle().fill(Theme.accentSoft).frame(height: 1)

            // 任务列表
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(store.jobs) { job in
                        ServiceJobCard(job: job) {
                            store.dismissJob(id: job.id)
                        }
                    }
                }
                .padding(10)
            }
        }
        .background(Color.white.opacity(0.97))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Theme.accent.opacity(0.35), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.16), radius: 18, y: 8)
    }

    private var statusBadgeText: String {
        let active = store.activeCount
        if active > 0 { return "\(active) 个进行中" }
        return "已处理"
    }
}

private struct ServiceJobCard: View {
    @ObservedObject var job: ServiceJobItem
    let onDismiss: () -> Void

    private var pctText: String {
        switch job.state {
        case .cancelled: return "已取消"
        case .failed:    return "失败"
        default:         return "\(Int((min(max(job.progress, 0), 1) * 100).rounded()))%"
        }
    }

    private var cardBackground: Color {
        switch job.state {
        case .completed: return Theme.accentTint
        case .cancelled, .failed: return Color(red: 1.0, green: 0.96, blue: 0.965)
        default: return Color.white
        }
    }

    private var cardBorder: Color {
        switch job.state {
        case .completed: return Color(red: 0.65, green: 0.95, blue: 0.82)
        case .cancelled, .failed: return Color(red: 1.0, green: 0.80, blue: 0.83)
        default: return Theme.cardBorder
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: job.kind == .compress ? "archivebox.fill" : "tray.and.arrow.down.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(Theme.accentDark)
                Text(job.displayTitle)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 6)
                Text(pctText)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(pctColor)
                    .monospacedDigit()
            }

            Text(job.statusText)
                .font(.system(size: 11))
                .foregroundColor(Theme.textSecondary)
                .lineLimit(1)
                .truncationMode(.middle)

            if case .running = job.state {
                progressTrack
            } else if case .finalizing = job.state {
                progressTrack
            } else if case .completed = job.state {
                progressTrack
            }

            HStack(spacing: 8) {
                footerLeft
                Spacer(minLength: 6)
                footerRight
            }
            .padding(.top, 1)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(cardBackground))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(cardBorder, lineWidth: 1))
    }

    private var pctColor: Color {
        switch job.state {
        case .cancelled, .failed: return Theme.danger
        case .completed: return Theme.good
        default: return Theme.accentDark
        }
    }

    private var progressTrack: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.accentSoft)
                Capsule()
                    .fill(LinearGradient(colors: [Theme.accent, Color(red: 0.13, green: 0.83, blue: 0.93)],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: max(0, geo.size.width * job.progress))
            }
        }
        .frame(height: 5)
        .animation(.easeOut(duration: 0.16), value: job.progress)
    }

    @ViewBuilder
    private var footerLeft: some View {
        switch job.state {
        case .running:
            HStack(spacing: 4) {
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 10))
                Text(job.kind == .compress ? "暂存写入中 · 完成后自动现身" : "暂存解压中 · 完成后原子发布")
            }
            .font(.system(size: 10.5, weight: .medium))
            .foregroundColor(Theme.accentDark)

        case .finalizing:
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.forward.app.fill")
                    .font(.system(size: 10))
                Text("原子落盘校验中…")
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(Theme.accentDark)

        case .completed(_, let renamed, let detail):
            if let detail {
                HStack(spacing: 4) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 10))
                    Text(detail)
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Theme.warnText)
            } else if renamed {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 10))
                    Text(job.kind == .compress ? "重名已顺延，未覆盖原文件" : "重名目录已顺延，未混写")
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Theme.warnText)
            } else {
                HStack(spacing: 4) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 10.5))
                    Text("已完成并在访达选中")
                }
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundColor(Theme.good)
            }

        case .cancelled:
            HStack(spacing: 4) {
                Image(systemName: "trash.fill")
                    .font(.system(size: 10))
                Text("临时文件已清理，无残留")
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(Theme.danger)

        case .failed:
            HStack(spacing: 4) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                Text("已清理临时文件")
            }
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundColor(Theme.danger)
        }
    }

    @ViewBuilder
    private var footerRight: some View {
        switch job.state {
        case .running, .finalizing:
            Button("取消") {
                job.cancel()
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(Theme.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.controlBorder, lineWidth: 1))
            .buttonStyle(.plain)

        case .completed(let outputURLs, _, _):
            Button("在访达中显示") {
                if !outputURLs.isEmpty {
                    NSWorkspace.shared.activateFileViewerSelecting(outputURLs)
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(Theme.accentDark)
            .padding(.horizontal, 9)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white))
            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
            .buttonStyle(.plain)

        case .cancelled, .failed:
            Button("关闭") {
                onDismiss()
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(Theme.textTertiary)
            .buttonStyle(.plain)
        }
    }
}
