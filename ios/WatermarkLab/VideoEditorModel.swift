import SwiftUI
import AVFoundation
import PhotosUI
import StoreKit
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

    // 对话式意图与时间段
    @Published var promptInput = ""
    @Published var messages: [ChatMessage] = [
        ChatMessage(isUser: false, text: "导入视频后，告诉我你想去掉哪几秒的水印或字幕，例如：「把第 0 秒到第 5 秒的滚动水印去掉」或「去掉第 3 秒到第 8 秒底部字幕」。")
    ]
    @Published var draftStart: Double = 0
    @Published var draftEnd: Double = 5
    @Published var draftTarget = "文字水印或字幕"
    @Published var tapPoint: CGPoint?
    @Published var resolutionTier: ExportResolutionTier = .hd1080p
    @Published var cap30FPS: Bool = true
    @Published var quote: JobQuote?

    // 账号、点数与内购
    @Published var wallet: UserWallet?
    @Published var catalog: [IAPProductCatalogItem] = VideoEditorModel.defaultCatalog
    @Published var backendURLInput: String = ""
    @Published var demoMode: Bool {
        didSet { UserDefaults.standard.set(demoMode, forKey: "watermarklab.demoMode") }
    }
    @Published var isCheckingHealth = false
    @Published var showPaywall = false

    // 执行状态与结果
    @Published var isImporting = false
    @Published var isParsingIntent = false
    @Published var isProcessing = false
    @Published var stage: CloudPipelineStage = .idle
    @Published var stageMessage = "端云协同 · 本地切片省流量，云端时空重绘"
    @Published var progressFraction: Double = 0
    @Published var result: VideoResult?
    @Published var logURL: URL?
    @Published var errorMessage: String?

    // 相册与历史
    @Published var isSavingToPhotos = false
    @Published var savedToPhotos = false
    @Published var toastMessage: String?
    @Published var history: [HistoryItem] = []
    @Published var storageBytes: Int64 = 0

    let apiClient = CloudAPIClient()
    let storeManager = StoreManager()

    private var worker: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var filmstripTask: Task<Void, Never>?
    private var lastScrubDate: Date = .distantPast
    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #else
    private var macActivity: NSObjectProtocol?
    #endif

    static let defaultCatalog: [IAPProductCatalogItem] = [
        IAPProductCatalogItem(productId: "com.luolihao.watermarklab.pro.weekly", title: "Pro 连续包周", kind: "subscription", priceUsd: 4.99, credits: 100, periodLabel: "每周赠送 100 点（当周有效）"),
        IAPProductCatalogItem(productId: "com.luolihao.watermarklab.pro.monthly", title: "Pro 连续包月", kind: "subscription", priceUsd: 12.99, credits: 300, periodLabel: "每月赠送 300 点（当月有效）"),
        IAPProductCatalogItem(productId: "com.luolihao.watermarklab.pro.yearly", title: "Pro 连续包年", kind: "subscription", priceUsd: 59.99, credits: 350, periodLabel: "每月发放 350 点（按月发防刷）"),
        IAPProductCatalogItem(productId: "com.luolihao.watermarklab.credits.100", title: "100 点加油包", kind: "consumable", priceUsd: 3.99, credits: 100, periodLabel: "永久有效"),
        IAPProductCatalogItem(productId: "com.luolihao.watermarklab.credits.500", title: "500 点加油包", kind: "consumable", priceUsd: 14.99, credits: 500, periodLabel: "永久有效"),
    ]

    init() {
        self.demoMode = UserDefaults.standard.bool(forKey: "watermarklab.demoMode")
        Task {
            backendURLInput = await apiClient.baseURLString
            storeManager.startListening(apiClient: apiClient) { [weak self] updatedWallet in
                self?.wallet = updatedWallet
            }
            await storeManager.loadProducts()
            await refreshAuthIfOnline()
            await refreshHistory()
        }
    }

    var clipDuration: Double { max(0, draftEnd - draftStart) }
    var exceedsMaxDuration: Bool { clipDuration > 15.001 }
    var canExecute: Bool {
        source != nil && !isImporting && !isProcessing && clipDuration >= 0.2 && !exceedsMaxDuration && !draftTarget.trimmingCharacters(in: .whitespaces).isEmpty
    }

    func refreshAuthIfOnline() async {
        guard !demoMode else { return }
        do {
            let auth = try await apiClient.authenticate()
            wallet = auth.wallet
            if !auth.products.isEmpty { catalog = auth.products }
            recomputeQuote()
        } catch {
            // 离线或尚未部署后端时不弹窗打扰
        }
    }

    func applyBackendURLAndTest() async {
        await apiClient.setBaseURL(backendURLInput)
        isCheckingHealth = true
        defer { isCheckingHealth = false }
        do {
            _ = try await apiClient.checkHealth()
            demoMode = false
            await refreshAuthIfOnline()
            showToast("后端连接正常（点数已同步）")
        } catch {
            errorMessage = "无法连接后端：\(error.localizedDescription)"
        }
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
                let meta = try await VideoClipService.loadMetadata(for: copied)
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: copied))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 1200, height: 1200)
                let cg = try await generator.image(at: .zero).image

                thumbnailTask?.cancel()
                filmstripTask?.cancel()
                if let previous = source { try? FileManager.default.removeItem(at: previous) }

                source = copied
                metadata = meta
                duration = meta.duration
                position = 0
                draftStart = 0
                draftEnd = min(meta.duration, 5.0)
                tapPoint = nil
                thumbnail = PlatformImage.fromCGImage(cg)
                filmstrip = []
                result = nil
                savedToPhotos = false
                stage = .idle
                stageMessage = "请用一句话描述要消除的内容，或点击画面标记目标"
                recomputeQuote()
                generateFilmstrip(for: copied, duration: meta.duration)
            } catch {
                try? FileManager.default.removeItem(at: copied)
                throw error
            }
        } catch {
            errorMessage = "导入失败：\(error.localizedDescription)"
        }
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
                await MainActor.run { [weak self] in self?.filmstrip = images }
            }
        }
    }

    func scrub(to seconds: Double, exact: Bool) {
        let clamped = max(0, min(max(0, duration - 0.05), seconds))
        position = clamped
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
                let tol = CMTime(seconds: exact ? 0.02 : 0.25, preferredTimescale: 600)
                generator.requestedTimeToleranceBefore = tol
                generator.requestedTimeToleranceAfter = tol
                let cg = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
                try Task.checkCancellation()
                thumbnail = PlatformImage.fromCGImage(cg)
            } catch {
                if !Task.isCancelled && exact {
                    errorMessage = "预览帧读取失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - 对话意图解析与点数报价

    func sendPrompt(_ customText: String? = nil) {
        let text = (customText ?? promptInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, duration > 0, !isParsingIntent else { return }
        if customText == nil { promptInput = "" }
        messages.append(ChatMessage(isUser: true, text: text))
        isParsingIntent = true

        Task {
            defer { isParsingIntent = false }
            let parsed: ParsedIntent
            if !demoMode, let serverParsed = try? await apiClient.parseIntent(
                prompt: text,
                duration: duration,
                position: position,
                tapPoint: tapPoint
            ) {
                parsed = serverParsed
            } else {
                parsed = Self.localFallbackIntent(prompt: text, duration: duration, position: position, tapPoint: tapPoint)
            }
            draftStart = parsed.start
            draftEnd = parsed.end
            draftTarget = parsed.target
            recomputeQuote()
            messages.append(ChatMessage(isUser: false, text: parsed.explanation))
        }
    }

    func setDraftStartToCurrent() {
        draftStart = min(position, max(0, duration - 0.5))
        if draftEnd <= draftStart + 0.2 {
            draftEnd = min(duration, draftStart + 5.0)
        }
        recomputeQuote()
    }

    func setDraftEndToCurrent() {
        draftEnd = max(min(duration, draftStart + 0.5), min(duration, position))
        recomputeQuote()
    }

    func recomputeQuote() {
        guard let meta = metadata, clipDuration > 0 else {
            quote = nil
            return
        }
        let clippedDuration = min(15.0, clipDuration)
        let billable = max(1, Int(ceil(clippedDuration)))
        let base = billable * 2
        let resMult: Double = (resolutionTier == .uhd4k || max(meta.width, meta.height) > 1920 && resolutionTier == .uhd4k) ? 2.0 : 1.0
        let effectiveFPS = cap30FPS ? min(30.0, meta.nominalFrameRate) : meta.nominalFrameRate
        let fpsMult: Double = effectiveFPS > 35.0 ? 1.5 : 1.0
        let total = Int(ceil(Double(base) * resMult * fpsMult))
        let balance = wallet?.creditsBalance ?? 10
        quote = JobQuote(
            billableSeconds: billable,
            baseCredits: base,
            resolutionMultiplier: resMult,
            fpsMultiplier: fpsMult,
            totalCredits: total,
            estimatedUsdCost: Double(billable) * 0.02 * resMult * fpsMult,
            sufficientCredits: demoMode ? true : (balance >= total),
            maxClipSeconds: 15.0
        )

        if !demoMode && !exceedsMaxDuration {
            let s = draftStart
            let e = draftEnd
            let tier = resolutionTier
            let adjustedMeta = VideoMetadata(
                width: meta.width,
                height: meta.height,
                duration: meta.duration,
                nominalFrameRate: effectiveFPS,
                isHDR: meta.isHDR,
                audioChannels: meta.audioChannels,
                fileSizeBytes: meta.fileSizeBytes
            )
            Task {
                if let serverQuote = try? await apiClient.quoteJob(start: s, end: e, metadata: adjustedMeta, tier: tier) {
                    self.quote = serverQuote
                }
            }
        }
    }

    private static func localFallbackIntent(prompt: String, duration: Double, position: Double, tapPoint: CGPoint?) -> ParsedIntent {
        let start = max(0, min(position, max(0, duration - 1)))
        let end = min(duration, start + 5.0)
        var target = prompt
        if let tapPoint {
            target += String(format: " near (%.2f, %.2f)", tapPoint.x, tapPoint.y)
        }
        return ParsedIntent(
            start: (start * 10).rounded() / 10,
            end: (end * 10).rounded() / 10,
            target: target,
            confidence: 0.75,
            exceedsLimit: (end - start) > 15.0,
            explanation: String(format: "本地解析 %.1fs ~ %.1fs，目标：%@", start, end, target)
        )
    }

    // MARK: - 端云协同执行（本地切片 → 云端重绘 → 本地拼接）

    func executeRemoval() {
        guard canExecute, let source, let meta = metadata else { return }
        if !demoMode, let quote, !quote.sufficientCredits {
            showPaywall = true
            return
        }

        do {
            let log = try Diagnostics()
            logURL = log.url
            result = nil
            savedToPhotos = false
            isProcessing = true
            stage = .slicing
            stageMessage = CloudPipelineStage.slicing.title
            progressFraction = 0.08

            let s = draftStart
            let e = draftEnd
            let target = draftTarget
            let tier = resolutionTier
            let limitFPS = cap30FPS
            let tap = tapPoint
            let isDemo = demoMode
            let isTrialUser = !(wallet?.isPro ?? false)
            let effectiveMeta = VideoMetadata(
                width: meta.width,
                height: meta.height,
                duration: meta.duration,
                nominalFrameRate: limitFPS ? min(30.0, meta.nominalFrameRate) : meta.nominalFrameRate,
                isHDR: meta.isHDR,
                audioChannels: meta.audioChannels,
                fileSizeBytes: meta.fileSizeBytes
            )
            let started = Date()

            #if canImport(UIKit)
            UIApplication.shared.isIdleTimerDisabled = true
            #else
            macActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleSystemSleepDisabled],
                reason: "Edge-Cloud Video Removal"
            )
            #endif

            worker = Task.detached(priority: .userInitiated) { [weak self] in
                var sliceURL: URL?
                var downloadedURL: URL?
                defer {
                    if let sliceURL { try? FileManager.default.removeItem(at: sliceURL) }
                    if let downloadedURL { try? FileManager.default.removeItem(at: downloadedURL) }
                }

                do {
                    log.write("slice_start", ["start": s, "end": e, "tier": tier.rawValue, "demoMode": isDemo])
                    let sliced = try await VideoClipService.sliceClip(
                        source: source,
                        start: s,
                        end: e,
                        maxLongSide: tier.maxLongSide,
                        cap30FPS: limitFPS
                    )
                    sliceURL = sliced
                    let sliceBytes = Int64((try? sliced.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                    log.write("slice_ready", ["bytes": sliceBytes])

                    let clipToStitch: URL
                    if isDemo {
                        await MainActor.run { [weak self] in
                            self?.stage = .segmenting
                            self?.stageMessage = "演示模式：模拟云端 SAM 2 + ProPainter…"
                            self?.progressFraction = 0.55
                        }
                        try await Task.sleep(nanoseconds: 600_000_000)
                        clipToStitch = sliced
                    } else {
                        guard let api = await self?.apiClient else { throw RepairError.message("客户端未就绪") }
                        await MainActor.run { [weak self] in
                            self?.stage = .uploading
                            self?.stageMessage = CloudPipelineStage.uploading.title
                            self?.progressFraction = 0.25
                        }
                        let presign = try await api.presignUpload(filename: sliced.lastPathComponent)
                        try await api.uploadFile(fileURL: sliced, to: presign.uploadUrl)
                        log.write("uploaded", ["objectKey": presign.objectKey])

                        var job = try await api.createJob(
                            objectKey: presign.objectKey,
                            start: s,
                            end: e,
                            target: target,
                            metadata: effectiveMeta,
                            tier: tier,
                            tapPoint: tap
                        )
                        log.write("job_created", ["jobId": job.id, "creditsCharged": job.creditsCharged])

                        while job.status != "completed" && job.status != "failed" {
                            try Task.checkCancellation()
                            await MainActor.run { [weak self] in
                                self?.stage = job.status == "inpainting" ? .inpainting : .segmenting
                                self?.stageMessage = job.stageMessage
                                self?.progressFraction = max(0.3, min(0.85, 0.25 + job.progress * 0.6))
                            }
                            try await Task.sleep(nanoseconds: 2_500_000_000)
                            job = try await api.getJob(id: job.id)
                        }

                        if job.status == "failed" {
                            let refreshed = try? await api.fetchWallet()
                            await MainActor.run { [weak self] in
                                if let refreshed { self?.wallet = refreshed }
                                self?.recomputeQuote()
                            }
                            throw RepairError.message(job.errorMessage ?? "云端处理失败，已自动全额退还点数。")
                        }

                        guard let resultURLString = job.resultUrl else {
                            throw RepairError.message("云端未返回修复结果下载地址。")
                        }
                        await MainActor.run { [weak self] in
                            self?.stage = .downloading
                            self?.stageMessage = CloudPipelineStage.downloading.title
                            self?.progressFraction = 0.88
                        }
                        let dl = try await api.downloadResult(from: resultURLString)
                        downloadedURL = dl
                        clipToStitch = dl
                    }

                    await MainActor.run { [weak self] in
                        self?.stage = .stitching
                        self?.stageMessage = CloudPipelineStage.stitching.title
                        self?.progressFraction = 0.94
                    }
                    let finalResult = try await VideoClipService.stitchClip(
                        original: source,
                        repairedClip: clipToStitch,
                        start: s,
                        end: e,
                        addTrialWatermark: !isDemo && isTrialUser,
                        resolutionLabel: tier.shortTitle,
                        isDemoOutput: isDemo,
                        startedAt: started
                    )
                    log.write("stitch_completed", [
                        "seconds": finalResult.processingSeconds,
                        "bytes": finalResult.fileSizeBytes,
                        "output": finalResult.url.lastPathComponent,
                    ])

                    await self?.refreshAuthIfOnline()
                    await self?.refreshHistory()
                    await MainActor.run { [weak self] in
                        self?.result = finalResult
                        self?.stage = .idle
                        self?.progressFraction = 1.0
                        self?.stageMessage = isDemo ? "本地演示切片拼接完成（未调用云端重绘）" : "消除完成！已无缝拼回原视频并保留音轨"
                        self?.recomputeQuote()
                    }
                } catch {
                    log.write("task_ended", ["message": error.localizedDescription, "cancelled": error is CancellationError])
                    await MainActor.run { [weak self] in
                        self?.stage = .idle
                        if error is CancellationError {
                            self?.stageMessage = "已取消当前任务"
                        } else {
                            self?.errorMessage = error.localizedDescription
                            self?.stageMessage = "处理失败，可查看或分享诊断日志"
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
                    if let act = self?.macActivity {
                        ProcessInfo.processInfo.endActivity(act)
                        self?.macActivity = nil
                    }
                    #endif
                }
            }
        } catch {
            errorMessage = "无法创建诊断日志：\(error.localizedDescription)"
        }
    }

    func cancel() {
        worker?.cancel()
        if isProcessing { stageMessage = "正在取消任务…" }
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        #if canImport(UIKit)
        switch phase {
        case .background:
            guard isProcessing, backgroundTaskID == .invalid else { return }
            backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "WatermarkLabCloudTask") { [weak self] in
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

    // MARK: - 内购与历史记录

    func purchaseProduct(_ product: Product) async {
        do {
            let updated = try await storeManager.purchase(product, apiClient: apiClient)
            wallet = updated
            recomputeQuote()
            showToast("购买成功，当前点数：\(updated.creditsBalance)")
        } catch is CancellationError {
            // 用户取消支付
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func restorePurchases() async {
        do {
            if let updated = try await storeManager.restorePurchases(apiClient: apiClient) {
                wallet = updated
                recomputeQuote()
                showToast("已恢复购买，当前点数：\(updated.creditsBalance)")
            } else {
                showToast("未发现可恢复的订阅或交易")
            }
        } catch {
            errorMessage = "恢复失败：\(error.localizedDescription)"
        }
    }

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

    func showToast(_ message: String) {
        toastMessage = message
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toastMessage == message { toastMessage = nil }
        }
    }
}
