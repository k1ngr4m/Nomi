import SwiftUI
import UniformTypeIdentifiers
import NomiCore

enum SkillFilterTab: String, CaseIterable, Identifiable {
    case all = "全部"
    case enabled = "已启用"
    case official = "官方"
    case customAndCommunity = "社区与自建"

    var id: String { rawValue }
}

// MARK: - Skill Icon Tile Styling

struct SkillIconBadge: View {
    let iconName: String
    let category: SkillCategory
    var size: CGFloat = 38

    @Environment(\.colorScheme) private var colorScheme

    private var tintColor: Color {
        switch category {
        case .document:
            return Color(red: 0.78, green: 0.56, blue: 0.14)
        case .writing:
            return Color(red: 0.80, green: 0.36, blue: 0.16)
        case .productivity:
            return Color(red: 0.14, green: 0.56, blue: 0.52)
        case .research:
            return Color(red: 0.24, green: 0.46, blue: 0.84)
        case .custom:
            return Color(red: 0.76, green: 0.38, blue: 0.18)
        }
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(tintColor.opacity(colorScheme == .dark ? 0.18 : 0.11))
                .frame(width: size, height: size)

            Image(systemName: iconName.isEmpty ? "wand.and.stars" : iconName)
                .font(.system(size: size * 0.44, weight: .medium))
                .foregroundStyle(tintColor)
        }
    }
}

// MARK: - Skills Hub View (macOS Settings Pane + iOS Navigation Page)

