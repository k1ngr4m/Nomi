#if os(macOS)
import SwiftUI
import AppKit
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import ImageIO
import NomiCore

// MARK: - Right Pane Tab Enum

enum MacRightPaneTab: String, CaseIterable, Identifiable {
    case today = "Today"
    case memories = "记忆"
    case nomi = "Nomi"

    var id: String { rawValue }
    var title: String { rawValue }
}

// MARK: - Main macOS Dual-Pane Workspace

struct MacWorkspaceView: View {
    @Bindable var state: NomiAppState
    let onOpenSettingsWindow: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @Environment(MacWorkspaceCommandBus.self) private var commands

    @State private var selectedRightTab: MacRightPaneTab = .today
    @State private var isRightPaneVisible: Bool = true
    @State private var splitRatio: CGFloat = 0.50
    @State private var dragStartRatio: CGFloat?
    @State private var isHoveringDivider: Bool = false

    // Cross-pane briefing selection (when tapping an inline briefing pill in chat)
    @State private var briefingSelectionTrigger: Int = 0
    @State private var targetBriefingDateKey: String? = nil
    @State private var targetBriefingPeriod: BriefingPeriod? = nil

    @Namespace private var rightTabNamespace

    var body: some View {
        GeometryReader { geo in
            let totalWidth = max(geo.size.width, 640)
            let leftWidth: CGFloat = isRightPaneVisible
                ? min(max(totalWidth * splitRatio, 360), totalWidth - 380)
                : totalWidth

            HStack(spacing: 0) {
                // Left Pane: Continuous Chat Stream
                MacChatPaneView(
                    state: state,
                    isRightPaneVisible: isRightPaneVisible,
                    searchToggleTrigger: commands.toggleSearchTrigger,
                    onOpenSettings: onOpenSettingsWindow,
                    onTapAvatar: {
                        withAnimation(.spring(duration: 0.3, bounce: 0.08)) {
                            isRightPaneVisible = true
                            selectedRightTab = .nomi
                        }
                    },
                    onToggleRightPane: {
                        withAnimation(.spring(duration: 0.3, bounce: 0.08)) {
                            isRightPaneVisible.toggle()
                        }
                    },
                    onOpenBriefing: { briefing in
                        targetBriefingDateKey = briefing.briefingDate
                        targetBriefingPeriod = briefing.period
                        briefingSelectionTrigger += 1
                        withAnimation(.spring(duration: 0.3, bounce: 0.08)) {
                            selectedRightTab = .today
                            isRightPaneVisible = true
                        }
                    }
                )
                .frame(width: leftWidth)

                if isRightPaneVisible {
                    // Resizable hairline divider
                    splitDivider(totalWidth: totalWidth)

                    // Right Pane: Today / 记忆 / Nomi
                    MacRightStageView(
                        state: state,
                        selectedTab: $selectedRightTab,
                        tabNamespace: rightTabNamespace,
                        briefingSelectionTrigger: briefingSelectionTrigger,
                        targetBriefingDateKey: targetBriefingDateKey,
                        targetBriefingPeriod: targetBriefingPeriod,
                        onCollapseRightPane: {
                            withAnimation(.spring(duration: 0.3, bounce: 0.08)) {
                                isRightPaneVisible = false
                            }
                        },
                        onOpenSettings: onOpenSettingsWindow
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .onChange(of: state.selectedTab) { _, newTab in
            switch newTab {
            case .today:
                withAnimation(.spring(duration: 0.28, bounce: 0.08)) {
                    selectedRightTab = .today
                    isRightPaneVisible = true
                }
            case .memories:
                withAnimation(.spring(duration: 0.28, bounce: 0.08)) {
                    selectedRightTab = .memories
                    isRightPaneVisible = true
                }
            case .settings:
                onOpenSettingsWindow()
            case .stream:
                break
            }
        }
        .onChange(of: commands.toggleRightPaneTrigger) { _, _ in
            withAnimation(.spring(duration: 0.3, bounce: 0.08)) {
                isRightPaneVisible.toggle()
            }
        }
        .onChange(of: commands.selectRightTabTrigger) { _, _ in
            withAnimation(.spring(duration: 0.28, bounce: 0.08)) {
                selectedRightTab = commands.requestedRightTab
                isRightPaneVisible = true
            }
        }
        .onChange(of: commands.syncAndRefreshTrigger) { _, _ in
            Task {
                await state.syncSystemCalendar(requestPermissionIfNeeded: true)
                await state.refreshBriefings()
            }
        }
    }

    private func splitDivider(totalWidth: CGFloat) -> some View {
        ZStack {
            Rectangle()
                .fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.07))
                .frame(width: 1)

            Color.clear
                .frame(width: 8)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering && !isHoveringDivider {
                        isHoveringDivider = true
                        NSCursor.resizeLeftRight.push()
                    } else if !hovering && isHoveringDivider {
                        isHoveringDivider = false
                        NSCursor.pop()
                    }
                }
                .onDisappear {
                    if isHoveringDivider {
                        isHoveringDivider = false
                        NSCursor.pop()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            if dragStartRatio == nil {
                                dragStartRatio = splitRatio
                            }
                            let base = dragStartRatio ?? splitRatio
                            let deltaRatio = value.translation.width / max(totalWidth, 1)
                            splitRatio = min(max(base + deltaRatio, 0.36), 0.64)
                        }
                        .onEnded { _ in
                            dragStartRatio = nil
                        }
                )
        }
        .frame(width: 1)
        .zIndex(5)
    }
}

// MARK: - Left Pane: Continuous Chat Stream

private struct MacChatPaneView: View {
    @Bindable var state: NomiAppState
    let isRightPaneVisible: Bool
    let searchToggleTrigger: Int
    let onOpenSettings: () -> Void
    let onTapAvatar: () -> Void
    let onToggleRightPane: () -> Void
    let onOpenBriefing: (Briefing) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(MacShortcutSettings.sendWithCommandEnterKey) private var sendWithCommandEnter: Bool = false
    @FocusState private var isComposerFocused: Bool
    @FocusState private var isSearchFocused: Bool

    @State private var composerResetID = UUID()
    @State private var pendingAttachments: [StreamAttachmentInput] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var isProcessingAttachment = false
    @State private var selectedSkillSlugs: [String] = []
    @State private var slashHighlightIndex: Int = 0
    @State private var forceShowSkillPopup: Bool = false
    @State private var dismissedSlashText: String? = nil
    @State private var inspectedSkill: UsedSkillSummary?
    @State private var inspectedSkillMessageID: String?
    @State private var replyingToMessage: StreamMessage?
    @State private var isNearBottom: Bool = true
    @State private var lastAutoScrollAt: Date = .distantPast
    @State private var downloadingArtifactID: String?
    @State private var previewArtifactURL: URL?

    @State private var isSearchVisible = false
    @State private var searchQuery = ""

    private let maxAttachmentCount = 5
    private let maxFileBytes = 10 * 1024 * 1024

    // MARK: - Palette

