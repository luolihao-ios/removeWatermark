import SwiftUI

@main
struct WatermarkLabApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        #if os(macOS)
        .defaultSize(width: 980, height: 740)
        #endif
    }
}
