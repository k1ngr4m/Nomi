import SwiftUI
import NomiCore

// MARK: - Health Helpers

enum HealthMetricFormatter {
    static func sleepParts(hours: Double?) -> (hours: Int, minutes: Int)? {
        guard let hours, hours > 0 else { return nil }
        let total = Int((hours * 60).rounded())
        return (total / 60, total % 60)
    }

    static func formattedSteps(_ steps: Int?) -> String {
        guard let steps else { return "--" }
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        return formatter.string(from: NSNumber(value: steps)) ?? "\(steps)"
    }

    static func totalDataItemsCount(health: AppleHealthState) -> Int {
        guard health.hasData else { return 0 }
        let metricCount = HealthDataBuilder.buildAllItems(from: health).count
        let hasProfile = !health.profile.biologicalSex.isEmpty
            || health.profile.age != nil
            || !health.profile.bloodType.isEmpty
        return metricCount + (hasProfile ? 1 : 0) + health.recentWorkouts.count
    }
}

// MARK: - Health Memory Detail View (Matches Health Detail Reference Screenshot)

struct HealthMemoryDetailView: View {
    @Bindable var state: NomiAppState
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset
    @State private var showNewHealthMemory: Bool = false
    @State private var showHealthManageSheet: Bool = false

    private var isEmbeddedInMacRightPane: Bool {
        macRightPaneTopInset > 0
    }

    private var health: AppleHealthState { state.appleHealth }

