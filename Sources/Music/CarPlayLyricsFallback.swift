import Foundation

enum CarPlayLyricsFallback {
    static func fetch(_ track: NetEaseLyrics.Track) async -> LyricTimeline? {
        guard track.includeLyrics, track.identity.includesArtist else { return nil }
        return await withTaskGroup(of: LyricTimeline?.self) { group in
            group.addTask { await KugouLyrics.fetch(track) }
            group.addTask { await LyricsHelperNative.fetch(track) }
            for await result in group {
                if let result, !Task.isCancelled {
                    group.cancelAll()
                    return result
                }
            }
            return nil
        }
    }
}

enum LyricsHelperNative {
    private struct Query: Encodable {
        let identities: [NetEaseLyrics.FallbackIdentity]
        let durationMs: Int?
    }

    private struct Result: Decodable {
        let source: String
        let title: String
        let artist: String
        let durationMs: Int?
        let lrc: String
    }

    static func fetch(_ track: NetEaseLyrics.Track) async -> LyricTimeline? {
        await fetch(track, load: queryNative)
    }

    private static func queryNative(_ request: Data) async -> Data? {
        let token = request.withUnsafeBytes { bytes in
            nr_lyrics_start(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count)
        }
        guard token != 0 else { return nil }
        defer { nr_lyrics_cancel(token) }
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(13)
        while !Task.isCancelled, clock.now < deadline {
            if let result = nr_lyrics_poll(token) {
                defer { nr_lyrics_free(result) }
                return String(validatingCString: result).flatMap { $0.isEmpty ? nil : Data($0.utf8) }
            }
            do { try await Task.sleep(for: .milliseconds(100)) }
            catch { return nil }
        }
        return nil
    }

    static func fetch(_ track: NetEaseLyrics.Track, load: (Data) async -> Data?) async -> LyricTimeline? {
        guard track.includeLyrics, !Task.isCancelled else { return nil }
        let identities = NetEaseLyrics.fallbackIdentities(track)
        guard !identities.isEmpty else { return nil }
        let durationMs = (1...3600).contains(track.duration) ? track.duration * 1_000 : nil
        let query = Query(identities: identities, durationMs: durationMs)
        guard let body = try? JSONEncoder().encode(query), body.count <= 2_048 else { return nil }
        guard let data = await load(body), !Task.isCancelled, data.count <= 524_288,
              let result = try? JSONDecoder().decode(Result.self, from: data),
              ["qq", "soda", "amll"].contains(result.source), result.lrc.utf8.count <= 262_144,
              NetEaseLyrics.fallbackMatchRank(title: result.title, artist: result.artist, track: track) != nil
        else { return nil }
        if let reported = result.durationMs {
            guard (1...3_600_000).contains(reported) else { return nil }
            if let durationMs, abs(durationMs - reported) > 3_000 { return nil }
        } else if result.source != "amll" {
            return nil
        }
        let timeline = LyricTimeline(result.lrc.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")))
        guard timeline.cues.count >= 2 else { return nil }
        if let duration = result.durationMs ?? durationMs,
           let last = timeline.cues.last, last.time > Double(duration) / 1_000 + 5 { return nil }
        return timeline
    }
}
