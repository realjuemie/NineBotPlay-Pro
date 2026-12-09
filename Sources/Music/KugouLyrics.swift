import Foundation

// HTTPS adaptation of the search/download flow documented in Lyrics-Helper
// (ChouChiu and contributors, Apache-2.0). See THIRD_PARTY_NOTICES.md.
enum KugouLyrics {
    private struct Candidate: Decodable {
        let id: String
        let accesskey: String
        let song: String?
        let singer: String?
        let duration: Int?
    }

    private struct SearchResponse: Decodable {
        let status: Int
        let candidates: [Candidate]?
    }

    private struct DownloadResponse: Decodable {
        let status: Int
        let content: String?
    }

    private final class SameHostRedirect: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let url = request.url
            completionHandler(url?.scheme == "https" && url?.host == "lyrics.kugou.com" ? request : nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 4
        return URLSession(configuration: config, delegate: SameHostRedirect(), delegateQueue: nil)
    }()

    static func fetch(_ track: NetEaseLyrics.Track) async -> LyricTimeline? {
        await fetch(track, load: load)
    }

    static func fetch(_ track: NetEaseLyrics.Track, load: (URL) async -> Data?) async -> LyricTimeline? {
        guard track.includeLyrics, track.identity.includesArtist else { return nil }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(9)
        var seen: Set<String> = []
        var downloads = 0
        func active() -> Bool { !Task.isCancelled && clock.now < deadline }
        // Keep the original label first; then retry normalized and translation-free
        // forms. Only the song/artist keywords and duration go upstream.
        for query in NetEaseLyrics.searchQueries(track, includeReordered: true).prefix(5) {
            guard active(), downloads < 2 else { return nil }
            guard !query.isEmpty, query.count <= 180,
                  let url = endpoint("/search", [
                    ("ver", "1"), ("man", "yes"), ("client", "pc"), ("keyword", query),
                    ("timelength", String(max(0, min(track.duration, 3600)) * 1_000))
                  ]),
                  let response: SearchResponse = decode(await load(url)), response.status == 200, active() else { continue }
            let ranked = (response.candidates ?? []).prefix(30).compactMap { candidate -> (Candidate, Int, Int)? in
                guard let song = candidate.song, let artist = candidate.singer,
                      let rank = NetEaseLyrics.fallbackMatchRank(title: song, artist: artist, track: track),
                      validToken(candidate.id), validToken(candidate.accesskey),
                      let duration = candidate.duration, (1...3_600_000).contains(duration) else { return nil }
                let delta = track.duration > 0 ? abs(duration - track.duration * 1_000) : 0
                return delta <= 3_000 ? (candidate, rank, delta) : nil
            }.sorted { ($0.1, $0.2) < ($1.1, $1.2) }
            if track.duration == 0, let best = ranked.first {
                let bestDurations = ranked.filter { $0.1 == best.1 }.compactMap { $0.0.duration }
                if let min = bestDurations.min(), let max = bestDurations.max(), max - min > 3_000 { continue }
            }
            for (candidate, _, _) in ranked {
                guard active(), downloads < 2 else { return nil }
                guard seen.insert(candidate.id).inserted,
                      let url = endpoint("/download", [
                        ("ver", "1"), ("client", "pc"), ("id", candidate.id),
                        ("accesskey", candidate.accesskey), ("fmt", "lrc"), ("charset", "utf8")
                      ]) else { continue }
                downloads += 1
                guard let response: DownloadResponse = decode(await load(url)), response.status == 200, active(),
                      let content = response.content, let data = Data(base64Encoded: content), data.count <= 262_144,
                      let raw = String(data: data, encoding: .utf8) else { continue }
                let timeline = LyricTimeline(raw.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")))
                guard timeline.cues.count >= 2 else { continue }
                if let last = timeline.cues.last, let millis = candidate.duration,
                   last.time > Double(millis) / 1_000 + 5 { continue }
                return timeline
            }
        }
        return nil
    }

    private static func validToken(_ value: String) -> Bool {
        (1...128).contains(value.utf8.count) && value.utf8.allSatisfy {
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }
    }

    private static func endpoint(_ path: String, _ items: [(String, String)]) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "lyrics.kugou.com"
        components.path = path
        components.queryItems = items.map { URLQueryItem(name: $0.0, value: $0.1) }
        // The provider's query parser treats an unescaped plus as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    private static func decode<T: Decodable>(_ data: Data?) -> T? {
        guard let data, data.count <= 524_288 else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private static func load(_ url: URL) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
