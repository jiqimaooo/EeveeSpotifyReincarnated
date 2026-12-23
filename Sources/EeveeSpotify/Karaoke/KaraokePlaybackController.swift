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

    private weak var capturedLinkDispatcher: NSObject?
    private static let navigateShortSel = NSSelectorFromString("navigateToURI:options:interactionID:")
    private static let navigateFullSel = NSSelectorFromString("navigateToURI:options:reason:completionHandler:resultHandler:")

    private init() {}

    func registerLinkDispatcher(_ dispatcher: NSObject) {
        if capturedLinkDispatcher !== dispatcher {
            capturedLinkDispatcher = dispatcher
        }
    }

    @discardableResult
    func openInternalURI(_ uriString: String) -> Bool {
        guard let url = URL(string: uriString),
              let dispatcher = capturedLinkDispatcher else {
            return false
        }
        if dispatcher.responds(to: Self.navigateShortSel) {
            typealias Navigate = @convention(c) (NSObject, Selector, NSURL, Int64, AnyObject?) -> Void
            unsafeBitCast(dispatcher.method(for: Self.navigateShortSel), to: Navigate.self)(
                dispatcher, Self.navigateShortSel, url as NSURL, 0, nil
            )
            return true
        }
        if dispatcher.responds(to: Self.navigateFullSel) {
            let reason: AnyObject? = {
                guard let reasonClass = NSClassFromString("SPTUBINavigationReason") else { return nil }
                let allocSel = NSSelectorFromString("alloc")
                let initSel = NSSelectorFromString("initWithSourceApplication:interactionID:")
                guard reasonClass.responds(to: allocSel), reasonClass.instancesRespond(to: initSel) else { return nil }
                guard let msgSend = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "objc_msgSend") else { return nil }
                typealias AllocFn = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>
                let raw = unsafeBitCast(msgSend, to: AllocFn.self)(reasonClass, allocSel)
                typealias InitFn = @convention(c) (Unmanaged<AnyObject>, Selector, AnyObject?, AnyObject?) -> Unmanaged<AnyObject>?
                guard let result = unsafeBitCast(msgSend, to: InitFn.self)(raw, initSel, nil, nil) else { return nil }
                return result.takeRetainedValue()
            }()
            guard let reason else { return false }
            typealias Navigate = @convention(c) (NSObject, Selector, NSURL, Int64, AnyObject?, AnyObject?, AnyObject?) -> Void
            unsafeBitCast(dispatcher.method(for: Self.navigateFullSel), to: Navigate.self)(
                dispatcher, Self.navigateFullSel, url as NSURL, 0, reason, nil, nil
            )
            return true
        }
        return false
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

    @discardableResult
    func toggleShuffle() -> Bool {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        guard snap.canToggleShuffle else { return false }
        let next = !snap.isShuffling
        if let player = KaraokePlaybackTracker.shared.activeEsperantoPlayer(),
           EeveeInvokeSetShufflingEsperanto(player, next) {
            KaraokePlaybackTracker.shared.applyOptimisticShuffle(next)
            return true
        }
        return false
    }

    @discardableResult
    func cycleRepeatMode() -> Bool {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        guard snap.canToggleRepeat else { return false }
        let next = AppleMusicPlayerPolicy.nextRepeatMode(from: snap.repeatMode)
        if let player = KaraokePlaybackTracker.shared.activeEsperantoPlayer(),
           EeveeInvokeSetRepeatEsperanto(player, next.rawValue) {
            KaraokePlaybackTracker.shared.applyOptimisticRepeatMode(next)
            return true
        }
        return false
    }

    @discardableResult
    func skipToUpcomingTrack(at index: Int) -> Bool {
        guard let player = KaraokePlaybackTracker.shared.activeEsperantoPlayer(),
              let trackObj = KaraokePlaybackTracker.shared.upcomingTrackObject(at: index) else {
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
