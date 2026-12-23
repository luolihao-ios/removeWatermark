import SwiftUI
import AVKit
import PhotosUI
import UniformTypeIdentifiers

struct ContentView: View {
    @StateObject private var model = VideoEditorModel()
    @State private var navPath: [AIToolID] = []
    @State private var showingSettings = false
    @State private var showingHistory = false
    @AppStorage("watermarklab.appearance") private var appearanceRaw: String = AppAppearanceMode.system.rawValue
    @Environment(\.scenePhase) private var scenePhase

    private var preferredScheme: ColorScheme? {
        (AppAppearanceMode(rawValue: appearanceRaw) ?? .system).colorScheme
    }

    private let gridColumns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
    ]

    var body: some View {
        NavigationStack(path: $navPath) {
            homeToolboxView
                .background(Color.platformGroupedBackground)
                .navigationTitle(L10n.tr("app.title"))
                .inlineNavigationTitleIfSupported()
                .toolbar {
                    ToolbarItem(placement: .platformLeading) {
                        Button {
                            showingHistory = true
                        } label: {
                            Image(systemName: "clock.arrow.circlepath")
                        }
                        .accessibilityLabel(L10n.tr("common.history"))
                    }

                    ToolbarItemGroup(placement: .platformTrailing) {
                        Button {
                            model.showPaywall = true
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "bolt.fill")
                                Text("\(model.wallet?.creditsBalance ?? VideoEditorModel.freeTrialCredits)")
                                    .monospacedDigit()
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.teal.opacity(0.15), in: Capsule())
                        }
                        .accessibilityLabel(L10n.tr("common.wallet"))

                        Button {
                            showingSettings = true
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                        }
                        .accessibilityLabel(L10n.tr("common.settings"))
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
        .alert(L10n.tr("common.notice"), isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button(L10n.tr("common.ok")) { model.errorMessage = nil }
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
        .sheet(isPresented: $model.showAccountSheet) {
            AccountAuthSheet(model: model)
        }
        .preferredColorScheme(preferredScheme)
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
                                Text(L10n.tr("home.pending_title"))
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
                    Text(L10n.tr("home.choose_tool"))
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
                            Text(L10n.tr("home.recent"))
                                .font(.headline)
                            Spacer()
                            Button(L10n.tr("home.all_history")) {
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
        let balance = model.wallet?.creditsBalance ?? VideoEditorModel.freeTrialCredits
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(L10n.tr("home.banner.title"))
                        .font(.subheadline.weight(.semibold))
                }
                Text(model.wallet?.appleLinked == true
                     ? L10n.fmt("home.banner.balance_apple", balance)
                     : L10n.fmt("home.banner.trial_left", balance))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                model.showPaywall = true
            } label: {
                Text(L10n.tr("home.banner.topup"))
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
            }
            .buttonStyle(.borderedProminent)
            .tint(.teal)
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
                    Text(tool.priceHint)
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
                    model.showPaywall = true
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "bolt.fill")
                        Text("\(model.wallet?.creditsBalance ?? VideoEditorModel.freeTrialCredits)").monospacedDigit()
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
                        Label(L10n.tr("video.pick_album"), systemImage: "photo.on.rectangle")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(tool.accentColor)

                    Button {
                        importing = true
                    } label: {
                        Label(L10n.tr("video.pick_files"), systemImage: "folder")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)

                    if model.isImporting || isLoadingPickedVideo {
                        HStack(spacing: 8) {
                            ProgressView()
                            Text(L10n.tr("video.loading")).font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(model.isImporting || isLoadingPickedVideo)

                VStack(alignment: .leading, spacing: 6) {
                    Label(L10n.tr("video.tips.title"), systemImage: "bolt.shield")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(tool.accentColor)
                    Text(L10n.tr("video.tips.body"))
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
                                Label(L10n.tr("common.delete"), systemImage: "xmark.circle.fill")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(.black.opacity(0.68), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.tr("common.delete"))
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
                    Text(L10n.tr("video.trim_notice"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(8)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 10))
            }

            if tool == .eraseWatermark {
                HStack {
                    Text(model.tapPoint == nil ? L10n.tr("video.tap_hint_empty") : L10n.tr("video.tap_hint_locked"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if model.tapPoint != nil {
                        Button(L10n.tr("video.clear_pin")) { model.tapPoint = nil }
                            .font(.caption2.weight(.semibold))
                    }
                }
            }

            if !model.isProcessing {
                HStack(spacing: 10) {
                    Button {
                        showVideoAlbumPicker = true
                    } label: {
                        Label(L10n.tr("video.reselect"), systemImage: "arrow.triangle.2.circlepath")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(model.isImporting || isLoadingPickedVideo)

                    Button(role: .destructive) {
                        model.clearCurrentVideo()
                    } label: {
                        Label(L10n.tr("video.delete_reupload"), systemImage: "trash")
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
                Text(L10n.tr("opt.enhance.title")).font(.subheadline.weight(.semibold))
                Picker(L10n.tr("opt.enhance.title"), selection: $model.enhanceStyle) {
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
                Text(L10n.tr("opt.matte.title")).font(.subheadline.weight(.semibold))
                Picker(L10n.tr("opt.matte.title"), selection: $model.portraitBg) {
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
                Text(L10n.tr("opt.sub.title")).font(.subheadline.weight(.semibold))
                Picker(L10n.tr("opt.sub.title"), selection: $model.subtitlePos) {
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
                Label(L10n.fmt("video.result.header", res.totalDuration), systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(tool.accentColor)
                Spacer()
                Button(L10n.tr("video.result.compare")) {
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
                        model.savedToPhotos ? L10n.tr("common.saved_photos") : L10n.tr("common.save_photos"),
                        systemImage: model.savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down"
                    )
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(tool.accentColor)
                .disabled(model.isSavingToPhotos)

                ShareLink(item: res.url) {
                    Label(L10n.tr("common.share"), systemImage: "square.and.arrow.up")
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
                            Text(L10n.tr("video.processing.title"))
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
                        let steps: [(Int, String)] = [
                            (1, L10n.tr("video.step.1")),
                            (2, L10n.tr("video.step.2")),
                            (3, L10n.tr("video.step.3")),
                            (4, L10n.tr("video.step.4")),
                            (5, L10n.tr("video.step.5")),
                        ]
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
                        Text(model.stageMessage + (currentStepIndex == 3 ? L10n.tr("video.processing.bg_hint") : ""))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(L10n.tr("common.cancel"), role: .destructive) { model.cancel() }
                            .font(.caption.weight(.semibold))
                    }
                }
                .padding()
                .background(.background, in: RoundedRectangle(cornerRadius: 16))
            } else {
                if let q = model.quote, !model.demoMode {
                    let balance = model.wallet?.creditsBalance ?? VideoEditorModel.freeTrialCredits
                    HStack {
                        Image(systemName: "bolt.fill")
                            .foregroundStyle(q.sufficientCredits ? tool.accentColor : Color.orange)
                        Text(L10n.fmt("video.est_cost", q.totalCredits, balance))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(q.sufficientCredits ? Color.secondary : Color.orange)
                        Spacer()
                        if !q.sufficientCredits {
                            Button(L10n.tr("home.banner.topup")) {
                                model.showPaywall = true
                            }
                            .font(.caption.weight(.bold))
                        }
                    }
                    .padding(.horizontal, 4)
                }

                Button {
                    resultPlayer?.pause()
                    model.executeRemoval()
                } label: {
                    let insufficient = !(model.quote?.sufficientCredits ?? true) && !model.demoMode
                    HStack {
                        Image(systemName: insufficient ? "bolt.fill" : tool.iconName)
                        Text(insufficient
                             ? L10n.tr("video.insufficient_cta")
                             : (model.result == nil
                                ? (model.isExceedingLimit ? L10n.fmt("video.cta.first30", tool.actionButtonTitle) : tool.actionButtonTitle)
                                : L10n.tr("video.cta.rerun")))
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint((!(model.quote?.sufficientCredits ?? true) && !model.demoMode) ? Color.orange : tool.accentColor)
                .disabled(!model.canExecute)

                let previewSec = model.affordablePreviewSeconds
                if previewSec >= 2 {
                    Button {
                        resultPlayer?.pause()
                        model.executeRemoval(overrideMaxSeconds: Double(previewSec))
                    } label: {
                        Label(
                            L10n.fmt("video.try_affordable", previewSec),
                            systemImage: "play.circle.fill"
                        )
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .tint(tool.accentColor)
                    .disabled(!model.canExecute)
                }
            }
        }
    }
}
