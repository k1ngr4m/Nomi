#if os(macOS)
import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications
import NomiCore

// MARK: - Window IDs, Shortcut Storage & Command Bus

enum MacWindowID {
    static let settings = "nomi-settings-window"
}

enum MacShortcutSettings {
    static let sendWithCommandEnterKey = "nomi.mac.sendWithCommandEnter"
}

@Observable
@MainActor
final class MacWorkspaceCommandBus {
    var toggleRightPaneTrigger: Int = 0
    var toggleSearchTrigger: Int = 0
    var selectRightTabTrigger: Int = 0
    var requestedRightTab: MacRightPaneTab = .today
    var syncAndRefreshTrigger: Int = 0

    func requestToggleRightPane() {
        toggleRightPaneTrigger += 1
    }

    func requestToggleSearch() {
        toggleSearchTrigger += 1
    }

    func requestSelectRightTab(_ tab: MacRightPaneTab) {
        requestedRightTab = tab
        selectRightTabTrigger += 1
    }

    func requestSyncAndRefresh() {
        syncAndRefreshTrigger += 1
    }
}

// MARK: - Settings Navigation Model

enum MacSettingsSection: String, CaseIterable, Identifiable {
    case account
    case providers
    case integrations
    case devices
    case skills
    case preferences
    case appearance
    case notifications
    case shortcuts
    case startup
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .account: return "账号与安全"
        case .providers: return "模型供应商"
        case .integrations: return "连接应用"
        case .devices: return "连接设备"
        case .skills: return "技能"
        case .preferences: return "基础设置"
        case .appearance: return "外观"
        case .notifications: return "通知"
        case .shortcuts: return "快捷键"
        case .startup: return "启动与运行"
        case .about: return "关于"
        }
    }

    var iconName: String {
        switch self {
        case .account: return "person"
        case .providers: return "cpu"
        case .integrations: return "square.grid.2x2"
        case .devices: return "laptopcomputer.and.iphone"
        case .skills: return "wand.and.stars"
        case .preferences: return "slider.horizontal.3"
        case .appearance: return "circle.lefthalf.filled"
        case .notifications: return "bell"
        case .shortcuts: return "keyboard"
        case .startup: return "power"
        case .about: return "info.circle"
        }
    }
}

private struct MacSettingsSidebarGroup: Identifiable {
    let id: String
    let title: String?
    let items: [MacSettingsSection]

    static let allGroups: [MacSettingsSidebarGroup] = [
        MacSettingsSidebarGroup(id: "top", title: nil, items: [.account]),
        MacSettingsSidebarGroup(id: "model", title: "模型", items: [.providers]),
        MacSettingsSidebarGroup(id: "connectors", title: "连接器", items: [.integrations, .devices, .skills]),
        MacSettingsSidebarGroup(id: "general", title: "通用", items: [.preferences, .appearance, .notifications, .shortcuts, .startup]),
        MacSettingsSidebarGroup(id: "about", title: "关于", items: [.about]),
    ]
}

// MARK: - Standalone macOS Settings Window

struct MacSettingsWindowView: View {
    @Bindable var state: NomiAppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dismissWindow) private var dismissWindow

    @State private var selectedSection: MacSettingsSection = .account
    @State private var hoveredSection: MacSettingsSection?

    private var sidebarBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.114, green: 0.118, blue: 0.133)
            : Color(red: 0.992, green: 0.992, blue: 0.996)
    }

    private var detailCanvas: Color {
        colorScheme == .dark
            ? Color(red: 0.086, green: 0.090, blue: 0.102)
            : Color(red: 0.969, green: 0.969, blue: 0.973)
    }

    private var dividerColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.065)
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left Sidebar
            VStack(alignment: .leading, spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        ForEach(MacSettingsSidebarGroup.allGroups) { group in
                            VStack(alignment: .leading, spacing: 3) {
                                if let title = group.title {
                                    Text(title)
                                        .font(.system(size: 11.5, weight: .medium))
                                        .foregroundStyle(secondaryInk.opacity(0.85))
                                        .padding(.horizontal, 12)
                                        .padding(.bottom, 3)
                                }

                                ForEach(group.items) { item in
                                    sidebarRow(item)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 46)
                    .padding(.bottom, 24)
                }

                Spacer(minLength: 0)
            }
            .frame(width: 244)
            .frame(maxHeight: .infinity)
            .background(sidebarBackground)

            // Crisp 1pt vertical divider
            Rectangle()
                .fill(dividerColor)
                .frame(width: 1)

            // Right Detail Area
            Group {
                switch selectedSection {
                case .account:
                    MacAccountSettingsPane(state: state, onLoggedOut: {
                        dismissWindow(id: MacWindowID.settings)
                    })
                case .providers:
                    MacProvidersSettingsPane(state: state)
                case .integrations:
                    NavigationStack {
                        IntegrationsHubView(state: state, isMacSettingsPane: true)
                    }
                case .devices:
                    NavigationStack {
                        ConnectedDevicesView(state: state, isMacSettingsPane: true)
                    }
                case .skills:
                    NavigationStack {
                        SkillsHubView(state: state, isMacSettingsPane: true)
                    }
                case .preferences:
                    MacPreferencesSettingsPane(state: state)
                case .appearance:
                    MacAppearanceSettingsPane()
                case .notifications:
                    MacNotificationsSettingsPane(state: state)
                case .shortcuts:
                    MacShortcutsSettingsPane()
                case .startup:
                    MacStartupSettingsPane(state: state)
                case .about:
                    MacAboutSettingsPane(state: state)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(detailCanvas)
        }
        .background(detailCanvas)
        .ignoresSafeArea(.container, edges: .top)
        .background(MacSettingsWindowConfigurator())
        .onChange(of: state.navigateToStreamTrigger) { _, _ in
            dismissWindow(id: MacWindowID.settings)
            DispatchQueue.main.async {
                if let mainWindow = NSApp.windows.first(where: { window in
                    let isSettingsWindow = window.identifier?.rawValue.contains(MacWindowID.settings) == true
                        || window.title == "设置"
                    return !isSettingsWindow && window.canBecomeKey && (window.isVisible || window.isMiniaturized)
                }) {
                    if mainWindow.isMiniaturized {
                        mainWindow.deminiaturize(nil)
                    }
                    mainWindow.makeKeyAndOrderFront(nil)
                }
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }

    private func sidebarRow(_ item: MacSettingsSection) -> some View {
        let isSelected = selectedSection == item
        let isHovered = hoveredSection == item

        return Button {
            selectedSection = item
        } label: {
            HStack(spacing: 11) {
                Image(systemName: item.iconName)
                    .font(.system(size: 14.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? primaryInk : primaryInk.opacity(0.82))
                    .frame(width: 20, alignment: .center)

                Text(item.title)
                    .font(.system(size: 13.5, weight: isSelected ? .medium : .regular))
                    .foregroundStyle(isSelected ? primaryInk : primaryInk.opacity(0.88))
                    .lineLimit(1)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isSelected
                            ? (colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.065))
                            : (isHovered
                                ? (colorScheme == .dark ? Color.white.opacity(0.05) : Color.black.opacity(0.03))
                                : Color.clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredSection = hovering ? item : (hoveredSection == item ? nil : hoveredSection)
        }
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.58) : Color(red: 0.50, green: 0.52, blue: 0.56)
    }
}

// MARK: - Window Style Configurator (Disables Zoom Button Like Native macOS Settings)

private struct MacSettingsWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            configure(window: view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            configure(window: nsView.window)
        }
    }

    private func configure(window: NSWindow?) {
        guard let window else { return }
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.standardWindowButton(.zoomButton)?.isEnabled = false
        window.minSize = NSSize(width: 760, height: 540)
    }
}

// MARK: - Shared Card-Styled Settings Helpers

private struct MacSettingsPageContainer<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(title)
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color(white: 0.95) : Color(red: 0.11, green: 0.12, blue: 0.14))
                    .padding(.bottom, 2)

                content()
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 32)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct MacSettingsCard<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        content()
            .padding(.horizontal, 18)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                colorScheme == .dark
                    ? Color(red: 0.137, green: 0.145, blue: 0.165)
                    : Color.white,
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(
                        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04),
                        lineWidth: 0.7
                    )
            )
    }
}

