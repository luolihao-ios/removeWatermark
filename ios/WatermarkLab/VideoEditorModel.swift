import SwiftUI
import AVFoundation
import AuthenticationServices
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
    // 当前激活工具与专属选项
    @Published var activeTool: AIToolID = .eraseWatermark
    @Published var enhanceStyle: EnhanceStyle = .hd
    @Published var portraitBg: PortraitMatteBackground = .green
    @Published var subtitlePos: SubtitlePositionPreset = .bottomCenter

    // 视频素材与预览状态
    @Published var source: URL?
    @Published var metadata: VideoMetadata?
    @Published var thumbnail: PlatformImage?
    @Published var filmstrip: [PlatformImage] = []
    @Published var duration: Double = 0
    @Published var position: Double = 0

    // 对话式意图与时间段
    @Published var promptInput = ""
    @Published var messages: [ChatMessage] = [
        ChatMessage(isUser: false, text: "导入视频后，可直接点击下方按钮处理整段视频，或用一句话指定要消除的水印/字幕位置。")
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
    @Published var showAccountSheet = false
    @Published var isAuthenticating = false

    // 执行状态与断点续传
    @Published var isImporting = false
    @Published var isParsingIntent = false
    @Published var isProcessing = false
    @Published var pendingSnapshot: ActiveJobSnapshot?
    @Published var stage: CloudPipelineStage = .idle
    @Published var stageMessage = "端云协同 · 火山引擎 AI 云端渲染"
    @Published var progressFraction: Double = 0
    @Published var processingElapsedSeconds: Int = 0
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

    private static let pendingJobDefaultsKey = "watermarklab.activeJobSnapshot.v1"
    private var worker: Task<Void, Never>?
    private var progressTimerTask: Task<Void, Never>?
    private var processingStartedAt: Date?
    private var thumbnailTask: Task<Void, Never>?
    private var filmstripTask: Task<Void, Never>?
    private var lastScrubDate: Date = .distantPast
    #if canImport(UIKit)
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    #else
    private var macActivity: NSObjectProtocol?
    #endif

    static let unlimitedBetaMode = false
    static let maxVideoDurationSeconds: Double = 30.0
    static let freeTrialCredits: Int = 20

    static let defaultCatalog: [IAPProductCatalogItem] = [
        IAPProductCatalogItem(productId: "com.luolihao.watermarklab.credits.100", title: "Starter Pack", kind: "consumable", priceUsd: 2.99, credits: 100, periodLabel: "Up to 50s video erase · Never expires"),
        IAPProductCatalogItem(productId: "com.luolihao.watermarklab.credits.300", title: "Standard Pack", kind: "consumable", priceUsd: 6.99, credits: 300, periodLabel: "Up to 150s video erase · Save 22%"),
        IAPProductCatalogItem(productId: "com.luolihao.watermarklab.credits.800", title: "Pro Pack", kind: "consumable", priceUsd: 14.99, credits: 800, periodLabel: "Up to 400s video erase · Save 37%"),
    ]

    nonisolated private static var persistentSourcesFolder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("WatermarkLab/ActiveSources", isDirectory: true)
    }

    init() {
        self.demoMode = UserDefaults.standard.bool(forKey: "watermarklab.demoMode")
        self.pendingSnapshot = Self.loadPendingSnapshot()
        let isRunningUnitTests = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        guard !isRunningUnitTests else { return }
        Task {
            backendURLInput = await apiClient.baseURLString
            storeManager.startListening(apiClient: apiClient) { [weak self] updatedWallet in
                self?.wallet = updatedWallet
            }
            await storeManager.loadProducts()
            await refreshAuthIfOnline()
            await refreshHistory()
            await resumePendingJobIfNeeded()
            let welcomeKey = "watermarklab.hasSeenWelcomePaywall.v1"
            if !UserDefaults.standard.bool(forKey: welcomeKey) {
                UserDefaults.standard.set(true, forKey: welcomeKey)
                showPaywall = true
            }
        }
    }

    var privacyPolicyURLString: String {
        let base = backendURLInput.isEmpty ? "https://jingzhen-edge-api.luolihao1234.workers.dev" : backendURLInput
        return base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/privacy"
    }

    var termsOfServiceURLString: String {
        let base = backendURLInput.isEmpty ? "https://jingzhen-edge-api.luolihao1234.workers.dev" : backendURLInput
        return base.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/terms"
    }

    var clipDuration: Double { max(0, draftEnd - draftStart) }
    var effectiveProcessEnd: Double {
        guard duration > 0 else { return 0 }
        return min(duration, Self.maxVideoDurationSeconds)
    }
    var isExceedingLimit: Bool {
        duration > Self.maxVideoDurationSeconds + 0.05
    }
    var exceedsMaxDuration: Bool { false }
    var canExecute: Bool {
        source != nil && !isImporting && !isProcessing && effectiveProcessEnd >= 0.2
    }

    func selectTool(_ tool: AIToolID) {
        if activeTool != tool {
            activeTool = tool
            if !tool.isImageTool {
                draftTarget = tool.title
                recomputeQuote()
            }
        }
    }

    func refreshAuthIfOnline() async {
        guard !demoMode else { return }
        do {
            let auth = try await apiClient.authenticate()
            wallet = auth.wallet
            if !auth.products.isEmpty { catalog = auth.products }
            recomputeQuote()
        } catch {
            // 离线时不打扰
        }
    }

    func handleAppleSignInCompletion(_ result: Result<ASAuthorization, Error>, onSuccess: (() -> Void)? = nil) {
        switch result {
        case .success(let auth):
            guard let cred = auth.credential as? ASAuthorizationAppleIDCredential,
                  let tokenData = cred.identityToken,
                  let idToken = String(data: tokenData, encoding: .utf8) else {
                errorMessage = "未获取到有效的 Apple 登录凭证。"
                return
            }
            let fullName = [cred.fullName?.familyName, cred.fullName?.givenName]
                .compactMap { $0 }
                .joined()
            let displayName = fullName.isEmpty ? nil : fullName
            isAuthenticating = true
            Task {
                defer { isAuthenticating = false }
                do {
                    let resp = try await apiClient.signInWithApple(identityToken: idToken, displayName: displayName)
                    wallet = resp.wallet
                    if !resp.products.isEmpty { catalog = resp.products }
                    recomputeQuote()
                    showToast(L10n.tr("toast.apple_linked"))
                    onSuccess?()
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        case .failure(let error):
            let nsErr = error as NSError
            if nsErr.code == ASAuthorizationError.canceled.rawValue { return }
            errorMessage = "Apple Sign-In unavailable yet (enable Sign in with Apple in Apple Developer Portal): \(error.localizedDescription)"
        }
    }

    func registerWithEmail(email: String, password: String) async -> String? {
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            let resp = try await apiClient.registerEmail(email: email, password: password)
            wallet = resp.wallet
            if !resp.products.isEmpty { catalog = resp.products }
            recomputeQuote()
            showToast(L10n.tr("toast.account_created"))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func loginWithEmail(email: String, password: String) async -> String? {
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            let resp = try await apiClient.loginEmail(email: email, password: password)
            wallet = resp.wallet
            if !resp.products.isEmpty { catalog = resp.products }
            recomputeQuote()
            showToast(L10n.tr("toast.signed_in"))
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    func signOutToGuest() async {
        await apiClient.clearAccessToken()
        wallet = nil
        await refreshAuthIfOnline()
        showToast(L10n.tr("toast.signed_out"))
    }

    func deleteCloudAccount() async {
        do {
            try await apiClient.deleteAccount()
            wallet = nil
            clearPendingSnapshot()
            showToast("云端账号与数据已永久注销")
        } catch {
            errorMessage = "注销失败：\(error.localizedDescription)"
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

    func clearCurrentVideo() {
        guard !isProcessing else { return }
        thumbnailTask?.cancel()
        filmstripTask?.cancel()
        if let previous = source, pendingSnapshot?.sourceFilename != previous.lastPathComponent {
            try? FileManager.default.removeItem(at: previous)
        }
        source = nil
        metadata = nil
        thumbnail = nil
        filmstrip = []
        duration = 0
        position = 0
        draftStart = 0
        draftEnd = 0
        tapPoint = nil
        result = nil
        savedToPhotos = false
        stage = .idle
        stageMessage = "请导入视频开始处理"
        quote = nil
    }

    func importVideo(_ url: URL, moveIfTemporary: Bool = false) async {
        guard !isProcessing, !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let copied = try await Task.detached(priority: .userInitiated) {
                try FileManager.default.createDirectory(at: Self.persistentSourcesFolder, withIntermediateDirectories: true)
                let ext = url.pathExtension.isEmpty ? "mov" : url.pathExtension
                let destination = Self.persistentSourcesFolder
                    .appendingPathComponent("src-\(UUID().uuidString)")
                    .appendingPathExtension(ext)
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
                if let previous = source, pendingSnapshot?.sourceFilename != previous.lastPathComponent {
                    try? FileManager.default.removeItem(at: previous)
                }

                source = copied
                metadata = meta
                duration = meta.duration
                position = 0
                draftStart = 0
                draftEnd = min(meta.duration, Self.maxVideoDurationSeconds)
                tapPoint = nil
                thumbnail = PlatformImage.fromCGImage(cg)
                filmstrip = []
                result = nil
                savedToPhotos = false
                stage = .idle
                if meta.duration > Self.maxVideoDurationSeconds + 0.05 {
                    stageMessage = "视频超过 30 秒，将自动截取前 30 秒处理并生成 30 秒成片"
                } else {
                    stageMessage = "已载入视频（\(String(format: "%.1f", meta.duration)) 秒），点击下方按钮开始处理"
                }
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
            draftEnd = Self.unlimitedBetaMode ? duration : min(duration, draftStart + 5.0)
        }
        recomputeQuote()
    }

    func setDraftEndToCurrent() {
        draftEnd = max(min(duration, draftStart + 0.5), min(duration, position))
        recomputeQuote()
    }

    func selectFullVideoRange() {
        guard duration > 0 else { return }
        draftStart = 0
        draftEnd = duration
        recomputeQuote()
    }

    func recomputeQuote() {
        guard let meta = metadata, effectiveProcessEnd > 0 else {
            quote = nil
            return
        }
        let tool = activeTool
        let processSec = effectiveProcessEnd
        let billable = max(1, Int(ceil(processSec - 1e-6)))
        let base = max(tool.creditsPerSecond, billable * tool.creditsPerSecond)
        let resMult: Double = (resolutionTier == .uhd4k || (max(meta.width, meta.height) > 1920 && resolutionTier == .uhd4k)) ? 2.0 : 1.0
        let effectiveFPS = cap30FPS ? min(30.0, meta.nominalFrameRate) : meta.nominalFrameRate
        let fpsMult: Double = effectiveFPS > 35.0 ? 1.5 : 1.0
        let total = Self.unlimitedBetaMode ? 0 : Int(ceil(Double(base) * resMult * fpsMult))
        let balance = wallet?.creditsBalance ?? Self.freeTrialCredits
        quote = JobQuote(
            billableSeconds: billable,
            baseCredits: base,
            resolutionMultiplier: resMult,
            fpsMultiplier: fpsMult,
            totalCredits: total,
            estimatedUsdCost: Double(billable) * (tool == .autoSubtitle ? 0.0001 : 0.0023) * resMult,
            sufficientCredits: (Self.unlimitedBetaMode || demoMode) ? true : (balance >= total),
            maxClipSeconds: Self.maxVideoDurationSeconds
        )

        if !demoMode && !Self.unlimitedBetaMode {
            let s: Double = 0
            let e = processSec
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
                if let serverQuote = try? await apiClient.quoteJob(toolId: tool, start: s, end: e, metadata: adjustedMeta, tier: tier) {
                    self.quote = serverQuote
                }
            }
        }
    }

    private static func localFallbackIntent(prompt: String, duration: Double, position: Double, tapPoint: CGPoint?) -> ParsedIntent {
        let start = Self.unlimitedBetaMode ? 0 : max(0, min(position, max(0, duration - 1)))
        let end = Self.unlimitedBetaMode ? duration : min(duration, start + 5.0)
        var target = prompt
        if let tapPoint {
            target += String(format: " (%.2f, %.2f)", tapPoint.x, tapPoint.y)
        }
        return ParsedIntent(
            start: (start * 10).rounded() / 10,
            end: (end * 10).rounded() / 10,
            target: target,
            confidence: 0.75,
            exceedsLimit: Self.unlimitedBetaMode ? false : ((end - start) > 15.0),
            explanation: String(format: "已解析 %.1fs ~ %.1fs，目标：%@", start, end, target)
        )
    }

    private func buildToolOptions(for tool: AIToolID) -> [String: String] {
        switch tool {
        case .enhanceVideo:
            return ["enhance_style": enhanceStyle.rawValue, "scene": "common"]
        case .portraitMatte:
            return ["background_color": portraitBg.rawValue]
        case .autoSubtitle:
            return ["subtitle_pos_preset": subtitlePos.rawValue, "subtitle_font_type": "sy_black"]
        default:
            return [:]
        }
    }

    // MARK: - 端云协同执行（支持 4 个视频工具 + 切后台断点续传）

    /// 当余额不足处理整段（例如新客仅有 20 积分 = 10 秒免费额度，但传了一个 25 秒视频），计算当前余额最多能免费体验的秒数。
    var affordablePreviewSeconds: Int {
        guard !demoMode, let meta = metadata, let q = quote, !q.sufficientCredits else { return 0 }
        let balance = wallet?.creditsBalance ?? 0
        let rate = max(1, activeTool.creditsPerSecond)
        let resMult: Double = (resolutionTier == .uhd4k || (max(meta.width, meta.height) > 1920 && resolutionTier == .uhd4k)) ? 2.0 : 1.0
        let effectiveFPS = cap30FPS ? min(30.0, meta.nominalFrameRate) : meta.nominalFrameRate
        let fpsMult: Double = effectiveFPS > 35.0 ? 1.5 : 1.0
        let perSecCredits = max(1, Int(ceil(Double(rate) * resMult * fpsMult)))
        let maxSec = min(Int(floor(effectiveProcessEnd)), balance / perSecCredits)
        return maxSec >= 2 ? maxSec : 0
    }

    func executeRemoval(overrideMaxSeconds: Double? = nil) {
        guard canExecute, let source, let meta = metadata else { return }
        if overrideMaxSeconds == nil, !Self.unlimitedBetaMode, !demoMode, let quote, !quote.sufficientCredits {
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

            let tool = activeTool
            let s: Double = 0
            let capSec = overrideMaxSeconds ?? Self.maxVideoDurationSeconds
            let e: Double = min(meta.duration, capSec)
            let target = tool.title
            let tier = resolutionTier
            let limitFPS = cap30FPS
            let tap = tapPoint
            let isDemo = demoMode
            // 新用户 30 秒免费体验导出无试用水印
            let isTrialUser = false
            let toolOptions = buildToolOptions(for: tool)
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

            beginForegroundKeepAlive()
            startProgressTicker(startedAt: started)

            worker = Task.detached(priority: .userInitiated) { [weak self] in
                var sliceURL: URL?
                var downloadedURL: URL?
                defer {
                    if let sliceURL { try? FileManager.default.removeItem(at: sliceURL) }
                    if let downloadedURL { try? FileManager.default.removeItem(at: downloadedURL) }
                }

                do {
                    log.write("slice_start", ["tool": tool.rawValue, "start": s, "end": e, "tier": tier.rawValue, "keepAudio": tool.needsAudioInSlice])
                    let sliced = try await VideoClipService.sliceClip(
                        source: source,
                        start: s,
                        end: e,
                        maxLongSide: tier.maxLongSide,
                        cap30FPS: limitFPS,
                        keepAudio: tool.needsAudioInSlice
                    )
                    sliceURL = sliced

                    let clipToStitch: URL
                    if isDemo {
                        await MainActor.run { [weak self] in
                            self?.stage = .inpainting
                            self?.stageMessage = "演示模式：本地切片模拟（未连云端）…"
                            self?.progressFraction = 0.55
                        }
                        try await Task.sleep(nanoseconds: 600_000_000)
                        clipToStitch = sliced
                    } else {
                        guard let api = await self?.apiClient else { throw RepairError.message("客户端未就绪") }
                        await MainActor.run { [weak self] in
                            self?.stage = .uploading
                            self?.stageMessage = CloudPipelineStage.uploading.title
                            self?.progressFraction = max(self?.progressFraction ?? 0, 0.22)
                        }
                        let presign = try await api.presignUpload(toolId: tool, filename: sliced.lastPathComponent)
                        try await api.uploadFile(fileURL: sliced, to: presign.uploadUrl)

                        let initialJob = try await api.createVideoJob(
                            toolId: tool,
                            objectKey: presign.objectKey,
                            start: s,
                            end: e,
                            target: target,
                            metadata: effectiveMeta,
                            tier: tier,
                            tapPoint: tap,
                            options: toolOptions
                        )
                        let snap = ActiveJobSnapshot(
                            jobId: initialJob.id,
                            toolId: tool.rawValue,
                            sourceFilename: source.lastPathComponent,
                            start: s,
                            end: e,
                            resolutionTier: tier.rawValue,
                            addTrialWatermark: isTrialUser,
                            createdAt: Date()
                        )
                        await MainActor.run { [weak self] in
                            self?.savePendingSnapshot(snap)
                        }

                        let completedJob = try await Self.pollUntilFinished(api: api, initialJob: initialJob) { st, msg, prog in
                            await MainActor.run { [weak self] in
                                self?.stage = st == "inpainting" ? .inpainting : .segmenting
                                self?.stageMessage = msg
                                let targetProg = max(0.32, min(0.88, 0.25 + prog * 0.6))
                                self?.progressFraction = max(self?.progressFraction ?? 0, targetProg)
                            }
                        }

                        if completedJob.status == "failed" {
                            await MainActor.run { [weak self] in self?.clearPendingSnapshot() }
                            let refreshed = try? await api.fetchWallet()
                            await MainActor.run { [weak self] in
                                if let refreshed { self?.wallet = refreshed }
                                self?.recomputeQuote()
                            }
                            throw RepairError.message(completedJob.errorMessage ?? "云端处理失败，已自动全额退还点数。")
                        }

                        guard let resultURLString = completedJob.resultUrl else {
                            throw RepairError.message("云端未返回结果下载地址。")
                        }
                        await MainActor.run { [weak self] in
                            self?.stage = .downloading
                            self?.stageMessage = CloudPipelineStage.downloading.title
                            self?.progressFraction = max(self?.progressFraction ?? 0, 0.92)
                        }
                        let dl = try await api.downloadResult(from: resultURLString)
                        downloadedURL = dl
                        clipToStitch = dl
                    }

                    await MainActor.run { [weak self] in
                        self?.stage = .stitching
                        self?.stageMessage = CloudPipelineStage.stitching.title
                        self?.progressFraction = max(self?.progressFraction ?? 0, 0.96)
                    }
                    let finalResult = try await VideoClipService.stitchClip(
                        original: source,
                        repairedClip: clipToStitch,
                        start: s,
                        end: e,
                        addTrialWatermark: !isDemo && isTrialUser,
                        trimOutputToClip: true,
                        resolutionLabel: tier.shortTitle,
                        isDemoOutput: isDemo,
                        startedAt: started
                    )

                    await MainActor.run { [weak self] in self?.clearPendingSnapshot() }
                    await self?.refreshAuthIfOnline()
                    await self?.refreshHistory()
                    await MainActor.run { [weak self] in
                        self?.result = finalResult
                        self?.stage = .idle
                        self?.progressFraction = 1.0
                        let trimmed = meta.duration > Self.maxVideoDurationSeconds + 0.05
                        self?.stageMessage = isDemo
                            ? "本地演示完成"
                            : (trimmed ? "\(tool.title)完成！已生成前 30 秒成片" : "\(tool.title)完成！可直接播放预览")
                        self?.recomputeQuote()
                    }
                } catch {
                    log.write("task_ended", ["message": error.localizedDescription, "cancelled": error is CancellationError])
                    await MainActor.run { [weak self] in
                        self?.stage = .idle
                        if error is CancellationError {
                            if self?.pendingSnapshot != nil {
                                self?.stageMessage = "已切至后台等待，回到 App 自动续传进度"
                            } else {
                                self?.stageMessage = "已取消当前任务"
                            }
                        } else {
                            self?.clearPendingSnapshot()
                            self?.errorMessage = error.localizedDescription
                            self?.stageMessage = "处理失败，可重新发起"
                        }
                    }
                }

                await MainActor.run { [weak self] in
                    self?.finishProcessingCleanup()
                }
            }
        } catch {
            errorMessage = "无法创建诊断日志：\(error.localizedDescription)"
        }
    }

    /// 切回前台或重开 App 时自动恢复未完成的云端任务，避免切去微信后丢单！
    func resumePendingJobIfNeeded() async {
        guard !isProcessing, !demoMode, let snap = pendingSnapshot else { return }
        let srcURL = Self.persistentSourcesFolder.appendingPathComponent(snap.sourceFilename)
        guard FileManager.default.fileExists(atPath: srcURL.path) else {
            clearPendingSnapshot()
            return
        }

        if source != srcURL {
            source = srcURL
            if let meta = try? await VideoClipService.loadMetadata(for: srcURL) {
                metadata = meta
                duration = meta.duration
                draftStart = snap.start
                draftEnd = snap.end
            }
        }
        if let t = AIToolID(rawValue: snap.toolId) { activeTool = t }

        isProcessing = true
        stage = .inpainting
        stageMessage = "已自动恢复上次未完成的云端任务，正在查询进度…"
        progressFraction = 0.50
        beginForegroundKeepAlive()
        startProgressTicker(startedAt: snap.createdAt)

        worker = Task.detached(priority: .userInitiated) { [weak self] in
            var downloadedURL: URL?
            defer {
                if let downloadedURL { try? FileManager.default.removeItem(at: downloadedURL) }
            }
            do {
                guard let api = await self?.apiClient else { throw RepairError.message("客户端未就绪") }
                let firstPoll = try await api.getJob(id: snap.jobId)
                let completed = try await Self.pollUntilFinished(api: api, initialJob: firstPoll) { st, msg, prog in
                    await MainActor.run { [weak self] in
                        self?.stage = st == "inpainting" ? .inpainting : .segmenting
                        self?.stageMessage = msg
                        let targetProg = max(0.35, min(0.88, 0.25 + prog * 0.6))
                        self?.progressFraction = max(self?.progressFraction ?? 0, targetProg)
                    }
                }
                if completed.status == "failed" {
                    await MainActor.run { [weak self] in self?.clearPendingSnapshot() }
                    await self?.refreshAuthIfOnline()
                    throw RepairError.message(completed.errorMessage ?? "云端任务失败，点数已自动退还。")
                }
                guard let urlStr = completed.resultUrl else {
                    throw RepairError.message("云端任务未返回结果地址。")
                }
                await MainActor.run { [weak self] in
                    self?.stage = .downloading
                    self?.stageMessage = "正在下载已完成的处理片段…"
                    self?.progressFraction = 0.88
                }
                let dl = try await api.downloadResult(from: urlStr)
                downloadedURL = dl

                await MainActor.run { [weak self] in
                    self?.stage = .stitching
                    self?.stageMessage = CloudPipelineStage.stitching.title
                    self?.progressFraction = 0.94
                }
                let tier = ExportResolutionTier(rawValue: snap.resolutionTier) ?? .hd1080p
                let finalResult = try await VideoClipService.stitchClip(
                    original: srcURL,
                    repairedClip: dl,
                    start: snap.start,
                    end: snap.end,
                    addTrialWatermark: snap.addTrialWatermark,
                    trimOutputToClip: true,
                    resolutionLabel: tier.shortTitle,
                    isDemoOutput: false,
                    startedAt: snap.createdAt
                )
                await MainActor.run { [weak self] in self?.clearPendingSnapshot() }
                await self?.refreshAuthIfOnline()
                await self?.refreshHistory()
                await MainActor.run { [weak self] in
                    self?.result = finalResult
                    self?.stage = .idle
                    self?.progressFraction = 1.0
                    self?.stageMessage = "云端任务已自动续传完成！"
                    self?.showToast("云端视频处理已完成")
                }
            } catch {
                await MainActor.run { [weak self] in
                    self?.stage = .idle
                    if !(error is CancellationError) {
                        self?.clearPendingSnapshot()
                        self?.errorMessage = error.localizedDescription
                    }
                }
            }
            await MainActor.run { [weak self] in self?.finishProcessingCleanup() }
        }
    }

    private static func pollUntilFinished(
        api: CloudAPIClient,
        initialJob: CloudJob,
        onUpdate: @Sendable (String, String, Double) async -> Void
    ) async throws -> CloudJob {
        var job = initialJob
        while job.status != "completed" && job.status != "failed" {
            try Task.checkCancellation()
            await onUpdate(job.status, job.stageMessage, job.progress)
            try await Task.sleep(nanoseconds: 1_500_000_000)
            job = try await api.getJob(id: job.id)
        }
        return job
    }

    func cancel() {
        clearPendingSnapshot()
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
                    // 后台时间耗尽时不清除 pendingSnapshot，只暂停轮询，回前台自动续传！
                    self?.worker?.cancel()
                    self?.endBackgroundGraceTask()
                }
            }
        case .active:
            endBackgroundGraceTask()
            Task { await resumePendingJobIfNeeded() }
        default:
            break
        }
        #endif
    }

    private func beginForegroundKeepAlive() {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = true
        #else
        macActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Edge-Cloud Video Processing"
        )
        #endif
    }

    private func startProgressTicker(startedAt: Date) {
        progressTimerTask?.cancel()
        processingStartedAt = startedAt
        processingElapsedSeconds = max(0, Int(Date().timeIntervalSince(startedAt)))
        progressTimerTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.isProcessing, !Task.isCancelled else { break }
                let elapsed = max(0, Int(Date().timeIntervalSince(self.processingStartedAt ?? startedAt)))
                self.processingElapsedSeconds = elapsed

                // 平滑推进进度条，杜绝停滞卡死感（永不倒退，最高渐近 95% 等待最终完成）
                let ceiling: Double
                let step: Double
                switch self.stage {
                case .slicing:
                    ceiling = 0.20; step = 0.025
                case .uploading:
                    ceiling = 0.34; step = 0.02
                case .segmenting, .inpainting:
                    ceiling = 0.92; step = max(0.004, (ceiling - self.progressFraction) * 0.055)
                case .downloading:
                    ceiling = 0.96; step = 0.02
                case .stitching:
                    ceiling = 0.99; step = 0.02
                case .idle:
                    ceiling = 1.0; step = 0
                }
                if self.progressFraction < ceiling {
                    self.progressFraction = min(ceiling, self.progressFraction + step)
                }
            }
        }
    }

    private func finishProcessingCleanup() {
        progressTimerTask?.cancel()
        progressTimerTask = nil
        processingStartedAt = nil
        isProcessing = false
        worker = nil
        #if canImport(UIKit)
        endBackgroundGraceTask()
        UIApplication.shared.isIdleTimerDisabled = false
        #else
        if let act = macActivity {
            ProcessInfo.processInfo.endActivity(act)
            macActivity = nil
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

    private func savePendingSnapshot(_ snapshot: ActiveJobSnapshot) {
        pendingSnapshot = snapshot
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.pendingJobDefaultsKey)
        }
    }

    private func clearPendingSnapshot() {
        pendingSnapshot = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingJobDefaultsKey)
    }

    private static func loadPendingSnapshot() -> ActiveJobSnapshot? {
        guard let data = UserDefaults.standard.data(forKey: pendingJobDefaultsKey),
              let snap = try? JSONDecoder().decode(ActiveJobSnapshot.self, from: data) else {
            return nil
        }
        if Date().timeIntervalSince(snap.createdAt) > 3600 {
            UserDefaults.standard.removeObject(forKey: pendingJobDefaultsKey)
            return nil
        }
        return snap
    }

    // MARK: - 内购与历史记录

    func purchaseProduct(_ product: Product) async {
        do {
            let updated = try await storeManager.purchase(product, apiClient: apiClient)
            wallet = updated
            recomputeQuote()
            showToast("购买成功，当前点数：\(updated.creditsBalance)")
        } catch is CancellationError {
            // 取消支付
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
