import SwiftUI
import NomiCore

struct RootView: View {
    @Bindable var state: NomiAppState
    @Environment(\.scenePhase) private var scenePhase
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    #endif
    @State private var showMemories: Bool = false
    @State private var showSettings: Bool = false

    var body: some View {
        Group {
            if state.isCheckingAuth && !state.isAuthenticated {
                launchingView
            } else if !state.isAuthenticated {
                AuthView(state: state)
            } else {
                #if os(macOS)
                macOSLayout
                #else
                iOSLayout
                #endif
            }
        }
        .sheet(isPresented: $showMemories) {
            MemoryDrawerView(state: state)
        }
        #if !os(macOS)
        .sheet(isPresented: $showSettings) {
            SettingsView(state: state)
        }
        #endif
        .task {
            await state.bootstrap()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await state.handleAppBecameActive() }
            } else if newPhase == .background {
                state.handleAppEnteredBackground()
            }
        }
        .onChange(of: state.navigateToStreamTrigger) { _, _ in
            showSettings = false
            showMemories = false
        }
    }

    private var launchingView: some View {
        ZStack {
            NomiTheme.canvas.ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView()
                    .tint(NomiTheme.accent)
                Text("正在连接 Nomi...")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
        }
    }

    #if !os(macOS)
    // MARK: - iOS Bottom Tab Navigation Layout

    private var iOSLayout: some View {
        TabView(selection: $state.selectedTab) {
            NavigationStack {
                StreamView(state: state, showInlineBriefingCard: false)
                    .navigationTitle("Nomi")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem {
                Label("对话", systemImage: "bubble.left.and.bubble.right")
            }
            .tag(NomiAppTab.stream)

            NavigationStack {
                TodayView(state: state)
            }
            .tabItem {
                Label("Today", systemImage: "calendar")
            }
            .tag(NomiAppTab.today)

            MemoryDrawerView(state: state, isEmbedded: true)
                .tabItem {
                    Label("记忆", systemImage: "brain")
                }
                .tag(NomiAppTab.memories)

            SettingsView(state: state, isEmbedded: true)
                .tabItem {
                    Label("我的", systemImage: "person.crop.circle")
                }
                .tag(NomiAppTab.settings)
        }
        .tint(NomiTheme.accent)
    }
    #endif

    #if os(macOS)
    // MARK: - macOS Dual-Pane Proactive Workspace (Chat Left + Today/Memory/Nomi Right)

    private var macOSLayout: some View {
        MacWorkspaceView(state: state) {
            openWindow(id: MacWindowID.settings)
        }
        .frame(minWidth: 780, minHeight: 560)
    }
    #endif
}
