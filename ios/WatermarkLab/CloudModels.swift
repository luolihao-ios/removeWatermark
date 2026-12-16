import Foundation
import CoreGraphics
import SwiftUI

enum RepairError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

enum AIToolID: String, CaseIterable, Identifiable, Codable, Sendable {
    case eraseWatermark = "erase_watermark"
    case enhanceVideo = "enhance_video"
    case autoSubtitle = "auto_subtitle"
    case portraitMatte = "portrait_matte"
    case eraseImage = "erase_image"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .eraseWatermark: return "去字幕水印"
        case .enhanceVideo: return "画质增强"
        case .autoSubtitle: return "AI 自动字幕"
        case .portraitMatte: return "人像抠图"
        case .eraseImage: return "图片消除"
        }
    }

    var shortSubtitle: String {
        switch self {
        case .eraseWatermark: return "无痕去滚动字幕与文字角标"
        case .enhanceVideo: return "模糊视频一键超清修复"
        case .autoSubtitle: return "语音识别并自动烧录字幕"
        case .portraitMatte: return "免绿幕人像抠像换背景"
        case .eraseImage: return "框选去图标、水印与路人"
        }
    }

    var badge: String {
        switch self {
        case .eraseWatermark: return "最热门"
        case .enhanceVideo: return "超清修复"
        case .autoSubtitle: return "口播神器"
        case .portraitMatte: return "免绿幕"
        case .eraseImage: return "秒出图"
        }
    }

    var priceHint: String {
        switch self {
        case .eraseWatermark: return "2 点/秒"
        case .enhanceVideo: return "2 点/秒"
        case .autoSubtitle: return "1 点/秒"
        case .portraitMatte: return "2 点/秒"
        case .eraseImage: return "2 点/张"
        }
    }

    var iconName: String {
        switch self {
        case .eraseWatermark: return "wand.and.stars"
        case .enhanceVideo: return "sparkles"
        case .autoSubtitle: return "captions.bubble.fill"
        case .portraitMatte: return "person.crop.rectangle.badge.plus"
        case .eraseImage: return "photo.badge.minus"
        }
    }

    var accentColor: Color {
        switch self {
        case .eraseWatermark: return .teal
        case .enhanceVideo: return .indigo
        case .autoSubtitle: return .orange
        case .portraitMatte: return .purple
        case .eraseImage: return .pink
        }
    }

    var isImageTool: Bool { self == .eraseImage }
    var needsAudioInSlice: Bool { self == .autoSubtitle }

    var creditsPerSecond: Int {
        switch self {
        case .autoSubtitle: return 1
        default: return 2
        }
    }

    var defaultPromptPlaceholder: String {
        switch self {
        case .eraseWatermark: return "例如：把前 5 秒的滚动水印去掉 / 去掉右下角文字"
        case .enhanceVideo: return "例如：把第 0 到 6 秒增强成高清画质"
        case .autoSubtitle: return "例如：给前 10 秒自动识别并添加底部中文字幕"
        case .portraitMatte: return "例如：把第 2 到 7 秒人像抠出来换白底"
        case .eraseImage: return "框选图片中需要消除的图标、水印或路人"
        }
    }

    var actionButtonTitle: String {
        switch self {
        case .eraseWatermark: return "开始 AI 无痕去水印"
        case .enhanceVideo: return "开始 AI 画质超清增强"
        case .autoSubtitle: return "开始 AI 识别并加字幕"
        case .portraitMatte: return "开始 AI 人像一键抠图"
        case .eraseImage: return "开始 AI 图片无痕消除"
        }
    }
}

enum EnhanceStyle: String, CaseIterable, Identifiable, Sendable {
    case hd = "hd"
    case natural = "natural"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .hd: return "清晰锐化（推荐）"
        case .natural: return "自然质感"
        }
    }
}

enum PortraitMatteBackground: String, CaseIterable, Identifiable, Sendable {
    case green = "green"
    case white = "white"
    case black = "black"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .green: return "绿幕（方便二次剪辑）"
        case .white: return "纯净白底"
        case .black: return "暗夜黑底"
        }
    }
}

enum SubtitlePositionPreset: String, CaseIterable, Identifiable, Sendable {
    case bottomCenter = "bottom_center"
    case lowerThird = "lower_third"
    case center = "center"
    case topCenter = "top_center"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .bottomCenter: return "底部居中"
        case .lowerThird: return "偏下三分之一"
        case .center: return "画面正中"
        case .topCenter: return "顶部居中"
        }
    }
}

enum ImageEraseScene: String, CaseIterable, Identifiable, Sendable {
    case selectedArea = "selected_area_erase"
    case fullScreenIcon = "full_screen_icon_erase"
    case fullScreenText = "full_screen_text_erase"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .selectedArea: return "框选任意消除"
        case .fullScreenIcon: return "全图去图标/Logo"
        case .fullScreenText: return "全图去文字/水印"
        }
    }
}

enum ExportResolutionTier: String, CaseIterable, Identifiable, Codable, Sendable {
    case hd1080p = "1080p"
    case uhd4k = "4k"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hd1080p: return "1080p 高清（1× 点数）"
        case .uhd4k: return "2K / 4K 超清（2× 点数）"
        }
    }

    var shortTitle: String {
        switch self {
        case .hd1080p: return "1080p"
        case .uhd4k: return "4K"
        }
    }

    var maxLongSide: CGFloat {
        switch self {
        case .hd1080p: return 1920
        case .uhd4k: return 3840
        }
    }
}

