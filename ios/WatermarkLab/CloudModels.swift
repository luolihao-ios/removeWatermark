import Foundation
import CoreGraphics

enum RepairError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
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
        case .slicing: return "1/5 本地按需切片（剥离音轨省流量）…"
        case .uploading: return "2/5 直传切片至火山引擎云端…"
        case .segmenting: return "3/5 豆包 AI 解析目标并提交火山引擎…"
        case .inpainting: return "4/5 火山引擎 AI MediaKit v5 无痕重绘…"
        case .downloading: return "5/5 下载修复片段并本地无缝拼接…"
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

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case creditsBalance = "credits_balance"
        case isPro = "is_pro"
        case subscriptionTier = "subscription_tier"
        case subscriptionExpiresAt = "subscription_expires_at"
        case trialGranted = "trial_granted"
    }
}

struct IAPProductCatalogItem: Codable, Identifiable, Sendable, Equatable {
    let productId: String
    let title: String
    let kind: String
    let priceUsd: Double
    let credits: intOrDoublePlaceholder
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

typealias intOrDoublePlaceholder = Int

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
        case id, status
        case stageMessage = "stage_message"
        case progress, start, end, target
        case creditsCharged = "credits_charged"
        case creditsRefunded = "credits_refunded"
        case resultUrl = "result_url"
        case errorMessage = "error_message"
    }
}
