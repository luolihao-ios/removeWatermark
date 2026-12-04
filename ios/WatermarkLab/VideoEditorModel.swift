import SwiftUI
import AVFoundation
import CoreMedia
import PhotosUI
import UniformTypeIdentifiers

struct ImportedMovie: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                .appendingPathExtension(received.file.pathExtension.isEmpty ? "mov" : received.file.pathExtension)
            try FileManager.default.copyItem(at: received.file, to: url)
            return ImportedMovie(url: url)
        }
    }
}

@MainActor
final class VideoEditorModel: ObservableObject {
    @Published var source: URL?
    @Published var metadata: VideoMetadata?
    @Published var thumbnail: PlatformImage?
    @Published var filmstrip: [PlatformImage] = []
    @Published var duration: Double = 0
    @Published var position: Double = 0

    // 多水印区域与涂抹工具状态
    @Published var regions: [WatermarkRegion] = [
        WatermarkRegion(rect: CGRect(x: 0.68, y: 0.06, width: 0.25, height: 0.12))
    ]
    @Published var selectedRegionID: UUID?
    @Published var toolMode: RegionKind = .rectangle
    @Published var brushSize: CGFloat = 0.035

    // 自定义片段导出与修复参数
    @Published var useCustomRange = false
    @Published var exportStart: Double = 0
    @Published var exportEnd: Double = 0
    @Published var options = RepairOptions()

    // 单帧即时试修
    @Published var previewedFrame: PlatformImage?
    @Published var previewFrameMS: Double?
    @Published var isPreviewingFrame = false

    // 处理任务与结果
    @Published var isImporting = false
    @Published var isProcessing = false
    @Published var progress: ProcessingProgress?
    @Published var result: VideoResult?
    @Published var logURL: URL?
    @Published var errorMessage: String?
    @Published var status = "视频留在手机里处理"

    // 相册保存与历史管理
    @Published var isSavingToPhotos = false
    @Published var savedToPhotos = false
    @Published var toastMessage: String?
    @Published var history: [HistoryItem] = []
    @Published var storageBytes: Int64 = 0

    private var worker: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var filmstripTask: Task<Void, Never>?
    private var singleFrameTask: Task<Void, Never>?
    private var lastScrubDate: Date = .distantPast
    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #else
    private var macActivity: NSObjectProtocol?
    #endif

    init() {
        selectedRegionID = regions.first?.id
        Task { await refreshHistory() }
    }

    var selectedRegionIndex: Int? {
        if let selectedRegionID, let index = regions.firstIndex(where: { $0.id == selectedRegionID }) {
            return index
        }
        return regions.isEmpty ? nil : 0
    }

    var selectedRegion: WatermarkRegion? {
        guard let index = selectedRegionIndex else { return nil }
        return regions[index]
    }

    var canProcess: Bool {
        source != nil && !isImporting && !isProcessing && regions.contains(where: \.isValid)
    }

    var effectiveExportRange: (start: Double, duration: Double?) {
        guard useCustomRange else { return (0, nil) }
        let s = max(0, min(exportStart, max(0, duration - 0.1)))
        let e = max(s + 0.1, min(exportEnd, duration))
        return (s, e - s)
    }

