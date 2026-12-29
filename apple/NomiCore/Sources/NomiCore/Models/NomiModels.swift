import Foundation

public enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
    case system
    case briefing
}

public struct NomiClientAction: Codable, Sendable, Equatable, Identifiable {
    public var id: String {
        "\(action)-\(title)-\(startAt ?? "")-\(endAt ?? "")-\(album ?? "")-\(mediaType ?? "")"
    }
    public let action: String
    public let title: String
    public let startAt: String?
    public let endAt: String?
    public let isAllDay: Bool?
    public let calendarName: String?
    public let notes: String?
    public let album: String?
    public let mediaType: String?
    public let favoritesOnly: Bool?
    public let screenshotsOnly: Bool?
    public let limit: Int?

    enum CodingKeys: String, CodingKey {
        case action
        case title
        case startAt = "start_at"
        case endAt = "end_at"
        case isAllDay = "is_all_day"
        case calendarName = "calendar_name"
        case notes
        case album
        case mediaType = "media_type"
        case favoritesOnly = "favorites_only"
        case screenshotsOnly = "screenshots_only"
        case limit
    }

    public init(
        action: String,
        title: String,
        startAt: String? = nil,
        endAt: String? = nil,
        isAllDay: Bool? = nil,
        calendarName: String? = nil,
        notes: String? = nil,
        album: String? = nil,
        mediaType: String? = nil,
        favoritesOnly: Bool? = nil,
        screenshotsOnly: Bool? = nil,
        limit: Int? = nil
    ) {
        self.action = action
        self.title = title
        self.startAt = startAt
        self.endAt = endAt
        self.isAllDay = isAllDay
        self.calendarName = calendarName
        self.notes = notes
        self.album = album
        self.mediaType = mediaType
        self.favoritesOnly = favoritesOnly
        self.screenshotsOnly = screenshotsOnly
        self.limit = limit
    }
}

public enum AttachmentKind: String, Codable, Sendable {
    case image
    case file
}

public struct StreamAttachmentInput: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let kind: AttachmentKind
    public let filename: String
    public let mimeType: String
    public let dataBase64: String
    public let textContent: String?
    public let sizeBytes: Int
    public let previewData: Data?

    enum CodingKeys: String, CodingKey {
        case kind
        case filename
        case mimeType = "mime_type"
        case dataBase64 = "data_base64"
        case textContent = "text_content"
        case sizeBytes = "size_bytes"
    }

    public init(
        id: String = UUID().uuidString,
        kind: AttachmentKind,
        filename: String,
        mimeType: String,
        dataBase64: String = "",
        textContent: String? = nil,
        sizeBytes: Int = 0,
        previewData: Data? = nil
    ) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.dataBase64 = dataBase64
        self.textContent = textContent
        self.sizeBytes = sizeBytes
        self.previewData = previewData
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = UUID().uuidString
        self.kind = try container.decode(AttachmentKind.self, forKey: .kind)
        self.filename = try container.decode(String.self, forKey: .filename)
        self.mimeType = try container.decode(String.self, forKey: .mimeType)
        self.dataBase64 = try container.decodeIfPresent(String.self, forKey: .dataBase64) ?? ""
        self.textContent = try container.decodeIfPresent(String.self, forKey: .textContent)
        self.sizeBytes = try container.decodeIfPresent(Int.self, forKey: .sizeBytes) ?? 0
        self.previewData = nil
    }

    public var summary: MessageAttachmentSummary {
        MessageAttachmentSummary(
            id: id,
            kind: kind,
            filename: filename,
            mimeType: mimeType,
            sizeBytes: sizeBytes
        )
    }
}

public struct MessageAttachmentSummary: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let kind: AttachmentKind
    public let filename: String
    public let mimeType: String
    public let sizeBytes: Int

    enum CodingKeys: String, CodingKey {
        case id
        case kind
        case filename
        case mimeType = "mime_type"
        case sizeBytes = "size_bytes"
    }

    public init(
        id: String = UUID().uuidString,
        kind: AttachmentKind,
        filename: String,
        mimeType: String,
        sizeBytes: Int = 0
    ) {
        self.id = id
        self.kind = kind
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
    }
}

public struct WritableSystemCalendar: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    public let sourceTitle: String
    public let isSystemDefault: Bool

    public init(
        id: String,
        title: String,
        sourceTitle: String,
        isSystemDefault: Bool = false
    ) {
        self.id = id
        self.title = title
        self.sourceTitle = sourceTitle
        self.isSystemDefault = isSystemDefault
    }
}

public struct UsedSkillSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { slug }
    public let slug: String
    public let displayName: String
    public let description: String
    public let triggerMode: String

    enum CodingKeys: String, CodingKey {
        case slug
        case displayName = "display_name"
        case description
        case triggerMode = "trigger_mode"
    }

    public init(
        slug: String,
        displayName: String,
        description: String = "",
        triggerMode: String = "auto"
    ) {
        self.slug = slug
        self.displayName = displayName
        self.description = description
        self.triggerMode = triggerMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.slug = try c.decode(String.self, forKey: .slug)
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? slug
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.triggerMode = try c.decodeIfPresent(String.self, forKey: .triggerMode) ?? "auto"
    }
}

public struct GeneratedArtifact: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let skillSlug: String
    public let filename: String
    public let mimeType: String
    public let sizeBytes: Int
    public let createdAt: Date?

    enum CodingKeys: String, CodingKey {
        case id
        case skillSlug = "skill_slug"
        case filename
        case mimeType = "mime_type"
        case sizeBytes = "size_bytes"
        case createdAt = "created_at"
    }

    public init(
        id: String,
        skillSlug: String = "",
        filename: String,
        mimeType: String,
        sizeBytes: Int = 0,
        createdAt: Date? = nil
    ) {
        self.id = id
        self.skillSlug = skillSlug
        self.filename = filename
        self.mimeType = mimeType
        self.sizeBytes = sizeBytes
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.skillSlug = try c.decodeIfPresent(String.self, forKey: .skillSlug) ?? ""
        self.filename = try c.decode(String.self, forKey: .filename)
        self.mimeType = try c.decodeIfPresent(String.self, forKey: .mimeType) ?? "application/octet-stream"
        self.sizeBytes = try c.decodeIfPresent(Int.self, forKey: .sizeBytes) ?? 0
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
    }
}

public struct ReplyToSummary: Codable, Sendable, Equatable {
    public let id: String
    public let role: MessageRole
    public let content: String

    public init(id: String, role: MessageRole, content: String) {
        self.id = id
        self.role = role
        self.content = content
    }
}

public struct MessageMetadata: Codable, Sendable, Equatable {
    public var clientActions: [NomiClientAction]?
    public var memoryIDs: [String]?
    public var attachments: [MessageAttachmentSummary]?
    public var usedSkills: [UsedSkillSummary]?
    public var artifacts: [GeneratedArtifact]?
    public var musicTracks: [MusicTrackCard]?
    public var vodItems: [VodMediaCard]?
    public var replyTo: ReplyToSummary?

    enum CodingKeys: String, CodingKey {
        case clientActions = "client_actions"
        case memoryIDs = "memory_ids"
        case attachments
        case usedSkills = "used_skills"
        case artifacts
        case musicTracks = "music_tracks"
        case vodItems = "vod_items"
        case replyTo = "reply_to"
    }

    public init(
        clientActions: [NomiClientAction]? = nil,
        memoryIDs: [String]? = nil,
        attachments: [MessageAttachmentSummary]? = nil,
        usedSkills: [UsedSkillSummary]? = nil,
        artifacts: [GeneratedArtifact]? = nil,
        musicTracks: [MusicTrackCard]? = nil,
        vodItems: [VodMediaCard]? = nil,
        replyTo: ReplyToSummary? = nil
    ) {
        self.clientActions = clientActions
        self.memoryIDs = memoryIDs
        self.attachments = attachments
        self.usedSkills = usedSkills
        self.artifacts = artifacts
        self.musicTracks = musicTracks
        self.vodItems = vodItems
        self.replyTo = replyTo
    }
}

public struct StreamMessage: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let role: MessageRole
    public var content: String
    public var metadata: MessageMetadata
    public let createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case role
        case content
        case metadata
        case createdAt = "created_at"
    }

    public init(
        id: String = UUID().uuidString,
        role: MessageRole,
        content: String,
        metadata: MessageMetadata = MessageMetadata(),
        createdAt: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.metadata = metadata
        self.createdAt = createdAt
    }
}

public enum MemoryCategory: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case work
    case life
    case preference
    case interest
    case health
    case person
    case project
    case fact

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .work: return "工作"
        case .life: return "生活"
        case .preference: return "偏好"
        case .interest: return "兴趣"
        case .health: return "健康"
        case .person: return "人物"
        case .project: return "项目"
        case .fact: return "事实"
        }
    }

    public var iconName: String {
        switch self {
        case .work: return "briefcase.fill"
        case .life: return "house.fill"
        case .preference: return "slider.horizontal.3"
        case .interest: return "sparkles"
        case .health: return "heart.fill"
        case .person: return "person.2.fill"
        case .project: return "folder.fill"
        case .fact: return "doc.text.fill"
        }
    }
}

public struct MemoryFolder: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public var name: String
    public var icon: String
    public var itemCount: Int
    public let createdAt: Date
    public var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case icon
        case itemCount = "item_count"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String,
        name: String,
        icon: String = "folder",
        itemCount: Int = 0,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.icon = icon
        self.itemCount = itemCount
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public enum MemoryKind: String, Codable, Sendable, Equatable, Hashable {
    case profile
    case sourceDoc = "source_doc"
    case note
}

public struct MemoryItem: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public var category: MemoryCategory
    public var folderID: String?
    public var folderName: String?
    public var title: String
    public var content: String
    public var importance: Int
    public let sourceMessageID: String?
    public var memoryKind: MemoryKind
    public var docSlug: String?
    public var sourceTags: [String]
    public var lastSynthesizedAt: Date?
    public let createdAt: Date
    public var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case category
        case folderID = "folder_id"
        case folderName = "folder_name"
        case title
        case content
        case importance
        case sourceMessageID = "source_message_id"
        case memoryKind = "memory_kind"
        case docSlug = "doc_slug"
        case sourceTags = "source_tags"
        case lastSynthesizedAt = "last_synthesized_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(
        id: String,
        category: MemoryCategory,
        folderID: String? = nil,
        folderName: String? = nil,
        title: String = "",
        content: String,
        importance: Int = 3,
        sourceMessageID: String? = nil,
        memoryKind: MemoryKind = .note,
        docSlug: String? = nil,
        sourceTags: [String] = [],
        lastSynthesizedAt: Date? = nil,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.category = category
        self.folderID = folderID
        self.folderName = folderName
        self.title = title
        self.content = content
        self.importance = importance
        self.sourceMessageID = sourceMessageID
        self.memoryKind = memoryKind
        self.docSlug = docSlug
        self.sourceTags = sourceTags
        self.lastSynthesizedAt = lastSynthesizedAt
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        let rawCategory = try container.decodeIfPresent(String.self, forKey: .category) ?? "fact"
        self.category = MemoryCategory(rawValue: rawCategory) ?? .fact
        self.folderID = try container.decodeIfPresent(String.self, forKey: .folderID)
        self.folderName = try container.decodeIfPresent(String.self, forKey: .folderName)
        self.title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        self.content = try container.decode(String.self, forKey: .content)
        self.importance = try container.decodeIfPresent(Int.self, forKey: .importance) ?? 3
        self.sourceMessageID = try container.decodeIfPresent(String.self, forKey: .sourceMessageID)
        let rawKind = try container.decodeIfPresent(String.self, forKey: .memoryKind) ?? "note"
        self.memoryKind = MemoryKind(rawValue: rawKind) ?? .note
        self.docSlug = try container.decodeIfPresent(String.self, forKey: .docSlug)
        self.sourceTags = try container.decodeIfPresent([String].self, forKey: .sourceTags) ?? []
        self.lastSynthesizedAt = try container.decodeIfPresent(Date.self, forKey: .lastSynthesizedAt)
        self.createdAt = try container.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    }

    public var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            return trimmed
        }
        let firstLine = content
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "#>*-\t ")) }
            .first(where: { !$0.isEmpty }) ?? content
        if firstLine.count <= 28 {
            return firstLine.isEmpty ? "未命名记忆" : firstLine
        }
        return String(firstLine.prefix(28)) + "…"
    }

    public var bucketDisplayName: String {
        if let folderName, !folderName.isEmpty {
            return folderName
        }
        return category.displayName
    }
}

public enum BriefingPeriod: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case morning
    case evening

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .morning: return "早间简报"
        case .evening: return "晚间简报"
        }
    }

    public var shortName: String {
        switch self {
        case .morning: return "晨报"
        case .evening: return "晚报"
        }
    }

    public var iconName: String {
        switch self {
        case .morning: return "sun.horizon.fill"
        case .evening: return "moon.stars.fill"
        }
    }
}

public enum BriefingCardBlockTone: String, Codable, Sendable, Hashable {
    case warning
    case neutral
    case action
    case highlight
    case info

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "neutral"
        self = BriefingCardBlockTone(rawValue: raw) ?? .neutral
    }
}

public enum BriefingCardAccent: String, Codable, Sendable, Hashable {
    case teal
    case blue
    case amber
    case coral
    case indigo
    case green

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "teal"
        self = BriefingCardAccent(rawValue: raw) ?? .teal
    }
}

public enum BriefingCardActionType: String, Codable, Sendable, Hashable {
    case none
    case askNomi = "ask_nomi"
    case syncCalendar = "sync_calendar"
    case openMemories = "open_memories"
    case openHealth = "open_health"
    case openSettings = "open_settings"

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? "none"
        self = BriefingCardActionType(rawValue: raw) ?? .none
    }
}

public struct BriefingCardBlock: Codable, Sendable, Identifiable, Equatable, Hashable {
    public var id: String { "\(tone.rawValue)-\(label)-\(content.prefix(24))" }
    public let tone: BriefingCardBlockTone
    public let icon: String
    public let label: String
    public let content: String

    enum CodingKeys: String, CodingKey {
        case tone
        case icon
        case label
        case content
    }

    public init(
        tone: BriefingCardBlockTone = .neutral,
        icon: String = "info.circle",
        label: String = "",
        content: String = ""
    ) {
        self.tone = tone
        self.icon = icon
        self.label = label
        self.content = content
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.tone = try c.decodeIfPresent(BriefingCardBlockTone.self, forKey: .tone) ?? .neutral
        self.icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "info.circle"
        self.label = try c.decodeIfPresent(String.self, forKey: .label) ?? ""
        self.content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
    }
}

