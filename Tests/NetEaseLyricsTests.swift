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
        let track = NetEaseLyrics.Track(title: "江南", artist: "林俊杰", album: "第二天堂", duration: 268)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: track).map(\.id), [3])
        let withoutAlbum = NetEaseLyrics.Track(title: "江南", artist: "林俊杰", album: "", duration: 268)
        XCTAssertEqual(NetEaseLyrics.metadataCandidates(songs, track: withoutAlbum).map(\.id), [3, 5])
        let withoutArtist = NetEaseLyrics.Track(title: "江南", artist: "", album: "未知专辑", duration: 268)
        XCTAssertTrue(NetEaseLyrics.metadataCandidates(songs, track: withoutArtist).isEmpty)
    }
}
