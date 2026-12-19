import SwiftUI
import AVKit
import PhotosUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model = VideoEditorModel()
    @State private var navPath: [AIToolID] = []
    @State private var showingSettings = false
    @State private var showingHistory = false
    @Environment(\.scenePhase) private var scenePhase

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        NavigationStack(path: $navPath) {
            homeToolboxView
                .background(Color.platformGroupedBackground)
                .navigationTitle("净帧 · AI 工坊")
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
                        Button {
                            if !VideoEditorModel.unlimitedBetaMode {
                                model.showPaywall = true
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bolt.fill")
                                if VideoEditorModel.unlimitedBetaMode {
                                    Text("内测不限")
                                } else {
                                    Text("\(model.wallet?.creditsBalance ?? 10)")
                                        .monospacedDigit()
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                        }
                        .accessibilityLabel("算力点数与会员")

                        Button {
                            showingSettings = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .accessibilityLabel("设置")
                    }
                }
                .navigationDestination(for: AIToolID.self) { tool in
                    if tool.isImageTool {
                        ImageEraserView(model: model)
                    } else {
                        VideoToolWorkspaceView(model: model, tool: tool)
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
        .onChange(of: scenePhase) { _, phase in
            model.handleScenePhaseChange(phase)
        }
        .alert("提示", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("知道了") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: $showingSettings) {
            SettingsSheet(model: model)
        }
        .sheet(isPresented: $showingHistory) {
            HistorySheet(model: model)
        }
        .sheet(isPresented: $model.showPaywall) {
            PaywallView(model: model)
        }
    }

    // MARK: - 首页：AI 功能菜单网格

    private var homeToolboxView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                walletBannerCard

                if let pending = model.pendingSnapshot {
                    Button {
                        if let t = AIToolID(rawValue: pending.toolId) {
                            model.selectTool(t)
                            navPath.append(t)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("云端任务仍在处理中，点击查看进度")
                                    .font(.subheadline.weight(.semibold))
                                Text(model.stageMessage)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(14)
                        .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }

                VStack(alignment: .leading, spacing: 12) {
                    Text("选择 AI 工具")
                        .font(.headline)

                    LazyVGrid(columns: gridColumns, spacing: 14) {
                        ForEach(AIToolID.allCases) { tool in
                            toolMenuCard(tool)
                        }
                    }
                }

                if !model.history.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("最近成片")
                                .font(.headline)
                            Spacer()
                            Button("全部记录") {
                                showingHistory = true
                            }
                            .font(.caption.weight(.semibold))
                        }
                        ForEach(model.history.prefix(3)) { item in
                            HStack(spacing: 12) {
                                Image(systemName: "film.fill")
                                    .foregroundStyle(.teal)
                                    .frame(width: 36, height: 36)
                                    .background(Color.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                        .lineLimit(1)
                                    Text("\(item.formattedSize) · \(item.createdAt, style: .relative)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button {
                                    model.saveVideoToPhotos(item.url)
                                } label: {
                                    Image(systemName: "square.and.arrow.down")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            .padding(12)
                            .background(.background, in: RoundedRectangle(cornerRadius: 14))
                        }
                    }
                }
            }
            .padding()
        }
    }

    private var walletBannerCard: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("火山引擎 AI 视频工坊")
                        .font(.subheadline.weight(.semibold))
                    if VideoEditorModel.unlimitedBetaMode {
                        Text("内测版")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.teal, in: Capsule())
                    } else if model.wallet?.isPro == true {
                        Text("PRO")
                            .font(.caption2.bold())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.teal, in: Capsule())
                    }
                }
                if VideoEditorModel.unlimitedBetaMode {
                    Text("测试版已放开全部点数与视频时长限制 · 无水印导出")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text(model.wallet?.appleLinked == true
                         ? "已登录 Apple ID · 跨端积分互通"
                         : "剩余 \(model.wallet?.creditsBalance ?? 10) 点 · 失败 100% 自动退点")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !VideoEditorModel.unlimitedBetaMode {
                Button {
                    model.showPaywall = true
                } label: {
                    Text("充值点数")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                }
                .buttonStyle(.borderedProminent)
                .tint(.teal)
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private func toolMenuCard(_ tool: AIToolID) -> some View {
        Button {
            model.selectTool(tool)
            navPath.append(tool)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Image(systemName: tool.iconName)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .background(tool.accentColor.gradient, in: Circle())
                    Spacer()
                    Text(tool.badge)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(tool.accentColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(tool.accentColor.opacity(0.12), in: Capsule())
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(tool.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                    Text(tool.shortSubtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }

                HStack {
                    Text(VideoEditorModel.unlimitedBetaMode ? "测试不限点" : tool.priceHint)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "arrow.right.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(tool.accentColor.opacity(0.85))
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }
}

// MARK: - 专属视频工具工作台（去字幕水印 / 画质增强 / AI 自动字幕 / 人像抠图）

struct VideoToolWorkspaceView: View {
    @ObservedObject var model: VideoEditorModel
    let tool: AIToolID

    @State private var photoItem: PhotosPickerItem?
    @State private var showVideoAlbumPicker = false
    @State private var isLoadingPickedVideo = false
    @State private var importing = false
    @State private var comparing = false
    @State private var resultPlayer: AVPlayer?

    var body: some View {
        Group {
            if model.source == nil {
                importPromptView
            } else {
                editorContentView
            }
        }
        .background(Color.platformGroupedBackground)
        .navigationTitle(tool.title)
        .inlineNavigationTitleIfSupported()
        .onAppear {
            model.selectTool(tool)
            syncResultPlayer(for: model.result?.url)
        }
        .onDisappear {
            resultPlayer?.pause()
        }
        .onChange(of: model.result?.url) { _, newURL in
            syncResultPlayer(for: newURL)
        }
        .toolbar {
            ToolbarItemGroup(placement: .platformTrailing) {
                if model.source != nil && !model.isProcessing {
                    Menu {
                        Button {
                            showVideoAlbumPicker = true
                        } label: {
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
                    if !VideoEditorModel.unlimitedBetaMode {
                        model.showPaywall = true
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                        if VideoEditorModel.unlimitedBetaMode {
                            Text("内测不限")
                        } else {
                            Text("\(model.wallet?.creditsBalance ?? 10)").monospacedDigit()
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(tool.accentColor.opacity(0.15), in: Capsule())
                }
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.movie, .video], allowsMultipleSelection: false) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first { Task { await model.importVideo(url, moveIfTemporary: false) } }
            case .failure(let error):
                model.errorMessage = error.localizedDescription
            }
        }
        #if canImport(UIKit)
        .sheet(isPresented: $showVideoAlbumPicker) {
            StrictPhotosPickerSheet(
                filter: .videosOnly,
                onStartLoading: { isLoadingPickedVideo = true },
                onVideoPicked: { url in
                    Task {
                        await model.importVideo(url, moveIfTemporary: true)
                        isLoadingPickedVideo = false
                    }
                },
                onError: { msg in
                    isLoadingPickedVideo = false
                    model.errorMessage = msg
                },
                onDismiss: { showVideoAlbumPicker = false }
            )
            .ignoresSafeArea()
        }
        #else
        .photosPicker(isPresented: $showVideoAlbumPicker, selection: $photoItem, matching: .videos, photoLibrary: .shared())
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            isLoadingPickedVideo = true
            Task {
                defer { isLoadingPickedVideo = false }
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
        #endif
        .sheet(isPresented: $comparing) {
            if let source = model.source, let result = model.result {
                ComparisonView(
                    source: source,
                    result: result,
                    focusPoint: model.tapPoint ?? CGPoint(x: 0.5, y: 0.5),
                    onSaveToPhotos: { model.saveResultToPhotos() },
                    isSavingToPhotos: model.isSavingToPhotos,
                    savedToPhotos: model.savedToPhotos
                )
            }
        }
    }

    private var importPromptView: some View {
        ScrollView {
            VStack(spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: tool.iconName)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(tool.accentColor.gradient, in: Circle())
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tool.title).font(.title3.bold())
                        Text(tool.shortSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
                .padding()
                .background(.background, in: RoundedRectangle(cornerRadius: 16))

                VStack(spacing: 12) {
                    Button {
                        showVideoAlbumPicker = true
                    } label: {
                        Label("从系统相册选择视频", systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(tool.accentColor)

                    Button {
                        importing = true
                    } label: {
                        Label("从“文件”导入视频", systemImage: "folder")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)

                    if model.isImporting || isLoadingPickedVideo {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text("正在读取并解析视频…").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(model.isImporting || isLoadingPickedVideo)

                VStack(alignment: .leading, spacing: 6) {
                    Label("端云协同 · 不限上传视频长度", systemImage: "bolt.shield")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tool.accentColor)
                    Text("• 任意时长视频均可直接导入：30 秒以内整段处理；超过 30 秒自动剪断截取前 30 秒处理并生成 30 秒成片；\n• 相册仅显示视频，导入后随时可删除重传；\n• 处理完成后直接在页面内播放预览，满意再保存到相册。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
            }
            .padding()
        }
    }

    private var editorContentView: some View {
        ScrollView {
            VStack(spacing: 14) {
                previewCard
                if let res = model.result {
                    resultPreviewCard(res)
                }
                toolOptionsCard
                actionCard
            }
            .padding()
        }
    }

    private var previewCard: some View {
        VStack(spacing: 10) {
            ZStack {
                Color.black.opacity(0.92)
                if let thumb = model.thumbnail {
                    GeometryReader { geo in
                        Image(platformImage: thumb)
                            .resizable()
                            .scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                            .overlay {
                                if tool == .eraseWatermark, let pt = model.tapPoint {
                                    Circle()
                                        .stroke(Color.teal, lineWidth: 2.5)
                                        .background(Circle().fill(Color.teal.opacity(0.22)))
                                        .frame(width: 34, height: 34)
                                        .position(x: pt.x * geo.size.width, y: pt.y * geo.size.height)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { location in
                                guard tool == .eraseWatermark, !model.isProcessing else { return }
                                let nx = max(0, min(1, location.x / max(1, geo.size.width)))
                                let ny = max(0, min(1, location.y / max(1, geo.size.height)))
                                model.tapPoint = CGPoint(x: nx, y: ny)
                            }
                    }
                } else {
                    ProgressView().tint(.white)
                }

                if !model.isProcessing {
                    VStack {
                        HStack {
                            Spacer()
                            Button {
                                model.clearCurrentVideo()
                            } label: {
                                Label("删除", systemImage: "xmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.black.opacity(0.68), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("删除当前视频")
                        }
                        Spacer()
                    }
                    .padding(10)
                }
            }
            .frame(height: 290)
            .clipShape(RoundedRectangle(cornerRadius: 14))

            TimelineScrubberView(model: model)

            if model.isExceedingLimit {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "scissors")
                        .foregroundStyle(.orange)
                    Text("当前视频超过 30 秒，已自动为您截取前 30 秒处理，最终生成 30 秒成片。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }

            if tool == .eraseWatermark {
                HStack {
                    Text(model.tapPoint == nil ? "可选：轻点画面指定固定水印位置；滚动水印/全屏字幕无需点选" : "已锁定局部区域（点击右侧清除可恢复全画面识别）")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.tapPoint != nil {
                        Button("清除标记") { model.tapPoint = nil }
                            .font(.caption2.weight(.semibold))
                    }
                }
            }

            if !model.isProcessing {
                HStack(spacing: 10) {
                    Button {
                        showVideoAlbumPicker = true
                    } label: {
                        Label("重新选择视频", systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isImporting || isLoadingPickedVideo)

                    Button(role: .destructive) {
                        model.clearCurrentVideo()
                    } label: {
                        Label("删除重传", systemImage: "trash")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var toolOptionsCard: some View {
        if tool == .enhanceVideo {
            VStack(alignment: .leading, spacing: 8) {
                Text("画质增强风格").font(.subheadline.weight(.semibold))
                Picker("风格", selection: $model.enhanceStyle) {
                    ForEach(EnhanceStyle.allCases) { st in
                        Text(st.title).tag(st)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(model.isProcessing)
            }
            .padding()
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
        } else if tool == .portraitMatte {
            VStack(alignment: .leading, spacing: 8) {
                Text("抠图替换背景色").font(.subheadline.weight(.semibold))
                Picker("背景色", selection: $model.portraitBg) {
                    ForEach(PortraitMatteBackground.allCases) { bg in
                        Text(bg.title).tag(bg)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(model.isProcessing)
            }
            .padding()
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
        } else if tool == .autoSubtitle {
            VStack(alignment: .leading, spacing: 8) {
                Text("字幕显示位置（自动保留原片人声做 ASR 语音识别）").font(.subheadline.weight(.semibold))
                Picker("位置", selection: $model.subtitlePos) {
                    ForEach(SubtitlePositionPreset.allCases) { pos in
                        Text(pos.title).tag(pos)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(model.isProcessing)
            }
            .padding()
            .background(.background, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    private func syncResultPlayer(for url: URL?) {
        resultPlayer?.pause()
        if let url {
            resultPlayer = AVPlayer(url: url)
        } else {
            resultPlayer = nil
        }
    }

    private func resultPreviewCard(_ res: VideoResult) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("处理结果 · 直接播放（\(String(format: "%.1f", res.totalDuration))s）", systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tool.accentColor)
                Spacer()
                Button("前后对比") {
                    resultPlayer?.pause()
                    comparing = true
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            if let player = resultPlayer {
                VideoPlayer(player: player)
                    .frame(height: 270)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }

            HStack(spacing: 10) {
                Button {
                    model.saveResultToPhotos()
                } label: {
                    Label(
                        model.savedToPhotos ? "已存相册" : "保存到相册",
                        systemImage: model.savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(tool.accentColor)
                .disabled(model.isSavingToPhotos)

                ShareLink(item: res.url) {
                    Label("分享", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 16))
    }

    private var formattedElapsed: String {
        let secs = max(0, model.processingElapsedSeconds)
        return String(format: "%02d:%02d", secs / 60, secs % 60)
    }

    private var currentStepIndex: Int {
        switch model.stage {
        case .idle: return 0
        case .slicing: return 1
        case .uploading: return 2
        case .segmenting, .inpainting: return 3
        case .downloading: return 4
        case .stitching: return 5
        }
    }

    private var actionCard: some View {
        VStack(spacing: 10) {
            if model.isProcessing {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("AI 正在处理中")
                                .font(.subheadline.weight(.semibold))
                        }
                        Spacer()
                        Text("\(Int(round(model.progressFraction * 100)))% · \(formattedElapsed)")
                            .font(.caption.monospacedDigit().weight(.bold))
                            .foregroundStyle(tool.accentColor)
                    }

                    ProgressView(value: model.progressFraction, total: 1.0)
                        .tint(tool.accentColor)
                        .animation(.linear(duration: 0.4), value: model.progressFraction)

                    HStack(spacing: 4) {
                        let steps: [(Int, String)] = [(1, "准备"), (2, "上传"), (3, "AI渲染"), (4, "下载"), (5, "合成")]
                        ForEach(steps, id: \.0) { idx, title in
                            HStack(spacing: 3) {
                                Image(systemName: currentStepIndex > idx ? "checkmark.circle.fill" : (currentStepIndex == idx ? "circle.inset.filled" : "circle"))
                                    .font(.caption2)
                                Text(title)
                                    .font(.caption2.weight(currentStepIndex == idx ? .semibold : .regular))
                            }
                            .foregroundStyle(currentStepIndex >= idx ? tool.accentColor : Color.secondary)
                            .frame(maxWidth: .infinity)
                        }
                    }

                    HStack(alignment: .top) {
                        Text(model.stageMessage + (currentStepIndex == 3 ? "（云端渲染需数十秒，切后台不丢单）" : ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("取消", role: .destructive) { model.cancel() }
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding()
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
            } else {
                Button {
                    resultPlayer?.pause()
                    model.executeRemoval()
                } label: {
                    HStack {
                        Image(systemName: tool.iconName)
                        Text(model.result == nil
                             ? (model.isExceedingLimit ? "\(tool.actionButtonTitle)（前 30 秒）" : tool.actionButtonTitle)
                             : "重新处理")
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(tool.accentColor)
                .disabled(!model.canExecute)
            }
        }
    }
}
