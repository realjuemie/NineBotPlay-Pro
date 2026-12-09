import Combine
import MediaPlayer
import UIKit

enum MusicCaptureSource: String, CaseIterable, Identifiable {
    case local = "本地音频"
    case appleMusic = "Apple Music"
    case systemAudio = "系统音频听写"
    case carPlay = "CarPlay 歌词"

    var id: Self { self }
}

struct CarPlayLyricLines: Equatable {
    let current: String
    let next: String

    var caption: String {
        [current, next].map { $0.split(whereSeparator: \.isNewline).joined(separator: " ") }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

@MainActor final class PhoneMusicCapture: ObservableObject {
    @Published var source: MusicCaptureSource {
        didSet {
            defaults.set(source.rawValue, forKey: "music.captureSource")
            manualLyrics = nil
            appleTrack = nil
            snapshot = MusicSnapshot()
            updateAuthorizationIfNeeded()
            refresh()
        }
    }
    @Published private(set) var snapshot = MusicSnapshot()
    @Published private(set) var lyricsStatus = ""
    @Published private(set) var lyricsImportError = ""
    @Published private(set) var carPlayCoverStatus = ""
    @Published private(set) var carPlaySyncStatus = ""
    @Published private(set) var carPlayProjectionLyrics: CarPlayLyricLines?
    @Published private(set) var carPlayProjectionSnapshot = MusicSnapshot()
    @Published var carPlayLyricOffsetMs: Int {
        didSet {
            let clamped = CarPlayLyricTiming.clamped(carPlayLyricOffsetMs)
            if carPlayLyricOffsetMs != clamped { carPlayLyricOffsetMs = clamped }
            defaults.set(clamped, forKey: "music.carPlayLyricOffsetMs")
            refresh()
        }
    }
    private var carPlaySyncedLyrics: CarPlayLyricLines?
    private var rollingHistory = CarPlayRollingLyricHistory()
    @Published private(set) var authorization: MPMediaLibraryAuthorizationStatus = .notDetermined
    @Published var carPlayTitleIsLyric: Bool {
        didSet {
            defaults.set(carPlayTitleIsLyric, forKey: "music.carPlayTitleIsLyric")
            refresh()
        }
    }
    @Published var usesCarPlayOnlineLyrics: Bool {
        didSet {
            defaults.set(usesCarPlayOnlineLyrics, forKey: "music.carPlayOnlineLyrics")
            refresh()
        }
    }
    @Published var usesOnlineLyrics: Bool {
        didSet {
            defaults.set(usesOnlineLyrics, forKey: "music.onlineLyrics")
            refresh()
        }
    }
    @Published var usesOnlineArtwork: Bool {
        didSet {
            defaults.set(usesOnlineArtwork, forKey: "music.onlineArtwork")
            if source == .carPlay { refresh() }
        }
    }

    private let defaults: UserDefaults
    private var timer: Timer?
    private var selected = false
    private var appleTrack: AppleTrack?
    private var carPlayTrack: CarPlayMusicInfo?
    private var observesCarPlayCaption = false
    private var netEaseQuery: NetEaseLyrics.Track?
    private var netEaseTask: Task<Void, Never>?
    private var netEaseMatch: NetEaseLyrics.Recording?
    private var carPlayFallbackTask: Task<Void, Never>?
    private var carPlayFallbackTimeline: LyricTimeline?
    private var carPlayTrackRevision: Int?
    private var manualLyrics: (track: String, timeline: LyricTimeline)?
    private var lyricTask: Task<Void, Never>?
    private var lyricQuery: OnlineLyrics.Track?
    private var onlineLyrics: OnlineLyrics.Match?
    private var artworkTask: Task<Void, Never>?
    private struct ArtworkQuery: Equatable {
        let track: OnlineArtwork.Track?
        let netEaseURL: URL?
    }
    private var artworkQuery: ArtworkQuery?
    private var onlineArtwork: UIImage?
    private var onlineArtworkIsNetEase = false
    private var artworkLookupFailed = false
    private var manualArtwork: (track: OnlineArtwork.Track, image: UIImage)?

    private struct AppleTrack {
        let key: String
        let cover: UIImage?
        let lyrics: LyricTimeline?
        let staticLyrics: String
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        carPlayLyricOffsetMs = CarPlayLyricTiming.clamped(defaults.integer(forKey: "music.carPlayLyricOffsetMs"))
        usesOnlineLyrics = defaults.object(forKey: "music.onlineLyrics") as? Bool ?? true
        usesOnlineArtwork = defaults.bool(forKey: "music.onlineArtwork")
        usesCarPlayOnlineLyrics = defaults.bool(forKey: "music.carPlayOnlineLyrics")
        carPlayTitleIsLyric = defaults.object(forKey: "music.carPlayTitleIsLyric") as? Bool ?? true
        let key = "music.captureSource"
        let saved = defaults.string(forKey: key)
        if saved == "CarPlay 正在播放" {
            source = .local
            defaults.set(MusicCaptureSource.local.rawValue, forKey: key)
        } else {
            let restored = MusicCaptureSource(rawValue: saved ?? "") ?? .local
            source = restored == .systemAudio && !SystemAudioLyrics.isAvailable ? .local : restored
        }
    }

    deinit {
        timer?.invalidate()
        lyricTask?.cancel()
        artworkTask?.cancel()
        netEaseTask?.cancel()
    }

    func observeWhileSelected(_ selected: Bool) {
        self.selected = selected
        updateAuthorizationIfNeeded()
        refresh()
    }

    func receiveCarPlayMusic(_ state: CarPlayMusicInfo?) {
        let now = ProcessInfo.processInfo.systemUptime
        let previous = carPlayTrack
        if let state {
            if let previous {
                let seek = state.hasPlaybackPosition && previous.hasPlaybackPosition
                    && abs(state.position(at: now) - previous.position(at: now)) > 1
                if seek || state.trackRevision != previous.trackRevision
                    || state.hasPlaybackPosition != previous.hasPlaybackPosition {
                    rollingHistory.reset()
                }
            }
            rollingHistory.append(state.rollingLyric ?? "", at: rollingClock(for: state, now: now))
        } else {
            rollingHistory.reset()
        }
        carPlayTrack = state
        if source == .carPlay || observesCarPlayCaption { refresh() }
    }

    private func rollingClock(for info: CarPlayMusicInfo, now: TimeInterval) -> TimeInterval {
        info.hasPlaybackPosition ? info.position(at: now) : now
    }

    func observeCarPlayCaption(_ enabled: Bool) {
        guard observesCarPlayCaption != enabled else { return }
        observesCarPlayCaption = enabled
        refresh()
    }

    var carPlayCoverTrack: OnlineArtwork.Track? {
        guard source == .carPlay, let info = carPlayTrack else { return nil }
        let qishui = info.qishuiMetadata
        let label = carPlayTrackLabel(info)
        let title = qishui?.title ?? label ?? info.title
        let artist = qishui?.artist ?? (label == nil ? info.artist : "")
        guard !title.isEmpty else { return nil }
        return .init(title: title, artist: artist, album: info.album, seconds: seconds(info.duration))
    }

    func setCarPlayCover(_ data: Data?, for track: OnlineArtwork.Track) {
        guard track == carPlayCoverTrack, let data, let cover = MusicLibrary.thumbnail(data) else { return }
        manualArtwork = (track, cover)
        refresh()
    }

    private func carPlayTrackLabel(_ info: CarPlayMusicInfo) -> String? {
        guard carPlayTitleIsLyric,
              NetEaseLyrics.looksLikeCombinedLabel(info.artist)
                || ["/", "／", "|", "｜", " - "].contains(where: { info.artist.contains($0) })
        else { return nil }
        return info.artist
    }

    private func updateAuthorizationIfNeeded() {
        if selected && source == .appleMusic { authorization = MPMediaLibrary.authorizationStatus() }
    }

    func requestAppleMusicAccess() async {
        authorization = await withCheckedContinuation { continuation in
            MPMediaLibrary.requestAuthorization { continuation.resume(returning: $0) }
        }
        refresh()
    }

    func importLyrics(_ url: URL) {
        let key = snapshot.trackIdentity
        guard snapshot.hasTrack else { return }
        do {
            let timeline = try LyricTimeline.read(from: url)
            manualLyrics = (key, timeline)
            lyricsImportError = ""
            refresh()
        } catch { lyricsImportError = error.localizedDescription }
    }

    private func refresh() {
        let observingAppleMusic = selected && source == .appleMusic
        let observingCarPlay = carPlayTrack != nil && (source == .carPlay || (observesCarPlayCaption && (usesCarPlayOnlineLyrics || (carPlayTitleIsLyric && carPlayLyricOffsetMs > 0))))
        let observing = observingAppleMusic || observingCarPlay
        if observing && timer == nil {
            let newTimer = Timer(timeInterval: 0.20, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            RunLoop.main.add(newTimer, forMode: .common)
            timer = newTimer
        } else if !observing {
            timer?.invalidate()
            timer = nil
        }
        refreshCarPlayLyrics()
        if source == .carPlay { refreshCarPlay(); return }
        manualArtwork = nil
        guard observingAppleMusic else { setLyricQuery(nil); setArtworkQuery(nil); return }

        guard authorization == .authorized else { setArtworkQuery(nil); publish(MusicSnapshot()); return }
        let player = MPMusicPlayerController.systemMusicPlayer
        guard let item = player.nowPlayingItem, let title = item.title, !title.isEmpty else {
            appleTrack = nil
            setArtworkQuery(nil)
            publish(MusicSnapshot())
            return
        }
        let key = [String(item.persistentID), item.playbackStoreID, title, item.artist ?? "", item.albumTitle ?? ""]
            .joined(separator: "\u{1f}")
        if appleTrack?.key != key {
            let lyrics = String((item.lyrics ?? "").prefix(32_768))
            let timeline = LyricTimeline(lyrics)
            let plain = timeline.cues.isEmpty
                ? lyrics.split(whereSeparator: \.isNewline).prefix(2).joined(separator: "\n")
                : ""
            appleTrack = AppleTrack(key: key, cover: item.artwork?.image(at: CGSize(width: 256, height: 256)),
                                    lyrics: timeline.cues.isEmpty ? nil : timeline, staticLyrics: String(plain.prefix(72)))
        }
        let nativeLyrics = appleTrack?.lyrics
        let plainLyrics = appleTrack?.staticLyrics ?? ""
        let album = item.albumTitle ?? ""
        let artist = item.artist ?? ""
        let duration = seconds(item.playbackDuration.rounded())
        let coverQuery: OnlineArtwork.Track? = usesOnlineLyrics && appleTrack?.cover == nil && !artist.isEmpty
            ? .init(title: title, artist: artist, album: album, seconds: duration) : nil
        setArtworkQuery(coverQuery)
        var next = MusicSnapshot(title: title, artist: artist, cover: appleTrack?.cover ?? onlineArtwork,
                                 origin: album.isEmpty ? "Apple Music" : album, externalID: key,
                                 duration: duration, playing: player.playbackState == .playing, suppressMissingContent: true)
        let time = player.currentPlaybackTime
        if snapshot.trackIdentity != next.trackIdentity { lyricsImportError = "" }
        if manualLyrics?.track != next.trackIdentity { manualLyrics = nil }
        if usesOnlineLyrics, manualLyrics == nil, nativeLyrics == nil, !next.artist.isEmpty, next.duration > 0 {
            setLyricQuery(.init(title: next.title, artist: next.artist, album: album, duration: next.duration))
        } else {
            setLyricQuery(nil)
        }
        let timeline = manualLyrics?.timeline ?? nativeLyrics ?? onlineLyrics?.timeline
        let validTime = time.isFinite ? max(0, time) : 0
        next.second = seconds(validTime)
        if let timeline {
            let lyrics = timeline.lyrics(at: validTime)
            next.current = lyrics.current
            next.next = lyrics.next
        } else {
            next.current = onlineLyrics?.plain ?? plainLyrics
        }
        publish(next)
        let status = onlineLyrics != nil ? (onlineLyrics?.timeline != nil ? "已匹配 LRCLIB 同步歌词" : "已匹配 LRCLIB 静态歌词") : timeline != nil ? "已同步歌词"
            : lyricTask != nil ? "正在查找同步歌词" : plainLyrics.isEmpty ? "这首歌暂无同步歌词" : "已读取静态歌词"
        if lyricsStatus != status { lyricsStatus = status }
    }

    private func refreshCarPlay() {
        setLyricQuery(nil)
        guard let info = carPlayTrack, !info.title.isEmpty || !info.artist.isEmpty else {
            setArtworkQuery(nil)
            manualArtwork = nil
            if !carPlayCoverStatus.isEmpty { carPlayCoverStatus = "" }
            publish(MusicSnapshot())
            publishCarPlayProjection(MusicSnapshot())
            if !lyricsStatus.isEmpty { lyricsStatus = "" }
            return
        }
        let qishui = info.qishuiMetadata
        let label = carPlayTrackLabel(info)
        let title = qishui?.title ?? label ?? info.title
        let artist = qishui?.artist ?? (label == nil ? info.artist : "")
        let matchedSong = netEaseMatch?.song
        let displayFields = label.flatMap { NetEaseLyrics.displayFields(for: $0) }
        let displayedTitle = qishui.flatMap { $0.usesWholeLabel ? nil : $0.title }
            ?? matchedSong?.name ?? displayFields?.title ?? (title.isEmpty ? "CarPlay 音乐" : title)
        let line = carPlayTitleIsLyric ? info.rollingLyric ?? "" : ""
        let coverTrack = carPlayCoverTrack
        if manualArtwork?.track != coverTrack { manualArtwork = nil }
        let needsOnlineCover = usesOnlineArtwork && info.artwork == nil && manualArtwork == nil
        let duration = info.duration > 0 ? info.duration : (matchedSong?.duration ?? 0) / 1_000
        let resolvedArtist = qishui.flatMap { $0.usesWholeLabel ? nil : $0.artist }
            ?? matchedSong?.artists.map(\.name).joined(separator: " / ") ?? displayFields?.artist ?? artist
        if needsOnlineCover && netEaseTask == nil {
            let artworkTrack = matchedSong.map { song in
                OnlineArtwork.Track(title: song.name, artist: resolvedArtist,
                                    album: song.album?.name ?? info.album, seconds: seconds(duration))
            } ?? coverTrack
            setArtworkQuery(artworkTrack, netEaseURL: matchedSong?.artworkURL)
        } else {
            setArtworkQuery(nil)
        }
        let cover = info.artwork ?? manualArtwork?.image ?? onlineArtwork
        let coverStatus: String
        if info.artwork != nil { coverStatus = "封面来自 CarPlay" }
        else if manualArtwork != nil { coverStatus = "封面来自相册" }
        else if onlineArtwork != nil { coverStatus = onlineArtworkIsNetEase ? "封面来自网易云音乐" : "封面来自 Cover Art Archive" }
        else if artworkTask != nil || (needsOnlineCover && netEaseTask != nil) { coverStatus = "正在联网查找封面" }
        else if artworkLookupFailed { coverStatus = "封面查询未完成" }
        else if artworkQuery != nil { coverStatus = "未找到可确认匹配的封面" }
        else { coverStatus = "等待 CarPlay 提供封面" }
        if carPlayCoverStatus != coverStatus { carPlayCoverStatus = coverStatus }
        let trackID = qishui.map {
            ["carPlay-qishui", String(info.trackRevision), $0.title, $0.artist].joined(separator: "\u{1f}")
        } ?? "carPlay-" + displayedTitle
        var snapshot = MusicSnapshot(title: displayedTitle, artist: resolvedArtist, cover: cover,
                                     origin: info.album.isEmpty ? info.app : info.album,
                                     externalID: trackID,
                                     current: carPlaySyncedLyrics?.current ?? line, next: carPlaySyncedLyrics?.next ?? "",
                                     second: seconds(info.position(at: ProcessInfo.processInfo.systemUptime)),
                                     duration: seconds(duration), playing: info.playing)
        publish(snapshot)
        snapshot.current = carPlayProjectionLyrics?.current ?? ""
        snapshot.next = carPlayProjectionLyrics?.next ?? ""
        publishCarPlayProjection(snapshot)
        let status = usesCarPlayOnlineLyrics ? carPlaySyncStatus : (line.isEmpty ? "已接收 CarPlay 曲目信息" : "正在接收滚动歌词")
        if lyricsStatus != status { lyricsStatus = status }
    }

    private func refreshCarPlayLyrics() {
        var lines: CarPlayLyricLines?
        var status = ""
        var projectedLines: CarPlayLyricLines?
        defer {
            carPlaySyncedLyrics = lines
            if carPlayProjectionLyrics != projectedLines { carPlayProjectionLyrics = projectedLines }
            if carPlaySyncStatus != status { carPlaySyncStatus = status }
        }
        let wantsLyrics = usesCarPlayOnlineLyrics && (source == .carPlay || observesCarPlayCaption)
        guard let info = carPlayTrack else {
            setNetEaseQuery(nil)
            carPlayTrackRevision = nil
            if wantsLyrics { status = "等待本机 CarPlay 提供曲目信息" }
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        if carPlayTitleIsLyric {
            let clock = rollingClock(for: info, now: now)
            rollingHistory.prune(at: clock)
            let line = carPlayLyricOffsetMs > 0
                ? rollingHistory.line(at: clock, offset: carPlayLyricOffsetMs)
                : (info.rollingLyric ?? "")
            projectedLines = CarPlayLyricLines(current: line, next: "")
        }
        let hasManualCover = manualArtwork.map { $0.track == carPlayCoverTrack } ?? false
        let wantsCover = usesOnlineArtwork && source == .carPlay && info.artwork == nil && !hasManualCover
        guard wantsLyrics || wantsCover else {
            setNetEaseQuery(nil)
            return
        }
        if carPlayTrackRevision != info.trackRevision {
            setNetEaseQuery(nil)
            carPlayTrackRevision = info.trackRevision
        }
        let reportedDuration = seconds(info.duration.rounded())
        let duration = (1...3600).contains(reportedDuration) ? reportedDuration : 0
        let identity: NetEaseLyrics.Track.Identity?
        if let qishui = info.qishuiMetadata {
            identity = qishui.usesWholeLabel ? .label(qishui.title) : .fields(title: qishui.title, artist: qishui.artist)
        } else if let label = carPlayTrackLabel(info) {
            identity = .label(label)
        } else if !info.title.isEmpty && !NetEaseLyrics.looksLikeLyricCredit(info.title) &&
                    (!info.artist.isEmpty || !info.album.isEmpty || duration > 0) {
            identity = .fields(title: info.title, artist: info.artist)
        } else {
            identity = nil
        }
        let query = identity.map { NetEaseLyrics.Track(identity: $0, album: info.album, duration: duration, includeLyrics: wantsLyrics) }
        setNetEaseQuery(query)
        guard wantsLyrics else { return }
        guard let timeline = netEaseMatch?.timeline ?? carPlayFallbackTimeline else {
            if netEaseTask != nil || carPlayFallbackTask != nil { status = "正在查找同步歌词" }
            else if query != nil { status = "未匹配到同步歌词" }
            else { status = "等待可匹配的曲目信息" }
            return
        }
        guard info.hasPlaybackPosition else { status = "已匹配同步歌词，等待播放进度"; return }
        let position = info.position(at: now)
        let lyrics = timeline.lyrics(at: position, paginateCurrent: false)
        lines = CarPlayLyricLines(current: lyrics.current, next: lyrics.next)
        let adjustedTime = CarPlayLyricTiming.queryTime(position, offset: carPlayLyricOffsetMs)
        let adjusted = timeline.lyrics(at: adjustedTime, paginateCurrent: false)
        projectedLines = CarPlayLyricLines(current: adjusted.current, next: adjusted.next)
        status = "已匹配同步歌词"
    }

    private func setNetEaseQuery(_ query: NetEaseLyrics.Track?) {
        guard netEaseQuery != query else { return }
        netEaseTask?.cancel()
        netEaseTask = nil
        carPlayFallbackTask?.cancel()
        carPlayFallbackTask = nil
        carPlayFallbackTimeline = nil
        netEaseQuery = query
        netEaseMatch = nil
        guard let query else { return }
        netEaseTask = Task { [weak self] in
            let match = await NetEaseLyrics.fetch(query)
            guard let self, !Task.isCancelled, self.netEaseQuery == query else { return }
            self.netEaseMatch = match
            self.netEaseTask = nil
            if query.includeLyrics, match?.timeline == nil {
                self.carPlayFallbackTask = Task { [weak self] in
                    let timeline = await CarPlayLyricsFallback.fetch(query)
                    guard let self, !Task.isCancelled, self.netEaseQuery == query else { return }
                    self.carPlayFallbackTimeline = timeline
                    self.carPlayFallbackTask = nil
                    self.refresh()
                }
            }
            self.refresh()
        }
    }

    private func setArtworkQuery(_ track: OnlineArtwork.Track?, netEaseURL: URL? = nil) {
        let query = track != nil || netEaseURL != nil ? ArtworkQuery(track: track, netEaseURL: netEaseURL) : nil
        guard artworkQuery != query else { return }
        artworkTask?.cancel()
        artworkTask = nil
        artworkQuery = query
        onlineArtwork = nil
        onlineArtworkIsNetEase = false
        artworkLookupFailed = false
        guard let query else { return }
        artworkTask = Task { [weak self] in
            do {
                var image: UIImage? = nil
                if let url = query.netEaseURL, let data = await NetEaseLyrics.fetchArtwork(url) {
                    image = MusicLibrary.thumbnail(data)
                }
                let fromNetEase = image != nil
                if image == nil, let track = query.track {
                    // Media updates arrive in batches. Wait for stable track metadata before searching.
                    try await Task.sleep(for: .milliseconds(1_200))
                    let data = try await OnlineArtwork.fetch(track)
                    image = data.flatMap { MusicLibrary.thumbnail($0) }
                }
                guard let self, !Task.isCancelled, self.artworkQuery == query else { return }
                self.onlineArtwork = image
                self.onlineArtworkIsNetEase = fromNetEase
                self.artworkTask = nil
                self.refresh()
            } catch {
                guard let self, !Task.isCancelled, self.artworkQuery == query else { return }
                self.artworkLookupFailed = true
                self.artworkTask = nil
                self.refresh()
            }
        }
    }

    private func publishCarPlayProjection(_ next: MusicSnapshot) {
        if next.renderKey != carPlayProjectionSnapshot.renderKey || next.cover !== carPlayProjectionSnapshot.cover {
            carPlayProjectionSnapshot = next
        }
    }

    private func publish(_ next: MusicSnapshot) {
        if !next.hasTrack { setLyricQuery(nil) }
        if next.renderKey != snapshot.renderKey || next.cover !== snapshot.cover { snapshot = next }
    }

    private func setLyricQuery(_ query: OnlineLyrics.Track?) {
        guard lyricQuery != query else { return }
        lyricTask?.cancel()
        lyricTask = nil
        lyricQuery = query
        onlineLyrics = nil
        guard let query else { return }
        lyricTask = Task { [weak self] in
            let lyrics = await OnlineLyrics.fetch(query)
            guard let self, !Task.isCancelled, self.lyricQuery == query else { return }
            self.lyricTask = nil
            self.onlineLyrics = lyrics
            self.refresh()
        }
    }

    private func seconds(_ time: Double) -> Int {
        time.isFinite ? Int(max(0, min(864_000, time))) : 0
    }
}
