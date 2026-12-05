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
            .navigationTitle("净帧 · AI 消除")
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
                        model.showPaywall = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "bolt.fill")
                            Text("\(model.wallet?.creditsBalance ?? 10)")
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.teal.opacity(0.15), in: Capsule())
                    }
                    .accessibilityLabel("算力点数与会员")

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
                    .accessibilityLabel("设置")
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
                    focusPoint: model.tapPoint ?? CGPoint(x: 0.5, y: 0.5),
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
        .sheet(isPresented: $model.showPaywall) {
            PaywallView(model: model)
        }
    }

    // MARK: - 欢迎导入页

    private var welcomeView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("对话式 AI 视频消除")
                        .font(.title.bold())
                    Text("一句话告诉 AI 去掉哪里 → 手机按需切片 → 云端时空无痕重绘 → 本地无缝拼回原片")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Label("Grounded-SAM 2 自动追踪 + ProPainter 时空重绘 · 告别手动框选与马赛克",
                          systemImage: "sparkles")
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
                            Text("正在解析视频轨道…").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(model.isImporting || photoItem != nil)

                VStack(alignment: .leading, spacing: 8) {
                    Label("端云省流省算力流程", systemImage: "arrow.triangle.2.circlepath")
                        .font(.subheadline.weight(.semibold))
                    Text("1. 自然语言指令（如「去掉第 3 到 8 秒后面的路人」），也支持轻点画面辅助定位。\n2. 手机本地只切目标几秒并剥离音轨，绝不上传整部大视频。\n3. 云端完成追踪重绘后下载回手机，本地无缝拼回完整原音轨。")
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
                            Label("查看历史成片（\(model.history.count) 个视频）", systemImage: "clock.arrow.circlepath")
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

    // MARK: - 对话式端云编辑器

    private var editorView: some View {
        VStack(spacing: 10) {
            if let meta = model.metadata {
                metadataBar(meta)
            }

            if let thumbnail = model.thumbnail {
                TapTargetPreviewView(
                    image: thumbnail,
                    tapPoint: $model.tapPoint,
                    isInteractive: !model.isProcessing
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            TimelineScrubberView(model: model)

            if model.isProcessing {
                processingCard
            } else {
                chatPromptArea
                if let result = model.result {
                    compactResultBanner(result)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func metadataBar(_ meta: VideoMetadata) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                Label("\(meta.width)×\(meta.height)", systemImage: "aspectratio")
                Text("· \(Int(round(meta.nominalFrameRate)))fps")
                Text("· \(meta.formattedSize)")
                if meta.isHDR {
                    Text("HDR→SDR")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                }
                if model.demoMode {
                    Text("本地演示模式")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
    }

    private var chatPromptArea: some View {
        VStack(spacing: 8) {
            // 快捷提示词 + 最新回复气泡
            if let lastReply = model.messages.last {
                HStack(spacing: 6) {
                    Image(systemName: lastReply.isUser ? "person.fill" : "sparkles")
                        .foregroundStyle(.teal)
                    Text(lastReply.text)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(["去掉第0到5秒右上角水印", "把当前位置后5秒路人去掉", "擦除底部字幕"], id: \.self) { chip in
                        Button(chip) {
                            model.sendPrompt(chip)
                        }
                        .font(.caption2)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.platformSecondaryFill, in: Capsule())
                    }
                }
            }

            // 对话输入框
            HStack(spacing: 8) {
                TextField("说一句话，例：把第3到9秒路人去掉", text: $model.promptInput)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit { model.sendPrompt() }

                Button {
                    model.sendPrompt()
                } label: {
                    if model.isParsingIntent {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.title2)
                    }
                }
                .disabled(model.promptInput.trimmingCharacters(in: .whitespaces).isEmpty || model.isParsingIntent)
            }

            // 解析结果与消费确认卡片
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text("片段 \(model.draftStart, specifier: "%.1f")s ~ \(model.draftEnd, specifier: "%.1f")s（\(model.clipDuration, specifier: "%.1f")s）")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(model.exceedsMaxDuration ? .red : .primary)
                    Spacer()
                    Button("设起点") { model.setDraftStartToCurrent() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button("设终点") { model.setDraftEndToCurrent() }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }

                HStack(spacing: 8) {
                    Text("目标: \(model.draftTarget)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer()
                    Picker("清晰度", selection: Binding(
                        get: { model.resolutionTier },
                        set: { model.resolutionTier = $0; model.recomputeQuote() }
                    )) {
                        Text("1080p").tag(ExportResolutionTier.hd1080p)
                        Text("4K 2×").tag(ExportResolutionTier.uhd4k)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 120)
                }

                HStack(spacing: 10) {
                    if model.exceedsMaxDuration {
                        Text("单次上限 15 秒，请缩短区间")
                            .font(.caption)
                            .foregroundStyle(.red)
                    } else if let q = model.quote {
                        Label(
                            model.demoMode
                                ? "本地演示（不扣点数）"
                                : "预计消耗 \(q.totalCredits) 点（\(q.billableSeconds)s × 2点 × \(q.resolutionMultiplier, specifier: "%.0f")x）",
                            systemImage: "bolt.fill"
                        )
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(q.sufficientCredits ? .teal : .orange)
                    }

                    Spacer()

                    Button {
                        model.executeRemoval()
                    } label: {
                        if !model.demoMode && (model.quote?.sufficientCredits == false) {
                            Label("点数不足 · 去充值", systemImage: "crown.fill")
                        } else {
                            Label(model.demoMode ? "演示切片拼接" : "开始 AI 消除", systemImage: "wand.and.stars")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!model.canExecute)
                }
            }
            .padding(10)
            .background(.background, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var processingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            ProgressView(value: model.progressFraction)
            Text(model.stageMessage)
                .font(.subheadline.weight(.medium))
            HStack {
                Text("云端失败将自动全额退还点数")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("取消", role: .destructive) { model.cancel() }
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
                Label(
                    result.isDemoOutput
                        ? "演示成片就绪 · \(result.totalDuration, specifier: "%.1f")s"
                        : "消除完成 · 已保留完整音轨（\(result.processingSeconds, specifier: "%.1f")s）",
                    systemImage: "checkmark.circle.fill"
                )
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
}

/// 支持轻点视频画面标记目标位置（辅助 Grounded-SAM 2 精准定位）。
private struct TapTargetPreviewView: View {
    let image: PlatformImage
    @Binding var tapPoint: CGPoint?
    let isInteractive: Bool

    var body: some View {
        GeometryReader { proxy in
            let fitRect = FrameGeometry.aspectFit(content: image.size, in: proxy.size)
            ZStack(alignment: .topLeading) {
                Color.black

                Image(platformImage: image)
                    .resizable()
                    .frame(width: fitRect.width, height: fitRect.height)
                    .offset(x: fitRect.minX, y: fitRect.minY)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onEnded { value in
                                guard isInteractive, fitRect.width > 1, fitRect.height > 1 else { return }
                                let nx = min(1, max(0, (value.location.x - fitRect.minX) / fitRect.width))
                                let ny = min(1, max(0, (value.location.y - fitRect.minY) / fitRect.height))
                                tapPoint = CGPoint(x: nx, y: ny)
                            }
                    )

                if let tapPoint {
                    Circle()
                        .fill(.teal.opacity(0.35))
                        .overlay(Circle().stroke(.white, lineWidth: 2))
                        .frame(width: 24, height: 24)
                        .position(
                            x: fitRect.minX + tapPoint.x * fitRect.width,
                            y: fitRect.minY + tapPoint.y * fitRect.height
                        )
                        .allowsHitTesting(false)
                }

                HStack {
                    Text(tapPoint == nil ? "轻点画面可辅助标记目标（可选）" : "已标记目标点")
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.55), in: Capsule())

                    if tapPoint != nil {
                        Button("清除标记") { tapPoint = nil }
                            .font(.caption2)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                    Spacer()
                }
                .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
    }
}
