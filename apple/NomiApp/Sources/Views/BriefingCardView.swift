import SwiftUI
import NomiCore

struct BriefingCardView: View {
    @Bindable var state: NomiAppState
    @State private var isExpanded: Bool = false
    @State private var showFullBriefingSheet: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(NomiTheme.accent)
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(state.todayBriefing?.title ?? "今日简报")
                        .font(.system(.subheadline, design: .serif, weight: .semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .lineLimit(1)

                    Text(subtitleText)
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    Task { await state.generateBriefing() }
                } label: {
                    if state.isGeneratingBriefing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(NomiTheme.accent)
                            .padding(6)
                            .background(NomiTheme.accentSoft, in: Circle())
                    }
                }
                .buttonStyle(.plain)
                .help("重新生成今日简报")

                Button {
                    withAnimation(.spring(duration: 0.25)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(6)
                }
                .buttonStyle(.plain)
            }

            if isExpanded {
                Divider()
                    .overlay(NomiTheme.hairline)

                if let briefing = state.todayBriefing, !briefing.highlights.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(briefing.highlights, id: \.self) { point in
                            HStack(alignment: .top, spacing: 8) {
                                Text("·")
                                    .font(.body.weight(.bold))
                                    .foregroundStyle(NomiTheme.accent)
                                Text(point)
                                    .font(.footnote)
                                    .foregroundStyle(NomiTheme.inkPrimary)
                            }
                        }
                    }
                }

                if !state.upcomingEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("近期日程与待办")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .padding(.top, 4)

                        ForEach(state.upcomingEvents.prefix(4)) { ev in
                            HStack(spacing: 8) {
                                Image(systemName: ev.kind == "reminder" ? "circle" : "calendar")
                                    .font(.caption2)
                                    .foregroundStyle(NomiTheme.accent)
                                Text(ev.title)
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .lineLimit(1)
                                Spacer()
                                if let start = ev.startAt {
                                    Text(start.formatted(date: .omitted, time: .shortened))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                            }
                        }
                    }
                }

                if !state.recentEmails.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        let unreadCount = state.recentEmails.filter(\.isUnread).count
                        Text(unreadCount > 0 ? "近期邮件（\(unreadCount) 封未读）" : "近期邮件")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .padding(.top, 4)

                        ForEach(state.recentEmails.prefix(3)) { mail in
                            HStack(spacing: 8) {
                                Image(systemName: mail.isUnread ? "envelope.badge.fill" : "envelope")
                                    .font(.caption2)
                                    .foregroundStyle(mail.isUnread ? NomiTheme.accent : NomiTheme.inkSecondary)
                                Text(mail.subject)
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .lineLimit(1)
                                Spacer()
                                if let received = mail.receivedAt {
                                    Text(received.formatted(date: .omitted, time: .shortened))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }
                            }
                        }
                    }
                }

                if !state.recentSMS.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("近期短信")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .padding(.top, 4)

                        ForEach(state.recentSMS.prefix(3)) { sms in
                            HStack(spacing: 8) {
                                Image(systemName: "message.fill")
                                    .font(.caption2)
                                    .foregroundStyle(Color.green)
                                Text("\(sms.sender)：\(sms.body)")
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .lineLimit(1)
                                Spacer()
                                Text(sms.receivedAt.formatted(date: .omitted, time: .shortened))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                        }
                    }
                }

                HStack(spacing: 12) {
                    if state.todayBriefing != nil {
                        Button("阅读完整简报") {
                            showFullBriefingSheet = true
                            Task { await state.markCurrentBriefingRead() }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.accent)
                        .buttonStyle(.plain)
                    }

                    Spacer()

                    Button {
                        Task { await state.syncSystemCalendar(requestPermissionIfNeeded: true) }
                    } label: {
                        Label(
                            state.isSyncingCalendar ? "同步中..." : "同步系统日历",
                            systemImage: "arrow.triangle.2.circlepath"
                        )
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.top, 4)
            }
        }
        .padding(14)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: NomiTheme.cornerRadiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: NomiTheme.cornerRadiusCard, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
        .sheet(isPresented: $showFullBriefingSheet) {
            if let briefing = state.todayBriefing {
                FullBriefingSheet(briefing: briefing)
            }
        }
    }

    private var subtitleText: String {
        if let first = state.todayBriefing?.highlights.first {
            return first
        }
        if let nextEv = state.upcomingEvents.first {
            return "接下来：\(nextEv.title)"
        }
        return "点击右侧星标生成今日晨间简报"
    }
}

struct FullBriefingSheet: View {
    let briefing: Briefing
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(briefing.briefingDate)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(NomiTheme.accent)

                    Text(briefing.title)
                        .font(.system(.title2, design: .serif, weight: .semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    Divider().overlay(NomiTheme.hairline)

                    Text(markdownAttributed(briefing.summaryMarkdown))
                        .font(.body)
                        .lineSpacing(6)
                        .foregroundStyle(NomiTheme.inkPrimary)
                }
                .padding(24)
            }
            .background(NomiTheme.canvas)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .frame(minWidth: 380, minHeight: 420)
    }

    private func markdownAttributed(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }
}
