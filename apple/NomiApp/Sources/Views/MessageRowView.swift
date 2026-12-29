import SwiftUI
import QuickLook
import NomiCore
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

struct MessageRowView: View {
    let message: StreamMessage
    let state: NomiAppState
    let executedActionIDs: Set<String>
    var downloadingArtifactID: String? = nil
    var isActionable: Bool = true
    let onExecuteAction: (NomiClientAction) -> Void
    var onOpenArtifact: ((GeneratedArtifact) -> Void)? = nil
    var onCopy: (() -> Void)? = nil
    var onReply: (() -> Void)? = nil
    var onSelectText: (() -> Void)? = nil
    var onDelete: (() -> Void)? = nil

    @State private var inspectedSkill: UsedSkillSummary?
    @State private var previewImageURL: URL?
    #if os(macOS)
    @State private var isHovered = false
    @State private var didJustCopy = false
    #endif

    var body: some View {
        if message.role == .user {
            userMessageView
        } else {
            assistantMessageView
        }
    }

    private var userMessageView: some View {
        HStack {
            Spacer(minLength: 48)
            VStack(alignment: .trailing, spacing: 6) {
                if let replyTo = message.metadata.replyTo {
                    replyQuoteView(replyTo, alignment: .trailing)
                }

                if let attachments = message.metadata.attachments, !attachments.isEmpty {
                    let imageAttachments = attachments.filter { $0.kind == .image }
                    let fileAttachments = attachments.filter { $0.kind != .image }

                    if !imageAttachments.isEmpty {
                        HStack(spacing: 6) {
                            ForEach(imageAttachments) { att in
                                StreamMessageImageAttachmentView(
                                    attachment: att,
                                    state: state,
                                    isCompactGrid: imageAttachments.count > 1
                                ) { data in
                                    if let url = state.exportAttachmentImageToTempFile(attachment: att, data: data) {
                                        previewImageURL = url
                                    }
                                }
                            }
                        }
                    }

                    if !fileAttachments.isEmpty {
                        VStack(alignment: .trailing, spacing: 6) {
                            ForEach(fileAttachments) { att in
                                HStack(spacing: 6) {
                                    Image(systemName: "doc.text")
                                        .font(.caption)
                                        .foregroundStyle(NomiTheme.accent)
                                    Text(att.filename)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                        .lineLimit(1)
                                    if att.sizeBytes > 0 {
                                        Text(ByteCountFormatter.string(fromByteCount: Int64(att.sizeBytes), countStyle: .file))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundStyle(NomiTheme.inkSecondary)
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    NomiTheme.elevated,
                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .stroke(NomiTheme.hairline, lineWidth: 0.75)
                                )
                            }
                        }
                    }
                }

                if !message.content.isEmpty {
                    Text(NomiMarkdownView.styledInlineMarkdown(message.content))
                        .font(.body)
                        .lineSpacing(4)
                        .foregroundStyle(NomiTheme.inkPrimary)
                        #if os(macOS)
                        .textSelection(.enabled)
                        #endif
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(
                            NomiTheme.userPill,
                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                        )
                        #if os(iOS)
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .contextMenu {
                            if isActionable {
                                iosContextMenuItems
                            }
                        }
                        #endif
                }

                HStack(spacing: 8) {
                    #if os(macOS)
                    if isActionable {
                        macHoverActionBar
                            .opacity(isHovered ? 1 : 0)
                            .allowsHitTesting(isHovered)
                    }
                    #endif

                    Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
            }
            #if os(iOS)
            .contextMenu {
                if isActionable && message.content.isEmpty {
                    iosContextMenuItems
                }
            }
            #endif
        }
        .contentShape(Rectangle())
        .quickLookPreview($previewImageURL)
        #if os(macOS)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        #endif
    }

    private var assistantMessageView: some View {
        // Editorial minimalist layout for Nomi's responses
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("Nomi")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NomiTheme.accent)

                Text("·")
                    .foregroundStyle(NomiTheme.inkSecondary)

                Text(message.createdAt.formatted(date: .omitted, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(NomiTheme.inkSecondary)

                if let usedSkills = message.metadata.usedSkills, !usedSkills.isEmpty {
                    ForEach(usedSkills) { sk in
                        Button {
                            inspectedSkill = sk
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 9.5, weight: .semibold))
                                Text(sk.displayName)
                                    .font(.caption2.weight(.medium))
                                    .lineLimit(1)
                            }
                            .foregroundStyle(NomiTheme.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(NomiTheme.accentSoft, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .popover(item: $inspectedSkill) { sk in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .foregroundStyle(NomiTheme.accent)
                        Text(sk.displayName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NomiTheme.inkPrimary)
                        Text("/\(sk.slug)")
                            .font(.caption.monospaced())
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    Text(sk.triggerMode == "explicit" ? "触发方式：手动指定" : "触发方式：自动按需匹配")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(NomiTheme.accent)
                    if !sk.description.isEmpty {
                        Text(sk.description)
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(14)
                .frame(maxWidth: 280, alignment: .leading)
                .presentationCompactAdaptation(.popover)
            }

            if message.content.isEmpty {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    if let usedSkills = message.metadata.usedSkills, !usedSkills.isEmpty {
                        Text("正在使用技能：\(usedSkills.map(\.displayName).joined(separator: "、"))...")
                            .font(.footnote)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    } else {
                        Text("正在思考...")
                            .font(.footnote)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
            } else {
                NomiMarkdownView(markdown: message.content)
            }

            if let musicTracks = message.metadata.musicTracks, !musicTracks.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(musicTracks) { track in
                        MusicTrackCardView(track: track, state: state)
                    }
                }
                .padding(.top, 4)
            }

            if let vodItems = message.metadata.vodItems, !vodItems.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(vodItems) { vodItem in
                        VodMediaCardView(item: vodItem, state: state)
                    }
                }
                .padding(.top, 4)
            }

            if let artifacts = message.metadata.artifacts, !artifacts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(artifacts) { artifact in
                        artifactCard(artifact)
                    }
                }
                .padding(.top, 4)
            }

            if let actions = message.metadata.clientActions, !actions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(actions) { action in
                        if action.action == "search_photos" {
                            PhotosSearchActionCardView(action: action, state: state)
                        } else {
                            actionCard(action)
                        }
                    }
                }
                .padding(.top, 4)
            }

