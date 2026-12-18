import Foundation

public enum MessageRole: String, Codable, Sendable {
    case user
    case assistant
    case system
    case briefing
}

public struct NomiClientAction: Codable, Sendable, Equatable, Identifiable {
    public var id: String { "\(action)-\(title)-\(startAt ?? "")" }
    public let action: String
    public let title: String
    public let startAt: String?
    public let endAt: String?
    public let notes: String?

    enum CodingKeys: String, CodingKey {
        case action
        case title
        case startAt = "start_at"
        case endAt = "end_at"
        case notes
    }

    public init(action: String, title: String, startAt: String? = nil, endAt: String? = nil, notes: String? = nil) {
        self.action = action
        self.title = title
        self.startAt = startAt
        self.endAt = endAt
        self.notes = notes
    }
}

public struct MessageMetadata: Codable, Sendable, Equatable {
    public var clientActions: [NomiClientAction]?
    public var memoryIDs: [String]?

    enum CodingKeys: String, CodingKey {
        case clientActions = "client_actions"
        case memoryIDs = "memory_ids"
    }

    public init(clientActions: [NomiClientAction]? = nil, memoryIDs: [String]? = nil) {
        self.clientActions = clientActions
        self.memoryIDs = memoryIDs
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

public enum MemoryCategory: String, Codable, Sendable, CaseIterable, Identifiable {
    case preference
    case fact
    case person
    case project

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .preference: return "偏好"
        case .fact: return "事实"
        case .person: return "人物"
        case .project: return "项目"
        }
    }
}

public struct MemoryItem: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public var category: MemoryCategory
    public var content: String
    public var importance: Int
    public let sourceMessageID: String?
    public let createdAt: Date
    public let updatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case category
        case content
        case importance
        case sourceMessageID = "source_message_id"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

public struct Briefing: Codable, Sendable, Identifiable, Equatable {
    public let id: String
    public let briefingDate: String
    public let title: String
    public let summaryMarkdown: String
    public let highlights: [String]
    public var isRead: Bool
    public let generatedAt: Date

    enum CodingKeys: String, CodingKey {
        case id
        case briefingDate = "briefing_date"
        case title
        case summaryMarkdown = "summary_markdown"
        case highlights
        case isRead = "is_read"
        case generatedAt = "generated_at"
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
    public var pushWebhookURL: String

    enum CodingKeys: String, CodingKey {
        case userName = "user_name"
        case timezone
        case briefingHour = "briefing_hour"
        case briefingMinute = "briefing_minute"
        case pushWebhookURL = "push_webhook_url"
    }

    public init(
        userName: String = "朋友",
        timezone: String = TimeZone.current.identifier,
        briefingHour: Int = 8,
        briefingMinute: Int = 0,
        pushWebhookURL: String = ""
    ) {
        self.userName = userName
        self.timezone = timezone
        self.briefingHour = briefingHour
        self.briefingMinute = briefingMinute
        self.pushWebhookURL = pushWebhookURL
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