struct SkillsHubView: View {
    @Bindable var state: NomiAppState
    var isMacSettingsPane: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedFilter: SkillFilterTab = .all
    @State private var searchText: String = ""
    @State private var showCreatorSheet = false
    @State private var showCommunitySheet = false
    @State private var showFileImporter = false
    @State private var isParsingLocalFile = false
    @State private var localImportPreview: SkillImportPreview?
    @State private var localImportError: String?

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.46, green: 0.48, blue: 0.52)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color(red: 0.137, green: 0.145, blue: 0.165) : Color.white
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045)
    }

    private var filteredSkills: [NomiSkill] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return state.skills.filter { skill in
            switch selectedFilter {
            case .all: break
            case .enabled:
                if !skill.isEnabled { return false }
            case .official:
                if skill.sourceType != .official { return false }
            case .customAndCommunity:
                if skill.sourceType == .official { return false }
            }
            guard !q.isEmpty else { return true }
            return skill.slug.lowercased().contains(q)
                || skill.displayName.lowercased().contains(q)
                || skill.description.lowercased().contains(q)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isMacSettingsPane {
                    macHeaderBar
                }

                // Filter bar + optional search on iOS
                VStack(alignment: .leading, spacing: 10) {
                    if !isMacSettingsPane {
                        HStack(spacing: 8) {
                            Image(systemName: "magnifyingglass")
                                .font(.caption)
                                .foregroundStyle(secondaryInk)
                            TextField("搜索技能名称或描述", text: $searchText)
                                .textFieldStyle(.plain)
                                .font(.subheadline)
                                .foregroundStyle(primaryInk)
                            if !searchText.isEmpty {
                                Button {
                                    searchText = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(secondaryInk)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(cardBorder, lineWidth: 0.75)
                        )
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(SkillFilterTab.allCases) { tab in
                                Button {
                                    selectedFilter = tab
                                } label: {
                                    Text(tab.rawValue)
                                        .font(.subheadline.weight(.medium))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 7)
                                        .background(
                                            selectedFilter == tab ? primaryInk : (colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045)),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(
                                            selectedFilter == tab ? (colorScheme == .dark ? Color.black : Color.white) : primaryInk
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if let err = localImportError {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.orange)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(primaryInk)
                        Spacer()
                        Button {
                            localImportError = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(secondaryInk)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if isParsingLocalFile {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在安全解析本地技能包...")
                            .font(.subheadline)
                            .foregroundStyle(secondaryInk)
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                if state.isLoadingSkills && state.skills.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("正在加载技能列表...")
                            .font(.subheadline)
                            .foregroundStyle(secondaryInk)
                    }
                    .padding(.vertical, 24)
                } else if filteredSkills.isEmpty {
                    emptyStateCard
                } else {
                    LazyVStack(spacing: 12) {
                        ForEach(filteredSkills) { skill in
                            NavigationLink {
                                SkillDetailView(
                                    state: state,
                                    skillID: skill.id,
                                    isMacSettingsPane: isMacSettingsPane
                                )
                            } label: {
                                skillRowCard(skill)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, isMacSettingsPane ? 28 : 16)
            .padding(.top, isMacSettingsPane ? 22 : 12)
            .padding(.bottom, 32)
            .frame(maxWidth: isMacSettingsPane ? 760 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(isMacSettingsPane ? Color.clear : NomiTheme.canvas)
        #if os(iOS)
        .navigationTitle("技能")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                addSkillMenuButton
            }
        }
        #endif
        .task {
            if state.skills.isEmpty {
                await state.refreshSkills()
            }
        }
        .sheet(isPresented: $showCreatorSheet) {
            SkillCreatorSheet(state: state, existingSkill: nil)
        }
        .sheet(isPresented: $showCommunitySheet) {
            CommunitySkillsSheet(state: state)
        }
        .sheet(item: Binding(
            get: { localImportPreview.map(IdentifiableImportPreview.init) },
            set: { if $0 == nil { localImportPreview = nil } }
        )) { wrapper in
            SkillImportConfirmSheet(state: state, preview: wrapper.preview) {
                localImportPreview = nil
            }
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [
                .zip,
                .plainText,
                UTType(filenameExtension: "md") ?? .plainText,
                .data,
            ],
            allowsMultipleSelection: false
        ) { result in
            handleLocalSkillFileSelection(result)
        }
    }

    private var macHeaderBar: some View {
        HStack(alignment: .center, spacing: 12) {
            Text("技能")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(primaryInk)

            Spacer()

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(secondaryInk)
                TextField("搜索技能", text: $searchText)
                    .textFieldStyle(.plain)
                    .font(.subheadline)
                    .foregroundStyle(primaryInk)
                    .frame(width: 148)
                if !searchText.isEmpty {
                    Button {
                        searchText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(secondaryInk)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(cardBackground, in: Capsule())
            .overlay(Capsule().stroke(cardBorder, lineWidth: 0.8))

            addSkillMenuButton
        }
        .padding(.bottom, 2)
    }

    private var addSkillMenuButton: some View {
        Menu {
            Button {
                showCreatorSheet = true
            } label: {
                Label("创建你的技能", systemImage: "pencil")
            }

            Button {
                showCommunitySheet = true
            } label: {
                Label("安装社区技能", systemImage: "square.and.arrow.down")
            }

            Divider()

            Button {
                showFileImporter = true
            } label: {
                Label("导入本地文件 (.md / .zip)", systemImage: "doc.badge.plus")
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "plus")
                    .font(.system(size: 12.5, weight: .semibold))
                Text("添加技能")
                    .font(.system(size: 13.5, weight: .medium))
            }
            .foregroundStyle(primaryInk)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(cardBackground, in: Capsule())
            .overlay(Capsule().stroke(cardBorder, lineWidth: 0.9))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.15 : 0.04), radius: 6, y: 2)
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        #endif
    }

    private func skillRowCard(_ skill: NomiSkill) -> some View {
        HStack(alignment: .top, spacing: 14) {
            SkillIconBadge(iconName: skill.icon, category: skill.category, size: 38)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(skill.displayName)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(primaryInk)
                        .lineLimit(1)

                    if skill.displayName.lowercased() != skill.slug.lowercased() {
                        Text("/\(skill.slug)")
                            .font(.caption.monospaced())
                            .foregroundStyle(secondaryInk.opacity(0.85))
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    if !skill.isEnabled {
                        Text("已停用")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(secondaryInk)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(
                                colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.05),
                                in: Capsule()
                            )
                    } else if !skill.toolLabels.isEmpty {
                        Text(skill.toolLabels.first ?? "")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(NomiTheme.accent)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(NomiTheme.accentSoft, in: Capsule())
                    }
                }

                Text(skill.description)
                    .font(.system(size: 13.5))
                    .lineSpacing(3)
                    .foregroundStyle(secondaryInk)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if skill.hasUnsupportedScripts {
                    HStack(spacing: 4) {
                        Image(systemName: "info.circle")
                            .font(.caption2)
                        Text("仅加载指令与参考文档（已忽略外部脚本）")
                            .font(.caption)
                    }
                    .foregroundStyle(Color(red: 0.85, green: 0.42, blue: 0.14))
                    .padding(.top, 1)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(cardBorder, lineWidth: 0.75)
        )
        .opacity(skill.isEnabled ? 1.0 : 0.68)
    }

    private var emptyStateCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("暂无匹配的技能")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(primaryInk)
            Text("你可以点击右上角「+ 添加技能」，用对话让 Nomi 生成专属技能，或从精选市场与 GitHub 链接安装。")
                .font(.caption)
                .foregroundStyle(secondaryInk)
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(cardBorder, lineWidth: 0.75)
        )
    }

    private func handleLocalSkillFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case let .failure(error):
            localImportError = "选择文件失败：\(error.localizedDescription)"
        case let .success(urls):
            guard let url = urls.first else { return }
            Task {
                isParsingLocalFile = true
                localImportError = nil
                defer { isParsingLocalFile = false }

                let accessed = url.startAccessingSecurityScopedResource()
                defer {
                    if accessed { url.stopAccessingSecurityScopedResource() }
                }

                do {
                    let data = try Data(contentsOf: url)
                    let preview = try await state.previewImportSkillFile(
                        filename: url.lastPathComponent,
                        data: data
                    )
                    localImportPreview = preview
                } catch {
                    localImportError = error.localizedDescription
                }
            }
        }
    }
}

private struct IdentifiableImportPreview: Identifiable {
    let preview: SkillImportPreview
    var id: String { "\(preview.slug)-\(preview.displayName)" }
}

// MARK: - Skill Detail View (Today-Inspired Minimal Cards + Expandable SKILL.md)

struct SkillDetailView: View {
    @Bindable var state: NomiAppState
    let skillID: String
    var isMacSettingsPane: Bool = false

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var showInstructions = false
    @State private var showDeleteConfirm = false
    @State private var showEditorSheet = false
    @State private var showRefineWithNomiSheet = false
    @State private var isDuplicating = false

    private var skill: NomiSkill? {
        state.skills.first(where: { $0.id == skillID })
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.46, green: 0.48, blue: 0.52)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color(red: 0.137, green: 0.145, blue: 0.165) : Color.white
    }

    private var cardBorder: Color {
        colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045)
    }

    private var dividerColor: Color {
        colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if isMacSettingsPane {
                    HStack(spacing: 12) {
                        Button {
                            dismiss()
                        } label: {
                            Image(systemName: "chevron.left")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(primaryInk)
                                .frame(width: 30, height: 30)
                                .background(
                                    colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.045),
                                    in: Circle()
                                )
                        }
                        .buttonStyle(.plain)

                        Text(skill?.displayName ?? "技能详情")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(primaryInk)

                        if let s = skill, s.displayName.lowercased() != s.slug.lowercased() {
                            Text("/\(s.slug)")
                                .font(.subheadline.monospaced())
                                .foregroundStyle(secondaryInk)
                        }

                        Spacer()
                    }
                    .padding(.bottom, 4)
                }

                if let skill {
                    // Card 1: Description (aligns with Today screenshot 2)
                    VStack(alignment: .leading, spacing: 10) {
                        Text("描述")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(primaryInk)

                        Text(skill.description)
                            .font(.system(size: 14))
                            .lineSpacing(4)
                            .foregroundStyle(secondaryInk)
                            .textSelection(.enabled)
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(cardBorder, lineWidth: 0.75)
                    )

                    // Card 2: Status, Source, Builtin Tools (aligns with Today screenshot 2)
                    VStack(spacing: 0) {
                        HStack {
                            Text("状态")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(primaryInk)
                            Spacer()
                            Toggle(
                                "",
                                isOn: Binding(
                                    get: { skill.isEnabled },
                                    set: { newValue in
                                        Task { await state.toggleSkill(skill, enabled: newValue) }
                                    }
                                )
                            )
                            .labelsHidden()
                            .tint(primaryInk)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 15)

                        Divider().overlay(dividerColor).padding(.horizontal, 20)

                        HStack {
                            Text("来源")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(primaryInk)
                            Spacer()
                            HStack(spacing: 6) {
                                Text(skill.sourceType.displayLabel)
                                    .font(.system(size: 14.5))
                                    .foregroundStyle(secondaryInk)
                                if let url = URL(string: skill.sourceURL),
                                   skill.sourceURL.hasPrefix("http") {
                                    Link(destination: url) {
                                        Image(systemName: "arrow.up.right.square")
                                            .font(.caption)
                                            .foregroundStyle(NomiTheme.accent)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 15)

                        Divider().overlay(dividerColor).padding(.horizontal, 20)

                        HStack {
                            Text("调用指令")
                                .font(.system(size: 15, weight: .medium))
                                .foregroundStyle(primaryInk)
                            Spacer()
                            Text("/\(skill.slug)")
                                .font(.system(size: 13.5, design: .monospaced))
                                .foregroundStyle(secondaryInk)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 15)

                        if !skill.toolLabels.isEmpty {
                            Divider().overlay(dividerColor).padding(.horizontal, 20)
                            HStack(alignment: .center) {
                                Text("内置能力")
                                    .font(.system(size: 15, weight: .medium))
                                    .foregroundStyle(primaryInk)
                                Spacer()
                                HStack(spacing: 6) {
                                    ForEach(skill.toolLabels, id: \.self) { label in
                                        Text(label)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(NomiTheme.accent)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(NomiTheme.accentSoft, in: Capsule())
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 15)
                        }
                    }
                    .background(cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(cardBorder, lineWidth: 0.75)
                    )

                    if skill.hasUnsupportedScripts {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("未执行外部脚本", systemImage: "shield.lefthalf.filled")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color(red: 0.85, green: 0.42, blue: 0.14))
                            Text("出于安全考虑，Nomi 当前仅加载该技能的指令和参考文档，已自动忽略包内脚本：\(skill.unsupportedScripts.joined(separator: "、"))")
                                .font(.caption)
                                .foregroundStyle(secondaryInk)
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }

                    // Card 3: Expandable SKILL.md viewer / editor
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                showInstructions.toggle()
                            }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(skill.sourceType == .custom ? "查看 / 编辑技能指令 (SKILL.md)" : "查看技能指令 (SKILL.md)")
                                        .font(.system(size: 14.5, weight: .medium))
                                        .foregroundStyle(primaryInk)
                                    Text(
                                        skill.references.isEmpty
                                            ? (skill.sourceType == .custom ? "支持直接编辑或让 Nomi 对话迭代" : "只读预览 · 可复制为自建技能后自定义")
                                            : "附带 \(skill.references.count) 份参考资料"
                                    )
                                    .font(.caption)
                                    .foregroundStyle(secondaryInk)
                                }
                                Spacer()
                                Image(systemName: showInstructions ? "chevron.up" : "chevron.down")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(secondaryInk)
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if showInstructions {
                            Divider().overlay(dividerColor).padding(.horizontal, 20)

                            VStack(alignment: .leading, spacing: 14) {
                                Text(skill.instructionsMarkdown)
                                    .font(.system(size: 13, design: .monospaced))
                                    .lineSpacing(4)
                                    .foregroundStyle(primaryInk)
                                    .textSelection(.enabled)
                                    .padding(14)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        colorScheme == .dark ? Color.white.opacity(0.04) : Color(red: 0.97, green: 0.97, blue: 0.98),
                                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    )

                                if !skill.references.isEmpty {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("参考资料 (\(skill.references.count))")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(secondaryInk)
                                        ForEach(skill.references) { ref in
                                            DisclosureGroup(ref.name) {
                                                Text(ref.content)
                                                    .font(.system(size: 12, design: .monospaced))
                                                    .foregroundStyle(secondaryInk)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                                    .padding(.top, 6)
                                            }
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(primaryInk)
                                        }
                                    }
                                }

                                HStack(spacing: 10) {
                                    if skill.sourceType == .custom {
                                        Button {
                                            showEditorSheet = true
                                        } label: {
                                            Label("编辑指令", systemImage: "pencil")
                                                .font(.caption.weight(.medium))
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 8)
                                                .background(
                                                    colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.06),
                                                    in: Capsule()
                                                )
                                                .foregroundStyle(primaryInk)
                                        }
                                        .buttonStyle(.plain)

                                        Button {
                                            showRefineWithNomiSheet = true
                                        } label: {
                                            Label("用 Nomi 对话优化", systemImage: "sparkles")
                                                .font(.caption.weight(.medium))
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 8)
                                                .background(NomiTheme.accentSoft, in: Capsule())
                                                .foregroundStyle(NomiTheme.accent)
                                        }
                                        .buttonStyle(.plain)
                                    } else {
                                        Button {
                                            Task {
                                                isDuplicating = true
                                                defer { isDuplicating = false }
                                                _ = await state.duplicateSkill(skill)
                                            }
                                        } label: {
                                            HStack(spacing: 6) {
                                                if isDuplicating {
                                                    ProgressView().controlSize(.mini)
                                                } else {
                                                    Image(systemName: "doc.on.doc")
                                                }
                                                Text("复制为我的技能")
                                            }
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 14)
                                            .padding(.vertical, 8)
                                            .background(NomiTheme.accentSoft, in: Capsule())
                                            .foregroundStyle(NomiTheme.accent)
                                        }
                                        .buttonStyle(.plain)
                                        .disabled(isDuplicating)
                                    }
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.vertical, 16)
                        }
                    }
                    .background(cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(cardBorder, lineWidth: 0.75)
                    )

                    // Centered Delete Button (disabled & muted for official, aligning with Today screenshot 2)
                    HStack {
                        Spacer()
                        Button {
                            showDeleteConfirm = true
                        } label: {
                            Text("删除")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(
                                    skill.sourceType == .official
                                        ? secondaryInk.opacity(0.48)
                                        : Color.red
                                )
                                .padding(.horizontal, 26)
                                .padding(.vertical, 10)
                                .background(
                                    skill.sourceType == .official
                                        ? (colorScheme == .dark ? Color.white.opacity(0.06) : Color.black.opacity(0.05))
                                        : Color.red.opacity(0.11),
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(skill.sourceType == .official)
                        Spacer()
                    }
                    .padding(.top, 12)
                } else {
                    Text("该技能已不存在。")
                        .font(.subheadline)
                        .foregroundStyle(secondaryInk)
                }
            }
            .padding(.horizontal, isMacSettingsPane ? 28 : 16)
            .padding(.top, isMacSettingsPane ? 22 : 12)
            .padding(.bottom, 36)
            .frame(maxWidth: isMacSettingsPane ? 720 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(isMacSettingsPane ? Color.clear : NomiTheme.canvas)
        #if os(macOS)
        .navigationBarBackButtonHidden(isMacSettingsPane)
        #else
        .navigationTitle(skill?.displayName ?? "技能详情")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .confirmationDialog(
            "确认删除技能「\(skill?.displayName ?? "")」？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("删除技能", role: .destructive) {
                guard let skill else { return }
                Task {
                    let ok = await state.deleteSkill(skill)
                    if ok { dismiss() }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后该技能将不再参与对话匹配，但不会影响历史消息。")
        }
        .sheet(isPresented: $showEditorSheet) {
            if let skill {
                CustomSkillEditorSheet(state: state, skill: skill)
            }
        }
        .sheet(isPresented: $showRefineWithNomiSheet) {
            if let skill {
                SkillCreatorSheet(state: state, existingSkill: skill)
            }
        }
    }
}