    private var paneBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.086, green: 0.094, blue: 0.110)
            : Color(red: 0.922, green: 0.937, blue: 0.953)
    }

    private var assistantCardFill: Color {
        colorScheme == .dark
            ? Color(red: 0.145, green: 0.157, blue: 0.180)
            : Color.white
    }

    private var userCardFill: Color {
        colorScheme == .dark
            ? Color(red: 0.130, green: 0.255, blue: 0.395)
            : Color(red: 0.845, green: 0.925, blue: 0.992)
    }

    private var floatingControlFill: Color {
        colorScheme == .dark
            ? Color(red: 0.175, green: 0.188, blue: 0.212).opacity(0.92)
            : Color.white.opacity(0.90)
    }

    private var floatingBorder: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.06)
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.12, green: 0.13, blue: 0.15)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.58) : Color(red: 0.48, green: 0.51, blue: 0.56)
    }

    private var skyBlueAccent: Color {
        Color(red: 0.04, green: 0.58, blue: 0.93)
    }

    // MARK: - Body

    var body: some View {
        let items = timelineItems
        return ZStack {
            paneBackground.ignoresSafeArea()
            macStreamScrollView(items: items)

            // Top floating header overlay (Avatar + 3 floating circular buttons)
            VStack(spacing: 8) {
                floatingTopBar

                if isSearchVisible {
                    floatingSearchBar
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let toast = state.toastMessage {
                    Text(toast)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(floatingControlFill, in: Capsule())
                        .overlay(Capsule().stroke(floatingBorder, lineWidth: 0.75))
                        .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer()
            }

            // Bottom floating composer overlay
            VStack(spacing: 0) {
                Spacer()
                floatingComposerBar
            }
        }
        .background(
            MacComposerPasteMonitor(
                isComposerFocused: isComposerFocused,
                isSearchFocused: isSearchFocused,
                onPaste: { handlePasteFromGeneralPasteboard() }
            )
        )
        .onPasteCommand(of: [.fileURL, .image]) { _ in
            _ = handlePasteFromGeneralPasteboard()
        }
        .animation(.spring(duration: 0.25), value: isSearchVisible)
        .animation(.spring(duration: 0.25), value: state.toastMessage)
        .onChange(of: searchToggleTrigger) { _, _ in
            withAnimation(.spring(duration: 0.25)) {
                isSearchVisible.toggle()
                if isSearchVisible {
                    isSearchFocused = true
                } else {
                    searchQuery = ""
                }
            }
        }
        .photosPicker(
            isPresented: $showPhotoPicker,
            selection: $selectedPhotoItems,
            maxSelectionCount: max(1, maxAttachmentCount - pendingAttachments.count),
            matching: .images
        )
        .onChange(of: selectedPhotoItems) { _, newItems in
            guard !newItems.isEmpty else { return }
            let itemsToLoad = newItems
            selectedPhotoItems = []
            Task { await loadPickedPhotos(itemsToLoad) }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.item],
            allowsMultipleSelection: true
        ) { result in
            handleFileImport(result)
        }
        .quickLookPreview($previewArtifactURL)
        .onChange(of: state.composerText) { _, newValue in
            slashHighlightIndex = 0
            if dismissedSlashText != newValue {
                dismissedSlashText = nil
            }
            if forceShowSkillPopup && SlashSkillMatcher.activeQuery(in: newValue) == nil {
                forceShowSkillPopup = false
            }
        }
    }

    // MARK: - Floating Top Bar

    private var floatingTopBar: some View {
        ZStack {
            // Soft top gradient fade so scrolled messages smoothly dissolve beneath
            LinearGradient(
                stops: [
                    .init(color: paneBackground.opacity(0.95), location: 0.0),
                    .init(color: paneBackground.opacity(0.75), location: 0.58),
                    .init(color: paneBackground.opacity(0.0), location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 76)
            .allowsHitTesting(false)

            HStack(alignment: .top) {
                // Leave clean space for macOS traffic lights
                Spacer()
                    .frame(width: 72)

                Spacer()

                // Right floating circular tools
                HStack(spacing: 8) {
                    floatingCircleButton(
                        systemName: "magnifyingglass",
                        isActive: isSearchVisible,
                        helpText: "搜索对话"
                    ) {
                        withAnimation(.spring(duration: 0.25)) {
                            isSearchVisible.toggle()
                            if isSearchVisible {
                                isSearchFocused = true
                            } else {
                                searchQuery = ""
                            }
                        }
                    }

                    floatingCircleButton(
                        systemName: "arrow.triangle.2.circlepath",
                        isSpinning: state.isSyncingCalendar,
                        helpText: "同步日程与刷新简报"
                    ) {
                        Task {
                            await state.syncSystemCalendar(requestPermissionIfNeeded: true)
                            await state.refreshBriefings()
                        }
                    }

                    floatingCircleButton(
                        systemName: "gearshape",
                        helpText: "设置"
                    ) {
                        onOpenSettings()
                    }

                    if !isRightPaneVisible {
                        floatingCircleButton(
                            systemName: "sidebar.right",
                            helpText: "展开右侧面板"
                        ) {
                            onToggleRightPane()
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)

            // Centered Floating Avatar + Name Pill
            Button(action: onTapAvatar) {
                VStack(spacing: 0) {
                    NomiAvatarView(size: 46, isOnline: state.isConnected)
                        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 8, y: 3)

                    Text("Nomi")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 2.5)
                        .background(floatingControlFill, in: Capsule())
                        .overlay(Capsule().stroke(floatingBorder, lineWidth: 0.7))
                        .shadow(color: Color.black.opacity(0.06), radius: 4, y: 1)
                        .offset(y: -8)
                }
            }
            .buttonStyle(.plain)
            .help("查看 Nomi 状态与集成")
            .padding(.top, 8)
        }
    }

    private func floatingCircleButton(
        systemName: String,
        isActive: Bool = false,
        isSpinning: Bool = false,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if isSpinning {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: systemName)
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(isActive ? skyBlueAccent : primaryInk)
                }
            }
            .frame(width: 34, height: 34)
            .background(floatingControlFill, in: Circle())
            .overlay(
                Circle().stroke(
                    isActive ? skyBlueAccent.opacity(0.45) : floatingBorder,
                    lineWidth: 0.85
                )
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06),
                radius: 6,
                y: 2
            )
        }
        .buttonStyle(.plain)
        .help(helpText)
    }

    private var floatingSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.caption.weight(.medium))
                .foregroundStyle(secondaryInk)

            TextField("搜索历史对话与简报...", text: $searchQuery)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(primaryInk)
                .focused($isSearchFocused)

            if !searchQuery.isEmpty {
                Text("\(timelineItems.count) 条")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(secondaryInk)

                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(secondaryInk)
                }
                .buttonStyle(.plain)
            }

            Button("关闭") {
                withAnimation(.spring(duration: 0.22)) {
                    searchQuery = ""
                    isSearchVisible = false
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(secondaryInk)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(floatingControlFill, in: Capsule())
        .overlay(Capsule().stroke(floatingBorder, lineWidth: 0.8))
        .shadow(color: Color.black.opacity(0.06), radius: 10, y: 3)
        .padding(.horizontal, 18)
    }

    // MARK: - Timeline Items (Messages + Chronological Briefing Chips)

    private struct TimelineItem: Identifiable {
        enum Kind {
            case message(StreamMessage)
            case briefing(Briefing)
        }

        let id: String
        let timestamp: Date
        let kind: Kind
    }

    private var isSearching: Bool {
        !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var timelineItems: [TimelineItem] {
        var items: [TimelineItem] = []
        var lastMessageTimestamp: Date?
        for msg in state.messages {
            var ts = msg.createdAt
            if let prevTs = lastMessageTimestamp, ts <= prevTs {
                ts = prevTs.addingTimeInterval(0.001)
            }
            lastMessageTimestamp = ts
            items.append(
                TimelineItem(id: "msg-\(msg.id)", timestamp: ts, kind: .message(msg))
            )
        }

        // Collect deduplicated briefings and interleave chronologically
        var seenBriefingKeys = Set<String>()
        var briefings: [Briefing] = []
        let allCandidates: [Briefing] = [state.todayMorningBriefing, state.todayEveningBriefing]
            .compactMap { $0 } + state.briefingHistory

        for b in allCandidates {
            let dedupeKey = "\(b.briefingDate)-\(b.period.rawValue)"
            if !seenBriefingKeys.contains(dedupeKey) {
                seenBriefingKeys.insert(dedupeKey)
                briefings.append(b)
            }
        }

        // Only interleave briefings within or recent to the conversation span (or latest 6)
        let recentBriefings = briefings
            .sorted { $0.generatedAt > $1.generatedAt }
            .prefix(8)

        let earliestMessageDate = state.messages.map(\.createdAt).min()
        for b in recentBriefings {
            if let earliest = earliestMessageDate, b.generatedAt < earliest.addingTimeInterval(-86400) {
                continue
            }
            items.append(
                TimelineItem(id: "briefing-\(b.id)", timestamp: b.generatedAt, kind: .briefing(b))
            )
        }

        items.sort { $0.timestamp < $1.timestamp }

        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return items }

        return items.filter { item in
            switch item.kind {
            case let .message(msg):
                return msg.content.lowercased().contains(q)
            case let .briefing(b):
                return b.title.lowercased().contains(q)
                    || b.period.displayName.lowercased().contains(q)
                    || b.summaryMarkdown.lowercased().contains(q)
            }
        }
    }

    private func shouldShowTimestamp(at index: Int, in items: [TimelineItem]) -> Bool {
        if index == 0 { return true }
        let prev = items[index - 1].timestamp
        let curr = items[index].timestamp
        if !Calendar.current.isDate(prev, inSameDayAs: curr) {
            return true
        }
        return curr.timeIntervalSince(prev) >= 15 * 60
    }

    private func formattedTimestamp(_ date: Date) -> String {
        let cal = Calendar.current
        let timeStr = date.formatted(date: .omitted, time: .shortened)
        if cal.isDateInToday(date) {
            return "今天 \(timeStr)"
        } else if cal.isDateInYesterday(date) {
            return "昨天 \(timeStr)"
        } else {
            let dateStr = date.formatted(.dateTime.month().day())
            return "\(dateStr) \(timeStr)"
        }
    }

    private func macStreamScrollView(items: [TimelineItem]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    Color.clear
                        .frame(height: isSearchVisible ? 118 : 74)

                    if let err = state.errorBanner {
                        errorBannerView(err)
                    }

                    if items.isEmpty && !state.isLoadingInitial {
                        if isSearching {
                            emptySearchView
                        } else {
                            emptyWelcomeCard
                        }
                    } else {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            if shouldShowTimestamp(at: index, in: items) {
                                Text(formattedTimestamp(item.timestamp))
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(secondaryInk.opacity(0.85))
                                    .frame(maxWidth: .infinity)
                                    .padding(.top, index == 0 ? 2 : 10)
                                    .padding(.bottom, 2)
                            }

                            switch item.kind {
                            case let .message(msg):
                                macMessageRow(msg)
                                    .id(item.id)
                            case let .briefing(briefing):
                                inlineBriefingChip(briefing)
                                    .id(item.id)
                            }
                        }
                    }

                    Color.clear
                        .frame(height: pendingAttachments.isEmpty ? 84 : 154)
                        .id("mac-stream-bottom-anchor")
                        .onAppear { isNearBottom = true }
                        .onDisappear { isNearBottom = false }
                }
                .padding(.horizontal, 18)
                .frame(maxWidth: isRightPaneVisible ? .infinity : 760)
                .frame(maxWidth: .infinity)
            }
            .onChange(of: state.messages.count) { _, _ in
                guard !isSearching else { return }
                isNearBottom = true
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo("mac-stream-bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: state.messages.last?.content) { _, _ in
                guard !isSearching, isNearBottom else { return }
                let now = Date()
                guard now.timeIntervalSince(lastAutoScrollAt) >= 0.12 else { return }
                lastAutoScrollAt = now
                proxy.scrollTo("mac-stream-bottom-anchor", anchor: .bottom)
            }
            .onChange(of: state.pendingStreamAttachments) { _, incoming in
                guard !incoming.isEmpty else { return }
                let remaining = max(0, maxAttachmentCount - pendingAttachments.count)
                if remaining > 0 {
                    pendingAttachments.append(contentsOf: incoming.prefix(remaining))
                }
                state.pendingStreamAttachments = []
                isComposerFocused = true
            }
            .onChange(of: state.navigateToStreamTrigger) { _, _ in
                isComposerFocused = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                    isComposerFocused = true
                }
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo("mac-stream-bottom-anchor", anchor: .bottom)
                }
            }
            .onAppear {
                proxy.scrollTo("mac-stream-bottom-anchor", anchor: .bottom)
            }
        }
    }

    // MARK: - Message Bubbles (Matching Reference Card Style)

    @ViewBuilder
    private func macMessageRow(_ message: StreamMessage) -> some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 56)
                VStack(alignment: .trailing, spacing: 6) {
                    if let attachments = message.metadata.attachments, !attachments.isEmpty {
                        let imageAttachments = attachments.filter { $0.kind == .image }
                        let fileAttachments = attachments.filter { $0.kind != .image }

                        if !imageAttachments.isEmpty {
                            HStack(spacing: 6) {
                                ForEach(imageAttachments) { att in
                                    MacMessageImageAttachmentView(
                                        attachment: att,
                                        state: state,
                                        isCompactGrid: imageAttachments.count > 1,
                                        cardFill: assistantCardFill,
                                        borderColor: floatingBorder,
                                        primaryInk: primaryInk,
                                        accent: skyBlueAccent
                                    ) { data in
                                        if let url = state.exportAttachmentImageToTempFile(attachment: att, data: data) {
                                            previewArtifactURL = url
                                        }
                                    }
                                }
                            }
                        }

                        if !fileAttachments.isEmpty {
                            VStack(alignment: .trailing, spacing: 5) {
                                ForEach(fileAttachments) { att in
                                    HStack(spacing: 6) {
                                        Image(systemName: "doc.text")
                                            .font(.caption)
                                            .foregroundStyle(skyBlueAccent)
                                        Text(att.filename)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(primaryInk)
                                            .lineLimit(1)
                                    }
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 6)
                                    .background(assistantCardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .shadow(color: Color.black.opacity(0.03), radius: 4, y: 1)
                                }
                            }
                        }
                    }

                    if let reply = message.metadata.replyTo {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(skyBlueAccent)
                                .frame(width: 2.5, height: 14)
                            Text("\(reply.role == .user ? "你" : "Nomi")：\(reply.content)")
                                .font(.caption)
                                .foregroundStyle(secondaryInk)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(assistantCardFill.opacity(0.85), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    }

                    if !message.content.isEmpty {
                        Text(NomiMarkdownView.styledInlineMarkdown(message.content))
                            .font(.system(size: 14.5))
                            .lineSpacing(4)
                            .foregroundStyle(primaryInk)
                            .textSelection(.enabled)
                            .padding(.horizontal, 15)
                            .padding(.vertical, 11)
                            .background(
                                userCardFill,
                                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                            )
                            .shadow(
                                color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.03),
                                radius: 6,
                                y: 2
                            )
                            .contextMenu {
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(message.content, forType: .string)
                                    state.showToast("已复制")
                                } label: {
                                    Label("复制", systemImage: "doc.on.doc")
                                }
                                Button {
                                    replyingToMessage = message
                                    isComposerFocused = true
                                } label: {
                                    Label("回复", systemImage: "arrowshape.turn.up.left")
                                }
                                if !message.id.hasPrefix("streaming-") && !message.id.hasPrefix("remote-") {
                                    Divider()
                                    Button(role: .destructive) {
                                        Task { await state.deleteMessage(message) }
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                    }
                }
            }
        } else {
            HStack {
                VStack(alignment: .leading, spacing: 10) {
                    if let usedSkills = message.metadata.usedSkills, !usedSkills.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(usedSkills) { sk in
                                Button {
                                    inspectedSkillMessageID = message.id
                                    inspectedSkill = sk
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: "wand.and.stars")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(sk.displayName)
                                            .font(.caption2.weight(.medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(skyBlueAccent)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(skyBlueAccent.opacity(0.12), in: Capsule())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .popover(item: Binding(
                            get: { inspectedSkillMessageID == message.id ? inspectedSkill : nil },
                            set: { if $0 == nil { inspectedSkill = nil; inspectedSkillMessageID = nil } }
                        )) { sk in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Image(systemName: "wand.and.stars")
                                        .foregroundStyle(skyBlueAccent)
                                    Text(sk.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(primaryInk)
                                    Text("/\(sk.slug)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(secondaryInk)
                                }
                                Text(sk.triggerMode == "explicit" ? "触发方式：手动指定" : "触发方式：自动按需匹配")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(skyBlueAccent)
                                if !sk.description.isEmpty {
                                    Text(sk.description)
                                        .font(.caption)
                                        .foregroundStyle(secondaryInk)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(14)
                            .frame(maxWidth: 280, alignment: .leading)
                        }
                    }

                    if message.content.isEmpty {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            if let usedSkills = message.metadata.usedSkills, !usedSkills.isEmpty {
                                Text("正在使用技能：\(usedSkills.map(\.displayName).joined(separator: "、"))...")
                                    .font(.footnote)
                                    .foregroundStyle(secondaryInk)
                            } else {
                                Text("Nomi 正在思考...")
                                    .font(.footnote)
                                    .foregroundStyle(secondaryInk)
                            }
                        }
                        .padding(.vertical, 2)
                    } else {
                        NomiMarkdownView(markdown: message.content)
                    }

                    if let musicTracks = message.metadata.musicTracks, !musicTracks.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(musicTracks) { track in
                                MusicTrackCardView(track: track, state: state)
                            }
                        }
                        .padding(.top, 2)
                    }

                    if let vodItems = message.metadata.vodItems, !vodItems.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(vodItems) { vodItem in
                                VodMediaCardView(item: vodItem, state: state)
                            }
                        }
                        .padding(.top, 2)
                    }

                    if let artifacts = message.metadata.artifacts, !artifacts.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(artifacts) { artifact in
                                macArtifactCard(artifact)
                            }
                        }
                        .padding(.top, 2)
                    }

                    if let actions = message.metadata.clientActions, !actions.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(actions) { action in
                                macActionCard(action, message: message)
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(
                    assistantCardFill,
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(
                            colorScheme == .dark ? Color.white.opacity(0.06) : Color.white.opacity(0.75),
                            lineWidth: 0.6
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.045),
                    radius: 8,
                    y: 2
                )
                .frame(maxWidth: 520, alignment: .leading)
                .contextMenu {
                    if !message.content.isEmpty {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(message.content, forType: .string)
                            state.showToast("已复制")
                        } label: {
                            Label("复制", systemImage: "doc.on.doc")
                        }
                        Button {
                            replyingToMessage = message
                            isComposerFocused = true
                        } label: {
                            Label("回复", systemImage: "arrowshape.turn.up.left")
                        }
                    }
                    if !message.id.hasPrefix("streaming-") && !message.id.hasPrefix("remote-") {
                        Divider()
                        Button(role: .destructive) {
                            Task { await state.deleteMessage(message) }
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                    }
                }

                Spacer(minLength: 32)
            }
        }
    }

    private func macActionCard(_ action: NomiClientAction, message: StreamMessage) -> some View {
        let isDone = state.executedActionIDs.contains(action.id)
        let isCalendar = action.action == "create_calendar_event"
        let isPhotoAction = action.action == "search_photos" || action.action == "save_photo"
        let iconName: String = {
            if isCalendar { return "calendar.badge.plus" }
            if action.action == "search_photos" { return "photo.on.rectangle.angled" }
            if action.action == "save_photo" { return "square.and.arrow.down" }
            return "checklist"
        }()

        return HStack(spacing: 10) {
            Image(systemName: iconName)
                .font(.body.weight(.medium))
                .foregroundStyle(skyBlueAccent)

            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(primaryInk)
                if isPhotoAction {
                    Text("请在 iPhone 端 Nomi 中操作本地相册")
                        .font(.caption)
                        .foregroundStyle(secondaryInk)
                } else {
                    let subtitleParts = [
                        action.startAt?.trimmingCharacters(in: .whitespacesAndNewlines),
                        action.calendarName?.trimmingCharacters(in: .whitespacesAndNewlines),
                    ].compactMap { $0 }.filter { !$0.isEmpty }
                    if !subtitleParts.isEmpty {
                        Text(subtitleParts.joined(separator: " · "))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(secondaryInk)
                    }
                }
            }

            Spacer(minLength: 8)

            if !isPhotoAction {
                Button {
                    Task { await state.executeClientAction(action, message: message) }
                } label: {
                    Text(isDone ? "已写入" : "添加到系统")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            isDone ? Color.gray.opacity(0.2) : skyBlueAccent,
                            in: Capsule()
                        )
                        .foregroundStyle(isDone ? secondaryInk : Color.white)
                }
                .buttonStyle(.plain)
                .disabled(isDone)
            }
        }
        .padding(11)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.05) : Color(red: 0.955, green: 0.968, blue: 0.980),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
    }

    private func macArtifactCard(_ artifact: GeneratedArtifact) -> some View {
        let isDownloading = downloadingArtifactID == artifact.id
        let lower = artifact.filename.lowercased()
        let iconName = lower.hasSuffix(".pdf")
            ? "doc.richtext"
            : ((lower.hasSuffix(".xlsx") || lower.hasSuffix(".csv")) ? "tablecells" : "doc.text")

        return HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(skyBlueAccent.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: iconName)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(skyBlueAccent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(artifact.filename)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(primaryInk)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if artifact.sizeBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(artifact.sizeBytes), countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(secondaryInk)
                    }
                    if !artifact.skillSlug.isEmpty {
                        Text("由 /\(artifact.skillSlug) 生成")
                            .font(.caption2)
                            .foregroundStyle(secondaryInk)
                    }
                }
            }

            Spacer(minLength: 8)

            Button {
                openArtifact(artifact)
            } label: {
                if isDownloading {
                    ProgressView()
                        .controlSize(.mini)
                        .frame(width: 44, height: 22)
                } else {
                    Text("预览")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(skyBlueAccent, in: Capsule())
                        .foregroundStyle(Color.white)
                }
            }
            .buttonStyle(.plain)
            .disabled(isDownloading)
        }
        .padding(11)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.05) : Color(red: 0.955, green: 0.968, blue: 0.980),
            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
        )
    }

    // MARK: - Inline Briefing Pill Card (e.g. "早间简报 · 12月23日")

    private func inlineBriefingChip(_ briefing: Briefing) -> some View {
        let isMorning = briefing.period == .morning

        return HStack {
            Button {
                onOpenBriefing(briefing)
            } label: {
                HStack(spacing: 11) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                LinearGradient(
                                    colors: isMorning
                                        ? [Color(red: 0.85, green: 0.93, blue: 0.99), Color(red: 0.99, green: 0.91, blue: 0.78)]
                                        : [Color(red: 0.87, green: 0.85, blue: 0.96), Color(red: 0.98, green: 0.85, blue: 0.78)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )
                            )
                            .frame(width: 32, height: 32)

                        Image(systemName: isMorning ? "sun.horizon.fill" : "sunset.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(
                                isMorning
                                    ? Color(red: 0.94, green: 0.56, blue: 0.16)
                                    : Color(red: 0.86, green: 0.39, blue: 0.28)
                            )
                    }

                    Text("\(briefing.period.displayName) · \(formattedBriefingMonthDay(briefing.briefingDate))")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(primaryInk)

                    if !briefing.isRead {
                        Circle()
                            .fill(skyBlueAccent)
                            .frame(width: 6, height: 6)
                    }
                }
                .padding(.leading, 12)
                .padding(.trailing, 18)
                .padding(.vertical, 11)
                .background(
                    assistantCardFill,
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            colorScheme == .dark ? Color.white.opacity(0.07) : Color.white.opacity(0.85),
                            lineWidth: 0.7
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.045),
                    radius: 8,
                    y: 2
                )
            }
            .buttonStyle(.plain)

            Spacer()
        }
    }

    private func formattedBriefingMonthDay(_ dateKey: String) -> String {
        let parts = dateKey.split(separator: "-")
        if parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) {
            return "\(m)月\(d)日"
        }
        return dateKey
    }

    // MARK: - Empty & Error States

    private func errorBannerView(_ message: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(NomiTheme.accent)
            Text(message)
                .font(.caption)
                .foregroundStyle(primaryInk)
                .lineLimit(2)
            Spacer()
            Button {
                state.errorBanner = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(secondaryInk)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(assistantCardFill, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(NomiTheme.accent.opacity(0.35), lineWidth: 0.8)
        )
    }

    private var emptySearchView: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(secondaryInk.opacity(0.6))
            Text("没有找到包含「\(searchQuery)」的对话或简报")
                .font(.subheadline)
                .foregroundStyle(secondaryInk)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }

    private var emptyWelcomeCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("你好，\(state.preferences.userName)")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(primaryInk)

            Text("我是 Nomi。随时告诉我你的日程安排、近期想法、想记住的习惯或需要跟进的事，右侧 Today 面板也会每天为你整理早晚简报。")
                .font(.subheadline)
                .lineSpacing(4)
                .foregroundStyle(secondaryInk)

            VStack(alignment: .leading, spacing: 8) {
                quickSuggestionChip("帮我梳理一下今天最重要的三件事")
                quickSuggestionChip("记住：我习惯每天早上 8 点看简报，偏好简洁结论")
                quickSuggestionChip("帮我明天下午 3 点安排一个 1 小时的项目复盘日程")
            }
            .padding(.top, 2)
        }
        .padding(20)
        .frame(maxWidth: 480, alignment: .leading)
        .background(assistantCardFill, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.045), radius: 10, y: 3)
    }

    private func quickSuggestionChip(_ text: String) -> some View {
        Button {
            submitComposer(overrideText: text)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "arrow.up.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(skyBlueAccent)
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(primaryInk)
                    .multilineTextAlignment(.leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.06) : Color(red: 0.945, green: 0.958, blue: 0.972),
                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Floating Bottom Composer Bar

    private var floatingComposerBar: some View {
        VStack(spacing: 0) {
            // Subtle bottom scrim fade
            LinearGradient(
                stops: [
                    .init(color: paneBackground.opacity(0.0), location: 0.0),
                    .init(color: paneBackground.opacity(0.88), location: 0.55),
                    .init(color: paneBackground, location: 1.0),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 18)
            .allowsHitTesting(false)

            VStack(alignment: .leading, spacing: 8) {
                if isSlashPopupVisible {
                    SlashSkillSuggestionPopup(
                        skills: slashSkillSuggestions,
                        query: activeSlashQuery ?? "",
                        highlightedIndex: $slashHighlightIndex
                    ) { skill in
                        applySlashSuggestion(skill)
                    }
                    .padding(.leading, 50)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                }

                if !selectedSkillSlugs.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(selectedSkillSlugs, id: \.self) { slug in
                                let displayName = state.skills.first(where: { $0.slug == slug })?.displayName ?? slug
                                HStack(spacing: 5) {
                                    Image(systemName: "wand.and.stars")
                                        .font(.caption2.weight(.semibold))
                                    Text(displayName)
                                        .font(.caption.weight(.medium))
                                    Button {
                                        selectedSkillSlugs.removeAll { $0 == slug }
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.system(size: 9, weight: .bold))
                                    }
                                    .buttonStyle(.plain)
                                }
                                .foregroundStyle(skyBlueAccent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(skyBlueAccent.opacity(0.14), in: Capsule())
                            }
                        }
                        .padding(.horizontal, 50)
                        .padding(.top, 2)
                    }
                }

                if let replying = replyingToMessage {
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(skyBlueAccent)
                            .frame(width: 3, height: 18)
                        Text("\(replying.role == .user ? "你" : "Nomi")：\(replying.content)")
                            .font(.caption)
                            .foregroundStyle(secondaryInk)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            replyingToMessage = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(secondaryInk)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("取消回复")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(assistantCardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(floatingBorder, lineWidth: 0.6))
                    .padding(.horizontal, 48)
                }

                if !pendingAttachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(pendingAttachments) { attachment in
                                pendingAttachmentChip(attachment)
                            }
                        }
                        .padding(.horizontal, 48)
                        .padding(.top, 4)
                    }
                }

                HStack(alignment: .bottom, spacing: 10) {
                    // Standalone Lightbulb Quick-Action Circular Button (matching screenshot!)
                    Menu {
                        Button {
                            submitComposer(overrideText: "帮我梳理今天最重要的三件事和待办收尾")
                        } label: {
                            Label("梳理今日重点", systemImage: "checklist")
                        }

                        Button {
                            submitComposer(overrideText: "结合我最近的健康和睡眠数据，给点今天的精力安排建议")
                        } label: {
                            Label("健康与精力建议", systemImage: "heart")
                        }

                        Divider()

                        Button {
                            Task { await state.generateBriefing(period: .morning) }
                        } label: {
                            Label("生成早间简报", systemImage: "sun.horizon")
                        }

                        Button {
                            Task { await state.generateBriefing(period: .evening) }
                        } label: {
                            Label("生成晚间简报", systemImage: "moon.stars")
                        }

                        Button {
                            Task { await state.syncSystemCalendar(requestPermissionIfNeeded: true) }
                        } label: {
                            Label("同步系统日历与提醒", systemImage: "calendar.badge.clock")
                        }
                    } label: {
                        Image(systemName: "lightbulb")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(primaryInk)
                            .frame(width: 40, height: 40)
                            .background(floatingControlFill, in: Circle())
                            .overlay(Circle().stroke(floatingBorder, lineWidth: 0.85))
                            .shadow(
                                color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06),
                                radius: 8,
                                y: 3
                            )
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .frame(width: 40, height: 40)
                    .help("快捷灵感与指令")

                    // Floating Capsule Input Pill
                    HStack(alignment: .bottom, spacing: 8) {
                        Menu {
                            if !state.enabledSkills.isEmpty {
                                Button {
                                    openSkillPopupFromMenu()
                                } label: {
                                    Label("添加技能", systemImage: "wand.and.stars")
                                }
                                Divider()
                            }
                            Button {
                                showPhotoPicker = true
                            } label: {
                                Label("选择图片", systemImage: "photo")
                            }
                            Button {
                                showFileImporter = true
                            } label: {
                                Label("选择文件", systemImage: "doc")
                            }
                        } label: {
                            Group {
                                if isProcessingAttachment {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Image(systemName: "plus")
                                        .font(.system(size: 16, weight: .medium))
                                        .foregroundStyle(secondaryInk)
                                }
                            }
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                        }
                        .menuStyle(.button)
                        .buttonStyle(.plain)
                        .menuIndicator(.hidden)
                        .frame(width: 30, height: 30)
                        .disabled(isProcessingAttachment)
                        .help("添加技能、图片或文件")

                        TextField(
                            sendWithCommandEnter ? "和 Nomi 聊天，输入 / 调用技能（⌘↩ 发送）" : "和 Nomi 聊天，输入 / 调用技能",
                            text: composerBinding(for: composerResetID),
                            axis: .vertical
                        )
                        .id(composerResetID)
                        .textFieldStyle(.plain)
                        .lineLimit(1...5)
                        .font(.system(size: 14.5))
                        .foregroundStyle(primaryInk)
                        .focused($isComposerFocused)
                        .padding(.vertical, 6)
                        .onKeyPress(.upArrow) {
                            guard isSlashPopupVisible, !slashSkillSuggestions.isEmpty else { return .ignored }
                            slashHighlightIndex = (slashHighlightIndex - 1 + slashSkillSuggestions.count) % slashSkillSuggestions.count
                            return .handled
                        }
                        .onKeyPress(.downArrow) {
                            guard isSlashPopupVisible, !slashSkillSuggestions.isEmpty else { return .ignored }
                            slashHighlightIndex = (slashHighlightIndex + 1) % slashSkillSuggestions.count
                            return .handled
                        }
                        .onKeyPress(.escape) {
                            guard isSlashPopupVisible else { return .ignored }
                            forceShowSkillPopup = false
                            dismissedSlashText = state.composerText
                            return .handled
                        }
                        .onKeyPress(.tab) {
                            guard isSlashPopupVisible, !slashSkillSuggestions.isEmpty else { return .ignored }
                            let idx = min(max(slashHighlightIndex, 0), slashSkillSuggestions.count - 1)
                            applySlashSuggestion(slashSkillSuggestions[idx])
                            return .handled
                        }
                        .onKeyPress(keys: [.return]) { press in
                            if isSlashPopupVisible && press.modifiers.isEmpty && !slashSkillSuggestions.isEmpty {
                                let idx = min(max(slashHighlightIndex, 0), slashSkillSuggestions.count - 1)
                                applySlashSuggestion(slashSkillSuggestions[idx])
                                return .handled
                            }
                            if press.modifiers.contains(.command) {
                                submitComposer()
                                return .handled
                            }
                            if !sendWithCommandEnter && press.modifiers.isEmpty {
                                submitComposer()
                                return .handled
                            }
                            return .ignored
                        }
                        .onSubmit {
                            if isSlashPopupVisible && !slashSkillSuggestions.isEmpty {
                                let idx = min(max(slashHighlightIndex, 0), slashSkillSuggestions.count - 1)
                                applySlashSuggestion(slashSkillSuggestions[idx])
                                return
                            }
                            if !sendWithCommandEnter {
                                submitComposer()
                            }
                        }

                        Button {
                            submitComposer()
                        } label: {
                            Image(systemName: state.isStreaming ? "ellipsis" : "arrow.up")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(Color.white)
                                .frame(width: 30, height: 30)
                                .background(
                                    canSend ? skyBlueAccent : secondaryInk.opacity(0.35),
                                    in: Circle()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(!canSend)
                        .keyboardShortcut(.return, modifiers: .command)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        floatingControlFill,
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(floatingBorder, lineWidth: 0.85)
                    )
                    .shadow(
                        color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06),
                        radius: 10,
                        y: 3
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 14)
            .frame(maxWidth: isRightPaneVisible ? .infinity : 760)
            .frame(maxWidth: .infinity)
            .background(paneBackground.opacity(0.92))
        }
    }

    // MARK: - Attachments Helpers

    @ViewBuilder
    private func pendingAttachmentChip(_ attachment: StreamAttachmentInput) -> some View {
        ZStack(alignment: .topTrailing) {
            if attachment.kind == .image, let data = attachment.previewData, let nsImage = NSImage(data: data) {
                Image(nsImage: nsImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 52, height: 52)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(floatingBorder, lineWidth: 0.75)
                    )
            } else {
                HStack(spacing: 6) {
                    Image(systemName: attachment.kind == .image ? "photo" : "doc.text")
                        .font(.caption)
                        .foregroundStyle(skyBlueAccent)
                    Text(attachment.filename)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(primaryInk)
                        .lineLimit(1)
                        .frame(maxWidth: 120, alignment: .leading)
                }
                .padding(.leading, 10)
                .padding(.trailing, 22)
                .padding(.vertical, 8)
                .background(assistantCardFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(floatingBorder, lineWidth: 0.75)
                )
            }

            Button {
                pendingAttachments.removeAll { $0.id == attachment.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(secondaryInk)
                    .background(assistantCardFill, in: Circle())
            }
            .buttonStyle(.plain)
            .offset(x: 4, y: -4)
        }
        .padding(.trailing, 4)
        .padding(.top, 4)
    }

    private var canSend: Bool {
        !state.isStreaming
            && !isProcessingAttachment
            && (!state.composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pendingAttachments.isEmpty)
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
        let attachmentsToSend = overrideText == nil ? pendingAttachments : []
        let skillsToSend = overrideText == nil ? selectedSkillSlugs : []
        guard (!trimmed.isEmpty || !attachmentsToSend.isEmpty), !state.isStreaming else { return }

        let replyTarget = overrideText == nil ? replyingToMessage : nil
        composerResetID = UUID()
        state.composerText = ""
        forceShowSkillPopup = false
        dismissedSlashText = nil
        if overrideText == nil {
            pendingAttachments = []
            selectedSkillSlugs = []
            replyingToMessage = nil
        }

        Task { @MainActor in
            isComposerFocused = true
        }

        Task {
            await state.sendMessage(
                trimmed,
                attachments: attachmentsToSend,
                explicitSkillSlugs: skillsToSend,
                replyTo: replyTarget
            )
        }
    }

    private var activeSlashQuery: String? {
        guard dismissedSlashText != state.composerText else { return nil }
        return SlashSkillMatcher.activeQuery(in: state.composerText)
    }

    private var slashSkillSuggestions: [NomiSkill] {
        guard activeSlashQuery != nil || forceShowSkillPopup else { return [] }
        return SlashSkillMatcher.matchingSkills(
            in: state.enabledSkills,
            query: activeSlashQuery ?? "",
            excluding: selectedSkillSlugs,
            limit: 12
        )
    }

    private var isSlashPopupVisible: Bool {
        (activeSlashQuery != nil || forceShowSkillPopup) && !slashSkillSuggestions.isEmpty
    }

    private func openSkillPopupFromMenu() {
        dismissedSlashText = nil
        slashHighlightIndex = 0
        withAnimation(.easeOut(duration: 0.15)) {
            forceShowSkillPopup = true
        }
        Task { @MainActor in
            isComposerFocused = true
        }
    }

    private func applySlashSuggestion(_ skill: NomiSkill) {
        if SlashSkillMatcher.activeQuery(in: state.composerText) != nil {
            state.composerText = SlashSkillMatcher.strippingActiveSlashToken(from: state.composerText)
        }
        forceShowSkillPopup = false
        dismissedSlashText = nil
        slashHighlightIndex = 0
        toggleExplicitSkill(skill.slug, forceSelect: true)
        Task { @MainActor in
            isComposerFocused = true
        }
    }

    private func toggleExplicitSkill(_ slug: String, forceSelect: Bool = false) {
        if let idx = selectedSkillSlugs.firstIndex(of: slug) {
            if !forceSelect {
                selectedSkillSlugs.remove(at: idx)
            }
        } else {
            if selectedSkillSlugs.count >= 2 {
                selectedSkillSlugs.removeFirst()
            }
            selectedSkillSlugs.append(slug)
        }
    }

    private func openArtifact(_ artifact: GeneratedArtifact) {
        guard downloadingArtifactID == nil else { return }
        Task {
            downloadingArtifactID = artifact.id
            defer { downloadingArtifactID = nil }
            do {
                let localURL = try await state.downloadArtifactToTempFile(artifact)
                previewArtifactURL = localURL
            } catch {
                state.errorBanner = "下载文件失败：\(error.localizedDescription)"
            }
        }
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        isProcessingAttachment = true
        defer { isProcessingAttachment = false }

        for (index, item) in items.enumerated() {
            guard pendingAttachments.count < maxAttachmentCount else { break }
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self) else { continue }
                let (encodedData, mimeType, ext) = Self.prepareImageData(rawData)
                if encodedData.count > maxFileBytes {
                    state.errorBanner = "图片过大（超过 10 MB），请换一张图片"
                    continue
                }
                let filename = "photo-\(Int(Date().timeIntervalSince1970))-\(index + 1).\(ext)"
                let attachment = StreamAttachmentInput(
                    kind: .image,
                    filename: filename,
                    mimeType: mimeType,
                    dataBase64: encodedData.base64EncodedString(),
                    sizeBytes: encodedData.count,
                    previewData: encodedData
                )
                pendingAttachments.append(attachment)
            } catch {
                state.errorBanner = "读取图片失败：\(error.localizedDescription)"
            }
        }
    }

    private func handleFileImport(_ result: Result<[URL], Error>) {
        switch result {
        case let .failure(error):
            state.errorBanner = "选择文件失败：\(error.localizedDescription)"
        case let .success(urls):
            Task {
                await importFileURLs(urls)
            }
        }
    }

    @discardableResult
    private func handlePasteFromGeneralPasteboard() -> Bool {
        let pasteboard = NSPasteboard.general

        // 1. Prioritize file URLs copied from Finder or Photos (Finder also puts filename text & icon TIFF on pasteboard)
        let fileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL])?.filter(\.isFileURL) ?? []

        if !fileURLs.isEmpty {
            isComposerFocused = true
            Task {
                await importFileURLs(fileURLs)
            }
            return true
        }

        // 2. If pasteboard has non-empty plain text (e.g. spreadsheet cells or rich text), let TextField paste text
        if let plainText = pasteboard.string(forType: .string),
           !plainText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }

        // 3. Extract raw image payloads (screenshots, browser "Copy Image", Preview, etc.)
        let imagePayloads = Self.extractImagePayloads(from: pasteboard)
        guard !imagePayloads.isEmpty else { return false }

        isComposerFocused = true
        Task {
            await importPastedImages(imagePayloads)
        }
        return true
    }

    private func importPastedImages(_ imageDatas: [Data]) async {
        isProcessingAttachment = true
        defer { isProcessingAttachment = false }

        let timestamp = Int(Date().timeIntervalSince1970)
        for (index, rawData) in imageDatas.enumerated() {
            guard pendingAttachments.count < maxAttachmentCount else {
                state.errorBanner = "最多可同时添加 \(maxAttachmentCount) 个附件"
                break
            }
            let (encodedData, mimeType, ext) = Self.prepareImageData(rawData)
            if encodedData.count > maxFileBytes {
                state.errorBanner = "图片过大（超过 10 MB），请换一张图片"
                continue
            }
            let suffix = imageDatas.count > 1 ? "-\(index + 1)" : ""
            let filename = "pasted-image-\(timestamp)\(suffix).\(ext)"
            pendingAttachments.append(
                StreamAttachmentInput(
                    kind: .image,
                    filename: filename,
                    mimeType: mimeType,
                    dataBase64: encodedData.base64EncodedString(),
                    sizeBytes: encodedData.count,
                    previewData: encodedData
                )
            )
        }
    }

    private func importFileURLs(_ urls: [URL]) async {
        isProcessingAttachment = true
        defer { isProcessingAttachment = false }

        for url in urls {
            guard pendingAttachments.count < maxAttachmentCount else {
                state.errorBanner = "最多可同时添加 \(maxAttachmentCount) 个附件"
                break
            }
            let accessed = url.startAccessingSecurityScopedResource()
            defer {
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
                if values?.isDirectory == true {
                    state.errorBanner = "暂不支持添加文件夹「\(url.lastPathComponent)」，请选择具体文件"
                    continue
                }

                let rawData = try Data(contentsOf: url)
                let utType = UTType(filenameExtension: url.pathExtension)
                let mimeType = utType?.preferredMIMEType ?? "application/octet-stream"
                let isImage = utType?.conforms(to: .image) == true || mimeType.hasPrefix("image/")
                if isImage {
                    let (encodedData, finalMime, _) = Self.prepareImageData(rawData)
                    if encodedData.count > maxFileBytes {
                        state.errorBanner = "图片 \(url.lastPathComponent) 超过 10 MB 限制"
                        continue
                    }
                    pendingAttachments.append(
                        StreamAttachmentInput(
                            kind: .image,
                            filename: url.lastPathComponent,
                            mimeType: finalMime,
                            dataBase64: encodedData.base64EncodedString(),
                            sizeBytes: encodedData.count,
                            previewData: encodedData
                        )
                    )
                } else {
                    if rawData.count > maxFileBytes {
                        state.errorBanner = "文件 \(url.lastPathComponent) 超过 10 MB 限制"
                        continue
                    }
                    let isTextLike = utType?.conforms(to: .text) == true
                        || utType?.conforms(to: .sourceCode) == true
                        || utType?.conforms(to: .json) == true
                        || utType?.conforms(to: .xml) == true
                        || mimeType.hasPrefix("text/")
                    let extractedText = isTextLike ? String(data: rawData, encoding: .utf8) : nil
                    pendingAttachments.append(
                        StreamAttachmentInput(
                            kind: .file,
                            filename: url.lastPathComponent,
                            mimeType: mimeType,
                            dataBase64: extractedText == nil ? rawData.base64EncodedString() : "",
                            textContent: extractedText,
                            sizeBytes: rawData.count
                        )
                    )
                }
            } catch {
                state.errorBanner = "读取文件 \(url.lastPathComponent) 失败：\(error.localizedDescription)"
            }
        }
    }

    private static func extractImagePayloads(from pasteboard: NSPasteboard) -> [Data] {
        let preferredTypes: [NSPasteboard.PasteboardType] = [
            .png,
            NSPasteboard.PasteboardType(UTType.jpeg.identifier),
            NSPasteboard.PasteboardType(UTType.heic.identifier),
            NSPasteboard.PasteboardType(UTType.gif.identifier),
            NSPasteboard.PasteboardType(UTType.webP.identifier),
            .tiff,
        ]

        var results: [Data] = []
        if let items = pasteboard.pasteboardItems {
            for item in items {
                var matchedData: Data?
                for type in preferredTypes {
                    if let data = item.data(forType: type), !data.isEmpty {
                        matchedData = data
                        break
                    }
                }
                if let matchedData {
                    results.append(matchedData)
                }
            }
        }

        if results.isEmpty,
           let nsImage = NSImage(pasteboard: pasteboard),
           let tiffData = nsImage.tiffRepresentation,
           !tiffData.isEmpty {
            results.append(tiffData)
        }
        return results
    }

    private static func prepareImageData(_ rawData: Data, maxDimension: CGFloat = 1600) -> (Data, String, String) {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, nil) else {
            return (rawData, "image/jpeg", "jpg")
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension),
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return (rawData, "image/jpeg", "jpg")
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return (rawData, "image/jpeg", "jpg")
        }
        let destProps: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
        CGImageDestinationAddImage(destination, cgImage, destProps as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            return (rawData, "image/jpeg", "jpg")
        }
        return (output as Data, "image/jpeg", "jpg")
    }
}

