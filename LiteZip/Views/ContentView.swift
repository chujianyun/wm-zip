import SwiftUI
import UniformTypeIdentifiers

/// 主界面外壳：融合统一顶栏模式切换 + 全局可拖放工作区 + 明细进度条 + 带访达定位的结果条 + 底部操作栏。
struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var showFeedback = false
    @State private var feedbackScreenshot: NSImage?
    @State private var isGlobalDragTargeted = false

    private var isEmptyWorkspace: Bool {
        if state.mode == .compress {
            return state.compressItems.isEmpty
        }
        return state.extractArchiveURL == nil && state.extractQueueURLs.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                LinearGradient(colors: [Color.white, Color(red: 0.986, green: 0.992, blue: 0.996)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()

                if isEmptyWorkspace {
                    Group {
                        if state.mode == .compress {
                            CompressPanel()
                        } else {
                            ExtractPanel()
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ScrollView {
                        Group {
                            if state.mode == .compress {
                                CompressPanel()
                            } else {
                                ExtractPanel()
                            }
                        }
                        .padding(.horizontal, 22)
                        .padding(.top, 16)
                        .padding(.bottom, 14)
                        .frame(maxWidth: .infinity)
                    }
                }

                if isGlobalDragTargeted && !state.isProcessing {
                    GlobalDropOverlay(mode: state.mode, hasExtractArchive: state.extractArchiveURL != nil)
                        .transition(.opacity)
                }
            }
            .onDrop(of: [UTType.fileURL], isTargeted: $isGlobalDragTargeted) { providers in
                guard !state.isProcessing else { return false }
                DropZone.loadURLs(from: providers) { urls in
                    state.handleDroppedURLs(urls)
                }
                return true
            }
            .animation(.easeOut(duration: 0.14), value: isGlobalDragTargeted)

            if state.isProcessing {
                ProgressBar(value: state.progress,
                            currentFileName: state.currentFileName,
                            mode: state.mode)
            }
            BannerView()
            FooterBar()
        }
        .sheet(isPresented: $state.showSettings) {
            SettingsView().environmentObject(state)
        }
        .sheet(isPresented: $showFeedback) {
            FeedbackSheetView(
                siteId: "zip",
                initialScreenshot: feedbackScreenshot,
                meta: [
                    "mode": state.mode == .compress ? "compress" : "extract",
                    "isProcessing": state.isProcessing,
                ],
                onSubmitted: { fbId, savedContact in
                    state.bannerIsError = false
                    state.lastResultURL = nil
                    let base = fbId.map { "感谢反馈！我们已收到（编号 #\($0)）" } ?? "感谢反馈，我们已收到！"
                    state.bannerText = savedContact ? "\(base)，联系方式已记住，下次无需重复填写" : base
                },
                onClose: {
                    showFeedback = false
                }
            )
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                ModeToolbarPicker()
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    feedbackScreenshot = FeedbackWindowCapture.captureKeyWindow()
                    showFeedback = true
                } label: {
                    Image(systemName: "questionmark.circle")
                }
                .help("问题反馈")

                Button {
                    state.showSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("设置 (⌘,)")
            }
        }
    }
}

// MARK: - 融合式顶栏模式切换胶囊

struct ModeToolbarPicker: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 2) {
            ForEach(AppMode.allCases) { m in
                pillButton(m)
            }
        }
        .padding(3)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color(red: 0.914, green: 0.937, blue: 0.961))
        )
    }

    @ViewBuilder
    private func pillButton(_ m: AppMode) -> some View {
        let active = state.mode == m
        Button {
            guard !state.isProcessing else { return }
            withAnimation(.easeOut(duration: 0.16)) { state.mode = m }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: m == .compress ? "archivebox.fill" : "tray.and.arrow.down.fill")
                    .font(.system(size: 12, weight: .semibold))
                Text(m.title)
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundColor(active ? Theme.accentDark : Theme.textSecondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(active ? Color.white : Color.clear)
                    .shadow(color: active ? Color.black.opacity(0.08) : .clear, radius: 2, y: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(m == .compress ? "切换到压缩文件 (⌘1)" : "切换到解压文件 (⌘2)")
    }
}

// MARK: - 明细进度条（当前文件名 + 百分比）

struct ProgressBar: View {
    let value: Double
    let currentFileName: String
    let mode: AppMode

    private var pctText: String {
        "\(Int((min(max(value, 0), 1) * 100).rounded()))%"
    }

    private var statusText: String {
        if currentFileName.isEmpty {
            return mode == .compress ? "正在准备压缩任务…" : "正在准备解压任务…"
        }
        if currentFileName.hasPrefix("正在") {
            return currentFileName
        }
        let prefix = mode == .compress ? "正在压缩：" : "正在解压："
        return prefix + currentFileName
    }

    private var stageBadgeText: String? {
        guard mode == .compress else { return nil }
        if currentFileName.contains("取消") { return "正在清理临时文件" }
        if value >= 0.99 { return "原子移出中" }
        return "安全暂存中 · 完成后生成"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text(statusText)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(Theme.accentDark)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                if let badge = stageBadgeText {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(Theme.accentDark)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(Color.white))
                        .overlay(Capsule().stroke(Theme.accentSoft, lineWidth: 1))
                }
                Text(pctText)
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundColor(Theme.accentDark)
                    .monospacedDigit()
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .background(Theme.accentTint)
            .overlay(Rectangle().fill(Theme.accentSoft).frame(height: 1), alignment: .top)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Theme.accentSoft)
                    Rectangle()
                        .fill(LinearGradient(colors: [Theme.accent, Color(red: 0.13, green: 0.83, blue: 0.93)],
                                             startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(0, geo.size.width * value))
                }
            }
            .frame(height: 5)
            .animation(.easeOut(duration: 0.16), value: value)
        }
    }
}

