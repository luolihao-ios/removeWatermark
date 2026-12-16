import SwiftUI
import AVKit
import AuthenticationServices

struct SettingsSheet: View {
    @ObservedObject var model: VideoEditorModel
    @State private var confirmDeleteAccount = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("账号与跨端同步（iOS + 网页版共用积分）") {
                    if model.wallet?.appleLinked == true {
                        HStack {
                            Label("已绑定 Apple ID", systemImage: "checkmark.seal.fill")
                                .foregroundStyle(.teal)
                            Spacer()
                            Text(model.wallet?.email ?? model.wallet?.userId ?? "")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        SignInWithAppleButton(.signIn) { request in
                            request.requestedScopes = [.fullName, .email]
                        } onCompletion: { result in
                            model.handleAppleSignInCompletion(result)
                        }
                        .frame(height: 44)
                        Text("绑定 Apple ID 后，当前设备剩余点数将无缝同步至你的统一账号，换机或登录网页版可直接共享使用。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Button("恢复已购订阅") {
                        Task { await model.restorePurchases() }
                    }
                }

                Section("云端服务与演示模式") {
                    Toggle("本地演示模式（仅测试切片拼接，不连后端）", isOn: $model.demoMode)
                        .onChange(of: model.demoMode) { _, _ in model.recomputeQuote() }

                    TextField("后端服务器 URL", text: $model.backendURLInput)
                        #if !os(macOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()

                    Button {
                        Task { await model.applyBackendURLAndTest() }
                    } label: {
                        HStack {
                            Text("保存地址并测试连接")
                            Spacer()
                            if model.isCheckingHealth { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(model.isCheckingHealth)
                }

                Section("切片与成本优化") {
                    Picker("云端输出清晰度", selection: Binding(
                        get: { model.resolutionTier },
                        set: { model.resolutionTier = $0; model.recomputeQuote() }
                    )) {
                        ForEach(ExportResolutionTier.allCases) { tier in
                            Text(tier.title).tag(tier)
                        }
                    }

                    Toggle("60fps 自动抽帧至 30fps（省 33% 点数）", isOn: $model.cap30FPS)
                        .onChange(of: model.cap30FPS) { _, _ in model.recomputeQuote() }

                    Text("本地仅按所选时间段切出目标片段上传（去水印/增强/抠图剥离音轨省流量，自动字幕保留语音），完成后再本地无损拼回原片。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("本地缓存与隐私合规") {
                    HStack {
                        Text("本地结果与日志占用")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: model.storageBytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                    }

                    if let privacyURL = URL(string: model.privacyPolicyURLString) {
                        Link("隐私政策", destination: privacyURL)
                    }
                    if let termsURL = URL(string: model.termsOfServiceURLString) {
                        Link("用户协议（EULA）", destination: termsURL)
                    }

                    Button("注销云端账号并清除数据", role: .destructive) {
                        confirmDeleteAccount = true
                    }
                }
            }
            .navigationTitle("设置")
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .confirmationDialog(
                "确认永久注销云端账号？账号关联的积分余额与云端任务记录将被清除且不可恢复。",
                isPresented: $confirmDeleteAccount,
                titleVisibility: .visible
            ) {
                Button("确认永久注销", role: .destructive) {
                    Task { await model.deleteCloudAccount() }
                }
                Button("取消", role: .cancel) {}
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 520)
        #endif
    }
}

struct HistorySheet: View {
    @ObservedObject var model: VideoEditorModel
    @State private var previewItem: HistoryItem?
    @State private var confirmClearAll = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if model.history.isEmpty {
                    ContentUnavailableView(
                        "暂无已处理的视频",
                        systemImage: "film.stack",
                        description: Text("消除完成后的成片会保存在本地“处理结果”文件夹中，可随时回看、存相册或清理。")
                    )
                } else {
                    List {
                        Section {
                            HStack {
                                Label("本地总占用", systemImage: "internaldrive")
                                Spacer()
                                Text(ByteCountFormatter.string(fromByteCount: model.storageBytes, countStyle: .file))
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Section("导出记录（\(model.history.count)）") {
                            ForEach(model.history) { item in
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.name)
                                            .font(.subheadline.weight(.medium))
                                            .lineLimit(1)
                                        HStack(spacing: 8) {
                                            if let duration = item.duration {
                                                Text("\(duration, specifier: "%.1f")s")
                                            }
                                            Text(item.formattedSize)
                                            Text(item.createdAt, style: .relative)
                                        }
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Button {
                                        previewItem = item
                                    } label: {
                                        Image(systemName: "play.circle.fill")
                                            .font(.title3)
                                    }
                                    .buttonStyle(.borderless)

                                    Button {
                                        model.saveVideoToPhotos(item.url)
                                    } label: {
                                        Image(systemName: "square.and.arrow.down")
                                    }
                                    .buttonStyle(.borderless)

                                    #if os(macOS)
                                    Button {
                                        PlatformActions.revealInFinder(item.url)
                                    } label: {
                                        Image(systemName: "folder")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("在访达中显示")
                                    #endif

                                    ShareLink(item: item.url) {
                                        Image(systemName: "square.and.arrow.up")
                                    }
                                    .buttonStyle(.borderless)
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        model.deleteHistory(item)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("历史与存储")
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformLeading) {
                    if !model.history.isEmpty || model.storageBytes > 0 {
                        Button("清空全部", role: .destructive) {
                            confirmClearAll = true
                        }
                    }
                }
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                Task { await model.refreshHistory() }
            }
            .confirmationDialog("确认清空全部结果与诊断日志？", isPresented: $confirmClearAll, titleVisibility: .visible) {
                Button("全部删除", role: .destructive) {
                    model.clearAllHistory()
                }
                Button("取消", role: .cancel) {}
            }
            .sheet(item: $previewItem) { item in
                NavigationStack {
                    VideoPlayer(player: AVPlayer(url: item.url))
                        .ignoresSafeArea(edges: .bottom)
                        .navigationTitle(item.name)
                        .inlineNavigationTitleIfSupported()
                        .toolbar {
                            ToolbarItem(placement: .platformTrailing) {
                                Button("关闭") { previewItem = nil }
                            }
                        }
                }
                #if os(macOS)
                .frame(minWidth: 560, minHeight: 420)
                #endif
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 420)
        #endif
    }
}

struct TimelineScrubberView: View {
    @ObservedObject var model: VideoEditorModel

    var body: some View {
        let safeDuration = max(0.05, model.duration)
        VStack(spacing: 4) {
            HStack(spacing: 8) {
                Button {
                    model.stepPosition(by: -0.5)
                } label: {
                    Image(systemName: "gobackward.5")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)

                GeometryReader { proxy in
                    let width = max(1, proxy.size.width)
                    ZStack(alignment: .leading) {
                        HStack(spacing: 0) {
                            if model.filmstrip.isEmpty {
                                Rectangle().fill(.secondary.opacity(0.2))
                            } else {
                                ForEach(Array(model.filmstrip.enumerated()), id: \.offset) { _, thumb in
                                    Image(platformImage: thumb)
                                        .resizable()
                                        .scaledToFill()
                                        .frame(width: width / CGFloat(model.filmstrip.count), height: 34)
                                        .clipped()
                                }
                            }
                        }
                        .frame(width: width, height: 34)
                        .clipShape(RoundedRectangle(cornerRadius: 6))

                        // 待消除目标时间区间高亮
                        let sRatio = CGFloat(min(1, max(0, model.draftStart / safeDuration)))
                        let eRatio = CGFloat(min(1, max(sRatio, model.draftEnd / safeDuration)))
                        let highlightColor: Color = model.exceedsMaxDuration ? .red : .teal
                        Rectangle()
                            .fill(highlightColor.opacity(0.28))
                            .overlay(Rectangle().stroke(highlightColor, lineWidth: 1.5))
                            .frame(width: max(4, (eRatio - sRatio) * width), height: 34)
                            .offset(x: sRatio * width)

                        let headX = CGFloat(min(1, max(0, model.position / safeDuration))) * width
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(.white)
                            .shadow(color: .black.opacity(0.6), radius: 2)
                            .frame(width: 3, height: 38)
                            .offset(x: min(max(0, headX - 1.5), width - 3))
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let ratio = min(1, max(0, value.location.x / width))
                                model.scrub(to: Double(ratio) * safeDuration, exact: false)
                            }
                            .onEnded { value in
                                let ratio = min(1, max(0, value.location.x / width))
                                model.scrub(to: Double(ratio) * safeDuration, exact: true)
                            }
                    )
                }
                .frame(height: 36)

                Button {
                    model.stepPosition(by: 0.5)
                } label: {
                    Image(systemName: "goforward.5")
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }
            .disabled(model.isProcessing)

            HStack {
                Text("\(model.position, specifier: "%.1f") / \(model.duration, specifier: "%.1f") 秒")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text("切片范围：\(model.draftStart, specifier: "%.1f")s ~ \(model.draftEnd, specifier: "%.1f")s")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(model.exceedsMaxDuration ? Color.red : Color.teal)
            }
        }
    }
}
