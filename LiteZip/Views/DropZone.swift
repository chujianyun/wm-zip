import SwiftUI
import UniformTypeIdentifiers

/// 线程安全地收集多个 NSItemProvider 异步回调的 URL
private final class URLCollector {
    private var urls: [URL] = []
    private let lock = NSLock()
    func add(_ u: URL) { lock.lock(); urls.append(u); lock.unlock() }
    var value: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

/// 空状态全高居中拖拽区（自适应撑满工作区，消除大块留白）。
struct DropZone: View {
    let icon: String
    let titlePrefix: String
    let titleHighlight: String
    let subtitle: String
    let formats: [String]
    let shortcuts: [(key: String, label: String)]
    let onTap: () -> Void
    let onDropURLs: ([URL]) -> Void

    @State private var isTargeted = false
    @State private var isHovered = false

    var body: some View {
        VStack(spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white).frame(width: 58, height: 58)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
                    .shadow(color: Theme.accent.opacity(0.20), radius: 10, y: 4)
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundColor(Theme.accent)
            }
            .padding(.bottom, 2)

            (Text(titlePrefix).foregroundColor(Theme.textPrimary)
             + Text(titleHighlight).foregroundColor(Theme.accentDark))
                .font(.system(size: 15.5, weight: .semibold))

            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundColor(Theme.textTertiary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            HStack(spacing: 6) {
                ForEach(formats, id: \.self) { f in
                    Text(f).font(.system(size: 11, weight: .medium))
                        .foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 10).padding(.vertical, 3.5)
                        .background(Capsule().fill(Color(red: 0.93, green: 0.95, blue: 0.97)))
                        .overlay(Capsule().stroke(Theme.cardBorder, lineWidth: 1))
                }
            }
            .padding(.top, 2)

            if !shortcuts.isEmpty {
                HStack(spacing: 14) {
                    ForEach(shortcuts, id: \.key) { sc in
                        HStack(spacing: 5) {
                            KeyCap(text: sc.key)
                            Text(sc.label)
                                .font(.system(size: 11.5))
                                .foregroundColor(Theme.textTertiary)
                        }
                    }
                }
                .padding(.top, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 28)
        .padding(.horizontal, 20)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill((isTargeted || isHovered) ? Theme.accentTint : Color(red: 0.984, green: 0.992, blue: 0.998))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder((isTargeted || isHovered) ? Theme.accent : Theme.controlBorder,
                              style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { onTap() }
        .animation(.easeOut(duration: 0.15), value: isTargeted)
        .animation(.easeOut(duration: 0.15), value: isHovered)
        .onDrop(of: [UTType.fileURL], isTargeted: $isTargeted) { providers in
            Self.loadURLs(from: providers, completion: onDropURLs)
            return true
        }
    }

    static func loadURLs(from providers: [NSItemProvider], completion: @escaping ([URL]) -> Void) {
        let collector = URLCollector()
        let group = DispatchGroup()
        for p in providers {
            group.enter()
            _ = p.loadObject(ofClass: URL.self) { obj, _ in
                if let u = obj { collector.add(u) }
                group.leave()
            }
        }
        group.notify(queue: .main) { completion(collector.value) }
    }
}

/// 压缩列表非空时的紧凑单行拖拽/添加条（释放首屏空间给列表与输出卡）。
struct CompactDropStrip: View {
    let onTap: () -> Void
    let onClear: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.white)
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(Theme.accentDark)
            }
            .frame(width: 28, height: 28)

            (Text("拖入更多文件或文件夹，或 ").foregroundColor(Theme.textSecondary)
             + Text("点击继续添加").foregroundColor(Theme.accentDark).bold())
                .font(.system(size: 12.5))

            HStack(spacing: 4) {
                Text("支持").font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
                KeyCap(text: "⌘V")
                Text("粘贴").font(.system(size: 11.5)).foregroundColor(Theme.textTertiary)
            }

            Spacer(minLength: 8)

            Button {
                onClear()
            } label: {
                HStack(spacing: 4) {
                    Text("清空")
                    KeyCap(text: "⌘⌫")
                }
            }
            .buttonStyle(SubtleButtonStyle())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isHovered ? Theme.accentTint : Color(red: 0.976, green: 0.988, blue: 0.992))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(isHovered ? Theme.accent : Theme.controlBorder,
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        )
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture { onTap() }
        .animation(.easeOut(duration: 0.14), value: isHovered)
    }
}

/// 整窗全局拖放悬停蒙层
struct GlobalDropOverlay: View {
    let mode: AppMode
    let hasExtractArchive: Bool

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 56, height: 56)
                    .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
                    .shadow(color: Theme.accent.opacity(0.24), radius: 10, y: 4)
                Image(systemName: mode == .compress ? "square.and.arrow.up" : "square.and.arrow.down")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundColor(Theme.accent)
            }

            Text(title)
                .font(.system(size: 15.5, weight: .bold))
                .foregroundColor(Theme.accentDark)

            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundColor(Theme.textSecondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.accentTint.opacity(0.94))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Theme.accent, style: StrokeStyle(lineWidth: 2.5, dash: [8, 5]))
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(12)
        .allowsHitTesting(false)
    }

    private var title: String {
        if mode == .compress {
            return "松开即可添加到压缩列表"
        }
        return hasExtractArchive ? "松开即可替换为新的压缩包并预览" : "松开即可识别编码并预览压缩包"
    }

    private var subtitle: String {
        if mode == .compress {
            return "支持文件与文件夹 · 拖入单个 .zip 将提示是否切换到解压"
        }
        return "仅支持 .zip 压缩包 · 自动识别 GBK / Big5 / Shift-JIS / UTF-8"
    }
}
