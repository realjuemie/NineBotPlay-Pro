import Foundation
import XCTest
@testable import NineRide

final class QishuiCarPlayTests: XCTestCase {
    @MainActor func testRollingUpdatesKeepSnapshotAndCoverIdentityStableUntilTrackChanges() throws {
        let suite = "QishuiCarPlayTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(MusicCaptureSource.carPlay.rawValue, forKey: "music.captureSource")
        defaults.set(false, forKey: "music.carPlayOnlineLyrics")
        defaults.set(false, forKey: "music.onlineArtwork")
        defaults.set(true, forKey: "music.carPlayTitleIsLyric")
        let capture = PhoneMusicCapture(defaults: defaults)
        var info = CarPlayMusicInfo()
        let now = ProcessInfo.processInfo.systemUptime

        try info.apply(update(title: "时不我予的哀愁", artist: "山丘 · 李宗盛", app: "汽水音乐"), at: now)
        capture.receiveCarPlayMusic(info)
        XCTAssertEqual(capture.snapshot.title, "山丘")
        XCTAssertEqual(capture.snapshot.artist, "李宗盛")
        XCTAssertEqual(capture.snapshot.current, "时不我予的哀愁")
        XCTAssertEqual(capture.snapshot.origin, "汽水音乐")
        let identity = capture.snapshot.trackIdentity
        let cover = try XCTUnwrap(capture.carPlayCoverTrack)
        let revision = info.trackRevision

        try info.apply(update(title: "下一句测试歌词"), at: now + 1)
        capture.receiveCarPlayMusic(info)
        XCTAssertEqual(info.trackRevision, revision)
        XCTAssertEqual(capture.snapshot.title, "山丘")
        XCTAssertEqual(capture.snapshot.artist, "李宗盛")
        XCTAssertEqual(capture.snapshot.current, "下一句测试歌词")
        XCTAssertEqual(capture.snapshot.trackIdentity, identity)
        XCTAssertEqual(capture.carPlayCoverTrack, cover)

        try info.apply(update(artist: "给自己的歌 ・ 李宗盛"), at: now + 2)
        capture.receiveCarPlayMusic(info)
        XCTAssertNotEqual(info.trackRevision, revision)
        XCTAssertNotEqual(capture.snapshot.trackIdentity, identity)
        XCTAssertEqual(capture.snapshot.title, "给自己的歌")
        XCTAssertEqual(capture.snapshot.artist, "李宗盛")
        XCTAssertEqual(capture.snapshot.current, "")

        try info.apply(update(title: "给自己的歌"), at: now + 3)
        capture.receiveCarPlayMusic(info)
        XCTAssertEqual(capture.snapshot.current, "") // A metadata-only title is not a lyric.

        try info.apply(update(title: "新歌的歌词"), at: now + 4)
        capture.receiveCarPlayMusic(info)
        XCTAssertEqual(capture.snapshot.current, "新歌的歌词")
        capture.carPlayTitleIsLyric = false
        XCTAssertEqual(capture.snapshot.title, "给自己的歌")
        XCTAssertEqual(capture.snapshot.current, "")
    }

    func testSplitIsSourceScopedAndPreservesDotsWithinNames() throws {
        for label in ["歌·名 · 阿·杰", "歌·名\u{00A0}•\u{00A0}阿·杰", "歌·名 ‧ 阿·杰"] {
            let metadata = try XCTUnwrap(QishuiCarPlayMetadata.parse(app: "汽水音樂", label: label))
            XCTAssertEqual(metadata.title, "歌·名")
            XCTAssertEqual(metadata.artist, "阿·杰")
        }
        XCTAssertNil(QishuiCarPlayMetadata.parse(app: "汽水音乐", label: "阿·杰"))
        XCTAssertNil(QishuiCarPlayMetadata.parse(app: "汽水音乐", label: "歌名 ·"))
        for app in ["Spotify", "网易云音乐", ""] {
            XCTAssertNil(QishuiCarPlayMetadata.parse(app: app, label: "山丘 · 李宗盛"))
        }
        let ambiguous = try XCTUnwrap(QishuiCarPlayMetadata.parse(app: "汽水音乐", label: "歌 · 名 · 歌手"))
        XCTAssertTrue(ambiguous.usesWholeLabel)
        XCTAssertEqual(ambiguous.title, "歌 · 名 · 歌手")
        XCTAssertEqual(ambiguous.artist, "")
    }

    private func update(title: String? = nil, artist: String? = nil, app: String? = nil) throws -> IAP2Message {
        var groups: [IAP2Parameter] = []
        var media = Data()
        if let title { media.append(try IAP2Parameter(id: 1, value: Data(title.utf8)).encoded()) }
        if let artist { media.append(try IAP2Parameter(id: 12, value: Data(artist.utf8)).encoded()) }
        if !media.isEmpty { groups.append(.init(id: 0, value: media)) }
        if let app {
            let source = try IAP2Parameter(id: 7, value: Data(app.utf8)).encoded()
            groups.append(.init(id: 1, value: source))
        }
        return IAP2Message(id: CarPlayMusicInfo.updateID, parameters: groups)
    }
}