public struct BriefingCard: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let category: String
    public let badge: String
    public let icon: String
    public let accent: BriefingCardAccent
    public let title: String
    public let summary: String
    public let blocks: [BriefingCardBlock]
    public let primaryActionLabel: String
    public let primaryActionType: BriefingCardActionType
    public let primaryActionPrompt: String
    public let askPrompt: String

    enum CodingKeys: String, CodingKey {
        case id
        case category
        case badge
        case icon
        case accent
        case title
        case summary
        case blocks
        case primaryActionLabel = "primary_action_label"
        case primaryActionType = "primary_action_type"
        case primaryActionPrompt = "primary_action_prompt"
        case askPrompt = "ask_prompt"
    }

    public init(
        id: String,
        category: String = "",
        badge: String = "",
        icon: String = "sparkles",
        accent: BriefingCardAccent = .teal,
        title: String,
        summary: String = "",
        blocks: [BriefingCardBlock] = [],
        primaryActionLabel: String = "",
        primaryActionType: BriefingCardActionType = .none,
        primaryActionPrompt: String = "",
        askPrompt: String = ""
    ) {
        self.id = id
        self.category = category
        self.badge = badge
        self.icon = icon
        self.accent = accent
        self.title = title
        self.summary = summary
        self.blocks = blocks
        self.primaryActionLabel = primaryActionLabel
        self.primaryActionType = primaryActionType
        self.primaryActionPrompt = primaryActionPrompt
        self.askPrompt = askPrompt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        self.category = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        self.badge = try c.decodeIfPresent(String.self, forKey: .badge) ?? ""
        self.icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "sparkles"
        self.accent = try c.decodeIfPresent(BriefingCardAccent.self, forKey: .accent) ?? .teal
        self.title = try c.decode(String.self, forKey: .title)
        self.summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        self.blocks = try c.decodeIfPresent([BriefingCardBlock].self, forKey: .blocks) ?? []
        self.primaryActionLabel = try c.decodeIfPresent(String.self, forKey: .primaryActionLabel) ?? ""
        self.primaryActionType = try c.decodeIfPresent(BriefingCardActionType.self, forKey: .primaryActionType) ?? .none
        self.primaryActionPrompt = try c.decodeIfPresent(String.self, forKey: .primaryActionPrompt) ?? ""
        self.askPrompt = try c.decodeIfPresent(String.self, forKey: .askPrompt) ?? ""
    }
}

public struct Briefing: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let briefingDate: String
    public let period: BriefingPeriod
    public let title: String
    public let summaryMarkdown: String
    public let highlights: [String]
    public let cards: [BriefingCard]
    public var isRead: Bool
    public let generatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case briefingDate = "briefing_date"
        case period
        case title
        case summaryMarkdown = "summary_markdown"
        case highlights
        case cards
        case isRead = "is_read"
        case generatedAt = "generated_at"
    }

    public init(
        id: String,
        briefingDate: String,
        period: BriefingPeriod = .morning,
        title: String,
        summaryMarkdown: String,
        highlights: [String] = [],
        cards: [BriefingCard] = [],
        isRead: Bool = false,
        generatedAt: Date = Date()
    ) {
        self.id = id
        self.briefingDate = briefingDate
        self.period = period
        self.title = title
        self.summaryMarkdown = summaryMarkdown
        self.highlights = highlights
        self.cards = cards
        self.isRead = isRead
        self.generatedAt = generatedAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.briefingDate = try c.decode(String.self, forKey: .briefingDate)
        let rawPeriod = try c.decodeIfPresent(String.self, forKey: .period) ?? "morning"
        self.period = BriefingPeriod(rawValue: rawPeriod) ?? .morning
        self.title = try c.decode(String.self, forKey: .title)
        self.summaryMarkdown = try c.decode(String.self, forKey: .summaryMarkdown)
        self.highlights = try c.decodeIfPresent([String].self, forKey: .highlights) ?? []
        self.cards = try c.decodeIfPresent([BriefingCard].self, forKey: .cards) ?? []
        self.isRead = try c.decodeIfPresent(Bool.self, forKey: .isRead) ?? false
        self.generatedAt = try c.decode(Date.self, forKey: .generatedAt)
    }
}

public struct DayBriefings: Codable, Sendable, Equatable {
    public let date: String
    public var morning: Briefing?
    public var evening: Briefing?

    public init(date: String = "", morning: Briefing? = nil, evening: Briefing? = nil) {
        self.date = date
        self.morning = morning
        self.evening = evening
    }
}

public struct SyncedEventPayload: Codable, Sendable, Equatable, Identifiable {
    public var id: String { externalID }
    public let externalID: String
    public let kind: String // "calendar" or "reminder"
    public let title: String
    public let notes: String
    public let location: String
    public let startAt: Date?
    public let endAt: Date?
    public let isAllDay: Bool
    public let isCompleted: Bool
    public let calendarName: String

    enum CodingKeys: String, CodingKey {
        case externalID = "external_id"
        case kind
        case title
        case notes
        case location
        case startAt = "start_at"
        case endAt = "end_at"
        case isAllDay = "is_all_day"
        case isCompleted = "is_completed"
        case calendarName = "calendar_name"
    }

    public init(
        externalID: String,
        kind: String,
        title: String,
        notes: String = "",
        location: String = "",
        startAt: Date? = nil,
        endAt: Date? = nil,
        isAllDay: Bool = false,
        isCompleted: Bool = false,
        calendarName: String = ""
    ) {
        self.externalID = externalID
        self.kind = kind
        self.title = title
        self.notes = notes
        self.location = location
        self.startAt = startAt
        self.endAt = endAt
        self.isAllDay = isAllDay
        self.isCompleted = isCompleted
        self.calendarName = calendarName
    }
}

public struct CalendarSyncResult: Codable, Sendable, Equatable {
    public let syncedCount: Int
    public let totalActive: Int
    public let createdCount: Int
    public let updatedCount: Int
    public let deletedCount: Int
    public let changedCount: Int
    public let calendarChangedCount: Int
    public let reminderChangedCount: Int

    enum CodingKeys: String, CodingKey {
        case syncedCount = "synced_count"
        case totalActive = "total_active"
        case createdCount = "created_count"
        case updatedCount = "updated_count"
        case deletedCount = "deleted_count"
        case changedCount = "changed_count"
        case calendarChangedCount = "calendar_changed_count"
        case reminderChangedCount = "reminder_changed_count"
    }

    public init(
        syncedCount: Int = 0,
        totalActive: Int = 0,
        createdCount: Int = 0,
        updatedCount: Int = 0,
        deletedCount: Int = 0,
        changedCount: Int? = nil,
        calendarChangedCount: Int = 0,
        reminderChangedCount: Int = 0
    ) {
        self.syncedCount = syncedCount
        self.totalActive = totalActive
        self.createdCount = createdCount
        self.updatedCount = updatedCount
        self.deletedCount = deletedCount
        self.changedCount = changedCount ?? (createdCount + updatedCount + deletedCount)
        self.calendarChangedCount = calendarChangedCount
        self.reminderChangedCount = reminderChangedCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        syncedCount = try c.decodeIfPresent(Int.self, forKey: .syncedCount) ?? 0
        totalActive = try c.decodeIfPresent(Int.self, forKey: .totalActive) ?? 0
        createdCount = try c.decodeIfPresent(Int.self, forKey: .createdCount) ?? 0
        updatedCount = try c.decodeIfPresent(Int.self, forKey: .updatedCount) ?? 0
        deletedCount = try c.decodeIfPresent(Int.self, forKey: .deletedCount) ?? 0
        let fallbackChanged = createdCount + updatedCount + deletedCount
        changedCount = try c.decodeIfPresent(Int.self, forKey: .changedCount) ?? fallbackChanged
        calendarChangedCount = try c.decodeIfPresent(Int.self, forKey: .calendarChangedCount) ?? 0
        reminderChangedCount = try c.decodeIfPresent(Int.self, forKey: .reminderChangedCount) ?? 0
    }
}

public struct CalendarListMetaPayload: Codable, Sendable, Equatable {
    public let title: String
    public let isWritable: Bool
    public let sourceTitle: String
    public let calendarType: String

    enum CodingKeys: String, CodingKey {
        case title
        case isWritable = "is_writable"
        case sourceTitle = "source_title"
        case calendarType = "calendar_type"
    }

    public init(title: String, isWritable: Bool, sourceTitle: String = "", calendarType: String = "") {
        self.title = title
        self.isWritable = isWritable
        self.sourceTitle = sourceTitle
        self.calendarType = calendarType
    }
}

public struct ReminderListMetaPayload: Codable, Sendable, Equatable {
    public let title: String
    public let incompleteCount: Int
    public let completedCount: Int

    enum CodingKeys: String, CodingKey {
        case title
        case incompleteCount = "incomplete_count"
        case completedCount = "completed_count"
    }

    public init(title: String, incompleteCount: Int = 0, completedCount: Int = 0) {
        self.title = title
        self.incompleteCount = incompleteCount
        self.completedCount = completedCount
    }
}

public struct CompletedReminderSamplePayload: Codable, Sendable, Equatable {
    public let title: String
    public let listName: String
    public let completedAt: Date?
    public let createdAt: Date?
    public let notes: String

    enum CodingKeys: String, CodingKey {
        case title
        case listName = "list_name"
        case completedAt = "completed_at"
        case createdAt = "created_at"
        case notes
    }

    public init(title: String, listName: String, completedAt: Date? = nil, createdAt: Date? = nil, notes: String = "") {
        self.title = title
        self.listName = listName
        self.completedAt = completedAt
        self.createdAt = createdAt
        self.notes = notes
    }
}

public struct CalendarStructureMetaPayload: Codable, Sendable, Equatable {
    public let deviceName: String
    public let windowStart: String
    public let windowEnd: String
    public let totalEventsInWindow: Int
    public let eventsWithAttendees: Int
    public let calendarLists: [CalendarListMetaPayload]
    public let reminderLists: [ReminderListMetaPayload]
    public let completedReminders: [CompletedReminderSamplePayload]

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case windowStart = "window_start"
        case windowEnd = "window_end"
        case totalEventsInWindow = "total_events_in_window"
        case eventsWithAttendees = "events_with_attendees"
        case calendarLists = "calendar_lists"
        case reminderLists = "reminder_lists"
        case completedReminders = "completed_reminders"
    }

    public init(
        deviceName: String = "",
        windowStart: String = "",
        windowEnd: String = "",
        totalEventsInWindow: Int = 0,
        eventsWithAttendees: Int = 0,
        calendarLists: [CalendarListMetaPayload] = [],
        reminderLists: [ReminderListMetaPayload] = [],
        completedReminders: [CompletedReminderSamplePayload] = []
    ) {
        self.deviceName = deviceName
        self.windowStart = windowStart
        self.windowEnd = windowEnd
        self.totalEventsInWindow = totalEventsInWindow
        self.eventsWithAttendees = eventsWithAttendees
        self.calendarLists = calendarLists
        self.reminderLists = reminderLists
        self.completedReminders = completedReminders
    }
}

public struct MemorySynthesisResponse: Codable, Sendable, Equatable {
    public let updatedCount: Int
    public let skippedCount: Int
    public let generatedSlugs: [String]
    public let memories: [MemoryItem]
    public let synthesizedAt: Date

    enum CodingKeys: String, CodingKey {
        case updatedCount = "updated_count"
        case skippedCount = "skipped_count"
        case generatedSlugs = "generated_slugs"
        case memories
        case synthesizedAt = "synthesized_at"
    }
}

public struct MemorySynthesisSourceStatus: Codable, Sendable, Equatable, Identifiable {
    public var id: String { docSlug }
    public let docSlug: String
    public let title: String
    public let hasData: Bool
    public let exists: Bool
    public let lastSynthesizedAt: Date?

    enum CodingKeys: String, CodingKey {
        case docSlug = "doc_slug"
        case title
        case hasData = "has_data"
        case exists
        case lastSynthesizedAt = "last_synthesized_at"
    }
}

public struct MemorySynthesisStatus: Codable, Sendable, Equatable {
    public let isRunning: Bool
    public let lastRunAt: Date?
    public let sources: [MemorySynthesisSourceStatus]

    enum CodingKeys: String, CodingKey {
        case isRunning = "is_running"
        case lastRunAt = "last_run_at"
        case sources
    }

    public init(isRunning: Bool = false, lastRunAt: Date? = nil, sources: [MemorySynthesisSourceStatus] = []) {
        self.isRunning = isRunning
        self.lastRunAt = lastRunAt
        self.sources = sources
    }
}

public struct ModelProvider: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var name: String
    public var providerType: String
    public var baseURL: String
    public var apiKeyMasked: String
    public var hasAPIKey: Bool
    public var chatModel: String
    public var embeddingModel: String
    public var isDefault: Bool

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case providerType = "provider_type"
        case baseURL = "base_url"
        case apiKeyMasked = "api_key_masked"
        case hasAPIKey = "has_api_key"
        case chatModel = "chat_model"
        case embeddingModel = "embedding_model"
        case isDefault = "is_default"
    }
}

public struct ModelProviderDraft: Codable, Sendable {
    public var name: String
    public var providerType: String
    public var baseURL: String
    public var apiKey: String
    public var chatModel: String
    public var embeddingModel: String
    public var isDefault: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case providerType = "provider_type"
        case baseURL = "base_url"
        case apiKey = "api_key"
        case chatModel = "chat_model"
        case embeddingModel = "embedding_model"
        case isDefault = "is_default"
    }

    public init(
        name: String = "OpenAI",
        providerType: String = "openai_compatible",
        baseURL: String = "https://api.openai.com/v1",
        apiKey: String = "",
        chatModel: String = "gpt-4o-mini",
        embeddingModel: String = "",
        isDefault: Bool = true
    ) {
        self.name = name
        self.providerType = providerType
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.chatModel = chatModel
        self.embeddingModel = embeddingModel
        self.isDefault = isDefault
    }
}

public struct UserPreferences: Codable, Sendable, Equatable {
    public var userName: String
    public var timezone: String
    public var briefingHour: Int
    public var briefingMinute: Int
    public var eveningBriefingHour: Int
    public var eveningBriefingMinute: Int
    public var morningBriefingEnabled: Bool
    public var eveningBriefingEnabled: Bool
    public var briefingPreferencesPrompt: String
    public var pushWebhookURL: String

    enum CodingKeys: String, CodingKey {
        case userName = "user_name"
        case timezone
        case briefingHour = "briefing_hour"
        case briefingMinute = "briefing_minute"
        case eveningBriefingHour = "evening_briefing_hour"
        case eveningBriefingMinute = "evening_briefing_minute"
        case morningBriefingEnabled = "morning_briefing_enabled"
        case eveningBriefingEnabled = "evening_briefing_enabled"
        case briefingPreferencesPrompt = "briefing_preferences_prompt"
        case pushWebhookURL = "push_webhook_url"
    }

