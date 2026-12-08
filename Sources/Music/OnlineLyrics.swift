import Foundation

enum OnlineLyrics {
    struct Track: Hashable {
        let title: String
        let artist: String
        let album: String
        let duration: Int
    }

    private struct Result: Decodable {
        let trackName: String
        let artistName: String
        let albumName: String?
        let duration: Double
        let instrumental: Bool
        let plainLyrics: String?
        let syncedLyrics: String?
    }

    struct Match {
        let timeline: LyricTimeline?
        let plain: String
    }

    static func fetch(_ track: Track) async -> Match? {
        guard !track.title.isEmpty, !track.artist.isEmpty, track.duration > 0 else { return nil }
        let query: [URLQueryItem] = [
            .init(name: "track_name", value: track.title),
            .init(name: "artist_name", value: track.artist),
            .init(name: "album_name", value: track.album),
            .init(name: "duration", value: String(track.duration))
        ]
        guard let result: Result = await request("/api/get", query: query), matches(result, track),
              !result.instrumental else { return nil }
        let timeline = result.syncedLyrics.flatMap { try? LyricTimeline.validated($0) }
        let plain = (result.plainLyrics ?? "").split(whereSeparator: \.isNewline).prefix(2).joined(separator: "\n")
        guard timeline != nil || !plain.isEmpty else { return nil }
        return Match(timeline: timeline, plain: String(plain.prefix(120)))
    }

    static func fetchCarPlay(_ track: Track) async -> LyricTimeline? {
        guard !track.title.isEmpty else { return nil }
        if track.duration > 0, !track.artist.isEmpty { return await fetch(track)?.timeline }
        if track.duration == 0, track.artist.isEmpty, track.album.isEmpty { return nil }
        var query = [URLQueryItem(name: "track_name", value: track.title)]
        if !track.artist.isEmpty { query.append(.init(name: "artist_name", value: track.artist)) }
        if !track.album.isEmpty { query.append(.init(name: "album_name", value: track.album)) }
        guard let results: [Result] = await request("/api/search", query: query) else {
            return nil
        }
        let candidates = results.filter { matches($0, track) }
        guard let first = candidates.first, !first.artistName.isEmpty,
              candidates.allSatisfy({ matches($0.artistName, first.artistName) }) else { return nil }
        let ranked = candidates.sorted { abs($0.duration - Double(track.duration)) < abs($1.duration - Double(track.duration)) }
        let timelines = ranked.filter { !$0.instrumental }.compactMap { result in
            result.syncedLyrics.flatMap { try? LyricTimeline.validated($0) }
        }
        guard let firstTimeline = timelines.first else { return nil }
        if track.duration == 0 && !timelines.allSatisfy({ $0 == firstTimeline }) { return nil }
        return firstTimeline
    }

    private static func request<Response: Decodable>(_ path: String, query: [URLQueryItem]) async -> Response? {
        var url = URLComponents()
        url.scheme = "https"
        url.host = "lrclib.net"
        url.path = path
        url.queryItems = query
        url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let endpoint = url.url else { return nil }
        var request = URLRequest(url: endpoint, timeoutInterval: 8)
        request.setValue("NineBotPlay Pro (https://github.com/realjuemie/NineBotPlay-Pro)", forHTTPHeaderField: "User-Agent")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse, response.statusCode == 200,
              data.count <= 512 * 1024 else { return nil }
        return try? JSONDecoder().decode(Response.self, from: data)
    }

    private static func matches(_ result: Result, _ track: Track) -> Bool {
        matches(result.trackName, track.title) && (track.artist.isEmpty || matches(result.artistName, track.artist)) &&
            (track.album.isEmpty || matches(result.albumName ?? "", track.album)) &&
            (track.duration == 0 || abs(result.duration - Double(track.duration)) <= 2)
    }

    private static func matches(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespacesAndNewlines)
            .compare(b.trimmingCharacters(in: .whitespacesAndNewlines), options: [.caseInsensitive, .widthInsensitive]) == .orderedSame
    }
}