// MARK: - 结果提示条（成功支持「在访达中显示」/ 错误）

struct BannerView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let text = state.bannerText {
            HStack(spacing: 9) {
                Image(systemName: state.bannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(state.bannerIsError ? Theme.danger : Theme.good)
                VStack(alignment: .leading, spacing: 3) {
                    Text(text)
                        .font(.system(size: 12.5))
                        .foregroundColor(state.bannerIsError ? Theme.danger : Theme.good)
                        .lineLimit(2)
                    if let note = state.bannerNote, !state.bannerIsError {
                        Text(note)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(Theme.warnText)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Theme.warnBG))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Theme.warnBorder, lineWidth: 1))
                    }
                }
                Spacer(minLength: 6)

                if !state.bannerIsError, state.lastResultURL != nil {
                    Button {
                        state.revealLastResultInFinder()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "folder")
                                .font(.system(size: 11, weight: .semibold))
                            Text("在访达中显示")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(Theme.accentDark)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white))
                        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    state.dismissBanner()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Theme.textTertiary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .background(state.bannerIsError ? Color(red: 1.0, green: 0.95, blue: 0.96) : Theme.accentTint)
            .overlay(Rectangle().fill(state.bannerIsError
                                      ? Color(red: 1, green: 0.87, blue: 0.89)
                                      : Theme.accentSoft).frame(height: 1), alignment: .top)
        }
    }
}

// MARK: - 底部操作栏

struct FooterBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(summaryLine1)
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(summaryLine2)
                    .font(.system(size: 11.5))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 12)

            if state.isProcessing {
                Button {
                    state.cancel()
                } label: {
                    HStack(spacing: 5) {
                        Text("取消")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(Theme.textSecondary)
                        KeyCap(text: "Esc")
                    }
                    .padding(.horizontal, 14).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.controlBorder, lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            cta
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
        .background(
            LinearGradient(colors: [Color(red: 0.984, green: 0.992, blue: 0.996), Color(red: 0.957, green: 0.973, blue: 0.980)],
                           startPoint: .top, endPoint: .bottom)
        )
        .overlay(Rectangle().fill(Theme.cardBorder).frame(height: 1), alignment: .top)
    }

    @ViewBuilder
    private var cta: some View {
        let enabled = canStart
        let isProcessing = state.isProcessing
        Button {
            state.startPrimaryAction()
        } label: {
            HStack(spacing: 8) {
                if isProcessing {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: state.mode == .compress ? "archivebox.fill" : "tray.and.arrow.down.fill")
                        .font(.system(size: 14.5, weight: .semibold))
                }
                Text(isProcessing ? "处理中…" : (state.mode == .compress ? "开始压缩" : (state.extractQueueURLs.count > 1 ? "批量解压" : "开始解压")))
                    .font(.system(size: 14, weight: .bold))
                if enabled && !isProcessing {
                    Text("⌘↩")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.white.opacity(0.20)))
                }
            }
            .foregroundColor(enabled || isProcessing ? .white : Theme.disabledText)
            .padding(.horizontal, 24).padding(.vertical, 11)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(enabled || isProcessing
                          ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.accentDark],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                          : AnyShapeStyle(Theme.disabledBG))
            )
            .shadow(color: enabled ? Theme.accent.opacity(0.32) : .clear, radius: 10, y: 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private var canStart: Bool {
        if state.isProcessing { return false }
        if state.mode == .compress {
            return state.outputPlan != nil
        }
        if state.extractQueueURLs.count > 1 {
            return true
        }
        return state.extractArchiveURL != nil && !state.isLoadingPreview && state.extractPlan != nil
    }

    private var summaryLine1: String {
        if state.mode == .compress {
            return state.effectiveItems.isEmpty ? "尚未选择文件" : state.compressSummary
        }
        if state.extractQueueURLs.count > 1 {
            return "共 \(state.extractQueueURLs.count) 个压缩包待批量解压"
        }
        guard let url = state.extractArchiveURL else { return "尚未选择压缩包" }
        return "压缩包：\(url.lastPathComponent)"
    }

    private var summaryLine2: String {
        if state.mode == .compress {
            guard let plan = state.outputPlan else { return "拖入文件、按 ⌘O 选择，或直接拖到 Dock 图标" }
            let whereText: String
            if plan.isCustomOverride {
                whereText = "保存到本次指定目录"
            } else {
                whereText = plan.sameFolder ? "保存在源文件夹旁" : "保存到默认目录"
            }
            return "输出 \(state.effectiveArchiveStem).zip · \(whereText) · 编码 \(state.settings.defaultEncoding.shortName)"
        }
        if state.extractQueueURLs.count > 1 {
            let destText = state.customExtractBaseDir.map { "统一解压到 \($0.displayPath)" } ?? "各自解压到源文件夹旁（智能防套娃）"
            return "\(destText) · 自动识别编码"
        }
        guard state.extractArchiveURL != nil else { return "拖入 ZIP / RAR / 7z / TAR.* 压缩包、右键服务或按 ⌘O 选择" }
        if state.isLoadingPreview { return "正在解析压缩包内容与文件名编码…" }
        let stats = state.extractStats
        let size = ByteCountFormatter.string(fromByteCount: Int64(stats.totalBytes), countStyle: .file)
        return "编码：\(state.detection?.label ?? "识别中") · \(stats.countSummary) · \(size)"
    }
}