    public init(
        userName: String = "朋友",
        timezone: String = TimeZone.current.identifier,
        briefingHour: Int = 8,
        briefingMinute: Int = 0,
        eveningBriefingHour: Int = 21,
        eveningBriefingMinute: Int = 0,
        morningBriefingEnabled: Bool = true,
        eveningBriefingEnabled: Bool = true,
        briefingPreferencesPrompt: String = "",
        pushWebhookURL: String = ""
    ) {
        self.userName = userName
        self.timezone = timezone
        self.briefingHour = briefingHour
        self.briefingMinute = briefingMinute
        self.eveningBriefingHour = eveningBriefingHour
        self.eveningBriefingMinute = eveningBriefingMinute
        self.morningBriefingEnabled = morningBriefingEnabled
        self.eveningBriefingEnabled = eveningBriefingEnabled
        self.briefingPreferencesPrompt = briefingPreferencesPrompt
        self.pushWebhookURL = pushWebhookURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.userName = try c.decodeIfPresent(String.self, forKey: .userName) ?? "朋友"
        self.timezone = try c.decodeIfPresent(String.self, forKey: .timezone) ?? TimeZone.current.identifier
        self.briefingHour = try c.decodeIfPresent(Int.self, forKey: .briefingHour) ?? 8
        self.briefingMinute = try c.decodeIfPresent(Int.self, forKey: .briefingMinute) ?? 0
        self.eveningBriefingHour = try c.decodeIfPresent(Int.self, forKey: .eveningBriefingHour) ?? 21
        self.eveningBriefingMinute = try c.decodeIfPresent(Int.self, forKey: .eveningBriefingMinute) ?? 0
        self.morningBriefingEnabled = try c.decodeIfPresent(Bool.self, forKey: .morningBriefingEnabled) ?? true
        self.eveningBriefingEnabled = try c.decodeIfPresent(Bool.self, forKey: .eveningBriefingEnabled) ?? true
        self.briefingPreferencesPrompt = try c.decodeIfPresent(String.self, forKey: .briefingPreferencesPrompt) ?? ""
        self.pushWebhookURL = try c.decodeIfPresent(String.self, forKey: .pushWebhookURL) ?? ""
    }

    public var morningScheduleText: String {
        String(format: "%d:%02d", briefingHour, briefingMinute)
    }

    public var eveningScheduleText: String {
        String(format: "%d:%02d", eveningBriefingHour, eveningBriefingMinute)
    }
}

public struct HealthStatus: Codable, Sendable {
    public let status: String
    public let version: String
    public let serverTime: Date

    enum CodingKeys: String, CodingKey {
        case status
        case version
        case serverTime = "server_time"
    }
}

public struct EmailAccount: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var name: String
    public var emailAddress: String
    public var imapHost: String
    public var imapPort: Int
    public var username: String
    public var hasPassword: Bool
    public var useSSL: Bool
    public var folder: String
    public var isEnabled: Bool
    public var lastSyncedAt: Date?
    public var lastError: String

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case emailAddress = "email_address"
        case imapHost = "imap_host"
        case imapPort = "imap_port"
        case username
        case hasPassword = "has_password"
        case useSSL = "use_ssl"
        case folder
        case isEnabled = "is_enabled"
        case lastSyncedAt = "last_synced_at"
        case lastError = "last_error"
    }
}

public struct EmailAccountDraft: Codable, Sendable {
    public var name: String
    public var emailAddress: String
    public var imapHost: String
    public var imapPort: Int
    public var username: String
    public var password: String
    public var useSSL: Bool
    public var folder: String
    public var isEnabled: Bool

    enum CodingKeys: String, CodingKey {
        case name
        case emailAddress = "email_address"
        case imapHost = "imap_host"
        case imapPort = "imap_port"
        case username
        case password
        case useSSL = "use_ssl"
        case folder
        case isEnabled = "is_enabled"
    }

    public init(
        name: String = "QQ 邮箱",
        emailAddress: String = "",
        imapHost: String = "imap.qq.com",
        imapPort: Int = 993,
        username: String = "",
        password: String = "",
        useSSL: Bool = true,
        folder: String = "INBOX",
        isEnabled: Bool = true
    ) {
        self.name = name
        self.emailAddress = emailAddress
        self.imapHost = imapHost
        self.imapPort = imapPort
        self.username = username
        self.password = password
        self.useSSL = useSSL
        self.folder = folder
        self.isEnabled = isEnabled
    }
}

public struct SyncedEmail: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let accountID: String
    public let subject: String
    public let sender: String
    public let receivedAt: Date?
    public let snippet: String
    public let isUnread: Bool
    public let syncedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case accountID = "account_id"
        case subject
        case sender
        case receivedAt = "received_at"
        case snippet
        case isUnread = "is_unread"
        case syncedAt = "synced_at"
    }
}

public struct EmailTestResult: Codable, Sendable {
    public let ok: Bool
    public let message: String
    public let totalMessages: Int

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case totalMessages = "total_messages"
    }
}

public struct EmailSyncResult: Codable, Sendable {
    public let syncedAccounts: Int
    public let fetchedEmails: Int
    public let errors: [String]

    enum CodingKeys: String, CodingKey {
        case syncedAccounts = "synced_accounts"
        case fetchedEmails = "fetched_emails"
        case errors
    }
}

public enum LocationAuthorizationState: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case denied
    case restricted

    public var displayName: String {
        switch self {
        case .notDetermined: return "未授权"
        case .authorized: return "已授权"
        case .denied: return "已拒绝（需在系统设置中开启）"
        case .restricted: return "受系统限制"
        }
    }
}

public struct LocationSnapshot: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let latitude: Double
    public let longitude: Double
    public let horizontalAccuracy: Double?
    public let altitude: Double?
    public let placeName: String
    public let locality: String
    public let administrativeArea: String
    public let country: String
    public let formattedAddress: String
    public let deviceName: String
    public let source: String
    public let recordedAt: Date
    public let createdAt: Date

    public var displayTitle: String {
        if !placeName.isEmpty {
            return placeName
        }
        if !locality.isEmpty {
            return locality
        }
        if !formattedAddress.isEmpty {
            return formattedAddress
        }
        return String(format: "%.4f, %.4f", latitude, longitude)
    }

    public var displaySubtitle: String {
        if !formattedAddress.isEmpty {
            return formattedAddress
        }
        let parts = [country, administrativeArea, locality, placeName]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var unique: [String] = []
        for p in parts where !unique.contains(p) {
            unique.append(p)
        }
        if !unique.isEmpty {
            return unique.joined(separator: " ")
        }
        return String(format: "%.4f, %.4f", latitude, longitude)
    }

    enum CodingKeys: String, CodingKey {
        case id
        case latitude
        case longitude
        case horizontalAccuracy = "horizontal_accuracy"
        case altitude
        case placeName = "place_name"
        case locality
        case administrativeArea = "administrative_area"
        case country
        case formattedAddress = "formatted_address"
        case deviceName = "device_name"
        case source
        case recordedAt = "recorded_at"
        case createdAt = "created_at"
    }
}

public struct LocationUpdateDraft: Encodable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var horizontalAccuracy: Double?
    public var altitude: Double?
    public var placeName: String
    public var locality: String
    public var administrativeArea: String
    public var country: String
    public var formattedAddress: String
    public var deviceName: String
    public var source: String
    public var recordedAt: Date?

    public init(
        latitude: Double,
        longitude: Double,
        horizontalAccuracy: Double? = nil,
        altitude: Double? = nil,
        placeName: String = "",
        locality: String = "",
        administrativeArea: String = "",
        country: String = "",
        formattedAddress: String = "",
        deviceName: String = "",
        source: String = "apple_app",
        recordedAt: Date? = Date()
    ) {
        self.latitude = latitude
        self.longitude = longitude
        self.horizontalAccuracy = horizontalAccuracy
        self.altitude = altitude
        self.placeName = placeName
        self.locality = locality
        self.administrativeArea = administrativeArea
        self.country = country
        self.formattedAddress = formattedAddress
        self.deviceName = deviceName
        self.source = source
        self.recordedAt = recordedAt
    }

    enum CodingKeys: String, CodingKey {
        case latitude
        case longitude
        case horizontalAccuracy = "horizontal_accuracy"
        case altitude
        case placeName = "place_name"
        case locality
        case administrativeArea = "administrative_area"
        case country
        case formattedAddress = "formatted_address"
        case deviceName = "device_name"
        case source
        case recordedAt = "recorded_at"
    }
}

public struct NomiUser: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var email: String?
    public var username: String?
    public var displayName: String
    public var isAdmin: Bool
    public var hasPassword: Bool
    public var hasAppleLinked: Bool
    public var shortcutToken: String
    public let createdAt: Date

    public var accountLabel: String {
        if let email, !email.isEmpty {
            return email
        }
        if let username, !username.isEmpty {
            return "@\(username)"
        }
        return displayName
    }

    enum CodingKeys: String, CodingKey {
        case id
        case email
        case username
        case displayName = "display_name"
        case isAdmin = "is_admin"
        case hasPassword = "has_password"
        case hasAppleLinked = "has_apple_linked"
        case shortcutToken = "shortcut_token"
        case createdAt = "created_at"
    }
}

public struct AuthResponse: Codable, Sendable, Equatable {
    public let accessToken: String
    public let tokenType: String
    public let expiresAt: Date
    public let user: NomiUser

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case tokenType = "token_type"
        case expiresAt = "expires_at"
        case user
    }
}

public struct ShortcutTokenResponse: Codable, Sendable, Equatable {
    public let shortcutToken: String

    enum CodingKeys: String, CodingKey {
        case shortcutToken = "shortcut_token"
    }
}

public struct QWeatherConfig: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var apiHost: String
    public var apiKeyMasked: String
    public var hasAPIKey: Bool
    public var authMode: String
    public var defaultCity: String
    public var isConfigured: Bool

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case apiHost = "api_host"
        case apiKeyMasked = "api_key_masked"
        case hasAPIKey = "has_api_key"
        case authMode = "auth_mode"
        case defaultCity = "default_city"
        case isConfigured = "is_configured"
    }

    public init(
        isEnabled: Bool = false,
        apiHost: String = "",
        apiKeyMasked: String = "",
        hasAPIKey: Bool = false,
        authMode: String = "none",
        defaultCity: String = "",
        isConfigured: Bool = false
    ) {
        self.isEnabled = isEnabled
        self.apiHost = apiHost
        self.apiKeyMasked = apiKeyMasked
        self.hasAPIKey = hasAPIKey
        self.authMode = authMode
        self.defaultCity = defaultCity
        self.isConfigured = isConfigured
    }
}

public struct QWeatherConfigDraft: Encodable, Sendable {
    public var isEnabled: Bool?
    public var apiHost: String?
    public var apiKey: String?
    public var defaultCity: String?

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case apiHost = "api_host"
        case apiKey = "api_key"
        case defaultCity = "default_city"
    }

    public init(
        isEnabled: Bool? = nil,
        apiHost: String? = nil,
        apiKey: String? = nil,
        defaultCity: String? = nil
    ) {
        self.isEnabled = isEnabled
        self.apiHost = apiHost
        self.apiKey = apiKey
        self.defaultCity = defaultCity
    }
}

public struct QWeatherTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let sampleCity: String
    public let authMode: String

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case sampleCity = "sample_city"
        case authMode = "auth_mode"
    }

    public init(ok: Bool, message: String, sampleCity: String = "", authMode: String = "none") {
        self.ok = ok
        self.message = message
        self.sampleCity = sampleCity
        self.authMode = authMode
    }
}

public struct WeComConfig: Codable, Sendable, Equatable {
    public var isConnected: Bool
    public var isEnabled: Bool
    public var hasCredentials: Bool
    public var botIdMasked: String
    public var bindSource: String
    public var serviceCount: Int
    public var serviceNames: [String]
    public var connectedAt: Date?
    public var lastVerifiedAt: Date?
    public var lastError: String

    enum CodingKeys: String, CodingKey {
        case isConnected = "is_connected"
        case isEnabled = "is_enabled"
        case hasCredentials = "has_credentials"
        case botIdMasked = "bot_id_masked"
        case bindSource = "bind_source"
        case serviceCount = "service_count"
        case serviceNames = "service_names"
        case connectedAt = "connected_at"
        case lastVerifiedAt = "last_verified_at"
        case lastError = "last_error"
    }

    public init(
        isConnected: Bool = false,
        isEnabled: Bool = false,
        hasCredentials: Bool = false,
        botIdMasked: String = "",
        bindSource: String = "none",
        serviceCount: Int = 0,
        serviceNames: [String] = [],
        connectedAt: Date? = nil,
        lastVerifiedAt: Date? = nil,
        lastError: String = ""
    ) {
        self.isConnected = isConnected
        self.isEnabled = isEnabled
        self.hasCredentials = hasCredentials
        self.botIdMasked = botIdMasked
        self.bindSource = bindSource
        self.serviceCount = serviceCount
        self.serviceNames = serviceNames
        self.connectedAt = connectedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastError = lastError
    }
}

public struct WeComQrStartResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let scode: String
    public let authURL: String
    public let pageURL: String
    public let expiresInSeconds: Int
    public let message: String

    enum CodingKeys: String, CodingKey {
        case ok
        case scode
        case authURL = "auth_url"
        case pageURL = "page_url"
        case expiresInSeconds = "expires_in_seconds"
        case message
    }

    public init(
        ok: Bool,
        scode: String = "",
        authURL: String = "",
        pageURL: String = "",
        expiresInSeconds: Int = 300,
        message: String = ""
    ) {
        self.ok = ok
        self.scode = scode
        self.authURL = authURL
        self.pageURL = pageURL
        self.expiresInSeconds = expiresInSeconds
        self.message = message
    }
}

public struct WeComQrPollResult: Codable, Sendable, Equatable {
    public let status: String
    public let message: String
    public let config: WeComConfig?

    public init(status: String, message: String = "", config: WeComConfig? = nil) {
        self.status = status
        self.message = message
        self.config = config
    }
}

public struct WeComConnectResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let config: WeComConfig

    public init(ok: Bool, message: String, config: WeComConfig = WeComConfig()) {
        self.ok = ok
        self.message = message
        self.config = config
    }
}

