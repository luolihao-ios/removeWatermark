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

    /// 将归一化矩形安全钳制到 [0, 1] 范围内，避免拖拽或浮点误差越界。
    static func clampNormalized(_ rect: CGRect, minSize: CGFloat = 0.01) -> CGRect {
        let minX = min(1, max(0, rect.minX))
        let minY = min(1, max(0, rect.minY))
        let maxX = min(1, max(0, rect.maxX))
        let maxY = min(1, max(0, rect.maxY))
        var width = max(0, maxX - minX)
        var height = max(0, maxY - minY)
        var x = minX
        var y = minY
        if minSize > 0 {
            let targetW = min(1, max(minSize, width))
            let targetH = min(1, max(minSize, height))
            if x + targetW > 1 { x = max(0, 1 - targetW) }
            if y + targetH > 1 { y = max(0, 1 - targetH) }
            width = targetW
            height = targetH
        }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    static func adaptiveMaskExpansion(frameSize: CGSize) -> CGFloat {
        let shortSide = min(frameSize.width, frameSize.height)
        return max(2, min(10, round(shortSide / 360)))
    }

    static func adaptiveFeatherRadius(frameSize: CGSize, strength: Double) -> CGFloat {
        let shortSide = min(frameSize.width, frameSize.height)
        let base = max(1.0, min(6.0, shortSide / 720.0))
        return CGFloat(max(0, min(2.0, strength))) * base
    }

    /// 相近区域合并到同一次上下文推理，远距离区域拆开以保留高局部分辨率。
    static func mergedClusterIndices(for rects: [CGRect], size: CGSize) -> [[Int]] {
        guard rects.count > 1 else { return rects.isEmpty ? [] : [[0]] }
        let shortSide = max(1, min(size.width, size.height))
        var clusters: [[Int]] = rects.indices.map { [$0] }
        var changed = true
        while changed {
            changed = false
            outer: for i in 0..<clusters.count {
                for j in (i + 1)..<clusters.count {
                    let unionA = clusters[i].map { rects[$0] }.reduce(CGRect.null) { $0.union($1) }
                    let unionB = clusters[j].map { rects[$0] }.reduce(CGRect.null) { $0.union($1) }
                    let combined = unionA.union(unionB)
                    let side = max(combined.width, combined.height) * 2.5
                    let overlaps = unionA.insetBy(dx: -24, dy: -24).intersects(unionB.insetBy(dx: -24, dy: -24))
                    let compactEnough = side <= shortSide * 0.9 && combined.width * combined.height <= (unionA.width * unionA.height + unionB.width * unionB.height) * 3.5
                    if overlaps || compactEnough {
                        clusters[i].append(contentsOf: clusters[j])
                        clusters.remove(at: j)
                        changed = true
                        break outer
                    }
                }
            }
        }
        return clusters
    }

    /// 超宽/超高水印（如整行横幅字幕）会触发边缘拉伸并稀释 800×800 分辨率，拆分为重叠分块推理。
    static func tileContextRects(for mask: CGRect, size: CGSize) -> [(mask: CGRect, crop: CGRect)] {
        let shortSide = max(64, min(size.width, size.height))
        if mask.width > mask.height * 1.8 && mask.width * 2.5 > shortSide * 1.15 {
            let tileWidth = max(mask.height * 1.8, shortSide * 0.42)
            let overlap = max(16, mask.height * 0.5)
            let step = max(24, tileWidth - overlap)
            var tiles: [(mask: CGRect, crop: CGRect)] = []
            var cursor = mask.minX
            while cursor < mask.maxX {
                let end = min(mask.maxX, cursor + tileWidth)
                let start = max(mask.minX, end - tileWidth)
                let subMask = CGRect(x: start, y: mask.minY, width: end - start, height: mask.height)
                tiles.append((subMask, contextRect(for: subMask, size: size)))
                if end >= mask.maxX { break }
                cursor += step
            }
            return tiles
        }
        if mask.height > mask.width * 1.8 && mask.height * 2.5 > shortSide * 1.15 {
            let tileHeight = max(mask.width * 1.8, shortSide * 0.42)
            let overlap = max(16, mask.width * 0.5)
            let step = max(24, tileHeight - overlap)
            var tiles: [(mask: CGRect, crop: CGRect)] = []
            var cursor = mask.minY
            while cursor < mask.maxY {
                let end = min(mask.maxY, cursor + tileHeight)
                let start = max(mask.minY, end - tileHeight)
                let subMask = CGRect(x: mask.minX, y: start, width: mask.width, height: end - start)
                tiles.append((subMask, contextRect(for: subMask, size: size)))
                if end >= mask.maxY { break }
                cursor += step
            }
            return tiles
        }
        return [(mask, contextRect(for: mask, size: size))]
    }
}
