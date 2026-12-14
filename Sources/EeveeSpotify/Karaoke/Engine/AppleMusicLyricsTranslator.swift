import Foundation
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// One timestamped bilingual pair extracted from a human-translated source
/// (e.g., AMLL-TTML-DB or NetEase Cloud Music `lrc` + `tlyric`).
struct BilingualLyricPair: Equatable {
    let startMs: Int
    let originalText: String
    let translatedText: String
}

/// Cached per-track translation mapping keyed by line index in `KaraokeLyricsDto.lines`.
struct KaraokeTranslationPayload: Codable, Equatable {
    let trackId: String
    let lyricsFingerprint: String
    let targetLanguage: String
    let sourceName: String
    let lineTranslations: [Int: String]
    let cachedAt: TimeInterval
}

enum KaraokeTranslationStatus: Equatable {
    case idle
    case loading
    case available(KaraokeTranslationPayload)
    case sameLanguage
    case unavailable
}

// MARK: - Language & Text Normalization Helpers

enum AppleMusicTranslationLanguagePolicy {
    enum TargetLocaleKind: Equatable {
        case simplifiedChinese
        case traditionalChinese
        case other(String)

        var code: String {
            switch self {
            case .simplifiedChinese: return "zh-Hans"
            case .traditionalChinese: return "zh-Hant"
            case .other(let id): return id
            }
        }

        var isChinese: Bool {
            switch self {
            case .simplifiedChinese, .traditionalChinese: return true
            case .other: return false
            }
        }
    }

    static func preferredTargetLanguage(preferredLanguages: [String] = Locale.preferredLanguages) -> TargetLocaleKind {
        guard let first = preferredLanguages.first?.lowercased(), !first.isEmpty else {
            return .simplifiedChinese
        }
        if first.hasPrefix("zh") {
            // Explicit script subtag always takes precedence over region (e.g. zh-Hans-HK / zh-Hans-TW is Simplified).
            if first.contains("hans") {
                return .simplifiedChinese
            }
            if first.contains("hant") || first.contains("-tw") || first.contains("-hk") || first.contains("-mo") {
                return .traditionalChinese
            }
            return .simplifiedChinese
        }
        let primary = first.split(separator: "-").first.map(String.init) ?? first
        return .other(primary)
    }

    /// Returns true if the lyrics are clearly already written in the user's preferred language
    /// so we avoid pointless requests (e.g., Chinese lyrics on a Chinese system).
    static func isAlreadyInTargetLanguage(
        lines: [KaraokeLineDto],
        target: TargetLocaleKind
    ) -> Bool {
        let sampleTexts = lines
            .map { $0.plainText.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "\u{266A}" }
            .prefix(18)

        let combined = sampleTexts.joined(separator: " ")
        guard !combined.isEmpty else { return true }

        // Fast script heuristic for Chinese vs Japanese/Korean/Latin.
        var hanCount = 0
        var kanaCount = 0
        var hangulCount = 0
        var letterCount = 0
        for scalar in combined.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v) || (0x3400...0x4DBF).contains(v) {
                hanCount += 1
                letterCount += 1
            } else if (0x3040...0x30FF).contains(v) {
                kanaCount += 1
                letterCount += 1
            } else if (0xAC00...0xD7AF).contains(v) {
                hangulCount += 1
                letterCount += 1
            } else if CharacterSet.letters.contains(scalar) {
                letterCount += 1
            }
        }

        if target.isChinese {
            // Japanese mixes Kanji with Kana; only treat as Chinese when Kana is absent/tiny
            // and Han characters make up a meaningful share of the lyrics.
            if kanaCount > 0 && Double(kanaCount) / Double(max(1, letterCount)) >= 0.06 {
                return false
            }
            if hangulCount > 0 && Double(hangulCount) / Double(max(1, letterCount)) >= 0.08 {
                return false
            }
            if letterCount > 0 && Double(hanCount) / Double(letterCount) >= 0.30 {
                return true
            }
            return false
        }

        #if canImport(NaturalLanguage)
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(combined)
        if let dominant = recognizer.dominantLanguage {
            let dominantPrefix = dominant.rawValue.lowercased().split(separator: "-").first.map(String.init) ?? ""
            if dominantPrefix == target.code.lowercased() {
                return true
            }
        }
        #endif
        return false
    }

    static func convertChineseScriptIfNeeded(_ text: String, target: TargetLocaleKind) -> String {
        switch target {
        case .traditionalChinese:
            let mutable = NSMutableString(string: text)
            CFStringTransform(mutable, nil, "Hans-Hant" as CFString, false)
            return mutable as String
        case .simplifiedChinese:
            let mutable = NSMutableString(string: text)
            CFStringTransform(mutable, nil, "Hant-Hans" as CFString, false)
            return mutable as String
        case .other:
            return text
        }
    }

    static func lyricsFingerprint(for lines: [KaraokeLineDto]) -> String {
        // Stable deterministic FNV-1a 64-bit hash over normalized line texts and count.
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        let summary = "\(lines.count)|" + lines.prefix(40).map { $0.plainText }.joined(separator: "\n")
        for byte in summary.utf8 {
            hash ^= UInt64(byte)
            hash &*= prime
        }
        return String(format: "v3-%016llx", hash)
    }
}

// MARK: - LRC & TTML Parsers (Host-Testable Pure Swift)

