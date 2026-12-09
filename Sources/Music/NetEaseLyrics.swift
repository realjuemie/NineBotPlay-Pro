import Foundation

enum NetEaseLyrics {
    struct Track: Equatable {
        let title: String
        let artist: String
        let album: String
        let duration: Int
    }

    struct Song: Decodable {
        struct Name: Decodable { let name: String }
        struct Original: Decodable {
            let songId: Int64
            let name: String
            let artists: [Name]
        }
        let id: Int64
        let name: String
        let artists: [Name]
        let album: Name?
        let duration: Double?
        let original: Original?

        private enum CodingKeys: String, CodingKey {
            case id, name, artists = "ar", album = "al", duration = "dt", original = "originSongSimpleData"
        }
    }

    struct Recording {
        let song: Song
        let timeline: LyricTimeline
    }

    private struct SearchResponse: Decodable {
        struct Result: Decodable { let songs: [Song]? }
        let result: Result?
    }

    private struct DetailResponse: Decodable {
        let songs: [Song]
    }

    private struct LyricResponse: Decodable {
        struct LRC: Decodable { let lyric: String? }
        let lrc: LRC?
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForResource = 5
        return URLSession(configuration: configuration)
    }()

    static func fetch(_ track: Track) async -> Recording? {
        let keywords = [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " ")
        let response: SearchResponse? = await request("/cloudsearch", query: [
            .init(name: "keywords", value: keywords), .init(name: "type", value: "1"),
            .init(name: "limit", value: "15")
        ])
        let results = response?.result?.songs ?? []
        let candidates = metadataCandidates(results, track: track)
        if let match = await loadMatch(candidates) { return match }
        guard !Task.isCancelled else { return nil }
        // Some original recordings are only referenced by covers in search results.
        let ids = Set(results.compactMap { song -> Int64? in
            guard let original = song.original, original.songId > 0,
                  matchesIdentity(title: original.name, artists: original.artists, track: track) else { return nil }
            return original.songId
        }).subtracting(candidates.map(\.id))
        guard !ids.isEmpty, let detail: DetailResponse = await request("/song/detail", query: [
            .init(name: "ids", value: ids.sorted().map { String($0) }.joined(separator: ","))
        ]) else { return nil }
        return await loadMatch(metadataCandidates(detail.songs, track: track))
    }

    static func metadataCandidates(_ songs: [Song], track: Track) -> [Song] {
        let matching = songs.filter { song in
            guard song.id > 0, matchesIdentity(title: song.name, artists: song.artists, track: track) else { return false }
            guard track.duration > 0 else { return true }
            guard let duration = song.duration else { return false }
            return abs(duration / 1_000 - Double(track.duration)) <= 3
        }
        guard !track.album.isEmpty else { return matching }
        let sameAlbum = matching.filter { sameText($0.album?.name ?? "", track.album) }
        if !sameAlbum.isEmpty { return sameAlbum }
        return !track.artist.isEmpty ? matching : []
    }

    private static func matchesIdentity(title: String, artists: [Song.Name], track: Track) -> Bool {
        guard sameText(title, track.title), !artists.isEmpty else { return false }
        if track.artist.isEmpty { return true }
        return ["/", " / ", ",", ", ", "、", " & "].contains { separator in
            sameText(artists.map(\.name).joined(separator: separator), track.artist)
        }
    }

    private static func sameText(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(rhs.trimmingCharacters(in: .whitespacesAndNewlines),
                     options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }

    private static func loadMatch(_ songs: [Song]) async -> Recording? {
        var seen: Set<Int64> = []
        // Keep search relevance among versions that pass the metadata checks.
        for song in songs.filter({ seen.insert($0.id).inserted }).prefix(3) {
            guard !Task.isCancelled else { return nil }
            guard let result: LyricResponse = await request("/lyric", query: [.init(name: "id", value: String(song.id))]),
                  let raw = result.lrc?.lyric, let timeline = try? LyricTimeline.validated(raw),
                  timeline.cues.count >= 2 else { continue }
            return Recording(song: song, timeline: timeline)
        }
        return nil
    }

    private static func request<Value: Decodable>(_ path: String, query: [URLQueryItem]) async -> Value? {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "ncmapi.bixygames.com"
        url.path = path
        url.queryItems = query
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard !Task.isCancelled, let endpoint = url.url else { return nil }
        var request = URLRequest(url: endpoint, timeoutInterval: 4)
        request.setValue("NineBotPlay Pro (https://github.com/realjuemie/NineBotPlay-Pro)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse, response.statusCode == 200, data.count < 512 * 1024 else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }
}
