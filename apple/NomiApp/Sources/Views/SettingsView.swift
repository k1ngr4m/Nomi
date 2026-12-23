import SwiftUI
import NomiCore

struct SettingsView: View {
    @Bindable var state: NomiAppState
    var isEmbedded: Bool = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage(NomiAppearanceMode.storageKey) private var appearanceRawValue: String = NomiAppearanceMode.system.rawValue

    private var appearanceMode: NomiAppearanceMode {
        NomiAppearanceMode(rawValue: appearanceRawValue) ?? .system
    }

    var body: some View {
        NavigationStack {
            Form {
                if let user = state.currentUser {
                    Section("Nomi 账号") {
                        NavigationLink {
                            AccountDetailView(
                                state: state,
                                onLoggedOut: {
                                    if !isEmbedded {
                                        dismiss()
                                    }
                                }
                            )
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(NomiTheme.accentSoft)
                                        .frame(width: 44, height: 44)
                                    Text(String(user.displayName.prefix(1)).uppercased())
                                        .font(.headline)
                                        .foregroundStyle(NomiTheme.accent)
                                }
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(user.displayName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(NomiTheme.inkPrimary)
                                        if user.hasAppleLinked {
                                            Label("Apple", systemImage: "apple.logo")
                                                .font(.caption2)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(NomiTheme.surface, in: Capsule())
                                                .foregroundStyle(NomiTheme.inkSecondary)
                                        }
                                    }
                                    Text(user.accountLabel)
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                Circle()
                                    .fill(state.isConnected ? Color.green : Color.orange)
                                    .frame(width: 8, height: 8)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }

                Section("模型") {
                    NavigationLink {
                        ModelProvidersSettingsView(state: state)
                    } label: {
                        HStack {
                            Label("模型供应商", systemImage: "cpu")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            let defaultProvider = state.providers.first(where: \.isDefault) ?? state.providers.first
                            Text(defaultProvider?.chatModel ?? "未配置")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .lineLimit(1)
                        }
                    }
                }

                Section("连接器") {
                    NavigationLink {
                        IntegrationsHubView(state: state)
                    } label: {
                        Label("应用与集成", systemImage: "square.grid.2x2")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkPrimary)
                    }

                    NavigationLink {
                        ConnectedDevicesView(state: state)
                    } label: {
                        HStack {
                            Label("连接设备", systemImage: "laptopcomputer.and.iphone")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            if !state.connectedDevices.isEmpty {
                                let onlineCount = state.connectedDevices.filter(\.isOnline).count
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(onlineCount > 0 ? Color.green : Color.gray.opacity(0.5))
                                        .frame(width: 7, height: 7)
                                    Text("\(state.connectedDevices.count) 台设备")
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                            }
                        }
                    }

                    NavigationLink {
                        SkillsHubView(state: state)
                    } label: {
                        HStack {
                            Label("技能", systemImage: "wand.and.stars")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            if !state.skills.isEmpty {
                                Text("\(state.enabledSkills.count) 个已启用")
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                        }
                    }
                }

                Section("系统设置") {
                    NavigationLink {
                        PreferencesSettingsView(state: state)
                    } label: {
                        Label("基础设置", systemImage: "slider.horizontal.3")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkPrimary)
                    }

                    NavigationLink {
                        AppearanceSettingsView()
                    } label: {
                        HStack {
                            Label("外观", systemImage: appearanceMode.iconName)
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            Text(appearanceMode.title)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                    }
                }

                Section("关于") {
                    NavigationLink {
                        AboutNomiView(state: state)
                    } label: {
                        HStack {
                            Label("关于 Nomi", systemImage: "info.circle")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            Text(NomiAppVersion.current.shortLabel)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(isEmbedded ? "我的" : "设置")
            .toolbar {
                if !isEmbedded {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }
}

// MARK: - 关于 Nomi

struct AboutNomiView: View {
    @Bindable var state: NomiAppState
    private let appVersion = NomiAppVersion.current

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                VStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: [
                                        NomiTheme.accent.opacity(0.22),
                                        NomiTheme.accentSoft
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                            )
                            .frame(width: 76, height: 76)
                            .overlay(
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .stroke(NomiTheme.accent.opacity(0.28), lineWidth: 1)
                            )

                        Image(systemName: "sparkles")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(NomiTheme.accent)
                    }

                    VStack(spacing: 4) {
                        Text("Nomi")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        Text("24h 主动式个人 AI 助手")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    Text(appVersion.fullLabel)
                        .font(.caption.weight(.medium).monospacedDigit())
                        .foregroundStyle(NomiTheme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(NomiTheme.accentSoft, in: Capsule())
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .padding(.horizontal, 16)
                .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(NomiTheme.hairline, lineWidth: 0.65)
                )

                VStack(alignment: .leading, spacing: 8) {
                    Text("版本信息")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    VStack(spacing: 0) {
                        versionRow(title: "客户端版本", value: appVersion.shortLabel)
                        rowDivider
                        versionRow(title: "构建版本", value: "Build \(appVersion.buildNumber)")
                        rowDivider
                        versionRow(
                            title: "服务端版本",
                            value: state.serverVersion.map { "v\($0)" } ?? (state.isConnected ? "已连接" : "未连接")
                        )
                        rowDivider
                        HStack {
                            Text("云端状态")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkSecondary)
                            Spacer(minLength: 16)
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(state.isConnected ? Color.green : Color.orange)
                                    .frame(width: 7, height: 7)
                                Text(state.isConnected ? "已连接" : "未连接")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 13)
                    }
                    .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.65)
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 32)
        }
        .background(NomiTheme.canvas)
        .navigationTitle("关于")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func versionRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
            Spacer(minLength: 16)
            Text(value)
                .font(.subheadline.weight(.medium).monospacedDigit())
                .foregroundStyle(NomiTheme.inkPrimary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var rowDivider: some View {
        Divider()
            .overlay(NomiTheme.hairline.opacity(0.7))
            .padding(.leading, 16)
    }
}

// MARK: - 账号详情页

struct AccountDetailView: View {
    @Bindable var state: NomiAppState
    var onLoggedOut: () -> Void = {}

    @State private var showChangePasswordSheet: Bool = false
    @State private var showLogoutConfirm: Bool = false

    private static let joinedDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy 年 M 月 d 日"
        return formatter
    }()

    var body: some View {
        ScrollView {
            if let user = state.currentUser {
                VStack(spacing: 20) {
                    profileHeroCard(user: user)
                    accountInfoSection(user: user)
                    securitySection(user: user)
                    signOutSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 32)
            }
        }
        .background(NomiTheme.canvas)
        .navigationTitle("Nomi 账号")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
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

    private func profileHeroCard(user: NomiUser) -> some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                NomiTheme.accent.opacity(0.24),
                                NomiTheme.accentSoft
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 78, height: 78)
                    .overlay(
                        Circle()
                            .stroke(NomiTheme.accent.opacity(0.28), lineWidth: 1)
                    )

                Text(String(user.displayName.prefix(1)).uppercased())
                    .font(.system(size: 32, weight: .semibold, design: .rounded))
                    .foregroundStyle(NomiTheme.accent)
            }

            VStack(spacing: 4) {
                Text(user.displayName)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text(user.accountLabel)
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(state.isConnected ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(state.isConnected ? "云端已连接" : "未连接")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(NomiTheme.surface, in: Capsule())

                if user.hasAppleLinked {
                    Label("Apple ID", systemImage: "apple.logo")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(NomiTheme.surface, in: Capsule())
                }

                if user.isAdmin {
                    Text("管理员")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.accent)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(NomiTheme.accentSoft, in: Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.65)
        )
    }

    private func accountInfoSection(user: NomiUser) -> some View {
        let authMethods: String = {
            var methods: [String] = []
            if user.hasAppleLinked { methods.append("Apple ID") }
            if user.hasPassword { methods.append("密码") }
            return methods.isEmpty ? "已登录" : methods.joined(separator: " · ")
        }()

        return VStack(alignment: .leading, spacing: 8) {
            Text("账号信息")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)
                .padding(.leading, 6)

            VStack(spacing: 0) {
                infoRow(title: "昵称", value: user.displayName)

                if let email = user.email, !email.isEmpty {
                    rowDivider
                    infoRow(title: "邮箱", value: email)
                }

                if let username = user.username, !username.isEmpty {
                    rowDivider
                    infoRow(title: "用户名", value: "@\(username)")
                }

                rowDivider
                infoRow(title: "登录方式", value: authMethods)

                rowDivider
                infoRow(title: "加入时间", value: Self.joinedDateFormatter.string(from: user.createdAt))
            }
            .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(NomiTheme.hairline, lineWidth: 0.65)
            )
        }
    }

    private func infoRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
            Spacer(minLength: 16)
            Text(value)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
    }

    private var rowDivider: some View {
        Divider()
            .overlay(NomiTheme.hairline.opacity(0.7))
            .padding(.leading, 16)
    }

    private func securitySection(user: NomiUser) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("登录与安全")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)
                .padding(.leading, 6)

