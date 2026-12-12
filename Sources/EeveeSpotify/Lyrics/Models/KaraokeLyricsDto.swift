import Foundation

/// Codable, like the line and lyrics types below: downloads save them for the offline custom view.
struct KaraokeSyllableDto: Codable, Equatable {
    var text: String
    var startMs: Int
    var endMs: Int
    var isPartOfWord: Bool
    var transliteration: String? = nil

    init(
        text: String,
        startMs: Int,
        endMs: Int,
        isPartOfWord: Bool,
        transliteration: String? = nil
    ) {
        self.text = text
        self.startMs = startMs
        self.endMs = endMs
        self.isPartOfWord = isPartOfWord
        self.transliteration = transliteration
    }

    private enum CodingKeys: String, CodingKey {
        case text, startMs, endMs, isPartOfWord, transliteration
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        text = try container.decode(String.self, forKey: .text)
        startMs = try container.decode(Int.self, forKey: .startMs)
        endMs = try container.decode(Int.self, forKey: .endMs)
        isPartOfWord = try container.decode(Bool.self, forKey: .isPartOfWord)
        transliteration = try container.decodeIfPresent(String.self, forKey: .transliteration)
    }
}

extension Array where Element == KaraokeSyllableDto {
    // isPartOfWord glues a syllable to the next one, so spacing and grouping follow the previous flag.
    var plainText: String {
        var text = ""
        var previousIsPartOfWord = false
        for syllable in self {
            if !text.isEmpty && !previousIsPartOfWord {
                text += " "
            }
            text += syllable.text
            previousIsPartOfWord = syllable.isPartOfWord
        }
        return text
    }

    var transliteratedPlainText: String? {
        var text = ""
        var previousIsPartOfWord = false
        var hasAny = false
        for syllable in self {
            let piece = syllable.transliteration?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !piece.isEmpty else {
                previousIsPartOfWord = syllable.isPartOfWord
                continue
            }
            hasAny = true
            if !text.isEmpty && !previousIsPartOfWord {
                text += " "
            }
            text += piece
            previousIsPartOfWord = syllable.isPartOfWord
        }
        return hasAny ? text : nil
    }
}

enum KaraokeTextDirection {
    case leftToRight
    case rightToLeft
}

struct KaraokeBackgroundVocalDto: Codable, Equatable {
    var syllables: [KaraokeSyllableDto]
    var startMs: Int
    var endMs: Int
    var transliteration: String? = nil
    var translation: String? = nil
    var isLineSyncedOnly: Bool = false

    var plainText: String { syllables.plainText }

    init(
        syllables: [KaraokeSyllableDto],
        startMs: Int,
        endMs: Int,
        transliteration: String? = nil,
        translation: String? = nil,
        isLineSyncedOnly: Bool = false
    ) {
        self.syllables = syllables
        self.startMs = startMs
        self.endMs = endMs
        self.transliteration = transliteration
        self.translation = translation
        self.isLineSyncedOnly = isLineSyncedOnly
    }

    private enum CodingKeys: String, CodingKey {
        case syllables, startMs, endMs, transliteration, translation, isLineSyncedOnly
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        syllables = try container.decode([KaraokeSyllableDto].self, forKey: .syllables)
        startMs = try container.decode(Int.self, forKey: .startMs)
        endMs = try container.decode(Int.self, forKey: .endMs)
        transliteration = try container.decodeIfPresent(String.self, forKey: .transliteration)
        translation = try container.decodeIfPresent(String.self, forKey: .translation)
        isLineSyncedOnly = try container.decodeIfPresent(Bool.self, forKey: .isLineSyncedOnly) ?? false
    }
}

struct KaraokeLineDto: Codable, Equatable {
    var syllables: [KaraokeSyllableDto]
    var startMs: Int
    var endMs: Int
    var isOppositeAligned: Bool = false
    var backgroundVocals: [KaraokeBackgroundVocalDto] = []
    var transliteration: String? = nil
    var translation: String? = nil
    var isLineSyncedOnly: Bool = false

    init(
        syllables: [KaraokeSyllableDto],
        startMs: Int,
        endMs: Int,
        isOppositeAligned: Bool = false,
        backgroundVocals: [KaraokeBackgroundVocalDto] = [],
        transliteration: String? = nil,
        translation: String? = nil,
        isLineSyncedOnly: Bool = false
    ) {
        self.syllables = syllables
        self.startMs = startMs
        self.endMs = endMs
        self.isOppositeAligned = isOppositeAligned
        self.backgroundVocals = backgroundVocals
        self.transliteration = transliteration
        self.translation = translation
        self.isLineSyncedOnly = isLineSyncedOnly
    }

