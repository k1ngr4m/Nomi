import SwiftUI
import NomiCore

struct MessageRowView: View {
    let message: StreamMessage
    let executedActionIDs: Set<String>
    var downloadingArtifactID: String? = nil
    let onExecuteAction: (NomiClientAction) -> Void
    var onOpenArtifact: ((GeneratedArtifact) -> Void)? = nil

    @State private var inspectedSkill: UsedSkillSummary?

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
                        Text(NomiMarkdownView.styledInlineMarkdown(message.content))
                            .font(.body)
                            .lineSpacing(4)
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .textSelection(.enabled)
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

                    if let usedSkills = message.metadata.usedSkills, !usedSkills.isEmpty {
                        ForEach(usedSkills) { sk in
                            Button {
                                inspectedSkill = sk
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "wand.and.stars")
                                        .font(.system(size: 9.5, weight: .semibold))
                                    Text(sk.displayName)
                                        .font(.caption2.weight(.medium))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(NomiTheme.accent)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(NomiTheme.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .popover(item: $inspectedSkill) { sk in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Image(systemName: "wand.and.stars")
                                .foregroundStyle(NomiTheme.accent)
                            Text(sk.displayName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Text("/\(sk.slug)")
                                .font(.caption.monospaced())
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                        Text(sk.triggerMode == "explicit" ? "触发方式：手动指定" : "触发方式：自动按需匹配")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(NomiTheme.accent)
                        if !sk.description.isEmpty {
                            Text(sk.description)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: 280, alignment: .leading)
                    .presentationCompactAdaptation(.popover)
                }

                if message.content.isEmpty {
                    HStack(spacing: 6) {
                        ProgressView()
                            .controlSize(.small)
                        if let usedSkills = message.metadata.usedSkills, !usedSkills.isEmpty {
                            Text("正在使用技能：\(usedSkills.map(\.displayName).joined(separator: "、"))...")
                                .font(.footnote)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        } else {
                            Text("正在思考...")
                                .font(.footnote)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }
                    }
                } else {
                    NomiMarkdownView(markdown: message.content)
                }

                if let artifacts = message.metadata.artifacts, !artifacts.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(artifacts) { artifact in
                            artifactCard(artifact)
                        }
                    }
                    .padding(.top, 4)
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

    private func artifactCard(_ artifact: GeneratedArtifact) -> some View {
        let isDownloading = downloadingArtifactID == artifact.id
        let lower = artifact.filename.lowercased()
        let iconName: String
        if lower.hasSuffix(".pdf") {
            iconName = "doc.richtext"
        } else if lower.hasSuffix(".xlsx") || lower.hasSuffix(".csv") {
            iconName = "tablecells"
        } else {
            iconName = "doc.text"
        }

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(NomiTheme.accentSoft)
                    .frame(width: 38, height: 38)
                Image(systemName: iconName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NomiTheme.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(artifact.filename)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if artifact.sizeBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(artifact.sizeBytes), countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    if !artifact.skillSlug.isEmpty {
                        Text("由 /\(artifact.skillSlug) 生成")
                            .font(.caption2)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
            }

            Spacer()

            Button {
                onOpenArtifact?(artifact)
            } label: {
                Group {
                    if isDownloading {
                        ProgressView().controlSize(.mini)
                            .frame(width: 48, height: 22)
                    } else {
                        Text("预览")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(NomiTheme.accent, in: Capsule())
                            .foregroundStyle(Color.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isDownloading || onOpenArtifact == nil)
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
}
