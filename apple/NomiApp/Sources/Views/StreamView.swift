import SwiftUI
import PhotosUI
import QuickLook
import UniformTypeIdentifiers
import ImageIO
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import NomiCore

struct StreamView: View {
    @Bindable var state: NomiAppState
    let showInlineBriefingCard: Bool
    @FocusState private var isComposerFocused: Bool
    @State private var composerResetID = UUID()
    @State private var pendingAttachments: [StreamAttachmentInput] = []
    @State private var showPhotoPicker = false
    @State private var showFileImporter = false
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var isProcessingAttachment = false
    @State private var selectedSkillSlugs: [String] = []
    @State private var slashHighlightIndex: Int = 0
    @State private var forceShowSkillPopup: Bool = false
    @State private var downloadingArtifactID: String?
    @State private var previewArtifactURL: URL?
    @State private var replyingToMessage: StreamMessage?
    @State private var selectingTextMessage: StreamMessage?
    @State private var pendingDeleteMessage: StreamMessage?
    @State private var isNearBottom: Bool = true
    @State private var lastAutoScrollAt: Date = .distantPast

    private static let dayKeyFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    private let maxAttachmentCount = 5
    private let maxFileBytes = 10 * 1024 * 1024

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
                                    let isActionable = !msg.id.hasPrefix("streaming-")
                                        && !msg.id.hasPrefix("remote-")
                                        && !(state.isStreaming && msg.id == state.messages.last?.id && msg.content.isEmpty)
                                    MessageRowView(
                                        message: msg,
                                        state: state,
                                        executedActionIDs: state.executedActionIDs,
                                        downloadingArtifactID: downloadingArtifactID,
                                        isActionable: isActionable,
                                        onExecuteAction: { action in
                                            Task { await state.executeClientAction(action, message: msg) }
                                        },
                                        onOpenArtifact: { artifact in
                                            openArtifact(artifact)
                                        },
                                        onCopy: {
                                            copyMessage(msg)
                                        },
                                        onReply: {
                                            replyingToMessage = msg
                                            isComposerFocused = true
                                        },
                                        onSelectText: {
                                            selectingTextMessage = msg
                                        },
                                        onDelete: {
                                            pendingDeleteMessage = msg
                                        }
                                    )
                                    .id(msg.id)
                                }
                            }
                        }

                        Color.clear
                            .frame(height: 12)
                            .id("stream-bottom-anchor")
                            .onAppear { isNearBottom = true }
                            .onDisappear { isNearBottom = false }
                    }
                    .padding(.horizontal, 20)
                    .frame(maxWidth: 760)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture {
                    if isComposerFocused {
                        dismissKeyboard()
                    }
                }
                .onChange(of: state.messages.count) { _, _ in
                    isNearBottom = true
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
                    }
                }
                .onChange(of: state.messages.last?.content) { _, _ in
                    guard isNearBottom else { return }
                    let now = Date()
                    guard now.timeIntervalSince(lastAutoScrollAt) >= 0.12 else { return }
                    lastAutoScrollAt = now
                    proxy.scrollTo("stream-bottom-anchor", anchor: .bottom)
                }
                .onChange(of: state.navigateToStreamTrigger) { _, _ in
                    isComposerFocused = true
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
        #if os(iOS)
        .sheet(item: $selectingTextMessage) { msg in
            MessageTextSelectionSheet(
                text: msg.content,
                onCopyAll: {
                    copyMessage(msg)
                }
            )
        }
        #endif
        .alert(
            "删除这条消息？",
            isPresented: Binding(
                get: { pendingDeleteMessage != nil },
                set: { if !$0 { pendingDeleteMessage = nil } }
            ),
            presenting: pendingDeleteMessage
        ) { msg in
            Button("删除", role: .destructive) {
                if replyingToMessage?.id == msg.id {
                    replyingToMessage = nil
                }
                pendingDeleteMessage = nil
                Task { await state.deleteMessage(msg) }
            }
            Button("取消", role: .cancel) {
                pendingDeleteMessage = nil
            }
        } message: { _ in
            Text("删除后将从历史对话中永久移除，无法恢复。")
        }
        .onChange(of: state.composerText) { _, newValue in
            slashHighlightIndex = 0
            if forceShowSkillPopup && SlashSkillMatcher.activeQuery(in: newValue) == nil {
                forceShowSkillPopup = false
            }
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
    }

    private func dismissKeyboard() {
        isComposerFocused = false
        #if canImport(UIKit)
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        #endif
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

            if !slashSkillSuggestions.isEmpty {
                SlashSkillSuggestionPopup(
                    skills: slashSkillSuggestions,
                    query: activeSlashQuery ?? "",
                    highlightedIndex: $slashHighlightIndex
                ) { skill in
                    applySlashSuggestion(skill)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .frame(maxWidth: 792)
                .frame(maxWidth: .infinity)
            }

            VStack(alignment: .leading, spacing: 8) {
                if let replying = replyingToMessage {
                    replyComposerPreviewBar(replying)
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
                                .foregroundStyle(NomiTheme.accent)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(NomiTheme.accentSoft, in: Capsule())
                            }
                        }
                        .padding(.top, 4)
                    }
                }

                if !pendingAttachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(pendingAttachments) { attachment in
                                pendingAttachmentChip(attachment)
                            }
                        }
                        .padding(.top, 4)
                    }
                }

                HStack(alignment: .bottom, spacing: 10) {
                    Menu {
                        if !state.enabledSkills.isEmpty {
                            Button {
                                slashHighlightIndex = 0
                                withAnimation(.easeOut(duration: 0.15)) {
                                    forceShowSkillPopup = true
                                }
                                isComposerFocused = true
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
                                    .font(.system(size: 17, weight: .medium))
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                        }
                        .frame(width: 34, height: 34)
                        .contentShape(Rectangle())
                    }
                    #if os(macOS)
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    #endif
                    .menuIndicator(.hidden)
                    .frame(width: 34, height: 34)
                    .disabled(isProcessingAttachment)
                    .help("添加技能、图片或文件")

                    TextField(
                        "交代一件事、输入 / 调用技能，或直接问我...",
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

    @ViewBuilder
    private func pendingAttachmentChip(_ attachment: StreamAttachmentInput) -> some View {
        ZStack(alignment: .topTrailing) {
            if attachment.kind == .image, let data = attachment.previewData, let image = makePlatformImage(from: data) {
                image
                    .resizable()
                    .scaledToFill()
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.75)
                    )
            } else {
                HStack(spacing: 6) {
                    Image(systemName: attachment.kind == .image ? "photo" : "doc.text")
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.accent)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(attachment.filename)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(NomiTheme.inkPrimary)
                            .lineLimit(1)
                        Text(ByteCountFormatter.string(fromByteCount: Int64(attachment.sizeBytes), countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    .frame(maxWidth: 140, alignment: .leading)
                }
                .padding(.leading, 10)
                .padding(.trailing, 24)
                .padding(.vertical, 8)
                .background(
                    NomiTheme.surface,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(NomiTheme.hairline, lineWidth: 0.75)
                )
            }

            Button {
                pendingAttachments.removeAll { $0.id == attachment.id }
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 16))
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .background(NomiTheme.elevated, in: Circle())
            }
            .buttonStyle(.plain)
            .offset(x: 4, y: -4)
        }
        .padding(.trailing, 4)
        .padding(.top, 4)
    }

    private func makePlatformImage(from data: Data) -> Image? {
        #if canImport(UIKit)
        guard let uiImage = UIImage(data: data) else { return nil }
        return Image(uiImage: uiImage)
        #elseif canImport(AppKit)
        guard let nsImage = NSImage(data: data) else { return nil }
        return Image(nsImage: nsImage)
        #else
        return nil
        #endif
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        isProcessingAttachment = true
        defer { isProcessingAttachment = false }

        for (index, item) in items.enumerated() {
            guard pendingAttachments.count < maxAttachmentCount else { break }
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self) else { continue }
                let maxBytes = maxFileBytes
                let processed: (Data, String, String, String)? = await Task.detached(priority: .userInitiated) {
                    let (encodedData, mimeType, ext) = Self.prepareImageData(rawData)
                    if encodedData.count > maxBytes {
                        return nil
                    }
                    return (encodedData, mimeType, ext, encodedData.base64EncodedString())
                }.value
                guard let (encodedData, mimeType, ext, b64) = processed else {
                    state.errorBanner = "图片过大（超过 10 MB），请换一张图片"
                    continue
                }
                let filename = "photo-\(Int(Date().timeIntervalSince1970))-\(index + 1).\(ext)"
                let attachment = StreamAttachmentInput(
                    kind: .image,
                    filename: filename,
                    mimeType: mimeType,
                    dataBase64: b64,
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
                isProcessingAttachment = true
                defer { isProcessingAttachment = false }

                for url in urls {
                    guard pendingAttachments.count < maxAttachmentCount else { break }
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed {
                            url.stopAccessingSecurityScopedResource()
                        }
                    }

                    do {
                        let rawData = try Data(contentsOf: url)
                        if rawData.count > maxFileBytes {
                            state.errorBanner = "文件 \(url.lastPathComponent) 超过 10 MB 限制"
                            continue
                        }

                        let utType = UTType(filenameExtension: url.pathExtension)
                        let mimeType = utType?.preferredMIMEType ?? "application/octet-stream"
                        let isImage = utType?.conforms(to: .image) == true || mimeType.hasPrefix("image/")

                        if isImage {
                            let (encodedData, finalMime, _) = Self.prepareImageData(rawData)
                            let attachment = StreamAttachmentInput(
                                kind: .image,
                                filename: url.lastPathComponent,
                                mimeType: finalMime,
                                dataBase64: encodedData.base64EncodedString(),
                                sizeBytes: encodedData.count,
                                previewData: encodedData
                            )
                            pendingAttachments.append(attachment)
                        } else {
                            let isTextLike = utType?.conforms(to: .text) == true
                                || utType?.conforms(to: .sourceCode) == true
                                || utType?.conforms(to: .json) == true
                                || utType?.conforms(to: .xml) == true
                                || mimeType.hasPrefix("text/")
                            let extractedText = isTextLike ? String(data: rawData, encoding: .utf8) : nil
                            let attachment = StreamAttachmentInput(
                                kind: .file,
                                filename: url.lastPathComponent,
                                mimeType: mimeType,
                                dataBase64: extractedText == nil ? rawData.base64EncodedString() : "",
                                textContent: extractedText,
                                sizeBytes: rawData.count
                            )
                            pendingAttachments.append(attachment)
                        }
                    } catch {
                        state.errorBanner = "读取文件 \(url.lastPathComponent) 失败：\(error.localizedDescription)"
                    }
                }
            }
        }
    }

    nonisolated private static func prepareImageData(_ rawData: Data, maxDimension: CGFloat = 1600) -> (Data, String, String) {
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
        let replyToSend = overrideText == nil ? replyingToMessage : nil
        guard (!trimmed.isEmpty || !attachmentsToSend.isEmpty), !state.isStreaming else { return }

        composerResetID = UUID()
        state.composerText = ""
        forceShowSkillPopup = false
        if overrideText == nil {
            pendingAttachments = []
            selectedSkillSlugs = []
            replyingToMessage = nil
        }
        #if os(iOS)
        isComposerFocused = false
        #endif

        #if os(macOS)
        Task { @MainActor in
            isComposerFocused = true
        }
        #endif

        Task {
            await state.sendMessage(
                trimmed,
                attachments: attachmentsToSend,
                explicitSkillSlugs: skillsToSend,
                replyTo: replyToSend
            )
        }
    }

    private func copyMessage(_ message: StreamMessage) {
        let text = message.content
        guard !text.isEmpty else { return }
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
        state.showToast("已复制")
    }

    private func replyComposerPreviewBar(_ message: StreamMessage) -> some View {
        let previewText: String = {
            let clean = message.content
                .replacingOccurrences(of: "\n", with: " ")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { return clean }
            if let filename = message.metadata.attachments?.first?.filename {
                return filename
            }
            return "引用消息"
        }()

        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(NomiTheme.accent)
                .frame(width: 2.5, height: 28)

            Text(previewText)
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                replyingToMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("取消回复")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            NomiTheme.surface,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .padding(.top, 4)
    }

    private var activeSlashQuery: String? {
        SlashSkillMatcher.activeQuery(in: state.composerText)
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

    private func applySlashSuggestion(_ skill: NomiSkill) {
        if SlashSkillMatcher.activeQuery(in: state.composerText) != nil {
            state.composerText = SlashSkillMatcher.strippingActiveSlashToken(from: state.composerText)
        }
        forceShowSkillPopup = false
        slashHighlightIndex = 0
        toggleExplicitSkill(skill.slug, forceSelect: true)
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

    private struct DayGroup {
        let dateKey: String
        let label: String
        let messages: [StreamMessage]
    }

    private var groupedDays: [DayGroup] {
        let calendar = Calendar.current
        let formatter = Self.dayKeyFormatter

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

#if os(iOS)
private struct MessageTextSelectionSheet: View {
    let text: String
    let onCopyAll: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            SelectableMessageTextView(text: text)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(NomiTheme.canvas)
                .navigationTitle("选择文字")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成") {
                            dismiss()
                        }
                    }
                    ToolbarItem(placement: .primaryAction) {
                        Button("复制全部") {
                            onCopyAll()
                            dismiss()
                        }
                    }
                }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct SelectableMessageTextView: UIViewRepresentable {
    let text: String

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.backgroundColor = .clear
        tv.textContainerInset = UIEdgeInsets(top: 4, left: 0, bottom: 20, right: 0)
        tv.textContainer.lineFragmentPadding = 0
        tv.alwaysBounceVertical = true
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 6
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: UIColor(NomiTheme.inkPrimary),
            .paragraphStyle: paragraph,
        ]
        uiView.attributedText = NSAttributedString(string: text, attributes: attrs)
    }
}
#endif
