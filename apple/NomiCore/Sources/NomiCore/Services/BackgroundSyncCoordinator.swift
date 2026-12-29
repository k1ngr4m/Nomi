import Foundation
#if os(iOS)
import BackgroundTasks
import UIKit
#endif

public enum BackgroundSyncTrigger: String, Sendable {
    case healthDelivery = "health_delivery"
    case healthImmediateDelivery = "health_immediate_delivery"
    case significantLocation = "significant_location"
    case eventStoreChanged = "event_store_changed"
    case photoLibraryChanged = "photo_library_changed"
    case bgAppRefresh = "bg_app_refresh"
    case macPeriodic = "mac_periodic"
}

public struct BackgroundSyncPolicy: Sendable, Equatable {
    public let healthCooldown: TimeInterval
    public let healthImmediateCooldown: TimeInterval
    public let locationEventCooldown: TimeInterval
    public let locationPeriodicCooldown: TimeInterval
    public let calendarEventCooldown: TimeInterval
    public let calendarPeriodicCooldown: TimeInterval
    public let photosEventCooldown: TimeInterval
    public let photosPeriodicCooldown: TimeInterval
    public let bgRefreshEarliestInterval: TimeInterval
    public let macPeriodicInterval: TimeInterval

    public init(
        healthCooldown: TimeInterval = 15 * 60,
        healthImmediateCooldown: TimeInterval = 2 * 60,
        locationEventCooldown: TimeInterval = 3 * 60,
        locationPeriodicCooldown: TimeInterval = 30 * 60,
        calendarEventCooldown: TimeInterval = 60,
        calendarPeriodicCooldown: TimeInterval = 30 * 60,
        photosEventCooldown: TimeInterval = 5 * 60,
        photosPeriodicCooldown: TimeInterval = 60 * 60,
        bgRefreshEarliestInterval: TimeInterval = 30 * 60,
        macPeriodicInterval: TimeInterval = 30 * 60
    ) {
        self.healthCooldown = healthCooldown
        self.healthImmediateCooldown = healthImmediateCooldown
        self.locationEventCooldown = locationEventCooldown
        self.locationPeriodicCooldown = locationPeriodicCooldown
        self.calendarEventCooldown = calendarEventCooldown
        self.calendarPeriodicCooldown = calendarPeriodicCooldown
        self.photosEventCooldown = photosEventCooldown
        self.photosPeriodicCooldown = photosPeriodicCooldown
        self.bgRefreshEarliestInterval = bgRefreshEarliestInterval
        self.macPeriodicInterval = macPeriodicInterval
    }

    public func minInterval(for key: DevicePermissionKey, trigger: BackgroundSyncTrigger) -> TimeInterval {
        switch key {
        case .appleHealth:
            return trigger == .healthImmediateDelivery ? healthImmediateCooldown : healthCooldown
        case .location:
            return trigger == .significantLocation ? locationEventCooldown : locationPeriodicCooldown
        case .calendar, .reminders:
            return trigger == .eventStoreChanged ? calendarEventCooldown : calendarPeriodicCooldown
        case .photos:
            return trigger == .photoLibraryChanged ? photosEventCooldown : photosPeriodicCooldown
        }
    }

    public func shouldSync(
        key: DevicePermissionKey,
        trigger: BackgroundSyncTrigger,
        lastUploadedAt: Date?,
        now: Date = Date()
    ) -> Bool {
        guard let lastUploadedAt else { return true }
        return now.timeIntervalSince(lastUploadedAt) >= minInterval(for: key, trigger: trigger)
    }
}

public struct BackgroundSyncCallbacks: Sendable {
    public var onHealthSynced: (@MainActor @Sendable (AppleHealthState) -> Void)?
    public var onLocationSynced: (@MainActor @Sendable (LocationSnapshot) -> Void)?
    public var onCalendarSynced: (@MainActor @Sendable ([SyncedEventPayload]) -> Void)?
    public var onPhotosSynced: (@MainActor @Sendable (PhotosState) -> Void)?

