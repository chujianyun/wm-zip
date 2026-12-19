import SwiftUI

// MARK: - 解压面板

struct ExtractPanel: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if state.extractArchiveURL == nil {
                DropZone(
                    icon: "square.and.arrow.down",
                    titlePrefix: "拖拽 .zip 压缩包到此处，或 ",
                    titleHighlight: "点击选择",
                    subtitle: "自动识别文件名编码 · 一键修复来自 Windows / 各地区的乱码文件名 · 智能防套娃建目录",
                    formats: ["ZIP", "自动识别编码", "乱码对照修复", "支持右键打开方式"],
                    shortcuts: [
                        ("⌘O", "选择压缩包"),
                        ("⌘V", "粘贴访达文件"),
                        ("⌘↩", "开始解压")
                    ],
                    onTap: { state.pickFiles() },
                    onDropURLs: { state.handleDroppedURLs($0) }
                )
            } else if state.isLoadingPreview {
                ExtractLoadingCard(archiveName: state.extractArchiveURL?.lastPathComponent ?? "压缩包")
            } else {
                DetectionBanner()
                ExtractOutputBar()
                FixCompare()
                EntryList()
            }
        }
    }
}

// MARK: - 后台解析加载态

struct ExtractLoadingCard: View {
    let archiveName: String

    var body: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.regular)
            Text("正在解析「\(archiveName)」并识别文件名编码…")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundColor(Theme.textPrimary)
            Text("大型压缩包在后台异步解析，不会卡顿界面")
                .font(.system(size: 12))
                .foregroundColor(Theme.textTertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 52)
        .card()
    }
}

// MARK: - 编码检测横幅（右上角集成内联编码选择 + 更换按钮）

struct DetectionBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white)
                Image(systemName: "character.cursor.ibeam")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.accentDark)
            }
            .frame(width: 32, height: 32)
            .shadow(color: Theme.accent.opacity(0.18), radius: 3, y: 1)

            VStack(alignment: .leading, spacing: 2) {
                (Text("已识别文件名编码：").foregroundColor(Theme.textPrimary)
                 + Text(state.detection?.label ?? "—").foregroundColor(Theme.accentDark).bold())
                    .font(.system(size: 13))
                Text(metaText)
                    .font(.system(size: 11.5))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Menu {
                    ForEach(EncodingOption.allCases) { opt in
                        Button {
                            state.extractEncoding = opt
                            state.refreshExtractPreview()
                        } label: {
                            if opt == state.extractEncoding {
                                Label(opt.displayName, systemImage: "checkmark")
                            } else {
                                Text(opt.displayName)
                            }
                        }
                    }
                } label: {
                    Text("编码：\(state.extractEncoding.shortName)")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Theme.accentDark)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color(red: 0.804, green: 0.914, blue: 0.894), lineWidth: 1))

                Button {
                    state.pickFiles()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("更换")
                    }
                }
                .buttonStyle(SubtleButtonStyle())
                .help("选择其他 .zip 压缩包（也可直接拖入窗口任意位置替换）")

                Button {
                    state.resetExtract()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundColor(Theme.textTertiary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清空当前压缩包 (⌘⌫)")
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(LinearGradient(colors: [Theme.accentTint, Color(red: 0.925, green: 0.996, blue: 1.0)],
                                     startPoint: .leading, endPoint: .trailing))
        )
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
    }

    private var metaText: String {
        let name = state.extractArchiveURL?.lastPathComponent ?? "压缩包"
        let stats = state.extractStats
        let size = ByteCountFormatter.string(fromByteCount: Int64(stats.totalBytes), countStyle: .file)
        let conf = state.detection?.confidence ?? "自动识别"
        var text = "\(name) · \(conf) · \(stats.countSummary) · \(size)"
        if stats.skippedJunkCount > 0 {
            text += "（将跳过 \(stats.skippedJunkCount) 个垃圾文件）"
        }
        return text
    }
}

// MARK: - 乱码修复对照（默认前 3 条，支持展开/收起）

struct FixCompare: View {
    @EnvironmentObject var state: AppState
    @State private var expanded = false

    private let collapsedLimit = 3
    private let expandedLimit = 30

    private var fixedEntries: [ExtractEntry] {
        state.extractEntries.filter { $0.needsFix && !(state.settings.ignoreJunkOnExtract && $0.isJunk) }
    }