            Button {
                showChangePasswordSheet = true
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(NomiTheme.accentSoft)
                            .frame(width: 40, height: 40)
                        Image(systemName: "key.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(NomiTheme.accent)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(user.hasPassword ? "修改密码" : "设置登录密码")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        Text(
                            user.hasPassword
                                ? "定期更新密码以保护云端记忆与对话安全"
                                : "设置密码后可使用邮箱在其他设备登录"
                        )
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    }

                    Spacer()

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary.opacity(0.65))
                }
                .padding(14)
                .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(NomiTheme.hairline, lineWidth: 0.65)
                )
            }
            .buttonStyle(.plain)
        }
    }

    private var signOutSection: some View {
        VStack(spacing: 8) {
            Button(role: .destructive) {
                showLogoutConfirm = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "rectangle.portrait.and.arrow.right")
                        .font(.subheadline.weight(.semibold))
                    Text("退出登录")
                        .font(.subheadline.weight(.semibold))
                }
                .foregroundStyle(Color.red)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 14)
                .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.red.opacity(0.22), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)

            Text("退出后需要重新登录，云端记忆与对话不会丢失。")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
        }
        .padding(.top, 6)
    }
}

// MARK: - 修改 / 设置密码

struct ChangePasswordSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var currentPassword: String = ""
    @State private var newPassword: String = ""
    @State private var confirmPassword: String = ""
    @State private var isSaving: Bool = false
    @State private var errorMessage: String?

    private var requiresCurrentPassword: Bool {
        state.currentUser?.hasPassword ?? true
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if requiresCurrentPassword {
                        SecureField("当前密码", text: $currentPassword)
                    }
                    SecureField("新密码（至少 6 位）", text: $newPassword)
                    SecureField("确认新密码", text: $confirmPassword)
                } footer: {
                    if !requiresCurrentPassword {
                        Text("设置密码后，除了 Sign in with Apple，你也可以直接通过邮箱和密码在其他设备上登录。")
                            .font(.caption)
                    }
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(Color.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(requiresCurrentPassword ? "修改密码" : "设置登录密码")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中..." : "保存") {
                        Task { await submit() }
                    }
                    .disabled(isSaving)
                    .tint(NomiTheme.accent)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 280)
        #endif
    }

    private func submit() async {
        errorMessage = nil
        if requiresCurrentPassword && currentPassword.isEmpty {
            errorMessage = "请输入当前密码"
            return
        }
        guard newPassword.count >= 6 else {
            errorMessage = "新密码长度至少需要 6 位"
            return
        }
        guard newPassword == confirmPassword else {
            errorMessage = "两次输入的新密码不一致"
            return
        }

        isSaving = true
        let err = await state.changePassword(
            currentPassword: currentPassword,
            newPassword: newPassword
        )
        isSaving = false
        if let err {
            errorMessage = err
        } else {
            dismiss()
        }
    }
}

