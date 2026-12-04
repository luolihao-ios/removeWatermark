import Foundation
import CoreGraphics

enum RegionKind: String, Sendable, Equatable {
    case rectangle
    case brush
}

struct BrushStroke: Identifiable, Sendable, Equatable {
    var id: UUID = UUID()
    var points: [CGPoint]
    /// 相对于画面短边的归一化笔刷直径。
    var lineWidth: CGFloat
}

struct WatermarkRegion: Identifiable, Sendable, Equatable {
    var id: UUID = UUID()
    /// 界面坐标归一化矩形（左上角为原点，值域 0...1）。
    var rect: CGRect
    var kind: RegionKind = .rectangle
    var brushStrokes: [BrushStroke] = []
    /// 生效时间起点（秒）；nil 表示从视频开始生效。
    var startTime: Double? = nil
    /// 生效时间终点（秒）；nil 表示持续到视频结束。
    var endTime: Double? = nil

    func isActive(at seconds: Double) -> Bool {
        if let startTime, seconds < startTime - 0.001 { return false }
        if let endTime, seconds > endTime + 0.001 { return false }
        return true
    }

    var clampedRect: CGRect {
        FrameGeometry.clampNormalized(rect, minSize: 0)
    }

    var isValid: Bool {
        if kind == .brush && brushStrokes.allSatisfy({ $0.points.isEmpty }) {
            return false
        }
        let clamped = clampedRect
        return clamped.width > 0.005 && clamped.height > 0.005
    }

    mutating func updateBoundsFromBrushStrokes() {
        let allPoints = brushStrokes.flatMap(\.points)
        guard !allPoints.isEmpty else {
            rect = .zero
            return
        }
        let maxHalfWidth = (brushStrokes.map(\.lineWidth).max() ?? 0.02) * 0.65
        var minX: CGFloat = 1
        var maxX: CGFloat = 0
        var minY: CGFloat = 1
        var maxY: CGFloat = 0
        for point in allPoints {
            minX = min(minX, point.x)
            maxX = max(maxX, point.x)
            minY = min(minY, point.y)
            maxY = max(maxY, point.y)
        }
        let raw = CGRect(
            x: minX - maxHalfWidth,
            y: minY - maxHalfWidth,
            width: (maxX - minX) + maxHalfWidth * 2,
            height: (maxY - minY) + maxHalfWidth * 2
        )
        rect = FrameGeometry.clampNormalized(raw, minSize: 0.01)
    }
}

enum ExportCodec: String, CaseIterable, Identifiable, Sendable {
    case h264
    case hevc

    var id: String { rawValue }

    var title: String {
        switch self {
        case .h264: return "H.264（兼容性最佳）"
        case .hevc: return "HEVC / H.265（体积更小）"
        }
    }

    var shortTitle: String {
        switch self {
        case .h264: return "H.264"
        case .hevc: return "HEVC"
        }
    }
}

enum ExportQuality: String, CaseIterable, Identifiable, Sendable {
    case standard
    case high

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "标准"
        case .high: return "高画质"
        }
    }

    var bitrateMultiplier: Double {
        switch self {
        case .standard: return 0.65
        case .high: return 1.0
        }
    }
}

struct RepairOptions: Sendable, Equatable {
    /// 边缘羽化倍率（0.0...2.0），1.0 为按分辨率自适应默认羽化。
    var featherStrength: Double = 1.0
    /// 静态或低运动背景启用时序平滑/静态帧复用，减轻闪烁并提速。
    var temporalStabilization: Bool = true
    var codec: ExportCodec = .h264
    var quality: ExportQuality = .high
    var previewDuration: Double = 3.0
}

struct VideoMetadata: Sendable, Equatable {
    let width: Int
    let height: Int
    let duration: Double
    let nominalFrameRate: Double
    let isHDR: Bool
    let audioChannels: Int
    let fileSizeBytes: Int64

    var estimatedFrames: Int {
        guard duration.isFinite, duration > 0 else { return 0 }
        let fps = nominalFrameRate > 1 ? nominalFrameRate : 30
        return max(1, Int(round(duration * fps)))
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }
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
