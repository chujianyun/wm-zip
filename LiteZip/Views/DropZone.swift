import SwiftUI
import UniformTypeIdentifiers

/// 线程安全地收集多个 NSItemProvider 异步回调的 URL
private final class URLCollector {
    private var urls: [URL] = []
    private let lock = NSLock()
    func add(_ u: URL) { lock.lock(); urls.append(u); lock.unlock() }
    var value: [URL] { lock.lock(); defer { lock.unlock() }; return urls }
}

/// 拖拽/点击上传区。对应原型里的虚线大框。
struct DropZone: View {
    let icon: String
    let titlePrefix: String
    let titleHighlight: String
    let subtitle: String
    let formats: [String]
    let onTap: () -> Void
    let onDropURLs: ([URL]) -> Void

    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(Color.white).frame(width: 56, height: 56)
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Theme.accentSoft, lineWidth: 1))
                    .shadow(color: Theme.accent.opacity(0.18), radius: 8, y: 4)
                Image(systemName: icon)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundColor(Theme.accent)
            }
            .padding(.bottom, 2)

            (Text(titlePrefix).foregroundColor(Theme.textPrimary)
             + Text(titleHighlight).foregroundColor(Theme.accentDark))
                .font(.system(size: 15, weight: .semibold))

            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundColor(Theme.textTertiary)
                .multilineTextAlignment(.center)

            HStack(spacing: 6) {
                ForEach(formats, id: \.self) { f in
                    Text(f).font(.system(size: 11))
                        .foregroundColor(Theme.textSecondary)
                        .padding(.horizontal, 9).padding(.vertical, 3)
                        .background(Capsule().fill(Color(red: 0.93, green: 0.95, blue: 0.97)))
                        .overlay(Capsule().stroke(Theme.cardBorder, lineWidth: 1))
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
        .padding(.horizontal, 16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(isTargeted ? Theme.accentTint : Color(red: 0.98, green: 0.99, blue: 1.0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(isTargeted ? Theme.accent : Color(red: 0.83, green: 0.86, blue: 0.90),
                              style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
        )
        .contentShape(Rectangle())
        .onTapGesture { onTap() }
        .animation(.easeOut(duration: 0.15), value: isTargeted)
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
