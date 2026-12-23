import SwiftUI
import NomiCore

struct MemoryDrawerView: View {
    @Bindable var state: NomiAppState
    var isEmbedded: Bool = false
    var embeddedTopPadding: CGFloat = 0
    @Environment(\.dismiss) private var dismiss

    @State private var searchText: String = ""
    @State private var showNewMemorySheet: Bool = false
    @State private var showNewFolderSheet: Bool = false
    @State private var folderToRename: MemoryFolder?
    @State private var folderToDelete: MemoryFolder?

    private let gridColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    /// Preset categories that currently have at least one unfoldered regular note item.
    private var visiblePresetCategories: [(category: MemoryCategory, count: Int)] {
        MemoryCategory.allCases.compactMap { cat in
            let count = state.regularNoteMemories.filter { $0.folderID == nil && $0.category == cat }.count
            return count > 0 ? (cat, count) : nil
        }
    }

    private var healthMemoriesCount: Int {
        state.memories.filter { $0.category == .health }.count
    }

    private var searchResults: [MemoryItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !q.isEmpty else { return [] }
        return state.memories
            .filter { item in
                item.displayTitle.lowercased().contains(q)
                    || item.content.lowercased().contains(q)
                    || item.bucketDisplayName.lowercased().contains(q)
            }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // Header row: "记忆" + "全部" + top-right circular add menu button
                    headerSection

                    // Search pill bar
                    searchBar

                    if isSearching {
                        searchResultsSection
                    } else {
                        // 1. Pinned Master Profile Hero Card ("关于 {userName}")
                        profileHeroSection

                        // 2. Per-Source Deep Analysis Docs (calendar-and-reminders, finance-and-lifestyle, etc.)
                        if !state.sourceDocMemories.isEmpty {
                            sourceDocsSection
                        }

                        // 3. Health Metrics Hero Card (linked to Apple Health + Weekly Reports)
                        NavigationLink {
                            HealthMemoryDetailView(state: state)
                        } label: {
                            healthHeroCard
                        }
                        .buttonStyle(.plain)

                        // 4. Two-column Folder Grid (custom folders + non-empty preset categories for regular notes)
                        if state.memoryFolders.isEmpty && visiblePresetCategories.isEmpty {
                            emptyFoldersHintCard
                        } else {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("对话沉淀与文件夹")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .padding(.leading, 4)

                                LazyVGrid(columns: gridColumns, spacing: 12) {
                                    ForEach(state.memoryFolders) { folder in
                                        let count = state.memories.filter { $0.folderID == folder.id }.count
                                        NavigationLink {
                                            MemoryFolderDetailView(state: state, bucket: .customFolder(folder.id))
                                        } label: {
                                            folderCard(
                                                title: folder.name,
                                                count: count,
                                                isCustom: true,
                                                category: nil
                                            )
                                        }
                                        .buttonStyle(.plain)
                                        .contextMenu {
                                            Button {
                                                folderToRename = folder
                                            } label: {
                                                Label("重命名文件夹", systemImage: "pencil")
                                            }
                                            Button(role: .destructive) {
                                                folderToDelete = folder
                                            } label: {
                                                Label("删除文件夹", systemImage: "trash")
                                            }
                                        }
                                    }

                                    ForEach(visiblePresetCategories, id: \.category) { entry in
                                        NavigationLink {
                                            MemoryFolderDetailView(state: state, bucket: .preset(entry.category))
                                        } label: {
                                            folderCard(
                                                title: entry.category.displayName,
                                                count: entry.count,
                                                isCustom: false,
                                                category: entry.category
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8 + embeddedTopPadding)
                .padding(.bottom, 28)
            }
            .background(NomiTheme.canvas.ignoresSafeArea())
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                if !isEmbedded {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
            .refreshable {
                await state.reloadMemories()
                await state.refreshAppleHealthSummary()
            }
            .task {
                if state.memoryFolders.isEmpty {
                    await state.reloadMemoryFolders()
                }
                await state.refreshAppleHealthSummary()
                await state.ensureAutoHealthRecordsIfNeeded()
            }
            .sheet(isPresented: $showNewMemorySheet) {
                MemoryEditorSheet(state: state)
            }
            .sheet(isPresented: $showNewFolderSheet) {
                MemoryFolderEditorSheet(state: state)
            }
            .sheet(item: $folderToRename) { folder in
                MemoryFolderEditorSheet(state: state, editingFolder: folder)
            }
            .confirmationDialog(
                "确认删除文件夹「\(folderToDelete?.name ?? "")」？",
                isPresented: Binding(
                    get: { folderToDelete != nil },
                    set: { if !$0 { folderToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                Button("删除文件夹", role: .destructive) {
                    if let target = folderToDelete {
                        folderToDelete = nil
                        Task { _ = await state.deleteMemoryFolder(target) }
                    }
                }
                Button("取消", role: .cancel) {
                    folderToDelete = nil
                }
            } message: {
                Text("删除后，文件夹内的记忆会保留并自动移回默认分类，不会丢失。")
            }
        }
        #if os(macOS)
        .frame(minWidth: isEmbedded ? nil : 680, minHeight: isEmbedded ? nil : 620)
        #endif
    }

    // MARK: - Header ("记忆" + "全部" + Circular Add Button)

    private var headerSection: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("记忆")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                NavigationLink {
                    MemoryFolderDetailView(state: state, bucket: .all)
                } label: {
                    HStack(spacing: 4) {
                        Text("全部")
                            .font(.subheadline.weight(.medium))
                        Text("(\(state.memories.count))")
                            .font(.caption.monospacedDigit())
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                    }
                    .foregroundStyle(NomiTheme.inkSecondary)
                }
                .buttonStyle(.plain)
            }

            Spacer()

            HStack(spacing: 10) {
                Button {
                    Task { await state.synthesizeMemories(scope: "all", force: true) }
                } label: {
                    ZStack {
                        Circle()
                            .fill(NomiTheme.elevated)
                            .frame(width: 44, height: 44)
                            .overlay(
                                Circle()
                                    .stroke(NomiTheme.hairline, lineWidth: 0.9)
                            )
                            .shadow(color: Color.black.opacity(0.05), radius: 6, y: 2)

                        if state.isSynthesizingMemories {
                            ProgressView()
                                .controlSize(.small)
                                .tint(NomiTheme.accent)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(NomiTheme.accent)
                        }
                    }
                }
                .buttonStyle(.plain)
                .disabled(state.isSynthesizingMemories)
                .help("基于已接入数据源深度刷新记忆档案")
                .accessibilityLabel("深度刷新记忆档案")

                Menu {
                    Button {
                        Task { await state.synthesizeMemories(scope: "all", force: true) }
                    } label: {
                        Label("一键深度刷新记忆", systemImage: "sparkles")
                    }
                    .disabled(state.isSynthesizingMemories)
                    Divider()
                    Button {
                        showNewMemorySheet = true
                    } label: {
                        Label("新建记忆", systemImage: "square.and.pencil")
                    }
                    Button {
                        showNewFolderSheet = true
                    } label: {
                        Label("新建文件夹", systemImage: "folder.badge.plus")
                    }
                } label: {
                    ZStack {
                        Circle()
                            .fill(NomiTheme.elevated)
                            .frame(width: 44, height: 44)
                            .overlay(
                                Circle()
                                    .stroke(NomiTheme.hairline, lineWidth: 0.9)
                            )
                            .shadow(color: Color.black.opacity(0.05), radius: 6, y: 2)

                        ZStack(alignment: .bottomTrailing) {
                            Image(systemName: "book")
                                .font(.system(size: 17, weight: .medium))
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(NomiTheme.accent)
                                .background(Circle().fill(NomiTheme.elevated).padding(-1))
                                .offset(x: 4, y: 3)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("新建记忆或文件夹")
            }
        }
    }

    // MARK: - Pinned Core Profile Hero Card ("profile")

    @ViewBuilder
    private var profileHeroSection: some View {
        if let profile = state.profileMemory {
            NavigationLink {
                MemoryNoteDetailView(state: state, memoryID: profile.id)
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        HStack(spacing: 5) {
                            Image(systemName: "person.text.rectangle.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.accent)
                            Text("profile")
                                .font(.caption.monospaced().weight(.semibold))
                                .foregroundStyle(NomiTheme.accent)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(NomiTheme.accentSoft, in: Capsule())

                        Spacer()

                        Text("更新于 \(MemoryDateFormatters.relativeOrShortDate(profile.updatedAt))")
                            .font(.caption2)
                            .foregroundStyle(NomiTheme.inkSecondary)

                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkSecondary.opacity(0.7))
                    }

                    Text(profile.displayTitle)
                        .font(.title3.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    Text(MemoryDateFormatters.plainPreview(from: profile.content))
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineLimit(3)
                        .lineSpacing(3)
                        .multilineTextAlignment(.leading)

                    if !profile.sourceTags.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(profile.sourceTags.prefix(6), id: \.self) { tag in
                                    Text(tag)
                                        .font(.system(size: 10.5, weight: .medium))
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 3)
                                        .background(NomiTheme.surface, in: Capsule())
                                }
                            }
                        }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    LinearGradient(
                        colors: [
                            NomiTheme.elevated,
                            NomiTheme.accentSoft.opacity(0.35),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(NomiTheme.hairline.opacity(0.85), lineWidth: 0.8)
                )
                .shadow(color: Color.black.opacity(0.04), radius: 8, y: 3)
            }
            .buttonStyle(.plain)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    ZStack {
                        Circle()
                            .fill(NomiTheme.accentSoft)
                            .frame(width: 38, height: 38)
                        Image(systemName: "sparkles")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.accent)
                    }
                    Text("生成你的深度个人档案（profile）")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Spacer()
                }

                Button {
                    Task { await state.synthesizeMemories(scope: "all", force: true) }
                } label: {
                    HStack(spacing: 6) {
                        if state.isSynthesizingMemories {
                            ProgressView()
                                .controlSize(.small)
                                .tint(NomiTheme.canvas)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.caption.weight(.semibold))
                        }
                        Text(state.isSynthesizingMemories ? "正在深度提炼多源记忆..." : "一键生成深度档案")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(NomiTheme.canvas)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(NomiTheme.inkPrimary, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(state.isSynthesizingMemories)
            }
            .padding(16)
            .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
            )
        }
    }

    // MARK: - Per-Source Deep Analysis Docs Section

    private var sourceDocsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("数据源洞察档案")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .padding(.leading, 4)
                Spacer()
                Text("\(state.sourceDocMemories.count) 篇")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            LazyVGrid(columns: gridColumns, spacing: 12) {
                ForEach(state.sourceDocMemories) { doc in
                    NavigationLink {
                        MemoryNoteDetailView(state: state, memoryID: doc.id)
                    } label: {
                        sourceDocCard(doc)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func sourceDocCard(_ doc: MemoryItem) -> some View {
        let spec = Self.sourceDocVisualSpec(for: doc.docSlug ?? "")
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: spec.icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(spec.color)
                    .frame(width: 24, height: 24)
                    .background(spec.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                if let slug = doc.docSlug {
                    Text(slug)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
            }

            Text(doc.displayTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Text(MemoryDateFormatters.plainPreview(from: doc.content))
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineLimit(3)
                .lineSpacing(2)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 0)

            Text("更新于 \(MemoryDateFormatters.relativeOrShortDate(doc.updatedAt))")
                .font(.caption2)
                .foregroundStyle(NomiTheme.inkSecondary.opacity(0.85))
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 146, alignment: .topLeading)
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
        )
    }

    private static func sourceDocVisualSpec(for slug: String) -> (icon: String, color: Color) {
        switch slug {
        case "calendar-and-reminders":
            return ("calendar", Color(red: 0.90, green: 0.34, blue: 0.28))
        case "health-and-rhythm":
            return ("heart.fill", Color(red: 0.96, green: 0.32, blue: 0.42))
        case "finance-and-lifestyle":
            return ("yensign.circle.fill", Color(red: 0.94, green: 0.64, blue: 0.16))
        case "email-and-work":
            return ("envelope.fill", Color(red: 0.22, green: 0.56, blue: 0.96))
        case "devices-and-footprints":
            return ("laptopcomputer.and.iphone", Color(red: 0.20, green: 0.68, blue: 0.52))
        case "work-tools":
            return ("briefcase.fill", Color(red: 0.46, green: 0.42, blue: 0.92))
        default:
            return ("doc.text.fill", NomiTheme.accent)
        }
    }

    // MARK: - Search Bar

    private var searchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
            TextField("搜索记忆标题、正文或文件夹...", text: $searchText)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkPrimary)
            if !searchText.isEmpty {
                Button {
                    searchText = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary.opacity(0.75))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 13)
        .padding(.vertical, 10)
        .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7)
        )
    }

    // MARK: - Search Results

    private var searchResultsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("搜索结果 (\(searchResults.count))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)
                .padding(.leading, 4)

            if searchResults.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(NomiTheme.inkSecondary.opacity(0.5))
                    Text("没有找到与「\(searchText)」相关的记忆")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
            } else {
                LazyVGrid(columns: gridColumns, spacing: 12) {
                    ForEach(searchResults) { item in
                        NavigationLink {
                            MemoryNoteDetailView(state: state, memoryID: item.id)
                        } label: {
                            MemoryNoteCardView(
                                item: item,
                                showBucketBadge: true,
                                datePrefix: "更新于"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    // MARK: - Top Health Hero Card (Matches Reference Layout)

    private var healthHeroCard: some View {
        let health = state.appleHealth
        let dataCount = HealthMetricFormatter.totalDataItemsCount(health: health)
        let latestSleep = health.today?.sleepHours
            ?? health.dailySummaries.compactMap(\.sleepHours).first
        let latestHR = health.today?.restingHeartRate
            ?? health.today?.heartRateAvg
            ?? health.dailySummaries.compactMap { $0.restingHeartRate ?? $0.heartRateAvg }.first
        let latestHRV = health.today?.hrvMs
            ?? health.dailySummaries.compactMap(\.hrvMs).first
        let latestSteps = health.today?.steps
            ?? health.dailySummaries.compactMap(\.steps).first

        return HStack(spacing: 12) {
            // Left summary column
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    Circle()
                        .fill(Color(red: 0.96, green: 0.36, blue: 0.42))
                        .frame(width: 30, height: 30)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(Color.white)
                }

                Text("健康")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Spacer(minLength: 2)

                VStack(alignment: .leading, spacing: 3) {
                    if health.hasData || healthMemoriesCount > 0 {
                        Text("\(dataCount) 条数据, \(healthMemoriesCount) 条记录")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    } else {
                        Text("连接 Apple 健康")
                            .font(.caption)
                            .foregroundStyle(NomiTheme.accent)
                            .lineLimit(1)
                    }

                    if let syncedAt = health.syncedAt {
                        Text("更新于 \(MemoryDateFormatters.hourMinute(syncedAt))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(NomiTheme.inkSecondary.opacity(0.85))
                    } else {
                        Text("点击同步睡眠与体征")
                            .font(.caption2)
                            .foregroundStyle(NomiTheme.inkSecondary.opacity(0.85))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Right 2x2 metric mini-grid
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    miniHealthTile(
                        icon: "moon.fill",
                        iconColor: Color(red: 0.12, green: 0.60, blue: 0.94)
                    ) {
                        if let parts = HealthMetricFormatter.sleepParts(hours: latestSleep) {
                            HStack(alignment: .firstTextBaseline, spacing: 1) {
                                Text("\(parts.hours)")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                Text("小时")
                                    .font(.system(size: 9))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                Text("\(parts.minutes)")
                                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                Text("分")
                                    .font(.system(size: 9))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                        } else {
                            miniEmptyValue("睡眠")
                        }
                    }

                    miniHealthTile(
                        icon: "heart.fill",
                        iconColor: Color(red: 0.96, green: 0.52, blue: 0.16)
                    ) {
                        if let hr = latestHR {
                            miniNumberUnit("\(Int(hr.rounded()))", unit: "次/分")
                        } else {
                            miniEmptyValue("心率")
                        }
                    }
                }

                HStack(spacing: 8) {
                    miniHealthTile(
                        icon: "heart.fill",
                        iconColor: Color(red: 0.92, green: 0.72, blue: 0.12)
                    ) {
                        if let hrv = latestHRV {
                            miniNumberUnit("\(Int(hrv.rounded()))", unit: "毫秒")
                        } else {
                            miniEmptyValue("HRV")
                        }
                    }

                    miniHealthTile(
                        icon: "figure.walk",
                        iconColor: Color(red: 0.24, green: 0.72, blue: 0.42)
                    ) {
                        if let steps = latestSteps {
                            miniNumberUnit(HealthMetricFormatter.formattedSteps(steps), unit: "步")
                        } else {
                            miniEmptyValue("步数")
                        }
                    }
                }
            }
            .frame(width: 178)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 146)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.85), lineWidth: 0.85)
        )
    }

    private func miniHealthTile<Content: View>(
        icon: String,
        iconColor: Color,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(iconColor)
            content()
        }
        .frame(maxWidth: .infinity, minHeight: 54)
        .padding(.horizontal, 6)
        .background(
            NomiTheme.surface,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.5), lineWidth: 0.5)
        )
    }

    private func miniNumberUnit(_ number: String, unit: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 2) {
            Text(number)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(NomiTheme.inkPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(unit)
                .font(.system(size: 10))
                .foregroundStyle(NomiTheme.inkSecondary)
        }
    }

    private func miniEmptyValue(_ label: String) -> some View {
        Text("--")
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(NomiTheme.inkSecondary.opacity(0.7))
            .accessibilityLabel(label)
    }

    // MARK: - Two-Column Folder Card

    private func folderCard(
        title: String,
        count: Int,
        isCustom: Bool,
        category: MemoryCategory?
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            folderIconView(isCustom: isCustom, category: category)

            Spacer(minLength: 4)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .lineLimit(1)

                Text("\(count) 项")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 118, alignment: .leading)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.85), lineWidth: 0.85)
        )
    }

    private func folderIconView(isCustom: Bool, category: MemoryCategory?) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(NomiTheme.accentSoft)
                .frame(width: 38, height: 34)
            Image(systemName: isCustom ? "folder.fill" : (category?.iconName ?? "folder.fill"))
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(NomiTheme.accent)
        }
    }

    private var emptyFoldersHintCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder.badge.plus")
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(NomiTheme.accent.opacity(0.85))
            Text("还没有记忆文件夹")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
            Text("对话中产生的习惯、项目与生活记录会自动按分类生成文件夹，你也可以点击右上角手动新建记忆或自定义文件夹。")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)

            HStack(spacing: 10) {
                Button {
                    showNewMemorySheet = true
                } label: {
                    Text("新建记忆")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(NomiTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)

                Button {
                    showNewFolderSheet = true
                } label: {
                    Text("新建文件夹")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(NomiTheme.surface, in: Capsule())
                        .overlay(Capsule().stroke(NomiTheme.hairline, lineWidth: 0.7))
                }
                .buttonStyle(.plain)
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(NomiTheme.elevated, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
        )
    }
}
