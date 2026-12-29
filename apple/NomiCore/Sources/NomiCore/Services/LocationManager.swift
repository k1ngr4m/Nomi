import Foundation
#if canImport(CoreLocation)
import CoreLocation
#endif
#if canImport(UIKit)
import UIKit
#endif

public enum LocationServiceError: LocalizedError, Sendable {
    case unavailable
    case permissionDenied
    case timeout
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable:
            return "当前设备不支持定位服务。"
        case .permissionDenied:
            return "未获得定位权限，请在系统设置中允许 Nomi 访问位置信息。"
        case .timeout:
            return "获取当前位置超时，请确认已开启定位服务后重试。"
        case let .failed(msg):
            return "定位失败：\(msg)"
        }
    }
}

@MainActor
public final class LocationManager: NSObject {
    #if canImport(CoreLocation)
    private let manager = CLLocationManager()
    private var authWaiters: [CheckedContinuation<CLAuthorizationStatus, Never>] = []
    private var locationWaiters: [CheckedContinuation<CLLocation, Error>] = []
    private var locationTimeoutTask: Task<Void, Never>?
    private var isMonitoringSignificantChanges = false
    private var onSignificantLocation: (@Sendable (LocationUpdateDraft) async -> Void)?
    #endif

    public override init() {
        super.init()
        #if canImport(CoreLocation)
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
        #endif
    }

    public var authorizationState: LocationAuthorizationState {
        #if canImport(CoreLocation)
        return Self.mapStatus(manager.authorizationStatus)
        #else
        return .restricted
        #endif
    }

    public var isAlwaysAuthorized: Bool {
        #if canImport(CoreLocation)
        #if os(iOS) || os(visionOS)
        return manager.authorizationStatus == .authorizedAlways
        #else
        return manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorized
        #endif
        #else
        return false
        #endif
    }

    @discardableResult
    public func requestAlwaysAuthorizationIfNeeded() async -> LocationAuthorizationState {
        #if canImport(CoreLocation)
        var status = manager.authorizationStatus
        #if os(iOS) || os(visionOS)
        if status == .notDetermined {
            status = await requestWhenInUseAuthorization()
        }
        if status == .authorizedWhenInUse {
            manager.requestAlwaysAuthorization()
        }
        #else
        if status == .notDetermined {
            status = await requestAlwaysAuthorizationAsync()
        }
        #endif
        let updated = manager.authorizationStatus
        if Self.canMonitorBackgroundLocation(updated), onSignificantLocation != nil {
            activateSignificantLocationMonitoringIfPossible()
        }
        return Self.mapStatus(updated)
        #else
        return .restricted
        #endif
    }

    public func startBackgroundMonitoring(
        onSignificantLocation: @escaping @Sendable (LocationUpdateDraft) async -> Void
    ) {
        #if canImport(CoreLocation)
        self.onSignificantLocation = onSignificantLocation
        activateSignificantLocationMonitoringIfPossible()
        #endif
    }

    public func stopBackgroundMonitoring() {
        #if canImport(CoreLocation)
        onSignificantLocation = nil
        if isMonitoringSignificantChanges {
            manager.stopMonitoringSignificantLocationChanges()
            isMonitoringSignificantChanges = false
        }
        #if os(iOS)
        manager.allowsBackgroundLocationUpdates = false
        #endif
        #endif
    }

    public func fetchCurrentLocation(
        requestPermissionIfNeeded: Bool,
        timeoutSeconds: UInt64 = 12,
        source: String = "apple_app"
    ) async throws -> LocationUpdateDraft {
        #if canImport(CoreLocation)
        var status = manager.authorizationStatus
        if status == .notDetermined {
            guard requestPermissionIfNeeded else {
                throw LocationServiceError.permissionDenied
            }
            #if os(iOS) || os(visionOS)
            status = await requestWhenInUseAuthorization()
            if status == .authorizedWhenInUse {
                manager.requestAlwaysAuthorization()
            }
            #else
            status = await requestAlwaysAuthorizationAsync()
            #endif
        } else if requestPermissionIfNeeded {
            #if os(iOS) || os(visionOS)
            if status == .authorizedWhenInUse {
                manager.requestAlwaysAuthorization()
            }
            #endif
        }

        guard Self.isAuthorized(status) else {
            throw LocationServiceError.permissionDenied
        }

        let location = try await requestSingleLocation(timeoutSeconds: timeoutSeconds)
        return await buildDraft(from: location, source: source)
        #else
        throw LocationServiceError.unavailable
        #endif
    }

    #if canImport(CoreLocation)
    private func buildDraft(from location: CLLocation, source: String) async -> LocationUpdateDraft {
        let placemark = await reverseGeocode(location)

        let country = placemark?.country ?? ""
        let adminArea = placemark?.administrativeArea ?? ""
        let locality = placemark?.locality ?? placemark?.subAdministrativeArea ?? ""
        let subLocality = placemark?.subLocality ?? ""
        let thoroughfare = placemark?.thoroughfare ?? ""
        let subThoroughfare = placemark?.subThoroughfare ?? ""
        let placeName = placemark?.name ?? ""

        var addressParts: [String] = []
        for piece in [country, adminArea, locality, subLocality, thoroughfare, subThoroughfare] {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty && !addressParts.contains(trimmed) {
                addressParts.append(trimmed)
            }
        }
        let formattedAddress = addressParts.joined()

        let accuracy = location.horizontalAccuracy >= 0 ? location.horizontalAccuracy : nil
        let altitude = location.verticalAccuracy >= 0 ? location.altitude : nil

        return LocationUpdateDraft(
            latitude: location.coordinate.latitude,
            longitude: location.coordinate.longitude,
            horizontalAccuracy: accuracy,
            altitude: altitude,
            placeName: placeName,
            locality: locality,
            administrativeArea: adminArea,
            country: country,
            formattedAddress: formattedAddress,
            deviceName: Self.currentDeviceName(),
            source: source,
            recordedAt: location.timestamp
        )
    }

