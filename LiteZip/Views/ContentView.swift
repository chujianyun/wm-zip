import SwiftUI

/// 主界面外壳：模式切换标签 + 内容面板 + 进度条 + 提示条 + 底部操作栏。
struct ContentView: View {
    @EnvironmentObject var state: AppState
    @State private var showFeedback = false
    @State private var feedbackScreenshot: NSImage?

    var body: some View {
        VStack(spacing: 0) {
            ModeTabBar()
            Rectangle().fill(Theme.cardBorder).frame(height: 1)

            ScrollView {
                Group {
                    if state.mode == .compress {
                        CompressPanel()
                    } else {
                        ExtractPanel()
                    }
                }
                .padding(.horizontal, 22)
                .padding(.top, 20)
                .padding(.bottom, 12)
                .frame(maxWidth: .infinity)
            }
            .background(
                LinearGradient(colors: [Color.white, Color(red: 0.988, green: 0.992, blue: 0.996)],
                               startPoint: .top, endPoint: .bottom)
            )

            if state.isProcessing {
                ProgressBar(value: state.progress)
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
                    let base = fbId.map { "感谢反馈！我们已收到（编号 #\($0)）" } ?? "感谢反馈，我们已收到！"
                    state.bannerText = savedContact ? "\(base)，联系方式已记住，下次无需重复填写" : base
                },
                onClose: {
                    showFeedback = false
                }
            )
        }
        .toolbar {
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
                .help("设置")
            }
        }
    }
}

// MARK: - 模式切换标签

struct ModeTabBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 4) {
            ForEach(AppMode.allCases) { m in
                tab(m)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 8)
        .background(Color.white)
    }

    @ViewBuilder
    private func tab(_ m: AppMode) -> some View {
        let active = state.mode == m
        Button {
            guard !state.isProcessing else { return }
            withAnimation(.easeOut(duration: 0.18)) { state.mode = m }
        } label: {
            VStack(spacing: 9) {
                HStack(spacing: 8) {
                    Image(systemName: m == .compress ? "archivebox.fill" : "tray.and.arrow.down.fill")
                        .font(.system(size: 15, weight: .semibold))
                    Text(m.title)
                        .font(.system(size: 14, weight: .semibold))
                }
                .foregroundColor(active ? Theme.accentDark : Theme.textSecondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 10)

                Capsule()
                    .fill(active
                          ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Color(red: 0.13, green: 0.83, blue: 0.93)],
                                                         startPoint: .leading, endPoint: .trailing))
                          : AnyShapeStyle(Color.clear))
                    .frame(width: 52, height: 3)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 进度条

struct ProgressBar: View {
    let value: Double
    var body: some View {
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
        .animation(.easeOut(duration: 0.2), value: value)
    }
}

// MARK: - 顶部提示条（成功 / 错误）

struct BannerView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let text = state.bannerText {
            HStack(spacing: 9) {
                Image(systemName: state.bannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(state.bannerIsError ? Theme.danger : Theme.good)
                Text(text)
                    .font(.system(size: 12.5))
                    .foregroundColor(state.bannerIsError ? Theme.danger : Theme.good)
                    .lineLimit(2)
                Spacer(minLength: 6)
                Button {
                    state.bannerText = nil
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
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1)
                Text(summaryLine2)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)

            if state.isProcessing {
                Button {
                    state.cancel()
                } label: {
                    Text("取消")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 16).padding(.vertical, 11)
                        .background(RoundedRectangle(cornerRadius: 11).stroke(Color(red: 0.83, green: 0.86, blue: 0.90), lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            cta
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 15)
        .background(
            LinearGradient(colors: [Color(red: 0.984, green: 0.992, blue: 0.996), Color(red: 0.957, green: 0.973, blue: 0.980)],
                           startPoint: .top, endPoint: .bottom)
        )
        .overlay(Rectangle().fill(Theme.cardBorder).frame(height: 1), alignment: .top)
    }

    @ViewBuilder
    private var cta: some View {
        let enabled = canStart
        Button {
            if state.mode == .compress { state.startCompress() } else { state.startExtract() }
        } label: {
            HStack(spacing: 9) {
                if state.isProcessing {
                    ProgressView().controlSize(.small).tint(.white)
                } else {
                    Image(systemName: state.mode == .compress ? "archivebox.fill" : "tray.and.arrow.down.fill")
                        .font(.system(size: 15, weight: .semibold))
                }
                Text(state.isProcessing ? "处理中…" : (state.mode == .compress ? "开始压缩" : "开始解压"))
                    .font(.system(size: 14.5, weight: .bold))
            }
            .foregroundColor(.white)
            .padding(.horizontal, 28).padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(enabled
                          ? AnyShapeStyle(LinearGradient(colors: [Theme.accent, Color(red: 0.05, green: 0.65, blue: 0.63)],
                                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                          : AnyShapeStyle(Color(red: 0.72, green: 0.76, blue: 0.81)))
            )
            .shadow(color: enabled ? Theme.accent.opacity(0.34) : .clear, radius: 10, y: 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }

    private var canStart: Bool {
        if state.isProcessing { return false }
        return state.mode == .compress ? (state.outputPlan != nil) : (state.extractArchiveURL != nil)
    }

    private var summaryLine1: String {
        if state.mode == .compress {
            return state.effectiveItems.isEmpty ? "尚未选择文件" : state.compressSummary
        }
        guard let url = state.extractArchiveURL else { return "尚未选择压缩包" }
        return "压缩包：\(url.lastPathComponent)"
    }

    private var summaryLine2: String {
        if state.mode == .compress {
            guard let plan = state.outputPlan else { return "拖入文件或文件夹即可开始" }
            let where_ = plan.sameFolder ? "保存在源文件夹旁" : "保存到默认目录 · 完成后自动打开"
            return "\(where_) · 编码 \(state.settings.defaultEncoding.shortName)"
        }
        guard state.extractArchiveURL != nil else { return "拖入压缩包即可开始" }
        let real = state.extractEntries.filter { !$0.isJunk }
        let bytes = real.reduce(UInt64(0)) { $0 + $1.byteSize }
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        return "编码：\(state.detection?.label ?? "识别中") · \(real.count) 个文件 · \(size)"
    }
}