public struct WeComTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let serviceCount: Int
    public let serviceNames: [String]

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case serviceCount = "service_count"
        case serviceNames = "service_names"
    }

    public init(
        ok: Bool,
        message: String,
        serviceCount: Int = 0,
        serviceNames: [String] = []
    ) {
        self.ok = ok
        self.message = message
        self.serviceCount = serviceCount
        self.serviceNames = serviceNames
    }
}

public struct TencentDocsConfig: Codable, Sendable, Equatable {
    public var isConnected: Bool
    public var isEnabled: Bool
    public var hasToken: Bool
    public var serverName: String
    public var toolCount: Int
    public var toolNames: [String]
    public var connectedAt: Date?
    public var lastVerifiedAt: Date?
    public var lastError: String
    public var authURL: String

    enum CodingKeys: String, CodingKey {
        case isConnected = "is_connected"
        case isEnabled = "is_enabled"
        case hasToken = "has_token"
        case serverName = "server_name"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
        case connectedAt = "connected_at"
        case lastVerifiedAt = "last_verified_at"
        case lastError = "last_error"
        case authURL = "auth_url"
    }

    public init(
        isConnected: Bool = false,
        isEnabled: Bool = false,
        hasToken: Bool = false,
        serverName: String = "",
        toolCount: Int = 0,
        toolNames: [String] = [],
        connectedAt: Date? = nil,
        lastVerifiedAt: Date? = nil,
        lastError: String = "",
        authURL: String = "https://docs.qq.com/scenario/open-claw.html?nlc=1"
    ) {
        self.isConnected = isConnected
        self.isEnabled = isEnabled
        self.hasToken = hasToken
        self.serverName = serverName
        self.toolCount = toolCount
        self.toolNames = toolNames
        self.connectedAt = connectedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastError = lastError
        self.authURL = authURL
    }
}

public struct TencentDocsConnectResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let config: TencentDocsConfig

    public init(ok: Bool, message: String, config: TencentDocsConfig = TencentDocsConfig()) {
        self.ok = ok
        self.message = message
        self.config = config
    }
}

public struct TencentDocsTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let serverName: String
    public let toolCount: Int
    public let toolNames: [String]

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case serverName = "server_name"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
    }

    public init(
        ok: Bool,
        message: String,
        serverName: String = "",
        toolCount: Int = 0,
        toolNames: [String] = []
    ) {
        self.ok = ok
        self.message = message
        self.serverName = serverName
        self.toolCount = toolCount
        self.toolNames = toolNames
    }
}

public struct McDonaldsConfig: Codable, Sendable, Equatable {
    public var isConnected: Bool
    public var isEnabled: Bool
    public var hasToken: Bool
    public var serverName: String
    public var toolCount: Int
    public var toolNames: [String]
    public var connectedAt: Date?
    public var lastVerifiedAt: Date?
    public var lastError: String
    public var authURL: String
    public var docURL: String

    enum CodingKeys: String, CodingKey {
        case isConnected = "is_connected"
        case isEnabled = "is_enabled"
        case hasToken = "has_token"
        case serverName = "server_name"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
        case connectedAt = "connected_at"
        case lastVerifiedAt = "last_verified_at"
        case lastError = "last_error"
        case authURL = "auth_url"
        case docURL = "doc_url"
    }

    public init(
        isConnected: Bool = false,
        isEnabled: Bool = false,
        hasToken: Bool = false,
        serverName: String = "",
        toolCount: Int = 0,
        toolNames: [String] = [],
        connectedAt: Date? = nil,
        lastVerifiedAt: Date? = nil,
        lastError: String = "",
        authURL: String = "https://open.mcd.cn/mcp",
        docURL: String = "https://open.mcd.cn/mcp/doc"
    ) {
        self.isConnected = isConnected
        self.isEnabled = isEnabled
        self.hasToken = hasToken
        self.serverName = serverName
        self.toolCount = toolCount
        self.toolNames = toolNames
        self.connectedAt = connectedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastError = lastError
        self.authURL = authURL
        self.docURL = docURL
    }
}

public struct McDonaldsConnectResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let config: McDonaldsConfig

    public init(ok: Bool, message: String, config: McDonaldsConfig = McDonaldsConfig()) {
        self.ok = ok
        self.message = message
        self.config = config
    }
}

public struct McDonaldsTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let serverName: String
    public let toolCount: Int
    public let toolNames: [String]

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case serverName = "server_name"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
    }

    public init(
        ok: Bool,
        message: String,
        serverName: String = "",
        toolCount: Int = 0,
        toolNames: [String] = []
    ) {
        self.ok = ok
        self.message = message
        self.serverName = serverName
        self.toolCount = toolCount
        self.toolNames = toolNames
    }
}

public struct BaiduNetdiskConfig: Codable, Sendable, Equatable {
    public var isConnected: Bool
    public var isEnabled: Bool
    public var hasToken: Bool
    public var serverName: String
    public var toolCount: Int
    public var toolNames: [String]
    public var connectedAt: Date?
    public var lastVerifiedAt: Date?
    public var lastError: String
    public var authURL: String
    public var revokeURL: String

    enum CodingKeys: String, CodingKey {
        case isConnected = "is_connected"
        case isEnabled = "is_enabled"
        case hasToken = "has_token"
        case serverName = "server_name"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
        case connectedAt = "connected_at"
        case lastVerifiedAt = "last_verified_at"
        case lastError = "last_error"
        case authURL = "auth_url"
        case revokeURL = "revoke_url"
    }

    public init(
        isConnected: Bool = false,
        isEnabled: Bool = false,
        hasToken: Bool = false,
        serverName: String = "",
        toolCount: Int = 0,
        toolNames: [String] = [],
        connectedAt: Date? = nil,
        lastVerifiedAt: Date? = nil,
        lastError: String = "",
        authURL: String = "https://openapi.baidu.com/oauth/2.0/authorize?response_type=token&client_id=QHOuRXiepJBMjtk0esLhrPoNlQyYd0mF&redirect_uri=oob&scope=basic,netdisk",
        revokeURL: String = "https://passport.baidu.com/v6/appAuthority"
    ) {
        self.isConnected = isConnected
        self.isEnabled = isEnabled
        self.hasToken = hasToken
        self.serverName = serverName
        self.toolCount = toolCount
        self.toolNames = toolNames
        self.connectedAt = connectedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastError = lastError
        self.authURL = authURL
        self.revokeURL = revokeURL
    }
}

public struct BaiduNetdiskConnectResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let config: BaiduNetdiskConfig

    public init(ok: Bool, message: String, config: BaiduNetdiskConfig = BaiduNetdiskConfig()) {
        self.ok = ok
        self.message = message
        self.config = config
    }
}

public struct BaiduNetdiskTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let serverName: String
    public let toolCount: Int
    public let toolNames: [String]

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case serverName = "server_name"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
    }

    public init(
        ok: Bool,
        message: String,
        serverName: String = "",
        toolCount: Int = 0,
        toolNames: [String] = []
    ) {
        self.ok = ok
        self.message = message
        self.serverName = serverName
        self.toolCount = toolCount
        self.toolNames = toolNames
    }
}

public struct TencentMapConfig: Codable, Sendable, Equatable {
    public var isConnected: Bool
    public var isEnabled: Bool
    public var hasKey: Bool
    public var serverName: String
    public var toolCount: Int
    public var toolNames: [String]
    public var connectedAt: Date?
    public var lastVerifiedAt: Date?
    public var lastError: String
    public var guideURL: String
    public var quickKeyURL: String
    public var faqURL: String
    public var consoleURL: String

    enum CodingKeys: String, CodingKey {
        case isConnected = "is_connected"
        case isEnabled = "is_enabled"
        case hasKey = "has_key"
        case serverName = "server_name"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
        case connectedAt = "connected_at"
        case lastVerifiedAt = "last_verified_at"
        case lastError = "last_error"
        case guideURL = "guide_url"
        case quickKeyURL = "quick_key_url"
        case faqURL = "faq_url"
        case consoleURL = "console_url"
    }

    public init(
        isConnected: Bool = false,
        isEnabled: Bool = false,
        hasKey: Bool = false,
        serverName: String = "",
        toolCount: Int = 0,
        toolNames: [String] = [],
        connectedAt: Date? = nil,
        lastVerifiedAt: Date? = nil,
        lastError: String = "",
        guideURL: String = "https://lbs.qq.com/service/webService/webServiceGuide/webServiceOverview",
        quickKeyURL: String = "https://lbs.qq.com/dev/console/key/add",
        faqURL: String = "https://lbs.qq.com/faq/accountQuota/faqKey",
        consoleURL: String = "https://lbs.qq.com/dev/console/application/mine"
    ) {
        self.isConnected = isConnected
        self.isEnabled = isEnabled
        self.hasKey = hasKey
        self.serverName = serverName
        self.toolCount = toolCount
        self.toolNames = toolNames
        self.connectedAt = connectedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastError = lastError
        self.guideURL = guideURL
        self.quickKeyURL = quickKeyURL
        self.faqURL = faqURL
        self.consoleURL = consoleURL
    }
}

public struct TencentMapConnectResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let config: TencentMapConfig

    public init(ok: Bool, message: String, config: TencentMapConfig = TencentMapConfig()) {
        self.ok = ok
        self.message = message
        self.config = config
    }
}

public struct TencentMapTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let serverName: String
    public let toolCount: Int
    public let toolNames: [String]

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case serverName = "server_name"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
    }

    public init(
        ok: Bool,
        message: String,
        serverName: String = "",
        toolCount: Int = 0,
        toolNames: [String] = []
    ) {
        self.ok = ok
        self.message = message
        self.serverName = serverName
        self.toolCount = toolCount
        self.toolNames = toolNames
    }
}

public enum SFExpressEnvironment: String, Codable, Sendable, CaseIterable, Identifiable {
    case production
    case sandbox

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .production: return "生产环境"
        case .sandbox: return "沙箱环境"
        }
    }
}

public struct SFExpressParcel: Codable, Sendable, Equatable, Identifiable {
    public var id: String { waybillNo }
    public var waybillNo: String
    public var label: String
    public var statusText: String
    public var lastOpcode: String
    public var lastRemark: String
    public var lastAcceptAddress: String
    public var lastAcceptTime: String
    public var promiseTime: String
    public var isDelivered: Bool
    public var lastQueriedAt: Date?
    public var updatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case waybillNo = "waybill_no"
        case label
        case statusText = "status_text"
        case lastOpcode = "last_opcode"
        case lastRemark = "last_remark"
        case lastAcceptAddress = "last_accept_address"
        case lastAcceptTime = "last_accept_time"
        case promiseTime = "promise_time"
        case isDelivered = "is_delivered"
        case lastQueriedAt = "last_queried_at"
        case updatedAt = "updated_at"
    }

    public init(
        waybillNo: String,
        label: String = "",
        statusText: String = "暂无轨迹",
        lastOpcode: String = "",
        lastRemark: String = "",
        lastAcceptAddress: String = "",
        lastAcceptTime: String = "",
        promiseTime: String = "",
        isDelivered: Bool = false,
        lastQueriedAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.waybillNo = waybillNo
        self.label = label
        self.statusText = statusText
        self.lastOpcode = lastOpcode
        self.lastRemark = lastRemark
        self.lastAcceptAddress = lastAcceptAddress
        self.lastAcceptTime = lastAcceptTime
        self.promiseTime = promiseTime
        self.isDelivered = isDelivered
        self.lastQueriedAt = lastQueriedAt
        self.updatedAt = updatedAt
    }
}

public struct SFExpressEnvProfile: Codable, Sendable, Equatable {
    public var environment: SFExpressEnvironment
    public var isConnected: Bool
    public var hasCheckWord: Bool
    public var partnerId: String
    public var defaultCheckPhone: String
    public var hasMonthlyCard: Bool
    public var monthlyCardMasked: String
    public var connectedAt: Date?
    public var lastVerifiedAt: Date?
    public var lastError: String

    enum CodingKeys: String, CodingKey {
        case environment
        case isConnected = "is_connected"
        case hasCheckWord = "has_check_word"
        case partnerId = "partner_id"
        case defaultCheckPhone = "default_check_phone"
        case hasMonthlyCard = "has_monthly_card"
        case monthlyCardMasked = "monthly_card_masked"
        case connectedAt = "connected_at"
        case lastVerifiedAt = "last_verified_at"
        case lastError = "last_error"
    }

    public init(
        environment: SFExpressEnvironment = .production,
        isConnected: Bool = false,
        hasCheckWord: Bool = false,
        partnerId: String = "",
        defaultCheckPhone: String = "",
        hasMonthlyCard: Bool = false,
        monthlyCardMasked: String = "",
        connectedAt: Date? = nil,
        lastVerifiedAt: Date? = nil,
        lastError: String = ""
    ) {
        self.environment = environment
        self.isConnected = isConnected
        self.hasCheckWord = hasCheckWord
        self.partnerId = partnerId
        self.defaultCheckPhone = defaultCheckPhone
        self.hasMonthlyCard = hasMonthlyCard
        self.monthlyCardMasked = monthlyCardMasked
        self.connectedAt = connectedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastError = lastError
    }
}

public struct SFExpressConfig: Codable, Sendable, Equatable {
    public var isConnected: Bool
    public var isEnabled: Bool
    public var hasCheckWord: Bool
    public var partnerId: String
    public var environment: SFExpressEnvironment
    public var defaultCheckPhone: String
    public var hasMonthlyCard: Bool
    public var monthlyCardMasked: String
    public var trackedParcelCount: Int
    public var activeParcelCount: Int
    public var connectedAt: Date?
    public var lastVerifiedAt: Date?
    public var lastError: String
    public var profiles: [String: SFExpressEnvProfile]
    public var consoleURL: String
    public var docURL: String

    enum CodingKeys: String, CodingKey {
        case isConnected = "is_connected"
        case isEnabled = "is_enabled"
        case hasCheckWord = "has_check_word"
        case partnerId = "partner_id"
        case environment
        case defaultCheckPhone = "default_check_phone"
        case hasMonthlyCard = "has_monthly_card"
        case monthlyCardMasked = "monthly_card_masked"
        case trackedParcelCount = "tracked_parcel_count"
        case activeParcelCount = "active_parcel_count"
        case connectedAt = "connected_at"
        case lastVerifiedAt = "last_verified_at"
        case lastError = "last_error"
        case profiles
        case consoleURL = "console_url"
        case docURL = "doc_url"
    }

