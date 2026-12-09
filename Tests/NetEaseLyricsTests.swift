import Foundation
import XCTest
@testable import NineRide

final class NetEaseLyricsTests: XCTestCase {
    func testCarPlayBilingualTitleRetriesAndRejectsWrongRecordings() throws {
        let songs = try JSONDecoder().decode([NetEaseLyrics.Song].self, from: Data("""
        [
          {"id":1,"name":"21克博物馆","ar":[{"name":"翻唱者"}],"dt":261000},
          {"id":2,"name":"21克博物馆 (Live Recording)","ar":[{"name":"门尼"}],"dt":261000},
          {"id":3,"name":"21克博物馆","ar":[{"name":"門尼"}],"dt":261400},
          {"id":4,"name":"21克博物馆 (Full Of Empty)","ar":[{"name":"门尼"}],"dt":261200},
          {"id":5,"name":"21克博物馆","ar":[{"name":"门尼"}],"dt":245000},
          {"id":6,"name":"21克博物馆 (Different English Title)","ar":[{"name":"门尼"}],"dt":261000}
        ]
        """.utf8))
        for label in ["门尼/21克博物馆 (Full of Empty)", "21克博物馆（Full of Empty）｜門尼"] {
            let track = NetEaseLyrics.Track(identity: .label(label), album: "", duration: 261)
            XCTAssertEqual(NetEaseLyrics.searchQueries(track).last, "21克博物馆 门尼")
            XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: track).map(\.id), [4, 3])
        }
        let display = NetEaseLyrics.displayFields(for: "门尼/21克博物馆 (Full of Empty)")
        XCTAssertEqual(display?.title, "21克博物馆 (Full of Empty)")
        XCTAssertEqual(display?.artist, "门尼")
        XCTAssertNil(NetEaseLyrics.displayFields(for: "AC/DC/测试歌 (An English Title)"))
        let structured = NetEaseLyrics.Track(
            identity: .fields(title: "21克博物馆 (Full of Empty)", artist: "门尼"), album: "", duration: 261)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: structured).map(\.id), [4, 3])
        let noArtist = NetEaseLyrics.Track(
            identity: .fields(title: "21克博物馆 (Full of Empty)", artist: ""), album: "", duration: 261)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: noArtist).map(\.id), [4])
    }

    func testFallbackDoesNotStripRecordingTagsOrAmbiguousArtistSeparator() {
        for annotation in ["Live Recording", "Remastered 2011", "Acoustic Version", "Radio Edit", "Sped Up"] {
            let track = NetEaseLyrics.Track(identity: .label("歌手/测试歌 (\(annotation))"), album: "", duration: 0)
            XCTAssertFalse(NetEaseLyrics.searchQueries(track).contains("测试歌 歌手"))
        }
        let acdc = NetEaseLyrics.Track(identity: .label("AC/DC/测试歌 (An English Title)"), album: "", duration: 0)
        XCTAssertFalse(NetEaseLyrics.searchQueries(acdc).contains("测试歌 DC"))
    }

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

    func testTraditionalChineseMatchesSimplifiedMetadataAndSearch() throws {
        let data = Data("""
        [
          {"id":1,"name":"爱情转移","ar":[{"name":"陈奕迅"}],"al":{"name":"认了吧"},"dt":259986},
          {"id":2,"name":"爱情转移","ar":[{"name":"陈奕迅"}],"al":{"name":"精选集"},"dt":259986},
          {"id":3,"name":"爱情转移","ar":[{"name":"翻唱歌手"}],"al":{"name":"认了吧"},"dt":259986}
        ]
        """.utf8)
        let songs = try JSONDecoder().decode([NetEaseLyrics.Song].self, from: data)
        let track = NetEaseLyrics.Track(identity: .label("陳奕迅／愛情轉移"), album: "認了吧", duration: 260)
        XCTAssertEqual(track.identity.keywords, "陳奕迅／愛情轉移")
        XCTAssertEqual(NetEaseLyrics.searchKeywords(track), "陈奕迅 爱情转移")
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: track).map(\.id), [1])
    }

    func testSpotifyDashMatchesLiveAnnotationsWithoutDroppingConcertDetails() throws {
        let data = Data("""
        [
          {"id":1,"name":"江南","ar":[{"name":"林俊杰"}]},
          {"id":2,"name":"江南 (Live)","ar":[{"name":"林俊杰"}]},
          {"id":3,"name":"江南（现场版 2006）","ar":[{"name":"林俊杰"}]},
          {"id":4,"name":"江南 (Live 2010)","ar":[{"name":"林俊杰"}]},
          {"id":5,"name":"江南 (Remastered 2011)","ar":[{"name":"林俊杰"}]}
        ]
        """.utf8)
        let songs = try JSONDecoder().decode([NetEaseLyrics.Song].self, from: data)
        let spotify = NetEaseLyrics.Track(identity: .fields(title: "江南 - Live", artist: "林俊傑"), album: "", duration: 0)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: spotify).map(\.id), [2])
        let rolling = NetEaseLyrics.Track(identity: .label("林俊傑／江南 - 現場版 2006"), album: "", duration: 0)
        XCTAssertEqual(NetEaseLyrics.searchKeywords(rolling), "林俊杰 江南 Live 2006")
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: rolling).map(\.id), [3])
        let remaster = NetEaseLyrics.Track(identity: .label("江南 - Remastered 2011／林俊傑"), album: "", duration: 0)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: remaster).map(\.id), [5])
    }
}

extension NetEaseLyricsTests {
    func testScreenCreditRetainsArtistAndRejectsDifferentFilmOrRecording() throws {
        let label = "雷佳/人世间 (电视剧《人世间》主题曲)"
        let track = NetEaseLyrics.Track(identity: .label(label), album: "", duration: 253)
        XCTAssertTrue(NetEaseLyrics.searchQueries(track).contains("人世间 雷佳"))
        XCTAssertEqual(NetEaseLyrics.displayFields(for: label)?.artist, "雷佳")
        XCTAssertNotNil(NetEaseLyrics.fallbackMatchRank(title: "人世间", artist: "雷佳", track: track))
        XCTAssertNotNil(NetEaseLyrics.fallbackMatchRank(title: "人世間（《人世間》電視劇主題曲）", artist: "雷佳", track: track))
        XCTAssertNil(NetEaseLyrics.fallbackMatchRank(title: "人世间 (电视剧《吉鸿昌》主题曲)", artist: "雷佳", track: track))
        XCTAssertNil(NetEaseLyrics.fallbackMatchRank(title: "人世间 (Live)", artist: "雷佳", track: track))
        XCTAssertNil(NetEaseLyrics.fallbackMatchRank(title: "人世间", artist: "韩磊", track: track))
        let live = NetEaseLyrics.Track(identity: .fields(title: "人世间 (电视剧《人世间》主题曲 Live)", artist: "雷佳"), album: "", duration: 253)
        XCTAssertFalse(NetEaseLyrics.searchQueries(live).contains("人世间 雷佳"))
    }
}
