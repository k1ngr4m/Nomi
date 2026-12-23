import Foundation

public struct NomiAppVersion: Sendable, Equatable {
    public let marketingVersion: String
    public let displayVersion: String
    public let buildNumber: String

    public init(marketingVersion: String, buildNumber: String, displayVersion: String? = nil) {
        self.marketingVersion = marketingVersion
        self.displayVersion = (displayVersion?.isEmpty == false) ? displayVersion! : marketingVersion
        self.buildNumber = buildNumber
    }

    public static var current: NomiAppVersion {
        from(
            infoDictionary: Bundle.main.infoDictionary,
            platformDisplayVersion: NomiVersionConstants.currentPlatformDisplayVersion
        )
    }

    public static func from(
        infoDictionary: [String: Any]?,
        platformDisplayVersion: String? = nil
    ) -> NomiAppVersion {
        let rawVersion = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBuild = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let marketing = (rawVersion?.isEmpty == false) ? rawVersion! : "0.0.0"
        let build = (rawBuild?.isEmpty == false) ? rawBuild! : "1"
        let display = (platformDisplayVersion?.isEmpty == false) ? platformDisplayVersion! : marketing
        return NomiAppVersion(
            marketingVersion: marketing,
            buildNumber: build,
            displayVersion: display
        )
    }

    public var shortLabel: String {
        "v\(displayVersion)"
    }

    public var fullLabel: String {
        "v\(displayVersion) (\(buildNumber))"
    }
}
