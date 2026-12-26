import EeveeSpotifyC
import Foundation
import MediaPlayer
import ObjectiveC.runtime

extension Notification.Name {
    static let eeveeKaraokePlaybackStateChanged = Notification.Name("EeveeKaraokePlaybackStateChanged")
}

struct KaraokeUpcomingTrackSnapshot: Equatable {
    var trackId: String?
    var trackURI: String
    var uid: String? = nil
    var title: String
    var artist: String
    var artworkURL: String?
    var isManuallyQueued: Bool = false
}

struct KaraokePlaybackSnapshot: Equatable {
    var trackId: String?
    var trackTitle: String
    var artistName: String
    var albumName: String
    var albumURI: String?
    var artistURI: String?
    var artworkURL: String?
    var saveTrackURI: String?
    var isExplicit: Bool
    var isPodcast: Bool
    var isMusicVideo: Bool
    var positionMs: Int
    var durationMs: Int
    var isPlaying: Bool
    var isPaused: Bool
    var isBuffering: Bool
    var playbackSpeed: Double
    var isShuffling: Bool
    var repeatMode: KaraokeRepeatMode
    var canSeek: Bool
    var canSkipNext: Bool
    var canSkipPrevious: Bool
    var canToggleShuffle: Bool
    var canToggleRepeatContext: Bool
    var canToggleRepeatTrack: Bool
    var canSetModes: Bool
    var hasSmartShuffleMode: Bool
    var upcomingTracks: [KaraokeUpcomingTrackSnapshot]

    var canToggleRepeat: Bool {
        canToggleRepeatContext || canToggleRepeatTrack
    }

    var isEffectivelyPlaying: Bool {
        isPlaying && !isPaused && !isBuffering && playbackSpeed > 0.001
    }
}

/// Tracks live playback position, track metadata, duration, and player references
/// for the custom Apple Music-style lyrics engine.
final class KaraokePlaybackTracker {
    static let shared = KaraokePlaybackTracker()

    private let queue = DispatchQueue(label: "com.eevee.karaoke.playback")

    private var lastPosition: Double = 0
    private var lastPositionStamp: TimeInterval = 0
    private var lastPlaybackSpeed: Double = 1.0
    private var lastIsPlaying: Bool = false
    private var lastIsPaused: Bool = true
    private var lastIsBuffering: Bool = false
    private var lastDurationMs: Int = 0
    private var lastTrackTitle: String = ""
    private var lastArtistName: String = ""
    private var lastAlbumName: String = ""
    private var lastAlbumURI: String?
    private var lastArtistURI: String?
    private var lastArtworkURL: String?
    private var lastSaveTrackURI: String?
    private var lastIsExplicit: Bool = false
    private var lastIsPodcast: Bool = false
    private var lastIsMusicVideo: Bool = false
    private var lastIsShuffling: Bool = false
    private var lastRepeatMode: KaraokeRepeatMode = .off
    private var lastCanSeek: Bool = true
    private var lastCanSkipNext: Bool = true
    private var lastCanSkipPrevious: Bool = true
    private var lastCanToggleShuffle: Bool = true
    private var lastCanToggleRepeatContext: Bool = true
    private var lastCanToggleRepeatTrack: Bool = true
    private var lastCanSetModes: Bool = true
    private var lastHasSmartShuffleMode: Bool = false
    private var lastUpcomingTracks: [KaraokeUpcomingTrackSnapshot] = []
    private var lastUpcomingTrackObjects: [AnyObject] = []
    private var hasReceivedFullQueue: Bool = false
    private var lastFullQueueFetchStamp: TimeInterval = 0
    private var lastTrackId: String?
    // Only ever set from the player observer, unlike lastTrackId (which a lyrics fetch also sets).
    private var observedTrackId: String?

    // Short optimistic window after user-initiated seek so stale player callbacks don't snap back.
    private var optimisticSeekTargetSec: Double?
    private var optimisticSeekDeadline: TimeInterval = 0

    // Hold window for high-latency routes (e.g., AirPlay / HomePod): after tapping a lyric line,
    // keep the visual clock steady at the tapped target while the speaker's audio buffer fills
    // instead of jumping backward by ~2s, then hand off seamlessly once acoustic output catches up.
    private var optimisticSeekHoldTargetSec: Double?
    private var optimisticSeekHoldDeadline: TimeInterval = 0

    private var playingStartedStamp: TimeInterval = 0
    private var smoothedAudioLatencySec: Double = 0
    private var lastLatencyRampStamp: TimeInterval = 0

    private weak var esperantoPlayerRef: AnyObject?
    private weak var commandEsperantoPlayerRef: AnyObject?
    private var commandEsperantoPlayerPriority: Int = 0
    private let dumpLock = NSLock()
    private var didDumpStateShape = false

