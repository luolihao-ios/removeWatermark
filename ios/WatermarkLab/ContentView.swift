import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model = VideoEditorModel()
    @State private var photoItem: PhotosPickerItem?
    @State private var importing = false
    @State private var comparing = false
    @State private var showingSettings = false
    @State private var showingHistory = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Group {
                if model.source == nil {
                    welcomeView
                } else {
                    editorView
                }
            }
            .background(Color.platformGroupedBackground)
            .navigationTitle("净帧 · 视频修复")
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformLeading) {
                    Button {
                        showingHistory = true
                    } label: {
                        Image(systemName: "clock.arrow.circlepath")
                    }
                    .accessibilityLabel("历史与存储")
                }

                ToolbarItemGroup(placement: .platformTrailing) {
                    if model.source != nil && !model.isProcessing {
                        Menu {
                            PhotosPicker(selection: $photoItem, matching: .videos, photoLibrary: .shared()) {
                                Label("从相册换视频", systemImage: "photo.on.rectangle")
                            }
                            Button {
                                importing = true
                            } label: {
                                Label("从文件导入", systemImage: "folder")
                            }
                        } label: {
                            Image(systemName: "arrow.triangle.2.circlepath.video")
                        }
                        .accessibilityLabel("更换视频")
                    }

                    Button {
                        showingSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("修复设置")
                }
            }
        }
        .tint(.teal)
        .overlay(alignment: .top) {
            if let toast = model.toastMessage {
                Text(toast)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.82), in: Capsule())
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.toastMessage)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { Task { await model.importVideo(url, moveIfTemporary: false) } }
            case .failure(let error):
                model.errorMessage = error.localizedDescription
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                do {
                    guard let movie = try await item.loadTransferable(type: ImportedMovie.self) else {
                        throw RepairError.message("无法从相册读取该视频。")
                    }
                    await model.importVideo(movie.url, moveIfTemporary: true)
                } catch {
                    model.errorMessage = error.localizedDescription
                }
                photoItem = nil
            }
        }
        .onChange(of: scenePhase) { _, phase in
            model.handleScenePhaseChange(phase)
        }
        .alert("提示", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("知道了") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $comparing) {
            if let source = model.source, let result = model.result {
                ComparisonView(
                    source: source,
                    result: result,
                    primarySelection: model.regions.first?.clampedRect ?? CGRect(x: 0.68, y: 0.06, width: 0.25, height: 0.12),
                    onSaveToPhotos: { model.saveResultToPhotos() },
                    isSavingToPhotos: model.isSavingToPhotos,
                    savedToPhotos: model.savedToPhotos
                )
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsSheet(model: model)
        }
        .sheet(isPresented: $showingHistory) {
            HistorySheet(model: model)
        }
    }

    // MARK: - 欢迎导入页

    private var welcomeView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("离线 AI 视频去水印")
                        .font(.title.bold())
                    Text("导入视频 → 框选或涂抹水印 → 单帧试修 / 生成样片")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Label("内置 LaMa Core ML 模型 · 纯手机离线处理 · 无上传无费用",
                          systemImage: "iphone.gen3.radiowaves.left.and.right.slash")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.teal)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))

                VStack(spacing: 12) {
                    PhotosPicker(selection: $photoItem, matching: .videos, photoLibrary: .shared()) {
                        Label("从系统相册选择视频", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        importing = true
                    } label: {
                        Label("从“文件”导入视频", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)

                    if model.isImporting || photoItem != nil {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在读取视频信息…").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(model.isImporting || photoItem != nil)

                VStack(alignment: .leading, spacing: 8) {
                    Label("支持能力", systemImage: "sparkles")
                        .font(.subheadline.weight(.semibold))
                    Text("• 单帧即时试修，确认效果再处理视频\n• 多水印选框、自由画笔涂抹、分时段生效\n• 静态背景防闪烁平滑、自定义起止导出区间\n• SDR H.264 / HEVC 输出，多声道自动下混立体声")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))

                if !model.history.isEmpty {
                    Button {
                        showingHistory = true
                    } label: {
                        HStack {
                            Label("查看最近修复（\(model.history.count) 个视频）", systemImage: "clock.arrow.circlepath")
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .font(.subheadline.weight(.medium))
                        .padding()
                        .background(.background, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(20)
        }
    }

    // MARK: - 沉浸式编辑器

    private var editorView: some View {
        VStack(spacing: 10) {
            if let meta = model.metadata {
                metadataBar(meta)
            }

            if let thumbnail = model.thumbnail {
                WatermarkCanvasView(
                    image: thumbnail,
                    previewedImage: model.previewedFrame,
                    previewMS: model.previewFrameMS,
                    videoSize: CGSize(width: model.metadata?.width ?? Int(thumbnail.size.width),
                                      height: model.metadata?.height ?? Int(thumbnail.size.height)),
                    currentTime: model.position,
                    regions: $model.regions,
                    selectedRegionID: $model.selectedRegionID,
                    toolMode: model.toolMode,
                    brushSize: model.brushSize,
                    isInteractive: !model.isProcessing && !model.isPreviewingFrame,
                    onClearPreview: { model.clearSingleFramePreview() }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            if model.isProcessing {
                processingCard
            } else {
                toolBar
                TimelineScrubberView(model: model)
                customRangeBar
                if let result = model.result {
                    compactResultBanner(result)
                }
            }

            bottomActionDock
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func metadataBar(_ meta: VideoMetadata) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Label("\(meta.width)×\(meta.height)", systemImage: "aspectratio")
                Text("· \(Int(round(meta.nominalFrameRate > 1 ? meta.nominalFrameRate : 30)))fps")
                Text("· \(meta.formattedSize)")
                if meta.isHDR {
                    Text("HDR→SDR")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                }
                if meta.audioChannels > 2 {
                    Text("\(meta.audioChannels)声道→立体声")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.teal.opacity(0.15), in: Capsule())
                        .foregroundStyle(.teal)
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var toolBar: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Picker("工具", selection: Binding(
                        get: { model.toolMode },
                        set: { model.switchToolMode($0) }
                    )) {
                        Label("框选", systemImage: "rectangle.dashed").tag(RegionKind.rectangle)
                        Label("涂抹", systemImage: "paintbrush.pointed").tag(RegionKind.brush)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 136)

                    ForEach(Array(model.regions.enumerated()), id: \.element.id) { idx, region in
                        let selected = region.id == model.selectedRegion?.id
                        Button {
                            model.selectedRegionID = region.id
                            model.toolMode = region.kind
                            model.clearSingleFramePreview()
                        } label: {
                            Text("区域\(idx + 1)")
                                .font(.caption.weight(selected ? .semibold : .regular))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(selected ? Color.teal : Color.platformSecondaryFill,
                                            in: Capsule())
                                .foregroundStyle(selected ? .white : .primary)
                        }
                    }

                    if model.regions.count < 5 {
                        Button { model.addRegion() } label: {
                            Image(systemName: "plus.circle")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if model.regions.count > 1 {
                        Button(role: .destructive) { model.deleteSelectedRegion() } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if model.toolMode == .brush {
                        Button { model.undoLastBrushStroke() } label: {
                            Label("撤销", systemImage: "arrow.uturn.backward")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(model.selectedRegion?.brushStrokes.isEmpty ?? true)

                        Button("清空笔迹") { model.clearBrushStrokes() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(model.selectedRegion?.brushStrokes.isEmpty ?? true)
                    } else {
                        Button("重置框") { model.resetSelectedRegion() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            HStack(spacing: 8) {
                if model.toolMode == .brush {
                    Text("笔刷")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Slider(value: $model.brushSize, in: 0.015...0.08)
                        .frame(maxWidth: 110)
                }

                Text("时段:")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("设为起点") { model.setSelectedRegionStart(model.position) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                Button("设为终点") { model.setSelectedRegionEnd(model.position) }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                if model.selectedRegion?.startTime != nil || model.selectedRegion?.endTime != nil {
                    Button("全程") {
                        model.setSelectedRegionStart(nil)
                        model.setSelectedRegionEnd(nil)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                Spacer()
            }
        }
    }

    private var customRangeBar: some View {
        HStack(spacing: 8) {
            Toggle("指定导出片段", isOn: $model.useCustomRange)
                .font(.caption)
                .toggleStyle(.switch)
                .fixedSize()
                .disabled(model.isProcessing)

            if model.useCustomRange {
                Button("起点") {
                    model.exportStart = min(model.position, max(0, model.exportEnd - 0.2))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                Button("终点") {
                    model.exportEnd = max(model.position, min(model.duration, model.exportStart + 0.2))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                Spacer()
                Text("\(model.exportStart, specifier: "%.1f")~\(model.exportEnd, specifier: "%.1f")s")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.teal)
            } else {
                Spacer()
                Label(model.status, systemImage: "lock.shield")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var processingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: model.progress?.fraction ?? 0)
            if let progress = model.progress {
                HStack {
                    Text("已处理 \(progress.frames) / \(progress.estimatedTotalFrames) 帧")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                    Spacer()
                    if let eta = progress.estimatedRemainingSeconds {
                        Text("剩余约 \(Int(ceil(eta))) 秒")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.teal)
                    }
                }
                HStack(spacing: 8) {
                    Text("平均 \(progress.meanInferenceMS, specifier: "%.0f") ms/帧")
                    if progress.skippedOrReusedFrames > 0 {
                        Text("· 静态复用 \(progress.skippedOrReusedFrames) 帧")
                    }
                    Spacer()
                    if progress.thermalState == .serious || progress.thermalState == .critical {
                        Label("设备偏热", systemImage: "thermometer.high")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                Text(model.status).font(.footnote)
            }
            HStack {
                Text("请尽量保持 App 在前台")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消处理", role: .destructive) { model.cancel() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }

    private func compactResultBanner(_ result: VideoResult) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("修复完成 · \(result.frames)帧 / \(result.processingSeconds, specifier: "%.1f")s",
                      systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.teal)
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: result.fileSizeBytes, countStyle: .file))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button { comparing = true } label: {
                    Label("对比", systemImage: "play.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button { model.saveResultToPhotos() } label: {
                    if model.isSavingToPhotos {
                        ProgressView().controlSize(.small)
                    } else {
                        Label(model.savedToPhotos ? "已存" : "存相册",
                              systemImage: model.savedToPhotos ? "checkmark" : "square.and.arrow.down")
                            .frame(maxWidth: .infinity)
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isSavingToPhotos)

                ShareLink(item: result.url) {
                    Label("导出", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                #if os(macOS)
                Button {
                    PlatformActions.revealInFinder(result.url)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("在访达中显示")
                #endif

                if let logURL = model.logURL {
                    ShareLink(item: logURL) {
                        Image(systemName: "doc.text")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .accessibilityLabel("分享诊断日志")
                }
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
    }

    private var bottomActionDock: some View {
        HStack(spacing: 10) {
            Button {
                model.previewCurrentFrame()
            } label: {
                if model.isPreviewingFrame {
                    ProgressView().frame(maxWidth: .infinity)
                } else {
                    Label("单帧试修", systemImage: "eye")
                        .frame(maxWidth: .infinity)
                }
            }
            .buttonStyle(.bordered)
            .disabled(!model.canProcess || model.isPreviewingFrame)

            Button {
                model.process(preview: true)
            } label: {
                Label("先修 \(Int(model.options.previewDuration)) 秒", systemImage: "sparkles")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canProcess)

            Button {
                model.process(preview: false)
            } label: {
                Text(model.useCustomRange ? "修复区间" : "修复整段")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!model.canProcess)
        }
    }
}
