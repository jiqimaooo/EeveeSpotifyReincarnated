import Foundation

class SpicyLyricsRepository: LyricsRepository {

    static let shared = SpicyLyricsRepository()
    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest  = 15
        config.timeoutIntervalForResource = 15
        config.allowsExpensiveNetworkAccess   = true
        config.allowsConstrainedNetworkAccess = true
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    private let session: URLSession

    private static let apiUrl = "https://api.spicylyrics.org/v1/lyrics/"

    // MARK: - Network

    // 503 means the lyrics are still being generated.
    private static let queuedRetryDelays: [TimeInterval] = {
        (0 ..< 5).map { attempt in min(10.0, 2.0 * pow(1.5, Double(attempt))) }
    }()

    private func performQuery(trackId: String, apiKey: String) throws -> (Data, Int) {
        for (attempt, delay) in ([0.0] + SpicyLyricsRepository.queuedRetryDelays).enumerated() {
            if delay > 0 {
                eeveeLog("[EeveeSpotify][SpicyLyrics] %@ queued (503), retrying in %.1fs (attempt %d)", trackId, delay, attempt + 1)
                Thread.sleep(forTimeInterval: delay)
            }
            let (data, httpStatus) = try performRequest(trackId: trackId, apiKey: apiKey)
            if httpStatus != 503 { return (data, httpStatus) }
        }
        eeveeLog("[EeveeSpotify][SpicyLyrics] %@ still queued after all retries", trackId)
        throw LyricsError.noSuchSong
    }

    private func performRequest(trackId: String, apiKey: String) throws -> (Data, Int) {
        guard let url = URL(string: SpicyLyricsRepository.apiUrl + trackId) else {
            throw LyricsError.decodingError
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("EeveeSpotify", forHTTPHeaderField: "User-Agent")

        let semaphore = DispatchSemaphore(value: 0)
        var responseData: Data?
        var responseStatus = 0
        var responseError: Error?

        let task = session.dataTask(with: request) { data, response, error in
            responseData = data
            responseStatus = (response as? HTTPURLResponse)?.statusCode ?? 0
            responseError = error
            semaphore.signal()
        }
        try LyricsDownloadHTTP.start(task)

        try LyricsDownloadHTTP.wait(semaphore, task: task, accepting: [401, 403, 404])

        if let error = responseError {
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ network error: %@", trackId, String(describing: error))
            throw error
        }
        guard let data = responseData else {
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ returned no data", trackId)
            throw LyricsError.decodingError
        }
        return (data, responseStatus)
    }

    // MARK: - Parse

    private func parseLyricsData(
        _ data: Data,
        httpStatus: Int,
        trackId: String,
        query: LyricsSearchQuery,
        options: LyricsOptions,
        start: CFAbsoluteTime,
        uncensorCache: LyricsUncensorFill.CandidateCache?
    ) throws -> LyricsDto {
        switch httpStatus {
        case 200:
            break
        case 401, 403:
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ key rejected (HTTP %d)", trackId, httpStatus)
            throw LyricsError.invalidSpicyKey
        case 404:
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@: HTTP 404, no lyrics (%.0f ms)", trackId, (CFAbsoluteTimeGetCurrent() - start) * 1000)
            throw LyricsError.noSuchSong
        default:
            let rawBody = String(data: data, encoding: .utf8).map { String($0.prefix(200)) } ?? "<non-utf8 \(data.count) bytes>"
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ unexpected HTTP %d: %@", trackId, httpStatus, rawBody)
            throw LyricsError.noSuchSong
        }

        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ invalid JSON", trackId)
            throw LyricsError.decodingError
        }

        let root = SpicyLyricsJSON((json as? [String: Any])?["Body"] ?? json)

        guard let type = root["Type"]?.stringValue else {
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ missing Type", trackId)
            throw LyricsError.decodingError
        }

        let dto: LyricsDto
        switch type {
        case "Syllable": dto = parseSyllableLyrics(root, trackId: trackId, query: query, options: options, uncensorCache: uncensorCache)
        case "Line":     dto = parseLineLyrics(root, trackId: trackId, query: query, options: options, uncensorCache: uncensorCache)
        case "Static":   dto = parseStaticLyrics(root)
        default:
            eeveeLog("[EeveeSpotify][SpicyLyrics] %@ unknown type '%@'", trackId, type)
            throw LyricsError.decodingError
        }
        eeveeLog("[EeveeSpotify][SpicyLyrics] %@: HTTP %d, %@, %d lines (%.0f ms)",
                 trackId, httpStatus, type, dto.lines.count, (CFAbsoluteTimeGetCurrent() - start) * 1000)
        return dto
    }

