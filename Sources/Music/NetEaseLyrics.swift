import Foundation

enum NetEaseLyrics {
    struct Track: Equatable {
        enum Identity: Equatable {
            case label(String)
            case fields(title: String, artist: String)

            var keywords: String {
                switch self {
                case .label(let label): return label
                case .fields(let title, let artist): return artist.isEmpty ? title : title + " " + artist
                }
            }

            var includesArtist: Bool {
                if case .fields(_, let artist) = self { return !artist.isEmpty }
                return true
            }
        }

        let identity: Identity
        let album: String
        let duration: Int
        var includeLyrics = true
    }

    struct Song: Decodable {
        struct Name: Decodable { let name: String }
        struct Album: Decodable {
            let name: String
            let picUrl: String?
        }
        struct Original: Decodable {
            let songId: Int64
            let name: String
            let artists: [Name]
        }
        let id: Int64
        let name: String
        let artists: [Name]
        let album: Album?
        let duration: Double?
        let original: Original?

        private enum CodingKeys: String, CodingKey {
            case id, name, artists = "ar", album = "al", duration = "dt", original = "originSongSimpleData"
        }

        var artworkURL: URL? {
            guard let image = album?.picUrl, var url = URLComponents(string: image),
                  let host = url.host, host == "music.126.net" || host.hasSuffix(".music.126.net"),
                  url.scheme == "http" || url.scheme == "https", url.user == nil, url.password == nil else { return nil }
            url.scheme = "https"
            url.queryItems = [.init(name: "param", value: "256y256")]
            return url.url
        }
    }

    struct Recording {
        let song: Song
        let timeline: LyricTimeline?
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
        let response: SearchResponse? = await request("/cloudsearch", query: [
            .init(name: "keywords", value: track.identity.keywords), .init(name: "type", value: "1"),
            .init(name: "limit", value: "15")
        ])
        let results = response?.result?.songs ?? []
        let candidates = metadataCandidates(results, track: track)
        if let match = await loadMatch(candidates, includeLyrics: track.includeLyrics) { return match }
        guard !Task.isCancelled else { return nil }
        // Some original recordings are only referenced by covers in search results.
        let ids = Set(results.compactMap { song -> Int64? in
            guard let original = song.original, original.songId > 0,
                  matchesIdentity(title: original.name, artists: original.artists, identity: track.identity) else { return nil }
            return original.songId
        }).subtracting(candidates.map(\.id))
        var originals: [Song] = []
        if !ids.isEmpty, let detail: DetailResponse = await request("/song/detail", query: [
            .init(name: "ids", value: ids.sorted().map { String($0) }.joined(separator: ","))
        ]) {
            originals = metadataCandidates(detail.songs, track: track)
            if let match = await loadMatch(originals, includeLyrics: track.includeLyrics) { return match }
        }
        let matches = candidates + originals
        return (matches.first { $0.artworkURL != nil } ?? matches.first).map { Recording(song: $0, timeline: nil) }
    }

    static func metadataCandidates(_ songs: [Song], track: Track) -> [Song] {
        let matching = songs.filter { song in
            guard song.id > 0, matchesIdentity(title: song.name, artists: song.artists, identity: track.identity) else { return false }
            guard track.duration > 0 else { return true }
            guard let duration = song.duration else { return false }
            return abs(duration / 1_000 - Double(track.duration)) <= 3
        }
        let eligible: [Song]
        if track.album.isEmpty {
            eligible = matching
        } else {
            let sameAlbum = matching.filter { sameText($0.album?.name ?? "", track.album) }
            eligible = sameAlbum.isEmpty && track.identity.includesArtist ? matching : sameAlbum
        }
        if case .fields(let expectedTitle, _) = track.identity {
            let correctlyOrdered = eligible.filter { sameText($0.name, expectedTitle) }
            if !correctlyOrdered.isEmpty { return correctlyOrdered }
        }
        return eligible
    }

    private static func matchesIdentity(title: String, artists: [Song.Name], identity: Track.Identity) -> Bool {
        guard !artists.isEmpty else { return false }
        let credits = ["/", ",", ", ", "、", " & "].map { artists.map(\.name).joined(separator: $0) }
        switch identity {
        case .fields(let expectedTitle, let expectedArtist):
            if sameText(title, expectedTitle) {
                return expectedArtist.isEmpty || credits.contains { sameText($0, expectedArtist) }
            }
            return !expectedArtist.isEmpty && sameText(title, expectedArtist) &&
                credits.contains { sameText($0, expectedTitle) }
        case .label(let label):
            let compactLabel = label.filter { !$0.isWhitespace }
            return credits.contains { credit in
                ["/", " - ", " "].contains { delimiter in
                    let artistFirst = (credit + delimiter + title).filter { !$0.isWhitespace }
                    let titleFirst = (title + delimiter + credit).filter { !$0.isWhitespace }
                    return sameText(artistFirst, compactLabel) || sameText(titleFirst, compactLabel)
                }
            }
        }
    }

    private static func sameText(_ lhs: String, _ rhs: String) -> Bool {
        lhs.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(rhs.trimmingCharacters(in: .whitespacesAndNewlines),
                     options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }

    private static func loadMatch(_ songs: [Song], includeLyrics: Bool) async -> Recording? {
        guard includeLyrics else {
            return songs.first { $0.artworkURL != nil }.map { Recording(song: $0, timeline: nil) }
        }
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

    static func fetchArtwork(_ url: URL) async -> Data? {
        let request = URLRequest(url: url, timeoutInterval: 4)
        guard let (data, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse, response.statusCode == 200,
              response.mimeType?.hasPrefix("image/") == true, data.count <= 2 * 1024 * 1024 else { return nil }
        return data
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
