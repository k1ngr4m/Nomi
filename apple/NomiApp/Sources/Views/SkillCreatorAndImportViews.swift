import SwiftUI
import NomiCore

// MARK: - 1. Conversational Skill Creator / Refiner

struct SkillCreatorSheet: View {
    @Bindable var state: NomiAppState
    let existingSkill: NomiSkill?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var chatMessages: [SkillGenerateMessage] = []
    @State private var inputText: String = ""
    @State private var isGenerating: Bool = false
    @State private var isSaving: Bool = false
    @State private var currentDraft: SkillDraft?
    @State private var errorText: String?

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.46, green: 0.48, blue: 0.52)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color(red: 0.14, green: 0.15, blue: 0.17) : Color.white
    }

    private var starterPrompts: [String] {
        if existingSkill != nil {
            return [
                "让输出更简洁克制，突出可执行结论",
                "补充一个 Markdown 表格输出模板",
                "收紧触发描述，避免日常闲聊时误触发",
            ]
        }
        return [
            "帮我创建一个整理英文长文并提炼核心论点与金句的技能",
            "帮我创建一个代码 Review 清单技能，重点检查并发安全与边界条件",
            "帮我创建一个小红书与公众号双版本文案润色技能",
        ]
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if chatMessages.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(existingSkill == nil ? "告诉 Nomi 你想沉淀什么能力" : "告诉 Nomi 你想如何优化「\(existingSkill?.displayName ?? "")」")
                                    .font(.headline)
                                    .foregroundStyle(primaryInk)

                                Text("描述适用场景、你的习惯偏好或输出模板，Nomi 会自动生成结构化的 SKILL.md 草案，你可以多轮微调直到满意。")
                                    .font(.subheadline)
                                    .foregroundStyle(secondaryInk)

                                VStack(alignment: .leading, spacing: 8) {
                                    ForEach(starterPrompts, id: \.self) { prompt in
                                        Button {
                                            sendPrompt(prompt)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(systemName: "sparkles")
                                                    .font(.caption)
                                                    .foregroundStyle(NomiTheme.accent)
                                                Text(prompt)
                                                    .font(.footnote)
                                                    .foregroundStyle(primaryInk)
                                                    .multilineTextAlignment(.leading)
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 9)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                                    .stroke(NomiTheme.hairline, lineWidth: 0.75)
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(.top, 4)
                            }
                            .padding(18)
                            .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(chatMessages) { msg in
                                    HStack {
                                        if msg.role == "user" { Spacer(minLength: 36) }
                                        Text(msg.content)
                                            .font(.subheadline)
                                            .foregroundStyle(primaryInk)
                                            .padding(.horizontal, 13)
                                            .padding(.vertical, 9)
                                            .background(
                                                msg.role == "user" ? NomiTheme.userPill : cardBackground,
                                                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                                    .stroke(msg.role == "user" ? Color.clear : NomiTheme.hairline, lineWidth: 0.75)
                                            )
                                        if msg.role != "user" { Spacer(minLength: 36) }
                                    }
                                }
                            }
                        }

                        if isGenerating {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Nomi 正在设计技能指令...")
                                    .font(.caption)
                                    .foregroundStyle(secondaryInk)
                            }
                        }

                        if let err = errorText {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        if let draft = currentDraft {
                            draftPreviewCard(draft)
                        }
                    }
                    .padding(18)
                }

                Divider().overlay(NomiTheme.hairline)

                HStack(spacing: 10) {
                    TextField("描述想要的技能或修改意见...", text: $inputText, axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(1...4)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(NomiTheme.hairline, lineWidth: 0.8)
                        )
                        .onSubmit {
                            #if os(macOS)
                            sendPrompt(inputText)
                            #endif
                        }

                    Button {
                        sendPrompt(inputText)
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(width: 34, height: 34)
                            .background(
                                (!inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isGenerating)
                                    ? NomiTheme.accent : NomiTheme.hairline,
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isGenerating)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(NomiTheme.canvas)
            }
            .background(NomiTheme.canvas)
            .navigationTitle(existingSkill == nil ? "创建你的技能" : "对话优化技能")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                if currentDraft != nil {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(existingSkill == nil ? "保存技能" : "保存更新") {
                            Task { await saveDraft() }
                        }
                        .disabled(isSaving || isGenerating)
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 560)
        #endif
    }

    private func draftPreviewCard(_ draft: SkillDraft) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                SkillIconBadge(iconName: draft.icon, category: draft.category, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text("实时技能草案")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.accent)
                    HStack(spacing: 6) {
                        Text(draft.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(primaryInk)
                        Text("/\(draft.slug)")
                            .font(.caption.monospaced())
                            .foregroundStyle(secondaryInk)
                    }
                }
                Spacer()
            }

            Text(draft.description)
                .font(.caption)
                .foregroundStyle(secondaryInk)

            Text(draft.instructionsMarkdown)
                .font(.system(size: 12, design: .monospaced))
                .lineSpacing(3)
                .foregroundStyle(primaryInk)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(16)
        .background(cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(NomiTheme.accent.opacity(0.35), lineWidth: 1)
        )
    }

    private func sendPrompt(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isGenerating else { return }
        inputText = ""
        errorText = nil
        chatMessages.append(SkillGenerateMessage(role: "user", content: trimmed))

        Task {
            isGenerating = true
            defer { isGenerating = false }
            do {
                let resp = try await state.generateSkillDraft(
                    messages: chatMessages,
                    existingSkillID: existingSkill?.id
                )
                chatMessages.append(SkillGenerateMessage(role: "assistant", content: resp.reply))
                currentDraft = resp.draft
            } catch {
                errorText = error.localizedDescription
            }
        }
    }

    private func saveDraft() async {
        guard let draft = currentDraft, !isSaving else { return }
        isSaving = true
        errorText = nil
        defer { isSaving = false }
        do {
            if let existing = existingSkill {
                _ = try await state.updateCustomSkill(
                    id: existing.id,
                    displayName: draft.displayName,
                    description: draft.description,
                    icon: draft.icon,
                    category: draft.category,
                    instructionsMarkdown: draft.instructionsMarkdown,
                    tools: draft.tools
                )
            } else {
                _ = try await state.createSkill(from: draft, isEnabled: true)
            }
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}

// MARK: - 2. Community Skills Sheet (Curated Marketplace + URL Import)

struct CommunitySkillsSheet: View {
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    @State private var selectedTab: Int = 0
    @State private var urlInput: String = ""
    @State private var isParsingURL = false
    @State private var urlPreview: SkillImportPreview?
    @State private var urlError: String?
    @State private var overwriteExisting = false
    @State private var isConfirmingInstall = false
    @State private var installingMarketplaceSlug: String?

    private var primaryInk: Color {
        colorScheme == .dark ? Color(white: 0.94) : Color(red: 0.11, green: 0.12, blue: 0.14)
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(white: 0.60) : Color(red: 0.46, green: 0.48, blue: 0.52)
    }

    private var cardBackground: Color {
        colorScheme == .dark ? Color(red: 0.14, green: 0.15, blue: 0.17) : Color.white
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("", selection: $selectedTab) {
                    Text("精选市场").tag(0)
                    Text("从链接导入").tag(1)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)

                if selectedTab == 0 {
                    marketplaceTab
                } else {
                    urlImportTab
                }
            }
            .background(NomiTheme.canvas)
            .navigationTitle("安装社区技能")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .task {
            await state.refreshMarketplaceSkills()
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 560)
        #endif
    }

    private var marketplaceTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if state.isLoadingMarketplace && state.marketplaceSkills.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在加载精选技能...")
                            .font(.subheadline)
                            .foregroundStyle(secondaryInk)
                    }
                    .padding(20)
                } else {
                    ForEach(state.marketplaceSkills) { item in
                        HStack(alignment: .top, spacing: 12) {
                            SkillIconBadge(iconName: item.icon, category: item.category, size: 38)
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(item.displayName)
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(primaryInk)
                                    Text("/\(item.slug)")
                                        .font(.caption.monospaced())
                                        .foregroundStyle(secondaryInk)
                                    Spacer()
                                    Button {
                                        Task {
                                            installingMarketplaceSlug = item.slug
                                            defer { installingMarketplaceSlug = nil }
                                            _ = await state.installMarketplaceSkill(item)
                                        }
                                    } label: {
                                        if installingMarketplaceSlug == item.slug {
                                            ProgressView().controlSize(.mini)
                                                .frame(width: 52, height: 26)
                                        } else {
                                            Text(item.installed ? "已安装" : "安装")
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(item.installed ? secondaryInk : Color.white)
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 6)
                                                .background(
                                                    item.installed ? NomiTheme.surface : NomiTheme.accent,
                                                    in: Capsule()
                                                )
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(item.installed || installingMarketplaceSlug != nil)
                                }

                                Text(item.description)
                                    .font(.caption)
                                    .lineSpacing(3)
                                    .foregroundStyle(secondaryInk)

                                if !item.tags.isEmpty || !item.toolLabels.isEmpty {
                                    HStack(spacing: 6) {
                                        ForEach(item.tags.prefix(3), id: \.self) { tag in
                                            Text(tag)
                                                .font(.caption2)
                                                .foregroundStyle(secondaryInk)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2.5)
                                                .background(NomiTheme.surface, in: Capsule())
                                        }
                                        ForEach(item.toolLabels.prefix(2), id: \.self) { tool in
                                            Text(tool)
                                                .font(.caption2.weight(.medium))
                                                .foregroundStyle(NomiTheme.accent)
                                                .padding(.horizontal, 7)
                                                .padding(.vertical, 2.5)
                                                .background(NomiTheme.accentSoft, in: Capsule())
                                        }
                                    }
                                    .padding(.top, 2)
                                }
                            }
                        }
                        .padding(16)
                        .background(cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(NomiTheme.hairline, lineWidth: 0.75)
                        )
                    }
                }
            }
            .padding(18)
        }
    }

    private var urlImportTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("从 GitHub / skills.sh / 公开链接导入")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(primaryInk)

                    Text("支持粘贴 GitHub 仓库或技能目录链接、skills.sh 链接、`owner/repo/skill` 短标识，或直链 `SKILL.md` / `.zip`。出于安全考虑，阶段一仅加载指令与参考文档，不会执行外部脚本。")
                        .font(.caption)
                        .lineSpacing(3)
                        .foregroundStyle(secondaryInk)

                    HStack(spacing: 8) {
                        TextField("例如 https://github.com/owner/repo/tree/main/skills/my-skill", text: $urlInput)
                            .textFieldStyle(.plain)
                            .font(.subheadline)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        Button {
                            Task { await parseURL() }
                        } label: {
                            if isParsingURL {
                                ProgressView().controlSize(.small)
                                    .frame(width: 72, height: 34)
                            } else {
                                Text("解析预览")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(Color.white)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 9)
                                    .background(NomiTheme.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(urlInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isParsingURL)
                    }
                }
                .padding(16)
                .background(cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(NomiTheme.hairline, lineWidth: 0.75)
                )

                if let err = urlError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 4)
                }

                if let preview = urlPreview {
                    SkillImportPreviewCard(
                        preview: preview,
                        overwrite: $overwriteExisting,
                        isInstalling: isConfirmingInstall
                    ) {
                        Task { await confirmURLInstall(preview) }
                    }
                }
            }
            .padding(18)
        }
    }

    private func parseURL() async {
        let trimmed = urlInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isParsingURL = true
        urlError = nil
        urlPreview = nil
        overwriteExisting = false
        defer { isParsingURL = false }
        do {
            urlPreview = try await state.previewImportSkillURL(trimmed)
        } catch {
            urlError = error.localizedDescription
        }
    }

    private func confirmURLInstall(_ preview: SkillImportPreview) async {
        isConfirmingInstall = true
        urlError = nil
        defer { isConfirmingInstall = false }
        do {
            _ = try await state.confirmImportSkill(preview, overwrite: overwriteExisting)
            dismiss()
        } catch {
            urlError = error.localizedDescription
        }
    }
}

