import Foundation
import Observation

@Observable
@MainActor
public final class NomiAppState {
    // Connection & Status
    public var connectionConfig: ServerConnectionConfig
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

    // SMS (iOS Shortcuts)
    public var recentSMS: [SyncedSMS] = []

    // Location (CoreLocation / iOS Shortcuts)
    public var locationHistory: [LocationSnapshot] = []
    public var latestLocation: LocationSnapshot? { locationHistory.first }
    public var isSyncingLocation: Bool = false
    public var locationAuthState: LocationAuthorizationState = .notDetermined

    private let configStore: ServerConfigStore
    private let api: NomiAPIClient
    private let eventKit = EventKitManager()
    private let locationManager = LocationManager()
    private let notifications = LocalNotificationManager()

    public init(configStore: ServerConfigStore = ServerConfigStore()) {
        self.configStore = configStore
        let loaded = configStore.load()
        self.connectionConfig = loaded
        self.api = NomiAPIClient(baseURL: loaded.serverURL, accessToken: loaded.accessToken)
    }

    public func bootstrap() async {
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
            async let recentSMSTask = api.fetchRecentSMS(limit: 30)
            async let locationHistoryTask = api.fetchLocationHistory(limit: 20)

            self.messages = try await msgsTask
            self.todayBriefing = try await briefingTask
            self.memories = try await memoriesTask
            self.providers = try await providersTask
            self.preferences = try await prefsTask
            self.emailAccounts = (try? await emailAccTask) ?? []
            self.recentEmails = (try? await recentEmailTask) ?? []
            self.recentSMS = (try? await recentSMSTask) ?? []
            self.locationHistory = (try? await locationHistoryTask) ?? []
            self.locationAuthState = locationManager.authorizationState

            await notifications.scheduleDailyBriefingReminder(
                hour: preferences.briefingHour,
                minute: preferences.briefingMinute
            )
            await syncSystemCalendar(requestPermissionIfNeeded: true)
        } catch {
            isConnected = false
            errorBanner = error.localizedDescription
        }
    }

    public func saveConnection(serverURL: String, accessToken: String) async {
        let updated = ServerConnectionConfig(serverURL: serverURL, accessToken: accessToken)
        connectionConfig = updated
        configStore.save(updated)
        await api.updateCredentials(baseURL: serverURL, accessToken: accessToken)
        await bootstrap()
    }

    // MARK: - Continuous Stream

    public func sendCurrentMessage() async {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }
        composerText = ""
        await sendMessage(trimmed)
    }

    public func sendMessage(_ rawContent: String) async {
        let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }

        isStreaming = true
        errorBanner = nil

        let optimisticUser = StreamMessage(role: .user, content: trimmed)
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

        do {
            let stream = await api.sendMessageStream(content: trimmed)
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

    // MARK: - SMS (iOS Shortcuts)

    public var smsWebhookURL: String {
        let base = connectionConfig.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = base.hasSuffix("/") ? String(base.dropLast()) : base
        let token = connectionConfig.accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            return "\(normalized)/api/sms/ingest"
        }
        return "\(normalized)/api/sms/ingest?token=\(token)"
    }

    public func reloadSMS() async {
        if let fetched = try? await api.fetchRecentSMS(limit: 30) {
            recentSMS = fetched
        }
    }

    public func sendTestSMS() async {
        do {
            let created = try await api.ingestTestSMS(
                sender: "Nomi 测试",
                body: "【顺丰速运】您的快件已放至丰巢快递柜，取件码 829104（此为测试短信）。"
            )
            recentSMS.removeAll { $0.id == created.id }
            recentSMS.insert(created, at: 0)
            showToast("测试短信已成功写入后端")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func deleteSMS(_ item: SyncedSMS) async {
        do {
            try await api.deleteSMS(id: item.id)
            recentSMS.removeAll { $0.id == item.id }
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
            "天气", "气温", "下雨", "下雪", "空气质量", "穿什么", "带伞",
            "导航", "路线", "怎么去", "怎么走", "通勤", "堵车", "路况", "打车", "开车去", "多远", "多久到",
            "where am i", "my location", "nearby", "near me", "weather", "commute", "traffic", "directions"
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