// MARK: - Right Pane Stage (Today / 记忆 / Nomi)

private struct MacRightStageView: View {
    @Bindable var state: NomiAppState
    @Binding var selectedTab: MacRightPaneTab
    let tabNamespace: Namespace.ID
    let briefingSelectionTrigger: Int
    let targetBriefingDateKey: String?
    let targetBriefingPeriod: BriefingPeriod?
    let onCollapseRightPane: () -> Void
    let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack(alignment: .top) {
            // Active Right Tab Content
            Group {
                switch selectedTab {
                case .today:
                    TodayView(
                        state: state,
                        isEmbeddedInMacSplit: true,
                        externalSelectionTrigger: briefingSelectionTrigger,
                        externalDateKey: targetBriefingDateKey,
                        externalPeriod: targetBriefingPeriod,
                        onOpenMemories: {
                            withAnimation(.spring(duration: 0.25)) {
                                selectedTab = .memories
                            }
                        },
                        onOpenSettings: onOpenSettings
                    )
                case .memories:
                    MemoryDrawerView(
                        state: state,
                        isEmbedded: true,
                        embeddedTopPadding: 60
                    )
                case .nomi:
                    MacNomiHubView(
                        state: state,
                        onOpenToday: {
                            withAnimation(.spring(duration: 0.25)) {
                                selectedTab = .today
                            }
                        },
                        onOpenMemories: {
                            withAnimation(.spring(duration: 0.25)) {
                                selectedTab = .memories
                            }
                        },
                        onOpenSettings: onOpenSettings
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .environment(\.macRightPaneTopInset, 60)

            // Floating Top Center Segmented Pill + Top-Right Collapse Button
            ZStack {
                // Centered 3-tab frosted pill ("Today | 记忆 | Nomi")
                HStack(spacing: 4) {
                    ForEach(MacRightPaneTab.allCases) { tab in
                        let isSelected = selectedTab == tab
                        Button {
                            withAnimation(.spring(duration: 0.26, bounce: 0.12)) {
                                selectedTab = tab
                            }
                        } label: {
                            Text(tab.title)
                                .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(
                                    isSelected
                                        ? (colorScheme == .dark ? Color.white : Color(red: 0.10, green: 0.11, blue: 0.13))
                                        : (colorScheme == .dark ? Color.white.opacity(0.68) : Color(red: 0.30, green: 0.33, blue: 0.38))
                                )
                                .padding(.horizontal, 16)
                                .padding(.vertical, 7)
                                .background {
                                    if isSelected {
                                        Capsule()
                                            .fill(
                                                colorScheme == .dark
                                                    ? Color.white.opacity(0.18)
                                                    : Color(red: 0.90, green: 0.92, blue: 0.95).opacity(0.95)
                                            )
                                            .matchedGeometryEffect(id: "mac-right-tab-pill", in: tabNamespace)
                                    }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(4)
                .background(
                    colorScheme == .dark
                        ? Color(red: 0.15, green: 0.17, blue: 0.20).opacity(0.86)
                        : Color.white.opacity(0.86),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(
                        colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.95),
                        lineWidth: 0.9
                    )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.08),
                    radius: 12,
                    y: 4
                )

                // Top-Right Sidebar Collapse Button
                HStack {
                    Spacer()
                    Button(action: onCollapseRightPane) {
                        Image(systemName: "sidebar.right")
                            .font(.system(size: 14.5, weight: .medium))
                            .foregroundStyle(
                                colorScheme == .dark ? Color.white.opacity(0.88) : Color(red: 0.18, green: 0.20, blue: 0.24)
                            )
                            .frame(width: 36, height: 36)
                            .background(
                                colorScheme == .dark
                                    ? Color(red: 0.15, green: 0.17, blue: 0.20).opacity(0.84)
                                    : Color.white.opacity(0.84),
                                in: Circle()
                            )
                            .overlay(
                                Circle().stroke(
                                    colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.92),
                                    lineWidth: 0.85
                                )
                            )
                            .shadow(
                                color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06),
                                radius: 8,
                                y: 3
                            )
                    }
                    .buttonStyle(.plain)
                    .help("收起右侧面板")
                }
                .padding(.horizontal, 18)
            }
            .padding(.top, 12)
        }
    }
}

// MARK: - Right Pane Tab 3: Nomi Agent Hub

private struct MacNomiHubView: View {
    @Bindable var state: NomiAppState
    let onOpenToday: () -> Void
    let onOpenMemories: () -> Void
    let onOpenSettings: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var showBriefingPrefs = false

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.62) : Color(red: 0.45, green: 0.48, blue: 0.53)
    }

