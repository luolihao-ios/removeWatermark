import AVFoundation
import CoreImage
import AudioToolbox

struct VideoRequest: Sendable {
    let source: URL
    let regions: [WatermarkRegion]
    var startSeconds: Double = 0
    var durationLimit: Double? = nil
    var options: RepairOptions = RepairOptions()

    init(source: URL, regions: [WatermarkRegion], startSeconds: Double = 0,
         durationLimit: Double? = nil, options: RepairOptions = RepairOptions()) {
        self.source = source
        self.regions = regions
        self.startSeconds = startSeconds
        self.durationLimit = durationLimit
        self.options = options
    }

    init(source: URL, selection: CGRect, startSeconds: Double = 0,
         durationLimit: Double? = nil, options: RepairOptions = RepairOptions()) {
        self.source = source
        self.regions = [WatermarkRegion(rect: selection)]
        self.startSeconds = startSeconds
        self.durationLimit = durationLimit
        self.options = options
    }

    var selection: CGRect { regions.first?.rect ?? .zero }
}

struct ProcessingProgress: Sendable {
    let fraction: Double
    let frames: Int
    let estimatedTotalFrames: Int
    let elapsed: Double
    let estimatedRemainingSeconds: Double?
    let meanInferenceMS: Double
    let thermalState: ProcessInfo.ThermalState
    let skippedOrReusedFrames: Int
}

struct VideoResult: Sendable {
    let url: URL
    let frames: Int
    let processingSeconds: Double
    let meanInferenceMS: Double
    let clipStart: Double
    let clipDuration: Double
    let width: Int
    let height: Int
    let fileSizeBytes: Int64
    let codec: ExportCodec
}

final class VideoProcessor: @unchecked Sendable {
    private let factory: (CIContext) throws -> FrameInpainter

