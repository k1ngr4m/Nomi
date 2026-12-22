import Foundation

public enum MarkdownTableAlignment: String, Sendable, Equatable {
    case leading
    case center
    case trailing
}

public struct MarkdownListItem: Sendable, Equatable {
    public let indentLevel: Int
    public let marker: String
    public let isTask: Bool
    public let isChecked: Bool
    public let text: String

    public init(
        indentLevel: Int = 0,
        marker: String = "•",
        isTask: Bool = false,
        isChecked: Bool = false,
        text: String
    ) {
        self.indentLevel = indentLevel
        self.marker = marker
        self.isTask = isTask
        self.isChecked = isChecked
        self.text = text
    }
}

public enum MarkdownBlock: Sendable, Equatable {
    case heading(level: Int, text: String)
    case paragraph(text: String)
    case codeBlock(language: String, code: String, isClosed: Bool)
    case blockquote(blocks: [MarkdownBlock])
    case bulletList(items: [MarkdownListItem])
    case orderedList(items: [MarkdownListItem])
    case table(headers: [String], alignments: [MarkdownTableAlignment], rows: [[String]])
    case thematicBreak
}

public enum MarkdownBlockParser {
    public static func parse(_ raw: String) -> [MarkdownBlock] {
        let normalized = raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        return parseLines(lines)
    }

    private static func parseLines(_ lines: [String]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var i = 0
        let count = lines.count

        while i < count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // Skip blank lines
            if trimmed.isEmpty {
                i += 1
                continue
            }

            // 1. Fenced code block (``` or ~~~)
            if let fence = parseFenceOpen(line) {
                i += 1
                var codeLines: [String] = []
                var isClosed = false
                while i < count {
                    if isFenceClose(lines[i], char: fence.char, minLength: fence.length) {
                        isClosed = true
                        i += 1
                        break
                    }
                    codeLines.append(lines[i])
                    i += 1
                }
                blocks.append(
                    .codeBlock(
                        language: fence.language,
                        code: codeLines.joined(separator: "\n"),
                        isClosed: isClosed
                    )
                )
                continue
            }

            // 2. Thematic break (---, ***, ___)
            if isThematicBreak(trimmed) {
                blocks.append(.thematicBreak)
                i += 1
                continue
            }

            // 3. ATX Heading (# .. ######)
            if let heading = parseHeading(line) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            // 4. Blockquote (> ...)
            if isBlockquoteLine(line) {
                var quoteLines: [String] = []
                while i < count {
                    let qLine = lines[i]
                    if isBlockquoteLine(qLine) {
                        quoteLines.append(stripBlockquotePrefix(qLine))
                        i += 1
                    } else if qLine.trimmingCharacters(in: .whitespaces).isEmpty {
                        // Look ahead: keep blank line inside quote only if next line continues quote
                        if i + 1 < count, isBlockquoteLine(lines[i + 1]) {
                            quoteLines.append("")
                            i += 1
                        } else {
                            break
                        }
                    } else {
                        break
                    }
                }
                let innerBlocks = parseLines(quoteLines)
                if !innerBlocks.isEmpty {
                    blocks.append(.blockquote(blocks: innerBlocks))
                }
                continue
            }

            // 5. GFM Table (header row + separator row)
            if i + 1 < count,
               line.contains("|"),
               let alignments = parseTableSeparator(lines[i + 1]) {
                let rawHeaders = splitTableRow(line)
                let colCount = max(rawHeaders.count, alignments.count)
                let headers = padRow(rawHeaders, to: colCount)
                let normAlignments = padAlignments(alignments, to: colCount)
                i += 2

                var rows: [[String]] = []
                while i < count {
                    let rLine = lines[i]
                    let rTrim = rLine.trimmingCharacters(in: .whitespaces)
                    if rTrim.isEmpty || !rLine.contains("|") {
                        break
                    }
                    if parseFenceOpen(rLine) != nil || parseHeading(rLine) != nil || isThematicBreak(rTrim) {
                        break
                    }
                    let cells = padRow(splitTableRow(rLine), to: colCount)
                    rows.append(cells)
                    i += 1
                }
                blocks.append(.table(headers: headers, alignments: normAlignments, rows: rows))
                continue
            }

            // 6. Bullet / Task list
            if let firstItem = parseBulletListItem(line) {
                var items: [MarkdownListItem] = [firstItem]
                i += 1
                while i < count {
                    let next = lines[i]
                    let nextTrim = next.trimmingCharacters(in: .whitespaces)
                    if nextTrim.isEmpty {
                        // Single blank line between loose list items
                        if i + 1 < count, parseBulletListItem(lines[i + 1]) != nil {
                            i += 1
                            continue
                        }
                        break
                    }
                    if let item = parseBulletListItem(next) {
                        items.append(item)
                        i += 1
                    } else if isListContinuationLine(next), let last = items.popLast() {
                        items.append(
                            MarkdownListItem(
                                indentLevel: last.indentLevel,
                                marker: last.marker,
                                isTask: last.isTask,
                                isChecked: last.isChecked,
                                text: last.text + "\n" + nextTrim
                            )
                        )
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.bulletList(items: items))
                continue
            }

            // 7. Ordered list
            if let firstItem = parseOrderedListItem(line) {
                var items: [MarkdownListItem] = [firstItem]
                i += 1
                while i < count {
                    let next = lines[i]
                    let nextTrim = next.trimmingCharacters(in: .whitespaces)
                    if nextTrim.isEmpty {
                        if i + 1 < count, parseOrderedListItem(lines[i + 1]) != nil {
                            i += 1
                            continue
                        }
                        break
                    }
                    if let item = parseOrderedListItem(next) {
                        items.append(item)
                        i += 1
                    } else if isListContinuationLine(next), let last = items.popLast() {
                        items.append(
                            MarkdownListItem(
                                indentLevel: last.indentLevel,
                                marker: last.marker,
                                isTask: false,
                                isChecked: false,
                                text: last.text + "\n" + nextTrim
                            )
                        )
                        i += 1
                    } else {
                        break
                    }
                }
                blocks.append(.orderedList(items: items))
                continue
            }

            // 8. Paragraph (collect until blank line or start of another block)
            var paraLines: [String] = [line]
            i += 1
            while i < count {
                let next = lines[i]
                let nextTrim = next.trimmingCharacters(in: .whitespaces)
                if nextTrim.isEmpty {
                    break
                }
                if startsNewBlock(lines: lines, index: i) {
                    break
                }
                paraLines.append(next)
                i += 1
            }
            let paraText = paraLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !paraText.isEmpty {
                blocks.append(.paragraph(text: paraText))
            }
        }

        return blocks
    }

