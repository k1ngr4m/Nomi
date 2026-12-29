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
            return "登录已失效或凭据无效，请重新登录。"
        case let .serverError(_, msg):
            return msg
        case let .decodingError(msg):
            return "数据解析失败：\(msg)"
        }
    }
}

public enum StreamSSEChunk: Sendable {
    case userMessage(StreamMessage)
    case skillActivated([UsedSkillSummary])
    case artifactCreated(GeneratedArtifact)
    case musicTracks([MusicTrackCard])
    case vodItems([VodMediaCard])
    case delta(String)
    case memoriesExtracted([MemoryItem])
    case done(StreamMessage)
}

public enum StreamSyncEvent: Sendable {
    case connected
    case userMessage(StreamMessage)
    case assistantStart(turnID: String, createdAt: Date)
    case turnSnapshot(
        turnID: String,
        content: String,
        usedSkills: [UsedSkillSummary],
        artifacts: [GeneratedArtifact],
        musicTracks: [MusicTrackCard],
        vodItems: [VodMediaCard],
        createdAt: Date
    )
    case skillActivated(turnID: String, skills: [UsedSkillSummary])
    case artifactCreated(turnID: String, artifact: GeneratedArtifact)
    case musicTracks(turnID: String, tracks: [MusicTrackCard])
    case vodItems(turnID: String, items: [VodMediaCard])
    case delta(turnID: String, text: String)
    case done(turnID: String, message: StreamMessage)
    case messageDeleted(id: String)
    case memoriesExtracted([MemoryItem])
    case resyncRequired
}