// MARK: - 二级设置：基础设置

private struct PreferencesSettingsView: View {
    @Bindable var state: NomiAppState

    @State private var isSaving: Bool = false
    @State private var saveFeedback: String?
    private let minuteOptions = [0, 15, 30, 45]

    var body: some View {
        Form {
            Section("个人信息") {
                TextField("称呼", text: $state.preferences.userName)
                TextField("可选推送 Webhook (Bark / ntfy)", text: $state.preferences.pushWebhookURL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif
            }

            Section("早间简报（晨报）") {
                Toggle("自动生成早间简报", isOn: $state.preferences.morningBriefingEnabled)
                if state.preferences.morningBriefingEnabled {
                    Stepper("小时：\(state.preferences.briefingHour) 点", value: $state.preferences.briefingHour, in: 5...12)
                    Picker("分钟", selection: $state.preferences.briefingMinute) {
                        ForEach(minuteOptions, id: \.self) { m in
                            Text(String(format: "%02d 分", m)).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section("晚间简报（晚报）") {
                Toggle("自动生成晚间简报", isOn: $state.preferences.eveningBriefingEnabled)
                if state.preferences.eveningBriefingEnabled {
                    Stepper("小时：\(state.preferences.eveningBriefingHour) 点", value: $state.preferences.eveningBriefingHour, in: 18...23)
                    Picker("分钟", selection: $state.preferences.eveningBriefingMinute) {
                        ForEach(minuteOptions, id: \.self) { m in
                            Text(String(format: "%02d 分", m)).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                }
            }

            Section {
                TextEditor(text: $state.preferences.briefingPreferencesPrompt)
                    .frame(minHeight: 80)
                    .font(.subheadline)
            } header: {
                Text("简报内容偏好")
            } footer: {
                Text("自定义晨报与晚报关注重点，例如：聚焦日程与未读邮件、融入天气穿衣与睡眠恢复建议。")
            }

            Section {
                HStack {
                    Button(isSaving ? "正在保存..." : "保存基础设置") {
                        Task {
                            isSaving = true
                            saveFeedback = nil
                            await state.savePreferences()
                            isSaving = false
                            saveFeedback = state.errorBanner == nil ? "已保存基础设置" : state.errorBanner
                        }
                    }
                    .disabled(isSaving)
                    .tint(NomiTheme.accent)

                    Spacer()

                    if isSaving {
                        ProgressView().controlSize(.small)
                    } else if let feedback = saveFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(state.errorBanner == nil ? Color.green : NomiTheme.accent)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("基础设置")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

// MARK: - 二级设置：外观

private struct AppearanceSettingsView: View {
    @AppStorage(NomiAppearanceMode.storageKey) private var appearanceRawValue: String = NomiAppearanceMode.system.rawValue

    private var currentMode: NomiAppearanceMode {
        NomiAppearanceMode(rawValue: appearanceRawValue) ?? .system
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("外观模式")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    HStack(spacing: 12) {
                        ForEach(NomiAppearanceMode.allCases) { mode in
                            let isSelected = currentMode == mode
                            Button {
                                appearanceRawValue = mode.rawValue
                                mode.applyToPlatformWindows()
                            } label: {
                                VStack(spacing: 10) {
                                    appearancePreviewCard(mode)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                .stroke(
                                                    isSelected ? NomiTheme.accent : NomiTheme.hairline,
                                                    lineWidth: isSelected ? 2 : 0.75
                                                )
                                        )

                                    HStack(spacing: 4) {
                                        if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.caption)
                                                .foregroundStyle(NomiTheme.accent)
                                        }
                                        Text(mode.title)
                                            .font(.caption.weight(isSelected ? .semibold : .medium))
                                            .foregroundStyle(isSelected ? NomiTheme.inkPrimary : NomiTheme.inkSecondary)
                                    }
                                }
                                .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                    .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.65)
                    )
                }

                VStack(spacing: 0) {
                    ForEach(Array(NomiAppearanceMode.allCases.enumerated()), id: \.element.id) { index, mode in
                        let isSelected = currentMode == mode
                        if index > 0 {
                            Divider()
                                .overlay(NomiTheme.hairline.opacity(0.7))
                                .padding(.leading, 52)
                        }
                        Button {
                            appearanceRawValue = mode.rawValue
                            mode.applyToPlatformWindows()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: mode.iconName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(isSelected ? NomiTheme.accent : NomiTheme.inkSecondary)
                                    .frame(width: 24)

                                Text(mode.title)
                                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                                    .foregroundStyle(NomiTheme.inkPrimary)

                                Spacer()

                                if isSelected {
                                    Image(systemName: "checkmark")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(NomiTheme.accent)
                                }
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 14)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(NomiTheme.hairline, lineWidth: 0.65)
                )
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            .padding(.bottom, 28)
        }
        .background(NomiTheme.canvas)
        .navigationTitle("外观")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func appearancePreviewCard(_ mode: NomiAppearanceMode) -> some View {
        ZStack {
            switch mode {
            case .light:
                Color(red: 0.980, green: 0.973, blue: 0.961)
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(red: 0.929, green: 0.906, blue: 0.878))
                        .frame(width: 36, height: 8)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.white)
                        .frame(height: 16)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(red: 0.953, green: 0.937, blue: 0.918))
                        .frame(width: 48, height: 10)
                }
                .padding(10)
            case .dark:
                Color(red: 0.086, green: 0.082, blue: 0.078)
                VStack(alignment: .leading, spacing: 6) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(Color(red: 0.247, green: 0.173, blue: 0.141))
                        .frame(width: 36, height: 8)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(red: 0.165, green: 0.157, blue: 0.145))
                        .frame(height: 16)
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color(red: 0.129, green: 0.122, blue: 0.114))
                        .frame(width: 48, height: 10)
                }
                .padding(10)
            case .system:
                HStack(spacing: 0) {
                    Color(red: 0.980, green: 0.973, blue: 0.961)
                    Color(red: 0.086, green: 0.082, blue: 0.078)
                }
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 5) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color(red: 0.929, green: 0.906, blue: 0.878))
                            .frame(height: 8)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white)
                            .frame(height: 16)
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color(red: 0.247, green: 0.173, blue: 0.141))
                            .frame(height: 8)
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color(red: 0.165, green: 0.157, blue: 0.145))
                            .frame(height: 16)
                    }
                }
                .padding(10)
            }
        }
        .frame(height: 76)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - 共享供应商预设与品牌图标组件

