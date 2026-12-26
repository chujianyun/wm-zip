import Foundation
import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 全局应用状态：串联界面与 `ZipEngine`，负责文件收集、智能保存/防套娃判断、异步预览与后台任务编排。
final class AppState: ObservableObject {
    @Published var mode: AppMode = .compress
    @Published var settings: AppSettings = .load()
    @Published var showSettings = false

    // 压缩
    @Published var compressItems: [CompressItem] = []
    @Published var customArchiveName: String = ""
    @Published var customCompressSaveDir: URL?
    @Published var pendingZipRouteURL: URL?

    // 解压
    @Published var extractArchiveURL: URL?
    @Published var extractEntries: [ExtractEntry] = []
    @Published var detection: DetectionResult?
    @Published var extractEncoding: EncodingOption = .auto
    @Published var isLoadingPreview = false
    @Published var customExtractBaseDir: URL?

    // 运行状态
    @Published var isProcessing = false
    @Published var progress: Double = 0
    @Published var currentFileName: String = ""
    @Published var bannerText: String?
    @Published var bannerNote: String?
    @Published var bannerIsError = false
    @Published var lastResultURL: URL?
    @Published var lastResultIsDirectory = false

    private let cancelToken = CancellationToken()
    private var userEditedArchiveName = false
    private var previewGeneration = 0
    private var lastProgressUpdate = Date.distantPast

    // MARK: - 设置

    func updateSettings(_ transform: (inout AppSettings) -> Void) {
        transform(&settings)
        settings.save()
        objectWillChange.send()
    }

    // MARK: - 外部打开（双击 / 右键打开方式 / 拖到 Dock 图标）

    func handleExternalOpen(urls: [URL]) {
        let valid = urls.filter { $0.isFileURL }
        guard !valid.isEmpty, !isProcessing else { return }

        let nonDirZips = valid.filter { isZipFile($0) }
        if valid.count == 1, let zip = nonDirZips.first {
            mode = .extract
            loadArchive(zip)
            return
        }
        if nonDirZips.count == valid.count, let firstZip = nonDirZips.first {
            mode = .extract
            loadArchive(firstZip)
            return
        }

        mode = .compress
        pendingZipRouteURL = nil
        addCompressURLs(valid)
    }

    // MARK: - 文件收集与拖拽分流

    func pickFiles() {
        guard !isProcessing else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canCreateDirectories = false
        if mode == .compress {
            panel.allowsMultipleSelection = true
            panel.canChooseDirectories = true
            panel.prompt = "添加"
        } else {
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false
            panel.allowedContentTypes = [.zip]
            panel.allowsOtherFileTypes = false
            panel.prompt = "选择压缩包"
        }
        if panel.runModal() == .OK {
            handleDroppedURLs(panel.urls)
        }
    }

    func handleDroppedURLs(_ urls: [URL]) {
        let fileURLs = urls.filter { $0.isFileURL }
        guard !fileURLs.isEmpty, !isProcessing else { return }

        if mode == .compress {
            // 智能分流：压缩列表为空且仅拖入单个 .zip 时，给出轻提示引导一键切换解压
            if compressItems.isEmpty && fileURLs.count == 1 && isZipFile(fileURLs[0]) {
                pendingZipRouteURL = fileURLs[0]
                bannerText = nil
                return
            }
            pendingZipRouteURL = nil
            addCompressURLs(fileURLs)
        } else {
            if let zip = fileURLs.first(where: { isZipFile($0) }) {
                loadArchive(zip)
            } else {
                showBanner("解压模式仅支持 .zip 压缩包；如需压缩文件请切换到「压缩文件」", isError: true)
            }
        }
    }

    func switchPendingZipToExtract() {
        guard let url = pendingZipRouteURL else { return }
        pendingZipRouteURL = nil
        mode = .extract
        loadArchive(url)
    }

    func keepPendingZipForCompress() {
        guard let url = pendingZipRouteURL else { return }
        pendingZipRouteURL = nil
        addCompressURLs([url])
    }

    func pasteFromClipboard() {
        guard !isProcessing else { return }
        let pb = NSPasteboard.general
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        guard let objs = pb.readObjects(forClasses: [NSURL.self], options: options) as? [URL],
              !objs.isEmpty else {
            showBanner("剪贴板中没有可添加的访达文件", isError: true)
            return
        }
        handleDroppedURLs(objs)
    }

