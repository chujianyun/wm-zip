import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 全局应用状态：串联界面与 `ZipEngine`，负责文件收集、智能保存判断、后台任务编排。
final class AppState: ObservableObject {
    @Published var mode: AppMode = .compress
    @Published var settings: AppSettings = .load()
    @Published var showSettings = false

    // 压缩
    @Published var compressItems: [CompressItem] = []
    // 解压
    @Published var extractArchiveURL: URL?
    @Published var extractEntries: [ExtractEntry] = []
    @Published var detection: DetectionResult?
    @Published var extractEncoding: EncodingOption = .auto

    // 运行状态
    @Published var isProcessing = false
    @Published var progress: Double = 0
    @Published var bannerText: String?
    @Published var bannerIsError = false

    private var cancelled = false

    // MARK: - 设置

    func updateSettings(_ transform: (inout AppSettings) -> Void) {
        transform(&settings)
        settings.save()
        objectWillChange.send()
    }

    // MARK: - 文件收集

    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = (mode == .compress)
        panel.canCreateDirectories = false
        panel.prompt = mode == .compress ? "添加" : "选择"
        if mode == .extract {
            panel.allowedContentTypes = [.zip, UTType(filenameExtension: "tar") ?? .data].compactMap { $0 }
            panel.allowsOtherFileTypes = true
        }
        if panel.runModal() == .OK { addURLs(panel.urls) }
    }

    func addURLs(_ urls: [URL]) {
        if mode == .compress { addCompressURLs(urls) }
        else if let u = urls.first { loadArchive(u) }
    }

    func addCompressURLs(_ urls: [URL]) {
        for url in urls {
            let std = url.standardizedFileURL
            guard !compressItems.contains(where: { $0.url.standardizedFileURL == std }) else { continue }
            compressItems.append(makeItem(url))
        }
        objectWillChange.send()
    }

    func removeItem(_ item: CompressItem) {
        compressItems.removeAll { $0.id == item.id }
    }

    func clearCompress() { compressItems.removeAll() }

    func resetExtract() {
        extractArchiveURL = nil; extractEntries = []; detection = nil
    }

    private func makeItem(_ url: URL) -> CompressItem {
        let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        let isDir = rv?.isDirectory ?? false
        let size = isDir ? directorySize(url) : Int64(rv?.fileSize ?? 0)
        return CompressItem(id: UUID(), url: url, isDirectory: isDir, byteSize: size,
                            isJunk: ZipEngine.isJunkName(url.lastPathComponent))
    }

    private func directorySize(_ url: URL) -> Int64 {
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: []) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in en { total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) }
        return total
    }

    // MARK: - 智能保存路径

    /// 排除将被清理的垃圾文件后的有效条目
    var effectiveItems: [CompressItem] {
        compressItems.filter { !(settings.excludeJunk && $0.isJunk) }
    }

    var skippedJunkCount: Int { compressItems.count - effectiveItems.count }

    /// 核心逻辑：单一文件夹→存源目录；跨文件夹→存默认目录并完成后自动打开
    var outputPlan: OutputPlan? {
        let real = effectiveItems
        guard !real.isEmpty else { return nil }
        let folders = Set(real.map { $0.url.resolvingSymlinksInPath().deletingLastPathComponent().path })
        if folders.count <= 1 {
            let dir = real[0].url.resolvingSymlinksInPath().deletingLastPathComponent()
            return OutputPlan(saveDirectory: dir, sameFolder: true, folderCount: max(folders.count, 1))
        }
        return OutputPlan(saveDirectory: settings.resolvedSaveDir, sameFolder: false, folderCount: folders.count)
    }

    var compressSummary: String {
        let real = effectiveItems
        guard !real.isEmpty else { return "尚未选择文件" }
        let bytes = real.reduce(Int64(0)) { $0 + $1.byteSize }
        return "共 \(real.count) 个项目 · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))"
    }

    // MARK: - 解压预览

    func loadArchive(_ url: URL) {
        extractArchiveURL = url
        extractEncoding = .auto
        refreshExtractPreview()
    }

    func refreshExtractPreview() {
        guard let url = extractArchiveURL else { return }
        do {
            let (entries, det) = try ZipEngine.shared.preview(url, encodingOption: extractEncoding)
            self.extractEntries = entries
            self.detection = det
            self.bannerText = nil
        } catch {
            showBanner(error.localizedDescription, isError: true)
        }
        objectWillChange.send()
    }

    // MARK: - 任务编排

    private func beginWork() {
        isProcessing = true; progress = 0; cancelled = false; bannerText = nil
    }
    private func finishWork(_ msg: String) { isProcessing = false; progress = 1; showBanner(msg, isError: false) }
    private func failWork(_ msg: String) { isProcessing = false; progress = 0; showBanner(msg, isError: true) }
    func cancel() { cancelled = true }

    private func showBanner(_ text: String, isError: Bool) {
        bannerText = text; bannerIsError = isError
    }

    private func runBackground(_ work: @escaping (@escaping (Double) -> Void) throws -> URL,
                               onSuccess: @escaping (URL) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report: (Double) -> Void = { p in DispatchQueue.main.async { self?.progress = p } }
            do {
                let url = try work(report)
                DispatchQueue.main.async { onSuccess(url) }
            } catch {
                let msg = error.localizedDescription
                DispatchQueue.main.async { self?.failWork(msg) }
            }
        }
    }

    func startCompress() {
        guard let plan = outputPlan, !isProcessing else { return }
        let items = effectiveItems
        let enc = settings.defaultEncoding
        let excludeJunk = settings.excludeJunk
        let level = settings.level
        let dir = plan.saveDirectory
        let autoOpen = settings.autoOpenFolder
        let baseName = uniqueArchiveName(ZipEngine.shared.defaultArchiveName(for: items), in: dir)
        beginWork()
        runBackground({ [weak self] report in
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return try ZipEngine.shared.compress(items: items, to: dir, archiveName: baseName,
                                                 encodingOption: enc, excludeJunk: excludeJunk, level: level,
                                                 progress: report, isCancelled: { self?.cancelled ?? false })
        }, onSuccess: { [weak self] url in
            self?.finishWork("已压缩到 \(url.displayPath)")
            if autoOpen { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        })
    }

    func startExtract() {
        guard let url = extractArchiveURL, !isProcessing else { return }
        let destDir = url.deletingLastPathComponent()
            .appendingPathComponent(url.deletingPathExtension().lastPathComponent, isDirectory: true)
        let enc = extractEncoding
        let ignoreJunk = settings.ignoreJunkOnExtract
        let conflict = settings.conflictPolicy
        let autoOpen = settings.autoOpenFolder
        beginWork()
        runBackground({ [weak self] report in
            try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            return try ZipEngine.shared.extract(url, to: destDir, encodingOption: enc, excludeJunk: ignoreJunk,
                                                conflict: conflict, progress: report, isCancelled: { self?.cancelled ?? false })
        }, onSuccess: { [weak self] u in
            self?.finishWork("已解压到 \(u.displayPath)")
            if autoOpen { NSWorkspace.shared.open(u) }
        })
    }

    private func uniqueArchiveName(_ base: String, in dir: URL) -> String {
        let fm = FileManager.default
        var name = base, i = 2
        while fm.fileExists(atPath: dir.appendingPathComponent(name + ".zip").path) {
            name = "\(base) \(i)"; i += 1
        }
        return name
    }
}
