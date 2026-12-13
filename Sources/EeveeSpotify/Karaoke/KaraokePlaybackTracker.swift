import Foundation
import MediaPlayer
import ObjectiveC.runtime

extension Notification.Name {
    static let eeveeKaraokePlaybackStateChanged = Notification.Name("EeveeKaraokePlaybackStateChanged")
}

struct KaraokePlaybackSnapshot: Equatable {
    var trackId: String?
    var trackTitle: String
    var artistName: String
    var albumName: String
    var positionMs: Int
    var durationMs: Int
    var isPlaying: Bool
    var isPaused: Bool
    var isBuffering: Bool
    var playbackSpeed: Double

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
        // Pull initial state synchronously if available so opening the overlay immediately has metadata.
        let stateSel = NSSelectorFromString("state")
        if player.responds(to: stateSel),
           let stateObj = player.perform(stateSel)?.takeUnretainedValue() {
            processStateChange(state: stateObj)
        }
    }

    func activeEsperantoPlayer() -> AnyObject? {
        queue.sync { esperantoPlayerRef }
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

        let isNonTrackItem = trackId == nil && !uriString.isEmpty

        queue.async {
            let now = self.uptimeSec()
            let previousTrackId = self.lastTrackId
            let previousObservedTrackId = self.observedTrackId
            let previousEffectivePlaying = self.lastIsPlaying && !self.lastIsPaused && !self.lastIsBuffering
            let previousTitle = self.lastTrackTitle
            let previousArtist = self.lastArtistName
            let previousDuration = self.lastDurationMs

            let speed = (rawSpeed?.isFinite == true) ? rawSpeed! : self.lastPlaybackSpeed
            let isPlaying = rawIsPlaying ?? self.lastIsPlaying
            let isPaused = rawIsPaused ?? !isPlaying
            let isBuffering = rawIsBuffering ?? false
            let effectivelyPlaying = isPlaying && !isPaused && !isBuffering && speed > 0.001

            self.lastPlaybackSpeed = speed
            self.lastIsPlaying = isPlaying
            self.lastIsPaused = isPaused
            self.lastIsBuffering = isBuffering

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

            let trackChanged = self.lastTrackId != previousTrackId || self.observedTrackId != previousObservedTrackId
            let stateChanged = trackChanged
                || effectivelyPlaying != previousEffectivePlaying
                || self.lastTrackTitle != previousTitle
                || self.lastArtistName != previousArtist
                || self.lastDurationMs != previousDuration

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
                positionMs: Self.safeIntMs(fromSeconds: sec),
                durationMs: lastDurationMs,
                isPlaying: lastIsPlaying,
                isPaused: lastIsPaused,
                isBuffering: lastIsBuffering,
                playbackSpeed: lastPlaybackSpeed
            )
        }

        // Fill any missing title/artist/duration from MPNowPlayingInfoCenter.
        guard base.trackTitle.isEmpty || base.artistName.isEmpty || base.durationMs <= 0 else {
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

    private func extractTrackMetadata(from trackObj: AnyObject?) -> (title: String, artist: String, album: String) {
        guard let trackObj else { return ("", "", "") }
        var title = ""
        var artist = ""
        var album = ""

        if trackObj.responds(to: NSSelectorFromString("metadata")),
           let meta = trackObj.value(forKey: "metadata") as? [String: Any] {
            if let t = meta["title"] as? String { title = t }
            if let a = meta["artist_name"] as? String { artist = a }
            if let al = meta["album_title"] as? String { album = al }
        }
        if title.isEmpty, trackObj.responds(to: NSSelectorFromString("trackTitle")),
           let t = trackObj.value(forKey: "trackTitle") as? String {
            title = t
        }
        if artist.isEmpty, trackObj.responds(to: NSSelectorFromString("artistTitle")),
           let a = trackObj.value(forKey: "artistTitle") as? String {
            artist = a
        }
        if artist.isEmpty, trackObj.responds(to: NSSelectorFromString("artistName")),
           let a = trackObj.value(forKey: "artistName") as? String {
            artist = a
        }
        return (title, artist, album)
    }

    private func uptimeSec() -> TimeInterval {
        Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0
    }
}