    private static func safeIntMs(fromMilliseconds ms: Double) -> Int {
        guard ms.isFinite else { return 0 }
        let clamped = max(0.0, min(ms, Double(Int.max / 2)))
        return Int(clamped)
    }

    private static func safeIntMs(fromSeconds sec: Double) -> Int {
        guard sec.isFinite else { return 0 }
        return safeIntMs(fromMilliseconds: sec * 1000.0)
    }

    private init() {}

    func registerEsperantoPlayer(_ player: AnyObject) {
        queue.async {
            self.esperantoPlayerRef = player
        }
        // Pull initial state inside an autoreleasepool so background callers never leak autoreleased state.
        autoreleasepool {
            let stateSel = NSSelectorFromString("state")
            if player.responds(to: stateSel),
               let stateObj = player.perform(stateSel)?.takeUnretainedValue() {
                processStateChange(state: stateObj)
            }
        }
    }

    func activeEsperantoPlayer() -> AnyObject? {
        queue.sync { esperantoPlayerRef }
    }

    func registerCommandEsperantoPlayer(_ player: AnyObject, featureIdentifier: String) {
        let lower = featureIdentifier.lowercased()
        let priority: Int
        if lower.contains("now-playing") || lower.contains("nowplaying") || lower.contains("player") {
            priority = 3
        } else if lower.contains("queue") || lower.contains("playlist") || lower.contains("album") || lower.contains("collection") {
            priority = 2
        } else if !lower.isEmpty {
            priority = 1
        } else {
            priority = 0
        }
        queue.async {
            if self.commandEsperantoPlayerRef == nil || priority >= self.commandEsperantoPlayerPriority {
                self.commandEsperantoPlayerRef = player
                self.commandEsperantoPlayerPriority = priority
            }
        }
    }

    func commandEsperantoPlayer() -> AnyObject? {
        queue.sync { commandEsperantoPlayerRef ?? esperantoPlayerRef }
    }

