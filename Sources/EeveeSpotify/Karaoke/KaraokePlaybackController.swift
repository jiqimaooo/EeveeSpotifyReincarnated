import EeveeSpotifyC
import Foundation
import ObjectiveC.runtime
import UIKit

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

    private init() {}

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
    func togglePlayPause() -> Bool {
        if let controller = liveNowPlayingController(),
           controller.responds(to: NSSelectorFromString("isPaused")),
           controller.responds(to: NSSelectorFromString("setPaused:")) {
            let typed = unsafeBitCast(controller, to: KaraokeNowPlayingController.self)
            let nextPaused = !typed.isPaused
            typed.setPaused(nextPaused)
            KaraokePlaybackTracker.shared.applyOptimisticPaused(nextPaused)
            return true
        }
        return fireNativeButton(accessibilityIdentifier: "SPTNowPlayingPlayButton")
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
