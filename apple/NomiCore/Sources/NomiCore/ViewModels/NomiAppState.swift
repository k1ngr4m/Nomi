import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

public enum NomiAppTab: String, Sendable, Hashable {
    case stream
    case memories
    case settings
}

@Observable
@MainActor
public final class NomiAppState {
    // Navigation
    public var selectedTab: NomiAppTab = .stream
    public var navigateToStreamTrigger: Int = 0

    // Authentication & Connection Status
    public var currentUser: NomiUser?
    public var isAuthenticated: Bool { currentUser != nil }
    public var isCheckingAuth: Bool = true
    public var isAuthenticating: Bool = false
    public var authError: String?

    public var isConnected: Bool = false
    public var isLoadingInitial: Bool = false
    public var errorBanner: String?
    public var toastMessage: String?

    // Continuous Stream
    public var messages: [StreamMessage] = []
    public var composerText: String = ""
    public var isStreaming: Bool = false
    public var executedActionIDs: Set<String> = []

    // Briefing & Schedule
    public var todayBriefing: Briefing?
    public var isGeneratingBriefing: Bool = false
    public var upcomingEvents: [SyncedEventPayload] = []
    public var isSyncingCalendar: Bool = false

    // Memories
    public var memories: [MemoryItem] = []
    public var memorySearchQuery: String = ""

    // Settings
    public var providers: [ModelProvider] = []
    public var preferences: UserPreferences = UserPreferences()

    // Emails
    public var emailAccounts: [EmailAccount] = []
    public var recentEmails: [SyncedEmail] = []
    public var isSyncingEmails: Bool = false

    // Location (CoreLocation / iOS Shortcuts)
    public var locationHistory: [LocationSnapshot] = []
    public var latestLocation: LocationSnapshot? { locationHistory.first }
    public var isSyncingLocation: Bool = false
    public var locationAuthState: LocationAuthorizationState = .notDetermined

    // Weather (QWeather)
    public var qweatherConfig: QWeatherConfig = QWeatherConfig()

    // Apple Health (HealthKit)
    public var appleHealth: AppleHealthState = AppleHealthState()
    public var isSyncingHealth: Bool = false
    public var isHealthKitSupportedOnDevice: Bool { healthKit.isAvailable }

    private let sessionStore: AuthSessionStore
    private let api: NomiAPIClient
    private let eventKit = EventKitManager()
    private let locationManager = LocationManager()
    private let healthKit = HealthKitManager()
    private let notifications = LocalNotificationManager()
    private var lastAutoHealthSyncAt: Date?

    public init(
        sessionStore: AuthSessionStore = AuthSessionStore(),
        serverURL: String = NomiServerDefaults.serverURL
    ) {
        self.sessionStore = sessionStore
        let token = sessionStore.loadToken() ?? ""
        self.currentUser = token.isEmpty ? nil : sessionStore.loadCachedUser()
        self.api = NomiAPIClient(baseURL: serverURL, accessToken: token)
    }

    private var currentDeviceName: String {
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        return Host.current().localizedName ?? "Mac"
        #endif
    }

    public func bootstrap() async {
        isCheckingAuth = true
        defer { isCheckingAuth = false }

        guard let token = sessionStore.loadToken(), !token.isEmpty else {
            currentUser = nil
            isConnected = false
            return
        }

        await api.updateCredentials(baseURL: NomiServerDefaults.serverURL, accessToken: token)

        do {
            let user = try await api.fetchCurrentUser()
            currentUser = user
            sessionStore.saveCachedUser(user)
            await loadAuthenticatedWorkspace()
        } catch NomiAPIError.unauthorized {
            await clearLocalSession()
            authError = "登录状态已过期，请重新登录。"
        } catch {
            isConnected = false
            errorBanner = error.localizedDescription
        }
    }

