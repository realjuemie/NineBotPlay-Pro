import Foundation

enum NetEaseLyrics {
    struct Track: Equatable, Sendable {
        enum Identity: Equatable, Sendable {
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
        var results: [Song] = []
        var seenResults: Set<Int64> = []
        var attemptedLyrics: Set<Int64> = []
        var candidates: [Song] = []
        for query in searchQueries(track).prefix(3) {
            guard !Task.isCancelled else { return nil }
            let found = await search(query)
            results += found.filter { seenResults.insert($0.id).inserted }
            candidates = metadataCandidates(results, track: track)
            if let match = await loadMatch(candidates, includeLyrics: track.includeLyrics,
                                           attempted: &attemptedLyrics) { return match }
        }
        guard !Task.isCancelled else { return nil }
        // Some original recordings are only referenced by covers in search results.
        let ids = Set(results.compactMap { song -> Int64? in
            guard let original = song.original, original.songId > 0,
                  matchesIdentity(title: original.name, artists: original.artists, track: track,
                                  ignoreFormatting: true, allowTranslatedSubtitle: true) else { return nil }
            return original.songId
        }).subtracting(candidates.map(\.id))
        var originals: [Song] = []
        if !ids.isEmpty, let detail: DetailResponse = await request("/song/detail", query: [
            .init(name: "ids", value: ids.sorted().map { String($0) }.joined(separator: ","))
        ]) {
            originals = metadataCandidates(detail.songs, track: track)
            if let match = await loadMatch(originals, includeLyrics: track.includeLyrics,
                                           attempted: &attemptedLyrics) { return match }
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

    /// Keep the original query first. Retry with normalized text, and then with
    /// an optional English translation removed, never with a recording tag removed.
    static func searchQueries(_ track: Track, includeReordered: Bool = false) -> [String] {
        let normalized = searchKeywords(track)
        let shortened: String?
        switch track.identity {
        case .fields(let title, let artist):
            shortened = annotatedTitleBase(title).map { $0 + " " + artist }
        case .label(let label):
            if let (first, second) = labelParts(label) {
                if let title = annotatedTitleBase(second) { shortened = title + " " + first }
                else if let title = annotatedTitleBase(first) { shortened = title + " " + second }
                else { shortened = nil }
            } else {
                shortened = nil
            }
        }
        var seen: Set<String> = []
        let reordered: [String]
        if includeReordered, case .label(let label) = track.identity, let (left, right) = labelParts(label) {
            reordered = [left + " " + right, right + " " + left].map { textForSearch($0, album: track.album) }
        } else { reordered = [] }
        return ([track.identity.keywords, normalized] + [shortened].compactMap { $0 }.map { textForSearch($0, album: track.album) } + reordered)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    private static let translatedSubtitle = try! NSRegularExpression(
        pattern: #"\s*[（(\[]([A-Za-z][A-Za-z0-9 '&+.,:-]{1,79})[）)\]]\s*$"#
    )
    private static let protectedSubtitleWords: Set<String> = [
        "live", "remaster", "remastered", "remix", "mix", "cover", "acoustic", "instrumental",
        "karaoke", "demo", "dj", "version", "edit", "radio", "deluxe", "concert", "session",
        "rehearsal", "unplugged", "piano", "orchestral", "mono", "stereo", "rework", "tribute",
        "sped", "slowed", "reverb", "clean", "explicit", "extended", "short", "recording",
        "feat", "featuring", "with", "ft", "bonus"
    ]

    private static func translatedSubtitleBase(_ title: String) -> String? {
        guard let match = translatedSubtitle.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let matchRange = Range(match.range, in: title),
              let noteRange = Range(match.range(at: 1), in: title) else { return nil }
        let base = title[..<matchRange.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        guard base.unicodeScalars.filter({ (0x3400...0x9fff).contains($0.value) }).count >= 2 else { return nil }
        let words = title[noteRange].lowercased().split(whereSeparator: { !$0.isLetter })
        guard words.count >= 2,
              !title[noteRange].contains(where: \.isNumber),
              !words.contains(where: { protectedSubtitleWords.contains(String($0)) }) else { return nil }
        return base
    }

    // A screen credit describes where a recording was used, not a Live/remix label.
    // Recognize only a final, complete credit with an explicit named work and role.
    private static let screenCreditPattern = try! NSRegularExpression(
        pattern: #"^(.*?)\s*[（(]\s*(电视剧|电影|动画|动画片|网络剧|网剧|电视动画)?\s*《([^《》]{1,60})》\s*(电视剧|电影|动画|动画片|网络剧|网剧|电视动画)?\s*(主题曲|主题歌|片头曲|片尾曲|插曲|片头主题曲|片尾主题曲)\s*[）)]\s*$"#
    )

    private static func screenCredit(_ title: String) -> (base: String, work: String)? {
        let normalized = simplified(title)
        guard let match = screenCreditPattern.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized)),
              let baseRange = Range(match.range(at: 1), in: normalized),
              let workRange = Range(match.range(at: 3), in: normalized) else { return nil }
        let base = normalized[baseRange].trimmingCharacters(in: .whitespacesAndNewlines)
        let work = normalized[workRange].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty, !work.isEmpty else { return nil }
        return (base, work)
    }

    private static func annotatedTitleBase(_ title: String) -> String? {
        screenCredit(title)?.base ?? translatedSubtitleBase(title)
    }

    /// A recognizable translated song title can disambiguate the label for
    /// display even when the network or lyric matching is unavailable.
    static func displayFields(for label: String) -> (title: String, artist: String)? {
        guard let (first, second) = labelParts(label) else { return nil }
        let firstIsTitle = annotatedTitleBase(first) != nil
        let secondIsTitle = annotatedTitleBase(second) != nil
        guard firstIsTitle != secondIsTitle else { return nil }
        return firstIsTitle ? (first, second) : (second, first)
    }

    static func looksLikeCombinedLabel(_ label: String) -> Bool {
        labelParts(label) != nil
    }

    static func looksLikeLyricCredit(_ text: String) -> Bool {
        text.range(of: #"^\s*(作[词詞曲]|編曲|编曲|演唱|制作人|製作人|混音|发行|發行|词|詞|曲|词曲|詞曲)\s*[:：]"#,
                   options: .regularExpression) != nil
    }

    private static func labelParts(_ label: String) -> (String, String)? {
        // A spaced dash/dot is a stronger boundary than an embedded slash in AC/DC.
        let separators: Set<Character> = ["-", "–", "—", "−", "－", "·", "・", "•", "‧", "/", "／", "|", "｜"]
        let spaced = label.indices.filter { index in
            guard index > label.startIndex, separators.contains(label[index]) else { return false }
            let next = label.index(after: index)
            return next < label.endIndex && label[label.index(before: index)].isWhitespace && label[next].isWhitespace
        }
        let boundaries = spaced.isEmpty ? label.indices.filter { index in
            if "/／|｜".contains(label[index]) { return true }
            guard "-－–—−".contains(label[index]), index > label.startIndex else { return false }
            let next = label.index(after: index)
            guard next < label.endIndex else { return false }
            func isHan(_ char: Character) -> Bool {
                char.unicodeScalars.contains { (0x3400...0x9fff).contains($0.value) }
            }
            return isHan(label[label.index(before: index)]) && isHan(label[next])
        } : spaced
        guard boundaries.count == 1, let divider = boundaries.first else { return nil }
        let first = label[..<divider].trimmingCharacters(in: .whitespacesAndNewlines)
        let second = label[label.index(after: divider)...].trimmingCharacters(in: .whitespacesAndNewlines)
        return !first.isEmpty && !second.isEmpty ? (first, second) : nil
    }

    private static func matchesTranslatedTitle(_ actual: String, _ expected: String, album: String) -> Bool {
        let left = screenCredit(actual)
        let right = screenCredit(expected)
        if let left, let right {
            return sameMetadata(left.base, right.base, album: album, ignoreFormatting: true)
                && sameMetadata(left.work, right.work, album: "", ignoreFormatting: true)
        }
        if let left, sameMetadata(left.base, expected, album: album, ignoreFormatting: true) { return true }
        if let right, sameMetadata(actual, right.base, album: album, ignoreFormatting: true) { return true }
        // One side must be the unannotated title. Never equate two distinct subtitles.
        if let base = translatedSubtitleBase(actual),
           sameMetadata(base, expected, album: album, ignoreFormatting: true) { return true }
        if let base = translatedSubtitleBase(expected),
           sameMetadata(actual, base, album: album, ignoreFormatting: true) { return true }
        return false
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
            guard song.id > 0, matchesIdentity(title: song.name, artists: song.artists, track: track,
                                              ignoreFormatting: true, allowTranslatedSubtitle: true) else { return false }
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
        let ranked = eligible.enumerated().map { index, song -> (Int, Int, Int, Double, Song) in
            let rank: Int
            if matchesIdentity(title: song.name, artists: song.artists, track: track, ignoreFormatting: false) {
                rank = 0
            } else if matchesIdentity(title: song.name, artists: song.artists, track: track, ignoreFormatting: true) {
                rank = 1
            } else { rank = 2 }
            let reversed: Int
            if case .fields(let expected, _) = track.identity {
                reversed = (sameMetadata(song.name, expected, album: track.album, ignoreFormatting: true)
                    || matchesTranslatedTitle(song.name, expected, album: track.album)) ? 0 : 1
            } else { reversed = 0 }
            let durationDelta = track.duration > 0 ? abs((song.duration ?? 0) / 1_000 - Double(track.duration)) : 0
            return (rank, reversed, index, durationDelta, song)
        }
        return ranked.sorted { a, b in
            (a.0, a.1, a.3, a.2) < (b.0, b.1, b.3, b.2)
        }.map { $0.4 }
    }

    struct FallbackIdentity: Encodable {
        let title: String
        let artist: String
        let translatedBase: String?
        let normalizedTitle: String
        let normalizedArtist: String
    }

    static func fallbackIdentities(_ track: Track) -> [FallbackIdentity] {
        let fields: [(String, String)]
        switch track.identity {
        case .fields(let title, let artist):
            fields = [(title, artist)]
        case .label(let label):
            if let display = displayFields(for: label) {
                fields = [(display.title, display.artist)]
            } else if let (left, right) = labelParts(label) {
                fields = [(left, right), (right, left)]
            } else {
                return []
            }
        }
        return fields.compactMap { rawTitle, rawArtist in
            let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            let artist = rawArtist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...100).contains(title.count), (1...100).contains(artist.count),
                  title.rangeOfCharacter(from: .controlCharacters) == nil,
                  artist.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            guard !looksLikeLyricCredit(title), !looksLikeLyricCredit(artist) else { return nil }
            return FallbackIdentity(title: title, artist: artist, translatedBase: annotatedTitleBase(title),
                                    normalizedTitle: textForSearch(title, album: track.album),
                                    normalizedArtist: textForSearch(artist, album: ""))
        }
    }

