import Foundation

extension KaraokeLyricsDto {
    /// Builds custom-lyrics-view data from any source that only has line-level timing
    /// (LRCLIB, PetitLyrics, ...). Every word of a line lights up together
    /// when the line starts, the same way SpicyLyrics' line-synced songs already behave.
    ///
    /// Word-synced sources should build a `KaraokeLyricsDto` with real syllable timing
    /// themselves and publish it to `KaraokeLyricsStore`, like `SpicyLyricsRepository` does.
    static func lineSynced(from dto: LyricsDto, providerName: String?) -> KaraokeLyricsDto? {
        guard dto.timeSynced else { return nil }

        let canRomanize = dto.romanization == .canBeRomanized
        let japanese = canRomanize && LyricsRomanization.prefersJapaneseReadings(dto.lines.lazy.map(\.content))
        let timed = dto.lines
            .compactMap { line -> (text: String, startMs: Int)? in
                guard let offset = line.offsetMs else { return nil }
                return (line.content.trimmingCharacters(in: .whitespacesAndNewlines), offset)
            }
            .sorted { $0.startMs < $1.startMs }

        var lines = [KaraokeLineDto]()
        for (index, entry) in timed.enumerated() {
            // Some sources end the song with an empty line that only marks when the last lyric stops.
            guard !entry.text.isEmpty else { continue }

            let words = entry.text.split(whereSeparator: { $0.isWhitespace })
            guard !words.isEmpty else { continue }

            let translit: String?
            if canRomanize {
                let candidate = LyricsRomanization.romanizeLine(entry.text, japanese: japanese)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                translit = (!candidate.isEmpty && candidate.caseInsensitiveCompare(entry.text) != .orderedSame)
                    ? candidate
                    : nil
            } else {
                translit = nil
            }

            let nextStartMs = timed[(index + 1)...].first { $0.startMs > entry.startMs }?.startMs
            lines.append(KaraokeLineDto(
                syllables: words.map {
                    KaraokeSyllableDto(text: String($0), startMs: entry.startMs, endMs: entry.startMs, isPartOfWord: false)
                },
                startMs: entry.startMs,
                endMs: nextStartMs ?? entry.startMs + 4000,
                transliteration: translit,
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
    }

    /// Builds custom-lyrics-view data for unsynced / static plain-text lyrics
    /// (SpicyLyrics `Static`, Genius, LRCLIB plainLyrics, etc.) so they render in
    /// the same Apple Music fluid-artwork view using a clean scrollable reading mode.
    static func staticText(from dto: LyricsDto, providerName: String?) -> KaraokeLyricsDto? {
        guard !dto.lines.isEmpty else { return nil }

        let canRomanize = dto.romanization == .canBeRomanized
        let japanese = canRomanize && LyricsRomanization.prefersJapaneseReadings(dto.lines.lazy.map(\.content))

        var lines = [KaraokeLineDto]()
        lines.reserveCapacity(dto.lines.count)
        for entry in dto.lines {
            let trimmed = entry.content.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            let words = trimmed.split(whereSeparator: { $0.isWhitespace })
            guard !words.isEmpty else { continue }

            let translit: String?
            if canRomanize {
                let candidate = LyricsRomanization.romanizeLine(trimmed, japanese: japanese)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                translit = (!candidate.isEmpty && candidate.caseInsensitiveCompare(trimmed) != .orderedSame)
                    ? candidate
                    : nil
            } else {
                translit = nil
            }

            lines.append(KaraokeLineDto(
                syllables: words.map {
                    KaraokeSyllableDto(text: String($0), startMs: 0, endMs: 0, isPartOfWord: false)
                },
                startMs: 0,
                endMs: 0,
                transliteration: translit,
                isLineSyncedOnly: true
            ))
        }

        guard !lines.isEmpty else { return nil }
        return KaraokeLyricsDto(
            lines: lines,
            songWriters: [],
            providerCode: nil,
            providerName: dto.providerCredit ?? providerName,
            isTimeSynced: false
        )
    }

    /// Unified factory: prefers time-synced line conversion when timing exists and
    /// gracefully falls back to static reading mode for unsynced plain-text lyrics.
    static func customViewLyrics(from dto: LyricsDto, providerName: String?) -> KaraokeLyricsDto? {
        if dto.timeSynced, let synced = lineSynced(from: dto, providerName: providerName) {
            return synced
        }
        return staticText(from: dto, providerName: providerName)
    }

    /// Builds static reading-mode data from a previously saved offline protobuf `Lyrics`
    /// entry that was persisted before static lyrics were stored in `entry.karaoke`.
    static func fromSavedSpotifyLyrics(_ lyrics: Lyrics, providerName: String?) -> KaraokeLyricsDto? {
        guard lyrics.hasData, !lyrics.data.lines.isEmpty else { return nil }
        let lineDtos = lyrics.data.lines.map { line in
            LyricsLineDto(
                content: line.content,
                offsetMs: lyrics.data.timeSynchronized ? Int(line.offsetMs) : nil
            )
        }
        let dto = LyricsDto(
            lines: lineDtos,
            timeSynced: lyrics.data.timeSynchronized,
            romanization: .original,
            translation: nil,
            providerCredit: providerName
        )
        return customViewLyrics(from: dto, providerName: providerName)
    }

    /// Converts a live Spotify native `Lyrics` protobuf response into custom-lyrics-view data
    /// when the selected replacement provider has no lyrics for the track.
    static func fromNativeSpotifyLyrics(_ lyrics: Lyrics) -> KaraokeLyricsDto? {
        guard lyrics.hasData else { return nil }
        let rawLines = lyrics.data.lines.map { (content: $0.content, offsetMs: Int($0.offsetMs)) }
        return fromNativeSpotifyLines(
            rawLines,
            timeSynchronized: lyrics.data.timeSynchronized,
            isRestricted: lyrics.data.restriction == .monthlyLimitReached,
            providedBy: lyrics.data.providedBy
        )
    }
}
