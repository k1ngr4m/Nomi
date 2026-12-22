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
    private var authContinuation: CheckedContinuation<CLAuthorizationStatus, Never>?
    private var locationContinuation: CheckedContinuation<CLLocation, Error>?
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

    public func fetchCurrentLocation(
        requestPermissionIfNeeded: Bool,
        timeoutSeconds: UInt64 = 12
    ) async throws -> LocationUpdateDraft {
        #if canImport(CoreLocation)
        var status = manager.authorizationStatus
        if status == .notDetermined {
            guard requestPermissionIfNeeded else {
                throw LocationServiceError.permissionDenied
            }
            status = await requestAuthorization()
        }

        guard Self.isAuthorized(status) else {
            throw LocationServiceError.permissionDenied
        }

        let location = try await requestSingleLocation(timeoutSeconds: timeoutSeconds)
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
            source: "apple_app",
            recordedAt: location.timestamp
        )
        #else
        throw LocationServiceError.unavailable
        #endif
    }

    #if canImport(CoreLocation)
    private func requestAuthorization() async -> CLAuthorizationStatus {
        await withCheckedContinuation { continuation in
            self.authContinuation = continuation
            self.manager.requestWhenInUseAuthorization()
        }
    }

    private func requestSingleLocation(timeoutSeconds: UInt64) async throws -> CLLocation {
        try await withCheckedThrowingContinuation { continuation in
            self.locationContinuation = continuation
            self.manager.requestLocation()

            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeoutSeconds))
                guard let self, let pending = self.locationContinuation else { return }
                self.locationContinuation = nil
                self.manager.stopUpdatingLocation()
                pending.resume(throwing: LocationServiceError.timeout)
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
        return Host.current().localizedName ?? "Mac"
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
            if status != .notDetermined, let cont = self.authContinuation {
                self.authContinuation = nil
                cont.resume(returning: status)
            }
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let latest = locations.last else { return }
        Task { @MainActor [weak self] in
            guard let self, let cont = self.locationContinuation else { return }
            self.locationContinuation = nil
            cont.resume(returning: latest)
        }
    }

    public nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        Task { @MainActor [weak self] in
            guard let self, let cont = self.locationContinuation else { return }
            self.locationContinuation = nil
            cont.resume(throwing: LocationServiceError.failed(error.localizedDescription))
        }
    }
}
#endif
