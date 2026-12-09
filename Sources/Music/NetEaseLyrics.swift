import Foundation

enum NetEaseLyrics {
    struct Sample {
        let text: String
        let key: String
        let position: Double?

        init?(_ text: String, position: Double?) {
            let key = NetEaseLyrics.key(text)
            guard key.count >= 4, !text.contains(":"), !text.contains("：") else { return nil }
            self.text = String(text.prefix(120))
            self.key = key
            self.position = position
        }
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
        let lines: [String: [Double]]

        init(song: Song, timeline: LyricTimeline) {
            self.song = song
            self.timeline = timeline
            var lines: [String: [Double]] = [:]
            for cue in timeline.cues {
                for line in cue.text.split(whereSeparator: \.isNewline) {
                    lines[NetEaseLyrics.key(String(line)), default: []].append(cue.time)
                }
            }
            self.lines = lines
        }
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

    static func fetch(_ track: OnlineLyrics.Track) async -> Recording? {
        let keywords = [track.title, track.artist].filter { !$0.isEmpty }.joined(separator: " ")
        let results = await searchSongs(keywords, type: "1", limit: 15)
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

    static func metadataCandidates(_ songs: [Song], track: OnlineLyrics.Track) -> [Song] {
        let matching = songs.filter { song in
            guard song.id > 0, matchesIdentity(title: song.name, artists: song.artists, track: track) else { return false }
            guard track.duration > 0 else { return true }
            guard let duration = song.duration else { return false }
            return abs(duration / 1_000 - Double(track.duration)) <= 3
        }
        guard !track.album.isEmpty else { return matching }
        let sameAlbum = matching.filter { sameText($0.album?.name ?? "", track.album) }
        if !sameAlbum.isEmpty { return sameAlbum }
        return !track.artist.isEmpty && track.duration > 0 ? matching : []
    }

    private static func matchesIdentity(title: String, artists: [Song.Name], track: OnlineLyrics.Track) -> Bool {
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
        let distinct = songs.filter { seen.insert($0.id).inserted }
        guard !distinct.isEmpty, distinct.count <= 5 else { return nil }
        let recordings = await loadRecordings(distinct).sorted { $0.song.id < $1.song.id }
        guard recordings.count == distinct.count, let first = recordings.first,
              recordings.dropFirst().allSatisfy({ equivalent($0, first) }) else { return nil }
        return first
    }

    static func search(_ sample: Sample, hintedTitle: String, excluding: Set<Int64>) async -> [Recording] {
        async let byLyric = searchSongs(sample.text, type: "1006", limit: 10)
        async let byTitle = searchSongs(hintedTitle, type: "1", limit: 10)
        let (titleResults, lyricResults) = await (byTitle, byLyric)
        let named = titleResults.filter { key($0.name) == key(hintedTitle) }.prefix(5)
        var seen = excluding
        let songs = (Array(named) + lyricResults).filter { $0.id > 0 && seen.insert($0.id).inserted }.prefix(10)
        return await loadRecordings(Array(songs))
    }

    private static func loadRecordings(_ songs: [Song]) async -> [Recording] {
        return await withTaskGroup(of: Recording?.self) { group in
            for song in songs {
                group.addTaskUnlessCancelled {
                    guard let result: LyricResponse = await request("/lyric", query: [.init(name: "id", value: String(song.id))]),
                          let raw = result.lrc?.lyric, let timeline = try? LyricTimeline.validated(raw) else { return nil }
                    return Recording(song: song, timeline: timeline)
                }
            }
            var recordings: [Recording] = []
            for await recording in group { if let recording { recordings.append(recording) } }
            return recordings
        }
    }

    private static func searchSongs(_ text: String, type: String, limit: Int) async -> [Song] {
        guard !text.isEmpty else { return [] }
        let response: SearchResponse? = await request("/cloudsearch", query: [
            .init(name: "keywords", value: text), .init(name: "type", value: type),
            .init(name: "limit", value: String(limit))
        ])
        return response?.result?.songs ?? []
    }

    static func match(_ recordings: [Recording], samples: [Sample], title: String, album: String) -> Recording? {
        guard let latest = samples.last else { return nil }
        let title = key(title), album = key(album)
        let evidence = recordings.compactMap { recording -> (recording: Recording, metadata: Bool, timed: Int)? in
            guard let latestCues = recording.lines[latest.key] else { return nil }
            let matched = samples.compactMap { sample in recording.lines[sample.key].map { (sample, $0) } }
            let metadata = (!title.isEmpty || !album.isEmpty) &&
                (title.isEmpty || key(recording.song.name) == title) &&
                (album.isEmpty || key(recording.song.album?.name ?? "") == album)
            let inOrder = matched.dropLast().contains { previous in
                previous.1.contains { start in latestCues.contains { $0 > start && $0 - start <= 45 } }
            }
            guard metadata || inOrder else { return nil }
            let timed = matched.filter { sample, cues in
                guard let position = sample.position else { return false }
                return cues.contains { abs($0 - position) <= 6 }
            }.count
            return (recording, metadata, timed)
        }
        let metadata = evidence.filter { $0.metadata }
        let eligible = metadata.isEmpty ? evidence : metadata
        let aligned = eligible.filter { $0.timed >= 2 }
        let candidates = (aligned.isEmpty ? eligible : aligned).map { $0.recording }.sorted { $0.song.id < $1.song.id }
        guard let first = candidates.first, candidates.dropFirst().allSatisfy({ equivalent($0, first) }) else { return nil }
        return first
    }

    private static func equivalent(_ lhs: Recording, _ rhs: Recording) -> Bool {
        guard key(lhs.song.name) == key(rhs.song.name), lhs.song.artists.map({ key($0.name) }) == rhs.song.artists.map({ key($0.name) }),
              Set(lhs.lines.keys) == Set(rhs.lines.keys) else { return false }
        return lhs.lines.allSatisfy { line, times in
            guard let other = rhs.lines[line], times.count == other.count else { return false }
            return zip(times, other).allSatisfy { left, right in abs(left - right) <= 1 }
        }
    }

    private static func key(_ text: String) -> String {
        let normalized = text.folding(options: [.caseInsensitive, .widthInsensitive, .diacriticInsensitive], locale: nil)
        return String(String.UnicodeScalarView(normalized.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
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