enum AppleMusicBilingualParser {
    private static let creditPrefixes: [String] = [
        // Common Chinese/English lyric metadata header prefixes (ASCII Unicode escapes).
        "\u{4F5C}\u{8BCD}", // lyricist (zuoci)
        "\u{4F5C}\u{66F2}", // composer (zuoqu)
        "\u{7F16}\u{66F2}", // arranger (bianqu)
        "\u{5236}\u{4F5C}", // producer / production (zhizuo / zhizuoren)
        "\u{7FFB}\u{8BD1}", // translator (fanyi)
        "\u{6B4C}\u{8BCD}", // lyrics credit (geci)
        "\u{6DF7}\u{97F3}", // mixing (hunyin / hunyinshi)
        "\u{6BCD}\u{5E26}", // mastering (mudai / mudaigongchengshi)
        "\u{5408}\u{58F0}", // backing vocals (hesheng)
        "\u{548C}\u{58F0}", // harmony / backing vocals (hesheng alt)
        "\u{5F55}\u{97F3}", // recording (luyin / luyinshi / luyinpeng)
        "\u{51FA}\u{54C1}", // executive producer / publisher (chupin / chupinren)
        "\u{76D1}\u{5236}", // supervisor (jianzhi)
        "\u{603B}\u{76D1}", // chief supervisor (zongjian)
        "\u{914D}\u{5531}", // vocal producer (peichang)
        "\u{5409}\u{4ED6}", // guitar (jita)
        "\u{8D1D}\u{65AF}", // bass (beisi)
        "\u{94A2}\u{7434}", // piano (gangqin)
        "\u{5F26}\u{4E50}", // strings (xianyue)
        "\u{952E}\u{76D8}", // keyboard (jianpan)
        "\u{53D1}\u{884C}", // distribution (faxing)
        "\u{7EDF}\u{7B79}", // coordinator (tongchou)
        "\u{4F01}\u{5212}", // planning (qihua)
        "\u{7248}\u{6743}", // copyright (banquan)
        "\u{8BCD}", // short lyricist (ci)
        "\u{66F2}", // short composer (qu)
        "\u{8BD1}", // short translator (yi)
        "by:",
        "ti:",
        "ar:",
        "al:",
        "offset:",
        "op",
        "sp",
        "lyrics",
        "lyricist",
        "composer",
        "producer",
        "arranger",
        "mixed",
        "mastered",
        "recorded",
        "vocals",
    ]