    var body: some View {
        if !fixedEntries.isEmpty {
            let shown = Array(fixedEntries.prefix(expanded ? expandedLimit : collapsedLimit))
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.accent)
                    Text("文件名乱码修复预览（修复前 → 修复后）")
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.textSecondary)
                    Spacer()
                    Text("共 \(fixedEntries.count) 项")
                        .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)

                    if fixedEntries.count > collapsedLimit {
                        Button(expanded ? "收起" : "展开全部") {
                            withAnimation(.easeOut(duration: 0.16)) { expanded.toggle() }
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundColor(Theme.accentDark)
                        .buttonStyle(.plain)
                        .padding(.leading, 6)
                    }
                }
                .padding(.horizontal, 13).padding(.vertical, 9)
                .background(Color(red: 0.973, green: 0.980, blue: 0.988))

                Rectangle().fill(Theme.cardBorder).frame(height: 1)

                VStack(spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.element.id) { idx, e in
                        HStack(spacing: 8) {
                            Text(e.garbledPath)
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundColor(Theme.danger)
                                .lineLimit(1).truncationMode(.middle)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color(red: 1, green: 0.945, blue: 0.949)))
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 11, weight: .semibold)).foregroundColor(Theme.textTertiary)
                            Text(e.fixedPath)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Theme.good)
                                .lineLimit(1).truncationMode(.middle)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.925, green: 0.992, blue: 0.961)))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 13).padding(.vertical, 7)
                        if idx < shown.count - 1 {
                            Rectangle().fill(Color(red: 0.945, green: 0.961, blue: 0.973)).frame(height: 1)
                        }
                    }

                    if expanded && fixedEntries.count > expandedLimit {
                        Text("仅预览前 \(expandedLimit) 项，解压时会修复全部 \(fixedEntries.count) 处乱码")
                            .font(.system(size: 11))
                            .foregroundColor(Theme.textTertiary)
                            .padding(.vertical, 7)
                    }
                }
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
        }
    }
}

// MARK: - 压缩包内条目列表

struct EntryList: View {
    @EnvironmentObject var state: AppState

    private let maxRows = 80

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("压缩包内条目（已按 \(state.detection?.label ?? "识别编码") 解码）")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.tail)
                Spacer()
                Text("拖入新 .zip 可直接替换")
                    .font(.system(size: 11))
                    .foregroundColor(Theme.textTertiary)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color(red: 0.973, green: 0.980, blue: 0.988))

            Rectangle().fill(Theme.cardBorder).frame(height: 1)

            VStack(spacing: 0) {
                ForEach(Array(state.extractEntries.prefix(maxRows).enumerated()), id: \.element.id) { idx, e in
                    EntryRow(entry: e)
                    if idx < min(state.extractEntries.count, maxRows) - 1 {
                        Rectangle().fill(Color(red: 0.953, green: 0.965, blue: 0.976)).frame(height: 1)
                    }
                }
                if state.extractEntries.count > maxRows {
                    Text("另有 \(state.extractEntries.count - maxRows) 项未显示，解压时会全部处理")
                        .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
                        .padding(.vertical, 8)
                }
            }
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
    }
}

struct EntryRow: View {
    @EnvironmentObject var state: AppState
    let entry: ExtractEntry
    @State private var isHovered = false

    private var skipped: Bool { entry.isJunk && state.settings.ignoreJunkOnExtract }

    var body: some View {
        HStack(spacing: 11) {
            FileGlyph(name: (entry.fixedPath as NSString).lastPathComponent, isDirectory: entry.isDirectory)
            HStack(spacing: 6) {
                Text(entry.fixedPath)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(Theme.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                if skipped {
                    Text("将跳过")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(Theme.textTertiary)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Capsule().fill(Color(red: 0.93, green: 0.95, blue: 0.97)))
                }
            }
            Spacer(minLength: 8)
            Text(entry.isDirectory ? "文件夹" : byteText(Int64(entry.byteSize)))
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
                .monospacedDigit()
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .background(isHovered ? Theme.rowHover : Color.clear)
        .opacity(skipped ? 0.5 : 1.0)
        .onHover { isHovered = $0 }
    }
}

// MARK: - 解压目标提示条（智能防套娃状态 + 单次更改目标目录）

struct ExtractOutputBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let plan = state.extractPlan {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white)
                        Image(systemName: "mappin.and.ellipse")
                            .font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.accentDark)
                    }
                    .frame(width: 24, height: 24)
                    .shadow(color: Theme.accent.opacity(0.15), radius: 2, y: 1)

                    Text("解压到").font(.system(size: 12.5)).foregroundColor(Theme.textSecondary)
                    Text(plan.displayPath + "/")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)

                    if plan.isCustomOverride {
                        Button("恢复默认") {
                            state.resetCustomExtractDir()
                        }
                        .buttonStyle(SubtleButtonStyle())
                    }

                    Button("更改…") {
                        state.chooseCustomExtractDir()
                    }
                    .buttonStyle(SubtleButtonStyle())
                }

                HStack(spacing: 8) {
                    if !plan.willCreateSubfolder {
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.seal.fill").font(.system(size: 10.5))
                            Text("智能防套娃 · 单顶层目录直出")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Theme.good)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.goodSoft))
                    } else {
                        HStack(spacing: 4) {
                            Image(systemName: "folder.badge.plus").font(.system(size: 10.5))
                            Text(state.settings.smartNoNesting ? "多散文件 · 自动建同名目录" : "按同名目录解压")
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Theme.infoText)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule().fill(Theme.infoBG))
                    }

                    Spacer()

                    if state.settings.autoOpenFolder {
                        HStack(spacing: 4) {
                            Image(systemName: "folder").font(.system(size: 11, weight: .semibold))
                            Text("完成后自动打开").font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(Theme.accentDark)
                    }
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(LinearGradient(colors: [Theme.accentTint, Color(red: 0.961, green: 0.984, blue: 1.0)],
                                         startPoint: .leading, endPoint: .trailing))
            )
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
        }
    }
}