    private var cardBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.135, green: 0.145, blue: 0.165).opacity(0.94)
            : Color.white.opacity(0.90)
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.9)
    }

    private var skyBlue: Color {
        Color(red: 0.04, green: 0.58, blue: 0.93)
    }

    private var defaultProvider: ModelProvider? {
        state.providers.first(where: \.isDefault) ?? state.providers.first
    }

    private var onlineDevicesCount: Int {
        state.connectedDevices.filter(\.isOnline).count
    }

    var body: some View {
        NavigationStack {
            ZStack {
                hubBackground
                    .ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 16) {
                        agentProfileCard
                        briefingScheduleCard
                        connectionsCard
                        proactiveRadarCard
                        Spacer(minLength: 24)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 68)
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .sheet(isPresented: $showBriefingPrefs) {
            BriefingPreferencesSheet(state: state)
        }
    }

    private var hubBackground: some View {
        LinearGradient(
            stops: colorScheme == .dark
                ? [
                    .init(color: Color(red: 0.09, green: 0.12, blue: 0.18), location: 0.0),
                    .init(color: Color(red: 0.09, green: 0.10, blue: 0.13), location: 0.5),
                    .init(color: Color(red: 0.10, green: 0.10, blue: 0.10), location: 1.0),
                ]
                : [
                    .init(color: Color(red: 0.80, green: 0.87, blue: 0.96), location: 0.0),
                    .init(color: Color(red: 0.91, green: 0.93, blue: 0.96), location: 0.45),
                    .init(color: Color(red: 0.96, green: 0.94, blue: 0.91), location: 1.0),
                ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var agentProfileCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                NomiAvatarView(size: 56, isOnline: state.isConnected)
                    .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text("Nomi")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(primaryInk)

                        HStack(spacing: 5) {
                            Circle()
                                .fill(state.isConnected ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                            Text(state.isConnected ? "24h 在线" : "未连接")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(state.isConnected ? Color.green : Color.orange)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            (state.isConnected ? Color.green : Color.orange).opacity(0.12),
                            in: Capsule()
                        )
                    }

                    Text("正在为 \(state.preferences.userName) 守护记忆、日程与每日简报")
                        .font(.footnote)
                        .foregroundStyle(secondaryInk)

                    if let provider = defaultProvider {
                        Text("\(provider.name) · \(provider.chatModel)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(secondaryInk.opacity(0.9))
                    }
                }

                Spacer()
            }

            // Quick live stats row
            HStack(spacing: 10) {
                statPill(value: "\(state.memories.count)", label: "长期记忆", icon: "brain") {
                    onOpenMemories()
                }
                statPill(value: "\(state.upcomingEvents.count)", label: "近期日程", icon: "calendar") {
                    onOpenToday()
                }
                statPill(
                    value: state.connectedDevices.isEmpty ? "1" : "\(onlineDevicesCount)/\(state.connectedDevices.count)",
                    label: "在线设备",
                    icon: "laptopcomputer.and.iphone"
                ) {
                    onOpenSettings()
                }
            }
        }
        .padding(20)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(cardBorder, lineWidth: 0.8))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.05), radius: 14, y: 6)
    }

    private func statPill(value: String, label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: icon)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(skyBlue)
                    Text(label)
                        .font(.caption)
                        .foregroundStyle(secondaryInk)
                }
                Text(value)
                    .font(.system(size: 18, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(primaryInk)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(
                colorScheme == .dark ? Color.white.opacity(0.06) : Color(red: 0.95, green: 0.96, blue: 0.98),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    private var briefingScheduleCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("自动简报计划", systemImage: "sun.horizon.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color(red: 0.08, green: 0.58, blue: 0.53))
                Spacer()
                Button("偏好设置") {
                    showBriefingPrefs = true
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(skyBlue)
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                briefingStatusTile(
                    period: .morning,
                    enabled: state.preferences.morningBriefingEnabled,
                    timeText: state.preferences.morningScheduleText,
                    ready: state.todayMorningBriefing != nil
                )
                briefingStatusTile(
                    period: .evening,
                    enabled: state.preferences.eveningBriefingEnabled,
                    timeText: state.preferences.eveningScheduleText,
                    ready: state.todayEveningBriefing != nil
                )
            }
        }
        .padding(20)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(cardBorder, lineWidth: 0.8))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.05), radius: 14, y: 6)
    }

    private func briefingStatusTile(
        period: BriefingPeriod,
        enabled: Bool,
        timeText: String,
        ready: Bool
    ) -> some View {
        let isGenerating = state.generatingBriefingPeriods.contains(period)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Image(systemName: period.iconName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(period == .morning ? Color.orange : Color.indigo)
                Text(period.displayName)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(primaryInk)
                Spacer()
                Text(enabled ? timeText : "已关闭")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(secondaryInk)
            }

            HStack {
                Text(ready ? "今日已生成" : "待生成")
                    .font(.caption)
                    .foregroundStyle(ready ? Color(red: 0.14, green: 0.58, blue: 0.35) : secondaryInk)

                Spacer()

                Button {
                    Task { await state.generateBriefing(period: period) }
                } label: {
                    if isGenerating {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Text(ready ? "重新生成" : "立即生成")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(skyBlue)
                    }
                }
                .buttonStyle(.plain)
                .disabled(isGenerating)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.06) : Color(red: 0.95, green: 0.96, blue: 0.98),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    private var connectionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("能力与设备连接", systemImage: "square.grid.2x2")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(skyBlue)

            VStack(spacing: 8) {
                NavigationLink {
                    IntegrationsHubView(state: state)
                } label: {
                    hubNavRow(
                        icon: "puzzlepiece.extension.fill",
                        iconColor: skyBlue,
                        title: "应用与集成",
                        subtitle: "邮箱 (\(state.emailAccounts.count)) · 天气 · 地图 · 文档 · 日历与健康"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    SkillsHubView(state: state)
                } label: {
                    hubNavRow(
                        icon: "wand.and.stars",
                        iconColor: Color(red: 0.56, green: 0.36, blue: 0.92),
                        title: "技能中心",
                        subtitle: "已启用 \(state.enabledSkills.count) / \(state.skills.count) 个技能"
                    )
                }
                .buttonStyle(.plain)

                NavigationLink {
                    ConnectedDevicesView(state: state)
                } label: {
                    hubNavRow(
                        icon: "laptopcomputer.and.iphone",
                        iconColor: Color(red: 0.14, green: 0.58, blue: 0.35),
                        title: "连接设备",
                        subtitle: state.connectedDevices.isEmpty
                            ? "查看跨设备同步与系统授权状态"
                            : "共 \(state.connectedDevices.count) 台设备，\(onlineDevicesCount) 台在线"
                    )
                }
                .buttonStyle(.plain)

                Button(action: onOpenSettings) {
                    hubNavRow(
                        icon: "gearshape.fill",
                        iconColor: Color(red: 0.45, green: 0.48, blue: 0.55),
                        title: "账号、外观与模型供应商",
                        subtitle: defaultProvider.map { "当前默认模型：\($0.chatModel)" } ?? "配置模型 API Key 与外观主题"
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(cardBorder, lineWidth: 0.8))
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.05), radius: 14, y: 6)
    }

    private func hubNavRow(icon: String, iconColor: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(iconColor.opacity(0.14))
                    .frame(width: 34, height: 34)
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(iconColor)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(primaryInk)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(secondaryInk.opacity(0.7))
        }
        .padding(11)
        .background(
            colorScheme == .dark ? Color.white.opacity(0.05) : Color(red: 0.955, green: 0.965, blue: 0.980),
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
    }

    @ViewBuilder
    private var proactiveRadarCard: some View {
        if !state.upcomingEvents.isEmpty || !state.recentEmails.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Label("实时日程与邮件雷达", systemImage: "antenna.radiowaves.left.and.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color(red: 0.35, green: 0.38, blue: 0.82))
                    Spacer()
                    Button {
                        Task { await state.syncSystemCalendar(requestPermissionIfNeeded: true) }
                    } label: {
                        HStack(spacing: 4) {
                            if state.isSyncingCalendar {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                    .font(.caption2)
                            }
                            Text("同步")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(skyBlue)
                    }
                    .buttonStyle(.plain)
                }

                if !state.upcomingEvents.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(state.upcomingEvents.prefix(4)) { ev in
                            HStack(spacing: 8) {
                                Image(systemName: ev.kind == "reminder" ? "circle" : "calendar")
                                    .font(.caption)
                                    .foregroundStyle(skyBlue)
                                Text(ev.title)
                                    .font(.footnote)
                                    .foregroundStyle(primaryInk)
                                    .lineLimit(1)
                                Spacer()
                                if let start = ev.startAt {
                                    Text(start.formatted(.dateTime.month().day().hour().minute()))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(secondaryInk)
                                }
                            }
                        }
                    }
                }

                if !state.recentEmails.isEmpty {
                    let unreadCount = state.recentEmails.filter(\.isUnread).count
                    Divider().overlay(cardBorder)
                    VStack(alignment: .leading, spacing: 7) {
                        Text(unreadCount > 0 ? "近期邮件（\(unreadCount) 封未读）" : "近期邮件")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(secondaryInk)
                        ForEach(state.recentEmails.prefix(3)) { mail in
                            HStack(spacing: 8) {
                                Image(systemName: mail.isUnread ? "envelope.badge.fill" : "envelope")
                                    .font(.caption)
                                    .foregroundStyle(mail.isUnread ? skyBlue : secondaryInk)
                                Text(mail.subject)
                                    .font(.footnote)
                                    .foregroundStyle(primaryInk)
                                    .lineLimit(1)
                                Spacer()
                            }
                        }
                    }
                }
            }
            .padding(20)
            .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(cardBorder, lineWidth: 0.8))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.25 : 0.05), radius: 14, y: 6)
        }
    }
}

