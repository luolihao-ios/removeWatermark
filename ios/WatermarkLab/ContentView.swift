import SwiftUI
import PhotosUI
import AVKit
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model = VideoEditorModel()
    @State private var photoItem: PhotosPickerItem?
    @State private var importing = false
    @State private var comparing = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    intro
                    importControls
                    if let thumbnail = model.thumbnail {
                        SelectionCanvas(image: thumbnail, selection: $model.selection)
                            .frame(height: 340)
                            .allowsHitTesting(!model.isProcessing)
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text("预览位置")
                                Spacer()
                                Text("\(model.position, specifier: "%.1f") / \(model.duration, specifier: "%.1f") 秒")
                                    .monospacedDigit().foregroundStyle(.secondary)
                            }
                            Slider(value: $model.position, in: 0...max(0.01, model.duration - 0.1)) { editing in
                                if !editing { model.refreshThumbnail() }
                            }.disabled(model.isProcessing)
                            Text("样片从此位置处理最多 3 秒；完整导出处理整段。框选区域在所有帧中保持固定。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        processControls
                    }
                    if model.isProcessing { processingCard }
                    if let result = model.result { resultCard(result) }
                    Label(model.status, systemImage: model.isProcessing ? "cpu" : "lock.shield")
                        .font(.footnote).foregroundStyle(.secondary)
                    if let url = model.logURL {
                        ShareLink(item: url) { Label("分享本次诊断日志", systemImage: "doc.text") }
                            .font(.footnote)
                    }
                    Text("效果验证版 · LaMa 逐帧 AI 修复\n复杂运动背景可能失真或闪烁。输出为 SDR H.264，保留原画面尺寸与声音，音频转为 AAC。请优先用短视频试效果。")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding(20)
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle("净帧 · 视频修复")
            .navigationBarTitleDisplayMode(.inline)
        }
        .tint(.teal)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls): if let url = urls.first { Task { await model.importVideo(url) } }
            case .failure(let error): model.errorMessage = error.localizedDescription
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                do {
                    guard let movie = try await item.loadTransferable(type: ImportedMovie.self) else {
                        throw RepairError.message("无法从相册读取该视频。")
                    }
                    defer { try? FileManager.default.removeItem(at: movie.url) }
                    await model.importVideo(movie.url)
                } catch { model.errorMessage = error.localizedDescription }
                photoItem = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.cancel() }
        }
        .alert("提示", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("知道了") { model.errorMessage = nil }
        } message: { Text(model.errorMessage ?? "") }
        .sheet(isPresented: $comparing) {
            if let source = model.source, let result = model.result {
                ComparisonView(source: source, result: result)
            }
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("先看 3 秒，修得怎么样").font(.title2.bold())
            Text("导入视频 → 框住水印 → 生成 AI 样片")
                .font(.subheadline).foregroundStyle(.secondary)
            Label("模型内置 · 离线处理 · 无调用费用", systemImage: "iphone.gen3.radiowaves.left.and.right.slash")
                .font(.caption).foregroundStyle(.teal)
        }
    }

    private var importControls: some View {
        HStack {
            PhotosPicker(selection: $photoItem, matching: .videos, photoLibrary: .shared()) {
                Label("相册视频", systemImage: "photo.on.rectangle")
            }.buttonStyle(.borderedProminent)
            Button { importing = true } label: { Label("从文件导入", systemImage: "folder") }
                .buttonStyle(.bordered)
            if model.isImporting { ProgressView() }
        }.disabled(model.isProcessing || model.isImporting || photoItem != nil)
    }

    private var processControls: some View {
        HStack(spacing: 12) {
            Button { model.process(preview: true) } label: {
                Label("先修复 3 秒", systemImage: "sparkles").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent)
            Button("修复整段") { model.process(preview: false) }.buttonStyle(.bordered)
        }.disabled(!model.canProcess)
    }

    private var processingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            ProgressView(value: model.progress?.fraction ?? 0)
            if let progress = model.progress {
                Text("已处理 \(progress.frames) 帧 · 已用 \(progress.elapsed, specifier: "%.1f") 秒")
                Text("平均每帧 \(progress.meanInferenceMS, specifier: "%.0f") 毫秒（含渲染）")
                    .font(.caption).foregroundStyle(.secondary)
            } else { Text("首次加载模型可能需要一些时间…").font(.footnote) }
            Button("取消处理", role: .destructive) { model.cancel() }
        }.padding().background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private func resultCard(_ result: VideoResult) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("修复结果", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.teal)
            Text("\(result.width) × \(result.height) · \(result.frames) 帧\n\(result.clipDuration, specifier: "%.1f") 秒视频，用时 \(result.processingSeconds, specifier: "%.1f") 秒")
                .font(.subheadline).monospacedDigit()
            Text("平均每帧 \(result.meanInferenceMS, specifier: "%.0f") 毫秒（含渲染）")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button { comparing = true } label: { Label("播放前后对比", systemImage: "play.rectangle") }
                    .buttonStyle(.borderedProminent)
                ShareLink(item: result.url) { Label("导出", systemImage: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
            }
        }.padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct SelectionCanvas: View {
    let image: UIImage
    @Binding var selection: CGRect

    var body: some View {
        GeometryReader { proxy in
            let rect = FrameGeometry.aspectFit(content: image.size, in: proxy.size)
            ZStack(alignment: .topLeading) {
                Color.black
                Image(uiImage: image).resizable().frame(width: rect.width, height: rect.height)
                    .offset(x: rect.minX, y: rect.minY)
                ZStack(alignment: .topLeading) {
                    Color.clear
                    Rectangle().fill(.teal.opacity(0.25)).overlay(Rectangle().stroke(.teal, lineWidth: 2))
                        .frame(width: selection.width * rect.width, height: selection.height * rect.height)
                        .offset(x: selection.minX * rect.width, y: selection.minY * rect.height)
                }
                .frame(width: rect.width, height: rect.height)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                    selection = FrameGeometry.selection(from: value.startLocation, to: value.location, in: rect.size)
                })
                .offset(x: rect.minX, y: rect.minY)
            }.clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .accessibilityLabel("视频预览，在画面上拖动框选水印区域")
    }
}

