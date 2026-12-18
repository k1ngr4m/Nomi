import SwiftUI
import NomiCore

@main
struct NomiApp: App {
    @State private var appState = NomiAppState()

    var body: some Scene {
        WindowGroup {
            RootView(state: appState)
        }
        #if os(macOS)
        .defaultSize(width: 1080, height: 740)
        #endif
    }
}