    public init(
        onHealthSynced: (@MainActor @Sendable (AppleHealthState) -> Void)? = nil,
        onLocationSynced: (@MainActor @Sendable (LocationSnapshot) -> Void)? = nil,
        onCalendarSynced: (@MainActor @Sendable ([SyncedEventPayload]) -> Void)? = nil,
        onPhotosSynced: (@MainActor @Sendable (PhotosState) -> Void)? = nil
    ) {
        self.onHealthSynced = onHealthSynced
        self.onLocationSynced = onLocationSynced
        self.onCalendarSynced = onCalendarSynced
        self.onPhotosSynced = onPhotosSynced
    }
}

/// Coordinates background delivery, change observers, iOS BGAppRefreshTask,
/// and macOS periodic silent sync for HealthKit, Location, Calendar/Reminders, and Photos.
/// Works independently of SwiftUI view lifecycle so cold background launches can sync safely.
@MainActor
public final class BackgroundSyncCoordinator {
    public static let shared = BackgroundSyncCoordinator()
    public static let backgroundRefreshTaskIdentifier = "com.kingram.nomi.assistant.background-sync"

    public let healthKit: HealthKitManager
    public let eventKit: EventKitManager
    public let locationManager: LocationManager
    public let photoLibrary: PhotoLibraryManager
    private let sessionStore: AuthSessionStore
    private let deviceIdentityStore: DeviceIdentityStore
    private let policy: BackgroundSyncPolicy

    private var callbacks = BackgroundSyncCallbacks()
    private var hasRegisteredBGTasks = false
    private var isSyncingHealth = false
    private var isSyncingLocation = false
    private var isSyncingCalendar = false
    private var isSyncingPhotos = false
    private var eventKitDebounceTask: Task<Void, Never>?
    private var photosDebounceTask: Task<Void, Never>?
    private var macPeriodicTask: Task<Void, Never>?
    private var cachedAPIClient: NomiAPIClient?
    private var cachedAPIToken: String = ""
    private var healthBackgroundDeliveryActive = false

    public init(
        sessionStore: AuthSessionStore = AuthSessionStore(),
        deviceIdentityStore: DeviceIdentityStore = DeviceIdentityStore(),
        healthKit: HealthKitManager = HealthKitManager(),
        eventKit: EventKitManager = EventKitManager(),
        locationManager: LocationManager = LocationManager(),
        photoLibrary: PhotoLibraryManager = PhotoLibraryManager(),
        policy: BackgroundSyncPolicy = BackgroundSyncPolicy()
    ) {
        self.sessionStore = sessionStore
        self.deviceIdentityStore = deviceIdentityStore
        self.healthKit = healthKit
        self.eventKit = eventKit
        self.locationManager = locationManager
        self.photoLibrary = photoLibrary
        self.policy = policy
    }

    public func attachCallbacks(_ callbacks: BackgroundSyncCallbacks) {
        self.callbacks = callbacks
    }

