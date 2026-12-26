import Darwin
import EeveeSpotifyC
import Foundation
import ObjectiveC.runtime
import UIKit

extension Notification.Name {
    static let eeveeSleepTimerChanged = Notification.Name("EeveeSleepTimerChanged")
}

enum PlayerSleepTimerMode: Equatable {
    case off
    case countdown(endDate: Date)
    case endOfTrack(trackId: String?)
}

/// Self-contained local sleep timer for the custom player.
/// Pauses playback cleanly when a duration expires or when the current track finishes.
final class PlayerSleepTimer {
    static let shared = PlayerSleepTimer()

    private(set) var mode: PlayerSleepTimerMode = .off
    private var timer: Timer?
    private var trackObserver: NSObjectProtocol?

    private init() {}

    var isActive: Bool {
        if case .off = mode { return false }
        return true
    }

    var remainingMinutesText: String? {
        switch mode {
        case .off:
            return nil
        case .endOfTrack:
            return "player_sleep_end_of_track".localized
        case .countdown(let endDate):
            let remaining = max(0, Int(ceil(endDate.timeIntervalSinceNow / 60.0)))
            return remaining > 0 ? "player_sleep_minutes_short".localizeWithFormat(remaining) : nil
        }
    }

    func setMinutes(_ minutes: Int) {
        cancel(notify: false)
        guard minutes > 0 else {
            notifyChanged()
            return
        }
        let endDate = Date().addingTimeInterval(TimeInterval(minutes * 60))
        mode = .countdown(endDate: endDate)
        let t = Timer.scheduledTimer(withTimeInterval: TimeInterval(minutes * 60), repeats: false) { [weak self] _ in
            self?.triggerPauseAndClear()
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        notifyChanged()
    }

    func setEndOfTrack() {
        cancel(notify: false)
        let currentTrack = KaraokePlaybackTracker.shared.currentTrackId()
        mode = .endOfTrack(trackId: currentTrack)
        trackObserver = NotificationCenter.default.addObserver(
            forName: .eeveeKaraokePlaybackStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, case .endOfTrack(let initialTrackId) = self.mode else { return }
            let nowTrackId = KaraokePlaybackTracker.shared.currentTrackId()
            if let initialTrackId, let nowTrackId, nowTrackId != initialTrackId {
                self.triggerPauseAndClear()
            }
        }
        notifyChanged()
    }

    func cancel(notify: Bool = true) {
        timer?.invalidate()
        timer = nil
        if let observer = trackObserver {
            NotificationCenter.default.removeObserver(observer)
            trackObserver = nil
        }
        mode = .off
        if notify {
            notifyChanged()
        }
    }

    private func triggerPauseAndClear() {
        cancel(notify: true)
        KaraokePlaybackController.shared.setPaused(true)
    }

    private func notifyChanged() {
        NotificationCenter.default.post(name: .eeveeSleepTimerChanged, object: nil)
    }
}

@objc private protocol KaraokeNowPlayingController {
    func seekForwardBySeconds(_ seconds: Double)
    func seekBackwardBySeconds(_ seconds: Double)
    func skipToNextWhileDragging(_ dragging: Bool)
    func skipToPreviousWhileDragging(_ dragging: Bool)
    func setPaused(_ paused: Bool)
    var isPaused: Bool { get }
    var seekingAllowed: Bool { get }
}

/// Unified playback controller bridge for the Apple Music-style lyrics view.
/// Drives absolute seeking, play/pause, and track skipping using Spotify's live
/// player objects with graceful fallbacks.
final class KaraokePlaybackController {
    static let shared = KaraokePlaybackController()

    private let dispatcherLock = NSLock()
    private weak var capturedLinkDispatcher: NSObject?

    private init() {}

    func registerLinkDispatcher(_ dispatcher: NSObject) {
        dispatcherLock.lock()
        if capturedLinkDispatcher !== dispatcher {
            capturedLinkDispatcher = dispatcher
        }
        dispatcherLock.unlock()
    }

    @discardableResult
    func openInternalURI(_ uriString: String) -> Bool {
        guard let url = URL(string: uriString) else { return false }
        dispatcherLock.lock()
        let dispatcher = capturedLinkDispatcher
        dispatcherLock.unlock()
        guard let dispatcher else { return false }
        return EeveeInvokeOpenInternalURI(dispatcher, url)
    }