// MARK: - Nomi Circular Avatar View

private struct NomiAvatarView: View {
    let size: CGFloat
    let isOnline: Bool

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let appIcon = NSApp?.applicationIconImage {
                    Image(nsImage: appIcon)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        LinearGradient(
                            colors: [
                                Color(red: 0.83, green: 0.50, blue: 0.36),
                                Color(red: 0.65, green: 0.34, blue: 0.24),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "sparkles")
                            .font(.system(size: size * 0.44, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .stroke(Color.white.opacity(0.92), lineWidth: 2)
            )

            Circle()
                .fill(isOnline ? Color.green : Color.orange)
                .frame(width: max(8, size * 0.20), height: max(8, size * 0.20))
                .overlay(Circle().stroke(Color.white, lineWidth: 1.5))
                .offset(x: -1, y: -1)
        }
    }
}

// MARK: - Sent Image Attachment View (macOS)

private struct MacMessageImageAttachmentView: View {
    let attachment: MessageAttachmentSummary
    let state: NomiAppState
    let isCompactGrid: Bool
    let cardFill: Color
    let borderColor: Color
    let primaryInk: Color
    let accent: Color
    let onPreview: (Data) -> Void

    @State private var imageData: Data?
    @State private var didFinishLoading = false

    var body: some View {
        Group {
            if let data = imageData ?? state.cachedAttachmentImageData(attachmentID: attachment.id),
               let nsImage = NSImage(data: data) {
                Button {
                    onPreview(data)
                } label: {
                    Group {
                        if isCompactGrid {
                            Image(nsImage: nsImage)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 112, height: 112)
                                .clipped()
                        } else {
                            Image(nsImage: nsImage)
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 240, maxHeight: 220)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(borderColor, lineWidth: 0.75)
                    )
                    .shadow(color: Color.black.opacity(0.06), radius: 6, y: 2)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(attachment.filename)
            } else if didFinishLoading || state.isAttachmentImageKnownMissing(attachmentID: attachment.id) {
                HStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(.caption)
                        .foregroundStyle(accent)
                    Text(attachment.filename)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(primaryInk)
                        .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(cardFill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .shadow(color: Color.black.opacity(0.03), radius: 4, y: 1)
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(cardFill)
                    .frame(width: isCompactGrid ? 112 : 160, height: isCompactGrid ? 112 : 120)
                    .overlay(ProgressView().controlSize(.small))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(borderColor, lineWidth: 0.75)
                    )
            }
        }
        .task(id: attachment.id) {
            if let cached = state.cachedAttachmentImageData(attachmentID: attachment.id) {
                imageData = cached
                didFinishLoading = true
                return
            }
            if state.isAttachmentImageKnownMissing(attachmentID: attachment.id) {
                didFinishLoading = true
                return
            }
            let loaded = await state.loadAttachmentImageData(attachmentID: attachment.id)
            imageData = loaded
            didFinishLoading = true
        }
    }
}

// MARK: - macOS Pasteboard Key Monitor for Composer

private struct MacComposerPasteMonitor: NSViewRepresentable {
    let isComposerFocused: Bool
    let isSearchFocused: Bool
    let onPaste: () -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(
            isComposerFocused: isComposerFocused,
            isSearchFocused: isSearchFocused,
            onPaste: onPaste
        )
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.hostView = view
        context.coordinator.startMonitoring()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        context.coordinator.isComposerFocused = isComposerFocused
        context.coordinator.isSearchFocused = isSearchFocused
        context.coordinator.onPaste = onPaste
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stopMonitoring()
    }