// MARK: - 3. Shared Import Preview & Confirm Sheet

struct SkillImportConfirmSheet: View {
    @Bindable var state: NomiAppState
    let preview: SkillImportPreview
    let onDone: () -> Void

    @State private var overwrite = false
    @State private var isInstalling = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SkillImportPreviewCard(
                        preview: preview,
                        overwrite: $overwrite,
                        isInstalling: isInstalling
                    ) {
                        Task {
                            isInstalling = true
                            errorText = nil
                            defer { isInstalling = false }
                            do {
                                _ = try await state.confirmImportSkill(preview, overwrite: overwrite)
                                onDone()
                            } catch {
                                errorText = error.localizedDescription
                            }
                        }
                    }

                    if let err = errorText {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(18)
            }
            .background(NomiTheme.canvas)
            .navigationTitle("导入技能预览")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { onDone() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 460)
        #endif
    }
}

struct SkillImportPreviewCard: View {
    let preview: SkillImportPreview
    @Binding var overwrite: Bool
    let isInstalling: Bool
    let onConfirm: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                SkillIconBadge(iconName: preview.icon, category: preview.category, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text(preview.displayName)
                        .font(.headline)
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text("/\(preview.slug) · \(preview.author.isEmpty ? "导入技能" : preview.author) · v\(preview.version)")
                        .font(.caption.monospaced())
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
                Spacer()
            }

