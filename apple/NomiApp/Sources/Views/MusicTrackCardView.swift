import SwiftUI
@preconcurrency import AVFoundation
import Observation
import NomiCore

@MainActor
@Observable
final class MusicPlaybackController {
    static let shared = MusicPlaybackController()

    private(set) var activeTrackID: String?
    private(set) var loadingTrackID: String?
    private(set) var isPlaying: Bool = false
    private(set) var currentTime: Double = 0
    private(set) var duration: Double = 0
    private(set) var errorByTrackID: [String: String] = [:]
    private(set) var resolvedCoverByTrackID: [String: String] = [:]
    private(set) var lyricsByTrackID: [String: [LrcLyricLine]] = [:]
    private(set) var loadingLyricsTrackIDs: Set<String> = []

    private var player: AVPlayer?
    private var timeObserverToken: Any?
    private var endObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var statusObservation: NSKeyValueObservation?
    private var loadTask: Task<Void, Never>?

    private init() {
        #if os(iOS)
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let rawType = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = rawType.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            Task { @MainActor [weak self] in
                guard let self else { return }
                if type == .began {
                    self.player?.pause()
                    self.isPlaying = false
                }
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let rawReason = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor [weak self] in
                guard let self else { return }
                if reason == .oldDeviceUnavailable {
                    self.player?.pause()
                    self.isPlaying = false
                }
            }
        }
        #endif
    }

    func pauseIfPlaying() {
        if isPlaying {
            player?.pause()
            isPlaying = false
        }
    }

    func togglePlayback(for track: MusicTrackCard, state: NomiAppState) {
        if loadingTrackID == track.id {
            loadTask?.cancel()
            loadingTrackID = nil
            return
        }

        if activeTrackID == track.id, let player {
            if isPlaying {
                player.pause()
                isPlaying = false
            } else {
                if duration > 0 && currentTime >= max(0, duration - 0.35) {
                    seek(to: 0)
                }
                configureAudioSessionIfNeeded()
                player.play()
                isPlaying = true
            }
            return
        }

        startTrack(track, state: state, startAt: nil)
    }

    func playFromLyric(for track: MusicTrackCard, at seconds: Double, state: NomiAppState) {
        if activeTrackID == track.id, let player {
            seek(to: seconds)
            if !isPlaying {
                configureAudioSessionIfNeeded()
                player.play()
                isPlaying = true
            }
            return
        }
        startTrack(track, state: state, startAt: seconds)
    }

    func seek(to seconds: Double) {
        guard let player else { return }
        let clamped = max(0, duration > 0 ? min(seconds, duration) : seconds)
        currentTime = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func stopCurrent() {
        loadTask?.cancel()
        loadTask = nil
        statusObservation?.invalidate()
        statusObservation = nil
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        if let player, let token = timeObserverToken {
            player.removeTimeObserver(token)
        }
        timeObserverToken = nil
        player?.pause()
        player = nil
        isPlaying = false
        currentTime = 0
        duration = 0
        activeTrackID = nil
        loadingTrackID = nil
    }

    func ensureLyricsLoaded(for track: MusicTrackCard, state: NomiAppState) async {
        if lyricsByTrackID[track.id] != nil || loadingLyricsTrackIDs.contains(track.id) {
            return
        }
        loadingLyricsTrackIDs.insert(track.id)
        defer { loadingLyricsTrackIDs.remove(track.id) }

        do {
            let res = try await state.fetchMusicLyric(
                platform: track.platform,
                lyricID: track.lyricID
            )
            let parsed = LrcLyricParser.parse(lyric: res.lyric, tlyric: res.tlyric)
            lyricsByTrackID[track.id] = parsed
        } catch {
            // Do not permanently cache empty lyrics on transient network error so retry remains possible
        }
    }

    private func startTrack(
        _ track: MusicTrackCard,
        state: NomiAppState,
        startAt: Double?
    ) {
        stopCurrent()
        #if os(macOS)
        MacVodWindowPresenter.shared.closeFloatingWindow()
        #endif
        errorByTrackID[track.id] = nil
        loadingTrackID = track.id
        let needLyric = lyricsByTrackID[track.id] == nil

        loadTask = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let resolved = try await state.resolveMusicPlayback(
                    track: track,
                    bitrate: 320,
                    includeLyric: needLyric
                )
                guard !Task.isCancelled else { return }

                if !resolved.coverURL.isEmpty {
                    self.resolvedCoverByTrackID[track.id] = resolved.coverURL
                }
                if needLyric && (!resolved.lyric.isEmpty || !resolved.tlyric.isEmpty) {
                    self.lyricsByTrackID[track.id] = LrcLyricParser.parse(
                        lyric: resolved.lyric,
                        tlyric: resolved.tlyric
                    )
                }

                guard resolved.ok,
                      !resolved.playURL.isEmpty,
                      let streamURL = URL(string: resolved.playURL)
                else {
                    self.loadingTrackID = nil
                    self.errorByTrackID[track.id] = resolved.message.isEmpty
                        ? "暂无法获取播放链接"
                        : resolved.message
                    return
                }

                self.configureAudioSessionIfNeeded()

                var assetOptions: [String: Any] = [:]
                if !resolved.headers.isEmpty {
                    assetOptions["AVURLAssetHTTPHeaderFieldsKey"] = resolved.headers
                }
                let asset = AVURLAsset(url: streamURL, options: assetOptions.isEmpty ? nil : assetOptions)
                let item = AVPlayerItem(asset: asset)
                let avPlayer = AVPlayer(playerItem: item)

                let trackKey = track.id
                self.statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
                    let status = observedItem.status
                    let errDesc = observedItem.error?.localizedDescription
                    Task { @MainActor [weak self] in
                        guard let self, self.activeTrackID == trackKey else { return }
                        if status == .failed {
                            self.errorByTrackID[trackKey] = errDesc ?? "音频流加载失败"
                            self.stopCurrent()
                        }
                    }
                }

                let interval = CMTime(seconds: 0.2, preferredTimescale: 600)
                self.timeObserverToken = avPlayer.addPeriodicTimeObserver(
                    forInterval: interval,
                    queue: .main
                ) { [weak self] time in
                    let secs = time.seconds
                    Task { @MainActor [weak self] in
                        guard let self, self.activeTrackID == trackKey else { return }
                        if secs.isFinite && secs >= 0 {
                            self.currentTime = secs
                        }
                        if let itemDur = self.player?.currentItem?.duration.seconds,
                           itemDur.isFinite && itemDur > 0 {
                            self.duration = itemDur
                        }
                    }
                }

                self.endObserver = NotificationCenter.default.addObserver(
                    forName: .AVPlayerItemDidPlayToEndTime,
                    object: item,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeTrackID == trackKey else { return }
                        self.isPlaying = false
                        self.currentTime = 0
                        self.player?.seek(to: .zero)
                    }
                }

                self.player = avPlayer
                self.activeTrackID = track.id
                self.loadingTrackID = nil

                if let startAt, startAt > 0 {
                    let seekTime = CMTime(seconds: startAt, preferredTimescale: 600)
                    await avPlayer.seek(to: seekTime, toleranceBefore: .zero, toleranceAfter: .zero)
                    guard !Task.isCancelled else { return }
                    self.currentTime = startAt
                }

                avPlayer.play()
                self.isPlaying = true

                if let loadedDuration = try? await asset.load(.duration) {
                    let durSeconds = loadedDuration.seconds
                    if !Task.isCancelled,
                       self.activeTrackID == track.id,
                       durSeconds.isFinite && durSeconds > 0 {
                        self.duration = durSeconds
                    }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self.loadingTrackID = nil
                self.errorByTrackID[track.id] = error.localizedDescription
            }
        }
    }

    private func configureAudioSessionIfNeeded() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [])
        try? session.setActive(true)
        #endif
    }
}

