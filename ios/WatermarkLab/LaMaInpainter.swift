import CoreML
import CoreImage
import CoreVideo

enum RepairError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        switch self { case .message(let text): return text }
    }
}

protocol FrameInpainter: AnyObject {
    func repair(_ frame: CIImage, selection: CGRect, size: CGSize) throws -> CIImage
}

/// 只在单个后台任务中使用，串行推理，避免峰值内存随帧数增长。
final class LaMaInpainter: FrameInpainter {
    private let model: MLModel
    private let context: CIContext
    private let imageBuffer: CVPixelBuffer
    private let maskBuffer: CVPixelBuffer
    private let side: CGFloat = 800

    init(context: CIContext) throws {
        guard let url = Bundle.main.url(forResource: "LaMa", withExtension: "mlmodelc") else {
            throw RepairError.message("未找到内置 LaMa 模型，请使用包含模型的安装包。")
        }
        let configuration = MLModelConfiguration()
        configuration.computeUnits = .all
        model = try MLModel(contentsOf: url, configuration: configuration)
        self.context = context
        let inputs = model.modelDescription.inputDescriptionsByName
        guard let image = inputs["image"]?.imageConstraint,
              let mask = inputs["mask"]?.imageConstraint,
              image.pixelsWide == 800, image.pixelsHigh == 800,
              mask.pixelsWide == 800, mask.pixelsHigh == 800,
              model.modelDescription.outputDescriptionsByName["output"]?.type == .image else {
            throw RepairError.message("内置模型接口与预期不符，请重新下载固定版本模型。")
        }
        imageBuffer = try Self.buffer(width: 800, height: 800, format: kCVPixelFormatType_32BGRA)
        maskBuffer = try Self.buffer(width: 800, height: 800, format: kCVPixelFormatType_OneComponent8)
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

    func repair(_ frame: CIImage, selection: CGRect, size: CGSize) throws -> CIImage {
        let bounds = CGRect(origin: .zero, size: size)
        let maskRect = FrameGeometry.pixelRect(selection, size: size).insetBy(dx: -2, dy: -2).intersection(bounds)
        let crop = FrameGeometry.contextRect(for: maskRect, size: size)
        let scale = side / crop.width
        let transform = CGAffineTransform(translationX: -crop.minX, y: -crop.minY)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let input = frame.clampedToExtent().cropped(to: crop).transformed(by: transform)
        let modelBounds = CGRect(x: 0, y: 0, width: side, height: side)
        context.render(input, to: imageBuffer, bounds: modelBounds, colorSpace: CGColorSpaceCreateDeviceRGB())

        let localMask = maskRect.applying(transform).integral.intersection(modelBounds)
        let mask = CIImage(color: .white).cropped(to: localMask)
            .composited(over: CIImage(color: .black).cropped(to: modelBounds))
        context.render(mask, to: maskBuffer, bounds: modelBounds, colorSpace: CGColorSpaceCreateDeviceGray())
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            "image": MLFeatureValue(pixelBuffer: imageBuffer),
            "mask": MLFeatureValue(pixelBuffer: maskBuffer)
        ])
        let result = try model.prediction(from: provider)
        guard let output = result.featureValue(for: "output")?.imageBufferValue else {
            throw RepairError.message("AI 模型没有返回修复图像。")
        }
        let repaired = CIImage(cvPixelBuffer: output).transformed(by: transform.inverted())
        let blendMask = CIImage(color: .white).cropped(to: maskRect)
            .composited(over: CIImage(color: .black).cropped(to: bounds))
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.0]).cropped(to: bounds)
        return repaired.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: frame, kCIInputMaskImageKey: blendMask
        ]).cropped(to: bounds)
    }
}