    public init(
        isConnected: Bool = false,
        isEnabled: Bool = false,
        hasCheckWord: Bool = false,
        partnerId: String = "",
        environment: SFExpressEnvironment = .production,
        defaultCheckPhone: String = "",
        hasMonthlyCard: Bool = false,
        monthlyCardMasked: String = "",
        trackedParcelCount: Int = 0,
        activeParcelCount: Int = 0,
        connectedAt: Date? = nil,
        lastVerifiedAt: Date? = nil,
        lastError: String = "",
        profiles: [String: SFExpressEnvProfile] = [:],
        consoleURL: String = "https://open.sf-express.com/",
        docURL: String = "https://open.sf-express.com/developSupport/734349"
    ) {
        self.isConnected = isConnected
        self.isEnabled = isEnabled
        self.hasCheckWord = hasCheckWord
        self.partnerId = partnerId
        self.environment = environment
        self.defaultCheckPhone = defaultCheckPhone
        self.hasMonthlyCard = hasMonthlyCard
        self.monthlyCardMasked = monthlyCardMasked
        self.trackedParcelCount = trackedParcelCount
        self.activeParcelCount = activeParcelCount
        self.connectedAt = connectedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastError = lastError
        self.profiles = profiles
        self.consoleURL = consoleURL
        self.docURL = docURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isConnected = try c.decodeIfPresent(Bool.self, forKey: .isConnected) ?? false
        isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? false
        hasCheckWord = try c.decodeIfPresent(Bool.self, forKey: .hasCheckWord) ?? false
        partnerId = try c.decodeIfPresent(String.self, forKey: .partnerId) ?? ""
        environment = try c.decodeIfPresent(SFExpressEnvironment.self, forKey: .environment) ?? .production
        defaultCheckPhone = try c.decodeIfPresent(String.self, forKey: .defaultCheckPhone) ?? ""
        hasMonthlyCard = try c.decodeIfPresent(Bool.self, forKey: .hasMonthlyCard) ?? false
        monthlyCardMasked = try c.decodeIfPresent(String.self, forKey: .monthlyCardMasked) ?? ""
        trackedParcelCount = try c.decodeIfPresent(Int.self, forKey: .trackedParcelCount) ?? 0
        activeParcelCount = try c.decodeIfPresent(Int.self, forKey: .activeParcelCount) ?? 0
        connectedAt = try c.decodeIfPresent(Date.self, forKey: .connectedAt)
        lastVerifiedAt = try c.decodeIfPresent(Date.self, forKey: .lastVerifiedAt)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError) ?? ""
        profiles = try c.decodeIfPresent([String: SFExpressEnvProfile].self, forKey: .profiles) ?? [:]
        consoleURL = try c.decodeIfPresent(String.self, forKey: .consoleURL) ?? "https://open.sf-express.com/"
        docURL = try c.decodeIfPresent(String.self, forKey: .docURL) ?? "https://open.sf-express.com/developSupport/734349"
    }

    public func profile(for env: SFExpressEnvironment) -> SFExpressEnvProfile {
        if let p = profiles[env.rawValue] {
            return p
        }
        if env == environment && isConnected {
            return SFExpressEnvProfile(
                environment: env,
                isConnected: isConnected,
                hasCheckWord: hasCheckWord,
                partnerId: partnerId,
                defaultCheckPhone: defaultCheckPhone,
                hasMonthlyCard: hasMonthlyCard,
                monthlyCardMasked: monthlyCardMasked,
                connectedAt: connectedAt,
                lastVerifiedAt: lastVerifiedAt,
                lastError: lastError
            )
        }
        return SFExpressEnvProfile(environment: env)
    }

    public var anyConnected: Bool {
        isConnected || profiles.values.contains(where: \.isConnected)
    }

    public var connectedEnvironmentCount: Int {
        SFExpressEnvironment.allCases.filter { profile(for: $0).isConnected }.count
    }
}

public struct SFExpressConnectResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let config: SFExpressConfig

    public init(ok: Bool, message: String, config: SFExpressConfig = SFExpressConfig()) {
        self.ok = ok
        self.message = message
        self.config = config
    }
}

public struct SFExpressTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let environment: SFExpressEnvironment
    public let authMode: String

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case environment
        case authMode = "auth_mode"
    }

    public init(
        ok: Bool,
        message: String,
        environment: SFExpressEnvironment = .production,
        authMode: String = "oauth2"
    ) {
        self.ok = ok
        self.message = message
        self.environment = environment
        self.authMode = authMode
    }
}

public struct SFExpressParcelListResponse: Codable, Sendable, Equatable {
    public let parcels: [SFExpressParcel]

    public init(parcels: [SFExpressParcel] = []) {
        self.parcels = parcels
    }
}

public struct SFExpressParcelRefreshResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let refreshedCount: Int
    public let parcels: [SFExpressParcel]

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case refreshedCount = "refreshed_count"
        case parcels
    }

    public init(
        ok: Bool,
        message: String,
        refreshedCount: Int = 0,
        parcels: [SFExpressParcel] = []
    ) {
        self.ok = ok
        self.message = message
        self.refreshedCount = refreshedCount
        self.parcels = parcels
    }
}

public struct AppleHealthProfile: Codable, Sendable, Equatable {
    public var biologicalSex: String
    public var age: Int?
    public var bloodType: String
    public var heightCm: Double?
    public var latestWeightKg: Double?
    public var latestBMI: Double?
    public var latestBodyFatPct: Double?

    enum CodingKeys: String, CodingKey {
        case biologicalSex = "biological_sex"
        case age
        case bloodType = "blood_type"
        case heightCm = "height_cm"
        case latestWeightKg = "latest_weight_kg"
        case latestBMI = "latest_bmi"
        case latestBodyFatPct = "latest_body_fat_pct"
    }

    public init(
        biologicalSex: String = "",
        age: Int? = nil,
        bloodType: String = "",
        heightCm: Double? = nil,
        latestWeightKg: Double? = nil,
        latestBMI: Double? = nil,
        latestBodyFatPct: Double? = nil
    ) {
        self.biologicalSex = biologicalSex
        self.age = age
        self.bloodType = bloodType
        self.heightCm = heightCm
        self.latestWeightKg = latestWeightKg
        self.latestBMI = latestBMI
        self.latestBodyFatPct = latestBodyFatPct
    }
}

public struct AppleHealthDailySummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { date }
    public var date: String
    public var steps: Int?
    public var activeEnergyKcal: Double?
    public var basalEnergyKcal: Double?
    public var exerciseMinutes: Double?
    public var standMinutes: Double?
    public var standHours: Int?
    public var moveGoalKcal: Double?
    public var exerciseGoalMin: Double?
    public var standGoalHours: Int?
    public var distanceKm: Double?
    public var cyclingKm: Double?
    public var swimmingKm: Double?
    public var flightsClimbed: Int?
    public var sleepHours: Double?
    public var sleepDeepHours: Double?
    public var sleepCoreHours: Double?
    public var sleepRemHours: Double?
    public var sleepAwakeHours: Double?
    public var sleepInBedHours: Double?
    public var mindfulMinutes: Double?
    public var heartRateAvg: Double?
    public var heartRateMin: Double?
    public var heartRateMax: Double?
    public var restingHeartRate: Double?
    public var walkingHeartRateAvg: Double?
    public var hrvMs: Double?
    public var spo2Pct: Double?
    public var respiratoryRate: Double?
    public var bodyTempC: Double?
    public var wristTempC: Double?
    public var bloodPressureSystolic: Double?
    public var bloodPressureDiastolic: Double?
    public var bloodGlucoseMmol: Double?
    public var waterMl: Double?
    public var dietaryEnergyKcal: Double?
    public var proteinG: Double?
    public var carbsG: Double?
    public var fatG: Double?
    public var caffeineMg: Double?
    public var daylightMinutes: Double?
    public var headphoneAudioDb: Double?
    public var envAudioDb: Double?
    public var vo2Max: Double?
    public var extraMetrics: [String: String]

    enum CodingKeys: String, CodingKey {
        case date
        case steps
        case activeEnergyKcal = "active_energy_kcal"
        case basalEnergyKcal = "basal_energy_kcal"
        case exerciseMinutes = "exercise_minutes"
        case standMinutes = "stand_minutes"
        case standHours = "stand_hours"
        case moveGoalKcal = "move_goal_kcal"
        case exerciseGoalMin = "exercise_goal_min"
        case standGoalHours = "stand_goal_hours"
        case distanceKm = "distance_km"
        case cyclingKm = "cycling_km"
        case swimmingKm = "swimming_km"
        case flightsClimbed = "flights_climbed"
        case sleepHours = "sleep_hours"
        case sleepDeepHours = "sleep_deep_hours"
        case sleepCoreHours = "sleep_core_hours"
        case sleepRemHours = "sleep_rem_hours"
        case sleepAwakeHours = "sleep_awake_hours"
        case sleepInBedHours = "sleep_in_bed_hours"
        case mindfulMinutes = "mindful_minutes"
        case heartRateAvg = "heart_rate_avg"
        case heartRateMin = "heart_rate_min"
        case heartRateMax = "heart_rate_max"
        case restingHeartRate = "resting_heart_rate"
        case walkingHeartRateAvg = "walking_heart_rate_avg"
        case hrvMs = "hrv_ms"
        case spo2Pct = "spo2_pct"
        case respiratoryRate = "respiratory_rate"
        case bodyTempC = "body_temp_c"
        case wristTempC = "wrist_temp_c"
        case bloodPressureSystolic = "blood_pressure_systolic"
        case bloodPressureDiastolic = "blood_pressure_diastolic"
        case bloodGlucoseMmol = "blood_glucose_mmol"
        case waterMl = "water_ml"
        case dietaryEnergyKcal = "dietary_energy_kcal"
        case proteinG = "protein_g"
        case carbsG = "carbs_g"
        case fatG = "fat_g"
        case caffeineMg = "caffeine_mg"
        case daylightMinutes = "daylight_minutes"
        case headphoneAudioDb = "headphone_audio_db"
        case envAudioDb = "env_audio_db"
        case vo2Max = "vo2_max"
        case extraMetrics = "extra_metrics"
    }

    public init(
        date: String,
        steps: Int? = nil,
        activeEnergyKcal: Double? = nil,
        basalEnergyKcal: Double? = nil,
        exerciseMinutes: Double? = nil,
        standMinutes: Double? = nil,
        standHours: Int? = nil,
        moveGoalKcal: Double? = nil,
        exerciseGoalMin: Double? = nil,
        standGoalHours: Int? = nil,
        distanceKm: Double? = nil,
        cyclingKm: Double? = nil,
        swimmingKm: Double? = nil,
        flightsClimbed: Int? = nil,
        sleepHours: Double? = nil,
        sleepDeepHours: Double? = nil,
        sleepCoreHours: Double? = nil,
        sleepRemHours: Double? = nil,
        sleepAwakeHours: Double? = nil,
        sleepInBedHours: Double? = nil,
        mindfulMinutes: Double? = nil,
        heartRateAvg: Double? = nil,
        heartRateMin: Double? = nil,
        heartRateMax: Double? = nil,
        restingHeartRate: Double? = nil,
        walkingHeartRateAvg: Double? = nil,
        hrvMs: Double? = nil,
        spo2Pct: Double? = nil,
        respiratoryRate: Double? = nil,
        bodyTempC: Double? = nil,
        wristTempC: Double? = nil,
        bloodPressureSystolic: Double? = nil,
        bloodPressureDiastolic: Double? = nil,
        bloodGlucoseMmol: Double? = nil,
        waterMl: Double? = nil,
        dietaryEnergyKcal: Double? = nil,
        proteinG: Double? = nil,
        carbsG: Double? = nil,
        fatG: Double? = nil,
        caffeineMg: Double? = nil,
        daylightMinutes: Double? = nil,
        headphoneAudioDb: Double? = nil,
        envAudioDb: Double? = nil,
        vo2Max: Double? = nil,
        extraMetrics: [String: String] = [:]
    ) {
        self.date = date
        self.steps = steps
        self.activeEnergyKcal = activeEnergyKcal
        self.basalEnergyKcal = basalEnergyKcal
        self.exerciseMinutes = exerciseMinutes
        self.standMinutes = standMinutes
        self.standHours = standHours
        self.moveGoalKcal = moveGoalKcal
        self.exerciseGoalMin = exerciseGoalMin
        self.standGoalHours = standGoalHours
        self.distanceKm = distanceKm
        self.cyclingKm = cyclingKm
        self.swimmingKm = swimmingKm
        self.flightsClimbed = flightsClimbed
        self.sleepHours = sleepHours
        self.sleepDeepHours = sleepDeepHours
        self.sleepCoreHours = sleepCoreHours
        self.sleepRemHours = sleepRemHours
        self.sleepAwakeHours = sleepAwakeHours
        self.sleepInBedHours = sleepInBedHours
        self.mindfulMinutes = mindfulMinutes
        self.heartRateAvg = heartRateAvg
        self.heartRateMin = heartRateMin
        self.heartRateMax = heartRateMax
        self.restingHeartRate = restingHeartRate
        self.walkingHeartRateAvg = walkingHeartRateAvg
        self.hrvMs = hrvMs
        self.spo2Pct = spo2Pct
        self.respiratoryRate = respiratoryRate
        self.bodyTempC = bodyTempC
        self.wristTempC = wristTempC
        self.bloodPressureSystolic = bloodPressureSystolic
        self.bloodPressureDiastolic = bloodPressureDiastolic
        self.bloodGlucoseMmol = bloodGlucoseMmol
        self.waterMl = waterMl
        self.dietaryEnergyKcal = dietaryEnergyKcal
        self.proteinG = proteinG
        self.carbsG = carbsG
        self.fatG = fatG
        self.caffeineMg = caffeineMg
        self.daylightMinutes = daylightMinutes
        self.headphoneAudioDb = headphoneAudioDb
        self.envAudioDb = envAudioDb
        self.vo2Max = vo2Max
        self.extraMetrics = extraMetrics
    }
}

public struct AppleHealthMetricItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { key }
    public var key: String
    public var label: String
    public var category: String
    public var valueText: String
    public var recordedAt: Date?

    enum CodingKeys: String, CodingKey {
        case key
        case label
        case category
        case valueText = "value_text"
        case recordedAt = "recorded_at"
    }

    public init(
        key: String,
        label: String,
        category: String = "other",
        valueText: String,
        recordedAt: Date? = nil
    ) {
        self.key = key
        self.label = label
        self.category = category
        self.valueText = valueText
        self.recordedAt = recordedAt
    }
}

