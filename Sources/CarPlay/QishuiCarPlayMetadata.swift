import Foundation

/// Qishui's rolling updates put the current lyric in the title field
/// and the stable "song · artist" label in the artist field.
struct QishuiCarPlayMetadata: Equatable {
    let title: String
    let artist: String
    let usesWholeLabel: Bool

    private static let separators: Set<Character> = ["·", "・", "•", "‧"]

    static func parse(app: String, label: String) -> Self? {
        switch app.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "汽水音乐", "汽水音樂": break
        default: return nil
        }

        let label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        // Require spacing on both sides. An unspaced dot can be part of a name.
        let dividers = label.indices.filter { i in
            guard separators.contains(label[i]), i != label.startIndex else { return false }
            let next = label.index(after: i)
            return next != label.endIndex
                && label[label.index(before: i)].isWhitespace && label[next].isWhitespace
        }
        guard let divider = dividers.first else { return nil }
        if dividers.count != 1 {
            // Do not guess which spaced dot belongs to a song or performer.
            return .init(title: label, artist: "", usesWholeLabel: true)
        }
        let title = label[..<divider].trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = label[label.index(after: divider)...].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return .init(title: title, artist: artist, usesWholeLabel: false)
    }

    func lyric(from rawTitle: String) -> String? {
        guard !rawTitle.isEmpty, rawTitle != title else { return nil }
        return rawTitle
    }
}