private struct MacSettingsSectionHeader: View {
    let title: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Text(title)
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(colorScheme == .dark ? Color(white: 0.58) : Color(red: 0.48, green: 0.50, blue: 0.54))
            .padding(.leading, 2)
    }
}

// MARK: - 1. 账号与安全

private struct MacAccountSettingsPane: View {
    @Bindable var state: NomiAppState
    let onLoggedOut: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    @State private var showChangePasswordSheet = false
    @State private var showLogoutConfirm = false

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    var body: some View {
        MacSettingsPageContainer(title: "账号与安全") {
            if let user = state.currentUser {
                VStack(alignment: .leading, spacing: 12) {
                    MacSettingsSectionHeader(title: "当前账号")

                    MacSettingsCard {
                        HStack(spacing: 14) {
                            ZStack {
                                Circle()
                                    .fill(NomiTheme.accentSoft)
                                    .frame(width: 48, height: 48)
                                Text(String(user.displayName.prefix(1)).uppercased())
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(NomiTheme.accent)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text(user.displayName)
                                        .font(.system(size: 15.5, weight: .semibold))
                                        .foregroundStyle(primaryInk)

                                    if user.hasAppleLinked {
                                        Label("Apple", systemImage: "apple.logo")
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2.5)
                                            .background(
                                                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                                                in: Capsule()
                                            )
                                            .foregroundStyle(secondaryInk)
                                    }
                                }

                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(state.isConnected ? Color.green : Color.orange)
                                        .frame(width: 7, height: 7)
                                    Text(state.isConnected ? "已连接 · \(user.accountLabel)" : "未连接 · \(user.accountLabel)")
                                        .font(.caption)
                                        .foregroundStyle(secondaryInk)
                                        .lineLimit(1)
                                }
                            }

                            Spacer()
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 12) {
                    MacSettingsSectionHeader(title: "登录与安全")

                    Button {
                        showChangePasswordSheet = true
                    } label: {
                        MacSettingsCard {
                            HStack(spacing: 14) {
                                iconTile(systemName: "key.fill", tint: Color(red: 0.04, green: 0.58, blue: 0.93))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(user.hasPassword ? "修改登录密码" : "设置登录密码")
                                        .font(.system(size: 14.5, weight: .medium))
                                        .foregroundStyle(primaryInk)
                                    Text(user.hasPassword ? "定期更新密码以保护云端记忆与对话安全" : "设置密码后可在多端通过邮箱/用户名登录")
                                        .font(.caption)
                                        .foregroundStyle(secondaryInk)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(secondaryInk.opacity(0.7))
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Button {
                        showLogoutConfirm = true
                    } label: {
                        MacSettingsCard {
                            HStack(spacing: 14) {
                                iconTile(systemName: "rectangle.portrait.and.arrow.right", tint: Color.red)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("退出当前账号")
                                        .font(.system(size: 14.5, weight: .medium))
                                        .foregroundStyle(Color.red)
                                    Text("退出后需要重新登录，云端记忆、简报与对话不会丢失")
                                        .font(.caption)
                                        .foregroundStyle(secondaryInk)
                                }
                                Spacer()
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            } else {
                MacSettingsCard {
                    Text("当前尚未登录 Nomi 账号。")
                        .font(.subheadline)
                        .foregroundStyle(secondaryInk)
                }
            }
        }
        .sheet(isPresented: $showChangePasswordSheet) {
            ChangePasswordSheet(state: state)
        }
        .confirmationDialog(
            "确认退出当前 Nomi 账号？",
            isPresented: $showLogoutConfirm,
            titleVisibility: .visible
        ) {
            Button("退出登录", role: .destructive) {
                Task {
                    await state.logout()
                    onLoggedOut()
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后需要重新登录，云端记忆与对话不会丢失。")
        }
    }

    private func iconTile(systemName: String, tint: Color) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(tint.opacity(0.13))
                .frame(width: 38, height: 38)
            Image(systemName: systemName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(tint)
        }
    }
}

// MARK: - 2. 模型供应商（纯页面内跳转，不弹窗）

private struct MacProviderPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let providerType: String
    let baseURL: String
    let defaultModel: String
    let assetName: String?

    static let allPresets: [MacProviderPreset] = [
        MacProviderPreset(
            id: "openai",
            name: "OpenAI",
            providerType: "openai_compatible",
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            assetName: "ProviderOpenAI"
        ),
        MacProviderPreset(
            id: "deepseek",
            name: "DeepSeek",
            providerType: "openai_compatible",
            baseURL: "https://api.deepseek.com/v1",
            defaultModel: "deepseek-chat",
            assetName: "ProviderDeepSeek"
        ),
        MacProviderPreset(
            id: "claude",
            name: "Claude",
            providerType: "anthropic",
            baseURL: "https://api.anthropic.com",
            defaultModel: "claude-3-5-sonnet-latest",
            assetName: "ProviderClaude"
        ),
        MacProviderPreset(
            id: "gemini",
            name: "Gemini",
            providerType: "gemini",
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-2.0-flash",
            assetName: "ProviderGemini"
        ),
        MacProviderPreset(
            id: "custom",
            name: "自定义供应商",
            providerType: "openai_compatible",
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            assetName: nil
        ),
    ]
}

private struct MacProviderLogoBadge: View {
    let assetName: String?
    var fallbackSymbol: String = "slider.horizontal.3"
    var size: CGFloat = 38

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if let assetName {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.white)
                    .frame(width: size, height: size)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(
                                colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.06),
                                lineWidth: 0.75
                            )
                    )

                Image(assetName)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size * 0.60, height: size * 0.60)
                    .foregroundStyle(Color(red: 0.09, green: 0.10, blue: 0.12))
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color(red: 0.93, green: 0.94, blue: 0.96))
                    .frame(width: size, height: size)

                Image(systemName: fallbackSymbol)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(colorScheme == .dark ? Color.white.opacity(0.85) : Color(red: 0.25, green: 0.28, blue: 0.34))
            }
        }
    }

    static func assetName(for provider: ModelProvider) -> String? {
        let lowerName = provider.name.lowercased()
        let lowerURL = provider.baseURL.lowercased()
        if provider.providerType == "anthropic" || lowerName.contains("claude") || lowerURL.contains("anthropic") {
            return "ProviderClaude"
        }
        if provider.providerType == "gemini" || lowerName.contains("gemini") || lowerURL.contains("generativelanguage") {
            return "ProviderGemini"
        }
        if lowerName.contains("deepseek") || lowerURL.contains("deepseek") {
            return "ProviderDeepSeek"
        }
        if lowerName.contains("openai") || lowerURL.contains("api.openai.com") {
            return "ProviderOpenAI"
        }
        return nil
    }
}

