import Foundation
import XCTest
@testable import NineRide

final class LyricsHelperNativeTests: XCTestCase {
    private let track = NetEaseLyrics.Track(identity: .label("门尼/21克博物馆 (Full of Empty)"), album: "not sent", duration: 261)

    func testQQNativeRequestUsesMinimalMetadataAndAcceptsTimedLyrics() async throws {
        let timeline = await LyricsHelperNative.fetch(track) { request in
            let body = (try? JSONSerialization.jsonObject(with: request)) as? [String: Any]
            XCTAssertEqual(Set(body?.keys.map { $0 } ?? []), ["identities", "durationMs"])
            XCTAssertEqual(body?["durationMs"] as? Int, 261_000)
            let identity = (body?["identities"] as? [[String: String]])?.first
            XCTAssertEqual(identity?["translatedBase"], "21克博物馆")
            return self.response(source: "qq", title: "21克博物馆", duration: 258_000)
        }
        XCTAssertEqual(timeline?.cues.count, 2)
    }

    func testNativeRejectsLRCLIBWrongVersionsAndMismatchedDurations() async throws {
        for data in [
            response(source: "lrclib", title: "21克博物馆", duration: 261_000),
            response(source: "qq", title: "21克博物馆 (Live)", duration: 261_000),
            response(source: "soda", title: "21克博物馆", duration: 200_000),
            response(source: "qq", title: "21克博物馆", duration: nil)
        ] {
            let timeline = await LyricsHelperNative.fetch(track) { _ in data }
            XCTAssertNil(timeline)
        }
    }

    private func response(source: String, title: String, duration: Int?) -> Data? {
        var fields: [String: Any] = [
            "source": source, "title": title, "artist": "門尼", "lrc": "[00:01]first\n[00:02]second"
        ]
        if let duration { fields["durationMs"] = duration }
        return try? JSONSerialization.data(withJSONObject: fields)
    }
}

extension LyricsHelperNativeTests {
    func testDashDotAndEmbeddedSlashKeepStableTitleAndArtist() {
        for label in ["买辣椒也用券 - 起风了", "起风了 — 买辣椒也用券", "起风了 · 买辣椒也用券"] {
            let track = NetEaseLyrics.Track(identity: .label(label), album: "", duration: 325)
            XCTAssertTrue(NetEaseLyrics.looksLikeCombinedLabel(label))
            XCTAssertTrue(NetEaseLyrics.fallbackIdentities(track).contains { $0.title == "起风了" && $0.artist == "买辣椒也用券" })
        }
        let acdc = NetEaseLyrics.Track(identity: .label("Thunderstruck - AC/DC"), album: "", duration: 292)
        XCTAssertTrue(NetEaseLyrics.fallbackIdentities(acdc).contains { $0.title == "Thunderstruck" && $0.artist == "AC/DC" })
        XCTAssertFalse(NetEaseLyrics.looksLikeCombinedLabel("Song - Artist - Extra"))
        XCTAssertTrue(NetEaseLyrics.looksLikeLyricCredit("编曲：某人"))
    }

    func testKnownArtistAliasesDoNotPermitCoversOrLiveRecordings() {
        let track = NetEaseLyrics.Track(identity: .fields(title: "光年之外", artist: "邓紫棋"), album: "", duration: 235)
        XCTAssertNotNil(NetEaseLyrics.fallbackMatchRank(title: "光年之外", artist: "G.E.M. 邓紫棋 / Gloria Tang", track: track))
        XCTAssertNil(NetEaseLyrics.fallbackMatchRank(title: "光年之外 (Live)", artist: "G.E.M.", track: track))
        XCTAssertNil(NetEaseLyrics.fallbackMatchRank(title: "光年之外", artist: "G.E.M. / 翻唱歌手", track: track))
    }
}
