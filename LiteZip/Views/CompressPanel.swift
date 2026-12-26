import SwiftUI

/// 字节数格式化（Int64）
func byteText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

// MARK: - 压缩面板

struct CompressPanel: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let zipURL = state.pendingZipRouteURL, state.compressItems.isEmpty {
                SmartZipRouteBanner(zipURL: zipURL)
            }

            if state.compressItems.isEmpty {
                DropZone(
                    icon: "square.and.arrow.up",
                    titlePrefix: "拖拽文件或文件夹到此处，或 ",
                    titleHighlight: "点击选择",
                    subtitle: "自动清理 .DS_Store / __MACOSX 等 8 类系统垃圾 · UTF-8 文件名各系统不乱码",
                    formats: ["标准 ZIP", "支持文件夹", "最大 4GB / 文件", "支持拖到 Dock 图标"],
                    shortcuts: [
                        ("⌘O", "选择文件"),
                        ("⌘V", "粘贴访达文件"),
                        ("⌘↩", "开始压缩")
                    ],
                    onTap: { state.pickFiles() },
                    onDropURLs: { state.handleDroppedURLs($0) }
                )
            } else {
                CompactDropStrip(
                    onTap: { state.pickFiles() },
                    onClear: { state.clearCompress() }
                )
                .disabled(state.isProcessing)
                .opacity(state.isProcessing ? 0.55 : 1.0)
                CompressFileList()
                SmartOutputBar()
                    .disabled(state.isProcessing)
                    .opacity(state.isProcessing ? 0.72 : 1.0)
            }
        }
    }
}

// MARK: - 单 ZIP 拖入压缩页智能分流提示条

struct SmartZipRouteBanner: View {
    @EnvironmentObject var state: AppState
    let zipURL: URL

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb.fill")
                .font(.system(size: 14))
                .foregroundColor(Theme.infoText)

            (Text("检测到单个压缩包 ")
             + Text(zipURL.lastPathComponent).bold()
             + Text("，是否切换到「解压文件」预览内容？"))
                .font(.system(size: 12.5))
                .foregroundColor(Theme.infoText)
                .lineLimit(2)

            Spacer(minLength: 8)

            Button("去解压预览") {
                state.switchPendingZipToExtract()
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.infoText))
            .buttonStyle(.plain)

            Button("继续压缩") {
                state.keepPendingZipForCompress()
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(Theme.infoText)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.infoBG))
        .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.infoBorder, lineWidth: 1))
    }
}

// MARK: - 文件类型图标

struct FileGlyph: View {
    let name: String
    let isDirectory: Bool

    var body: some View {
        let g = Self.glyph(name: name, isDirectory: isDirectory)
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous).fill(g.bg)
            Image(systemName: g.symbol)
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(g.fg)
        }
        .frame(width: 32, height: 32)
    }

    static func glyph(name: String, isDirectory: Bool) -> (symbol: String, bg: Color, fg: Color) {
        if isDirectory {
            return ("folder.fill", Color(red: 0.996, green: 0.953, blue: 0.780), Color(red: 0.706, green: 0.325, blue: 0.035))
        }
        let ext = (name as NSString).pathExtension.lowercased()
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "tiff", "bmp":
            return ("photo", Color(red: 0.988, green: 0.906, blue: 0.953), Color(red: 0.745, green: 0.094, blue: 0.365))
        case "xls", "xlsx", "csv", "numbers":
            return ("tablecells", Color(red: 0.859, green: 0.918, blue: 0.992), Color(red: 0.114, green: 0.306, blue: 0.847))
        case "doc", "docx", "pdf", "txt", "md", "pages", "rtf":
            return ("doc.text", Color(red: 0.859, green: 0.918, blue: 0.992), Color(red: 0.114, green: 0.306, blue: 0.847))
        case "zip", "rar", "7z", "gz", "tar":
            return ("archivebox", Color(red: 0.863, green: 0.988, blue: 0.867), Color(red: 0.082, green: 0.502, blue: 0.239))
        default:
            return ("doc", Color(red: 0.933, green: 0.949, blue: 0.969), Color(red: 0.278, green: 0.333, blue: 0.412))
        }
    }
}