            #if os(macOS)
            if isActionable {
                macHoverActionBar
                    .opacity(isHovered ? 1 : 0)
                    .allowsHitTesting(isHovered)
            }
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        #if os(iOS)
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 14, style: .continuous))
        .contextMenu {
            if isActionable {
                iosContextMenuItems
            }
        }
        #elseif os(macOS)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.14)) {
                isHovered = hovering
            }
        }
        #endif
    }

    private func replyQuoteView(_ reply: ReplyToSummary, alignment: HorizontalAlignment) -> some View {
        let previewText = reply.content
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        return HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(NomiTheme.accent.opacity(0.75))
                .frame(width: 2.5)

            Text(previewText.isEmpty ? "引用消息" : previewText)
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            NomiTheme.surface.opacity(0.85),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.6)
        )
        .frame(maxWidth: 320, alignment: alignment == .trailing ? .trailing : .leading)
    }

    #if os(iOS)
    @ViewBuilder
    private var iosContextMenuItems: some View {
        if let onCopy, !message.content.isEmpty {
            Button {
                onCopy()
            } label: {
                Label("复制", systemImage: "doc.on.doc")
            }
        }

        if let onReply {
            Button {
                onReply()
            } label: {
                Label("回复", systemImage: "arrowshape.turn.up.left")
            }
        }

        if let onSelectText, !message.content.isEmpty {
            Button {
                onSelectText()
            } label: {
                Label("选择", systemImage: "crop")
            }
        }

        if let onDelete {
            Button(role: .destructive) {
                onDelete()
            } label: {
                Label("删除", systemImage: "trash")
            }
        }
    }
    #endif

    #if os(macOS)
    private var macHoverActionBar: some View {
        HStack(spacing: 4) {
            if let onCopy, !message.content.isEmpty {
                MacHoverIconButton(
                    systemImage: didJustCopy ? "checkmark" : "doc.on.doc",
                    helpText: "复制",
                    tint: didJustCopy ? NomiTheme.accent : NomiTheme.inkSecondary
                ) {
                    onCopy()
                    didJustCopy = true
                    Task {
                        try? await Task.sleep(nanoseconds: 1_400_000_000)
                        didJustCopy = false
                    }
                }
            }

            if let onReply {
                MacHoverIconButton(
                    systemImage: "arrowshape.turn.up.left",
                    helpText: "回复"
                ) {
                    onReply()
                }
            }

            if let onDelete {
                MacHoverIconButton(
                    systemImage: "trash",
                    helpText: "删除",
                    hoverTint: .red
                ) {
                    onDelete()
                }
            }
        }
        .frame(height: 24)
    }
    #endif

    private func actionCard(_ action: NomiClientAction) -> some View {
        let isDone = executedActionIDs.contains(action.id)
        let isCalendar = action.action == "create_calendar_event"
        let isSavePhoto = action.action == "save_photo"

        return HStack(spacing: 12) {
            if isSavePhoto {
                Image("LogoApplePhotos")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 28, height: 28)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.5)
                    )
            } else {
                Image(systemName: isCalendar ? "calendar.badge.plus" : "checklist")
                    .font(.title3)
                    .foregroundStyle(NomiTheme.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(action.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
                let subtitleParts = [
                    action.startAt?.trimmingCharacters(in: .whitespacesAndNewlines),
                    action.calendarName?.trimmingCharacters(in: .whitespacesAndNewlines),
                ].compactMap { $0 }.filter { !$0.isEmpty }
                if !subtitleParts.isEmpty {
                    Text(subtitleParts.joined(separator: " · "))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                } else if isSavePhoto, let notes = action.notes, !notes.isEmpty {
                    Text(notes)
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineLimit(1)
                }
            }

            Spacer()

            if isSavePhoto && !state.isPhotosSupportedOnDevice {
                Text("仅支持 iPhone")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(NomiTheme.hairline.opacity(0.65), in: Capsule())
            } else {
                Button {
                    onExecuteAction(action)
                } label: {
                    Text(isDone ? (isSavePhoto ? "已保存" : "已写入") : (isSavePhoto ? "保存到相册" : "添加到系统"))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            isDone ? NomiTheme.hairline : NomiTheme.accent,
                            in: Capsule()
                        )
                        .foregroundStyle(isDone ? NomiTheme.inkSecondary : Color.white)
                }
                .buttonStyle(.plain)
                .disabled(isDone)
            }
        }
        .padding(12)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
    }

    private func artifactCard(_ artifact: GeneratedArtifact) -> some View {
        let isDownloading = downloadingArtifactID == artifact.id
        let lower = artifact.filename.lowercased()
        let iconName: String
        if lower.hasSuffix(".pdf") {
            iconName = "doc.richtext"
        } else if lower.hasSuffix(".xlsx") || lower.hasSuffix(".csv") {
            iconName = "tablecells"
        } else {
            iconName = "doc.text"
        }

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(NomiTheme.accentSoft)
                    .frame(width: 38, height: 38)
                Image(systemName: iconName)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(NomiTheme.accent)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(artifact.filename)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if artifact.sizeBytes > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: Int64(artifact.sizeBytes), countStyle: .file))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                    if !artifact.skillSlug.isEmpty {
                        Text("由 /\(artifact.skillSlug) 生成")
                            .font(.caption2)
                            .foregroundStyle(NomiTheme.inkSecondary)
                    }
                }
            }

            Spacer()

            Button {
                onOpenArtifact?(artifact)
            } label: {
                Group {
                    if isDownloading {
                        ProgressView().controlSize(.mini)
                            .frame(width: 48, height: 22)
                    } else {
                        Text("预览")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(NomiTheme.accent, in: Capsule())
                            .foregroundStyle(Color.white)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isDownloading || onOpenArtifact == nil)
        }
        .padding(12)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
    }
}

