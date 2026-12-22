import SwiftUI
import NomiCore

@main
struct NomiApp: App {
    @State private var appState = NomiAppState()
    @AppStorage(NomiAppearanceMode.storageKey) private var appearanceRawValue: String = NomiAppearanceMode.system.rawValue

    private var appearanceMode: NomiAppearanceMode {
        NomiAppearanceMode(rawValue: appearanceRawValue) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            RootView(state: appState)
                .preferredColorScheme(appearanceMode.colorScheme)
                .onAppear {
                    appearanceMode.applyToPlatformWindows()
                }
                .onChange(of: appearanceRawValue) { _, _ in
                    appearanceMode.applyToPlatformWindows()
                }
        }
        #if os(macOS)
        .defaultSize(width: 1080, height: 740)
        #endif
    }
}
