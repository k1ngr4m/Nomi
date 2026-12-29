import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import NomiCore

struct TodayView: View {
    @Bindable var state: NomiAppState
    var isEmbeddedInMacSplit: Bool = false
    var externalSelectionTrigger: Int = 0
    var externalDateKey: String? = nil
    var externalPeriod: BriefingPeriod? = nil
    var onOpenMemories: (() -> Void)? = nil
    var onOpenSettings: (() -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedPeriod: BriefingPeriod = .morning
    @State private var selectedDateKey: String = ""
    @State private var hasInitializedPeriod: Bool = false
    @State private var showPreferencesSheet: Bool = false
    @State private var fullBriefingToPresent: Briefing?
    @State private var showDatePickerBar: Bool = false

    private var effectiveDateKey: String {
        if !selectedDateKey.isEmpty {
            return selectedDateKey
        }
        if !state.todayDateKey.isEmpty {
            return state.todayDateKey
        }
        return Self.localTodayDateKey()
    }

    private var isViewingToday: Bool {
        let today = state.todayDateKey.isEmpty ? Self.localTodayDateKey() : state.todayDateKey
        return effectiveDateKey == today
    }

    private var activeBriefing: Briefing? {
        state.briefing(forDate: effectiveDateKey, period: selectedPeriod)
    }

    private var morningBriefingForDate: Briefing? {
        state.briefing(forDate: effectiveDateKey, period: .morning)
    }

    private var eveningBriefingForDate: Briefing? {
        state.briefing(forDate: effectiveDateKey, period: .evening)
    }

    private var isGeneratingSelected: Bool {
        state.generatingBriefingPeriods.contains(selectedPeriod)
    }

    var body: some View {
        ZStack {
            atmosphericBackground
                .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 18) {
                    if isEmbeddedInMacSplit {
                        macEmbeddedHeader
                    } else {
                        topHeaderBar
                    }

                    if showDatePickerBar && state.availableBriefingDates.count > 1 {
                        dateHistoryStrip
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    if !isEmbeddedInMacSplit {
                        periodCenterHeader
                    }

                    periodSwitcherPill

                    preferencesBannerPill

                    if let briefing = activeBriefing {
                        briefingContentSection(briefing)
                    } else {
                        emptyBriefingCard
                    }

                    Spacer(minLength: 28)
                }
                .padding(.horizontal, isEmbeddedInMacSplit ? 20 : 18)
                .padding(.top, isEmbeddedInMacSplit ? 58 : 10)
                .frame(maxWidth: 680)
                .frame(maxWidth: .infinity)
            }
            .refreshable {
                await state.refreshBriefings()
            }
        }
        .overlay(alignment: .top) {
            if let toast = state.toastMessage {
                Text(toast)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(colorScheme == .dark ? 0.14 : 0.65), lineWidth: 0.75))
                    .shadow(color: .black.opacity(0.08), radius: 10, y: 4)
                    .padding(.top, 10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.28), value: state.toastMessage)
        .animation(.easeInOut(duration: 0.3), value: selectedPeriod)
        .animation(.easeInOut(duration: 0.25), value: showDatePickerBar)
        .sheet(isPresented: $showPreferencesSheet) {
            BriefingPreferencesSheet(state: state)
        }
        .sheet(item: $fullBriefingToPresent) { briefing in
            FullBriefingSheet(briefing: briefing)
        }
        .task {
            initializePeriodIfNeeded()
            if state.todayDateKey.isEmpty {
                await state.refreshBriefings()
                initializePeriodIfNeeded(forceEveningCheck: true)
            }
        }
        .onChange(of: activeBriefing?.id, initial: true) { _, _ in
            if let briefing = activeBriefing, !briefing.isRead {
                Task { await state.markBriefingRead(briefing) }
            }
        }
        .onChange(of: externalSelectionTrigger) { _, _ in
            if let targetDate = externalDateKey, !targetDate.isEmpty {
                selectedDateKey = targetDate
            }
            if let targetPeriod = externalPeriod {
                withAnimation(.easeInOut(duration: 0.25)) {
                    selectedPeriod = targetPeriod
                }
                hasInitializedPeriod = true
            }
        }
        #if !os(macOS)
        .toolbar(.hidden, for: .navigationBar)
        #endif
    }

    // MARK: - Atmospheric Background

    private var atmosphericBackground: some View {
        let stops: [Gradient.Stop] = {
            switch (colorScheme, selectedPeriod) {
            case (.dark, .morning):
                return [
                    .init(color: Color(red: 0.09, green: 0.14, blue: 0.22), location: 0.0),
                    .init(color: Color(red: 0.09, green: 0.11, blue: 0.15), location: 0.42),
                    .init(color: Color(red: 0.11, green: 0.10, blue: 0.09), location: 1.0),
                ]
            case (.dark, .evening):
                return [
                    .init(color: Color(red: 0.09, green: 0.10, blue: 0.21), location: 0.0),
                    .init(color: Color(red: 0.09, green: 0.09, blue: 0.14), location: 0.45),
                    .init(color: Color(red: 0.10, green: 0.09, blue: 0.09), location: 1.0),
                ]
            case (_, .morning):
                return [
                    .init(color: Color(red: 0.71, green: 0.83, blue: 0.96), location: 0.0),
                    .init(color: Color(red: 0.82, green: 0.89, blue: 0.96), location: 0.34),
                    .init(color: Color(red: 0.93, green: 0.93, blue: 0.94), location: 0.72),
                    .init(color: Color(red: 0.97, green: 0.92, blue: 0.88), location: 1.0),
                ]
            case (_, .evening):
                return [
                    .init(color: Color(red: 0.75, green: 0.78, blue: 0.95), location: 0.0),
                    .init(color: Color(red: 0.85, green: 0.85, blue: 0.95), location: 0.36),
                    .init(color: Color(red: 0.93, green: 0.91, blue: 0.92), location: 0.74),
                    .init(color: Color(red: 0.96, green: 0.90, blue: 0.86), location: 1.0),
                ]
            }
        }()

        return LinearGradient(
            stops: stops,
            startPoint: .top,
            endPoint: .bottom
        )
    }

    // MARK: - macOS Split Pane Embedded Header

    private var macEmbeddedHeader: some View {
        ZStack(alignment: .topTrailing) {
            // Soft atmospheric halo behind time & briefing period title
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.08), Color.clear]
                                : [Color.white.opacity(0.45), Color.white.opacity(0.12), Color.clear],
                            center: .center,
                            startRadius: 8,
                            endRadius: 68
                        )
                    )
                    .frame(width: 136, height: 136)
                    .blur(radius: 10)

                VStack(spacing: 5) {
                    Text(displayTimeText)
                        .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                        .foregroundStyle(secondaryInk)

                    Text(selectedPeriod.displayName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(primaryInk)

                    if !isViewingToday {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                selectedDateKey = state.todayDateKey
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(formattedDateLabel(effectiveDateKey))
                                    .font(.caption.weight(.medium))
                                Text("· 返回今天")
                                    .font(.caption)
                            }
                            .foregroundStyle(secondaryInk)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(frostedPillFill, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 2)
                    }
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
            .padding(.bottom, 4)

            HStack(spacing: 8) {
                if state.availableBriefingDates.count > 1 {
                    Button {
                        showDatePickerBar.toggle()
                    } label: {
                        Image(systemName: "calendar")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(primaryInk)
                            .frame(width: 34, height: 34)
                            .background(frostedCircleFill, in: Circle())
                            .overlay(Circle().stroke(frostedBorder, lineWidth: 0.8))
                    }
                    .buttonStyle(.plain)
                    .help("查看历史简报")
                }

                Button {
                    showPreferencesSheet = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundStyle(primaryInk)
                        .frame(width: 34, height: 34)
                        .background(frostedCircleFill, in: Circle())
                        .overlay(Circle().stroke(frostedBorder, lineWidth: 0.8))
                }
                .buttonStyle(.plain)
                .help("简报内容偏好与时间设置")
            }
            .padding(.top, 4)
        }
    }

    // MARK: - Top Header

    private var topHeaderBar: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Today")
                    .font(.system(size: 34, weight: .semibold, design: .default))
                    .foregroundStyle(colorScheme == .dark ? Color.white : Color(red: 0.09, green: 0.10, blue: 0.12))

                if !isViewingToday {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedDateKey = state.todayDateKey
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(formattedDateLabel(effectiveDateKey))
                                .font(.caption.weight(.medium))
                            Text("· 返回今天")
                                .font(.caption)
                        }
                        .foregroundStyle(secondaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer()

            if state.availableBriefingDates.count > 1 {
                Button {
                    showDatePickerBar.toggle()
                } label: {
                    Image(systemName: "calendar")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(primaryInk)
                        .frame(width: 40, height: 40)
                        .background(
                            frostedCircleFill,
                            in: Circle()
                        )
                        .overlay(
                            Circle().stroke(frostedBorder, lineWidth: 0.8)
                        )
                }
                .buttonStyle(.plain)
                .help("查看历史简报")
            }

            Button {
                showPreferencesSheet = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(primaryInk)
                    .frame(width: 40, height: 40)
                    .background(
                        frostedCircleFill,
                        in: Circle()
                    )
                    .overlay(
                        Circle().stroke(frostedBorder, lineWidth: 0.8)
                    )
            }
            .buttonStyle(.plain)
            .help("简报内容偏好与时间设置")
        }
        .padding(.top, 4)
    }

    // MARK: - Date History Strip

    private var dateHistoryStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.availableBriefingDates, id: \.self) { dateKey in
                    let isSelected = dateKey == effectiveDateKey
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            selectedDateKey = dateKey
                        }
                    } label: {
                        Text(formattedDateChip(dateKey))
                            .font(.caption.weight(isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.white : primaryInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(
                                isSelected
                                    ? AnyShapeStyle(TodayPalette.primaryBlue)
                                    : AnyShapeStyle(frostedPillFill),
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().stroke(
                                    isSelected ? Color.clear : frostedBorder,
                                    lineWidth: 0.75
                                )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Centered Time & Period Title

    private var periodCenterHeader: some View {
        VStack(spacing: 4) {
            Text(displayTimeText)
                .font(.system(size: 13, weight: .medium, design: .rounded).monospacedDigit())
                .foregroundStyle(secondaryInk)

            Text(selectedPeriod.displayName)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(primaryInk)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }

    private var displayTimeText: String {
        if let briefing = activeBriefing {
            return briefing.generatedAt.formatted(date: .omitted, time: .shortened)
        }
        return selectedPeriod == .morning
            ? state.preferences.morningScheduleText
            : state.preferences.eveningScheduleText
    }

    // MARK: - Morning / Evening Switcher Pill

    private var periodSwitcherPill: some View {
        HStack(spacing: 4) {
            periodSegmentButton(.morning, briefing: morningBriefingForDate)
            periodSegmentButton(.evening, briefing: eveningBriefingForDate)
        }
        .padding(4)
        .background(frostedPillFill, in: Capsule())
        .overlay(Capsule().stroke(frostedBorder, lineWidth: 0.8))
    }

    private func periodSegmentButton(_ period: BriefingPeriod, briefing: Briefing?) -> some View {
        let isSelected = selectedPeriod == period
        let scheduleTime = period == .morning
            ? state.preferences.morningScheduleText
            : state.preferences.eveningScheduleText
        return Button {
            withAnimation(.spring(duration: 0.28)) {
                selectedPeriod = period
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: period.iconName)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(
                        isSelected
                            ? (period == .morning ? Color.orange : Color.indigo)
                            : secondaryInk
                    )

                Text(period.shortName)
                    .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? primaryInk : secondaryInk)

                Text(briefing != nil ? briefing!.generatedAt.formatted(date: .omitted, time: .shortened) : scheduleTime)
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(secondaryInk)

                if let b = briefing, !b.isRead {
                    Circle()
                        .fill(TodayPalette.primaryBlue)
                        .frame(width: 6, height: 6)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 12)
            .background(
                isSelected
                    ? (colorScheme == .dark ? Color.white.opacity(0.14) : Color.white.opacity(0.92))
                    : Color.clear,
                in: Capsule()
            )
            .shadow(
                color: isSelected ? Color.black.opacity(colorScheme == .dark ? 0.25 : 0.06) : .clear,
                radius: 6,
                y: 2
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Preferences Pill Banner

    private var preferencesBannerPill: some View {
        let promptPreview: String = {
            let trimmed = state.preferences.briefingPreferencesPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
            return "结合你的日程、待办、健康与近期关注，梳理每天的晨报与晚报..."
        }()

        return Button {
            showPreferencesSheet = true
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(primaryInk)

                Text("内容偏好设置：")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(primaryInk)
                    .layoutPriority(1)

                Text(promptPreview)
                    .font(.footnote)
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(frostedPillFill, in: Capsule())
            .overlay(Capsule().stroke(frostedBorder, lineWidth: 0.8))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.18 : 0.03), radius: 8, y: 3)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Briefing Cards Section

    @ViewBuilder
    private func briefingContentSection(_ briefing: Briefing) -> some View {
        VStack(spacing: 16) {
            if !briefing.cards.isEmpty {
                ForEach(briefing.cards) { card in
                    TodayBriefingCardView(
                        card: card,
                        briefing: briefing,
                        isGenerating: isGeneratingSelected,
                        onPrimaryAction: { handleCardPrimaryAction(card) },
                        onAskNomi: {
                            let prompt = card.askPrompt.isEmpty
                                ? "关于「\(card.title)」，帮我展开讲讲并给出建议"
                                : card.askPrompt
                            Task { await state.askNomiFromToday(prompt) }
                        },
                        onViewFullMarkdown: { fullBriefingToPresent = briefing },
                        onRegenerate: {
                            Task {
                                await state.generateBriefing(
                                    period: selectedPeriod,
                                    targetDate: isViewingToday ? nil : effectiveDateKey
                                )
                            }
                        }
                    )
                }
            } else {
                legacyMarkdownCard(briefing)
            }

            briefingFooterBar(briefing)
        }
    }

    private func legacyMarkdownCard(_ briefing: Briefing) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: briefing.period.iconName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(briefing.period == .morning ? Color.teal : Color.indigo)
                Text(briefing.period.displayName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(briefing.period == .morning ? Color.teal : Color.indigo)
                Spacer()
                Text(briefing.briefingDate)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(secondaryInk)
            }

            Text(briefing.title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(primaryInk)

            if !briefing.highlights.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(briefing.highlights, id: \.self) { point in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "sparkles")
                                .font(.caption)
                                .foregroundStyle(TodayPalette.tealInk)
                                .padding(.top, 2)
                            Text(point)
                                .font(.subheadline)
                                .foregroundStyle(primaryInk)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            TodayPalette.blockBackground(for: .action, colorScheme: colorScheme),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }
                }
            }

            NomiMarkdownView(markdown: briefing.summaryMarkdown)

            HStack(spacing: 10) {
                Button {
                    Task {
                        await state.askNomiFromToday("基于今天的\(briefing.period.displayName)「\(briefing.title)」，帮我梳理最值得优先推进的一件事")
                    }
                } label: {
                    Text("问问 Nomi")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(secondaryButtonFill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .padding(20)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(frostedBorder, lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.05), radius: 14, y: 6)
    }

    private func briefingFooterBar(_ briefing: Briefing) -> some View {
        HStack(spacing: 10) {
            Button {
                fullBriefingToPresent = briefing
            } label: {
                Label("完整文字版", systemImage: "doc.text")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(primaryInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(frostedPillFill, in: Capsule())
                    .overlay(Capsule().stroke(frostedBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)

            Spacer()

            Button {
                Task {
                    await state.generateBriefing(
                        period: selectedPeriod,
                        targetDate: isViewingToday ? nil : effectiveDateKey
                    )
                }
            } label: {
                HStack(spacing: 6) {
                    if isGeneratingSelected {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                    }
                    Text(isGeneratingSelected ? "正在生成..." : "重新生成\(selectedPeriod.shortName)")
                        .font(.footnote.weight(.medium))
                }
                .foregroundStyle(primaryInk)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(frostedPillFill, in: Capsule())
                .overlay(Capsule().stroke(frostedBorder, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .disabled(isGeneratingSelected)
        }
        .padding(.top, 2)
    }

    // MARK: - Empty Briefing Card

    private var emptyBriefingCard: some View {
        let isMorning = selectedPeriod == .morning
        let scheduleText = isMorning
            ? state.preferences.morningScheduleText
            : state.preferences.eveningScheduleText
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Image(systemName: selectedPeriod.iconName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isMorning ? TodayPalette.tealInk : TodayPalette.indigoInk)
                Text("\(selectedPeriod.displayName) · \(isViewingToday ? "今日待生成" : effectiveDateKey)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isMorning ? TodayPalette.tealInk : TodayPalette.indigoInk)
                Spacer()
            }

            Text(isMorning ? "今天早间的简报还没准备好" : "今晚的复盘与明日预告尚未生成")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(primaryInk)

            Text(
                isMorning
                    ? "Nomi 会结合你的系统日历、未完成待办、天气气象、昨晚 Apple 健康睡眠数据与近期记忆，为你梳理清爽的一天开局。"
                    : "Nomi 会为你复盘今天的对话与待办收尾情况、汇总今日健康活动，并提前预览明天的重要日程与天气。"
            )
            .font(.subheadline)
            .lineSpacing(4)
            .foregroundStyle(secondaryInk)

            HStack(spacing: 10) {
                Image(systemName: "clock")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(TodayPalette.tealInk)
                VStack(alignment: .leading, spacing: 2) {
                    Text("自动生成计划")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TodayPalette.tealInk)
                    Text("每天 \(scheduleText) 左右自动准备，你也可以现在立刻生成。")
                        .font(.caption)
                        .foregroundStyle(primaryInk)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                TodayPalette.blockBackground(for: .action, colorScheme: colorScheme),
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )

            HStack(spacing: 10) {
                Button {
                    Task {
                        await state.generateBriefing(
                            period: selectedPeriod,
                            targetDate: isViewingToday ? nil : effectiveDateKey
                        )
                    }
                } label: {
                    HStack(spacing: 8) {
                        if isGeneratingSelected {
                            ProgressView()
                                .tint(.white)
                                .controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.subheadline.weight(.semibold))
                        }
                        Text(isGeneratingSelected ? "正在生成\(selectedPeriod.displayName)..." : "立即生成\(selectedPeriod.displayName)")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(TodayPalette.primaryBlue, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isGeneratingSelected)

                Button {
                    showPreferencesSheet = true
                } label: {
                    Text("调整偏好")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(secondaryButtonFill, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(20)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(frostedBorder, lineWidth: 0.8)
        )
        .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.05), radius: 14, y: 6)
    }

    // MARK: - Actions & Helpers

    private func handleCardPrimaryAction(_ card: BriefingCard) {
        switch card.primaryActionType {
        case .none:
            break
        case .askNomi:
            let prompt = !card.primaryActionPrompt.isEmpty
                ? card.primaryActionPrompt
                : (!card.askPrompt.isEmpty ? card.askPrompt : "关于「\(card.title)」，请帮我进一步处理")
            Task { await state.askNomiFromToday(prompt) }
        case .syncCalendar:
            Task {
                await state.syncSystemCalendar(requestPermissionIfNeeded: true)
            }
        case .openMemories, .openHealth:
            if let onOpenMemories {
                onOpenMemories()
            } else {
                state.selectedTab = .memories
            }
        case .openSettings:
            if let onOpenSettings {
                onOpenSettings()
            } else {
                state.selectedTab = .settings
            }
        }
    }

    private func initializePeriodIfNeeded(forceEveningCheck: Bool = false) {
        if hasInitializedPeriod && !forceEveningCheck { return }
        let hour = Calendar.current.component(.hour, from: Date())
        let eveningThreshold = min(state.preferences.eveningBriefingHour, 18)
        if hour >= eveningThreshold && (state.todayEveningBriefing != nil || hour >= state.preferences.eveningBriefingHour) {
            selectedPeriod = .evening
        } else if !hasInitializedPeriod {
            selectedPeriod = .morning
        }
        hasInitializedPeriod = true
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.65) : Color(red: 0.42, green: 0.45, blue: 0.50)
    }

    private var frostedCircleFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.11) : Color.white.opacity(0.68)
    }

    private var frostedPillFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.09) : Color.white.opacity(0.76)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color(red: 0.13, green: 0.14, blue: 0.16).opacity(0.94) : Color.white.opacity(0.90)
    }

    private var frostedBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.12) : Color.white.opacity(0.85)
    }

    private var secondaryButtonFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color(red: 0.93, green: 0.94, blue: 0.95)
    }

    private static let ymdFormatter: DateFormatter = {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.dateFormat = "yyyy-MM-dd"
        return fmt
    }()

    private static func localTodayDateKey() -> String {
        ymdFormatter.string(from: Date())
    }

    private func formattedDateChip(_ dateKey: String) -> String {
        let today = state.todayDateKey.isEmpty ? Self.localTodayDateKey() : state.todayDateKey
        if dateKey == today {
            return "今天"
        }
        if dateKey.count == 10 {
            return String(dateKey.dropFirst(5))
        }
        return dateKey
    }

    private func formattedDateLabel(_ dateKey: String) -> String {
        if dateKey.count == 10 {
            let parts = dateKey.split(separator: "-")
            if parts.count == 3 {
                return "\(parts[1])月\(parts[2])日"
            }
        }
        return dateKey
    }
}

// MARK: - Structured Briefing Card View

private struct TodayBriefingCardView: View {
    let card: BriefingCard
    let briefing: Briefing
    let isGenerating: Bool
    let onPrimaryAction: () -> Void
    let onAskNomi: () -> Void
    let onViewFullMarkdown: () -> Void
    let onRegenerate: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Top category row + overflow menu
            HStack(spacing: 8) {
                Image(systemName: TodaySymbolResolver.resolve(card.icon, fallback: "sparkles"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accentColor)

                HStack(spacing: 4) {
                    Text(card.category)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(accentColor)
                    if !card.badge.isEmpty {
                        Text("·")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accentColor.opacity(0.75))
                        Text(card.badge)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(accentColor.opacity(0.9))
                    }
                }
                .lineLimit(1)

                Spacer()

                Menu {
                    Button {
                        onViewFullMarkdown()
                    } label: {
                        Label("查看完整文字版", systemImage: "doc.text")
                    }
                    Button {
                        onAskNomi()
                    } label: {
                        Label("问问 Nomi", systemImage: "bubble.left.and.bubble.right")
                    }
                    Button {
                        copyCardText()
                    } label: {
                        Label("复制卡片内容", systemImage: "doc.on.doc")
                    }
                    Divider()
                    Button {
                        onRegenerate()
                    } label: {
                        Label("重新生成\(briefing.period.displayName)", systemImage: "arrow.clockwise")
                    }
                    .disabled(isGenerating)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(secondaryInk)
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            // Headline
            Text(card.title)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(primaryInk)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            // Optional summary
            if !card.summary.isEmpty {
                Text(card.summary)
                    .font(.subheadline)
                    .foregroundStyle(summaryInk)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Structured semantic blocks
            if !card.blocks.isEmpty {
                VStack(spacing: 10) {
                    ForEach(card.blocks) { block in
                        blockRow(block)
                    }
                }
            }

            // Action buttons
            HStack(spacing: 10) {
                if !card.primaryActionLabel.isEmpty && card.primaryActionType != .none {
                    Button(action: onPrimaryAction) {
                        Text(card.primaryActionLabel)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18)
                            .padding(.vertical, 11)
                            .background(TodayPalette.primaryBlue, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onAskNomi) {
                    Text("问问 Nomi")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(secondaryButtonFill, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .padding(20)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(cardBorder, lineWidth: 0.8)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.28 : 0.05),
            radius: 14,
            y: 6
        )
    }

    private func blockRow(_ block: BriefingCardBlock) -> some View {
        let tint = TodayPalette.blockTint(for: block.tone, colorScheme: colorScheme)
        let bg = TodayPalette.blockBackground(for: block.tone, colorScheme: colorScheme)

        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: TodaySymbolResolver.resolve(block.icon, fallback: defaultBlockIcon(block.tone)))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 20, alignment: .center)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 4) {
                if !block.label.isEmpty {
                    Text(block.label)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(tint)
                }
                Text(block.content)
                    .font(.subheadline)
                    .foregroundStyle(primaryInk.opacity(0.92))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(bg, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func defaultBlockIcon(_ tone: BriefingCardBlockTone) -> String {
        switch tone {
        case .warning: return "exclamationmark.triangle"
        case .neutral: return "circle.dashed"
        case .action: return "sparkles"
        case .highlight: return "star.fill"
        case .info: return "info.circle"
        }
    }

    private var accentColor: Color {
        TodayPalette.accentColor(for: card.accent, colorScheme: colorScheme)
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.95) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var summaryInk: Color {
        colorScheme == .dark ? Color(white: 0.78) : Color(red: 0.28, green: 0.30, blue: 0.34)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.62) : Color(red: 0.48, green: 0.50, blue: 0.55)
    }

    private var cardBackground: Color {
        colorScheme == .dark
            ? Color(red: 0.13, green: 0.14, blue: 0.16).opacity(0.94)
            : Color.white.opacity(0.92)
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color.white.opacity(0.9)
    }

    private var secondaryButtonFill: Color {
        colorScheme == .dark ? Color.white.opacity(0.10) : Color(red: 0.93, green: 0.94, blue: 0.95)
    }

    private func copyCardText() {
        var lines: [String] = []
        lines.append("[\(card.category)] \(card.title)")
        if !card.summary.isEmpty { lines.append(card.summary) }
        for b in card.blocks {
            if b.label.isEmpty {
                lines.append("- \(b.content)")
            } else {
                lines.append("- \(b.label)：\(b.content)")
            }
        }
        let text = lines.joined(separator: "\n")
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

// MARK: - Briefing Preferences Sheet

struct BriefingPreferencesSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    @State private var draftPreferences: UserPreferences
    @State private var isSaving: Bool = false

    init(state: NomiAppState) {
        self.state = state
        _draftPreferences = State(initialValue: state.preferences)
    }

    private let quickPreferenceTags = [
        "优先梳理日程与未完成待办",
        "结合实时天气给出穿衣带伞建议",
        "关注昨晚睡眠与 Apple 健康恢复",
        "摘要重要未读邮件并提醒回复",
        "结论先行，简洁克制不啰嗦",
    ]

    private let minuteOptions = [0, 15, 30, 45]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $draftPreferences.briefingPreferencesPrompt)
                        .frame(minHeight: 92)
                        .font(.subheadline)
                } header: {
                    Text("内容偏好设置")
                } footer: {
                    Text("告诉 Nomi 你希望晨报和晚报重点关注哪些内容、采用怎样的语气或结构。")
                }

                Section("快捷偏好标签") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(quickPreferenceTags, id: \.self) { tag in
                            Button {
                                appendPreferenceTag(tag)
                            } label: {
                                HStack(spacing: 8) {
                                    Image(systemName: "plus.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(TodayPalette.primaryBlue)
                                    Text(tag)
                                        .font(.footnote)
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                    Spacer()
                                }
                                .padding(.vertical, 3)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                Section("早间简报（晨报）") {
                    Toggle("自动生成早间简报", isOn: $draftPreferences.morningBriefingEnabled)
                    if draftPreferences.morningBriefingEnabled {
                        Stepper(
                            "小时：\(draftPreferences.briefingHour) 点",
                            value: $draftPreferences.briefingHour,
                            in: 5...12
                        )
                        Picker("分钟", selection: $draftPreferences.briefingMinute) {
                            ForEach(minuteOptions, id: \.self) { m in
                                Text(String(format: "%02d 分", m)).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }

                Section("晚间简报（晚报）") {
                    Toggle("自动生成晚间简报", isOn: $draftPreferences.eveningBriefingEnabled)
                    if draftPreferences.eveningBriefingEnabled {
                        Stepper(
                            "小时：\(draftPreferences.eveningBriefingHour) 点",
                            value: $draftPreferences.eveningBriefingHour,
                            in: 18...23
                        )
                        Picker("分钟", selection: $draftPreferences.eveningBriefingMinute) {
                            ForEach(minuteOptions, id: \.self) { m in
                                Text(String(format: "%02d 分", m)).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("简报偏好设置")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "保存中..." : "保存") {
                        Task {
                            isSaving = true
                            state.preferences = draftPreferences
                            await state.savePreferences()
                            isSaving = false
                            dismiss()
                        }
                    }
                    .disabled(isSaving)
                    .tint(TodayPalette.primaryBlue)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 520)
        #endif
    }

    private func appendPreferenceTag(_ tag: String) {
        let current = draftPreferences.briefingPreferencesPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.contains(tag) { return }
        if current.isEmpty {
            draftPreferences.briefingPreferencesPrompt = tag
        } else {
            draftPreferences.briefingPreferencesPrompt = "\(current)；\(tag)"
        }
    }
}

// MARK: - Palette & Symbol Helpers

private enum TodayPalette {
    static let primaryBlue = Color(red: 0.04, green: 0.58, blue: 0.93)
    static let tealInk = Color(red: 0.08, green: 0.59, blue: 0.54)
    static let indigoInk = Color(red: 0.35, green: 0.38, blue: 0.84)

    static func accentColor(for accent: BriefingCardAccent, colorScheme: ColorScheme) -> Color {
        let isDark = colorScheme == .dark
        switch accent {
        case .teal:
            return isDark ? Color(red: 0.32, green: 0.82, blue: 0.76) : Color(red: 0.08, green: 0.58, blue: 0.53)
        case .blue:
            return isDark ? Color(red: 0.39, green: 0.72, blue: 0.98) : Color(red: 0.10, green: 0.51, blue: 0.88)
        case .amber:
            return isDark ? Color(red: 0.95, green: 0.67, blue: 0.30) : Color(red: 0.79, green: 0.44, blue: 0.09)
        case .coral:
            return isDark ? Color(red: 0.95, green: 0.50, blue: 0.44) : Color(red: 0.84, green: 0.33, blue: 0.27)
        case .indigo:
            return isDark ? Color(red: 0.56, green: 0.60, blue: 0.98) : Color(red: 0.35, green: 0.38, blue: 0.82)
        case .green:
            return isDark ? Color(red: 0.35, green: 0.81, blue: 0.53) : Color(red: 0.14, green: 0.58, blue: 0.35)
        }
    }

    static func blockTint(for tone: BriefingCardBlockTone, colorScheme: ColorScheme) -> Color {
        let isDark = colorScheme == .dark
        switch tone {
        case .warning:
            return isDark ? Color(red: 0.96, green: 0.66, blue: 0.32) : Color(red: 0.78, green: 0.43, blue: 0.10)
        case .neutral:
            return isDark ? Color(white: 0.72) : Color(red: 0.36, green: 0.42, blue: 0.47)
        case .action:
            return isDark ? Color(red: 0.31, green: 0.82, blue: 0.76) : Color(red: 0.08, green: 0.56, blue: 0.52)
        case .highlight:
            return isDark ? Color(red: 0.42, green: 0.73, blue: 0.98) : Color(red: 0.11, green: 0.48, blue: 0.84)
        case .info:
            return isDark ? Color(red: 0.58, green: 0.62, blue: 0.98) : Color(red: 0.36, green: 0.40, blue: 0.80)
        }
    }

    static func blockBackground(for tone: BriefingCardBlockTone, colorScheme: ColorScheme) -> Color {
        let isDark = colorScheme == .dark
        switch tone {
        case .warning:
            return isDark ? Color(red: 0.85, green: 0.53, blue: 0.16).opacity(0.16) : Color(red: 0.97, green: 0.94, blue: 0.88)
        case .neutral:
            return isDark ? Color.white.opacity(0.06) : Color(red: 0.95, green: 0.96, blue: 0.97)
        case .action:
            return isDark ? Color(red: 0.10, green: 0.66, blue: 0.60).opacity(0.16) : Color(red: 0.89, green: 0.96, blue: 0.95)
        case .highlight:
            return isDark ? Color(red: 0.14, green: 0.55, blue: 0.91).opacity(0.16) : Color(red: 0.91, green: 0.95, blue: 0.99)
        case .info:
            return isDark ? Color(red: 0.44, green: 0.47, blue: 0.92).opacity(0.16) : Color(red: 0.93, green: 0.94, blue: 0.98)
        }
    }
}

private enum TodaySymbolResolver {
    @MainActor
    static func resolve(_ name: String, fallback: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        #if canImport(UIKit)
        return UIImage(systemName: trimmed) != nil ? trimmed : fallback
        #elseif canImport(AppKit)
        return NSImage(systemSymbolName: trimmed, accessibilityDescription: nil) != nil ? trimmed : fallback
        #else
        return trimmed
        #endif
    }
}