// MARK: - 已选文件列表

struct CompressFileList: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(headerText)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                Spacer()
                Button { state.pickFiles() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                        Text("继续添加").font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundColor(Theme.accentDark)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(state.isProcessing)
                .opacity(state.isProcessing ? 0.45 : 1.0)
            }
            .padding(.horizontal, 14).padding(.vertical, 9)
            .background(Color(red: 0.973, green: 0.980, blue: 0.988))

            Rectangle().fill(Theme.cardBorder).frame(height: 1)

            VStack(spacing: 0) {
                ForEach(Array(state.compressItems.enumerated()), id: \.element.id) { idx, item in
                    CompressRow(item: item)
                    if idx < state.compressItems.count - 1 {
                        Rectangle().fill(Color(red: 0.953, green: 0.965, blue: 0.976))
                            .frame(height: 1).padding(.leading, 57)
                    }
                }
            }
        }
        .background(Color.white)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
    }

    private var headerText: String {
        let real = state.effectiveItems.count
        let skip = state.skippedJunkCount
        var t = "已选择 \(real) 个项目"
        if skip > 0 { t += " · \(skip) 个系统文件将被排除" }
        return t
    }
}

struct CompressRow: View {
    @EnvironmentObject var state: AppState
    let item: CompressItem

    @State private var isHovered = false
    @State private var isRemoveHovered = false

    private var excluded: Bool { item.isJunk && state.settings.excludeJunk }

    private var sizeLabel: String {
        if item.isDirectory {
            if let bytes = item.byteSize {
                return "文件夹 · \(byteText(bytes))"
            }
            return "文件夹 · 计算中…"
        }
        return byteText(item.byteSize ?? 0)
    }

