import CoreGraphics
import Foundation
import Observation
#if canImport(UIKit)
import UIKit
#endif

public enum NomiAppTab: String, Sendable, Hashable {
    case stream
    case today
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
    public var serverVersion: String?
    public var isLoadingInitial: Bool = false
    public var errorBanner: String?
    public var toastMessage: String?

    // Continuous Stream
    public var messages: [StreamMessage] = []
    public var composerText: String = ""
    public var isStreaming: Bool = false
    public var executedActionIDs: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "nomi.executed_client_action_ids") ?? []
    )

    // Briefing & Schedule
    public var todayBriefing: Briefing?
    public var todayMorningBriefing: Briefing?
    public var todayEveningBriefing: Briefing?
    public var todayDateKey: String = ""
    public var briefingHistory: [Briefing] = []
    public var generatingBriefingPeriods: Set<BriefingPeriod> = []
    public var isGeneratingBriefing: Bool { !generatingBriefingPeriods.isEmpty }
    public var upcomingEvents: [SyncedEventPayload] = []
    public var calendarEvents: [SyncedEventPayload] {
        upcomingEvents.filter { $0.kind == "calendar" }
    }
    public var reminderItems: [SyncedEventPayload] {
        upcomingEvents.filter { $0.kind == "reminder" }
    }
    public var calendarAuthStatus: DeviceSystemAuthStatus = .notDetermined
    public var remindersAuthStatus: DeviceSystemAuthStatus = .notDetermined
    public var writableSystemCalendars: [WritableSystemCalendar] = []
    public var defaultWriteCalendarID: String = UserDefaults.standard.string(forKey: "nomi.default_write_calendar_id") ?? ""
    public var defaultWriteCalendarTitle: String = UserDefaults.standard.string(forKey: "nomi.default_write_calendar_title") ?? ""
    public var isSyncingCalendar: Bool = false

    // Memories
    public var memories: [MemoryItem] = []
    public var memoryFolders: [MemoryFolder] = []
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

    // Tencent Docs (MCP)
    public var tencentDocsConfig: TencentDocsConfig = TencentDocsConfig()

    // Tencent Map (MCP)
    public var tencentMapConfig: TencentMapConfig = TencentMapConfig()

    // SF Express (OpenAPI)
    public var sfExpressConfig: SFExpressConfig = SFExpressConfig()
    public var sfExpressParcels: [SFExpressParcel] = []

    // McDonald's China (MCP)
    public var mcdonaldsConfig: McDonaldsConfig = McDonaldsConfig()

    // Baidu Netdisk (MCP)
    public var baiduNetdiskConfig: BaiduNetdiskConfig = BaiduNetdiskConfig()

    // Music Connectors (NetEase, QQ Music, KuGou, Kuwo)
    public var musicConfigs: [MusicPlatform: MusicPlatformConfig] = [:]

    // VOD Media Sources & Watch History
    public var vodSources: [VodSourceConfig] = []
    public var vodWatchHistory: [VodWatchHistoryItem] = []

    // WeCom (企业微信)
    public var wecomConfig: WeComConfig = WeComConfig()

    // Apple Health (HealthKit)
    public var appleHealth: AppleHealthState = AppleHealthState()
    public var appleHealthWeeklyReport: AppleHealthWeeklyReport?

    // Apple Photos (iPhone-only PhotoKit)
    public var photosState: PhotosState = PhotosState()
    public var photosAuthState: PhotosAuthorizationState = .notDetermined
    public var isSyncingPhotos: Bool = false
    public var isPhotosSupportedOnDevice: Bool { photoLibrary.isAvailable }
    public var pendingStreamAttachments: [StreamAttachmentInput] = []
    private var recentSentImages: [(filename: String, data: Data)] = []
    private var attachmentImageCache: [String: Data] = [:]
    private var missingAttachmentImageIDs: Set<String> = []

    public var isPhotosConnectedOnCurrentDevice: Bool {
        #if os(iOS)
        return photosAuthState.isConnected && photosState.isEnabled && isLocalSharingEnabled(.photos)
        #else
        return false
        #endif
    }

    public var isPhotosAvailableInAccount: Bool {
        #if os(iOS)
        return isPhotosConnectedOnCurrentDevice
        #else
        return photosState.isEnabled && (photosState.hasData || connectedDevices.contains {
            $0.deviceType == .iphone && ($0.permission(for: .photos)?.sharingEnabled == true)
        })
        #endif
    }

    // iCost Bookkeeping (Read-Only Sync)
    public var icostState: ICostState = ICostState()
    public var isSyncingICost: Bool = false
    public var isConnectingICost: Bool = false
    public var icostConnectProgress: String = ""
    public var isICostLocalSyncSupported: Bool { ICostLocalSyncManager.shared.isSupportedOnDevice }

    // Living Memory Synthesis
    public var isSynthesizingMemories: Bool = false
    public var synthesizingScope: String? = nil

    public var profileMemory: MemoryItem? {
        memories.first(where: { $0.docSlug == "profile" || $0.memoryKind == .profile })
    }

    public var sourceDocMemories: [MemoryItem] {
        let order = [
            "calendar-and-reminders",
            "health-and-rhythm",
            "finance-and-lifestyle",
            "email-and-work",
            "devices-and-footprints",
            "work-tools",
        ]
        return memories
            .filter { $0.memoryKind == .sourceDoc }
            .sorted { lhs, rhs in
                let li = order.firstIndex(of: lhs.docSlug ?? "") ?? 99
                let ri = order.firstIndex(of: rhs.docSlug ?? "") ?? 99
                if li != ri { return li < ri }
                return lhs.updatedAt > rhs.updatedAt
            }
    }

    public var regularNoteMemories: [MemoryItem] {
        memories.filter { $0.memoryKind == .note }
    }
    public var isSyncingHealth: Bool = false
    public var isGeneratingHealthWeeklyReport: Bool = false
    public var isSummarizingHealthRecords: Bool = false
    public var isHealthKitSupportedOnDevice: Bool { healthKit.isAvailable }
    private var hasAutoSummarizedHealthRecords: Bool = false

    // Connected Devices & System Authorizations
    public var connectedDevices: [ConnectedDevice] = []
    public var isLoadingDevices: Bool = false
    public var updatingDevicePermissionKeys: Set<String> = []
    public var localDeviceID: String { deviceIdentityStore.loadOrCreateDeviceID() }
    public var currentDevice: ConnectedDevice? {
        connectedDevices.first(where: { $0.isCurrent || $0.deviceID == localDeviceID })
    }

    // Skills
    public var skills: [NomiSkill] = []
    public var marketplaceSkills: [MarketplaceSkill] = []
    public var isLoadingSkills: Bool = false
    public var isLoadingMarketplace: Bool = false
    public var activeStreamingSkills: [UsedSkillSummary] = []
    public var enabledSkills: [NomiSkill] {
        skills.filter(\.isEnabled)
    }

    private let sessionStore: AuthSessionStore
    private let deviceIdentityStore: DeviceIdentityStore
    private let api: NomiAPIClient
    private let backgroundSync: BackgroundSyncCoordinator
    private let eventKit: EventKitManager
    private let locationManager: LocationManager
    private let healthKit: HealthKitManager
    private let photoLibrary: PhotoLibraryManager
    private let notifications = LocalNotificationManager()
    private var lastAutoHealthSyncAt: Date?
    private var heartbeatTask: Task<Void, Never>?
    private var streamSyncTask: Task<Void, Never>?

    public init(
        sessionStore: AuthSessionStore = AuthSessionStore(),
        deviceIdentityStore: DeviceIdentityStore = DeviceIdentityStore(),
        serverURL: String = NomiServerDefaults.serverURL,
        backgroundSync: BackgroundSyncCoordinator = .shared
    ) {
        self.sessionStore = sessionStore
        self.deviceIdentityStore = deviceIdentityStore
        self.backgroundSync = backgroundSync
        self.eventKit = backgroundSync.eventKit
        self.locationManager = backgroundSync.locationManager
        self.healthKit = backgroundSync.healthKit
        self.photoLibrary = backgroundSync.photoLibrary
        let token = sessionStore.loadToken() ?? ""
        self.currentUser = token.isEmpty ? nil : sessionStore.loadCachedUser()
        self.api = NomiAPIClient(baseURL: serverURL, accessToken: token)

        self.backgroundSync.attachCallbacks(
            BackgroundSyncCallbacks(
                onHealthSynced: { [weak self] synced in
                    self?.appleHealth = synced
                    self?.lastAutoHealthSyncAt = Date()
                },
                onLocationSynced: { [weak self] saved in
                    guard let self else { return }
                    self.locationHistory.removeAll { $0.id == saved.id }
                    self.locationHistory.insert(saved, at: 0)
                },
                onCalendarSynced: { [weak self] upcoming in
                    self?.upcomingEvents = upcoming
                },
                onPhotosSynced: { [weak self] synced in
                    self?.photosState = synced
                }
            )
        )
    }

    public var isLocationAlwaysAuthorized: Bool {
        locationManager.isAlwaysAuthorized
    }

    private func persistLocalSyncPreferencesAndRefreshBackgroundSync() {
        if let current = currentDevice {
            for key in DevicePermissionKey.allCases {
                if let perm = current.permission(for: key) {
                    deviceIdentityStore.setLocalSharingEnabled(perm.sharingEnabled, for: key)
                }
            }
        }
        deviceIdentityStore.setIntegrationEnabled(appleHealth.isEnabled, for: .appleHealth)
        deviceIdentityStore.setIntegrationEnabled(photosState.isEnabled, for: .photos)
        backgroundSync.configureAndStartObservers()
    }

    private var currentDeviceProfile: DeviceProfile {
        deviceIdentityStore.currentProfile()
    }

    private var currentDeviceName: String {
        currentDeviceProfile.deviceName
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

    private var lastWorkspaceLoadedAt: Date?
    private var toastDismissTask: Task<Void, Never>?
    private var attachmentCacheOrder: [String] = []

    private func loadAuthenticatedWorkspace() async {
        isLoadingInitial = true

        do {
            // Stage 1 (Critical above-the-fold data): unlock UI immediately once fetched
            async let healthTask = api.checkHealth()
            async let msgsTask = api.fetchMessages(limit: 80)
            async let dayBriefingsTask = api.fetchDayBriefings()
            async let briefingHistoryTask = api.fetchBriefingHistory(limit: 40)
            async let memoriesTask = api.fetchMemories()
            async let memoryFoldersTask = api.fetchMemoryFolders()
            async let providersTask = api.fetchProviders()
            async let prefsTask = api.fetchPreferences()
            async let skillsTask = api.fetchSkills()

            let health = try await healthTask
            isConnected = true
            serverVersion = health.version
            errorBanner = nil

            self.messages = try await msgsTask
            let dayBundle = (try? await dayBriefingsTask) ?? DayBriefings()
            self.todayDateKey = dayBundle.date
            self.todayMorningBriefing = dayBundle.morning
            self.todayEveningBriefing = dayBundle.evening
            self.briefingHistory = (try? await briefingHistoryTask) ?? []
            self.syncTodayBriefingPointer()
            self.memories = try await memoriesTask
            self.memoryFolders = (try? await memoryFoldersTask) ?? []
            self.providers = try await providersTask
            self.preferences = try await prefsTask
            self.skills = (try? await skillsTask) ?? []
            self.locationAuthState = locationManager.authorizationState
            self.photosAuthState = photoLibrary.currentAuthorizationState()

            self.lastWorkspaceLoadedAt = Date()
            self.isLoadingInitial = false

            startDeviceHeartbeatLoop()
            startStreamSyncLoop()

            // Stage 2 (Secondary integration configs & background syncs): load asynchronously without blocking first paint
            Task { @MainActor [weak self] in
                guard let self, self.isAuthenticated else { return }
                async let emailAccTask = self.api.fetchEmailAccounts()
                async let recentEmailTask = self.api.fetchRecentEmails(limit: 20)
                async let locationHistoryTask = self.api.fetchLocationHistory(limit: 20)
                async let qweatherTask = self.api.fetchQWeatherConfig()
                async let tencentDocsTask = self.api.fetchTencentDocsConfig()
                async let tencentMapTask = self.api.fetchTencentMapConfig()
                async let sfExpressTask = self.api.fetchSFExpressConfig()
                async let mcdonaldsTask = self.api.fetchMcDonaldsConfig()
                async let baiduNetdiskTask = self.api.fetchBaiduNetdiskConfig()
                async let musicConfigsTask = self.api.fetchMusicConfigs()
                async let vodSourcesTask = self.api.fetchVodSources()
                async let vodHistoryTask = self.api.fetchVodHistory(limit: 30)
                async let wecomTask = self.api.fetchWeComConfig()
                async let appleHealthTask = self.api.fetchAppleHealthSummary()
                async let healthWeeklyTask = self.api.fetchAppleHealthWeeklyReport()
                async let photosTask = self.api.fetchPhotosSummary()
                async let icostTask = self.api.fetchICostSummary()

                self.emailAccounts = (try? await emailAccTask) ?? []
                self.recentEmails = (try? await recentEmailTask) ?? []
                self.locationHistory = (try? await locationHistoryTask) ?? []
                self.qweatherConfig = (try? await qweatherTask) ?? QWeatherConfig()
                self.tencentDocsConfig = (try? await tencentDocsTask) ?? TencentDocsConfig()
                self.tencentMapConfig = (try? await tencentMapTask) ?? TencentMapConfig()
                self.sfExpressConfig = (try? await sfExpressTask) ?? SFExpressConfig()
                self.mcdonaldsConfig = (try? await mcdonaldsTask) ?? McDonaldsConfig()
                self.baiduNetdiskConfig = (try? await baiduNetdiskTask) ?? BaiduNetdiskConfig()
                if let musicState = try? await musicConfigsTask {
                    self.applyMusicConnectorsState(musicState)
                }
                if let vodState = try? await vodSourcesTask {
                    self.vodSources = vodState.sources
                }
                self.vodWatchHistory = (try? await vodHistoryTask) ?? []
                self.wecomConfig = (try? await wecomTask) ?? WeComConfig()
                self.appleHealth = (try? await appleHealthTask) ?? AppleHealthState()
                self.appleHealthWeeklyReport = (try? await healthWeeklyTask) ?? nil
                self.photosState = (try? await photosTask) ?? PhotosState()
                self.icostState = (try? await icostTask) ?? ICostState()

                await self.sendDeviceHeartbeatNow()
                if let fetchedDevices = try? await self.api.fetchConnectedDevices() {
                    self.connectedDevices = fetchedDevices
                }
                self.persistLocalSyncPreferencesAndRefreshBackgroundSync()

                await self.notifications.scheduleDailyBriefingReminders(
                    morningEnabled: self.preferences.morningBriefingEnabled,
                    morningHour: self.preferences.briefingHour,
                    morningMinute: self.preferences.briefingMinute,
                    eveningEnabled: self.preferences.eveningBriefingEnabled,
                    eveningHour: self.preferences.eveningBriefingHour,
                    eveningMinute: self.preferences.eveningBriefingMinute
                )
                if self.isLocalSharingEnabled(.calendar) || self.isLocalSharingEnabled(.reminders) {
                    await self.syncSystemCalendar(requestPermissionIfNeeded: true, isManual: false)
                }
                if self.appleHealth.isEnabled && self.healthKit.isAvailable && self.isLocalSharingEnabled(.appleHealth) {
                    self.lastAutoHealthSyncAt = Date()
                    await self.syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
                }
                if self.photosState.isEnabled && self.photoLibrary.isAvailable && self.photosAuthState.isConnected && self.isLocalSharingEnabled(.photos) {
                    await self.syncPhotosSummary(silent: true)
                }
                if self.isLocalSharingEnabled(.location) {
                    self.refreshLocationAuthState()
                    if self.locationAuthState == .authorized && self.shouldRefreshLocationNow(minInterval: 15 * 60) {
                        await self.syncCurrentLocation(
                            requestPermissionIfNeeded: false,
                            timeoutSeconds: 10,
                            silent: true
                        )
                    }
                }
            }
        } catch NomiAPIError.unauthorized {
            isLoadingInitial = false
            await clearLocalSession()
            authError = "登录状态已过期，请重新登录。"
        } catch {
            isLoadingInitial = false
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
            let profile = currentDeviceProfile
            let resp = try await api.register(
                email: email?.trimmingCharacters(in: .whitespacesAndNewlines),
                username: username?.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                displayName: displayName.trimmingCharacters(in: .whitespacesAndNewlines),
                deviceName: profile.deviceName,
                deviceProfile: profile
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
            let profile = currentDeviceProfile
            let resp = try await api.login(
                identifier: identifier.trimmingCharacters(in: .whitespacesAndNewlines),
                password: password,
                deviceName: profile.deviceName,
                deviceProfile: profile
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
            let profile = currentDeviceProfile
            let resp = try await api.loginWithApple(
                identityToken: identityToken,
                fullName: fullName.trimmingCharacters(in: .whitespacesAndNewlines),
                email: email?.trimmingCharacters(in: .whitespacesAndNewlines),
                deviceName: profile.deviceName,
                deviceProfile: profile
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
        stopDeviceHeartbeatLoop()
        stopStreamSyncLoop()
        toastDismissTask?.cancel()
        toastDismissTask = nil
        backgroundSync.stopAllObserversAndTasks()
        deviceIdentityStore.clearCachedSyncPreferences()
        deviceIdentityStore.clearUploadTimestamps()
        clearAttachmentImageDiskCache()
        sessionStore.clearAll()
        await api.updateCredentials(baseURL: NomiServerDefaults.serverURL, accessToken: "")
        currentUser = nil
        isConnected = false
        serverVersion = ""
        toastMessage = nil
        errorBanner = nil
        lastWorkspaceLoadedAt = nil
        attachmentCacheOrder = []
        messages = []
        composerText = ""
        isStreaming = false
        activeStreamingSkills = []
        skills = []
        marketplaceSkills = []
        executedActionIDs = []
        UserDefaults.standard.removeObject(forKey: "nomi.executed_client_action_ids")
        todayBriefing = nil
        todayMorningBriefing = nil
        todayEveningBriefing = nil
        todayDateKey = ""
        briefingHistory = []
        generatingBriefingPeriods = []
        upcomingEvents = []
        memories = []
        memoryFolders = []
        memorySearchQuery = ""
        appleHealthWeeklyReport = nil
        hasAutoSummarizedHealthRecords = false
        providers = []
        preferences = UserPreferences()
        emailAccounts = []
        recentEmails = []
        locationHistory = []
        qweatherConfig = QWeatherConfig()
        tencentDocsConfig = TencentDocsConfig()
        tencentMapConfig = TencentMapConfig()
        sfExpressConfig = SFExpressConfig()
        sfExpressParcels = []
        mcdonaldsConfig = McDonaldsConfig()
        baiduNetdiskConfig = BaiduNetdiskConfig()
        musicConfigs = [:]
        vodSources = []
        vodWatchHistory = []
        wecomConfig = WeComConfig()
        appleHealth = AppleHealthState()
        photosState = PhotosState()
        photosAuthState = photoLibrary.currentAuthorizationState()
        pendingStreamAttachments = []
        recentSentImages = []
        attachmentImageCache = [:]
        missingAttachmentImageIDs = []
        icostState = ICostState()
        connectedDevices = []
        updatingDevicePermissionKeys = []
        lastAutoHealthSyncAt = nil
        selectedTab = .stream
    }

    public func openStreamWithDraft(_ text: String) {
        composerText = text
        selectedTab = .stream
        navigateToStreamTrigger += 1
    }

    public func askNomiFromToday(_ prompt: String) async {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        selectedTab = .stream
        navigateToStreamTrigger += 1
        if isStreaming {
            composerText = trimmed
        } else {
            await sendMessage(trimmed)
        }
    }

    // MARK: - Continuous Stream

    public func sendCurrentMessage() async {
        let trimmed = composerText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isStreaming else { return }
        composerText = ""
        await sendMessage(trimmed)
    }

    public func sendMessage(
        _ rawContent: String,
        attachments: [StreamAttachmentInput] = [],
        explicitSkillSlugs: [String] = [],
        replyTo: StreamMessage? = nil
    ) async {
        let trimmed = rawContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (!trimmed.isEmpty || !attachments.isEmpty), !isStreaming else { return }

        isStreaming = true
        activeStreamingSkills = []
        errorBanner = nil

        let replySummary: ReplyToSummary? = replyTo.map {
            ReplyToSummary(id: $0.id, role: $0.role, content: String($0.content.prefix(400)))
        }
        let optimisticMeta = MessageMetadata(
            attachments: attachments.isEmpty ? nil : attachments.map(\.summary),
            replyTo: replySummary
        )
        let now = Date()
        let optimisticUser = StreamMessage(
            role: .user,
            content: trimmed,
            metadata: optimisticMeta,
            createdAt: now
        )
        let placeholderAssistantID = "streaming-\(UUID().uuidString)"
        let placeholderAssistant = StreamMessage(
            id: placeholderAssistantID,
            role: .assistant,
            content: "",
            createdAt: now.addingTimeInterval(0.001)
        )

        messages.append(optimisticUser)
        messages.append(placeholderAssistant)

        var optimisticImageDataByIndex: [Int: Data] = [:]
        for (idx, att) in attachments.enumerated() where att.kind == .image {
            if let data = att.previewData ?? Data(base64Encoded: att.dataBase64), !data.isEmpty {
                optimisticImageDataByIndex[idx] = data
                attachmentImageCache[att.id] = data
                recentSentImages.append((filename: att.filename, data: data))
                if recentSentImages.count > 8 {
                    recentSentImages.removeFirst(recentSentImages.count - 8)
                }
            }
        }

        if Self.messageNeedsLocation(trimmed) && isLocalSharingEnabled(.location) {
            refreshLocationAuthState()
            if (locationAuthState == .authorized || locationAuthState == .notDetermined)
                && shouldRefreshLocationNow(minInterval: 3 * 60)
            {
                await syncCurrentLocation(
                    requestPermissionIfNeeded: true,
                    timeoutSeconds: 8,
                    silent: true
                )
            }
        }

        if appleHealth.isEnabled && Self.messageNeedsHealth(trimmed) {
            if healthKit.isAvailable && isLocalSharingEnabled(.appleHealth) {
                await syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
            } else {
                await refreshAppleHealthSummary()
            }
        }

        var receivedDone = false
        do {
            let stream = await api.sendMessageStream(
                content: trimmed,
                attachments: attachments,
                explicitSkillSlugs: explicitSkillSlugs,
                replyToMessageID: replyTo?.id
            )
            for try await chunk in stream {
                switch chunk {
                case let .userMessage(confirmedUser):
                    if let confirmedAttachments = confirmedUser.metadata.attachments {
                        for (idx, confirmedAtt) in confirmedAttachments.enumerated() where confirmedAtt.kind == .image {
                            if let data = optimisticImageDataByIndex[idx] {
                                storeAttachmentImageInCache(attachmentID: confirmedAtt.id, data: data)
                            }
                        }
                    }
                    if let idx = messages.firstIndex(where: { $0.id == optimisticUser.id }) {
                        messages[idx] = confirmedUser
                    }
                    if let aIdx = messages.firstIndex(where: { $0.id == placeholderAssistantID }) {
                        let current = messages[aIdx]
                        let minAssistantTime = confirmedUser.createdAt.addingTimeInterval(0.001)
                        if current.createdAt < minAssistantTime {
                            messages[aIdx] = StreamMessage(
                                id: current.id,
                                role: current.role,
                                content: current.content,
                                metadata: current.metadata,
                                createdAt: minAssistantTime
                            )
                        }
                    }
                case let .skillActivated(usedSkills):
                    activeStreamingSkills = usedSkills
                    if let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }) {
                        messages[idx].metadata.usedSkills = usedSkills
                    }
                case let .artifactCreated(artifact):
                    if let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }) {
                        var list = messages[idx].metadata.artifacts ?? []
                        if !list.contains(where: { $0.id == artifact.id }) {
                            list.append(artifact)
                            messages[idx].metadata.artifacts = list
                        }
                    }
                case let .musicTracks(tracks):
                    if let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }) {
                        messages[idx].metadata.musicTracks = tracks
                    }
                case let .vodItems(items):
                    if let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }) {
                        messages[idx].metadata.vodItems = items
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
                    receivedDone = true
                    activeStreamingSkills = []
                    if let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }) {
                        messages[idx] = finalAssistant
                    }
                    if let actions = finalAssistant.metadata.clientActions, !actions.isEmpty {
                        await autoExecuteSystemScheduleActions(actions)
                    }
                }
            }
            if !receivedDone,
               let idx = messages.firstIndex(where: { $0.id == placeholderAssistantID }),
               messages[idx].content.isEmpty {
                messages.remove(at: idx)
                errorBanner = "连接意外中断，请重试。"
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

    private func syncTodayBriefingPointer() {
        todayBriefing = todayEveningBriefing ?? todayMorningBriefing ?? briefingHistory.first
    }

    public func briefing(forDate dateKey: String, period: BriefingPeriod) -> Briefing? {
        if !todayDateKey.isEmpty && dateKey == todayDateKey {
            return period == .morning ? todayMorningBriefing : todayEveningBriefing
        }
        return briefingHistory.first { $0.briefingDate == dateKey && $0.period == period }
    }

    public var availableBriefingDates: [String] {
        var seen = Set<String>()
        var result: [String] = []
        if !todayDateKey.isEmpty {
            seen.insert(todayDateKey)
            result.append(todayDateKey)
        }
        for b in briefingHistory {
            if !seen.contains(b.briefingDate) {
                seen.insert(b.briefingDate)
                result.append(b.briefingDate)
            }
        }
        return result
    }

    public func refreshBriefings() async {
        guard isConnected else { return }
        do {
            async let dayTask = api.fetchDayBriefings()
            async let historyTask = api.fetchBriefingHistory(limit: 40)
            let dayBundle = try await dayTask
            let history = try await historyTask
            todayDateKey = dayBundle.date
            todayMorningBriefing = dayBundle.morning
            todayEveningBriefing = dayBundle.evening
            briefingHistory = history
            syncTodayBriefingPointer()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func generateBriefing(
        period: BriefingPeriod = .morning,
        targetDate: String? = nil
    ) async {
        guard !generatingBriefingPeriods.contains(period) else { return }
        generatingBriefingPeriods.insert(period)
        defer { generatingBriefingPeriods.remove(period) }

        refreshLocationAuthState()
        if locationAuthState == .authorized && isLocalSharingEnabled(.location) {
            await syncCurrentLocation(
                requestPermissionIfNeeded: false,
                timeoutSeconds: 5,
                silent: true
            )
        }
        if appleHealth.isEnabled && healthKit.isAvailable && isLocalSharingEnabled(.appleHealth) {
            await syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
        }
        do {
            let briefing = try await api.generateTodayBriefing(
                period: period,
                force: true,
                targetDate: targetDate
            )
            if todayDateKey.isEmpty || briefing.briefingDate == todayDateKey {
                if todayDateKey.isEmpty {
                    todayDateKey = briefing.briefingDate
                }
                if period == .evening {
                    todayEveningBriefing = briefing
                } else {
                    todayMorningBriefing = briefing
                }
            }
            briefingHistory.removeAll {
                $0.id == briefing.id
                    || ($0.briefingDate == briefing.briefingDate && $0.period == briefing.period)
            }
            briefingHistory.insert(briefing, at: 0)
            briefingHistory.sort { lhs, rhs in
                if lhs.briefingDate != rhs.briefingDate {
                    return lhs.briefingDate > rhs.briefingDate
                }
                return lhs.generatedAt > rhs.generatedAt
            }
            syncTodayBriefingPointer()
            showToast("\(period.displayName)已更新")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func markBriefingRead(_ briefing: Briefing) async {
        guard !briefing.isRead else { return }
        if let updated = try? await api.markBriefingRead(id: briefing.id) {
            if todayMorningBriefing?.id == updated.id {
                todayMorningBriefing = updated
            }
            if todayEveningBriefing?.id == updated.id {
                todayEveningBriefing = updated
            }
            if let idx = briefingHistory.firstIndex(where: { $0.id == updated.id }) {
                briefingHistory[idx] = updated
            }
            syncTodayBriefingPointer()
        }
    }

    public func markCurrentBriefingRead() async {
        guard let briefing = todayBriefing else { return }
        await markBriefingRead(briefing)
    }

    // MARK: - EventKit Calendar & Reminders

    public enum CalendarSyncToastScope: Sendable {
        case all
        case calendar
        case reminders
    }

    public static func calendarSyncToastMessage(
        result: CalendarSyncResult,
        scope: CalendarSyncToastScope,
        isManual: Bool,
        silent: Bool = false
    ) -> String? {
        guard !silent else { return nil }
        let delta: Int
        let deltaLabel: String
        let upToDateLabel: String
        switch scope {
        case .all:
            delta = result.changedCount
            deltaLabel = "已增量同步 \(delta) 条系统日程与提醒"
            upToDateLabel = "系统日程与提醒已是最新"
        case .calendar:
            delta = result.calendarChangedCount
            deltaLabel = "已增量同步 \(delta) 条日历日程"
            upToDateLabel = "日历已是最新"
        case .reminders:
            delta = result.reminderChangedCount
            deltaLabel = "已增量同步 \(delta) 条待办提醒"
            upToDateLabel = "待办提醒已是最新"
        }
        if delta > 0 {
            return deltaLabel
        }
        return isManual ? upToDateLabel : nil
    }

    public func refreshEventKitAuthStatuses() async {
        let ekAuth = await eventKit.authorizationStates()
        calendarAuthStatus = ekAuth.calendar
        remindersAuthStatus = ekAuth.reminders
        await refreshWritableSystemCalendars()
    }

    public func refreshWritableSystemCalendars() async {
        let calendars = await eventKit.fetchWritableCalendars()
        writableSystemCalendars = calendars
        if !defaultWriteCalendarID.isEmpty,
           !calendars.contains(where: { $0.id == defaultWriteCalendarID }),
           let matchedByTitle = calendars.first(where: { $0.title == defaultWriteCalendarTitle }) {
            setDefaultWriteCalendar(id: matchedByTitle.id)
        }
    }

    public func setDefaultWriteCalendar(id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        defaultWriteCalendarID = trimmed
        if trimmed.isEmpty {
            defaultWriteCalendarTitle = ""
            UserDefaults.standard.removeObject(forKey: "nomi.default_write_calendar_id")
            UserDefaults.standard.removeObject(forKey: "nomi.default_write_calendar_title")
        } else {
            let title = writableSystemCalendars.first(where: { $0.id == trimmed })?.title ?? defaultWriteCalendarTitle
            defaultWriteCalendarTitle = title
            UserDefaults.standard.set(trimmed, forKey: "nomi.default_write_calendar_id")
            UserDefaults.standard.set(title, forKey: "nomi.default_write_calendar_title")
        }
    }

    public func syncCalendarOnly(
        requestPermissionIfNeeded: Bool = true,
        isManual: Bool = true,
        silent: Bool = false
    ) async {
        isSyncingCalendar = true
        defer { isSyncingCalendar = false }

        if requestPermissionIfNeeded {
            _ = await eventKit.requestCalendarAccess()
        }
        let ekAuth = await eventKit.authorizationStates()
        calendarAuthStatus = ekAuth.calendar
        remindersAuthStatus = ekAuth.reminders

        if !ekAuth.calendar.isAuthorized {
            if requestPermissionIfNeeded && !silent {
                showToast("未获得日历权限，请在系统设置中允许 Nomi 访问日历")
            }
            return
        }

        let includeReminders = isLocalSharingEnabled(.reminders) && ekAuth.reminders.isAuthorized
        let devName = deviceIdentityStore.currentProfile().modelName.isEmpty
            ? deviceIdentityStore.currentProfile().deviceName
            : deviceIdentityStore.currentProfile().modelName
        let snapshot = await eventKit.fetchRichCalendarSnapshot(
            pastDays: 90,
            futureDays: 14,
            includeCalendar: true,
            includeReminders: includeReminders,
            deviceName: devName
        )
        upcomingEvents = snapshot.upcoming
        guard isConnected else { return }
        do {
            let syncResult = try await api.syncCalendarEvents(
                snapshot.events,
                replaceMissing: includeReminders,
                metadata: snapshot.metadata
            )
            let now = Date()
            deviceIdentityStore.recordUpload(for: .calendar, at: now)
            if let updated = try? await api.updateDevicePermissions(
                deviceID: localDeviceID,
                patches: [
                    DevicePermissionPatch(
                        key: .calendar,
                        sharingEnabled: true,
                        systemStatus: ekAuth.calendar,
                        lastUploadedAt: now
                    )
                ]
            ) {
                mergeDevice(updated)
            }
            if let message = Self.calendarSyncToastMessage(
                result: syncResult,
                scope: .calendar,
                isManual: isManual,
                silent: silent
            ) {
                showToast(message)
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func syncRemindersOnly(
        requestPermissionIfNeeded: Bool = true,
        isManual: Bool = true,
        silent: Bool = false
    ) async {
        isSyncingCalendar = true
        defer { isSyncingCalendar = false }

        if requestPermissionIfNeeded {
            _ = await eventKit.requestRemindersAccess()
        }
        let ekAuth = await eventKit.authorizationStates()
        calendarAuthStatus = ekAuth.calendar
        remindersAuthStatus = ekAuth.reminders

        if !ekAuth.reminders.isAuthorized {
            if requestPermissionIfNeeded && !silent {
                showToast("未获得提醒事项权限，请在系统设置中允许 Nomi 访问提醒事项")
            }
            return
        }

        let includeCalendar = isLocalSharingEnabled(.calendar) && ekAuth.calendar.isAuthorized
        let devName = deviceIdentityStore.currentProfile().modelName.isEmpty
            ? deviceIdentityStore.currentProfile().deviceName
            : deviceIdentityStore.currentProfile().modelName
        let snapshot = await eventKit.fetchRichCalendarSnapshot(
            pastDays: 90,
            futureDays: 14,
            includeCalendar: includeCalendar,
            includeReminders: true,
            deviceName: devName
        )
        upcomingEvents = snapshot.upcoming
        guard isConnected else { return }
        do {
            let syncResult = try await api.syncCalendarEvents(
                snapshot.events,
                replaceMissing: includeCalendar,
                metadata: snapshot.metadata
            )
            let now = Date()
            deviceIdentityStore.recordUpload(for: .reminders, at: now)
            if let updated = try? await api.updateDevicePermissions(
                deviceID: localDeviceID,
                patches: [
                    DevicePermissionPatch(
                        key: .reminders,
                        sharingEnabled: true,
                        systemStatus: ekAuth.reminders,
                        lastUploadedAt: now
                    )
                ]
            ) {
                mergeDevice(updated)
            }
            if let message = Self.calendarSyncToastMessage(
                result: syncResult,
                scope: .reminders,
                isManual: isManual,
                silent: silent
            ) {
                showToast(message)
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func syncSystemCalendar(
        requestPermissionIfNeeded: Bool = true,
        includeCalendar: Bool? = nil,
        includeReminders: Bool? = nil,
        isManual: Bool = true,
        silent: Bool = false
    ) async {
        isSyncingCalendar = true
        defer { isSyncingCalendar = false }

        let shouldIncludeCalendar = includeCalendar ?? isLocalSharingEnabled(.calendar)
        let shouldIncludeReminders = includeReminders ?? isLocalSharingEnabled(.reminders)

        if requestPermissionIfNeeded {
            if shouldIncludeCalendar && shouldIncludeReminders {
                _ = await eventKit.requestAccess()
            } else if shouldIncludeCalendar {
                _ = await eventKit.requestCalendarAccess()
            } else if shouldIncludeReminders {
                _ = await eventKit.requestRemindersAccess()
            }
        }
        let ekAuth = await eventKit.authorizationStates()
        calendarAuthStatus = ekAuth.calendar
        remindersAuthStatus = ekAuth.reminders

        let canReadCalendar = shouldIncludeCalendar && ekAuth.calendar.isAuthorized
        let canReadReminders = shouldIncludeReminders && ekAuth.reminders.isAuthorized
        guard canReadCalendar || canReadReminders else {
            return
        }

        let devName = deviceIdentityStore.currentProfile().modelName.isEmpty
            ? deviceIdentityStore.currentProfile().deviceName
            : deviceIdentityStore.currentProfile().modelName
        let snapshot = await eventKit.fetchRichCalendarSnapshot(
            pastDays: 90,
            futureDays: 14,
            includeCalendar: canReadCalendar,
            includeReminders: canReadReminders,
            deviceName: devName
        )
        upcomingEvents = snapshot.upcoming
        guard isConnected else { return }
        do {
            let syncResult = try await api.syncCalendarEvents(
                snapshot.events,
                replaceMissing: canReadCalendar && canReadReminders,
                metadata: snapshot.metadata
            )
            let now = Date()
            if shouldIncludeCalendar && ekAuth.calendar.isAuthorized {
                deviceIdentityStore.recordUpload(for: .calendar, at: now)
            }
            if shouldIncludeReminders && ekAuth.reminders.isAuthorized {
                deviceIdentityStore.recordUpload(for: .reminders, at: now)
            }
            await sendDeviceHeartbeatNow()
            if let message = Self.calendarSyncToastMessage(
                result: syncResult,
                scope: .all,
                isManual: isManual,
                silent: silent
            ) {
                showToast(message)
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func executeClientAction(_ action: NomiClientAction, message: StreamMessage? = nil) async {
        if action.action == "save_photo" {
            await executeSavePhotoAction(action, message: message)
            return
        }
        do {
            let targetName = try await eventKit.executeAction(
                action,
                preferredCalendarID: defaultWriteCalendarID.isEmpty ? nil : defaultWriteCalendarID,
                preferredCalendarTitle: defaultWriteCalendarTitle.isEmpty ? nil : defaultWriteCalendarTitle
            )
            markClientActionExecuted(action.id)
            if let targetName, !targetName.isEmpty {
                showToast("已写入「\(targetName)」：\(action.title)")
            } else {
                showToast("已写入系统：\(action.title)")
            }
            await syncSystemCalendar(requestPermissionIfNeeded: false, isManual: false, silent: true)
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func autoExecuteSystemScheduleActions(_ actions: [NomiClientAction]) async {
        var seenIDs: Set<String> = []
        let targets = actions.filter { action in
            guard action.action == "create_calendar_event" || action.action == "create_reminder" else {
                return false
            }
            return seenIDs.insert(action.id).inserted
        }
        guard !targets.isEmpty else { return }

        let preferredID = defaultWriteCalendarID.isEmpty ? nil : defaultWriteCalendarID
        let preferredTitle = defaultWriteCalendarTitle.isEmpty ? nil : defaultWriteCalendarTitle

        let result = await eventKit.executeActionsBatch(
            targets,
            preferredCalendarID: preferredID,
            preferredCalendarTitle: preferredTitle
        )

        for actionID in result.succeededActionIDs {
            markClientActionExecuted(actionID)
        }

        if !result.succeededTitles.isEmpty {
            if result.succeededTitles.count == 1 {
                if let calName = result.targetCalendars.first {
                    showToast("已自动写入「\(calName)」：\(result.succeededTitles[0])")
                } else {
                    showToast("已自动写入系统：\(result.succeededTitles[0])")
                }
            } else if result.targetCalendars.count == 1, let calName = result.targetCalendars.first {
                showToast("已自动写入 \(result.succeededTitles.count) 项到「\(calName)」")
            } else {
                showToast("已自动写入 \(result.succeededTitles.count) 项到系统日历/提醒")
            }
            await syncSystemCalendar(requestPermissionIfNeeded: false, isManual: false, silent: true)
        }

        if let firstErrorMessage = result.firstErrorMessage {
            let failedCount = targets.count - result.succeededTitles.count
            if failedCount > 0 {
                errorBanner = "有 \(failedCount) 项未能自动写入系统（\(firstErrorMessage)），可点击卡片重试"
            }
        }
    }

    private func markClientActionExecuted(_ id: String) {
        executedActionIDs.insert(id)
        var persisted = UserDefaults.standard.stringArray(forKey: "nomi.executed_client_action_ids") ?? []
        if !persisted.contains(id) {
            persisted.append(id)
            if persisted.count > 500 {
                persisted.removeFirst(persisted.count - 500)
            }
            UserDefaults.standard.set(persisted, forKey: "nomi.executed_client_action_ids")
        }
    }

    // MARK: - Memories & Folders

    public func reloadMemories() async {
        do {
            async let mems = api.fetchMemories(query: memorySearchQuery)
            async let folders = api.fetchMemoryFolders()
            memories = try await mems
            if let loadedFolders = try? await folders {
                memoryFolders = loadedFolders
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func reloadMemoryFolders() async {
        do {
            memoryFolders = try await api.fetchMemoryFolders()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    @discardableResult
    public func addMemory(
        title: String = "",
        category: MemoryCategory,
        folderID: String? = nil,
        content: String,
        importance: Int = 3
    ) async -> MemoryItem? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let created = try await api.createMemory(
                title: title.trimmingCharacters(in: .whitespacesAndNewlines),
                category: category,
                folderID: folderID,
                content: trimmed,
                importance: importance
            )
            if let idx = memories.firstIndex(where: { $0.id == created.id }) {
                memories[idx] = created
            } else {
                memories.insert(created, at: 0)
            }
            if folderID != nil {
                await reloadMemoryFolders()
            }
            showToast("已保存记忆")
            return created
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func updateMemory(
        _ item: MemoryItem,
        title: String? = nil,
        category: MemoryCategory? = nil,
        folderID: String? = nil,
        clearFolder: Bool = false,
        content: String? = nil,
        importance: Int? = nil
    ) async -> MemoryItem? {
        do {
            let updated = try await api.updateMemory(
                id: item.id,
                title: title?.trimmingCharacters(in: .whitespacesAndNewlines),
                category: category,
                folderID: folderID,
                clearFolder: clearFolder,
                content: content?.trimmingCharacters(in: .whitespacesAndNewlines),
                importance: importance
            )
            if let idx = memories.firstIndex(where: { $0.id == updated.id }) {
                memories[idx] = updated
            } else {
                memories.insert(updated, at: 0)
            }
            await reloadMemoryFolders()
            showToast("记忆已更新")
            return updated
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func deleteMemory(_ item: MemoryItem) async {
        do {
            try await api.deleteMemory(id: item.id)
            memories.removeAll { $0.id == item.id }
            if item.folderID != nil {
                await reloadMemoryFolders()
            }
            showToast("已删除记忆")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    @discardableResult
    public func createMemoryFolder(name: String, icon: String = "folder") async -> MemoryFolder? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let created = try await api.createMemoryFolder(name: trimmed, icon: icon)
            memoryFolders.append(created)
            showToast("已创建文件夹「\(created.name)」")
            return created
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    @discardableResult
    public func renameMemoryFolder(_ folder: MemoryFolder, newName: String) async -> MemoryFolder? {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        do {
            let updated = try await api.updateMemoryFolder(id: folder.id, name: trimmed)
            if let idx = memoryFolders.firstIndex(where: { $0.id == updated.id }) {
                memoryFolders[idx] = updated
            }
            for idx in memories.indices where memories[idx].folderID == updated.id {
                memories[idx].folderName = updated.name
            }
            showToast("文件夹已重命名")
            return updated
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func deleteMemoryFolder(_ folder: MemoryFolder) async -> Bool {
        do {
            try await api.deleteMemoryFolder(id: folder.id)
            memoryFolders.removeAll { $0.id == folder.id }
            // Reload memories so items previously inside this folder now reflect folderID = nil
            await reloadMemories()
            showToast("已删除文件夹，原记忆已保留在默认分类")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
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
            await notifications.scheduleDailyBriefingReminders(
                morningEnabled: preferences.morningBriefingEnabled,
                morningHour: preferences.briefingHour,
                morningMinute: preferences.briefingMinute,
                eveningEnabled: preferences.eveningBriefingEnabled,
                eveningHour: preferences.eveningBriefingHour,
                eveningMinute: preferences.eveningBriefingMinute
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
            "我在哪", "我在哪儿", "我在哪里", "在哪", "位置", "当前位置", "现在位置", "所在位置", "我的位置", "定位",
            "附近", "周边", "周围", "边上", "旁边", "这附近", "这里有", "离我", "最近",
            "规划", "安排", "接下来", "出门", "外出", "散步", "遛狗", "出行", "出发", "行程",
            "去哪", "吃什么", "晚饭", "午饭", "早饭", "聚餐", "约会",
            "天气", "气温", "温度", "下雨", "下雪", "空气", "雾霾", "pm2.5", "aqi", "穿什么", "穿衣",
            "带伞", "雨伞", "防晒", "紫外线", "降温", "升温", "台风", "预报", "日出", "日落", "湿度", "风力", "冷不冷", "热不热",
            "导航", "路线", "怎么去", "怎么走", "通勤", "堵车", "路况", "打车", "开车去", "多远", "多久到",
            "地铁", "公交", "骑行", "步行", "沿途", "顺路", "加油站", "充电站", "停车场", "腾讯地图",
            "where am i", "location", "nearby", "near me", "weather", "forecast", "rain", "umbrella",
            "commute", "traffic", "directions", "plan the next", "go out", "walk"
        ]
        return keywords.contains { lower.contains($0) }
    }

    private func shouldRefreshLocationNow(minInterval: TimeInterval) -> Bool {
        guard let lastUploaded = deviceIdentityStore.lastUploadDate(for: .location) else {
            return true
        }
        return Date().timeIntervalSince(lastUploaded) >= minInterval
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
            deviceIdentityStore.recordUpload(for: .location, at: saved.recordedAt)
            await sendDeviceHeartbeatNow()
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

    // MARK: - Tencent Docs (MCP)

    public func refreshTencentDocsConfig() async {
        guard isConnected else { return }
        if let fetched = try? await api.fetchTencentDocsConfig() {
            tencentDocsConfig = fetched
        }
    }

    public func connectTencentDocs(token: String) async -> TencentDocsConnectResult {
        do {
            let result = try await api.connectTencentDocs(token: token)
            tencentDocsConfig = result.config
            if result.ok {
                showToast("已连接腾讯文档")
            }
            return result
        } catch {
            return TencentDocsConnectResult(
                ok: false,
                message: error.localizedDescription,
                config: tencentDocsConfig
            )
        }
    }

    public func setTencentDocsEnabled(_ enabled: Bool) async {
        let previous = tencentDocsConfig.isEnabled
        tencentDocsConfig.isEnabled = enabled
        do {
            let updated = try await api.updateTencentDocsEnabled(enabled)
            tencentDocsConfig = updated
            showToast(enabled ? "已开启腾讯文档连接器" : "已暂停腾讯文档连接器")
        } catch {
            tencentDocsConfig.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func testTencentDocsConnection(token: String = "") async -> TencentDocsTestResult {
        do {
            let result = try await api.testTencentDocsConnection(token: token)
            await refreshTencentDocsConfig()
            return result
        } catch {
            return TencentDocsTestResult(ok: false, message: error.localizedDescription)
        }
    }

    public func deleteTencentDocsConfig() async {
        do {
            try await api.deleteTencentDocsConfig()
            tencentDocsConfig = TencentDocsConfig()
            showToast("已断开腾讯文档连接")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - McDonald's China (MCP)

    public func refreshMcDonaldsConfig() async {
        guard isConnected else { return }
        if let fetched = try? await api.fetchMcDonaldsConfig() {
            mcdonaldsConfig = fetched
        }
    }

    public func connectMcDonalds(token: String) async -> McDonaldsConnectResult {
        do {
            let result = try await api.connectMcDonalds(token: token)
            mcdonaldsConfig = result.config
            if result.ok {
                showToast("已连接麦当劳中国")
            }
            return result
        } catch {
            return McDonaldsConnectResult(
                ok: false,
                message: error.localizedDescription,
                config: mcdonaldsConfig
            )
        }
    }

    public func setMcDonaldsEnabled(_ enabled: Bool) async {
        let previous = mcdonaldsConfig.isEnabled
        mcdonaldsConfig.isEnabled = enabled
        do {
            let updated = try await api.updateMcDonaldsEnabled(enabled)
            mcdonaldsConfig = updated
            showToast(enabled ? "已开启麦当劳连接器" : "已暂停麦当劳连接器")
        } catch {
            mcdonaldsConfig.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func testMcDonaldsConnection(token: String = "") async -> McDonaldsTestResult {
        do {
            let result = try await api.testMcDonaldsConnection(token: token)
            await refreshMcDonaldsConfig()
            return result
        } catch {
            return McDonaldsTestResult(ok: false, message: error.localizedDescription)
        }
    }

    public func deleteMcDonaldsConfig() async {
        do {
            try await api.deleteMcDonaldsConfig()
            mcdonaldsConfig = McDonaldsConfig()
            showToast("已断开麦当劳连接")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Baidu Netdisk (MCP)

    public func refreshBaiduNetdiskConfig() async {
        guard isConnected else { return }
        if let fetched = try? await api.fetchBaiduNetdiskConfig() {
            baiduNetdiskConfig = fetched
        }
    }

    public func connectBaiduNetdisk(token: String) async -> BaiduNetdiskConnectResult {
        do {
            let result = try await api.connectBaiduNetdisk(token: token)
            baiduNetdiskConfig = result.config
            if result.ok {
                showToast("已连接百度网盘")
            }
            return result
        } catch {
            return BaiduNetdiskConnectResult(
                ok: false,
                message: error.localizedDescription,
                config: baiduNetdiskConfig
            )
        }
    }

    public func setBaiduNetdiskEnabled(_ enabled: Bool) async {
        let previous = baiduNetdiskConfig.isEnabled
        baiduNetdiskConfig.isEnabled = enabled
        do {
            let updated = try await api.updateBaiduNetdiskEnabled(enabled)
            baiduNetdiskConfig = updated
            showToast(enabled ? "已开启百度网盘连接器" : "已暂停百度网盘连接器")
        } catch {
            baiduNetdiskConfig.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func testBaiduNetdiskConnection(token: String = "") async -> BaiduNetdiskTestResult {
        do {
            let result = try await api.testBaiduNetdiskConnection(token: token)
            await refreshBaiduNetdiskConfig()
            return result
        } catch {
            return BaiduNetdiskTestResult(ok: false, message: error.localizedDescription)
        }
    }

    public func deleteBaiduNetdiskConfig() async {
        do {
            try await api.deleteBaiduNetdiskConfig()
            baiduNetdiskConfig = BaiduNetdiskConfig()
            showToast("已断开百度网盘连接")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Music Connectors (4 Platforms)

    private func applyMusicConnectorsState(_ state: MusicConnectorsState) {
        var mapped: [MusicPlatform: MusicPlatformConfig] = [:]
        for platform in MusicPlatform.allCases {
            if let cfg = state.platforms[platform.rawValue] {
                mapped[platform] = cfg
            } else {
                mapped[platform] = MusicPlatformConfig(platform: platform)
            }
        }
        musicConfigs = mapped
    }

    public func musicConfig(for platform: MusicPlatform) -> MusicPlatformConfig {
        musicConfigs[platform] ?? MusicPlatformConfig(platform: platform)
    }

    public func refreshMusicConfigs() async {
        guard isConnected else { return }
        if let state = try? await api.fetchMusicConfigs() {
            applyMusicConnectorsState(state)
        }
    }

    public func refreshMusicPlatformConfig(_ platform: MusicPlatform) async {
        guard isConnected else { return }
        if let cfg = try? await api.fetchMusicPlatformConfig(platform: platform) {
            musicConfigs[platform] = cfg
        }
    }

    public func connectMusicPlatform(
        _ platform: MusicPlatform,
        cookie: String = ""
    ) async -> MusicPlatformConnectResult {
        do {
            let result = try await api.connectMusicPlatform(platform: platform, cookie: cookie)
            musicConfigs[platform] = result.config
            if result.ok {
                showToast("已连接\(platform.displayName)")
            }
            return result
        } catch {
            return MusicPlatformConnectResult(
                ok: false,
                message: error.localizedDescription,
                config: musicConfig(for: platform)
            )
        }
    }

    public func setMusicPlatformEnabled(_ platform: MusicPlatform, enabled: Bool) async {
        var current = musicConfig(for: platform)
        let previous = current.isEnabled
        current.isEnabled = enabled
        musicConfigs[platform] = current
        do {
            let updated = try await api.updateMusicPlatformConfig(
                platform: platform,
                isEnabled: enabled
            )
            musicConfigs[platform] = updated
            showToast(enabled ? "已开启\(platform.displayName)" : "已暂停\(platform.displayName)")
        } catch {
            current.isEnabled = previous
            musicConfigs[platform] = current
            errorBanner = error.localizedDescription
        }
    }

    public func clearMusicPlatformCookie(_ platform: MusicPlatform) async {
        do {
            let updated = try await api.updateMusicPlatformConfig(
                platform: platform,
                clearCookie: true
            )
            musicConfigs[platform] = updated
            showToast("已清除 Cookie，切换为公开曲库")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func testMusicPlatformConnection(
        _ platform: MusicPlatform,
        cookie: String = ""
    ) async -> MusicPlatformTestResult {
        do {
            let res = try await api.testMusicPlatformConnection(platform: platform, cookie: cookie)
            await refreshMusicPlatformConfig(platform)
            return res
        } catch {
            return MusicPlatformTestResult(ok: false, message: error.localizedDescription)
        }
    }

    public func deleteMusicPlatformConfig(_ platform: MusicPlatform) async {
        do {
            try await api.deleteMusicPlatformConfig(platform: platform)
            musicConfigs[platform] = MusicPlatformConfig(platform: platform)
            showToast("已断开\(platform.displayName)连接")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func resolveMusicPlayback(
        track: MusicTrackCard,
        bitrate: Int = 320,
        includeLyric: Bool = true
    ) async throws -> MusicPlaybackResolveResult {
        try await api.resolveMusicPlayback(
            track: track,
            bitrate: bitrate,
            includeLyric: includeLyric
        )
    }

    public func fetchMusicLyric(
        platform: MusicPlatform,
        lyricID: String
    ) async throws -> MusicLyricResult {
        try await api.fetchMusicLyric(platform: platform, lyricID: lyricID)
    }

    // MARK: - WeCom (企业微信)

    public func refreshWeComConfig() async {
        guard isConnected else { return }
        if let fetched = try? await api.fetchWeComConfig() {
            wecomConfig = fetched
        }
    }

    public func startWeComQr() async -> WeComQrStartResult {
        do {
            return try await api.startWeComQr(plat: 1)
        } catch {
            return WeComQrStartResult(ok: false, message: error.localizedDescription)
        }
    }

    public func pollWeComQr(scode: String) async -> WeComQrPollResult {
        do {
            let result = try await api.pollWeComQr(scode: scode)
            if let cfg = result.config {
                wecomConfig = cfg
            }
            if result.status == "success" {
                showToast("已连接企业微信")
            }
            return result
        } catch {
            return WeComQrPollResult(status: "error", message: error.localizedDescription)
        }
    }

    public func connectWeComManual(botId: String, secret: String) async -> WeComConnectResult {
        do {
            let result = try await api.connectWeComManual(botId: botId, secret: secret)
            wecomConfig = result.config
            if result.ok {
                showToast("已连接企业微信")
            }
            return result
        } catch {
            return WeComConnectResult(
                ok: false,
                message: error.localizedDescription,
                config: wecomConfig
            )
        }
    }

    public func setWeComEnabled(_ enabled: Bool) async {
        let previous = wecomConfig.isEnabled
        wecomConfig.isEnabled = enabled
        do {
            let updated = try await api.updateWeComEnabled(enabled)
            wecomConfig = updated
            showToast(enabled ? "已开启企业微信连接器" : "已暂停企业微信连接器")
        } catch {
            wecomConfig.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func testWeComConnection() async -> WeComTestResult {
        do {
            let result = try await api.testWeComConnection()
            await refreshWeComConfig()
            return result
        } catch {
            return WeComTestResult(ok: false, message: error.localizedDescription)
        }
    }

    public func deleteWeComConfig() async {
        do {
            try await api.deleteWeComConfig()
            wecomConfig = WeComConfig()
            showToast("已断开企业微信连接")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Tencent Map (MCP)

    public func refreshTencentMapConfig() async {
        guard isConnected else { return }
        if let fetched = try? await api.fetchTencentMapConfig() {
            tencentMapConfig = fetched
        }
    }

    public func connectTencentMap(apiKey: String) async -> TencentMapConnectResult {
        do {
            let result = try await api.connectTencentMap(apiKey: apiKey)
            tencentMapConfig = result.config
            if result.ok {
                showToast("已连接腾讯地图")
            }
            return result
        } catch {
            return TencentMapConnectResult(
                ok: false,
                message: error.localizedDescription,
                config: tencentMapConfig
            )
        }
    }

    public func setTencentMapEnabled(_ enabled: Bool) async {
        let previous = tencentMapConfig.isEnabled
        tencentMapConfig.isEnabled = enabled
        do {
            let updated = try await api.updateTencentMapEnabled(enabled)
            tencentMapConfig = updated
            showToast(enabled ? "已开启腾讯地图连接器" : "已暂停腾讯地图连接器")
        } catch {
            tencentMapConfig.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func testTencentMapConnection(apiKey: String = "") async -> TencentMapTestResult {
        do {
            let result = try await api.testTencentMapConnection(apiKey: apiKey)
            await refreshTencentMapConfig()
            return result
        } catch {
            return TencentMapTestResult(ok: false, message: error.localizedDescription)
        }
    }

    public func deleteTencentMapConfig() async {
        do {
            try await api.deleteTencentMapConfig()
            tencentMapConfig = TencentMapConfig()
            showToast("已断开腾讯地图连接")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - SF Express (OpenAPI)

    public func refreshSFExpressConfig() async {
        guard isConnected else { return }
        if let fetched = try? await api.fetchSFExpressConfig() {
            sfExpressConfig = fetched
        }
    }

    public func refreshSFExpressParcelList() async {
        guard isConnected else { return }
        if let parcels = try? await api.fetchSFExpressParcels() {
            sfExpressParcels = parcels
        }
    }

    public func connectSFExpress(
        partnerId: String,
        checkWord: String,
        environment: SFExpressEnvironment,
        defaultCheckPhone: String,
        monthlyCard: String
    ) async -> SFExpressConnectResult {
        do {
            let result = try await api.connectSFExpress(
                partnerId: partnerId,
                checkWord: checkWord,
                environment: environment,
                defaultCheckPhone: defaultCheckPhone,
                monthlyCard: monthlyCard
            )
            sfExpressConfig = result.config
            if result.ok {
                showToast("已连接顺丰速运")
                await refreshSFExpressParcelList()
            }
            return result
        } catch {
            return SFExpressConnectResult(
                ok: false,
                message: error.localizedDescription,
                config: sfExpressConfig
            )
        }
    }

    public func setSFExpressEnabled(_ enabled: Bool) async {
        let previous = sfExpressConfig.isEnabled
        sfExpressConfig.isEnabled = enabled
        do {
            let updated = try await api.updateSFExpressConfig(isEnabled: enabled)
            sfExpressConfig = updated
            showToast(enabled ? "已开启顺丰速运连接器" : "已暂停顺丰速运连接器")
        } catch {
            sfExpressConfig.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func updateSFExpressEnvironment(_ env: SFExpressEnvironment) async {
        let previous = sfExpressConfig.environment
        sfExpressConfig.environment = env
        do {
            let updated = try await api.updateSFExpressConfig(environment: env)
            sfExpressConfig = updated
            showToast("已切换至\(env.displayName)")
        } catch {
            sfExpressConfig.environment = previous
            errorBanner = error.localizedDescription
        }
    }

    public func testSFExpressConnection(
        partnerId: String = "",
        checkWord: String = "",
        environment: SFExpressEnvironment? = nil
    ) async -> SFExpressTestResult {
        do {
            let result = try await api.testSFExpressConnection(
                partnerId: partnerId,
                checkWord: checkWord,
                environment: environment
            )
            if partnerId.isEmpty && checkWord.isEmpty {
                await refreshSFExpressConfig()
            }
            return result
        } catch {
            return SFExpressTestResult(
                ok: false,
                message: error.localizedDescription,
                environment: environment ?? sfExpressConfig.environment
            )
        }
    }

    public func deleteSFExpressConfig(environment: SFExpressEnvironment? = nil) async {
        do {
            try await api.deleteSFExpressConfig(environment: environment)
            if let environment {
                await refreshSFExpressConfig()
                showToast("已断开顺丰\(environment.displayName)")
            } else {
                sfExpressConfig = SFExpressConfig()
                showToast("已断开顺丰速运连接")
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func refreshActiveSFExpressParcels() async -> SFExpressParcelRefreshResult {
        do {
            let result = try await api.refreshSFExpressParcels()
            sfExpressParcels = result.parcels
            await refreshSFExpressConfig()
            if result.ok {
                showToast(result.message)
            }
            return result
        } catch {
            return SFExpressParcelRefreshResult(
                ok: false,
                message: error.localizedDescription,
                refreshedCount: 0,
                parcels: sfExpressParcels
            )
        }
    }

    public func deleteSFExpressParcel(waybillNo: String) async {
        do {
            try await api.deleteSFExpressParcel(waybillNo: waybillNo)
            sfExpressParcels.removeAll { $0.waybillNo == waybillNo }
            await refreshSFExpressConfig()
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
        guard isAuthenticated else { return }
        startDeviceHeartbeatLoop()
        startStreamSyncLoop()
        refreshLocationAuthState()
        refreshPhotosAuthState()
        // Debounce duplicate refreshes right after cold-launch bootstrap
        if let loadedAt = lastWorkspaceLoadedAt, Date().timeIntervalSince(loadedAt) < 10 {
            return
        }
        persistLocalSyncPreferencesAndRefreshBackgroundSync()
        await sendDeviceHeartbeatNow()
        await syncLatestMessagesSilently()
        guard isConnected, appleHealth.isEnabled else { return }
        if let last = lastAutoHealthSyncAt, Date().timeIntervalSince(last) < 300 {
            return
        }
        lastAutoHealthSyncAt = Date()
        if healthKit.isAvailable && isLocalSharingEnabled(.appleHealth) {
            await syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
        } else {
            await refreshAppleHealthSummary()
        }
    }

    public func handleAppEnteredBackground() {
        stopDeviceHeartbeatLoop()
        stopStreamSyncLoop()
        backgroundSync.handleAppEnteredBackground()
    }

    public func startStreamSyncLoop() {
        guard isAuthenticated else { return }
        if let existing = streamSyncTask, !existing.isCancelled {
            return
        }
        streamSyncTask = Task { @MainActor [weak self] in
            var retryDelaySeconds: UInt64 = 2
            var hasConnectedOnce = false
            while !Task.isCancelled {
                guard let self, self.isAuthenticated else { break }
                do {
                    let events = await self.api.subscribeStreamEvents()
                    for try await event in events {
                        if Task.isCancelled { break }
                        if case .connected = event {
                            let isReconnect = hasConnectedOnce
                            hasConnectedOnce = true
                            retryDelaySeconds = 2
                            if isReconnect {
                                await self.syncLatestMessagesSilently()
                            }
                            continue
                        }
                        self.applyStreamSyncEvent(event)
                    }
                } catch NomiAPIError.unauthorized {
                    await self.clearLocalSession()
                    self.authError = "登录已失效，请重新登录。"
                    break
                } catch {
                    // Transient network drop; fall through to reconnect with exponential backoff.
                }
                if Task.isCancelled { break }
                let jitterMs = UInt64.random(in: 0...400)
                try? await Task.sleep(nanoseconds: retryDelaySeconds * 1_000_000_000 + jitterMs * 1_000_000)
                retryDelaySeconds = min(retryDelaySeconds * 2, 15)
            }
        }
    }

    public func stopStreamSyncLoop() {
        streamSyncTask?.cancel()
        streamSyncTask = nil
    }

    public func syncLatestMessagesSilently() async {
        guard isAuthenticated, !isStreaming else { return }
        do {
            let latest = try await api.fetchMessages(limit: 80)
            let remotePlaceholders = messages.filter { $0.id.hasPrefix("remote-") }
            var merged = latest
            for placeholder in remotePlaceholders {
                let alreadyFinished = latest.contains {
                    $0.role == .assistant && abs($0.createdAt.timeIntervalSince(placeholder.createdAt)) < 120
                        && !$0.content.isEmpty
                        && (placeholder.content.isEmpty || $0.content.hasPrefix(String(placeholder.content.prefix(24))))
                }
                if !alreadyFinished {
                    merged.append(placeholder)
                }
            }
            if merged != messages {
                messages = merged
            }
        } catch {
            // Silent catch-up; avoid surfacing noisy banners on background reconnect.
        }
    }

    private func applyStreamSyncEvent(_ event: StreamSyncEvent) {
        switch event {
        case .connected:
            break
        case .resyncRequired:
            Task { [weak self] in
                await self?.syncLatestMessagesSilently()
            }
        case let .userMessage(msg):
            if let idx = messages.firstIndex(where: { $0.id == msg.id }) {
                messages[idx] = msg
            } else {
                messages.append(msg)
            }
        case let .assistantStart(turnID, createdAt):
            let remoteID = "remote-\(turnID)"
            if !messages.contains(where: { $0.id == remoteID }) {
                let minDate = (messages.last?.createdAt ?? createdAt).addingTimeInterval(0.001)
                let placeholder = StreamMessage(
                    id: remoteID,
                    role: .assistant,
                    content: "",
                    createdAt: max(createdAt, minDate)
                )
                messages.append(placeholder)
            }
        case let .turnSnapshot(turnID, content, usedSkills, artifacts, musicTracks, vodItems, createdAt):
            let remoteID = "remote-\(turnID)"
            let meta = MessageMetadata(
                usedSkills: usedSkills.isEmpty ? nil : usedSkills,
                artifacts: artifacts.isEmpty ? nil : artifacts,
                musicTracks: musicTracks.isEmpty ? nil : musicTracks,
                vodItems: vodItems.isEmpty ? nil : vodItems
            )
            if let idx = messages.firstIndex(where: { $0.id == remoteID }) {
                messages[idx].content = content
                messages[idx].metadata = meta
            } else {
                let minDate = (messages.last?.createdAt ?? createdAt).addingTimeInterval(0.001)
                let placeholder = StreamMessage(
                    id: remoteID,
                    role: .assistant,
                    content: content,
                    metadata: meta,
                    createdAt: max(createdAt, minDate)
                )
                messages.append(placeholder)
            }
        case let .skillActivated(turnID, skills):
            let remoteID = "remote-\(turnID)"
            if let idx = messages.firstIndex(where: { $0.id == remoteID }) {
                messages[idx].metadata.usedSkills = skills
            }
        case let .artifactCreated(turnID, artifact):
            let remoteID = "remote-\(turnID)"
            if let idx = messages.firstIndex(where: { $0.id == remoteID }) {
                var list = messages[idx].metadata.artifacts ?? []
                if !list.contains(where: { $0.id == artifact.id }) {
                    list.append(artifact)
                    messages[idx].metadata.artifacts = list
                }
            }
        case let .musicTracks(turnID, tracks):
            let remoteID = "remote-\(turnID)"
            if let idx = messages.firstIndex(where: { $0.id == remoteID }) {
                messages[idx].metadata.musicTracks = tracks
            }
        case let .vodItems(turnID, items):
            let remoteID = "remote-\(turnID)"
            if let idx = messages.firstIndex(where: { $0.id == remoteID }) {
                messages[idx].metadata.vodItems = items
            }
        case let .delta(turnID, text):
            let remoteID = "remote-\(turnID)"
            if let idx = messages.firstIndex(where: { $0.id == remoteID }) {
                messages[idx].content += text
            } else {
                let minDate = (messages.last?.createdAt ?? Date()).addingTimeInterval(0.001)
                messages.append(
                    StreamMessage(
                        id: remoteID,
                        role: .assistant,
                        content: text,
                        createdAt: minDate
                    )
                )
            }
        case let .done(turnID, finalAssistant):
            let remoteID = "remote-\(turnID)"
            if let idx = messages.firstIndex(where: { $0.id == remoteID }) {
                messages[idx] = finalAssistant
            } else if let idx = messages.firstIndex(where: { $0.id == finalAssistant.id }) {
                messages[idx] = finalAssistant
            } else {
                messages.append(finalAssistant)
            }
        case let .messageDeleted(id):
            messages.removeAll { $0.id == id }
        case let .memoriesExtracted(newMemories):
            for mem in newMemories {
                if !memories.contains(where: { $0.id == mem.id }) {
                    memories.insert(mem, at: 0)
                }
            }
        }
    }

    public func refreshAppleHealthSummary() async {
        guard isConnected else { return }
        if let fetched = try? await api.fetchAppleHealthSummary() {
            appleHealth = fetched
        }
        await refreshAppleHealthWeeklyReport()
    }

    public func refreshAppleHealthWeeklyReport() async {
        guard isConnected else { return }
        if let report = try? await api.fetchAppleHealthWeeklyReport() {
            appleHealthWeeklyReport = report
        } else if !appleHealth.hasData {
            appleHealthWeeklyReport = nil
        }
    }

    public func generateAppleHealthWeeklyReport(force: Bool = true) async {
        guard isConnected, !isGeneratingHealthWeeklyReport else { return }
        isGeneratingHealthWeeklyReport = true
        defer { isGeneratingHealthWeeklyReport = false }
        do {
            let report = try await api.generateAppleHealthWeeklyReport(force: force)
            appleHealthWeeklyReport = report
            showToast(report.isAIGenerated ? "AI 健康周报已生成" : "已刷新健康统计周报")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func ensureAutoHealthRecordsIfNeeded() async {
        guard isConnected, appleHealth.hasData, !hasAutoSummarizedHealthRecords, !isSummarizingHealthRecords else {
            return
        }
        let hasExistingHealthNotes = memories.contains { $0.category == .health }
        guard !hasExistingHealthNotes else {
            hasAutoSummarizedHealthRecords = true
            return
        }
        hasAutoSummarizedHealthRecords = true
        await summarizeAppleHealthRecords(useAI: true, force: false, silent: true)
    }

    public func summarizeAppleHealthRecords(
        useAI: Bool = true,
        force: Bool = true,
        silent: Bool = false
    ) async {
        guard isConnected, appleHealth.hasData, !isSummarizingHealthRecords else { return }
        isSummarizingHealthRecords = true
        defer { isSummarizingHealthRecords = false }
        do {
            let summarized = try await api.summarizeAppleHealthRecords(useAI: useAI, force: force)
            if !summarized.isEmpty {
                for item in summarized {
                    if let idx = memories.firstIndex(where: { $0.id == item.id }) {
                        memories[idx] = item
                    } else {
                        memories.insert(item, at: 0)
                    }
                }
            }
            if !silent {
                showToast("已归纳 \(summarized.count) 条历史健康记录")
            }
        } catch {
            if !silent {
                errorBanner = error.localizedDescription
            }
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
            let draft = try await healthKit.fetchHealthSnapshot(days: 30, deviceName: currentDeviceName)
            guard isConnected else { return nil }
            let synced = try await api.syncAppleHealth(draft)
            appleHealth = synced
            lastAutoHealthSyncAt = Date()
            deviceIdentityStore.recordUpload(for: .appleHealth, at: synced.syncedAt ?? Date())
            await sendDeviceHeartbeatNow()
            await refreshAppleHealthWeeklyReport()
            if synced.hasData {
                await reloadMemories()
                hasAutoSummarizedHealthRecords = true
                if !silent {
                    Task { @MainActor [weak self] in
                        await self?.summarizeAppleHealthRecords(useAI: true, force: false, silent: true)
                    }
                }
            }
            if !silent {
                if synced.hasData {
                    showToast("已同步 \(synced.daysCovered) 天 Apple 健康数据并自动归纳历史记录")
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
            if currentDeviceProfile.deviceType == .iphone {
                let status = await healthKit.readAuthorizationStatus(
                    hasSyncedData: updated.hasData,
                    isEnabled: updated.isEnabled
                )
                if let patched = try? await api.updateDevicePermissions(
                    deviceID: localDeviceID,
                    patches: [
                        DevicePermissionPatch(
                            key: .appleHealth,
                            sharingEnabled: enabled,
                            systemStatus: status,
                            lastUploadedAt: updated.syncedAt
                        )
                    ]
                ) {
                    mergeDevice(patched)
                }
            }
            showToast(enabled ? "已开启 Apple 健康" : "已暂停 Apple 健康")
            persistLocalSyncPreferencesAndRefreshBackgroundSync()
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
            appleHealthWeeklyReport = nil
            showToast("已清空已同步的健康数据")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Apple Photos (iPhone-only)

    public func refreshPhotosAuthState() {
        photosAuthState = photoLibrary.currentAuthorizationState()
    }

    public func refreshPhotosSummary() async {
        refreshPhotosAuthState()
        guard isConnected else { return }
        if let fetched = try? await api.fetchPhotosSummary() {
            photosState = fetched
        }
    }

    @discardableResult
    public func connectAndSyncPhotos() async -> Bool {
        guard photoLibrary.isAvailable else {
            showToast("Photos 仅支持在 iPhone 上连接")
            return false
        }
        let status = await photoLibrary.requestReadWriteAuthorization()
        photosAuthState = status
        guard status.isConnected else {
            if status == .denied || status == .restricted {
                showToast("未获得照片权限，请在系统设置中开启")
            }
            await sendDeviceHeartbeatNow()
            return false
        }
        let synced = await syncPhotosSummary(silent: false)
        if synced != nil {
            if let patched = try? await api.updateDevicePermissions(
                deviceID: localDeviceID,
                patches: [
                    DevicePermissionPatch(
                        key: .photos,
                        sharingEnabled: true,
                        systemStatus: status.toDeviceSystemAuthStatus,
                        lastUploadedAt: synced?.syncedAt ?? Date()
                    )
                ]
            ) {
                mergeDevice(patched)
            }
            return true
        }
        return false
    }

    @discardableResult
    public func syncPhotosSummary(silent: Bool = false) async -> PhotosState? {
        guard !isSyncingPhotos else { return nil }
        refreshPhotosAuthState()
        guard photoLibrary.isAvailable else {
            await refreshPhotosSummary()
            return photosState
        }
        guard photosAuthState.isConnected else {
            if !silent {
                showToast("尚未获得照片访问权限")
            }
            return nil
        }
        isSyncingPhotos = true
        defer { isSyncingPhotos = false }

        do {
            let profile = currentDeviceProfile
            let draft = try await photoLibrary.fetchLibrarySnapshot(
                deviceID: localDeviceID,
                deviceName: profile.deviceName,
                osVersion: profile.osVersion
            )
            guard isConnected else { return nil }
            let synced = try await api.syncPhotosSummary(draft)
            photosState = synced
            deviceIdentityStore.recordUpload(for: .photos, at: synced.syncedAt ?? Date())
            await sendDeviceHeartbeatNow()
            if !silent {
                showToast("已连接 Photos")
            }
            return synced
        } catch {
            if !silent {
                errorBanner = error.localizedDescription
            }
            return nil
        }
    }

    public func setPhotosEnabled(_ enabled: Bool) async {
        let previous = photosState.isEnabled
        photosState.isEnabled = enabled
        do {
            let updated = try await api.updatePhotosEnabled(enabled)
            photosState = updated
            if currentDeviceProfile.deviceType == .iphone {
                refreshPhotosAuthState()
                if let patched = try? await api.updateDevicePermissions(
                    deviceID: localDeviceID,
                    patches: [
                        DevicePermissionPatch(
                            key: .photos,
                            sharingEnabled: enabled,
                            systemStatus: photosAuthState.toDeviceSystemAuthStatus,
                            lastUploadedAt: updated.syncedAt
                        )
                    ]
                ) {
                    mergeDevice(patched)
                }
            }
            showToast(enabled ? "已开启 Photos" : "已暂停 Photos")
            persistLocalSyncPreferencesAndRefreshBackgroundSync()
        } catch {
            photosState.isEnabled = previous
            errorBanner = error.localizedDescription
        }
    }

    public func searchLocalPhotos(action: NomiClientAction) async throws -> [LocalPhotoAssetSummary] {
        guard photoLibrary.isAvailable else {
            throw PhotoLibraryServiceError.unavailableOnDevice
        }
        refreshPhotosAuthState()
        guard photosAuthState.isConnected else {
            throw PhotoLibraryServiceError.permissionDenied
        }
        return try await photoLibrary.searchAssets(action: action)
    }

    public func loadLocalPhotoThumbnail(localIdentifier: String, size: CGSize) async -> Data? {
        await photoLibrary.loadThumbnailData(localIdentifier: localIdentifier, targetSize: size)
    }

    public func loadLocalPhotoPreview(localIdentifier: String) async -> Data? {
        await photoLibrary.loadThumbnailData(localIdentifier: localIdentifier, targetSize: CGSize(width: 900, height: 900))
    }

    public func attachLocalPhotoToStream(localIdentifier: String, suggestedPrompt: String? = nil) async {
        do {
            let attachment = try await photoLibrary.loadImageAttachment(localIdentifier: localIdentifier)
            pendingStreamAttachments.append(attachment)
            if let suggestedPrompt, composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                composerText = suggestedPrompt
            }
            selectedTab = .stream
            navigateToStreamTrigger += 1
            showToast("已添加照片到输入框")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    @discardableResult
    public func saveImageDataToPhotos(_ data: Data) async -> Bool {
        guard photoLibrary.isAvailable else {
            showToast("仅支持在 iPhone 上保存至相册")
            return false
        }
        do {
            try await photoLibrary.saveImageDataToLibrary(data)
            showToast("已保存到系统相册")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    public func executeSavePhotoAction(_ action: NomiClientAction, message: StreamMessage?) async {
        guard photoLibrary.isAvailable else {
            showToast("仅支持在 iPhone 上保存至相册")
            return
        }
        // 1. Prefer image artifact attached to this assistant message
        if let artifacts = message?.metadata.artifacts {
            let imageExts = [".png", ".jpg", ".jpeg", ".webp", ".heic"]
            if let imgArt = artifacts.first(where: { art in
                let lower = art.filename.lowercased()
                return imageExts.contains(where: { lower.hasSuffix($0) }) || art.mimeType.lowercased().hasPrefix("image/")
            }) {
                do {
                    let data = try await api.downloadArtifact(artifactID: imgArt.id)
                    if await saveImageDataToPhotos(data) {
                        markClientActionExecuted(action.id)
                    }
                    return
                } catch {
                    errorBanner = "下载图片失败：\(error.localizedDescription)"
                    return
                }
            }
        }
        // 2. Fallback to most recently sent image in current session
        if let latestImage = recentSentImages.last {
            if await saveImageDataToPhotos(latestImage.data) {
                markClientActionExecuted(action.id)
            }
            return
        }
        showToast("当前对话中没有可保存的图片")
    }

    // MARK: - Connected Devices & System Authorizations

    public func isLocalSharingEnabled(_ key: DevicePermissionKey) -> Bool {
        if let perm = currentDevice?.permission(for: key) {
            return perm.sharingEnabled
        }
        return deviceIdentityStore.isLocalSharingEnabled(key)
    }

    @discardableResult
    public func upgradeLocationAuthorizationForBackground() async -> LocationAuthorizationState {
        let updated = await locationManager.requestAlwaysAuthorizationIfNeeded()
        locationAuthState = updated
        persistLocalSyncPreferencesAndRefreshBackgroundSync()
        return updated
    }

    public func startDeviceHeartbeatLoop() {
        guard isAuthenticated else { return }
        heartbeatTask?.cancel()
        heartbeatTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(120))
                guard !Task.isCancelled, let self, self.isAuthenticated else { break }
                await self.sendDeviceHeartbeatNow()
            }
        }
    }

    public func stopDeviceHeartbeatLoop() {
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    public func sendDeviceHeartbeatNow() async {
        guard isAuthenticated else { return }
        let payload = await buildHeartbeatPayload()
        do {
            let updated = try await api.sendDeviceHeartbeat(payload)
            mergeDevice(updated)
        } catch NomiAPIError.unauthorized {
            await clearLocalSession()
            authError = "该设备已在其他设备上退出登录，请重新登录。"
        } catch {
            // Silent on transient network errors
        }
    }

    public func refreshConnectedDevices(sendHeartbeatFirst: Bool = true) async {
        guard isAuthenticated else { return }
        isLoadingDevices = true
        defer { isLoadingDevices = false }

        if sendHeartbeatFirst {
            await sendDeviceHeartbeatNow()
            guard isAuthenticated else { return }
        }

        do {
            let devices = try await api.fetchConnectedDevices()
            connectedDevices = devices
        } catch NomiAPIError.unauthorized {
            await clearLocalSession()
            authError = "登录状态已过期，请重新登录。"
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func setDevicePermissionSharing(
        deviceID: String,
        key: DevicePermissionKey,
        enabled: Bool
    ) async {
        let tokenKey = "\(deviceID):\(key.rawValue)"
        guard !updatingDevicePermissionKeys.contains(tokenKey) else { return }
        updatingDevicePermissionKeys.insert(tokenKey)
        defer { updatingDevicePermissionKeys.remove(tokenKey) }

        let isCurrent = deviceID == localDeviceID
        var reportedStatus: DeviceSystemAuthStatus?
        var reportedUploadAt: Date?

        if isCurrent && enabled {
            switch key {
            case .location:
                refreshLocationAuthState()
                let mappedBefore = Self.mapLocationAuthStatus(locationAuthState)
                if mappedBefore == .denied || mappedBefore == .restricted {
                    reportedStatus = mappedBefore
                    _ = try? await api.updateDevicePermissions(
                        deviceID: deviceID,
                        patches: [DevicePermissionPatch(key: .location, sharingEnabled: false, systemStatus: mappedBefore)]
                    )
                    await refreshConnectedDevices(sendHeartbeatFirst: false)
                    showToast("定位权限未开启，请点击「管理系统授权」前往系统设置开启")
                    return
                }
                let snap = await syncCurrentLocation(requestPermissionIfNeeded: true, timeoutSeconds: 12, silent: true)
                refreshLocationAuthState()
                let mappedAfter = Self.mapLocationAuthStatus(locationAuthState)
                reportedStatus = mappedAfter
                if !mappedAfter.isAuthorized {
                    _ = try? await api.updateDevicePermissions(
                        deviceID: deviceID,
                        patches: [DevicePermissionPatch(key: .location, sharingEnabled: false, systemStatus: mappedAfter)]
                    )
                    await refreshConnectedDevices(sendHeartbeatFirst: false)
                    showToast("未获得定位授权，请在「管理系统授权」中开启")
                    return
                }
                reportedUploadAt = snap?.recordedAt ?? deviceIdentityStore.lastUploadDate(for: .location)

            case .appleHealth:
                guard healthKit.isAvailable else {
                    showToast("当前设备不支持 Apple 健康")
                    return
                }
                do {
                    try await healthKit.requestReadAuthorization()
                } catch {
                    showToast(error.localizedDescription)
                    return
                }
                if let updatedHealth = try? await api.updateAppleHealthEnabled(true) {
                    appleHealth = updatedHealth
                }
                let synced = await syncAppleHealth(requestPermissionIfNeeded: false, silent: true)
                reportedStatus = await healthKit.readAuthorizationStatus(
                    hasSyncedData: synced?.hasData ?? appleHealth.hasData,
                    isEnabled: true
                )
                reportedUploadAt = synced?.syncedAt ?? appleHealth.syncedAt ?? deviceIdentityStore.lastUploadDate(for: .appleHealth)

            case .photos:
                guard photoLibrary.isAvailable else {
                    showToast("Photos 仅支持在 iPhone 上连接")
                    return
                }
                let authStatus = await photoLibrary.requestReadWriteAuthorization()
                photosAuthState = authStatus
                reportedStatus = authStatus.toDeviceSystemAuthStatus
                if !authStatus.isConnected {
                    _ = try? await api.updateDevicePermissions(
                        deviceID: deviceID,
                        patches: [DevicePermissionPatch(key: .photos, sharingEnabled: false, systemStatus: authStatus.toDeviceSystemAuthStatus)]
                    )
                    await refreshConnectedDevices(sendHeartbeatFirst: false)
                    showToast("照片权限未开启，请点击「管理系统授权」前往系统设置开启")
                    return
                }
                let synced = await syncPhotosSummary(silent: true)
                reportedUploadAt = synced?.syncedAt ?? photosState.syncedAt ?? deviceIdentityStore.lastUploadDate(for: .photos)

            case .calendar:
                let granted = await eventKit.requestCalendarAccess()
                let ekAuth = await eventKit.authorizationStates()
                reportedStatus = ekAuth.calendar
                if !granted && !ekAuth.calendar.isAuthorized {
                    _ = try? await api.updateDevicePermissions(
                        deviceID: deviceID,
                        patches: [DevicePermissionPatch(key: .calendar, sharingEnabled: false, systemStatus: ekAuth.calendar)]
                    )
                    await refreshConnectedDevices(sendHeartbeatFirst: false)
                    showToast("日历权限未开启，请点击「管理系统授权」前往系统设置开启")
                    return
                }
                await syncSystemCalendar(
                    requestPermissionIfNeeded: false,
                    includeCalendar: true,
                    includeReminders: isLocalSharingEnabled(.reminders),
                    isManual: false,
                    silent: true
                )
                reportedUploadAt = deviceIdentityStore.lastUploadDate(for: .calendar)

            case .reminders:
                let granted = await eventKit.requestRemindersAccess()
                let ekAuth = await eventKit.authorizationStates()
                reportedStatus = ekAuth.reminders
                if !granted && !ekAuth.reminders.isAuthorized {
                    _ = try? await api.updateDevicePermissions(
                        deviceID: deviceID,
                        patches: [DevicePermissionPatch(key: .reminders, sharingEnabled: false, systemStatus: ekAuth.reminders)]
                    )
                    await refreshConnectedDevices(sendHeartbeatFirst: false)
                    showToast("提醒事项权限未开启，请点击「管理系统授权」前往系统设置开启")
                    return
                }
                await syncSystemCalendar(
                    requestPermissionIfNeeded: false,
                    includeCalendar: isLocalSharingEnabled(.calendar),
                    includeReminders: true,
                    isManual: false,
                    silent: true
                )
                reportedUploadAt = deviceIdentityStore.lastUploadDate(for: .reminders)
            }
        } else if isCurrent && !enabled {
            if key == .appleHealth {
                if let updatedHealth = try? await api.updateAppleHealthEnabled(false) {
                    appleHealth = updatedHealth
                }
            } else if key == .photos {
                if let updatedPhotos = try? await api.updatePhotosEnabled(false) {
                    photosState = updatedPhotos
                }
            }
        } else if !isCurrent && key == .photos {
            if let updatedPhotos = try? await api.updatePhotosEnabled(enabled) {
                photosState = updatedPhotos
            }
        }

        do {
            let updated = try await api.updateDevicePermissions(
                deviceID: deviceID,
                patches: [
                    DevicePermissionPatch(
                        key: key,
                        sharingEnabled: enabled,
                        systemStatus: reportedStatus,
                        lastUploadedAt: reportedUploadAt
                    )
                ]
            )
            mergeDevice(updated)
            showToast(enabled ? "已开启\(key.displayTitle)共享" : "已暂停\(key.displayTitle)共享")
        } catch NomiAPIError.unauthorized {
            await clearLocalSession()
            authError = "登录状态已过期，请重新登录。"
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func logoutRemoteDevice(_ device: ConnectedDevice) async {
        do {
            let updated = try await api.logoutDevice(deviceID: device.deviceID)
            mergeDevice(updated)
            showToast("已退出「\(device.detailTitle)」的登录")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func removeDevice(_ device: ConnectedDevice) async {
        do {
            try await api.removeDevice(deviceID: device.deviceID)
            connectedDevices.removeAll { $0.deviceID == device.deviceID }
            showToast("已移除设备「\(device.detailTitle)」")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    private func buildHeartbeatPayload() async -> DeviceHeartbeatPayload {
        let profile = currentDeviceProfile
        refreshLocationAuthState()
        let locationStatus = Self.mapLocationAuthStatus(locationAuthState)
        let ekAuth = await eventKit.authorizationStates()
        calendarAuthStatus = ekAuth.calendar
        remindersAuthStatus = ekAuth.reminders

        var reports: [DevicePermissionReport] = [
            DevicePermissionReport(
                key: .location,
                systemStatus: locationStatus,
                lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .location) ?? latestLocation?.recordedAt
            ),
        ]

        if profile.deviceType == .iphone {
            let healthStatus = await healthKit.readAuthorizationStatus(
                hasSyncedData: appleHealth.hasData,
                isEnabled: appleHealth.isEnabled
            )
            reports.append(
                DevicePermissionReport(
                    key: .appleHealth,
                    systemStatus: healthStatus,
                    lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .appleHealth) ?? appleHealth.syncedAt
                )
            )
            refreshPhotosAuthState()
            reports.append(
                DevicePermissionReport(
                    key: .photos,
                    systemStatus: photosAuthState.toDeviceSystemAuthStatus,
                    lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .photos) ?? photosState.syncedAt
                )
            )
        }

        reports.append(
            DevicePermissionReport(
                key: .calendar,
                systemStatus: ekAuth.calendar,
                lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .calendar)
            )
        )
        reports.append(
            DevicePermissionReport(
                key: .reminders,
                systemStatus: ekAuth.reminders,
                lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .reminders)
            )
        )

        return DeviceHeartbeatPayload(profile: profile, permissions: reports)
    }

    private func mergeDevice(_ device: ConnectedDevice) {
        let previousLocal = connectedDevices.first(where: { $0.deviceID == localDeviceID })
        if let idx = connectedDevices.firstIndex(where: { $0.deviceID == device.deviceID }) {
            connectedDevices[idx] = device
        } else {
            connectedDevices.append(device)
        }
        connectedDevices.sort { lhs, rhs in
            if lhs.isCurrent != rhs.isCurrent { return lhs.isCurrent }
            if lhs.isOnline != rhs.isOnline { return lhs.isOnline }
            return (lhs.lastSeenAt ?? lhs.updatedAt) > (rhs.lastSeenAt ?? rhs.updatedAt)
        }
        if device.deviceID == localDeviceID {
            let previousPermissions = previousLocal?.permissions.map { ($0.key, $0.sharingEnabled, $0.systemStatus) }
            let nextPermissions = device.permissions.map { ($0.key, $0.sharingEnabled, $0.systemStatus) }
            let permissionsChanged: Bool = {
                guard let prev = previousPermissions, prev.count == nextPermissions.count else { return true }
                return zip(prev, nextPermissions).contains { lhs, rhs in
                    lhs.0 != rhs.0 || lhs.1 != rhs.1 || lhs.2 != rhs.2
                }
            }()
            if permissionsChanged {
                persistLocalSyncPreferencesAndRefreshBackgroundSync()
            }
        }
    }

    private static func mapLocationAuthStatus(_ state: LocationAuthorizationState) -> DeviceSystemAuthStatus {
        switch state {
        case .authorized: return .authorized
        case .denied: return .denied
        case .notDetermined: return .notDetermined
        case .restricted: return .restricted
        }
    }

    public func deleteMessage(_ message: StreamMessage) async {
        guard !message.id.hasPrefix("streaming-") else { return }
        do {
            try await api.deleteStreamMessage(id: message.id)
            messages.removeAll { $0.id == message.id }
            showToast("已删除")
        } catch {
            errorBanner = "删除消息失败：\(error.localizedDescription)"
        }
    }

    public func showToast(_ text: String) {
        toastDismissTask?.cancel()
        toastMessage = text
        toastDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled, let self else { return }
            if self.toastMessage == text {
                self.toastMessage = nil
            }
        }
    }

    // MARK: - iCost Bookkeeping

    public func refreshICostSummary() async {
        do {
            icostState = try await api.fetchICostSummary()
        } catch {
            // keep last known state
        }
    }

    public func setICostEnabled(_ isEnabled: Bool) async {
        do {
            icostState = try await api.updateICostEnabled(isEnabled)
            showToast(isEnabled ? "已开启 iCost 对话读取" : "已暂停 iCost 对话读取")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func connectICostAutomatically() async -> String? {
        #if os(macOS)
        guard !isConnectingICost else { return nil }
        isConnectingICost = true
        icostConnectProgress = "正在获取同步凭证..."
        defer {
            isConnectingICost = false
            icostConnectProgress = ""
        }

        do {
            let latest = try await api.fetchICostSummary()
            icostState = latest
            let token = latest.syncToken.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !token.isEmpty else {
                return "未能获取账号同步凭证，请重新登录后再试。"
            }

            try await ICostLocalSyncManager.shared.connectAndSync(
                serverURL: NomiServerDefaults.serverURL,
                syncToken: token
            ) { [weak self] stepText in
                await MainActor.run {
                    self?.icostConnectProgress = stepText
                }
            }

            let updated = try await api.fetchICostSummary()
            icostState = updated
            if !updated.isEnabled {
                icostState = try await api.updateICostEnabled(true)
            }
            showToast("已连接 iCost 并同步 \(icostState.recordCount) 笔账单")
            return nil
        } catch {
            return error.localizedDescription
        }
        #else
        return ICostLocalSyncError.unsupportedPlatform.localizedDescription
        #endif
    }

    public func requestICostSync() async {
        guard !isSyncingICost else { return }
        isSyncingICost = true
        defer { isSyncingICost = false }
        do {
            #if os(macOS)
            if !icostState.agentOnline {
                let latest = try await api.fetchICostSummary()
                let token = latest.syncToken.trimmingCharacters(in: .whitespacesAndNewlines)
                if !token.isEmpty {
                    try await ICostLocalSyncManager.shared.syncOnceLocally(
                        serverURL: NomiServerDefaults.serverURL,
                        syncToken: token
                    )
                    icostState = try await api.fetchICostSummary()
                    showToast("已从本机同步 \(icostState.recordCount) 笔 iCost 账单")
                    return
                }
            }
            #endif
            icostState = try await api.requestICostSync()
            if icostState.agentOnline {
                showToast("已刷新 iCost 账单数据")
            } else {
                showToast("Mac 同步器当前离线，已刷新云端缓存")
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func clearICostData() async {
        do {
            #if os(macOS)
            await ICostLocalSyncManager.shared.uninstallBackgroundAgent()
            #endif
            icostState = try await api.clearICostData()
            showToast("已清空云端 iCost 账单数据")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Living Memory Synthesis

    public func synthesizeMemories(scope: String = "all", force: Bool = true) async {
        guard !isSynthesizingMemories else { return }
        isSynthesizingMemories = true
        synthesizingScope = scope
        defer {
            isSynthesizingMemories = false
            synthesizingScope = nil
        }
        do {
            let result = try await api.synthesizeMemories(scope: scope, force: force)
            self.memories = result.memories
            if result.updatedCount > 0 {
                showToast("已深度更新 \(result.updatedCount) 篇记忆档案")
            } else {
                showToast("所有记忆档案已是最新状态")
            }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    // MARK: - Skills & Artifacts

    public func refreshSkills() async {
        isLoadingSkills = true
        defer { isLoadingSkills = false }
        do {
            self.skills = try await api.fetchSkills()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func refreshMarketplaceSkills() async {
        isLoadingMarketplace = true
        defer { isLoadingMarketplace = false }
        do {
            self.marketplaceSkills = try await api.fetchMarketplaceSkills()
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func toggleSkill(_ skill: NomiSkill, enabled: Bool) async {
        if let idx = skills.firstIndex(where: { $0.id == skill.id }) {
            skills[idx].isEnabled = enabled
        }
        do {
            let updated = try await api.updateSkill(id: skill.id, isEnabled: enabled)
            if let idx = skills.firstIndex(where: { $0.id == updated.id }) {
                skills[idx] = updated
            }
        } catch {
            if let idx = skills.firstIndex(where: { $0.id == skill.id }) {
                skills[idx].isEnabled = !enabled
            }
            errorBanner = error.localizedDescription
        }
    }

    public func createSkill(from draft: SkillDraft, isEnabled: Bool = true) async throws -> NomiSkill {
        let created = try await api.createSkill(from: draft, isEnabled: isEnabled)
        skills = try await api.fetchSkills()
        showToast("已创建技能「\(created.displayName)」")
        return created
    }

    public func updateCustomSkill(
        id: String,
        displayName: String? = nil,
        description: String? = nil,
        icon: String? = nil,
        category: SkillCategory? = nil,
        instructionsMarkdown: String? = nil,
        tools: [String]? = nil
    ) async throws -> NomiSkill {
        let updated = try await api.updateSkill(
            id: id,
            displayName: displayName,
            description: description,
            icon: icon,
            category: category,
            instructionsMarkdown: instructionsMarkdown,
            tools: tools
        )
        if let idx = skills.firstIndex(where: { $0.id == updated.id }) {
            skills[idx] = updated
        } else {
            skills = try await api.fetchSkills()
        }
        showToast("已保存技能修改")
        return updated
    }

    public func deleteSkill(_ skill: NomiSkill) async -> Bool {
        do {
            try await api.deleteSkill(id: skill.id)
            skills.removeAll { $0.id == skill.id }
            if let mIdx = marketplaceSkills.firstIndex(where: { $0.slug == skill.slug }) {
                marketplaceSkills[mIdx].installed = false
                marketplaceSkills[mIdx].installedSkillID = nil
            }
            showToast("已删除技能「\(skill.displayName)」")
            return true
        } catch {
            errorBanner = error.localizedDescription
            return false
        }
    }

    public func duplicateSkill(_ skill: NomiSkill) async -> NomiSkill? {
        do {
            let copy = try await api.duplicateSkill(id: skill.id)
            skills = try await api.fetchSkills()
            showToast("已复制为自建技能「\(copy.displayName)」")
            return copy
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func generateSkillDraft(
        messages: [SkillGenerateMessage],
        existingSkillID: String? = nil
    ) async throws -> SkillGenerateResponse {
        try await api.generateSkillDraft(messages: messages, existingSkillID: existingSkillID)
    }

    public func previewImportSkillFile(filename: String, data: Data) async throws -> SkillImportPreview {
        try await api.importSkillFilePreview(filename: filename, fileData: data)
    }

    public func previewImportSkillURL(_ url: String) async throws -> SkillImportPreview {
        try await api.importSkillURLPreview(url: url)
    }

    public func confirmImportSkill(_ preview: SkillImportPreview, overwrite: Bool = false) async throws -> NomiSkill {
        let installed = try await api.confirmImportSkill(preview: preview, overwrite: overwrite)
        skills = try await api.fetchSkills()
        showToast("已安装技能「\(installed.displayName)」")
        return installed
    }

    public func installMarketplaceSkill(_ item: MarketplaceSkill) async -> NomiSkill? {
        do {
            let installed = try await api.installMarketplaceSkill(slug: item.slug)
            skills = try await api.fetchSkills()
            if let mIdx = marketplaceSkills.firstIndex(where: { $0.slug == item.slug }) {
                marketplaceSkills[mIdx].installed = true
                marketplaceSkills[mIdx].installedSkillID = installed.id
            }
            showToast("已安装技能「\(installed.displayName)」")
            return installed
        } catch {
            errorBanner = error.localizedDescription
            return nil
        }
    }

    public func downloadArtifactToTempFile(_ artifact: GeneratedArtifact) async throws -> URL {
        let data = try await api.downloadArtifact(artifactID: artifact.id)
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomi-artifacts", isDirectory: true)
            .appendingPathComponent(artifact.id, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(artifact.filename)
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    // MARK: - Stream Image Attachment Cache & Fetch

    public func cachedAttachmentImageData(attachmentID: String) -> Data? {
        if let data = attachmentImageCache[attachmentID] {
            return data
        }
        if let diskData = readAttachmentImageFromDisk(attachmentID: attachmentID) {
            attachmentImageCache[attachmentID] = diskData
            return diskData
        }
        return nil
    }

    public func isAttachmentImageKnownMissing(attachmentID: String) -> Bool {
        missingAttachmentImageIDs.contains(attachmentID)
    }

    public func loadAttachmentImageData(attachmentID: String) async -> Data? {
        if let cached = cachedAttachmentImageData(attachmentID: attachmentID) {
            return cached
        }
        if missingAttachmentImageIDs.contains(attachmentID) {
            return nil
        }
        do {
            let data = try await api.downloadStreamAttachment(attachmentID: attachmentID)
            guard !data.isEmpty else {
                missingAttachmentImageIDs.insert(attachmentID)
                return nil
            }
            storeAttachmentImageInCache(attachmentID: attachmentID, data: data)
            return data
        } catch let NomiAPIError.serverError(statusCode, _) where statusCode == 404 {
            missingAttachmentImageIDs.insert(attachmentID)
            return nil
        } catch {
            return nil
        }
    }

    public func exportAttachmentImageToTempFile(attachment: MessageAttachmentSummary, data: Data) -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("nomi-attachment-previews", isDirectory: true)
            .appendingPathComponent(attachment.id, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let safeFilename = attachment.filename.isEmpty ? "image-\(attachment.id).jpg" : attachment.filename
            let fileURL = dir.appendingPathComponent(safeFilename)
            try data.write(to: fileURL, options: .atomic)
            return fileURL
        } catch {
            return nil
        }
    }

    private func attachmentImageCacheDirectory() -> URL? {
        guard let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = cachesDir.appendingPathComponent("nomi-attachment-images", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func readAttachmentImageFromDisk(attachmentID: String) -> Data? {
        guard let dir = attachmentImageCacheDirectory() else { return nil }
        let fileURL = dir.appendingPathComponent(attachmentID)
        return try? Data(contentsOf: fileURL)
    }

    private func storeAttachmentImageInCache(attachmentID: String, data: Data) {
        attachmentImageCache[attachmentID] = data
        attachmentCacheOrder.removeAll { $0 == attachmentID }
        attachmentCacheOrder.append(attachmentID)
        // Cap in-memory image cache at 60 items to prevent iOS jetsam OOM
        while attachmentCacheOrder.count > 60 {
            let evicted = attachmentCacheOrder.removeFirst()
            attachmentImageCache.removeValue(forKey: evicted)
        }
        missingAttachmentImageIDs.remove(attachmentID)
        if let dir = attachmentImageCacheDirectory() {
            let fileURL = dir.appendingPathComponent(attachmentID)
            Task.detached(priority: .utility) {
                try? data.write(to: fileURL, options: .atomic)
            }
        }
    }

    private func clearAttachmentImageDiskCache() {
        if let cachesDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
            let dir = cachesDir.appendingPathComponent("nomi-attachment-images", isDirectory: true)
            Task.detached(priority: .utility) {
                try? FileManager.default.removeItem(at: dir)
            }
        }
    }

    // MARK: - VOD Sources, Search & Watch History

    public var enabledVodSourceCount: Int {
        vodSources.filter { $0.isEnabled }.count
    }

    public func refreshVodSources() async {
        do {
            let state = try await api.fetchVodSources()
            vodSources = state.sources
        } catch {
            // Keep existing cached sources on transient error
        }
    }

    @discardableResult
    public func addVodSource(name: String, baseURL: String) async throws -> VodSourceConfig {
        let created = try await api.createVodSource(name: name, baseURL: baseURL, isEnabled: true)
        vodSources.append(created)
        showToast("已添加 VOD 源「\(created.name)」")
        return created
    }

    public func toggleVodSource(_ source: VodSourceConfig, isEnabled: Bool) async {
        if let idx = vodSources.firstIndex(where: { $0.id == source.id }) {
            vodSources[idx].isEnabled = isEnabled
        }
        do {
            let updated = try await api.updateVodSource(id: source.id, isEnabled: isEnabled)
            if let idx = vodSources.firstIndex(where: { $0.id == updated.id }) {
                vodSources[idx] = updated
            }
        } catch {
            if let idx = vodSources.firstIndex(where: { $0.id == source.id }) {
                vodSources[idx].isEnabled = !isEnabled
            }
            errorBanner = error.localizedDescription
        }
    }

    public func deleteVodSource(_ source: VodSourceConfig) async {
        do {
            try await api.deleteVodSource(id: source.id)
            vodSources.removeAll { $0.id == source.id }
            showToast("已移除 VOD 源「\(source.name)」")
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func testVodSource(baseURL: String, sourceID: String? = nil) async throws -> VodSourceTestResult {
        let res = try await api.testVodSource(baseURL: baseURL, sourceID: sourceID)
        if sourceID != nil {
            await refreshVodSources()
        }
        return res
    }

    public func searchVod(query: String, sourceID: String? = nil, limit: Int = 20) async throws -> VodSearchResult {
        try await api.searchVod(query: query, sourceID: sourceID, limit: limit)
    }

    public func fetchVodDetail(sourceID: String, vodID: String) async throws -> VodMediaCard {
        try await api.fetchVodDetail(sourceID: sourceID, vodID: vodID).item
    }

    public func refreshVodHistory() async {
        if let list = try? await api.fetchVodHistory(limit: 30) {
            vodWatchHistory = list
        }
    }

    public func saveVodProgress(_ payload: VodWatchHistoryUpsertPayload) async {
        if let saved = try? await api.saveVodHistory(payload) {
            vodWatchHistory.removeAll { $0.sourceID == saved.sourceID && $0.vodID == saved.vodID }
            vodWatchHistory.insert(saved, at: 0)
        }
    }

    public func deleteVodHistory(_ item: VodWatchHistoryItem) async {
        do {
            try await api.deleteVodHistory(id: item.id)
            vodWatchHistory.removeAll { $0.id == item.id }
        } catch {
            errorBanner = error.localizedDescription
        }
    }

    public func vodProxyM3U8RequestInfo(
        for originalURL: String,
        stripAds: Bool = true
    ) async -> (url: URL, headers: [String: String])? {
        await api.vodProxyM3U8RequestInfo(for: originalURL, stripAds: stripAds)
    }
}