    private func loadAuthenticatedWorkspace() async {
        isLoadingInitial = true
        defer { isLoadingInitial = false }

        do {
            _ = try await api.checkHealth()
            isConnected = true
            errorBanner = nil

            async let msgsTask = api.fetchMessages(limit: 80)
            async let briefingTask = api.fetchTodayBriefing()
            async let memoriesTask = api.fetchMemories()
            async let providersTask = api.fetchProviders()
            async let prefsTask = api.fetchPreferences()
            async let emailAccTask = api.fetchEmailAccounts()
            async let recentEmailTask = api.fetchRecentEmails(limit: 20)
            async let locationHistoryTask = api.fetchLocationHistory(limit: 20)
            async let qweatherTask = api.fetchQWeatherConfig()
            async let appleHealthTask = api.fetchAppleHealthSummary()

            self.messages = try await msgsTask
            self.todayBriefing = try await briefingTask
            self.memories = try await memoriesTask
            self.providers = try await providersTask
            self.preferences = try await prefsTask
            self.emailAccounts = (try? await emailAccTask) ?? []
            self.recentEmails = (try? await recentEmailTask) ?? []
            self.locationHistory = (try? await locationHistoryTask) ?? []
            self.qweatherConfig = (try? await qweatherTask) ?? QWeatherConfig()
            self.appleHealth = (try? await appleHealthTask) ?? AppleHealthState()
            self.locationAuthState = locationManager.authorizationState

            await notifications.scheduleDailyBriefingReminder(
                hour: preferences.briefingHour,
                minute: preferences.briefingMinute
            )
            await syncSystemCalendar(requestPermissionIfNeeded: true)
            if appleHealth.isEnabled && healthKit.isAvailable {
                await syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
            }
        } catch NomiAPIError.unauthorized {
            await clearLocalSession()
            authError = "登录状态已过期，请重新登录。"
        } catch {
            isConnected = false
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Authentication

    public func register(
        email: String?,
        username: String?,
        password: String,
        displayName: String = ""
    ) async {
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let resp = try await api.register(
                email: email?.trimmingCharacters(in: .whitespacesAndNewlines),
                username: username?.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                deviceName: currentDeviceName
            )
            await applyAuthSuccess(resp)
        } catch {
            authError = error.localizedDescription
        }
    }

    public func login(identifier: String, password: String) async {
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let resp = try await api.login(
                identifier: identifier.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                deviceName: currentDeviceName
            )
            await applyAuthSuccess(resp)
        } catch {
            authError = error.localizedDescription
        }
    }

    public func loginWithApple(
        identityToken: String,
        fullName: String = "",
        email: String? = nil
    ) async {
        isAuthenticating = true
        authError = nil
        defer { isAuthenticating = false }

        do {
            let resp = try await api.loginWithApple(
                identityToken: identityToken,
                fullName: fullName.trimmingCharacters(in: .whitespacesAndNewlines),
                email: email?.trimmingCharacters(in: .whitespacesAndNewlines),
                deviceName: currentDeviceName
            )
            await applyAuthSuccess(resp)
        } catch {
            authError = error.localizedDescription
        }
    }

    public func logout() async {
        try? await api.logout()
        await clearLocalSession()
    }