    // MARK: - Block Matchers

    private static func startsNewBlock(lines: [String], index: Int) -> Bool {
        let line = lines[index]
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if parseFenceOpen(line) != nil { return true }
        if isThematicBreak(trimmed) { return true }
        if parseHeading(line) != nil { return true }
        if isBlockquoteLine(line) { return true }
        if parseBulletListItem(line) != nil { return true }
        if parseOrderedListItem(line) != nil { return true }
        if index + 1 < lines.count, line.contains("|"), parseTableSeparator(lines[index + 1]) != nil {
            return true
        }
        return false
    }

    private static func parseFenceOpen(_ line: String) -> (char: Character, length: Int, language: String)? {
        let trimmed = line.drop(while: { $0 == " " })
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        let fencePrefix = trimmed.prefix(while: { $0 == first })
        guard fencePrefix.count >= 3 else { return nil }
        let rest = trimmed.dropFirst(fencePrefix.count).trimmingCharacters(in: .whitespaces)
        // Info string for backtick fences cannot contain backticks
        if first == "`", rest.contains("`") {
            return nil
        }
        let lang = rest.split(separator: " ").first.map(String.init) ?? ""
        return (first, fencePrefix.count, lang)
    }

    private static func isFenceClose(_ line: String, char: Character, minLength: Int) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= minLength else { return false }
        return trimmed.allSatisfy { $0 == char }
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let noSpaces = trimmed.filter { $0 != " " && $0 != "\t" }
        guard noSpaces.count >= 3, let first = noSpaces.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return noSpaces.allSatisfy { $0 == first }
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        let trimmed = line.drop(while: { $0 == " " })
        let hashes = trimmed.prefix(while: { $0 == "#" })
        guard (1...6).contains(hashes.count) else { return nil }
        let afterHashes = trimmed.dropFirst(hashes.count)
        guard afterHashes.first == " " || afterHashes.first == "\t" else { return nil }
        var title = afterHashes.trimmingCharacters(in: .whitespaces)
        // Strip optional trailing closing hashes
        while title.hasSuffix("#") {
            let candidate = title.dropLast()
            if candidate.hasSuffix(" ") || candidate.isEmpty {
                title = candidate.trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        guard !title.isEmpty else { return nil }
        return (hashes.count, title)
    }

    private static func isBlockquoteLine(_ line: String) -> Bool {
        let trimmed = line.drop(while: { $0 == " " })
        return trimmed.hasPrefix(">")
    }

    private static func stripBlockquotePrefix(_ line: String) -> String {
        let trimmed = line.drop(while: { $0 == " " })
        guard trimmed.hasPrefix(">") else { return line }
        let rest = trimmed.dropFirst()
        if rest.first == " " {
            return String(rest.dropFirst())
        }
        return String(rest)
    }

    private static func leadingSpaceCount(_ line: String) -> Int {
        var spaces = 0
        for ch in line {
            if ch == " " {
                spaces += 1
            } else if ch == "\t" {
                spaces += 2
            } else {
                break
            }
        }
        return spaces
    }

    private static func parseBulletListItem(_ line: String) -> MarkdownListItem? {
        let spaces = leadingSpaceCount(line)
        let rest = line.drop(while: { $0 == " " || $0 == "\t" })
        guard let first = rest.first, first == "-" || first == "*" || first == "+" else {
            return nil
        }
        let afterMarker = rest.dropFirst()
        guard afterMarker.first == " " || afterMarker.first == "\t" else {
            return nil
        }
        var content = afterMarker.trimmingCharacters(in: .whitespaces)
        var isTask = false
        var isChecked = false
        if content.hasPrefix("[ ] ") || content == "[ ]" {
            isTask = true
            isChecked = false
            content = String(content.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        } else if content.hasPrefix("[x] ") || content.hasPrefix("[X] ") || content == "[x]" || content == "[X]" {
            isTask = true
            isChecked = true
            content = String(content.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        }
        let indentLevel = min(3, spaces / 2)
        return MarkdownListItem(
            indentLevel: indentLevel,
            marker: "•",
            isTask: isTask,
            isChecked: isChecked,
            text: content
        )
    }

    private static func parseOrderedListItem(_ line: String) -> MarkdownListItem? {
        let spaces = leadingSpaceCount(line)
        let rest = line.drop(while: { $0 == " " || $0 == "\t" })
        let digits = rest.prefix(while: { $0.isNumber })
        guard !digits.isEmpty, digits.count <= 6 else { return nil }
        let afterDigits = rest.dropFirst(digits.count)
        guard let punct = afterDigits.first, punct == "." || punct == ")" else { return nil }
        let afterPunct = afterDigits.dropFirst()
        guard afterPunct.first == " " || afterPunct.first == "\t" else { return nil }
        let content = afterPunct.trimmingCharacters(in: .whitespaces)
        let indentLevel = min(3, spaces / 2)
        return MarkdownListItem(
            indentLevel: indentLevel,
            marker: "\(digits).",
            isTask: false,
            isChecked: false,
            text: content
        )
    }

    private static func isListContinuationLine(_ line: String) -> Bool {
        let spaces = leadingSpaceCount(line)
        guard spaces >= 2 else { return false }
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return false }
        if parseFenceOpen(line) != nil || parseHeading(line) != nil || isBlockquoteLine(line) || isThematicBreak(trimmed) {
            return false
        }
        return true
    }

    private static func parseTableSeparator(_ line: String) -> [MarkdownTableAlignment]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("-") else { return nil }
        let cells = splitTableRow(trimmed)
        guard !cells.isEmpty else { return nil }
        // Require at least a pipe in the separator line so plain `---` isn't mistaken for a table
        guard trimmed.contains("|") else { return nil }

        var alignments: [MarkdownTableAlignment] = []
        for rawCell in cells {
            let c = rawCell.trimmingCharacters(in: .whitespaces)
            guard !c.isEmpty else { return nil }
            let startsColon = c.hasPrefix(":")
            let endsColon = c.hasSuffix(":")
            var inner = Substring(c)
            if startsColon { inner = inner.dropFirst() }
            if endsColon && !inner.isEmpty { inner = inner.dropLast() }
            guard !inner.isEmpty, inner.allSatisfy({ $0 == "-" }) else {
                return nil
            }
            if startsColon && endsColon {
                alignments.append(.center)
            } else if endsColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }

    private static func splitTableRow(_ line: String) -> [String] {
        var trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("|") {
            trimmed.removeFirst()
        }
        if trimmed.hasSuffix("|") && !trimmed.hasSuffix("\\|") {
            trimmed.removeLast()
        }
        var cells: [String] = []
        var current = ""
        var escaped = false
        for ch in trimmed {
            if escaped {
                current.append(ch)
                escaped = false
            } else if ch == "\\" {
                escaped = true
            } else if ch == "|" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func padRow(_ cells: [String], to count: Int) -> [String] {
        if cells.count >= count {
            return Array(cells.prefix(count))
        }
        return cells + Array(repeating: "", count: count - cells.count)
    }

    private static func padAlignments(_ alignments: [MarkdownTableAlignment], to count: Int) -> [MarkdownTableAlignment] {
        if alignments.count >= count {
            return Array(alignments.prefix(count))
        }
        return alignments + Array(repeating: .leading, count: count - alignments.count)
    }
}
