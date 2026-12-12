import Foundation

enum AppleMusicTimelineItem: Equatable {
    case interlude(id: String, startMs: Int, endMs: Int, isOppositeAligned: Bool)
    case vocal(id: String, lineIndex: Int, line: KaraokeLineDto)
    case credits(id: String, writers: [String], provider: String?, maker: String?, uploader: String?)

    var id: String {
        switch self {
        case .interlude(let id, _, _, _): return id
        case .vocal(let id, _, _): return id
        case .credits(let id, _, _, _, _): return id
        }
    }

    var startMs: Int {
        switch self {
        case .interlude(_, let start, _, _): return start
        case .vocal(_, _, let line): return line.startMs
        case .credits: return Int.max
        }
    }

    var endMs: Int {
        switch self {
        case .interlude(_, _, let end, _): return end
        case .vocal(_, _, let line): return line.endMs
        case .credits: return Int.max
        }
    }

    var isOppositeAligned: Bool {
        switch self {
        case .interlude(_, _, _, let opp): return opp
        case .vocal(_, _, let line): return line.isOppositeAligned
        case .credits: return false
        }
    }
}

struct AppleMusicTimelineFocus: Equatable {
    /// Target line for the scroll spring (leads slightly ahead of vocals so the next line
    /// arrives smoothly in the reading zone before its first syllable illuminates).
    var primaryIndex: Int?
    /// Lines whose vocals/interlude dots are actively illuminating right now.
    var activeIndices: Set<Int>
}

/// Builds the renderable timeline (inserting Apple Music-style intro and mid-song
/// interlude breathing dots) and resolves multi-line concurrent active states.
enum AppleMusicLyricTimeline {
    static let introInterludeThresholdMs = 4500
    static let gapInterludeThresholdMs = 5000
    static let activeTailGraceMs = 160
    /// Apple Music scroll anticipation: once the previous line finishes and the next line
    /// starts within this window, begin scrolling early so the line settles before lighting up.
    static let scrollAnticipationMs = 360
    /// Lead time before the post-interlude vocal starts when the 3 dots have fully faded out
    /// and the interlude slot collapses so upcoming lines spring upward smoothly into focus.
    static let interludeCollapseLeadMs = 450

    static func build(from lyrics: KaraokeLyricsDto) -> [AppleMusicTimelineItem] {
        var items: [AppleMusicTimelineItem] = []
        let lines = lyrics.lines
        guard !lines.isEmpty else { return items }

        if lyrics.isTimeSynced {
            if lines[0].startMs >= introInterludeThresholdMs {
                items.append(.interlude(
                    id: "interlude-intro",
                    startMs: 0,
                    endMs: lines[0].startMs,
                    isOppositeAligned: lines[0].isOppositeAligned
                ))
            }

            var maxEndSoFar = lines[0].endMs
            for (index, line) in lines.enumerated() {
                if index > 0 {
                    let gap = line.startMs - maxEndSoFar
                    if gap >= gapInterludeThresholdMs {
                        items.append(.interlude(
                            id: "interlude-\(index)",
                            startMs: maxEndSoFar,
                            endMs: line.startMs,
                            isOppositeAligned: line.isOppositeAligned
                        ))
                    }
                }
                items.append(.vocal(id: "vocal-\(index)", lineIndex: index, line: line))
                let bgMax = line.backgroundVocals.map(\.endMs).max() ?? line.endMs
                maxEndSoFar = max(maxEndSoFar, max(line.endMs, bgMax))
            }
        } else {
            // Static / unsynced lyrics: emit every vocal line cleanly without interlude dots.
            for (index, line) in lines.enumerated() {
                items.append(.vocal(id: "vocal-\(index)", lineIndex: index, line: line))
            }
        }

        let providerLabel: String? = {
            if let name = lyrics.providerName, !name.isEmpty { return name }
            if let code = lyrics.providerCode, !code.isEmpty { return "Spicy Lyrics" }
            return nil
        }()
        if !lyrics.songWriters.isEmpty || providerLabel != nil || lyrics.makerName != nil || lyrics.uploaderName != nil {
            items.append(.credits(
                id: "credits",
                writers: lyrics.songWriters,
                provider: providerLabel,
                maker: lyrics.makerName,
                uploader: lyrics.uploaderName
            ))
        }

        return items
    }

