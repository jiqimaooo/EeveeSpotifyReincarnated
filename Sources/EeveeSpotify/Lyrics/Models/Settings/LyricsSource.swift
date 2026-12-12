import Foundation

enum LyricsSource: Int, CaseIterable, CustomStringConvertible {
    // Raw values are persisted in UserDefaults; keep them stable.
    case genius = 0
    case lrclib = 1
    case petit = 3
    case notReplaced = 4
    case spicylyrics = 5

    public static var allCases: [LyricsSource] {
        return [.spicylyrics, .lrclib, .genius, .petit]
    }

    var description: String {
        switch self {
        case .genius:       return "Genius"
        case .lrclib:       return "LRCLIB"
        case .petit:        return "PetitLyrics"
        case .notReplaced:  return "Spotify"
        case .spicylyrics:  return "SpicyLyrics"
        }
    }

    var isReplacingLyrics: Bool { self != .notReplaced }

    /// All replacement lyrics sources support the custom lyrics view (time-synced and static reading mode).
    var supportsCustomLyricsView: Bool { isReplacingLyrics }

    static var defaultSource: LyricsSource {
        .spicylyrics
    }
}