    @MainActor
    final class Coordinator {
        weak var hostView: NSView?
        var isComposerFocused: Bool
        var isSearchFocused: Bool
        var onPaste: () -> Bool
        private var eventMonitor: Any?

        init(
            isComposerFocused: Bool,
            isSearchFocused: Bool,
            onPaste: @escaping () -> Bool
        ) {
            self.isComposerFocused = isComposerFocused
            self.isSearchFocused = isSearchFocused
            self.onPaste = onPaste
        }

        func startMonitoring() {
            guard eventMonitor == nil else { return }
            eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                guard flags == .command else { return event }
                let isVKey = event.keyCode == 9 || event.charactersIgnoringModifiers?.lowercased() == "v"
                guard isVKey else { return event }

                let consumed = MainActor.assumeIsolated {
                    self?.handlePasteShortcut() ?? false
                }
                return consumed ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor = eventMonitor {
                NSEvent.removeMonitor(monitor)
                eventMonitor = nil
            }
        }

        private func handlePasteShortcut() -> Bool {
            guard let window = hostView?.window,
                  window.isKeyWindow,
                  window.attachedSheet == nil else {
                return false
            }

            if isSearchFocused {
                return false
            }

            if !isComposerFocused {
                if let responder = window.firstResponder,
                   responder is NSTextView || responder is NSTextField {
                    return false
                }
            }

            return onPaste()
        }
    }
}
#endif
