import Foundation
import CoreGraphics

enum FrameGeometry {
    static func aspectFit(content: CGSize, in container: CGSize) -> CGRect {
        guard content.width > 0, content.height > 0 else { return .zero }
        let scale = min(container.width / content.width, container.height / content.height)
        let size = CGSize(width: content.width * scale, height: content.height * scale)
        return CGRect(x: (container.width - size.width) / 2,
                      y: (container.height - size.height) / 2, width: size.width, height: size.height)
    }

    /// 界面坐标以左上为原点，归一化存储，避免预览尺寸影响选择区域。
    static func selection(from start: CGPoint, to end: CGPoint, in size: CGSize) -> CGRect {
        guard size.width > 0, size.height > 0 else { return .zero }
        let x1 = min(1, max(0, start.x / size.width))
        let x2 = min(1, max(0, end.x / size.width))
        let y1 = min(1, max(0, start.y / size.height))
        let y2 = min(1, max(0, end.y / size.height))
        return CGRect(x: min(x1, x2), y: min(y1, y2), width: abs(x2 - x1), height: abs(y2 - y1))
    }

    /// Core Image 的像素坐标以左下为原点。
    static func pixelRect(_ selection: CGRect, size: CGSize) -> CGRect {
        CGRect(x: selection.minX * size.width, y: (1 - selection.maxY) * size.height,
               width: selection.width * size.width, height: selection.height * size.height)
    }

    static func contextRect(for mask: CGRect, size: CGSize) -> CGRect {
        let side = ceil(max(64, max(mask.width, mask.height) * 2.5))
        func origin(_ center: CGFloat, _ dimension: CGFloat) -> CGFloat {
            dimension >= side ? min(max(0, center - side / 2), dimension - side) : (dimension - side) / 2
        }
        return CGRect(x: floor(origin(mask.midX, size.width)), y: floor(origin(mask.midY, size.height)),
                      width: side, height: side)
    }

    static func uprightTransform(naturalSize: CGSize, preferred: CGAffineTransform) -> CGAffineTransform {
        // AVFoundation 轨道矩阵使用左上坐标；Core Image 使用左下坐标。
        // 共轭翻转改变 b/c 的符号；平移在归一化 extent 时统一处理。
        let ci = CGAffineTransform(a: preferred.a, b: -preferred.b, c: -preferred.c,
                                  d: preferred.d, tx: 0, ty: 0)
        let extent = CGRect(origin: .zero, size: naturalSize).applying(ci)
        return ci.concatenating(CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
    }
}