private enum MacProvidersRoute: Equatable {
    case list
    case pickPreset
    case editor(editing: ModelProvider?, preset: MacProviderPreset?)
}

private struct MacProvidersSettingsPane: View {
    @Bindable var state: NomiAppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var route: MacProvidersRoute = .list

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    var body: some View {
        Group {
            switch route {
            case .list:
                providerListView
            case .pickPreset:
                providerPresetPickerView
            case let .editor(editing, preset):
                MacInlineProviderEditorView(
                    state: state,
                    editingProvider: editing,
                    preset: preset,
                    onBack: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            route = editing == nil ? .pickPreset : .list
                        }
                    },
                    onSaved: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            route = .list
                        }
                    }
                )
            }
        }
    }

    // MARK: Step 1 - Provider List

    private var providerListView: some View {
        MacSettingsPageContainer(title: "模型供应商") {
            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "已配置模型")

                if state.providers.isEmpty {
                    MacSettingsCard {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("尚未配置模型 API Key")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(primaryInk)
                            Text("添加 OpenAI 兼容、DeepSeek、Anthropic Claude 或 Google Gemini 供应商后即可开始对话与生成简报。")
                                .font(.caption)
                                .foregroundStyle(secondaryInk)
                        }
                    }
                } else {
                    ForEach(state.providers) { provider in
                        MacSettingsCard {
                            HStack(spacing: 14) {
                                MacProviderLogoBadge(
                                    assetName: MacProviderLogoBadge.assetName(for: provider),
                                    fallbackSymbol: "cpu",
                                    size: 40
                                )

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 8) {
                                        Text(provider.name)
                                            .font(.system(size: 15, weight: .semibold))
                                            .foregroundStyle(primaryInk)
                                        if provider.isDefault {
                                            Text("默认")
                                                .font(.caption2.weight(.semibold))
                                                .foregroundStyle(Color(red: 0.04, green: 0.58, blue: 0.93))
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2)
                                                .background(
                                                    Color(red: 0.04, green: 0.58, blue: 0.93).opacity(0.12),
                                                    in: Capsule()
                                                )
                                        }
                                    }

                                    Text("\(provider.chatModel) · \(provider.apiKeyMasked)")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(secondaryInk)
                                        .lineLimit(1)
                                }

                                Spacer()

                                Button("编辑") {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        route = .editor(editing: provider, preset: nil)
                                    }
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(primaryInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(
                                    colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                                    in: Capsule()
                                )
                                .buttonStyle(.plain)

                                Menu {
                                    Button {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            route = .editor(editing: provider, preset: nil)
                                        }
                                    } label: {
                                        Label("编辑配置", systemImage: "pencil")
                                    }
                                    Button(role: .destructive) {
                                        Task { await state.deleteProvider(provider) }
                                    } label: {
                                        Label("删除供应商", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(secondaryInk)
                                        .frame(width: 30, height: 30)
                                        .contentShape(Rectangle())
                                }
                                .menuStyle(.button)
                                .buttonStyle(.plain)
                                .menuIndicator(.hidden)
                                .frame(width: 30, height: 30)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "添加更多模型")

                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        route = .pickPreset
                    }
                } label: {
                    MacSettingsCard {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Color(red: 0.04, green: 0.58, blue: 0.93).opacity(0.14))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "plus")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(Color(red: 0.04, green: 0.58, blue: 0.93))
                            }

                            VStack(alignment: .leading, spacing: 3) {
                                Text("添加大模型供应商")
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(primaryInk)
                                Text("支持 OpenAI、DeepSeek、Claude、Gemini 及自定义兼容接口")
                                    .font(.caption)
                                    .foregroundStyle(secondaryInk)
                            }

                            Spacer()

                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(secondaryInk.opacity(0.7))
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: Step 2 - Inline Preset Picker (Matches Screenshot 1)

    private var providerPresetPickerView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 12) {
                    MacSettingsBackButton {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            route = .list
                        }
                    }

                    Text("添加大模型供应商")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(primaryInk)

                    Spacer()
                }
                .padding(.bottom, 2)

                VStack(spacing: 0) {
                    ForEach(Array(MacProviderPreset.allPresets.enumerated()), id: \.element.id) { index, preset in
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                route = .editor(editing: nil, preset: preset)
                            }
                        } label: {
                            HStack(spacing: 14) {
                                MacProviderLogoBadge(
                                    assetName: preset.assetName,
                                    fallbackSymbol: "slider.horizontal.3",
                                    size: 38
                                )

                                Text(preset.name)
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(primaryInk)

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(secondaryInk.opacity(0.65))
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 16)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if index < MacProviderPreset.allPresets.count - 1 {
                            Divider()
                                .padding(.leading, 70)
                        }
                    }
                }
                .background(
                    colorScheme == .dark
                        ? Color(red: 0.137, green: 0.145, blue: 0.165)
                        : Color.white,
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(
                            colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04),
                            lineWidth: 0.7
                        )
                )
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 32)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func providerTint(_ type: String) -> Color {
        switch type {
        case "anthropic": return Color(red: 0.80, green: 0.45, blue: 0.28)
        case "gemini": return Color(red: 0.25, green: 0.52, blue: 0.96)
        default: return Color(red: 0.12, green: 0.63, blue: 0.54)
        }
    }
}

