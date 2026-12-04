import XCTest
@testable import WatermarkLab

final class GeometryTests: XCTestCase {
    func testAspectFitExcludesLetterboxing() {
        let rect = FrameGeometry.aspectFit(content: CGSize(width: 1920, height: 1080),
                                           in: CGSize(width: 300, height: 300))
        XCTAssertEqual(rect.minY, 65.625, accuracy: 0.001)
        XCTAssertEqual(rect.height, 168.75, accuracy: 0.001)
    }

    func testTopLeftSelectionMapsToCoreImageTopLeft() {
        let selection = CGRect(x: 0, y: 0, width: 0.25, height: 0.1)
        let rect = FrameGeometry.pixelRect(selection, size: CGSize(width: 1920, height: 1080))
        XCTAssertEqual(rect, CGRect(x: 0, y: 972, width: 480, height: 108))
    }

    func testReverseDragAndOutOfBoundsAreClamped() {
        let rect = FrameGeometry.selection(from: CGPoint(x: 120, y: 90),
                                           to: CGPoint(x: -10, y: 20),
                                           in: CGSize(width: 100, height: 100))
        XCTAssertEqual(rect.minX, 0)
        XCTAssertEqual(rect.maxX, 1)
        XCTAssertEqual(rect.minY, 0.2, accuracy: 0.001)
        XCTAssertEqual(rect.height, 0.7, accuracy: 0.001)
    }

    func testSquareContextContainsCornerMaskOnPortraitVideo() {
        let size = CGSize(width: 1080, height: 1920)
        let rect = CGRect(x: 0, y: 1700, width: 200, height: 220)
        let crop = FrameGeometry.contextRect(for: rect, size: size)
        XCTAssertEqual(crop.width, crop.height)
        XCTAssertTrue(crop.contains(rect))
    }

    func testSquareContextContainsWideMask() {
        let rect = CGRect(x: 0, y: 900, width: 1080, height: 120)
        let crop = FrameGeometry.contextRect(for: rect, size: CGSize(width: 1080, height: 1920))
        XCTAssertTrue(crop.contains(rect))
        XCTAssertEqual(crop.width, crop.height)
    }

    func testRotationIsNormalizedToZeroOrigin() {
        let transform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)
        let normalized = FrameGeometry.uprightTransform(naturalSize: CGSize(width: 1920, height: 1080),
                                                         preferred: transform)
        let rect = CGRect(x: 0, y: 0, width: 1920, height: 1080).applying(normalized)
        XCTAssertEqual(rect.origin, .zero)
        XCTAssertEqual(rect.size, CGSize(width: 1080, height: 1920))
        // AVFoundation 左上坐标的顺时针旋转，应在 CI 左下坐标中得到相同视觉方向。
        let originalTopLeft = CGPoint(x: 0, y: 1080).applying(normalized)
        XCTAssertEqual(originalTopLeft.x, 1080, accuracy: 0.001)
        XCTAssertEqual(originalTopLeft.y, 1920, accuracy: 0.001)
    }

    func testClampNormalizedClampsFloatingPointOvershoot() {
        let clamped = FrameGeometry.clampNormalized(
            CGRect(x: -0.0001, y: 0.995, width: 0.2, height: 0.02),
            minSize: 0.01
        )
        XCTAssertGreaterThanOrEqual(clamped.minX, 0)
        XCTAssertLessThanOrEqual(clamped.maxX, 1)
        XCTAssertGreaterThanOrEqual(clamped.minY, 0)
        XCTAssertLessThanOrEqual(clamped.maxY, 1)
    }

    func testMergedClusterIndicesMergesNearbyAndSplitsDistant() {
        let size = CGSize(width: 1080, height: 1920)
        let nearA = CGRect(x: 50, y: 50, width: 80, height: 40)
        let nearB = CGRect(x: 110, y: 60, width: 80, height: 40)
        let farC = CGRect(x: 820, y: 1700, width: 160, height: 60)
        let clusters = FrameGeometry.mergedClusterIndices(for: [nearA, nearB, farC], size: size)
        XCTAssertEqual(clusters.count, 2)
        XCTAssertTrue(clusters.contains([0, 1]) || clusters.contains([1, 0]))
        XCTAssertTrue(clusters.contains([2]))
    }

    func testTileContextRectsSplitsWideBannerAndKeepsNormalSingle() {
        let size = CGSize(width: 1080, height: 1920)
        let normal = CGRect(x: 700, y: 1600, width: 220, height: 100)
        XCTAssertEqual(FrameGeometry.tileContextRects(for: normal, size: size).count, 1)

        let wide = CGRect(x: 40, y: 120, width: 1000, height: 90)
        let tiles = FrameGeometry.tileContextRects(for: wide, size: size)
        XCTAssertGreaterThan(tiles.count, 1)
        XCTAssertEqual(tiles.first?.mask.minX ?? -1, wide.minX, accuracy: 0.5)
        XCTAssertEqual(tiles.last?.mask.maxX ?? -1, wide.maxX, accuracy: 0.5)
    }

    func testRegionTimeRangeActivation() {
        let region = WatermarkRegion(
            rect: CGRect(x: 0.1, y: 0.1, width: 0.2, height: 0.2),
            startTime: 1.5,
            endTime: 4.0
        )
        XCTAssertFalse(region.isActive(at: 1.0))
        XCTAssertTrue(region.isActive(at: 1.5))
        XCTAssertTrue(region.isActive(at: 3.2))
        XCTAssertTrue(region.isActive(at: 4.0))
        XCTAssertFalse(region.isActive(at: 4.5))
    }
}