    static func isMetadataCreditLine(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("[by:") || lower.contains("99lrc") {
            return true
        }

        // Check colon-delimited header labels such as "Producer : Name" or CJK role credits.
        if let colonIdx = lower.firstIndex(where: { $0 == ":" || $0 == "\u{FF1A}" }) {
            let label = lower[..<colonIdx].trimmingCharacters(in: .whitespaces)
            let value = lower[lower.index(after: colonIdx)...].trimmingCharacters(in: .whitespaces)
            if !label.isEmpty && !value.isEmpty && label.count <= 16 {
                for prefix in creditPrefixes {
                    let cleanPrefix = prefix.hasSuffix(":") ? String(prefix.dropLast()) : prefix
                    if label == cleanPrefix || label.hasPrefix(cleanPrefix) {
                        // Avoid matching normal lyrics like "Music: it heals me" when the prefix is English prose.
                        let suffixAfterPrefix = label.dropFirst(cleanPrefix.count)
                        if suffixAfterPrefix.isEmpty
                            || suffixAfterPrefix.allSatisfy({ ch in
                                // Allow common CJK role suffixes (person/engineer/studio/team/etc.) or "/" or spaces.
                                ch == "/" || ch == " " || ch == "-" || ch == "&"
                                    || ch == "\u{4EBA}" || ch == "\u{5E08}" || ch == "\u{68DA}" || ch == "\u{5BA4}"
                                    || ch == "\u{8005}" || ch == "\u{5458}" || ch == "\u{7EC4}" || ch == "\u{5DE5}"
                                    || ch == "\u{7A0B}" || ch == "\u{7F16}" || ch == "\u{5199}" || ch == "\u{5236}"
                                    || ch == "\u{4F5C}" || ch == "\u{540E}" || ch == "\u{671F}" || ch == "\u{8BCD}"
                                    || ch == "\u{66F2}" || ch == "\u{4E3B}" || ch == "\u{52A9}" || ch == "\u{7406}"
                            }) {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    struct TimedLrcLine: Equatable {
        let startMs: Int
        let text: String
    }

    /// Parses standard and multi-tag LRC lines (`[mm:ss.xx]` or `[mm:ss.xxx]`).
    static func parseTimedLrc(_ raw: String) -> [TimedLrcLine] {
        guard !raw.isEmpty else { return [] }
        let tagPattern = #"\[(\d{1,3}):(\d{1,2})(?:[\.:](\d{1,3}))?\]"#
        guard let regex = try? NSRegularExpression(pattern: tagPattern) else { return [] }

        var output: [TimedLrcLine] = []
        let rawLines = raw.components(separatedBy: .newlines)
        for rawLine in rawLines {
            let trimmedLine = rawLine.trimmingCharacters(in: .whitespaces)
            guard !trimmedLine.isEmpty else { continue }
            let nsLine = trimmedLine as NSString
            let matches = regex.matches(in: trimmedLine, range: NSRange(location: 0, length: nsLine.length))
            guard !matches.isEmpty else { continue }

            let lastEnd = matches.last!.range.location + matches.last!.range.length
            let text = nsLine.substring(from: lastEnd).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty, !isMetadataCreditLine(text) else { continue }

            for match in matches {
                guard let minutes = Int(nsLine.substring(with: match.range(at: 1))),
                      let seconds = Int(nsLine.substring(with: match.range(at: 2))) else { continue }
                var millis = 0
                if match.range(at: 3).location != NSNotFound {
                    let frac = nsLine.substring(with: match.range(at: 3))
                    if let val = Int(frac) {
                        switch frac.count {
                        case 1: millis = val * 100
                        case 2: millis = val * 10
                        default: millis = min(999, val)
                        }
                    }
                }
                let totalMs = (minutes * 60 + seconds) * 1000 + millis
                output.append(TimedLrcLine(startMs: totalMs, text: text))
            }
        }

        return output.sorted { lhs, rhs in
            lhs.startMs < rhs.startMs
        }
    }

    /// Pairs NetEase `lrc` and `tlyric` entries by timestamp (exact-timestamp matches take priority
    /// so an adjacent metadata or off-by-1ms line can never steal an exact-timestamp lyric's translation).
    static func pairNetEaseLrc(
        originalLrc: String,
        translatedLrc: String,
        timestampToleranceMs: Int = 60
    ) -> [BilingualLyricPair] {
        let orig = parseTimedLrc(originalLrc)
        let trans = parseTimedLrc(translatedLrc)
        guard !orig.isEmpty, !trans.isEmpty else { return [] }

        var matchedTransForOrig = [Int?](repeating: nil, count: orig.count)
        var usedTrans = [Bool](repeating: false, count: trans.count)

        // Pass 1: Lock exact timestamp matches in order first.
        var transByMs: [Int: [Int]] = [:]
        for (idx, line) in trans.enumerated() {
            transByMs[line.startMs, default: []].append(idx)
        }
        var consumedPerMs: [Int: Int] = [:]
        for (oIdx, oLine) in orig.enumerated() {
            guard let candidates = transByMs[oLine.startMs] else { continue }
            let pos = consumedPerMs[oLine.startMs, default: 0]
            if pos < candidates.count {
                let tIdx = candidates[pos]
                matchedTransForOrig[oIdx] = tIdx
                usedTrans[tIdx] = true
                consumedPerMs[oLine.startMs] = pos + 1
            }
        }

        // Pass 2: Match remaining unmatched lines within `timestampToleranceMs`, preferring closest pair
        // and never stealing a translation line that is strictly closer to the following original line.
        var transCursor = 0
        for (oIdx, oLine) in orig.enumerated() {
            guard matchedTransForOrig[oIdx] == nil else {
                if let exactT = matchedTransForOrig[oIdx] {
                    transCursor = max(transCursor, exactT + 1)
                }
                continue
            }
            while transCursor < trans.count && (usedTrans[transCursor] || trans[transCursor].startMs < oLine.startMs - timestampToleranceMs) {
                transCursor += 1
            }

            var bestIndex: Int?
            var bestDiff = Int.max
            var inspected = 0
            var idx = transCursor
            while idx < trans.count && inspected < 6 {
                if !usedTrans[idx] {
                    inspected += 1
                    let diff = abs(trans[idx].startMs - oLine.startMs)
                    if diff <= timestampToleranceMs && diff < bestDiff {
                        // Ensure the next unmatched original line isn't strictly closer to `trans[idx]`.
                        let nextCloser: Bool = {
                            guard oIdx + 1 < orig.count, matchedTransForOrig[oIdx + 1] == nil else { return false }
                            return abs(trans[idx].startMs - orig[oIdx + 1].startMs) < diff
                        }()
                        if !nextCloser {
                            bestDiff = diff
                            bestIndex = idx
                        }
                    }
                    if trans[idx].startMs > oLine.startMs + timestampToleranceMs {
                        break
                    }
                }
                idx += 1
            }

            if let matched = bestIndex {
                matchedTransForOrig[oIdx] = matched
                usedTrans[matched] = true
                transCursor = matched + 1
            }
        }

        var pairs: [BilingualLyricPair] = []
        pairs.reserveCapacity(orig.count)
        for (oIdx, oLine) in orig.enumerated() {
            guard let tIdx = matchedTransForOrig[oIdx] else { continue }
            let tText = trans[tIdx].text
            if !tText.isEmpty && !isTriviallyIdentical(oLine.text, tText) {
                pairs.append(BilingualLyricPair(
                    startMs: oLine.startMs,
                    originalText: oLine.text,
                    translatedText: tText
                ))
            }
        }
        return pairs
    }

    /// Parses AMLL-TTML-DB `.ttml` XML containing `<p begin="...">...<span ttm:role="x-translation">...</span></p>`.
    static func parseAmllTtml(
        _ xmlData: Data,
        preferredTarget: AppleMusicTranslationLanguagePolicy.TargetLocaleKind
    ) -> [BilingualLyricPair] {
        let delegate = AmllTtmlParserDelegate(preferredTarget: preferredTarget)
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        guard parser.parse() else { return [] }
        return delegate.pairs
    }

    static func parseTtmlTimestampMs(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.hasSuffix("s"), let secs = Double(trimmed.dropLast()) {
            return max(0, Int(round(secs * 1000.0)))
        }
        let parts = trimmed.split(separator: ":")
        if parts.count == 3,
           let h = Double(parts[0]),
           let m = Double(parts[1]),
           let s = Double(parts[2]) {
            return max(0, Int(round((h * 3600.0 + m * 60.0 + s) * 1000.0)))
        }
        if parts.count == 2,
           let m = Double(parts[0]),
           let s = Double(parts[1]) {
            return max(0, Int(round((m * 60.0 + s) * 1000.0)))
        }
        if let secs = Double(trimmed) {
            return max(0, Int(round(secs * 1000.0)))
        }
        return nil
    }

    static func isTriviallyIdentical(_ original: String, _ translated: String) -> Bool {
        let a = AppleMusicTranslationAligner.normalizeForComparison(original)
        let b = AppleMusicTranslationAligner.normalizeForComparison(translated)
        if a.isEmpty || b.isEmpty { return true }
        return a == b
    }

    private final class AmllTtmlParserDelegate: NSObject, XMLParserDelegate {
        let preferredTarget: AppleMusicTranslationLanguagePolicy.TargetLocaleKind
        var pairs: [BilingualLyricPair] = []

        private var inParagraph = false
        private var currentStartMs: Int = 0
        private var mainBuffer = ""
        private var translationsByLang: [(lang: String, text: String)] = []

        private var spanDepth = 0
        private var translationSpanDepth: Int?
        private var ignoredSpanDepth: Int?
        private var currentTranslationLang = ""
        private var currentTranslationBuffer = ""

        init(preferredTarget: AppleMusicTranslationLanguagePolicy.TargetLocaleKind) {
            self.preferredTarget = preferredTarget
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
            if local == "p" {
                inParagraph = true
                currentStartMs = attributeDict["begin"].flatMap(AppleMusicBilingualParser.parseTtmlTimestampMs) ?? 0
                mainBuffer = ""
                translationsByLang = []
                spanDepth = 0
                translationSpanDepth = nil
                ignoredSpanDepth = nil
                return
            }

            guard inParagraph, local == "span" else { return }
            spanDepth += 1

            let role = (attributeDict["ttm:role"] ?? attributeDict["role"] ?? "").lowercased()
            if role == "x-translation" {
                translationSpanDepth = spanDepth
                currentTranslationLang = (attributeDict["xml:lang"] ?? attributeDict["lang"] ?? "").lowercased()
                currentTranslationBuffer = ""
            } else if role == "x-roman" || role == "x-bg" {
                if ignoredSpanDepth == nil {
                    ignoredSpanDepth = spanDepth
                }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            guard inParagraph else { return }
            if translationSpanDepth != nil {
                currentTranslationBuffer += string
            } else if ignoredSpanDepth == nil {
                mainBuffer += string
            }
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = elementName.split(separator: ":").last.map(String.init)?.lowercased() ?? elementName.lowercased()
            if local == "span", inParagraph {
                if translationSpanDepth == spanDepth {
                    let cleaned = currentTranslationBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleaned.isEmpty {
                        translationsByLang.append((lang: currentTranslationLang, text: cleaned))
                    }
                    translationSpanDepth = nil
                    currentTranslationBuffer = ""
                }
                if ignoredSpanDepth == spanDepth {
                    ignoredSpanDepth = nil
                }
                spanDepth = max(0, spanDepth - 1)
                return
            }

            if local == "p", inParagraph {
                inParagraph = false
                let original = mainBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !original.isEmpty, let chosen = pickTranslation(from: translationsByLang) {
                    if !AppleMusicBilingualParser.isTriviallyIdentical(original, chosen) {
                        pairs.append(BilingualLyricPair(
                            startMs: currentStartMs,
                            originalText: original,
                            translatedText: chosen
                        ))
                    }
                }
            }
        }

        private func pickTranslation(from candidates: [(lang: String, text: String)]) -> String? {
            guard !candidates.isEmpty else { return nil }
            let targetCode = preferredTarget.code.lowercased()

            if preferredTarget.isChinese {
                if let exact = candidates.first(where: { $0.lang == targetCode }) {
                    return exact.text
                }
                if preferredTarget == .simplifiedChinese,
                   let cn = candidates.first(where: { $0.lang == "zh-cn" || $0.lang.hasPrefix("zh-hans") }) {
                    return cn.text
                }
                if preferredTarget == .traditionalChinese,
                   let tw = candidates.first(where: { $0.lang == "zh-tw" || $0.lang == "zh-hk" || $0.lang.hasPrefix("zh-hant") }) {
                    return tw.text
                }
                if let anyZh = candidates.first(where: { $0.lang.hasPrefix("zh") }) {
                    return anyZh.text
                }
                if let untagged = candidates.first(where: { $0.lang.isEmpty }) {
                    return untagged.text
                }
                return nil
            } else {
                if let exact = candidates.first(where: { $0.lang == targetCode || $0.lang.hasPrefix(targetCode + "-") }) {
                    return exact.text
                }
                return nil
            }
        }
    }
}

// MARK: - Dual-Anchor Anti-Drift Aligner

enum AppleMusicTranslationAligner {
    /// Normalizes a lyric line for cross-provider text comparison (lowercased, punctuation stripped).
    static func normalizeForComparison(_ text: String) -> String {
        var cleaned = text.lowercased()
        // Strip parenthesized inline vocal notes when comparing main lines.
        if let regex = try? NSRegularExpression(pattern: "\\([^)]*\\)|\u{FF08}[^\u{FF09}]*\u{FF09}") {
            let range = NSRange(location: 0, length: (cleaned as NSString).length)
            cleaned = regex.stringByReplacingMatches(in: cleaned, range: range, withTemplate: " ")
        }
        var scalars: [UnicodeScalar] = []
        var lastWasSpace = true
        for scalar in cleaned.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                scalars.append(scalar)
                lastWasSpace = false
            } else if CharacterSet.whitespacesAndNewlines.contains(scalar) || scalar == "'" || scalar == "\u{2019}" {
                if scalar == "'" || scalar == "\u{2019}" {
                    // Fold contractions (`don't` -> `dont`, `it's` -> `its`) to handle punctuation variants.
                    continue
                }
                if !lastWasSpace {
                    scalars.append(" ")
                    lastWasSpace = true
                }
            } else if !lastWasSpace {
                scalars.append(" ")
                lastWasSpace = true
            }
        }
        while scalars.last == " " { scalars.removeLast() }
        return String(String.UnicodeScalarView(scalars))
    }

    /// Computes [0, 1] similarity combining word Jaccard (for space-delimited scripts)
    /// and character bigram Dice (for CJK / Japanese / Korean / typos).
    static func textSimilarity(_ lhs: String, _ rhs: String) -> Double {
        let a = normalizeForComparison(lhs)
        let b = normalizeForComparison(rhs)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1.0 }

        let compactA = a.replacingOccurrences(of: " ", with: "")
        let compactB = b.replacingOccurrences(of: " ", with: "")
        if compactA == compactB { return 0.98 }

        // Word Jaccard
        let wordsA = Set(a.split(separator: " "))
        let wordsB = Set(b.split(separator: " "))
        let wordScore: Double
        if !wordsA.isEmpty && !wordsB.isEmpty {
            let inter = wordsA.intersection(wordsB).count
            let union = wordsA.union(wordsB).count
            wordScore = Double(inter) / Double(max(1, union))
        } else {
            wordScore = 0
        }

        // Character bigram Dice
        let diceScore = bigramDice(compactA, compactB)
        return max(wordScore, diceScore)
    }

    private static func bigramDice(_ a: String, _ b: String) -> Double {
        let charsA = Array(a)
        let charsB = Array(b)
        if charsA.count < 2 || charsB.count < 2 {
            return charsA == charsB ? 1.0 : 0.0
        }
        var countsA: [String: Int] = [:]
        for i in 0..<(charsA.count - 1) {
            let key = String([charsA[i], charsA[i + 1]])
            countsA[key, default: 0] += 1
        }
        var overlap = 0
        let totalB = charsB.count - 1
        for i in 0..<totalB {
            let key = String([charsB[i], charsB[i + 1]])
            if let remaining = countsA[key], remaining > 0 {
                countsA[key] = remaining - 1
                overlap += 1
            }
        }
        return Double(2 * overlap) / Double(charsA.count - 1 + totalB)
    }

    /// Aligns bilingual pairs onto `targetLines` using both text similarity and
    /// median global timestamp offset estimation so intro length differences (0.5s-3s)
    /// align cleanly while mismatched/wrong-edition songs are rejected rather than shifted.
    static func align(
        targetLines: [KaraokeLineDto],
        bilingualPairs: [BilingualLyricPair],
        isTimeSynced: Bool = true
    ) -> [Int: String] {
        guard !targetLines.isEmpty, !bilingualPairs.isEmpty else { return [:] }

        let targetNorms = targetLines.map { normalizeForComparison($0.plainText) }
        let pairNorms = bilingualPairs.map { normalizeForComparison($0.originalText) }

        let meaningfulTargetCount = targetNorms.filter { !$0.isEmpty }.count
        guard meaningfulTargetCount > 0 else { return [:] }

        // Step 1: Estimate global timestamp offset (target - pair) from strong text anchors.
        var offsetSamples: [Int] = []
        if isTimeSynced {
            for (tIdx, tNorm) in targetNorms.enumerated() where !tNorm.isEmpty {
                let targetMs = targetLines[tIdx].startMs
                var bestScore = 0.0
                var bestOffset: Int?
                for (pIdx, pNorm) in pairNorms.enumerated() where !pNorm.isEmpty {
                    let rawDiff = targetMs - bilingualPairs[pIdx].startMs
                    if abs(rawDiff) > 12_000 { continue }
                    let score = textSimilarity(tNorm, pNorm)
                    if score > bestScore {
                        bestScore = score
                        bestOffset = rawDiff
                    }
                }
                if bestScore >= 0.72, let offset = bestOffset {
                    offsetSamples.append(offset)
                }
            }
        }

        let medianOffsetMs: Int = {
            guard offsetSamples.count >= 2 else { return 0 }
            let sorted = offsetSamples.sorted()
            return sorted[sorted.count / 2]
        }()

        // Step 2 (Pass 1): Monotonic forward matching with strict dual-anchor (text + time) scoring.
        var matchedPairForTarget: [Int: Int] = [:]
        var pairCursor = 0

        for (tIdx, tNorm) in targetNorms.enumerated() {
            guard !tNorm.isEmpty else { continue }
            let targetMs = targetLines[tIdx].startMs

            var bestPairIdx: Int?
            var bestCombined = -1.0

            let windowEnd = min(bilingualPairs.count, pairCursor + 12)
            for pIdx in pairCursor..<windowEnd {
                let pNorm = pairNorms[pIdx]
                guard !pNorm.isEmpty else { continue }

                let textScore = textSimilarity(tNorm, pNorm)
                if isTimeSynced {
                    let adjustedPairMs = bilingualPairs[pIdx].startMs + medianOffsetMs
                    let timeDiff = abs(targetMs - adjustedPairMs)
                    if timeDiff > 3_000 { continue }

                    let minTextRequired: Double
                    if timeDiff <= 380 {
                        minTextRequired = 0.30
                    } else if timeDiff <= 1_200 {
                        minTextRequired = 0.50
                    } else {
                        minTextRequired = 0.72
                    }
                    guard textScore >= minTextRequired else { continue }

                    let timeFactor = max(0.0, 1.0 - Double(timeDiff) / 3_500.0)
                    let combined = textScore * 0.72 + timeFactor * 0.28
                    if combined > bestCombined {
                        bestCombined = combined
                        bestPairIdx = pIdx
                    }
                } else {
                    guard textScore >= 0.65 else { continue }
                    let orderPenalty = Double(pIdx - pairCursor) * 0.02
                    let combined = textScore - orderPenalty
                    if combined > bestCombined {
                        bestCombined = combined
                        bestPairIdx = pIdx
                    }
                }
            }

            if let matchedIdx = bestPairIdx {
                matchedPairForTarget[tIdx] = matchedIdx
                pairCursor = matchedIdx + 1
            }
        }

        // Step 2b (Pass 2): Bounded gap-fill between locked anchors.
        // Recovers lines whose source timestamp was mistimed (e.g. NetEase uploading line 1 at [00:00.001]
        // when the actual vocal begins after a 15-30s intro) without ever crossing anchored verse boundaries.
        if isTimeSynced && !matchedPairForTarget.isEmpty {
            let sortedAnchors = matchedPairForTarget.keys.sorted().map { (t: $0, p: matchedPairForTarget[$0]!) }
            var gapBounds: [(tStart: Int, tEnd: Int, pStart: Int, pEnd: Int)] = []

            var prevT = -1
            var prevP = -1
            for anchor in sortedAnchors {
                if anchor.t > prevT + 1 && anchor.p > prevP + 1 {
                    gapBounds.append((prevT + 1, anchor.t, prevP + 1, anchor.p))
                }
                prevT = anchor.t
                prevP = anchor.p
            }
            if targetLines.count > prevT + 1 && bilingualPairs.count > prevP + 1 {
                gapBounds.append((prevT + 1, targetLines.count, prevP + 1, bilingualPairs.count))
            }

            for gap in gapBounds {
                let singleToSingle = (gap.tEnd - gap.tStart == 1) && (gap.pEnd - gap.pStart == 1)
                let minRequiredText = singleToSingle ? 0.55 : 0.78
                var localPCursor = gap.pStart

                for tIdx in gap.tStart..<gap.tEnd {
                    let tNorm = targetNorms[tIdx]
                    guard !tNorm.isEmpty else { continue }

                    var bestP: Int?
                    var bestScore = 0.0
                    for pIdx in localPCursor..<gap.pEnd {
                        let pNorm = pairNorms[pIdx]
                        guard !pNorm.isEmpty else { continue }
                        let score = textSimilarity(tNorm, pNorm)
                        if score >= minRequiredText && score > bestScore {
                            bestScore = score
                            bestP = pIdx
                        }
                    }

                    if let matchedP = bestP {
                        matchedPairForTarget[tIdx] = matchedP
                        localPCursor = matchedP + 1
                    }
                }
            }
        }

        var result: [Int: String] = [:]
        for (tIdx, matchedIdx) in matchedPairForTarget {
            let translated = bilingualPairs[matchedIdx].translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !translated.isEmpty && !AppleMusicBilingualParser.isTriviallyIdentical(targetLines[tIdx].plainText, translated) {
                result[tIdx] = translated
            }
        }

        // Step 3: Quality gate — prefer no translation over partial/shifted mismatches.
        let minRequiredLines = min(3, meaningfulTargetCount)
        let coverage = Double(result.count) / Double(meaningfulTargetCount)
        guard result.count >= minRequiredLines, coverage >= 0.42 else {
            return [:]
        }
        return result
    }
}

// MARK: - Runtime Service (Cache + AMLL-TTML-DB + NetEase Human `tlyric`)

final class AppleMusicLyricsTranslator {
    static let shared = AppleMusicLyricsTranslator()

    private let stateLock = NSLock()
    private var memoryCache: [String: KaraokeTranslationPayload] = [:]
    private var negativeCache: [String: TimeInterval] = [:]
    private var inFlightCallbacks: [String: [(KaraokeTranslationStatus) -> Void]] = [:]

    private let workQueue = DispatchQueue(label: "com.eevee.karaoke.translation", qos: .userInitiated)
    private let session: URLSession

    private static let negativeCacheTTL: TimeInterval = 300
    private static let maxDiskEntries = 200

    private init() {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6.0
        config.timeoutIntervalForResource = 10.0
        config.waitsForConnectivity = false
        self.session = URLSession(configuration: config)
    }

    /// Synchronously returns cached or embedded translation if already available without network I/O.
    func cachedStatus(
        trackId: String,
        lyrics: KaraokeLyricsDto
    ) -> KaraokeTranslationStatus {
        let target = AppleMusicTranslationLanguagePolicy.preferredTargetLanguage()
        if AppleMusicTranslationLanguagePolicy.isAlreadyInTargetLanguage(lines: lyrics.lines, target: target) {
            return .sameLanguage
        }

        let fingerprint = AppleMusicTranslationLanguagePolicy.lyricsFingerprint(for: lyrics.lines)
        if let embedded = embeddedTranslationPayload(
            trackId: trackId,
            lyrics: lyrics,
            fingerprint: fingerprint,
            target: target
        ) {
            return .available(embedded)
        }

        let key = cacheKey(trackId: trackId, fingerprint: fingerprint, targetCode: target.code)
        stateLock.lock()
        let mem = memoryCache[key]
        let negStamp = negativeCache[key]
        stateLock.unlock()

        if let mem {
            return .available(mem)
        }
        if let disk = loadFromDisk(trackId: trackId),
           disk.lyricsFingerprint == fingerprint,
           disk.targetLanguage == target.code {
            let normalizedPayload: KaraokeTranslationPayload
            if target.isChinese {
                let converted = disk.lineTranslations.mapValues {
                    AppleMusicTranslationLanguagePolicy.convertChineseScriptIfNeeded($0, target: target)
                }
                normalizedPayload = KaraokeTranslationPayload(
                    trackId: disk.trackId,
                    lyricsFingerprint: disk.lyricsFingerprint,
                    targetLanguage: disk.targetLanguage,
                    sourceName: disk.sourceName,
                    lineTranslations: converted,
                    cachedAt: disk.cachedAt
                )
            } else {
                normalizedPayload = disk
            }
            stateLock.lock()
            memoryCache[key] = normalizedPayload
            stateLock.unlock()
            return .available(normalizedPayload)
        }
        if let negStamp, Date().timeIntervalSince1970 - negStamp < Self.negativeCacheTTL {
            return .unavailable
        }
        return .idle
    }

    /// Asynchronously resolves human-curated bilingual translations for `lyrics`
    /// without blocking the main thread or disrupting word-by-word animation.
    func fetchTranslations(
        trackId: String,
        title: String,
        artist: String,
        durationMs: Int,
        lyrics: KaraokeLyricsDto,
        completion: @escaping (KaraokeTranslationStatus) -> Void
    ) {
        let initial = cachedStatus(trackId: trackId, lyrics: lyrics)
        switch initial {
        case .available, .sameLanguage, .unavailable:
            DispatchQueue.main.async { completion(initial) }
            return
        case .idle, .loading:
            break
        }

        let target = AppleMusicTranslationLanguagePolicy.preferredTargetLanguage()
        let fingerprint = AppleMusicTranslationLanguagePolicy.lyricsFingerprint(for: lyrics.lines)
        let key = cacheKey(trackId: trackId, fingerprint: fingerprint, targetCode: target.code)

        stateLock.lock()
        if inFlightCallbacks[key] != nil {
            inFlightCallbacks[key]?.append(completion)
            stateLock.unlock()
            return
        }
        inFlightCallbacks[key] = [completion]
        stateLock.unlock()

        workQueue.async { [weak self] in
            guard let self else { return }
            let resolved = self.resolveSynchronously(
                trackId: trackId,
                title: title,
                artist: artist,
                durationMs: durationMs,
                lyrics: lyrics,
                fingerprint: fingerprint,
                target: target
            )
            let canCacheNegative = !target.isChinese || !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

            self.stateLock.lock()
            let callbacks = self.inFlightCallbacks.removeValue(forKey: key) ?? []
            switch resolved {
            case .available(let payload):
                self.memoryCache[key] = payload
                self.negativeCache.removeValue(forKey: key)
            case .unavailable:
                if canCacheNegative {
                    self.negativeCache[key] = Date().timeIntervalSince1970
                }
            default:
                break
            }
            self.stateLock.unlock()

            if case .available(let payload) = resolved {
                self.saveToDisk(payload)
            }

            DispatchQueue.main.async {
                for cb in callbacks {
                    cb(resolved)
                }
            }
        }
    }

    // MARK: - Resolution Pipeline

    private func embeddedTranslationPayload(
        trackId: String,
        lyrics: KaraokeLyricsDto,
        fingerprint: String,
        target: AppleMusicTranslationLanguagePolicy.TargetLocaleKind
    ) -> KaraokeTranslationPayload? {
        var map: [Int: String] = [:]
        for (idx, line) in lyrics.lines.enumerated() {
            if let raw = line.translation?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty,
               !AppleMusicBilingualParser.isTriviallyIdentical(line.plainText, raw) {
                map[idx] = AppleMusicTranslationLanguagePolicy.convertChineseScriptIfNeeded(raw, target: target)
            }
        }
        guard map.count >= min(3, max(1, lyrics.lines.count)) else { return nil }
        return KaraokeTranslationPayload(
            trackId: trackId,
            lyricsFingerprint: fingerprint,
            targetLanguage: target.code,
            sourceName: lyrics.providerName ?? "Provider",
            lineTranslations: map,
            cachedAt: Date().timeIntervalSince1970
        )
    }

    private func resolveSynchronously(
        trackId: String,
        title: String,
        artist: String,
        durationMs: Int,
        lyrics: KaraokeLyricsDto,
        fingerprint: String,
        target: AppleMusicTranslationLanguagePolicy.TargetLocaleKind
    ) -> KaraokeTranslationStatus {
        // Tier 1: AMLL-TTML-DB direct lookup by Spotify Track ID (community-curated bilingual TTML).
        if let amllPairs = fetchAmllTtmlPairs(trackId: trackId, target: target), !amllPairs.isEmpty {
            let aligned = AppleMusicTranslationAligner.align(
                targetLines: lyrics.lines,
                bilingualPairs: amllPairs,
                isTimeSynced: lyrics.isTimeSynced
            )
            if !aligned.isEmpty {
                let converted = aligned.mapValues {
                    AppleMusicTranslationLanguagePolicy.convertChineseScriptIfNeeded($0, target: target)
                }
                return .available(KaraokeTranslationPayload(
                    trackId: trackId,
                    lyricsFingerprint: fingerprint,
                    targetLanguage: target.code,
                    sourceName: "AMLL",
                    lineTranslations: converted,
                    cachedAt: Date().timeIntervalSince1970
                ))
            }
        }

        // Tier 2: NetEase Cloud Music human-curated `tlyric` (primarily Chinese translations).
        if target.isChinese {
            let resolvedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !resolvedTitle.isEmpty else {
                // Metadata not yet populated by player observer; stay idle so we retry once title arrives.
                return .idle
            }
            if let ncmPairs = fetchNetEasePairs(title: resolvedTitle, artist: resolvedArtist, durationMs: durationMs),
               !ncmPairs.isEmpty {
                let aligned = AppleMusicTranslationAligner.align(
                    targetLines: lyrics.lines,
                    bilingualPairs: ncmPairs,
                    isTimeSynced: lyrics.isTimeSynced
                )
                if !aligned.isEmpty {
                    let converted = aligned.mapValues {
                        AppleMusicTranslationLanguagePolicy.convertChineseScriptIfNeeded($0, target: target)
                    }
                    return .available(KaraokeTranslationPayload(
                        trackId: trackId,
                        lyricsFingerprint: fingerprint,
                        targetLanguage: target.code,
                        sourceName: "NetEase",
                        lineTranslations: converted,
                        cachedAt: Date().timeIntervalSince1970
                    ))
                }
            }
        }

        return .unavailable
    }

    // MARK: - Tier 1: AMLL-TTML-DB

    private func fetchAmllTtmlPairs(
        trackId: String,
        target: AppleMusicTranslationLanguagePolicy.TargetLocaleKind
    ) -> [BilingualLyricPair]? {
        let allowed = CharacterSet.alphanumerics
        guard !trackId.isEmpty,
              trackId.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let url = URL(string: "https://raw.githubusercontent.com/amll-dev/amll-ttml-db/main/spotify-lyrics/\(trackId).ttml") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 4.0
        guard let (data, status) = performSyncRequest(request), status == 200, !data.isEmpty else {
            return nil
        }
        return AppleMusicBilingualParser.parseAmllTtml(data, preferredTarget: target)
    }

    // MARK: - Tier 2: NetEase Cloud Music (`lrc` + `tlyric`)

    private struct NetEaseCandidate {
        let id: Int64
        let name: String
        let artists: [String]
        let durationMs: Int
    }

    private func fetchNetEasePairs(title: String, artist: String, durationMs: Int) -> [BilingualLyricPair]? {
        let cleanedTitle = Self.stripTrackDecorations(title)
        let queries = [
            artist.isEmpty ? cleanedTitle : "\(cleanedTitle) \(artist)",
            cleanedTitle,
        ]

        var seenIds = Set<Int64>()
        var matchedSongId: Int64?

        for q in queries where !q.isEmpty {
            let candidates = searchNetEase(query: q)
            var bestScore = 0.0
            for candidate in candidates {
                guard !seenIds.contains(candidate.id) else { continue }
                seenIds.insert(candidate.id)
                let score = scoreNetEaseCandidate(
                    candidate,
                    expectedTitle: cleanedTitle,
                    expectedArtist: artist,
                    expectedDurationMs: durationMs
                )
                if score > bestScore {
                    bestScore = score
                    matchedSongId = candidate.id
                }
            }
            if bestScore >= 0.68, matchedSongId != nil {
                break
            }
        }

        guard let songId = matchedSongId,
              let url = URL(string: "https://music.163.com/api/song/lyric?id=\(songId)&lv=-1&tv=-1") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5.0
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        guard let (data, status) = performSyncRequest(request), status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lrcObj = json["lrc"] as? [String: Any],
              let tlyricObj = json["tlyric"] as? [String: Any],
              let origLrc = lrcObj["lyric"] as? String,
              let transLrc = tlyricObj["lyric"] as? String,
              !origLrc.isEmpty,
              !transLrc.isEmpty else {
            return nil
        }

        return AppleMusicBilingualParser.pairNetEaseLrc(originalLrc: origLrc, translatedLrc: transLrc)
    }

    private func searchNetEase(query: String) -> [NetEaseCandidate] {
        var components = URLComponents(string: "https://music.163.com/api/search/get/web")
        components?.queryItems = [
            URLQueryItem(name: "s", value: query),
            URLQueryItem(name: "type", value: "1"),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = components?.url else { return [] }

        var request = URLRequest(url: url)
        request.timeoutInterval = 5.0
        request.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)", forHTTPHeaderField: "User-Agent")
        request.setValue("https://music.163.com/", forHTTPHeaderField: "Referer")

        guard let (data, status) = performSyncRequest(request), status == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = json["result"] as? [String: Any],
              let songs = result["songs"] as? [[String: Any]] else {
            return []
        }

        return songs.compactMap { item -> NetEaseCandidate? in
            guard let idNum = item["id"] as? NSNumber,
                  let name = item["name"] as? String else { return nil }
            let artistList = (item["artists"] as? [[String: Any]] ?? [])
                .compactMap { $0["name"] as? String }
            let dur = (item["duration"] as? NSNumber)?.intValue ?? 0
            return NetEaseCandidate(id: idNum.int64Value, name: name, artists: artistList, durationMs: dur)
        }
    }

    private func scoreNetEaseCandidate(
        _ candidate: NetEaseCandidate,
        expectedTitle: String,
        expectedArtist: String,
        expectedDurationMs: Int
    ) -> Double {
        let candTitle = Self.stripTrackDecorations(candidate.name)
        let titleSim = AppleMusicTranslationAligner.textSimilarity(expectedTitle, candTitle)
        guard titleSim >= 0.55 else { return 0 }

        // Duration guard rejects remixes, live versions, or 30s previews when duration is known.
        if expectedDurationMs > 20_000 && candidate.durationMs > 20_000 {
            let diffMs = abs(expectedDurationMs - candidate.durationMs)
            if diffMs > 9_000 { return 0 }
        }

        if expectedArtist.isEmpty {
            return titleSim
        }

        let normExpectedArtist = AppleMusicTranslationAligner.normalizeForComparison(expectedArtist)
        var bestArtistSim = 0.0
        for artistName in candidate.artists {
            let normCand = AppleMusicTranslationAligner.normalizeForComparison(artistName)
            if normCand == normExpectedArtist || normCand.contains(normExpectedArtist) || normExpectedArtist.contains(normCand) {
                bestArtistSim = 1.0
                break
            }
            bestArtistSim = max(bestArtistSim, AppleMusicTranslationAligner.textSimilarity(normExpectedArtist, normCand))
        }
        guard bestArtistSim >= 0.45 else { return 0 }

        return titleSim * 0.6 + bestArtistSim * 0.4
    }

    private static func stripTrackDecorations(_ title: String) -> String {
        var s = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if let dashRange = s.range(of: " - ") {
            let suffix = s[dashRange.upperBound...].lowercased()
            if suffix.contains("remaster") || suffix.contains("version") || suffix.contains("edit") || suffix.contains("mono") || suffix.contains("stereo") {
                s = String(s[..<dashRange.lowerBound])
            }
        }
        if let regex = try? NSRegularExpression(pattern: #"\s*[\(\[](?:feat\.?|ft\.?|remaster(?:ed)?|radio edit|album version)[^\)\]]*[\)\]]"#, options: .caseInsensitive) {
            let range = NSRange(location: 0, length: (s as NSString).length)
            s = regex.stringByReplacingMatches(in: s, range: range, withTemplate: "")
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func performSyncRequest(_ request: URLRequest) -> (Data, Int)? {
        final class Box {
            let lock = NSLock()
            var data: Data?
            var status: Int = 0
        }
        let box = Box()
        let sem = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, error in
            defer { sem.signal() }
            guard error == nil, let data, let http = response as? HTTPURLResponse else { return }
            box.lock.lock()
            box.data = data
            box.status = http.statusCode
            box.lock.unlock()
        }
        task.resume()
        let waitBudget = max(4.0, request.timeoutInterval + 1.0)
        guard sem.wait(timeout: .now() + waitBudget) == .success else {
            task.cancel()
            return nil
        }
        box.lock.lock()
        let d = box.data
        let s = box.status
        box.lock.unlock()
        guard let d else { return nil }
        return (d, s)
    }

    // MARK: - Disk Cache (Safe Single-Segment Filename)

    private func cacheKey(trackId: String, fingerprint: String, targetCode: String) -> String {
        "\(trackId)|\(fingerprint)|\(targetCode)"
    }

    private func cacheDirectoryURL() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            return nil
        }
        let dir = caches.appendingPathComponent("EeveeSpotifyLyricsTranslations", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private func safeCacheFileURL(trackId: String) -> URL? {
        let allowed = CharacterSet.alphanumerics
        guard !trackId.isEmpty,
              trackId.count <= 64,
              trackId.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let dir = cacheDirectoryURL() else {
            return nil
        }
        return dir.appendingPathComponent("\(trackId).json", isDirectory: false)
    }

    private func loadFromDisk(trackId: String) -> KaraokeTranslationPayload? {
        guard let url = safeCacheFileURL(trackId: trackId),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        return try? JSONDecoder().decode(KaraokeTranslationPayload.self, from: data)
    }

    private func saveToDisk(_ payload: KaraokeTranslationPayload) {
        guard let url = safeCacheFileURL(trackId: payload.trackId),
              let data = try? JSONEncoder().encode(payload) else {
            return
        }
        try? data.write(to: url, options: .atomic)
        pruneDiskCacheIfNeeded()
    }

    private func pruneDiskCacheIfNeeded() {
        guard let dir = cacheDirectoryURL(),
              let files = try? FileManager.default.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: .skipsHiddenFiles
              ),
              files.count > Self.maxDiskEntries else {
            return
        }
        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        for file in sorted.prefix(files.count - Self.maxDiskEntries) {
            try? FileManager.default.removeItem(at: file)
        }
    }
}
