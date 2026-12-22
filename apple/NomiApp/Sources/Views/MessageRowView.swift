import SwiftUI
import NomiCore

struct MessageRowView: View {
    let message: StreamMessage
    let executedActionIDs: Set<String>
    let onExecuteAction: (NomiClientAction) -> Void

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 6) {
                    if let attachments = message.metadata.attachments, !attachments.isEmpty {
                        VStack(alignment: .trailing, spacing: 6) {
                            ForEach(attachments) { att in
                                HStack(spacing: 6) {
                                    Image(systemName: att.kind == .image ? "photo" : "doc.text")
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.accent)
                                    Text(att.filename)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                        .lineLimit(1)
                                    if att.sizeBytes > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(att.sizeBytes), countStyle: .file))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(NomiTheme.inkSecondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    NomiTheme.elevated,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(NomiTheme.hairline, lineWidth: 0.75)
                                )
                            }
                        }
                    }

                    if !message.content.isEmpty {
                        Text(message.content)
                            .font(.body)
                            .lineSpacing(4)
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                NomiTheme.userPill,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                    }

                    Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            }
        } else {
            // Editorial minimalist layout for Nomi's responses
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Text("Nomi")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.accent)

                    Text("·")
                        .foregroundStyle(NomiTheme.inkSecondary)

                    Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                }

                if message.content.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        Text("正在思考...")
                            .font(.footnote)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                } else {
                    Text(attributedMarkdown(message.content))
                        .font(.body)
                        .lineSpacing(5)
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .textSelection(.enabled)
                }

                if let actions = message.metadata.clientActions, !actions.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(actions) { action in
                            actionCard(action)
                        }
                    }
                    .padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
        }
    }

    private func actionCard(_ action: NomiClientAction) -> some View {
        let isDone = executedActionIDs.contains(action.id)
        let isCalendar = action.action == "create_calendar_event"

        return HStack(spacing: 12) {
            Image(systemName: isCalendar ? "calendar.badge.plus" : "checklist")
                .font(.title3)
                .foregroundStyle(NomiTheme.accent)

            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
                if let start = action.startAt, !start.isEmpty {
                    Text(start)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            }

            Spacer()

            Button {
                onExecuteAction(action)
            } label: {
                Text(isDone ? "已写入" : "添加到系统")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        isDone ? NomiTheme.hairline : NomiTheme.accent,
                        in: Capsule()
                    )
                    .foregroundStyle(isDone ? NomiTheme.inkSecondary : Color.white)
            }
            .buttonStyle(.plain)
            .disabled(isDone)
        }
        .padding(12)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
    }

    private func attributedMarkdown(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}