    private enum CodingKeys: String, CodingKey {
        case syllables, startMs, endMs, isOppositeAligned, backgroundVocals, transliteration, translation, isLineSyncedOnly
    }

    // Offline entries saved by earlier versions decode cleanly with safe defaults.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        syllables = try container.decode([KaraokeSyllableDto].self, forKey: .syllables)
        startMs = try container.decode(Int.self, forKey: .startMs)
        endMs = try container.decode(Int.self, forKey: .endMs)
        isOppositeAligned = try container.decodeIfPresent(Bool.self, forKey: .isOppositeAligned) ?? false
        backgroundVocals = try container.decodeIfPresent([KaraokeBackgroundVocalDto].self, forKey: .backgroundVocals) ?? []
        transliteration = try container.decodeIfPresent(String.self, forKey: .transliteration)
        translation = try container.decodeIfPresent(String.self, forKey: .translation)
        isLineSyncedOnly = try container.decodeIfPresent(Bool.self, forKey: .isLineSyncedOnly) ?? false
    }

    var plainText: String { syllables.plainText }

    var words: [[KaraokeSyllableDto]] {
        var result: [[KaraokeSyllableDto]] = []
        var current: [KaraokeSyllableDto] = []
        for syllable in syllables {
            if current.isEmpty || current.last?.isPartOfWord == true {
                current.append(syllable)
            } else {
                result.append(current)
                current = [syllable]
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // Hebrew/Arabic/Syriac/Thaana blocks read RTL, Latin/Cyrillic/Greek LTR; nil for lines with neither ("♪", "(2x)").
    var strongDirection: KaraokeTextDirection? {
        for scalar in plainText.unicodeScalars {
            switch scalar.value {
            case 0x0590...0x05FF,  // Hebrew
                 0x0600...0x06FF,  // Arabic (includes Persian, Urdu, etc.)
                 0x0700...0x074F,  // Syriac
                 0x0750...0x077F,  // Arabic Supplement
                 0x0780...0x07BF,  // Thaana
                 0x0800...0x085F,  // Samaritan & Mandaic
                 0x0870...0x089F,  // Arabic Extended-B
                 0x08A0...0x08FF,  // Arabic Extended-A
                 0xFB1D...0xFB4F,  // Hebrew Presentation Forms
                 0xFB50...0xFDFF,  // Arabic Presentation Forms-A
                 0xFE70...0xFEFF,  // Arabic Presentation Forms-B
                 0x10EC0...0x10EFF: // Arabic Extended-C
                return .rightToLeft
            case 0x0041...0x005A, 0x0061...0x007A,  // Basic Latin
                 0x00C0...0x00D6, 0x00D8...0x00F6, 0x00F8...0x00FF, // Latin-1 Supplement
                 0x0100...0x024F,  // Latin Extended-A & B
                 0x0370...0x03FF,  // Greek
                 0x0400...0x04FF:  // Cyrillic
                return .leftToRight
            default:
                continue
            }
        }
        return nil
    }
}

struct KaraokeLyricsDto: Codable, Equatable {
    var lines: [KaraokeLineDto]

    var isRTL: Bool {
        var rtl = 0, ltr = 0
        for line in lines {
            switch line.strongDirection {
            case .rightToLeft: rtl += 1
            case .leftToRight: ltr += 1
            case nil: continue
            }
        }
        return rtl > ltr
    }

    var hasOppositeAlignedLines: Bool {
        lines.contains(where: \.isOppositeAligned)
    }

    var hasTransliteration: Bool {
        lines.contains { line in
            if let t = line.transliteration, !t.isEmpty { return true }
            return line.backgroundVocals.contains { ($0.transliteration ?? "").isEmpty == false }
        }
    }

    var songWriters: [String]
    var providerCode: String?
    /// Display name for the credits footer. Nil keeps the old behaviour (Spicy Lyrics when `providerCode` is set).
    var providerName: String? = nil
    var uploaderName: String? = nil
    var uploaderUrl: String? = nil
    var makerName: String? = nil
    var makerUrl: String? = nil
    /// False for unsynced plain-text lyrics (Genius, SpicyLyrics Static, LRCLIB plainLyrics, etc.).
    var isTimeSynced: Bool = true

    init(
        lines: [KaraokeLineDto],
        songWriters: [String],
        providerCode: String?,
        providerName: String? = nil,
        uploaderName: String? = nil,
        uploaderUrl: String? = nil,
        makerName: String? = nil,
        makerUrl: String? = nil,
        isTimeSynced: Bool = true
    ) {
        self.lines = lines
        self.songWriters = songWriters
        self.providerCode = providerCode
        self.providerName = providerName
        self.uploaderName = uploaderName
        self.uploaderUrl = uploaderUrl
        self.makerName = makerName
        self.makerUrl = makerUrl
        self.isTimeSynced = isTimeSynced
    }

    private enum CodingKeys: String, CodingKey {
        case lines
        case songWriters
        case providerCode
        case providerName
        case uploaderName
        case uploaderUrl
        case makerName
        case makerUrl
        case isTimeSynced
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        lines = try container.decode([KaraokeLineDto].self, forKey: .lines)
        songWriters = try container.decode([String].self, forKey: .songWriters)
        providerCode = try container.decodeIfPresent(String.self, forKey: .providerCode)
        providerName = try container.decodeIfPresent(String.self, forKey: .providerName)
        uploaderName = try container.decodeIfPresent(String.self, forKey: .uploaderName)
        uploaderUrl = try container.decodeIfPresent(String.self, forKey: .uploaderUrl)
        makerName = try container.decodeIfPresent(String.self, forKey: .makerName)
        makerUrl = try container.decodeIfPresent(String.self, forKey: .makerUrl)
        isTimeSynced = try container.decodeIfPresent(Bool.self, forKey: .isTimeSynced) ?? true
    }

    /// Converts Spotify's native `/color-lyrics/v2` payload fields into custom-lyrics-view data
    /// when external providers fail to find a track (e.g. regional or classic catalog tracks).
    /// Rejects restricted/empty payloads so monthly-limit prompts or empty stubs never open the view.
    static func fromNativeSpotifyLines(
        _ rawLines: [(content: String, offsetMs: Int)],
        timeSynchronized: Bool,
        isRestricted: Bool,
        providedBy: String
    ) -> KaraokeLyricsDto? {
        guard !isRestricted, !rawLines.isEmpty else { return nil }

        let trimmedProvider = providedBy.trimmingCharacters(in: .whitespacesAndNewlines)
        let providerName = trimmedProvider.isEmpty ? "Spotify" : trimmedProvider

        if timeSynchronized {
            let sorted = rawLines
                .map { (text: $0.content.trimmingCharacters(in: .whitespacesAndNewlines), startMs: max(0, $0.offsetMs)) }
                .sorted { $0.startMs < $1.startMs }

            var lines: [KaraokeLineDto] = []
            lines.reserveCapacity(sorted.count)
            for (index, entry) in sorted.enumerated() {
                guard !entry.text.isEmpty else { continue }
                let words = entry.text.split(whereSeparator: { $0.isWhitespace })
                guard !words.isEmpty else { continue }

                let nextStartMs = sorted[(index + 1)...].first { $0.startMs > entry.startMs }?.startMs
                lines.append(KaraokeLineDto(
                    syllables: words.map {
                        KaraokeSyllableDto(text: String($0), startMs: entry.startMs, endMs: entry.startMs, isPartOfWord: false)
                    },
                    startMs: entry.startMs,
                    endMs: nextStartMs ?? (entry.startMs + 4000),
                    isLineSyncedOnly: true
                ))
            }

            guard !lines.isEmpty else { return nil }
            return KaraokeLyricsDto(
                lines: lines,
                songWriters: [],
                providerCode: nil,
                providerName: providerName,
                isTimeSynced: true
            )
        } else {
            var lines: [KaraokeLineDto] = []
            lines.reserveCapacity(rawLines.count)
            for entry in rawLines {
                let text = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let words = text.split(whereSeparator: { $0.isWhitespace })
                guard !words.isEmpty else { continue }

                lines.append(KaraokeLineDto(
                    syllables: words.map {
                        KaraokeSyllableDto(text: String($0), startMs: 0, endMs: 0, isPartOfWord: false)
                    },
                    startMs: 0,
                    endMs: 0,
                    isLineSyncedOnly: true
                ))
            }

            guard !lines.isEmpty else { return nil }
            return KaraokeLyricsDto(
                lines: lines,
                songWriters: [],
                providerCode: nil,
                providerName: providerName,
                isTimeSynced: false
            )
        }
    }
}