// MARK: - Shared Slash Skill Autocomplete Matcher & Floating Popup (macOS + iOS)

enum SlashSkillMatcher {
    /// Extracts the active trailing `/query` token if `/` is at start or preceded by whitespace.
    static func activeQuery(in text: String) -> String? {
        guard !text.isEmpty, let slashIdx = text.lastIndex(of: "/") else { return nil }
        if slashIdx > text.startIndex {
            let prev = text[text.index(before: slashIdx)]
            guard prev.isWhitespace else { return nil }
        }
        let afterSlash = String(text[text.index(after: slashIdx)...])
        if afterSlash.contains(where: { $0.isWhitespace }) {
            return nil
        }
        return afterSlash
    }

    /// Removes the trailing `/query` token from composer text after picking a skill.
    static func strippingActiveSlashToken(from text: String) -> String {
        guard let slashIdx = text.lastIndex(of: "/") else { return text }
        let prefix = String(text[..<slashIdx])
        return prefix.trimmingCharacters(in: .whitespaces)
    }

    /// Ranks enabled skills matching `query` across slug, displayName, and description.
    static func matchingSkills(
        in enabledSkills: [NomiSkill],
        query: String,
        excluding selectedSlugs: [String],
        limit: Int = 6
    ) -> [NomiSkill] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let available = enabledSkills.filter { !selectedSlugs.contains($0.slug) }
        if q.isEmpty {
            return Array(available.prefix(limit))
        }