    // A backup source must confirm both the title and the credited artist.
    static func fallbackMatchRank(title: String, artist: String, track: Track) -> Int? {
        guard track.identity.includesArtist, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let credits = [Song.Name(name: artist)]
        if matchesIdentity(title: title, artists: credits, track: track, ignoreFormatting: false) { return 0 }
        if matchesIdentity(title: title, artists: credits, track: track, ignoreFormatting: true) { return 1 }
        if matchesIdentity(title: title, artists: credits, track: track, ignoreFormatting: true,
                           allowTranslatedSubtitle: true) { return 2 }
        // Alias matching is deliberately limited to verified names of the same artist.
        let credited = fallbackArtistSet(artist)
        guard !credited.isEmpty else { return nil }
        return fallbackIdentities(track).contains { expected in
            credited == fallbackArtistSet(expected.artist) &&
                (sameMetadata(title, expected.title, album: track.album, ignoreFormatting: true)
                    || matchesTranslatedTitle(title, expected.title, album: track.album))
        } ? 3 : nil
    }

    private static func fallbackArtistSet(_ credit: String) -> Set<String> {
        let protected = credit.replacingOccurrences(of: "AC/DC", with: "ACDC", options: .caseInsensitive)
            .replacingOccurrences(of: " & ", with: "/")
        return Set(protected.split(whereSeparator: { "/／,，、".contains($0) }).compactMap { item in
            let key = metadataKey(String(item), album: "").lowercased()
            switch key {
            case "邓紫棋", "gem", "gem邓紫棋", "邓紫棋gem", "gloriatang", "gemgeteverybodymoving": return "邓紫棋"
            case "周杰伦", "jaychou": return "周杰伦"
            default: return key.isEmpty ? nil : key
            }
        })
    }

