import SwiftUI
import AVFoundation

struct ComparisonView: View {
    let source: URL
    let result: VideoResult
    let primarySelection: CGRect
    let onSaveToPhotos: () -> Void
    let isSavingToPhotos: Bool
    let savedToPhotos: Bool

    @State private var mode: CompareMode = .hold
    @State private var splitRatio: CGFloat = 0.5
    @State private var holdingOriginal = false
    @State private var isPlaying = false
    @State private var autoLoop = true
    @State private var elapsed: Double = 0

    @State private var originalPlayer = AVPlayer()
    @State private var repairedPlayer = AVPlayer()
    @State private var timeObserver: Any?
    @State private var endObserver: NSObjectProtocol?
    @Environment(\.dismiss) private var dismiss

    enum CompareMode: String, CaseIterable, Identifiable {
        case hold = "按住对比"
        case split = "卷帘分屏"
        case zoom = "局部放大"
        var id: String { rawValue }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                Picker("对比模式", selection: $mode) {
                    ForEach(CompareMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)

                GeometryReader { proxy in
                    let fitRect = FrameGeometry.aspectFit(
                        content: CGSize(width: result.width, height: result.height),
                        in: proxy.size
                    )
                    let zoomFactor: CGFloat = mode == .zoom ? 2.6 : 1.0
                    let zoomAnchor = UnitPoint(
                        x: min(max(0.1, primarySelection.midX), 0.9),
                        y: min(max(0.1, primarySelection.midY), 0.9)
                    )

                    ZStack {
                        Color.black

                        ZStack {
                            PlayerLayerView(player: repairedPlayer)
                            PlayerLayerView(player: originalPlayer)
                                .opacity(mode == .split ? 1 : (holdingOriginal ? 1 : 0))
                                .mask(alignment: .leading) {
                                    if mode == .split {
                                        Rectangle().frame(width: max(0, fitRect.width * splitRatio))
                                    } else {
                                        Rectangle()
                                    }
                                }
                        }
                        .frame(width: fitRect.width, height: fitRect.height)
                        .scaleEffect(zoomFactor, anchor: zoomAnchor)
                        .clipped()

                        if mode == .split {
                            splitOverlay(fitRect: fitRect, containerSize: proxy.size)
                        } else {
                            // 任意处按住瞬切原视频
                            Color.clear
                                .contentShape(Rectangle())
                                .gesture(
                                    DragGesture(minimumDistance: 0)
                                        .onChanged { _ in holdingOriginal = true }
                                        .onEnded { _ in holdingOriginal = false }
                                )
                        }

                        VStack {
                            HStack {
                                Text(statusBadgeText)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background((holdingOriginal ? Color.orange : Color.teal).opacity(0.88), in: Capsule())
                                Spacer()
                                Text("\(result.width)×\(result.height) · \(result.codec.shortTitle)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.white.opacity(0.85))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.black.opacity(0.55), in: Capsule())
                            }
                            Spacer()
                        }
                        .padding(12)
                        .allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                    .padding(.horizontal)
                }

                VStack(spacing: 8) {
                    Slider(
                        value: Binding(
                            get: { elapsed },
                            set: { newValue in
                                elapsed = newValue
                                seekBoth(to: newValue, playAfter: isPlaying)
                            }
                        ),
                        in: 0...max(0.05, result.clipDuration)
                    )
                    HStack {
                        Text("\(elapsed, specifier: "%.2f")s")
                        Spacer()
                        Text(mode == .split ? "左右拖动白线对比" : "按住画面瞬间切回原视频")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(result.clipDuration, specifier: "%.2f")s")
                    }
                    .font(.caption.monospacedDigit())
                }
                .padding(.horizontal)

                HStack(spacing: 14) {
                    Button {
                        if isPlaying { pauseBoth() } else { playBoth() }
                    } label: {
                        Label(isPlaying ? "暂停" : "播放", systemImage: isPlaying ? "pause.fill" : "play.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)

                    Button {
                        seekBoth(to: 0, playAfter: true)
                    } label: {
                        Label("重播", systemImage: "arrow.counterclockwise")
                    }
                    .buttonStyle(.bordered)

                    Toggle(isOn: $autoLoop) {
                        Image(systemName: "repeat")
                    }
                    .toggleStyle(.button)
                    .accessibilityLabel("循环播放")
                }
                .padding(.horizontal)

                HStack(spacing: 12) {
                    Button {
                        onSaveToPhotos()
                    } label: {
                        if isSavingToPhotos {
                            ProgressView().frame(maxWidth: .infinity)
                        } else {
                            Label(savedToPhotos ? "已存相册" : "保存到相册",
                                  systemImage: savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down")
                                .frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.bordered)
                    .disabled(isSavingToPhotos)

                    ShareLink(item: result.url) {
                        Label("分享导出", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .padding(.horizontal)
                .padding(.bottom, 12)
            }
            .navigationTitle("效果对比")
            .inlineNavigationTitleIfSupported()
            .toolbar {
                ToolbarItem(placement: .platformTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear { setupPlayers() }
            .onDisappear { tearDownPlayers() }
        }
        #if os(macOS)
        .frame(minWidth: 680, minHeight: 540)
        #endif
    }

    private var statusBadgeText: String {
        switch mode {
        case .hold: return holdingOriginal ? "原视频" : "AI 修复后"
        case .split: return "左：原视频  |  右：AI 修复"
        case .zoom: return holdingOriginal ? "2.6× 局部原图" : "2.6× 局部修复"
        }
    }

    @ViewBuilder
    private func splitOverlay(fitRect: CGRect, containerSize: CGSize) -> some View {
        let dividerX = fitRect.minX + fitRect.width * splitRatio
        ZStack {
            Rectangle()
                .fill(.white)
                .frame(width: 2, height: fitRect.height)
                .position(x: dividerX, y: fitRect.midY)
            Circle()
                .fill(.white)
                .frame(width: 28, height: 28)
                .overlay(
                    Image(systemName: "arrow.left.and.right")
                        .font(.caption2.bold())
                        .foregroundStyle(.black)
                )
                .shadow(radius: 4)
                .position(x: dividerX, y: fitRect.midY)
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let localX = value.location.x - fitRect.minX
                    splitRatio = min(0.98, max(0.02, localX / max(1, fitRect.width)))
                }
        )
    }

    private func setupPlayers() {
        let originalItem = AVPlayerItem(url: source)
        originalItem.forwardPlaybackEndTime = CMTime(seconds: result.clipStart + result.clipDuration, preferredTimescale: 60000)
        originalItem.reversePlaybackEndTime = CMTime(seconds: result.clipStart, preferredTimescale: 60000)

        let repairedItem = AVPlayerItem(url: result.url)
        repairedItem.forwardPlaybackEndTime = CMTime(seconds: result.clipDuration, preferredTimescale: 60000)

        originalPlayer.isMuted = true
        originalPlayer.replaceCurrentItem(with: originalItem)
        repairedPlayer.replaceCurrentItem(with: repairedItem)

        timeObserver = repairedPlayer.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 0.03, preferredTimescale: 600),
            queue: .main
        ) { time in
            let current = max(0, min(result.clipDuration, time.seconds))
            if current.isFinite { elapsed = current }
        }

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: repairedItem,
            queue: .main
        ) { _ in
            if autoLoop {
                seekBoth(to: 0, playAfter: true)
            } else {
                isPlaying = false
            }
        }

        seekBoth(to: 0, playAfter: true)
    }

    private func tearDownPlayers() {
        originalPlayer.pause()
        repairedPlayer.pause()
        if let timeObserver {
            repairedPlayer.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        originalPlayer.replaceCurrentItem(with: nil)
        repairedPlayer.replaceCurrentItem(with: nil)
    }

    private func playBoth() {
        if elapsed >= result.clipDuration - 0.04 {
            seekBoth(to: 0, playAfter: true)
            return
        }
        seekBoth(to: elapsed, playAfter: true)
    }

    private func pauseBoth() {
        originalPlayer.pause()
        repairedPlayer.pause()
        isPlaying = false
    }

    private func seekBoth(to offset: Double, playAfter: Bool) {
        originalPlayer.pause()
        repairedPlayer.pause()
        let clamped = max(0, min(max(0, result.clipDuration - 0.02), offset))
        let repairedTarget = CMTime(seconds: clamped, preferredTimescale: 60000)
        let originalTarget = CMTime(seconds: result.clipStart + clamped, preferredTimescale: 60000)

        let group = DispatchGroup()
        group.enter()
        repairedPlayer.seek(to: repairedTarget, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            group.leave()
        }
        group.enter()
        originalPlayer.seek(to: originalTarget, toleranceBefore: .zero, toleranceAfter: .zero) { _ in
            group.leave()
        }
        group.notify(queue: .main) {
            if playAfter {
                repairedPlayer.play()
                originalPlayer.play()
                isPlaying = true
            } else {
                isPlaying = false
            }
        }
    }
}

#if os(macOS)
private struct PlayerLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerContainerNSView {
        let view = PlayerContainerNSView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: PlayerContainerNSView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }
}

private final class PlayerContainerNSView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func makeBackingLayer() -> CALayer { AVPlayerLayer() }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
#else
private struct PlayerLayerView: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerContainerUIView {
        let view = PlayerContainerUIView()
        view.playerLayer.videoGravity = .resizeAspect
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ uiView: PlayerContainerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
    }
}

private final class PlayerContainerUIView: UIView {
    override static var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}
#endif