#if os(macOS)
private struct MacHoverIconButton: View {
    let systemImage: String
    let helpText: String
    var tint: Color = NomiTheme.inkSecondary
    var hoverTint: Color = NomiTheme.inkPrimary
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isHovering ? hoverTint : tint)
                .frame(width: 26, height: 24)
                .background(
                    isHovering ? NomiTheme.surface : Color.clear,
                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .help(helpText)
        .onHover { hovering in
            isHovering = hovering
        }
    }
}
#endif

// MARK: - Photos Local Search Card (iPhone-only execution)

private struct PhotosSearchActionCardView: View {
    let action: NomiClientAction
    @Bindable var state: NomiAppState

    @State private var assets: [LocalPhotoAssetSummary] = []
    @State private var isLoading: Bool = false
    @State private var needsPermission: Bool = false
    @State private var errorMessage: String?
    @State private var previewAsset: LocalPhotoAssetSummary?

    private let columns = [
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
        GridItem(.flexible(), spacing: 6),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image("LogoApplePhotos")
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.5)
                    )

                Text(action.title.isEmpty ? "Photos 检索结果" : action.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .lineLimit(1)

                Spacer()

                #if os(iOS)
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                } else if !assets.isEmpty {
                    Text("\(assets.count) 项")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(NomiTheme.inkSecondary)
                }
                #else
                Text("仅支持 iPhone")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(NomiTheme.hairline.opacity(0.65), in: Capsule())
                #endif
            }

            #if os(iOS)
            if needsPermission {
                HStack(spacing: 10) {
                    Text("需要授权 Photos 后才能在 iPhone 本地检索")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.inkSecondary)
                    Spacer()
                    Button {
                        Task {
                            if await state.connectAndSyncPhotos() {
                                await loadAssets()
                            }
                        }
                    } label: {
                        Text("连接 Photos")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(NomiTheme.canvas)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            } else if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
            } else if !isLoading && assets.isEmpty {
                Text("未找到符合条件的照片或视频")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
            } else if !assets.isEmpty {
                LazyVGrid(columns: columns, spacing: 6) {
                    ForEach(assets) { asset in
                        Button {
                            previewAsset = asset
                        } label: {
                            LocalPhotoThumbnailTile(asset: asset, state: state)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            #else
            Text("需在已授权的 iPhone 上查看本地照片")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
            #endif
        }
        .padding(12)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
        #if os(iOS)
        .task(id: action.id) {
            await loadAssets()
        }
        .sheet(item: $previewAsset) { asset in
            LocalPhotoPreviewSheet(asset: asset, state: state)
                .presentationDetents([.large])
                .presentationDragIndicator(.visible)
        }
        #endif
    }

    #if os(iOS)
    private func loadAssets() async {
        guard !isLoading else { return }
        isLoading = true
        needsPermission = false
        errorMessage = nil
        defer { isLoading = false }

        do {
            assets = try await state.searchLocalPhotos(action: action)
        } catch PhotoLibraryServiceError.permissionDenied {
            needsPermission = true
            assets = []
        } catch {
            errorMessage = error.localizedDescription
            assets = []
        }
    }
    #endif
}

#if os(iOS)
private struct LocalPhotoThumbnailTile: View {
    let asset: LocalPhotoAssetSummary
    @Bindable var state: NomiAppState
    @State private var imageData: Data?

    var body: some View {
        ZStack {
            Rectangle()
                .fill(NomiTheme.surface)

            if let imageData, let uiImage = UIImage(data: imageData) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: asset.mediaType == .video ? "video" : "photo")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary.opacity(0.6))
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topTrailing) {
            if asset.isFavorite {
                Image(systemName: "heart.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.45), radius: 2, y: 1)
                    .padding(6)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if asset.mediaType == .video {
                Text(formatDuration(asset.duration))
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: Capsule())
                    .padding(5)
            }
        }
        .task(id: asset.id) {
            if imageData == nil {
                imageData = await state.loadLocalPhotoThumbnail(
                    localIdentifier: asset.id,
                    size: CGSize(width: 140, height: 140)
                )
            }
        }
    }

    private func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}

