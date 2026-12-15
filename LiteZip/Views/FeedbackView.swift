import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Window Screenshot Capture (No Screen Recording permission needed)

enum FeedbackWindowCapture {
    @MainActor
    static func captureKeyWindow() -> NSImage? {
        let window = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible })
        return capture(window: window)
    }

    @MainActor
    static func capture(window: NSWindow?) -> NSImage? {
        guard let view = window?.contentView else { return nil }
        let bounds = view.bounds
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        view.cacheDisplay(in: bounds, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    static func encodeJPEGDataURL(_ image: NSImage, maxDimension: CGFloat = 1600, quality: CGFloat = 0.84) -> String? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let srcW = CGFloat(cgImage.width)
        let srcH = CGFloat(cgImage.height)
        guard srcW > 0, srcH > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(srcW, srcH))
        let dstW = max(1, Int((srcW * scale).rounded()))
        let dstH = max(1, Int((srcH * scale).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: dstW,
            pixelsHigh: dstH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: dstW, height: dstH).fill()
            NSImage(cgImage: cgImage, size: NSSize(width: dstW, height: dstH))
                .draw(in: NSRect(x: 0, y: 0, width: dstW, height: dstH))
        }
        NSGraphicsContext.restoreGraphicsState()

        guard let jpegData = rep.representation(using: .jpeg, properties: [.compressionFactor: quality]) else {
            return nil
        }
        return "data:image/jpeg;base64," + jpegData.base64EncodedString()
    }
}

// MARK: - API Client

enum FeedbackSubmitError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self {
        case .message(let m): return m
        }
    }
}

enum FeedbackClient {
    static let endpoint = URL(string: "https://admin.wumingai.xyz/api/feedback")!

    static func submit(
        siteId: String,
        content: String,
        contact: String,
        screenshots: [NSImage],
        meta: [String: Any] = [:]
    ) async throws -> Int? {
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        let osVer = ProcessInfo.processInfo.operatingSystemVersion
        let osVersionStr = "\(osVer.majorVersion).\(osVer.minorVersion).\(osVer.patchVersion)"
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "x86_64"
        #endif

        let encodedShots = screenshots.prefix(3).compactMap { FeedbackWindowCapture.encodeJPEGDataURL($0) }

        var payload: [String: Any] = [
            "site": siteId,
            "content": content,
            "contact": contact,
            "appVersion": appVersion,
            "osName": "macOS",
            "osVersion": osVersionStr,
            "arch": arch,
            "screenshots": encodedShots,
        ]
        if !meta.isEmpty {
            payload["meta"] = meta
        }

        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(siteId, forHTTPHeaderField: "X-Site-Id")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw FeedbackSubmitError.message("网络响应异常")
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        if !(200...299).contains(http.statusCode) {
            let msg = (json?["error"] as? String) ?? "提交失败（HTTP \(http.statusCode)）"
            throw FeedbackSubmitError.message(msg)
        }
        return json?["id"] as? Int
    }
}

// MARK: - Feedback Sheet UI

struct FeedbackItemImage: Identifiable {
    let id = UUID()
    let image: NSImage
}

struct FeedbackSheetView: View {
    private static let contactStorageKey = "wuming_feedback_contact"

    let siteId: String
    let meta: [String: Any]
    let onSubmitted: (Int?, Bool) -> Void
    let onClose: () -> Void

    @State private var content: String = ""
    @State private var contact: String
    @State private var hasSavedContact: Bool
    @State private var images: [FeedbackItemImage]
    @State private var isSubmitting = false
    @State private var errorMessage: String?
    @State private var isTargeted = false
    @State private var previewImage: NSImage?

    private let maxImages = 3

