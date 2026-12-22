import SwiftUI
import NomiCore

struct StreamView: View {
    @Bindable var state: NomiAppState
    let showInlineBriefingCard: Bool
    @FocusState private var isComposerFocused: Bool
    @State private var composerResetID = UUID()

    var body: some View {
        VStack(spacing: 0) {
            if let err = state.errorBanner {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(NomiTheme.accent)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .lineLimit(2)
                    Spacer()
                    Button {
                        state.errorBanner = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(NomiTheme.accentSoft)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        if showInlineBriefingCard {
                            BriefingCardView(state: state)
                                .padding(.top, 8)
                        }

                        if state.messages.isEmpty && !state.isLoadingInitial {
                            emptyWelcomeView
                                .padding(.top, 36)
                        } else {
                            ForEach(groupedDays, id: \.dateKey) { group in
                                HStack {
                                    VStack { Divider().overlay(NomiTheme.hairline) }
                                    Text(group.label)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                        .padding(.horizontal, 8)
                                    VStack { Divider().overlay(NomiTheme.hairline) }
                                }
                                .padding(.vertical, 6)

                                ForEach(group.messages) { msg in
                                    MessageRowView(
                                        message: msg,
                                        executedActionIDs: state.executedActionIDs
                                    ) { action in
                                        Task { await state.executeClientAction(action) }
                                    }
                                    .id(msg.id)
                                }
                            }
                        }

                        Color.clear
                            .frame(height: 12)
                            .id("stream-bottom-anchor")
                    }
                    .padding(.horizontal, 20)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: state.messages.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
                    }
                }
                .onChange(of: state.messages.last?.content) { _, _ in
                    proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
                }
            }

            composerBar
        }
        .background(NomiTheme.canvas)
        .overlay(alignment: .top) {
            if let toast = state.toastMessage {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(NomiTheme.elevated, in: Capsule())
                    .overlay(Capsule().stroke(NomiTheme.hairline, lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.06), radius: 8, y: 3)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.25), value: state.toastMessage)
    }

    private var emptyWelcomeView: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("你好，\(state.preferences.userName)")
                .font(.system(.title2, design: .serif, weight: .semibold))
                .foregroundStyle(NomiTheme.inkPrimary)

            Text("我是 Nomi。在这里，我们不需要每次都新建对话——你可以像发消息给私人助理一样，随时告诉我你的计划、偏好、项目进展或想记住的事。")
                .font(.subheadline)
                .lineSpacing(5)
                .foregroundStyle(NomiTheme.inkSecondary)

            VStack(alignment: .leading, spacing: 8) {
                suggestionChip("帮我梳理一下今天最重要的三件事")
                suggestionChip("记住：我习惯每天早上 8 点看简报，偏好简洁结论")
                suggestionChip("帮我明天下午 3 点安排一个 1 小时的项目复盘日程")
            }
            .padding(.top, 6)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: NomiTheme.cornerRadiusCard, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: NomiTheme.cornerRadiusCard, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
    }

    private func suggestionChip(_ text: String) -> some View {
        Button {
            submitComposer(overrideText: text)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.right")
                    .font(.caption2)
                    .foregroundStyle(NomiTheme.accent)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(NomiTheme.hairline, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private var composerBar: some View {
        VStack(spacing: 0) {
            Divider().overlay(NomiTheme.hairline)

            HStack(alignment: .bottom, spacing: 10) {
                Button {
                    Task { await state.syncCurrentLocation(requestPermissionIfNeeded: true) }
                } label: {
                    Group {
                        if state.isSyncingLocation {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: state.latestLocation != nil ? "location.fill" : "location")
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(state.latestLocation != nil ? NomiTheme.accent : NomiTheme.inkSecondary)
                        }
                    }
                    .frame(width: 30, height: 34)
                }
                .buttonStyle(.plain)
                .disabled(state.isSyncingLocation)
                .help(state.latestLocation.map { "当前位置：\($0.displayTitle)（点击更新）" } ?? "更新当前位置")

                TextField(
                    "交代一件事、记录一个想法，或直接问我...",
                    text: composerBinding(for: composerResetID),
                    axis: .vertical
                )
                    .id(composerResetID)
                    .textFieldStyle(.plain)
                    .lineLimit(1...6)
                    .font(.body)
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .focused($isComposerFocused)
                    .padding(.vertical, 8)
                    .padding(.leading, 6)
                    .onSubmit {
                        #if os(macOS)
                        submitComposer()
                        #endif
                    }

                Button {
                    submitComposer()
                } label: {
                    Image(systemName: state.isStreaming ? "ellipsis" : "arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .frame(width: 34, height: 34)
                        .background(
                            canSend ? NomiTheme.accent : NomiTheme.hairline,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                NomiTheme.elevated,
                in: RoundedRectangle(cornerRadius: NomiTheme.cornerRadiusInput, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: NomiTheme.cornerRadiusInput, style: .continuous)
                    .stroke(NomiTheme.hairline, lineWidth: 0.9)
            )
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: 792)
            .frame(maxWidth: .infinity)
        }
        .background(NomiTheme.canvas)
    }

    private var canSend: Bool {
        !state.isStreaming && !state.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func composerBinding(for token: UUID) -> Binding<String> {
        Binding(
            get: { state.composerText },
            set: { newValue in
                guard composerResetID == token else { return }
                state.composerText = newValue
            }
        )
    }

    private func submitComposer(overrideText: String? = nil) {
        let rawText = overrideText ?? state.composerText
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !state.isStreaming else { return }

        composerResetID = UUID()
        state.composerText = ""
        #if os(iOS)
        isComposerFocused = false
        #endif

        #if os(macOS)
        Task { @MainActor in
            isComposerFocused = true
        }
        #endif

        Task {
            await state.sendMessage(trimmed)
        }
    }

    private struct DayGroup {
        let dateKey: String
        let label: String
        let messages: [StreamMessage]
    }

    private var groupedDays: [DayGroup] {
        let calendar = Calendar.current
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"

        var order: [String] = []
        var map: [String: (Date, [StreamMessage])] = [:]

        for msg in state.messages {
            let key = formatter.string(from: msg.createdAt)
            if map[key] == nil {
                order.append(key)
                map[key] = (msg.createdAt, [])
            }
            map[key]?.1.append(msg)
        }

        return order.compactMap { key in
            guard let (date, msgs) = map[key] else { return nil }
            let label: String
            if calendar.isDateInToday(date) {
                label = "今天"
            } else if calendar.isDateInYesterday(date) {
                label = "昨天"
            } else {
                label = date.formatted(.dateTime.month().day().weekday(.abbreviated))
            }
            return DayGroup(dateKey: key, label: label, messages: msgs)
        }
    }
}