    private static func matchesIdentity(title: String, artists: [Song.Name], track: Track, ignoreFormatting: Bool, allowTranslatedSubtitle: Bool = false) -> Bool {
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
            if !expectedArtist.isEmpty && matches(title, expectedArtist) &&
                credits.contains(where: { matches($0, expectedTitle) }) { return true }
            return allowTranslatedSubtitle && !expectedArtist.isEmpty &&
                matchesTranslatedTitle(title, expectedTitle, album: track.album) &&
                credits.contains { matches($0, expectedArtist) }
        case .label(let label):
            if ignoreFormatting {
                let expected = metadataKey(label, album: track.album)
                let song = metadataKey(title, album: track.album)
                guard !expected.isEmpty, !song.isEmpty else { return false }
                if credits.contains(where: { credit in
                    let singer = metadataKey(credit, album: track.album)
                    return !singer.isEmpty && (sameText(singer + song, expected) || sameText(song + singer, expected))
                }) { return true }
                guard allowTranslatedSubtitle, let (left, right) = labelParts(label) else { return false }
                return credits.contains { credit in
                    (matches(credit, left) && matchesTranslatedTitle(title, right, album: track.album)) ||
                    (matches(credit, right) && matchesTranslatedTitle(title, left, album: track.album))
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

    private static func loadMatch(_ songs: [Song], includeLyrics: Bool, attempted: inout Set<Int64>) async -> Recording? {
        guard includeLyrics else {
            return songs.first { $0.artworkURL != nil }.map { Recording(song: $0, timeline: nil) }
        }
        // Don't retry the same song when the next search returns overlapping results.
        var phaseCount = 0
        for song in songs {
            guard !Task.isCancelled, attempted.count < 6, phaseCount < 3 else { return nil }
            guard attempted.insert(song.id).inserted else { continue }
            phaseCount += 1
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