    private static func safeMs(fromSeconds seconds: Double?) -> Int? {
        guard let seconds, seconds.isFinite else { return nil }
        let ms = seconds * 1000.0
        guard ms.isFinite else { return nil }
        return Int(max(0.0, min(ms, Double(Int32.max))))
    }

    // MARK: Syllable lyrics

    private func parseSyllableLyrics(
        _ root: SpicyLyricsJSON,
        trackId: String,
        query: LyricsSearchQuery,
        options: LyricsOptions,
        uncensorCache: LyricsUncensorFill.CandidateCache?
    ) -> LyricsDto {
        guard let content = root["Content"]?.arrayValue else { return emptyDto() }

        var lines        = [LyricsLineDto]()
        var karaokeLines = [KaraokeLineDto]()
        var hasRomanized = root["HasTransliterations"]?.boolValue ?? false

        for entry in content {
            guard entry["Type"]?.stringValue == "Vocal",
                  let lead = entry["Lead"] else { continue }

            let lineText: String
            var karaokeSyllables = [KaraokeSyllableDto]()
            let isOppositeAligned = entry["OppositeAligned"]?.boolValue ?? false

            if let syllables = lead["Syllables"]?.arrayValue, !syllables.isEmpty {
                karaokeSyllables = SpicyLyricsRepository.syllables(syllables)
                lineText = karaokeSyllables.plainText
                if karaokeSyllables.contains(where: { ($0.transliteration ?? "").isEmpty == false }) {
                    hasRomanized = true
                }
            } else if let text = lead["Text"]?.stringValue {
                lineText = text
            } else {
                continue
            }

            let leadTransliteration = SpicyLyricsRepository.normalizedOptionalText(
                lead["TransliteratedText"]?.stringValue ?? karaokeSyllables.transliteratedPlainText
            )
            if leadTransliteration != nil { hasRomanized = true }

            let lineStartMs = SpicyLyricsRepository.safeMs(fromSeconds: lead["StartTime"]?.doubleValue) ?? 0
            let lineEndMs   = SpicyLyricsRepository.safeMs(fromSeconds: lead["EndTime"]?.doubleValue)
                ?? karaokeSyllables.last?.endMs
                ?? lineStartMs
            let bgVocals = SpicyLyricsRepository.parseBackgroundVocals(entry["Background"], fallbackStartMs: lineStartMs)
            if bgVocals.contains(where: { ($0.transliteration ?? "").isEmpty == false }) {
                hasRomanized = true
            }

            lines.append(LyricsLineDto(content: lineText.lyricsNoteIfEmpty, offsetMs: lineStartMs))

            if !karaokeSyllables.isEmpty {
                karaokeLines.append(KaraokeLineDto(
                    syllables: karaokeSyllables,
                    startMs: lineStartMs,
                    endMs: max(lineEndMs, lineStartMs),
                    isOppositeAligned: isOppositeAligned,
                    backgroundVocals: bgVocals,
                    transliteration: leadTransliteration,
                    translation: SpicyLyricsRepository.normalizedOptionalText(lead["TranslatedText"]?.stringValue),
                    isLineSyncedOnly: false
                ))
            }
        }

        let romanization: LyricsRomanizationStatus = hasRomanized
            ? .romanized
            : (lines.map(\.content).canBeRomanized ? .canBeRomanized : .original)

        if !karaokeLines.isEmpty {
            let songWriters = root["SongWriters"]?.arrayValue?.compactMap { $0.stringValue } ?? []
            let attribution = root["UploadAttribution"]

            let filledKaraokeLines = LyricsUncensorFill.fillKaraoke(
                lines: karaokeLines,
                query: query,
                options: options,
                cache: uncensorCache
            )
            let normalizedKaraokeLines = SpicyLyricsRepository.normalizeMonotonicTiming(filledKaraokeLines)

            let karaoke = KaraokeLyricsDto(
                lines: normalizedKaraokeLines,
                songWriters: songWriters,
                providerCode: root["source"]?.stringValue,
                uploaderName: attribution?["Uploader"]?["username"]?.stringValue,
                uploaderUrl: attribution?["Uploader"]?["url"]?.stringValue,
                makerName: attribution?["Maker"]?["username"]?.stringValue,
                makerUrl: attribution?["Maker"]?["url"]?.stringValue
            )
            // A download saves the custom view's lyrics with its text; playback hands them to the view.
            if LyricsDownloadHTTP.isDownloading {
                LyricsDownloadHTTP.downloadedKaraoke = karaoke
            } else {
                KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: karaoke)
            }
        }

