import Foundation

public struct NomiAppVersion: Sendable, Equatable {
    public let marketingVersion: String
    public let buildNumber: String

    public init(marketingVersion: String, buildNumber: String) {
        self.marketingVersion = marketingVersion
        self.buildNumber = buildNumber
    }

    public static var current: NomiAppVersion {
        from(infoDictionary: Bundle.main.infoDictionary)
    }

    public static func from(infoDictionary: [String: Any]?) -> NomiAppVersion {
        let rawVersion = (infoDictionary?["CFBundleShortVersionString"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let rawBuild = (infoDictionary?["CFBundleVersion"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        let marketing = (rawVersion?.isEmpty == false) ? rawVersion! : "0.0.0"
        let build = (rawBuild?.isEmpty == false) ? rawBuild! : "1"
        return NomiAppVersion(marketingVersion: marketing, buildNumber: build)
    }

    public var shortLabel: String {
        "v\(marketingVersion)"
    }

    public var fullLabel: String {
        "v\(marketingVersion) (\(buildNumber))"
    }
}
