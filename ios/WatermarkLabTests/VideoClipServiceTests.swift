import XCTest
import AVFoundation
import CoreImage
@testable import WatermarkLab

final class VideoClipServiceTests: XCTestCase {
    private var temporary: [URL] = []

    override func tearDown() {
        for url in temporary { try? FileManager.default.removeItem(at: url) }
        super.tearDown()
    }

    private func file(_ ext: String = "mp4") -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(ext)
        temporary.append(url)
        return url
    }

    private func createFixture(durationSeconds: Double = 2.0, rotated: Bool = false, withAudio: Bool = true) async throws -> URL {
        let videoURL = file()
        let writer = try AVAssetWriter(outputURL: videoURL, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: 160,
            AVVideoHeightKey: 96,
        ])
        if rotated {
            input.transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 96, ty: 0)
        }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: 160,
                kCVPixelBufferHeightKey as String: 96,
            ]
        )
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let ciContext = CIContext()
        let frameCount = Int(durationSeconds * 30)
        for i in 0..<frameCount {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(
                kCFAllocatorDefault, 160, 96, kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &pb
            )
            let buffer = try XCTUnwrap(pb)
            let img = CIImage(color: CIColor(red: 0.2, green: 0.5, blue: 0.8))
                .cropped(to: CGRect(x: 0, y: 0, width: 160, height: 96))
            ciContext.render(img, to: buffer)
            XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(i), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)

        guard withAudio else { return videoURL }

        let audioURL = file("caf")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1))
        let totalSamples = Int(durationSeconds * 44100)
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalSamples)))
        pcm.frameLength = AVAudioFrameCount(totalSamples)
        let ch = try XCTUnwrap(pcm.floatChannelData?[0])
        for s in 0..<totalSamples {
            ch[s] = Float(sin(Double(s) * 2 * .pi * 440 / 44100) * 0.2)
        }
        do {
            let f = try AVAudioFile(forWriting: audioURL, settings: format.settings)
            try f.write(from: pcm)
        }

        let videoAsset = AVURLAsset(url: videoURL)
        let audioAsset = AVURLAsset(url: audioURL)
        let dur = try await videoAsset.load(.duration)
        let comp = AVMutableComposition()
        let vTrack = try XCTUnwrap(comp.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid))
        let aTrack = try XCTUnwrap(comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid))
        let vTracks = try await videoAsset.loadTracks(withMediaType: .video)
        let aTracks = try await audioAsset.loadTracks(withMediaType: .audio)
        let srcVTrack = try XCTUnwrap(vTracks.first)
        vTrack.preferredTransform = try await srcVTrack.load(.preferredTransform)
        try vTrack.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: srcVTrack, at: .zero)
        try aTrack.insertTimeRange(CMTimeRange(start: .zero, duration: dur), of: XCTUnwrap(aTracks.first), at: .zero)

        let muxedURL = file()
        let exp = try XCTUnwrap(AVAssetExportSession(asset: comp, presetName: AVAssetExportPresetHighestQuality))
        exp.outputURL = muxedURL
        exp.outputFileType = .mp4
        await exp.export()
        XCTAssertEqual(exp.status, .completed, exp.error?.localizedDescription ?? "")
        return muxedURL
    }

    func testSliceClipStripsAudioPreservesRotationAndDuration() async throws {
        let source = try await createFixture(durationSeconds: 2.0, rotated: true, withAudio: true)
        let sliced = try await VideoClipService.sliceClip(source: source, start: 0.4, end: 1.4)
        temporary.append(sliced)

        let asset = AVURLAsset(url: sliced)
        let dur = try await asset.load(.duration).seconds
        XCTAssertEqual(dur, 1.0, accuracy: 0.15)
        let audioTracks = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 0, "上传切片必须剥离音轨以节省流量")
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let vTrack = try XCTUnwrap(videoTracks.first)
        let size = try await vTrack.load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 96, height: 160))
    }

    func testStitchClipPreservesFullDurationAndAudibleAudio() async throws {
        let source = try await createFixture(durationSeconds: 2.0, rotated: false, withAudio: true)
        let sliced = try await VideoClipService.sliceClip(source: source, start: 0.5, end: 1.5)
        temporary.append(sliced)

        let result = try await VideoClipService.stitchClip(
            original: source,
            repairedClip: sliced,
            start: 0.5,
            end: 1.5,
            addTrialWatermark: true,
            resolutionLabel: "1080p",
            isDemoOutput: false
        )
        temporary.append(result.url)

        XCTAssertEqual(result.width, 160)
        XCTAssertEqual(result.height, 96)
        XCTAssertEqual(result.totalDuration, 2.0, accuracy: 0.2)

        let outAsset = AVURLAsset(url: result.url)
        let audioTracks = try await outAsset.loadTracks(withMediaType: .audio)
        let aTrack = try XCTUnwrap(audioTracks.first)
        let aDur = try await aTrack.load(.timeRange).duration.seconds
        XCTAssertEqual(aDur, 2.0, accuracy: 0.2)
    }

    func testFullVideoFastPassthroughStitchPreservesAudio() async throws {
        let source = try await createFixture(durationSeconds: 2.0, rotated: false, withAudio: true)
        let sliced = try await VideoClipService.sliceClip(source: source, start: 0.0, end: 2.0)
        temporary.append(sliced)

        let result = try await VideoClipService.stitchClip(
            original: source,
            repairedClip: sliced,
            start: 0.0,
            end: 2.0,
            addTrialWatermark: false,
            resolutionLabel: "1080p",
            isDemoOutput: false
        )
        temporary.append(result.url)

        XCTAssertEqual(result.totalDuration, 2.0, accuracy: 0.2)
        let outAsset = AVURLAsset(url: result.url)
        let audioTracks = try await outAsset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audioTracks.count, 1, "极速直通封装必须保留原视频完整音轨")
    }

    func testTrimOutputToClipProducesTrimmedDurationWithAudio() async throws {
        let source = try await createFixture(durationSeconds: 2.0, rotated: false, withAudio: true)
        let sliced = try await VideoClipService.sliceClip(source: source, start: 0.0, end: 1.0)
        temporary.append(sliced)

        let result = try await VideoClipService.stitchClip(
            original: source,
            repairedClip: sliced,
            start: 0.0,
            end: 1.0,
            addTrialWatermark: false,
            trimOutputToClip: true,
            resolutionLabel: "1080p",
            isDemoOutput: false
        )
        temporary.append(result.url)

        XCTAssertEqual(result.totalDuration, 1.0, accuracy: 0.2, "超过时长上限时，输出成片必须剪断为目标裁剪时长")
        let outAsset = AVURLAsset(url: result.url)
        let audioTracks = try await outAsset.loadTracks(withMediaType: .audio)
        let aTrack = try XCTUnwrap(audioTracks.first)
        let aDur = try await aTrack.load(.timeRange).duration.seconds
        XCTAssertEqual(aDur, 1.0, accuracy: 0.2)
    }
}
