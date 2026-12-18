import SwiftUI
import NomiCore

struct SettingsView: View {
    @Bindable var state: NomiAppState
    var isEmbedded: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var serverURL: String = ""
    @State private var accessToken: String = ""
    @State private var isTestingConnection: Bool = false
    @State private var connectionMessage: String?

    @State private var showAddProviderSheet: Bool = false
    @State private var editingProvider: ModelProvider?
    @State private var showAddEmailSheet: Bool = false
    @State private var editingEmailAccount: EmailAccount?

    var body: some View {
        NavigationStack {
            Form {
                if isEmbedded {
                    Section("连接与集成概览") {
                        HStack(spacing: 12) {
                            Image(systemName: state.isConnected ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                                .font(.title2)
                                .foregroundStyle(state.isConnected ? Color.green : Color.orange)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(state.isConnected ? "Nomi 后端已连接" : "尚未连接后端")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                Text(state.connectionConfig.serverURL)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                        .padding(.vertical, 2)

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
                }

                Section("自部署服务器连接") {
                    TextField("服务器地址 (如 http://127.0.0.1:8000)", text: $serverURL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif

                    SecureField("Access Token", text: $accessToken)

                    HStack {
                        if isTestingConnection {
                            ProgressView()
                                .controlSize(.small)
                            Text("正在连接...")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        } else {
                            Circle()
                                .fill(state.isConnected ? Color.green : Color.orange)
                                .frame(width: 8, height: 8)
                            Text(state.isConnected ? "已连接 Nomi 后端" : "未连接")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        Spacer()
                        Button("保存并测试连接") {
                            let cleanURL = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            let cleanToken = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
                            serverURL = cleanURL
                            accessToken = cleanToken
                            Task {
                                isTestingConnection = true
                                connectionMessage = nil
                                await state.saveConnection(serverURL: cleanURL, accessToken: cleanToken)
                                isTestingConnection = false
                                if state.isConnected {
                                    connectionMessage = "连接成功！已同步后端数据。"
                                } else {
                                    connectionMessage = state.errorBanner ?? "连接失败，请检查地址与 Token。"
                                }
                            }
                        }
                        .disabled(isTestingConnection)
                        .tint(NomiTheme.accent)
                    }

                    if let msg = connectionMessage {
                        Text(msg)
                            .font(.caption)
                            .foregroundStyle(state.isConnected ? Color.green : NomiTheme.accent)
                    }
                }

                Section("个人偏好与晨间简报") {
                    TextField("称呼", text: $state.preferences.userName)
                    Stepper("简报小时：\(state.preferences.briefingHour):00", value: $state.preferences.briefingHour, in: 5...12)
                    TextField("可选推送 Webhook (Bark / ntfy)", text: $state.preferences.pushWebhookURL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif

                    Button("保存个人偏好") {
                        Task { await state.savePreferences() }
                    }
                    .tint(NomiTheme.accent)
                }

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

                Section("邮箱接入（IMAP）") {
                    if state.emailAccounts.isEmpty {
                        Text("接入 QQ / 163 / Gmail / iCloud / Outlook 邮箱后，Nomi 会每 15 分钟在后台同步，并融入对话和晨间简报。")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    } else {
                        ForEach(state.emailAccounts) { acc in
                            HStack(spacing: 10) {
                                Button {
                                    editingEmailAccount = acc
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 6) {
                                            Text(acc.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundStyle(NomiTheme.inkPrimary)
                                            if !acc.isEnabled {
                                                Text("已暂停")
                                                    .font(.caption2)
                                                    .foregroundStyle(NomiTheme.inkSecondary)
                                            }
                                        }
                                        Text(acc.emailAddress)
                                            .font(.caption)
                                            .foregroundStyle(NomiTheme.inkSecondary)
                                        if !acc.lastError.isEmpty {
                                            Text("同步异常：\(acc.lastError)")
                                                .font(.caption2)
                                                .foregroundStyle(NomiTheme.accent)
                                                .lineLimit(2)
                                        } else if let syncedAt = acc.lastSyncedAt {
                                            Text("上次同步：\(syncedAt.formatted(date: .omitted, time: .shortened))")
                                                .font(.caption2)
                                                .foregroundStyle(NomiTheme.inkSecondary)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                Button("编辑") {
                                    editingEmailAccount = acc
                                }
                                .font(.caption)
                                .tint(NomiTheme.accent)

                                Button(role: .destructive) {
                                    Task { await state.deleteEmailAccount(acc) }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 2)
                        }

                        Button {
                            Task { await state.syncEmailsNow() }
                        } label: {
                            HStack(spacing: 6) {
                                if state.isSyncingEmails {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                }
                                Text(state.isSyncingEmails ? "正在同步邮件..." : "立即同步所有邮箱")
                            }
                            .foregroundStyle(NomiTheme.accent)
                        }
                        .disabled(state.isSyncingEmails)
                    }

                    Button {
                        showAddEmailSheet = true
                    } label: {
                        Label("添加 IMAP 邮箱", systemImage: "envelope.badge.fill")
                            .foregroundStyle(NomiTheme.accent)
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
            .onAppear {
                serverURL = state.connectionConfig.serverURL
                accessToken = state.connectionConfig.accessToken
            }
            .sheet(isPresented: $showAddProviderSheet) {
                ProviderEditorSheet(state: state, editingProvider: nil)
            }
            .sheet(item: $editingProvider) { provider in
                ProviderEditorSheet(state: state, editingProvider: provider)
            }
            .sheet(isPresented: $showAddEmailSheet) {
                EmailAccountEditorSheet(state: state, editingAccount: nil)
            }
            .sheet(item: $editingEmailAccount) { account in
                EmailAccountEditorSheet(state: state, editingAccount: account)
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 560)
        #endif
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

private struct EmailAccountEditorSheet: View {
    @Bindable var state: NomiAppState
    let editingAccount: EmailAccount?
    @Environment(\.dismiss) private var dismiss

    @State private var draft = EmailAccountDraft()
    @State private var portText: String = "993"
    @State private var isSaving: Bool = false
    @State private var isTesting: Bool = false
    @State private var testFeedback: String?
    @State private var testOK: Bool = false

    var body: some View {
        NavigationStack {
            Form {
                if editingAccount == nil {
                    Section("常用邮箱预设") {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                preset("QQ 邮箱", host: "imap.qq.com", port: 993)
                                preset("163 邮箱", host: "imap.163.com", port: 993)
                                preset("Gmail", host: "imap.gmail.com", port: 993)
                                preset("iCloud", host: "imap.mail.me.com", port: 993)
                                preset("Outlook", host: "outlook.office365.com", port: 993)
                            }
                        }
                    }
                }

                Section("账号信息") {
                    TextField("备注名称（如 个人 QQ 邮箱）", text: $draft.name)
                    TextField("邮箱地址", text: $draft.emailAddress)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.emailAddress)
                        #endif

                    SecureField(
                        editingAccount == nil ? "IMAP 授权码 / 应用专用密码" : "授权码（留空则保持原授权码不变）",
                        text: $draft.password
                    )
                }

                Section("IMAP 服务器设置") {
                    TextField("IMAP 主机（如 imap.qq.com）", text: $draft.imapHost)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("端口（默认 993）", text: $portText)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    TextField("登录用户名（留空则同邮箱地址）", text: $draft.username)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("同步文件夹（默认 INBOX）", text: $draft.folder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    Toggle("启用 SSL 加密", isOn: $draft.useSSL)
                    Toggle("启用后台自动同步", isOn: $draft.isEnabled)
                }

                if let existing = editingAccount {
                    Section {
                        Button {
                            Task {
                                isTesting = true
                                let res = await state.testEmailAccount(id: existing.id)
                                isTesting = false
                                testOK = res.ok
                                testFeedback = res.message
                            }
                        } label: {
                            HStack(spacing: 6) {
                                if isTesting {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Image(systemName: "network")
                                }
                                Text(isTesting ? "正在测试 IMAP 登录..." : "测试邮箱连接")
                            }
                        }
                        .disabled(isTesting)
                        .tint(NomiTheme.accent)

                        if let msg = testFeedback {
                            Text(msg)
                                .font(.caption)
                                .foregroundStyle(testOK ? Color.green : NomiTheme.accent)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(editingAccount == nil ? "添加 IMAP 邮箱" : "编辑邮箱")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中..." : "保存并同步") {
                        Task { await saveAndSync() }
                    }
                    .disabled(!canSave || isSaving)
                    .tint(NomiTheme.accent)
                }
            }
            .onAppear {
                if let acc = editingAccount {
                    draft = EmailAccountDraft(
                        name: acc.name,
                        emailAddress: acc.emailAddress,
                        imapHost: acc.imapHost,
                        imapPort: acc.imapPort,
                        username: acc.username,
                        password: "",
                        useSSL: acc.useSSL,
                        folder: acc.folder,
                        isEnabled: acc.isEnabled
                    )
                    portText = String(acc.imapPort)
                }
            }
        }
        .frame(minWidth: 420, minHeight: 520)
    }

    private var canSave: Bool {
        let hasEmail = !draft.emailAddress.trimmingCharacters(in: .whitespaces).isEmpty
        let hasHost = !draft.imapHost.trimmingCharacters(in: .whitespaces).isEmpty
        if editingAccount != nil {
            return hasEmail && hasHost
        }
        return hasEmail && hasHost && !draft.password.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func preset(_ name: String, host: String, port: Int) -> some View {
        Button(name) {
            draft.name = name
            draft.imapHost = host
            draft.imapPort = port
            portText = String(port)
            draft.useSSL = true
        }
        .font(.caption)
        .buttonStyle(.bordered)
    }

    private func saveAndSync() async {
        isSaving = true
        defer { isSaving = false }

        draft.name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.name.isEmpty { draft.name = draft.emailAddress }
        draft.emailAddress = draft.emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.imapHost = draft.imapHost.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.imapPort = Int(portText.trimmingCharacters(in: .whitespaces)) ?? 993
        draft.username = draft.username.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.password = draft.password.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.folder = draft.folder.trimmingCharacters(in: .whitespacesAndNewlines)
        if draft.folder.isEmpty { draft.folder = "INBOX" }

        let saved: EmailAccount?
        if let existing = editingAccount {
            saved = await state.updateEmailAccount(id: existing.id, draft: draft)
        } else {
            saved = await state.saveEmailAccount(draft)
        }
        if let saved {
            await state.syncEmailsNow(accountID: saved.id)
        }
        dismiss()
    }
}
