import SwiftUI

/// 字节数格式化（Int64）
func byteText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}

// MARK: - 压缩面板

struct CompressPanel: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            DropZone(
                icon: "square.and.arrow.up",
                titlePrefix: "拖拽文件或文件夹到此处，或 ",
                titleHighlight: "点击选择",
                subtitle: "自动清理系统垃圾文件 · UTF-8 文件名，各系统解压都不乱码",
                formats: ["ZIP", "支持文件夹", "最大 4GB / 文件"],
                onTap: { state.pickFiles() },
                onDropURLs: { state.addURLs($0) }
            )

            if !state.compressItems.isEmpty {
                CompressFileList()
                SmartOutputBar()
            }
        }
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

                Button { state.clearCompress() } label: {
                    Text("清空").font(.system(size: 12, weight: .semibold))
                        .foregroundColor(Theme.textTertiary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.leading, 8)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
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

    private var excluded: Bool { item.isJunk && state.settings.excludeJunk }

    var body: some View {
        HStack(spacing: 11) {
            FileGlyph(name: item.name, isDirectory: item.isDirectory)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 13.5, weight: .semibold))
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
            Text(item.isDirectory ? "文件夹" : byteText(item.byteSize))
                .font(.system(size: 12))
                .foregroundColor(Theme.textSecondary)
                .monospacedDigit()
            Button { state.removeItem(item) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundColor(Theme.textTertiary)
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .opacity(excluded ? 0.5 : 1.0)
    }
}

// MARK: - 智能输出提示条

struct SmartOutputBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let plan = state.outputPlan {
            VStack(alignment: .leading, spacing: 0) {
                outRow(icon: "mappin.and.ellipse", key: "保存到", value: plan.displayPath + "/") {
                    if state.settings.autoOpenFolder {
                        HStack(spacing: 5) {
                            Image(systemName: "folder").font(.system(size: 12, weight: .semibold))
                            Text("完成后自动打开").font(.system(size: 11.5, weight: .semibold))
                        }
                        .foregroundColor(Theme.accentDark)
                    } else {
                        Text(plan.sameFolder ? "就保存在源文件夹旁" : "保存到默认目录")
                            .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
                    }
                }

                rowDivider

                outRow(icon: "globe", key: "文件名编码",
                       value: "\(state.settings.defaultEncoding.shortName) · \(encodingHint)") {
                    Button { state.showSettings = true } label: {
                        Text("更改").font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.accentDark)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if state.settings.excludeJunk {
                    rowDivider
                    outRow(icon: "checkmark.circle", key: "已清理",
                           value: ".DS_Store · __MACOSX 等系统文件", valueColor: Theme.good) {
                        Button { state.showSettings = true } label: {
                            Text("设置").font(.system(size: 12, weight: .semibold))
                                .foregroundColor(Theme.accentDark)
                                .padding(.horizontal, 6).padding(.vertical, 2)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !plan.sameFolder {
                    HStack(spacing: 7) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 12)).foregroundColor(Theme.warnText)
                        Text("文件来自 \(plan.folderCount) 个不同文件夹，将统一保存到默认目录")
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

    private var rowDivider: some View {
        Rectangle().fill(Color(red: 0.843, green: 0.929, blue: 0.914))
            .frame(height: 1).padding(.vertical, 9)
    }

    private var encodingHint: String {
        switch state.settings.defaultEncoding {
        case .auto:     return "UTF-8 通用 · 各系统不乱码"
        case .windows:  return "仅适合旧版中文 Windows"
        case .utf8:     return "Mac / Linux / Win10+ 通用"
        case .big5:     return "繁体中文"
        case .shiftJIS: return "日文"
        case .eucKR:    return "韩文"
        }
    }

    @ViewBuilder
    private func outRow<Note: View>(icon: String, key: String, value: String,
                                    valueColor: Color = Theme.textPrimary,
                                    @ViewBuilder note: () -> Note) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(Color.white)
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.accentDark)
            }
            .frame(width: 24, height: 24)
            .shadow(color: Theme.accent.opacity(0.15), radius: 2, y: 1)

            Text(key).font(.system(size: 12.5)).foregroundColor(Theme.textSecondary)
            Text(value)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(valueColor)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)
            note()
        }
    }
}
