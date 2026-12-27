import SwiftUI
import AppKit

/// 设置面板（模态，紧凑适配 580px 最小主窗高度）。
struct SettingsView: View {
    @EnvironmentObject var state: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(Theme.cardBorder).frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    compressSection
                    saveSection
                    cleanSection
                    extractSection
                    finderServiceSection
                }
                .padding(20)
            }
        }
        .frame(width: 530, height: 540)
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
            .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(
            LinearGradient(colors: [Color(red: 0.984, green: 0.992, blue: 0.996), Color(red: 0.949, green: 0.965, blue: 0.976)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    // MARK: 压缩

    private var compressSection: some View {
        VStack(alignment: .leading, spacing: 13) {
            sectionTitle("压缩 · 标准 ZIP（全平台原生兼容）")

            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "压缩等级")
                Picker("压缩等级", selection: binding(\.level)) {
                    ForEach(CompressionLevel.allCases) { lv in
                        Text(lv.title).tag(lv)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("「标准压缩」使用流式 Deflate，对已压缩的视频/图片自动回退 STORE；「极速」跳过压缩直接打包。")
                    .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: 6) {
                FieldLabel(text: "默认文件名编码", badge: "核心")
                Picker("默认文件名编码", selection: binding(\.defaultEncoding)) {
                    ForEach(EncodingOption.allCases) { opt in
                        Text(opt.displayName).tag(opt)
                    }
                }
                .labelsHidden()
                Text("选「自动」时统一使用 UTF-8（非 ASCII 置 EFS 标记），Windows 10/11、macOS、Linux 与手机解压均不乱码；仅面向 Windows 7 等旧系统时改选 GBK。")
                    .font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: 保存位置

    private var saveSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("保存位置")
            FieldLabel(text: "跨文件夹默认保存目录")
            HStack(spacing: 9) {
                HStack(spacing: 7) {
                    Image(systemName: "folder").foregroundColor(Theme.textTertiary)
                    Text(state.settings.defaultSaveDir)
                        .font(.system(size: 13)).foregroundColor(Theme.textSecondary)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.controlBorder, lineWidth: 1))

                Button { chooseSaveDir() } label: {
                    Text("浏览…").font(.system(size: 12.5, weight: .semibold)).foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 15)
                }
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.white))
                .overlay(RoundedRectangle(cornerRadius: 9).stroke(Theme.controlBorder, lineWidth: 1))
                .buttonStyle(.plain)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("智能保存规则：")
                    .font(.system(size: 11.5, weight: .bold)).foregroundColor(Theme.accentDark)
                Text("· 单个文件，或全部来自同一文件夹 → 压缩包直接保存在源文件夹旁；")
                Text("· 文件来自不同文件夹 → 保存到上方默认目录（也可在主界面单次更改保存目录）。")
            }
            .font(.system(size: 11.5))
            .foregroundColor(Color(red: 0.059, green: 0.463, blue: 0.431))
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accentTint))
            .overlay(RoundedRectangle(cornerRadius: 10).stroke(Theme.accentSoft, lineWidth: 1))

            VStack(spacing: 0) {
                SettingsToggle(title: "完成后自动打开文件夹",
                               subtitle: "压缩完成在访达选中压缩包，解压完成打开目标文件夹",
                               isOn: binding(\.autoOpenFolder))
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    // MARK: 智能清理

    private var cleanSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("智能清理")
            VStack(spacing: 0) {
                SettingsToggle(title: "压缩时排除系统垃圾文件",
                               subtitle: "自动跳过 .DS_Store、._*、Thumbs.db 等 8 类文件，且永不生成 __MACOSX 目录",
                               isOn: binding(\.excludeJunk))
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    // MARK: 解压

    private var extractSection: some View {
        VStack(alignment: .leading, spacing: 11) {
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
                SettingsToggle(title: "解压智能防套娃",
                               subtitle: "包内仅单个顶层文件夹时直出，多个散文件时自动创建同名文件夹",
                               isOn: binding(\.smartNoNesting))
                Rectangle().fill(Color(red: 0.953, green: 0.965, blue: 0.976)).frame(height: 1)
                SettingsToggle(title: "解压时忽略 __MACOSX 与 .DS_Store",
                               subtitle: "自动跳过压缩包内的系统垃圾文件",
                               isOn: binding(\.ignoreJunkOnExtract))
            }
            .background(Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.cardBorder, lineWidth: 1))
        }
    }

    // MARK: 访达右键与系统快捷键

    private var finderServiceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("访达右键与系统快捷键")

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "command.square.fill")
                        .font(.system(size: 14))
                        .foregroundColor(Theme.accentDark)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("右键直接压缩 / 批量解压")
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(Theme.textPrimary)
                        Text("在访达中选中文件/文件夹可右键「使用轻压压缩」；选中单个或多个压缩包（ZIP / RAR / 7z / TAR.*）可右键「使用轻压解压」，支持后台一键批量解压且不常驻内存。")
                            .font(.system(size: 11.5))
                            .foregroundColor(Theme.textSecondary)
                            .lineSpacing(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Rectangle().fill(Theme.accentSoft).frame(height: 1)

                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("自定义访达全局快捷键")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.accentDark)
                        Text("前往「系统设置 → 键盘 → 键盘快捷键 → 服务 → 文件和文件夹」，可为「使用轻压解压」「使用轻压压缩」绑定专属快捷键。")
                            .font(.system(size: 11))
                            .foregroundColor(Color(red: 0.059, green: 0.463, blue: 0.431))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("打开键盘设置…") {
                        openKeyboardShortcutsSettings()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Theme.accentDark)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
                    .buttonStyle(.plain)
                }

                Rectangle().fill(Theme.accentSoft).frame(height: 1)

                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("文件夹访问权限")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(Theme.accentDark)
                        Text("若访问「文稿 / 桌面 / 下载」时被系统拦截，可前往隐私设置开启轻压权限，开启后无需重复确认。")
                            .font(.system(size: 11))
                            .foregroundColor(Color(red: 0.059, green: 0.463, blue: 0.431))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    Button("打开隐私设置…") {
                        AppState.openFilesAndFoldersPrivacySettings()
                    }
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundColor(Theme.accentDark)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
                    .buttonStyle(.plain)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Theme.accentTint))
            .overlay(RoundedRectangle(cornerRadius: 11, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
        }
    }

    private func openKeyboardShortcutsSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.Keyboard-Settings.extension",
            "x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts"
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    // MARK: 小工具

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11.5, weight: .bold))
            .tracking(0.5)
            .foregroundColor(Theme.textTertiary)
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
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(Theme.textPrimary)
                Text(subtitle).font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .labelsHidden()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }
}
