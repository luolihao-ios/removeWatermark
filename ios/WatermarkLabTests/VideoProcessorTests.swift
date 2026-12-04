import XCTest
import AVFoundation
import CoreImage
@testable import WatermarkLab

final class VideoProcessorTests: XCTestCase {
    private var temporary: [URL] = []

    override func tearDown() {
        for url in temporary { try? FileManager.default.removeItem(at: url) }
        super.tearDown()
    }

    private func file(_ ext: String = "mp4") -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension(ext)
        temporary.append(url)
        return url
    }

    /// 包含变帧间隔和旋转，避免只验证理想的恒帧率横屏素材。
    private func fixture(rotated: Bool = false, firstTick: Int = 0) async throws -> URL {
        let url = file()
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 160, AVVideoHeightKey: 96
        ])
        if rotated { input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 96, ty: 0) }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input,
            sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                         kCVPixelBufferWidthKey as String: 160,
                                         kCVPixelBufferHeightKey as String: 96])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let context = CIContext()
        for tick in [0, 3, 7, 10, 14, 17, 21, 24, 28, 31] {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            let buffer = try LaMaInpainter.buffer(width: 160, height: 96, format: kCVPixelFormatType_32BGRA)
            let bounds = CGRect(x: 0, y: 0, width: 160, height: 96)
            var image = CIImage(color: CIColor(red: 0.8, green: 0.1, blue: 0.1)).cropped(to: bounds)
            for (rect, color) in [
                (CGRect(x: 80, y: 0, width: 80, height: 48), CIColor.green),
                (CGRect(x: 0, y: 48, width: 80, height: 48), CIColor.blue),
                (CGRect(x: 80, y: 48, width: 80, height: 48), CIColor(red: 1, green: 1, blue: 0))
            ] {
                image = CIImage(color: color).cropped(to: rect).composited(over: image)
            }
            context.render(image, to: buffer)
            XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(tick + firstTick), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    func testExportPreservesRotatedDisplayDimensionsAndProducesFrames() async throws {
        let source = try await fixture(rotated: true)
        let result = try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
            request: VideoRequest(source: source, selection: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)),
            log: Diagnostics(), progress: { _ in })
        temporary.append(result.url)
        let asset = AVURLAsset(url: result.url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 96, height: 160))
        XCTAssertEqual(result.frames, 10)
        XCTAssertGreaterThan(result.processingSeconds, 0)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 0)
        let sourceGenerator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
        sourceGenerator.appliesPreferredTrackTransform = true
        let resultGenerator = AVAssetImageGenerator(asset: asset)
        let sourceImage = try await sourceGenerator.image(at: .zero).image
        let resultImage = try await resultGenerator.image(at: .zero).image
        let context = CIContext()
        for point in [CGPoint(x: 20, y: 20), CGPoint(x: 70, y: 20),
                      CGPoint(x: 20, y: 130), CGPoint(x: 70, y: 130)] {
            var before = [UInt8](repeating: 0, count: 4)
            var after = before
            let bounds = CGRect(origin: point, size: CGSize(width: 1, height: 1))
            context.render(CIImage(cgImage: sourceImage), toBitmap: &before, rowBytes: 4,
                           bounds: bounds, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            context.render(CIImage(cgImage: resultImage), toBitmap: &after, rowBytes: 4,
                           bounds: bounds, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            for channel in 0..<3 {
                XCTAssertLessThan(abs(Int(before[channel]) - Int(after[channel])), 40,
                                  "输出四角颜色必须与系统预览方向一致")
            }
        }
    }

    func testPreviewStartsAtRequestedTimeAndIsLimited() async throws {
        let source = try await fixture()
        let result = try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
            request: VideoRequest(source: source, selection: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
                                  startSeconds: 0.2, durationLimit: 0.4), log: Diagnostics(), progress: { _ in })
        temporary.append(result.url)
        let duration = try await AVURLAsset(url: result.url).load(.duration).seconds
        XCTAssertLessThanOrEqual(duration, 0.5)
        XCTAssertGreaterThan(duration, 0.2)
        XCTAssertGreaterThan(result.frames, 0)
        XCTAssertLessThan(result.frames, 10)
    }

    func testVariableFrameIntervalsArePreserved() async throws {
        let source = try await fixture()
        let result = try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
            request: VideoRequest(source: source, selection: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)),
            log: Diagnostics(), progress: { _ in })
        temporary.append(result.url)
        let asset = AVURLAsset(url: result.url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var pts: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            pts.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        XCTAssertEqual(pts.count, 10)
        for (actual, tick) in zip(pts, [0, 3, 7, 10, 14, 17, 21, 24, 28, 31]) {
            XCTAssertEqual(actual, Double(tick) / 30, accuracy: 0.002)
        }
    }

    private func fixtureWithAudio() async throws -> URL {
        let videoURL = try await fixture()
        let audioURL = file("caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 88200))
        buffer.frameLength = 88200
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        for index in 0..<88200 { channel[index] = Float(sin(Double(index) * 2 * .pi * 440 / 44100) * 0.2) }
        do {
            let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
            try file.write(from: buffer)
        }

        let video = AVURLAsset(url: videoURL)
        let audio = AVURLAsset(url: audioURL)
        let videoTracks = try await video.loadTracks(withMediaType: .video)
        let audioTracks = try await audio.loadTracks(withMediaType: .audio)
        let duration = try await video.load(.duration)
        let composition = AVMutableComposition()
        let videoTrack = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video,
                                                                 preferredTrackID: kCMPersistentTrackID_Invalid))
        let audioTrack = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio,
                                                                 preferredTrackID: kCMPersistentTrackID_Invalid))
        try videoTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                       of: XCTUnwrap(videoTracks.first), at: .zero)
        try audioTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                       of: XCTUnwrap(audioTracks.first), at: .zero)
        let url = self.file()
        let export = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality))
        export.outputURL = url
        export.outputFileType = .mp4
        await export.export()
        XCTAssertEqual(export.status, .completed, export.error?.localizedDescription ?? "")
        return url
    }

    func testPreviewRetainsAudibleAudioAndAlignedTimestamps() async throws {
        let source = try await fixtureWithAudio()
        let result = try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
            request: VideoRequest(source: source, selection: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
                                  startSeconds: 0.2, durationLimit: 0.5),
            log: Diagnostics(), progress: { _ in })
        temporary.append(result.url)
        let asset = AVURLAsset(url: result.url)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        let track = try XCTUnwrap(audioTracks.first)
        let range = try await track.load(.timeRange)
        XCTAssertLessThan(abs(range.start.seconds), 0.1)
        XCTAssertEqual(range.duration.seconds, 0.5, accuracy: 0.1)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMIsFloatKey: true,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsNonInterleaved: false])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        let sample = try XCTUnwrap(output.copyNextSampleBuffer())
        let block = try XCTUnwrap(CMSampleBufferGetDataBuffer(sample))
        var data = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
        let byteCount = data.count * 4
        let status = data.withUnsafeMutableBytes { bytes in
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: byteCount, destination: bytes.baseAddress!)
        }
        XCTAssertEqual(status, kCMBlockBufferNoErr)
        XCTAssertGreaterThan(data.map { abs($0) }.max() ?? 0, 0.01, "输出不能只有静音音轨")
    }

    func testCancelledTaskCannotReturnSuccessfulOutput() async throws {
        let source = try await fixture()
        let task = Task {
            try Task.checkCancellation()
            return try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
                request: VideoRequest(source: source, selection: CGRect(x: 0, y: 0, width: 0.2, height: 0.2)),
                log: Diagnostics(), progress: { _ in })
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("取消后不得返回成功视频")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testCancelAfterFirstFrameRemovesIncompleteOutput() async throws {
        let source = try await fixtureWithAudio()
        let outputFolder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("处理结果")
        let before = Set((try? FileManager.default.contentsOfDirectory(atPath: outputFolder.path)) ?? [])
        let firstFrame = expectation(description: "已处理首帧")
        let log = try Diagnostics()
        let task = Task {
            try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
                request: VideoRequest(source: source, selection: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)),
                log: log, progress: { progress in
                    if progress.frames == 1 {
                        firstFrame.fulfill()
                        try? await Task.sleep(nanoseconds: 10_000_000_000)
                    }
                })
        }
        await fulfillment(of: [firstFrame], timeout: 20)
        task.cancel()
        do { _ = try await task.value; XCTFail("处理中取消不得返回成功视频") }
        catch { XCTAssertTrue(error is CancellationError) }
        let after = Set((try? FileManager.default.contentsOfDirectory(atPath: outputFolder.path)) ?? [])
        XCTAssertEqual(before, after, "取消后必须清理未完成文件")
        let events = try String(contentsOf: log.url, encoding: .utf8)
        XCTAssertTrue(events.contains("incomplete_output_removed"))
    }

    private func decodedVideoTimestamps(_ url: URL) async throws -> [Double] {
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var timestamps: [Double] = []
        while let sample = output.copyNextSampleBuffer() {
            timestamps.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
        }
        XCTAssertEqual(reader.status, .completed, reader.error?.localizedDescription ?? "")
        return timestamps
    }

    func testDelayedContentPreservesAllDecodedTimestamps() async throws {
        let source = try await fixture(firstTick: 6)
        let sourcePTS = try await decodedVideoTimestamps(source)
        // 编码器可在 0 秒补出一帧空画面；输入提交的 0.2 秒不一定是文件解码首帧。
        // 保留源片实际时间轴，而不是错误地要求处理器删除这帧空画面。
        XCTAssertGreaterThanOrEqual(sourcePTS.count, 10)
        for tick in [6, 9, 13, 16, 20, 23, 27, 30, 34, 37] {
            XCTAssertTrue(sourcePTS.contains { abs($0 - Double(tick) / 30) <= 0.002 },
                          "测试源片必须包含实际提交的非零时间戳")
        }
        let result = try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
            request: VideoRequest(source: source, selection: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2)),
            log: Diagnostics(), progress: { _ in })
        temporary.append(result.url)
        let outputPTS = try await decodedVideoTimestamps(result.url)
        print("TIMESTAMP_DIAGNOSTIC sourcePTS=\(sourcePTS) outputPTS=\(outputPTS)")
        XCTAssertEqual(outputPTS.count, sourcePTS.count, "不可丢帧或添加额外帧")
        XCTAssertEqual(result.frames, sourcePTS.count)
        for (actual, expected) in zip(outputPTS, sourcePTS) {
            XCTAssertEqual(actual, expected, accuracy: 0.002, "每帧实际时间戳必须保留")
        }
    }

    func testNonzeroPreviewStartRebasesEveryTimestampBySessionStart() async throws {
        let source = try await fixture(firstTick: 6)
        let sourcePTS = try await decodedVideoTimestamps(source)
        let start = 0.2
        let expectedPTS = sourcePTS.filter { $0 >= start }.map { $0 - start }
        XCTAssertEqual(expectedPTS.count, 10)
        let result = try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
            request: VideoRequest(source: source, selection: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
                                  startSeconds: start), log: Diagnostics(), progress: { _ in })
        temporary.append(result.url)
        let outputPTS = try await decodedVideoTimestamps(result.url)
        XCTAssertEqual(outputPTS.count, expectedPTS.count)
        XCTAssertEqual(result.frames, expectedPTS.count)
        for (actual, expected) in zip(outputPTS, expectedPTS) {
            XCTAssertEqual(actual, expected, accuracy: 0.002,
                          "片段时间轴必须减去请求的起始时间，不能按首帧随意重置")
        }
    }

    func testReaderRequestsSDRConversionBeforeEightBitQuantization() {
        let settings = VideoProcessor.readerSettings
        let color = settings[AVVideoColorPropertiesKey] as? [String: String]
        XCTAssertEqual(color?[AVVideoColorPrimariesKey], AVVideoColorPrimaries_ITU_R_709_2)
        XCTAssertEqual(color?[AVVideoTransferFunctionKey], AVVideoTransferFunction_ITU_R_709_2)
        XCTAssertEqual(color?[AVVideoYCbCrMatrixKey], AVVideoYCbCrMatrix_ITU_R_709_2)
        XCTAssertEqual(settings[kCVPixelBufferPixelFormatTypeKey as String] as? OSType, kCVPixelFormatType_32BGRA)
    }

    func testLaMaRealModelRepairsOneFrame() throws {
        let context = CIContext()
        let inpainter = try LaMaInpainter(context: context)
        let size = CGSize(width: 160, height: 96)
        let background = CIImage(color: CIColor(red: 0.8, green: 0.1, blue: 0.1))
            .cropped(to: CGRect(origin: .zero, size: size))
        let original = CIImage(color: .white).cropped(to: CGRect(x: 112, y: 68, width: 30, height: 16))
            .composited(over: background)
        let output = try inpainter.repair(original, selection: CGRect(x: 0.7, y: 0.1, width: 0.2, height: 0.2), size: size)
        let image = try XCTUnwrap(context.createCGImage(output, from: CGRect(origin: .zero, size: size)))
        XCTAssertEqual(image.width, 160)
        XCTAssertEqual(image.height, 96)
        // 模型不能修改水印框以外的远端区域。
        var rgba = [UInt8](repeating: 0, count: 4)
        context.render(output, toBitmap: &rgba, rowBytes: 4,
                       bounds: CGRect(x: 10, y: 10, width: 1, height: 1), format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertGreaterThan(rgba[0], 180)
        XCTAssertLessThan(rgba[1], 50)
        context.render(output, toBitmap: &rgba, rowBytes: 4,
                       bounds: CGRect(x: 125, y: 75, width: 1, height: 1), format: .RGBA8,
                       colorSpace: CGColorSpaceCreateDeviceRGB())
        XCTAssertLessThan(rgba[1], 200, "白色水印内部必须实际发生 AI 修复，不能原样返回")
    }

    func testRealModelProcessesVideoEndToEnd() async throws {
        let source = try await fixture()
        let result = try await VideoProcessor().process(
            request: VideoRequest(source: source, selection: CGRect(x: 0.7, y: 0.1, width: 0.2, height: 0.2),
                                  durationLimit: 0.25), log: Diagnostics(), progress: { _ in })
        temporary.append(result.url)
        XCTAssertEqual(result.frames, 3)
        XCTAssertGreaterThan(result.meanInferenceMS, 0)
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: result.url))
        let image = try await generator.image(at: .zero).image
        XCTAssertEqual(image.width, 160)
        XCTAssertEqual(image.height, 96)
    }

    func testTimeRangedRegionsSkipInactiveFrames() async throws {
        let source = try await fixture()
        let spy = CountingInpainter()
        let regions = [
            WatermarkRegion(rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), startTime: 0.3, endTime: 0.65)
        ]
        let result = try await VideoProcessor(factory: { _ in spy }).process(
            request: VideoRequest(source: source, regions: regions),
            log: Diagnostics(), progress: { _ in }
        )
        temporary.append(result.url)
        XCTAssertEqual(result.frames, 10)
        XCTAssertGreaterThan(spy.calls, 0)
        XCTAssertLessThan(spy.calls, 10, "不在选区生效时间段内的帧应跳过 AI 推理")
    }

    func testFloatingPointBoundarySelectionIsAccepted() async throws {
        let source = try await fixture()
        let rect = CGRect(x: 0.8, y: 0.8, width: 0.2000000000000001, height: 0.2000000000000001)
        let result = try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
            request: VideoRequest(source: source, selection: rect, durationLimit: 0.25),
            log: Diagnostics(), progress: { _ in }
        )
        temporary.append(result.url)
        XCTAssertGreaterThan(result.frames, 0)
    }

    func testMultichannelAudioIsDownmixedToStereoAAC() async throws {
        let videoURL = try await fixture()
        let audioURL = file("caf")
        let layout = try XCTUnwrap(AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_MPEG_5_1_A))
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channelLayout: layout)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100))
        buffer.frameLength = 44100
        for ch in 0..<6 {
            let data = try XCTUnwrap(buffer.floatChannelData?[ch])
            for i in 0..<44100 { data[i] = Float(sin(Double(i) * 2 * .pi * 440 / 44100) * 0.1) }
        }
        do {
            let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
            try file.write(from: buffer)
        }
        let video = AVURLAsset(url: videoURL)
        let audio = AVURLAsset(url: audioURL)
        let duration = try await video.load(.duration)
        let composition = AVMutableComposition()
        let vTrack = try XCTUnwrap(composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let aTrack = try XCTUnwrap(composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        let srcVideoTracks = try await video.loadTracks(withMediaType: .video)
        let srcAudioTracks = try await audio.loadTracks(withMediaType: .audio)
        try vTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                  of: XCTUnwrap(srcVideoTracks.first), at: .zero)
        try aTrack.insertTimeRange(CMTimeRange(start: .zero, duration: duration),
                                  of: XCTUnwrap(srcAudioTracks.first), at: .zero)
        let source = file()
        let export = try XCTUnwrap(AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality))
        export.outputURL = source
        export.outputFileType = .mp4
        await export.export()
        XCTAssertEqual(export.status, .completed, export.error?.localizedDescription ?? "")

        let result = try await VideoProcessor(factory: { _ in IdentityInpainter() }).process(
            request: VideoRequest(source: source, selection: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2), durationLimit: 0.4),
            log: Diagnostics(), progress: { _ in }
        )
        temporary.append(result.url)
        let outAsset = AVURLAsset(url: result.url)
        let outAudioTracks = try await outAsset.loadTracks(withMediaType: .audio)
        let outAudio = try XCTUnwrap(outAudioTracks.first)
        let outFormats = try await outAudio.load(.formatDescriptions)
        let outFormat = try XCTUnwrap(outFormats.first)
        let asbd = try XCTUnwrap(CMAudioFormatDescriptionGetStreamBasicDescription(outFormat))
        XCTAssertEqual(asbd.pointee.mChannelsPerFrame, 2)
    }
}

private final class IdentityInpainter: FrameInpainter {
    func repair(_ frame: CIImage, selection: CGRect, size: CGSize) throws -> CIImage { frame }
}

private final class CountingInpainter: FrameInpainter {
    var calls = 0
    func repair(_ frame: CIImage, selection: CGRect, size: CGSize) throws -> CIImage {
        calls += 1
        return frame
    }
}