public struct AppleHealthWorkout: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(activityType)-\(startAt.timeIntervalSince1970)" }
    public var activityType: String
    public var startAt: Date
    public var endAt: Date
    public var durationMinutes: Double
    public var energyKcal: Double?
    public var distanceKm: Double?
    public var sourceName: String

    enum CodingKeys: String, CodingKey {
        case activityType = "activity_type"
        case startAt = "start_at"
        case endAt = "end_at"
        case durationMinutes = "duration_minutes"
        case energyKcal = "energy_kcal"
        case distanceKm = "distance_km"
        case sourceName = "source_name"
    }

    public init(
        activityType: String,
        startAt: Date,
        endAt: Date,
        durationMinutes: Double,
        energyKcal: Double? = nil,
        distanceKm: Double? = nil,
        sourceName: String = ""
    ) {
        self.activityType = activityType
        self.startAt = startAt
        self.endAt = endAt
        self.durationMinutes = durationMinutes
        self.energyKcal = energyKcal
        self.distanceKm = distanceKm
        self.sourceName = sourceName
    }
}

public struct AppleHealthSyncDraft: Encodable, Sendable {
    public var deviceName: String
    public var timezone: String
    public var syncedAt: Date
    public var profile: AppleHealthProfile
    public var dailySummaries: [AppleHealthDailySummary]
    public var latestMetrics: [AppleHealthMetricItem]
    public var recentWorkouts: [AppleHealthWorkout]

    enum CodingKeys: String, CodingKey {
        case deviceName = "device_name"
        case timezone
        case syncedAt = "synced_at"
        case profile
        case dailySummaries = "daily_summaries"
        case latestMetrics = "latest_metrics"
        case recentWorkouts = "recent_workouts"
    }

    public init(
        deviceName: String = "",
        timezone: String = TimeZone.current.identifier,
        syncedAt: Date = Date(),
        profile: AppleHealthProfile = AppleHealthProfile(),
        dailySummaries: [AppleHealthDailySummary] = [],
        latestMetrics: [AppleHealthMetricItem] = [],
        recentWorkouts: [AppleHealthWorkout] = []
    ) {
        self.deviceName = deviceName
        self.timezone = timezone
        self.syncedAt = syncedAt
        self.profile = profile
        self.dailySummaries = dailySummaries
        self.latestMetrics = latestMetrics
        self.recentWorkouts = recentWorkouts
    }
}

public struct AppleHealthState: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var hasData: Bool
    public var syncedAt: Date?
    public var deviceName: String
    public var daysCovered: Int
    public var profile: AppleHealthProfile
    public var today: AppleHealthDailySummary?
    public var dailySummaries: [AppleHealthDailySummary]
    public var latestMetrics: [AppleHealthMetricItem]
    public var recentWorkouts: [AppleHealthWorkout]

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case hasData = "has_data"
        case syncedAt = "synced_at"
        case deviceName = "device_name"
        case daysCovered = "days_covered"
        case profile
        case today
        case dailySummaries = "daily_summaries"
        case latestMetrics = "latest_metrics"
        case recentWorkouts = "recent_workouts"
    }

    public init(
        isEnabled: Bool = false,
        hasData: Bool = false,
        syncedAt: Date? = nil,
        deviceName: String = "",
        daysCovered: Int = 0,
        profile: AppleHealthProfile = AppleHealthProfile(),
        today: AppleHealthDailySummary? = nil,
        dailySummaries: [AppleHealthDailySummary] = [],
        latestMetrics: [AppleHealthMetricItem] = [],
        recentWorkouts: [AppleHealthWorkout] = []
    ) {
        self.isEnabled = isEnabled
        self.hasData = hasData
        self.syncedAt = syncedAt
        self.deviceName = deviceName
        self.daysCovered = daysCovered
        self.profile = profile
        self.today = today
        self.dailySummaries = dailySummaries
        self.latestMetrics = latestMetrics
        self.recentWorkouts = recentWorkouts
    }
}

public struct AppleHealthWeeklyReport: Codable, Sendable, Equatable, Identifiable {
    public var id: String { weekKey }
    public var weekKey: String
    public var startDate: String
    public var endDate: String
    public var title: String
    public var preview: String
    public var summaryMarkdown: String
    public var highlights: [String]
    public var isAIGenerated: Bool
    public var generatedAt: Date

    enum CodingKeys: String, CodingKey {
        case weekKey = "week_key"
        case startDate = "start_date"
        case endDate = "end_date"
        case title
        case preview
        case summaryMarkdown = "summary_markdown"
        case highlights
        case isAIGenerated = "is_ai_generated"
        case generatedAt = "generated_at"
    }

    public init(
        weekKey: String,
        startDate: String,
        endDate: String,
        title: String,
        preview: String,
        summaryMarkdown: String,
        highlights: [String] = [],
        isAIGenerated: Bool = false,
        generatedAt: Date = Date()
    ) {
        self.weekKey = weekKey
        self.startDate = startDate
        self.endDate = endDate
        self.title = title
        self.preview = preview
        self.summaryMarkdown = summaryMarkdown
        self.highlights = highlights
        self.isAIGenerated = isAIGenerated
        self.generatedAt = generatedAt
    }
}

// MARK: - Connected Devices & System Authorizations

public enum ConnectedDeviceType: String, Codable, Sendable, Equatable {
    case iphone
    case mac

    public var displayName: String {
        switch self {
        case .iphone: return "iPhone"
        case .mac: return "Mac"
        }
    }
}

public enum DevicePermissionKey: String, Codable, Sendable, CaseIterable, Identifiable, Equatable {
    case location
    case appleHealth = "apple_health"
    case photos
    case calendar
    case reminders

    public var id: String { rawValue }

    public var displayTitle: String {
        switch self {
        case .location: return "当前位置"
        case .appleHealth: return "Apple 健康"
        case .photos: return "Photos"
        case .calendar: return "日历"
        case .reminders: return "提醒事项"
        }
    }
}

// MARK: - Apple Photos (iPhone-only)

public enum PhotosAuthorizationState: String, Sendable, Equatable {
    case notDetermined
    case authorized
    case limited
    case denied
    case restricted
    case unsupported

    public var isConnected: Bool {
        self == .authorized || self == .limited
    }

    public var toDeviceSystemAuthStatus: DeviceSystemAuthStatus {
        switch self {
        case .authorized, .limited:
            return .authorized
        case .denied:
            return .denied
        case .restricted:
            return .restricted
        case .notDetermined:
            return .notDetermined
        case .unsupported:
            return .unsupported
        }
    }
}

public struct PhotoAlbumSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var assetCount: Int
    public var albumType: String

    enum CodingKeys: String, CodingKey {
        case id
        case title
        case assetCount = "asset_count"
        case albumType = "album_type"
    }

    public init(id: String = "", title: String, assetCount: Int = 0, albumType: String = "user") {
        self.id = id.isEmpty ? title : id
        self.title = title
        self.assetCount = assetCount
        self.albumType = albumType
    }
}

public struct PhotosSyncDraft: Encodable, Sendable {
    public var deviceID: String
    public var deviceName: String
    public var osVersion: String
    public var authorizationScope: String
    public var totalPhotos: Int
    public var totalVideos: Int
    public var favoritesCount: Int
    public var screenshotsCount: Int
    public var albums: [PhotoAlbumSummary]
    public var earliestDate: Date?
    public var latestDate: Date?
    public var syncedAt: Date?

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case osVersion = "os_version"
        case authorizationScope = "authorization_scope"
        case totalPhotos = "total_photos"
        case totalVideos = "total_videos"
        case favoritesCount = "favorites_count"
        case screenshotsCount = "screenshots_count"
        case albums
        case earliestDate = "earliest_date"
        case latestDate = "latest_date"
        case syncedAt = "synced_at"
    }

    public init(
        deviceID: String = "",
        deviceName: String = "",
        osVersion: String = "",
        authorizationScope: String = "full",
        totalPhotos: Int = 0,
        totalVideos: Int = 0,
        favoritesCount: Int = 0,
        screenshotsCount: Int = 0,
        albums: [PhotoAlbumSummary] = [],
        earliestDate: Date? = nil,
        latestDate: Date? = nil,
        syncedAt: Date? = nil
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.osVersion = osVersion
        self.authorizationScope = authorizationScope
        self.totalPhotos = totalPhotos
        self.totalVideos = totalVideos
        self.favoritesCount = favoritesCount
        self.screenshotsCount = screenshotsCount
        self.albums = albums
        self.earliestDate = earliestDate
        self.latestDate = latestDate
        self.syncedAt = syncedAt
    }
}

public struct PhotosState: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var hasData: Bool
    public var authorizationScope: String
    public var deviceID: String
    public var deviceName: String
    public var osVersion: String
    public var totalPhotos: Int
    public var totalVideos: Int
    public var favoritesCount: Int
    public var screenshotsCount: Int
    public var albums: [PhotoAlbumSummary]
    public var earliestDate: Date?
    public var latestDate: Date?
    public var syncedAt: Date?

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case hasData = "has_data"
        case authorizationScope = "authorization_scope"
        case deviceID = "device_id"
        case deviceName = "device_name"
        case osVersion = "os_version"
        case totalPhotos = "total_photos"
        case totalVideos = "total_videos"
        case favoritesCount = "favorites_count"
        case screenshotsCount = "screenshots_count"
        case albums
        case earliestDate = "earliest_date"
        case latestDate = "latest_date"
        case syncedAt = "synced_at"
    }

    public init(
        isEnabled: Bool = false,
        hasData: Bool = false,
        authorizationScope: String = "none",
        deviceID: String = "",
        deviceName: String = "",
        osVersion: String = "",
        totalPhotos: Int = 0,
        totalVideos: Int = 0,
        favoritesCount: Int = 0,
        screenshotsCount: Int = 0,
        albums: [PhotoAlbumSummary] = [],
        earliestDate: Date? = nil,
        latestDate: Date? = nil,
        syncedAt: Date? = nil
    ) {
        self.isEnabled = isEnabled
        self.hasData = hasData
        self.authorizationScope = authorizationScope
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.osVersion = osVersion
        self.totalPhotos = totalPhotos
        self.totalVideos = totalVideos
        self.favoritesCount = favoritesCount
        self.screenshotsCount = screenshotsCount
        self.albums = albums
        self.earliestDate = earliestDate
        self.latestDate = latestDate
        self.syncedAt = syncedAt
    }
}

public enum LocalPhotoMediaType: String, Sendable, Equatable {
    case image
    case video
}

public struct LocalPhotoAssetSummary: Sendable, Identifiable, Equatable {
    public let id: String
    public let mediaType: LocalPhotoMediaType
    public let creationDate: Date?
    public let duration: TimeInterval
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let isFavorite: Bool

    public init(
        id: String,
        mediaType: LocalPhotoMediaType,
        creationDate: Date?,
        duration: TimeInterval,
        pixelWidth: Int,
        pixelHeight: Int,
        isFavorite: Bool
    ) {
        self.id = id
        self.mediaType = mediaType
        self.creationDate = creationDate
        self.duration = duration
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.isFavorite = isFavorite
    }
}

public enum DeviceSystemAuthStatus: String, Codable, Sendable, Equatable {
    case authorized
    case denied
    case notDetermined = "not_determined"
    case restricted
    case unsupported

    public var displayName: String {
        switch self {
        case .authorized: return "已授权"
        case .denied: return "未授权"
        case .notDetermined: return "未请求"
        case .restricted: return "受限制"
        case .unsupported: return "不支持"
        }
    }

    public var isAuthorized: Bool {
        self == .authorized
    }
}

public struct DevicePermissionItem: Codable, Sendable, Identifiable, Equatable {
    public var id: String { key.rawValue }
    public let key: DevicePermissionKey
    public var systemStatus: DeviceSystemAuthStatus
    public var sharingEnabled: Bool
    public var lastUploadedAt: Date?

    enum CodingKeys: String, CodingKey {
        case key
        case systemStatus = "system_status"
        case sharingEnabled = "sharing_enabled"
        case lastUploadedAt = "last_uploaded_at"
    }

    public init(
        key: DevicePermissionKey,
        systemStatus: DeviceSystemAuthStatus = .notDetermined,
        sharingEnabled: Bool = false,
        lastUploadedAt: Date? = nil
    ) {
        self.key = key
        self.systemStatus = systemStatus
        self.sharingEnabled = sharingEnabled
        self.lastUploadedAt = lastUploadedAt
    }
}

public struct ConnectedDevice: Codable, Sendable, Identifiable, Equatable {
    public var id: String { deviceID }
    public let deviceID: String
    public var deviceName: String
    public var deviceType: ConnectedDeviceType
    public var modelName: String
    public var osName: String
    public var osVersion: String
    public var isCurrent: Bool
    public var isOnline: Bool
    public var isLoggedIn: Bool
    public var lastSeenAt: Date?
    public var permissions: [DevicePermissionItem]
    public let createdAt: Date
    public var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case deviceType = "device_type"
        case modelName = "model_name"
        case osName = "os_name"
        case osVersion = "os_version"
        case isCurrent = "is_current"
        case isOnline = "is_online"
        case isLoggedIn = "is_logged_in"
        case lastSeenAt = "last_seen_at"
        case permissions
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public var detailTitle: String {
        let trimmed = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        let model = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !model.isEmpty { return model }
        return deviceType.displayName
    }

    public var listTitle: String {
        let base = detailTitle
        if deviceType == .iphone, !osVersion.isEmpty, !base.contains("iOS") {
            return "\(base) (iOS \(osVersion))"
        }
        return base
    }

    public var osDisplayLabel: String {
        let name = osName.isEmpty ? (deviceType == .iphone ? "iOS" : "macOS") : osName
        return osVersion.isEmpty ? name : "\(name) \(osVersion)"
    }

    public var statusDisplayText: String {
        let onlineText = isOnline ? "在线" : "离线"
        return isCurrent ? "本机 · \(onlineText)" : onlineText
    }

    public func permission(for key: DevicePermissionKey) -> DevicePermissionItem? {
        permissions.first { $0.key == key }
    }
}

public struct DevicePermissionReport: Encodable, Sendable {
    public let key: DevicePermissionKey
    public let systemStatus: DeviceSystemAuthStatus
    public let lastUploadedAt: Date?

    enum CodingKeys: String, CodingKey {
        case key
        case systemStatus = "system_status"
        case lastUploadedAt = "last_uploaded_at"
    }

    public init(
        key: DevicePermissionKey,
        systemStatus: DeviceSystemAuthStatus,
        lastUploadedAt: Date? = nil
    ) {
        self.key = key
        self.systemStatus = systemStatus
        self.lastUploadedAt = lastUploadedAt
    }
}

public struct DevicePermissionPatch: Encodable, Sendable {
    public let key: DevicePermissionKey
    public let sharingEnabled: Bool?
    public let systemStatus: DeviceSystemAuthStatus?
    public let lastUploadedAt: Date?

    enum CodingKeys: String, CodingKey {
        case key
        case sharingEnabled = "sharing_enabled"
        case systemStatus = "system_status"
        case lastUploadedAt = "last_uploaded_at"
    }

