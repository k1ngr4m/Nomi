import SwiftUI
import NomiCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

enum IntegrationCategory: String, CaseIterable, Identifiable {
    case all = "全部"
    case productivity = "办公协作"
    case native = "系统原生"

    var id: String { rawValue }
}

struct MailIntegrationSpec: Identifiable, Hashable {
    let id: String
    let name: String
    let subtitle: String
    let iconName: String
    let iconColors: [Color]
    let imapHost: String
    let imapPort: Int
    let emailPlaceholder: String
    let authCodeLabel: String
    let authCodeSteps: [String]
    let helpURL: String?

    static let presets: [MailIntegrationSpec] = [
        MailIntegrationSpec(
            id: "qq",
            name: "QQ 邮箱",
            subtitle: "查找邮件，梳理重点",
            iconName: "envelope.fill",
            iconColors: [Color(red: 0.98, green: 0.72, blue: 0.14), Color(red: 0.95, green: 0.45, blue: 0.15)],
            imapHost: "imap.qq.com",
            imapPort: 993,
            emailPlaceholder: "例如 123456@qq.com",
            authCodeLabel: "16 位 IMAP 授权码",
            authCodeSteps: [
                "打开 QQ 邮箱网页版 → 顶部「设置」→「账号」",
                "向下滚动找到「POP3/IMAP/SMTP 服务」，开启「IMAP/SMTP 服务」",
                "按提示验证后复制生成的 16 位授权码粘贴到上方"
            ],
            helpURL: "https://mail.qq.com"
        ),
        MailIntegrationSpec(
            id: "163",
            name: "网易邮箱",
            subtitle: "查找邮件，梳理重点",
            iconName: "envelope.open.fill",
            iconColors: [Color(red: 0.85, green: 0.18, blue: 0.18), Color(red: 0.68, green: 0.10, blue: 0.14)],
            imapHost: "imap.163.com",
            imapPort: 993,
            emailPlaceholder: "例如 name@163.com",
            authCodeLabel: "客户端授权密码",
            authCodeSteps: [
                "登录网易邮箱网页版 → 顶部「设置」→「POP3/SMTP/IMAP」",
                "开启「IMAP/SMTP 服务」并新增客户端授权密码",
                "复制生成的授权密码粘贴到上方（已内置 163 安全握手）"
            ],
            helpURL: "https://mail.163.com"
        ),
        MailIntegrationSpec(
            id: "gmail",
            name: "Gmail",
            subtitle: "查找邮件，梳理重点",
            iconName: "tray.full.fill",
            iconColors: [Color(red: 0.92, green: 0.26, blue: 0.21), Color(red: 0.26, green: 0.52, blue: 0.96)],
            imapHost: "imap.gmail.com",
            imapPort: 993,
            emailPlaceholder: "例如 you@gmail.com",
            authCodeLabel: "Google 应用专用密码",
            authCodeSteps: [
                "前往 Google 账号「安全性」开启两步验证",
                "搜索「应用专用密码」并为 Nomi 创建一个 16 位密码",
                "将生成的 16 位密码粘贴到上方"
            ],
            helpURL: "https://myaccount.google.com/apppasswords"
        ),
        MailIntegrationSpec(
            id: "icloud",
            name: "iCloud 邮箱",
            subtitle: "查找邮件，梳理重点",
            iconName: "icloud.fill",
            iconColors: [Color(red: 0.22, green: 0.58, blue: 0.98), Color(red: 0.12, green: 0.42, blue: 0.88)],
            imapHost: "imap.mail.me.com",
            imapPort: 993,
            emailPlaceholder: "例如 you@icloud.com",
            authCodeLabel: "Apple App 专用密码",
            authCodeSteps: [
                "登录 account.apple.com →「登录与安全性」→「App 专用密码」",
                "生成一个新的 App 专用密码并粘贴到上方"
            ],
            helpURL: "https://account.apple.com"
        ),
        MailIntegrationSpec(
            id: "outlook",
            name: "Outlook",
            subtitle: "查找邮件，梳理重点",
            iconName: "paperplane.fill",
            iconColors: [Color(red: 0.05, green: 0.45, blue: 0.82), Color(red: 0.02, green: 0.62, blue: 0.86)],
            imapHost: "outlook.office365.com",
            imapPort: 993,
            emailPlaceholder: "例如 you@outlook.com",
            authCodeLabel: "邮箱密码 / 应用密码",
            authCodeSteps: [
                "在 Outlook 网页版设置中确认已启用 IMAP 访问",
                "如已开启双重验证，请使用 Microsoft 账号应用密码"
            ],
            helpURL: "https://outlook.live.com"
        )
    ]
}

