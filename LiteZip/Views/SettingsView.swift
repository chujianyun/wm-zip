import SwiftUI
import AppKit

/// 设置面板（模态）。对应原型里的 settings sheet。
struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.cardBorder).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    compressSection
                    saveSection
                    cleanSection
                    extractSection
                }
                .padding(20)
            }
        }
        .frame(width: 560, height: 640)
        .background(Color.white)
    }

    // MARK: 顶部栏

    private var header: some View {
        HStack(spacing: 10) {
            Image(systemName: "gearshape.fill").font(.system(size: 15)).foregroundColor(Theme.accent)
            Text("设置").font(.system(size: 14, weight: .bold)).foregroundColor(Theme.textPrimary)
            Spacer()
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
        .background(
            LinearGradient(colors: [Color(red: 0.984, green: 0.992, blue: 0.996), Color(red: 0.949, green: 0.965, blue: 0.976)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    // MARK: 压缩

    private var compressSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionTitle("压缩")

            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "压缩格式")
                staticBox("ZIP（标准 · 推荐）")
                Text("标准 ZIP（Deflate 压缩），与 GitHub / 系统自带压缩同款结构，Windows / Mac / Linux 均可原生打开。")
                    .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
            }

            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "压缩等级")
                Picker("压缩等级", selection: binding(\.level)) {
                    ForEach(CompressionLevel.allCases) { lv in
                        Text(lv.title).tag(lv)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("「极速」不压缩仅打包，速度最快；「标准 / 极致」使用 Deflate 压缩。")
                    .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
            }

            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "默认文件名编码", badge: "核心")
                Picker("默认文件名编码", selection: binding(\.defaultEncoding)) {
                    ForEach(EncodingOption.allCases) { opt in
                        Text(opt.displayName).tag(opt)
                    }
                }
                .labelsHidden()
                Text("决定压缩包里文件名的编码方式。选「自动」时统一使用 UTF-8（带 UTF-8 标记），Windows 10/11、macOS、Linux、手机解压都能正确显示中文；只有接收方是 Windows 7 等旧系统时，才需要改为 GBK。")
                    .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 保存位置

    private var saveSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("保存位置")
            FieldLabel(text: "默认保存目录")
            HStack(spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "folder").foregroundColor(Theme.textTertiary)
                    Text(state.settings.defaultSaveDir)
                        .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(red: 0.827, green: 0.859, blue: 0.898), lineWidth: 1))

                Button { chooseSaveDir() } label: {
                    Text("浏览…").font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 16)
                }
                .frame(height: 38)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(red: 0.827, green: 0.859, blue: 0.898), lineWidth: 1))
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("智能保存规则：")
                    .font(.system(size: 11.5, weight: .bold)).foregroundColor(Theme.accentDark)
                Text("· 单个文件，或全部来自同一文件夹 → 压缩包直接保存在源文件夹旁；")
                Text("· 文件来自不同文件夹 → 保存到上面的默认目录，并在完成后自动打开该文件夹，方便复制发送。")
            }
            .font(.system(size: 11.5))
            .foregroundColor(Color(red: 0.059, green: 0.463, blue: 0.431))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accentTint))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accentSoft, lineWidth: 1))

            VStack(spacing: 0) {
                SettingsToggle(title: "完成后自动打开文件夹",
                               subtitle: "压缩完成选中压缩包，解压完成打开目标文件夹，方便查看与转发",
                               isOn: binding(\.autoOpenFolder))
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    // MARK: 智能清理

    private var cleanSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("智能清理")
            VStack(spacing: 0) {
                SettingsToggle(title: "排除系统垃圾文件",
                               subtitle: "自动跳过 .DS_Store、._ 开头的资源派生文件",
                               isOn: binding(\.excludeJunk))
                Rectangle().fill(Color(red: 0.953, green: 0.965, blue: 0.976)).frame(height: 1)
                SettingsToggle(title: "不生成 __MACOSX 文件夹",
                               subtitle: "避免 Windows 解压后出现无用的隐藏目录",
                               isOn: binding(\.noMacOSX))
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    // MARK: 解压

    private var extractSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("解压")

            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "重名文件处理")
                Picker("重名文件处理", selection: binding(\.conflictPolicy)) {
                    ForEach(ConflictPolicy.allCases) { p in
                        Text(p.title).tag(p)
                    }
                }
                .labelsHidden()
            }

            VStack(spacing: 0) {
                SettingsToggle(title: "忽略 __MACOSX 与 .DS_Store",
                               subtitle: "解压时跳过 Mac 系统垃圾文件",
                               isOn: binding(\.ignoreJunkOnExtract))
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    // MARK: 小工具

    private func sectionTitle(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11.5, weight: .bold))
            .tracking(0.6)
            .foregroundColor(Theme.textTertiary)
    }

    private func staticBox(_ text: String) -> some View {
        HStack {
            Text(text).font(.system(size: 13)).foregroundColor(Theme.textPrimary)
            Spacer()
            Image(systemName: "checkmark.circle.fill").font(.system(size: 14)).foregroundColor(Theme.accent)
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(red: 0.973, green: 0.980, blue: 0.988)))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.cardBorder, lineWidth: 1))
    }

    private func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(
            get: { state.settings[keyPath: keyPath] },
            set: { newValue in state.updateSettings { $0[keyPath: keyPath] = newValue } }
        )
    }

    private func chooseSaveDir() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择"
        if panel.runModal() == .OK, let url = panel.url {
            let path = url.path
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            let display = path.hasPrefix(home) ? "~" + path.dropFirst(home.count) : path
            state.updateSettings { $0.defaultSaveDir = String(display) }
        }
    }
}

// MARK: - 字段标签

struct FieldLabel: View {
    let text: String
    var badge: String? = nil
    var body: some View {
        HStack(spacing: 6) {
            Text(text).font(.system(size: 12.5, weight: .semibold)).foregroundColor(Theme.textSecondary)
            if let b = badge {
                Text(b).font(.system(size: 10, weight: .bold)).foregroundColor(Theme.accentDark)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(Theme.accentSoft))
            }
            Spacer()
        }
    }
}

// MARK: - 开关行

struct SettingsToggle: View {
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.textPrimary)
                Text(subtitle).font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .padding(.horizontal, 14).padding(.vertical, 11)
    }
}
