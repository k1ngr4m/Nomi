import SwiftUI
@preconcurrency import AVFoundation
@preconcurrency import AVKit
import Network
import NomiCore
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

// MARK: - Local Loopback HLS / Media Proxy (Bypasses Overseas System Proxy + Strips Ads)

private final class VodLocalStreamProxy: @unchecked Sendable {
    static let shared = VodLocalStreamProxy()

    private let stateLock = NSLock()
    private var listener: NWListener?
    private var listeningPort: UInt16 = 0
    private var startupWaiters: [CheckedContinuation<UInt16, Never>] = []
    private var isStarting = false
    private let authToken = UUID().uuidString
    private let directSession: URLSession
    private let fallbackSession: URLSession
    private let ioQueue = DispatchQueue(label: "com.nomi.vod.localproxy", attributes: .concurrent)

    private init() {
        let directCfg = URLSessionConfiguration.ephemeral
        directCfg.connectionProxyDictionary = [:]
        directCfg.timeoutIntervalForRequest = 18
        directCfg.timeoutIntervalForResource = 0
        self.directSession = URLSession(configuration: directCfg)

        let fallbackCfg = URLSessionConfiguration.ephemeral
        fallbackCfg.timeoutIntervalForRequest = 18
        fallbackCfg.timeoutIntervalForResource = 0
        self.fallbackSession = URLSession(configuration: fallbackCfg)
    }