private struct ComparisonView: View {
    let source: URL
    let result: VideoResult
    @State private var original = false
    @State private var player = AVPlayer()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Picker("对比", selection: $original) {
                    Text("修复后").tag(false)
                    Text("原视频").tag(true)
                }.pickerStyle(.segmented).padding(.horizontal)
                VideoPlayer(player: player).frame(maxHeight: .infinity)
                Text("切换时保留片段内的播放位置，观察水印附近是否闪烁或变形。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal)
                Button("从头播放") { switchSource(elapsed: 0, play: true) }.padding(.bottom)
            }
            .navigationTitle("处理前后对比")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .onAppear { switchSource(elapsed: 0, play: false) }
            .onDisappear { player.pause(); player.replaceCurrentItem(with: nil) }
            .onChange(of: original) { old, _ in
                let base = old ? result.clipStart : 0
                let elapsed = max(0, player.currentTime().seconds - base)
                switchSource(elapsed: elapsed.isFinite ? elapsed : 0, play: player.rate != 0)
            }
        }
    }

    private func switchSource(elapsed: Double, play: Bool) {
        player.pause()
        let base = original ? result.clipStart : 0
        let item = AVPlayerItem(url: original ? source : result.url)
        item.forwardPlaybackEndTime = CMTime(seconds: base + result.clipDuration, preferredTimescale: 60000)
        item.reversePlaybackEndTime = CMTime(seconds: base, preferredTimescale: 60000)
        player.replaceCurrentItem(with: item)
        player.seek(to: CMTime(seconds: base + min(elapsed, max(0, result.clipDuration - 0.05)), preferredTimescale: 60000),
                    toleranceBefore: .zero, toleranceAfter: .zero) { finished in
            if finished && play { player.play() }
        }
    }
}
