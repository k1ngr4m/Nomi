import SwiftUI
import NomiCore
#if os(iOS)
import UIKit
#endif

#if os(iOS)
final class NomiIOSAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        // Register BGAppRefreshTask synchronously before launch finishes (required by iOS).
        BackgroundSyncCoordinator.shared.registerBackgroundTasks()
        // Activate background delivery & significant-location observers immediately so cold
        // background launches (HealthKit delivery, significant location change) can upload data.
        BackgroundSyncCoordinator.shared.configureAndStartObservers()
        return true
    }
}
#endif

@main
struct NomiApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(NomiIOSAppDelegate.self) private var appDelegate
    #endif
    @State private var appState = NomiAppState()
    #if os(macOS)
    @State private var macCommands = MacWorkspaceCommandBus()
    #endif
    @AppStorage(NomiAppearanceMode.storageKey) private var appearanceRawValue: String = NomiAppearanceMode.system.rawValue

    private var appearanceMode: NomiAppearanceMode {
        NomiAppearanceMode(rawValue: appearanceRawValue) ?? .system
    }

    var body: some Scene {
        WindowGroup {
            RootView(state: appState)
                #if os(macOS)
                .environment(macCommands)
                #endif
                .preferredColorScheme(appearanceMode.colorScheme)
                .onAppear {
                    appearanceMode.applyToPlatformWindows()
                }
                .onChange(of: appearanceRawValue) { _, _ in
                    appearanceMode.applyToPlatformWindows()
                }
        }
        #if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            NomiMacCommands(commands: macCommands, appState: appState)
        }
        #endif

        #if os(macOS)
        Window("设置", id: MacWindowID.settings) {
            Group {
                if appState.isAuthenticated {
                    MacSettingsWindowView(state: appState)
                } else {
                    ContentUnavailableView("请先登录 Nomi", systemImage: "lock.shield")
                }
            }
            .preferredColorScheme(appearanceMode.colorScheme)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 840, height: 640)
        #endif
    }
}

#if os(macOS)
private struct NomiMacCommands: Commands {
    let commands: MacWorkspaceCommandBus
    let appState: NomiAppState
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                openWindow(id: MacWindowID.settings)
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(!appState.isAuthenticated)
        }

        CommandMenu("工作区") {
            Button("收起 / 展开右侧面板") {
                commands.requestToggleRightPane()
            }
            .keyboardShortcut("\\", modifiers: .command)

            Button("搜索对话记录") {
                commands.requestToggleSearch()
            }
            .keyboardShortcut("f", modifiers: .command)

            Divider()

            Button("Today") {
                commands.requestSelectRightTab(.today)
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("记忆") {
                commands.requestSelectRightTab(.memories)
            }
            .keyboardShortcut("2", modifiers: .command)

            Button("Nomi") {
                commands.requestSelectRightTab(.nomi)
            }
            .keyboardShortcut("3", modifiers: .command)

            Divider()

            Button("同步日历并刷新简报") {
                commands.requestSyncAndRefresh()
            }
            .keyboardShortcut("r", modifiers: .command)
        }
    }
}
#endif