struct IntegrationsHubView: View {
    @Bindable var state: NomiAppState
    @State private var searchText: String = ""
    @State private var selectedCategory: IntegrationCategory = .all
    @State private var selectedMailSpec: MailIntegrationSpec?
    @State private var showSMSSetupSheet: Bool = false
    @State private var showLocationSetupSheet: Bool = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                // Category pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 10) {
                        ForEach(IntegrationCategory.allCases) { cat in
                            Button {
                                selectedCategory = cat
                            } label: {
                                Text(cat.rawValue)
                                    .font(.subheadline.weight(.medium))
                                    .padding(.horizontal, 16)
                                    .padding(.vertical, 8)
                                    .background(
                                        selectedCategory == cat ? NomiTheme.inkPrimary : NomiTheme.surface,
                                        in: Capsule()
                                    )
                                    .foregroundStyle(
                                        selectedCategory == cat ? NomiTheme.canvas : NomiTheme.inkPrimary
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if selectedCategory == .all || selectedCategory == .productivity {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("办公协作")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .padding(.leading, 4)

                        ForEach(filteredMailSpecs) { spec in
                            let connected = connectedAccount(for: spec)
                            integrationRow(
                                title: spec.name,
                                subtitle: connected != nil ? "已连接 · \(connected!.emailAddress)" : spec.subtitle,
                                iconName: spec.iconName,
                                iconColors: spec.iconColors,
                                isConnected: connected != nil
                            ) {
                                selectedMailSpec = spec
                            }
                        }
                    }
                }

                if selectedCategory == .all || selectedCategory == .native {
                    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let showCalendar = q.isEmpty || "日历提醒苹果系统".contains(q) || "apple".contains(q) || "calendar".contains(q)
                    let showLocation = q.isEmpty || "定位位置坐标地理天气出行".contains(q) || "location".contains(q) || "gps".contains(q)
                    let showSMS = q.isEmpty || "短信信息快捷指令".contains(q) || "sms".contains(q) || "message".contains(q)

                    if showCalendar || showLocation || showSMS {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("系统原生")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.leading, 4)

                            if showCalendar {
                                integrationRow(
                                    title: "Apple 日历与提醒事项",
                                    subtitle: state.upcomingEvents.isEmpty
                                        ? "同步日程与待办，生成晨间简报"
                                        : "已同步 \(state.upcomingEvents.count) 条近期日程与提醒",
                                    iconName: "calendar",
                                    iconColors: [NomiTheme.accent, Color(red: 0.85, green: 0.34, blue: 0.24)],
                                    isConnected: !state.upcomingEvents.isEmpty
                                ) {
                                    Task { await state.syncSystemCalendar(requestPermissionIfNeeded: true) }
                                }
                            }

                            if showLocation {
                                integrationRow(
                                    title: "定位服务（当前位置）",
                                    subtitle: locationSubtitle,
                                    iconName: "location.fill",
                                    iconColors: [Color(red: 0.16, green: 0.56, blue: 0.98), Color(red: 0.08, green: 0.38, blue: 0.86)],
                                    isConnected: state.latestLocation != nil || state.locationAuthState == .authorized
                                ) {
                                    showLocationSetupSheet = true
                                }
                            }

                            if showSMS {
                                integrationRow(
                                    title: "信息（短信）",
                                    subtitle: state.recentSMS.isEmpty
                                        ? "通过 iOS 快捷指令自动同步重要短信"
                                        : "已同步 \(state.recentSMS.count) 条短信",
                                    iconName: "message.fill",
                                    iconColors: [Color(red: 0.22, green: 0.78, blue: 0.35), Color(red: 0.12, green: 0.64, blue: 0.28)],
                                    isConnected: !state.recentSMS.isEmpty
                                ) {
                                    showSMSSetupSheet = true
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        .navigationTitle("应用与集成")
        .searchable(text: $searchText, prompt: "搜索邮箱、定位、短信或集成...")
        .sheet(item: $selectedMailSpec) { spec in
            MailIntegrationFlowSheet(
                state: state,
                spec: spec,
                existingAccount: connectedAccount(for: spec)
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showSMSSetupSheet) {
            SMSIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showLocationSetupSheet) {
            LocationIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var locationSubtitle: String {
        if let latest = state.latestLocation {
            return latest.displaySubtitle
        }
        if state.locationAuthState == .authorized {
            return "已授权定位 · 点击更新当前位置"
        }
        return "获取当前位置，提供更贴合所在地的建议与简报"
    }

    private var filteredMailSpecs: [MailIntegrationSpec] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return MailIntegrationSpec.presets }
        return MailIntegrationSpec.presets.filter {
            $0.name.lowercased().contains(q)
                || $0.subtitle.lowercased().contains(q)
                || $0.imapHost.lowercased().contains(q)
                || "邮箱".contains(q)
                || "mail".contains(q)
        }
    }

    private func connectedAccount(for spec: MailIntegrationSpec) -> EmailAccount? {
        state.emailAccounts.first {
            $0.imapHost.lowercased() == spec.imapHost.lowercased()
                || $0.name.localizedCaseInsensitiveContains(spec.name)
        }
    }

    private func integrationRow(
        title: String,
        subtitle: String,
        iconName: String,
        iconColors: [Color],
        isConnected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(LinearGradient(colors: iconColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 44, height: 44)
                    Image(systemName: iconName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(Color.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineLimit(1)
                }

                Spacer()

                if isConnected {
                    Text("已连接")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.green)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.green.opacity(0.14), in: Capsule())
                } else {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .frame(width: 32, height: 32)
                        .background(NomiTheme.hairline.opacity(0.6), in: Circle())
                }
            }
            .padding(14)
            .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(NomiTheme.hairline, lineWidth: 0.6)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct MailIntegrationFlowSheet: View {
    @Bindable var state: NomiAppState
    let spec: MailIntegrationSpec
    let existingAccount: EmailAccount?
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0 // 0 = Today AI intro card, 1 = Quick connect form
    @State private var emailAddress: String = ""
    @State private var authCode: String = ""
    @State private var showAdvanced: Bool = false
    @State private var imapHost: String = ""
    @State private var imapPort: String = "993"
    @State private var folder: String = "INBOX"
    @State private var isConnecting: Bool = false
    @State private var statusMessage: String?
    @State private var isError: Bool = false

    var body: some View {
        NavigationStack {
            Group {
                if step == 0 && existingAccount == nil {
                    introStepView
                } else {
                    connectFormView
                }
            }
            .background(NomiTheme.canvas)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
            }
            .onAppear {
                imapHost = existingAccount?.imapHost ?? spec.imapHost
                imapPort = String(existingAccount?.imapPort ?? spec.imapPort)
                folder = existingAccount?.folder ?? "INBOX"
                emailAddress = existingAccount?.emailAddress ?? ""
                if existingAccount != nil {
                    step = 1
                }
            }
        }
    }

    // MARK: - Step 0: Today AI-style Consent & Value Intro Card

    private var introStepView: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: spec.iconColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 64, height: 64)
                    Image(systemName: spec.iconName)
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.white)
                }

                Text(spec.name)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text(spec.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                trustRow(
                    icon: "sparkles",
                    title: "让 Nomi 更好地帮你",
                    desc: "连接 \(spec.name) 后，Nomi 会在后台自动同步近期邮件、提炼重点，并融入对话和每日晨间简报（不会修改原邮件未读状态）。"
                )
                trustRow(
                    icon: "lock.shield",
                    title: "数据由你掌控",
                    desc: "你的授权码仅保存在你自己的 Nomi 服务器中，绝不与任何第三方共享，随时可以断开连接。"
                )
                trustRow(
                    icon: "eye",
                    title: "需要保持关注",
                    desc: "AI 可能会出错，重要邮件与通知请以原邮箱为准。"
                )
            }
            .padding(.horizontal, 8)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = 1
                }
            } label: {
                Text("继续")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }

