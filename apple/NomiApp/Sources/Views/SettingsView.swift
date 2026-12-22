import SwiftUI
import NomiCore

struct SettingsView: View {
    @Bindable var state: NomiAppState
    var isEmbedded: Bool = false
    @Environment(\.dismiss) private var dismiss
    @State private var showChangePasswordSheet: Bool = false
    @State private var showLogoutConfirm: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                if let user = state.currentUser {
                    Section("Nomi 账号") {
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

                        Button {
                            showChangePasswordSheet = true
                        } label: {
                            Label(
                                user.hasPassword ? "修改密码" : "设置登录密码",
                                systemImage: "key"
                            )
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkPrimary)
                        }

                        Button(role: .destructive) {
                            showLogoutConfirm = true
                        } label: {
                            Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                                .font(.subheadline)
                        }
                    }
                }

                if isEmbedded {
                    Section("集成概览") {
                        // Apple Calendar & Reminders integration row
                        HStack {
                            Label("系统日历与提醒事项", systemImage: "calendar")
                                .font(.subheadline)
                            Spacer()
                            Text("\(state.upcomingEvents.count) 条")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                            Button {
                                Task { await state.syncSystemCalendar(requestPermissionIfNeeded: true) }
                            } label: {
                                if state.isSyncingCalendar {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text("同步")
                                        .font(.caption.weight(.medium))
                                }
                            }
                            .tint(NomiTheme.accent)
                            .disabled(state.isSyncingCalendar)
                        }

                        // IMAP Email integration row
                        HStack {
                            Label("邮箱集成（IMAP）", systemImage: "envelope")
                                .font(.subheadline)
                            Spacer()
                            let unread = state.recentEmails.filter(\.isUnread).count
                            Text(
                                state.emailAccounts.isEmpty
                                    ? "未接入"
                                    : "\(state.emailAccounts.count) 个邮箱 · \(unread) 未读"
                            )
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        // SMS integration row
                        HStack {
                            Label("信息（短信）", systemImage: "message")
                                .font(.subheadline)
                            Spacer()
                            Text(state.recentSMS.isEmpty ? "未接入" : "已同步 \(state.recentSMS.count) 条")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        // Active LLM integration row
                        HStack {
                            Label("当前默认模型", systemImage: "cpu")
                                .font(.subheadline)
                            Spacer()
                            let defaultProvider = state.providers.first(where: \.isDefault) ?? state.providers.first
                            Text(defaultProvider?.chatModel ?? "未配置")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        NavigationLink {
                            IntegrationsHubView(state: state)
                        } label: {
                            HStack {
                                Label("应用与集成中心", systemImage: "square.grid.2x2")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(NomiTheme.accent)
                                Spacer()
                                Text("QQ 邮箱 / 网易 / Gmail")
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                        }
                    }
                } else {
                    Section("应用与集成") {
                        NavigationLink {
                            IntegrationsHubView(state: state)
                        } label: {
                            HStack {
                                Label("应用与集成中心", systemImage: "square.grid.2x2")
                                    .foregroundStyle(NomiTheme.accent)
                                Spacer()
                                Text("邮箱 / 日历")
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
                        HStack {
                            Label("个人偏好与晨间简报", systemImage: "sun.horizon")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            let trimmedName = state.preferences.userName.trimmingCharacters(in: .whitespacesAndNewlines)
                            Text(
                                trimmedName.isEmpty
                                    ? "\(state.preferences.briefingHour):00"
                                    : "\(trimmedName) · \(state.preferences.briefingHour):00"
                            )
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .lineLimit(1)
                        }
                    }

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
                        if !isEmbedded {
                            dismiss()
                        }
                    }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("退出后需要重新登录，云端记忆与对话不会丢失。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
    }
}

// MARK: - 修改 / 设置密码

private struct ChangePasswordSheet: View {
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

// MARK: - 二级设置：个人偏好与晨间简报

private struct PreferencesSettingsView: View {
    @Bindable var state: NomiAppState

    @State private var isSaving: Bool = false
    @State private var saveFeedback: String?

    var body: some View {
        Form {
            Section("个人偏好与晨间简报") {
                TextField("称呼", text: $state.preferences.userName)
                Stepper("简报小时：\(state.preferences.briefingHour):00", value: $state.preferences.briefingHour, in: 5...12)
                TextField("可选推送 Webhook (Bark / ntfy)", text: $state.preferences.pushWebhookURL)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    #endif

                HStack {
                    Button(isSaving ? "正在保存..." : "保存个人偏好") {
                        Task {
                            isSaving = true
                            saveFeedback = nil
                            await state.savePreferences()
                            isSaving = false
                            saveFeedback = state.errorBanner == nil ? "已保存个人偏好" : state.errorBanner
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
        .navigationTitle("个人偏好与晨间简报")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

// MARK: - 二级设置：模型供应商

private struct ModelProvidersSettingsView: View {
    @Bindable var state: NomiAppState

    @State private var showAddProviderSheet: Bool = false
    @State private var editingProvider: ModelProvider?

    var body: some View {
        Form {
            Section("模型供应商") {
                if state.providers.isEmpty {
                    Text("尚未配置模型 API Key，点击下方按钮添加。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                } else {
                    ForEach(state.providers) { p in
                        HStack(spacing: 10) {
                            Button {
                                editingProvider = p
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(p.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(NomiTheme.inkPrimary)
                                        if p.isDefault {
                                            Text("默认")
                                                .font(.caption2)
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(NomiTheme.accentSoft, in: Capsule())
                                                .foregroundStyle(NomiTheme.accent)
                                        }
                                    }
                                    Text("\(p.chatModel) · \(p.apiKeyMasked)")
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button("编辑") {
                                editingProvider = p
                            }
                            .font(.caption)
                            .tint(NomiTheme.accent)

                            Button(role: .destructive) {
                                Task { await state.deleteProvider(p) }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.vertical, 2)
                    }
                }

                Button {
                    showAddProviderSheet = true
                } label: {
                    Label("添加大模型供应商", systemImage: "plus.circle.fill")
                        .foregroundStyle(NomiTheme.accent)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("模型供应商")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .sheet(isPresented: $showAddProviderSheet) {
            ProviderEditorSheet(state: state, editingProvider: nil)
        }
        .sheet(item: $editingProvider) { provider in
            ProviderEditorSheet(state: state, editingProvider: provider)
        }
    }
}

private struct ProviderEditorSheet: View {
    @Bindable var state: NomiAppState
    let editingProvider: ModelProvider?
    @Environment(\.dismiss) private var dismiss

    @State private var draft = ModelProviderDraft()
    @State private var availableModels: [String] = []
    @State private var isLoadingModels: Bool = false
    @State private var modelsSourceNote: String?
    @State private var useCustomModelInput: Bool = false
    @State private var isSaving: Bool = false

    private static let customSentinel = "__custom_model__"

    var body: some View {
        NavigationStack {
            Form {
                if editingProvider == nil {
                    Section("快捷预设") {
                        HStack(spacing: 8) {
                            presetButton("OpenAI", type: "openai_compatible", url: "https://api.openai.com/v1", model: "gpt-4o-mini")
                            presetButton("DeepSeek", type: "openai_compatible", url: "https://api.deepseek.com/v1", model: "deepseek-chat")
                            presetButton("Claude", type: "anthropic", url: "https://api.anthropic.com", model: "claude-3-5-sonnet-latest")
                            presetButton("Gemini", type: "gemini", url: "https://generativelanguage.googleapis.com/v1beta", model: "gemini-2.0-flash")
                        }
                    }
                }

                Section("供应商信息") {
                    TextField("名称", text: $draft.name)
                    Picker("接口协议", selection: $draft.providerType) {
                        Text("OpenAI 兼容").tag("openai_compatible")
                        Text("Anthropic Claude").tag("anthropic")
                        Text("Google Gemini").tag("gemini")
                    }
                    .onChange(of: draft.providerType) { _, _ in
                        availableModels = curatedModels(for: draft.providerType, baseURL: draft.baseURL)
                        if !availableModels.contains(draft.chatModel), let first = availableModels.first, !useCustomModelInput {
                            draft.chatModel = first
                        }
                    }

                    TextField("Base URL", text: $draft.baseURL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif

                    SecureField(
                        editingProvider == nil ? "API Key" : "API Key（留空则保持原 Key 不变）",
                        text: $draft.apiKey
                    )
                }

                Section("模型选择") {
                    Picker("对话模型", selection: modelPickerBinding) {
                        ForEach(displayedModels, id: \.self) { model in
                            Text(model).tag(model)
                        }
                        Divider()
                        Text("自定义输入...").tag(Self.customSentinel)
                    }

                    if useCustomModelInput {
                        TextField("输入自定义模型 ID", text: $draft.chatModel)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            #endif
                    }

                    HStack {
                        Button {
                            Task { await loadLiveModels() }
                        } label: {
                            HStack(spacing: 6) {
                                if isLoadingModels {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                }
                                Text(isLoadingModels ? "正在拉取模型列表..." : "从供应商拉取可用模型")
                            }
                        }
                        .disabled(isLoadingModels)
                        .tint(NomiTheme.accent)

                        Spacer()

                        if let note = modelsSourceNote {
                            Text(note)
                                .font(.caption2)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                    }

                    TextField("向量模型（可选，如 text-embedding-3-small）", text: $draft.embeddingModel)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif

                    Toggle("设为默认模型", isOn: $draft.isDefault)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(editingProvider == nil ? "添加模型供应商" : "编辑模型供应商")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中..." : "保存") {
                        Task { await saveAndDismiss() }
                    }
                    .disabled(!canSave || isSaving)
                    .tint(NomiTheme.accent)
                }
            }
            .onAppear {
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
                }
                let presets = curatedModels(for: draft.providerType, baseURL: draft.baseURL)
                availableModels = presets
                if !draft.chatModel.isEmpty && !presets.contains(draft.chatModel) {
                    availableModels.insert(draft.chatModel, at: 0)
                }
            }
            .task {
                // Automatically fetch live models when editing an existing provider
                if editingProvider != nil {
                    await loadLiveModels()
                }
            }
        }
        .frame(minWidth: 420, minHeight: 500)
    }

    private var displayedModels: [String] {
        var list = availableModels
        if !draft.chatModel.isEmpty && !list.contains(draft.chatModel) && !useCustomModelInput {
            list.insert(draft.chatModel, at: 0)
        }
        return list
    }

    private var modelPickerBinding: Binding<String> {
        Binding(
            get: {
                useCustomModelInput ? Self.customSentinel : draft.chatModel
            },
            set: { newValue in
                if newValue == Self.customSentinel {
                    useCustomModelInput = true
                } else {
                    useCustomModelInput = false
                    draft.chatModel = newValue
                }
            }
        )
    }

    private var canSave: Bool {
        let hasName = !draft.name.trimmingCharacters(in: .whitespaces).isEmpty
        let hasModel = !draft.chatModel.trimmingCharacters(in: .whitespaces).isEmpty
        if editingProvider != nil {
            return hasName && hasModel
        }
        return hasName && hasModel && !draft.apiKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func presetButton(_ name: String, type: String, url: String, model: String) -> some View {
        Button(name) {
            draft.name = name
            draft.providerType = type
            draft.baseURL = url
            draft.chatModel = model
            useCustomModelInput = false
            availableModels = curatedModels(for: type, baseURL: url)
        }
        .font(.caption)
        .buttonStyle(.bordered)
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
        dismiss()
    }
}