    func addCompressURLs(_ urls: [URL]) {
        var addedDirs: [(UUID, URL)] = []
        for url in urls {
            let std = url.standardizedFileURL
            guard !compressItems.contains(where: { $0.url.standardizedFileURL == std }) else { continue }
            let item = makeItemImmediate(url)
            compressItems.append(item)
            if item.isDirectory {
                addedDirs.append((item.id, url))
            }
        }
        syncDefaultArchiveNameIfNeeded()
        objectWillChange.send()

        // 后台异步统计目录体积，避免大文件夹卡死主线程
        for (itemID, dirURL) in addedDirs {
            DispatchQueue.global(qos: .utility).async { [weak self] in
                let size = Self.computeDirectorySize(dirURL)
                DispatchQueue.main.async {
                    guard let self, let idx = self.compressItems.firstIndex(where: { $0.id == itemID }) else { return }
                    self.compressItems[idx].byteSize = size
                }
            }
        }
    }

    func removeItem(_ item: CompressItem) {
        compressItems.removeAll { $0.id == item.id }
        if compressItems.isEmpty {
            userEditedArchiveName = false
            customArchiveName = ""
            customCompressSaveDir = nil
        } else {
            syncDefaultArchiveNameIfNeeded()
        }
    }

    func clearCompress() {
        compressItems.removeAll()
        pendingZipRouteURL = nil
        userEditedArchiveName = false
        customArchiveName = ""
        customCompressSaveDir = nil
    }