    private func trustRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }

    // MARK: - Step 1: Zero-Jargon 2-Field Connect View

    private var connectFormView: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(LinearGradient(colors: spec.iconColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 36, height: 36)
                        Image(systemName: spec.iconName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(spec.name)
                            .font(.headline)
                        Text("已自动预设 \(spec.imapHost):\(spec.imapPort) SSL")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
                .padding(.vertical, 4)

                TextField(spec.emailPlaceholder, text: $emailAddress)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    #endif

                SecureField(
                    existingAccount == nil ? spec.authCodeLabel : "\(spec.authCodeLabel)（留空保持不变）",
                    text: $authCode
                )
            }

            Section("如何获取授权码") {
                ForEach(Array(spec.authCodeSteps.enumerated()), id: \.offset) { idx, line in
                    HStack(alignment: .top, spacing: 8) {
                        Text("\(idx + 1).")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(NomiTheme.accent)
                        Text(line)
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
                if let urlStr = spec.helpURL, let url = URL(string: urlStr) {
                    Link("打开 \(spec.name) 网页版获取授权码", destination: url)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.accent)
                }
            }

            Section {
                DisclosureGroup("高级 IMAP 设置", isExpanded: $showAdvanced) {
                    TextField("IMAP 主机", text: $imapHost)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                    TextField("端口", text: $imapPort)
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    TextField("文件夹", text: $folder)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                }
                .font(.caption)
            }

            if let msg = statusMessage {
                Section {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(isError ? NomiTheme.accent : Color.green)
                }
            }

            Section {
                Button {
                    Task { await connectAndSync() }
                } label: {
                    HStack {
                        Spacer()
                        if isConnecting {
                            ProgressView().controlSize(.small)
                            Text("正在连接并同步邮件...")
                        } else {
                            Text(existingAccount == nil ? "连接 \(spec.name)" : "保存并立即同步")
                                .font(.headline)
                        }
                        Spacer()
                    }
                }
                .disabled(!canSubmit || isConnecting)
                .tint(NomiTheme.accent)

                if let existing = existingAccount {
                    Button(role: .destructive) {
                        Task {
                            await state.deleteEmailAccount(existing)
                            dismiss()
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Text("断开连接")
                            Spacer()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(existingAccount == nil ? "连接 \(spec.name)" : "\(spec.name) 设置")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private var canSubmit: Bool {
        let emailOK = !emailAddress.trimmingCharacters(in: .whitespaces).isEmpty
        if existingAccount != nil {
            return emailOK
        }
        return emailOK && !authCode.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func connectAndSync() async {
        isConnecting = true
        statusMessage = nil
        isError = false
        defer { isConnecting = false }

        let cleanEmail = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCode = authCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanHost = imapHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanFolder = folder.trimmingCharacters(in: .whitespacesAndNewlines)

        let draft = EmailAccountDraft(
            name: spec.name,
            emailAddress: cleanEmail,
            imapHost: cleanHost.isEmpty ? spec.imapHost : cleanHost,
            imapPort: Int(imapPort.trimmingCharacters(in: .whitespaces)) ?? spec.imapPort,
            username: cleanEmail,
            password: cleanCode,
            useSSL: true,
            folder: cleanFolder.isEmpty ? "INBOX" : cleanFolder,
            isEnabled: true
        )

        let saved: EmailAccount?
        if let existing = existingAccount {
            saved = await state.updateEmailAccount(id: existing.id, draft: draft)
        } else {
            saved = await state.saveEmailAccount(draft)
        }

        guard let saved else {
            isError = true
            statusMessage = state.errorBanner ?? "保存失败，请检查网络连接。"
            return
        }

        let test = await state.testEmailAccount(id: saved.id)
        if !test.ok {
            isError = true
            statusMessage = "连接验证失败：\(test.message)"
            return
        }

        await state.syncEmailsNow(accountID: saved.id)
        isError = false
        statusMessage = test.message
        dismiss()
    }
}

private struct SMSIntegrationFlowSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0
    @State private var copiedURL: Bool = false
    @State private var showWebhookFallback: Bool = false
    @State private var isSendingTest: Bool = false

    var body: some View {
        NavigationStack {
            Group {
                if step == 0 && state.recentSMS.isEmpty {
                    introView
                } else {
                    setupView
                }
            }
            .background(NomiTheme.canvas)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
            }
            .task {
                await state.reloadSMS()
            }
        }
    }

    private var introView: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.22, green: 0.78, blue: 0.35), Color(red: 0.12, green: 0.64, blue: 0.28)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 64, height: 64)
                    Image(systemName: "message.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.white)
                }

                Text("信息（短信）")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("通过 iOS 快捷指令自动同步重要短信")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                smsTrustRow(
                    icon: "sparkles",
                    title: "自动提取快递、航班与账单重点",
                    desc: "配置 iOS「快捷指令」自动化后，重要短信会自动推送到你的 Nomi 后端，融入对话流与晨间简报。"
                )
                smsTrustRow(
                    icon: "slider.horizontal.3",
                    title: "由你决定同步哪些短信",
                    desc: "你可以在快捷指令中按发件人或关键词过滤（如只同步快递、航班、银行通知），敏感验证码可完全不转发。"
                )
                smsTrustRow(
                    icon: "lock.shield",
                    title: "数据仅存在你自己的服务器",
                    desc: "所有短信直接发往你自部署的 Nomi 后端，不经过任何第三方中转，随时可删除或关闭自动化。"
                )
            }
            .padding(.horizontal, 8)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = 1
                }
            } label: {
                Text("继续")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }

    private func smsTrustRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }

    private var setupView: some View {
        Form {
            Section("极简 3 步配置（原生动作，免填 URL / Token）") {
                stepLine(1, "打开系统「快捷指令」App → 底部「自动化」→ 右上角「+」→ 选择「信息」。")
                stepLine(2, "设置过滤条件（如发件人或关键词：快递 / 航班 / 账单），勾选「立即运行」→ 点「下一步」。")
                stepLine(3, "点「新建空白自动化」→ 搜索并添加「同步短信到 Nomi」→ 分别填入「快捷指令输入 → 发件人」和「内容」即可！")

                #if os(iOS)
                if let shortcutsURL = URL(string: "shortcuts://") {
                    Link(destination: shortcutsURL) {
                        HStack {
                            Spacer()
                            Label("立即打开「快捷指令」配置", systemImage: "arrow.up.forward.app.fill")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                        }
                    }
                    .foregroundStyle(NomiTheme.accent)
                }
                #endif
            }

            Section("连通性测试") {
                Button {
                    Task {
                        isSendingTest = true
                        await state.sendTestSMS()
                        isSendingTest = false
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isSendingTest {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "paperplane.fill")
                        }
                        Text(isSendingTest ? "正在发送测试短信..." : "发送一条测试短信到后端")
                    }
                    .foregroundStyle(NomiTheme.accent)
                }
                .disabled(isSendingTest)
            }

            Section {
                DisclosureGroup("高级：使用 Webhook URL 手动配置", isExpanded: $showWebhookFallback) {
                    Text(state.smsWebhookURL)
                        .font(.caption2.monospaced())
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .textSelection(.enabled)

                    Button {
                        copyToClipboard(state.smsWebhookURL)
                        copiedURL = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copiedURL = false
                        }
                    } label: {
                        Label(copiedURL ? "已复制 Webhook 地址" : "复制 Webhook 地址", systemImage: copiedURL ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                            .foregroundStyle(copiedURL ? Color.green : NomiTheme.accent)
                    }

                    Button(role: .destructive) {
                        Task { await state.rotateShortcutToken() }
                    } label: {
                        Label("重置我的专属快捷指令 Token", systemImage: "arrow.triangle.2.circlepath")
                            .font(.caption)
                    }
                }
                .font(.caption)
            }

            if !state.recentSMS.isEmpty {
                Section("已同步的近期短信（\(state.recentSMS.count)）") {
                    ForEach(state.recentSMS) { sms in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(sms.sender)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                Spacer()
                                Text(sms.receivedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                            Text(sms.body)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .lineLimit(3)
                        }
                        .padding(.vertical, 2)
                        .swipeActions {
                            Button(role: .destructive) {
                                Task { await state.deleteSMS(sms) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("信息（短信）集成")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func stepLine(_ num: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(num).")
                .font(.caption.weight(.bold))
                .foregroundStyle(NomiTheme.accent)
            Text(text)
                .font(.caption)
                .foregroundStyle(NomiTheme.inkPrimary)
        }
    }

    private func copyToClipboard(_ value: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }
}

private struct LocationIntegrationFlowSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0

    var body: some View {
        NavigationStack {
            Group {
                if step == 0 && state.latestLocation == nil && state.locationAuthState == .notDetermined {
                    introView
                } else {
                    manageView
                }
            }
            .background(NomiTheme.canvas)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
            }
            .task {
                await state.reloadLocationHistory()
            }
        }
    }

    private var introView: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.16, green: 0.56, blue: 0.98), Color(red: 0.08, green: 0.38, blue: 0.86)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 64, height: 64)
                    Image(systemName: "location.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.white)
                }

                Text("定位服务（当前位置）")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("让 Nomi 知道你身处何地，提供本地化建议")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                locationTrustRow(
                    icon: "sparkles",
                    title: "需要时自动获取，零多余打扰",
                    desc: "当你问到附近、天气、出行路线、当前位置或生成晨间简报时，Nomi 会自动获取一次最新位置融入上下文，平时不做定时追踪。"
                )
                locationTrustRow(
                    icon: "battery.100",
                    title: "按需单次定位，省电不打扰",
                    desc: "默认仅在使用期间按需获取单次定位，不进行后台持续高频追踪。"
                )
                locationTrustRow(
                    icon: "lock.shield",
                    title: "位置数据仅存于你自己的服务器",
                    desc: "所有位置记录仅保存在你自部署的 Nomi 后端，不与任何第三方共享，随时可删除历史记录。"
                )
            }
            .padding(.horizontal, 8)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = 1
                }
                Task {
                    await state.syncCurrentLocation(requestPermissionIfNeeded: true)
                }
            } label: {
                Text("开启并获取当前位置")
                    .font(.headline)
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(NomiTheme.inkPrimary, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }

    private func locationTrustRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }

    private var manageView: some View {
        Form {
            Section("当前位置") {
                if let latest = state.latestLocation {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label(latest.displayTitle, systemImage: "mappin.and.ellipse")
                                .font(.headline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            Text(latest.recordedAt, style: .relative)
                                .font(.caption2)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        if latest.displaySubtitle != latest.displayTitle {
                            Text(latest.displaySubtitle)
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        HStack(spacing: 12) {
                            Text(String(format: "%.4f, %.4f", latest.latitude, latest.longitude))
                            if let acc = latest.horizontalAccuracy {
                                Text("精度约 \(Int(acc.rounded()))m")
                            }
                            if !latest.deviceName.isEmpty {
                                Text(latest.deviceName)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    .padding(.vertical, 4)
                } else {
                    Text("尚未获取过位置。开启权限后，当对话涉及位置、天气、附近或出行，或生成简报时，App 会自动按需获取。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }

                HStack {
                    Text("系统定位权限")
                        .font(.subheadline)
                    Spacer()
                    Text(state.locationAuthState.displayName)
                        .font(.caption)
                        .foregroundStyle(state.locationAuthState == .authorized ? Color.green : NomiTheme.inkSecondary)
                }

                Button {
                    Task { await state.syncCurrentLocation(requestPermissionIfNeeded: true) }
                } label: {
                    HStack {
                        Spacer()
                        if state.isSyncingLocation {
                            ProgressView().controlSize(.small)
                            Text("正在定位并解析地址...")
                        } else {
                            Label("立即更新当前位置", systemImage: "location.fill")
                                .font(.headline)
                        }
                        Spacer()
                    }
                }
                .disabled(state.isSyncingLocation)
                .tint(NomiTheme.accent)
            }

            if !state.locationHistory.isEmpty {
                Section("最近位置记录（\(state.locationHistory.count)）") {
                    ForEach(state.locationHistory) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(item.displayTitle)
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text(item.recordedAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                            if item.displaySubtitle != item.displayTitle {
                                Text(item.displaySubtitle)
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .lineLimit(2)
                            }
                            Text(String(format: "%.4f, %.4f · %@", item.latitude, item.longitude, item.deviceName.isEmpty ? item.source : item.deviceName))
                                .font(.caption2)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        .padding(.vertical, 2)
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                Task { await state.deleteLocationSnapshot(item) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("定位服务")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}