        return LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: romanization,
            providerCredit: SpicyLyricsRepository.providerCredit(root)
        )
    }

    // Keep per-line and per-background-vocal syllables strictly monotonic without
    // clamping across consecutive lines (which could collapse overlapping phrases to 0ms).
    private static func normalizeMonotonicTiming(_ lines: [KaraokeLineDto]) -> [KaraokeLineDto] {
        var result = lines.sorted { lhs, rhs in
            if lhs.startMs != rhs.startMs { return lhs.startMs < rhs.startMs }
            return lhs.endMs < rhs.endMs
        }
        for lineIndex in result.indices {
            var cursor = Int.min

            for syllableIndex in result[lineIndex].syllables.indices {
                var syllable = result[lineIndex].syllables[syllableIndex]
                if syllable.startMs < cursor {
                    syllable.startMs = cursor
                }
                if syllable.endMs < syllable.startMs {
                    syllable.endMs = syllable.startMs
                }
                cursor = syllable.endMs
                result[lineIndex].syllables[syllableIndex] = syllable
            }

            if let first = result[lineIndex].syllables.first {
                result[lineIndex].startMs = min(result[lineIndex].startMs, first.startMs)
            }
            if let last = result[lineIndex].syllables.last {
                result[lineIndex].endMs = max(result[lineIndex].endMs, last.endMs)
            }

            for bgIndex in result[lineIndex].backgroundVocals.indices {
                var bgCursor = Int.min
                for sylIndex in result[lineIndex].backgroundVocals[bgIndex].syllables.indices {
                    var syl = result[lineIndex].backgroundVocals[bgIndex].syllables[sylIndex]
                    if syl.startMs < bgCursor { syl.startMs = bgCursor }
                    if syl.endMs < syl.startMs { syl.endMs = syl.startMs }
                    bgCursor = syl.endMs
                    result[lineIndex].backgroundVocals[bgIndex].syllables[sylIndex] = syl
                }
                if let last = result[lineIndex].backgroundVocals[bgIndex].syllables.last {
                    result[lineIndex].backgroundVocals[bgIndex].endMs = max(
                        result[lineIndex].backgroundVocals[bgIndex].endMs,
                        last.endMs
                    )
                }
            }
        }
        return result
    }

    // MARK: Line lyrics

    private func parseLineLyrics(
        _ root: SpicyLyricsJSON,
        trackId: String,
        query: LyricsSearchQuery,
        options: LyricsOptions,
        uncensorCache: LyricsUncensorFill.CandidateCache?
    ) -> LyricsDto {
        guard let content = root["Content"]?.arrayValue else { return emptyDto() }

        var lines        = [LyricsLineDto]()
        var karaokeLines = [KaraokeLineDto]()
        var hasExplicitEndTime = [Bool]()
        let hasRomanized = root["HasTransliterations"]?.boolValue ?? false

        for entry in content {
            guard entry["Type"]?.stringValue == "Vocal" else { continue }
            let text      = SpicyLyricsRepository.leadText(entry)
            let startTime = entry["Lead"]?["StartTime"]?.doubleValue ?? entry["StartTime"]?.doubleValue
            let endTime   = entry["Lead"]?["EndTime"]?.doubleValue ?? entry["EndTime"]?.doubleValue
            let startMs   = SpicyLyricsRepository.safeMs(fromSeconds: startTime)
            lines.append(LyricsLineDto(content: text.lyricsNoteIfEmpty, offsetMs: startMs))

            // Line-synced songs still get the custom lyrics view: every word lights up with its line.
            guard let lineStartMs = startMs, !text.isEmpty else { continue }
            let words = text.split(separator: " ", omittingEmptySubsequences: true)
            guard !words.isEmpty else { continue }

            let isOppositeAligned = entry["OppositeAligned"]?.boolValue ?? false
            let explicitEndMs = SpicyLyricsRepository.safeMs(fromSeconds: endTime)
            let lineEndMs = max(explicitEndMs ?? lineStartMs, lineStartMs)
            let lineTransliteration = SpicyLyricsRepository.normalizedOptionalText(
                entry["Lead"]?["TransliteratedText"]?.stringValue ?? entry["TransliteratedText"]?.stringValue
            )
            let lineTranslation = SpicyLyricsRepository.normalizedOptionalText(
                entry["Lead"]?["TranslatedText"]?.stringValue ?? entry["TranslatedText"]?.stringValue
            )
            let bgVocals = SpicyLyricsRepository.parseBackgroundVocals(entry["Background"], fallbackStartMs: lineStartMs)

            karaokeLines.append(KaraokeLineDto(
                syllables: words.map {
                    KaraokeSyllableDto(text: String($0), startMs: lineStartMs, endMs: lineStartMs, isPartOfWord: false)
                },
                startMs: lineStartMs,
                endMs: lineEndMs,
                isOppositeAligned: isOppositeAligned,
                backgroundVocals: bgVocals,
                transliteration: lineTransliteration,
                translation: lineTranslation,
                isLineSyncedOnly: true
            ))
            hasExplicitEndTime.append(explicitEndMs != nil && (explicitEndMs ?? lineStartMs) > lineStartMs)
        }

        // Derive realistic endMs when API line entries omit EndTime (matching LineSynced fallback).
        for idx in karaokeLines.indices where !hasExplicitEndTime[idx] {
            let derivedEnd: Int
            if idx + 1 < karaokeLines.count {
                derivedEnd = max(karaokeLines[idx].startMs, karaokeLines[idx + 1].startMs)
            } else {
                derivedEnd = karaokeLines[idx].startMs + 4000
            }
            karaokeLines[idx].endMs = derivedEnd
        }

        let romanization: LyricsRomanizationStatus = hasRomanized
            ? .romanized
            : (lines.map(\.content).canBeRomanized ? .canBeRomanized : .original)

        if !karaokeLines.isEmpty {
            let attribution = root["UploadAttribution"]
            let filledKaraokeLines = LyricsUncensorFill.fillKaraoke(
                lines: karaokeLines,
                query: query,
                options: options,
                cache: uncensorCache
            )

            let karaoke = KaraokeLyricsDto(
                lines: SpicyLyricsRepository.normalizeMonotonicTiming(filledKaraokeLines),
                songWriters: root["SongWriters"]?.arrayValue?.compactMap { $0.stringValue } ?? [],
                providerCode: root["source"]?.stringValue,
                uploaderName: attribution?["Uploader"]?["username"]?.stringValue,
                uploaderUrl: attribution?["Uploader"]?["url"]?.stringValue,
                makerName: attribution?["Maker"]?["username"]?.stringValue,
                makerUrl: attribution?["Maker"]?["url"]?.stringValue
            )
            // A download saves the custom view's lyrics with its text; playback hands them to the view.
            if LyricsDownloadHTTP.isDownloading {
                LyricsDownloadHTTP.downloadedKaraoke = karaoke
            } else {
                KaraokeLyricsStore.shared.set(trackId: trackId, lyrics: karaoke)
            }
        }

        return LyricsDto(
            lines: lines,
            timeSynced: true,
            romanization: romanization,
            providerCredit: SpicyLyricsRepository.providerCredit(root)
        )
    }

    // MARK: Static lyrics

    private func parseStaticLyrics(_ root: SpicyLyricsJSON) -> LyricsDto {
        let texts: [String]
        if let rawLines = root["Lines"]?.arrayValue {
            texts = rawLines.compactMap { $0["Text"]?.stringValue }
        } else {
            texts = (root["Content"]?.arrayValue ?? [])
                .filter { $0["Type"]?.stringValue == "Vocal" }
                .map { SpicyLyricsRepository.leadText($0) }
        }
        let lines = texts.map { LyricsLineDto(content: $0.lyricsNoteIfEmpty, offsetMs: nil) }
        let romanization: LyricsRomanizationStatus = lines.map(\.content).canBeRomanized
            ? .canBeRomanized : .original
        return LyricsDto(
            lines: lines,
            timeSynced: false,
            romanization: romanization,
            providerCredit: SpicyLyricsRepository.providerCredit(root)
        )
    }

    private static func leadText(_ entry: SpicyLyricsJSON) -> String {
        if let text = entry["Lead"]?["Text"]?.stringValue ?? entry["Text"]?.stringValue {
            return text
        }
        return syllables(entry["Lead"]?["Syllables"]?.arrayValue ?? []).plainText
    }

    private static func syllables(_ raw: [SpicyLyricsJSON]) -> [KaraokeSyllableDto] {
        raw.compactMap { syllable -> KaraokeSyllableDto? in
            guard let text = syllable["Text"]?.stringValue else { return nil }
            let startMs = safeMs(fromSeconds: syllable["StartTime"]?.doubleValue) ?? 0
            return KaraokeSyllableDto(
                text: text,
                startMs: startMs,
                endMs: safeMs(fromSeconds: syllable["EndTime"]?.doubleValue) ?? startMs,
                isPartOfWord: syllable["IsPartOfWord"]?.boolValue ?? false,
                transliteration: normalizedOptionalText(syllable["TransliteratedText"]?.stringValue)
            )
        }
    }

    private static func parseBackgroundVocals(
        _ rawBackground: SpicyLyricsJSON?,
        fallbackStartMs: Int
    ) -> [KaraokeBackgroundVocalDto] {
        guard let rawBackground else { return [] }
        let items: [SpicyLyricsJSON]
        if let array = rawBackground.arrayValue {
            items = array
        } else {
            items = [rawBackground]
        }

        var parsed: [KaraokeBackgroundVocalDto] = []
        for item in items {
            let startMs = safeMs(fromSeconds: item["StartTime"]?.doubleValue) ?? fallbackStartMs
            let rawEndMs = safeMs(fromSeconds: item["EndTime"]?.doubleValue)
            if let rawSyllables = item["Syllables"]?.arrayValue, !rawSyllables.isEmpty {
                let syls = syllables(rawSyllables)
                guard !syls.isEmpty else { continue }
                let endMs = max(rawEndMs ?? syls.last?.endMs ?? startMs, startMs)
                let translit = normalizedOptionalText(
                    item["TransliteratedText"]?.stringValue ?? syls.transliteratedPlainText
                )
                parsed.append(KaraokeBackgroundVocalDto(
                    syllables: syls,
                    startMs: syls.first?.startMs ?? startMs,
                    endMs: endMs,
                    transliteration: translit,
                    translation: normalizedOptionalText(item["TranslatedText"]?.stringValue),
                    isLineSyncedOnly: false
                ))
            } else if let text = normalizedOptionalText(item["Text"]?.stringValue) {
                let words = text.split(separator: " ", omittingEmptySubsequences: true)
                guard !words.isEmpty else { continue }
                let endMs = max(rawEndMs ?? startMs, startMs)
                parsed.append(KaraokeBackgroundVocalDto(
                    syllables: words.map {
                        KaraokeSyllableDto(text: String($0), startMs: startMs, endMs: startMs, isPartOfWord: false)
                    },
                    startMs: startMs,
                    endMs: endMs,
                    transliteration: normalizedOptionalText(item["TransliteratedText"]?.stringValue),
                    translation: normalizedOptionalText(item["TranslatedText"]?.stringValue),
                    isLineSyncedOnly: true
                ))
            }
        }
        return parsed
    }

    private static func normalizedOptionalText(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private func emptyDto() -> LyricsDto {
        LyricsDto(lines: [], timeSynced: false, romanization: .original)
    }

    // MARK: Attribution

    static let providerName = "Spicy Lyrics"

    private static func providerCredit(_ root: SpicyLyricsJSON) -> String? {
        guard let code = root["source"]?.stringValue, !code.isEmpty else { return nil }
        var parts = [providerName]
        if code == "spicy_lyrics" {
            let attribution = root["UploadAttribution"]
            if let maker = attribution?["Maker"]?["username"]?.stringValue, !maker.isEmpty {
                parts.append("\("lyrics_made_by".localized) \(maker)")
            }
            if let uploader = attribution?["Uploader"]?["username"]?.stringValue, !uploader.isEmpty {
                parts.append("\("lyrics_uploaded_by".localized) \(uploader)")
            }
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - LyricsRepository

    func getLyrics(_ query: LyricsSearchQuery, options: LyricsOptions) throws -> LyricsDto {
        let trackId = query.spotifyTrackId
        guard trackId.range(of: "^[A-Za-z0-9]{22}$", options: .regularExpression) != nil else {
            eeveeLog("[EeveeSpotify][SpicyLyrics] Not a Spotify track id: '%@'", trackId)
            throw LyricsError.noSuchSong
        }

        let start = CFAbsoluteTimeGetCurrent()
        let apiKey = UserDefaults.effectiveSpicyLyricsApiKey
        let (data, httpStatus) = try performQuery(trackId: trackId, apiKey: apiKey)
        let uncensorCache = LyricsUncensorFill.CandidateCache()
        var dto = try parseLyricsData(
            data,
            httpStatus: httpStatus,
            trackId: trackId,
            query: query,
            options: options,
            start: start,
            uncensorCache: uncensorCache
        )

        let filledContents = LyricsUncensorFill.fill(
            lines: dto.lines.map(\.content),
            query: query,
            options: options,
            cache: uncensorCache
        )
        for (index, content) in filledContents.enumerated() where index < dto.lines.count {
            dto.lines[index].content = content
        }
        return dto
    }
}