struct NomiProviderPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let providerType: String
    let baseURL: String
    let defaultModel: String
    let assetName: String?

    static let allPresets: [NomiProviderPreset] = [
        NomiProviderPreset(
            id: "openai",
            name: "OpenAI",
            providerType: "openai_compatible",
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            assetName: "ProviderOpenAI"
        ),
        NomiProviderPreset(
            id: "deepseek",
            name: "DeepSeek",
            providerType: "openai_compatible",
            baseURL: "https://api.deepseek.com/v1",
            defaultModel: "deepseek-chat",
            assetName: "ProviderDeepSeek"
        ),
        NomiProviderPreset(
            id: "claude",
            name: "Claude",
            providerType: "anthropic",
            baseURL: "https://api.anthropic.com",
            defaultModel: "claude-3-5-sonnet-latest",
            assetName: "ProviderClaude"
        ),
        NomiProviderPreset(
            id: "gemini",
            name: "Gemini",
            providerType: "gemini",
            baseURL: "https://generativelanguage.googleapis.com/v1beta",
            defaultModel: "gemini-2.0-flash",
            assetName: "ProviderGemini"
        ),
        NomiProviderPreset(
            id: "custom",
            name: "自定义供应商",
            providerType: "openai_compatible",
            baseURL: "https://api.openai.com/v1",
            defaultModel: "gpt-4o-mini",
            assetName: nil
        ),
    ]
}

