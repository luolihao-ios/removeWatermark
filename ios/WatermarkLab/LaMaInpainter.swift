import CoreML
import CoreImage
import CoreVideo
#if canImport(UIKit)
import UIKit
#endif

enum RepairError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

protocol FrameInpainter: AnyObject {
    func repair(_ frame: CIImage, selection: CGRect, size: CGSize) throws -> CIImage
}

extension FrameInpainter {
    func repair(_ frame: CIImage, regions: [WatermarkRegion], size: CGSize,
                options: RepairOptions, frameTime: Double) throws -> (image: CIImage, reusedStatic: Bool) {
        let active = regions.filter { $0.isActive(at: frameTime) && $0.isValid }
        guard !active.isEmpty else { return (frame, false) }
        var current = frame
        for region in active {
            current = try repair(current, selection: region.clampedRect, size: size)
        }
        return (current, false)
    }

    func resetTemporalState() {}
}

/// 会话内复用已编译的 Core ML 模型，收到系统内存警告时自动释放。
final class LaMaModelCache: @unchecked Sendable {
    static let shared = LaMaModelCache()

    private let lock = NSLock()
    private var model: MLModel?
    private var memoryObserver: NSObjectProtocol?

    private init() {
        #if canImport(UIKit)
        memoryObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.clear()
        }
        #endif
    }

    deinit {
        if let memoryObserver { NotificationCenter.default.removeObserver(memoryObserver) }
    }

    var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return model != nil
    }

    func loadModel() throws -> MLModel {
        lock.lock()
        defer { lock.unlock() }
        if let model { return model }
        guard let url = Bundle.main.url(forResource: "LaMa", withExtension: "mlmodelc") else {
            throw RepairError.message("未找到内置 LaMa 模型，请使用包含模型的安装包。")
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        let loaded = try MLModel(contentsOf: url, configuration: configuration)
        let inputs = loaded.modelDescription.inputDescriptionsByName
        guard let image = inputs["image"]?.imageConstraint,
              let mask = inputs["mask"]?.imageConstraint,
              image.pixelsWide == 800, image.pixelsHigh == 800,
              mask.pixelsWide == 800, mask.pixelsHigh == 800,
              loaded.modelDescription.outputDescriptionsByName["output"]?.type == .image else {
            throw RepairError.message("内置模型接口与预期不符，请重新下载固定版本模型。")
        }
        model = loaded
        return loaded
    }

    func clear() {
        lock.lock()
        model = nil
        lock.unlock()
    }
}

/// 只在单个后台任务中使用，串行推理，避免峰值内存随帧数增长。
final class LaMaInpainter: FrameInpainter {
    private let model: MLModel
    private let context: CIContext
    private let imageBuffer: CVPixelBuffer
    private let maskBuffer: CVPixelBuffer
    private let colorSpace: CGColorSpace
    private let side: CGFloat = 800
    private var temporalCache: [String: TemporalEntry] = [:]

    private struct TemporalEntry {
        let referenceSample: [UInt8]
        let patchImage: CGImage
        let patchExtent: CGRect
    }

    init(context: CIContext) throws {
        self.model = try LaMaModelCache.shared.loadModel()
        self.context = context
        self.colorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
        self.imageBuffer = try Self.buffer(width: 800, height: 800, format: kCVPixelFormatType_32BGRA)
        self.maskBuffer = try Self.buffer(width: 800, height: 800, format: kCVPixelFormatType_OneComponent8)
    }

