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
        let id: Int64
        let name: String
        let artists: [Name]
        let album: Name?
        let duration: Double?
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

    private struct LyricResponse: Decodable {
        struct LRC: Decodable { let lyric: String? }
        let lrc: LRC?
    }

    static func search(_ sample: Sample, hintedTitle: String, excluding: Set<Int64>) async -> [Recording] {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        async let byLyric = searchSongs(sample.text, type: "1006", session: session)
        async let byTitle = searchSongs(hintedTitle, type: "1", session: session)
        let (titleResults, lyricResults) = await (byTitle, byLyric)
        let named = titleResults.filter { key($0.name) == key(hintedTitle) }.prefix(5)
        var seen = excluding
        let songs = (Array(named) + lyricResults).filter { $0.id > 0 && seen.insert($0.id).inserted }.prefix(10)
        return await withTaskGroup(of: Recording?.self) { group in
            for song in songs {
                group.addTask {
                    guard let url = URL(string: "https://music.163.com/api/song/lyric?id=\(song.id)&lv=1"),
                          let result: LyricResponse = await decode(URLRequest(url: url, timeoutInterval: 8), session: session),
                          let raw = result.lrc?.lyric, let timeline = try? LyricTimeline.validated(raw) else { return nil }
                    return Recording(song: song, timeline: timeline)
                }
            }
            var recordings: [Recording] = []
            for await recording in group { if let recording { recordings.append(recording) } }
            return recordings
        }
    }

    private static func searchSongs(_ text: String, type: String, session: URLSession) async -> [Song] {
        guard !text.isEmpty, let url = URL(string: "https://music.163.com/api/search/get/web") else { return [] }
        var form = URLComponents()
        form.queryItems = [.init(name: "s", value: text), .init(name: "type", value: type),
                           .init(name: "limit", value: "10"), .init(name: "offset", value: "0")]
        var request = URLRequest(url: url, timeoutInterval: 8)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let response: SearchResponse? = await decode(request, session: session)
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

    private static func decode<Value: Decodable>(_ request: URLRequest, session: URLSession) async -> Value? {
        var request = request
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")
        request.setValue("NineBotPlay Pro (https://github.com/realjuemie/NineBotPlay-Pro)", forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let response = response as? HTTPURLResponse, response.statusCode == 200, data.count < 512 * 1024 else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }
}