    public func changePassword(currentPassword: String, newPassword: String) async -> String? {
        do {
            let updated = try await api.changePassword(
                currentPassword: currentPassword,
                newPassword: newPassword
            )
            currentUser = updated
            sessionStore.saveCachedUser(updated)
            showToast(updated.hasPassword ? "密码已更新" : "密码已设置")
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func rotateShortcutToken() async {
        do {
            let newToken = try await api.rotateShortcutToken()
            if var user = currentUser {
                user.shortcutToken = newToken
                currentUser = user
                sessionStore.saveCachedUser(user)
            }
            showToast("已重置个人快捷指令 Token")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func applyAuthSuccess(_ resp: AuthResponse) async {
        sessionStore.saveToken(resp.accessToken)
        sessionStore.saveCachedUser(resp.user)
        await api.updateCredentials(baseURL: NomiServerDefaults.serverURL, accessToken: resp.accessToken)
        currentUser = resp.user
        authError = nil
        await loadAuthenticatedWorkspace()
    }

    private func clearLocalSession() async {
        sessionStore.clearAll()
        await api.updateCredentials(baseURL: NomiServerDefaults.serverURL, accessToken: "")
        currentUser = nil
        isConnected = false
        errorBanner = nil
        messages = []
        composerText = ""
        isStreaming = false
        executedActionIDs = []
        todayBriefing = nil
        upcomingEvents = []
        memories = []
        providers = []
        preferences = UserPreferences()
        emailAccounts = []
        recentEmails = []
        locationHistory = []
        qweatherConfig = QWeatherConfig()
        appleHealth = AppleHealthState()
        lastAutoHealthSyncAt = nil
        selectedTab = .stream
    }

    public func openStreamWithDraft(_ text: String) {
        composerText = text
        selectedTab = .stream
        navigateToStreamTrigger += 1
    }

    // MARK: - Continuous Stream

    public func sendCurrentMessage() async {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }
        composerText = ""
        await sendMessage(trimmed)
    }

    public func sendMessage(_ rawContent: String, attachments: [StreamAttachmentInput] = []) async {
        let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !attachments.isEmpty), !isStreaming else { return }

        isStreaming = true
        errorBanner = nil

        let optimisticMeta = MessageMetadata(
            attachments: attachments.isEmpty ? nil : attachments.map(\.summary)
        )
        let optimisticUser = StreamMessage(role: .user, content: trimmed, metadata: optimisticMeta)
        let placeholderAssistantID = "streaming-\(UUID().uuidString)"
        let placeholderAssistant = StreamMessage(id: placeholderAssistantID, role: .assistant, content: "")

        messages.append(optimisticUser)
        messages.append(placeholderAssistant)

        if Self.messageNeedsLocation(trimmed) {
            refreshLocationAuthState()
            if locationAuthState == .authorized || locationAuthState == .notDetermined {
                await syncCurrentLocation(
                    requestPermissionIfNeeded: true,
                    timeoutSeconds: 5,
                    silent: true
                )
            }
        }

        if appleHealth.isEnabled && Self.messageNeedsHealth(trimmed) {
            if healthKit.isAvailable {
                await syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
            } else {
                await refreshAppleHealthSummary()
            }
        }

        do {
            let stream = await api.sendMessageStream(content: trimmed, attachments: attachments)
            for try await chunk in stream {
                switch chunk {
                case let .userMessage(confirmedUser):
                    if let idx = messages.firstIndex(where: { $0.id == optimisticUser.id }) {
                        messages[idx] = confirmedUser
                    }
                case let .delta(text):
                    if let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }) {
                        messages[idx].content += text
                    }
                case let .memoriesExtracted(newMemories):
                    for mem in newMemories {
                        if !memories.contains(where: { $0.id == mem.id }) {
                            memories.insert(mem, at: 0)
                        }
                    }
                    if !newMemories.isEmpty {
                        showToast("已记住 \(newMemories.count) 条新偏好/事实")
                    }
                case let .done(finalAssistant):
                    if let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }) {
                        messages[idx] = finalAssistant
                    }
                }
            }
        } catch {
            errorBanner = error.localizedDescription
            if let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }),
               messages[idx].content.isEmpty {
                messages.remove(at: idx)
            }
        }

        isStreaming = false
    }

    // MARK: - Briefing

    public func generateBriefing() async {
        isGeneratingBriefing = true
        defer { isGeneratingBriefing = false }
        refreshLocationAuthState()
        if locationAuthState == .authorized {
            await syncCurrentLocation(
                requestPermissionIfNeeded: false,
                timeoutSeconds: 5,
                silent: true
            )
        }
        if appleHealth.isEnabled && healthKit.isAvailable {
            await syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
        }
        do {
            let briefing = try await api.generateTodayBriefing(force: true)
            todayBriefing = briefing
            showToast("今日简报已更新")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func markCurrentBriefingRead() async {
        guard let briefing = todayBriefing, !briefing.isRead else { return }
        if let updated = try? await api.markBriefingRead(id: briefing.id) {
            todayBriefing = updated
        }
    }

    // MARK: - EventKit Calendar & Reminders

    public func syncSystemCalendar(requestPermissionIfNeeded: Bool = true) async {
        isSyncingCalendar = true
        defer { isSyncingCalendar = false }

        if requestPermissionIfNeeded {
            _ = await eventKit.requestAccess()
        }
        let fetched = await eventKit.fetchUpcomingEvents(daysAhead: 7)
        upcomingEvents = fetched
        guard isConnected else { return }
        do {
            try await api.syncCalendarEvents(fetched, replaceMissing: true)
            if requestPermissionIfNeeded {
                showToast("已同步 \(fetched.count) 条系统日程与提醒")
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func executeClientAction(_ action: NomiClientAction) async {
        do {
            try await eventKit.executeAction(action)
            executedActionIDs.insert(action.id)
            showToast("已写入系统：\(action.title)")
            await syncSystemCalendar(requestPermissionIfNeeded: false)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Memories

    public func reloadMemories() async {
        do {
            memories = try await api.fetchMemories(query: memorySearchQuery)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func addMemory(category: MemoryCategory, content: String, importance: Int = 3) async {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let created = try await api.createMemory(category: category, content: trimmed, importance: importance)
            memories.insert(created, at: 0)
            showToast("已保存记忆")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteMemory(_ item: MemoryItem) async {
        do {
            try await api.deleteMemory(id: item.id)
            memories.removeAll { $0.id == item.id }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Settings

    public func saveProvider(_ draft: ModelProviderDraft) async {
        do {
            let saved = try await api.saveProvider(draft)
            mergeSavedProvider(saved)
            showToast("模型配置已保存：\(saved.name)")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func updateProvider(id: String, draft: ModelProviderDraft) async {
        do {
            let saved = try await api.updateProvider(id: id, draft: draft)
            mergeSavedProvider(saved)
            showToast("模型配置已更新：\(saved.name)")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func fetchAvailableModels(
        providerID: String?,
        providerType: String,
        baseURL: String,
        apiKey: String
    ) async -> (models: [String], source: String, error: String?) {
        do {
            return try await api.fetchProviderModels(
                providerID: providerID,
                providerType: providerType,
                baseURL: baseURL,
                apiKey: apiKey
            )
        } catch {
            errorBanner = error.localizedDescription
            return ([], "preset", error.localizedDescription)
        }
    }

    private func mergeSavedProvider(_ saved: ModelProvider) {
        providers.removeAll { $0.id == saved.id }
        if saved.isDefault {
            for idx in providers.indices {
                providers[idx].isDefault = false
            }
        }
        providers.insert(saved, at: 0)
    }

    public func deleteProvider(_ provider: ModelProvider) async {
        do {
            try await api.deleteProvider(id: provider.id)
            providers.removeAll { $0.id == provider.id }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func savePreferences() async {
        do {
            preferences = try await api.updatePreferences(preferences)
            await notifications.scheduleDailyBriefingReminder(
                hour: preferences.briefingHour,
                minute: preferences.briefingMinute
            )
            showToast("个人偏好已保存")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Emails (IMAP)

    public func saveEmailAccount(_ draft: EmailAccountDraft) async -> EmailAccount? {
        do {
            let saved = try await api.createEmailAccount(draft)
            emailAccounts.append(saved)
            showToast("邮箱已添加：\(saved.name)")
            return saved
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func updateEmailAccount(id: String, draft: EmailAccountDraft) async -> EmailAccount? {
        do {
            let updated = try await api.updateEmailAccount(id: id, draft: draft)
            if let idx = emailAccounts.firstIndex(where: { $0.id == id }) {
                emailAccounts[idx] = updated
            } else {
                emailAccounts.append(updated)
            }
            showToast("邮箱已更新：\(updated.name)")
            return updated
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func deleteEmailAccount(_ account: EmailAccount) async {
        do {
            try await api.deleteEmailAccount(id: account.id)
            emailAccounts.removeAll { $0.id == account.id }
            recentEmails.removeAll { $0.accountID == account.id }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func testEmailAccount(id: String) async -> EmailTestResult {
        do {
            return try await api.testEmailAccount(id: id)
        } catch {
            return EmailTestResult(ok: false, message: error.localizedDescription, totalMessages: 0)
        }
    }

    public func syncEmailsNow(accountID: String? = nil) async {
        isSyncingEmails = true
        defer { isSyncingEmails = false }
        do {
            let res = try await api.syncEmails(accountID: accountID)
            emailAccounts = (try? await api.fetchEmailAccounts()) ?? emailAccounts
            recentEmails = (try? await api.fetchRecentEmails(limit: 20)) ?? recentEmails
            if !res.errors.isEmpty {
                errorBanner = res.errors.joined(separator: "；")
            } else {
                showToast("已同步 \(res.fetchedEmails) 封近期邮件")
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Location (CoreLocation)

    public func refreshLocationAuthState() {
        locationAuthState = locationManager.authorizationState
    }

    public func reloadLocationHistory() async {
        refreshLocationAuthState()
        if let fetched = try? await api.fetchLocationHistory(limit: 20) {
            locationHistory = fetched
        }
    }

    public static func messageNeedsLocation(_ text: String) -> Bool {
        let lower = text.lowercased()
        let keywords = [
            "我在哪", "我在哪儿", "我在哪里", "当前位置", "现在位置", "所在位置", "我的位置", "定位",
            "附近", "周边", "周围", "边上", "旁边", "这附近", "这里有", "离我", "最近",
            "天气", "气温", "温度", "下雨", "下雪", "空气", "雾霾", "pm2.5", "aqi", "穿什么", "穿衣",
            "带伞", "雨伞", "防晒", "紫外线", "降温", "升温", "台风", "预报", "日出", "日落", "湿度", "风力", "冷不冷", "热不热",
            "导航", "路线", "怎么去", "怎么走", "通勤", "堵车", "路况", "打车", "开车去", "多远", "多久到",
            "where am i", "my location", "nearby", "near me", "weather", "forecast", "rain", "umbrella", "commute", "traffic", "directions"
        ]
        return keywords.contains { lower.contains($0) }
    }

    @discardableResult
    public func syncCurrentLocation(
        requestPermissionIfNeeded: Bool = true,
        timeoutSeconds: UInt64 = 12,
        silent: Bool = false
    ) async -> LocationSnapshot? {
        guard !isSyncingLocation else { return nil }
        isSyncingLocation = true
        defer {
            isSyncingLocation = false
            locationAuthState = locationManager.authorizationState
        }

        do {
            let draft = try await locationManager.fetchCurrentLocation(
                requestPermissionIfNeeded: requestPermissionIfNeeded,
                timeoutSeconds: timeoutSeconds
            )
            guard isConnected else { return nil }
            let saved = try await api.updateLocation(draft)
            locationHistory.removeAll { $0.id == saved.id }
            locationHistory.insert(saved, at: 0)
            if requestPermissionIfNeeded && !silent {
                showToast("位置已更新：\(saved.displayTitle)")
            }
            return saved
        } catch {
            if requestPermissionIfNeeded && !silent {
                errorBanner = error.localizedDescription
            }
            return nil
        }
    }

    public func deleteLocationSnapshot(_ item: LocationSnapshot) async {
        do {
            try await api.deleteLocationSnapshot(id: item.id)
            locationHistory.removeAll { $0.id == item.id }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Weather (QWeather)

    @discardableResult
    public func saveQWeatherConfig(_ draft: QWeatherConfigDraft) async -> QWeatherConfig? {
        do {
            let updated = try await api.updateQWeatherConfig(draft)
            qweatherConfig = updated
            showToast(updated.isEnabled ? "和风天气已开启" : "和风天气配置已保存")
            return updated
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func setQWeatherEnabled(_ enabled: Bool) async {
        let previous = qweatherConfig.isEnabled
        qweatherConfig.isEnabled = enabled
        do {
            let updated = try await api.updateQWeatherConfig(QWeatherConfigDraft(isEnabled: enabled))
            qweatherConfig = updated
            showToast(enabled ? "已开启天气预报" : "已关闭天气预报")
        } catch {
            qweatherConfig.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func testQWeatherConnection(apiHost: String, apiKey: String) async -> QWeatherTestResult {
        do {
            return try await api.testQWeatherConnection(apiHost: apiHost, apiKey: apiKey)
        } catch {
            return QWeatherTestResult(ok: false, message: error.localizedDescription)
        }
    }

    public func deleteQWeatherConfig() async {
        do {
            try await api.deleteQWeatherConfig()
            qweatherConfig = QWeatherConfig()
            showToast("已断开和风天气")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Apple Health (HealthKit)

    public static func messageNeedsHealth(_ text: String) -> Bool {
        let lower = text.lowercased()
        let keywords = [
            "健康", "apple health", "healthkit", "睡眠", "睡了", "睡得", "失眠", "熬夜", "深睡", "正念",
            "步数", "走了", "运动", "锻炼", "跑步", "健身", "体能训练", "三环", "活动环", "卡路里", "热量", "消耗",
            "心率", "静息心率", "hrv", "血氧", "血压", "血糖", "体温", "呼吸",
            "体重", "体脂", "bmi", "腰围", "最大摄氧量", "vo2",
            "喝水", "饮水", "营养", "蛋白质", "碳水", "咖啡因", "日光", "耳机音量",
            "好累", "有点累", "疲劳", "疲惫", "精力", "恢复", "身体状态",
            "sleep", "steps", "workout", "exercise", "calories", "heart rate", "weight", "health", "fitness"
        ]
        return keywords.contains { lower.contains($0) }
    }

    public func handleAppBecameActive() async {
        guard isAuthenticated, isConnected, appleHealth.isEnabled else { return }
        if let last = lastAutoHealthSyncAt, Date().timeIntervalSince(last) < 300 {
            return
        }
        lastAutoHealthSyncAt = Date()
        if healthKit.isAvailable {
            await syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
        } else {
            await refreshAppleHealthSummary()
        }
    }

    public func refreshAppleHealthSummary() async {
        guard isConnected else { return }
        if let fetched = try? await api.fetchAppleHealthSummary() {
            appleHealth = fetched
        }
    }

    public func connectAndSyncAppleHealth() async {
        guard healthKit.isAvailable else {
            await refreshAppleHealthSummary()
            return
        }
        await syncAppleHealth(requestPermissionIfNeeded: true, silent: false)
    }

    @discardableResult
    public func syncAppleHealth(
        requestPermissionIfNeeded: Bool = false,
        silent: Bool = false
    ) async -> AppleHealthState? {
        guard !isSyncingHealth else { return nil }
        guard healthKit.isAvailable else {
            await refreshAppleHealthSummary()
            return appleHealth
        }
        isSyncingHealth = true
        defer { isSyncingHealth = false }

        do {
            if requestPermissionIfNeeded {
                try await healthKit.requestReadAuthorization()
            }
            let draft = try await healthKit.fetchHealthSnapshot(days: 14, deviceName: currentDeviceName)
            guard isConnected else { return nil }
            let synced = try await api.syncAppleHealth(draft)
            appleHealth = synced
            lastAutoHealthSyncAt = Date()
            if !silent {
                if synced.hasData {
                    showToast("已同步 \(synced.daysCovered) 天 Apple 健康数据")
                } else {
                    showToast("已连接 Apple 健康（暂未读取到健康记录，请在系统「健康」中确认授权）")
                }
            }
            return synced
        } catch {
            if !silent {
                errorBanner = error.localizedDescription
            }
            return nil
        }
    }

    public func setAppleHealthEnabled(_ enabled: Bool) async {
        let previous = appleHealth.isEnabled
        appleHealth.isEnabled = enabled
        do {
            let updated = try await api.updateAppleHealthEnabled(enabled)
            appleHealth = updated
            showToast(enabled ? "已开启 Apple 健康" : "已暂停 Apple 健康")
            if enabled && healthKit.isAvailable && !updated.hasData {
                await syncAppleHealth(requestPermissionIfNeeded: true, silent: false)
            }
        } catch {
            appleHealth.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func clearAppleHealthData() async {
        do {
            let cleared = try await api.clearAppleHealthData()
            appleHealth = cleared
            showToast("已清空已同步的健康数据")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func showToast(_ text: String) {
        toastMessage = text
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            if toastMessage == text {
                toastMessage = nil
            }
        }
    }
}
