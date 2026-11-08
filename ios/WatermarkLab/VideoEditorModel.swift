import SwiftUI
import AVFoundation
import PhotosUI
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
    @Published var thumbnail: UIImage?
    @Published var duration: Double = 0
    @Published var position: Double = 0
    @Published var selection = CGRect(x: 0.68, y: 0.06, width: 0.25, height: 0.12)
    @Published var isImporting = false
    @Published var isProcessing = false
    @Published var progress: ProcessingProgress?
    @Published var result: VideoResult?
    @Published var logURL: URL?
    @Published var errorMessage: String?
    @Published var status = "视频留在手机里处理"
    private var worker: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?

    var canProcess: Bool { source != nil && !isImporting && !isProcessing && selection.width > 0.005 && selection.height > 0.005 }

    func importVideo(_ url: URL) async {
        guard !isProcessing, !isImporting else { return }
        isImporting = true
        defer { isImporting = false }
        do {
            let copied = try await Task.detached(priority: .userInitiated) {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let destination = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                    .appendingPathExtension(url.pathExtension.isEmpty ? "mov" : url.pathExtension)
                try FileManager.default.copyItem(at: url, to: destination)
                return destination
            }.value
            do {
                let asset = AVURLAsset(url: copied)
                let seconds = try await asset.load(.duration).seconds
                guard seconds.isFinite, seconds > 0,
                      !(try await asset.loadTracks(withMediaType: .video)).isEmpty else {
                    throw RepairError.message("所选文件没有可播放的视频。")
                }
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 1200, height: 1200)
                let frame = try await generator.image(at: .zero).image
                thumbnailTask?.cancel()
                if let previous = source { try? FileManager.default.removeItem(at: previous) }
                source = copied
                duration = seconds
                position = 0
                thumbnail = UIImage(cgImage: frame)
                result = nil
                progress = nil
                status = "在画面上拖动，框住固定位置的水印"
            } catch {
                try? FileManager.default.removeItem(at: copied)
                throw error
            }
        } catch { errorMessage = "导入失败：\(error.localizedDescription)" }
    }

    func refreshThumbnail() {
        thumbnailTask?.cancel()
        guard let source else { return }
        let seconds = position
        thumbnailTask = Task {
            do {
                let generator = AVAssetImageGenerator(asset: AVURLAsset(url: source))
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 1200, height: 1200)
                let frame = try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
                try Task.checkCancellation()
                thumbnail = UIImage(cgImage: frame)
            } catch {
                if !Task.isCancelled { errorMessage = "预览帧读取失败：\(error.localizedDescription)" }
            }
        }
    }

    func process(preview: Bool) {
        guard canProcess, let source else { return }
        do {
            let log = try Diagnostics()
            logURL = log.url
            result = nil
            progress = nil
            isProcessing = true
            status = "正在加载本地 AI 模型…"
            let request = VideoRequest(source: source, selection: selection,
                                       startSeconds: preview ? position : 0, durationLimit: preview ? 3 : nil)
            UIApplication.shared.isIdleTimerDisabled = true
            worker = Task.detached(priority: .userInitiated) { [weak self] in
                do {
                    let result = try await VideoProcessor().process(request: request, log: log) { progress in
                        await MainActor.run { [weak self] in
                            self?.progress = progress
                            self?.status = "正在逐帧修复，请保持 App 在前台"
                        }
                    }
                    await MainActor.run { [weak self] in
                        self?.result = result
                        self?.status = "已保存，可播放对比并分享视频"
                    }
                } catch {
                    log.write("task_ended", ["message": error.localizedDescription, "cancelled": error is CancellationError])
                    await MainActor.run { [weak self] in
                        if error is CancellationError { self?.status = "已取消，未完成视频已清理" }
                        else {
                            self?.errorMessage = error.localizedDescription
                            self?.status = "处理失败，可分享诊断日志"
                        }
                    }
                }
                await MainActor.run { [weak self] in
                    self?.isProcessing = false
                    self?.worker = nil
                    UIApplication.shared.isIdleTimerDisabled = false
                }
            }
        } catch { errorMessage = "无法创建诊断日志：\(error.localizedDescription)" }
    }

    func cancel() {
        worker?.cancel()
        if isProcessing { status = "正在取消，等待当前帧结束…" }
    }
}
