import SwiftUI

struct WatermarkCanvasView: View {
    let image: PlatformImage
    let previewedImage: PlatformImage?
    let previewMS: Double?
    let videoSize: CGSize
    let currentTime: Double
    @Binding var regions: [WatermarkRegion]
    @Binding var selectedRegionID: UUID?
    let toolMode: RegionKind
    let brushSize: CGFloat
    let isInteractive: Bool
    let onClearPreview: () -> Void

    @State private var zoomScale: CGFloat = 1.0
    @State private var committedZoom: CGFloat = 1.0
    @State private var panOffset: CGSize = .zero
    @State private var committedPan: CGSize = .zero

    @State private var dragBaseRect: CGRect?
    @State private var activeStrokePoints: [CGPoint] = []
    @State private var loupeNormalizedPoint: CGPoint?
    @State private var showingOriginalDuringPreview = false

    private enum HandleKind: CaseIterable {
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

        var unitAnchor: CGPoint {
            switch self {
            case .topLeft: return CGPoint(x: 0, y: 0)
            case .top: return CGPoint(x: 0.5, y: 0)
            case .topRight: return CGPoint(x: 1, y: 0)
            case .right: return CGPoint(x: 1, y: 0.5)
            case .bottomRight: return CGPoint(x: 1, y: 1)
            case .bottom: return CGPoint(x: 0.5, y: 1)
            case .bottomLeft: return CGPoint(x: 0, y: 1)
            case .left: return CGPoint(x: 0, y: 0.5)
            }
        }
    }

    private var activeIndex: Int? {
        if let selectedRegionID, let idx = regions.firstIndex(where: { $0.id == selectedRegionID }) {
            return idx
        }
        return regions.isEmpty ? nil : 0
    }

    var body: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size
            let displayImage = (previewedImage != nil && !showingOriginalDuringPreview) ? previewedImage! : image
            let fitRect = FrameGeometry.aspectFit(content: image.size, in: containerSize)

