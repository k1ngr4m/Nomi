import Foundation

public enum LrcLyricParser {
    private static let tagRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\[(\d{1,3}):(\d{1,2})(?:[.:](\d{1,3}))?\]"#
    )
    private static let metaRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"^\[(ti|ar|al|by|offset|kana|total|hash|sign|qq|id):[^\]]*\]"#,
        options: [.caseInsensitive]
    )

    /// Parse standard LRC lyrics (plus optional translated LRC `tlyric`) into sorted lines.
    /// Falls back to plain untimed lines when no LRC timestamps exist.
    public static func parse(lyric: String, tlyric: String = "") -> [LrcLyricLine] {
        let trimmed = lyric.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let primaryTimed = extractTimedEntries(from: trimmed)
        if primaryTimed.isEmpty {
            let plainLines = trimmed
                .components(separatedBy: .newlines)
                .map { stripMetadataTags($0).trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            return plainLines.enumerated().map { idx, line in
                LrcLyricLine(id: idx, time: nil, text: line)
            }
        }

        let transTimed = extractTimedEntries(from: tlyric)
        var transByCentisecond: [Int: String] = [:]
        for entry in transTimed where !entry.text.isEmpty && entry.text != "//" {
            let bucket = Int((entry.time * 100).rounded())
            transByCentisecond[bucket] = entry.text
        }

        let sorted = primaryTimed
            .filter { !$0.text.isEmpty }
            .sorted { lhs, rhs in
                if lhs.time == rhs.time {
                    return lhs.order < rhs.order
                }
                return lhs.time < rhs.time
            }

        return sorted.enumerated().map { idx, item in
            let bucket = Int((item.time * 100).rounded())
            let matchedTrans = transByCentisecond[bucket]
                ?? transByCentisecond[bucket - 1]
                ?? transByCentisecond[bucket + 1]
            let cleanTrans = (matchedTrans != nil && matchedTrans != item.text) ? matchedTrans : nil
            return LrcLyricLine(id: idx, time: item.time, text: item.text, translation: cleanTrans)
        }
    }

    /// Return the active line index for a playback position in seconds.
    public static func activeLineIndex(in lines: [LrcLyricLine], at currentTime: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var active: Int? = nil
        let probe = max(0, currentTime) + 0.08
        for (idx, line) in lines.enumerated() {
            guard let t = line.time else { continue }
            if t <= probe {
                active = idx
            } else {
                break
            }
        }
        return active
    }

    private struct TimedEntry {
        let time: Double
        let text: String
        let order: Int
    }

    private static func extractTimedEntries(from raw: String) -> [TimedEntry] {
        guard !raw.isEmpty, let regex = tagRegex else { return [] }

        var entries: [TimedEntry] = []
        var counter = 0

        for rawLine in raw.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let nsLine = line as NSString
            let matches = regex.matches(in: line, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }

            var timestamps: [Double] = []
            var lastEnd = 0
            for match in matches {
                let minStr = nsLine.substring(with: match.range(at: 1))
                let secStr = nsLine.substring(with: match.range(at: 2))
                let fracRange = match.range(at: 3)
                let fracStr = fracRange.location != NSNotFound ? nsLine.substring(with: fracRange) : "0"

                let minutes = Double(minStr) ?? 0
                let seconds = Double(secStr) ?? 0
                let fracValue: Double
                switch fracStr.count {
                case 1: fracValue = (Double(fracStr) ?? 0) / 10.0
                case 2: fracValue = (Double(fracStr) ?? 0) / 100.0
                default: fracValue = (Double(fracStr) ?? 0) / 1000.0
                }
                timestamps.append(minutes * 60.0 + seconds + fracValue)
                lastEnd = max(lastEnd, match.range.location + match.range.length)
            }

            let lyricBody = nsLine.substring(from: min(lastEnd, nsLine.length))
                .trimmingCharacters(in: .whitespacesAndNewlines)

            for ts in timestamps {
                entries.append(TimedEntry(time: ts, text: lyricBody, order: counter))
                counter += 1
            }
        }
        return entries
    }

    private static func stripMetadataTags(_ line: String) -> String {
        guard let regex = metaRegex else { return line }
        let range = NSRange(location: 0, length: (line as NSString).length)
        return regex.stringByReplacingMatches(in: line, range: range, withTemplate: "")
    }
}
