import SwiftUI
import NomiCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct NomiMarkdownView: View {
    let markdown: String
    var isCompact: Bool = false

    private var blocks: [MarkdownBlock] {
        MarkdownBlockParser.parse(markdown)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: isCompact ? 8 : 11) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                blockView(block, isFirst: index == 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }

    @ViewBuilder
    private func blockView(_ block: MarkdownBlock, isFirst: Bool) -> some View {
        switch block {
        case let .heading(level, text):
            headingView(level: level, text: text, isFirst: isFirst)

        case let .paragraph(text):
            Text(Self.styledInlineMarkdown(text))
                .font(.body)
                .lineSpacing(isCompact ? 4 : 5)
                .foregroundStyle(NomiTheme.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)

        case let .codeBlock(language, code, isClosed):
            if language.lowercased() == "nomi_action" {
                nomiActionStreamingBadge(isClosed: isClosed)
            } else {
                MarkdownCodeBlockCard(language: language, code: code, isClosed: isClosed)
            }

        case let .blockquote(innerBlocks):
            blockquoteView(innerBlocks)

        case let .bulletList(items):
            listView(items: items, ordered: false)

        case let .orderedList(items):
            listView(items: items, ordered: true)

        case let .table(headers, alignments, rows):
            MarkdownTableCard(headers: headers, alignments: alignments, rows: rows)

        case .thematicBreak:
            Divider()
                .overlay(NomiTheme.hairline)
                .padding(.vertical, 4)
        }
    }

    private func headingView(level: Int, text: String, isFirst: Bool) -> some View {
        let font: Font
        let topPad: CGFloat
        switch level {
        case 1:
            font = .system(.title3, design: .serif, weight: .bold)
            topPad = isFirst ? 0 : 8
        case 2:
            font = .system(size: 17, weight: .bold, design: .serif)
            topPad = isFirst ? 0 : 6
        case 3:
            font = .headline.weight(.semibold)
            topPad = isFirst ? 0 : 4
        default:
            font = .subheadline.weight(.semibold)
            topPad = isFirst ? 0 : 2
        }

        return Text(Self.styledInlineMarkdown(text))
            .font(font)
            .foregroundStyle(NomiTheme.inkPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, topPad)
    }

    private func blockquoteView(_ innerBlocks: [MarkdownBlock]) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(NomiTheme.accent)
                .frame(width: 3)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(innerBlocks.enumerated()), id: \.offset) { idx, inner in
                    AnyView(blockView(inner, isFirst: idx == 0))
                }
            }
            .foregroundStyle(NomiTheme.inkSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 12)
        .background(
            NomiTheme.surface.opacity(0.65),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
    }

    private func listView(items: [MarkdownListItem], ordered: Bool) -> some View {
        VStack(alignment: .leading, spacing: isCompact ? 5 : 7) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if item.isTask {
                        Image(systemName: item.isChecked ? "checkmark.square.fill" : "square")
                            .font(.subheadline)
                            .foregroundStyle(item.isChecked ? NomiTheme.accent : NomiTheme.inkSecondary)
                            .frame(width: 18, alignment: .center)
                    } else if ordered {
                        Text(item.marker)
                            .font(.subheadline.monospacedDigit().weight(.semibold))
                            .foregroundStyle(NomiTheme.accent)
                            .frame(minWidth: 20, alignment: .trailing)
                    } else {
                        Text(item.indentLevel == 0 ? "•" : "◦")
                            .font(.body.weight(.bold))
                            .foregroundStyle(NomiTheme.accent)
                            .frame(width: 14, alignment: .center)
                    }

                    Text(Self.styledInlineMarkdown(item.text))
                        .font(.body)
                        .lineSpacing(isCompact ? 3 : 4)
                        .strikethrough(item.isTask && item.isChecked, color: NomiTheme.inkSecondary)
                        .foregroundStyle(
                            item.isTask && item.isChecked ? NomiTheme.inkSecondary : NomiTheme.inkPrimary
                        )
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, CGFloat(item.indentLevel) * 18)
            }
        }
    }

    private func nomiActionStreamingBadge(isClosed: Bool) -> some View {
        HStack(spacing: 8) {
            if !isClosed {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "calendar.badge.plus")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.accent)
            }
            Text(isClosed ? "已识别系统日程/提醒操作" : "正在整理系统日程/提醒操作...")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.7)
        )
    }

    // MARK: - Inline Markdown Styling

    static func styledInlineMarkdown(_ text: String) -> AttributedString {
        guard var attributed = try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) else {
            return AttributedString(text)
        }

        for run in attributed.runs {
            let range = run.range
            if let intent = run.inlinePresentationIntent, intent.contains(.code) {
                attributed[range].font = .system(.callout, design: .monospaced)
                attributed[range].foregroundColor = NomiTheme.accent
                attributed[range].backgroundColor = NomiTheme.surface
            }
            if run.link != nil {
                attributed[range].foregroundColor = NomiTheme.accent
                attributed[range].underlineStyle = .single
            }
        }
        return attributed
    }
}