            ZStack(alignment: .topLeading) {
                Color.black

                ZStack(alignment: .topLeading) {
                    Image(platformImage: displayImage)
                        .resizable()
                        .frame(width: fitRect.width, height: fitRect.height)
                        .contentShape(Rectangle())
                        .gesture(canvasBackgroundGesture(in: fitRect.size))

                    if previewedImage == nil {
                        regionsOverlay(in: fitRect.size)
                    }
                }
                .frame(width: fitRect.width, height: fitRect.height)
                .offset(x: fitRect.minX, y: fitRect.minY)
                .scaleEffect(zoomScale, anchor: .center)
                .offset(panOffset)
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            zoomScale = min(4.0, max(1.0, committedZoom * value))
                        }
                        .onEnded { _ in
                            committedZoom = zoomScale
                            if zoomScale <= 1.02 {
                                withAnimation(.easeOut(duration: 0.18)) {
                                    zoomScale = 1.0
                                    committedZoom = 1.0
                                    panOffset = .zero
                                    committedPan = .zero
                                }
                            }
                        }
                )

                // 放大镜（拖动角点或涂抹时浮现在顶部）
                if let loupePoint = loupeNormalizedPoint, previewedImage == nil {
                    loupeView(at: loupePoint, sourceImage: image)
                        .position(
                            x: min(max(64, fitRect.minX + loupePoint.x * fitRect.width), max(64, containerSize.width - 64)),
                            y: max(62, fitRect.minY + loupePoint.y * fitRect.height - 86)
                        )
                        .allowsHitTesting(false)
                }

                // 顶部信息与操作浮层
                overlayHeader(containerSize: containerSize)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16))
        }
        .accessibilityLabel("视频预览画布，可框选、微调或涂抹水印区域")
    }

    @ViewBuilder
    private func overlayHeader(containerSize: CGSize) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if let previewMS, previewedImage != nil {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                        Text(showingOriginalDuringPreview ? "原图对比中" : "单帧试修 · \(Int(round(previewMS))) ms")
                            .monospacedDigit()
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(.ultraThinMaterial, in: Capsule())

                    Text("按住画面看原图")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.teal.opacity(0.85), in: Capsule())
                        .gesture(
                            DragGesture(minimumDistance: 0)
                                .onChanged { _ in showingOriginalDuringPreview = true }
                                .onEnded { _ in showingOriginalDuringPreview = false }
                        )

                    Spacer()

                    Button {
                        onClearPreview()
                    } label: {
                        Label("返回编辑", systemImage: "xmark.circle.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.ultraThinMaterial, in: Capsule())
                    }
                } else {
                    if let idx = activeIndex {
                        let region = regions[idx]
                        let pxW = Int(round(region.clampedRect.width * max(1, videoSize.width)))
                        let pxH = Int(round(region.clampedRect.height * max(1, videoSize.height)))
                        HStack(spacing: 6) {
                            Text("区域 \(idx + 1)")
                                .fontWeight(.semibold)
                            Text("\(pxW)×\(pxH) px")
                                .monospacedDigit()
                            if !region.isActive(at: currentTime) {
                                Text("当前时刻未生效")
                                    .foregroundStyle(.orange)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.62), in: Capsule())
                    }

                    Spacer()

                    if zoomScale > 1.05 {
                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                zoomScale = 1.0
                                committedZoom = 1.0
                                panOffset = .zero
                                committedPan = .zero
                            }
                        } label: {
                            Text("\(zoomScale, specifier: "%.1f")× 复位")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(.ultraThinMaterial, in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(10)
    }

    @ViewBuilder
    private func regionsOverlay(in size: CGSize) -> some View {
        ForEach(Array(regions.enumerated()), id: \.element.id) { index, region in
            let isSelected = index == activeIndex
            let isActiveNow = region.isActive(at: currentTime)
            let box = CGRect(
                x: region.rect.minX * size.width,
                y: region.rect.minY * size.height,
                width: region.rect.width * size.width,
                height: region.rect.height * size.height
            )

            // 画笔笔迹显示
            if region.kind == .brush {
                brushPathsView(region: region, activePoints: isSelected ? activeStrokePoints : [],
                               in: size, isSelected: isSelected, isActiveNow: isActiveNow)
                    .allowsHitTesting(false)
            }

            if region.rect.width > 0.002 && region.rect.height > 0.002 {
                let borderColor: Color = !isActiveNow ? .orange : (isSelected ? .teal : .white.opacity(0.75))
                ZStack(alignment: .topLeading) {
                    Rectangle()
                        .fill(region.kind == .rectangle ? borderColor.opacity(isSelected ? 0.22 : 0.1) : .clear)
                        .overlay(
                            Rectangle()
                                .stroke(
                                    borderColor,
                                    style: StrokeStyle(
                                        lineWidth: (isSelected ? 2 : 1.5) / zoomScale,
                                        dash: isSelected && region.kind == .rectangle ? [] : [5, 4]
                                    )
                                )
                        )
                        .frame(width: max(8, box.width), height: max(8, box.height))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            guard isInteractive else { return }
                            selectedRegionID = region.id
                        }
                        .gesture(moveRegionGesture(index: index, isSelected: isSelected, in: size))

                    Text("\(index + 1)")
                        .font(.caption2.bold())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(borderColor, in: RoundedRectangle(cornerRadius: 4))
                        .offset(x: 4, y: 4)
                        .allowsHitTesting(false)
                }
                .offset(x: box.minX, y: box.minY)
                .allowsHitTesting(isInteractive && (toolMode == .rectangle || !isSelected))

                // 8 个可拖动手柄（仅选中且矩形模式下显示）
                if isInteractive && isSelected && toolMode == .rectangle {
                    ForEach(HandleKind.allCases, id: \.self) { handle in
                        let hx = box.minX + handle.unitAnchor.x * box.width
                        let hy = box.minY + handle.unitAnchor.y * box.height
                        Circle()
                            .fill(.white)
                            .overlay(Circle().stroke(.teal, lineWidth: 2 / zoomScale))
                            .frame(width: 13 / zoomScale, height: 13 / zoomScale)
                            .frame(width: 30 / zoomScale, height: 30 / zoomScale)
                            .contentShape(Rectangle())
                            .position(x: hx, y: hy)
                            .gesture(resizeHandleGesture(index: index, handle: handle, in: size))
                    }
                }
            }
        }
    }

    private func brushPathsView(region: WatermarkRegion, activePoints: [CGPoint],
                                in size: CGSize, isSelected: Bool, isActiveNow: Bool) -> some View {
        let shortSide = min(size.width, size.height)
        let color: Color = !isActiveNow ? .orange.opacity(0.45) : (isSelected ? .teal.opacity(0.55) : .white.opacity(0.4))
        return ZStack {
            ForEach(region.brushStrokes) { stroke in
                strokePath(points: stroke.points, in: size)
                    .stroke(color, style: StrokeStyle(lineWidth: max(4, stroke.lineWidth * shortSide), lineCap: .round, lineJoin: .round))
            }
            if !activePoints.isEmpty {
                strokePath(points: activePoints, in: size)
                    .stroke(Color.teal.opacity(0.65),
                            style: StrokeStyle(lineWidth: max(4, brushSize * shortSide), lineCap: .round, lineJoin: .round))
            }
        }
    }

    private func strokePath(points: [CGPoint], in size: CGSize) -> Path {
        var path = Path()
        guard let first = points.first else { return path }
        let p0 = CGPoint(x: first.x * size.width, y: first.y * size.height)
        path.move(to: p0)
        if points.count == 1 {
            path.addLine(to: CGPoint(x: p0.x + 0.5, y: p0.y + 0.5))
        } else {
            for p in points.dropFirst() {
                path.addLine(to: CGPoint(x: p.x * size.width, y: p.y * size.height))
            }
        }
        return path
    }

    private func canvasBackgroundGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: toolMode == .brush ? 0 : 4)
            .onChanged { value in
                if previewedImage != nil {
                    showingOriginalDuringPreview = true
                    return
                }
                guard isInteractive else { return }
                if toolMode == .brush, let idx = activeIndex {
                    let pt = CGPoint(
                        x: min(1, max(0, value.location.x / max(1, size.width))),
                        y: min(1, max(0, value.location.y / max(1, size.height)))
                    )
                    if activeStrokePoints.isEmpty {
                        regions[idx].kind = .brush
                    }
                    activeStrokePoints.append(pt)
                    loupeNormalizedPoint = pt
                } else if zoomScale > 1.02 {
                    panOffset = CGSize(
                        width: committedPan.width + value.translation.width,
                        height: committedPan.height + value.translation.height
                    )
                }
            }
            .onEnded { _ in
                if previewedImage != nil {
                    showingOriginalDuringPreview = false
                    return
                }
                if toolMode == .brush, let idx = activeIndex, !activeStrokePoints.isEmpty {
                    let stroke = BrushStroke(points: activeStrokePoints, lineWidth: brushSize)
                    regions[idx].kind = .brush
                    regions[idx].brushStrokes.append(stroke)
                    regions[idx].updateBoundsFromBrushStrokes()
                    activeStrokePoints = []
                    loupeNormalizedPoint = nil
                } else if zoomScale > 1.02 {
                    committedPan = panOffset
                }
            }
    }

    private func moveRegionGesture(index: Int, isSelected: Bool, in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                guard isInteractive, isSelected, toolMode == .rectangle,
                      index < regions.count, size.width > 0, size.height > 0 else { return }
                if dragBaseRect == nil { dragBaseRect = regions[index].rect }
                guard let base = dragBaseRect else { return }
                let dx = value.translation.width / size.width
                let dy = value.translation.height / size.height
                let nx = min(max(0, base.minX + dx), 1 - base.width)
                let ny = min(max(0, base.minY + dy), 1 - base.height)
                regions[index].rect = CGRect(x: nx, y: ny, width: base.width, height: base.height)
            }
            .onEnded { _ in
                dragBaseRect = nil
            }
    }

    private func resizeHandleGesture(index: Int, handle: HandleKind, in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard index < regions.count, size.width > 0, size.height > 0 else { return }
                if dragBaseRect == nil { dragBaseRect = regions[index].rect }
                guard let base = dragBaseRect else { return }
                let minSize: CGFloat = 0.025
                let dx = value.translation.width / size.width
                let dy = value.translation.height / size.height

                var minX = base.minX
                var maxX = base.maxX
                var minY = base.minY
                var maxY = base.maxY

                switch handle {
                case .topLeft:
                    minX = min(maxX - minSize, max(0, base.minX + dx))
                    minY = min(maxY - minSize, max(0, base.minY + dy))
                case .top:
                    minY = min(maxY - minSize, max(0, base.minY + dy))
                case .topRight:
                    maxX = max(minX + minSize, min(1, base.maxX + dx))
                    minY = min(maxY - minSize, max(0, base.minY + dy))
                case .right:
                    maxX = max(minX + minSize, min(1, base.maxX + dx))
                case .bottomRight:
                    maxX = max(minX + minSize, min(1, base.maxX + dx))
                    maxY = max(minY + minSize, min(1, base.maxY + dy))
                case .bottom:
                    maxY = max(minY + minSize, min(1, base.maxY + dy))
                case .bottomLeft:
                    minX = min(maxX - minSize, max(0, base.minX + dx))
                    maxY = max(minY + minSize, min(1, base.maxY + dy))
                case .left:
                    minX = min(maxX - minSize, max(0, base.minX + dx))
                }

                let updated = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
                regions[index].rect = updated
                loupeNormalizedPoint = CGPoint(
                    x: updated.minX + handle.unitAnchor.x * updated.width,
                    y: updated.minY + handle.unitAnchor.y * updated.height
                )
            }
            .onEnded { _ in
                dragBaseRect = nil
                loupeNormalizedPoint = nil
            }
    }

    @ViewBuilder
    private func loupeView(at normalized: CGPoint, sourceImage: PlatformImage) -> some View {
        let diameter: CGFloat = 104
        let cropFraction: CGFloat = 0.14
        let cg = sourceImage.platformCGImage
        let cropped: PlatformImage? = {
            guard let cg else { return nil }
            let w = CGFloat(cg.width)
            let h = CGFloat(cg.height)
            let side = min(w, h) * cropFraction
            let cx = min(max(side / 2, normalized.x * w), max(side / 2, w - side / 2))
            let cy = min(max(side / 2, normalized.y * h), max(side / 2, h - side / 2))
            let cropRect = CGRect(x: cx - side / 2, y: cy - side / 2, width: side, height: side).integral
            guard let sub = cg.cropping(to: cropRect) else { return nil }
            return PlatformImage.fromCGImage(sub)
        }()

        ZStack {
            if let cropped {
                Image(platformImage: cropped)
                    .resizable()
                    .interpolation(.none)
                    .frame(width: diameter, height: diameter)
            } else {
                Color.black.frame(width: diameter, height: diameter)
            }
            Path { path in
                path.move(to: CGPoint(x: diameter / 2, y: 0))
                path.addLine(to: CGPoint(x: diameter / 2, y: diameter))
                path.move(to: CGPoint(x: 0, y: diameter / 2))
                path.addLine(to: CGPoint(x: diameter, y: diameter / 2))
            }
            .stroke(.teal.opacity(0.9), lineWidth: 1)
        }
        .frame(width: diameter, height: diameter)
        .clipShape(Circle())
        .overlay(Circle().stroke(.white, lineWidth: 2.5))
        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
    }
}
