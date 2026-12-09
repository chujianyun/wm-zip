import SwiftUI

// MARK: - 解压面板

struct ExtractPanel: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if state.extractArchiveURL == nil {
                DropZone(
                    icon: "square.and.arrow.down",
                    titlePrefix: "拖拽压缩包到此处，或 ",
                    titleHighlight: "点击选择",
                    subtitle: "自动识别文件名编码 · 一键修复来自 Windows / 各地区的乱码文件名",
                    formats: ["ZIP", "自动识别编码", "修复乱码"],
                    onTap: { state.pickFiles() },
                    onDropURLs: { state.addURLs($0) }
                )
            } else {
                DetectionBanner()
                FixCompare()
                EntryList()
                ExtractOutputBar()

                HStack {
                    Button {
                        state.resetExtract()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold))
                            Text("重新选择压缩包").font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundColor(Theme.textSecondary)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    Spacer()
                }
            }
        }
    }
}

// MARK: - 编码检测横幅

struct DetectionBanner: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 9).fill(Color.white)
                Image(systemName: "character.cursor.ibeam")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(Theme.accentDark)
            }
            .frame(width: 30, height: 30)
            .shadow(color: Theme.accent.opacity(0.18), radius: 3, y: 1)

            VStack(alignment: .leading, spacing: 2) {
                (Text("已识别文件名编码：").foregroundColor(Theme.textPrimary)
                 + Text(state.detection?.label ?? "—").foregroundColor(Theme.accentDark).bold())
                    .font(.system(size: 13))
                Text(metaText)
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)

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
                HStack(spacing: 4) {
                    Text("手动更改").font(.system(size: 12, weight: .semibold))
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold))
                }
                .foregroundColor(Theme.accentDark)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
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
        let real = state.extractEntries.filter { !$0.isJunk }
        let bytes = real.reduce(UInt64(0)) { $0 + $1.byteSize }
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        let conf = state.detection?.confidence ?? "自动识别"
        return "\(name) · \(conf) · 共 \(real.count) 个文件 · \(size)"
    }
}

// MARK: - 乱码修复对照

struct FixCompare: View {
    @EnvironmentObject var state: AppState

    private var fixedEntries: [ExtractEntry] {
        state.extractEntries.filter { $0.needsFix && !$0.isJunk }
    }

    var body: some View {
        if !fixedEntries.isEmpty {
            let shown = Array(fixedEntries.prefix(6))
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.accent)
                    Text("文件名乱码修复预览")
                        .font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.textSecondary)
                    Spacer()
                    Text("共 \(fixedEntries.count) 项")
                        .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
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
                                .foregroundColor(Color(red: 0.016, green: 0.471, blue: 0.341))
                                .lineLimit(1).truncationMode(.middle)
                                .padding(.horizontal, 8).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Color(red: 0.925, green: 0.992, blue: 0.961)))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 13).padding(.vertical, 8)
                        if idx < shown.count - 1 {
                            Rectangle().fill(Color(red: 0.945, green: 0.961, blue: 0.973)).frame(height: 1)
                        }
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
                Text("压缩包内文件（已按 \(state.detection?.label ?? "识别编码") 正确解码）")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                    .lineLimit(1).truncationMode(.tail)
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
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
        .opacity(skipped ? 0.5 : 1.0)
    }
}

// MARK: - 解压目标提示条

struct ExtractOutputBar: View {
    @EnvironmentObject var state: AppState

    private var destDir: URL {
        guard let url = state.extractArchiveURL else { return URL(fileURLWithPath: NSHomeDirectory()) }
        return url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent, isDirectory: true)
    }

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 7).fill(Color.white)
                Image(systemName: "mappin.and.ellipse")
                    .font(.system(size: 12, weight: .semibold)).foregroundColor(Theme.accentDark)
            }
            .frame(width: 24, height: 24)
            .shadow(color: Theme.accent.opacity(0.15), radius: 2, y: 1)

            Text("解压到").font(.system(size: 12.5)).foregroundColor(Theme.textSecondary)
            Text(destDir.path.displayPath + "/")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundColor(Theme.textPrimary)
                .lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 8)

            if state.settings.autoOpenFolder {
                HStack(spacing: 5) {
                    Image(systemName: "folder").font(.system(size: 12, weight: .semibold))
                    Text("完成后自动打开").font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundColor(Theme.accentDark)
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