    public init(
        key: DevicePermissionKey,
        sharingEnabled: Bool? = nil,
        systemStatus: DeviceSystemAuthStatus? = nil,
        lastUploadedAt: Date? = nil
    ) {
        self.key = key
        self.sharingEnabled = sharingEnabled
        self.systemStatus = systemStatus
        self.lastUploadedAt = lastUploadedAt
    }
}

public struct DeviceHeartbeatPayload: Encodable, Sendable {
    public let deviceID: String
    public let deviceName: String
    public let deviceType: ConnectedDeviceType
    public let modelName: String
    public let osName: String
    public let osVersion: String
    public let permissions: [DevicePermissionReport]

    enum CodingKeys: String, CodingKey {
        case deviceID = "device_id"
        case deviceName = "device_name"
        case deviceType = "device_type"
        case modelName = "model_name"
        case osName = "os_name"
        case osVersion = "os_version"
        case permissions
    }

    public init(
        profile: DeviceProfile,
        permissions: [DevicePermissionReport]
    ) {
        self.deviceID = profile.deviceID
        self.deviceName = profile.deviceName
        self.deviceType = profile.deviceType
        self.modelName = profile.modelName
        self.osName = profile.osName
        self.osVersion = profile.osVersion
        self.permissions = permissions
    }
}

// MARK: - iCost Bookkeeping (Read-Only Sync)

public struct ICostBookItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { pKey.isEmpty ? title : pKey }
    public var pKey: String
    public var title: String
    public var currency: String
    public var isArchived: Bool
    public var recordCount: Int

    enum CodingKeys: String, CodingKey {
        case pKey = "p_key"
        case title
        case currency
        case isArchived = "is_archived"
        case recordCount = "record_count"
    }

    public init(
        pKey: String = "",
        title: String = "默认账本",
        currency: String = "CNY",
        isArchived: Bool = false,
        recordCount: Int = 0
    ) {
        self.pKey = pKey
        self.title = title
        self.currency = currency
        self.isArchived = isArchived
        self.recordCount = recordCount
    }
}

public struct ICostCategorySummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { categoryTitle }
    public var categoryTitle: String
    public var totalAmount: String
    public var recordCount: Int
    public var sharePct: Double

    enum CodingKeys: String, CodingKey {
        case categoryTitle = "category_title"
        case totalAmount = "total_amount"
        case recordCount = "record_count"
        case sharePct = "share_pct"
    }

    public init(
        categoryTitle: String,
        totalAmount: String,
        recordCount: Int = 0,
        sharePct: Double = 0
    ) {
        self.categoryTitle = categoryTitle
        self.totalAmount = totalAmount
        self.recordCount = recordCount
        self.sharePct = sharePct
    }
}

public struct ICostRecordItem: Codable, Sendable, Equatable, Identifiable {
    public var id: String { pKey }
    public var pKey: String
    public var recordType: String
    public var price: String
    public var currency: String
    public var categoryTitle: String
    public var remark: String
    public var accountName: String
    public var bookTitle: String
    public var tags: [String]
    public var occurredAt: Date

    enum CodingKeys: String, CodingKey {
        case pKey = "p_key"
        case recordType = "record_type"
        case price
        case currency
        case categoryTitle = "category_title"
        case remark
        case accountName = "account_name"
        case bookTitle = "book_title"
        case tags
        case occurredAt = "occurred_at"
    }
}

public struct ICostState: Codable, Sendable, Equatable {
    public var isEnabled: Bool
    public var hasData: Bool
    public var agentOnline: Bool
    public var syncedAt: Date?
    public var lastCheckedAt: Date?
    public var deviceName: String
    public var icostVersion: String
    public var recordCount: Int
    public var bookCount: Int
    public var accountCount: Int
    public var categoryCount: Int
    public var dateRangeStart: String
    public var dateRangeEnd: String
    public var currentMonthLabel: String
    public var currentMonthExpense: String
    public var currentMonthIncome: String
    public var lastMonthExpense: String
    public var lastMonthIncome: String
    public var netAssets: String
    public var books: [ICostBookItem]
    public var topCategoriesCurrentMonth: [ICostCategorySummary]
    public var recentRecords: [ICostRecordItem]
    public var syncToken: String

    enum CodingKeys: String, CodingKey {
        case isEnabled = "is_enabled"
        case hasData = "has_data"
        case agentOnline = "agent_online"
        case syncedAt = "synced_at"
        case lastCheckedAt = "last_checked_at"
        case deviceName = "device_name"
        case icostVersion = "icost_version"
        case recordCount = "record_count"
        case bookCount = "book_count"
        case accountCount = "account_count"
        case categoryCount = "category_count"
        case dateRangeStart = "date_range_start"
        case dateRangeEnd = "date_range_end"
        case currentMonthLabel = "current_month_label"
        case currentMonthExpense = "current_month_expense"
        case currentMonthIncome = "current_month_income"
        case lastMonthExpense = "last_month_expense"
        case lastMonthIncome = "last_month_income"
        case netAssets = "net_assets"
        case books
        case topCategoriesCurrentMonth = "top_categories_current_month"
        case recentRecords = "recent_records"
        case syncToken = "sync_token"
    }

    public init(
        isEnabled: Bool = false,
        hasData: Bool = false,
        agentOnline: Bool = false,
        syncedAt: Date? = nil,
        lastCheckedAt: Date? = nil,
        deviceName: String = "",
        icostVersion: String = "",
        recordCount: Int = 0,
        bookCount: Int = 0,
        accountCount: Int = 0,
        categoryCount: Int = 0,
        dateRangeStart: String = "",
        dateRangeEnd: String = "",
        currentMonthLabel: String = "",
        currentMonthExpense: String = "0.00",
        currentMonthIncome: String = "0.00",
        lastMonthExpense: String = "0.00",
        lastMonthIncome: String = "0.00",
        netAssets: String = "0.00",
        books: [ICostBookItem] = [],
        topCategoriesCurrentMonth: [ICostCategorySummary] = [],
        recentRecords: [ICostRecordItem] = [],
        syncToken: String = ""
    ) {
        self.isEnabled = isEnabled
        self.hasData = hasData
        self.agentOnline = agentOnline
        self.syncedAt = syncedAt
        self.lastCheckedAt = lastCheckedAt
        self.deviceName = deviceName
        self.icostVersion = icostVersion
        self.recordCount = recordCount
        self.bookCount = bookCount
        self.accountCount = accountCount
        self.categoryCount = categoryCount
        self.dateRangeStart = dateRangeStart
        self.dateRangeEnd = dateRangeEnd
        self.currentMonthLabel = currentMonthLabel
        self.currentMonthExpense = currentMonthExpense
        self.currentMonthIncome = currentMonthIncome
        self.lastMonthExpense = lastMonthExpense
        self.lastMonthIncome = lastMonthIncome
        self.netAssets = netAssets
        self.books = books
        self.topCategoriesCurrentMonth = topCategoriesCurrentMonth
        self.recentRecords = recentRecords
        self.syncToken = syncToken
    }
}

// MARK: - Skills Models

public enum SkillSourceType: String, Codable, Sendable {
    case official
    case community
    case custom

    public var displayLabel: String {
        switch self {
        case .official: return "官方"
        case .community: return "社区"
        case .custom: return "自建"
        }
    }
}

public enum SkillCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case document
    case writing
    case productivity
    case research
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .document: return "文档处理"
        case .writing: return "写作润色"
        case .productivity: return "效率工作流"
        case .research: return "信息研读"
        case .custom: return "通用自建"
        }
    }
}

public struct SkillReferenceFile: Codable, Sendable, Equatable, Identifiable {
    public var id: String { name }
    public let name: String
    public let content: String

    public init(name: String, content: String) {
        self.name = name
        self.content = content
    }
}

public struct NomiSkill: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let slug: String
    public let displayName: String
    public let description: String
    public let icon: String
    public let category: SkillCategory
    public let sourceType: SkillSourceType
    public let sourceURL: String
    public let author: String
    public let version: String
    public let instructionsMarkdown: String
    public let references: [SkillReferenceFile]
    public let tools: [String]
    public let toolLabels: [String]
    public let hasUnsupportedScripts: Bool
    public let unsupportedScripts: [String]
    public var isEnabled: Bool
    public let usageCount: Int
    public let lastUsedAt: Date?
    public let createdAt: Date
    public let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case slug
        case displayName = "display_name"
        case description
        case icon
        case category
        case sourceType = "source_type"
        case sourceURL = "source_url"
        case author
        case version
        case instructionsMarkdown = "instructions_md"
        case references
        case tools
        case toolLabels = "tool_labels"
        case hasUnsupportedScripts = "has_unsupported_scripts"
        case unsupportedScripts = "unsupported_scripts"
        case isEnabled = "is_enabled"
        case usageCount = "usage_count"
        case lastUsedAt = "last_used_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(String.self, forKey: .id)
        self.slug = try c.decode(String.self, forKey: .slug)
        self.displayName = try c.decodeIfPresent(String.self, forKey: .displayName) ?? slug
        self.description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        self.icon = try c.decodeIfPresent(String.self, forKey: .icon) ?? "wand.and.stars"
        let rawCat = try c.decodeIfPresent(String.self, forKey: .category) ?? ""
        self.category = SkillCategory(rawValue: rawCat) ?? .custom
        let rawSource = try c.decodeIfPresent(String.self, forKey: .sourceType) ?? ""
        self.sourceType = SkillSourceType(rawValue: rawSource) ?? .custom
        self.sourceURL = try c.decodeIfPresent(String.self, forKey: .sourceURL) ?? ""
        self.author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
        self.version = try c.decodeIfPresent(String.self, forKey: .version) ?? "1.0.0"
        self.instructionsMarkdown = try c.decodeIfPresent(String.self, forKey: .instructionsMarkdown) ?? ""
        self.references = try c.decodeIfPresent([SkillReferenceFile].self, forKey: .references) ?? []
        self.tools = try c.decodeIfPresent([String].self, forKey: .tools) ?? []
        self.toolLabels = try c.decodeIfPresent([String].self, forKey: .toolLabels) ?? []
        self.hasUnsupportedScripts = try c.decodeIfPresent(Bool.self, forKey: .hasUnsupportedScripts) ?? false
        self.unsupportedScripts = try c.decodeIfPresent([String].self, forKey: .unsupportedScripts) ?? []
        self.isEnabled = try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        self.usageCount = try c.decodeIfPresent(Int.self, forKey: .usageCount) ?? 0
        self.lastUsedAt = try c.decodeIfPresent(Date.self, forKey: .lastUsedAt)
        self.createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        self.updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

public struct SkillDraft: Codable, Sendable, Equatable {
    public var slug: String
    public var displayName: String
    public var description: String
    public var icon: String
    public var category: SkillCategory
    public var instructionsMarkdown: String
    public var tools: [String]

    enum CodingKeys: String, CodingKey {
        case slug
        case displayName = "display_name"
        case description
        case icon
        case category
        case instructionsMarkdown = "instructions_md"
        case tools
    }

    public init(
        slug: String,
        displayName: String,
        description: String,
        icon: String = "wand.and.stars",
        category: SkillCategory = .custom,
        instructionsMarkdown: String,
        tools: [String] = []
    ) {
        self.slug = slug
        self.displayName = displayName
        self.description = description
        self.icon = icon
        self.category = category
        self.instructionsMarkdown = instructionsMarkdown
        self.tools = tools
    }
}

public struct SkillGenerateMessage: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let role: String
    public let content: String

    enum CodingKeys: String, CodingKey {
        case role
        case content
    }

    public init(id: String = UUID().uuidString, role: String, content: String) {
        self.id = id
        self.role = role
        self.content = content
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = UUID().uuidString
        self.role = try c.decode(String.self, forKey: .role)
        self.content = try c.decode(String.self, forKey: .content)
    }
}

public struct SkillGenerateResponse: Codable, Sendable, Equatable {
    public let reply: String
    public let draft: SkillDraft
}

public struct SkillImportPreview: Codable, Sendable, Equatable {
    public var slug: String
    public var displayName: String
    public var description: String
    public var icon: String
    public var category: SkillCategory
    public var instructionsMarkdown: String
    public var references: [SkillReferenceFile]
    public var tools: [String]
    public var sourceType: SkillSourceType
    public var sourceURL: String
    public var author: String
    public var version: String
    public var hasUnsupportedScripts: Bool
    public var unsupportedScripts: [String]
    public var warnings: [String]
    public var alreadyExists: Bool

    enum CodingKeys: String, CodingKey {
        case slug
        case displayName = "display_name"
        case description
        case icon
        case category
        case instructionsMarkdown = "instructions_md"
        case references
        case tools
        case sourceType = "source_type"
        case sourceURL = "source_url"
        case author
        case version
        case hasUnsupportedScripts = "has_unsupported_scripts"
        case unsupportedScripts = "unsupported_scripts"
        case warnings
        case alreadyExists = "already_exists"
    }
}

public struct MarketplaceSkill: Codable, Sendable, Equatable, Identifiable {
    public var id: String { slug }
    public let slug: String
    public let displayName: String
    public let description: String
    public let icon: String
    public let category: SkillCategory
    public let author: String
    public let version: String
    public let tags: [String]
    public let tools: [String]
    public let toolLabels: [String]
    public let sourceURL: String
    public let instructionsPreview: String
    public var installed: Bool
    public var installedSkillID: String?

    enum CodingKeys: String, CodingKey {
        case slug
        case displayName = "display_name"
        case description
        case icon
        case category
        case author
        case version
        case tags
        case tools
        case toolLabels = "tool_labels"
        case sourceURL = "source_url"
        case instructionsPreview = "instructions_preview"
        case installed
        case installedSkillID = "installed_skill_id"
    }
}

// MARK: - Music Connectors & Inline Audio Cards (Meting 4 Platforms)

public enum MusicPlatform: String, Codable, Sendable, CaseIterable, Identifiable, Hashable {
    case netease
    case tencent
    case kugou
    case kuwo

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .netease: return "网易云音乐"
        case .tencent: return "QQ 音乐"
        case .kugou: return "酷狗音乐"
        case .kuwo: return "酷我音乐"
        }
    }

    public var logoAssetName: String {
        switch self {
        case .netease: return "LogoNeteaseMusic"
        case .tencent: return "LogoQQMusic"
        case .kugou: return "LogoKugouMusic"
        case .kuwo: return "LogoKuwoMusic"
        }
    }

    public var defaultWebURL: String {
        switch self {
        case .netease: return "https://music.163.com"
        case .tencent: return "https://y.qq.com"
        case .kugou: return "https://www.kugou.com"
        case .kuwo: return "https://www.kuwo.cn"
        }
    }
}

