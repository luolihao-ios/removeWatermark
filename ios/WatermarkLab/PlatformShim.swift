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