    private var healthMemories: [MemoryItem] {
        state.memories
            .filter { $0.category == .health }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    /// Up to 7 recent days ordered oldest -> newest (left to right in sparklines)
    private var last7DaysAsc: [AppleHealthDailySummary] {
        let slice = Array(health.dailySummaries.prefix(7))
        return slice.reversed()
    }

    private var syncTimeLabel: String {
        guard let synced = health.syncedAt else { return "" }
        return MemoryDateFormatters.hourMinute(synced)
    }

    private var totalDataCount: Int {
        HealthMetricFormatter.totalDataItemsCount(health: health)
    }

    private let twoColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if isEmbeddedInMacRightPane {
                    HStack(spacing: 10) {
                        MacRightPaneBackButton()

                        Text("健康")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Spacer()

                        NavigationLink {
                            HealthDataSourcesView(state: state)
                        } label: {
                            HealthSyncCloudLabel(
                                isSyncing: state.isSyncingHealth,
                                isHealthy: health.isEnabled && health.hasData
                            )
                            .frame(width: 34, height: 34)
                            .background(NomiTheme.elevated, in: Circle())
                            .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                            .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                        }
                        .buttonStyle(.plain)
                        .help("查看已连接的数据源")

                        Button {
                            showNewHealthMemory = true
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .frame(width: 34, height: 34)
                                .background(NomiTheme.elevated, in: Circle())
                                .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                                .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                        }
                        .buttonStyle(.plain)
                        .help("新建健康记录")
                    }
                }

                // Section 1: 今天 (2x2 Metric Cards with 7-day charts)
                VStack(alignment: .leading, spacing: 12) {
                    Text("今天")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    if health.hasData {
                        LazyVGrid(columns: twoColumns, spacing: 12) {
                            sleepMetricCard
                            restingHeartRateCard
                            hrvMetricCard
                            stepsMetricCard
                        }
                    } else {
                        notConnectedHealthBanner
                    }
                }

                // Centered Link: 查看全部 N 项健康数据 >
                NavigationLink {
                    HealthDataListView(state: state)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "heart.text.square.fill")
                            .font(.subheadline)
                            .foregroundStyle(Color(red: 0.94, green: 0.34, blue: 0.42))
                        Text(
                            totalDataCount > 0
                                ? "查看全部 \(totalDataCount) 项健康数据"
                                : "连接并查看全部 Apple 健康数据"
                        )
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary.opacity(0.75))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.plain)

                // Section 2: 周报
                if health.hasData {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("周报")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        weeklyReportRowCard
                    }
                }

                // Section 3: 健康记录 (2-column note cards)
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("健康记录")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        if !healthMemories.isEmpty {
                            Text("\(healthMemories.count) 条")
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        Spacer()

                        if health.hasData {
                            Button {
                                Task {
                                    await state.summarizeAppleHealthRecords(useAI: true, force: true, silent: false)
                                }
                            } label: {
                                HStack(spacing: 4) {
                                    if state.isSummarizingHealthRecords {
                                        ProgressView()
                                            .controlSize(.mini)
                                        Text("归纳中...")
                                    } else {
                                        Image(systemName: "sparkles")
                                            .font(.caption2.weight(.semibold))
                                        Text(healthMemories.isEmpty ? "自动归纳历史" : "重新归纳")
                                    }
                                }
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(NomiTheme.accentSoft, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(state.isSummarizingHealthRecords)
                        }
                    }

                    if healthMemories.isEmpty {
                        VStack(spacing: 10) {
                            if state.isSummarizingHealthRecords {
                                ProgressView()
                                    .tint(NomiTheme.accent)
                                Text("正在自动归纳历史健康记录...")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                Text("正在整理近 30 天睡眠、静息心率、HRV 与活动基线。")
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            } else {
                                Text("暂无健康记录")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                Text(
                                    health.hasData
                                        ? "点击右上角「自动归纳历史」即可基于已同步的 Apple 健康数据自动生成睡眠、恢复与运动基线记录。"
                                        : "连接并同步 Apple 健康后，Nomi 将自动归纳总结你的历史睡眠、心率恢复与运动记录。"
                                )
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .multilineTextAlignment(.center)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(24)
                        .background(
                            NomiTheme.surface,
                            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.7)
                        )
                    } else {
                        LazyVGrid(columns: twoColumns, spacing: 12) {
                            ForEach(healthMemories) { item in
                                NavigationLink {
                                    MemoryNoteDetailView(state: state, memoryID: item.id)
                                } label: {
                                    MemoryNoteCardView(
                                        item: item,
                                        showBucketBadge: false,
                                        datePrefix: "更新于"
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8 + macRightPaneTopInset)
            .padding(.bottom, 28)
        }
        .background(NomiTheme.canvas.ignoresSafeArea())
        .navigationTitle(isEmbeddedInMacRightPane ? "" : "健康")
        .navigationBarBackButtonHidden(isEmbeddedInMacRightPane)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !isEmbeddedInMacRightPane {
                ToolbarItemGroup(placement: .primaryAction) {
                    NavigationLink {
                        HealthDataSourcesView(state: state)
                    } label: {
                        HealthSyncCloudLabel(
                            isSyncing: state.isSyncingHealth,
                            isHealthy: health.isEnabled && health.hasData
                        )
                    }
                    .help("查看已连接的数据源")

                    Button {
                        showNewHealthMemory = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                    }
                    .help("新建健康记录")
                }
            }
        }
        .task {
            await state.refreshAppleHealthSummary()
            await state.ensureAutoHealthRecordsIfNeeded()
        }
        .sheet(isPresented: $showNewHealthMemory) {
            MemoryEditorSheet(
                state: state,
                existing: nil,
                initialCategory: .health,
                initialFolderID: nil
            )
        }
        .sheet(isPresented: $showHealthManageSheet) {
            AppleHealthIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }

    // MARK: - 4 Today Metric Cards

    private var sleepMetricCard: some View {
        let latestSleep = health.today?.sleepHours
            ?? health.dailySummaries.first(where: { $0.sleepHours != nil })?.sleepHours
        let values = padded7Values(last7DaysAsc.map { $0.sleepHours })

        return healthMetricCardShell(
            icon: "moon.fill",
            iconColor: Color(red: 0.12, green: 0.60, blue: 0.94),
            title: "睡眠",
            timeText: syncTimeLabel
        ) {
            if let parts = HealthMetricFormatter.sleepParts(hours: latestSleep) {
                HStack(alignment: .firstTextBaseline, spacing: 2) {
                    Text("\(parts.hours)")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text("小时")
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                    Text("\(parts.minutes)")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text("分钟")
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            } else {
                Text("--")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
        } chart: {
            SevenDayBarSparkline(
                values: values,
                accentColor: Color(red: 0.12, green: 0.60, blue: 0.94)
            )
        }
    }

    private var restingHeartRateCard: some View {
        let latestHR = health.today?.restingHeartRate
            ?? health.today?.heartRateAvg
            ?? health.dailySummaries.compactMap { $0.restingHeartRate ?? $0.heartRateAvg }.first
        let values = padded7Values(last7DaysAsc.map { $0.restingHeartRate ?? $0.heartRateAvg })

        return healthMetricCardShell(
            icon: "heart.fill",
            iconColor: Color(red: 0.96, green: 0.52, blue: 0.16),
            title: "静息心率",
            timeText: syncTimeLabel
        ) {
            if let hr = latestHR {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(Int(hr.rounded()))")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text("次/分")
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            } else {
                Text("--")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
        } chart: {
            SevenDayLineSparkline(
                values: values,
                lineColor: Color(red: 0.96, green: 0.52, blue: 0.16)
            )
        }
    }

    private var hrvMetricCard: some View {
        let latestHRV = health.today?.hrvMs
            ?? health.dailySummaries.compactMap(\.hrvMs).first
        let values = padded7Values(last7DaysAsc.map { $0.hrvMs })

        return healthMetricCardShell(
            icon: "heart.fill",
            iconColor: Color(red: 0.92, green: 0.72, blue: 0.12),
            title: "HRV",
            timeText: syncTimeLabel
        ) {
            if let hrv = latestHRV {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text("\(Int(hrv.rounded()))")
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text("毫秒")
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            } else {
                Text("--")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
        } chart: {
            SevenDayLineSparkline(
                values: values,
                lineColor: Color(red: 0.28, green: 0.66, blue: 0.78)
            )
        }
    }

    private var stepsMetricCard: some View {
        let latestSteps = health.today?.steps
            ?? health.dailySummaries.compactMap(\.steps).first
        let values = padded7Values(last7DaysAsc.map { $0.steps.map(Double.init) })

        return healthMetricCardShell(
            icon: "figure.walk",
            iconColor: Color(red: 0.24, green: 0.72, blue: 0.42),
            title: "步数",
            timeText: syncTimeLabel
        ) {
            if let steps = latestSteps {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(HealthMetricFormatter.formattedSteps(steps))
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Text("步")
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            } else {
                Text("--")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
        } chart: {
            SevenDayBarSparkline(
                values: values,
                accentColor: Color(red: 0.12, green: 0.60, blue: 0.94)
            )
        }
    }

    private func healthMetricCardShell<ValueContent: View, ChartContent: View>(
        icon: String,
        iconColor: Color,
        title: String,
        timeText: String,
        @ViewBuilder value: () -> ValueContent,
        @ViewBuilder chart: () -> ChartContent
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if !timeText.isEmpty {
                    Text(timeText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            }

            value()

            Spacer(minLength: 0)

            chart()
                .frame(height: 44)
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 146, alignment: .topLeading)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
        )
    }

    private var notConnectedHealthBanner: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(Color(red: 0.96, green: 0.36, blue: 0.42).opacity(0.16))
                        .frame(width: 44, height: 44)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(Color(red: 0.94, green: 0.30, blue: 0.38))
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("连接 Apple 健康")
                        .font(.headline)
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text(
                        state.isHealthKitSupportedOnDevice
                            ? "同步睡眠、静息心率、HRV 与步数，在这里查看 7 天趋势和周报。"
                            : "请在同账号的 iPhone 端授权同步 Apple 健康，此处将自动展示最新数据。"
                    )
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                }
            }

            Button {
                showHealthManageSheet = true
            } label: {
                Text(state.isHealthKitSupportedOnDevice ? "授权并同步" : "查看连接说明")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(NomiTheme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
        )
    }

    private var weeklyReportRowCard: some View {
        Group {
            if let report = state.appleHealthWeeklyReport {
                NavigationLink {
                    HealthWeeklyReportDetailView(state: state)
                } label: {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(NomiTheme.surface)
                                .frame(width: 44, height: 44)
                            Image(systemName: report.isAIGenerated ? "sparkles.rectangle.stack" : "newspaper.fill")
                                .font(.system(size: 18, weight: .medium))
                                .foregroundStyle(NomiTheme.accent)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(report.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .lineLimit(1)
                                if report.isAIGenerated {
                                    Text("AI")
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(NomiTheme.accent)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(NomiTheme.accentSoft, in: Capsule())
                                }
                            }
                            Text(report.preview)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkSecondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary.opacity(0.6))
                    }
                    .padding(14)
                    .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 12) {
                    ProgressView().controlSize(.small)
                    Text("正在汇总本周健康数据...")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                    Spacer()
                }
                .padding(16)
                .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
        }
    }

    private func padded7Values(_ raw: [Double?]) -> [Double?] {
        if raw.count >= 7 {
            return Array(raw.suffix(7))
        }
        return Array(repeating: nil, count: 7 - raw.count) + raw
    }
}

// MARK: - Health Weekly Report Full View

struct HealthWeeklyReportDetailView: View {
    @Bindable var state: NomiAppState
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset

    private var isEmbeddedInMacRightPane: Bool {
        macRightPaneTopInset > 0
    }

    private var report: AppleHealthWeeklyReport? {
        state.appleHealthWeeklyReport
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if isEmbeddedInMacRightPane {
                    HStack(spacing: 10) {
                        MacRightPaneBackButton()

                        Text("健康周报")
                            .font(.system(size: 24, weight: .bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        Spacer()

                        Button {
                            Task { await state.generateAppleHealthWeeklyReport(force: true) }
                        } label: {
                            HStack(spacing: 5) {
                                if state.isGeneratingHealthWeeklyReport {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "sparkles")
                                        .font(.caption.weight(.semibold))
                                }
                                Text(report?.isAIGenerated == true ? "重新生成" : "AI 深度生成")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(NomiTheme.accent)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(NomiTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(state.isGeneratingHealthWeeklyReport || !state.appleHealth.hasData)
                    }
                    .padding(.top, macRightPaneTopInset)
                }

                if let report {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 8) {
                            Text(report.isAIGenerated ? "AI 深度健康周报" : "自动统计周报")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(NomiTheme.accentSoft, in: Capsule())

                            Spacer()

                            Text("生成于 \(report.generatedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption2)
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        Text(report.title)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(NomiTheme.inkPrimary)

                        if !report.highlights.isEmpty {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(report.highlights, id: \.self) { point in
                                    HStack(alignment: .top, spacing: 8) {
                                        Circle()
                                            .fill(NomiTheme.accent)
                                            .frame(width: 5, height: 5)
                                            .padding(.top, 6)
                                        Text(point)
                                            .font(.subheadline)
                                            .foregroundStyle(NomiTheme.inkPrimary)
                                    }
                                }
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        Divider()
                            .overlay(NomiTheme.hairline.opacity(0.8))

                        NomiMarkdownView(markdown: report.summaryMarkdown)
                    }
                    .padding(20)
                    .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 24, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
                    )
                } else {
                    ContentUnavailableView(
                        "暂无健康周报",
                        systemImage: "newspaper",
                        description: Text("同步至少 1 天的 Apple 健康数据后即可查看周报。")
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.top, 36)
                }
            }
            .padding(16)
        }
        .background(NomiTheme.canvas.ignoresSafeArea())
        .navigationTitle(isEmbeddedInMacRightPane ? "" : "健康周报")
        .navigationBarBackButtonHidden(isEmbeddedInMacRightPane)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if !isEmbeddedInMacRightPane {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await state.generateAppleHealthWeeklyReport(force: true) }
                    } label: {
                        if state.isGeneratingHealthWeeklyReport {
                            ProgressView().controlSize(.small)
                        } else {
                            Label(
                                report?.isAIGenerated == true ? "重新生成" : "AI 深度生成",
                                systemImage: "sparkles"
                            )
                        }
                    }
                    .disabled(state.isGeneratingHealthWeeklyReport || !state.appleHealth.hasData)
                }
            }
        }
    }
}

// MARK: - 7-Day Sparklines (Pure SwiftUI, iOS & macOS Native)

private struct SevenDayBarSparkline: View {
    let values: [Double?]
    let accentColor: Color

    var body: some View {
        let nonZeroMax = values.compactMap { $0 }.max() ?? 1
        let safeMax = max(nonZeroMax, 0.001)
        let lastValidIndex = values.lastIndex(where: { ($0 ?? 0) > 0 }) ?? (values.count - 1)

        GeometryReader { geo in
            HStack(alignment: .bottom, spacing: 5) {
                ForEach(Array(values.enumerated()), id: \.offset) { idx, val in
                    let normalized = val.map { max(0.12, min(1.0, $0 / safeMax)) } ?? 0.12
                    let barHeight = max(5, geo.size.height * normalized)
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(
                            idx == lastValidIndex && (val ?? 0) > 0
                                ? accentColor
                                : NomiTheme.hairline.opacity(val == nil ? 0.35 : 0.95)
                        )
                        .frame(maxWidth: .infinity)
                        .frame(height: barHeight)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }
}

private struct SevenDayLineSparkline: View {
    let values: [Double?]
    let lineColor: Color

    var body: some View {
        Canvas { context, size in
            let valid = values.compactMap { $0 }
            let count = max(values.count, 2)
            let horizontalInset: CGFloat = 5
            let verticalInset: CGFloat = 6
            let plotWidth = max(1, size.width - horizontalInset * 2)
            let plotHeight = max(1, size.height - verticalInset * 2)

            // Subtle horizontal guide lines
            for frac in [0.25, 0.55, 0.85] {
                let y = verticalInset + plotHeight * frac
                var guide = Path()
                guide.move(to: CGPoint(x: 0, y: y))
                guide.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(
                    guide,
                    with: .color(Color.gray.opacity(0.18)),
                    style: StrokeStyle(lineWidth: 0.6, dash: [2, 3])
                )
            }

            guard !valid.isEmpty else { return }
            let minVal = valid.min() ?? 0
            let maxVal = valid.max() ?? 1
            let span = max(maxVal - minVal, 1.0)

            var points: [CGPoint] = []
            for (idx, val) in values.enumerated() {
                guard let val else { continue }
                let x = horizontalInset + plotWidth * CGFloat(idx) / CGFloat(count - 1)
                let norm = (val - minVal) / span
                let y = verticalInset + plotHeight * (1.0 - CGFloat(norm) * 0.72 - 0.14)
                points.append(CGPoint(x: x, y: y))
            }

            guard !points.isEmpty else { return }
            if points.count >= 2 {
                var path = Path()
                path.move(to: points[0])
                for pt in points.dropFirst() {
                    path.addLine(to: pt)
                }
                context.stroke(
                    path,
                    with: .color(lineColor.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round)
                )
            }

            for pt in points {
                let dotRect = CGRect(x: pt.x - 2.6, y: pt.y - 2.6, width: 5.2, height: 5.2)
                context.fill(Path(ellipseIn: dotRect), with: .color(NomiTheme.elevated))
                context.stroke(Path(ellipseIn: dotRect), with: .color(lineColor), lineWidth: 1.4)
            }
        }
    }
}

// MARK: - Shared Cloud Status Button Label

struct HealthSyncCloudLabel: View {
    let isSyncing: Bool
    let isHealthy: Bool

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            if isSyncing {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: "icloud")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
            }
            Circle()
                .fill(isHealthy ? Color.green : Color.orange)
                .frame(width: 7, height: 7)
                .overlay(Circle().stroke(NomiTheme.canvas, lineWidth: 1.2))
                .offset(x: 2, y: 2)
        }
    }
}

// MARK: - Connected Data Sources View ("已连接的数据源")

struct HealthDataSourcesView: View {
    @Bindable var state: NomiAppState
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset
    @State private var showManageSheet: Bool = false

    private var isEmbeddedInMacRightPane: Bool {
        macRightPaneTopInset > 0
    }

    private var health: AppleHealthState { state.appleHealth }

    private let syncGreen = Color(red: 0.14, green: 0.66, blue: 0.39)

    private var statusDisplay: (text: String, color: Color) {
        if state.isSyncingHealth {
            return ("同步中...", NomiTheme.accent)
        }
        if !health.isEnabled {
            return (health.hasData ? "已暂停" : "未连接", Color.orange)
        }
        if health.hasData {
            return ("已同步", syncGreen)
        }
        return ("等待同步", Color.orange)
    }

    private var lastSyncedText: String {
        guard let syncedAt = health.syncedAt else { return "尚未同步" }
        let interval = max(0, Date().timeIntervalSince(syncedAt))
        if interval < 60 {
            return "刚刚"
        }
        if interval < 3600 {
            return "\(Int(interval / 60))分钟前"
        }
        if interval < 86400 {
            return "\(Int(interval / 3600))小时前"
        }
        let days = Int(interval / 86400)
        if days <= 7 {
            return "\(days)天前"
        }
        return MemoryDateFormatters.monthDay(syncedAt)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 10) {
                    if isEmbeddedInMacRightPane {
                        MacRightPaneBackButton()
                    }
                    Text("已连接的数据源")
                        .font(isEmbeddedInMacRightPane ? .system(size: 24, weight: .bold) : .title3.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Spacer()
                }
                .padding(.top, isEmbeddedInMacRightPane ? macRightPaneTopInset : 4)

                // Apple Health Source Card
                VStack(alignment: .leading, spacing: 14) {
                    // Header: Apple Health App Icon + Name
                    HStack(spacing: 12) {
                        ZStack(alignment: .topTrailing) {
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(Color.white)
                                .frame(width: 42, height: 42)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .stroke(NomiTheme.hairline.opacity(0.9), lineWidth: 0.8)
                                )
                                .shadow(color: Color.black.opacity(0.05), radius: 4, y: 1)

                            Image(systemName: "heart.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(
                                    LinearGradient(
                                        colors: [
                                            Color(red: 1.0, green: 0.25, blue: 0.42),
                                            Color(red: 0.94, green: 0.10, blue: 0.32),
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                                .padding(.top, 7)
                                .padding(.trailing, 7)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("Apple Health")
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(NomiTheme.inkPrimary)
                            if !health.deviceName.isEmpty {
                                Text(health.deviceName)
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                        }

                        Spacer()
                    }

                    // Inner grouped status & last-sync card
                    VStack(spacing: 0) {
                        HStack {
                            Text("状态")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(statusDisplay.color)
                                    .frame(width: 7, height: 7)
                                Text(statusDisplay.text)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(statusDisplay.color)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)

                        Divider()
                            .overlay(NomiTheme.hairline.opacity(0.65))
                            .padding(.horizontal, 14)

                        HStack {
                            Text("上次同步")
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            Text(lastSyncedText)
                                .font(.subheadline)
                                .foregroundStyle(NomiTheme.inkPrimary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 14)
                    }
                    .background(
                        NomiTheme.elevated,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.7), lineWidth: 0.6)
                    )

                    // Bottom centered "立即同步" action
                    Button {
                        Task {
                            if state.isHealthKitSupportedOnDevice {
                                await state.syncAppleHealth(requestPermissionIfNeeded: true, silent: false)
                            } else {
                                await state.refreshAppleHealthSummary()
                                state.toastMessage = "已刷新云端健康摘要"
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if state.isSyncingHealth {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(syncGreen)
                                Text("正在同步...")
                                    .font(.subheadline.weight(.medium))
                            } else {
                                Image(systemName: "arrow.clockwise")
                                    .font(.subheadline.weight(.medium))
                                Text(state.isHealthKitSupportedOnDevice ? "立即同步" : "立即刷新")
                                    .font(.subheadline.weight(.medium))
                            }
                        }
                        .foregroundStyle(syncGreen)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                    .buttonStyle(.plain)
                    .disabled(state.isSyncingHealth)
                }
                .padding(16)
                .background(
                    NomiTheme.surface,
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 24, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.85), lineWidth: 0.85)
                )

                // Subtle secondary link to manage permissions / clear data
                Button {
                    showManageSheet = true
                } label: {
                    HStack {
                        Label("管理 Apple Health 连接与数据", systemImage: "slider.horizontal.3")
                            .font(.subheadline)
                            .foregroundStyle(NomiTheme.inkSecondary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary.opacity(0.6))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .background(
                        NomiTheme.elevated,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
                    )
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .background(NomiTheme.canvas.ignoresSafeArea())
        .navigationBarBackButtonHidden(isEmbeddedInMacRightPane)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            await state.refreshAppleHealthSummary()
        }
        .sheet(isPresented: $showManageSheet) {
            AppleHealthIntegrationFlowSheet(state: state)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
    }
}
