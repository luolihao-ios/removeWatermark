import SwiftUI
import AVKit

struct SettingsSheet: View {
    @ObservedObject var model: VideoEditorModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("修复参数") {
                    Picker("样片时长", selection: $model.options.previewDuration) {
                        Text("1 秒").tag(1.0)
                        Text("3 秒").tag(3.0)
                        Text("5 秒").tag(5.0)
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("边缘羽化强度")
                            Spacer()
                            Text("\(model.options.featherStrength, specifier: "%.1f")×")
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        Slider(value: $model.options.featherStrength, in: 0.0...2.0, step: 0.1)
                        Text("适当增大可减轻补丁边缘接缝，过大会使边缘轻微模糊。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Toggle("静态背景抗闪烁优化", isOn: $model.options.temporalStabilization)
                    Text("自动检测水印周围是否静止，对静态背景复用或平滑相邻帧补丁，减轻逐帧高频闪烁并提速。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("导出格式") {
                    Picker("视频编码", selection: $model.options.codec) {
                        ForEach(ExportCodec.allCases) { codec in
                            Text(codec.title).tag(codec)
                        }
                    }
                    Picker("输出画质", selection: $model.options.quality) {
                        ForEach(ExportQuality.allCases) { quality in
                            Text(quality.title).tag(quality)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("HDR 素材会自动转换为 SDR BT.709，多声道音频自动下混为立体声 AAC。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("本地 AI 模型与存储") {
                    HStack {
                        Text("LaMa 模型缓存")
                        Spacer()
                        Text(LaMaModelCache.shared.isLoaded ? "已常驻内存" : "未加载")
                            .foregroundStyle(.secondary)
                    }
                    if LaMaModelCache.shared.isLoaded {
                        Button("释放模型内存缓存") {
                            model.releaseModelCache()
                        }
                    }
                    HStack {
                        Text("本地结果与日志占用")
                        Spacer()
                        Text(ByteCountFormatter.string(fromByteCount: model.storageBytes, countStyle: .file))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("修复设置")
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 480, minHeight: 420)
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
                        description: Text("修复后的视频会保存在本地“处理结果”文件夹中，可随时回看、存相册或清理。")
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
        VStack(spacing: 6) {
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
                        // 胶片缩略图条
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

                        // 自定义导出区间高亮
                        if model.useCustomRange {
                            let sRatio = CGFloat(min(1, max(0, model.exportStart / safeDuration)))
                            let eRatio = CGFloat(min(1, max(sRatio, model.exportEnd / safeDuration)))
                            Rectangle()
                                .fill(.teal.opacity(0.28))
                                .overlay(Rectangle().stroke(.teal, lineWidth: 1.5))
                                .frame(width: max(4, (eRatio - sRatio) * width), height: 34)
                                .offset(x: sRatio * width)
                        }

                        // 选中区域生效时间段高亮条（底部细条）
                        if let region = model.selectedRegion, region.startTime != nil || region.endTime != nil {
                            let rs = CGFloat(min(1, max(0, (region.startTime ?? 0) / safeDuration)))
                            let re = CGFloat(min(1, max(rs, (region.endTime ?? safeDuration) / safeDuration)))
                            Rectangle()
                                .fill(.orange)
                                .frame(width: max(4, (re - rs) * width), height: 3)
                                .offset(x: rs * width, y: 15.5)
                        }

                        // 播放指针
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
                if let region = model.selectedRegion {
                    let sText = region.startTime.map { String(format: "%.1fs", $0) } ?? "0.0s"
                    let eText = region.endTime.map { String(format: "%.1fs", $0) } ?? "结尾"
                    Text("选区生效：\(sText) ~ \(eText)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle((region.startTime == nil && region.endTime == nil) ? Color.secondary : Color.orange)
                }
            }
        }
    }
}
