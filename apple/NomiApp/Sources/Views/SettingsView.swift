import SwiftUI
import NomiCore

struct SettingsView: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var serverURL: String = ""
    @State private var accessToken: String = ""
    @State private var isTestingConnection: Bool = false
    @State private var connectionMessage: String?
    @State private var draft = ModelProviderDraft()

    var body: some View {
        NavigationStack {
            Form {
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

                Section("已配置的模型供应商") {
                    if state.providers.isEmpty {
                        Text("尚未配置模型 API Key，请在下方添加。")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    } else {
                        ForEach(state.providers) { p in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(p.name).font(.subheadline.weight(.medium))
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
                                Spacer()
                                Button(role: .destructive) {
                                    Task { await state.deleteProvider(p) }
                                } label: {
                                    Image(systemName: "trash")
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                Section("添加大模型供应商") {
                    HStack(spacing: 8) {
                        presetButton("OpenAI", type: "openai_compatible", url: "https://api.openai.com/v1", model: "gpt-4o-mini")
                        presetButton("DeepSeek", type: "openai_compatible", url: "https://api.deepseek.com/v1", model: "deepseek-chat")
                        presetButton("Claude", type: "anthropic", url: "https://api.anthropic.com", model: "claude-3-5-sonnet-latest")
                        presetButton("Gemini", type: "gemini", url: "https://generativelanguage.googleapis.com/v1beta", model: "gemini-2.0-flash")
                    }

                    TextField("名称", text: $draft.name)
                    Picker("接口协议", selection: $draft.providerType) {
                        Text("OpenAI 兼容").tag("openai_compatible")
                        Text("Anthropic Claude").tag("anthropic")
                        Text("Google Gemini").tag("gemini")
                    }
                    TextField("Base URL", text: $draft.baseURL)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    SecureField("API Key", text: $draft.apiKey)
                    TextField("对话模型名称", text: $draft.chatModel)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("向量模型（可选，如 text-embedding-3-small）", text: $draft.embeddingModel)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    Toggle("设为默认模型", isOn: $draft.isDefault)

                    Button("保存模型配置") {
                        Task {
                            await state.saveProvider(draft)
                            draft.apiKey = ""
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(NomiTheme.accent)
                    .disabled(draft.apiKey.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("设置")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .onAppear {
                serverURL = state.connectionConfig.serverURL
                accessToken = state.connectionConfig.accessToken
            }
        }
        .frame(minWidth: 460, minHeight: 560)
    }

    private func presetButton(_ name: String, type: String, url: String, model: String) -> some View {
        Button(name) {
            draft.name = name
            draft.providerType = type
            draft.baseURL = url
            draft.chatModel = model
        }
        .font(.caption)
        .buttonStyle(.bordered)
    }
}