    @discardableResult
    func seek(toMs targetMs: Int) -> Bool {
        let clampedMs = max(0, targetMs)
        let targetSec = Double(clampedMs) / 1000.0
        let previousSec = Double(KaraokePlaybackTracker.shared.currentPositionMs()) / 1000.0
        KaraokePlaybackTracker.shared.applyOptimisticSeek(toMs: clampedMs)

        // 1. Prefer SPTEsperantoPlayer 4-argument seek (verified on Spotify 9.1/9.2).
        if let player = KaraokePlaybackTracker.shared.activeEsperantoPlayer() {
            if EeveeInvokeSeekEsperanto(player, targetSec) {
                return true
            }
            if invokeSingleArgSeek(on: player, seconds: targetSec) {
                return true
            }
        }

        // 2. Fallback to SPTNowPlayingPlaybackControllerImplementation relative delta seek.
        if let controller = liveNowPlayingController() {
            if invokeSingleArgSeek(on: controller, seconds: targetSec) {
                return true
            }
            let delta = targetSec - previousSec
            let seekSel = NSSelectorFromString(delta >= 0 ? "seekForwardBySeconds:" : "seekBackwardBySeconds:")
            if controller.responds(to: NSSelectorFromString("seekingAllowed")),
               controller.responds(to: seekSel) {
                let typed = unsafeBitCast(controller, to: KaraokeNowPlayingController.self)
                if typed.seekingAllowed {
                    if delta >= 0 {
                        typed.seekForwardBySeconds(delta)
                    } else {
                        typed.seekBackwardBySeconds(-delta)
                    }
                    return true
                }
            }
        }

        KaraokePlaybackTracker.shared.clearOptimisticSeek()
        return false
    }

    @discardableResult
    func setPaused(_ paused: Bool) -> Bool {
        // 1. Prefer direct SPTEsperantoPlayer pause:/resume: (reliable on Spotify 9.2.6 even without native NPV on screen).
        if let player = KaraokePlaybackTracker.shared.activeEsperantoPlayer(),
           EeveeInvokeSetPausedEsperanto(player, paused) {
            KaraokePlaybackTracker.shared.applyOptimisticPaused(paused)
            return true
        }
        // 2. Fallback to legacy SPTNowPlayingPlaybackControllerImplementation.
        if let controller = liveNowPlayingController(),
           controller.responds(to: NSSelectorFromString("setPaused:")) {
            let typed = unsafeBitCast(controller, to: KaraokeNowPlayingController.self)
            typed.setPaused(paused)
            KaraokePlaybackTracker.shared.applyOptimisticPaused(paused)
            return true
        }
        return false
    }

    @discardableResult
    func togglePlayPause() -> Bool {
        let nextPaused = KaraokePlaybackTracker.shared.isPlaying()
        if setPaused(nextPaused) {
            return true
        }
        return fireNativeButton(accessibilityIdentifier: "SPTNowPlayingPlayButton")
    }

    enum ShuffleToggleOutcome: Equatable {
        case updated(Bool)
        case restricted
        case failed
    }

    enum RepeatCycleOutcome: Equatable {
        case updated(KaraokeRepeatMode)
        case restricted
        case failed
    }

    @discardableResult
    func toggleShuffle(completion: ((ShuffleToggleOutcome) -> Void)? = nil) -> Bool {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        guard let player = KaraokePlaybackTracker.shared.commandEsperantoPlayer() else {
            completion?(.failed)
            return false
        }
        let next = !snap.isShuffling
        let clearSmartShuffle = snap.hasSmartShuffleMode && snap.canSetModes
        let shouldOptimisticallyUpdate = snap.canToggleShuffle
        if shouldOptimisticallyUpdate {
            KaraokePlaybackTracker.shared.applyOptimisticShuffle(next)
        }

        let invoked = EeveeInvokeSetShufflingEsperanto(player, next, clearSmartShuffle) { ok, errorDesc in
            if ok {
                KaraokePlaybackTracker.shared.applyOptimisticShuffle(next)
                KaraokePlaybackTracker.shared.refreshFullQueueIfNeeded(force: true)
                completion?(.updated(next))
            } else {
                writeDebugLog("[Player] toggleShuffle(\(next)) rejected: \(errorDesc ?? "unknown") (canToggleShuffle=\(snap.canToggleShuffle))")
                KaraokePlaybackTracker.shared.refreshStateFromPlayer()
                completion?(snap.canToggleShuffle ? .failed : .restricted)
            }
        }
        if !invoked {
            if shouldOptimisticallyUpdate {
                KaraokePlaybackTracker.shared.refreshStateFromPlayer()
            }
            completion?(.failed)
            return false
        }
        return true
    }

