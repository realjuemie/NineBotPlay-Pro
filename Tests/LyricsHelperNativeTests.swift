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