struct NomiProviderLogoBadge: View {
    let assetName: String?
    var fallbackSymbol: String = "slider.horizontal.3"
    var size: CGFloat = 40

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            if let assetName {
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(Color.white)
                    .frame(width: size, height: size)
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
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
                RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.10) : Color(red: 0.94, green: 0.945, blue: 0.96))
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

// MARK: - 二级设置：模型供应商（iOS 现代卡片流）

private struct ModelProvidersSettingsView: View {
    @Bindable var state: NomiAppState
    @Environment(\.colorScheme) private var colorScheme

    @State private var showAddProviderSheet: Bool = false
    @State private var editingProvider: ModelProvider?
    @State private var switchingDefaultID: String?
    @State private var providerToDelete: ModelProvider?

    private var canvasColor: Color {
        colorScheme == .dark
            ? Color(red: 0.075, green: 0.078, blue: 0.090)
            : Color(red: 0.957, green: 0.957, blue: 0.965)
    }

    private var cardFill: Color {
        colorScheme == .dark
            ? Color(red: 0.135, green: 0.142, blue: 0.160)
            : Color.white
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.10, green: 0.11, blue: 0.13)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.58) : Color(red: 0.50, green: 0.52, blue: 0.56)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Configured Providers Card
                VStack(alignment: .leading, spacing: 10) {
                    if state.providers.isEmpty {
                        VStack(spacing: 10) {
                            Image(systemName: "cpu")
                                .font(.title2)
                                .foregroundStyle(secondaryInk.opacity(0.6))
                            Text("尚未配置模型供应商")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(primaryInk)
                            Text("点击下方「添加大模型供应商」接入 OpenAI、DeepSeek、Claude 或 Gemini。")
                                .font(.caption)
                                .foregroundStyle(secondaryInk)
                                .multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 30)
                        .padding(.horizontal, 20)
                        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                    } else {
                        VStack(spacing: 0) {
                            ForEach(Array(state.providers.enumerated()), id: \.element.id) { index, provider in
                                configuredProviderRow(provider)

                                if index < state.providers.count - 1 {
                                    Divider()
                                        .padding(.leading, 72)
                                }
                            }
                        }
                        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardBorder, lineWidth: 0.7))

                        Text("点击右侧圆点可一键切换默认模型，点击行可编辑配置或长按删除。")
                            .font(.caption)
                            .foregroundStyle(secondaryInk)
                            .padding(.horizontal, 6)
                    }
                }

                // Add Provider Section (Matches Screenshot 1 bottom card)
                VStack(alignment: .leading, spacing: 10) {
                    Text("自主接入模型")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(secondaryInk)
                        .padding(.leading, 6)

                    Button {
                        showAddProviderSheet = true
                    } label: {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color(red: 0.955, green: 0.958, blue: 0.968))
                                    .frame(width: 40, height: 40)
                                Image(systemName: "plus")
                                    .font(.system(size: 18, weight: .medium))
                                    .foregroundStyle(primaryInk)
                            }

                            Text("添加大模型供应商")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(primaryInk)

                            Spacer()
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 15)
                        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)

                    Text("支持接入 OpenAI、DeepSeek、Claude、Gemini 及任意 OpenAI 兼容接口。")
                        .font(.caption)
                        .foregroundStyle(secondaryInk)
                        .padding(.horizontal, 6)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
        .background(canvasColor.ignoresSafeArea())
        .navigationTitle("模型")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $showAddProviderSheet) {
            ProviderEditorSheet(state: state, editingProvider: nil)
                #if os(iOS)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                #endif
        }
        .sheet(item: $editingProvider) { provider in
            ProviderEditorSheet(state: state, editingProvider: provider)
                #if os(iOS)
                .presentationDragIndicator(.visible)
                .presentationCornerRadius(28)
                #endif
        }
        .confirmationDialog(
            "确认删除「\(providerToDelete?.name ?? "")」？",
            isPresented: Binding(
                get: { providerToDelete != nil },
                set: { if !$0 { providerToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除供应商", role: .destructive) {
                if let target = providerToDelete {
                    providerToDelete = nil
                    Task { await state.deleteProvider(target) }
                }
            }
            Button("取消", role: .cancel) {
                providerToDelete = nil
            }
        } message: {
            Text("删除后将移除该供应商配置，已保存的对话与记忆不会受影响。")
        }
    }

    private func configuredProviderRow(_ provider: ModelProvider) -> some View {
        HStack(spacing: 14) {
            Button {
                editingProvider = provider
            } label: {
                HStack(spacing: 14) {
                    NomiProviderLogoBadge(
                        assetName: NomiProviderLogoBadge.assetName(for: provider),
                        fallbackSymbol: "cpu",
                        size: 40
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 7) {
                            Text(provider.name)
                                .font(.system(size: 15.5, weight: .semibold))
                                .foregroundStyle(primaryInk)
                                .lineLimit(1)

                            if provider.isDefault {
                                Text("默认")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(secondaryInk)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.05),
                                        in: Capsule()
                                    )
                            }
                        }

                        Text("\(provider.chatModel) · \(provider.apiKeyMasked)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(secondaryInk)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            // Quick default radio toggle
            Button {
                guard !provider.isDefault, switchingDefaultID == nil else { return }
                Task { await setAsDefault(provider) }
            } label: {
                if switchingDefaultID == provider.id {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 22, height: 22)
                } else {
                    providerRadioCircle(isSelected: provider.isDefault)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(provider.isDefault ? "当前默认模型" : "设为默认模型")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .contextMenu {
            Button {
                editingProvider = provider
            } label: {
                Label("编辑配置", systemImage: "pencil")
            }
            if !provider.isDefault {
                Button {
                    Task { await setAsDefault(provider) }
                } label: {
                    Label("设为默认模型", systemImage: "checkmark.circle")
                }
            }
            Divider()
            Button(role: .destructive) {
                providerToDelete = provider
            } label: {
                Label("删除供应商", systemImage: "trash")
            }
        }
    }

    private func providerRadioCircle(isSelected: Bool) -> some View {
        ZStack {
            if isSelected {
                Circle()
                    .fill(colorScheme == .dark ? Color.white : Color(red: 0.12, green: 0.13, blue: 0.15))
                    .frame(width: 21, height: 21)
                Circle()
                    .fill(colorScheme == .dark ? Color(red: 0.12, green: 0.13, blue: 0.15) : Color.white)
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .stroke(secondaryInk.opacity(0.42), lineWidth: 1.5)
                    .frame(width: 21, height: 21)
            }
        }
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }

    private func setAsDefault(_ provider: ModelProvider) async {
        switchingDefaultID = provider.id
        defer { switchingDefaultID = nil }
        let draft = ModelProviderDraft(
            name: provider.name,
            providerType: provider.providerType,
            baseURL: provider.baseURL,
            apiKey: "",
            chatModel: provider.chatModel,
            embeddingModel: provider.embeddingModel,
            isDefault: true
        )
        await state.updateProvider(id: provider.id, draft: draft)
    }
}

// MARK: - 添加 / 编辑模型供应商 Sheet（匹配移动端参考图 2 & 3）

struct ProviderEditorSheet: View {
    @Bindable var state: NomiAppState
    let editingProvider: ModelProvider?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedPreset: NomiProviderPreset?

    private var canvasColor: Color {
        colorScheme == .dark
            ? Color(red: 0.082, green: 0.086, blue: 0.098)
            : Color(red: 0.960, green: 0.960, blue: 0.968)
    }

    private var cardFill: Color {
        colorScheme == .dark
            ? Color(red: 0.138, green: 0.145, blue: 0.165)
            : Color.white
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.10, green: 0.11, blue: 0.13)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.58) : Color(red: 0.50, green: 0.52, blue: 0.56)
    }

    var body: some View {
        Group {
            if let editingProvider {
                MobileProviderDetailForm(
                    state: state,
                    editingProvider: editingProvider,
                    preset: nil,
                    leadingIcon: "xmark",
                    onBackOrClose: { dismiss() },
                    onSaved: { dismiss() }
                )
            } else if let preset = selectedPreset {
                MobileProviderDetailForm(
                    state: state,
                    editingProvider: nil,
                    preset: preset,
                    leadingIcon: "chevron.left",
                    onBackOrClose: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedPreset = nil
                        }
                    },
                    onSaved: { dismiss() }
                )
                .transition(.move(edge: .trailing).combined(with: .opacity))
            } else {
                presetPickerView
                    .transition(.opacity)
            }
        }
        .background(canvasColor.ignoresSafeArea())
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 500)
        #endif
    }

    // MARK: Sheet Step 1 - Provider Picker (Matches Reference Screenshot 2)

    private var presetPickerView: some View {
        VStack(spacing: 0) {
            // Custom Sheet Header: Circular X + Centered Title
            ZStack {
                Text("添加大模型供应商")
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(primaryInk)

                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(primaryInk)
                            .frame(width: 36, height: 36)
                            .background(cardFill, in: Circle())
                            .overlay(Circle().stroke(cardBorder, lineWidth: 0.8))
                            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.2 : 0.05), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)

                    Spacer()
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 16)

            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(NomiProviderPreset.allPresets.enumerated()), id: \.element.id) { index, preset in
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedPreset = preset
                            }
                        } label: {
                            HStack(spacing: 14) {
                                NomiProviderLogoBadge(
                                    assetName: preset.assetName,
                                    fallbackSymbol: "slider.horizontal.3",
                                    size: 38
                                )

                                Text(preset.name)
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(primaryInk)

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(secondaryInk.opacity(0.65))
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 15)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if index < NomiProviderPreset.allPresets.count - 1 {
                            Divider()
                                .padding(.leading, 68)
                        }
                    }
                }
                .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
        }
    }
}

