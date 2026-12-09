import Foundation
import XCTest
@testable import NineRide

final class NetEaseLyricsTests: XCTestCase {
    func testCloudSearchMetadataRejectsCoversAndDifferentDurations() throws {
        let data = Data("""
        [
          {"id":1,"name":"江南","ar":[{"name":"翻唱歌手"}],"al":{"name":"第二天堂"},"dt":267946},
          {"id":2,"name":"江南 (Live)","ar":[{"name":"林俊杰"}],"al":{"name":"演唱会"},"dt":268040},
          {"id":3,"name":"江南","ar":[{"name":"林俊杰"}],"al":{"name":"第二天堂"},"dt":267946},
          {"id":4,"name":"江南","ar":[{"name":"林俊杰"}],"al":{"name":"第二天堂"},"dt":124630},
          {"id":5,"name":"江南","ar":[{"name":"林俊杰"}],"al":{"name":"精选集"},"dt":267000}
        ]
        """.utf8)
        let songs = try JSONDecoder().decode([NetEaseLyrics.Song].self, from: data)
        let track = NetEaseLyrics.Track(identity: .label("林俊杰 ／ 江南"), album: "第二天堂", duration: 268)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: track).map(\.id), [3])
        let withoutAlbum = NetEaseLyrics.Track(identity: .label("林俊杰/江南"), album: "", duration: 268)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: withoutAlbum).map(\.id), [3, 5])
        let titleFirst = NetEaseLyrics.Track(identity: .label("江南/林俊杰"), album: "第二天堂", duration: 268)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: titleFirst).map(\.id), [3])
        let reversedFields = NetEaseLyrics.Track(identity: .fields(title: "林俊杰", artist: "江南"),
                                                 album: "第二天堂", duration: 268)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: reversedFields).map(\.id), [3])
        let withoutArtist = NetEaseLyrics.Track(identity: .fields(title: "江南", artist: ""), album: "未知专辑", duration: 268)
        XCTAssertTrue(NetEaseLyrics.metadataCandidates(songs, track: withoutArtist).isEmpty)
    }

    func testWholeLabelAllowsSlashInArtistName() throws {
        let data = Data("""
        [
          {"id":1,"name":"Thunderstruck","ar":[{"name":"Tribute"}]},
          {"id":2,"name":"Thunderstruck","ar":[{"name":"AC/DC"}],
           "al":{"name":"The Razors Edge","picUrl":"http://p2.music.126.net/cover.jpg"}}
        ]
        """.utf8)
        let songs = try JSONDecoder().decode([NetEaseLyrics.Song].self, from: data)
        let track = NetEaseLyrics.Track(identity: .label("AC/DC/Thunderstruck"), album: "", duration: 0)
        XCTAssertEqual(track.identity.keywords, "AC/DC/Thunderstruck")
        let match = try XCTUnwrap(NetEaseLyrics.metadataCandidates(songs, track: track).first)
        XCTAssertEqual(match.id, 2)
        XCTAssertEqual(match.artworkURL?.absoluteString, "https://p2.music.126.net/cover.jpg?param=256y256")
    }

    func testSearchIgnoresDecorativeBracketsAndKeepsRecordingVersions() throws {
        let data = Data("""
        [
          {"id":1,"name":"江南","ar":[{"name":"林俊杰"}],"al":{"name":"第二天堂"}},
          {"id":2,"name":"江南 (Live)","ar":[{"name":"林俊杰"}],"al":{"name":"Live"}},
          {"id":3,"name":"江南（粤语版）","ar":[{"name":"林俊杰"}]}
        ]
        """.utf8)
        let songs = try JSONDecoder().decode([NetEaseLyrics.Song].self, from: data)
        let decorated = NetEaseLyrics.Track(identity: .label("【江南（正式版）】｜林俊杰"), album: "", duration: 0)
        XCTAssertEqual(decorated.identity.keywords, "【江南（正式版）】｜林俊杰")
        XCTAssertEqual(NetEaseLyrics.searchKeywords(decorated), "江南 林俊杰")
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: decorated).map(\.id), [1])
        let albumLabel = NetEaseLyrics.Track(identity: .label("林俊杰/江南（第二天堂）"), album: "第二天堂", duration: 0)
        XCTAssertEqual(NetEaseLyrics.searchKeywords(albumLabel), "林俊杰 江南")
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: albumLabel).map(\.id), [1])
        let live = NetEaseLyrics.Track(identity: .label("江南（Live）/林俊杰"), album: "Live", duration: 0)
        XCTAssertEqual(NetEaseLyrics.searchKeywords(live), "江南 Live 林俊杰")
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: live).map(\.id), [2])
        let cantonese = NetEaseLyrics.Track(identity: .fields(title: "【江南】 (粤语版)", artist: "林俊杰"), album: "", duration: 0)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: cantonese).map(\.id), [3])
    }
}