    /// Must be called synchronously during iOS `application(_:didFinishLaunchingWithOptions:)`.
    public func registerBackgroundTasks() {
        #if os(iOS)
        guard !hasRegisteredBGTasks else { return }
        hasRegisteredBGTasks = true
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.backgroundRefreshTaskIdentifier,
            using: nil
        ) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Task { @MainActor in
                BackgroundSyncCoordinator.shared.handleBackgroundRefreshTask(refreshTask)
            }
        }
        #endif
    }

    public func scheduleNextBackgroundRefresh() {
        #if os(iOS)
        guard hasValidSession() else { return }
        let request = BGAppRefreshTaskRequest(identifier: Self.backgroundRefreshTaskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: policy.bgRefreshEarliestInterval)
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // Ignored on simulator or when Background App Refresh is disabled in Settings.
        }
        #endif
    }

    public func configureAndStartObservers() {
        guard hasValidSession() else {
            stopAllObserversAndTasks()
            return
        }

        // 1. HealthKit Background Delivery (iOS only)
        if healthKit.isAvailable
            && deviceIdentityStore.isLocalSharingEnabled(.appleHealth)
            && deviceIdentityStore.isIntegrationEnabled(.appleHealth) {
            healthBackgroundDeliveryActive = true
            let manager = healthKit
            Task { [weak self] in
                await manager.startBackgroundDelivery { [weak self] _, isImmediate in
                    guard let self else { return }
                    await self.syncAppleHealthSilently(
                        trigger: isImmediate ? .healthImmediateDelivery : .healthDelivery
                    )
                }
            }
        } else if healthBackgroundDeliveryActive {
            healthBackgroundDeliveryActive = false
            let manager = healthKit
            Task {
                await manager.stopBackgroundDelivery()
            }
        }

        // 2. Significant Location Changes (iOS Always / macOS authorized)
        if deviceIdentityStore.isLocalSharingEnabled(.location) {
            locationManager.startBackgroundMonitoring { [weak self] draft in
                guard let self else { return }
                await self.uploadLocationDraftSilently(draft, trigger: .significantLocation)
            }
        } else {
            locationManager.stopBackgroundMonitoring()
        }

        // 3. Calendar & Reminders Change Observer (iOS + macOS)
        if deviceIdentityStore.isLocalSharingEnabled(.calendar)
            || deviceIdentityStore.isLocalSharingEnabled(.reminders) {
            let manager = eventKit
            Task { [weak self] in
                await manager.startChangeObserver { [weak self] in
                    guard let self else { return }
                    await self.scheduleDebouncedEventKitSync()
                }
            }
        } else {
            let manager = eventKit
            Task {
                await manager.stopChangeObserver()
            }
        }

        // 4. Photo Library Change Observer (iOS only)
        if photoLibrary.isAvailable
            && deviceIdentityStore.isLocalSharingEnabled(.photos)
            && deviceIdentityStore.isIntegrationEnabled(.photos)
            && photoLibrary.currentAuthorizationState().isConnected {
            let manager = photoLibrary
            Task { [weak self] in
                await manager.startChangeObserver { [weak self] in
                    guard let self else { return }
                    await self.scheduleDebouncedPhotosSync()
                }
            }
        } else {
            let manager = photoLibrary
            Task {
                await manager.stopChangeObserver()
            }
        }

        #if os(macOS)
        startMacPeriodicLoopIfNeeded()
        #else
        scheduleNextBackgroundRefresh()
        #endif
    }

    public func handleAppEnteredBackground() {
        guard hasValidSession() else { return }
        #if os(iOS)
        configureAndStartObservers()
        scheduleNextBackgroundRefresh()
        #elseif os(macOS)
        configureAndStartObservers()
        #endif
    }

    public func stopAllObserversAndTasks() {
        eventKitDebounceTask?.cancel()
        eventKitDebounceTask = nil
        photosDebounceTask?.cancel()
        photosDebounceTask = nil
        macPeriodicTask?.cancel()
        macPeriodicTask = nil

        locationManager.stopBackgroundMonitoring()
        Task {
            await healthKit.stopBackgroundDelivery()
            await eventKit.stopChangeObserver()
            await photoLibrary.stopChangeObserver()
        }

        #if os(iOS)
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundRefreshTaskIdentifier)
        #endif
    }

    // MARK: - iOS BGAppRefreshTask Execution

    #if os(iOS)
    private final class BGTaskCompletionGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var completed = false
        private let task: BGAppRefreshTask

        init(task: BGAppRefreshTask) {
            self.task = task
        }

        func complete(success: Bool) {
            lock.lock()
            let shouldComplete = !completed
            completed = true
            lock.unlock()
            if shouldComplete {
                task.setTaskCompleted(success: success)
            }
        }
    }

    private func handleBackgroundRefreshTask(_ task: BGAppRefreshTask) {
        scheduleNextBackgroundRefresh()
        let completionGuard = BGTaskCompletionGuard(task: task)

        let workTask = Task { @MainActor [weak self] in
            guard let self else { return false }
            return await self.performBackgroundRefresh(trigger: .bgAppRefresh)
        }

        task.expirationHandler = {
            workTask.cancel()
            completionGuard.complete(success: false)
        }

        Task {
            let success = await workTask.value
            completionGuard.complete(success: success && !workTask.isCancelled)
        }
    }
    #endif

    // MARK: - macOS Periodic Silent Sync Loop

    #if os(macOS)
    private func startMacPeriodicLoopIfNeeded() {
        if let existing = macPeriodicTask, !existing.isCancelled {
            return
        }
        let intervalSeconds = max(60, Int(policy.macPeriodicInterval))
        macPeriodicTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(intervalSeconds))
                guard !Task.isCancelled, let self, self.hasValidSession() else { break }
                _ = await self.performBackgroundRefresh(trigger: .macPeriodic)
            }
        }
    }
    #endif

    // MARK: - Unified Background Refresh

    @discardableResult
    public func performBackgroundRefresh(trigger: BackgroundSyncTrigger) async -> Bool {
        guard hasValidSession(), !Task.isCancelled else { return false }

        var anySucceeded = false

        #if os(iOS)
        if !Task.isCancelled, await syncAppleHealthSilently(trigger: trigger) {
            anySucceeded = true
        }
        if !Task.isCancelled, await syncPhotosSilently(trigger: trigger) {
            anySucceeded = true
        }
        #endif

        if !Task.isCancelled, await syncCalendarAndRemindersSilently(trigger: trigger) {
            anySucceeded = true
        }
        if !Task.isCancelled, await syncLocationSilently(trigger: trigger) {
            anySucceeded = true
        }

        if anySucceeded && !Task.isCancelled {
            await sendSilentHeartbeat()
        }
        return !Task.isCancelled
    }

    // MARK: - Debounced Observers

    private func scheduleDebouncedEventKitSync() {
        eventKitDebounceTask?.cancel()
        eventKitDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            if await self.syncCalendarAndRemindersSilently(trigger: .eventStoreChanged) {
                await self.sendSilentHeartbeat()
            }
        }
    }

    private func scheduleDebouncedPhotosSync() {
        photosDebounceTask?.cancel()
        photosDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            if await self.syncPhotosSilently(trigger: .photoLibraryChanged) {
                await self.sendSilentHeartbeat()
            }
        }
    }

    // MARK: - Individual Silent Sync Routines

    @discardableResult
    public func syncAppleHealthSilently(trigger: BackgroundSyncTrigger) async -> Bool {
        #if os(iOS)
        guard !isSyncingHealth else { return false }
        guard hasValidSession(),
              healthKit.isAvailable,
              deviceIdentityStore.isLocalSharingEnabled(.appleHealth),
              deviceIdentityStore.isIntegrationEnabled(.appleHealth) else {
            return false
        }
        guard policy.shouldSync(
            key: .appleHealth,
            trigger: trigger,
            lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .appleHealth)
        ) else {
            return false
        }
        guard UIApplication.shared.isProtectedDataAvailable else {
            return false
        }
        guard let api = makeAuthenticatedClient() else { return false }

        isSyncingHealth = true
        defer { isSyncingHealth = false }

        let profile = deviceIdentityStore.currentProfile()
        let devName = profile.modelName.isEmpty ? profile.deviceName : profile.modelName

        do {
            let draft = try await healthKit.fetchHealthSnapshot(days: 30, deviceName: devName)
            let synced = try await api.syncAppleHealth(draft)
            deviceIdentityStore.recordUpload(for: .appleHealth, at: synced.syncedAt ?? Date())
            callbacks.onHealthSynced?(synced)
            return true
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    @discardableResult
    public func syncLocationSilently(trigger: BackgroundSyncTrigger) async -> Bool {
        guard !isSyncingLocation else { return false }
        guard hasValidSession(),
              deviceIdentityStore.isLocalSharingEnabled(.location) else {
            return false
        }
        #if os(iOS)
        guard locationManager.isAlwaysAuthorized else { return false }
        #else
        guard locationManager.authorizationState == .authorized else { return false }
        #endif
        guard policy.shouldSync(
            key: .location,
            trigger: trigger,
            lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .location)
        ) else {
            return false
        }
        guard let api = makeAuthenticatedClient() else { return false }

        isSyncingLocation = true
        defer { isSyncingLocation = false }

        do {
            let draft = try await locationManager.fetchCurrentLocation(
                requestPermissionIfNeeded: false,
                timeoutSeconds: 8,
                source: "apple_app_background"
            )
            let saved = try await api.updateLocation(draft)
            deviceIdentityStore.recordUpload(for: .location, at: saved.recordedAt)
            callbacks.onLocationSynced?(saved)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func uploadLocationDraftSilently(
        _ draft: LocationUpdateDraft,
        trigger: BackgroundSyncTrigger
    ) async -> Bool {
        guard !isSyncingLocation else { return false }
        guard hasValidSession(),
              deviceIdentityStore.isLocalSharingEnabled(.location) else {
            return false
        }
        guard policy.shouldSync(
            key: .location,
            trigger: trigger,
            lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .location)
        ) else {
            return false
        }
        guard let api = makeAuthenticatedClient() else { return false }

        isSyncingLocation = true
        defer { isSyncingLocation = false }

        do {
            let saved = try await api.updateLocation(draft)
            deviceIdentityStore.recordUpload(for: .location, at: saved.recordedAt)
            callbacks.onLocationSynced?(saved)
            await sendSilentHeartbeat()
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func syncCalendarAndRemindersSilently(trigger: BackgroundSyncTrigger) async -> Bool {
        guard !isSyncingCalendar else { return false }
        guard hasValidSession() else { return false }

        let ekAuth = await eventKit.authorizationStates()
        let includeCalendar = deviceIdentityStore.isLocalSharingEnabled(.calendar) && ekAuth.calendar.isAuthorized
        let includeReminders = deviceIdentityStore.isLocalSharingEnabled(.reminders) && ekAuth.reminders.isAuthorized
        guard includeCalendar || includeReminders else { return false }

        let calendarDue = includeCalendar && policy.shouldSync(
            key: .calendar,
            trigger: trigger,
            lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .calendar)
        )
        let remindersDue = includeReminders && policy.shouldSync(
            key: .reminders,
            trigger: trigger,
            lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .reminders)
        )
        guard calendarDue || remindersDue else { return false }
        guard let api = makeAuthenticatedClient() else { return false }

        isSyncingCalendar = true
        defer { isSyncingCalendar = false }

        let profile = deviceIdentityStore.currentProfile()
        let devName = profile.modelName.isEmpty ? profile.deviceName : profile.modelName
        let snapshot = await eventKit.fetchRichCalendarSnapshot(
            pastDays: 90,
            futureDays: 14,
            includeCalendar: includeCalendar,
            includeReminders: includeReminders,
            deviceName: devName
        )

        do {
            _ = try await api.syncCalendarEvents(
                snapshot.events,
                replaceMissing: includeCalendar && includeReminders,
                metadata: snapshot.metadata
            )
            let now = Date()
            if includeCalendar {
                deviceIdentityStore.recordUpload(for: .calendar, at: now)
            }
            if includeReminders {
                deviceIdentityStore.recordUpload(for: .reminders, at: now)
            }
            callbacks.onCalendarSynced?(snapshot.upcoming)
            return true
        } catch {
            return false
        }
    }

    @discardableResult
    public func syncPhotosSilently(trigger: BackgroundSyncTrigger) async -> Bool {
        #if os(iOS)
        guard !isSyncingPhotos else { return false }
        guard hasValidSession(),
              photoLibrary.isAvailable,
              deviceIdentityStore.isLocalSharingEnabled(.photos),
              deviceIdentityStore.isIntegrationEnabled(.photos),
              photoLibrary.currentAuthorizationState().isConnected else {
            return false
        }
        guard policy.shouldSync(
            key: .photos,
            trigger: trigger,
            lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .photos)
        ) else {
            return false
        }
        guard UIApplication.shared.isProtectedDataAvailable else {
            return false
        }
        guard let api = makeAuthenticatedClient() else { return false }

        isSyncingPhotos = true
        defer { isSyncingPhotos = false }

        let profile = deviceIdentityStore.currentProfile()
        do {
            let draft = try await photoLibrary.fetchLibrarySnapshot(
                deviceID: profile.deviceID,
                deviceName: profile.deviceName,
                osVersion: profile.osVersion
            )
            let synced = try await api.syncPhotosSummary(draft)
            deviceIdentityStore.recordUpload(for: .photos, at: synced.syncedAt ?? Date())
            callbacks.onPhotosSynced?(synced)
            return true
        } catch {
            return false
        }
        #else
        return false
        #endif
    }

    // MARK: - Helpers

    private func hasValidSession() -> Bool {
        guard let token = sessionStore.loadToken(), !token.isEmpty else { return false }
        return true
    }

    private func makeAuthenticatedClient() -> NomiAPIClient? {
        guard let token = sessionStore.loadToken(), !token.isEmpty else {
            if let existing = cachedAPIClient {
                cachedAPIClient = nil
                cachedAPIToken = ""
                Task { await existing.invalidate() }
            }
            return nil
        }
        if let existing = cachedAPIClient {
            if cachedAPIToken != token {
                cachedAPIToken = token
                Task {
                    await existing.updateCredentials(baseURL: NomiServerDefaults.serverURL, accessToken: token)
                }
            }
            return existing
        }
        let client = NomiAPIClient(baseURL: NomiServerDefaults.serverURL, accessToken: token)
        cachedAPIClient = client
        cachedAPIToken = token
        return client
    }

    private func sendSilentHeartbeat() async {
        guard let api = makeAuthenticatedClient() else { return }
        let profile = deviceIdentityStore.currentProfile()
        let ekAuth = await eventKit.authorizationStates()
        let locationStatus: DeviceSystemAuthStatus = {
            switch locationManager.authorizationState {
            case .authorized: return .authorized
            case .denied: return .denied
            case .restricted: return .restricted
            case .notDetermined: return .notDetermined
            }
        }()

        var reports: [DevicePermissionReport] = [
            DevicePermissionReport(
                key: .location,
                systemStatus: locationStatus,
                lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .location)
            ),
        ]

        if profile.deviceType == .iphone {
            let healthEnabled = deviceIdentityStore.isIntegrationEnabled(.appleHealth)
            let healthStatus = await healthKit.readAuthorizationStatus(
                hasSyncedData: deviceIdentityStore.lastUploadDate(for: .appleHealth) != nil,
                isEnabled: healthEnabled
            )
            reports.append(
                DevicePermissionReport(
                    key: .appleHealth,
                    systemStatus: healthStatus,
                    lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .appleHealth)
                )
            )
            reports.append(
                DevicePermissionReport(
                    key: .photos,
                    systemStatus: photoLibrary.currentAuthorizationState().toDeviceSystemAuthStatus,
                    lastUploadedAt: deviceIdentityStore.lastUploadDate(for: .photos)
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

        let payload = DeviceHeartbeatPayload(profile: profile, permissions: reports)
        _ = try? await api.sendDeviceHeartbeat(payload)
    }
}