    func importVideo(_ url: URL, moveIfTemporary: Bool = false) async {
        guard !isProcessing, !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let copied = try await Task.detached(priority: .userInitiated) {
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(url.pathExtension.isEmpty ? "mov" : url.pathExtension)
                if moveIfTemporary {
                    try FileManager.default.moveItem(at: url, to: destination)
                } else {
                    let access = url.startAccessingSecurityScopedResource()
                    defer { if access { url.stopAccessingSecurityScopedResource() } }
                    try FileManager.default.copyItem(at: url, to: destination)
                }
                return destination
            }.value
            do {
                let asset = AVURLAsset(url: copied)
                let seconds = try await asset.load(.duration).seconds
                let videoTracks = try await asset.loadTracks(withMediaType: .video)
                guard seconds.isFinite, seconds > 0, let videoTrack = videoTracks.first else {
                    throw RepairError.message("所选文件没有可播放的视频。")
                }
                let natural = try await videoTrack.load(.naturalSize)
                let preferred = try await videoTrack.load(.preferredTransform)
                let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
                let formats = try await videoTrack.load(.formatDescriptions)
                let isHDR = Self.detectHDR(formats: formats)
                let audioChannels = await Self.detectAudioChannels(asset: asset)
                let displaySize = CGRect(origin: .zero, size: natural)
                    .applying(FrameGeometry.uprightTransform(naturalSize: natural, preferred: preferred)).size
                let fileSizeBytes = Int64((try? copied.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)

                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 1200, height: 1200)
                let frame = try await generator.image(at: .zero).image

                thumbnailTask?.cancel()
                filmstripTask?.cancel()
                singleFrameTask?.cancel()
                if let previous = source { try? FileManager.default.removeItem(at: previous) }

                source = copied
                duration = seconds
                position = 0
                exportStart = 0
                exportEnd = seconds
                useCustomRange = false
                thumbnail = PlatformImage.fromCGImage(frame)
                filmstrip = []
                previewedFrame = nil
                previewFrameMS = nil
                result = nil
                savedToPhotos = false
                progress = nil
                metadata = VideoMetadata(
                    width: Int(round(abs(displaySize.width))),
                    height: Int(round(abs(displaySize.height))),
                    duration: seconds,
                    nominalFrameRate: nominalFPS,
                    isHDR: isHDR,
                    audioChannels: audioChannels,
                    fileSizeBytes: fileSizeBytes
                )
                status = "拖动或微调选框，可先“单帧试修”看效果"
                generateFilmstrip(for: copied, duration: seconds)
            } catch {
                try? FileManager.default.removeItem(at: copied)
                throw error
            }
        } catch { errorMessage = "导入失败：\(error.localizedDescription)" }
    }

    private static func detectHDR(formats: [CMFormatDescription]) -> Bool {
        for format in formats {
            guard let ext = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_TransferFunction) else {
                continue
            }
            let tf = String(describing: ext)
            if tf.contains("HLG") || tf.contains("2084") || tf.contains("PQ") || tf.contains("2100") {
                return true
            }
        }
        return false
    }

    private static func detectAudioChannels(asset: AVAsset) async -> Int {
        guard let audioTrack = try? await asset.loadTracks(withMediaType: .audio).first,
              let formats = try? await audioTrack.load(.formatDescriptions),
              let first = formats.first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(first) else {
            return 0
        }
        return Int(asbd.pointee.mChannelsPerFrame)
    }

    private func generateFilmstrip(for url: URL, duration: Double) {
        filmstripTask = Task.detached(priority: .utility) { [weak self] in
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 180, height: 180)
            generator.requestedTimeToleranceBefore = CMTime(seconds: 0.4, preferredTimescale: 600)
            generator.requestedTimeToleranceAfter = CMTime(seconds: 0.4, preferredTimescale: 600)
            let count = 8
            var images: [PlatformImage] = []
            for idx in 0..<count {
                if Task.isCancelled { return }
                let ratio = Double(idx) / Double(max(1, count - 1))
                let t = CMTime(seconds: min(max(0, duration - 0.05), duration * ratio), preferredTimescale: 600)
                if let cg = try? await generator.image(at: t).image {
                    images.append(PlatformImage.fromCGImage(cg))
                }
            }
            if !Task.isCancelled {
                await MainActor.run { [weak self] in
                    self?.filmstrip = images
                }
            }
        }
    }

    func scrub(to seconds: Double, exact: Bool) {
        let clamped = max(0, min(max(0, duration - 0.05), seconds))
        position = clamped
        clearSingleFramePreview()
        if !exact {
            let now = Date()
            if now.timeIntervalSince(lastScrubDate) < 0.09 { return }
            lastScrubDate = now
        }
        refreshThumbnail(exact: exact)
    }

    func stepPosition(by delta: Double) {
        scrub(to: position + delta, exact: true)
    }

    func refreshThumbnail(exact: Bool = true) {
        thumbnailTask?.cancel()
        guard let source else { return }
        let seconds = position
        thumbnailTask = Task {
            do {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 1440, height: 1440)
                let tolerance = exact
                    ? CMTime(seconds: 0.02, preferredTimescale: 600)
                    : CMTime(seconds: 0.25, preferredTimescale: 600)
                generator.requestedTimeToleranceBefore = tolerance
                generator.requestedTimeToleranceAfter = tolerance
                let frame = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
                try Task.checkCancellation()
                thumbnail = PlatformImage.fromCGImage(frame)
            } catch {
                if !Task.isCancelled && exact {
                    errorMessage = "预览帧读取失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - 多选区、时间段与涂抹操作

    func clearSingleFramePreview() {
        previewedFrame = nil
        previewFrameMS = nil
    }

    func addRegion() {
        guard regions.count < 5 else {
            showToast("最多支持 5 个水印区域")
            return
        }
        let offset = CGFloat(regions.count) * 0.06
        let rect = FrameGeometry.clampNormalized(
            CGRect(x: max(0.06, 0.66 - offset), y: min(0.75, 0.08 + offset), width: 0.24, height: 0.12)
        )
        let newRegion = WatermarkRegion(rect: rect, kind: toolMode)
        regions.append(newRegion)
        selectedRegionID = newRegion.id
        clearSingleFramePreview()
    }

    func deleteSelectedRegion() {
        guard regions.count > 1, let idx = selectedRegionIndex else { return }
        regions.remove(at: idx)
        selectedRegionID = regions[min(idx, regions.count - 1)].id
        clearSingleFramePreview()
    }

    func resetSelectedRegion() {
        guard let idx = selectedRegionIndex else { return }
        regions[idx].rect = CGRect(x: 0.68, y: 0.06, width: 0.25, height: 0.12)
        regions[idx].brushStrokes = []
        regions[idx].startTime = nil
        regions[idx].endTime = nil
        clearSingleFramePreview()
    }

    func switchToolMode(_ mode: RegionKind) {
        toolMode = mode
        if let idx = selectedRegionIndex {
            regions[idx].kind = mode
            if mode == .rectangle && regions[idx].rect.width < 0.02 {
                regions[idx].rect = CGRect(x: 0.68, y: 0.06, width: 0.25, height: 0.12)
            }
        }
        clearSingleFramePreview()
    }

    func undoLastBrushStroke() {
        guard let idx = selectedRegionIndex, !regions[idx].brushStrokes.isEmpty else { return }
        regions[idx].brushStrokes.removeLast()
        regions[idx].updateBoundsFromBrushStrokes()
        clearSingleFramePreview()
    }

    func clearBrushStrokes() {
        guard let idx = selectedRegionIndex else { return }
        regions[idx].brushStrokes.removeAll()
        regions[idx].rect = .zero
        clearSingleFramePreview()
    }

    func setSelectedRegionStart(_ time: Double?) {
        guard let idx = selectedRegionIndex else { return }
        regions[idx].startTime = time
        if let s = regions[idx].startTime, let e = regions[idx].endTime, e < s {
            regions[idx].endTime = min(duration, s + 0.5)
        }
        clearSingleFramePreview()
    }

    func setSelectedRegionEnd(_ time: Double?) {
        guard let idx = selectedRegionIndex else { return }
        regions[idx].endTime = time
        if let s = regions[idx].startTime, let e = regions[idx].endTime, s > e {
            regions[idx].startTime = max(0, e - 0.5)
        }
        clearSingleFramePreview()
    }

    // MARK: - 单帧即时试修

    func previewCurrentFrame() {
        guard canProcess, let source, !isPreviewingFrame else { return }
        singleFrameTask?.cancel()
        isPreviewingFrame = true
        let targetTime = position
        let currentRegions = regions
        let currentOptions = options
        status = "正在生成当前帧 AI 试修…"

        singleFrameTask = Task {
            do {
                let (repairedImage, elapsedMS) = try await Task.detached(priority: .userInitiated) {
                    let asset = AVURLAsset(url: source)
                    let generator = AVAssetImageGenerator(asset: asset)
                    generator.appliesPreferredTrackTransform = true
                    generator.maximumSize = CGSize(width: 1920, height: 1920)
                    generator.requestedTimeToleranceBefore = CMTime(seconds: 0.01, preferredTimescale: 600)
                    generator.requestedTimeToleranceAfter = CMTime(seconds: 0.01, preferredTimescale: 600)
                    let cgImage = try await generator.image(at: CMTime(seconds: targetTime, preferredTimescale: 600)).image
                    try Task.checkCancellation()
                    return try LaMaInpainter.repairSingleFrame(
                        cgImage: cgImage,
                        regions: currentRegions,
                        options: currentOptions,
                        at: targetTime
                    )
                }.value
                previewedFrame = repairedImage
                previewFrameMS = elapsedMS
                status = "按住画布可瞬间对比原图；确认满意后再修复视频"
            } catch {
                if !Task.isCancelled {
                    errorMessage = "单帧试修失败：\(error.localizedDescription)"
                    status = "单帧试修失败"
                }
            }
            isPreviewingFrame = false
        }
    }

    // MARK: - 视频批处理

    func process(preview: Bool) {
        guard canProcess, let source else { return }
        singleFrameTask?.cancel()
        isPreviewingFrame = false
        do {
            let log = try Diagnostics()
            logURL = log.url
            result = nil
            savedToPhotos = false
            progress = nil
            isProcessing = true
            status = LaMaModelCache.shared.isLoaded ? "正在准备逐帧修复…" : "正在加载本地 AI 模型…"

            let customRange = effectiveExportRange
            let startSeconds = preview ? position : customRange.start
            let durationLimit = preview ? options.previewDuration : customRange.duration
            let request = VideoRequest(
                source: source,
                regions: regions,
                startSeconds: startSeconds,
                durationLimit: durationLimit,
                options: options
            )
            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = true
            #else
            macActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Video Watermark Repair"
            )
            #endif
            worker = Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let result = try await VideoProcessor().process(request: request, log: log) { progress in
                        await MainActor.run { [weak self] in
                            self?.progress = progress
                            self?.status = "正在逐帧修复，请保持 App 在前台"
                        }
                    }
                    await MainActor.run { [weak self] in
                        self?.result = result
                        self?.status = "已保存，可对比效果、存相册或分享"
                    }
                    await self?.refreshHistory()
                } catch {
                    log.write("task_ended", ["message": error.localizedDescription, "cancelled": error is CancellationError])
                    await MainActor.run { [weak self] in
                        if error is CancellationError { self?.status = "已取消，未完成视频已清理" }
                        else {
                            self?.errorMessage = error.localizedDescription
                            self?.status = "处理失败，可分享诊断日志"
                        }
                    }
                }
                await MainActor.run { [weak self] in
                    self?.isProcessing = false
                    self?.worker = nil
                    #if canImport(UIKit)
                    self?.endBackgroundGraceTask()
                    UIApplication.shared.isIdleTimerDisabled = false
                    #else
                    if let activity = self?.macActivity {
                        ProcessInfo.processInfo.endActivity(activity)
                        self?.macActivity = nil
                    }
                    #endif
                }
            }
        } catch { errorMessage = "无法创建诊断日志：\(error.localizedDescription)" }
    }

    func cancel() {
        worker?.cancel()
        if isProcessing { status = "正在取消，等待当前帧结束…" }
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        #if canImport(UIKit)
        switch phase {
        case .background:
            guard isProcessing, backgroundTaskID == .invalid else { return }
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "WatermarkLabProcessing") { [weak self] in
                Task { @MainActor [weak self] in
                    self?.cancel()
                    self?.endBackgroundGraceTask()
                }
            }
        case .active:
            endBackgroundGraceTask()
        default:
            break
        }
        #endif
    }

    #if canImport(UIKit)
    private func endBackgroundGraceTask() {
        if backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTaskID)
            backgroundTaskID = .invalid
        }
    }
    #endif

    // MARK: - 相册保存与历史管理

    func saveResultToPhotos() {
        guard let url = result?.url else { return }
        saveVideoToPhotos(url)
    }

    func saveVideoToPhotos(_ url: URL) {
        guard !isSavingToPhotos else { return }
        isSavingToPhotos = true
        Task {
            do {
                try await HistoryManager.saveVideoToPhotos(url)
                if url == result?.url { savedToPhotos = true }
                showToast("已保存到系统相册")
            } catch {
                errorMessage = error.localizedDescription
            }
            isSavingToPhotos = false
        }
    }

    func refreshHistory() async {
        let items = await HistoryManager.loadHistory()
        let bytes = HistoryManager.totalStorageBytes()
        history = items
        storageBytes = bytes
    }

    func deleteHistory(_ item: HistoryItem) {
        HistoryManager.deleteItem(item)
        if result?.url == item.url { result = nil }
        Task { await refreshHistory() }
    }

    func clearAllHistory() {
        HistoryManager.clearAllResultsAndLogs()
        result = nil
        logURL = nil
        Task { await refreshHistory() }
        showToast("已清理全部结果与诊断日志")
    }

    func releaseModelCache() {
        LaMaModelCache.shared.clear()
        showToast("已释放本地 AI 模型内存缓存")
    }

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toastMessage == message { toastMessage = nil }
        }
    }
}
