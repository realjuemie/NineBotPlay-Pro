import Foundation
import ImageIO
import UIKit

enum CarPlayMusicMode: String {
    case videoOnly = "纯画面"
    case lyrics = "歌词"
    case lyricsAndArtwork = "歌词和封面"

    var receivesMusic: Bool { self != .videoOnly }
    var requestsArtwork: Bool { self == .lyricsAndArtwork }

    var fallback: Self? {
        switch self {
        case .lyricsAndArtwork: return .lyrics
        case .lyrics: return .videoOnly
        case .videoOnly: return nil
        }
    }
}

enum CarPlayMusicStatus {
    case connecting(CarPlayMusicMode)
    case requested(artwork: Bool)
    case receivedUpdate(artwork: Bool)
    case requestFailed

    var message: String {
        switch self {
        case .connecting(let mode): return "正在连接（\(mode.rawValue)）"
        case .requested(let artwork): return artwork ? "已发送曲目信息和封面订阅" : "已发送曲目信息订阅"
        case .receivedUpdate(let artwork):
            return artwork ? "已收到曲目信息，已请求封面" : "已收到曲目信息，本次未请求封面"
        case .requestFailed: return "发送曲目信息订阅失败"
        }
    }
}

/// iAP2 NowPlayingUpdate fields, cross-checked with xcertplay's public implementation.
struct CarPlayMusicInfo {
    static let subscribeID: UInt16 = 0x5000
    static let updateID: UInt16 = 0x5001
    static let unsubscribeID: UInt16 = 0x5002

    var title = ""
    var artist = ""
    var album = ""
    var app = ""
    var duration: Double = 0
    var playing = false
    var artwork: UIImage?
    private(set) var artworkID: UInt8?
    private(set) var trackRevision = 0
    private var queueIndex: UInt32?
    private(set) var hasPlaybackPosition = false
    private var elapsed: Double = 0
    private var sampledAt: TimeInterval = 0

    var rollingLyric: String? {
        guard !title.isEmpty, title != artist else { return nil }
        return title
    }

    func trackNames(rollingLyrics: Bool) -> (title: String, artist: String) {
        guard rollingLyrics else { return (title, artist) }
        // Players send the track label in the artist field and each lyric in the title field.
        for separator in [" / ", "／", "/"] {
            guard let range = artist.range(of: separator) else { continue }
            let singer = artist[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            let song = artist[range.upperBound...].trimmingCharacters(in: .whitespaces)
            if !singer.isEmpty, !song.isEmpty { return (song, singer) }
        }
        return (artist, "")
    }

    static func subscribe(artwork: Bool) throws -> IAP2Message {
        func attributes(_ id: UInt16, _ fields: [UInt16]) throws -> IAP2Parameter {
            let data = try fields.reduce(into: Data()) { $0.append(try IAP2Parameter(id: $1, value: Data()).encoded()) }
            return .init(id: id, value: data)
        }
        return try .init(id: subscribeID, parameters: [
            attributes(0, artwork ? [1, 4, 6, 12, 26] : [1, 4, 6, 12]),
            attributes(1, [0, 1, 2, 7])
        ])
    }

    func position(at now: TimeInterval) -> Double {
        let time = elapsed + (playing ? max(0, now - sampledAt) : 0)
        return duration > 0 ? min(time, duration) : time
    }

    mutating func apply(_ message: IAP2Message, at now: TimeInterval) throws {
        let media = try fields(in: message, group: 0)
        let playback = try fields(in: message, group: 1)
        let nextTitle = media[1].map(Self.text)
        let nextArtist = media[12].map(Self.text)
        let nextApp = playback[7].map(Self.text)
        let nextIndex = Self.u32(playback[2])
        let changedApp = nextApp.map { !app.isEmpty && $0 != app } ?? false
        let changedItem = nextIndex.map { queueIndex != nil && $0 != queueIndex } ?? false
        // A title-only delta is also how some players send the next lyric.
        let changedTrackName = nextArtist.map { !artist.isEmpty && $0 != artist } ?? false
        elapsed = position(at: now)
        sampledAt = now
        if changedApp || changedItem || changedTrackName {
            trackRevision &+= 1
            title = ""; artist = ""; album = ""; artwork = nil; artworkID = nil
            duration = 0; elapsed = 0; hasPlaybackPosition = false
        }
        if let nextTitle { title = nextTitle }
        if let nextArtist { artist = nextArtist }
        if let nextApp { app = nextApp }
        if let nextIndex { queueIndex = nextIndex }
        if let value = media[6] { album = Self.text(value) }
        if let value = Self.u32(media[4]) { duration = Double(value) / 1_000 }
        if let value = media[26], value.first != artworkID {
            artworkID = value.first
            artwork = nil
        }
        if let value = playback[0]?.first { playing = value == 1 }
        if let value = Self.u32(playback[1]) {
            elapsed = Double(value) / 1_000
            hasPlaybackPosition = true
        }
        if title.isEmpty && artist.isEmpty { artwork = nil; artworkID = nil }
    }

    private func fields(in message: IAP2Message, group: UInt16) throws -> [UInt16: Data] {
        guard let data = message.parameters.first(where: { $0.id == group })?.value else { return [:] }
        return try IAP2Parameter.parse(data).reduce(into: [:]) { $0[$1.id] = $1.value }
    }

    private static func u32(_ data: Data?) -> UInt32? {
        guard let data, data.count == 4 else { return nil }
        return data.be32(0)
    }

    private static func text(_ data: Data) -> String {
        let text = String(decoding: data.prefix(1024).prefix { $0 != 0 }, as: UTF8.self)
        return String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(160))
    }
}