    static func focus(at currentMs: Int, in items: [AppleMusicTimelineItem]) -> AppleMusicTimelineFocus {
        guard !items.isEmpty else { return AppleMusicTimelineFocus(primaryIndex: nil, activeIndices: []) }

        var active = Set<Int>()
        var latestActiveVocal: Int?
        var latestSingingVocal: Int?
        var activeInterlude: Int?
        var lastStartedVocal: Int?
        var upcomingVocalWithinLead: Int?

        for (index, item) in items.enumerated() {
            switch item {
            case .interlude(_, let start, let end, _):
                // Interlude stays expanded until `interludeCollapseLeadMs` before vocals resume,
                // then collapses cleanly after its 3 dots have faded out.
                let handoffEnd = max(start, end - interludeCollapseLeadMs)
                if currentMs >= start && currentMs < handoffEnd {
                    active.insert(index)
                    activeInterlude = index
                }
            case .vocal(_, _, let line):
                if currentMs >= line.startMs {
                    lastStartedVocal = index
                } else if upcomingVocalWithinLead == nil {
                    let precededByInterlude: Bool = {
                        guard index > 0 else { return false }
                        if case .interlude = items[index - 1] { return true }
                        return false
                    }()
                    let leadWindow = precededByInterlude ? interludeCollapseLeadMs : scrollAnticipationMs
                    if (line.startMs - currentMs) <= leadWindow {
                        upcomingVocalWithinLead = index
                    }
                }
                let bgActive = line.backgroundVocals.contains { bg in
                    currentMs >= bg.startMs && currentMs <= bg.endMs + activeTailGraceMs
                }
                let bgSinging = line.backgroundVocals.contains { bg in
                    currentMs >= bg.startMs && currentMs < bg.endMs
                }
                let leadEnd = max(line.endMs, line.startMs + 250)
                let leadActive = currentMs >= line.startMs && currentMs <= leadEnd + activeTailGraceMs
                let leadSinging = currentMs >= line.startMs && currentMs < leadEnd
                if leadActive || bgActive {
                    active.insert(index)
                    latestActiveVocal = index
                }
                if leadSinging || bgSinging {
                    latestSingingVocal = index
                }
            case .credits:
                break
            }
        }

        // If an upcoming vocal line starts within the anticipation window and the previous vocal
        // is already finishing (or in interlude handoff), pre-scroll to the upcoming line while
        // keeping active illumination strictly synchronized to its true startMs.
        if let upcoming = upcomingVocalWithinLead {
            let canPreScroll: Bool
            if let cur = latestActiveVocal, case .vocal(_, _, let curLine) = items[cur] {
                canPreScroll = currentMs >= (curLine.endMs - 140)
            } else {
                canPreScroll = true
            }
            if canPreScroll {
                return AppleMusicTimelineFocus(primaryIndex: upcoming, activeIndices: active)
            }
        }

        if let vocalIdx = latestSingingVocal {
            return AppleMusicTimelineFocus(primaryIndex: vocalIdx, activeIndices: active)
        }
        // Hand focus immediately to an active interlude the exact millisecond the preceding vocal ends
        // (do not let the 160ms tail grace delay the upward push and cause downward layout jitter).
        if let interludeIdx = activeInterlude {
            return AppleMusicTimelineFocus(primaryIndex: interludeIdx, activeIndices: [interludeIdx])
        }
        if let vocalIdx = latestActiveVocal {
            return AppleMusicTimelineFocus(primaryIndex: vocalIdx, activeIndices: active)
        }
        if let fallbackVocal = lastStartedVocal {
            // Stay calmly on the most recently sung line during short pauses (< 5s).
            return AppleMusicTimelineFocus(primaryIndex: fallbackVocal, activeIndices: [fallbackVocal])
        }
        let firstPlayable = items.firstIndex {
            if case .credits = $0 { return false }
            return true
        }
        return AppleMusicTimelineFocus(primaryIndex: firstPlayable, activeIndices: [])
    }
}
