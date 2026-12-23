import SwiftUI
import NomiCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

// MARK: - Destination Model for Folders / Categories

enum MemoryBucket: Hashable, Identifiable {
    case all
    case preset(MemoryCategory)
    case customFolder(String) // folder ID

    var id: String {
        switch self {
        case .all: return "all"
        case .preset(let cat): return "preset:\(cat.rawValue)"
        case .customFolder(let folderID): return "folder:\(folderID)"
        }
    }
}

enum MemoryDateFormatters {
    static func relativeOrShortDate(_ date: Date) -> String {
        let interval = Date().timeIntervalSince(date)
        if interval < 60 {
            return "刚刚"
        }
        if interval < 3600 {
            let mins = max(1, Int(interval / 60))
            return "\(mins) 分钟前"
        }
        if interval < 86400 {
            let hours = max(1, Int(interval / 3600))
            return "\(hours) 小时前"
        }
        let days = Int(interval / 86400)
        if days <= 14 {
            return "\(days) 天前"
        }
        let cal = Calendar.current
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        let currentYear = cal.component(.year, from: Date())
        if let y = comps.year, let m = comps.month, let d = comps.day {
            return y == currentYear ? "\(m)月\(d)日" : "\(y)年\(m)月\(d)日"
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func monthDay(_ date: Date) -> String {
        let cal = Calendar.current
        let comps = cal.dateComponents([.month, .day], from: date)
        if let m = comps.month, let d = comps.day {
            return "\(m)月\(d)日"
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func hourMinute(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    static func plainPreview(from markdown: String) -> String {
        let lines = markdown.components(separatedBy: .newlines)
        var cleaned: [String] = []
        for raw in lines {
            var line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if cleaned.last != "" { cleaned.append("") }
                continue
            }
            if line.hasPrefix("```") { continue }
            while line.hasPrefix("#") { line.removeFirst() }
            line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("- ") || line.hasPrefix("* ") {
                line = "• " + line.dropFirst(2)
            }
            line = line
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "`", with: "")
            cleaned.append(line)
        }
        return cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Reusable Two-Column Note Card (Matches Folder & Health Record Screenshots)

struct MemoryNoteCardView: View {
    let item: MemoryItem
    var showBucketBadge: Bool = false
    var datePrefix: String = "更新于"

    private var previewBody: String {
        let plain = MemoryDateFormatters.plainPreview(from: item.content)
        return plain.isEmpty ? item.content : plain
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.displayTitle)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(NomiTheme.inkPrimary)
                .lineLimit(1)

            HStack(spacing: 6) {
                Text("\(datePrefix) \(MemoryDateFormatters.relativeOrShortDate(item.updatedAt))")
                    .font(.caption2)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(1)

                if showBucketBadge {
                    Spacer(minLength: 4)
                    Text(item.bucketDisplayName)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(NomiTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(NomiTheme.accentSoft, in: Capsule())
                        .lineLimit(1)
                }
            }

            Divider()
                .overlay(NomiTheme.hairline.opacity(0.75))

            Text(previewBody)
                .font(.footnote)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineSpacing(3.5)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .mask(
                    LinearGradient(
                        stops: [
                            .init(color: .black, location: 0.0),
                            .init(color: .black, location: 0.72),
                            .init(color: .clear, location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        }
        .padding(14)
        .frame(maxWidth: .infinity, minHeight: 176, maxHeight: 188, alignment: .topLeading)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
        )
    }
}

// MARK: - Folder / Category / All-Memories Detail View

struct MemoryFolderDetailView: View {
    @Bindable var state: NomiAppState
    let bucket: MemoryBucket

    @Environment(\.dismiss) private var dismiss
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset
    @State private var localSearch: String = ""
    @State private var selectedAllFilter: MemoryBucket = .all
    @State private var showNewMemorySheet: Bool = false
    @State private var editingMemory: MemoryItem?
    @State private var showRenameFolderSheet: Bool = false
    @State private var showDeleteFolderConfirm: Bool = false
    @State private var memoryToDelete: MemoryItem?

    private var isEmbeddedInMacRightPane: Bool {
        macRightPaneTopInset > 0
    }

    private var customFolder: MemoryFolder? {
        guard case .customFolder(let folderID) = bucket else { return nil }
        return state.memoryFolders.first(where: { $0.id == folderID })
    }

    private var pageTitle: String {
        switch bucket {
        case .all:
            return "全部记忆"
        case .preset(let cat):
            return cat.displayName
        case .customFolder:
            return customFolder?.name ?? "文件夹"
        }
    }

    private var defaultCategoryForNew: MemoryCategory {
        switch bucket {
        case .preset(let cat): return cat
        case .all:
            if case .preset(let cat) = selectedAllFilter { return cat }
            return .fact
        case .customFolder:
            return .fact
        }
    }

    private var defaultFolderIDForNew: String? {
        switch bucket {
        case .customFolder(let folderID): return folderID
        case .all:
            if case .customFolder(let fid) = selectedAllFilter { return fid }
            return nil
        case .preset:
            return nil
        }
    }

    private var items: [MemoryItem] {
        let base: [MemoryItem]
        switch bucket {
        case .all:
            switch selectedAllFilter {
            case .all:
                base = state.memories
            case .preset(let cat):
                base = state.memories.filter { $0.folderID == nil && $0.category == cat }
            case .customFolder(let fid):
                base = state.memories.filter { $0.folderID == fid }
            }
        case .preset(let cat):
            base = state.memories.filter { $0.folderID == nil && $0.category == cat }
        case .customFolder(let fid):
            base = state.memories.filter { $0.folderID == fid }
        }

        let q = localSearch.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filtered: [MemoryItem]
        if q.isEmpty {
            filtered = base
        } else {
            filtered = base.filter { item in
                item.displayTitle.lowercased().contains(q)
                    || item.content.lowercased().contains(q)
                    || item.bucketDisplayName.lowercased().contains(q)
            }
        }
        return filtered.sorted { $0.updatedAt > $1.updatedAt }
    }

    private let gridColumns: [GridItem] = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .center, spacing: 10) {
                    if isEmbeddedInMacRightPane {
                        MacRightPaneBackButton()
                    }

                    Text(pageTitle)
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(NomiTheme.inkPrimary)

                    Spacer()

                    Text("\(items.count) 项")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkSecondary)

                    if isEmbeddedInMacRightPane {
                        folderActionsMenu(isInlineCircle: true)
                    }
                }
                .padding(.top, isEmbeddedInMacRightPane ? 8 + macRightPaneTopInset : 2)

                if isEmbeddedInMacRightPane {
                    inlineSearchBar
                }

                if case .all = bucket {
                    allMemoriesFilterBar
                }

                if items.isEmpty {
                    emptyStateView
                        .padding(.top, 36)
                } else {
                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(items) { item in
                            NavigationLink {
                                MemoryNoteDetailView(state: state, memoryID: item.id)
                            } label: {
                                MemoryNoteCardView(
                                    item: item,
                                    showBucketBadge: bucket == .all,
                                    datePrefix: "编辑于"
                                )
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button {
                                    editingMemory = item
                                } label: {
                                    Label("编辑记忆", systemImage: "pencil")
                                }
                                Button(role: .destructive) {
                                    memoryToDelete = item
                                } label: {
                                    Label("删除记忆", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 28)
        }
        .background(NomiTheme.canvas.ignoresSafeArea())
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationBarBackButtonHidden(isEmbeddedInMacRightPane)
        .navigationTitle(isEmbeddedInMacRightPane ? "" : "")
        .conditionalSearchable(
            enabled: !isEmbeddedInMacRightPane,
            text: $localSearch,
            prompt: "搜索\(pageTitle)..."
        )
        .toolbar {
            if !isEmbeddedInMacRightPane {
                ToolbarItem(placement: .primaryAction) {
                    folderActionsMenu(isInlineCircle: false)
                }
            }
        }
        .sheet(isPresented: $showNewMemorySheet) {
            MemoryEditorSheet(
                state: state,
                existing: nil,
                initialCategory: defaultCategoryForNew,
                initialFolderID: defaultFolderIDForNew
            )
        }
        .sheet(item: $editingMemory) { item in
            MemoryEditorSheet(
                state: state,
                existing: item,
                initialCategory: item.category,
                initialFolderID: item.folderID
            )
        }
        .sheet(isPresented: $showRenameFolderSheet) {
            if let folder = customFolder {
                MemoryFolderEditorSheet(state: state, editingFolder: folder)
            }
        }
        .confirmationDialog(
            "确认删除文件夹「\(customFolder?.name ?? "")」？",
            isPresented: $showDeleteFolderConfirm,
            titleVisibility: .visible
        ) {
            Button("删除文件夹", role: .destructive) {
                if let folder = customFolder {
                    Task {
                        let ok = await state.deleteMemoryFolder(folder)
                        if ok {
                            dismiss()
                        }
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后，文件夹内的所有记忆将保留并自动移回默认分类，不会丢失。")
        }
        .confirmationDialog(
            "确认删除这条记忆？",
            isPresented: Binding(
                get: { memoryToDelete != nil },
                set: { if !$0 { memoryToDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("删除记忆", role: .destructive) {
                if let target = memoryToDelete {
                    memoryToDelete = nil
                    Task { await state.deleteMemory(target) }
                }
            }
            Button("取消", role: .cancel) {
                memoryToDelete = nil
            }
        }
    }

    private func folderActionsMenu(isInlineCircle: Bool) -> some View {
        Menu {
            Button {
                showNewMemorySheet = true
            } label: {
                Label("新建记忆", systemImage: "square.and.pencil")
            }

            if customFolder != nil {
                Divider()
                Button {
                    showRenameFolderSheet = true
                } label: {
                    Label("重命名文件夹", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    showDeleteFolderConfirm = true
                } label: {
                    Label("删除文件夹", systemImage: "trash")
                }
            }
        } label: {
            if isInlineCircle {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 34, height: 34)
                    .background(NomiTheme.elevated, in: Circle())
                    .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                    .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
            } else {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
            }
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
    }

    private var inlineSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)
            TextField("搜索\(pageTitle)...", text: $localSearch)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkPrimary)
            if !localSearch.isEmpty {
                Button {
                    localSearch = ""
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

    private var allMemoriesFilterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                filterPill(title: "全部", isSelected: selectedAllFilter == .all) {
                    selectedAllFilter = .all
                }
                ForEach(state.memoryFolders) { folder in
                    filterPill(
                        title: folder.name,
                        isSelected: selectedAllFilter == .customFolder(folder.id)
                    ) {
                        selectedAllFilter = .customFolder(folder.id)
                    }
                }
                ForEach(MemoryCategory.allCases) { cat in
                    let hasAny = state.memories.contains { $0.folderID == nil && $0.category == cat }
                    if hasAny {
                        filterPill(
                            title: cat.displayName,
                            isSelected: selectedAllFilter == .preset(cat)
                        ) {
                            selectedAllFilter = .preset(cat)
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    isSelected ? NomiTheme.accent : NomiTheme.surface,
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? Color.white : NomiTheme.inkPrimary)
        }
        .buttonStyle(.plain)
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            Image(systemName: "doc.text.magnifyingglass")
                .font(.system(size: 36, weight: .light))
                .foregroundStyle(NomiTheme.inkSecondary.opacity(0.6))
            Text(localSearch.isEmpty ? "这里还没有记忆" : "未找到匹配的记忆")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(NomiTheme.inkPrimary)
            Text(localSearch.isEmpty ? "点击右上角添加一条记忆，或在对话中自然沉淀。" : "试试换一个关键词搜索。")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
            if localSearch.isEmpty {
                Button {
                    showNewMemorySheet = true
                } label: {
                    Label("新建记忆", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 9)
                        .background(NomiTheme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}

// MARK: - Single Memory Markdown Reading View (Matches Note Detail Screenshot)

struct MemoryNoteDetailView: View {
    @Bindable var state: NomiAppState
    let memoryID: String

    @Environment(\.dismiss) private var dismiss
    @Environment(\.macRightPaneTopInset) private var macRightPaneTopInset
    @State private var showEditorSheet: Bool = false
    @State private var showMoveSheet: Bool = false
    @State private var showDeleteConfirm: Bool = false

    private var isEmbeddedInMacRightPane: Bool {
        macRightPaneTopInset > 0
    }

    private var item: MemoryItem? {
        state.memories.first(where: { $0.id == memoryID })
    }

    private var isLivingDocument: Bool {
        item?.memoryKind == .profile || item?.memoryKind == .sourceDoc
    }

    private var isRegeneratingThisDoc: Bool {
        guard state.isSynthesizingMemories, let slug = item?.docSlug else { return false }
        return state.synthesizingScope == slug || state.synthesizingScope == "all"
    }

    private func formattedMarkdownForReading(_ raw: String) -> String {
        // Highlight provenance prefixes like "from Device:" / "observed across ...:" cleanly for scannability
        let prefixes = [
            "from Device:",
            "from Health Data:",
            "from iCost:",
            "from Email:",
            "from Work Tools:",
            "from Chat:",
        ]
        var result = raw
        for prefix in prefixes {
            result = result.replacingOccurrences(of: "- \(prefix)", with: "- `\(prefix)`")
        }
        return result
    }

    var body: some View {
        Group {
            if let item {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if isEmbeddedInMacRightPane {
                            HStack(spacing: 10) {
                                MacRightPaneBackButton()

                                if let slug = item.docSlug, !slug.isEmpty {
                                    Text(slug)
                                        .font(.system(size: 17, weight: .semibold, design: .rounded))
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                        .lineLimit(1)
                                }

                                Spacer()

                                if isLivingDocument, let slug = item.docSlug {
                                    Button {
                                        Task { await state.synthesizeMemories(scope: slug, force: true) }
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(NomiTheme.elevated)
                                                .frame(width: 34, height: 34)
                                                .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                                                .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                                            if isRegeneratingThisDoc {
                                                ProgressView().controlSize(.small)
                                            } else {
                                                Image(systemName: "sparkles")
                                                    .font(.system(size: 13.5, weight: .semibold))
                                                    .foregroundStyle(NomiTheme.accent)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(state.isSynthesizingMemories)
                                    .help("基于最新数据重新生成此档案")
                                }

                                Button {
                                    showEditorSheet = true
                                } label: {
                                    Image(systemName: "pencil")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                        .frame(width: 34, height: 34)
                                        .background(NomiTheme.elevated, in: Circle())
                                        .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                                        .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                                }
                                .buttonStyle(.plain)
                                .help("编辑记忆")

                                Menu {
                                    if isLivingDocument, let slug = item.docSlug {
                                        Button {
                                            Task { await state.synthesizeMemories(scope: slug, force: true) }
                                        } label: {
                                            Label("基于最新数据重新生成", systemImage: "sparkles")
                                        }
                                        .disabled(state.isSynthesizingMemories)
                                    }
                                    if !isLivingDocument {
                                        Button {
                                            showMoveSheet = true
                                        } label: {
                                            Label("移动到其他文件夹", systemImage: "folder")
                                        }
                                    }
                                    Button {
                                        copyText(item.content)
                                        state.toastMessage = "已复制记忆内容"
                                    } label: {
                                        Label("复制内容", systemImage: "doc.on.doc")
                                    }
                                    Divider()
                                    Button(role: .destructive) {
                                        showDeleteConfirm = true
                                    } label: {
                                        Label("删除记忆", systemImage: "trash")
                                    }
                                } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                        .frame(width: 34, height: 34)
                                        .background(NomiTheme.elevated, in: Circle())
                                        .overlay(Circle().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                                        .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                                }
                                .buttonStyle(.plain)
                                #if os(macOS)
                                .menuIndicator(.hidden)
                                #endif
                            }
                            .padding(.top, macRightPaneTopInset)
                        } else if let slug = item.docSlug, !slug.isEmpty {
                            // iOS Today-style slug header right above the floating document card
                            HStack(spacing: 10) {
                                Text(slug)
                                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                    .lineLimit(1)

                                Spacer()

                                HStack(spacing: 14) {
                                    Button {
                                        showEditorSheet = true
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(NomiTheme.inkPrimary)
                                    }
                                    .buttonStyle(.plain)

                                    Menu {
                                        Button {
                                            Task { await state.synthesizeMemories(scope: slug, force: true) }
                                        } label: {
                                            Label("基于最新数据重新生成", systemImage: "sparkles")
                                        }
                                        .disabled(state.isSynthesizingMemories)

                                        Button {
                                            copyText(item.content)
                                            state.toastMessage = "已复制记忆内容"
                                        } label: {
                                            Label("复制内容", systemImage: "doc.on.doc")
                                        }

                                        Divider()

                                        Button(role: .destructive) {
                                            showDeleteConfirm = true
                                        } label: {
                                            Label("删除档案", systemImage: "trash")
                                        }
                                    } label: {
                                        Image(systemName: "ellipsis")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(NomiTheme.inkPrimary)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(NomiTheme.elevated, in: Capsule())
                                .overlay(Capsule().stroke(NomiTheme.hairline.opacity(0.75), lineWidth: 0.7))
                                .shadow(color: Color.black.opacity(0.05), radius: 5, y: 2)
                            }
                            .padding(.horizontal, 4)
                        }

                        if isRegeneratingThisDoc {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("正在融合最新数据重新提炼档案...")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(NomiTheme.surface, in: Capsule())
                        }

                        VStack(alignment: .leading, spacing: 14) {
                            Text(item.displayTitle)
                                .font(.title2.weight(.bold))
                                .foregroundStyle(NomiTheme.inkPrimary)
                                .fixedSize(horizontal: false, vertical: true)

                            HStack(spacing: 8) {
                                if isLivingDocument && !item.sourceTags.isEmpty {
                                    ForEach(item.sourceTags.prefix(4), id: \.self) { tag in
                                        Text(tag)
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(NomiTheme.accent)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(NomiTheme.accentSoft, in: Capsule())
                                    }
                                } else {
                                    Label(item.bucketDisplayName, systemImage: item.folderID != nil ? "folder.fill" : item.category.iconName)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(NomiTheme.accent)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(NomiTheme.accentSoft, in: Capsule())
                                }

                                Spacer()

                                Text("更新于 \(MemoryDateFormatters.relativeOrShortDate(item.updatedAt))")
                                    .font(.caption)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }

                            Divider()
                                .overlay(NomiTheme.hairline.opacity(0.8))

                            NomiMarkdownView(markdown: formattedMarkdownForReading(item.content))
                        }
                        .padding(22)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            NomiTheme.elevated,
                            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .stroke(NomiTheme.hairline.opacity(0.8), lineWidth: 0.8)
                        )
                        .shadow(color: Color.black.opacity(0.04), radius: 10, y: 4)
                    }
                    .padding(16)
                }
                .background(NomiTheme.canvas.ignoresSafeArea())
                .navigationTitle((isEmbeddedInMacRightPane || item.docSlug != nil) ? "" : item.displayTitle)
                .navigationBarBackButtonHidden(isEmbeddedInMacRightPane)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    if !isEmbeddedInMacRightPane && item.docSlug == nil {
                        ToolbarItemGroup(placement: .primaryAction) {
                            Button {
                                showEditorSheet = true
                            } label: {
                                Image(systemName: "pencil")
                                    .font(.system(size: 15, weight: .semibold))
                            }

                            Menu {
                                Button {
                                    showMoveSheet = true
                                } label: {
                                    Label("移动到其他文件夹", systemImage: "folder")
                                }
                                Button {
                                    copyText(item.content)
                                    state.toastMessage = "已复制记忆内容"
                                } label: {
                                    Label("复制内容", systemImage: "doc.on.doc")
                                }
                                Divider()
                                Button(role: .destructive) {
                                    showDeleteConfirm = true
                                } label: {
                                    Label("删除记忆", systemImage: "trash")
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                                    .font(.system(size: 16, weight: .medium))
                            }
                        }
                    }
                }
                .sheet(isPresented: $showEditorSheet) {
                    MemoryEditorSheet(
                        state: state,
                        existing: item,
                        initialCategory: item.category,
                        initialFolderID: item.folderID
                    )
                }
                .sheet(isPresented: $showMoveSheet) {
                    MoveMemoryFolderSheet(state: state, item: item)
                }
                .confirmationDialog(
                    "确认删除这条记忆？",
                    isPresented: $showDeleteConfirm,
                    titleVisibility: .visible
                ) {
                    Button("删除记忆", role: .destructive) {
                        Task {
                            await state.deleteMemory(item)
                            dismiss()
                        }
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("删除后 Nomi 将不再在对话中参考这条记忆。")
                }
            } else {
                ContentUnavailableView("该记忆已不存在", systemImage: "doc.text")
                    .background(NomiTheme.canvas)
            }
        }
    }

    private func copyText(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}

// MARK: - Memory Create / Edit Sheet (With Title, Folder Picker & Markdown Preview)

struct MemoryEditorSheet: View {
    @Bindable var state: NomiAppState
    let existing: MemoryItem?
    let initialCategory: MemoryCategory
    let initialFolderID: String?

    @Environment(\.dismiss) private var dismiss

    @State private var title: String
    @State private var content: String
    @State private var selectedDestination: String // "preset:<raw>" or "folder:<id>"
    @State private var importance: Int
    @State private var isPreviewing: Bool = false
    @State private var isSaving: Bool = false

    init(
        state: NomiAppState,
        existing: MemoryItem? = nil,
        initialCategory: MemoryCategory = .fact,
        initialFolderID: String? = nil
    ) {
        self.state = state
        self.existing = existing
        self.initialCategory = initialCategory
        self.initialFolderID = initialFolderID
        _title = State(initialValue: existing?.title ?? "")
        _content = State(initialValue: existing?.content ?? "")
        if let fid = existing?.folderID ?? initialFolderID, !fid.isEmpty {
            _selectedDestination = State(initialValue: "folder:\(fid)")
        } else {
            let cat = existing?.category ?? initialCategory
            _selectedDestination = State(initialValue: "preset:\(cat.rawValue)")
        }
        _importance = State(initialValue: existing?.importance ?? 3)
    }

    private var canSave: Bool {
        !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section("基本信息") {
                        TextField("标题（可选，留空将自动从首句提取）", text: $title)

                        Picker("归属文件夹", selection: $selectedDestination) {
                            if !state.memoryFolders.isEmpty {
                                Section("自定义文件夹") {
                                    ForEach(state.memoryFolders) { folder in
                                        Label(folder.name, systemImage: "folder.fill")
                                            .tag("folder:\(folder.id)")
                                    }
                                }
                            }
                            Section("预设分类") {
                                ForEach(MemoryCategory.allCases) { cat in
                                    Label(cat.displayName, systemImage: cat.iconName)
                                        .tag("preset:\(cat.rawValue)")
                                }
                            }
                        }

                        Stepper(value: $importance, in: 1...5) {
                            HStack {
                                Text("重要程度")
                                Spacer()
                                Text("\(importance) / 5")
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                        }
                    }

                    Section {
                        Picker("模式", selection: $isPreviewing) {
                            Text("编辑").tag(false)
                            Text("Markdown 预览").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))

                        if isPreviewing {
                            if content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text("暂无内容可预览")
                                    .font(.subheadline)
                                    .foregroundStyle(NomiTheme.inkSecondary)
                                    .padding(.vertical, 12)
                            } else {
                                NomiMarkdownView(markdown: content)
                                    .padding(.vertical, 8)
                            }
                        } else {
                            ZStack(alignment: .topLeading) {
                                if content.isEmpty {
                                    Text("支持 Markdown 语法，可记录个人习惯、健康基线、项目笔记、角色设定等长期记忆...")
                                        .font(.subheadline)
                                        .foregroundStyle(NomiTheme.inkSecondary.opacity(0.65))
                                        .padding(.top, 8)
                                        .padding(.leading, 4)
                                }
                                TextEditor(text: $content)
                                    .frame(minHeight: 200)
                                    .font(.body)
                                    .scrollContentBackground(.hidden)
                            }
                        }
                    } header: {
                        Text("记忆正文（支持 Markdown）")
                    }
                }
                .formStyle(.grouped)
            }
            .navigationTitle(existing == nil ? "新建记忆" : "编辑记忆")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("保存").fontWeight(.semibold)
                        }
                    }
                    .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 500, minHeight: 540)
        #endif
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }

        let targetCategory: MemoryCategory
        let targetFolderID: String?
        let clearFolder: Bool

        if selectedDestination.hasPrefix("folder:") {
            targetFolderID = String(selectedDestination.dropFirst("folder:".count))
            targetCategory = existing?.category ?? initialCategory
            clearFolder = false
        } else {
            let rawCat = String(selectedDestination.dropFirst("preset:".count))
            targetCategory = MemoryCategory(rawValue: rawCat) ?? .fact
            targetFolderID = nil
            clearFolder = true
        }

        if let existing {
            let updated = await state.updateMemory(
                existing,
                title: title,
                category: targetCategory,
                folderID: targetFolderID,
                clearFolder: clearFolder,
                content: content,
                importance: importance
            )
            if updated != nil {
                dismiss()
            }
        } else {
            let created = await state.addMemory(
                title: title,
                category: targetCategory,
                folderID: targetFolderID,
                content: content,
                importance: importance
            )
            if created != nil {
                dismiss()
            }
        }
    }
}

// MARK: - Move Memory Folder Quick Sheet

private struct MoveMemoryFolderSheet: View {
    @Bindable var state: NomiAppState
    let item: MemoryItem
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !state.memoryFolders.isEmpty {
                    Section("自定义文件夹") {
                        ForEach(state.memoryFolders) { folder in
                            Button {
                                Task {
                                    await state.updateMemory(item, folderID: folder.id, clearFolder: false)
                                    dismiss()
                                }
                            } label: {
                                HStack {
                                    Label(folder.name, systemImage: "folder.fill")
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                    Spacer()
                                    if item.folderID == folder.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(NomiTheme.accent)
                                    }
                                }
                            }
                        }
                    }
                }

                Section("预设分类") {
                    ForEach(MemoryCategory.allCases) { cat in
                        Button {
                            Task {
                                await state.updateMemory(item, category: cat, clearFolder: true)
                                dismiss()
                            }
                        } label: {
                            HStack {
                                Label(cat.displayName, systemImage: cat.iconName)
                                    .foregroundStyle(NomiTheme.inkPrimary)
                                Spacer()
                                if item.folderID == nil && item.category == cat {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(NomiTheme.accent)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("移动到文件夹")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 360, minHeight: 420)
        #endif
    }
}

// MARK: - Create / Rename Custom Folder Sheet

struct MemoryFolderEditorSheet: View {
    @Bindable var state: NomiAppState
    let editingFolder: MemoryFolder?

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var isSaving: Bool = false

    init(state: NomiAppState, editingFolder: MemoryFolder? = nil) {
        self.state = state
        self.editingFolder = editingFolder
        _name = State(initialValue: editingFolder?.name ?? "")
    }

    private var canSave: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isSaving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("例如：旅行计划、角色设定、读书笔记", text: $name)
                } header: {
                    Text("文件夹名称")
                } footer: {
                    Text("创建后，Nomi 在后续对话中自动沉淀记忆时也会优先识别并归入你的自定义文件夹。")
                        .font(.caption)
                }
            }
            .formStyle(.grouped)
            .navigationTitle(editingFolder == nil ? "新建文件夹" : "重命名文件夹")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        Task { await save() }
                    } label: {
                        if isSaving {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("保存").fontWeight(.semibold)
                        }
                    }
                    .disabled(!canSave)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 220)
        #endif
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        if let editingFolder {
            let res = await state.renameMemoryFolder(editingFolder, newName: name)
            if res != nil { dismiss() }
        } else {
            let res = await state.createMemoryFolder(name: name)
            if res != nil { dismiss() }
        }
    }
}