    var body: some View {
        HStack(spacing: 11) {
            FileGlyph(name: item.name, isDirectory: item.isDirectory)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.middle)
                    if excluded {
                        Text("已排除")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(Theme.textTertiary)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color(red: 0.93, green: 0.95, blue: 0.97)))
                    }
                }
                Text(item.folder)
                    .font(.system(size: 11.5))
                    .foregroundColor(Theme.textTertiary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Text(sizeLabel)
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
                .monospacedDigit()
            Button { state.removeItem(item) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundColor(isRemoveHovered ? Theme.danger : Theme.textTertiary)
                    .frame(width: 24, height: 24)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(isRemoveHovered ? Color(red: 0.996, green: 0.886, blue: 0.886) : Color.clear)
                    )
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(state.isProcessing)
            .opacity(state.isProcessing ? 0.2 : (isHovered ? 1.0 : 0.4))
            .onHover { isRemoveHovered = $0 }
            .help("从列表移除")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(isHovered ? Theme.rowHover : Color.clear)
        .opacity(excluded ? 0.5 : 1.0)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - 智能输出配置条（支持内联改包名 / 单次改目录 / 内联切换编码与垃圾过滤）

struct SmartOutputBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let plan = state.outputPlan {
            VStack(alignment: .leading, spacing: 0) {
                // Row 1: 内联编辑压缩包文件名
                HStack(spacing: 10) {
                    rowIcon("tag")
                    Text("压缩包名")
                        .font(.system(size: 12.5))
                        .foregroundColor(Theme.textSecondary)
                        .frame(width: 66, alignment: .leading)

                    HStack(spacing: 4) {
                        TextField("默认自动命名", text: Binding(
                            get: { state.customArchiveName },
                            set: { state.updateCustomArchiveName($0) }
                        ))
                        .textFieldStyle(.plain)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)

                        Text(".zip")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.textTertiary)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .frame(maxWidth: 320)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color(red: 0.804, green: 0.914, blue: 0.894), lineWidth: 1))

                    Spacer(minLength: 8)
                    Text("重名自动递增编号")
                        .font(.system(size: 11))
                        .foregroundColor(Theme.textTertiary)
                }

                rowDivider

                // Row 2: 保存路径 + 单次更改目录
                HStack(spacing: 10) {
                    rowIcon("mappin.and.ellipse")
                    Text("保存到")
                        .font(.system(size: 12.5))
                        .foregroundColor(Theme.textSecondary)
                        .frame(width: 66, alignment: .leading)

                    Text(plan.displayPath + "/")
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundColor(Theme.textPrimary)
                        .lineLimit(1).truncationMode(.middle)

                    Spacer(minLength: 8)

                    if plan.isCustomOverride {
                        Button("恢复智能路径") {
                            state.resetCustomCompressSaveDir()
                        }
                        .buttonStyle(SubtleButtonStyle())
                    } else if state.settings.autoOpenFolder {
                        HStack(spacing: 4) {
                            Image(systemName: "folder").font(.system(size: 11, weight: .semibold))
                            Text("完成后自动打开").font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(Theme.accentDark)
                    }

                    Button("更改目录…") {
                        state.chooseCustomCompressSaveDir()
                    }
                    .buttonStyle(SubtleButtonStyle())
                }

                rowDivider

                // Row 3: 内联文件名编码下拉 + 系统垃圾过滤开关
                HStack(spacing: 10) {
                    rowIcon("globe")
                    Text("文件名编码")
                        .font(.system(size: 12.5))
                        .foregroundColor(Theme.textSecondary)
                        .frame(width: 66, alignment: .leading)

                    Menu {
                        ForEach(EncodingOption.allCases) { opt in
                            Button {
                                state.updateSettings { $0.defaultEncoding = opt }
                            } label: {
                                if opt == state.settings.defaultEncoding {
                                    Label(opt.displayName, systemImage: "checkmark")
                                } else {
                                    Text(opt.displayName)
                                }
                            }
                        }
                    } label: {
                        Text("\(state.settings.defaultEncoding.shortName) · \(encodingHint)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.accentDark)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(Color(red: 0.804, green: 0.914, blue: 0.894), lineWidth: 1))

                    Spacer(minLength: 8)

                    HStack(spacing: 7) {
                        Text("自动清理垃圾")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(state.settings.excludeJunk ? Theme.good : Theme.textSecondary)
                        Toggle("", isOn: Binding(
                            get: { state.settings.excludeJunk },
                            set: { val in state.updateSettings { $0.excludeJunk = val } }
                        ))
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .labelsHidden()
                    }
                    .help("自动跳过 .DS_Store、._*、Thumbs.db 等 8 类系统垃圾文件，且不生成 __MACOSX 目录")
                }

                if !plan.sameFolder && !plan.isCustomOverride {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundColor(Theme.warnText)
                        Text("文件来自 \(plan.folderCount) 个不同文件夹，将统一保存到默认目录（也可点击上方「更改目录…」单次指定）")
                            .font(.system(size: 11.5)).foregroundColor(Theme.warnText)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.warnBG))
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(Theme.warnBorder, lineWidth: 1))
                    .padding(.top, 10)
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

    private func rowIcon(_ name: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.white)
            Image(systemName: name)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(Theme.accentDark)
        }
        .frame(width: 24, height: 24)
        .shadow(color: Theme.accent.opacity(0.15), radius: 2, y: 1)
    }

    private var rowDivider: some View {
        Rectangle().fill(Color(red: 0.843, green: 0.929, blue: 0.914))
            .frame(height: 1).padding(.vertical, 9)
    }

    private var encodingHint: String {
        switch state.settings.defaultEncoding {
        case .auto:     return "UTF-8 通用"
        case .windows:  return "旧版中文 Windows"
        case .utf8:     return "跨系统通用"
        case .big5:     return "繁体中文"
        case .shiftJIS: return "日文"
        case .eucKR:    return "韩文"
        }
    }
}