    /// Re-synchronizes local snapshot from Spotify's live player state (used when rolling back
    /// an optimistic toggle whose Esperanto command was rejected by Spotify Core).
    func refreshStateFromPlayer() {
        let player = activeEsperantoPlayer() ?? commandEsperantoPlayer()
        guard let player else {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
            }
            return
        }
        autoreleasepool {
            let stateSel = NSSelectorFromString("state")
            if player.responds(to: stateSel),
               let stateObj = player.perform(stateSel)?.takeUnretainedValue() {
                processStateChange(state: stateObj)
            } else {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
                }
            }
        }
    }

    func upcomingTrackObject(at index: Int, expectedURI: String? = nil) -> AnyObject? {
        queue.sync {
            guard index >= 0, index < lastUpcomingTrackObjects.count else { return nil }
            if let expectedURI, !expectedURI.isEmpty, index < lastUpcomingTracks.count,
               lastUpcomingTracks[index].trackURI != expectedURI {
                if let matchedIdx = lastUpcomingTracks.firstIndex(where: { $0.trackURI == expectedURI }),
                   matchedIdx < lastUpcomingTrackObjects.count {
                    return lastUpcomingTrackObjects[matchedIdx]
                }
                return nil
            }
            return lastUpcomingTrackObjects[index]
        }
    }

    /// Processes a full `SPTPlayerQueue` payload (from `addPlayerQueueObserver:` or `fetchQueue:on:`)
    /// or a high-cap `SPTPlayerState` fallback, replacing the 2-track preview from `state.future`.
    func processQueueChange(queue queueObj: AnyObject) {
        let rawList: Any? = {
            if queueObj.responds(to: NSSelectorFromString("nextTracks")) {
                return queueObj.value(forKey: "nextTracks")
            }
            if queueObj.responds(to: NSSelectorFromString("future")) {
                return queueObj.value(forKey: "future")
            }
            return nil
        }()
        guard let extracted = extractUpcomingTracks(from: rawList, maxCount: 120) else { return }

        queue.async {
            let changed = (!self.hasReceivedFullQueue) || (self.lastUpcomingTracks != extracted.snapshots)
            self.hasReceivedFullQueue = true
            self.lastUpcomingTracks = extracted.snapshots
            self.lastUpcomingTrackObjects = extracted.objects
            if changed {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
                }
            }
        }
    }

    /// Actively fetches the uncapped Up Next queue from `SPTEsperantoPlayer` so the queue sheet
    /// always displays all upcoming tracks immediately (throttled to avoid redundant IPC bursts).
    func refreshFullQueueIfNeeded(force: Bool = false) {
        let shouldFetch: (AnyObject?, Bool) = queue.sync {
            let now = uptimeSec()
            if !force && (now - lastFullQueueFetchStamp) < 0.35 {
                return (nil, false)
            }
            guard let player = esperantoPlayerRef else { return (nil, false) }
            lastFullQueueFetchStamp = now
            return (player, true)
        }
        guard shouldFetch.1, let player = shouldFetch.0 else { return }
        _ = EeveeFetchQueueEsperanto(player) { [weak self] queueObj in
            guard let self, let queueObj = queueObj as AnyObject? else { return }
            self.processQueueChange(queue: queueObj)
        }
    }

    func processStateChange(state: AnyObject) {
        let shouldDump: Bool = {
            dumpLock.lock()
            defer { dumpLock.unlock() }
            if didDumpStateShape { return false }
            didDumpStateShape = true
            return true
        }()
        if shouldDump {
            karaokeDumpClassMethods("playerState", of: state)
        }

        func safeValue(_ key: String) -> Any? {
            guard state.responds(to: NSSelectorFromString(key)) else { return nil }
            return state.value(forKey: key)
        }

        let trackObj = safeValue("track") as AnyObject?
        let uriObj: Any? = trackObj.flatMap { obj -> Any? in
            guard obj.responds(to: NSSelectorFromString("URI")) else { return nil }
            return obj.value(forKey: "URI")
        }
        let uriString: String = {
            if let s = uriObj as? String { return s }
            if let u = uriObj as? URL { return u.absoluteString }
            return ""
        }()

        let isAdFlag = (trackObj?.responds(to: NSSelectorFromString("isAd")) == true)
            ? (trackObj?.value(forKey: "isAd") as? Bool ?? false)
            : false
        if isAdFlag || uriString.hasPrefix("spotify:ad:") {
            writeDebugLog("[ORACLE][AD_LEAK] Player entered ad track! uri=\(uriString) isAd=\(isAdFlag)")
        }

        let trackId: String? = uriString.hasPrefix("spotify:track:")
            ? String(uriString.dropFirst("spotify:track:".count))
            : nil

        let extractedMeta = extractTrackMetadata(from: trackObj)

        let rawPosition = (safeValue("position") as? NSNumber)?.doubleValue
        let rawSpeed = (safeValue("playbackSpeed") as? NSNumber)?.doubleValue
        let rawIsPlaying = safeValue("isPlaying") as? Bool
        let rawIsPaused = safeValue("isPaused") as? Bool
        let rawIsBuffering = safeValue("isBuffering") as? Bool
        let rawDuration = (safeValue("duration") as? NSNumber)?.doubleValue

        let optionsObj = safeValue("options") as AnyObject?
        let rawShuffling = safeBool(on: optionsObj, key: "shufflingContext")
        let rawRepeatingContext = safeBool(on: optionsObj, key: "repeatingContext")
        let rawRepeatingTrack = safeBool(on: optionsObj, key: "repeatingTrack")
        let rawHasSmartShuffle: Bool = {
            guard let optionsObj, optionsObj.responds(to: NSSelectorFromString("modes")),
                  let modes = optionsObj.value(forKey: "modes") as? [String: Any],
                  let enhancement = modes["context_enhancement"] as? String else {
                return false
            }
            return enhancement.uppercased() == "RECOMMENDATION"
        }()

        let restrictionsObj = safeValue("restrictions") as AnyObject?
        let disallowSeeking = safeBool(on: restrictionsObj, key: "disallowSeeking") ?? false
        let disallowSkipNext = safeBool(on: restrictionsObj, key: "disallowSkippingToNextTrack") ?? false
        let disallowSkipPrev = safeBool(on: restrictionsObj, key: "disallowSkippingToPreviousTrack") ?? false
        let disallowShuffle = safeBool(on: restrictionsObj, key: "disallowTogglingShuffle") ?? false
        let disallowRepCtx = safeBool(on: restrictionsObj, key: "disallowTogglingRepeatContext") ?? false
        let disallowRepTrk = safeBool(on: restrictionsObj, key: "disallowTogglingRepeatTrack") ?? false
        let disallowModes = safeBool(on: restrictionsObj, key: "disallowSettingModes") ?? false

        let upcomingExtracted = extractUpcomingTracks(from: safeValue("future"))

        let isNonTrackItem = trackId == nil && !uriString.isEmpty

        queue.async {
            let now = self.uptimeSec()
            let previousTrackId = self.lastTrackId
            let previousObservedTrackId = self.observedTrackId
            let previousEffectivePlaying = self.lastIsPlaying && !self.lastIsPaused && !self.lastIsBuffering
            let previousTitle = self.lastTrackTitle
            let previousArtist = self.lastArtistName
            let previousDuration = self.lastDurationMs
            let previousShuffling = self.lastIsShuffling
            let previousRepeatMode = self.lastRepeatMode
            let previousCanShuffle = self.lastCanToggleShuffle
            let previousCanRepCtx = self.lastCanToggleRepeatContext
            let previousCanRepTrk = self.lastCanToggleRepeatTrack
            let previousSmartShuffle = self.lastHasSmartShuffleMode
            let previousArtworkURL = self.lastArtworkURL
            let previousSaveTrackURI = self.lastSaveTrackURI
            let previousUpcoming = self.lastUpcomingTracks

            let speed = (rawSpeed?.isFinite == true) ? rawSpeed! : self.lastPlaybackSpeed
            let isPlaying = rawIsPlaying ?? self.lastIsPlaying
            let isPaused = rawIsPaused ?? !isPlaying
            let isBuffering = rawIsBuffering ?? false
            let effectivelyPlaying = isPlaying && !isPaused && !isBuffering && speed > 0.001

            self.lastPlaybackSpeed = speed
            self.lastIsPlaying = isPlaying
            self.lastIsPaused = isPaused
            self.lastIsBuffering = isBuffering

            if let rawShuffling {
                self.lastIsShuffling = rawShuffling
            }
            if rawRepeatingTrack != nil || rawRepeatingContext != nil {
                if rawRepeatingTrack == true {
                    self.lastRepeatMode = .track
                } else if rawRepeatingContext == true {
                    self.lastRepeatMode = .context
                } else {
                    self.lastRepeatMode = .off
                }
            }
            self.lastCanSeek = !disallowSeeking
            self.lastCanSkipNext = !disallowSkipNext
            self.lastCanSkipPrevious = !disallowSkipPrev
            self.lastCanToggleShuffle = !disallowShuffle
            self.lastCanToggleRepeatContext = !disallowRepCtx
            self.lastCanToggleRepeatTrack = !disallowRepTrk
            self.lastCanSetModes = !disallowModes
            self.lastHasSmartShuffleMode = rawHasSmartShuffle
            // Keep the full SPTPlayerQueue list intact once received; only use state.future (2-track cap)
            // as an initial fallback before the first full queue update arrives.
            if let upcomingExtracted, !self.hasReceivedFullQueue {
                self.lastUpcomingTracks = upcomingExtracted.snapshots
                self.lastUpcomingTrackObjects = upcomingExtracted.objects
            }

            if effectivelyPlaying {
                if self.playingStartedStamp == 0 {
                    self.playingStartedStamp = now
                }
            } else {
                self.playingStartedStamp = 0
                self.optimisticSeekHoldTargetSec = nil
                self.optimisticSeekHoldDeadline = 0
            }

            if let trackId = trackId, !trackId.isEmpty {
                if self.observedTrackId != trackId {
                    self.optimisticSeekTargetSec = nil
                    self.optimisticSeekDeadline = 0
                    self.optimisticSeekHoldTargetSec = nil
                    self.optimisticSeekHoldDeadline = 0
                    self.playingStartedStamp = effectivelyPlaying ? now : 0
                }
                self.lastTrackId = trackId
                self.observedTrackId = trackId
            } else if isNonTrackItem {
                self.lastTrackId = nil
                self.observedTrackId = nil
                self.optimisticSeekTargetSec = nil
                self.optimisticSeekDeadline = 0
                self.optimisticSeekHoldTargetSec = nil
                self.optimisticSeekHoldDeadline = 0
                self.playingStartedStamp = 0
            }

            if let pos = rawPosition, pos.isFinite, pos >= 0 {
                // SPTPlayerState.position already accounts for elapsed time since state.timestamp.
                let compensatedPos = min(pos, 86_400.0 * 7.0)
                let trackChangedHere = (trackId != nil && !trackId!.isEmpty && previousObservedTrackId != trackId) || isNonTrackItem
                if let seekTarget = self.optimisticSeekTargetSec, now < self.optimisticSeekDeadline {
                    // Accept the callback once it converges near the user's requested seek target.
                    if abs(compensatedPos - seekTarget) <= 1.2 {
                        self.optimisticSeekTargetSec = nil
                        self.optimisticSeekDeadline = 0
                        self.lastPosition = compensatedPos
                        self.lastPositionStamp = now
                    }
                } else {
                    self.optimisticSeekTargetSec = nil
                    let continuousPlay = effectivelyPlaying
                        && previousEffectivePlaying
                        && !trackChangedHere
                        && self.lastPositionStamp > 0
                    let currentEst = self.extrapolatedPositionSecLocked(now: now)
                    self.lastPosition = KaraokeClockStabilizer.reconcile(
                        reportedPositionSec: compensatedPos,
                        extrapolatedPositionSec: currentEst,
                        isContinuouslyPlaying: continuousPlay
                    )
                    self.lastPositionStamp = now
                }
            }

            if let dur = rawDuration, dur.isFinite, dur > 0 {
                // SPTPlayerState.duration is in seconds (or ms if unusually large).
                self.lastDurationMs = dur > 10_000
                    ? Self.safeIntMs(fromMilliseconds: dur)
                    : Self.safeIntMs(fromSeconds: dur)
            } else if self.observedTrackId != previousObservedTrackId {
                self.lastDurationMs = 0
            }

            if !extractedMeta.title.isEmpty {
                self.lastTrackTitle = extractedMeta.title
            } else if self.observedTrackId != previousObservedTrackId {
                self.lastTrackTitle = ""
            }

            if !extractedMeta.artist.isEmpty {
                self.lastArtistName = extractedMeta.artist
            } else if self.observedTrackId != previousObservedTrackId {
                self.lastArtistName = ""
            }

            if !extractedMeta.album.isEmpty {
                self.lastAlbumName = extractedMeta.album
            } else if self.observedTrackId != previousObservedTrackId {
                self.lastAlbumName = ""
            }

            if let albumURI = extractedMeta.albumURI {
                self.lastAlbumURI = albumURI
            } else if self.observedTrackId != previousObservedTrackId {
                self.lastAlbumURI = nil
            }
            if let artistURI = extractedMeta.artistURI {
                self.lastArtistURI = artistURI
            } else if self.observedTrackId != previousObservedTrackId {
                self.lastArtistURI = nil
            }
            if let artworkURL = extractedMeta.artworkURL {
                self.lastArtworkURL = artworkURL
            } else if self.observedTrackId != previousObservedTrackId {
                self.lastArtworkURL = nil
            }
            if let saveURI = extractedMeta.saveTrackURI {
                self.lastSaveTrackURI = saveURI
            } else if let trackId = self.observedTrackId {
                self.lastSaveTrackURI = "spotify:track:\(trackId)"
            } else if self.observedTrackId != previousObservedTrackId {
                self.lastSaveTrackURI = nil
            }
            self.lastIsExplicit = extractedMeta.isExplicit
            self.lastIsPodcast = extractedMeta.isPodcast || uriString.hasPrefix("spotify:episode:") || uriString.hasPrefix("spotify:show:")
            self.lastIsMusicVideo = extractedMeta.isMusicVideo

            let trackChanged = self.lastTrackId != previousTrackId || self.observedTrackId != previousObservedTrackId
            let stateChanged = trackChanged
                || effectivelyPlaying != previousEffectivePlaying
                || self.lastTrackTitle != previousTitle
                || self.lastArtistName != previousArtist
                || self.lastDurationMs != previousDuration
                || self.lastIsShuffling != previousShuffling
                || self.lastRepeatMode != previousRepeatMode
                || self.lastCanToggleShuffle != previousCanShuffle
                || self.lastCanToggleRepeatContext != previousCanRepCtx
                || self.lastCanToggleRepeatTrack != previousCanRepTrk
                || self.lastHasSmartShuffleMode != previousSmartShuffle
                || self.lastArtworkURL != previousArtworkURL
                || self.lastSaveTrackURI != previousSaveTrackURI
                || self.lastUpcomingTracks != previousUpcoming

            if trackChanged || self.lastIsShuffling != previousShuffling || self.lastRepeatMode != previousRepeatMode {
                DispatchQueue.main.async {
                    self.refreshFullQueueIfNeeded(force: false)
                }
            }
            if trackChanged {
                KaraokeLyricsStore.shared.notify()
            }
            if stateChanged {
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
                }
            }
            if let trackId = self.observedTrackId, trackId != previousObservedTrackId {
                publishSavedLyrics(trackId: trackId)
            }
        }
    }

    func applyOptimisticSeek(toMs targetMs: Int) {
        let clampedSec = max(0.0, Double(targetMs) / 1000.0)
        queue.async {
            let now = self.uptimeSec()
            self.lastPosition = clampedSec
            self.lastPositionStamp = now
            self.optimisticSeekTargetSec = clampedSec
            self.optimisticSeekDeadline = now + 0.75

            let latency = self.stepAudioLatencySecLocked(now: now)
            if latency > 0.15 {
                self.optimisticSeekHoldTargetSec = clampedSec
                self.optimisticSeekHoldDeadline = now + latency + 0.65
            } else {
                self.optimisticSeekHoldTargetSec = nil
                self.optimisticSeekHoldDeadline = 0
            }

            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
            }
        }
    }

    func clearOptimisticSeek() {
        queue.async {
            self.optimisticSeekTargetSec = nil
            self.optimisticSeekDeadline = 0
            self.optimisticSeekHoldTargetSec = nil
            self.optimisticSeekHoldDeadline = 0
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
            }
        }
    }

    func applyOptimisticPaused(_ paused: Bool) {
        queue.async {
            let now = self.uptimeSec()
            let currentSec = self.extrapolatedPositionSecLocked(now: now)
            self.lastPosition = currentSec
            self.lastPositionStamp = now
            self.lastIsPaused = paused
            self.lastIsPlaying = !paused
            self.playingStartedStamp = paused ? 0 : now
            self.optimisticSeekHoldTargetSec = nil
            self.optimisticSeekHoldDeadline = 0
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
            }
        }
    }

    func applyOptimisticShuffle(_ shuffling: Bool) {
        queue.async {
            guard self.lastIsShuffling != shuffling else { return }
            self.lastIsShuffling = shuffling
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
            }
        }
    }

    func applyOptimisticRepeatMode(_ mode: KaraokeRepeatMode) {
        queue.async {
            guard self.lastRepeatMode != mode else { return }
            self.lastRepeatMode = mode
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .eeveeKaraokePlaybackStateChanged, object: nil)
            }
        }
    }

    /// A lyrics request names the playing track only while the player observer has reported
    /// none: Spotify also asks lyrics for the songs around the playing one.
    func updateTrackIdFromLyricsFetch(_ trackId: String) {
        guard !trackId.isEmpty else { return }
        queue.async {
            guard self.lastTrackId != trackId else { return }
            self.lastTrackId = trackId
            if self.observedTrackId == nil { KaraokeLyricsStore.shared.notify() }
        }
    }

    /// High-precision interpolated playback position in milliseconds, automatically compensated
    /// for AirPlay (HomePod) and Bluetooth acoustic output latency.
    func currentPositionMs() -> Int {
        Self.safeIntMs(fromMilliseconds: currentPositionMsPrecise())
    }

    /// Sub-millisecond continuous playback position for jitter-free 120Hz glyph sweeps & springs.
    func currentPositionMsPrecise() -> Double {
        queue.sync {
            let sec = compensatedPositionSecLocked(now: uptimeSec())
            guard sec.isFinite else { return 0.0 }
            return max(0.0, sec) * 1000.0
        }
    }

    /// Snapshot used by the lyrics header, progress bar, and playback controls.
    func snapshot() -> KaraokePlaybackSnapshot {
        let base: KaraokePlaybackSnapshot = queue.sync {
            let sec = compensatedPositionSecLocked(now: uptimeSec())
            return KaraokePlaybackSnapshot(
                trackId: observedTrackId ?? lastTrackId,
                trackTitle: lastTrackTitle,
                artistName: lastArtistName,
                albumName: lastAlbumName,
                albumURI: lastAlbumURI,
                artistURI: lastArtistURI,
                artworkURL: lastArtworkURL,
                saveTrackURI: lastSaveTrackURI,
                isExplicit: lastIsExplicit,
                isPodcast: lastIsPodcast,
                isMusicVideo: lastIsMusicVideo,
                positionMs: Self.safeIntMs(fromSeconds: sec),
                durationMs: lastDurationMs,
                isPlaying: lastIsPlaying,
                isPaused: lastIsPaused,
                isBuffering: lastIsBuffering,
                playbackSpeed: lastPlaybackSpeed,
                isShuffling: lastIsShuffling,
                repeatMode: lastRepeatMode,
                canSeek: lastCanSeek,
                canSkipNext: lastCanSkipNext,
                canSkipPrevious: lastCanSkipPrevious,
                canToggleShuffle: lastCanToggleShuffle,
                canToggleRepeatContext: lastCanToggleRepeatContext,
                canToggleRepeatTrack: lastCanToggleRepeatTrack,
                canSetModes: lastCanSetModes,
                hasSmartShuffleMode: lastHasSmartShuffleMode,
                upcomingTracks: lastUpcomingTracks
            )
        }

        // Fill any missing title/artist/duration from MPNowPlayingInfoCenter on the main thread only.
        guard Thread.isMainThread,
              base.trackTitle.isEmpty || base.artistName.isEmpty || base.durationMs <= 0 else {
            return base
        }
        var enriched = base
        if let info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
            if enriched.trackTitle.isEmpty, let title = info[MPMediaItemPropertyTitle] as? String {
                enriched.trackTitle = title
            }
            if enriched.artistName.isEmpty, let artist = info[MPMediaItemPropertyArtist] as? String {
                enriched.artistName = artist
            }
            if enriched.albumName.isEmpty, let album = info[MPMediaItemPropertyAlbumTitle] as? String {
                enriched.albumName = album
            }
            if enriched.durationMs <= 0, let dur = info[MPMediaItemPropertyPlaybackDuration] as? NSNumber, dur.doubleValue.isFinite, dur.doubleValue > 0 {
                enriched.durationMs = Self.safeIntMs(fromSeconds: dur.doubleValue)
            }
        }
        return enriched
    }

    func playerReportedTrackId() -> String? {
        queue.sync { observedTrackId }
    }

    func currentTrackId() -> String? {
        queue.sync { observedTrackId ?? lastTrackId }
    }

    func isPlaying() -> Bool {
        queue.sync { lastIsPlaying && !lastIsPaused && !lastIsBuffering && lastPlaybackSpeed > 0.001 }
    }

    private func stepAudioLatencySecLocked(now: TimeInterval) -> Double {
        let effectivePlaying = lastIsPlaying && !lastIsPaused && !lastIsBuffering && lastPlaybackSpeed > 0.001
        let continuousPlayingSec = (effectivePlaying && playingStartedStamp > 0) ? max(0.0, now - playingStartedStamp) : 0.0
        let targetLatency = KaraokeAudioLatencyMonitor.shared.effectiveLatencySeconds(
            isTrackPlaying: effectivePlaying,
            continuousPlayingSec: continuousPlayingSec,
            nowUptime: now
        )
        if lastLatencyRampStamp == 0 {
            smoothedAudioLatencySec = targetLatency
            lastLatencyRampStamp = now
            return smoothedAudioLatencySec
        }
        let dt = max(0.0, min(0.25, now - lastLatencyRampStamp))
        lastLatencyRampStamp = now
        let maxStep = 6.0 * dt
        let delta = targetLatency - smoothedAudioLatencySec
        if abs(delta) <= maxStep {
            smoothedAudioLatencySec = targetLatency
        } else {
            smoothedAudioLatencySec += delta > 0 ? maxStep : -maxStep
        }
        return smoothedAudioLatencySec
    }

    private func compensatedPositionSecLocked(now: TimeInterval) -> Double {
        let rawSec = extrapolatedPositionSecLocked(now: now)
        let appliedLatency = stepAudioLatencySecLocked(now: now)
        let compensated = max(0.0, rawSec - appliedLatency)

        if let holdTarget = optimisticSeekHoldTargetSec {
            if now >= optimisticSeekHoldDeadline || compensated >= holdTarget - 0.12 {
                optimisticSeekHoldTargetSec = nil
                optimisticSeekHoldDeadline = 0
                return compensated
            }
            return holdTarget
        }

        return compensated
    }

    private func extrapolatedPositionSecLocked(now: TimeInterval) -> Double {
        let effectivePlaying = lastIsPlaying && !lastIsPaused && !lastIsBuffering && lastPlaybackSpeed > 0.001
        let elapsed = (lastPositionStamp == 0) ? 0 : max(0, now - lastPositionStamp)
        let est = effectivePlaying ? (lastPosition + elapsed * lastPlaybackSpeed) : lastPosition
        if lastDurationMs > 0 {
            return min(est, Double(lastDurationMs) / 1000.0)
        }
        return est
    }

    private struct ExtractedTrackMetadata {
        var title: String = ""
        var artist: String = ""
        var album: String = ""
        var albumURI: String?
        var artistURI: String?
        var artworkURL: String?
        var saveTrackURI: String?
        var isExplicit: Bool = false
        var isPodcast: Bool = false
        var isMusicVideo: Bool = false
    }

    private func safeBool(on object: AnyObject?, key: String) -> Bool? {
        guard let object, object.responds(to: NSSelectorFromString(key)) else { return nil }
        return (object.value(forKey: key) as? NSNumber)?.boolValue
    }

    private func safeURIString(on object: AnyObject?, key: String) -> String? {
        guard let object, object.responds(to: NSSelectorFromString(key)) else { return nil }
        let raw = object.value(forKey: key)
        if let url = raw as? URL {
            let s = url.absoluteString
            return s.isEmpty ? nil : s
        }
        if let str = raw as? String, !str.isEmpty {
            return str
        }
        return nil
    }

    private func resolveArtworkURLString(from trackObj: AnyObject, metadata: [String: Any]?) -> String? {
        for key in ["spt_coverArtURLXLarge", "spt_coverArtURLLarge", "spt_coverArtURL", "imageURL"] {
            if let resolved = normalizeSpotifyImageURL(safeURIString(on: trackObj, key: key)) {
                return resolved
            }
        }
        if let metadata {
            for key in ["image_xlarge_url", "image_large_url", "image_url", "image_small_url"] {
                if let raw = metadata[key] as? String,
                   let resolved = normalizeSpotifyImageURL(raw) {
                    return resolved
                }
            }
        }
        return nil
    }

    private func normalizeSpotifyImageURL(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return raw
        }
        if raw.hasPrefix("spotify:image:") {
            let imageId = String(raw.dropFirst("spotify:image:".count))
            guard !imageId.isEmpty else { return nil }
            return "https://i.scdn.co/image/\(imageId)"
        }
        return nil
    }

    private func extractUpcomingTracks(
        from rawFuture: Any?,
        maxCount: Int = 120
    ) -> (snapshots: [KaraokeUpcomingTrackSnapshot], objects: [AnyObject])? {
        guard let array = rawFuture as? [AnyObject] else { return nil }
        var snapshots: [KaraokeUpcomingTrackSnapshot] = []
        var objects: [AnyObject] = []
        let limit = min(max(1, maxCount), array.count)
        snapshots.reserveCapacity(limit)
        objects.reserveCapacity(limit)
        for item in array {
            if snapshots.count >= limit { break }
            if safeBool(on: item, key: "spt_isHidden") == true
                || safeBool(on: item, key: "spt_trackIsDelimiter") == true
                || safeBool(on: item, key: "spt_trackIsMetaTrack") == true
                || safeBool(on: item, key: "spt_isAdvertisement") == true {
                continue
            }
            let meta = extractTrackMetadata(from: item)
            guard !meta.title.isEmpty else { continue }
            let uri = safeURIString(on: item, key: "URI") ?? ""
            let uid = safeURIString(on: item, key: "UID")
            let tid: String? = uri.hasPrefix("spotify:track:")
                ? String(uri.dropFirst("spotify:track:".count))
                : nil
            let manuallyQueued = (safeBool(on: item, key: "spt_wasManuallyQueued") == true)
                || (safeBool(on: item, key: "spt_isQueued") == true)
                || (safeURIString(on: item, key: "provider") == "queue")
            snapshots.append(KaraokeUpcomingTrackSnapshot(
                trackId: tid,
                trackURI: uri,
                uid: uid,
                title: meta.title,
                artist: meta.artist,
                artworkURL: meta.artworkURL,
                isManuallyQueued: manuallyQueued
            ))
            objects.append(item)
        }
        return (snapshots, objects)
    }

    private func extractTrackMetadata(from trackObj: AnyObject?) -> ExtractedTrackMetadata {
        guard let trackObj else { return ExtractedTrackMetadata() }
        var out = ExtractedTrackMetadata()
        var metadataDict: [String: Any]?

        if trackObj.responds(to: NSSelectorFromString("metadata")),
           let meta = trackObj.value(forKey: "metadata") as? [String: Any] {
            metadataDict = meta
            if let t = meta["title"] as? String { out.title = t }
            if let a = meta["artist_name"] as? String { out.artist = a }
            if let al = meta["album_title"] as? String { out.album = al }
            if let albumUri = meta["album_uri"] as? String, !albumUri.isEmpty { out.albumURI = albumUri }
            if let artistUri = meta["artist_uri"] as? String, !artistUri.isEmpty { out.artistURI = artistUri }
            if let explicitStr = meta["is_explicit"] as? String {
                out.isExplicit = (explicitStr == "true" || explicitStr == "1")
            }
        }
        if out.title.isEmpty, trackObj.responds(to: NSSelectorFromString("trackTitle")),
           let t = trackObj.value(forKey: "trackTitle") as? String {
            out.title = t
        }
        if trackObj.responds(to: NSSelectorFromString("spt_artistsString")),
           let multi = trackObj.value(forKey: "spt_artistsString") as? String,
           !multi.isEmpty {
            out.artist = multi
        }
        if out.artist.isEmpty, trackObj.responds(to: NSSelectorFromString("artistTitle")),
           let a = trackObj.value(forKey: "artistTitle") as? String {
            out.artist = a
        }
        if out.artist.isEmpty, trackObj.responds(to: NSSelectorFromString("artistName")),
           let a = trackObj.value(forKey: "artistName") as? String {
            out.artist = a
        }
        if out.album.isEmpty, trackObj.responds(to: NSSelectorFromString("albumTitle")),
           let al = trackObj.value(forKey: "albumTitle") as? String {
            out.album = al
        }
        if out.albumURI == nil {
            out.albumURI = safeURIString(on: trackObj, key: "albumURI")
        }
        if out.artistURI == nil {
            out.artistURI = safeURIString(on: trackObj, key: "artistURI")
        }
        out.saveTrackURI = safeURIString(on: trackObj, key: "spt_saveTrackURI")
        out.artworkURL = resolveArtworkURLString(from: trackObj, metadata: metadataDict)
        if !out.isExplicit, let exp = safeBool(on: trackObj, key: "spt_isExplicit") {
            out.isExplicit = exp
        }
        let isPod = safeBool(on: trackObj, key: "isPodcast") ?? false
        let isAudio = safeBool(on: trackObj, key: "isAudiobook") ?? false
        out.isPodcast = isPod || isAudio
        let isMV = safeBool(on: trackObj, key: "isMusicVideo") ?? false
        let isVid = safeBool(on: trackObj, key: "spt_isVideo") ?? false
        out.isMusicVideo = isMV || isVid
        return out
    }

    private func uptimeSec() -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }
}