    func ensureStartedAsync() async -> UInt16 {
        await withCheckedContinuation { continuation in
            stateLock.lock()
            if listeningPort > 0, listener != nil {
                let p = listeningPort
                stateLock.unlock()
                continuation.resume(returning: p)
                return
            }
            startupWaiters.append(continuation)
            if isStarting {
                stateLock.unlock()
                return
            }
            isStarting = true
            stateLock.unlock()

            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: .any)
            guard let newListener = try? NWListener(using: params) else {
                self.finishStartup(port: 0, listener: nil)
                return
            }

            newListener.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready:
                    let p = newListener.port?.rawValue ?? 0
                    self?.finishStartup(port: p, listener: newListener)
                case .failed, .cancelled:
                    self?.stateLock.lock()
                    if self?.listener === newListener {
                        self?.listener = nil
                        self?.listeningPort = 0
                    }
                    self?.stateLock.unlock()
                    self?.finishStartup(port: 0, listener: nil)
                default:
                    break
                }
            }
            newListener.newConnectionHandler = { [weak self] conn in
                self?.handleConnection(conn)
            }
            stateLock.lock()
            self.listener = newListener
            stateLock.unlock()
            newListener.start(queue: ioQueue)

            ioQueue.asyncAfter(deadline: .now() + 2.5) { [weak self] in
                self?.finishStartup(port: 0, listener: nil, onlyIfStillStarting: true)
            }
        }
    }

    private func finishStartup(port: UInt16, listener: NWListener?, onlyIfStillStarting: Bool = false) {
        stateLock.lock()
        if onlyIfStillStarting && !isStarting {
            stateLock.unlock()
            return
        }
        if port > 0, let listener {
            self.listener = listener
            self.listeningPort = port
        }
        let resolvedPort = self.listeningPort
        let waiters = self.startupWaiters
        self.startupWaiters.removeAll()
        self.isStarting = false
        stateLock.unlock()

        for waiter in waiters {
            waiter.resume(returning: resolvedPort)
        }
    }

    func proxiedURLAsync(for original: URL, stripAds: Bool) async -> URL? {
        let port = await ensureStartedAsync()
        return buildProxiedURL(for: original, port: port, stripAds: stripAds)
    }

    func proxiedURL(for original: URL, stripAds: Bool) -> URL? {
        stateLock.lock()
        let port = listeningPort
        stateLock.unlock()
        return buildProxiedURL(for: original, port: port, stripAds: stripAds)
    }

    private func buildProxiedURL(for original: URL, port: UInt16, stripAds: Bool) -> URL? {
        guard port > 0 else { return nil }
        guard let scheme = original.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return nil
        }
        var comps = URLComponents()
        comps.scheme = "http"
        comps.host = "127.0.0.1"
        comps.port = Int(port)
        let lowerPath = original.path.lowercased()
        if lowerPath.contains(".m3u8") {
            comps.path = "/stream.m3u8"
        } else if lowerPath.hasSuffix(".mp4") {
            comps.path = "/video.mp4"
        } else {
            comps.path = "/seg"
        }
        comps.queryItems = [
            URLQueryItem(name: "tok", value: authToken),
            URLQueryItem(name: "url", value: original.absoluteString),
            URLQueryItem(name: "ads", value: stripAds ? "1" : "0")
        ]
        return comps.url
    }

    private func receiveRequestHeaders(_ conn: NWConnection, buffer: Data = Data(), completion: @escaping @Sendable (Data?) -> Void) {
        let headerTerminator = Data("\r\n\r\n".utf8)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else {
                completion(nil)
                return
            }
            var accumulated = buffer
            if let data, !data.isEmpty {
                accumulated.append(data)
            }
            if accumulated.range(of: headerTerminator) != nil || isComplete || accumulated.count >= 65536 {
                completion(accumulated.isEmpty ? nil : accumulated)
                return
            }
            self.receiveRequestHeaders(conn, buffer: accumulated, completion: completion)
        }
    }

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: ioQueue)
        receiveRequestHeaders(conn) { [weak self] data in
            guard let self,
                  let data,
                  let reqText = String(data: data, encoding: .utf8)
            else {
                conn.cancel()
                return
            }

            let lines = reqText.components(separatedBy: "\r\n")
            guard let firstLine = lines.first else {
                conn.cancel()
                return
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2 else {
                conn.cancel()
                return
            }
            let method = String(parts[0]).uppercased()
            let pathAndQuery = String(parts[1])

            guard let comps = URLComponents(string: "http://127.0.0.1\(pathAndQuery)"),
                  comps.queryItems?.first(where: { $0.name == "tok" })?.value == self.authToken,
                  let targetStr = comps.queryItems?.first(where: { $0.name == "url" })?.value,
                  let targetURL = URL(string: targetStr),
                  let scheme = targetURL.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else {
                self.sendResponse(conn, statusCode: 403, statusText: "Forbidden", headers: [:], body: Data())
                return
            }
            let stripAds = comps.queryItems?.first(where: { $0.name == "ads" })?.value != "0"

            var rangeHeader: String?
            for line in lines.dropFirst() {
                if line.isEmpty { break }
                if line.lowercased().hasPrefix("range:") {
                    rangeHeader = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces)
                }
            }

            var req = URLRequest(url: targetURL)
            req.httpMethod = method == "HEAD" ? "HEAD" : "GET"
            req.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36",
                forHTTPHeaderField: "User-Agent"
            )
            if let rangeHeader {
                req.setValue(rangeHeader, forHTTPHeaderField: "Range")
            }

            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else {
                    conn.cancel()
                    return
                }
                await self.proxyRequest(conn: conn, req: req, targetURL: targetURL, method: method, stripAds: stripAds)
            }
        }
    }

    private func sendChunk(_ conn: NWConnection, data: Data) async -> Bool {
        await withCheckedContinuation { cont in
            conn.send(content: data, completion: .contentProcessed { err in
                cont.resume(returning: err == nil)
            })
        }
    }

    private func proxyRequest(
        conn: NWConnection,
        req: URLRequest,
        targetURL: URL,
        method: String,
        stripAds: Bool
    ) async {
        let sessions = [directSession, fallbackSession]
        var lastStatusCode = 502

        for session in sessions {
            do {
                let (asyncBytes, response) = try await session.bytes(for: req)
                guard let http = response as? HTTPURLResponse else { continue }
                let code = http.statusCode
                lastStatusCode = code
                guard (200...299).contains(code) else { continue }

                let finalURL = response.url ?? targetURL
                let contentTypeHeader = http.value(forHTTPHeaderField: "Content-Type") ?? http.mimeType ?? "application/octet-stream"
                let looksLikeM3U8 = finalURL.path.lowercased().hasSuffix(".m3u8")
                    || contentTypeHeader.lowercased().contains("mpegurl")

                if method == "HEAD" {
                    var respHeaders: [String: String] = [
                        "Content-Type": looksLikeM3U8 ? "application/vnd.apple.mpegurl" : contentTypeHeader,
                        "Accept-Ranges": "bytes",
                        "Cache-Control": "no-store"
                    ]
                    if !looksLikeM3U8 {
                        if let cl = http.value(forHTTPHeaderField: "Content-Length") {
                            respHeaders["Content-Length"] = cl
                        }
                        if let cr = http.value(forHTTPHeaderField: "Content-Range") {
                            respHeaders["Content-Range"] = cr
                        }
                    }
                    let statusText = code == 206 ? "Partial Content" : "OK"
                    sendResponse(conn, statusCode: code == 206 ? 206 : 200, statusText: statusText, headers: respHeaders, body: Data(), includeContentLength: respHeaders["Content-Length"] == nil)
                    return
                }

                if looksLikeM3U8 {
                    var playlistData = Data()
                    let maxPlaylistBytes = 4 * 1024 * 1024
                    for try await byte in asyncBytes {
                        playlistData.append(byte)
                        if playlistData.count > maxPlaylistBytes {
                            sendResponse(conn, statusCode: 502, statusText: "Bad Gateway", headers: [:], body: Data())
                            return
                        }
                    }
                    let rewritten = rewriteM3U8(
                        String(decoding: playlistData, as: UTF8.self),
                        baseURL: finalURL,
                        stripAds: stripAds
                    )
                    let respHeaders: [String: String] = [
                        "Content-Type": "application/vnd.apple.mpegurl",
                        "Accept-Ranges": "bytes",
                        "Cache-Control": "no-store"
                    ]
                    sendResponse(conn, statusCode: 200, statusText: "OK", headers: respHeaders, body: rewritten)
                    return
                }

                // Stream binary payloads (.mp4 / .ts / keys) in 64KB chunks directly to NWConnection without full-file buffering
                var headerLines = ["HTTP/1.1 \(code == 206 ? 206 : 200) \(code == 206 ? "Partial Content" : "OK")"]
                headerLines.append("Content-Type: \(contentTypeHeader)")
                headerLines.append("Accept-Ranges: bytes")
                headerLines.append("Cache-Control: no-store")
                if let cl = http.value(forHTTPHeaderField: "Content-Length") {
                    headerLines.append("Content-Length: \(cl)")
                }
                if let cr = http.value(forHTTPHeaderField: "Content-Range") {
                    headerLines.append("Content-Range: \(cr)")
                }
                headerLines.append("Connection: close")
                let headData = Data((headerLines.joined(separator: "\r\n") + "\r\n\r\n").utf8)
                guard await sendChunk(conn, data: headData) else {
                    conn.cancel()
                    return
                }

                var chunk = Data()
                chunk.reserveCapacity(65536)
                for try await byte in asyncBytes {
                    chunk.append(byte)
                    if chunk.count >= 65536 {
                        let ok = await sendChunk(conn, data: chunk)
                        chunk.removeAll(keepingCapacity: true)
                        if !ok {
                            conn.cancel()
                            return
                        }
                    }
                }
                if !chunk.isEmpty {
                    _ = await sendChunk(conn, data: chunk)
                }
                conn.cancel()
                return
            } catch {
                continue
            }
        }

        sendResponse(
            conn,
            statusCode: (400...599).contains(lastStatusCode) ? lastStatusCode : 502,
            statusText: "Bad Gateway",
            headers: ["Content-Type": "text/plain"],
            body: Data()
        )
    }

    private func sendResponse(
        _ conn: NWConnection,
        statusCode: Int,
        statusText: String,
        headers: [String: String],
        body: Data,
        includeContentLength: Bool = true
    ) {
        var headerLines = ["HTTP/1.1 \(statusCode) \(statusText)"]
        for (k, v) in headers {
            headerLines.append("\(k): \(v)")
        }
        if includeContentLength {
            headerLines.append("Content-Length: \(body.count)")
        }
        headerLines.append("Connection: close")
        let headStr = headerLines.joined(separator: "\r\n") + "\r\n\r\n"
        var packet = Data(headStr.utf8)
        packet.append(body)
        conn.send(content: packet, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func rewriteM3U8(_ text: String, baseURL: URL, stripAds: Bool) -> Data {
        let rawLines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let uriRegex = try? NSRegularExpression(pattern: #"URI="([^"]+)""#)
        var resolved: [String] = []
        for line in rawLines {
            if line.hasPrefix("#") {
                var updated = line
                if let uriRegex {
                    let ns = line as NSString
                    let matches = uriRegex.matches(in: line, range: NSRange(location: 0, length: ns.length))
                    for m in matches.reversed() {
                        let rawURI = ns.substring(with: m.range(at: 1))
                        if let abs = URL(string: rawURI, relativeTo: baseURL)?.absoluteURL,
                           let proxied = proxiedURL(for: abs, stripAds: stripAds),
                           let r = Range(m.range(at: 1), in: updated) {
                            updated.replaceSubrange(r, with: proxied.absoluteString)
                        }
                    }
                }
                resolved.append(updated)
            } else if let abs = URL(string: line, relativeTo: baseURL)?.absoluteURL {
                resolved.append(abs.absoluteString)
            }
        }

        let filtered: [String]
        if stripAds && resolved.contains("#EXT-X-DISCONTINUITY") {
            filtered = stripAdBlocks(from: resolved)
        } else {
            filtered = resolved
        }

        var finalLines: [String] = []
        for line in filtered {
            if line.hasPrefix("#") {
                finalLines.append(line)
            } else if let absURL = URL(string: line),
                      let proxied = proxiedURL(for: absURL, stripAds: stripAds) {
                finalLines.append(proxied.absoluteString)
            }
        }
        return (finalLines.joined(separator: "\n") + "\n").data(using: .utf8) ?? Data()
    }

    private func stripAdBlocks(from lines: [String]) -> [String] {
        var header: [String] = []
        var blocks: [[String]] = []
        var current: [String] = []
        var inSegments = false

        for line in lines {
            if line == "#EXT-X-DISCONTINUITY" {
                if !current.isEmpty {
                    blocks.append(current)
                    current = []
                }
                inSegments = true
                continue
            }
            if !inSegments && (
                line.hasPrefix("#EXTM3U")
                    || line.hasPrefix("#EXT-X-VERSION")
                    || line.hasPrefix("#EXT-X-TARGETDURATION")
                    || line.hasPrefix("#EXT-X-MEDIA-SEQUENCE")
                    || line.hasPrefix("#EXT-X-PLAYLIST-TYPE")
            ) {
                header.append(line)
                continue
            }
            inSegments = true
            current.append(line)
        }
        if !current.isEmpty {
            blocks.append(current)
        }
        guard blocks.count > 1 else { return lines }

        let blockSegs = blocks.map { $0.filter { !$0.hasPrefix("#") } }
        let totalSegs = blockSegs.reduce(0) { $0 + $1.count }
        let mainIdx = blockSegs.enumerated().max(by: { $0.element.count < $1.element.count })?.offset ?? 0
        let mainDir = blockSegs[mainIdx].first.map(segmentDirectory) ?? ""

        var kept: [[String]] = []
        for (idx, block) in blocks.enumerated() {
            let segs = blockSegs[idx]
            if segs.isEmpty {
                kept.append(block)
                continue
            }
            let hasAdToken = segs.contains { isAdSegmentURL($0) }
            let isForeignShort = idx != mainIdx
                && segs.count <= 20
                && !mainDir.isEmpty
                && segmentDirectory(segs[0]) != mainDir
            let isShortMiddle = totalSegs >= 20 && segs.count <= 15 && idx > 0 && idx < blocks.count - 1
            if hasAdToken || isForeignShort || isShortMiddle {
                continue
            }
            kept.append(block)
        }
        guard !kept.isEmpty else { return lines }

        var out = header
        for (idx, block) in kept.enumerated() {
            if idx > 0 {
                out.append("#EXT-X-DISCONTINUITY")
            }
            out.append(contentsOf: block)
        }
        if !out.contains("#EXT-X-ENDLIST") && lines.contains("#EXT-X-ENDLIST") {
            out.append("#EXT-X-ENDLIST")
        }
        return out
    }

    private func isAdSegmentURL(_ urlStr: String) -> Bool {
        let low = urlStr.lowercased()
        return low.contains("/adjump/")
            || low.contains("/ad/")
            || low.contains("/ads/")
            || low.contains("_ad_")
            || low.contains("advert")
    }

    private func segmentDirectory(_ urlStr: String) -> String {
        guard let url = URL(string: urlStr) else { return "" }
        let host = url.host ?? ""
        let pathDir = url.deletingLastPathComponent().path
        return "\(host)\(pathDir)"
    }
}

// MARK: - Inline Chat Card

struct VodMediaCardView: View {
    let item: VodMediaCard
    let state: NomiAppState

    @State private var showPlayer = false

    var body: some View {
        Button {
            showPlayer = true
        } label: {
            HStack(spacing: 12) {
                posterView

                VStack(alignment: .leading, spacing: 6) {
                    Text(item.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)

                    HStack(spacing: 6) {
                        if !item.year.isEmpty {
                            metaBadge(item.year)
                        }
                        if !item.typeName.isEmpty {
                            metaBadge(item.typeName)
                        }
                        if !item.remarks.isEmpty {
                            metaBadge(item.remarks, accent: true)
                        }
                    }

                    HStack(spacing: 6) {
                        Text(item.sourceName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(NomiTheme.inkSecondary)

                        if item.episodeCount > 0 {
                            Text("·")
                                .foregroundStyle(NomiTheme.inkSecondary)
                            Text("\(item.episodeCount) 集")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(NomiTheme.inkSecondary)
                        }

                        if !item.alternateSources.isEmpty {
                            Text("·")
                                .foregroundStyle(NomiTheme.inkSecondary)
                            Text("+\(item.alternateSources.count) 源")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(NomiTheme.accent)
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "play.circle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(NomiTheme.accent)
            }
            .padding(10)
            .background(
                NomiTheme.elevated,
                in: RoundedRectangle(cornerRadius: 14, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(NomiTheme.hairline, lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showPlayer) {
            VodPlayerSheetView(item: item, state: state)
        }
    }

    private var posterView: some View {
        Group {
            if let url = URL(string: item.coverURL), !item.coverURL.isEmpty {
                AsyncImage(url: url) { phase in
                    switch phase {
                    case let .success(image):
                        image
                            .resizable()
                            .scaledToFill()
                    default:
                        posterPlaceholder
                    }
                }
            } else {
                posterPlaceholder
            }
        }
        .frame(width: 54, height: 74)
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private var posterPlaceholder: some View {
        ZStack {
            LinearGradient(
                colors: [
                    Color(red: 0.16, green: 0.22, blue: 0.34),
                    Color(red: 0.09, green: 0.12, blue: 0.20)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "film")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.white.opacity(0.75))
        }
    }

    private func metaBadge(_ text: String, accent: Bool = false) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(accent ? NomiTheme.accent : NomiTheme.inkSecondary)
            .lineLimit(1)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                accent ? NomiTheme.accentSoft : NomiTheme.surface,
                in: Capsule()
            )
    }
}

// MARK: - Native Video Player Sheet (iOS + macOS)

private struct VodSourceOption: Identifiable, Hashable {
    let sourceID: String
    let sourceName: String
    let vodID: String
    let remarks: String
    let playLines: [VodPlayLine]

    var id: String { "\(sourceID):\(vodID)" }
}

struct VodPlayerSheetView: View {
    let item: VodMediaCard
    let state: NomiAppState
    var initialHistory: VodWatchHistoryItem? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var selectedSourceIndex: Int = 0
    @State private var selectedLineIndex: Int = 0
    @State private var selectedEpisodeIndex: Int = 0
    @State private var useProxyStripAds: Bool = true
    @State private var playbackRate: Float = 1.0

    @State private var player: AVPlayer?
    @State private var statusObservation: NSKeyValueObservation?
    @State private var isLoadingStream: Bool = false
    @State private var streamError: String?
    @State private var activeEpisodeURL: String = ""
    @State private var playbackStartTask: Task<Void, Never>?
    @State private var progressTimerTask: Task<Void, Never>?
    @State private var handedOffToFloatingWindow: Bool = false
    @State private var isInExternalFullScreen: Bool = false
    @State private var showIOSFullScreen: Bool = false

    private var sourceOptions: [VodSourceOption] {
        var list = [
            VodSourceOption(
                sourceID: item.sourceID,
                sourceName: item.sourceName,
                vodID: item.vodID,
                remarks: item.remarks,
                playLines: item.playLines
            )
        ]
        for alt in item.alternateSources {
            list.append(
                VodSourceOption(
                    sourceID: alt.sourceID,
                    sourceName: alt.sourceName,
                    vodID: alt.vodID,
                    remarks: alt.remarks,
                    playLines: alt.playLines
                )
            )
        }
        return list
    }

    private var activeSource: VodSourceOption {
        let idx = min(max(0, selectedSourceIndex), max(0, sourceOptions.count - 1))
        return sourceOptions[idx]
    }

    private var activeLine: VodPlayLine? {
        guard !activeSource.playLines.isEmpty else { return nil }
        let idx = min(max(0, selectedLineIndex), activeSource.playLines.count - 1)
        return activeSource.playLines[idx]
    }

    private var activeEpisodes: [VodEpisode] {
        activeLine?.episodes ?? []
    }

    private var activeEpisode: VodEpisode? {
        guard !activeEpisodes.isEmpty else { return nil }
        let idx = min(max(0, selectedEpisodeIndex), activeEpisodes.count - 1)
        return activeEpisodes[idx]
    }

    var body: some View {
        VStack(spacing: 0) {
            playerHeader

            Divider().opacity(0.6)

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    playerContainer

                    controlsBar

                    if let streamError {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                            Text(streamError)
                                .font(.caption)
                                .foregroundStyle(NomiTheme.inkPrimary)
                            Spacer()
                            if sourceOptions.count > 1 {
                                Button("换源") {
                                    switchToNextSource()
                                }
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(NomiTheme.accent)
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(10)
                        .background(
                            Color.orange.opacity(0.10),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )
                    }

                    if sourceOptions.count > 1 {
                        sourcePickerSection
                    }

                    if activeSource.playLines.count > 1 {
                        linePickerSection
                    }

                    if !activeEpisodes.isEmpty {
                        episodesGridSection
                    }

                    if !item.blurb.isEmpty || !item.actor.isEmpty {
                        infoSection
                    }
                }
                .padding(18)
            }
        }
        .background(NomiTheme.canvas)
        #if os(macOS)
        .frame(minWidth: 740, minHeight: 600)
        #else
        .fullScreenCover(isPresented: $showIOSFullScreen) {
            if let player {
                IOSFullScreenVodPlayerContainer(
                    player: player,
                    title: activeEpisode.map { "\(item.title) · \($0.name)" } ?? item.title,
                    onClose: {
                        showIOSFullScreen = false
                    }
                )
            }
        }
        #endif
        .onAppear {
            restoreInitialSelectionAndPlay()
        }
        .onDisappear {
            if !handedOffToFloatingWindow {
                let snapshot = snapshotProgressPayload()
                stopPlayer()
                if let snapshot {
                    let appState = state
                    Task { await appState.saveVodProgress(snapshot) }
                }
            }
        }
    }

    private var playerHeader: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(activeSource.sourceName)
                    if let line = activeLine {
                        Text("·")
                        Text(line.name)
                    }
                    if !item.year.isEmpty {
                        Text("·")
                        Text(item.year)
                    }
                }
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
            }

            Spacer()

            Button {
                let snapshot = snapshotProgressPayload()
                stopPlayer()
                if let snapshot {
                    let appState = state
                    Task { await appState.saveVodProgress(snapshot) }
                }
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .frame(width: 30, height: 30)
                    .background(NomiTheme.elevated, in: Circle())
                    .overlay(Circle().stroke(NomiTheme.hairline, lineWidth: 0.75))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(NomiTheme.canvas)
    }

    private var playerContainer: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color.black)

            if let player, !isInExternalFullScreen, !handedOffToFloatingWindow, !showIOSFullScreen {
                VodNativePlayerView(player: player)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else if isInExternalFullScreen || showIOSFullScreen {
                VStack(spacing: 8) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.75))
                    Text("正在全屏播放")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.75))
                }
            }

            if isLoadingStream {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.1)
            }
        }
        .aspectRatio(16.0 / 9.0, contentMode: .fit)
    }

    private var controlsBar: some View {
        HStack(spacing: 8) {
            if let ep = activeEpisode {
                Text(ep.name)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .lineLimit(1)
                    .layoutPriority(0)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Menu {
                    ForEach([Float(0.75), 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button {
                            playbackRate = rate
                            if let player, player.timeControlStatus == .playing {
                                player.rate = rate
                            }
                        } label: {
                            HStack {
                                Text(String(format: "%.2gx", rate))
                                if playbackRate == rate {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    Text(String(format: "%.2gx", playbackRate))
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .background(NomiTheme.elevated, in: Capsule())
                        .overlay(Capsule().stroke(NomiTheme.hairline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)

                Button {
                    useProxyStripAds.toggle()
                    startPlayback(seekTo: currentPlaybackSeconds())
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: useProxyStripAds ? "shield.fill" : "shield")
                            .font(.caption2)
                        Text("去广告")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(useProxyStripAds ? NomiTheme.accent : NomiTheme.inkSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(
                        useProxyStripAds ? NomiTheme.accentSoft : NomiTheme.elevated,
                        in: Capsule()
                    )
                    .overlay(
                        Capsule().stroke(
                            useProxyStripAds ? NomiTheme.accent.opacity(0.35) : NomiTheme.hairline,
                            lineWidth: 0.75
                        )
                    )
                }
                .buttonStyle(.plain)

                #if os(macOS)
                Button {
                    openFloatingMiniWindow()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "pip.enter")
                            .font(.caption2)
                        Text("小窗")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(NomiTheme.elevated, in: Capsule())
                    .overlay(Capsule().stroke(NomiTheme.hairline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .disabled(player == nil)
                #endif

                Button {
                    openFullScreenPlayer()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.caption2)
                        Text("全屏")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(NomiTheme.inkPrimary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(NomiTheme.elevated, in: Capsule())
                    .overlay(Capsule().stroke(NomiTheme.hairline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .disabled(player == nil)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
    }

    private func openFloatingMiniWindow() {
        #if os(macOS)
        guard let currentPlayer = player else { return }
        let titleText = activeEpisode.map { "\(item.title) · \($0.name)" } ?? item.title
        let progressPayloadBuilder: @MainActor () -> VodWatchHistoryUpsertPayload? = {
            guard let ep = activeEpisode else { return nil }
            let pos = currentPlayer.currentTime().seconds
            let dur = currentPlayer.currentItem?.duration.seconds ?? 0
            return VodWatchHistoryUpsertPayload(
                sourceID: activeSource.sourceID,
                sourceName: activeSource.sourceName,
                vodID: activeSource.vodID,
                vodName: item.title,
                vodPic: item.coverURL,
                lineName: activeLine?.name ?? "",
                episodeName: ep.name,
                episodeIndex: selectedEpisodeIndex,
                episodeURL: ep.url,
                positionSeconds: (pos.isFinite && pos > 0) ? pos : 0,
                durationSeconds: (dur.isFinite && dur > 0) ? dur : 0
            )
        }
        handedOffToFloatingWindow = true
        progressTimerTask?.cancel()
        progressTimerTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        Task { @MainActor in
            await Task.yield()
            MacVodWindowPresenter.shared.presentFloatingWindow(
                player: currentPlayer,
                title: titleText,
                onClose: {
                    if let payload = progressPayloadBuilder() {
                        Task { await state.saveVodProgress(payload) }
                    }
                }
            )
            dismiss()
        }
        #endif
    }

    private func openFullScreenPlayer() {
        #if os(macOS)
        guard let currentPlayer = player else { return }
        let titleText = activeEpisode.map { "\(item.title) · \($0.name)" } ?? item.title
        isInExternalFullScreen = true
        Task { @MainActor in
            await Task.yield()
            MacVodWindowPresenter.shared.presentFullScreenWindow(
                player: currentPlayer,
                title: titleText,
                onExit: {
                    isInExternalFullScreen = false
                }
            )
        }
        #else
        guard player != nil else { return }
        showIOSFullScreen = true
        #endif
    }

    private var sourcePickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("切换源")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(sourceOptions.enumerated()), id: \.element.id) { idx, opt in
                        let isSelected = idx == selectedSourceIndex
                        Button {
                            selectedSourceIndex = idx
                            selectedLineIndex = 0
                            selectedEpisodeIndex = min(selectedEpisodeIndex, max(0, (opt.playLines.first?.episodes.count ?? 1) - 1))
                            startPlayback(seekTo: currentPlaybackSeconds())
                        } label: {
                            HStack(spacing: 4) {
                                Text(opt.sourceName)
                                if !opt.remarks.isEmpty {
                                    Text(opt.remarks)
                                        .foregroundStyle(isSelected ? NomiTheme.accent.opacity(0.8) : NomiTheme.inkSecondary)
                                }
                            }
                            .font(.caption.weight(.medium))
                            .foregroundStyle(isSelected ? NomiTheme.accent : NomiTheme.inkPrimary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? NomiTheme.accentSoft : NomiTheme.elevated,
                                in: Capsule()
                            )
                            .overlay(
                                Capsule().stroke(
                                    isSelected ? NomiTheme.accent.opacity(0.4) : NomiTheme.hairline,
                                    lineWidth: 0.75
                                )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var linePickerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("线路")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Array(activeSource.playLines.enumerated()), id: \.element.id) { idx, line in
                        let isSelected = idx == selectedLineIndex
                        Button {
                            selectedLineIndex = idx
                            selectedEpisodeIndex = min(selectedEpisodeIndex, max(0, line.episodes.count - 1))
                            startPlayback(seekTo: currentPlaybackSeconds())
                        } label: {
                            Text(line.name)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(isSelected ? NomiTheme.accent : NomiTheme.inkPrimary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    isSelected ? NomiTheme.accentSoft : NomiTheme.elevated,
                                    in: Capsule()
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var episodesGridSection: some View {
        let maxNameLen = activeEpisodes.map(\.name.count).max() ?? 0
        let isLongTitles = maxNameLen > 12
        let isMediumTitles = maxNameLen > 6 && !isLongTitles
        #if os(macOS)
        let minColWidth: CGFloat = isLongTitles ? 210 : (isMediumTitles ? 152 : 88)
        #else
        let minColWidth: CGFloat = isLongTitles ? 160 : (isMediumTitles ? 132 : 84)
        #endif
        let columns = [GridItem(.adaptive(minimum: minColWidth), spacing: 8)]

        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("选集")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkSecondary)
                Spacer()
                Text("\(activeEpisodes.count) 集")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(NomiTheme.inkSecondary)
            }

            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(Array(activeEpisodes.enumerated()), id: \.element.id) { idx, ep in
                    let isSelected = idx == selectedEpisodeIndex
                    Button {
                        selectedEpisodeIndex = idx
                        startPlayback(seekTo: 0)
                    } label: {
                        Text(ep.name)
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? .white : NomiTheme.inkPrimary)
                            .lineLimit(isLongTitles ? 2 : 1)
                            .multilineTextAlignment(isLongTitles ? .leading : .center)
                            .frame(
                                maxWidth: .infinity,
                                minHeight: isLongTitles ? 32 : nil,
                                alignment: isLongTitles ? .leading : .center
                            )
                            .padding(.horizontal, 10)
                            .padding(.vertical, 8)
                            .background(
                                isSelected ? NomiTheme.accent : NomiTheme.elevated,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(isSelected ? Color.clear : NomiTheme.hairline, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    #if os(macOS)
                    .help(ep.name)
                    #endif
                }
            }
        }
    }

    private var infoSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !item.director.isEmpty {
                Text("导演：\(item.director)")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
            if !item.actor.isEmpty {
                Text("主演：\(item.actor)")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineLimit(2)
            }
            if !item.blurb.isEmpty {
                Text(item.blurb)
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .lineSpacing(3)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func restoreInitialSelectionAndPlay() {
        let hist = initialHistory ?? state.vodWatchHistory.first(where: {
            $0.sourceID == item.sourceID && $0.vodID == item.vodID
        })
        var resumeAt: Double = 0
        if let hist {
            if let srcIdx = sourceOptions.firstIndex(where: { $0.sourceID == hist.sourceID }) {
                selectedSourceIndex = srcIdx
            }
            if let lineIdx = activeSource.playLines.firstIndex(where: { $0.name == hist.lineName }) {
                selectedLineIndex = lineIdx
            }
            if hist.episodeIndex >= 0 && hist.episodeIndex < activeEpisodes.count {
                selectedEpisodeIndex = hist.episodeIndex
            }
            if hist.positionSeconds > 5 {
                resumeAt = hist.positionSeconds
            }
        }
        startPlayback(seekTo: resumeAt)
    }

    private func switchToNextSource() {
        guard sourceOptions.count > 1 else { return }
        selectedSourceIndex = (selectedSourceIndex + 1) % sourceOptions.count
        selectedLineIndex = 0
        selectedEpisodeIndex = min(selectedEpisodeIndex, max(0, activeEpisodes.count - 1))
        startPlayback(seekTo: currentPlaybackSeconds())
    }

    private func currentPlaybackSeconds() -> Double {
        guard let t = player?.currentTime().seconds, t.isFinite, t > 0 else { return 0 }
        return t
    }

    private func currentDurationSeconds() -> Double {
        guard let d = player?.currentItem?.duration.seconds, d.isFinite, d > 0 else { return 0 }
        return d
    }

    private func startPlayback(seekTo seconds: Double) {
        stopPlayer()
        streamError = nil

        guard let ep = activeEpisode else {
            streamError = "当前源暂无可播放剧集"
            return
        }
        if let line = activeLine, !line.isDirectStream {
            streamError = "当前线路（\(line.name)）为网页播放页，请切换到 m3u8 直链线路或更换片源"
            return
        }

        activeEpisodeURL = ep.url
        isLoadingStream = true
        MusicPlaybackController.shared.pauseIfPlaying()
        #if os(macOS)
        MacVodWindowPresenter.shared.closeFloatingWindow()
        #endif

        playbackStartTask = Task { @MainActor in
            guard let originalURL = URL(string: ep.url) else {
                isLoadingStream = false
                streamError = "播放地址无效"
                return
            }

            let streamURL = await VodLocalStreamProxy.shared.proxiedURLAsync(
                for: originalURL,
                stripAds: useProxyStripAds
            ) ?? originalURL

            guard !Task.isCancelled else { return }

            #if os(iOS)
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .moviePlayback, options: [])
            try? session.setActive(true)
            #endif

            let asset = AVURLAsset(url: streamURL)
            let playerItem = AVPlayerItem(asset: asset)
            let avPlayer = AVPlayer(playerItem: playerItem)

            guard !Task.isCancelled else {
                avPlayer.pause()
                return
            }

            statusObservation = playerItem.observe(\.status, options: [.new]) { observed, _ in
                let status = observed.status
                let errText = observed.error?.localizedDescription
                Task { @MainActor in
                    switch status {
                    case .readyToPlay:
                        isLoadingStream = false
                        streamError = nil
                    case .failed:
                        isLoadingStream = false
                        streamError = errText ?? "视频流加载失败，可尝试换源或开启去广告代理"
                    default:
                        break
                    }
                }
            }

            player = avPlayer
            if seconds > 3 {
                let target = CMTime(seconds: seconds, preferredTimescale: 600)
                await avPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
            }
            guard !Task.isCancelled else {
                avPlayer.pause()
                return
            }
            avPlayer.play()
            if playbackRate != 1.0 {
                avPlayer.rate = playbackRate
            }

            startProgressSyncLoop()
        }
    }

    private func startProgressSyncLoop() {
        progressTimerTask?.cancel()
        progressTimerTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled else { break }
                await persistCurrentProgress()
            }
        }
    }

    private func snapshotProgressPayload() -> VodWatchHistoryUpsertPayload? {
        guard let ep = activeEpisode else { return nil }
        let pos = currentPlaybackSeconds()
        let dur = currentDurationSeconds()
        guard pos > 1 || dur > 0 else { return nil }

        return VodWatchHistoryUpsertPayload(
            sourceID: activeSource.sourceID,
            sourceName: activeSource.sourceName,
            vodID: activeSource.vodID,
            vodName: item.title,
            vodPic: item.coverURL,
            lineName: activeLine?.name ?? "",
            episodeName: ep.name,
            episodeIndex: selectedEpisodeIndex,
            episodeURL: ep.url,
            positionSeconds: pos,
            durationSeconds: dur
        )
    }

    private func persistCurrentProgress() async {
        guard let payload = snapshotProgressPayload() else { return }
        await state.saveVodProgress(payload)
    }

    private func stopPlayer() {
        playbackStartTask?.cancel()
        playbackStartTask = nil
        progressTimerTask?.cancel()
        progressTimerTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        player?.pause()
        player = nil
        isLoadingStream = false
    }
}

// MARK: - Integrations Hub Detail View (Sources + Search + History)

struct VodHubDetailView: View {
    @Bindable var state: NomiAppState

    @State private var showAddSheet = false
    @State private var testingSourceIDs: Set<String> = []
    @State private var searchQuery: String = ""
    @State private var isSearching: Bool = false
    @State private var searchResults: [VodMediaCard] = []
    @State private var searchSourceErrors: [String: String] = [:]
    @State private var hasSearched: Bool = false
    @State private var activePlayerCard: VodMediaCard?
    @State private var activeHistorySeed: VodWatchHistoryItem?
    @State private var loadingHistoryID: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                heroCard

                if state.enabledVodSourceCount > 0 {
                    quickSearchSection
                }

                if !state.vodWatchHistory.isEmpty {
                    watchHistorySection
                }

                sourcesSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 24)
        }
        .background(NomiTheme.canvas)
        .integrationDetailHeader(title: "VOD 影视源")
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 0) {
                Divider()
                Button {
                    showAddSheet = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "plus")
                            .font(.subheadline.weight(.semibold))
                        Text("添加 VOD 源")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(NomiTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .background(NomiTheme.canvas)
        }
        .sheet(isPresented: $showAddSheet) {
            AddVodSourceSheet(state: state)
        }
        .sheet(item: $activePlayerCard) { card in
            VodPlayerSheetView(item: card, state: state, initialHistory: activeHistorySeed)
        }
        .task {
            await state.refreshVodSources()
            await state.refreshVodHistory()
        }
    }

    private var heroCard: some View {
        VStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                Color(red: 0.22, green: 0.42, blue: 0.92),
                                Color(red: 0.48, green: 0.24, blue: 0.86)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 60, height: 60)
                Image(systemName: "play.tv.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
            }

            Text("VOD 影视源")
                .font(.headline)
                .foregroundStyle(NomiTheme.inkPrimary)

            HStack(spacing: 6) {
                Circle()
                    .fill(state.enabledVodSourceCount > 0 ? Color.green : NomiTheme.inkSecondary.opacity(0.4))
                    .frame(width: 7, height: 7)
                Text(state.enabledVodSourceCount > 0 ? "已启用 \(state.enabledVodSourceCount) 个源" : "未配置源")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(NomiTheme.inkSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 20)
        .background(
            NomiTheme.elevated,
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(NomiTheme.hairline, lineWidth: 0.75)
        )
    }

    private var quickSearchSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("搜索影片")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)
                .padding(.leading, 4)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(NomiTheme.inkSecondary)

                TextField("输入片名搜索", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .onSubmit {
                        runSearch()
                    }

                if isSearching {
                    ProgressView()
                        .controlSize(.small)
                } else if !searchQuery.isEmpty {
                    Button {
                        runSearch()
                    } label: {
                        Text("搜索")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(NomiTheme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(
                NomiTheme.elevated,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(NomiTheme.hairline, lineWidth: 0.75)
            )

            if !searchResults.isEmpty {
                VStack(spacing: 8) {
                    ForEach(searchResults) { card in
                        VodMediaCardView(item: card, state: state)
                    }
                }
            } else if hasSearched && !isSearching {
                Text("未找到匹配影片")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .padding(.leading, 4)
            }

            if !searchSourceErrors.isEmpty {
                ForEach(Array(searchSourceErrors.keys.sorted()), id: \.self) { name in
                    if let err = searchSourceErrors[name] {
                        Text("\(name)：\(err)")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                            .padding(.leading, 4)
                    }
                }
            }
        }
    }

    private var watchHistorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("最近观看")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)
                .padding(.leading, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(state.vodWatchHistory) { hist in
                        Button {
                            openHistoryItem(hist)
                        } label: {
                            HStack(spacing: 10) {
                                Group {
                                    if let url = URL(string: hist.vodPic), !hist.vodPic.isEmpty {
                                        AsyncImage(url: url) { phase in
                                            switch phase {
                                            case let .success(image):
                                                image.resizable().scaledToFill()
                                            default:
                                                Color.black.opacity(0.2)
                                            }
                                        }
                                    } else {
                                        Color.black.opacity(0.2)
                                    }
                                }
                                .frame(width: 40, height: 54)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                                VStack(alignment: .leading, spacing: 4) {
                                    Text(hist.vodName)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(NomiTheme.inkPrimary)
                                        .lineLimit(1)

                                    Text(hist.episodeName.isEmpty ? hist.sourceName : "\(hist.episodeName) · \(formatTime(hist.positionSeconds))")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(NomiTheme.inkSecondary)
                                        .lineLimit(1)
                                }

                                if loadingHistoryID == hist.id {
                                    ProgressView()
                                        .controlSize(.mini)
                                }
                            }
                            .padding(8)
                            .frame(width: 196, alignment: .leading)
                            .background(
                                NomiTheme.elevated,
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(NomiTheme.hairline, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                Task { await state.deleteVodHistory(hist) }
                            } label: {
                                Label("移除记录", systemImage: "trash")
                            }
                        }
                    }
                }
            }
        }
    }

    private var sourcesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("已配置源")
                .font(.caption.weight(.semibold))
                .foregroundStyle(NomiTheme.inkSecondary)
                .padding(.leading, 4)

            if state.vodSources.isEmpty {
                Text("暂无 VOD 源，点击下方按钮添加苹果 CMS JSON 接口地址。")
                    .font(.caption)
                    .foregroundStyle(NomiTheme.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(
                        NomiTheme.elevated,
                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                    )
            } else {
                VStack(spacing: 10) {
                    ForEach(state.vodSources) { src in
                        sourceRow(src)
                    }
                }
            }
        }
    }

    private func sourceRow(_ src: VodSourceConfig) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Circle()
                    .fill(statusDotColor(for: src))
                    .frame(width: 8, height: 8)

                VStack(alignment: .leading, spacing: 2) {
                    Text(src.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                    Text(src.baseURL)
                        .font(.caption2.monospaced())
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .lineLimit(1)
                }

                Spacer()

                Toggle("", isOn: Binding(
                    get: { src.isEnabled },
                    set: { newValue in
                        Task { await state.toggleVodSource(src, isEnabled: newValue) }
                    }
                ))
                .labelsHidden()
            }

            if !src.lastTestMessage.isEmpty {
                Text(src.lastTestMessage)
                    .font(.caption2)
                    .foregroundStyle(src.lastTestOK == true ? Color.green : .orange)
            }

            HStack(spacing: 12) {
                Button {
                    testExistingSource(src)
                } label: {
                    HStack(spacing: 4) {
                        if testingSourceIDs.contains(src.id) {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "bolt.horizontal")
                                .font(.caption2)
                        }
                        Text("测试连接")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(NomiTheme.accent)
                }
                .buttonStyle(.plain)
                .disabled(testingSourceIDs.contains(src.id))

                Spacer()

                Button(role: .destructive) {
                    Task { await state.deleteVodSource(src) }
                } label: {
                    Text("删除")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.red.opacity(0.85))
                }
                .buttonStyle(.plain)
            }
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
    }

    private func statusDotColor(for src: VodSourceConfig) -> Color {
        if !src.isEnabled { return NomiTheme.inkSecondary.opacity(0.35) }
        if src.lastTestOK == true { return .green }
        if src.lastTestOK == false { return .orange }
        return NomiTheme.accent
    }

    private func testExistingSource(_ src: VodSourceConfig) {
        testingSourceIDs.insert(src.id)
        Task {
            defer { testingSourceIDs.remove(src.id) }
            _ = try? await state.testVodSource(baseURL: src.baseURL, sourceID: src.id)
        }
    }

    private func runSearch() {
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        isSearching = true
        hasSearched = true
        Task {
            defer { isSearching = false }
            do {
                let res = try await state.searchVod(query: q, limit: 20)
                searchResults = res.items
                searchSourceErrors = res.sourceErrors
            } catch {
                searchResults = []
                searchSourceErrors = ["搜索失败": error.localizedDescription]
            }
        }
    }

    private func openHistoryItem(_ hist: VodWatchHistoryItem) {
        loadingHistoryID = hist.id
        Task {
            defer { loadingHistoryID = nil }
            if let detail = try? await state.fetchVodDetail(sourceID: hist.sourceID, vodID: hist.vodID) {
                activeHistorySeed = hist
                activePlayerCard = detail
            } else if !hist.episodeURL.isEmpty {
                let fallback = VodMediaCard(
                    id: "\(hist.sourceID):\(hist.vodID)",
                    sourceID: hist.sourceID,
                    sourceName: hist.sourceName,
                    vodID: hist.vodID,
                    title: hist.vodName,
                    coverURL: hist.vodPic,
                    playableLineName: hist.lineName,
                    episodeCount: 1,
                    firstEpisodeName: hist.episodeName,
                    firstEpisodeURL: hist.episodeURL,
                    playLines: [
                        VodPlayLine(
                            name: hist.lineName.isEmpty ? "默认" : hist.lineName,
                            isDirectStream: true,
                            episodes: [VodEpisode(index: hist.episodeIndex, name: hist.episodeName.isEmpty ? "正片" : hist.episodeName, url: hist.episodeURL)]
                        )
                    ]
                )
                activeHistorySeed = hist
                activePlayerCard = fallback
            }
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds))
        let m = total / 60
        let s = total % 60
        return String(format: "%d:%02d", m, s)
    }
}

// MARK: - Add Source Sheet

private struct AddVodSourceSheet: View {
    let state: NomiAppState
    @Environment(\.dismiss) private var dismiss

    private enum Field: Hashable {
        case name
        case url
    }

    @State private var name: String = ""
    @State private var baseURL: String = ""
    @State private var isTesting: Bool = false
    @State private var isSaving: Bool = false
    @State private var testResult: VodSourceTestResult?
    @State private var errorMessage: String?
    @FocusState private var focusedField: Field?

    private var trimmedName: String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedURL: String {
        baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canTest: Bool {
        !trimmedURL.isEmpty && !isTesting && !isSaving
    }

    private var canSave: Bool {
        !trimmedName.isEmpty && !trimmedURL.isEmpty && !isSaving
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color(red: 0.22, green: 0.42, blue: 0.92),
                                    Color(red: 0.48, green: 0.24, blue: 0.86)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 34, height: 34)
                    Image(systemName: "play.tv.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                }

                Text("添加 VOD 源")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NomiTheme.inkPrimary)

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .frame(width: 30, height: 30)
                        .background(NomiTheme.elevated, in: Circle())
                        .overlay(Circle().stroke(NomiTheme.hairline, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 14)

            Divider().opacity(0.6)

            // Form Body
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text("名称")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary)

                    TextField("例如 豪华资源", text: $name)
                        .textFieldStyle(.plain)
                        .font(.subheadline)
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .focused($focusedField, equals: .name)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            NomiTheme.elevated,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(
                                    focusedField == .name ? NomiTheme.accent : NomiTheme.hairline,
                                    lineWidth: focusedField == .name ? 1.25 : 0.75
                                )
                        )
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text("接口地址")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkSecondary)

                    TextField("https://example.com/api.php/provide/vod", text: $baseURL)
                        .textFieldStyle(.plain)
                        .font(.subheadline.monospaced())
                        .foregroundStyle(NomiTheme.inkPrimary)
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        #endif
                        .autocorrectionDisabled()
                        .focused($focusedField, equals: .url)
                        .onSubmit {
                            if canTest { runTest() }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            NomiTheme.elevated,
                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(
                                    focusedField == .url ? NomiTheme.accent : NomiTheme.hairline,
                                    lineWidth: focusedField == .url ? 1.25 : 0.75
                                )
                        )
                }

                if let res = testResult {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: res.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(res.ok ? Color.green : .orange)
                            .padding(.top, 1)

                        VStack(alignment: .leading, spacing: 3) {
                            Text(res.message)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(NomiTheme.inkPrimary)
                            if !res.sampleTitle.isEmpty {
                                Text("\(res.sampleTitle) · \(res.latencyMs) ms")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(NomiTheme.inkSecondary)
                            }
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(11)
                    .background(
                        (res.ok ? Color.green : Color.orange).opacity(0.10),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke((res.ok ? Color.green : Color.orange).opacity(0.28), lineWidth: 0.75)
                    )
                }

                if let errorMessage {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.red)
                        Text(errorMessage)
                            .font(.caption)
                            .foregroundStyle(.red)
                        Spacer(minLength: 0)
                    }
                    .padding(10)
                    .background(
                        Color.red.opacity(0.08),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
            }
            .padding(20)

            Divider().opacity(0.6)

            // Footer Actions
            HStack(spacing: 10) {
                Button {
                    runTest()
                } label: {
                    HStack(spacing: 6) {
                        if isTesting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "bolt.horizontal")
                                .font(.caption.weight(.semibold))
                        }
                        Text(isTesting ? "测试中..." : "测试连接")
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(canTest ? NomiTheme.inkPrimary : NomiTheme.inkSecondary.opacity(0.5))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        NomiTheme.elevated,
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(NomiTheme.hairline, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canTest)

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Text("取消")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(NomiTheme.inkSecondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                }
                .buttonStyle(.plain)

                Button {
                    saveSource()
                } label: {
                    HStack(spacing: 6) {
                        if isSaving {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                        Text("保存")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 9)
                    .background(
                        NomiTheme.accent.opacity(canSave ? 1.0 : 0.35),
                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(!canSave)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
            .background(NomiTheme.canvas)
        }
        .background(NomiTheme.canvas)
        #if os(macOS)
        .frame(width: 460)
        .fixedSize(horizontal: false, vertical: true)
        #else
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
        #endif
        .onAppear {
            focusedField = .name
        }
    }

    private func runTest() {
        errorMessage = nil
        isTesting = true
        let url = trimmedURL
        Task {
            defer { isTesting = false }
            do {
                testResult = try await state.testVodSource(baseURL: url)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func saveSource() {
        errorMessage = nil
        isSaving = true
        let cleanName = trimmedName
        let cleanURL = trimmedURL
        Task {
            defer { isSaving = false }
            do {
                _ = try await state.addVodSource(name: cleanName, baseURL: cleanURL)
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

// MARK: - Native AVKit Player Wrapper (Full Screen + PiP Support)

#if os(macOS)
private struct VodNativePlayerView: NSViewRepresentable {
    let player: AVPlayer?

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .floating
        view.showsFullScreenToggleButton = true
        view.allowsPictureInPicturePlayback = true
        view.showsFrameSteppingButtons = false
        view.showsSharingServiceButton = false
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player = nil
    }
}

@MainActor
final class MacVodWindowPresenter: NSObject, NSWindowDelegate {
    static let shared = MacVodWindowPresenter()

    private var floatingWindow: NSWindow?
    private var floatingPlayer: AVPlayer?
    private var floatingOnClose: (() -> Void)?

    private var fullScreenWindow: NSWindow?
    private var fullScreenPlayer: AVPlayer?
    private var fullScreenOnExit: (() -> Void)?

    private override init() {
        super.init()
    }

    func presentFloatingWindow(
        player: AVPlayer,
        title: String,
        onClose: (() -> Void)? = nil
    ) {
        closeFloatingWindow()

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 270),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.titlebarAppearsTransparent = true
        win.isMovableByWindowBackground = true
        win.level = .floating
        win.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        win.contentAspectRatio = NSSize(width: 16, height: 9)
        win.minSize = NSSize(width: 320, height: 180)
        win.backgroundColor = .black
        win.isReleasedWhenClosed = false
        win.delegate = self

        let playerView = AVPlayerView()
        playerView.controlsStyle = .floating
        playerView.showsFullScreenToggleButton = true
        playerView.allowsPictureInPicturePlayback = true
        playerView.player = player
        win.contentView = playerView

        if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            let origin = NSPoint(
                x: visible.maxX - 504,
                y: visible.minY + 24
            )
            win.setFrameOrigin(origin)
        } else {
            win.center()
        }

        floatingWindow = win
        floatingPlayer = player
        floatingOnClose = onClose

        win.makeKeyAndOrderFront(nil)
    }

    func presentFullScreenWindow(
        player: AVPlayer,
        title: String,
        onExit: (() -> Void)? = nil
    ) {
        if let existing = fullScreenWindow {
            existing.makeKeyAndOrderFront(nil)
            return
        }

        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.title = title
        win.backgroundColor = .black
        win.isReleasedWhenClosed = false
        win.collectionBehavior = [.fullScreenPrimary]
        win.delegate = self

        let playerView = AVPlayerView()
        playerView.controlsStyle = .floating
        playerView.showsFullScreenToggleButton = true
        playerView.allowsPictureInPicturePlayback = true
        playerView.player = player
        win.contentView = playerView

        fullScreenWindow = win
        fullScreenPlayer = player
        fullScreenOnExit = onExit

        win.center()
        win.makeKeyAndOrderFront(nil)
        win.toggleFullScreen(nil)
    }

    func closeFloatingWindow() {
        if let win = floatingWindow {
            win.delegate = nil
            if let pv = win.contentView as? AVPlayerView {
                pv.player = nil
            }
            win.close()
        }
        floatingOnClose?()
        floatingOnClose = nil
        floatingPlayer?.pause()
        floatingPlayer = nil
        floatingWindow = nil
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow else { return }
        if closing === floatingWindow {
            if let pv = closing.contentView as? AVPlayerView {
                pv.player = nil
            }
            floatingOnClose?()
            floatingOnClose = nil
            floatingPlayer?.pause()
            floatingPlayer = nil
            floatingWindow = nil
        } else if closing === fullScreenWindow {
            if let pv = closing.contentView as? AVPlayerView {
                pv.player = nil
            }
            let exitCallback = fullScreenOnExit
            fullScreenOnExit = nil
            fullScreenPlayer = nil
            fullScreenWindow = nil
            exitCallback?()
        }
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        guard let win = notification.object as? NSWindow, win === fullScreenWindow else { return }
        win.close()
    }
}
#else
private struct VodNativePlayerView: UIViewControllerRepresentable {
    let player: AVPlayer?

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = player
        vc.showsPlaybackControls = true
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.entersFullScreenWhenPlaybackBegins = false
        vc.exitsFullScreenWhenPlaybackEnds = false
        return vc
    }

    func updateUIViewController(_ uiViewController: AVPlayerViewController, context: Context) {
        if uiViewController.player !== player {
            uiViewController.player = player
        }
    }

    static func dismantleUIViewController(_ uiViewController: AVPlayerViewController, coordinator: ()) {
        uiViewController.player = nil
    }
}

private struct IOSFullScreenVodPlayerContainer: View {
    let player: AVPlayer
    let title: String
    let onClose: () -> Void

    @State private var isReadyToAttach = false

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()

            if isReadyToAttach {
                VodNativePlayerView(player: player)
                    .ignoresSafeArea()
            }

            HStack(spacing: 12) {
                Button {
                    isReadyToAttach = false
                    requestOrientation(.portrait)
                    Task { @MainActor in
                        await Task.yield()
                        onClose()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(.black.opacity(0.55), in: Circle())
                }

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                    .shadow(color: .black.opacity(0.6), radius: 4, x: 0, y: 1)

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
        }
        .statusBarHidden(true)
        .onAppear {
            requestOrientation(.landscapeRight)
            Task { @MainActor in
                await Task.yield()
                isReadyToAttach = true
            }
        }
        .onDisappear {
            isReadyToAttach = false
            requestOrientation(.portrait)
        }
    }

    private func requestOrientation(_ mask: UIInterfaceOrientationMask) {
        guard let windowScene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first
        else { return }
        windowScene.requestGeometryUpdate(.iOS(interfaceOrientations: mask)) { _ in }
    }
}
#endif
