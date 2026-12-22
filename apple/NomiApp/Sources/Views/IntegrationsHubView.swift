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
    case life = "生活服务"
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
    @State private var showWeatherSetupSheet: Bool = false
    @State private var showAppleHealthSheet: Bool = false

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

                if selectedCategory == .all || selectedCategory == .life {
                    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let showWeather = q.isEmpty
                        || "和风天气预报气象空气质量预警生活服务".contains(q)
                        || "weather".contains(q)
                        || "qweather".contains(q)

                    if showWeather {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("生活服务")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.leading, 4)

                            integrationRow(
                                title: "和风天气",
                                subtitle: weatherSubtitle,
                                iconName: "cloud.sun.fill",
                                iconColors: [Color(red: 0.14, green: 0.62, blue: 0.96), Color(red: 0.08, green: 0.42, blue: 0.86)],
                                isConnected: state.qweatherConfig.isConfigured && state.qweatherConfig.isEnabled
                            ) {
                                showWeatherSetupSheet = true
                            }
                        }
                    }
                }

                if selectedCategory == .all || selectedCategory == .native {
                    let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    let showCalendar = q.isEmpty || "日历日程苹果系统".contains(q) || "apple".contains(q) || "calendar".contains(q)
                    let showReminders = q.isEmpty || "提醒事项待办清单苹果系统".contains(q) || "apple".contains(q) || "reminder".contains(q) || "todo".contains(q)
                    let showLocation = q.isEmpty || "定位位置坐标地理天气出行".contains(q) || "location".contains(q) || "iphone".contains(q) || "gps".contains(q)
                    let showHealth = q.isEmpty || "苹果健康睡眠步数心率运动体能训练血氧体重健康数据".contains(q) || "apple".contains(q) || "health".contains(q)

                    if showCalendar || showReminders || showLocation || showHealth {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("系统原生")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .padding(.leading, 4)

                            if showCalendar {
                                integrationRow(
                                    title: "Apple 日历",
                                    subtitle: calendarSubtitle,
                                    iconName: "calendar",
                                    iconColors: [NomiTheme.accent, Color(red: 0.85, green: 0.34, blue: 0.24)],
                                    isConnected: state.calendarAuthStatus.isAuthorized && state.isLocalSharingEnabled(.calendar)
                                ) {
                                    Task { await state.syncCalendarOnly(requestPermissionIfNeeded: true) }
                                }
                            }

                            if showReminders {
                                integrationRow(
                                    title: "提醒事项",
                                    subtitle: remindersSubtitle,
                                    iconName: "checklist",
                                    iconColors: [Color(red: 0.20, green: 0.56, blue: 0.98), Color(red: 0.28, green: 0.38, blue: 0.90)],
                                    isConnected: state.remindersAuthStatus.isAuthorized && state.isLocalSharingEnabled(.reminders)
                                ) {
                                    Task { await state.syncRemindersOnly(requestPermissionIfNeeded: true) }
                                }
                            }

                            if showLocation {
                                NavigationLink {
                                    LocationIntegrationDetailView(state: state)
                                } label: {
                                    locationIntegrationRow
                                }
                                .buttonStyle(.plain)
                            }

                            if showHealth {
                                integrationRow(
                                    title: "Apple 健康",
                                    subtitle: appleHealthSubtitle,
                                    iconName: "heart.fill",
                                    iconColors: [Color(red: 1.0, green: 0.22, blue: 0.37), Color(red: 0.88, green: 0.10, blue: 0.30)],
                                    isConnected: state.appleHealth.isEnabled
                                ) {
                                    showAppleHealthSheet = true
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
        .searchable(text: $searchText, prompt: "搜索")
        .task {
            await state.refreshEventKitAuthStatuses()
        }
        .sheet(item: $selectedMailSpec) { spec in
            MailIntegrationFlowSheet(
                state: state,
                spec: spec,
                existingAccount: connectedAccount(for: spec)
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showWeatherSetupSheet) {
            QWeatherIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAppleHealthSheet) {
            AppleHealthIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    private var calendarSubtitle: String {
        let count = state.calendarEvents.count
        if count > 0 {
            return "已同步 \(count) 条近期日程"
        }
        if state.calendarAuthStatus.isAuthorized && state.isLocalSharingEnabled(.calendar) {
            return "已连接 · 未来 7 天暂无日程"
        }
        if state.calendarAuthStatus == .denied {
            return "未授权 · 请在系统设置中开启日历权限"
        }
        return "同步系统日程，融入对话与晨间简报"
    }

    private var remindersSubtitle: String {
        let count = state.reminderItems.count
        if count > 0 {
            return "已同步 \(count) 条待办提醒"
        }
        if state.remindersAuthStatus.isAuthorized && state.isLocalSharingEnabled(.reminders) {
            return "已连接 · 暂无未完成提醒"
        }
        if state.remindersAuthStatus == .denied {
            return "未授权 · 请在系统设置中开启提醒事项权限"
        }
        return "同步待办与提醒，生成晨间简报"
    }

    private var appleHealthSubtitle: String {
        let health = state.appleHealth
        if health.hasData {
            var bits: [String] = [health.isEnabled ? "已开启" : "已暂停"]
            if let today = health.today {
                if let steps = today.steps {
                    bits.append("\(steps) 步")
                }
                if let sleep = today.sleepHours {
                    bits.append(String(format: "睡眠 %.1fh", sleep))
                }
                if let rhr = today.restingHeartRate {
                    bits.append("静息心率 \(Int(rhr.rounded()))")
                }
            }
            if bits.count == 1 {
                bits.append("已同步 \(health.daysCovered) 天数据")
            }
            return bits.joined(separator: " · ")
        }
        if health.isEnabled {
            return "已开启 · 等待同步健康数据"
        }
        return state.isHealthKitSupportedOnDevice
            ? "只读同步步数、睡眠、心率、运动与全项健康数据"
            : "共享查看 iPhone 同步的 Apple 健康摘要"
    }

    private var weatherSubtitle: String {
        let cfg = state.qweatherConfig
        if cfg.isConfigured {
            let status = cfg.isEnabled ? "已开启" : "已暂停"
            if !cfg.defaultCity.isEmpty {
                return "\(status) · 默认 \(cfg.defaultCity) · \(cfg.apiHost)"
            }
            return "\(status) · \(cfg.apiHost)"
        }
        return "对话与晨间简报按需查询实时天气、预报与预警"
    }

    private var locationDisplayTitle: String {
        #if os(iOS)
        return "iPhone Location"
        #else
        return "Mac Location"
        #endif
    }

    private var locationIntegrationRow: some View {
        HStack(spacing: 14) {
            locationPinBadge(size: 44, cornerRadius: 12, pinSize: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(locationDisplayTitle)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text("获取当前位置，作为参考")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)
            }

            Spacer()

            if state.locationAuthState == .authorized {
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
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
            integrationRowContent(
                title: title,
                subtitle: subtitle,
                iconName: iconName,
                iconColors: iconColors,
                isConnected: isConnected
            )
        }
        .buttonStyle(.plain)
    }

    private func integrationRowContent(
        title: String,
        subtitle: String,
        iconName: String,
        iconColors: [Color],
        isConnected: Bool
    ) -> some View {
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
                Image(systemName: "checkmark")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(Color.green)
                    .frame(width: 32, height: 32)
                    .background(Color.green.opacity(0.16), in: Circle())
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

private struct LocationIntegrationDetailView: View {
    @Bindable var state: NomiAppState
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @State private var showConsentSheet: Bool = false

    private var isConnected: Bool {
        state.locationAuthState == .authorized
    }

    private var displayTitle: String {
        #if os(iOS)
        return "iPhone Location"
        #else
        return "Mac Location"
        #endif
    }

    private var currentDeviceLabel: String {
        #if canImport(UIKit)
        return "\(UIDevice.current.name) (iOS \(UIDevice.current.systemVersion))"
        #else
        let v = ProcessInfo.processInfo.operatingSystemVersion
        let name = Host.current().localizedName ?? "Mac"
        return "\(name) (macOS \(v.majorVersion).\(v.minorVersion))"
        #endif
    }

    private var deviceIconName: String {
        #if os(iOS)
        return "iphone"
        #else
        return "laptopcomputer"
        #endif
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                // Hero Card
                VStack(spacing: 14) {
                    locationPinBadge(size: 62, cornerRadius: 16, pinSize: 28)

                    VStack(spacing: 6) {
                        Text(displayTitle)
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Text("获取当前位置，作为参考")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }

                    if isConnected {
                        Button {
                            state.openStreamWithDraft("我已经连接了 \(displayTitle)，教教我如何发挥它的价值？")
                        } label: {
                            Text("试试看")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .padding(.horizontal, 26)
                                .padding(.vertical, 10)
                                .background(NomiTheme.hairline.opacity(0.75), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 4)
                    } else {
                        Button {
                            showConsentSheet = true
                        } label: {
                            HStack(spacing: 8) {
                                if state.isSyncingLocation {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(NomiTheme.canvas)
                                }
                                Text("连接")
                                    .font(.subheadline.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.canvas)
                            .padding(.horizontal, 28)
                            .padding(.vertical, 10)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isSyncingLocation)
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .padding(.horizontal, 20)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                )

                // Available Devices Section
                VStack(alignment: .leading, spacing: 10) {
                    Text("\(displayTitle) 可用于以下设备")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.leading, 6)

                    HStack(spacing: 14) {
                        Image(systemName: deviceIconName)
                            .font(.title3)
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .frame(width: 28, height: 28)

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(currentDeviceLabel)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .lineLimit(1)

                                Text("本机")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(NomiTheme.hairline.opacity(0.65), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }

                            HStack(spacing: 6) {
                                Circle()
                                    .fill(state.isConnected ? Color.green : Color.orange)
                                    .frame(width: 6, height: 6)
                                Text(deviceStatusText)
                                    .font(.caption)
                                    .foregroundStyle(state.isConnected ? Color.green : NomiTheme.inkSecondary)
                                    .lineLimit(1)
                            }
                        }

                        Spacer(minLength: 4)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                    )
                }

                // Open System Settings Card
                Button {
                    openSystemLocationSettings()
                } label: {
                    HStack {
                        Text("打开系统设置")
                            .font(.body.weight(.medium))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                    )
                }
                .buttonStyle(.plain)

                if state.locationAuthState == .denied {
                    Text("系统定位权限当前已关闭，请点击上方「打开系统设置」允许 Nomi 访问位置信息。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.horizontal, 6)
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            state.refreshLocationAuthState()
            await state.reloadLocationHistory()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                state.refreshLocationAuthState()
                if state.locationAuthState == .authorized && state.latestLocation == nil {
                    Task { await state.syncCurrentLocation(requestPermissionIfNeeded: false, silent: true) }
                }
            }
        }
        .sheet(isPresented: $showConsentSheet) {
            LocationConsentSheet(displayTitle: displayTitle) {
                showConsentSheet = false
                Task {
                    await state.syncCurrentLocation(requestPermissionIfNeeded: true, silent: false)
                }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
    }

    private var deviceStatusText: String {
        guard state.isConnected else { return "离线" }
        if let latest = state.latestLocation, !latest.displayTitle.isEmpty {
            return "在线 · \(latest.displayTitle)"
        }
        return "在线"
    }

    private func openSystemLocationSettings() {
        #if canImport(UIKit)
        if let url = URL(string: UIApplication.openSettingsURLString) {
            openURL(url)
        }
        #elseif canImport(AppKit)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            openURL(url)
        }
        #endif
    }
}

private func locationPinBadge(size: CGFloat, cornerRadius: CGFloat, pinSize: CGFloat) -> some View {
    ZStack {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color.white)
            .frame(width: size, height: size)
            .shadow(color: Color.black.opacity(0.08), radius: 10, x: 0, y: 4)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(Color.black.opacity(0.06), lineWidth: 0.5)
            )
        Image(systemName: "mappin.circle.fill")
            .symbolRenderingMode(.palette)
            .foregroundStyle(
                Color.white,
                LinearGradient(
                    colors: [Color(red: 0.25, green: 0.62, blue: 1.0), Color(red: 0.12, green: 0.44, blue: 0.96)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .font(.system(size: pinSize, weight: .semibold))
    }
}

private struct LocationConsentSheet: View {
    let displayTitle: String
    let onContinue: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 22) {
            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .frame(width: 34, height: 34)
                        .background(NomiTheme.surface, in: Circle())
                        .overlay(Circle().stroke(NomiTheme.hairline, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 8)

            VStack(spacing: 12) {
                locationPinBadge(size: 56, cornerRadius: 14, pinSize: 26)

                Text(displayTitle)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("获取当前位置，作为参考")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                consentRow(
                    icon: "sparkles",
                    title: "让 Nomi 更好地帮你",
                    desc: "授权位置后，Nomi 可以获取你当前的位置，帮你查找附近地点、估算出行时间，并提供更贴近所在地的天气与建议。"
                )
                consentRow(
                    icon: "lock",
                    title: "数据由你掌控",
                    desc: "你的数据仅保存在你自己的 Nomi 服务器，仅供你本人使用，绝不会与他人共享。你可以随时在「系统设置」中断开连接。"
                )
                consentRow(
                    icon: "eye",
                    title: "需要保持关注",
                    desc: "AI 可能会出错，请核实重要信息和操作。"
                )
            }
            .padding(.horizontal, 6)
            .padding(.top, 4)

            Spacer(minLength: 8)

            Button {
                onContinue()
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
        .padding(.horizontal, 24)
        .padding(.bottom, 24)
        .background(NomiTheme.canvas)
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 500)
        #endif
    }

    private func consentRow(icon: String, title: String, desc: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon)
                .font(.body.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
                .frame(width: 24, height: 24)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                Text(desc)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
    }
}

private struct QWeatherIntegrationFlowSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0
    @State private var isEnabled: Bool = true
    @State private var apiHost: String = ""
    @State private var apiKey: String = ""
    @State private var defaultCity: String = ""
    @State private var isTesting: Bool = false
    @State private var isSaving: Bool = false
    @State private var statusMessage: String?
    @State private var isError: Bool = false

    private var isAlreadyConfigured: Bool {
        state.qweatherConfig.isConfigured
    }

    var body: some View {
        NavigationStack {
            Group {
                if step == 0 && !isAlreadyConfigured {
                    introView
                } else {
                    configFormView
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
                let cfg = state.qweatherConfig
                isEnabled = cfg.isConfigured ? cfg.isEnabled : true
                apiHost = cfg.apiHost
                apiKey = ""
                defaultCity = cfg.defaultCity
                if cfg.isConfigured {
                    step = 1
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 540)
        #endif
    }

    private var introView: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 0.14, green: 0.62, blue: 0.96), Color(red: 0.08, green: 0.42, blue: 0.86)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 64, height: 64)
                    Image(systemName: "cloud.sun.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.white)
                }

                Text("和风天气")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("让 Nomi 实时感知天气变化，按需查询")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                weatherTrustRow(
                    icon: "sparkles",
                    title: "对话与晨间简报按需调用",
                    desc: "开启后，当你在对话中问到天气、降雨带伞、穿衣、空气质量、灾害预警、日出日落或历史天气，以及生成每日晨间简报时，Nomi 会自动按需查询和风天气。"
                )
                weatherTrustRow(
                    icon: "location",
                    title: "优先定位，支持默认城市兜底",
                    desc: "未指明城市时优先结合设备当前定位查询，无定位时自动回退到你设置的默认城市。"
                )
                weatherTrustRow(
                    icon: "lock.shield",
                    title: "账号独立配置，安全隔离",
                    desc: "你的专属 API Host 与 API Key / JWT 仅保存在你自己的 Nomi 服务器中，随时可暂停开关或断开连接。"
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

    private func weatherTrustRow(icon: String, title: String, desc: String) -> some View {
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

    private var detectedAuthHint: String? {
        let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let isJWT = trimmed.lowercased().hasPrefix("bearer ") || trimmed.split(separator: ".").count == 3
            return isJWT ? "自动识别鉴权方式：JWT Bearer" : "自动识别鉴权方式：X-QW-Api-Key"
        }
        if state.qweatherConfig.hasAPIKey {
            let modeLabel = state.qweatherConfig.authMode == "jwt" ? "JWT Bearer" : "X-QW-Api-Key"
            return "已保存凭据（\(state.qweatherConfig.apiKeyMasked) · \(modeLabel)）"
        }
        return nil
    }

    private var canSubmit: Bool {
        let hostOK = !apiHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if state.qweatherConfig.hasAPIKey {
            return hostOK
        }
        return hostOK && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var configFormView: some View {
        Form {
            Section {
                Toggle("开启天气预报", isOn: $isEnabled)
                    .tint(NomiTheme.accent)
            } footer: {
                Text("开启后，对话涉及天气相关问题以及每日晨间简报都会自动查询和风天气；关闭后将暂停所有天气请求。")
                    .font(.caption)
            }

            Section {
                TextField("专属 API Host（如 xxx.re.qweatherapi.com）", text: $apiHost)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif

                SecureField(
                    state.qweatherConfig.hasAPIKey
                        ? "API Key / JWT（留空保持原凭据不变）"
                        : "API Key 或 Ed25519 JWT",
                    text: $apiKey
                )

                if let hint = detectedAuthHint {
                    Text(hint)
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }

                TextField("默认城市（可选，如 上海、北京）", text: $defaultCity)
                    .autocorrectionDisabled()
            } header: {
                Text("和风天气凭据与兜底")
            } footer: {
                Text("未指定城市时优先使用已上报的设备定位；若无定位记录，将使用此处设置的默认城市。")
                    .font(.caption)
            }

            Section("如何获取 API Host 与凭据") {
                guideStep(1, "登录和风天气开发控制台 → 「设置」复制你的专属 API Host（如 xxx.re.qweatherapi.com）")
                guideStep(2, "进入「项目管理」创建或打开项目，创建 API Key 或 Ed25519 JWT 凭据并粘贴到上方")
                guideStep(3, "支持和风全套免费能力：GeoAPI、实况、逐小时、7日预报、5分钟降水、预警、生活指数、AQI、天文与10日历史天气")
                if let url = URL(string: "https://console.qweather.com") {
                    Link("打开和风天气开发控制台", destination: url)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.accent)
                }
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
                    Task { await runConnectionTest() }
                } label: {
                    HStack {
                        Spacer()
                        if isTesting {
                            ProgressView().controlSize(.small)
                            Text("正在验证连接...")
                        } else {
                            Text("测试连接")
                        }
                        Spacer()
                    }
                }
                .disabled(!canSubmit || isTesting || isSaving)

                Button {
                    Task { await saveAndConnect() }
                } label: {
                    HStack {
                        Spacer()
                        if isSaving {
                            ProgressView().controlSize(.small)
                            Text("正在保存...")
                        } else {
                            Text(isAlreadyConfigured ? "保存设置" : "保存并连接和风天气")
                                .font(.headline)
                        }
                        Spacer()
                    }
                }
                .disabled(!canSubmit || isSaving || isTesting)
                .tint(NomiTheme.accent)

                if isAlreadyConfigured {
                    Button(role: .destructive) {
                        Task {
                            await state.deleteQWeatherConfig()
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
        .navigationTitle(isAlreadyConfigured ? "和风天气设置" : "连接和风天气")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func guideStep(_ index: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(index).")
                .font(.caption.weight(.bold))
                .foregroundStyle(NomiTheme.accent)
            Text(text)
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
        }
    }

    private func runConnectionTest() async {
        isTesting = true
        statusMessage = nil
        isError = false
        defer { isTesting = false }

        let result = await state.testQWeatherConnection(
            apiHost: apiHost.trimmingCharacters(in: .whitespacesAndNewlines),
            apiKey: apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        isError = !result.ok
        statusMessage = result.message
    }

    private func saveAndConnect() async {
        isSaving = true
        statusMessage = nil
        isError = false
        defer { isSaving = false }

        let cleanHost = apiHost.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCity = defaultCity.trimmingCharacters(in: .whitespacesAndNewlines)

        let credentialsChanged = !isAlreadyConfigured
            || cleanHost != state.qweatherConfig.apiHost
            || !cleanKey.isEmpty
        if isEnabled && credentialsChanged {
            let test = await state.testQWeatherConnection(apiHost: cleanHost, apiKey: cleanKey)
            if !test.ok {
                isError = true
                statusMessage = "连接验证失败：\(test.message)"
                return
            }
        }

        let draft = QWeatherConfigDraft(
            isEnabled: isEnabled,
            apiHost: cleanHost,
            apiKey: cleanKey.isEmpty ? nil : cleanKey,
            defaultCity: cleanCity
        )
        guard await state.saveQWeatherConfig(draft) != nil else {
            isError = true
            statusMessage = state.errorBanner ?? "保存失败，请检查网络连接。"
            return
        }
        dismiss()
    }
}

private struct AppleHealthIntegrationFlowSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var step: Int = 0
    @State private var showClearConfirm: Bool = false

    private var hasConfiguredOrData: Bool {
        state.appleHealth.isEnabled || state.appleHealth.hasData
    }

    var body: some View {
        NavigationStack {
            Group {
                if step == 0 && !hasConfiguredOrData {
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
                await state.refreshAppleHealthSummary()
                if hasConfiguredOrData {
                    step = 1
                }
            }
            .confirmationDialog(
                "确认清空已同步的 Apple 健康数据？",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("清空云端健康数据", role: .destructive) {
                    Task { await state.clearAppleHealthData() }
                }
                Button("取消", role: .cancel) {}
            } message: {
                Text("仅删除同步到你 Nomi 服务器中的副本，不会影响你手机「健康」App 中的原始记录。")
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 540)
        #endif
    }

    private var introView: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 8)

            VStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(
                            colors: [Color(red: 1.0, green: 0.22, blue: 0.37), Color(red: 0.88, green: 0.10, blue: 0.30)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ))
                        .frame(width: 64, height: 64)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 28, weight: .semibold))
                        .foregroundStyle(Color.white)
                }

                Text("Apple 健康")
                    .font(.title2.weight(.bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Text("让 Nomi 了解你的身体状态，提供更贴心的建议")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            VStack(alignment: .leading, spacing: 18) {
                healthTrustRow(
                    icon: "sparkles",
                    title: "全品类只读同步，融入对话与晨间简报",
                    desc: "覆盖步数、活动三环、体能训练、睡眠阶段、心率/静息心率/HRV、血氧、血压、血糖、身体测量、营养饮水等全项健康数据，App 启动与对话涉健康时自动刷新。"
                )
                healthTrustRow(
                    icon: "lock.shield",
                    title: "仅只读权限，数据归你掌控",
                    desc: "Nomi 仅申请只读权限，不会修改或写入你的 Apple 健康记录。同步数据仅保存在你自己的 Nomi 后端，随时可暂停或清空。"
                )
                healthTrustRow(
                    icon: "macbook.and.iphone",
                    title: "iPhone 采集，多端共享",
                    desc: "在 iPhone 授权同步后，你的 Mac 端 Nomi 也能在对话与晨间简报中直接参考最新健康摘要。"
                )
            }
            .padding(.horizontal, 8)

            Spacer()

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    step = 1
                }
                Task {
                    await state.connectAndSyncAppleHealth()
                }
            } label: {
                Text(state.isHealthKitSupportedOnDevice ? "授权并同步 Apple 健康" : "进入管理页面")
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

    private func healthTrustRow(icon: String, title: String, desc: String) -> some View {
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
            Section {
                Toggle(
                    "开启 Apple 健康",
                    isOn: Binding(
                        get: { state.appleHealth.isEnabled },
                        set: { newValue in
                            Task { await state.setAppleHealthEnabled(newValue) }
                        }
                    )
                )
                .tint(NomiTheme.accent)
            } footer: {
                Text("开启后，App 启动/切前台以及对话涉及睡眠、运动、心率或身体状态时将自动同步，并融入每日晨间简报。")
                    .font(.caption)
            }

            Section("最近健康摘要") {
                if state.appleHealth.hasData {
                    if let syncedAt = state.appleHealth.syncedAt {
                        HStack {
                            Text("最近同步")
                                .font(.subheadline)
                            Spacer()
                            Text("\(syncedAt.formatted(date: .abbreviated, time: .shortened))\(state.appleHealth.deviceName.isEmpty ? "" : " · \(state.appleHealth.deviceName)")")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                    }

                    if let today = state.appleHealth.today {
                        let summaryPairs = buildSummaryPairs(today: today, profile: state.appleHealth.profile)
                        if !summaryPairs.isEmpty {
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                                ForEach(summaryPairs, id: \.title) { item in
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(item.title)
                                            .font(.caption2)
                                            .foregroundStyle(NomiTheme.inkSecondary)
                                        Text(item.value)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(NomiTheme.inkPrimary)
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(10)
                                    .background(NomiTheme.canvas, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    HStack {
                        Text("已覆盖天数")
                            .font(.subheadline)
                        Spacer()
                        Text("近 \(state.appleHealth.daysCovered) 天 · \(state.appleHealth.latestMetrics.count) 项指标 · \(state.appleHealth.recentWorkouts.count) 次训练")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                } else if !state.isHealthKitSupportedOnDevice {
                    Text("macOS 暂不支持直接读取 Apple 健康。请在登录同一账号的 iPhone 端 Nomi 中打开「应用与集成中心 → Apple 健康」完成授权同步，此处会自动展示最新健康摘要。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                } else {
                    Text("尚未同步到健康数据。点击下方按钮授权并同步（可在系统健康权限页点击「全部打开」以同步全项数据）。")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            }

            if !state.appleHealth.recentWorkouts.isEmpty {
                Section("近期体能训练（\(state.appleHealth.recentWorkouts.count)）") {
                    ForEach(state.appleHealth.recentWorkouts.prefix(5)) { workout in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(workout.activityType)
                                    .font(.subheadline.weight(.medium))
                                Text(workout.startAt.formatted(date: .abbreviated, time: .shortened))
                                    .font(.caption2)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                Text("\(Int(workout.durationMinutes.rounded())) 分钟")
                                    .font(.subheadline.weight(.semibold))
                                if let kcal = workout.energyKcal {
                                    Text("\(Int(kcal.rounded())) 千卡")
                                        .font(.caption2)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    Task {
                        if state.isHealthKitSupportedOnDevice {
                            await state.syncAppleHealth(requestPermissionIfNeeded: true, silent: false)
                        } else {
                            await state.refreshAppleHealthSummary()
                        }
                    }
                } label: {
                    HStack {
                        Spacer()
                        if state.isSyncingHealth {
                            ProgressView().controlSize(.small)
                            Text("正在同步 Apple 健康...")
                        } else {
                            Label(
                                state.isHealthKitSupportedOnDevice ? "立即同步 Apple 健康" : "刷新云端健康摘要",
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                            .font(.headline)
                        }
                        Spacer()
                    }
                }
                .disabled(state.isSyncingHealth)
                .tint(NomiTheme.accent)

                if state.appleHealth.hasData {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        HStack {
                            Spacer()
                            Text("清空已同步的健康数据")
                            Spacer()
                        }
                    }
                }
            } footer: {
                if state.isHealthKitSupportedOnDevice {
                    Text("若需要增减单项权限，可前往 iPhone「设置 → 健康 → 数据访问与设备 → Nomi」随时调整。")
                        .font(.caption)
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Apple 健康")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func buildSummaryPairs(
        today: AppleHealthDailySummary,
        profile: AppleHealthProfile
    ) -> [(title: String, value: String)] {
        var items: [(title: String, value: String)] = []
        if let steps = today.steps {
            items.append(("今日步数", "\(steps) 步"))
        }
        if let kcal = today.activeEnergyKcal {
            items.append(("活动能量", "\(Int(kcal.rounded())) 千卡"))
        }
        if let sleep = today.sleepHours {
            items.append(("睡眠时长", String(format: "%.1f 小时", sleep)))
        }
        if let ex = today.exerciseMinutes {
            items.append(("锻炼时长", "\(Int(ex.rounded())) 分钟"))
        }
        if let rhr = today.restingHeartRate {
            items.append(("静息心率", "\(Int(rhr.rounded())) bpm"))
        } else if let hr = today.heartRateAvg {
            items.append(("平均心率", "\(Int(hr.rounded())) bpm"))
        }
        if let hrv = today.hrvMs {
            items.append(("心率变异性", "\(Int(hrv.rounded())) ms"))
        }
        if let spo2 = today.spo2Pct {
            items.append(("血氧饱和度", String(format: "%.1f%%", spo2)))
        }
        if let weight = profile.latestWeightKg {
            items.append(("最新体重", String(format: "%.1f kg", weight)))
        }
        return items
    }
}
