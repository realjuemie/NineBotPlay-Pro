import AVFoundation
import ImageIO
import UIKit
import Combine

enum MusicTheme: String, Codable, CaseIterable, Identifiable {
    case lyrics = "逐句歌词"
    case album = "封面电台"
    case subtitle = "双行字幕"
    var id: Self { self }
}

struct MusicSnapshot {
    var title = ""
    var artist = ""
    var cover: UIImage?
    var origin = ""
    var externalID = ""
    var current = ""
    var next = ""
    var second = 0
    var duration = 0
    var playing = false
    var demo = false
    var suppressMissingContent = false
    var hasTrack: Bool { duration > 0 || !externalID.isEmpty }
    var trackIdentity: String { externalID.isEmpty ? title : externalID }

    static var sample: Self {
        .init(title: "穿过晚风", artist: "NineBotPlay Pro",
              current: "让城市灯火陪我一路向前", next: "下一站是海边",
              second: 67, duration: 204, playing: true, demo: true)
    }

    var renderKey: String {
        [title, artist, origin, externalID, current, next, String(second), String(duration), String(playing),
         String(suppressMissingContent)].joined(separator: "\u{1f}")
    }
}

@MainActor final class MusicLibrary: ObservableObject {
    @Published private(set) var snapshot = MusicSnapshot()
    @Published private(set) var status = ""
    @Published private(set) var loading = false
    @Published var theme: MusicTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "music.theme") }
    }
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var track: Track?
    private var timeline = LyricTimeline("")
    private let folder = URL.applicationSupportDirectory.appending(path: "LocalMusic", directoryHint: .isDirectory)

    private struct Track: Codable {
        var filename: String
        var title: String
        var artist: String
        var lyrics = ""
    }

    init() {
        theme = MusicTheme(rawValue: UserDefaults.standard.string(forKey: "music.theme") ?? "") ?? .lyrics
        restore()
    }
    deinit { timer?.invalidate() }

    private func restore() {
        guard let data = try? Data(contentsOf: folder.appending(path: "track.json")),
              let track = try? JSONDecoder().decode(Track.self, from: data),
              track.filename == URL(fileURLWithPath: track.filename).lastPathComponent,
              let player = try? AVAudioPlayer(contentsOf: folder.appending(path: track.filename)) else { return }
        self.track = track
        self.player = player
        timeline = LyricTimeline(track.lyrics)
        snapshot.title = track.title
        snapshot.artist = track.artist
        snapshot.cover = UIImage(contentsOfFile: coverURL(track).path)
        refresh()
    }

    private func coverURL(_ track: Track) -> URL { folder.appending(path: track.filename + ".jpg") }

    func importAudio(_ url: URL) async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let filename = UUID().uuidString + "." + url.pathExtension.lowercased()
        let destination = folder.appending(path: filename)
        do {
            let values = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard values.isRegularFile == true, let size = values.fileSize, (1...250_000_000).contains(size) else {
                status = "音频文件无效或超过 250 MB"
                return
            }
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: destination)
            let nextPlayer = try AVAudioPlayer(contentsOf: destination)
            guard nextPlayer.duration.isFinite, nextPlayer.duration > 0 else {
                try? FileManager.default.removeItem(at: destination)
                status = "无法播放此音频"
                return
            }
            let asset = AVURLAsset(url: destination)
            let metadata = (try? await asset.load(.commonMetadata)) ?? []
            let title = (try? await metadata.first(where: { $0.identifier == .commonIdentifierTitle })?.load(.stringValue)) ?? nil
            let artist = (try? await metadata.first(where: { $0.identifier == .commonIdentifierArtist })?.load(.stringValue)) ?? nil
            let artwork = (try? await metadata.first(where: { $0.identifier == .commonIdentifierArtwork })?.load(.dataValue)) ?? nil
            let cover = artwork.flatMap { Self.thumbnail($0) }
            let nextTrack = Track(filename: filename,
                                  title: String((title ?? url.deletingPathExtension().lastPathComponent).prefix(100)),
                                  artist: String((artist ?? "").prefix(100)))
            try save(nextTrack)
            if let previous = track {
                try? FileManager.default.removeItem(at: folder.appending(path: previous.filename))
                try? FileManager.default.removeItem(at: coverURL(previous))
            }
            player?.stop()
            timer?.invalidate(); timer = nil
            player = nextPlayer
            track = nextTrack
            timeline = LyricTimeline("")
            snapshot = MusicSnapshot(title: nextTrack.title, artist: nextTrack.artist, cover: cover)
            if let data = cover?.jpegData(compressionQuality: 0.9) {
                try? data.write(to: coverURL(nextTrack), options: .atomic)
            }
            refresh()
            status = "已载入音频，可导入同步歌词"
        } catch {
            try? FileManager.default.removeItem(at: destination)
            status = "无法读取或播放此音频，试试 MP3 或 M4A"
        }
    }

    func importLyrics(_ url: URL) {
        guard var track else { status = "请先选择音频"; return }
        do {
            let text = try LyricTimeline.readText(from: url)
            let lyrics = try LyricTimeline.validated(text)
            track.lyrics = text
            try save(track)
            self.track = track
            timeline = lyrics
            status = "同步歌词已载入"
            refresh()
        } catch { status = error.localizedDescription }
    }

    func importCover(_ data: Data) {
        guard let track, let cover = Self.thumbnail(data) else { status = "无法读取封面"; return }
        do {
            try cover.jpegData(compressionQuality: 0.9)?.write(to: coverURL(track), options: .atomic)
            snapshot.cover = cover
            status = "封面已更新"
        } catch { status = "无法保存封面" }
    }

    static func thumbnail(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 512
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }

    func togglePlayback() {
        guard let player else { return }
        if player.isPlaying { player.pause() }
        else {
            do {
                try AVAudioSession.sharedInstance().setCategory(.playback)
                try AVAudioSession.sharedInstance().setActive(true)
                if !player.play() { status = "无法开始播放" }
            } catch { status = "无法启用音频播放" }
        }
        if player.isPlaying, timer == nil {
            timer = Timer(timeInterval: 0.12, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
            if let timer { RunLoop.main.add(timer, forMode: .common) }
        }
        refresh()
    }

    func seek(_ time: Double) { if let player { player.currentTime = max(0, min(time, player.duration)); refresh() } }

    private func refresh() {
        guard let player else { return }
        let time = player.currentTime
        let lyrics = timeline.lyrics(at: time)
        let sec = Int(time)
        if snapshot.second != sec || snapshot.current != lyrics.current || snapshot.next != lyrics.next ||
            snapshot.playing != player.isPlaying || snapshot.duration != Int(ceil(player.duration)) {
            var updated = snapshot
            updated.second = sec
            updated.duration = Int(ceil(player.duration))
            updated.playing = player.isPlaying
            updated.current = lyrics.current
            updated.next = lyrics.next
            snapshot = updated
        }
        if !player.isPlaying { timer?.invalidate(); timer = nil }
    }

    private func save(_ track: Track) throws {
        try JSONEncoder().encode(track).write(to: folder.appending(path: "track.json"), options: .atomic)
    }
}