    init(
        siteId: String,
        initialScreenshot: NSImage?,
        meta: [String: Any] = [:],
        onSubmitted: @escaping (Int?, Bool) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.siteId = siteId
        self.meta = meta
        self.onSubmitted = onSubmitted
        self.onClose = onClose
        let remembered = UserDefaults.standard.string(forKey: Self.contactStorageKey) ?? ""
        _contact = State(initialValue: remembered)
        _hasSavedContact = State(initialValue: !remembered.isEmpty)
        if let shot = initialScreenshot {
            _images = State(initialValue: [FeedbackItemImage(image: shot)])
        } else {
            _images = State(initialValue: [])
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Header
            HStack {
                Text("问题反馈")
                    .font(.system(size: 16, weight: .semibold))
                Spacer()
                Button {
                    if !isSubmitting { onClose() }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                        .frame(width: 26, height: 26)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)

            Divider()

            // Body
            VStack(alignment: .leading, spacing: 14) {
                Text("如果您在使用过程中遇到任何问题，请随时反馈给我们。您的反馈将帮助我们不断改进和优化产品。")
                    .font(.system(size: 13))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                ZStack(alignment: .topLeading) {
                    if content.isEmpty {
                        Text("请描述您遇到的问题、复现步骤或改进建议...")
                            .font(.system(size: 13.5))
                            .foregroundColor(.secondary.opacity(0.65))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .allowsHitTesting(false)
                    }
                    TextEditor(text: $content)
                        .font(.system(size: 13.5))
                        .scrollContentBackground(.hidden)
                        .padding(6)
                        .frame(minHeight: 110, maxHeight: 150)
                }
                .background(Color(nsColor: .textBackgroundColor))
                .cornerRadius(10)
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(Color(red: 0.13, green: 0.77, blue: 0.37), lineWidth: 1.5)
                )

                VStack(alignment: .leading, spacing: 5) {
                    TextField("联系方式（选填，微信或邮箱，填一次后续自动记住）", text: $contact)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color(nsColor: .controlBackgroundColor))
                        .cornerRadius(8)
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                        )
                    HStack {
                        Text(
                            hasSavedContact && !contact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? "已自动填入上次保存的联系方式，可直接修改或清空"
                                : "选填：填写一次后本机将自动记住，下次反馈无需重复填写"
                        )
                        .font(.system(size: 11.5))
                        .foregroundColor(.secondary)
                        Spacer()
                        if !contact.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button("清空") {
                                contact = ""
                                hasSavedContact = false
                                UserDefaults.standard.removeObject(forKey: Self.contactStorageKey)
                            }
                            .font(.system(size: 11.5))
                            .buttonStyle(.link)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("屏幕截图（最多 \(maxImages) 张）：")
                            .font(.system(size: 13, weight: .medium))
                        Spacer()
                        if images.count < maxImages {
                            Button("粘贴剪贴板图片") {
                                pasteImageFromClipboard()
                            }
                            .font(.system(size: 11.5))
                            .buttonStyle(.link)
                        }
                    }

                    HStack(spacing: 10) {
                        ForEach(images) { item in
                            ZStack(alignment: .topTrailing) {
                                Image(nsImage: item.image)
                                    .resizable()
                                    .aspectRatio(contentMode: .fill)
                                    .frame(width: 112, height: 86)
                                    .clipped()
                                    .cornerRadius(9)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 9)
                                            .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                                    )
                                    .onTapGesture {
                                        previewImage = item.image
                                    }

                                Button {
                                    images.removeAll { $0.id == item.id }
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 16))
                                        .symbolRenderingMode(.palette)
                                        .foregroundStyle(.white, Color.black.opacity(0.7))
                                }
                                .buttonStyle(.plain)
                                .padding(4)
                            }
                        }

                        if images.count < maxImages {
                            Button {
                                pickImages()
                            } label: {
                                VStack(spacing: 5) {
                                    Image(systemName: "plus")
                                        .font(.system(size: 16, weight: .medium))
                                    Text("点击添加，或拖拽\n图片到此区域")
                                        .font(.system(size: 11))
                                        .multilineTextAlignment(.center)
                                }
                                .foregroundColor(.secondary)
                                .frame(width: 116, height: 86)
                                .background(isTargeted ? Color.green.opacity(0.08) : Color(nsColor: .controlBackgroundColor).opacity(0.6))
                                .cornerRadius(9)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 9)
                                        .stroke(
                                            isTargeted ? Color.green : Color.secondary.opacity(0.35),
                                            style: StrokeStyle(lineWidth: 1.2, dash: [5, 3])
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .onDrop(of: [.fileURL, .image], isTargeted: $isTargeted) { providers in
                                handleDrop(providers)
                            }
                        }
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.system(size: 12.5))
                        .foregroundColor(.red)
                }
            }
            .padding(20)

            Divider()

            // Footer (no history link per spec)
            HStack(spacing: 10) {
                Spacer()
                Button("取消") {
                    onClose()
                }
                .keyboardShortcut(.cancelAction)
                .disabled(isSubmitting)

                Button {
                    submitFeedback()
                } label: {
                    HStack(spacing: 6) {
                        if isSubmitting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isSubmitting ? "提交中..." : "提交")
                    }
                    .frame(minWidth: 56)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.09, green: 0.64, blue: 0.29))
                .disabled(isSubmitting || content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .frame(width: 480)
        .sheet(isPresented: Binding(get: { previewImage != nil }, set: { if !$0 { previewImage = nil } })) {
            if let img = previewImage {
                VStack(spacing: 12) {
                    Image(nsImage: img)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: 760, maxHeight: 520)
                        .cornerRadius(8)
                    Button("关闭预览") { previewImage = nil }
                }
                .padding(20)
            }
        }
    }

    private func pickImages() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        if panel.runModal() == .OK {
            for url in panel.urls {
                guard images.count < maxImages else { break }
                if let img = NSImage(contentsOf: url) {
                    images.append(FeedbackItemImage(image: img))
                }
            }
        }
    }

    private func pasteImageFromClipboard() {
        guard images.count < maxImages else { return }
        if let img = NSImage(pasteboard: NSPasteboard.general) {
            images.append(FeedbackItemImage(image: img))
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        var accepted = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                accepted = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data,
                       let url = URL(dataRepresentation: data, relativeTo: nil),
                       let img = NSImage(contentsOf: url) {
                        DispatchQueue.main.async {
                            if images.count < maxImages {
                                images.append(FeedbackItemImage(image: img))
                            }
                        }
                    }
                }
            }
        }
        return accepted
    }

    private func submitFeedback() {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSubmitting = true
        errorMessage = nil
        let shots = images.map { $0.image }
        let contactText = contact.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let fbId = try await FeedbackClient.submit(
                    siteId: siteId,
                    content: trimmed,
                    contact: contactText,
                    screenshots: shots,
                    meta: meta
                )
                await MainActor.run {
                    if !contactText.isEmpty {
                        UserDefaults.standard.set(contactText, forKey: Self.contactStorageKey)
                    }
                    isSubmitting = false
                    onSubmitted(fbId, !contactText.isEmpty)
                    onClose()
                }
            } catch {
                await MainActor.run {
                    isSubmitting = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