    @discardableResult
    func cycleRepeatMode(completion: ((RepeatCycleOutcome) -> Void)? = nil) -> Bool {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        guard let player = KaraokePlaybackTracker.shared.commandEsperantoPlayer() else {
            completion?(.failed)
            return false
        }

        let allowContext: Bool
        let allowTrack: Bool
        let next: KaraokeRepeatMode
        let shouldOptimisticallyUpdate: Bool

        if snap.canToggleRepeat {
            allowContext = snap.canToggleRepeatContext
            allowTrack = snap.canToggleRepeatTrack
            next = AppleMusicPlayerPolicy.nextRepeatMode(
                from: snap.repeatMode,
                canRepeatContext: allowContext,
                canRepeatTrack: allowTrack
            )
            shouldOptimisticallyUpdate = true
        } else {
            // Even if restrictions report both disallowed, probe track repeat / off cleanly without
            // flashing an optimistic state so true rejections show a clear restricted cue.
            allowContext = false
            allowTrack = true
            next = (snap.repeatMode == .off) ? .track : .off
            shouldOptimisticallyUpdate = false
        }

        if shouldOptimisticallyUpdate {
            KaraokePlaybackTracker.shared.applyOptimisticRepeatMode(next)
        }

        let invoked = EeveeInvokeSetRepeatEsperanto(player, next.rawValue, allowContext, allowTrack) { ok, errorDesc in
            if ok {
                KaraokePlaybackTracker.shared.applyOptimisticRepeatMode(next)
                KaraokePlaybackTracker.shared.refreshFullQueueIfNeeded(force: true)
                completion?(.updated(next))
            } else {
                writeDebugLog("[Player] cycleRepeat(\(next.rawValue)) rejected: \(errorDesc ?? "unknown") (ctx=\(snap.canToggleRepeatContext), trk=\(snap.canToggleRepeatTrack))")
                KaraokePlaybackTracker.shared.refreshStateFromPlayer()
                completion?(snap.canToggleRepeat ? .failed : .restricted)
            }
        }
        if !invoked {
            if shouldOptimisticallyUpdate {
                KaraokePlaybackTracker.shared.refreshStateFromPlayer()
            }
            completion?(.failed)
            return false
        }
        return true
    }

    @discardableResult
    func skipToUpcomingTrack(at index: Int, expectedURI: String? = nil) -> Bool {
        guard let player = KaraokePlaybackTracker.shared.activeEsperantoPlayer(),
              let trackObj = KaraokePlaybackTracker.shared.upcomingTrackObject(at: index, expectedURI: expectedURI) else {
            return false
        }
        return EeveeInvokeSkipToTrackEsperanto(player, trackObj)
    }

    @discardableResult
    func setTrackSaved(_ saved: Bool, uri: String, completion: ((Bool) -> Void)? = nil) -> Bool {
        EeveeCollectionSetTrackSaved(uri, saved, completion)
    }

    @discardableResult
    func skipToNext() -> Bool {
        if let controller = liveNowPlayingController(),
           controller.responds(to: NSSelectorFromString("skipToNextWhileDragging:")) {
            let typed = unsafeBitCast(controller, to: KaraokeNowPlayingController.self)
            typed.skipToNextWhileDragging(false)
            return true
        }
        if let player = KaraokePlaybackTracker.shared.activeEsperantoPlayer(),
           EeveeInvokeSkipEsperanto(player, true) {
            return true
        }
        return fireNativeButton(accessibilityIdentifier: "SPTNowPlayingNextTrackButton")
    }

    @discardableResult
    func skipToPrevious() -> Bool {
        // Apple Music behavior: if > 3s into track, restart current track first; otherwise skip previous.
        let currentMs = KaraokePlaybackTracker.shared.currentPositionMs()
        if currentMs > 3000 {
            return seek(toMs: 0)
        }
        if let controller = liveNowPlayingController(),
           controller.responds(to: NSSelectorFromString("skipToPreviousWhileDragging:")) {
            let typed = unsafeBitCast(controller, to: KaraokeNowPlayingController.self)
            typed.skipToPreviousWhileDragging(false)
            return true
        }
        if let player = KaraokePlaybackTracker.shared.activeEsperantoPlayer(),
           EeveeInvokeSkipEsperanto(player, false) {
            return true
        }
        return fireNativeButton(accessibilityIdentifier: "SPTNowPlayingPreviousTrackButton")
    }

    private func liveNowPlayingController() -> NSObject? {
        PlayerGestures.playback
    }

    private func invokeSingleArgSeek(on target: AnyObject, seconds: Double) -> Bool {
        guard let cls = object_getClass(target) else { return false }
        for name in ["seekTo:", "seekToPosition:", "seekToMs:"] {
            let sel = NSSelectorFromString(name)
            guard target.responds(to: sel), let method = class_getInstanceMethod(cls, sel) else {
                continue
            }
            let argType: String = {
                guard let raw = method_copyArgumentType(method, 2) else { return "?" }
                defer { free(raw) }
                return String(cString: raw)
            }()
            if argType == "d" {
                let arg = (name == "seekToMs:") ? (seconds * 1000.0) : seconds
                EeveeSBInvokeSeekDouble(target, sel, arg)
                return true
            }
            if ["q", "Q", "l", "L", "i", "I"].contains(argType) {
                let value = (name == "seekToMs:") ? Int64(seconds * 1000.0) : Int64(seconds)
                EeveeSBInvokeSeekInteger(target, sel, value)
                return true
            }
            continue
        }
        return false
    }

    private func fireNativeButton(accessibilityIdentifier id: String) -> Bool {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows {
                if let view = window.eeveeFirst(UIView.self, where: { $0.accessibilityIdentifier == id }),
                   EeveeFireTap(view) {
                    return true
                }
            }
        }
        return false
    }
}