    static func buffer(width: Int, height: Int, format: OSType) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [:],
                                   kCVPixelBufferCGImageCompatibilityKey as String: true]
        let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, format, attrs as CFDictionary, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw RepairError.message("无法分配图像缓冲区（\(status)）。")
        }
        return buffer
    }

    func resetTemporalState() {
        temporalCache.removeAll()
    }

    func repair(_ frame: CIImage, selection: CGRect, size: CGSize) throws -> CIImage {
        let region = WatermarkRegion(rect: selection)
        return try repair(frame, regions: [region], size: size, options: RepairOptions(temporalStabilization: false), frameTime: 0).image
    }

    func repair(_ frame: CIImage, regions: [WatermarkRegion], size: CGSize,
                options: RepairOptions, frameTime: Double) throws -> (image: CIImage, reusedStatic: Bool) {
        let active = regions.filter { $0.isActive(at: frameTime) && $0.isValid }
        guard !active.isEmpty else { return (frame, false) }

        let bounds = CGRect(origin: .zero, size: size)
        let expansion = FrameGeometry.adaptiveMaskExpansion(frameSize: size)
        let expandedRects = active.map {
            FrameGeometry.pixelRect($0.clampedRect, size: size)
                .insetBy(dx: -expansion, dy: -expansion)
                .intersection(bounds)
        }
        let clusters = FrameGeometry.mergedClusterIndices(for: expandedRects, size: size)
        let featherRadius = FrameGeometry.adaptiveFeatherRadius(frameSize: size, strength: options.featherStrength)

        var current = frame
        var anyReused = false

        for (clusterIndex, indices) in clusters.enumerated() {
            let clusterRegions = indices.map { active[$0] }
            let clusterRects = indices.map { expandedRects[$0] }
            let unionMask = clusterRects.reduce(CGRect.null) { $0.union($1) }.intersection(bounds)
            guard unionMask.width >= 1, unionMask.height >= 1 else { continue }

            let canTile = clusterRegions.count == 1 && clusterRegions[0].kind == .rectangle
            let steps: [(mask: CGRect, crop: CGRect)] = canTile
                ? FrameGeometry.tileContextRects(for: unionMask, size: size)
                : [(unionMask, FrameGeometry.contextRect(for: unionMask, size: size))]

            for (tileIndex, step) in steps.enumerated() {
                let cacheKey = "\(clusterIndex)-\(tileIndex)"
                let result = try repairClusterStep(
                    frame: current,
                    regions: clusterRegions,
                    maskBounds: step.mask,
                    crop: step.crop,
                    bounds: bounds,
                    frameSize: size,
                    expansion: expansion,
                    featherRadius: featherRadius,
                    temporalStabilization: options.temporalStabilization,
                    cacheKey: cacheKey
                )
                current = result.image
                if result.reusedStatic { anyReused = true }
            }
        }
        return (current, anyReused)
    }

    private func repairClusterStep(
        frame: CIImage,
        regions: [WatermarkRegion],
        maskBounds: CGRect,
        crop: CGRect,
        bounds: CGRect,
        frameSize: CGSize,
        expansion: CGFloat,
        featherRadius: CGFloat,
        temporalStabilization: Bool,
        cacheKey: String
    ) throws -> (image: CIImage, reusedStatic: Bool) {
        let modelBounds = CGRect(x: 0, y: 0, width: side, height: side)
        let scale = side / crop.width
        let transform = CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let maskCI = buildModelMaskCI(regions: regions, maskBounds: maskBounds, crop: crop,
                                      transform: transform, frameSize: frameSize,
                                      expansion: expansion, modelBounds: modelBounds)

        let inverseTransform = transform.inverted()
        let frameMaskCI = maskCI.transformed(by: inverseTransform).cropped(to: maskBounds)
        let blendMask: CIImage
        if featherRadius > 0.05 {
            blendMask = frameMaskCI
                .composited(over: CIImage(color: .black).cropped(to: bounds))
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: featherRadius])
                .cropped(to: bounds)
        } else {
            blendMask = frameMaskCI
                .composited(over: CIImage(color: .black).cropped(to: bounds))
                .cropped(to: bounds)
        }

        // 仅在启用静态平滑时采样裁切区外围参考纹理，判断背景是否几乎静止。
        var currentSample: [UInt8]? = nil
        var mad: Double = .infinity
        if temporalStabilization {
            let sample = sampleReferenceGrid(frame: frame, crop: crop, maskBounds: maskBounds)
            currentSample = sample
            if let previous = temporalCache[cacheKey], previous.patchExtent == maskBounds {
                mad = meanAbsoluteDifference(sample, previous.referenceSample)
                if mad < 1.2 {
                    let cachedRepaired = CIImage(cgImage: previous.patchImage, options: [.colorSpace: colorSpace])
                        .transformed(by: CGAffineTransform(translationX: maskBounds.minX, y: maskBounds.minY))
                    let blended = cachedRepaired.applyingFilter("CIBlendWithMask", parameters: [
                        kCIInputBackgroundImageKey: frame, kCIInputMaskImageKey: blendMask
                    ]).cropped(to: bounds)
                    return (blended, true)
                }
            }
        }

        let input = frame.clampedToExtent().cropped(to: crop).transformed(by: transform)
        context.render(input, to: imageBuffer, bounds: modelBounds, colorSpace: colorSpace)
        context.render(maskCI, to: maskBuffer, bounds: modelBounds, colorSpace: CGColorSpaceCreateDeviceGray())

        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(pixelBuffer: imageBuffer),
            "mask": MLFeatureValue(pixelBuffer: maskBuffer)
        ])
        let prediction = try model.prediction(from: provider)
        guard let outputBuffer = prediction.featureValue(for: "output")?.imageBufferValue else {
            throw RepairError.message("AI 模型没有返回修复图像。")
        }

        var repaired = CIImage(cvPixelBuffer: outputBuffer, options: [.colorSpace: colorSpace])
            .transformed(by: inverseTransform)

        if temporalStabilization, let previous = temporalCache[cacheKey],
           previous.patchExtent == maskBounds, mad < 5.5 {
            let weight = CGFloat((5.5 - mad) / 5.5 * 0.35)
            let previousCI = CIImage(cgImage: previous.patchImage, options: [.colorSpace: colorSpace])
                .transformed(by: CGAffineTransform(translationX: maskBounds.minX, y: maskBounds.minY))
            repaired = repaired.applyingFilter("CIDissolveTransition", parameters: [
                kCIInputTargetImageKey: previousCI,
                kCIInputTimeKey: weight
            ]).cropped(to: maskBounds)
        }

        if temporalStabilization, let currentSample,
           let patchCG = context.createCGImage(repaired.cropped(to: maskBounds), from: maskBounds, format: .RGBA8, colorSpace: colorSpace) {
            temporalCache[cacheKey] = TemporalEntry(referenceSample: currentSample, patchImage: patchCG, patchExtent: maskBounds)
        }

        let composited = repaired.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: frame, kCIInputMaskImageKey: blendMask
        ]).cropped(to: bounds)
        return (composited, false)
    }

    private func buildModelMaskCI(
        regions: [WatermarkRegion],
        maskBounds: CGRect,
        crop: CGRect,
        transform: CGAffineTransform,
        frameSize: CGSize,
        expansion: CGFloat,
        modelBounds: CGRect
    ) -> CIImage {
        let gray = CGColorSpaceCreateDeviceGray()
        guard let cgContext = CGContext(
            data: nil,
            width: Int(side),
            height: Int(side),
            bitsPerComponent: 8,
            bytesPerRow: Int(side),
            space: gray,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            let localMask = maskBounds.applying(transform).integral.intersection(modelBounds)
            return CIImage(color: .white).cropped(to: localMask)
                .composited(over: CIImage(color: .black).cropped(to: modelBounds))
        }

        cgContext.setFillColor(gray: 0, alpha: 1)
        cgContext.fill(modelBounds)
        cgContext.setFillColor(gray: 1, alpha: 1)
        cgContext.setStrokeColor(gray: 1, alpha: 1)
        cgContext.setLineCap(.round)
        cgContext.setLineJoin(.round)

        let clipRect = maskBounds.applying(transform).intersection(modelBounds)
        cgContext.saveGState()
        cgContext.clip(to: clipRect)

        let shortSide = min(frameSize.width, frameSize.height)
        let scale = side / crop.width

        for region in regions {
            if region.kind == .rectangle || region.brushStrokes.isEmpty {
                let pixel = FrameGeometry.pixelRect(region.clampedRect, size: frameSize)
                    .insetBy(dx: -expansion, dy: -expansion)
                let local = pixel.applying(transform).integral.intersection(modelBounds)
                if !local.isEmpty { cgContext.fill(local) }
            } else {
                for stroke in region.brushStrokes where !stroke.points.isEmpty {
                    let radiusInPixels = stroke.lineWidth * shortSide + expansion * 2
                    cgContext.setLineWidth(max(2, radiusInPixels * scale))
                    let mapped = stroke.points.map { point -> CGPoint in
                        let framePoint = CGPoint(x: point.x * frameSize.width, y: (1 - point.y) * frameSize.height)
                        return framePoint.applying(transform)
                    }
                    if mapped.count == 1 {
                        let d = max(2, radiusInPixels * scale)
                        cgContext.fillEllipse(in: CGRect(x: mapped[0].x - d / 2, y: mapped[0].y - d / 2, width: d, height: d))
                    } else {
                        cgContext.beginPath()
                        cgContext.move(to: mapped[0])
                        for p in mapped.dropFirst() { cgContext.addLine(to: p) }
                        cgContext.strokePath()
                    }
                }
            }
        }
        cgContext.restoreGState()

        guard let maskCG = cgContext.makeImage() else {
            let localMask = maskBounds.applying(transform).integral.intersection(modelBounds)
            return CIImage(color: .white).cropped(to: localMask)
                .composited(over: CIImage(color: .black).cropped(to: modelBounds))
        }
        return CIImage(cgImage: maskCG)
    }

    private func sampleReferenceGrid(frame: CIImage, crop: CGRect, maskBounds: CGRect) -> [UInt8] {
        let gridSide = 16
        var rgba = [UInt8](repeating: 0, count: gridSide * gridSide * 4)
        let scaleX = CGFloat(gridSide) / max(1, crop.width)
        let scaleY = CGFloat(gridSide) / max(1, crop.height)
        let downsampled = frame.clampedToExtent().cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
                .concatenating(CGAffineTransform(scaleX: scaleX, y: scaleY)))
        context.render(downsampled, toBitmap: &rgba, rowBytes: gridSide * 4,
                       bounds: CGRect(x: 0, y: 0, width: gridSide, height: gridSide),
                       format: .RGBA8, colorSpace: colorSpace)
        // 把掩码覆盖区域清零，只比较水印外围背景变化。
        let minGX = max(0, min(gridSide - 1, Int(floor((maskBounds.minX - crop.minX) * scaleX))))
        let maxGX = max(0, min(gridSide - 1, Int(ceil((maskBounds.maxX - crop.minX) * scaleX))))
        let minGY = max(0, min(gridSide - 1, Int(floor((maskBounds.minY - crop.minY) * scaleY))))
        let maxGY = max(0, min(gridSide - 1, Int(ceil((maskBounds.maxY - crop.minY) * scaleY))))
        if minGY <= maxGY && minGX <= maxGX {
            for gy in minGY...maxGY {
                for gx in minGX...maxGX {
                    let idx = (gy * gridSide + gx) * 4
                    rgba[idx] = 0
                    rgba[idx + 1] = 0
                    rgba[idx + 2] = 0
                    rgba[idx + 3] = 0
                }
            }
        }
        return rgba
    }

    private func meanAbsoluteDifference(_ lhs: [UInt8], _ rhs: [UInt8]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return .infinity }
        var sum = 0
        var activeCount = 0
        var index = 0
        while index + 3 < lhs.count {
            if lhs[index + 3] == 0 && rhs[index + 3] == 0 {
                index += 4
                continue
            }
            sum += abs(Int(lhs[index]) - Int(rhs[index]))
            sum += abs(Int(lhs[index + 1]) - Int(rhs[index + 1]))
            sum += abs(Int(lhs[index + 2]) - Int(rhs[index + 2]))
            activeCount += 3
            index += 4
        }
        guard activeCount > 0 else { return .infinity }
        return Double(sum) / Double(activeCount)
    }

    /// 供主界面进行单帧即时效果试修，结果可直接覆盖在预览画布上对比。
    static func repairSingleFrame(cgImage: CGImage, regions: [WatermarkRegion],
                                  options: RepairOptions, at time: Double) throws -> (image: PlatformImage, elapsedMS: Double) {
        let context = CIContext(options: [.cacheIntermediates: false])
        let inpainter = try LaMaInpainter(context: context)
        let size = CGSize(width: cgImage.width, height: cgImage.height)
        let input = CIImage(cgImage: cgImage)
        var previewOptions = options
        previewOptions.temporalStabilization = false
        let started = Date()
        let output = try inpainter.repair(input, regions: regions, size: size, options: previewOptions, frameTime: time).image
        let elapsedMS = Date().timeIntervalSince(started) * 1000
        let colorSpace = CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpaceCreateDeviceRGB()
        guard let rendered = context.createCGImage(output, from: CGRect(origin: .zero, size: size),
                                                   format: .RGBA8, colorSpace: colorSpace) else {
            throw RepairError.message("单帧预览渲染失败。")
        }
        return (PlatformImage.fromCGImage(rendered), elapsedMS)
    }
}