// MARK: - Circular Back Button (Matches Screenshots 1 & 2)

private struct MacSettingsBackButton: View {
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            Image(systemName: "chevron.left")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(colorScheme == .dark ? Color(white: 0.92) : Color(red: 0.16, green: 0.18, blue: 0.20))
                .frame(width: 34, height: 34)
                .background(
                    colorScheme == .dark
                        ? Color(red: 0.165, green: 0.175, blue: 0.198)
                        : Color.white,
                    in: Circle()
                )
                .overlay(
                    Circle().stroke(
                        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.05),
                        lineWidth: 0.75
                    )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.04),
                    radius: 4,
                    y: 1
                )
        }
        .buttonStyle(.plain)
        .help("返回")
    }
}

// MARK: - Step 3: Inline Provider Detail Editor (Matches Screenshot 2)

private struct MacInlineProviderEditorView: View {
    @Bindable var state: NomiAppState
    let editingProvider: ModelProvider?
    let preset: MacProviderPreset?
    let onBack: () -> Void
    let onSaved: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    @State private var draft = ModelProviderDraft()
    @State private var availableModels: [String] = []
    @State private var isLoadingModels = false
    @State private var modelsSourceNote: String?
    @State private var useCustomModelInput = false
    @State private var revealAPIKey = false
    @State private var isSaving = false

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    private var cardFill: Color {
        colorScheme == .dark
            ? Color(red: 0.137, green: 0.145, blue: 0.165)
            : Color.white
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
    }

    private var pageTitle: String {
        if let editingProvider {
            return editingProvider.name
        }
        return preset?.name ?? "添加供应商"
    }

    private var displayedModels: [String] {
        var list = availableModels
        if !draft.chatModel.isEmpty && !list.contains(draft.chatModel) && !useCustomModelInput {
            list.insert(draft.chatModel, at: 0)
        }
        return list
    }