private struct LocalPhotoPreviewSheet: View {
    let asset: LocalPhotoAssetSummary
    @Bindable var state: NomiAppState
    @Environment(\.dismiss) private var dismiss
    @State private var previewData: Data?
    @State private var isAttaching: Bool = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color.black.opacity(0.03)
                    if let previewData, let uiImage = UIImage(data: previewData) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .padding(12)
                    } else {
                        ProgressView()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(NomiTheme.canvas)
            .navigationTitle(dateLabel)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 8) {
                    if asset.mediaType == .image {
                        Button {
                            guard !isAttaching else { return }
                            isAttaching = true
                            Task {
                                await state.attachLocalPhotoToStream(
                                    localIdentifier: asset.id,
                                    suggestedPrompt: "帮我看看这张照片"
                                )
                                isAttaching = false
                                dismiss()
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if isAttaching {
                                    ProgressView()
                                        .controlSize(.small)
                                        .tint(NomiTheme.canvas)
                                } else {
                                    Image(systemName: "sparkles")
                                }
                                Text(isAttaching ? "正在准备照片..." : "发给 Nomi 看图")
                                    .font(.headline)
                            }
                            .foregroundStyle(NomiTheme.canvas)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(NomiTheme.inkPrimary, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isAttaching)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 16)
                .background(NomiTheme.canvas)
            }
            .task(id: asset.id) {
                previewData = await state.loadLocalPhotoPreview(localIdentifier: asset.id)
            }
        }
    }

    private var dateLabel: String {
        guard let date = asset.creationDate else { return "照片预览" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }
}
#endif

