import SwiftUI
import NomiCore

struct MemoryDrawerView: View {
    @Bindable var state: NomiAppState
    var isEmbedded: Bool = false
    @Environment(\.dismiss) private var dismiss

    @State private var selectedCategory: MemoryCategory? = nil
    @State private var newMemoryContent: String = ""
    @State private var newMemoryCategory: MemoryCategory = .preference

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                // Quick add bar
                HStack(spacing: 8) {
                    Picker("分类", selection: $newMemoryCategory) {
                        ForEach(MemoryCategory.allCases) { cat in
                            Text(cat.displayName).tag(cat)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 78)

                    TextField("手动添加一条长期记忆...", text: $newMemoryContent)
                        .textFieldStyle(.roundedBorder)

                    Button("记住") {
                        let text = newMemoryContent
                        newMemoryContent = ""
                        Task { await state.addMemory(category: newMemoryCategory, content: text) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(NomiTheme.accent)
                    .disabled(newMemoryContent.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .padding()

                // Category filter pills
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        filterPill(title: "全部", isSelected: selectedCategory == nil) {
                            selectedCategory = nil
                        }
                        ForEach(MemoryCategory.allCases) { cat in
                            filterPill(title: cat.displayName, isSelected: selectedCategory == cat) {
                                selectedCategory = cat
                            }
                        }
                    }
                    .padding(.horizontal)
                    .padding(.bottom, 10)
                }

                Divider().overlay(NomiTheme.hairline)

                if filteredMemories.isEmpty {
                    ContentUnavailableView(
                        "暂无记忆",
                        systemImage: "brain",
                        description: Text("随着持续对话，Nomi 会自动记住你的习惯、项目与偏好。")
                    )
                } else {
                    List {
                        ForEach(filteredMemories) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(item.category.displayName)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(NomiTheme.accent)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .background(NomiTheme.accentSoft, in: Capsule())

                                    Spacer()

                                    Text(item.updatedAt.formatted(date: .abbreviated, time: .omitted))
                                        .font(.caption2)
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                }

                                Text(item.content)
                                    .font(.subheadline)
                                    .foregroundStyle(NomiTheme.inkPrimary)
                            }
                            .padding(.vertical, 4)
                            .swipeActions {
                                Button(role: .destructive) {
                                    Task { await state.deleteMemory(item) }
                                } label: {
                                    Label("忘记", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                }
            }
            .background(NomiTheme.canvas)
            .navigationTitle("长期记忆 (\(state.memories.count))")
            .searchable(text: $state.memorySearchQuery, prompt: "搜索记忆...")
            .onSubmit(of: .search) {
                Task { await state.reloadMemories() }
            }
            .toolbar {
                if !isEmbedded {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }

    private var filteredMemories: [MemoryItem] {
        guard let selectedCategory else { return state.memories }
        return state.memories.filter { $0.category == selectedCategory }
    }

    private func filterPill(title: String, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(isSelected ? NomiTheme.accent : NomiTheme.surface, in: Capsule())
                .foregroundStyle(isSelected ? Color.white : NomiTheme.inkPrimary)
        }
        .buttonStyle(.plain)
    }
}