// MARK: - Code Block Card

private struct MarkdownCodeBlockCard: View {
    let language: String
    let code: String
    let isClosed: Bool

    @State private var copied: Bool = false

    private var languageLabel: String {
        let trimmed = language.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "code" : trimmed.lowercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(languageLabel)
                    .font(.caption2.monospaced().weight(.semibold))
                    .foregroundStyle(NomiTheme.inkSecondary)

                if !isClosed {
                    ProgressView()
                        .controlSize(.mini)
                }

                Spacer()

                Button {
                    copyToClipboard(code)
                    withAnimation(.easeInOut(duration: 0.15)) {
                        copied = true
                    }
                    Task {
                        try? await Task.sleep(for: .seconds(1.6))
                        withAnimation(.easeInOut(duration: 0.15)) {
                            copied = false
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.caption2.weight(.semibold))
                        Text(copied ? "已复制" : "复制")
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(copied ? Color.green : NomiTheme.inkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(NomiTheme.elevated, in: Capsule())
                    .overlay(Capsule().stroke(NomiTheme.hairline, lineWidth: 0.6))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(NomiTheme.elevated.opacity(0.7))

            Divider()
                .overlay(NomiTheme.hairline)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(code.isEmpty ? " " : code)
                    .font(.system(.footnote, design: .monospaced))
                    .lineSpacing(4)
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .textSelection(.enabled)
                    .padding(12)
                    .frame(minWidth: 120, alignment: .leading)
            }
        }
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.8)
        )
    }

    private func copyToClipboard(_ value: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = value
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }
}

// MARK: - GFM Table Card

private struct MarkdownTableCard: View {
    let headers: [String]
    let alignments: [MarkdownTableAlignment]
    let rows: [[String]]

    var body: some View {
        ScrollView(.horizontal, showsIndicators: true) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                // Header row
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { colIndex, header in
                        let align = alignment(at: colIndex)
                        Text(NomiMarkdownView.styledInlineMarkdown(header))
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .multilineTextAlignment(align.textAlignment)
                            .frame(maxWidth: .infinity, alignment: align.frameAlignment)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                    }
                }
                .background(NomiTheme.surface)

                // Data rows
                ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                    Divider()
                        .overlay(NomiTheme.hairline)
                        .gridCellUnsizedAxes(.horizontal)

                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { colIndex, cell in
                            let align = alignment(at: colIndex)
                            Text(NomiMarkdownView.styledInlineMarkdown(cell))
                                .font(.footnote)
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .multilineTextAlignment(align.textAlignment)
                                .frame(maxWidth: .infinity, alignment: align.frameAlignment)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                        }
                    }
                    .background(rowIndex.isMultiple(of: 2) ? Color.clear : NomiTheme.surface.opacity(0.35))
                }
            }
            .frame(minWidth: 220, alignment: .leading)
        }
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.8)
        )
    }

    private func alignment(at index: Int) -> (frameAlignment: Alignment, textAlignment: TextAlignment) {
        let a = index < alignments.count ? alignments[index] : .leading
        switch a {
        case .leading: return (.leading, .leading)
        case .center: return (.center, .center)
        case .trailing: return (.trailing, .trailing)
        }
    }
}
