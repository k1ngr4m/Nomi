import Foundation

public enum NomiAPIError: LocalizedError, Sendable {
    case invalidURL
    case unauthorized
    case serverError(statusCode: Int, message: String)
    case decodingError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "服务器地址格式无效，请检查设置。"
        case .unauthorized:
            return "Access Token 验证失败，请检查设置中的连接凭证。"
        case let .serverError(code, msg):
            return "服务器返回错误 (\(code))：\(msg)"
        case let .decodingError(msg):
            return "数据解析失败：\(msg)"
        }
    }
}

public enum StreamSSEChunk: Sendable {
    case userMessage(StreamMessage)
    case delta(String)
    case memoriesExtracted([MemoryItem])
    case done(StreamMessage)
}

public actor NomiAPIClient {
    private var baseURL: String
    private var accessToken: String
    private let session: URLSession

    public init(
        baseURL: String = "http://127.0.0.1:8000",
        accessToken: String = "nomi-dev-token",
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.accessToken = accessToken
        self.session = session
    }

    public func updateCredentials(baseURL: String, accessToken: String) {
        self.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        self.accessToken = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeRequest(path: String, method: String = "GET", body: Data? = nil) throws -> URLRequest {
        let normalizedBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard let url = URL(string: normalizedBase + path) else {
            throw NomiAPIError.invalidURL
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 90
        if !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        return request
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
        do {
            return try NomiJSON.makeDecoder().decode(T.self, from: data)
        } catch {
            throw NomiAPIError.decodingError(error.localizedDescription)
        }
    }

    // MARK: - Health

    public func checkHealth() async throws -> HealthStatus {
        let req = try makeRequest(path: "/api/health")
        return try await send(req)
    }

    // MARK: - Stream

    public func fetchMessages(limit: Int = 60, beforeID: String? = nil) async throws -> [StreamMessage] {
        var path = "/api/stream/messages?limit=\(limit)"
        if let beforeID {
            path += "&before_id=\(beforeID)"
        }
        let req = try makeRequest(path: path)
        return try await send(req)
    }

    public func sendMessageStream(
        content: String,
        providerID: String? = nil
    ) -> AsyncThrowingStream<StreamSSEChunk, Error> {
        let baseURLSnapshot = baseURL
        let tokenSnapshot = accessToken
        let sessionSnapshot = session

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let normalizedBase = baseURLSnapshot.hasSuffix("/") ? String(baseURLSnapshot.dropLast()) : baseURLSnapshot
                    guard let url = URL(string: normalizedBase + "/api/stream/send") else {
                        throw NomiAPIError.invalidURL
                    }
                    struct Body: Encodable {
                        let content: String
                        let provider_id: String?
                        let client_timezone: String
                    }
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 120
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if !tokenSnapshot.isEmpty {
                        request.setValue("Bearer \(tokenSnapshot)", forHTTPHeaderField: "Authorization")
                    }
                    request.httpBody = try NomiJSON.makeEncoder().encode(
                        Body(content: content, provider_id: providerID, client_timezone: TimeZone.current.identifier)
                    )

                    let (bytes, response) = try await sessionSnapshot.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
                    }
                    if http.statusCode == 401 {
                        throw NomiAPIError.unauthorized
                    }
                    guard (200...299).contains(http.statusCode) else {
                        throw NomiAPIError.serverError(statusCode: http.statusCode, message: "Stream failed")
                    }

                    let decoder = NomiJSON.makeDecoder()
                    var parser = SSELineParser()
                    var lineBuffer: [UInt8] = []

                    // Iterate raw bytes so empty lines (\n\n) separating SSE events are preserved.
                    for try await byte in bytes {
                        if byte == 0x0A { // '\n'
                            let line = String(decoding: lineBuffer, as: UTF8.self)
                            lineBuffer.removeAll(keepingCapacity: true)
                            if let event = parser.feed(line: line) {
                                Self.dispatchSSE(event: event, decoder: decoder, continuation: continuation)
                            }
                        } else if byte != 0x0D { // ignore '\r'
                            lineBuffer.append(byte)
                        }
                    }
                    if !lineBuffer.isEmpty {
                        let line = String(decoding: lineBuffer, as: UTF8.self)
                        if let event = parser.feed(line: line) {
                            Self.dispatchSSE(event: event, decoder: decoder, continuation: continuation)
                        }
                    }
                    if let trailing = parser.feed(line: "") {
                        Self.dispatchSSE(event: trailing, decoder: decoder, continuation: continuation)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private static func dispatchSSE(
        event: SSEEvent,
        decoder: JSONDecoder,
        continuation: AsyncThrowingStream<StreamSSEChunk, Error>.Continuation
    ) {
        guard let data = event.data.data(using: .utf8) else { return }
        switch event.event {
        case "user_message":
            if let msg = try? decoder.decode(StreamMessage.self, from: data) {
                continuation.yield(.userMessage(msg))
            }
        case "delta":
            struct DeltaPayload: Decodable { let text: String }
            if let delta = try? decoder.decode(DeltaPayload.self, from: data) {
                continuation.yield(.delta(delta.text))
            }
        case "memories_extracted":
            struct MemPayload: Decodable { let memories: [MemoryItem] }
            if let payload = try? decoder.decode(MemPayload.self, from: data) {
                continuation.yield(.memoriesExtracted(payload.memories))
            }
        case "done":
            if let msg = try? decoder.decode(StreamMessage.self, from: data) {
                continuation.yield(.done(msg))
            }
        default:
            break
        }
    }

    // MARK: - Briefings

    public func fetchTodayBriefing() async throws -> Briefing? {
        let req = try makeRequest(path: "/api/briefings/today")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 { throw NomiAPIError.unauthorized }
        let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed == "null" || trimmed.isEmpty {
            return nil
        }
        return try NomiJSON.makeDecoder().decode(Briefing.self, from: data)
    }

    public func generateTodayBriefing(force: Bool = true) async throws -> Briefing {
        let req = try makeRequest(path: "/api/briefings/generate?force=\(force ? "true" : "false")", method: "POST")
        return try await send(req)
    }

    public func markBriefingRead(id: String) async throws -> Briefing {
        let req = try makeRequest(path: "/api/briefings/\(id)/read", method: "POST")
        return try await send(req)
    }

    // MARK: - Memories

    public func fetchMemories(query: String? = nil) async throws -> [MemoryItem] {
        var path = "/api/memories"
        if let query, !query.trimmingCharacters(in: .whitespaces).isEmpty,
           let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) {
            path += "?q=\(encoded)"
        }
        let req = try makeRequest(path: path)
        return try await send(req)
    }

    public func createMemory(category: MemoryCategory, content: String, importance: Int = 3) async throws -> MemoryItem {
        struct Body: Encodable {
            let category: String
            let content: String
            let importance: Int
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(category: category.rawValue, content: content, importance: importance)
        )
        let req = try makeRequest(path: "/api/memories", method: "POST", body: data)
        return try await send(req)
    }

    public func deleteMemory(id: String) async throws {
        let req = try makeRequest(path: "/api/memories/\(id)", method: "DELETE")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NomiAPIError.serverError(statusCode: 500, message: "Failed to delete memory")
        }
    }

    // MARK: - Calendar

    public func syncCalendarEvents(_ events: [SyncedEventPayload], replaceMissing: Bool = true) async throws {
        struct Body: Encodable {
            let events: [SyncedEventPayload]
            let replace_missing: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(events: events, replace_missing: replaceMissing)
        )
        let req = try makeRequest(path: "/api/calendar/sync", method: "POST", body: data)
        struct Resp: Decodable { let synced_count: Int }
        let _: Resp = try await send(req)
    }

    // MARK: - Settings

    public func fetchProviders() async throws -> [ModelProvider] {
        let req = try makeRequest(path: "/api/settings/providers")
        return try await send(req)
    }

    public func saveProvider(_ draft: ModelProviderDraft) async throws -> ModelProvider {
        let data = try NomiJSON.makeEncoder().encode(draft)
        let req = try makeRequest(path: "/api/settings/providers", method: "POST", body: data)
        return try await send(req)
    }

    public func updateProvider(id: String, draft: ModelProviderDraft) async throws -> ModelProvider {
        let data = try NomiJSON.makeEncoder().encode(draft)
        let req = try makeRequest(path: "/api/settings/providers/\(id)", method: "PUT", body: data)
        return try await send(req)
    }

    public func fetchProviderModels(
        providerID: String?,
        providerType: String,
        baseURL: String,
        apiKey: String
    ) async throws -> (models: [String], source: String, error: String?) {
        struct Body: Encodable {
            let provider_id: String?
            let provider_type: String
            let base_url: String
            let api_key: String
        }
        struct Resp: Decodable {
            let models: [String]
            let source: String
            let error: String?
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(provider_id: providerID, provider_type: providerType, base_url: baseURL, api_key: apiKey)
        )
        let req = try makeRequest(path: "/api/settings/providers/models", method: "POST", body: data)
        let resp: Resp = try await send(req)
        return (resp.models, resp.source, resp.error)
    }

    public func deleteProvider(id: String) async throws {
        let req = try makeRequest(path: "/api/settings/providers/\(id)", method: "DELETE")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NomiAPIError.serverError(statusCode: 500, message: "Failed to delete provider")
        }
    }

    public func fetchPreferences() async throws -> UserPreferences {
        let req = try makeRequest(path: "/api/settings/preferences")
        return try await send(req)
    }

    public func updatePreferences(_ prefs: UserPreferences) async throws -> UserPreferences {
        let data = try NomiJSON.makeEncoder().encode(prefs)
        let req = try makeRequest(path: "/api/settings/preferences", method: "PUT", body: data)
        return try await send(req)
    }

    // MARK: - Emails (IMAP)

    public func fetchEmailAccounts() async throws -> [EmailAccount] {
        let req = try makeRequest(path: "/api/emails/accounts")
        return try await send(req)
    }

    public func createEmailAccount(_ draft: EmailAccountDraft) async throws -> EmailAccount {
        let data = try NomiJSON.makeEncoder().encode(draft)
        let req = try makeRequest(path: "/api/emails/accounts", method: "POST", body: data)
        return try await send(req)
    }

    public func updateEmailAccount(id: String, draft: EmailAccountDraft) async throws -> EmailAccount {
        let data = try NomiJSON.makeEncoder().encode(draft)
        let req = try makeRequest(path: "/api/emails/accounts/\(id)", method: "PUT", body: data)
        return try await send(req)
    }

    public func deleteEmailAccount(id: String) async throws {
        let req = try makeRequest(path: "/api/emails/accounts/\(id)", method: "DELETE")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NomiAPIError.serverError(statusCode: 500, message: "Failed to delete email account")
        }
    }

    public func testEmailAccount(id: String) async throws -> EmailTestResult {
        let req = try makeRequest(path: "/api/emails/accounts/\(id)/test", method: "POST")
        return try await send(req)
    }

    public func syncEmails(accountID: String? = nil) async throws -> EmailSyncResult {
        var path = "/api/emails/sync"
        if let accountID {
            path += "?account_id=\(accountID)"
        }
        let req = try makeRequest(path: path, method: "POST")
        return try await send(req)
    }

    public func fetchRecentEmails(limit: Int = 20) async throws -> [SyncedEmail] {
        let req = try makeRequest(path: "/api/emails/recent?limit=\(limit)")
        return try await send(req)
    }

    // MARK: - SMS (iOS Shortcuts Webhook)

    public func fetchRecentSMS(limit: Int = 30) async throws -> [SyncedSMS] {
        let req = try makeRequest(path: "/api/sms/recent?limit=\(limit)")
        return try await send(req)
    }

    public func ingestSMS(sender: String, body: String, source: String = "ios_shortcut") async throws -> SyncedSMS {
        struct Body: Encodable {
            let sender: String
            let body: String
            let source: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(sender: sender, body: body, source: source))
        let req = try makeRequest(path: "/api/sms/ingest", method: "POST", body: data)
        return try await send(req)
    }

    public func ingestTestSMS(sender: String, body: String) async throws -> SyncedSMS {
        try await ingestSMS(sender: sender, body: body, source: "app_test")
    }

    public func deleteSMS(id: String) async throws {
        let req = try makeRequest(path: "/api/sms/\(id)", method: "DELETE")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NomiAPIError.serverError(statusCode: 500, message: "Failed to delete SMS")
        }
    }

    // MARK: - Location

    public func fetchLatestLocation() async throws -> LocationSnapshot? {
        let req = try makeRequest(path: "/api/location/latest")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 404 {
            return nil
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
        do {
            return try NomiJSON.makeDecoder().decode(LocationSnapshot.self, from: data)
        } catch {
            throw NomiAPIError.decodingError(error.localizedDescription)
        }
    }

    public func fetchLocationHistory(limit: Int = 20) async throws -> [LocationSnapshot] {
        let req = try makeRequest(path: "/api/location/history?limit=\(limit)")
        return try await send(req)
    }

    public func updateLocation(_ draft: LocationUpdateDraft) async throws -> LocationSnapshot {
        let data = try NomiJSON.makeEncoder().encode(draft)
        let req = try makeRequest(path: "/api/location/update", method: "POST", body: data)
        return try await send(req)
    }

    public func deleteLocationSnapshot(id: String) async throws {
        let req = try makeRequest(path: "/api/location/\(id)", method: "DELETE")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NomiAPIError.serverError(statusCode: 500, message: "Failed to delete location snapshot")
        }
    }
}