struct VideoMetadata: Sendable, Equatable {
    let width: Int
    let height: Int
    let duration: Double
    let nominalFrameRate: Double
    let isHDR: Bool
    let audioChannels: Int
    let fileSizeBytes: Int64

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}

struct VideoResult: Sendable {
    let url: URL
    let processingSeconds: Double
    let clipStart: Double
    let clipDuration: Double
    let totalDuration: Double
    let width: Int
    let height: Int
    let fileSizeBytes: Int64
    let resolutionLabel: String
    let isDemoOutput: Bool
}

struct HistoryItem: Identifiable, Equatable {
    let id: URL
    let url: URL
    let name: String
    let createdAt: Date
    let fileSizeBytes: Int64
    let duration: Double?

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
}

struct ChatMessage: Identifiable, Equatable {
    let id: UUID = UUID()
    let isUser: Bool
    let text: String
    let timestamp: Date = Date()
}

struct ActiveJobSnapshot: Codable, Sendable {
    let jobId: String
    let toolId: String
    let sourceFilename: String
    let start: Double
    let end: Double
    let resolutionTier: String
    let addTrialWatermark: Bool
    let createdAt: Date
}

enum CloudPipelineStage: String, Sendable {
    case idle
    case slicing
    case uploading
    case segmenting
    case inpainting
    case downloading
    case stitching

    var title: String {
        switch self {
        case .idle: return "准备就绪"
        case .slicing: return "1/5 本地按需切片中…"
        case .uploading: return "2/5 直传素材至火山引擎云端…"
        case .segmenting: return "3/5 提交火山引擎 AI 引擎处理…"
        case .inpainting: return "4/5 火山引擎 AI 云端渲染处理中…"
        case .downloading: return "5/5 下载云端高清结果…"
        case .stitching: return "5/5 合并原片音轨并导出成片…"
        }
    }
}

// MARK: - 后端 API 协议模型

struct UserWallet: Codable, Sendable, Equatable {
    let userId: String
    let creditsBalance: Int
    let isPro: Bool
    let subscriptionTier: String?
    let subscriptionExpiresAt: String?
    let trialGranted: Bool
    let appleLinked: Bool?
    let email: String?
    let displayName: String?

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case creditsBalance = "credits_balance"
        case isPro = "is_pro"
        case subscriptionTier = "subscription_tier"
        case subscriptionExpiresAt = "subscription_expires_at"
        case trialGranted = "trial_granted"
        case appleLinked = "apple_linked"
        case email
        case displayName = "display_name"
    }
}

struct IAPProductCatalogItem: Codable, Identifiable, Sendable, Equatable {
    let productId: String
    let title: String
    let kind: String
    let priceUsd: Double
    let credits: Int
    let periodLabel: String

    var id: String { productId }

    enum CodingKeys: String, CodingKey {
        case productId = "product_id"
        case title, kind
        case priceUsd = "price_usd"
        case credits
        case periodLabel = "period_label"
    }
}

struct AuthResponse: Codable, Sendable {
    let accessToken: String
    let wallet: UserWallet
    let products: [IAPProductCatalogItem]

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case wallet, products
    }
}

struct ParsedIntent: Codable, Sendable, Equatable {
    let start: Double
    let end: Double
    let target: String
    let confidence: Double
    let exceedsLimit: Bool
    let explanation: String

    enum CodingKeys: String, CodingKey {
        case start, end, target, confidence
        case exceedsLimit = "exceeds_limit"
        case explanation
    }
}

struct JobQuote: Codable, Sendable, Equatable {
    let billableSeconds: Int
    let baseCredits: Int
    let resolutionMultiplier: Double
    let fpsMultiplier: Double
    let totalCredits: Int
    let estimatedUsdCost: Double
    let sufficientCredits: Bool
    let maxClipSeconds: Double

    enum CodingKeys: String, CodingKey {
        case billableSeconds = "billable_seconds"
        case baseCredits = "base_credits"
        case resolutionMultiplier = "resolution_multiplier"
        case fpsMultiplier = "fps_multiplier"
        case totalCredits = "total_credits"
        case estimatedUsdCost = "estimated_usd_cost"
        case sufficientCredits = "sufficient_credits"
        case maxClipSeconds = "max_clip_seconds"
    }
}

struct PresignUploadResponse: Codable, Sendable {
    let objectKey: String
    let uploadUrl: String
    let clipUrl: String

    enum CodingKeys: String, CodingKey {
        case objectKey = "object_key"
        case uploadUrl = "upload_url"
        case clipUrl = "clip_url"
    }
}

struct CloudJob: Codable, Sendable {
    let id: String
    let toolId: String?
    let status: String
    let stageMessage: String
    let progress: Double
    let start: Double
    let end: Double
    let target: String
    let creditsCharged: Int
    let creditsRefunded: Int
    let resultUrl: String?
    let errorMessage: String?

    enum CodingKeys: String, CodingKey {
        case id
        case toolId = "tool_id"
        case status
        case stageMessage = "stage_message"
        case progress, start, end, target
        case creditsCharged = "credits_charged"
        case creditsRefunded = "credits_refunded"
        case resultUrl = "result_url"
        case errorMessage = "error_message"
    }
}
