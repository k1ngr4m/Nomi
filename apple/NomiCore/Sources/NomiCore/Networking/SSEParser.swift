import Foundation

public struct SSEEvent: Sendable, Equatable {
    public let event: String
    public let data: String

    public init(event: String, data: String) {
        self.event = event
        self.data = data
    }
}

public struct SSELineParser: Sendable {
    private var currentEvent: String = "message"
    private var dataLines: [String] = []

    public init() {}

    public mutating func feed(line: String) -> SSEEvent? {
        let trimmed = line.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
        if trimmed.isEmpty {
            guard !dataLines.isEmpty else {
                currentEvent = "message"
                return nil
            }
            let event = SSEEvent(event: currentEvent, data: dataLines.joined(separator: "\n"))
            currentEvent = "message"
            dataLines.removeAll()
            return event
        }
        if trimmed.hasPrefix(":") {
            return nil
        }
        if trimmed.hasPrefix("event:") {
            currentEvent = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        } else if trimmed.hasPrefix("data:") {
            let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            dataLines.append(payload)
        }
        return nil
    }

    /// Feeds raw UTF-8 bytes incrementally, preserving empty lines (unlike Foundation's `AsyncBytes.lines`).
    public mutating func feedBytes(_ bytes: [UInt8], buffer: inout [UInt8]) -> [SSEEvent] {
        var events: [SSEEvent] = []
        for byte in bytes {
            if byte == 0x0A { // '\n'
                let line = String(decoding: buffer, as: UTF8.self)
                buffer.removeAll(keepingCapacity: true)
                if let ev = feed(line: line) {
                    events.append(ev)
                }
            } else if byte != 0x0D { // ignore '\r'
                buffer.append(byte)
            }
        }
        return events
    }
}
