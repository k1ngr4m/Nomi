import Foundation

public enum NomiJSON {
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let string = try container.decode(String.self)
            if let date = parseISO8601(string) {
                return date
            }
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date: \(string)"
            )
        }
        return decoder
    }

    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    private static let isoFractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let isoStandardStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    private static func threadLocalFallbackFormatters() -> (DateFormatter, DateFormatter) {
        let key = "com.nomi.NomiJSON.fallbackDateFormatters"
        let dict = Thread.current.threadDictionary
        if let cached = dict[key] as? (DateFormatter, DateFormatter) {
            return cached
        }
        let fractional = DateFormatter()
        fractional.locale = Locale(identifier: "en_US_POSIX")
        fractional.timeZone = TimeZone(secondsFromGMT: 0)
        fractional.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS"

        let whole = DateFormatter()
        whole.locale = Locale(identifier: "en_US_POSIX")
        whole.timeZone = TimeZone(secondsFromGMT: 0)
        whole.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"

        let pair = (fractional, whole)
        dict[key] = pair
        return pair
    }

    public static func parseISO8601(_ string: String) -> Date? {
        if let d = try? isoFractionalStyle.parse(string) {
            return d
        }
        if let d = try? isoStandardStyle.parse(string) {
            return d
        }
        // Fallback for naive UTC strings without timezone suffix
        let (fractional, whole) = threadLocalFallbackFormatters()
        if let d = fractional.date(from: string) {
            return d
        }
        if let d = whole.date(from: string) {
            return d
        }
        return nil
    }
}