    private func activateSignificantLocationMonitoringIfPossible() {
        guard !isMonitoringSignificantChanges else { return }
        guard CLLocationManager.significantLocationChangeMonitoringAvailable() else { return }
        guard Self.canMonitorBackgroundLocation(manager.authorizationStatus) else { return }
        #if os(iOS)
        manager.allowsBackgroundLocationUpdates = true
        manager.pausesLocationUpdatesAutomatically = true
        #endif
        manager.startMonitoringSignificantLocationChanges()
        isMonitoringSignificantChanges = true
    }

    private func requestWhenInUseAuthorization() async -> CLAuthorizationStatus {
        await withCheckedContinuation { continuation in
            let shouldTrigger = self.authWaiters.isEmpty
            self.authWaiters.append(continuation)
            if shouldTrigger {
                self.manager.requestWhenInUseAuthorization()
            }
        }
    }

    private func requestAlwaysAuthorizationAsync() async -> CLAuthorizationStatus {
        await withCheckedContinuation { continuation in
            let shouldTrigger = self.authWaiters.isEmpty
            self.authWaiters.append(continuation)
            if shouldTrigger {
                self.manager.requestAlwaysAuthorization()
            }
        }
    }

    private func requestSingleLocation(timeoutSeconds: UInt64) async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            let shouldStart = self.locationWaiters.isEmpty
            self.locationWaiters.append(continuation)
            if shouldStart {
                self.manager.requestLocation()
                self.locationTimeoutTask?.cancel()
                self.locationTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled, let self, !self.locationWaiters.isEmpty else { return }
                    let pending = self.locationWaiters
                    self.locationWaiters.removeAll()
                    self.locationTimeoutTask = nil
                    self.manager.stopUpdatingLocation()
                    for waiter in pending {
                        waiter.resume(throwing: LocationServiceError.timeout)
                    }
                }
            }
        }
    }

    private func reverseGeocode(_ location: CLLocation) async -> CLPlacemark? {
        do {
            let placemarks = try await CLGeocoder().reverseGeocodeLocation(location)
            return placemarks.first
        } catch {
            return nil
        }
    }

    private static func isAuthorized(_ status: CLAuthorizationStatus) -> Bool {
        #if os(iOS) || os(visionOS)
        return status == .authorizedWhenInUse || status == .authorizedAlways
        #else
        return status == .authorizedAlways || status == .authorized
        #endif
    }

    private static func canMonitorBackgroundLocation(_ status: CLAuthorizationStatus) -> Bool {
        #if os(iOS) || os(visionOS)
        return status == .authorizedAlways
        #else
        return status == .authorizedAlways || status == .authorized
        #endif
    }

    private static func mapStatus(_ status: CLAuthorizationStatus) -> LocationAuthorizationState {
        if isAuthorized(status) {
            return .authorized
        }
        switch status {
        case .notDetermined:
            return .notDetermined
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        default:
            return .notDetermined
        }
    }

    private static func currentDeviceName() -> String {
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        let raw = ProcessInfo.processInfo.hostName
            .replacingOccurrences(of: ".local", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? "Mac" : raw
        #endif
    }
    #endif
}

#if canImport(CoreLocation)
extension LocationManager: CLLocationManagerDelegate {
    public nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            if status != .notDetermined, !self.authWaiters.isEmpty {
                let waiters = self.authWaiters
                self.authWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume(returning: status)
                }
            }
            if Self.canMonitorBackgroundLocation(status), self.onSignificantLocation != nil {
                self.activateSignificantLocationMonitoringIfPossible()
            } else if !Self.canMonitorBackgroundLocation(status), self.isMonitoringSignificantChanges {
                self.manager.stopMonitoringSignificantLocationChanges()
                self.isMonitoringSignificantChanges = false
                #if os(iOS)
                self.manager.allowsBackgroundLocationUpdates = false
                #endif
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if !self.locationWaiters.isEmpty {
                self.locationTimeoutTask?.cancel()
                self.locationTimeoutTask = nil
                let waiters = self.locationWaiters
                self.locationWaiters.removeAll()
                for waiter in waiters {
                    waiter.resume(returning: latest)
                }
                return
            }
            guard self.isMonitoringSignificantChanges, let handler = self.onSignificantLocation else {
                return
            }
            let draft = await self.buildDraft(from: latest, source: "apple_app_background")
            await handler(draft)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, !self.locationWaiters.isEmpty else { return }
            self.locationTimeoutTask?.cancel()
            self.locationTimeoutTask = nil
            let waiters = self.locationWaiters
            self.locationWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(throwing: LocationServiceError.failed(error.localizedDescription))
            }
        }
    }
}
#endif
