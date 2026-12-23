import SwiftUI
import NomiCore

@main
struct NomiApp: App {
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
            NomiMacCommands(commands: macCommands)
        }
        #endif

        #if os(macOS)
        Window("设置", id: MacWindowID.settings) {
            MacSettingsWindowView(state: appState)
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
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("设置…") {
                openWindow(id: MacWindowID.settings)
            }
            .keyboardShortcut(",", modifiers: .command)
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
