import SwiftUI
import AVKit
import AuthenticationServices

struct SettingsSheet: View {
    @ObservedObject var model: VideoEditorModel
    @State private var confirmDeleteAccount = false
    @State private var confirmSignOut = false
    @State private var showAccountAuth = false
    @AppStorage("watermarklab.appearance") private var appearanceRaw: String = AppAppearanceMode.system.rawValue
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section(L10n.tr("settings.account.section")) {
                    if model.wallet?.isSignedInAccount == true {
                        HStack(spacing: 12) {
                            Image(systemName: model.wallet?.appleLinked == true ? "apple.logo" : "envelope.circle.fill")
                                .font(.title2)
                                .foregroundStyle(.teal)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.wallet?.email ?? L10n.tr("settings.account.linked"))
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                Text(L10n.fmt("common.credits_unit", model.wallet?.creditsBalance ?? 0))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Label(L10n.tr("settings.account.synced"), systemImage: "checkmark.seal.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.teal)
                        }
                        .padding(.vertical, 2)

                        Button(L10n.tr("settings.sign_out")) {
                            confirmSignOut = true
                        }
                    } else {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(L10n.tr("settings.guest.title"))
                                    .font(.subheadline.weight(.semibold))
                                Text(L10n.tr("settings.account.hint"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button {
                            showAccountAuth = true
                        } label: {
                            Label(L10n.tr("settings.signin_cta"), systemImage: "person.badge.key.fill")
                                .font(.subheadline.weight(.semibold))
                        }
                    }

                    Button(L10n.tr("paywall.restore")) {
                        Task { await model.restorePurchases() }
                    }
                }

                Section(L10n.tr("settings.appearance.section")) {
                    Picker(L10n.tr("settings.appearance.section"), selection: $appearanceRaw) {
                        ForEach(AppAppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.segmented)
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

                Section(L10n.tr("settings.privacy.section")) {
                    HStack {
                        Text(L10n.tr("settings.storage.used"))
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: model.storageBytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                    }

                    if let privacyURL = URL(string: model.privacyPolicyURLString) {
                        Link(L10n.tr("paywall.privacy"), destination: privacyURL)
                    }
                    if let termsURL = URL(string: model.termsOfServiceURLString) {
                        Link(L10n.tr("paywall.terms"), destination: termsURL)
                    }

                    Button(L10n.tr("settings.delete_account"), role: .destructive) {
                        confirmDeleteAccount = true
                    }
                }

                Section {
                    HStack {
                        Spacer()
                        Text("CleanFrame · v0.4.2")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                }
                .listRowBackground(Color.clear)
            }
            .navigationTitle(L10n.tr("settings.title"))
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button(L10n.tr("common.done")) { dismiss() }
                }
            }
            .sheet(isPresented: $showAccountAuth) {
                AccountAuthSheet(model: model)
            }
            .confirmationDialog(
                L10n.tr("settings.sign_out_confirm"),
                isPresented: $confirmSignOut,
                titleVisibility: .visible
            ) {
                Button(L10n.tr("settings.sign_out"), role: .destructive) {
                    Task { await model.signOutToGuest() }
                }
                Button(L10n.tr("common.cancel"), role: .cancel) {}
            }
            .confirmationDialog(
                L10n.tr("settings.delete_confirm"),
                isPresented: $confirmDeleteAccount,
                titleVisibility: .visible
            ) {
                Button(L10n.tr("settings.delete_confirm_btn"), role: .destructive) {
                    Task { await model.deleteCloudAccount() }
                }
                Button(L10n.tr("common.cancel"), role: .cancel) {}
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
                        L10n.tr("history.empty.title"),
                        systemImage: "film.stack",
                        description: Text(L10n.tr("history.empty.desc"))
                    )
                } else {
                    List {
                        Section {
                            HStack {
                                Label(L10n.tr("history.total_used"), systemImage: "internaldrive")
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
            .navigationTitle(L10n.tr("history.title"))
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformLeading) {
                    if !model.history.isEmpty || model.storageBytes > 0 {
                        Button(L10n.tr("history.clear_all"), role: .destructive) {
                            confirmClearAll = true
                        }
                    }
                }
                ToolbarItem(placement: .platformTrailing) {
                    Button(L10n.tr("common.done")) { dismiss() }
                }
            }
            .onAppear {
                Task { await model.refreshHistory() }
            }
            .confirmationDialog(L10n.tr("history.clear_confirm"), isPresented: $confirmClearAll, titleVisibility: .visible) {
                Button(L10n.tr("history.clear_confirm_btn"), role: .destructive) {
                    model.clearAllHistory()
                }
                Button(L10n.tr("common.cancel"), role: .cancel) {}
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
                Text("\(model.position, specifier: "%.1f") / \(model.duration, specifier: "%.1f")s")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer()
                Text(model.isExceedingLimit ? L10n.tr("video.scrubber.trimmed") : L10n.tr("video.scrubber.full"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(model.isExceedingLimit ? Color.orange : Color.teal)
            }
        }
    }
}