public actor NomiAPIClient {
    private var baseURL: String
    private var accessToken: String
    private let session: URLSession
    private var _eventStreamSession: URLSession?
    private let clientSyncID: String

    public init(
        baseURL: String = NomiServerDefaults.serverURL,
        accessToken: String = "",
        session: URLSession = .shared
    ) {
        self.baseURL = baseURL
        self.accessToken = accessToken
        self.session = session
        self.clientSyncID = UUID().uuidString
    }

    private func getEventStreamSession() -> URLSession {
        if let existing = _eventStreamSession {
            return existing
        }
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 3600
        config.timeoutIntervalForResource = 0
        config.waitsForConnectivity = true
        let created = URLSession(configuration: config)
        _eventStreamSession = created
        return created
    }

    public func invalidate() {
        _eventStreamSession?.invalidateAndCancel()
        _eventStreamSession = nil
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

    private func sendEmpty(_ request: URLRequest, fallbackMessage: String = "Request failed") async throws {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(
                statusCode: http.statusCode,
                message: msg.isEmpty ? fallbackMessage : msg
            )
        }
    }

    private func makePathWithQuery(_ basePath: String, items: [URLQueryItem]) -> String {
        guard !items.isEmpty else { return basePath }
        var comps = URLComponents()
        comps.path = basePath
        comps.queryItems = items
        return comps.string ?? basePath
    }

    private static func extractServerErrorMessage(data: Data, statusCode: Int) -> String {
        struct ErrorDetail: Decodable {
            let detail: String
        }
        if let parsed = try? JSONDecoder().decode(ErrorDetail.self, from: data),
           !parsed.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return parsed.detail
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            return raw
        }
        return HTTPURLResponse.localizedString(forStatusCode: statusCode)
    }

    private func send<T: Decodable>(_ request: URLRequest) async throws -> T {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: 401)
            if request.url?.path.hasPrefix("/api/auth/") == true {
                throw NomiAPIError.serverError(statusCode: 401, message: msg)
            }
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
        do {
            return try NomiJSON.makeDecoder().decode(T.self, from: data)
        } catch {
            throw NomiAPIError.decodingError(error.localizedDescription)
        }
    }

    // MARK: - Auth

    public func register(
        email: String?,
        username: String?,
        password: String,
        displayName: String = "",
        deviceName: String = "",
        deviceProfile: DeviceProfile? = nil
    ) async throws -> AuthResponse {
        struct Body: Encodable {
            let email: String?
            let username: String?
            let password: String
            let display_name: String
            let device_name: String
            let device_id: String
            let device_type: String
            let model_name: String
            let os_name: String
            let os_version: String
        }
        let body = Body(
            email: email?.isEmpty == true ? nil : email,
            username: username?.isEmpty == true ? nil : username,
            password: password,
            display_name: displayName,
            device_name: deviceProfile?.deviceName ?? deviceName,
            device_id: deviceProfile?.deviceID ?? "",
            device_type: deviceProfile?.deviceType.rawValue ?? "",
            model_name: deviceProfile?.modelName ?? "",
            os_name: deviceProfile?.osName ?? "",
            os_version: deviceProfile?.osVersion ?? ""
        )
        let data = try NomiJSON.makeEncoder().encode(body)
        let req = try makeRequest(path: "/api/auth/register", method: "POST", body: data)
        return try await send(req)
    }

    public func login(
        identifier: String,
        password: String,
        deviceName: String = "",
        deviceProfile: DeviceProfile? = nil
    ) async throws -> AuthResponse {
        struct Body: Encodable {
            let identifier: String
            let password: String
            let device_name: String
            let device_id: String
            let device_type: String
            let model_name: String
            let os_name: String
            let os_version: String
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(
                identifier: identifier,
                password: password,
                device_name: deviceProfile?.deviceName ?? deviceName,
                device_id: deviceProfile?.deviceID ?? "",
                device_type: deviceProfile?.deviceType.rawValue ?? "",
                model_name: deviceProfile?.modelName ?? "",
                os_name: deviceProfile?.osName ?? "",
                os_version: deviceProfile?.osVersion ?? ""
            )
        )
        let req = try makeRequest(path: "/api/auth/login", method: "POST", body: data)
        return try await send(req)
    }

    public func loginWithApple(
        identityToken: String,
        fullName: String = "",
        email: String? = nil,
        deviceName: String = "",
        deviceProfile: DeviceProfile? = nil
    ) async throws -> AuthResponse {
        struct Body: Encodable {
            let identity_token: String
            let full_name: String
            let email: String?
            let device_name: String
            let device_id: String
            let device_type: String
            let model_name: String
            let os_name: String
            let os_version: String
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(
                identity_token: identityToken,
                full_name: fullName,
                email: email?.isEmpty == true ? nil : email,
                device_name: deviceProfile?.deviceName ?? deviceName,
                device_id: deviceProfile?.deviceID ?? "",
                device_type: deviceProfile?.deviceType.rawValue ?? "",
                model_name: deviceProfile?.modelName ?? "",
                os_name: deviceProfile?.osName ?? "",
                os_version: deviceProfile?.osVersion ?? ""
            )
        )
        let req = try makeRequest(path: "/api/auth/apple", method: "POST", body: data)
        return try await send(req)
    }

    public func fetchCurrentUser() async throws -> NomiUser {
        let req = try makeRequest(path: "/api/auth/me")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
        return try NomiJSON.makeDecoder().decode(NomiUser.self, from: data)
    }

    public func logout() async throws {
        let req = try makeRequest(path: "/api/auth/logout", method: "POST")
        let (_, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode) || http.statusCode == 401 else {
            throw NomiAPIError.serverError(statusCode: 500, message: "退出登录失败")
        }
    }

    public func changePassword(currentPassword: String, newPassword: String) async throws -> NomiUser {
        struct Body: Encodable {
            let current_password: String
            let new_password: String
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(current_password: currentPassword, new_password: newPassword)
        )
        let req = try makeRequest(path: "/api/auth/change-password", method: "POST", body: data)
        return try await send(req)
    }

    public func rotateShortcutToken() async throws -> String {
        let req = try makeRequest(path: "/api/auth/shortcut-token/rotate", method: "POST")
        let resp: ShortcutTokenResponse = try await send(req)
        return resp.shortcutToken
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

    public func deleteStreamMessage(id: String) async throws {
        var req = try makeRequest(path: "/api/stream/messages/\(id)", method: "DELETE")
        req.setValue(clientSyncID, forHTTPHeaderField: "X-Nomi-Client-Id")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 { throw NomiAPIError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    public func sendMessageStream(
        content: String,
        attachments: [StreamAttachmentInput] = [],
        providerID: String? = nil,
        explicitSkillSlugs: [String] = [],
        replyToMessageID: String? = nil
    ) -> AsyncThrowingStream<StreamSSEChunk, Error> {
        let baseURLSnapshot = baseURL
        let tokenSnapshot = accessToken
        let sessionSnapshot = session
        let clientIDSnapshot = clientSyncID

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let normalizedBase = baseURLSnapshot.hasSuffix("/") ? String(baseURLSnapshot.dropLast()) : baseURLSnapshot
                    guard let url = URL(string: normalizedBase + "/api/stream/send") else {
                        throw NomiAPIError.invalidURL
                    }
                    struct Body: Encodable {
                        let content: String
                        let attachments: [StreamAttachmentInput]
                        let provider_id: String?
                        let client_timezone: String
                        let explicit_skill_slugs: [String]
                        let reply_to_message_id: String?
                    }
                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = 120
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    request.setValue(clientIDSnapshot, forHTTPHeaderField: "X-Nomi-Client-Id")
                    if !tokenSnapshot.isEmpty {
                        request.setValue("Bearer \(tokenSnapshot)", forHTTPHeaderField: "Authorization")
                    }
                    request.httpBody = try NomiJSON.makeEncoder().encode(
                        Body(
                            content: content,
                            attachments: attachments,
                            provider_id: providerID,
                            client_timezone: TimeZone.current.identifier,
                            explicit_skill_slugs: explicitSkillSlugs,
                            reply_to_message_id: replyToMessageID
                        )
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
        case "skill_activated":
            struct SkillPayload: Decodable { let skills: [UsedSkillSummary] }
            if let payload = try? decoder.decode(SkillPayload.self, from: data) {
                continuation.yield(.skillActivated(payload.skills))
            }
        case "artifact_created":
            if let artifact = try? decoder.decode(GeneratedArtifact.self, from: data) {
                continuation.yield(.artifactCreated(artifact))
            }
        case "music_tracks":
            struct MusicPayload: Decodable { let tracks: [MusicTrackCard] }
            if let payload = try? decoder.decode(MusicPayload.self, from: data) {
                continuation.yield(.musicTracks(payload.tracks))
            }
        case "vod_items":
            struct VodPayload: Decodable { let items: [VodMediaCard] }
            if let payload = try? decoder.decode(VodPayload.self, from: data) {
                continuation.yield(.vodItems(payload.items))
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

    public func subscribeStreamEvents() -> AsyncThrowingStream<StreamSyncEvent, Error> {
        let baseURLSnapshot = baseURL
        let tokenSnapshot = accessToken
        let sessionSnapshot = getEventStreamSession()
        let clientIDSnapshot = clientSyncID

        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let normalizedBase = baseURLSnapshot.hasSuffix("/") ? String(baseURLSnapshot.dropLast()) : baseURLSnapshot
                    var components = URLComponents(string: normalizedBase + "/api/stream/events")
                    components?.queryItems = [URLQueryItem(name: "client_id", value: clientIDSnapshot)]
                    guard let url = components?.url else {
                        throw NomiAPIError.invalidURL
                    }

                    var request = URLRequest(url: url)
                    request.httpMethod = "GET"
                    request.timeoutInterval = 3600
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    if !tokenSnapshot.isEmpty {
                        request.setValue("Bearer \(tokenSnapshot)", forHTTPHeaderField: "Authorization")
                    }

                    let (bytes, response) = try await sessionSnapshot.bytes(for: request)
                    guard let http = response as? HTTPURLResponse else {
                        throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
                    }
                    if http.statusCode == 401 {
                        throw NomiAPIError.unauthorized
                    }
                    guard (200...299).contains(http.statusCode) else {
                        throw NomiAPIError.serverError(statusCode: http.statusCode, message: "Event stream failed")
                    }

                    continuation.yield(.connected)

                    let decoder = NomiJSON.makeDecoder()
                    var parser = SSELineParser()
                    var lineBuffer: [UInt8] = []

                    for try await byte in bytes {
                        if byte == 0x0A {
                            let line = String(decoding: lineBuffer, as: UTF8.self)
                            lineBuffer.removeAll(keepingCapacity: true)
                            if let event = parser.feed(line: line) {
                                Self.dispatchSyncSSE(event: event, decoder: decoder, continuation: continuation)
                            }
                        } else if byte != 0x0D {
                            lineBuffer.append(byte)
                        }
                    }
                    if !lineBuffer.isEmpty {
                        let line = String(decoding: lineBuffer, as: UTF8.self)
                        if let event = parser.feed(line: line) {
                            Self.dispatchSyncSSE(event: event, decoder: decoder, continuation: continuation)
                        }
                    }
                    if let trailing = parser.feed(line: "") {
                        Self.dispatchSyncSSE(event: trailing, decoder: decoder, continuation: continuation)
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

    private static func dispatchSyncSSE(
        event: SSEEvent,
        decoder: JSONDecoder,
        continuation: AsyncThrowingStream<StreamSyncEvent, Error>.Continuation
    ) {
        guard let data = event.data.data(using: .utf8) else { return }
        switch event.event {
        case "user_message":
            if let msg = try? decoder.decode(StreamMessage.self, from: data) {
                continuation.yield(.userMessage(msg))
            }
        case "assistant_start":
            struct StartPayload: Decodable {
                let turn_id: String
                let created_at: Date?
            }
            if let payload = try? decoder.decode(StartPayload.self, from: data) {
                continuation.yield(.assistantStart(turnID: payload.turn_id, createdAt: payload.created_at ?? Date()))
            }
        case "turn_snapshot":
            struct SnapshotPayload: Decodable {
                let turn_id: String
                let content: String
                let used_skills: [UsedSkillSummary]?
                let artifacts: [GeneratedArtifact]?
                let music_tracks: [MusicTrackCard]?
                let vod_items: [VodMediaCard]?
                let created_at: Date?
            }
            if let payload = try? decoder.decode(SnapshotPayload.self, from: data) {
                continuation.yield(
                    .turnSnapshot(
                        turnID: payload.turn_id,
                        content: payload.content,
                        usedSkills: payload.used_skills ?? [],
                        artifacts: payload.artifacts ?? [],
                        musicTracks: payload.music_tracks ?? [],
                        vodItems: payload.vod_items ?? [],
                        createdAt: payload.created_at ?? Date()
                    )
                )
            }
        case "skill_activated":
            struct SkillPayload: Decodable {
                let turn_id: String
                let skills: [UsedSkillSummary]
            }
            if let payload = try? decoder.decode(SkillPayload.self, from: data) {
                continuation.yield(.skillActivated(turnID: payload.turn_id, skills: payload.skills))
            }
        case "artifact_created":
            struct ArtifactPayload: Decodable {
                let turn_id: String
                let artifact: GeneratedArtifact
            }
            if let payload = try? decoder.decode(ArtifactPayload.self, from: data) {
                continuation.yield(.artifactCreated(turnID: payload.turn_id, artifact: payload.artifact))
            }
        case "music_tracks":
            struct MusicSyncPayload: Decodable {
                let turn_id: String
                let tracks: [MusicTrackCard]
            }
            if let payload = try? decoder.decode(MusicSyncPayload.self, from: data) {
                continuation.yield(.musicTracks(turnID: payload.turn_id, tracks: payload.tracks))
            }
        case "vod_items":
            struct VodSyncPayload: Decodable {
                let turn_id: String
                let items: [VodMediaCard]
            }
            if let payload = try? decoder.decode(VodSyncPayload.self, from: data) {
                continuation.yield(.vodItems(turnID: payload.turn_id, items: payload.items))
            }
        case "delta":
            struct DeltaPayload: Decodable {
                let turn_id: String
                let text: String
            }
            if let payload = try? decoder.decode(DeltaPayload.self, from: data) {
                continuation.yield(.delta(turnID: payload.turn_id, text: payload.text))
            }
        case "done":
            struct DonePayload: Decodable {
                let turn_id: String
                let message: StreamMessage
            }
            if let payload = try? decoder.decode(DonePayload.self, from: data) {
                continuation.yield(.done(turnID: payload.turn_id, message: payload.message))
            }
        case "message_deleted":
            struct DeletePayload: Decodable {
                let id: String
            }
            if let payload = try? decoder.decode(DeletePayload.self, from: data) {
                continuation.yield(.messageDeleted(id: payload.id))
            }
        case "memories_extracted":
            struct MemPayload: Decodable {
                let memories: [MemoryItem]
            }
            if let payload = try? decoder.decode(MemPayload.self, from: data) {
                continuation.yield(.memoriesExtracted(payload.memories))
            }
        case "resync_required":
            continuation.yield(.resyncRequired)
        default:
            break
        }
    }

    // MARK: - Briefings

    public func fetchTodayBriefing(period: BriefingPeriod? = nil) async throws -> Briefing? {
        var path = "/api/briefings/today"
        if let period {
            path += "?period=\(period.rawValue)"
        }
        let req = try makeRequest(path: path)
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 { throw NomiAPIError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
        let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed == "null" || trimmed.isEmpty {
            return nil
        }
        return try NomiJSON.makeDecoder().decode(Briefing.self, from: data)
    }

    public func fetchDayBriefings(date: String? = nil) async throws -> DayBriefings {
        var path = "/api/briefings/day"
        if let date, !date.isEmpty {
            path += "?date=\(date)"
        }
        let req = try makeRequest(path: path)
        return try await send(req)
    }

    public func fetchBriefingHistory(
        limit: Int = 30,
        period: BriefingPeriod? = nil
    ) async throws -> [Briefing] {
        var path = "/api/briefings?limit=\(limit)"
        if let period {
            path += "&period=\(period.rawValue)"
        }
        let req = try makeRequest(path: path)
        return try await send(req)
    }

    public func generateTodayBriefing(
        period: BriefingPeriod = .morning,
        force: Bool = true,
        targetDate: String? = nil
    ) async throws -> Briefing {
        var path = "/api/briefings/generate?period=\(period.rawValue)&force=\(force ? "true" : "false")"
        if let targetDate, !targetDate.isEmpty {
            path += "&target_date=\(targetDate)"
        }
        let req = try makeRequest(path: path, method: "POST")
        return try await send(req)
    }

    public func markBriefingRead(id: String) async throws -> Briefing {
        let req = try makeRequest(path: "/api/briefings/\(id)/read", method: "POST")
        return try await send(req)
    }

    // MARK: - Memories & Folders

    public func fetchMemoryFolders() async throws -> [MemoryFolder] {
        let req = try makeRequest(path: "/api/memories/folders")
        return try await send(req)
    }

    public func createMemoryFolder(name: String, icon: String = "folder") async throws -> MemoryFolder {
        struct Body: Encodable {
            let name: String
            let icon: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(name: name, icon: icon))
        let req = try makeRequest(path: "/api/memories/folders", method: "POST", body: data)
        return try await send(req)
    }

    public func updateMemoryFolder(id: String, name: String? = nil, icon: String? = nil) async throws -> MemoryFolder {
        struct Body: Encodable {
            let name: String?
            let icon: String?
        }
        let data = try NomiJSON.makeEncoder().encode(Body(name: name, icon: icon))
        let req = try makeRequest(path: "/api/memories/folders/\(id)", method: "PATCH", body: data)
        return try await send(req)
    }

    public func deleteMemoryFolder(id: String) async throws {
        let req = try makeRequest(path: "/api/memories/folders/\(id)", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 { throw NomiAPIError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    public func fetchMemories(
        query: String? = nil,
        category: MemoryCategory? = nil,
        folderID: String? = nil,
        limit: Int = 200
    ) async throws -> [MemoryItem] {
        var items: [URLQueryItem] = [URLQueryItem(name: "limit", value: String(limit))]
        if let query, !query.trimmingCharacters(in: .whitespaces).isEmpty {
            items.append(URLQueryItem(name: "q", value: query))
        }
        if let category {
            items.append(URLQueryItem(name: "category", value: category.rawValue))
        }
        if let folderID, !folderID.isEmpty {
            items.append(URLQueryItem(name: "folder_id", value: folderID))
        }
        let path = makePathWithQuery("/api/memories", items: items)
        let req = try makeRequest(path: path)
        return try await send(req)
    }

    public func createMemory(
        title: String = "",
        category: MemoryCategory,
        folderID: String? = nil,
        content: String,
        importance: Int = 3
    ) async throws -> MemoryItem {
        struct Body: Encodable {
            let title: String
            let category: String
            let folder_id: String?
            let content: String
            let importance: Int
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(
                title: title,
                category: category.rawValue,
                folder_id: folderID,
                content: content,
                importance: importance
            )
        )
        let req = try makeRequest(path: "/api/memories", method: "POST", body: data)
        return try await send(req)
    }

    public func updateMemory(
        id: String,
        title: String? = nil,
        category: MemoryCategory? = nil,
        folderID: String? = nil,
        clearFolder: Bool = false,
        content: String? = nil,
        importance: Int? = nil
    ) async throws -> MemoryItem {
        struct Body: Encodable {
            let title: String?
            let category: String?
            let folder_id: String?
            let clear_folder: Bool
            let content: String?
            let importance: Int?
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(
                title: title,
                category: category?.rawValue,
                folder_id: folderID,
                clear_folder: clearFolder,
                content: content,
                importance: importance
            )
        )
        let req = try makeRequest(path: "/api/memories/\(id)", method: "PATCH", body: data)
        return try await send(req)
    }

    public func deleteMemory(id: String) async throws {
        let req = try makeRequest(path: "/api/memories/\(id)", method: "DELETE")
        try await sendEmpty(req, fallbackMessage: "Failed to delete memory")
    }

    public func synthesizeMemories(
        scope: String = "all",
        force: Bool = true
    ) async throws -> MemorySynthesisResponse {
        struct Body: Encodable {
            let scope: String
            let force: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(scope: scope, force: force))
        let req = try makeRequest(path: "/api/memories/synthesize", method: "POST", body: data)
        return try await send(req)
    }

    public func fetchMemorySynthesisStatus() async throws -> MemorySynthesisStatus {
        let req = try makeRequest(path: "/api/memories/synthesis-status")
        return try await send(req)
    }

    // MARK: - Calendar

    @discardableResult
    public func syncCalendarEvents(
        _ events: [SyncedEventPayload],
        replaceMissing: Bool = true,
        metadata: CalendarStructureMetaPayload? = nil
    ) async throws -> CalendarSyncResult {
        struct Body: Encodable {
            let events: [SyncedEventPayload]
            let replace_missing: Bool
            let metadata: CalendarStructureMetaPayload?
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(events: events, replace_missing: replaceMissing, metadata: metadata)
        )
        let req = try makeRequest(path: "/api/calendar/sync", method: "POST", body: data)
        return try await send(req)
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
        try await sendEmpty(req, fallbackMessage: "Failed to delete provider")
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
        try await sendEmpty(req, fallbackMessage: "Failed to delete email account")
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
        try await sendEmpty(req, fallbackMessage: "Failed to delete location snapshot")
    }

    // MARK: - Weather (QWeather)

    public func fetchQWeatherConfig() async throws -> QWeatherConfig {
        let req = try makeRequest(path: "/api/weather/config")
        return try await send(req)
    }

    public func updateQWeatherConfig(_ draft: QWeatherConfigDraft) async throws -> QWeatherConfig {
        let data = try NomiJSON.makeEncoder().encode(draft)
        let req = try makeRequest(path: "/api/weather/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func deleteQWeatherConfig() async throws {
        let req = try makeRequest(path: "/api/weather/config", method: "DELETE")
        try await sendEmpty(req, fallbackMessage: "断开和风天气失败")
    }

    public func testQWeatherConnection(apiHost: String, apiKey: String) async throws -> QWeatherTestResult {
        struct Body: Encodable {
            let api_host: String
            let api_key: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(api_host: apiHost, api_key: apiKey))
        let req = try makeRequest(path: "/api/weather/test", method: "POST", body: data)
        return try await send(req)
    }

    // MARK: - WeCom (企业微信)

    public func fetchWeComConfig() async throws -> WeComConfig {
        let req = try makeRequest(path: "/api/wecom/config")
        return try await send(req)
    }

    public func startWeComQr(plat: Int = 1) async throws -> WeComQrStartResult {
        let req = try makeRequest(path: "/api/wecom/qr/start?plat=\(plat)", method: "POST")
        return try await send(req)
    }

    public func pollWeComQr(scode: String) async throws -> WeComQrPollResult {
        let path = makePathWithQuery("/api/wecom/qr/poll", items: [URLQueryItem(name: "scode", value: scode)])
        let req = try makeRequest(path: path)
        return try await send(req)
    }

    public func connectWeComManual(botId: String, secret: String) async throws -> WeComConnectResult {
        struct Body: Encodable {
            let bot_id: String
            let secret: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(bot_id: botId, secret: secret))
        let req = try makeRequest(path: "/api/wecom/connect", method: "POST", body: data)
        return try await send(req)
    }

    public func updateWeComEnabled(_ isEnabled: Bool) async throws -> WeComConfig {
        struct Body: Encodable {
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(is_enabled: isEnabled))
        let req = try makeRequest(path: "/api/wecom/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func testWeComConnection() async throws -> WeComTestResult {
        let req = try makeRequest(path: "/api/wecom/test", method: "POST")
        return try await send(req)
    }

    public func deleteWeComConfig() async throws {
        let req = try makeRequest(path: "/api/wecom/config", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    // MARK: - Tencent Docs (MCP)

    public func fetchTencentDocsConfig() async throws -> TencentDocsConfig {
        let req = try makeRequest(path: "/api/tencent-docs/config")
        return try await send(req)
    }

    public func connectTencentDocs(token: String) async throws -> TencentDocsConnectResult {
        struct Body: Encodable {
            let token: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(token: token))
        let req = try makeRequest(path: "/api/tencent-docs/connect", method: "POST", body: data)
        return try await send(req)
    }

    public func updateTencentDocsEnabled(_ isEnabled: Bool) async throws -> TencentDocsConfig {
        struct Body: Encodable {
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(is_enabled: isEnabled))
        let req = try makeRequest(path: "/api/tencent-docs/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func testTencentDocsConnection(token: String = "") async throws -> TencentDocsTestResult {
        struct Body: Encodable {
            let token: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(token: token))
        let req = try makeRequest(path: "/api/tencent-docs/test", method: "POST", body: data)
        return try await send(req)
    }

    public func deleteTencentDocsConfig() async throws {
        let req = try makeRequest(path: "/api/tencent-docs/config", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    // MARK: - McDonald's China (MCP)

    public func fetchMcDonaldsConfig() async throws -> McDonaldsConfig {
        let req = try makeRequest(path: "/api/mcdonalds/config")
        return try await send(req)
    }

    public func connectMcDonalds(token: String) async throws -> McDonaldsConnectResult {
        struct Body: Encodable {
            let token: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(token: token))
        let req = try makeRequest(path: "/api/mcdonalds/connect", method: "POST", body: data)
        return try await send(req)
    }

    public func updateMcDonaldsEnabled(_ isEnabled: Bool) async throws -> McDonaldsConfig {
        struct Body: Encodable {
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(is_enabled: isEnabled))
        let req = try makeRequest(path: "/api/mcdonalds/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func testMcDonaldsConnection(token: String = "") async throws -> McDonaldsTestResult {
        struct Body: Encodable {
            let token: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(token: token))
        let req = try makeRequest(path: "/api/mcdonalds/test", method: "POST", body: data)
        return try await send(req)
    }

    public func deleteMcDonaldsConfig() async throws {
        let req = try makeRequest(path: "/api/mcdonalds/config", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    // MARK: - Baidu Netdisk (MCP)

    public func fetchBaiduNetdiskConfig() async throws -> BaiduNetdiskConfig {
        let req = try makeRequest(path: "/api/baidu-netdisk/config")
        return try await send(req)
    }

    public func connectBaiduNetdisk(token: String) async throws -> BaiduNetdiskConnectResult {
        struct Body: Encodable {
            let token: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(token: token))
        let req = try makeRequest(path: "/api/baidu-netdisk/connect", method: "POST", body: data)
        return try await send(req)
    }

    public func updateBaiduNetdiskEnabled(_ isEnabled: Bool) async throws -> BaiduNetdiskConfig {
        struct Body: Encodable {
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(is_enabled: isEnabled))
        let req = try makeRequest(path: "/api/baidu-netdisk/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func testBaiduNetdiskConnection(token: String = "") async throws -> BaiduNetdiskTestResult {
        struct Body: Encodable {
            let token: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(token: token))
        let req = try makeRequest(path: "/api/baidu-netdisk/test", method: "POST", body: data)
        return try await send(req)
    }

    public func deleteBaiduNetdiskConfig() async throws {
        let req = try makeRequest(path: "/api/baidu-netdisk/config", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    // MARK: - Tencent Map (MCP)

    public func fetchTencentMapConfig() async throws -> TencentMapConfig {
        let req = try makeRequest(path: "/api/tencent-map/config")
        return try await send(req)
    }

    public func connectTencentMap(apiKey: String) async throws -> TencentMapConnectResult {
        struct Body: Encodable {
            let api_key: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(api_key: apiKey))
        let req = try makeRequest(path: "/api/tencent-map/connect", method: "POST", body: data)
        return try await send(req)
    }

    public func updateTencentMapEnabled(_ isEnabled: Bool) async throws -> TencentMapConfig {
        struct Body: Encodable {
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(is_enabled: isEnabled))
        let req = try makeRequest(path: "/api/tencent-map/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func testTencentMapConnection(apiKey: String = "") async throws -> TencentMapTestResult {
        struct Body: Encodable {
            let api_key: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(api_key: apiKey))
        let req = try makeRequest(path: "/api/tencent-map/test", method: "POST", body: data)
        return try await send(req)
    }

    public func deleteTencentMapConfig() async throws {
        let req = try makeRequest(path: "/api/tencent-map/config", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    // MARK: - SF Express (OpenAPI)

    public func fetchSFExpressConfig() async throws -> SFExpressConfig {
        let req = try makeRequest(path: "/api/sf-express/config")
        return try await send(req)
    }

    public func connectSFExpress(
        partnerId: String,
        checkWord: String,
        environment: SFExpressEnvironment,
        defaultCheckPhone: String,
        monthlyCard: String
    ) async throws -> SFExpressConnectResult {
        struct Body: Encodable {
            let partner_id: String
            let check_word: String
            let environment: String
            let default_check_phone: String
            let monthly_card: String
        }
        let body = Body(
            partner_id: partnerId,
            check_word: checkWord,
            environment: environment.rawValue,
            default_check_phone: defaultCheckPhone,
            monthly_card: monthlyCard
        )
        let data = try NomiJSON.makeEncoder().encode(body)
        let req = try makeRequest(path: "/api/sf-express/connect", method: "POST", body: data)
        return try await send(req)
    }

    public func updateSFExpressConfig(
        isEnabled: Bool? = nil,
        environment: SFExpressEnvironment? = nil,
        defaultCheckPhone: String? = nil,
        monthlyCard: String? = nil
    ) async throws -> SFExpressConfig {
        struct Body: Encodable {
            let is_enabled: Bool?
            let environment: String?
            let default_check_phone: String?
            let monthly_card: String?
        }
        let body = Body(
            is_enabled: isEnabled,
            environment: environment?.rawValue,
            default_check_phone: defaultCheckPhone,
            monthly_card: monthlyCard
        )
        let data = try NomiJSON.makeEncoder().encode(body)
        let req = try makeRequest(path: "/api/sf-express/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func testSFExpressConnection(
        partnerId: String = "",
        checkWord: String = "",
        environment: SFExpressEnvironment? = nil
    ) async throws -> SFExpressTestResult {
        struct Body: Encodable {
            let partner_id: String
            let check_word: String
            let environment: String?
        }
        let body = Body(
            partner_id: partnerId,
            check_word: checkWord,
            environment: environment?.rawValue
        )
        let data = try NomiJSON.makeEncoder().encode(body)
        let req = try makeRequest(path: "/api/sf-express/test", method: "POST", body: data)
        return try await send(req)
    }

    public func deleteSFExpressConfig(environment: SFExpressEnvironment? = nil) async throws {
        let path: String
        if let environment {
            path = "/api/sf-express/config?environment=\(environment.rawValue)"
        } else {
            path = "/api/sf-express/config"
        }
        let req = try makeRequest(path: path, method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    public func fetchSFExpressParcels(includeDelivered: Bool = true) async throws -> [SFExpressParcel] {
        let flag = includeDelivered ? "true" : "false"
        let req = try makeRequest(path: "/api/sf-express/parcels?include_delivered=\(flag)")
        let resp: SFExpressParcelListResponse = try await send(req)
        return resp.parcels
    }

    public func refreshSFExpressParcels() async throws -> SFExpressParcelRefreshResult {
        let req = try makeRequest(path: "/api/sf-express/parcels/refresh", method: "POST")
        return try await send(req)
    }

    public func deleteSFExpressParcel(waybillNo: String) async throws {
        let encoded = waybillNo.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? waybillNo
        let req = try makeRequest(path: "/api/sf-express/parcels/\(encoded)", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    // MARK: - Apple Health

    public func fetchAppleHealthSummary() async throws -> AppleHealthState {
        let req = try makeRequest(path: "/api/apple-health/summary")
        return try await send(req)
    }

    public func updateAppleHealthEnabled(_ isEnabled: Bool) async throws -> AppleHealthState {
        struct Body: Encodable {
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(is_enabled: isEnabled))
        let req = try makeRequest(path: "/api/apple-health/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func fetchAppleHealthWeeklyReport() async throws -> AppleHealthWeeklyReport? {
        let req = try makeRequest(path: "/api/apple-health/weekly-report")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 { throw NomiAPIError.unauthorized }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
        let trimmed = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed == "null" || trimmed.isEmpty {
            return nil
        }
        return try NomiJSON.makeDecoder().decode(AppleHealthWeeklyReport.self, from: data)
    }

    public func generateAppleHealthWeeklyReport(force: Bool = true) async throws -> AppleHealthWeeklyReport {
        let req = try makeRequest(
            path: "/api/apple-health/weekly-report/generate?force=\(force ? "true" : "false")",
            method: "POST"
        )
        return try await send(req)
    }

    public func summarizeAppleHealthRecords(useAI: Bool = true, force: Bool = true) async throws -> [MemoryItem] {
        let req = try makeRequest(
            path: "/api/apple-health/summarize-records?use_ai=\(useAI ? "true" : "false")&force=\(force ? "true" : "false")",
            method: "POST"
        )
        return try await send(req)
    }

    public func syncAppleHealth(_ draft: AppleHealthSyncDraft) async throws -> AppleHealthState {
        let data = try NomiJSON.makeEncoder().encode(draft)
        let req = try makeRequest(path: "/api/apple-health/sync", method: "POST", body: data)
        return try await send(req)
    }

    public func clearAppleHealthData() async throws -> AppleHealthState {
        let req = try makeRequest(path: "/api/apple-health/data", method: "DELETE")
        return try await send(req)
    }

    // MARK: - Apple Photos (iPhone-only)

    public func fetchPhotosSummary() async throws -> PhotosState {
        let req = try makeRequest(path: "/api/photos/summary")
        return try await send(req)
    }

    public func updatePhotosEnabled(_ isEnabled: Bool) async throws -> PhotosState {
        struct Body: Encodable {
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(is_enabled: isEnabled))
        let req = try makeRequest(path: "/api/photos/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func syncPhotosSummary(_ draft: PhotosSyncDraft) async throws -> PhotosState {
        let data = try NomiJSON.makeEncoder().encode(draft)
        let req = try makeRequest(path: "/api/photos/sync", method: "POST", body: data)
        return try await send(req)
    }

    public func clearPhotosData() async throws -> PhotosState {
        let req = try makeRequest(path: "/api/photos/data", method: "DELETE")
        return try await send(req)
    }

    // MARK: - iCost Bookkeeping

    public func fetchICostSummary() async throws -> ICostState {
        let req = try makeRequest(path: "/api/icost/summary")
        return try await send(req)
    }

    public func updateICostEnabled(_ isEnabled: Bool) async throws -> ICostState {
        struct Body: Encodable {
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(is_enabled: isEnabled))
        let req = try makeRequest(path: "/api/icost/config", method: "PUT", body: data)
        return try await send(req)
    }

    public func requestICostSync() async throws -> ICostState {
        let req = try makeRequest(path: "/api/icost/request-sync", method: "POST")
        return try await send(req)
    }

    public func clearICostData() async throws -> ICostState {
        let req = try makeRequest(path: "/api/icost/data", method: "DELETE")
        return try await send(req)
    }

    // MARK: - Connected Devices

    public func fetchConnectedDevices() async throws -> [ConnectedDevice] {
        let req = try makeRequest(path: "/api/devices")
        return try await send(req)
    }

    public func sendDeviceHeartbeat(_ payload: DeviceHeartbeatPayload) async throws -> ConnectedDevice {
        let data = try NomiJSON.makeEncoder().encode(payload)
        let req = try makeRequest(path: "/api/devices/heartbeat", method: "POST", body: data)
        return try await send(req)
    }

    public func fetchConnectedDevice(deviceID: String) async throws -> ConnectedDevice {
        let encoded = deviceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? deviceID
        let req = try makeRequest(path: "/api/devices/\(encoded)")
        return try await send(req)
    }

    public func updateDevicePermissions(
        deviceID: String,
        patches: [DevicePermissionPatch]
    ) async throws -> ConnectedDevice {
        struct Body: Encodable {
            let permissions: [DevicePermissionPatch]
        }
        let encoded = deviceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? deviceID
        let data = try NomiJSON.makeEncoder().encode(Body(permissions: patches))
        let req = try makeRequest(path: "/api/devices/\(encoded)/permissions", method: "PATCH", body: data)
        return try await send(req)
    }

    public func logoutDevice(deviceID: String) async throws -> ConnectedDevice {
        let encoded = deviceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? deviceID
        let req = try makeRequest(path: "/api/devices/\(encoded)/logout", method: "POST")
        return try await send(req)
    }

    public func removeDevice(deviceID: String) async throws {
        let encoded = deviceID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? deviceID
        let req = try makeRequest(path: "/api/devices/\(encoded)", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    // MARK: - Skills & Artifacts

    public func fetchSkills(onlyEnabled: Bool = false) async throws -> [NomiSkill] {
        let path = onlyEnabled ? "/api/skills?only_enabled=true" : "/api/skills"
        let req = try makeRequest(path: path)
        return try await send(req)
    }

    public func fetchSkillDetail(id: String) async throws -> NomiSkill {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let req = try makeRequest(path: "/api/skills/\(encoded)")
        return try await send(req)
    }

    public func createSkill(from draft: SkillDraft, isEnabled: Bool = true) async throws -> NomiSkill {
        struct Body: Encodable {
            let slug: String
            let display_name: String
            let description: String
            let icon: String
            let category: SkillCategory
            let instructions_md: String
            let tools: [String]
            let is_enabled: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(
                slug: draft.slug,
                display_name: draft.displayName,
                description: draft.description,
                icon: draft.icon,
                category: draft.category,
                instructions_md: draft.instructionsMarkdown,
                tools: draft.tools,
                is_enabled: isEnabled
            )
        )
        let req = try makeRequest(path: "/api/skills", method: "POST", body: data)
        return try await send(req)
    }

    public func updateSkill(
        id: String,
        isEnabled: Bool? = nil,
        displayName: String? = nil,
        description: String? = nil,
        icon: String? = nil,
        category: SkillCategory? = nil,
        instructionsMarkdown: String? = nil,
        tools: [String]? = nil
    ) async throws -> NomiSkill {
        struct Body: Encodable {
            let is_enabled: Bool?
            let display_name: String?
            let description: String?
            let icon: String?
            let category: SkillCategory?
            let instructions_md: String?
            let tools: [String]?
        }
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let data = try NomiJSON.makeEncoder().encode(
            Body(
                is_enabled: isEnabled,
                display_name: displayName,
                description: description,
                icon: icon,
                category: category,
                instructions_md: instructionsMarkdown,
                tools: tools
            )
        )
        let req = try makeRequest(path: "/api/skills/\(encoded)", method: "PATCH", body: data)
        return try await send(req)
    }

    public func deleteSkill(id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let req = try makeRequest(path: "/api/skills/\(encoded)", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    public func duplicateSkill(id: String) async throws -> NomiSkill {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let req = try makeRequest(path: "/api/skills/\(encoded)/duplicate", method: "POST")
        return try await send(req)
    }

    public func generateSkillDraft(
        messages: [SkillGenerateMessage],
        existingSkillID: String? = nil,
        providerID: String? = nil
    ) async throws -> SkillGenerateResponse {
        struct Body: Encodable {
            let messages: [SkillGenerateMessage]
            let existing_skill_id: String?
            let provider_id: String?
        }
        let data = try NomiJSON.makeEncoder().encode(
            Body(
                messages: messages,
                existing_skill_id: existingSkillID,
                provider_id: providerID
            )
        )
        let req = try makeRequest(path: "/api/skills/generate", method: "POST", body: data)
        return try await send(req)
    }

    public func importSkillFilePreview(filename: String, fileData: Data) async throws -> SkillImportPreview {
        let normalizedBase = baseURL.hasSuffix("/") ? String(baseURL.dropLast()) : baseURL
        guard let url = URL(string: normalizedBase + "/api/skills/import/file") else {
            throw NomiAPIError.invalidURL
        }
        let boundary = "NomiBoundary-\(UUID().uuidString)"
        var body = Data()
        let safeName = filename.replacingOccurrences(of: "\"", with: "_")
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeName)\"\r\n".utf8))
        body.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.httpBody = body
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if !accessToken.isEmpty {
            req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        return try await send(req)
    }

    public func importSkillURLPreview(url: String) async throws -> SkillImportPreview {
        struct Body: Encodable {
            let url: String
        }
        let data = try NomiJSON.makeEncoder().encode(Body(url: url))
        let req = try makeRequest(path: "/api/skills/import/url", method: "POST", body: data)
        return try await send(req)
    }

    public func confirmImportSkill(
        preview: SkillImportPreview,
        overwrite: Bool = false
    ) async throws -> NomiSkill {
        struct Body: Encodable {
            let preview: SkillImportPreview
            let overwrite: Bool
        }
        let data = try NomiJSON.makeEncoder().encode(Body(preview: preview, overwrite: overwrite))
        let req = try makeRequest(path: "/api/skills/import/confirm", method: "POST", body: data)
        return try await send(req)
    }

    public func fetchMarketplaceSkills() async throws -> [MarketplaceSkill] {
        let req = try makeRequest(path: "/api/skills/marketplace")
        return try await send(req)
    }

    public func installMarketplaceSkill(slug: String) async throws -> NomiSkill {
        let encoded = slug.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? slug
        let req = try makeRequest(path: "/api/skills/marketplace/\(encoded)/install", method: "POST")
        return try await send(req)
    }

    public func downloadArtifact(artifactID: String) async throws -> Data {
        let encoded = artifactID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? artifactID
        let req = try makeRequest(path: "/api/artifacts/\(encoded)/download")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
        return data
    }

    public func downloadStreamAttachment(attachmentID: String) async throws -> Data {
        let encoded = attachmentID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? attachmentID
        let req = try makeRequest(path: "/api/stream/attachments/\(encoded)")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
        return data
    }

    // MARK: - Music Connectors (4 Platforms)

    public func fetchMusicConfigs() async throws -> MusicConnectorsState {
        let req = try makeRequest(path: "/api/music/configs")
        return try await send(req)
    }

    public func fetchMusicPlatformConfig(platform: MusicPlatform) async throws -> MusicPlatformConfig {
        let req = try makeRequest(path: "/api/music/\(platform.rawValue)/config")
        return try await send(req)
    }

    public func connectMusicPlatform(
        platform: MusicPlatform,
        cookie: String = ""
    ) async throws -> MusicPlatformConnectResult {
        struct Body: Encodable {
            let cookie: String
        }
        let body = try NomiJSON.makeEncoder().encode(Body(cookie: cookie))
        let req = try makeRequest(
            path: "/api/music/\(platform.rawValue)/connect",
            method: "POST",
            body: body
        )
        return try await send(req)
    }

    public func updateMusicPlatformConfig(
        platform: MusicPlatform,
        isEnabled: Bool? = nil,
        clearCookie: Bool = false
    ) async throws -> MusicPlatformConfig {
        struct Body: Encodable {
            let is_enabled: Bool?
            let clear_cookie: Bool
        }
        let body = try NomiJSON.makeEncoder().encode(
            Body(is_enabled: isEnabled, clear_cookie: clearCookie)
        )
        let req = try makeRequest(
            path: "/api/music/\(platform.rawValue)/config",
            method: "PUT",
            body: body
        )
        return try await send(req)
    }

    public func deleteMusicPlatformConfig(platform: MusicPlatform) async throws {
        let req = try makeRequest(path: "/api/music/\(platform.rawValue)/config", method: "DELETE")
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = Self.extractServerErrorMessage(data: data, statusCode: http.statusCode)
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    public func testMusicPlatformConnection(
        platform: MusicPlatform,
        cookie: String = ""
    ) async throws -> MusicPlatformTestResult {
        struct Body: Encodable {
            let cookie: String
        }
        let body = try NomiJSON.makeEncoder().encode(Body(cookie: cookie))
        let req = try makeRequest(
            path: "/api/music/\(platform.rawValue)/test",
            method: "POST",
            body: body
        )
        return try await send(req)
    }

    public func resolveMusicPlayback(
        track: MusicTrackCard,
        bitrate: Int = 320,
        includeLyric: Bool = true
    ) async throws -> MusicPlaybackResolveResult {
        struct Body: Encodable {
            let platform: String
            let song_id: String
            let url_id: String
            let pic_id: String
            let lyric_id: String
            let br: Int
            let include_lyric: Bool
        }
        let body = try NomiJSON.makeEncoder().encode(
            Body(
                platform: track.platform.rawValue,
                song_id: track.songID,
                url_id: track.urlID,
                pic_id: track.picID,
                lyric_id: track.lyricID,
                br: bitrate,
                include_lyric: includeLyric
            )
        )
        let req = try makeRequest(path: "/api/music/resolve", method: "POST", body: body)
        return try await send(req)
    }

    public func fetchMusicLyric(
        platform: MusicPlatform,
        lyricID: String
    ) async throws -> MusicLyricResult {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let encoded = lyricID.addingPercentEncoding(withAllowedCharacters: allowed) ?? lyricID
        let req = try makeRequest(path: "/api/music/\(platform.rawValue)/lyric?lyric_id=\(encoded)")
        return try await send(req)
    }

    // MARK: - VOD Sources, Search & History

    public func fetchVodSources() async throws -> VodSourcesState {
        let req = try makeRequest(path: "/api/vod/sources")
        return try await send(req)
    }

    public func createVodSource(
        name: String,
        baseURL: String,
        isEnabled: Bool = true
    ) async throws -> VodSourceConfig {
        struct Body: Encodable {
            let name: String
            let base_url: String
            let is_enabled: Bool
        }
        let body = try NomiJSON.makeEncoder().encode(
            Body(name: name, base_url: baseURL, is_enabled: isEnabled)
        )
        let req = try makeRequest(path: "/api/vod/sources", method: "POST", body: body)
        return try await send(req)
    }

    public func updateVodSource(
        id: String,
        name: String? = nil,
        baseURL: String? = nil,
        isEnabled: Bool? = nil
    ) async throws -> VodSourceConfig {
        struct Body: Encodable {
            let name: String?
            let base_url: String?
            let is_enabled: Bool?
        }
        let body = try NomiJSON.makeEncoder().encode(
            Body(name: name, base_url: baseURL, is_enabled: isEnabled)
        )
        let req = try makeRequest(path: "/api/vod/sources/\(id)", method: "PUT", body: body)
        return try await send(req)
    }

    private func sendEmpty(_ request: URLRequest) async throws {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw NomiAPIError.serverError(statusCode: -1, message: "Invalid HTTP response")
        }
        if http.statusCode == 401 {
            throw NomiAPIError.unauthorized
        }
        guard (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP \(http.statusCode)"
            throw NomiAPIError.serverError(statusCode: http.statusCode, message: msg)
        }
    }

    public func deleteVodSource(id: String) async throws {
        let req = try makeRequest(path: "/api/vod/sources/\(id)", method: "DELETE")
        try await sendEmpty(req)
    }

    public func testVodSource(
        baseURL: String,
        sourceID: String? = nil
    ) async throws -> VodSourceTestResult {
        struct Body: Encodable {
            let base_url: String
            let source_id: String?
        }
        let body = try NomiJSON.makeEncoder().encode(
            Body(base_url: baseURL, source_id: sourceID)
        )
        let req = try makeRequest(path: "/api/vod/sources/test", method: "POST", body: body)
        return try await send(req)
    }

    public func searchVod(
        query: String,
        sourceID: String? = nil,
        limit: Int = 20
    ) async throws -> VodSearchResult {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let qEnc = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
        var path = "/api/vod/search?q=\(qEnc)&limit=\(limit)"
        if let sourceID, !sourceID.isEmpty {
            let sEnc = sourceID.addingPercentEncoding(withAllowedCharacters: allowed) ?? sourceID
            path += "&source_id=\(sEnc)"
        }
        let req = try makeRequest(path: path)
        return try await send(req)
    }

    public func fetchVodDetail(
        sourceID: String,
        vodID: String
    ) async throws -> VodDetailResult {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        let sEnc = sourceID.addingPercentEncoding(withAllowedCharacters: allowed) ?? sourceID
        let vEnc = vodID.addingPercentEncoding(withAllowedCharacters: allowed) ?? vodID
        let req = try makeRequest(path: "/api/vod/detail?source_id=\(sEnc)&vod_id=\(vEnc)")
        return try await send(req)
    }

    public func fetchVodHistory(limit: Int = 30) async throws -> [VodWatchHistoryItem] {
        let req = try makeRequest(path: "/api/vod/history?limit=\(limit)")
        return try await send(req)
    }

    public func saveVodHistory(_ payload: VodWatchHistoryUpsertPayload) async throws -> VodWatchHistoryItem {
        let body = try NomiJSON.makeEncoder().encode(payload)
        let req = try makeRequest(path: "/api/vod/history", method: "PUT", body: body)
        return try await send(req)
    }

    public func deleteVodHistory(id: String) async throws {
        let req = try makeRequest(path: "/api/vod/history/\(id)", method: "DELETE")
        try await sendEmpty(req)
    }

    public func vodProxyM3U8RequestInfo(
        for originalURL: String,
        stripAds: Bool = true
    ) -> (url: URL, headers: [String: String])? {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&+=?")
        guard let encoded = originalURL.addingPercentEncoding(withAllowedCharacters: allowed) else {
            return nil
        }
        let cleanBase = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let full = "\(cleanBase)/api/vod/proxy/m3u8?url=\(encoded)&strip_ads=\(stripAds ? "true" : "false")"
        guard let url = URL(string: full) else { return nil }
        var headers: [String: String] = [:]
        if !accessToken.isEmpty {
            headers["Authorization"] = "Bearer \(accessToken)"
        }
        return (url, headers)
    }
}