    /// 按 Apple HDR 指南，在 10→8 位解码时同步转换 BT.709，避免事后量化补救。
    static let readerSettings: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
    ]

    init(factory: @escaping (CIContext) throws -> FrameInpainter = { try LaMaInpainter(context: $0) }) {
        self.factory = factory
    }

    /// 所有推理、渲染均在调用者的后台任务执行，不进入主线程。
    func process(request: VideoRequest, log: Diagnostics,
                 progress: @escaping @Sendable (ProcessingProgress) async -> Void) async throws -> VideoResult {
        try Task.checkCancellation()
        guard request.startSeconds.isFinite, request.startSeconds >= 0 else {
            throw RepairError.message("起始时间无效，请重新选择预览位置。")
        }
        let normalizedRegions = try Self.validatedRegions(request.regions)

        let started = Date()
        let asset = AVURLAsset(url: request.source)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw RepairError.message("文件中没有可处理的视频轨道。")
        }
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > request.startSeconds else {
            throw RepairError.message("视频时长无效，或预览位置已到片尾。")
        }
        let clipDuration = min(request.durationLimit ?? duration, duration - request.startSeconds)
        guard clipDuration.isFinite, clipDuration > 0 else { throw RepairError.message("处理时长必须大于零。") }
        let range = CMTimeRange(start: CMTime(seconds: request.startSeconds, preferredTimescale: 60000),
                                duration: CMTime(seconds: clipDuration, preferredTimescale: 60000))
        let natural = try await track.load(.naturalSize)
        let preferred = try await track.load(.preferredTransform)
        let nominalFPS = Double(try await track.load(.nominalFrameRate))
        let estimatedTotalFrames = max(1, Int(round(clipDuration * (nominalFPS > 1 ? nominalFPS : 30))))

        let transform = FrameGeometry.uprightTransform(naturalSize: natural, preferred: preferred)
        let display = CGRect(origin: .zero, size: natural).applying(transform).size
        // H.264 / HEVC 要求偶数尺寸，罕见的奇数尺寸补足到最近偶数像素。
        let width = Int(ceil(abs(display.width) / 2)) * 2
        let height = Int(ceil(abs(display.height) / 2)) * 2
        guard width > 0, height > 0, width <= 4096, height <= 4096 else {
            throw RepairError.message("验证版支持宽高不超过 4096 像素的视频，请先降低分辨率。")
        }
        let size = CGSize(width: width, height: height)
        let context = CIContext(options: [.cacheIntermediates: false])
        log.write("model_loading")
        let inpainter = try factory(context)
        inpainter.resetTemporalState()
        try Task.checkCancellation()
        log.write("model_ready", ["initializationSeconds": Date().timeIntervalSince(started)])

        let outputFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("处理结果", isDirectory: true)
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        let outputURL = outputFolder.appendingPathComponent("修复-\(UUID().uuidString).mp4")
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let videoOutput = AVAssetReaderTrackOutput(track: track, outputSettings: Self.readerSettings)
        videoOutput.alwaysCopiesSampleData = false
        guard reader.canAdd(videoOutput) else { throw RepairError.message("无法读取此视频编码。") }
        reader.add(videoOutput)

        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        var succeeded = false
        defer {
            reader.cancelReading()
            if !succeeded {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: outputURL)
                log.write("incomplete_output_removed")
            }
        }

        let (selectedCodec, settings) = Self.videoWriterSettings(
            width: width, height: height, options: request.options, writer: writer
        )
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RepairError.message("设备不支持此视频尺寸的视频编码。")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw RepairError.message("无法创建视频编码器。") }
        writer.add(videoInput)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]])

        let audio = try await prepareAudio(asset: asset, writer: writer, range: range, log: log)
        defer { audio?.reader.cancelReading() }
        guard writer.startWriting() else { throw writer.error ?? RepairError.message("视频写入启动失败。") }
        writer.startSession(atSourceTime: range.start)
        guard reader.startReading() else { throw reader.error ?? RepairError.message("视频读取启动失败。") }
        if let audio, !audio.reader.startReading() {
            throw audio.reader.error ?? RepairError.message("音频读取启动失败。")
        }
        log.write("processing", [
            "width": width, "height": height, "start": request.startSeconds,
            "duration": clipDuration, "audio": audio != nil,
            "regionsCount": normalizedRegions.count,
            "codec": selectedCodec.rawValue,
            "quality": request.options.quality.rawValue,
            "temporalStabilization": request.options.temporalStabilization,
            "featherStrength": request.options.featherStrength,
            "mode": "LaMa逐帧局部修复；SDR \(selectedCodec.shortTitle)"
        ])

        // 音频与视频并行推进，避免写入器因等待另一轨道而阻塞。
        let audioTask = Task {
            do { try await Self.pumpAudio(audio, writer: writer, end: range.end) }
            catch {
                writer.cancelWriting()
                throw error
            }
        }
        defer { audioTask.cancel() }
        var frames = 0
        var reusedOrSkippedFrames = 0
        var inferenceSeconds = 0.0
        var lastPTS: CMTime?
        let outputColorSpace = CGColorSpace(name: CGColorSpace.itur_709)
        do {
            while true {
                try Task.checkCancellation()
                try await Self.waitUntilReady(videoInput, writer: writer)
                enum FrameStep {
                    case eof
                    case skipBeforeStart
                    case skipDuplicatePTS(Double)
                    case encoded(CVPixelBuffer, CMTime, Double, Bool)
                }
                let step: FrameStep = try autoreleasepool {
                    guard let sample = videoOutput.copyNextSampleBuffer() else { return .eof }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                    if CMTimeCompare(pts, range.end) >= 0 { return .eof }
                    if CMTimeCompare(pts, range.start) < 0 { return .skipBeforeStart }
                    if let lastPTS, CMTimeCompare(pts, lastPTS) <= 0 {
                        return .skipDuplicatePTS(pts.seconds)
                    }
                    guard let inputBuffer = CMSampleBufferGetImageBuffer(sample) else {
                        throw RepairError.message("无法解码视频帧。")
                    }
                    guard let pool = adaptor.pixelBufferPool else {
                        throw RepairError.message("视频编码缓冲区尚未就绪。")
                    }
                    var buffer: CVPixelBuffer?
                    let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
                    guard status == kCVReturnSuccess, let buffer else { throw RepairError.message("设备可用内存不足。") }
                    let frame = CIImage(cvPixelBuffer: inputBuffer).transformed(by: transform)
                        .clampedToExtent().cropped(to: CGRect(origin: .zero, size: size))
                    let inferenceStart = Date()
                    let repairedResult = try inpainter.repair(
                        frame,
                        regions: normalizedRegions,
                        size: size,
                        options: request.options,
                        frameTime: pts.seconds
                    )
                    context.render(repairedResult.image, to: buffer, bounds: CGRect(origin: .zero, size: size),
                                   colorSpace: outputColorSpace)
                    return .encoded(buffer, pts, Date().timeIntervalSince(inferenceStart), repairedResult.reusedStatic)
                }
                var reachedEOF = false
                switch step {
                case .eof:
                    reachedEOF = true
                case .skipBeforeStart:
                    continue
                case .skipDuplicatePTS(let ptsSeconds):
                    log.write("duplicate_pts_skipped", ["pts": ptsSeconds])
                    continue
                case .encoded(let buffer, let pts, let seconds, let reusedStatic):
                    if frames == 0 {
                        log.write("first_decoded_video_sample", ["pts": pts.seconds,
                            "sessionStart": range.start.seconds, "sessionEnd": range.end.seconds])
                    }
                    try Task.checkCancellation()
                    guard adaptor.append(buffer, withPresentationTime: pts) else {
                        throw writer.error ?? RepairError.message("视频帧写入失败。")
                    }
                    frames += 1
                    if reusedStatic { reusedOrSkippedFrames += 1 }
                    lastPTS = pts
                    inferenceSeconds += seconds
                    let elapsed = Date().timeIntervalSince(started)
                    let thermalState = ProcessInfo.processInfo.thermalState
                    if frames == 1 || frames % 5 == 0 {
                        let fraction = max(0, min(0.99, (pts.seconds - request.startSeconds) / clipDuration))
                        let eta: Double? = fraction > 0.03 ? max(0, elapsed * (1 - fraction) / fraction) : nil
                        await progress(ProcessingProgress(
                            fraction: fraction,
                            frames: frames,
                            estimatedTotalFrames: max(frames, estimatedTotalFrames),
                            elapsed: elapsed,
                            estimatedRemainingSeconds: eta,
                            meanInferenceMS: inferenceSeconds * 1000 / Double(frames),
                            thermalState: thermalState,
                            skippedOrReusedFrames: reusedOrSkippedFrames
                        ))
                    }
                    if frames == 1 || frames % 30 == 0 {
                        log.write("frames", ["count": frames, "sourcePTS": pts.seconds, "elapsedSeconds": elapsed,
                            "meanInferenceMS": inferenceSeconds * 1000 / Double(frames),
                            "reusedStaticFrames": reusedOrSkippedFrames,
                            "thermalState": thermalState.rawValue])
                    }
                }
                if reachedEOF { break }
            }
            guard reader.status != .failed else { throw reader.error ?? RepairError.message("视频解码中断。") }
            guard frames > 0 else { throw RepairError.message("所选片段没有可处理的视频帧。") }
            videoInput.markAsFinished()
            try await audioTask.value
            try Task.checkCancellation()
            writer.endSession(atSourceTime: range.end)
            await writer.finishWriting()
            try Task.checkCancellation()
            guard writer.status == .completed else { throw writer.error ?? RepairError.message("视频未能完整保存。") }
            let fileSizeBytes = Int64((try? outputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            let result = VideoResult(
                url: outputURL,
                frames: frames,
                processingSeconds: Date().timeIntervalSince(started),
                meanInferenceMS: inferenceSeconds * 1000 / Double(frames),
                clipStart: request.startSeconds,
                clipDuration: clipDuration,
                width: width,
                height: height,
                fileSizeBytes: fileSizeBytes,
                codec: selectedCodec
            )
            succeeded = true
            log.write("completed", [
                "frames": frames,
                "processingSeconds": result.processingSeconds,
                "meanInferenceMS": result.meanInferenceMS,
                "reusedStaticFrames": reusedOrSkippedFrames,
                "fileSizeBytes": fileSizeBytes,
                "output": outputURL.lastPathComponent
            ])
            return result
        } catch {
            audioTask.cancel()
            audio?.reader.cancelReading()
            _ = try? await audioTask.value
            log.write("failed", ["message": error.localizedDescription, "cancelled": error is CancellationError])
            throw error
        }
    }

    private static func validatedRegions(_ regions: [WatermarkRegion]) throws -> [WatermarkRegion] {
        guard !regions.isEmpty else {
            throw RepairError.message("请先框选至少一处水印区域。")
        }
        var result: [WatermarkRegion] = []
        for var region in regions {
            let r = region.rect
            guard r.minX >= -0.01, r.minY >= -0.01, r.maxX <= 1.01, r.maxY <= 1.01 else {
                throw RepairError.message("水印范围超出画面边界，请重新框选。")
            }
            region.rect = FrameGeometry.clampNormalized(r, minSize: 0)
            if region.isValid {
                result.append(region)
            }
        }
        guard !result.isEmpty else {
            throw RepairError.message("水印选区过小，请放大框选范围。")
        }
        return result
    }

    private static func videoWriterSettings(width: Int, height: Int, options: RepairOptions,
                                            writer: AVAssetWriter) -> (ExportCodec, [String: Any]) {
        func build(codec: ExportCodec) -> [String: Any] {
            let baseBitrate = Double(min(40_000_000, max(2_000_000, width * height * 6)))
            let codecFactor = codec == .hevc ? 0.72 : 1.0
            let bitrate = Int(baseBitrate * codecFactor * options.quality.bitrateMultiplier)
            return [
                AVVideoCodecKey: codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
                AVVideoWidthKey: width,
                AVVideoHeightKey: height,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: bitrate],
                AVVideoColorPropertiesKey: [
                    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
                ]
            ]
        }
        let primary = build(codec: options.codec)
        if options.codec == .hevc && !writer.canApply(outputSettings: primary, forMediaType: .video) {
            return (.h264, build(codec: .h264))
        }
        return (options.codec, primary)
    }

    private struct AudioPipeline {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
    }

    private func prepareAudio(asset: AVAsset, writer: AVAssetWriter, range: CMTimeRange,
                              log: Diagnostics) async throws -> AudioPipeline? {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let formats = try await track.load(.formatDescriptions)
        guard let format = formats.first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format) else {
            throw RepairError.message("无法识别原视频的音频格式。")
        }
        let sourceChannels = Int(asbd.pointee.mChannelsPerFrame)
        guard sourceChannels >= 1 else {
            throw RepairError.message("原视频音频声道信息无效。")
        }
        let targetChannels = sourceChannels > 2 ? 2 : sourceChannels
        let sampleRate = asbd.pointee.mSampleRate
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range

        var readerOutputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ]
        if sourceChannels > 2 {
            var layout = AudioChannelLayout()
            layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
            readerOutputSettings[AVNumberOfChannelsKey] = 2
            readerOutputSettings[AVChannelLayoutKey] = withUnsafeBytes(of: layout) { Data($0) }
            log.write("audio_downmix", ["sourceChannels": sourceChannels, "targetChannels": 2])
        }

        let output = AVAssetReaderTrackOutput(track: track, outputSettings: readerOutputSettings)
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw RepairError.message("无法解码原视频的音轨。") }
        reader.add(output)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: targetChannels,
            AVEncoderBitRateKey: targetChannels == 1 ? 96000 : 192000
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .audio) else {
            throw RepairError.message("无法编码原视频的音频格式。")
        }
        let input = AVAssetWriterInput(mediaType: .audio, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        guard writer.canAdd(input) else { throw RepairError.message("无法创建音频编码器。") }
        writer.add(input)
        return AudioPipeline(reader: reader, output: output, input: input)
    }

    private static func pumpAudio(_ audio: AudioPipeline?, writer: AVAssetWriter, end: CMTime) async throws {
        guard let audio else { return }
        while true {
            try Task.checkCancellation()
            try await waitUntilReady(audio.input, writer: writer)
            let appended: Bool = try autoreleasepool {
                guard let sample = audio.output.copyNextSampleBuffer() else { return false }
                if CMTimeCompare(CMSampleBufferGetPresentationTimeStamp(sample), end) >= 0 { return false }
                guard audio.input.append(sample) else {
                    throw writer.error ?? RepairError.message("音频写入失败。")
                }
                return true
            }
            if !appended { break }
        }
        guard audio.reader.status != .failed else { throw audio.reader.error ?? RepairError.message("音频解码失败。") }
        audio.input.markAsFinished()
    }

    private static func waitUntilReady(_ input: AVAssetWriterInput, writer: AVAssetWriter) async throws {
        let started = Date()
        while !input.isReadyForMoreMediaData {
            try Task.checkCancellation()
            guard writer.status == .writing else { throw writer.error ?? RepairError.message("编码器已停止。") }
            guard Date().timeIntervalSince(started) < 60 else {
                throw RepairError.message("编码器超过 60 秒未响应，请保留诊断日志并尝试较短的视频。")
            }
            try await Task.sleep(nanoseconds: 2_000_000)
        }
        try Task.checkCancellation()
        guard writer.status == .writing else { throw writer.error ?? RepairError.message("编码器已停止。") }
    }
}