public struct MusicTrackCard: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let platform: MusicPlatform
    public let platformName: String
    public let songID: String
    public let name: String
    public let artist: String
    public let album: String
    public let picID: String
    public let urlID: String
    public let lyricID: String
    public var coverURL: String

    enum CodingKeys: String, CodingKey {
        case id
        case platform
        case platformName = "platform_name"
        case songID = "song_id"
        case name
        case artist
        case album
        case picID = "pic_id"
        case urlID = "url_id"
        case lyricID = "lyric_id"
        case coverURL = "cover_url"
    }

    public init(
        id: String,
        platform: MusicPlatform,
        platformName: String = "",
        songID: String,
        name: String,
        artist: String = "",
        album: String = "",
        picID: String = "",
        urlID: String = "",
        lyricID: String = "",
        coverURL: String = ""
    ) {
        self.id = id
        self.platform = platform
        self.platformName = platformName.isEmpty ? platform.displayName : platformName
        self.songID = songID
        self.name = name
        self.artist = artist
        self.album = album
        self.picID = picID
        self.urlID = urlID.isEmpty ? songID : urlID
        self.lyricID = lyricID.isEmpty ? songID : lyricID
        self.coverURL = coverURL
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let platform = try c.decode(MusicPlatform.self, forKey: .platform)
        let songID = try c.decode(String.self, forKey: .songID)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? "\(platform.rawValue):\(songID)"
        self.platform = platform
        let pName = try c.decodeIfPresent(String.self, forKey: .platformName) ?? ""
        self.platformName = pName.isEmpty ? platform.displayName : pName
        self.songID = songID
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.artist = try c.decodeIfPresent(String.self, forKey: .artist) ?? ""
        self.album = try c.decodeIfPresent(String.self, forKey: .album) ?? ""
        self.picID = try c.decodeIfPresent(String.self, forKey: .picID) ?? ""
        let uID = try c.decodeIfPresent(String.self, forKey: .urlID) ?? ""
        self.urlID = uID.isEmpty ? songID : uID
        let lID = try c.decodeIfPresent(String.self, forKey: .lyricID) ?? ""
        self.lyricID = lID.isEmpty ? songID : lID
        self.coverURL = try c.decodeIfPresent(String.self, forKey: .coverURL) ?? ""
    }
}

public struct MusicPlatformConfig: Codable, Sendable, Equatable {
    public var platform: MusicPlatform
    public var displayName: String
    public var isConnected: Bool
    public var isEnabled: Bool
    public var hasCookie: Bool
    public var toolCount: Int
    public var toolNames: [String]
    public var connectedAt: Date?
    public var lastVerifiedAt: Date?
    public var lastError: String
    public var webURL: String

    enum CodingKeys: String, CodingKey {
        case platform
        case displayName = "display_name"
        case isConnected = "is_connected"
        case isEnabled = "is_enabled"
        case hasCookie = "has_cookie"
        case toolCount = "tool_count"
        case toolNames = "tool_names"
        case connectedAt = "connected_at"
        case lastVerifiedAt = "last_verified_at"
        case lastError = "last_error"
        case webURL = "web_url"
    }

    public init(
        platform: MusicPlatform,
        displayName: String? = nil,
        isConnected: Bool = false,
        isEnabled: Bool = false,
        hasCookie: Bool = false,
        toolCount: Int = 8,
        toolNames: [String] = ["search", "song", "album", "artist", "playlist", "lyric", "url", "pic"],
        connectedAt: Date? = nil,
        lastVerifiedAt: Date? = nil,
        lastError: String = "",
        webURL: String? = nil
    ) {
        self.platform = platform
        self.displayName = displayName ?? platform.displayName
        self.isConnected = isConnected
        self.isEnabled = isEnabled
        self.hasCookie = hasCookie
        self.toolCount = toolCount
        self.toolNames = toolNames
        self.connectedAt = connectedAt
        self.lastVerifiedAt = lastVerifiedAt
        self.lastError = lastError
        self.webURL = webURL ?? platform.defaultWebURL
    }
}

public struct MusicConnectorsState: Codable, Sendable, Equatable {
    public var platforms: [String: MusicPlatformConfig]

    public init(platforms: [String: MusicPlatformConfig] = [:]) {
        self.platforms = platforms
    }
}

public struct MusicPlatformConnectResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let config: MusicPlatformConfig

    public init(ok: Bool, message: String, config: MusicPlatformConfig) {
        self.ok = ok
        self.message = message
        self.config = config
    }
}

public struct MusicPlatformTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let hasCookie: Bool
    public let sampleCount: Int

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case hasCookie = "has_cookie"
        case sampleCount = "sample_count"
    }

    public init(ok: Bool, message: String, hasCookie: Bool = false, sampleCount: Int = 0) {
        self.ok = ok
        self.message = message
        self.hasCookie = hasCookie
        self.sampleCount = sampleCount
    }
}

public struct MusicPlaybackResolveResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let platform: MusicPlatform
    public let songID: String
    public let playURL: String
    public let br: Int
    public let size: Int
    public let headers: [String: String]
    public let coverURL: String
    public let lyric: String
    public let tlyric: String
    public let message: String

    enum CodingKeys: String, CodingKey {
        case ok
        case platform
        case songID = "song_id"
        case playURL = "play_url"
        case br
        case size
        case headers
        case coverURL = "cover_url"
        case lyric
        case tlyric
        case message
    }

    public init(
        ok: Bool,
        platform: MusicPlatform,
        songID: String,
        playURL: String = "",
        br: Int = -1,
        size: Int = 0,
        headers: [String: String] = [:],
        coverURL: String = "",
        lyric: String = "",
        tlyric: String = "",
        message: String = ""
    ) {
        self.ok = ok
        self.platform = platform
        self.songID = songID
        self.playURL = playURL
        self.br = br
        self.size = size
        self.headers = headers
        self.coverURL = coverURL
        self.lyric = lyric
        self.tlyric = tlyric
        self.message = message
    }
}

public struct MusicLyricResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let platform: MusicPlatform
    public let lyricID: String
    public let lyric: String
    public let tlyric: String
    public let message: String

    enum CodingKeys: String, CodingKey {
        case ok
        case platform
        case lyricID = "lyric_id"
        case lyric
        case tlyric
        case message
    }

    public init(
        ok: Bool,
        platform: MusicPlatform,
        lyricID: String,
        lyric: String = "",
        tlyric: String = "",
        message: String = ""
    ) {
        self.ok = ok
        self.platform = platform
        self.lyricID = lyricID
        self.lyric = lyric
        self.tlyric = tlyric
        self.message = message
    }
}

public struct LrcLyricLine: Sendable, Identifiable, Equatable {
    public let id: Int
    public let time: Double?
    public let text: String
    public var translation: String?

    public init(id: Int, time: Double?, text: String, translation: String? = nil) {
        self.id = id
        self.time = time
        self.text = text
        self.translation = translation
    }
}
// Note: LrcLyricParser moved to Services/LrcLyricParser.swift

// MARK: - VOD Media Sources & Playback

public struct VodSourceConfig: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public var name: String
    public var baseURL: String
    public var protocolType: String
    public var isEnabled: Bool
    public var sortOrder: Int
    public var customHeaders: [String: String]
    public var lastTestedAt: Date?
    public var lastTestOK: Bool?
    public var lastTestMessage: String
    public let createdAt: Date
    public var updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case baseURL = "base_url"
        case protocolType = "protocol"
        case isEnabled = "is_enabled"
        case sortOrder = "sort_order"
        case customHeaders = "custom_headers"
        case lastTestedAt = "last_tested_at"
        case lastTestOK = "last_test_ok"
        case lastTestMessage = "last_test_message"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct VodSourcesState: Codable, Sendable, Equatable {
    public var sources: [VodSourceConfig]
    public var enabledCount: Int

    enum CodingKeys: String, CodingKey {
        case sources
        case enabledCount = "enabled_count"
    }

    public init(sources: [VodSourceConfig] = [], enabledCount: Int = 0) {
        self.sources = sources
        self.enabledCount = enabledCount
    }
}

public struct VodSourceTestResult: Codable, Sendable, Equatable {
    public let ok: Bool
    public let message: String
    public let totalItems: Int
    public let sampleTitle: String
    public let latencyMs: Int
    public let hasDirectM3U8: Bool

    enum CodingKeys: String, CodingKey {
        case ok
        case message
        case totalItems = "total_items"
        case sampleTitle = "sample_title"
        case latencyMs = "latency_ms"
        case hasDirectM3U8 = "has_direct_m3u8"
    }
}

public struct VodEpisode: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let index: Int
    public let name: String
    public let url: String

    public var id: String { "\(index):\(url)" }

    public init(index: Int, name: String, url: String) {
        self.index = index
        self.name = name
        self.url = url
    }
}

public struct VodPlayLine: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let name: String
    public let isDirectStream: Bool
    public let episodes: [VodEpisode]

    public var id: String { name }

    enum CodingKeys: String, CodingKey {
        case name
        case isDirectStream = "is_direct_stream"
        case episodes
    }

    public init(name: String, isDirectStream: Bool = true, episodes: [VodEpisode] = []) {
        self.name = name
        self.isDirectStream = isDirectStream
        self.episodes = episodes
    }
}

public struct VodAlternateSource: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let sourceID: String
    public let sourceName: String
    public let vodID: String
    public let remarks: String
    public let playableLineName: String
    public let episodeCount: Int
    public let playLines: [VodPlayLine]

    public var id: String { "\(sourceID):\(vodID)" }

    enum CodingKeys: String, CodingKey {
        case sourceID = "source_id"
        case sourceName = "source_name"
        case vodID = "vod_id"
        case remarks
        case playableLineName = "playable_line_name"
        case episodeCount = "episode_count"
        case playLines = "play_lines"
    }
}

public struct VodMediaCard: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let sourceID: String
    public let sourceName: String
    public let vodID: String
    public let title: String
    public let coverURL: String
    public let typeName: String
    public let year: String
    public let area: String
    public let remarks: String
    public let actor: String
    public let director: String
    public let blurb: String
    public let playableLineName: String
    public let episodeCount: Int
    public let firstEpisodeName: String
    public let firstEpisodeURL: String
    public let playLines: [VodPlayLine]
    public let alternateSources: [VodAlternateSource]

    enum CodingKeys: String, CodingKey {
        case id
        case sourceID = "source_id"
        case sourceName = "source_name"
        case vodID = "vod_id"
        case title
        case coverURL = "cover_url"
        case typeName = "type_name"
        case year
        case area
        case remarks
        case actor
        case director
        case blurb
        case playableLineName = "playable_line_name"
        case episodeCount = "episode_count"
        case firstEpisodeName = "first_episode_name"
        case firstEpisodeURL = "first_episode_url"
        case playLines = "play_lines"
        case alternateSources = "alternate_sources"
    }

    public init(
        id: String,
        sourceID: String,
        sourceName: String,
        vodID: String,
        title: String,
        coverURL: String = "",
        typeName: String = "",
        year: String = "",
        area: String = "",
        remarks: String = "",
        actor: String = "",
        director: String = "",
        blurb: String = "",
        playableLineName: String = "",
        episodeCount: Int = 0,
        firstEpisodeName: String = "",
        firstEpisodeURL: String = "",
        playLines: [VodPlayLine] = [],
        alternateSources: [VodAlternateSource] = []
    ) {
        self.id = id
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.vodID = vodID
        self.title = title
        self.coverURL = coverURL
        self.typeName = typeName
        self.year = year
        self.area = area
        self.remarks = remarks
        self.actor = actor
        self.director = director
        self.blurb = blurb
        self.playableLineName = playableLineName
        self.episodeCount = episodeCount
        self.firstEpisodeName = firstEpisodeName
        self.firstEpisodeURL = firstEpisodeURL
        self.playLines = playLines
        self.alternateSources = alternateSources
    }
}

public struct VodSearchResult: Codable, Sendable, Equatable {
    public let query: String
    public let items: [VodMediaCard]
    public let sourceErrors: [String: String]

    enum CodingKeys: String, CodingKey {
        case query
        case items
        case sourceErrors = "source_errors"
    }
}

public struct VodDetailResult: Codable, Sendable, Equatable {
    public let item: VodMediaCard
}

public struct VodWatchHistoryItem: Codable, Sendable, Identifiable, Equatable, Hashable {
    public let id: String
    public let sourceID: String
    public let sourceName: String
    public let vodID: String
    public let vodName: String
    public let vodPic: String
    public let lineName: String
    public let episodeName: String
    public let episodeIndex: Int
    public let episodeURL: String
    public let positionSeconds: Double
    public let durationSeconds: Double
    public let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case sourceID = "source_id"
        case sourceName = "source_name"
        case vodID = "vod_id"
        case vodName = "vod_name"
        case vodPic = "vod_pic"
        case lineName = "line_name"
        case episodeName = "episode_name"
        case episodeIndex = "episode_index"
        case episodeURL = "episode_url"
        case positionSeconds = "position_seconds"
        case durationSeconds = "duration_seconds"
        case updatedAt = "updated_at"
    }
}

public struct VodWatchHistoryUpsertPayload: Encodable, Sendable {
    public let sourceID: String
    public let sourceName: String
    public let vodID: String
    public let vodName: String
    public let vodPic: String
    public let lineName: String
    public let episodeName: String
    public let episodeIndex: Int
    public let episodeURL: String
    public let positionSeconds: Double
    public let durationSeconds: Double

    enum CodingKeys: String, CodingKey {
        case sourceID = "source_id"
        case sourceName = "source_name"
        case vodID = "vod_id"
        case vodName = "vod_name"
        case vodPic = "vod_pic"
        case lineName = "line_name"
        case episodeName = "episode_name"
        case episodeIndex = "episode_index"
        case episodeURL = "episode_url"
        case positionSeconds = "position_seconds"
        case durationSeconds = "duration_seconds"
    }

    public init(
        sourceID: String,
        sourceName: String,
        vodID: String,
        vodName: String,
        vodPic: String,
        lineName: String,
        episodeName: String,
        episodeIndex: Int,
        episodeURL: String,
        positionSeconds: Double,
        durationSeconds: Double
    ) {
        self.sourceID = sourceID
        self.sourceName = sourceName
        self.vodID = vodID
        self.vodName = vodName
        self.vodPic = vodPic
        self.lineName = lineName
        self.episodeName = episodeName
        self.episodeIndex = episodeIndex
        self.episodeURL = episodeURL
        self.positionSeconds = positionSeconds
        self.durationSeconds = durationSeconds
    }
}
