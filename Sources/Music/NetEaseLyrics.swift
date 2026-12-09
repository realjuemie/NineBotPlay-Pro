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

    private static let bracketedAnnotations = try! NSRegularExpression(
        pattern: #"\([^()\[\]【】]*\)|\[[^()\[\]【】]*\]|【[^()\[\]【】]*】"#
    )
    private static let liveVersionAnnotation = try! NSRegularExpression(
        pattern: #"([\(\[【]\s*|\s+[-–—−]\s*)(?:live\s+(?:version|recording)|现场(?:录音|版本?)?|演唱会版本?)(?=$|[\s)\]】/|,，、:：–—−-])"#,
        options: .caseInsensitive
    )
    private static let searchSeparators = CharacterSet.punctuationCharacters.union(CharacterSet(charactersIn: "|~−"))
    private static let displayAnnotations: Set<String> = [
        "正式版", "原版", "歌词版", "官方音频", "officialaudio", "officialvideo", "lyrics"
    ]
    private static let versionMarkers = [
        "live", "现场", "演唱会", "伴奏", "翻唱", "remix", "混音", "demo", "karaoke", "instrumental", "cover", "acoustic", "dj"
    ]
    private static let traditionalToSimplified = StringTransform(rawValue: "Traditional-Simplified")

    static func fetch(_ track: Track) async -> Recording? {
        let keywords = track.identity.keywords
        var results = await search(keywords)
        var candidates = metadataCandidates(results, track: track)
        let retry = searchKeywords(track)
        if candidates.isEmpty, !retry.isEmpty, retry != keywords, !Task.isCancelled {
            results += await search(retry)
            candidates = metadataCandidates(results, track: track)
        }
        if let match = await loadMatch(candidates, includeLyrics: track.includeLyrics) { return match }
        guard !Task.isCancelled else { return nil }
        // Some original recordings are only referenced by covers in search results.
        let ids = Set(results.compactMap { song -> Int64? in
            guard let original = song.original, original.songId > 0,
                  matchesIdentity(title: original.name, artists: original.artists, track: track, ignoreFormatting: true) else { return nil }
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

    private static func search(_ keywords: String) async -> [Song] {
        let response: SearchResponse? = await request("/cloudsearch", query: [
            .init(name: "keywords", value: keywords), .init(name: "type", value: "1"),
            .init(name: "limit", value: "15")
        ])
        return response?.result?.songs ?? []
    }

    static func searchKeywords(_ track: Track) -> String {
        textForSearch(track.identity.keywords, album: track.album)
    }

    private static func textForSearch(_ text: String, album: String) -> String {
        let folded = simplified(text).folding(options: [.widthInsensitive], locale: nil)
        let source = folded as NSString
        let cleaned = NSMutableString(string: folded)
        let albumKey = punctuationSeparated(simplified(album).folding(options: [.widthInsensitive], locale: nil))
            .filter { !$0.isWhitespace }.lowercased()
        for match in bracketedAnnotations.matches(in: folded, range: NSRange(location: 0, length: source.length)).reversed() {
            let annotation = String(source.substring(with: match.range).dropFirst().dropLast())
            let key = punctuationSeparated(annotation).filter { !$0.isWhitespace }.lowercased()
            // Leave unrecognized bracket contents, including recording versions, in the query.
            let isAlbumAnnotation = !albumKey.isEmpty && key == albumKey && !versionMarkers.contains { key.contains($0) }
            if displayAnnotations.contains(key) || isAlbumAnnotation {
                cleaned.replaceCharacters(in: match.range, with: " ")
            }
        }
        let annotated = cleaned as String
        let versions = liveVersionAnnotation.stringByReplacingMatches(
            in: annotated, range: NSRange(annotated.startIndex..., in: annotated), withTemplate: "$1Live"
        )
        return punctuationSeparated(versions)
    }

    private static func simplified(_ text: String) -> String {
        text.applyingTransform(traditionalToSimplified, reverse: false) ?? text
    }

    private static func punctuationSeparated(_ text: String) -> String {
        let characters = text.unicodeScalars.map { scalar in
            searchSeparators.contains(scalar) && !"+#&".unicodeScalars.contains(scalar)
                ? " " : String(scalar)
        }.joined()
        return characters.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    static func metadataCandidates(_ songs: [Song], track: Track) -> [Song] {
        let matching = songs.filter { song in
            guard song.id > 0, matchesIdentity(title: song.name, artists: song.artists, track: track, ignoreFormatting: true) else { return false }
            guard track.duration > 0 else { return true }
            guard let duration = song.duration else { return false }
            return abs(duration / 1_000 - Double(track.duration)) <= 3
        }
        let eligible: [Song]
        if track.album.isEmpty {
            eligible = matching
        } else {
            let sameAlbum = matching.filter { sameMetadata($0.album?.name ?? "", track.album, album: "", ignoreFormatting: true) }
            eligible = sameAlbum.isEmpty && track.identity.includesArtist ? matching : sameAlbum
        }
        let exact = eligible.filter { matchesIdentity(title: $0.name, artists: $0.artists, track: track, ignoreFormatting: false) }
        let preferred = exact.isEmpty ? eligible : exact
        guard case .fields(let expectedTitle, _) = track.identity else { return preferred }
        let correctlyOrdered = preferred.filter {
            sameMetadata($0.name, expectedTitle, album: track.album, ignoreFormatting: exact.isEmpty)
        }
        return correctlyOrdered.isEmpty ? preferred : correctlyOrdered
    }

    private static func matchesIdentity(title: String, artists: [Song.Name], track: Track, ignoreFormatting: Bool) -> Bool {
        guard !artists.isEmpty else { return false }
        let names = artists.map(\.name)
        let credits = names.count == 1 ? names : ["/", ",", ", ", "、", " & "].map { names.joined(separator: $0) }
        func matches(_ actual: String, _ expected: String) -> Bool {
            sameMetadata(actual, expected, album: track.album, ignoreFormatting: ignoreFormatting)
        }
        switch track.identity {
        case .fields(let expectedTitle, let expectedArtist):
            if matches(title, expectedTitle) {
                return expectedArtist.isEmpty || credits.contains { matches($0, expectedArtist) }
            }
            return !expectedArtist.isEmpty && matches(title, expectedArtist) &&
                credits.contains { matches($0, expectedTitle) }
        case .label(let label):
            if ignoreFormatting {
                let expected = metadataKey(label, album: track.album)
                let song = metadataKey(title, album: track.album)
                guard !expected.isEmpty, !song.isEmpty else { return false }
                return credits.contains { credit in
                    let singer = metadataKey(credit, album: track.album)
                    return !singer.isEmpty && (sameText(singer + song, expected) || sameText(song + singer, expected))
                }
            }
            let compactLabel = label.filter { !$0.isWhitespace }
            return credits.contains { credit in
                ["/", " - ", " "].contains { delimiter in
                    let artistFirst = (credit + delimiter + title).filter { !$0.isWhitespace }
                    let titleFirst = (title + delimiter + credit).filter { !$0.isWhitespace }
                    return matches(artistFirst, compactLabel) || matches(titleFirst, compactLabel)
                }
            }
        }
    }

    private static func sameMetadata(_ lhs: String, _ rhs: String, album: String, ignoreFormatting: Bool) -> Bool {
        if !ignoreFormatting { return sameText(lhs, rhs) }
        let left = metadataKey(lhs, album: album)
        let right = metadataKey(rhs, album: album)
        return !left.isEmpty && sameText(left, right)
    }

    private static func metadataKey(_ text: String, album: String) -> String {
        textForSearch(text, album: album).filter { !$0.isWhitespace }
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
