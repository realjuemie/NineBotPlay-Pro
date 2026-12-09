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
    @Published private(set) var carPlaySyncedLyrics: CarPlayLyricLines?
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
            if source == .carPlay { refreshCarPlay() }
        }
    }

    private let defaults: UserDefaults
    private var timer: Timer?
    private var selected = false
    private var appleTrack: AppleTrack?
    private var carPlayTrack: CarPlayMusicInfo?
    private var observesCarPlayCaption = false
    private var carPlayLyricQuery: OnlineLyrics.Track?
    private var carPlayLyricTask: Task<Void, Never>?
    private enum CarPlayLyricMatch {
        case netEase(NetEaseLyrics.Recording)
        case lrclib(LyricTimeline)

        var timeline: LyricTimeline {
            switch self {
            case .netEase(let recording): return recording.timeline
            case .lrclib(let timeline): return timeline
            }
        }

        var song: NetEaseLyrics.Song? {
            if case .netEase(let recording) = self { return recording.song }
            return nil
        }

        var status: String {
            switch self {
            case .netEase: return "已匹配网易云同步歌词"
            case .lrclib: return "已匹配 LRCLIB 同步歌词"
            }
        }
    }

    private var carPlayLyricMatch: CarPlayLyricMatch?
    private var carPlayTrackRevision: Int?
    private var netEaseTask: Task<Void, Never>?
    private var netEaseSamples: [NetEaseLyrics.Sample] = []
    private var netEaseSearches: Set<String> = []
    private var netEaseCandidates: [NetEaseLyrics.Recording] = []
    private var netEaseRecording: NetEaseLyrics.Recording?
    private var lastCarPlayLyric = ""
    private var lastNetEaseMetadata = ""
    private var unmatchedNetEaseLines = 0
    private var manualLyrics: (track: String, timeline: LyricTimeline)?
    private var lyricTask: Task<Void, Never>?
    private var lyricQuery: OnlineLyrics.Track?
    private var onlineLyrics: OnlineLyrics.Match?
    private var artworkTask: Task<Void, Never>?
    private var artworkQuery: OnlineArtwork.Track?
    private var onlineArtwork: UIImage?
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
        carPlayLyricTask?.cancel()
        netEaseTask?.cancel()
    }

    func observeWhileSelected(_ selected: Bool) {
        self.selected = selected
        updateAuthorizationIfNeeded()
        refresh()
    }

    func receiveCarPlayMusic(_ state: CarPlayMusicInfo?) {
        carPlayTrack = state
        if source == .carPlay || observesCarPlayCaption { refresh() }
    }

    func observeCarPlayCaption(_ enabled: Bool) {
        guard observesCarPlayCaption != enabled else { return }
        observesCarPlayCaption = enabled
        refresh()
    }

    var carPlayCoverTrack: OnlineArtwork.Track? {
        guard source == .carPlay, let info = carPlayTrack else { return nil }
        let title = carPlayTitleIsLyric ? info.artist : info.title
        guard !title.isEmpty else { return nil }
        return .init(title: title, artist: carPlayTitleIsLyric ? "" : info.artist,
                     album: info.album, seconds: seconds(info.duration))
    }

    func setCarPlayCover(_ data: Data?, for track: OnlineArtwork.Track) {
        guard track == carPlayCoverTrack, let data, let cover = MusicLibrary.thumbnail(data) else { return }
        manualArtwork = (track, cover)
        refreshCarPlay()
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
        let observingCarPlay = carPlayTrack != nil && (source == .carPlay || (observesCarPlayCaption && usesCarPlayOnlineLyrics))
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
            if !lyricsStatus.isEmpty { lyricsStatus = "" }
            return
        }
        let title = carPlayTitleIsLyric && !info.artist.isEmpty ? info.artist : info.title
        let artist = carPlayTitleIsLyric ? "" : info.artist
        let matchedSong = carPlayLyricMatch?.song ?? netEaseRecording?.song
        let displayedTitle = matchedSong?.name ?? (title.isEmpty ? "CarPlay 音乐" : title)
        let line = carPlayTitleIsLyric ? info.rollingLyric ?? "" : ""
        let coverTrack = carPlayCoverTrack
        if manualArtwork?.track != coverTrack { manualArtwork = nil }
        setArtworkQuery(usesOnlineArtwork && info.artwork == nil && manualArtwork == nil ? coverTrack : nil)
        let cover = info.artwork ?? manualArtwork?.image ?? onlineArtwork
        let coverStatus: String
        if info.artwork != nil { coverStatus = "封面来自 CarPlay" }
        else if manualArtwork != nil { coverStatus = "封面来自相册" }
        else if onlineArtwork != nil { coverStatus = "封面来自 Cover Art Archive" }
        else if artworkTask != nil { coverStatus = "正在联网查找封面" }
        else if artworkLookupFailed { coverStatus = "封面查询未完成" }
        else if artworkQuery != nil { coverStatus = "未找到可确认匹配的封面" }
        else { coverStatus = "等待 CarPlay 提供封面" }
        if carPlayCoverStatus != coverStatus { carPlayCoverStatus = coverStatus }
        let resolvedArtist = matchedSong?.artists.map(\.name).joined(separator: " / ") ?? artist
        let duration = info.duration > 0 ? info.duration : (matchedSong?.duration ?? 0) / 1_000
        let snapshot = MusicSnapshot(title: displayedTitle, artist: resolvedArtist, cover: cover,
                                     origin: info.album.isEmpty ? info.app : info.album,
                                     externalID: "carPlay-" + displayedTitle,
                                     current: carPlaySyncedLyrics?.current ?? line, next: carPlaySyncedLyrics?.next ?? "",
                                     second: seconds(info.position(at: ProcessInfo.processInfo.systemUptime)),
                                     duration: seconds(duration), playing: info.playing)
        publish(snapshot)
        let status = usesCarPlayOnlineLyrics ? carPlaySyncStatus : (line.isEmpty ? "已接收 CarPlay 曲目信息" : "正在接收滚动歌词")
        if lyricsStatus != status { lyricsStatus = status }
    }

    private func refreshCarPlayLyrics() {
        var lines: CarPlayLyricLines?
        var status = ""
        defer {
            if carPlaySyncedLyrics != lines { carPlaySyncedLyrics = lines }
            if carPlaySyncStatus != status { carPlaySyncStatus = status }
        }
        guard usesCarPlayOnlineLyrics, source == .carPlay || observesCarPlayCaption else {
            setCarPlayLyricQuery(nil)
            resetNetEase()
            return
        }
        guard let info = carPlayTrack else {
            setCarPlayLyricQuery(nil)
            resetNetEase()
            carPlayTrackRevision = nil
            status = "等待本机 CarPlay 提供曲目信息"
            return
        }
        if carPlayTrackRevision != info.trackRevision {
            setCarPlayLyricQuery(nil)
            resetNetEase()
            carPlayTrackRevision = info.trackRevision
        }
        let title = carPlayTitleIsLyric ? info.artist : info.title
        let artist = carPlayTitleIsLyric ? "" : info.artist
        let reportedDuration = seconds(info.duration.rounded())
        let duration = (1...3600).contains(reportedDuration) ? reportedDuration : 0
        let canQuery = !title.isEmpty && (duration > 0 || !artist.isEmpty || !info.album.isEmpty)
        let query = canQuery ? OnlineLyrics.Track(title: title, artist: artist, album: info.album, duration: duration) : nil
        setCarPlayLyricQuery(query)
        let position = info.hasPlaybackPosition ? info.position(at: ProcessInfo.processInfo.systemUptime) : nil
        if carPlayTitleIsLyric, carPlayLyricMatch == nil, let lyric = info.rollingLyric {
            updateNetEase(from: lyric, position: position, title: title, album: info.album)
        } else if !carPlayTitleIsLyric {
            resetNetEase()
        }
        let match = carPlayLyricMatch ?? netEaseRecording.map { CarPlayLyricMatch.netEase($0) }
        guard let match else {
            if carPlayLyricTask != nil { status = "正在按曲目信息匹配同步歌词" }
            else if netEaseTask != nil { status = "正在通过歌词片段匹配网易云音乐" }
            else if !netEaseSamples.isEmpty { status = "等待更多歌词核对曲目" }
            else if query != nil { status = "未找到可确认匹配的同步歌词" }
            else { status = "等待可匹配的曲目信息或歌词" }
            return
        }
        guard let position else { status = "已匹配同步歌词，等待播放进度"; return }
        let lyrics = match.timeline.lyrics(at: position, paginateCurrent: false)
        lines = CarPlayLyricLines(current: lyrics.current, next: lyrics.next)
        status = match.status
    }

    private func resetNetEase() {
        netEaseTask?.cancel()
        netEaseTask = nil
        netEaseSamples.removeAll()
        netEaseSearches.removeAll()
        netEaseCandidates.removeAll()
        netEaseRecording = nil
        lastCarPlayLyric = ""
        lastNetEaseMetadata = ""
        unmatchedNetEaseLines = 0
    }

    private func updateNetEase(from lyric: String, position: Double?, title: String, album: String) {
        let metadata = title + "\u{1f}" + album
        if metadata != lastNetEaseMetadata {
            lastNetEaseMetadata = metadata
            resolveNetEase(title: title, album: album)
        }
        if lyric != lastCarPlayLyric, let sample = NetEaseLyrics.Sample(lyric, position: position) {
            if let recording = netEaseRecording {
                unmatchedNetEaseLines = recording.lines[sample.key] == nil ? unmatchedNetEaseLines + 1 : 0
                if unmatchedNetEaseLines >= 2 { resetNetEase() }
            }
            lastCarPlayLyric = lyric
            if !netEaseSamples.contains(where: { $0.key == sample.key }) {
                netEaseSamples.append(sample)
                if netEaseSamples.count > 5 { netEaseSamples.removeFirst() }
                resolveNetEase(title: title, album: album)
            }
        }
        guard carPlayLyricTask == nil, netEaseRecording == nil, netEaseTask == nil,
              netEaseSearches.count < 3,
              let sample = netEaseSamples.last(where: { !netEaseSearches.contains($0.key) }) else { return }
        let hintedTitle = netEaseSearches.isEmpty ? title : ""
        netEaseSearches.insert(sample.key)
        let known = Set(netEaseCandidates.map { $0.song.id })
        netEaseTask = Task { [weak self] in
            let candidates = await NetEaseLyrics.search(sample, hintedTitle: hintedTitle, excluding: known)
            guard let self, !Task.isCancelled else { return }
            self.netEaseCandidates.append(contentsOf: candidates)
            self.netEaseTask = nil
            if let info = self.carPlayTrack { self.resolveNetEase(title: info.artist, album: info.album) }
            self.refresh()
        }
    }

    private func resolveNetEase(title: String, album: String) {
        guard netEaseRecording == nil else { return }
        netEaseRecording = NetEaseLyrics.match(netEaseCandidates, samples: netEaseSamples, title: title, album: album)
    }

    private func setCarPlayLyricQuery(_ query: OnlineLyrics.Track?) {
        guard carPlayLyricQuery != query else { return }
        carPlayLyricTask?.cancel()
        carPlayLyricTask = nil
        carPlayLyricQuery = query
        carPlayLyricMatch = nil
        guard let query else { return }
        carPlayLyricTask = Task { [weak self] in
            let match: CarPlayLyricMatch? = await withTaskGroup(of: CarPlayLyricMatch?.self) { group in
                group.addTask { await NetEaseLyrics.fetch(query).map { .netEase($0) } }
                group.addTask { await OnlineLyrics.fetchCarPlay(query).map { .lrclib($0) } }
                for await result in group {
                    if let result {
                        group.cancelAll()
                        return result
                    }
                }
                return nil
            }
            guard let self, !Task.isCancelled, self.carPlayLyricQuery == query else { return }
            if match != nil { self.resetNetEase() }
            self.carPlayLyricMatch = match
            self.carPlayLyricTask = nil
            self.refresh()
        }
    }

    private func setArtworkQuery(_ query: OnlineArtwork.Track?) {
        guard artworkQuery != query else { return }
        artworkTask?.cancel()
        artworkTask = nil
        artworkQuery = query
        onlineArtwork = nil
        artworkLookupFailed = false
        guard let query else { return }
        artworkTask = Task { [weak self] in
            do {
                // Media updates arrive in batches. Wait for stable track metadata before searching.
                try await Task.sleep(for: .milliseconds(1_200))
                let data = try await OnlineArtwork.fetch(query)
                guard let self, !Task.isCancelled, self.artworkQuery == query else { return }
                self.onlineArtwork = data.flatMap { MusicLibrary.thumbnail($0) }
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