/// An accessory-side receiver for the bounded, version-2 iAP2 artwork datagrams.
struct CarPlayArtworkReceiver {
    struct Result {
        let reply: Data?
        let completed: Bool
        let artwork: UIImage?
    }

    private struct Transfer {
        let size: Int
        let deadline: TimeInterval
        var started = false
        var data = Data()
    }

    private static let limit = 2 * 1024 * 1024
    private var transfers: [UInt8: Transfer] = [:]

    mutating func receive(_ packet: Data, at now: TimeInterval, expectedID: UInt8?) -> Result {
        let ignore = Result(reply: nil, completed: false, artwork: nil)
        guard packet.count >= 2 else { return ignore }
        let id = packet.byte(0), command = packet.byte(1)
        transfers = transfers.filter { $0.value.deadline > now }
        func reply(_ code: UInt8, complete: Bool = false, image: UIImage? = nil) -> Result {
            Result(reply: Data([id, code]), completed: complete, artwork: image)
        }

        if command == 0x04 {
            transfers[id] = nil
            guard packet.count == 10 || packet.count >= 12,
                  packet.count == 10 ? expectedID == id : packet.be16(10) == 2,
                  packet.be32(2) == 0, packet.be32(6) <= UInt32(Self.limit) else { return reply(0x06) }
            let size = Int(packet.be32(6))
            if size == 0 { return reply(0x05, complete: true) }
            guard transfers.count < 2 else { return reply(0x06) }
            transfers[id] = Transfer(size: size, deadline: now + 15)
            return reply(0x01)
        }
        if command == 0x02 { transfers[id] = nil; return ignore }
        guard [0x80, 0x00, 0x40, 0xc0].contains(command), var transfer = transfers.removeValue(forKey: id) else {
            return ignore
        }
        let first = (command & 0x80) != 0, last = (command & 0x40) != 0
        guard first != transfer.started, packet.count - 2 <= transfer.size - transfer.data.count else { return reply(0x06) }
        transfer.started = true
        transfer.data.append(contentsOf: packet.dropFirst(2))
        if !last {
            transfers[id] = transfer
            return ignore
        }
        guard transfer.data.count == transfer.size,
              let source = CGImageSourceCreateWithData(transfer.data as CFData, nil),
              let cover = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256
              ] as CFDictionary) else { return reply(0x06) }
        return reply(0x05, complete: true, image: UIImage(cgImage: cover))
    }
}
