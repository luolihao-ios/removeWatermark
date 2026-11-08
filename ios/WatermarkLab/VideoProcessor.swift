import AVFoundation
import CoreImage
import AudioToolbox

struct VideoRequest: Sendable {
    let source: URL
    let selection: CGRect
    var startSeconds: Double = 0
    var durationLimit: Double? = nil
}

struct ProcessingProgress: Sendable {
    let fraction: Double
    let frames: Int
    let elapsed: Double
    let meanInferenceMS: Double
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
        guard request.startSeconds.isFinite, request.startSeconds >= 0,
              request.selection.width > 0, request.selection.height > 0,
              CGRect(x: 0, y: 0, width: 1, height: 1).contains(request.selection) else {
            throw RepairError.message("水印范围或起始时间无效，请重新框选。")
        }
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
        let transform = FrameGeometry.uprightTransform(naturalSize: natural, preferred: preferred)
        let display = CGRect(origin: .zero, size: natural).applying(transform).size
        // H.264 要求偶数尺寸，罕见的奇数尺寸补足到最近偶数像素。
        let width = Int(ceil(abs(display.width) / 2)) * 2
        let height = Int(ceil(abs(display.height) / 2)) * 2
        guard width > 0, height > 0, width <= 4096, height <= 4096 else {
            throw RepairError.message("验证版支持宽高不超过 4096 像素的视频，请先降低分辨率。")
        }
        let size = CGSize(width: width, height: height)
        let context = CIContext(options: [.cacheIntermediates: false])
        log.write("model_loading")
        let inpainter = try factory(context)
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
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: min(40_000_000, max(2_000_000, width * height * 6))],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw RepairError.message("设备不支持此视频尺寸的 H.264 编码。")
        }
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        videoInput.expectsMediaDataInRealTime = false
        guard writer.canAdd(videoInput) else { throw RepairError.message("无法创建视频编码器。") }
        writer.add(videoInput)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: videoInput,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:]])

        let audio = try await prepareAudio(asset: asset, writer: writer, range: range)
        defer { audio?.reader.cancelReading() }
        guard writer.startWriting() else { throw writer.error ?? RepairError.message("视频写入启动失败。") }
        writer.startSession(atSourceTime: range.start)
        guard reader.startReading() else { throw reader.error ?? RepairError.message("视频读取启动失败。") }
        if let audio, !audio.reader.startReading() {
            throw audio.reader.error ?? RepairError.message("音频读取启动失败。")
        }
        log.write("processing", ["width": width, "height": height, "start": request.startSeconds,
            "duration": clipDuration, "audio": audio != nil,
            "selection": [request.selection.minX, request.selection.minY, request.selection.width, request.selection.height],
            "mode": "LaMa逐帧局部修复；SDR H264"])

        // 音频与视频并行推进，避免写入器因等待另一轨道而阻塞。
        let audioTask = Task {
            do { try await Self.pumpAudio(audio, writer: writer, end: range.end) }
            catch {
                // 立即唤醒可能在等待写入器的另一轨道。
                writer.cancelWriting()
                throw error
            }
        }
        defer { audioTask.cancel() }
        var frames = 0
        var inferenceSeconds = 0.0
        var lastPTS: CMTime?
        do {
            while true {
                try Task.checkCancellation()
                try await Self.waitUntilReady(videoInput, writer: writer)
                let frame: (CVPixelBuffer, CMTime, Double)? = try autoreleasepool {
                    guard let sample = videoOutput.copyNextSampleBuffer() else { return nil }
                    let pts = CMSampleBufferGetPresentationTimeStamp(sample)
                    guard let inputBuffer = CMSampleBufferGetImageBuffer(sample) else {
                        throw RepairError.message("无法解码视频帧。")
                    }
                    if let lastPTS, CMTimeCompare(pts, lastPTS) <= 0 {
                        throw RepairError.message("视频时间戳不递增，无法安全导出。")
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
                    let repaired = try inpainter.repair(frame, selection: request.selection, size: size)
                    context.render(repaired, to: buffer, bounds: CGRect(origin: .zero, size: size),
                                   colorSpace: CGColorSpace(name: CGColorSpace.itur_709))
                    return (buffer, pts, Date().timeIntervalSince(inferenceStart))
                }
                guard let (buffer, pts, seconds) = frame else { break }
                if frames == 0 {
                    log.write("first_decoded_video_sample", ["pts": pts.seconds,
                        "sessionStart": range.start.seconds, "sessionEnd": range.end.seconds])
                }
                try Task.checkCancellation()
                if CMTimeCompare(pts, range.end) >= 0 { break }
                if CMTimeCompare(pts, range.start) < 0 { continue }
                guard adaptor.append(buffer, withPresentationTime: pts) else {
                    throw writer.error ?? RepairError.message("视频帧写入失败。")
                }
                frames += 1
                lastPTS = pts
                inferenceSeconds += seconds
                let elapsed = Date().timeIntervalSince(started)
                if frames == 1 || frames % 5 == 0 {
                    let fraction = max(0, min(0.99, (pts.seconds - request.startSeconds) / clipDuration))
                    await progress(ProcessingProgress(fraction: fraction, frames: frames, elapsed: elapsed,
                                                      meanInferenceMS: inferenceSeconds * 1000 / Double(frames)))
                }
                if frames == 1 || frames % 30 == 0 {
                    log.write("frames", ["count": frames, "sourcePTS": pts.seconds, "elapsedSeconds": elapsed,
                        "meanInferenceMS": inferenceSeconds * 1000 / Double(frames),
                        "thermalState": ProcessInfo.processInfo.thermalState.rawValue])
                }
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
            let result = VideoResult(url: outputURL, frames: frames,
                processingSeconds: Date().timeIntervalSince(started),
                meanInferenceMS: inferenceSeconds * 1000 / Double(frames), clipStart: request.startSeconds,
                clipDuration: clipDuration, width: width, height: height)
            succeeded = true
            log.write("completed", ["frames": frames, "processingSeconds": result.processingSeconds,
                "meanInferenceMS": result.meanInferenceMS, "output": outputURL.lastPathComponent])
            return result
        } catch {
            audioTask.cancel()
            audio?.reader.cancelReading()
            _ = try? await audioTask.value
            log.write("failed", ["message": error.localizedDescription, "cancelled": error is CancellationError])
            throw error
        }
    }

    private struct AudioPipeline {
        let reader: AVAssetReader
        let output: AVAssetReaderTrackOutput
        let input: AVAssetWriterInput
    }

    private func prepareAudio(asset: AVAsset, writer: AVAssetWriter, range: CMTimeRange) async throws -> AudioPipeline? {
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else { return nil }
        let formats = try await track.load(.formatDescriptions)
        guard let format = formats.first,
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(format) else {
            throw RepairError.message("无法识别原视频的音频格式。")
        }
        let channels = Int(asbd.pointee.mChannelsPerFrame)
        guard channels == 1 || channels == 2 else {
            throw RepairError.message("验证版暂支持单声道和立体声音轨，请先转换多声道视频。")
        }
        let sampleRate = asbd.pointee.mSampleRate
        let reader = try AVAssetReader(asset: asset)
        reader.timeRange = range
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false, AVLinearPCMIsNonInterleaved: false,
            AVLinearPCMIsBigEndianKey: false
        ])
        output.alwaysCopiesSampleData = false
        guard reader.canAdd(output) else { throw RepairError.message("无法解码原视频的音轨。") }
        reader.add(output)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: sampleRate,
                                     AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: channels == 1 ? 96000 : 192000]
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
