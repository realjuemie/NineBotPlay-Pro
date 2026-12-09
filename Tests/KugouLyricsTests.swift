import Foundation
import XCTest
@testable import NineRide

final class KugouLyricsTests: XCTestCase {
    private func track(duration: Int = 261, includeLyrics: Bool = true) -> NetEaseLyrics.Track {
        .init(identity: .label("门尼/21克博物馆 (Full of Empty)"), album: "", duration: duration, includeLyrics: includeLyrics)
    }

    private func candidate(_ id: String, title: String = "21克博物馆", artist: String = "門尼", duration: Int = 258_000) -> [String: Any] {
        ["id": id, "accesskey": "test", "song": title, "singer": artist, "duration": duration]
    }

    private func search(_ candidates: [[String: Any]]) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["status": 200, "candidates": candidates])
    }

    private func download(_ text: String) -> Data? {
        try? JSONSerialization.data(withJSONObject: ["status": 200, "content": Data(text.utf8).base64EncodedString()])
    }

    private func parameter(_ name: String, _ url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == name }?.value
    }

    func testBilingualCandidateRejectsWrongArtistVersionLengthAndPlainText() async {
        var downloaded: [String] = []
        let result = await KugouLyrics.fetch(track()) { url in
            XCTAssertEqual(url.scheme, "https")
            XCTAssertEqual(url.host, "lyrics.kugou.com")
            switch url.path {
            case "/search":
                XCTAssertEqual(self.parameter("timelength", url), "261000")
                return self.search([
                    self.candidate("cover", artist: "翻唱者"),
                    self.candidate("live", title: "21克博物馆 (Live Recording)"),
                    self.candidate("different", title: "21克博物馆 (Different English Title)"),
                    self.candidate("short", duration: 246_000),
                    self.candidate("bad", duration: 261_000),
                    self.candidate("good")
                ])
            case "/download":
                let id = self.parameter("id", url) ?? ""
                downloaded.append(id)
                return id == "bad" ? self.download("not timed") : self.download("\u{FEFF}[00:03.04]first\n[00:05]second")
            default:
                XCTFail("Unexpected endpoint")
                return nil
            }
        }
        XCTAssertEqual(downloaded, ["bad", "good"])
        XCTAssertEqual(result?.lyrics(at: 4).current, "first")
        XCTAssertEqual(result?.lyrics(at: 4).next, "second")
    }

    func testMissingDurationDoesNotGuessBetweenDifferentRecordings() async {
        var downloads = 0
        let result = await KugouLyrics.fetch(track(duration: 0)) { url in
            if url.path == "/download" { downloads += 1; return nil }
            return self.search([self.candidate("one"), self.candidate("two", duration: 240_000)])
        }
        XCTAssertNil(result)
        XCTAssertEqual(downloads, 0)
    }

    func testArtworkOnlyAndTitleWithoutArtistDoNotContactFallback() async {
        let noArtist = NetEaseLyrics.Track(identity: .fields(title: "21克博物馆", artist: ""), album: "", duration: 261)
        for query in [track(includeLyrics: false), noArtist] {
            let result = await KugouLyrics.fetch(query) { _ in XCTFail("Unexpected request"); return nil }
            XCTAssertNil(result)
        }
    }

    func testNoValidMatchMakesNoDownloadAndReturnsNil() async {
        let result = await KugouLyrics.fetch(track()) { url in
            XCTAssertEqual(url.path, "/search")
            return self.search([self.candidate("cover", artist: "翻唱者")])
        }
        XCTAssertNil(result)
    }

    func testBadLyricAuthorizationAndOutOfTrackTimestampAreRejected() async {
        var downloads = 0
        let result = await KugouLyrics.fetch(track()) { url in
            if url.path == "/search" {
                return self.search([self.candidate("outOfTrack", duration: 261_000), self.candidate("denied")])
            }
            downloads += 1
            if self.parameter("id", url) == "outOfTrack" {
                return self.download("[00:03]first\n[05:10]end")
            }
            return try? JSONSerialization.data(withJSONObject: ["status": 403, "content": ""])
        }
        XCTAssertEqual(downloads, 2)
        XCTAssertNil(result)
    }
}