private struct StreamMessageImageAttachmentView: View {
    let attachment: MessageAttachmentSummary
    let state: NomiAppState
    let isCompactGrid: Bool
    let onPreview: (Data) -> Void

    @State private var imageData: Data?
    @State private var didFinishLoading = false

    var body: some View {
        Group {
            if let data = imageData ?? state.cachedAttachmentImageData(attachmentID: attachment.id),
               let platformImage = makePlatformImage(from: data) {
                Button {
                    onPreview(data)
                } label: {
                    Group {
                        if isCompactGrid {
                            platformImage
                                .resizable()
                                .scaledToFill()
                                .frame(width: 104, height: 104)
                                .clipped()
                        } else {
                            platformImage
                                .resizable()
                                .scaledToFit()
                                .frame(maxWidth: 220, maxHeight: 220)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(attachment.filename)
            } else if didFinishLoading || state.isAttachmentImageKnownMissing(attachmentID: attachment.id) {
                HStack(spacing: 6) {
                    Image(systemName: "photo")
                        .font(.caption)
                        .foregroundStyle(NomiTheme.accent)
                    Text(attachment.filename)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    NomiTheme.elevated,
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(NomiTheme.hairline, lineWidth: 0.75)
                )
            } else {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(NomiTheme.elevated)
                    .frame(width: isCompactGrid ? 104 : 160, height: isCompactGrid ? 104 : 120)
                    .overlay(ProgressView().controlSize(.small))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.75)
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
}