    func updateCustomArchiveName(_ name: String) {
        guard name != customArchiveName else { return }
        customArchiveName = name
        userEditedArchiveName = !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func chooseCustomCompressSaveDir() {
        guard let dir = pickDirectory(prompt: "选择保存目录") else { return }
        customCompressSaveDir = dir
    }

    func resetCustomCompressSaveDir() {
        customCompressSaveDir = nil
    }

    func chooseCustomExtractDir() {
        guard let dir = pickDirectory(prompt: "选择解压目录") else { return }
        customExtractBaseDir = dir
    }

    func resetCustomExtractDir() {
        customExtractBaseDir = nil
    }

    func resetExtract() {
        previewGeneration += 1
        extractArchiveURL = nil
        extractEntries = []
        detection = nil
        isLoadingPreview = false
        customExtractBaseDir = nil
    }

    private func pickDirectory(prompt: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func isZipFile(_ url: URL) -> Bool {
        let rv = try? url.resourceValues(forKeys: [.isDirectoryKey])
        if rv?.isDirectory == true { return false }
        return url.pathExtension.lowercased() == "zip"
    }

    private func makeItemImmediate(_ url: URL) -> CompressItem {
        let rv = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
        let isDir = rv?.isDirectory ?? false
        let size: Int64? = isDir ? nil : Int64(rv?.fileSize ?? 0)
        return CompressItem(id: UUID(), url: url, isDirectory: isDir, byteSize: size,
                            isJunk: ZipEngine.isJunkName(url.lastPathComponent))
    }

    private static func computeDirectorySize(_ url: URL) -> Int64 {
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: []) else {
            return 0
        }
        var total: Int64 = 0
        for case let u as URL in en {
            total += Int64((try? u.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }
        return total
    }

    private func syncDefaultArchiveNameIfNeeded() {
        guard !userEditedArchiveName else { return }
        let real = effectiveItems
        if real.isEmpty {
            customArchiveName = ""
        } else {
            customArchiveName = ZipEngine.shared.defaultArchiveName(for: real)
        }
    }

    // MARK: - 智能保存路径（压缩）

    /// 排除将被清理的垃圾文件后的有效条目
    var effectiveItems: [CompressItem] {
        compressItems.filter { !(settings.excludeJunk && $0.isJunk) }
    }

    var skippedJunkCount: Int { compressItems.count - effectiveItems.count }

    /// 核心逻辑：用户本次指定优先；否则单一文件夹→存源目录；跨文件夹→存默认目录
    var outputPlan: OutputPlan? {
        let real = effectiveItems
        guard !real.isEmpty else { return nil }
        let folders = Set(real.map { $0.url.resolvingSymlinksInPath().deletingLastPathComponent().path })
        if let customDir = customCompressSaveDir {
            return OutputPlan(saveDirectory: customDir, sameFolder: true, folderCount: max(folders.count, 1), isCustomOverride: true)
        }
        if folders.count <= 1 {
            let dir = real[0].url.resolvingSymlinksInPath().deletingLastPathComponent()
            return OutputPlan(saveDirectory: dir, sameFolder: true, folderCount: max(folders.count, 1), isCustomOverride: false)
        }
        return OutputPlan(saveDirectory: settings.resolvedSaveDir, sameFolder: false, folderCount: folders.count, isCustomOverride: false)
    }

    var effectiveArchiveStem: String {
        let trimmed = customArchiveName.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.lowercased().hasSuffix(".zip") ? String(trimmed.dropLast(4)) : trimmed
        let sanitized = stripped.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        if !sanitized.isEmpty { return sanitized }
        return ZipEngine.shared.defaultArchiveName(for: effectiveItems)
    }

    var compressSummary: String {
        let real = effectiveItems
        guard !real.isEmpty else { return "尚未选择文件" }
        let hasCalculating = real.contains { $0.byteSize == nil }
        let bytes = real.reduce(Int64(0)) { $0 + ($1.byteSize ?? 0) }
        let sizeText = hasCalculating
            ? "\(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))+（统计中…）"
            : ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return "共 \(real.count) 个项目 · \(sizeText)"
    }

    // MARK: - 解压预览（后台异步，防卡顿）

    var extractStats: ExtractStats {
        ZipEngine.stats(for: extractEntries, ignoreJunk: settings.ignoreJunkOnExtract)
    }

    var extractPlan: ExtractPlan? {
        guard let url = extractArchiveURL else { return nil }
        return ZipEngine.planExtractDestination(archiveURL: url,
                                                entries: extractEntries,
                                                ignoreJunk: settings.ignoreJunkOnExtract,
                                                smartNoNesting: settings.smartNoNesting,
                                                customBaseDir: customExtractBaseDir)
    }

    func loadArchive(_ url: URL) {
        extractArchiveURL = url
        extractEncoding = .auto
        customExtractBaseDir = nil
        refreshExtractPreview()
    }

    func refreshExtractPreview() {
        guard let url = extractArchiveURL else { return }
        previewGeneration += 1
        let gen = previewGeneration
        let encOption = extractEncoding
        isLoadingPreview = true
        bannerText = nil
        lastResultURL = nil

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do {
                let (entries, det) = try ZipEngine.shared.preview(url, encodingOption: encOption)
                DispatchQueue.main.async {
                    guard let self, self.previewGeneration == gen else { return }
                    self.extractEntries = entries
                    self.detection = det
                    self.isLoadingPreview = false
                }
            } catch {
                DispatchQueue.main.async {
                    guard let self, self.previewGeneration == gen else { return }
                    self.extractEntries = []
                    self.detection = nil
                    self.isLoadingPreview = false
                    self.showBanner(error.localizedDescription, isError: true)
                }
            }
        }
    }

    // MARK: - 任务编排

    private func beginWork() {
        isProcessing = true
        progress = 0
        currentFileName = ""
        cancelToken.reset()
        bannerText = nil
        bannerNote = nil
        bannerIsError = false
        lastResultURL = nil
        lastProgressUpdate = .distantPast
    }

    private func finishWork(_ msg: String, note: String? = nil, resultURL: URL, isDirectory: Bool) {
        isProcessing = false
        progress = 1
        currentFileName = ""
        lastResultURL = resultURL
        lastResultIsDirectory = isDirectory
        showBanner(msg, note: note, isError: false)
    }

    private func failWork(_ msg: String) {
        isProcessing = false
        progress = 0
        currentFileName = ""
        lastResultURL = nil
        showBanner(msg, note: nil, isError: true)
    }

    func cancel() {
        guard isProcessing else { return }
        cancelToken.cancel()
        currentFileName = "正在取消并清理临时文件…"
    }

    func revealLastResultInFinder() {
        guard let url = lastResultURL else { return }
        if lastResultIsDirectory {
            NSWorkspace.shared.open(url)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func dismissBanner() {
        bannerText = nil
        bannerNote = nil
        lastResultURL = nil
    }

    private func showBanner(_ text: String, note: String? = nil, isError: Bool) {
        bannerText = text
        bannerNote = note
        bannerIsError = isError
    }

    private func runBackground<ResultValue>(
        _ work: @escaping (@escaping (Double, String) -> Void) throws -> ResultValue,
        onSuccess: @escaping (ResultValue) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let report: (Double, String) -> Void = { p, name in
                let now = Date()
                let shouldEmit = p >= 0.99 || now.timeIntervalSince(self?.lastProgressUpdate ?? .distantPast) >= 0.04
                guard shouldEmit else { return }
                self?.lastProgressUpdate = now
                DispatchQueue.main.async {
                    self?.progress = p
                    self?.currentFileName = name
                }
            }
            do {
                let value = try work(report)
                DispatchQueue.main.async { onSuccess(value) }
            } catch {
                let msg = error.localizedDescription
                DispatchQueue.main.async { self?.failWork(msg) }
            }
        }
    }

    func startPrimaryAction() {
        guard !isProcessing else { return }
        if mode == .compress {
            startCompress()
        } else {
            startExtract()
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
        let desiredStem = effectiveArchiveStem
        let token = cancelToken
        beginWork()
        runBackground({ report in
            return try ZipEngine.shared.compressDetailed(
                items: items,
                to: dir,
                archiveName: desiredStem,
                encodingOption: enc,
                excludeJunk: excludeJunk,
                level: level,
                progress: report,
                isCancelled: { token.isCancelled }
            )
        }, onSuccess: { [weak self] result in
            let skipped = self?.skippedJunkCount ?? 0
            let suffix = (excludeJunk && skipped > 0) ? "（已排除 \(skipped) 个系统文件）" : ""
            let note = result.renamedDueToConflict ? "目标目录已有同名文件，已自动顺延且未覆盖" : nil
            self?.finishWork(
                "已压缩到 \(result.outputURL.displayPath)\(suffix)",
                note: note,
                resultURL: result.outputURL,
                isDirectory: false
            )
            if autoOpen { NSWorkspace.shared.activateFileViewerSelecting([result.outputURL]) }
        })
    }

    /// 计算访达右键服务的目标保存目录与期望归档名（用于在启动压缩前即时展示悬浮进度窗）。
    func planServiceCompress(urls: [URL]) -> (effective: [CompressItem], saveDir: URL, desiredName: String)? {
        var seen = Set<URL>()
        let uniqueURLs = urls.filter { url in
            guard url.isFileURL else { return false }
            let std = url.standardizedFileURL
            return seen.insert(std).inserted
        }
        let items = uniqueURLs.map { makeItemImmediate($0) }
        let excludeJunk = settings.excludeJunk
        let effective = items.filter { !(excludeJunk && $0.isJunk) }
        guard !effective.isEmpty else { return nil }

        let folders = Set(effective.map { $0.url.resolvingSymlinksInPath().deletingLastPathComponent().path })
        let dir: URL = folders.count <= 1
            ? effective[0].url.resolvingSymlinksInPath().deletingLastPathComponent()
            : settings.resolvedSaveDir
        let desiredName = ZipEngine.shared.defaultArchiveName(for: effective)
        return (effective, dir, desiredName)
    }

    /// 供访达右键「服务 → 使用轻压压缩」在独立 AppState 实例上后台打包，支持实时进度与任务取消。
    func startServiceCompress(
        urls: [URL],
        progress: @escaping (Double, String) -> Void = { _, _ in },
        isCancelled: @escaping () -> Bool = { false },
        completion: @escaping (Result<ZipEngine.CompressResult, Error>) -> Void
    ) {
        guard let plan = planServiceCompress(urls: urls) else {
            DispatchQueue.main.async {
                completion(.failure(ZipEngine.EngineError.empty))
            }
            return
        }

        let enc = settings.defaultEncoding
        let excludeJunk = settings.excludeJunk
        let level = settings.level

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let result = try ZipEngine.shared.compressDetailed(
                    items: plan.effective,
                    to: plan.saveDir,
                    archiveName: plan.desiredName,
                    encodingOption: enc,
                    excludeJunk: excludeJunk,
                    level: level,
                    progress: progress,
                    isCancelled: isCancelled
                )
                DispatchQueue.main.async {
                    completion(.success(result))
                }
            } catch {
                DispatchQueue.main.async {
                    completion(.failure(error))
                }
            }
        }
    }

    func startExtract() {
        guard let url = extractArchiveURL, let plan = extractPlan, !isProcessing, !isLoadingPreview else { return }
        let extractRoot = plan.extractRoot
        let revealURL = plan.revealURL
        let enc = extractEncoding
        let ignoreJunk = settings.ignoreJunkOnExtract
        let conflict = settings.conflictPolicy
        let autoOpen = settings.autoOpenFolder
        let fixedCount = extractEntries.filter { $0.needsFix && !(ignoreJunk && $0.isJunk) }.count
        let token = cancelToken
        beginWork()
        runBackground({ report in
            try FileManager.default.createDirectory(at: extractRoot, withIntermediateDirectories: true)
            _ = try ZipEngine.shared.extract(url, to: extractRoot, encodingOption: enc, excludeJunk: ignoreJunk,
                                             conflict: conflict, progress: report, isCancelled: { token.isCancelled })
            return FileManager.default.fileExists(atPath: revealURL.path) ? revealURL : extractRoot
        }, onSuccess: { [weak self] targetURL in
            let fixHint = fixedCount > 0 ? "（已修复 \(fixedCount) 处乱码文件名）" : ""
            self?.finishWork("已解压到 \(targetURL.displayPath)\(fixHint)", resultURL: targetURL, isDirectory: true)
            if autoOpen { NSWorkspace.shared.open(targetURL) }
        })
    }
}
