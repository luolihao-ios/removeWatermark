import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import CoreText
import Foundation

enum VideoClipService {
    static func loadMetadata(for url: URL) async throws -> VideoMetadata {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard duration.isFinite, duration > 0, let videoTrack = videoTracks.first else {
            throw RepairError.message("所选文件没有可播放的视频轨道。")
        }
        let natural = try await videoTrack.load(.naturalSize)
        let preferred = try await videoTrack.load(.preferredTransform)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))
        let formats = try await videoTrack.load(.formatDescriptions)
        let isHDR = detectHDR(formats: formats)
        let audioChannels = await detectAudioChannels(asset: asset)
        let displayRect = CGRect(origin: .zero, size: natural).applying(preferred)
        let width = Int(ceil(abs(displayRect.width) / 2)) * 2
        let height = Int(ceil(abs(displayRect.height) / 2)) * 2
        let fileSize = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return VideoMetadata(
            width: max(2, width),
            height: max(2, height),
            duration: duration,
            nominalFrameRate: nominalFPS > 1 ? nominalFPS : 30,
            isHDR: isHDR,
            audioChannels: audioChannels,
            fileSizeBytes: fileSize
        )
    }

    private static func detectHDR(formats: [CMFormatDescription]) -> Bool {
        for format in formats {
            guard let ext = CMFormatDescriptionGetExtension(
                format,
                extensionKey: kCMFormatDescriptionExtension_TransferFunction
            ) else { continue }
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

    private static func normalizedTopLeftTransform(naturalSize: CGSize, preferred: CGAffineTransform) -> (transform: CGAffineTransform, displaySize: CGSize) {
        let transformed = CGRect(origin: .zero, size: naturalSize).applying(preferred)
        let normalized = preferred.concatenating(
            CGAffineTransform(translationX: -transformed.minX, y: -transformed.minY)
        )
        let size = CGSize(width: abs(transformed.width), height: abs(transformed.height))
        return (normalized, size)
    }

    private static func evenSize(_ size: CGSize, maxLongSide: CGFloat? = nil) -> CGSize {
        var w = max(2, size.width)
        var h = max(2, size.height)
        if let maxLongSide, max(w, h) > maxLongSide {
            let ratio = maxLongSide / max(w, h)
            w *= ratio
            h *= ratio
        }
        let ew = max(2, Int(ceil(w / 2)) * 2)
        let eh = max(2, Int(ceil(h / 2)) * 2)
        return CGSize(width: ew, height: eh)
    }

    /// 仅切出目标时间段（自动转正方向、按需限制长边与 30fps；默认剥离音轨省流量，AI 自动字幕模式开启 keepAudio）。
    static func sliceClip(
        source: URL,
        start: Double,
        end: Double,
        maxLongSide: CGFloat = 1920,
        cap30FPS: Bool = true,
        keepAudio: Bool = false
    ) async throws -> URL {
        try Task.checkCancellation()
        guard start.isFinite, end.isFinite, end > start + 0.05 else {
            throw RepairError.message("切片起止时间无效。")
        }

        let asset = AVURLAsset(url: source)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0.1 else {
            throw RepairError.message("原视频时长无效。")
        }
        let safeStart = max(0, min(start, duration - 0.05))
        let safeEnd = max(safeStart + 0.05, min(end, duration))
        let range = CMTimeRange(
            start: CMTime(seconds: safeStart, preferredTimescale: 60000),
            duration: CMTime(seconds: safeEnd - safeStart, preferredTimescale: 60000)
        )

        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw RepairError.message("原视频不包含视频轨道。")
        }
        let natural = try await videoTrack.load(.naturalSize)
        let preferred = try await videoTrack.load(.preferredTransform)
        let nominalFPS = Double(try await videoTrack.load(.nominalFrameRate))

        let composition = AVMutableComposition()
        guard let compVideo = composition.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else {
            throw RepairError.message("无法创建切片视频轨道。")
        }
        try compVideo.insertTimeRange(range, of: videoTrack, at: .zero)

        if keepAudio,
           let audioTrack = try await asset.loadTracks(withMediaType: .audio).first,
           let compAudio = composition.addMutableTrack(
               withMediaType: .audio,
               preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            try? compAudio.insertTimeRange(range, of: audioTrack, at: .zero)
        }

        let (upright, displaySize) = normalizedTopLeftTransform(naturalSize: natural, preferred: preferred)
        let renderSize = evenSize(displaySize, maxLongSide: maxLongSide)
        let scaleX = renderSize.width / max(1, displaySize.width)
        let scaleY = renderSize.height / max(1, displaySize.height)
        let finalTransform = upright.concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY))

        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = CMTimeRange(start: .zero, duration: range.duration)
        let layerInstruction = AVMutableVideoCompositionLayerInstruction(assetTrack: compVideo)
        layerInstruction.setTransform(finalTransform, at: .zero)
        instruction.layerInstructions = [layerInstruction]

        let targetFPS = Int32(cap30FPS ? min(30, max(15, round(nominalFPS))) : max(15, min(60, round(nominalFPS))))
        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: targetFPS)
        videoComposition.instructions = [instruction]

        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("slice-\(UUID().uuidString)")
            .appendingPathExtension("mp4")

        let preferredPreset = maxLongSide <= 1920 ? AVAssetExportPreset1920x1080 : AVAssetExportPresetHighestQuality
        guard let exporter = AVAssetExportSession(asset: composition, presetName: preferredPreset)
                ?? AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw RepairError.message("无法初始化视频切片导出器。")
        }
        exporter.outputURL = outURL
        exporter.outputFileType = .mp4
        exporter.videoComposition = videoComposition
        exporter.shouldOptimizeForNetworkUse = true

        await exporter.export()
        try Task.checkCancellation()
        guard exporter.status == .completed else {
            try? FileManager.default.removeItem(at: outURL)
            throw exporter.error ?? RepairError.message("本地切片导出失败。")
        }
        return outURL
    }

    /// 将云端修复后的局部片段拼回原视频并保留原音轨；当 trimOutputToClip 为 true 时，仅输出处理后的裁剪区间（如前 30 秒成片）。
    static func stitchClip(
        original: URL,
        repairedClip: URL,
        start: Double,
        end: Double,
        addTrialWatermark: Bool = false,
        trimOutputToClip: Bool = false,
        resolutionLabel: String = "1080p",
        isDemoOutput: Bool = false,
        startedAt: Date = Date()
    ) async throws -> VideoResult {
        try Task.checkCancellation()
        let origAsset = AVURLAsset(url: original)
        let repairedAsset = AVURLAsset(url: repairedClip)

        let totalDuration = try await origAsset.load(.duration).seconds
        let repairedDuration = try await repairedAsset.load(.duration).seconds
        guard totalDuration.isFinite, totalDuration > 0,
              repairedDuration.isFinite, repairedDuration > 0 else {
            throw RepairError.message("拼接素材时长无效。")
        }
        guard let origVideo = try await origAsset.loadTracks(withMediaType: .video).first,
              let repairedVideo = try await repairedAsset.loadTracks(withMediaType: .video).first else {
            throw RepairError.message("拼接素材缺少视频轨道。")
        }

        let natural = try await origVideo.load(.naturalSize)
        let preferred = try await origVideo.load(.preferredTransform)
        let nominalFPS = Double(try await origVideo.load(.nominalFrameRate))
        let (origUpright, displaySize) = normalizedTopLeftTransform(naturalSize: natural, preferred: preferred)
        let renderSize = evenSize(displaySize, maxLongSide: 4096)
        let origTransform = origUpright.concatenating(
            CGAffineTransform(
                scaleX: renderSize.width / max(1, displaySize.width),
                y: renderSize.height / max(1, displaySize.height)
            )
        )

        let repNatural = try await repairedVideo.load(.naturalSize)
        let repPreferred = try await repairedVideo.load(.preferredTransform)
        let (repUpright, repDisplay) = normalizedTopLeftTransform(naturalSize: repNatural, preferred: repPreferred)
        let repTransform = repUpright.concatenating(
            CGAffineTransform(
                scaleX: renderSize.width / max(1, repDisplay.width),
                y: renderSize.height / max(1, repDisplay.height)
            )
        )

        let safeStart = max(0, min(start, totalDuration - 0.05))
        let safeEnd = max(safeStart + 0.05, min(end, totalDuration))
        let replaceDuration = min(repairedDuration, safeEnd - safeStart)
        let actualEnd = safeStart + replaceDuration

        let composition = AVMutableComposition()
        guard let trackA = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let trackB = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw RepairError.message("无法创建本地拼接轨道。")
        }

        let tZero = CMTime.zero
        let tStart = CMTime(seconds: safeStart, preferredTimescale: 60000)
        let tReplaceDur = CMTime(seconds: replaceDuration, preferredTimescale: 60000)
        let tActualEnd = CMTime(seconds: actualEnd, preferredTimescale: 60000)
        let tTotal = CMTime(seconds: totalDuration, preferredTimescale: 60000)

        var instructions: [AVMutableVideoCompositionInstruction] = []

        if safeStart > 0.02 {
            let headRange = CMTimeRange(start: tZero, duration: tStart)
            try trackA.insertTimeRange(headRange, of: origVideo, at: tZero)
            let instr = AVMutableVideoCompositionInstruction()
            instr.timeRange = headRange
            let li = AVMutableVideoCompositionLayerInstruction(assetTrack: trackA)
            li.setTransform(origTransform, at: tZero)
            instr.layerInstructions = [li]
            instructions.append(instr)
        }

        let repSrcRange = CMTimeRange(start: tZero, duration: tReplaceDur)
        try trackB.insertTimeRange(repSrcRange, of: repairedVideo, at: tStart)
        let midInstr = AVMutableVideoCompositionInstruction()
        midInstr.timeRange = CMTimeRange(start: tStart, duration: tReplaceDur)
        let midLi = AVMutableVideoCompositionLayerInstruction(assetTrack: trackB)
        midLi.setTransform(repTransform, at: tStart)
        midInstr.layerInstructions = [midLi]
        instructions.append(midInstr)

        if !trimOutputToClip && totalDuration - actualEnd > 0.02 {
            let tailDur = CMTimeSubtract(tTotal, tActualEnd)
            let tailSrcRange = CMTimeRange(start: CMTime(seconds: safeEnd, preferredTimescale: 60000), duration: tailDur)
            let safeTailDur = min(tailDur.seconds, max(0, totalDuration - safeEnd))
            if safeTailDur > 0.02 {
                let clippedTailRange = CMTimeRange(
                    start: CMTime(seconds: safeEnd, preferredTimescale: 60000),
                    duration: CMTime(seconds: safeTailDur, preferredTimescale: 60000)
                )
                try trackA.insertTimeRange(clippedTailRange, of: origVideo, at: tActualEnd)
                let tailInstr = AVMutableVideoCompositionInstruction()
                tailInstr.timeRange = CMTimeRange(start: tActualEnd, duration: clippedTailRange.duration)
                let li = AVMutableVideoCompositionLayerInstruction(assetTrack: trackA)
                li.setTransform(origTransform, at: tActualEnd)
                tailInstr.layerInstructions = [li]
                instructions.append(tailInstr)
            }
            _ = tailSrcRange
        }

        if let origAudio = try await origAsset.loadTracks(withMediaType: .audio).first,
           let compAudio = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
            let compDur = composition.duration
            let audioDur = trimOutputToClip ? min(compDur.seconds, actualEnd) : min(compDur.seconds, totalDuration)
            if audioDur > 0.02 {
                try compAudio.insertTimeRange(
                    CMTimeRange(start: .zero, duration: CMTime(seconds: audioDur, preferredTimescale: 60000)),
                    of: origAudio,
                    at: .zero
                )
            }
        }

        let videoComposition = AVMutableVideoComposition()
        videoComposition.renderSize = renderSize
        videoComposition.frameDuration = CMTime(value: 1, timescale: Int32(max(24, min(60, round(nominalFPS)))))
        videoComposition.instructions = instructions

        try FileManager.default.createDirectory(at: HistoryManager.resultsFolder, withIntermediateDirectories: true)
        let outputURL = HistoryManager.resultsFolder
            .appendingPathComponent("消除-\(UUID().uuidString)")
            .appendingPathExtension("mp4")

        // 极速无损直通封装：整段处理或自动裁剪为前 30 秒成片且无需加试用水印时，直接 Passthrough 合并云端画面 + 对应时长原片音轨（约 0.2 秒！）
        if safeStart <= 0.02 && (trimOutputToClip || (totalDuration - safeEnd) <= 0.05) && !addTrialWatermark {
            if let fastResult = try? await fastPassthroughMux(
                origAsset: origAsset,
                repairedAsset: repairedAsset,
                repairedVideo: repairedVideo,
                outputURL: outputURL,
                totalDuration: trimOutputToClip ? safeEnd : totalDuration,
                replaceDuration: replaceDuration,
                renderSize: renderSize,
                resolutionLabel: resolutionLabel,
                isDemoOutput: isDemoOutput,
                startedAt: startedAt
            ) {
                return fastResult
            }
        }

        let stitchExportURL = addTrialWatermark
            ? FileManager.default.temporaryDirectory
                .appendingPathComponent("stitch-raw-\(UUID().uuidString)")
                .appendingPathExtension("mp4")
            : outputURL
        defer {
            if addTrialWatermark {
                try? FileManager.default.removeItem(at: stitchExportURL)
            }
        }

        guard let exporter = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality) else {
            throw RepairError.message("无法初始化成片导出器。")
        }
        exporter.outputURL = stitchExportURL
        exporter.outputFileType = .mp4
        exporter.videoComposition = videoComposition

        await exporter.export()
        try Task.checkCancellation()
        guard exporter.status == .completed else {
            try? FileManager.default.removeItem(at: stitchExportURL)
            throw exporter.error ?? RepairError.message("成片本地拼接失败。")
        }

        if addTrialWatermark {
            try await applyTrialWatermark(
                sourceURL: stitchExportURL,
                destinationURL: outputURL,
                renderSize: renderSize
            )
        }

        let finalDuration = (try? await AVURLAsset(url: outputURL).load(.duration).seconds) ?? totalDuration
        let fileSize = Int64((try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return VideoResult(
            url: outputURL,
            processingSeconds: Date().timeIntervalSince(startedAt),
            clipStart: safeStart,
            clipDuration: replaceDuration,
            totalDuration: finalDuration,
            width: Int(renderSize.width),
            height: Int(renderSize.height),
            fileSizeBytes: fileSize,
            resolutionLabel: resolutionLabel,
            isDemoOutput: isDemoOutput
        )
    }

    private static func fastPassthroughMux(
        origAsset: AVAsset,
        repairedAsset: AVAsset,
        repairedVideo: AVAssetTrack,
        outputURL: URL,
        totalDuration: Double,
        replaceDuration: Double,
        renderSize: CGSize,
        resolutionLabel: String,
        isDemoOutput: Bool,
        startedAt: Date
    ) async throws -> VideoResult? {
        let repDur = try await repairedAsset.load(.duration)
        guard repDur.seconds.isFinite, repDur.seconds > 0.05 else { return nil }

        let fastComp = AVMutableComposition()
        guard let compVideo = fastComp.addMutableTrack(
            withMediaType: .video,
            preferredTrackID: kCMPersistentTrackID_Invalid
        ) else { return nil }
        try compVideo.insertTimeRange(CMTimeRange(start: .zero, duration: repDur), of: repairedVideo, at: .zero)
        compVideo.preferredTransform = try await repairedVideo.load(.preferredTransform)

        if let origAudio = try await origAsset.loadTracks(withMediaType: .audio).first,
           let compAudio = fastComp.addMutableTrack(
               withMediaType: .audio,
               preferredTrackID: kCMPersistentTrackID_Invalid
           ) {
            let audioDur = min(repDur.seconds, totalDuration)
            if audioDur > 0.02 {
                try? compAudio.insertTimeRange(
                    CMTimeRange(start: .zero, duration: CMTime(seconds: audioDur, preferredTimescale: 60000)),
                    of: origAudio,
                    at: .zero
                )
            }
        }

        try? FileManager.default.removeItem(at: outputURL)
        guard let exporter = AVAssetExportSession(asset: fastComp, presetName: AVAssetExportPresetPassthrough) else {
            return nil
        }
        exporter.outputURL = outputURL
        exporter.outputFileType = .mp4
        exporter.shouldOptimizeForNetworkUse = true
        await exporter.export()
        try Task.checkCancellation()
        guard exporter.status == .completed else {
            try? FileManager.default.removeItem(at: outputURL)
            return nil
        }

        let finalDuration = (try? await AVURLAsset(url: outputURL).load(.duration).seconds) ?? repDur.seconds
        let fileSize = Int64((try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        return VideoResult(
            url: outputURL,
            processingSeconds: Date().timeIntervalSince(startedAt),
            clipStart: 0,
            clipDuration: replaceDuration,
            totalDuration: finalDuration,
            width: Int(renderSize.width),
            height: Int(renderSize.height),
            fileSizeBytes: fileSize,
            resolutionLabel: resolutionLabel,
            isDemoOutput: isDemoOutput
        )
    }

    private static func applyTrialWatermark(
        sourceURL: URL,
        destinationURL: URL,
        renderSize: CGSize
    ) async throws {
        let asset = AVURLAsset(url: sourceURL)
        let fontSize = max(16, round(min(renderSize.width, renderSize.height) * 0.028))
        let bw = ceil(fontSize * 6.4)
        let bh = ceil(fontSize * 1.7)
        guard let cgBadge = makeTrialWatermarkImage(size: CGSize(width: bw, height: bh), fontSize: fontSize) else {
            try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
            return
        }
        let badgeCI = CIImage(cgImage: cgBadge)
            .transformed(by: CGAffineTransform(scaleX: 0.5, y: 0.5))
            .transformed(by: CGAffineTransform(translationX: max(0, renderSize.width - bw - 18), y: 18))

        let filterComp: AVVideoComposition = try await withCheckedThrowingContinuation { continuation in
            AVMutableVideoComposition.videoComposition(
                with: asset,
                applyingCIFiltersWithHandler: { request in
                    let source = request.sourceImage
                    let composited = badgeCI.composited(over: source).cropped(to: source.extent)
                    request.finish(with: composited, context: nil)
                },
                completionHandler: { composition, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let composition {
                        continuation.resume(returning: composition)
                    } else {
                        continuation.resume(throwing: RepairError.message("无法创建试用版水印合成配置。"))
                    }
                }
            )
        }

        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality) else {
            throw RepairError.message("无法初始化试用版水印导出器。")
        }
        exporter.outputURL = destinationURL
        exporter.outputFileType = .mp4
        exporter.videoComposition = filterComp

        await exporter.export()
        try Task.checkCancellation()
        guard exporter.status == .completed else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw exporter.error ?? RepairError.message("试用版水印合成失败。")
        }
    }

    private static func makeTrialWatermarkImage(size: CGSize, fontSize: CGFloat) -> CGImage? {
        let scale: CGFloat = 2
        let pixelW = max(2, Int(ceil(size.width * scale)))
        let pixelH = max(2, Int(ceil(size.height * scale)))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).rawValue
        guard let ctx = CGContext(
            data: nil,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        let rect = CGRect(x: 0, y: 0, width: CGFloat(pixelW), height: CGFloat(pixelH))
        let radius = min(12, CGFloat(pixelH) * 0.25)
        let bgPath = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.addPath(bgPath)
        ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 0.38))
        ctx.fillPath()

        let font = CTFontCreateWithName("PingFangSC-Medium" as CFString, fontSize * scale, nil)
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(rawValue: kCTFontAttributeName as String): font,
            NSAttributedString.Key(rawValue: kCTForegroundColorAttributeName as String): CGColor(red: 1, green: 1, blue: 1, alpha: 0.84),
        ]
        let attrString = NSAttributedString(string: "净帧 试用版", attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrString)
        let bounds = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(
            x: (CGFloat(pixelW) - bounds.width) / 2 - bounds.origin.x,
            y: (CGFloat(pixelH) - bounds.height) / 2 - bounds.origin.y
        )
        CTLineDraw(line, ctx)
        return ctx.makeImage()
    }
}
