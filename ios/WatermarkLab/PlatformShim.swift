import SwiftUI

#if os(macOS)
import AppKit

typealias PlatformImage = NSImage

extension PlatformImage {
    static func fromCGImage(_ cgImage: CGImage) -> PlatformImage {
        NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    var platformCGImage: CGImage? {
        cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    static func fromData(_ data: Data) -> PlatformImage? {
        NSImage(data: data)
    }

    func encodedJPEGData(maxLongSide: CGFloat = 2048) -> Data? {
        guard let cg = platformCGImage else { return nil }
        return PlatformImageEncoder.encodeJPEG(cgImage: cg, maxLongSide: maxLongSide)
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        self.init(nsImage: platformImage)
    }
}

extension Color {
    static var platformGroupedBackground: Color { Color(nsColor: .windowBackgroundColor) }
    static var platformSecondaryFill: Color { Color(nsColor: .controlBackgroundColor) }
}

extension ToolbarItemPlacement {
    static var platformLeading: ToolbarItemPlacement { .navigation }
    static var platformTrailing: ToolbarItemPlacement { .automatic }
}
#else
import UIKit

typealias PlatformImage = UIImage

extension PlatformImage {
    static func fromCGImage(_ cgImage: CGImage) -> PlatformImage {
        UIImage(cgImage: cgImage)
    }

    var platformCGImage: CGImage? {
        cgImage
    }

    static func fromData(_ data: Data) -> PlatformImage? {
        UIImage(data: data)
    }

    func encodedJPEGData(maxLongSide: CGFloat = 2048) -> Data? {
        // Normalize orientation & resize cleanly so AI MediaKit <= 2560x1440 & <= 10MB limit is always honored
        let maxSide = max(size.width, size.height)
        let scaleFactor = maxSide > maxLongSide ? (maxLongSide / maxSide) : 1.0
        let targetSize = CGSize(
            width: max(16, floor(size.width * scaleFactor)),
            height: max(16, floor(size.height * scaleFactor))
        )
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let normalized = renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: targetSize))
        }
        return normalized.jpegData(compressionQuality: 0.90)
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        self.init(uiImage: platformImage)
    }
}

extension Color {
    static var platformGroupedBackground: Color { Color(uiColor: .systemGroupedBackground) }
    static var platformSecondaryFill: Color { Color(uiColor: .secondarySystemFill) }
}

extension ToolbarItemPlacement {
    static var platformLeading: ToolbarItemPlacement { .topBarLeading }
    static var platformTrailing: ToolbarItemPlacement { .topBarTrailing }
}
#endif

extension View {
    @ViewBuilder
    func inlineNavigationTitleIfSupported() -> some View {
        #if os(macOS)
        self
        #else
        self.navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

enum PlatformActions {
    static func revealInFinder(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.activateFileViewerSelecting([url])
        #endif
    }
}

enum PlatformImageEncoder {
    static func encodeJPEG(cgImage: CGImage, maxLongSide: CGFloat) -> Data? {
        #if os(macOS)
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        let ratio = max(w, h) > maxLongSide ? (maxLongSide / max(w, h)) : 1.0
        let newSize = NSSize(width: max(16, floor(w * ratio)), height: max(16, floor(h * ratio)))
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(newSize.width),
            pixelsHigh: Int(newSize.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )
        guard let rep else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSImage(cgImage: cgImage, size: newSize).draw(in: NSRect(origin: .zero, size: newSize))
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.9])
        #else
        return UIImage(cgImage: cgImage).encodedJPEGData(maxLongSide: maxLongSide)
        #endif
    }
}