struct MusicTrackCardView: View {
    let track: MusicTrackCard
    let state: NomiAppState

    @State private var playback = MusicPlaybackController.shared
    @State private var isLyricsExpanded: Bool = false
    @State private var isScrubbing: Bool = false
    @State private var scrubValue: Double = 0

    private var isActive: Bool {
        playback.activeTrackID == track.id
    }

    private var isLoading: Bool {
        playback.loadingTrackID == track.id
    }

    private var isTrackPlaying: Bool {
        isActive && playback.isPlaying
    }

    private var effectiveCoverURL: URL? {
        let raw = playback.resolvedCoverByTrackID[track.id] ?? track.coverURL
        guard !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    private var artistAlbumLine: String {
        let artist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let album = track.album.trimmingCharacters(in: .whitespacesAndNewlines)
        if !artist.isEmpty && !album.isEmpty && album != track.name {
            return "\(artist) · \(album)"
        }
        if !artist.isEmpty {
            return artist
        }
        return album
    }

    private var lyricLines: [LrcLyricLine]? {
        playback.lyricsByTrackID[track.id]
    }

    private var activeLyricIndex: Int? {
        guard isActive, let lines = lyricLines else { return nil }
        let probeTime = isScrubbing ? scrubValue : playback.currentTime
        return LrcLyricParser.activeLineIndex(in: lines, at: probeTime)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                coverBadgeView

                VStack(alignment: .leading, spacing: 3) {
                    Text(track.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NomiTheme.inkPrimary)
                        .lineLimit(1)

                    if !artistAlbumLine.isEmpty {
                        Text(artistAlbumLine)
                            .font(.caption)
                            .foregroundStyle(NomiTheme.inkSecondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 8)

                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        isLyricsExpanded.toggle()
                    }
                    if isLyricsExpanded {
                        Task {
                            await playback.ensureLyricsLoaded(for: track, state: state)
                        }
                    }
                } label: {
                    Image(systemName: "text.quote")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(isLyricsExpanded ? NomiTheme.accent : NomiTheme.inkSecondary)
                        .frame(width: 30, height: 30)
                        .background(
                            isLyricsExpanded ? NomiTheme.accentSoft : NomiTheme.elevated,
                            in: Circle()
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isLyricsExpanded ? "收起歌词" : "展开歌词")

                Button {
                    playback.togglePlayback(for: track, state: state)
                } label: {
                    ZStack {
                        Circle()
                            .fill(isTrackPlaying ? NomiTheme.accent : NomiTheme.inkPrimary)
                            .frame(width: 34, height: 34)

                        if isLoading {
                            ProgressView()
                                .controlSize(.small)
                                .tint(NomiTheme.canvas)
                        } else {
                            Image(systemName: isTrackPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 13, weight: .bold))
                                .foregroundStyle(NomiTheme.canvas)
                                .offset(x: isTrackPlaying ? 0 : 1)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isTrackPlaying ? "暂停 \(track.name)" : "播放 \(track.name)")
            }
            .padding(12)

            if isActive {
                progressScrubberRow
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            } else if let err = playback.errorByTrackID[track.id], !err.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.accent)
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(NomiTheme.accent)
                        .lineLimit(2)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }

            if isLyricsExpanded {
                Divider()
                    .overlay(NomiTheme.hairline.opacity(0.75))
                lyricsDrawerView
            }
        }
        .frame(maxWidth: 440, alignment: .leading)
        .background(
            NomiTheme.surface,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    isTrackPlaying ? NomiTheme.accent.opacity(0.45) : NomiTheme.hairline,
                    lineWidth: isTrackPlaying ? 1.0 : 0.75
                )
        )
    }

    private var coverBadgeView: some View {
        ZStack(alignment: .bottomTrailing) {
            Group {
                if let url = effectiveCoverURL {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case let .success(image):
                            image
                                .resizable()
                                .interpolation(.high)
                                .scaledToFill()
                        default:
                            coverPlaceholder
                        }
                    }
                } else {
                    coverPlaceholder
                }
            }
            .frame(width: 46, height: 46)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.black.opacity(0.08), lineWidth: 0.5)
            )

            Image(track.platform.logoAssetName)
                .resizable()
                .interpolation(.high)
                .scaledToFill()
                .frame(width: 17, height: 17)
                .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .stroke(NomiTheme.surface, lineWidth: 1.5)
                )
                .offset(x: 3, y: 3)
                .accessibilityLabel(track.platform.displayName)
        }
    }

    private var coverPlaceholder: some View {
        ZStack {
            NomiTheme.elevated
            Image(systemName: "music.note")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(NomiTheme.inkSecondary.opacity(0.7))
        }
    }

    private var progressScrubberRow: some View {
        let total = max(playback.duration, 0)
        let displayedCurrent = isScrubbing ? scrubValue : playback.currentTime
        let upperBound = total > 0 ? total : max(displayedCurrent, 1)

        return HStack(spacing: 10) {
            Slider(
                value: Binding(
                    get: { min(max(0, displayedCurrent), upperBound) },
                    set: { newVal in
                        isScrubbing = true
                        scrubValue = newVal
                    }
                ),
                in: 0...upperBound
            ) { editing in
                if !editing && isScrubbing {
                    let target = scrubValue
                    isScrubbing = false
                    playback.seek(to: target)
                }
            }
            .tint(NomiTheme.accent)
            .controlSize(.mini)
            .disabled(total <= 0)

            Text("\(Self.formatDuration(displayedCurrent)) / \(total > 0 ? Self.formatDuration(total) : "--:--")")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(NomiTheme.inkSecondary)
        }
    }

    @ViewBuilder
    private var lyricsDrawerView: some View {
        if playback.loadingLyricsTrackIDs.contains(track.id) && lyricLines == nil {
            HStack {
                Spacer()
                ProgressView()
                    .controlSize(.small)
                Spacer()
            }
            .frame(height: 120)
        } else if let lines = lyricLines, !lines.isEmpty {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(lines) { line in
                            let isCurrent = activeLyricIndex == line.id
                            Button {
                                if let t = line.time {
                                    playback.playFromLyric(for: track, at: t, state: state)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(line.text)
                                        .font(isCurrent ? .subheadline.weight(.semibold) : .footnote)
                                        .foregroundStyle(
                                            isCurrent
                                                ? NomiTheme.accent
                                                : NomiTheme.inkSecondary.opacity(isActive ? 0.72 : 0.92)
                                        )
                                        .fixedSize(horizontal: false, vertical: true)

                                    if let trans = line.translation, !trans.isEmpty {
                                        Text(trans)
                                            .font(.caption2)
                                            .foregroundStyle(
                                                isCurrent
                                                    ? NomiTheme.accent.opacity(0.85)
                                                    : NomiTheme.inkSecondary.opacity(0.6)
                                            )
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(line.time == nil)
                            .id(line.id)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 14)
                }
                .frame(maxHeight: 180)
                .onChange(of: activeLyricIndex) { _, newIndex in
                    guard let newIndex else { return }
                    withAnimation(.easeInOut(duration: 0.26)) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
                .onAppear {
                    if let currentIdx = activeLyricIndex {
                        proxy.scrollTo(currentIdx, anchor: .center)
                    }
                }
            }
        } else {
            Text("暂无歌词")
                .font(.caption)
                .foregroundStyle(NomiTheme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        }
    }

    private static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "00:00" }
        let total = Int(seconds.rounded(.down))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}
