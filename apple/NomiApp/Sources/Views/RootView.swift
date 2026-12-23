import SwiftUI
import NomiCore

struct RootView: View {
    @Bindable var state: NomiAppState
    @Environment(\.scenePhase) private var scenePhase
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
        .sheet(isPresented: $showSettings) {
            SettingsView(state: state)
        }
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
                StreamView(state: state, showInlineBriefingCard: true)
                    .navigationTitle("Nomi")
                    .navigationBarTitleDisplayMode(.inline)
            }
            .tabItem {
                Label("对话", systemImage: "sparkles")
            }
            .tag(NomiAppTab.stream)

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
    // MARK: - macOS Dual-Column Proactive Workspace

    private var macOSLayout: some View {
        NavigationSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Nomi")
                                .font(.system(.title3, design: .serif, weight: .semibold))
                                .foregroundStyle(NomiTheme.inkPrimary)
                            if let user = state.currentUser {
                                Text(user.displayName)
                                    .font(.caption2)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                        }
                        Spacer()
                        Circle()
                            .fill(state.isConnected ? Color.green : Color.orange)
                            .frame(width: 7, height: 7)
                    }
                    .padding(.horizontal, 4)

                    BriefingCardView(state: state)

                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("长期记忆")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                            Spacer()
                            Button("管理 (\(state.memories.count))") {
                                showMemories = true
                            }
                            .font(.caption)
                            .foregroundStyle(NomiTheme.accent)
                            .buttonStyle(.plain)
                        }

                        if state.memories.isEmpty {
                            Text("对话中产生的习惯与项目会自动沉淀在这里。")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        } else {
                            ForEach(state.memories.prefix(5)) { mem in
                                Text("· \(mem.displayTitle)")
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(14)
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: NomiTheme.cornerRadiusCard, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: NomiTheme.cornerRadiusCard, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.75)
                    )
                }
                .padding(16)
            }
            .background(NomiTheme.canvas)
            .navigationSplitViewColumnWidth(min: 260, ideal: 300, max: 360)
        } detail: {
            StreamView(state: state, showInlineBriefingCard: false)
                .toolbar {
                    ToolbarItemGroup(placement: .automatic) {
                        Button {
                            Task { await state.syncSystemCalendar(requestPermissionIfNeeded: true) }
                        } label: {
                            Label("同步日历", systemImage: "calendar")
                        }
                        Button {
                            showMemories = true
                        } label: {
                            Label("记忆", systemImage: "brain")
                        }
                        Button {
                            showSettings = true
                        } label: {
                            Label("设置", systemImage: "gearshape")
                        }
                    }
                }
        }
        .background(NomiTheme.canvas)
    }
    #endif
}