        let scored: [(Int, NomiSkill)] = available.compactMap { skill in
            let slug = skill.slug.lowercased()
            let name = skill.displayName.lowercased()
            let desc = skill.description.lowercased()
            if slug == q { return (0, skill) }
            if slug.hasPrefix(q) { return (1, skill) }
            if name.hasPrefix(q) { return (2, skill) }
            if slug.contains(q) || name.contains(q) { return (3, skill) }
            if desc.contains(q) { return (4, skill) }
            return nil
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.0 != rhs.0 { return lhs.0 < rhs.0 }
                return lhs.1.slug < rhs.1.slug
            }
            .prefix(limit)
            .map(\.1)
    }
}

struct SlashSkillSuggestionPopup: View {
    let skills: [NomiSkill]
    let query: String
    @Binding var highlightedIndex: Int
    let onSelect: (NomiSkill) -> Void

    @Environment(\.colorScheme) private var colorScheme

    private var surfaceFill: Color {
        colorScheme == .dark
            ? Color(red: 0.125, green: 0.133, blue: 0.150)
            : Color.white
    }

    private var borderStroke: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.11)
            : Color.black.opacity(0.08)
    }

    private var rowHighlightFill: Color {
        colorScheme == .dark
            ? Color.white.opacity(0.08)
            : Color.black.opacity(0.05)
    }

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.58) : Color(red: 0.45, green: 0.48, blue: 0.53)
    }

    private var matchAccent: Color {
        Color(red: 0.24, green: 0.56, blue: 0.98)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(skills.enumerated()), id: \.element.id) { index, skill in
                    let isSelected = index == clampedIndex
                    Button {
                        onSelect(skill)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: skill.icon.isEmpty ? "wand.and.stars" : skill.icon)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(isSelected ? matchAccent : secondaryInk)
                                .frame(width: 18, alignment: .center)

                            Text(highlightedText(skill.slug, baseColor: primaryInk, weight: .semibold))
                                .font(.system(size: 13.5, weight: .semibold))
                                .fixedSize(horizontal: true, vertical: false)

                            Text(highlightedText(summaryText(for: skill), baseColor: secondaryInk, weight: .regular))
                                .font(.system(size: 13))
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(isSelected ? rowHighlightFill : Color.clear)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .onHover { hovering in
                        if hovering {
                            highlightedIndex = index
                        }
                    }
                    #endif
                }
            }
            .padding(6)
        }
        .frame(maxHeight: min(CGFloat(skills.count) * 38 + 12, 240))
        .background(
            surfaceFill,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(borderStroke, lineWidth: 0.9)
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.10),
            radius: 16,
            y: 4
        )
    }

    private var clampedIndex: Int {
        guard !skills.isEmpty else { return 0 }
        return min(max(highlightedIndex, 0), skills.count - 1)
    }

    private func summaryText(for skill: NomiSkill) -> String {
        if skill.displayName.lowercased() != skill.slug.lowercased() && !skill.displayName.isEmpty {
            return "\(skill.displayName) · \(skill.description)"
        }
        return skill.description
    }

    private func highlightedText(
        _ full: String,
        baseColor: Color,
        weight: Font.Weight
    ) -> AttributedString {
        var attributed = AttributedString(full)
        attributed.foregroundColor = baseColor
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return attributed }

        var searchStart = attributed.startIndex
        while searchStart < attributed.endIndex,
              let range = attributed[searchStart...].range(of: q, options: [.caseInsensitive, .diacriticInsensitive]) {
            attributed[range].foregroundColor = matchAccent
            if weight == .regular {
                attributed[range].inlinePresentationIntent = .stronglyEmphasized
            }
            searchStart = range.upperBound
        }
        return attributed
    }
}