// MARK: - Sheet Step 2: 具体供应商配置页（匹配移动端参考图 3）

private struct MobileProviderDetailForm: View {
    @Bindable var state: NomiAppState
    let editingProvider: ModelProvider?
    let preset: NomiProviderPreset?
    let leadingIcon: String
    let onBackOrClose: () -> Void
    let onSaved: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    @State private var draft = ModelProviderDraft()
    @State private var availableModels: [String] = []
    @State private var isLoadingModels = false
    @State private var modelsSourceNote: String?
    @State private var useCustomModelInput = false
    @State private var revealAPIKey = false
    @State private var isSaving = false

    private var cardFill: Color {
        colorScheme == .dark
            ? Color(red: 0.138, green: 0.145, blue: 0.165)
            : Color.white
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04)
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.10, green: 0.11, blue: 0.13)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.58) : Color(red: 0.50, green: 0.52, blue: 0.56)
    }

    private var titleText: String {
        if let editingProvider { return editingProvider.name }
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
        VStack(spacing: 0) {
            // Top Bar: Circular Back/Close + Centered Title + Circular Checkmark Submit (Matches Screenshot 3)
            ZStack {
                Text(titleText)
                    .font(.system(size: 16.5, weight: .semibold))
                    .foregroundStyle(primaryInk)

                HStack {
                    Button(action: onBackOrClose) {
                        Image(systemName: leadingIcon)
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(primaryInk)
                            .frame(width: 36, height: 36)
                            .background(cardFill, in: Circle())
                            .overlay(Circle().stroke(cardBorder, lineWidth: 0.8))
                            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.2 : 0.05), radius: 5, y: 2)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        Task { await saveAndDismiss() }
                    } label: {
                        Group {
                            if isSaving {
                                ProgressView()
                                    .controlSize(.small)
                            } else {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(
                                        canSave
                                            ? (colorScheme == .dark ? Color(red: 0.10, green: 0.11, blue: 0.13) : Color.white)
                                            : secondaryInk.opacity(0.6)
                                    )
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(
                            canSave
                                ? (colorScheme == .dark ? Color.white : Color(red: 0.12, green: 0.13, blue: 0.15))
                                : (colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08)),
                            in: Circle()
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave || isSaving)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 18)
            .padding(.bottom, 14)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    // Section 1: API 密钥
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("API 密钥")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(secondaryInk)
                                .padding(.leading, 4)

                            Spacer()

                            Button {
                                Task { await loadLiveModels() }
                            } label: {
                                HStack(spacing: 5) {
                                    if isLoadingModels {
                                        ProgressView().controlSize(.mini)
                                    }
                                    Text(isLoadingModels ? "拉取中..." : "拉取模型")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(secondaryInk)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(isLoadingModels)
                            .padding(.trailing, 4)
                        }

                        HStack(spacing: 10) {
                            Group {
                                if revealAPIKey {
                                    TextField(
                                        editingProvider == nil ? "输入 API Key" : "留空则保持原 Key 不变",
                                        text: $draft.apiKey
                                    )
                                } else {
                                    SecureField(
                                        editingProvider == nil ? "输入 API Key" : "留空则保持原 Key 不变",
                                        text: $draft.apiKey
                                    )
                                }
                            }
                            .textFieldStyle(.plain)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                            .font(.system(size: 15))
                            .foregroundStyle(primaryInk)

                            Button {
                                revealAPIKey.toggle()
                            } label: {
                                Image(systemName: revealAPIKey ? "eye" : "eye.slash")
                                    .font(.system(size: 16))
                                    .foregroundStyle(secondaryInk)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 15)
                        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardBorder, lineWidth: 0.7))

                        if let note = modelsSourceNote {
                            Text(note)
                                .font(.caption)
                                .foregroundStyle(secondaryInk)
                                .padding(.leading, 6)
                        }
                    }

                    // Section 2: 选择模型
                    VStack(alignment: .leading, spacing: 10) {
                        Text("选择模型")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(secondaryInk)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            ForEach(displayedModels, id: \.self) { model in
                                let isSelected = !useCustomModelInput && draft.chatModel == model
                                Button {
                                    useCustomModelInput = false
                                    draft.chatModel = model
                                } label: {
                                    HStack(spacing: 12) {
                                        Text(model)
                                            .font(.system(size: 15, weight: isSelected ? .medium : .regular))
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

                            VStack(alignment: .leading, spacing: 10) {
                                Button {
                                    useCustomModelInput = true
                                } label: {
                                    HStack(spacing: 12) {
                                        Text("自定义模型 ID")
                                            .font(.system(size: 15, weight: useCustomModelInput ? .medium : .regular))
                                            .foregroundStyle(primaryInk)
                                        Spacer()
                                        radioIndicator(isSelected: useCustomModelInput)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if useCustomModelInput {
                                    TextField("输入自定义模型 ID", text: $draft.chatModel)
                                        .textFieldStyle(.plain)
                                        .autocorrectionDisabled()
                                        #if os(iOS)
                                        .textInputAutocapitalization(.never)
                                        #endif
                                        .font(.system(size: 14.5))
                                        .foregroundStyle(primaryInk)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 10)
                                        .background(
                                            colorScheme == .dark ? Color.white.opacity(0.06) : Color(red: 0.955, green: 0.960, blue: 0.968),
                                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        )
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 15)
                        }
                        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                    }

                    // Section 3: 供应商信息
                    VStack(alignment: .leading, spacing: 10) {
                        Text("供应商信息")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(secondaryInk)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            fieldRow(label: "名称") {
                                TextField("供应商名称", text: $draft.name)
                                    .textFieldStyle(.plain)
                                    .font(.system(size: 15))
                                    .foregroundStyle(primaryInk)
                            }

                            Divider().padding(.leading, 18)

                            VStack(alignment: .leading, spacing: 10) {
                                Text("接口协议")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(secondaryInk)

                                Picker("", selection: $draft.providerType) {
                                    Text("OpenAI 兼容").tag("openai_compatible")
                                    Text("Claude").tag("anthropic")
                                    Text("Gemini").tag("gemini")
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
                            .padding(.horizontal, 18)
                            .padding(.vertical, 14)

                            Divider().padding(.leading, 18)

                            fieldRow(label: "Base URL") {
                                TextField("https://api.openai.com/v1", text: $draft.baseURL)
                                    .textFieldStyle(.plain)
                                    .autocorrectionDisabled()
                                    #if os(iOS)
                                    .textInputAutocapitalization(.never)
                                    .keyboardType(.URL)
                                    #endif
                                    .font(.system(size: 14, design: .monospaced))
                                    .foregroundStyle(primaryInk)
                            }
                        }
                        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                    }

                    // Section 4: 更多选项
                    VStack(alignment: .leading, spacing: 10) {
                        Text("更多选项")
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(secondaryInk)
                            .padding(.leading, 4)

                        VStack(spacing: 0) {
                            fieldRow(label: "向量模型") {
                                TextField("可选，如 text-embedding-3-small", text: $draft.embeddingModel)
                                    .textFieldStyle(.plain)
                                    .autocorrectionDisabled()
                                    #if os(iOS)
                                    .textInputAutocapitalization(.never)
                                    #endif
                                    .font(.system(size: 14.5))
                                    .foregroundStyle(primaryInk)
                            }

                            Divider().padding(.leading, 18)

                            HStack {
                                Text("设为默认模型")
                                    .font(.system(size: 15))
                                    .foregroundStyle(primaryInk)
                                Spacer()
                                Toggle("", isOn: $draft.isDefault)
                                    .labelsHidden()
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 13)
                        }
                        .background(cardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(cardBorder, lineWidth: 0.7))
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 32)
            }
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

    private func fieldRow<Content: View>(label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            Text(label)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(secondaryInk)
                .frame(width: 68, alignment: .leading)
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
                    .frame(width: 21, height: 21)
                Circle()
                    .fill(colorScheme == .dark ? Color(red: 0.12, green: 0.13, blue: 0.15) : Color.white)
                    .frame(width: 7, height: 7)
            } else {
                Circle()
                    .stroke(secondaryInk.opacity(0.42), lineWidth: 1.5)
                    .frame(width: 21, height: 21)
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
        let presets = curatedModels(for: draft.providerType, baseURL: draft.baseURL)
        availableModels = presets
        if !draft.chatModel.isEmpty && !presets.contains(draft.chatModel) {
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

    private func saveAndDismiss() async {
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