    private var canSave: Bool {
        let hasName = !draft.name.trimmingCharacters(in: .whitespaces).isEmpty
        let hasModel = !draft.chatModel.trimmingCharacters(in: .whitespaces).isEmpty
        if editingProvider != nil {
            return hasName && hasModel
        }
        return hasName && hasModel && !draft.apiKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Top Bar: Circular Back + Title + Capsule "添加 / 保存" Button
                HStack(spacing: 12) {
                    MacSettingsBackButton(action: onBack)

                    Text(pageTitle)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(primaryInk)

                    Spacer()

                    Button {
                        Task { await saveAndReturn() }
                    } label: {
                        HStack(spacing: 6) {
                            if isSaving {
                                ProgressView().controlSize(.mini)
                            }
                            Text(isSaving ? "保存中..." : (editingProvider == nil ? "添加" : "保存"))
                                .font(.system(size: 14, weight: .medium))
                        }
                        .foregroundStyle(
                            canSave
                                ? (colorScheme == .dark ? Color(red: 0.10, green: 0.11, blue: 0.13) : Color.white)
                                : Color.white.opacity(0.85)
                        )
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .background(
                            canSave
                                ? (colorScheme == .dark ? Color.white : Color(red: 0.12, green: 0.13, blue: 0.15))
                                : (colorScheme == .dark ? Color.white.opacity(0.14) : Color.black.opacity(0.16)),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave || isSaving)
                }

                // Section 1: API 密钥 (Matches Screenshot 2 top block)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        MacSettingsSectionHeader(title: "API 密钥")
                        Spacer()
                        Button {
                            Task { await loadLiveModels() }
                        } label: {
                            HStack(spacing: 5) {
                                if isLoadingModels {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(isLoadingModels ? "拉取中..." : "拉取模型")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(secondaryInk)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(isLoadingModels)
                    }

                    HStack(spacing: 12) {
                        Group {
                            if revealAPIKey {
                                TextField(
                                    editingProvider == nil ? "输入 API Key" : "留空则保持原 API Key 不变",
                                    text: $draft.apiKey
                                )
                            } else {
                                SecureField(
                                    editingProvider == nil ? "输入 API Key" : "留空则保持原 API Key 不变",
                                    text: $draft.apiKey
                                )
                            }
                        }
                        .textFieldStyle(.plain)
                        .font(.system(size: 14.5))
                        .foregroundStyle(primaryInk)

                        Button {
                            revealAPIKey.toggle()
                        } label: {
                            Image(systemName: revealAPIKey ? "eye.slash" : "eye")
                                .font(.system(size: 15))
                                .foregroundStyle(secondaryInk)
                                .frame(width: 28, height: 28)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(revealAPIKey ? "隐藏密钥" : "显示密钥")
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 15)
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(cardBorder, lineWidth: 0.7))

                    if let note = modelsSourceNote {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(secondaryInk)
                            .padding(.leading, 4)
                    }
                }

                // Section 2: 选择模型 (Matches Screenshot 2 radio-selection card)
                VStack(alignment: .leading, spacing: 10) {
                    MacSettingsSectionHeader(title: "选择模型")

                    VStack(spacing: 0) {
                        ForEach(displayedModels, id: \.self) { model in
                            let isSelected = !useCustomModelInput && draft.chatModel == model
                            Button {
                                useCustomModelInput = false
                                draft.chatModel = model
                            } label: {
                                HStack(spacing: 12) {
                                    Text(model)
                                        .font(.system(size: 14.5, weight: isSelected ? .medium : .regular))
                                        .foregroundStyle(primaryInk)
                                    Spacer()
                                    radioIndicator(isSelected: isSelected)
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 15)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Divider().padding(.leading, 18)
                        }

                        // Custom model ID row
                        VStack(alignment: .leading, spacing: 10) {
                            Button {
                                useCustomModelInput = true
                            } label: {
                                HStack(spacing: 12) {
                                    Text("自定义模型 ID")
                                        .font(.system(size: 14.5, weight: useCustomModelInput ? .medium : .regular))
                                        .foregroundStyle(primaryInk)
                                    Spacer()
                                    radioIndicator(isSelected: useCustomModelInput)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            if useCustomModelInput {
                                TextField("输入自定义模型 ID（如 gpt-4.1 / deepseek-chat）", text: $draft.chatModel)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 14))
                                    .foregroundStyle(primaryInk)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(
                                        colorScheme == .dark ? Color.white.opacity(0.06) : Color(red: 0.955, green: 0.960, blue: 0.968),
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 15)
                    }
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                }

                // Section 3: 供应商信息（名称、接口协议、Base URL）
                VStack(alignment: .leading, spacing: 10) {
                    MacSettingsSectionHeader(title: "供应商信息")

                    VStack(spacing: 0) {
                        inlineFieldRow(label: "名称") {
                            TextField("供应商名称", text: $draft.name)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14.5))
                                .foregroundStyle(primaryInk)
                        }

                        Divider().padding(.leading, 18)

                        inlineFieldRow(label: "接口协议") {
                            Picker("", selection: $draft.providerType) {
                                Text("OpenAI 兼容").tag("openai_compatible")
                                Text("Anthropic Claude").tag("anthropic")
                                Text("Google Gemini").tag("gemini")
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .onChange(of: draft.providerType) { _, _ in
                                availableModels = curatedModels(for: draft.providerType, baseURL: draft.baseURL)
                                if !availableModels.contains(draft.chatModel), let first = availableModels.first, !useCustomModelInput {
                                    draft.chatModel = first
                                }
                            }
                        }

                        Divider().padding(.leading, 18)

                        inlineFieldRow(label: "Base URL") {
                            TextField("https://api.openai.com/v1", text: $draft.baseURL)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14, design: .monospaced))
                                .foregroundStyle(primaryInk)
                        }
                    }
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                }

                // Section 4: 更多选项（向量模型、设为默认）
                VStack(alignment: .leading, spacing: 10) {
                    MacSettingsSectionHeader(title: "更多选项")

                    VStack(spacing: 0) {
                        inlineFieldRow(label: "向量模型") {
                            TextField("可选，如 text-embedding-3-small", text: $draft.embeddingModel)
                                .textFieldStyle(.plain)
                                .font(.system(size: 14))
                                .foregroundStyle(primaryInk)
                        }

                        Divider().padding(.leading, 18)

                        HStack {
                            Text("设为默认模型")
                                .font(.system(size: 14.5))
                                .foregroundStyle(primaryInk)
                            Spacer()
                            Toggle("", isOn: $draft.isDefault)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                    }
                    .background(cardFill, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 22)
            .padding(.bottom, 32)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            initializeDraft()
        }
        .task {
            if editingProvider != nil {
                await loadLiveModels()
            }
        }
    }

    private func inlineFieldRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 14) {
            Text(label)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(secondaryInk)
                .frame(width: 72, alignment: .leading)
            content()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private func radioIndicator(isSelected: Bool) -> some View {
        ZStack {
            if isSelected {
                Circle()
                    .fill(colorScheme == .dark ? Color.white : Color(red: 0.12, green: 0.13, blue: 0.15))
                    .frame(width: 19, height: 19)
                Circle()
                    .fill(colorScheme == .dark ? Color(red: 0.12, green: 0.13, blue: 0.15) : Color.white)
                    .frame(width: 6, height: 6)
            } else {
                Circle()
                    .stroke(secondaryInk.opacity(0.4), lineWidth: 1.5)
                    .frame(width: 19, height: 19)
            }
        }
    }

    private func initializeDraft() {
        if let p = editingProvider {
            draft = ModelProviderDraft(
                name: p.name,
                providerType: p.providerType,
                baseURL: p.baseURL,
                apiKey: "",
                chatModel: p.chatModel,
                embeddingModel: p.embeddingModel,
                isDefault: p.isDefault
            )
        } else if let preset {
            draft = ModelProviderDraft(
                name: preset.id == "custom" ? "" : preset.name,
                providerType: preset.providerType,
                baseURL: preset.baseURL,
                apiKey: "",
                chatModel: preset.defaultModel,
                embeddingModel: "",
                isDefault: state.providers.isEmpty
            )
        }
        let curated = curatedModels(for: draft.providerType, baseURL: draft.baseURL)
        availableModels = curated
        if !draft.chatModel.isEmpty && !curated.contains(draft.chatModel) {
            availableModels.insert(draft.chatModel, at: 0)
        }
    }

    private func curatedModels(for providerType: String, baseURL: String) -> [String] {
        switch providerType {
        case "anthropic":
            return [
                "claude-sonnet-4-20250514",
                "claude-3-7-sonnet-latest",
                "claude-3-5-sonnet-latest",
                "claude-3-5-haiku-latest",
            ]
        case "gemini":
            return [
                "gemini-2.5-pro",
                "gemini-2.5-flash",
                "gemini-2.0-flash",
            ]
        default:
            if baseURL.lowercased().contains("deepseek") {
                return ["deepseek-chat", "deepseek-reasoner", "gpt-4o", "gpt-4o-mini"]
            }
            return [
                "gpt-4o-mini",
                "gpt-4o",
                "gpt-4.1",
                "gpt-4.1-mini",
                "o3-mini",
                "deepseek-chat",
                "deepseek-reasoner",
                "qwen-max",
                "qwen-plus",
            ]
        }
    }

    private func loadLiveModels() async {
        isLoadingModels = true
        defer { isLoadingModels = false }

        let result = await state.fetchAvailableModels(
            providerID: editingProvider?.id,
            providerType: draft.providerType,
            baseURL: draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        if !result.models.isEmpty {
            var merged = result.models
            if !draft.chatModel.isEmpty && !merged.contains(draft.chatModel) {
                merged.insert(draft.chatModel, at: 0)
            }
            availableModels = merged
            if result.source == "live" {
                modelsSourceNote = "已拉取 \(result.models.count) 个在线模型"
            } else if let err = result.error, !err.isEmpty {
                modelsSourceNote = "拉取失败（已回退预设）：\(err)"
            } else {
                modelsSourceNote = "已加载预设列表"
            }
        }
    }

    private func saveAndReturn() async {
        isSaving = true
        defer { isSaving = false }

        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.baseURL = draft.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.apiKey = draft.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.chatModel = draft.chatModel.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.embeddingModel = draft.embeddingModel.trimmingCharacters(in: .whitespacesAndNewlines)

        if let editing = editingProvider {
            await state.updateProvider(id: editing.id, draft: draft)
        } else {
            await state.saveProvider(draft)
        }
        onSaved()
    }
}

// MARK: - 3. 基础设置

private struct MacPreferencesSettingsPane: View {
    @Bindable var state: NomiAppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var isSaving = false
    @State private var saveFeedback: String?
    private let minuteOptions = [0, 15, 30, 45]

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    private var fieldFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.06) : Color(red: 0.955, green: 0.960, blue: 0.968)
    }

    var body: some View {
        MacSettingsPageContainer(title: "基础设置") {
            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "个人信息")

                MacSettingsCard {
                    HStack(spacing: 14) {
                        Text("称呼")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(primaryInk)
                            .frame(width: 72, alignment: .leading)

                        TextField("输入 Nomi 对你的称呼", text: $state.preferences.userName)
                            .textFieldStyle(.plain)
                            .font(.subheadline)
                            .foregroundStyle(primaryInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(fieldFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "每日简报计划")

                MacSettingsCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Label("自动生成早间简报", systemImage: "sun.horizon.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(primaryInk)
                            Spacer()
                            Toggle("", isOn: $state.preferences.morningBriefingEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }

                        if state.preferences.morningBriefingEnabled {
                            Divider()
                            HStack(spacing: 16) {
                                Stepper(
                                    "小时：\(state.preferences.briefingHour) 点",
                                    value: $state.preferences.briefingHour,
                                    in: 5...12
                                )
                                .font(.subheadline)

                                Spacer()

                                Picker("分钟", selection: $state.preferences.briefingMinute) {
                                    ForEach(minuteOptions, id: \.self) { m in
                                        Text(String(format: "%02d 分", m)).tag(m)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 210)
                            }
                        }
                    }
                }

                MacSettingsCard {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Label("自动生成晚间简报", systemImage: "moon.stars.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(primaryInk)
                            Spacer()
                            Toggle("", isOn: $state.preferences.eveningBriefingEnabled)
                                .labelsHidden()
                                .toggleStyle(.switch)
                        }

                        if state.preferences.eveningBriefingEnabled {
                            Divider()
                            HStack(spacing: 16) {
                                Stepper(
                                    "小时：\(state.preferences.eveningBriefingHour) 点",
                                    value: $state.preferences.eveningBriefingHour,
                                    in: 18...23
                                )
                                .font(.subheadline)

                                Spacer()

                                Picker("分钟", selection: $state.preferences.eveningBriefingMinute) {
                                    ForEach(minuteOptions, id: \.self) { m in
                                        Text(String(format: "%02d 分", m)).tag(m)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .frame(width: 210)
                            }
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "简报内容偏好")

                MacSettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("自定义晨报与晚报关注重点，例如：聚焦日程与未读邮件、融入天气穿衣与睡眠恢复建议。")
                            .font(.caption)
                            .foregroundStyle(secondaryInk)

                        TextEditor(text: $state.preferences.briefingPreferencesPrompt)
                            .font(.subheadline)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .frame(minHeight: 88)
                            .background(fieldFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                        HStack {
                            Button {
                                Task {
                                    isSaving = true
                                    saveFeedback = nil
                                    await state.savePreferences()
                                    isSaving = false
                                    saveFeedback = state.errorBanner == nil ? "已保存基础设置" : state.errorBanner
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    if isSaving {
                                        ProgressView().controlSize(.small)
                                    }
                                    Text(isSaving ? "正在保存..." : "保存基础设置")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .foregroundStyle(.white)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 9)
                                .background(Color(red: 0.04, green: 0.58, blue: 0.93), in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(isSaving)

                            if let feedback = saveFeedback {
                                Text(feedback)
                                    .font(.caption)
                                    .foregroundStyle(state.errorBanner == nil ? Color.green : NomiTheme.accent)
                            }

                            Spacer()
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 4. 外观

private struct MacAppearanceSettingsPane: View {
    @AppStorage(NomiAppearanceMode.storageKey) private var appearanceRawValue: String = NomiAppearanceMode.system.rawValue
    @Environment(\.colorScheme) private var colorScheme

    private var currentMode: NomiAppearanceMode {
        NomiAppearanceMode(rawValue: appearanceRawValue) ?? .system
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    var body: some View {
        MacSettingsPageContainer(title: "外观") {
            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "外观模式")

                MacSettingsCard {
                    HStack(spacing: 14) {
                        ForEach(NomiAppearanceMode.allCases) { mode in
                            let isSelected = currentMode == mode
                            Button {
                                appearanceRawValue = mode.rawValue
                                mode.applyToPlatformWindows()
                            } label: {
                                VStack(spacing: 10) {
                                    appearancePreviewThumbnail(mode)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                .stroke(
                                                    isSelected
                                                        ? Color(red: 0.04, green: 0.58, blue: 0.93)
                                                        : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)),
                                                    lineWidth: isSelected ? 2 : 0.8
                                                )
                                        )

                                    HStack(spacing: 5) {
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(Color(red: 0.04, green: 0.58, blue: 0.93))
                                        }
                                        Text(mode.title)
                                            .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                            .foregroundStyle(isSelected ? primaryInk : secondaryInk)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private func appearancePreviewThumbnail(_ mode: NomiAppearanceMode) -> some View {
        ZStack {
            switch mode {
            case .light:
                HStack(spacing: 0) {
                    Color(red: 0.92, green: 0.94, blue: 0.96)
                    LinearGradient(
                        colors: [Color(red: 0.75, green: 0.85, blue: 0.96), Color(red: 0.97, green: 0.93, blue: 0.89)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            case .dark:
                HStack(spacing: 0) {
                    Color(red: 0.11, green: 0.12, blue: 0.14)
                    LinearGradient(
                        colors: [Color(red: 0.12, green: 0.17, blue: 0.25), Color(red: 0.12, green: 0.12, blue: 0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            case .system:
                HStack(spacing: 0) {
                    Color(red: 0.92, green: 0.94, blue: 0.96)
                    LinearGradient(
                        colors: [Color(red: 0.12, green: 0.17, blue: 0.25), Color(red: 0.12, green: 0.12, blue: 0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
            }

            // Mini window chrome hint
            VStack(alignment: .leading) {
                HStack(spacing: 4) {
                    Circle().fill(Color.red.opacity(0.75)).frame(width: 6, height: 6)
                    Circle().fill(Color.yellow.opacity(0.75)).frame(width: 6, height: 6)
                    Circle().fill(Color.green.opacity(0.75)).frame(width: 6, height: 6)
                    Spacer()
                }
                .padding(8)
                Spacer()
            }
        }
        .frame(height: 82)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - 5. 通知（真实接入 macOS UNUserNotificationCenter）

private struct MacNotificationsSettingsPane: View {
    @Bindable var state: NomiAppState
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openURL) private var openURL

    @State private var authStatus: UNAuthorizationStatus = .notDetermined
    @State private var testFeedback: String?
    @State private var isSavingWebhook = false
    @State private var webhookFeedback: String?

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    private var fieldFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.06) : Color(red: 0.955, green: 0.960, blue: 0.968)
    }

    private var skyBlue: Color {
        Color(red: 0.04, green: 0.58, blue: 0.93)
    }

    private var isAuthorized: Bool {
        authStatus == .authorized || authStatus == .provisional
    }

    private var statusText: String {
        switch authStatus {
        case .authorized, .provisional: return "已允许系统通知"
        case .denied: return "已在系统设置中关闭"
        case .notDetermined: return "尚未请求权限"
        @unknown default: return "未知状态"
        }
    }

    private var statusColor: Color {
        switch authStatus {
        case .authorized, .provisional: return .green
        case .denied: return .orange
        default: return .gray
        }
    }

    var body: some View {
        MacSettingsPageContainer(title: "通知") {
            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "macOS 系统通知")

                MacSettingsCard {
                    HStack(spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(skyBlue.opacity(0.13))
                                .frame(width: 40, height: 40)
                            Image(systemName: isAuthorized ? "bell.badge.fill" : "bell.slash")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(skyBlue)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("桌面通知权限")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(primaryInk)

                            HStack(spacing: 6) {
                                Circle()
                                    .fill(statusColor)
                                    .frame(width: 7, height: 7)
                                Text(statusText)
                                    .font(.caption)
                                    .foregroundStyle(secondaryInk)
                            }
                        }

                        Spacer()

                        if authStatus == .notDetermined {
                            Button("请求权限") {
                                Task { await requestPermission() }
                            }
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(skyBlue, in: Capsule())
                            .buttonStyle(.plain)
                        } else {
                            Button("系统设置") {
                                openSystemNotificationSettings()
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(primaryInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                                in: Capsule()
                            )
                            .buttonStyle(.plain)
                        }
                    }
                }

                MacSettingsCard {
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("发送测试通知")
                                .font(.system(size: 14.5, weight: .medium))
                                .foregroundStyle(primaryInk)
                            Text(testFeedback ?? "立即发送一条本地通知，验证当前 Mac 的横幅与声音提醒是否正常")
                                .font(.caption)
                                .foregroundStyle(testFeedback != nil ? Color.green : secondaryInk)
                        }

                        Spacer()

                        Button("立即测试") {
                            Task { await sendTestNotification() }
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(
                            colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                            in: Capsule()
                        )
                        .buttonStyle(.plain)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "简报本地提醒")

                MacSettingsCard {
                    VStack(spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("早间简报提醒")
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(primaryInk)
                                Text("每天 \(state.preferences.morningScheduleText) 自动提醒查看晨报")
                                    .font(.caption)
                                    .foregroundStyle(secondaryInk)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { state.preferences.morningBriefingEnabled },
                                set: { newVal in
                                    state.preferences.morningBriefingEnabled = newVal
                                    Task { await state.savePreferences() }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        Divider()

                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("晚间简报提醒")
                                    .font(.system(size: 14.5, weight: .medium))
                                    .foregroundStyle(primaryInk)
                                Text("每天 \(state.preferences.eveningScheduleText) 自动提醒查看晚报与明日预告")
                                    .font(.caption)
                                    .foregroundStyle(secondaryInk)
                            }
                            Spacer()
                            Toggle("", isOn: Binding(
                                get: { state.preferences.eveningBriefingEnabled },
                                set: { newVal in
                                    state.preferences.eveningBriefingEnabled = newVal
                                    Task { await state.savePreferences() }
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "外部推送通道（可选）")

                MacSettingsCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Bark / ntfy Webhook URL")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(primaryInk)

                        HStack(spacing: 10) {
                            TextField("https://api.day.app/your-key/", text: $state.preferences.pushWebhookURL)
                                .textFieldStyle(.plain)
                                .font(.subheadline)
                                .foregroundStyle(primaryInk)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(fieldFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                            Button {
                                Task {
                                    isSavingWebhook = true
                                    webhookFeedback = nil
                                    await state.savePreferences()
                                    isSavingWebhook = false
                                    webhookFeedback = state.errorBanner == nil ? "已保存" : state.errorBanner
                                }
                            } label: {
                                Text(isSavingWebhook ? "保存中..." : "保存")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 8)
                                    .background(skyBlue, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(isSavingWebhook)
                        }

                        if let feedback = webhookFeedback {
                            Text(feedback)
                                .font(.caption)
                                .foregroundStyle(state.errorBanner == nil ? Color.green : NomiTheme.accent)
                        }
                    }
                }
            }
        }
        .task {
            await refreshNotificationStatus()
        }
    }

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authStatus = settings.authorizationStatus
    }

    private func requestPermission() async {
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        await refreshNotificationStatus()
    }

    private func sendTestNotification() async {
        let center = UNUserNotificationCenter.current()
        if authStatus == .notDetermined {
            await requestPermission()
        }
        guard authStatus == .authorized || authStatus == .provisional else {
            testFeedback = "未获得系统通知权限，请点击上方「系统设置」开启"
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Nomi 测试通知"
        content.body = "桌面通知通道运行正常，晨报与晚报提醒将按时送达。"
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1.5, repeats: false)
        let req = UNNotificationRequest(
            identifier: "nomi.test.\(UUID().uuidString)",
            content: content,
            trigger: trigger
        )
        do {
            try await center.add(req)
            testFeedback = "测试通知已发出（约 1 秒后弹出）"
        } catch {
            testFeedback = "发送失败：\(error.localizedDescription)"
        }
    }

    private func openSystemNotificationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            openURL(url)
        }
    }
}

// MARK: - 6. 快捷键（真实可配置的发送键位 + 应用内快捷键清单）

private struct MacShortcutsSettingsPane: View {
    @AppStorage(MacShortcutSettings.sendWithCommandEnterKey) private var sendWithCommandEnter: Bool = false
    @Environment(\.colorScheme) private var colorScheme

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    private var skyBlue: Color {
        Color(red: 0.04, green: 0.58, blue: 0.93)
    }

    private let appShortcuts: [(title: String, subtitle: String, keys: [String])] = [
        ("打开设置", "打开或聚焦独立设置窗口", ["⌘", ","]),
        ("收起 / 展开右侧面板", "切换 Today / 记忆 / Nomi 栏显示", ["⌘", "\\"]),
        ("搜索对话记录", "在左侧对话栏展开搜索框", ["⌘", "F"]),
        ("切换到 Today", "右侧面板切至每日简报", ["⌘", "1"]),
        ("切换到记忆", "右侧面板切至长期记忆与健康", ["⌘", "2"]),
        ("切换到 Nomi", "右侧面板切至状态与集成中枢", ["⌘", "3"]),
        ("同步日历并刷新简报", "立即拉取系统日程并刷新今日简报", ["⌘", "R"]),
    ]

    var body: some View {
        MacSettingsPageContainer(title: "快捷键") {
            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "发送消息方式")

                MacSettingsCard {
                    VStack(spacing: 12) {
                        sendModeRow(
                            title: "Return 发送",
                            subtitle: "按下 Return 立即发送消息，Shift + Return 换行",
                            isSelected: !sendWithCommandEnter,
                            keys: ["↩"]
                        ) {
                            sendWithCommandEnter = false
                        }

                        Divider()

                        sendModeRow(
                            title: "⌘ + Return 发送",
                            subtitle: "按下 Return 换行，⌘ + Return 发送长消息",
                            isSelected: sendWithCommandEnter,
                            keys: ["⌘", "↩"]
                        ) {
                            sendWithCommandEnter = true
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "应用内快捷键")

                MacSettingsCard {
                    VStack(spacing: 14) {
                        ForEach(Array(appShortcuts.enumerated()), id: \.offset) { idx, item in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.title)
                                        .font(.system(size: 14.5, weight: .medium))
                                        .foregroundStyle(primaryInk)
                                    Text(item.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(secondaryInk)
                                }

                                Spacer()

                                HStack(spacing: 4) {
                                    ForEach(item.keys, id: \.self) { key in
                                        keycap(key)
                                    }
                                }
                            }

                            if idx < appShortcuts.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func sendModeRow(
        title: String,
        subtitle: String,
        isSelected: Bool,
        keys: [String],
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18))
                    .foregroundStyle(isSelected ? skyBlue : secondaryInk.opacity(0.5))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 14.5, weight: .medium))
                        .foregroundStyle(primaryInk)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(secondaryInk)
                }

                Spacer()

                HStack(spacing: 4) {
                    ForEach(keys, id: \.self) { key in
                        keycap(key)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func keycap(_ label: String) -> some View {
        Text(label)
            .font(.system(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(primaryInk)
            .frame(minWidth: 24, minHeight: 24)
            .padding(.horizontal, 6)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.09) : Color(red: 0.945, green: 0.950, blue: 0.958),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .stroke(
                        colorScheme == .dark ? Color.white.opacity(0.12) : Color.black.opacity(0.08),
                        lineWidth: 0.7
                    )
            )
    }
}

// MARK: - 7. 启动与运行（真实接入 SMAppService 开机自启动）

private struct MacStartupSettingsPane: View {
    @Bindable var state: NomiAppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var loginStatus: SMAppService.Status = SMAppService.mainApp.status
    @State private var loginError: String?

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    private var isLaunchAtLoginEnabled: Bool {
        loginStatus == .enabled
    }

    private var loginStatusText: String {
        switch loginStatus {
        case .enabled: return "已开启 · 登录 macOS 时自动启动"
        case .requiresApproval: return "需在系统设置「登录项」中允许"
        case .notRegistered: return "未开启"
        case .notFound: return "未在应用包中注册"
        @unknown default: return "未知状态"
        }
    }

    private var appVersionText: String {
        NomiAppVersion.current.fullLabel
    }

    var body: some View {
        MacSettingsPageContainer(title: "启动与运行") {
            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "系统启动")

                MacSettingsCard {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(Color.green.opacity(0.14))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "power")
                                    .font(.system(size: 17, weight: .semibold))
                                    .foregroundStyle(Color(red: 0.14, green: 0.58, blue: 0.35))
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                Text("开机自动启动")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(primaryInk)

                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(isLaunchAtLoginEnabled ? Color.green : (loginStatus == .requiresApproval ? Color.orange : Color.gray.opacity(0.5)))
                                        .frame(width: 7, height: 7)
                                    Text(loginStatusText)
                                        .font(.caption)
                                        .foregroundStyle(secondaryInk)
                                }
                            }

                            Spacer()

                            Toggle("", isOn: Binding(
                                get: { isLaunchAtLoginEnabled },
                                set: { enabled in
                                    setLaunchAtLogin(enabled)
                                }
                            ))
                            .labelsHidden()
                            .toggleStyle(.switch)
                        }

                        if loginStatus == .requiresApproval {
                            HStack {
                                Text("请在 macOS「系统设置 → 通用 → 登录项」中允许 Nomi 在后台启动。")
                                    .font(.caption)
                                    .foregroundStyle(Color.orange)
                                Spacer()
                                Button("打开登录项设置") {
                                    SMAppService.openSystemSettingsLoginItems()
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(Color(red: 0.04, green: 0.58, blue: 0.93))
                                .buttonStyle(.plain)
                            }
                        }

                        if let loginError {
                            Text(loginError)
                                .font(.caption)
                                .foregroundStyle(Color.orange)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "服务与版本")

                MacSettingsCard {
                    VStack(spacing: 12) {
                        HStack {
                            Text("云端服务状态")
                                .font(.subheadline)
                                .foregroundStyle(secondaryInk)
                            Spacer()
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(state.isConnected ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(state.isConnected ? "已连接" : "未连接")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(primaryInk)
                            }
                        }

                        Divider()

                        HStack {
                            Text("Nomi 客户端版本")
                                .font(.subheadline)
                                .foregroundStyle(secondaryInk)
                            Spacer()
                            Text(appVersionText)
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(primaryInk)
                        }
                    }
                }
            }
        }
        .onAppear {
            loginStatus = SMAppService.mainApp.status
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        loginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            loginError = "更新开机启动失败：\(error.localizedDescription)"
        }
        loginStatus = SMAppService.mainApp.status
    }
}

// MARK: - 关于 Nomi

private struct MacAboutSettingsPane: View {
    @Bindable var state: NomiAppState
    @Environment(\.colorScheme) private var colorScheme
    private let appVersion = NomiAppVersion.current

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.48, green: 0.50, blue: 0.54)
    }

    var body: some View {
        MacSettingsPageContainer(title: "关于") {
            MacSettingsCard {
                HStack(spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(NomiTheme.accentSoft)
                            .frame(width: 56, height: 56)
                        Image(systemName: "sparkles")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(NomiTheme.accent)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Nomi")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(primaryInk)
                        Text("24h 主动式个人 AI 助手")
                            .font(.subheadline)
                            .foregroundStyle(secondaryInk)
                    }

                    Spacer()

                    Text(appVersion.shortLabel)
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .foregroundStyle(NomiTheme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(NomiTheme.accentSoft, in: Capsule())
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                MacSettingsSectionHeader(title: "版本信息")

                MacSettingsCard {
                    VStack(spacing: 12) {
                        HStack {
                            Text("客户端版本")
                                .font(.subheadline)
                                .foregroundStyle(secondaryInk)
                            Spacer()
                            Text(appVersion.shortLabel)
                                .font(.subheadline.weight(.medium).monospacedDigit())
                                .foregroundStyle(primaryInk)
                        }

                        Divider()

                        HStack {
                            Text("构建版本")
                                .font(.subheadline)
                                .foregroundStyle(secondaryInk)
                            Spacer()
                            Text("Build \(appVersion.buildNumber)")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(primaryInk)
                        }

                        Divider()

                        HStack {
                            Text("服务端版本")
                                .font(.subheadline)
                                .foregroundStyle(secondaryInk)
                            Spacer()
                            Text(state.serverVersion.map { "v\($0)" } ?? (state.isConnected ? "已连接" : "未连接"))
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(primaryInk)
                        }

                        Divider()

                        HStack {
                            Text("云端服务状态")
                                .font(.subheadline)
                                .foregroundStyle(secondaryInk)
                            Spacer()
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(state.isConnected ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(state.isConnected ? "已连接" : "未连接")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(primaryInk)
                            }
                        }
                    }
                }
            }
        }
    }
}
#endif