            Text(preview.description)
                .font(.subheadline)
                .foregroundStyle(NomiTheme.inkSecondary)

            if !preview.warnings.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(preview.warnings, id: \.self) { warning in
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Text(warning)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkPrimary)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

            if !preview.references.isEmpty {
                Text("包含参考文档：\(preview.references.map(\.name).joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            Text(preview.instructionsMarkdown.prefix(900))
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(NomiTheme.inkPrimary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NomiTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if preview.alreadyExists {
                Toggle("覆盖已有的同名技能 /\(preview.slug)", isOn: $overwrite)
                    .font(.subheadline)
            }

            Button {
                onConfirm()
            } label: {
                HStack {
                    Spacer()
                    if isInstalling {
                        ProgressView().controlSize(.small)
                    } else {
                        Text("确认安装并启用")
                            .font(.subheadline.weight(.semibold))
                    }
                    Spacer()
                }
                .foregroundStyle(Color.white)
                .padding(.vertical, 11)
                .background(
                    (preview.alreadyExists && !overwrite) ? NomiTheme.hairline : NomiTheme.accent,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(isInstalling || (preview.alreadyExists && !overwrite))
        }
        .padding(18)
        .background(
            colorScheme == .dark ? Color(red: 0.14, green: 0.15, blue: 0.17) : Color.white,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
    }
}

// MARK: - 4. Custom Skill Direct Editor Sheet

struct CustomSkillEditorSheet: View {
    @Bindable var state: NomiAppState
    let skill: NomiSkill
    @Environment(\.dismiss) private var dismiss

    @State private var displayName: String
    @State private var description: String
    @State private var instructionsMarkdown: String
    @State private var isSaving = false
    @State private var errorText: String?

    init(state: NomiAppState, skill: NomiSkill) {
        self.state = state
        self.skill = skill
        _displayName = State(initialValue: skill.displayName)
        _description = State(initialValue: skill.description)
        _instructionsMarkdown = State(initialValue: skill.instructionsMarkdown)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("基本信息") {
                    TextField("展示名称", text: $displayName)
                    TextField("触发条件与简介", text: $description, axis: .vertical)
                        .lineLimit(2...5)
                }

                Section("技能指令 (SKILL.md)") {
                    TextEditor(text: $instructionsMarkdown)
                        .font(.system(size: 13, design: .monospaced))
                        .frame(minHeight: 260)
                }

                if let err = errorText {
                    Section {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("编辑 /\(skill.slug)")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        Task { await save() }
                    }
                    .disabled(
                        isSaving
                            || displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || description.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || instructionsMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    )
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 560, minHeight: 520)
        #endif
    }

    private func save() async {
        isSaving = true
        errorText = nil
        defer { isSaving = false }
        do {
            _ = try await state.updateCustomSkill(
                id: skill.id,
                displayName: displayName,
                description: description,
                instructionsMarkdown: instructionsMarkdown
            )
            dismiss()
        } catch {
            errorText = error.localizedDescription
        }
    }
}
