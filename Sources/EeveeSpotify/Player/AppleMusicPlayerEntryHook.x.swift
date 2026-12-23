import EeveeSpotifyC
import Foundation
import ObjectiveC.runtime
import Orion
import UIKit

struct AppleMusicPlayerBarTapGroup: HookGroup {}
struct AppleMusicPlayerPanGroup: HookGroup {}
struct AppleMusicPlayerManagerGroup: HookGroup {}
struct AppleMusicPlayerLinkCaptureGroup: HookGroup {}
struct EeveeImageLoaderCacheGroup: HookGroup {}

/// Passively mirrors album artwork loaded by Spotify's own `SPTImageLoaderImplementation`
/// (which already uses Spotify's local disk/offline cache and proxy stack) into `EeveeArtworkCache`
/// so tracks viewed anywhere in Spotify appear instantaneously in our player and queue.
class EeveeImageLoaderCacheHook: ClassHook<NSObject> {
    typealias Group = EeveeImageLoaderCacheGroup
    static let targetName = "SPTImageLoaderImplementation"

    // Verified on Spotify 9.2.6: v48@0:8@16@24@32@40 (startTime is NSDate *, NOT Double).
    func dispatchSuccessCallbackWithImage(
        _ image: UIImage?,
        forURL url: NSURL?,
        startTime: AnyObject?,
        context: AnyObject?
    ) {
        orig.dispatchSuccessCallbackWithImage(image, forURL: url, startTime: startTime, context: context)
        guard let image, let rawURL = url?.absoluteString, !rawURL.isEmpty else { return }
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        guard w.isFinite, h.isFinite, w >= 120, h >= 120, abs(w - h) <= max(w, h) * 0.15 else { return }
        let lower = rawURL.lowercased()
        guard lower.hasPrefix("spotify:image:")
            || lower.contains("scdn.co/image/")
            || lower.contains("spotifycdn.com") else {
            return
        }
        EeveeArtworkCache.shared.store(image, urlString: rawURL, trackId: nil, notify: true)
    }
}

private func isPureNowPlayingURI(_ uri: NSURL?) -> Bool {
    guard let raw = uri?.absoluteString?.lowercased(), !raw.isEmpty else { return false }
    // Intercept only the root Now Playing route; preserve sub-routes like spotify:now-playing:queue.
    return raw == "spotify:now-playing" || raw.hasPrefix("spotify:now-playing?")
}

@available(iOS 15.0, *)
private func presentUnifiedPlayerOnMain(from host: UIViewController? = nil) {
    if Thread.isMainThread {
        AppleMusicPlayerPresenter.present(initialMode: .nowPlaying, from: host)
    } else {
        DispatchQueue.main.async {
            AppleMusicPlayerPresenter.present(initialMode: .nowPlaying, from: host)
        }
    }
}

/// Primary tap gate: intercepts tapping the mini Now Playing bar on Spotify 9.2.6+
/// and opens the unified Apple Music-style player directly with zero native flash.
class AppleMusicNowPlayingBarTapHook: ClassHook<UIViewController> {
    typealias Group = AppleMusicPlayerBarTapGroup
    static let targetName = "_TtC18NowPlaying_BarImpl27NowPlayingBarViewController"

    func didPerformTap() {
        if #available(iOS 15.0, *),
           AppleMusicPlayerPresenter.shouldInterceptNowPlayingForCurrentTrack() {
            if #available(iOS 26.0, *), GlassDockCollapse.isCollapsed {
                GlassDockCollapse.setCollapsed(false, animated: false)
            }
            presentUnifiedPlayerOnMain()
            return
        }
        orig.didPerformTap()
    }
}

/// Swipe-up gate: intercepts dragging up on the mini Now Playing bar so it launches
/// the unified Apple Music player cleanly instead of starting Spotify's native sheet transition.
class AppleMusicCompactPresentPanHook: ClassHook<NSObject> {
    typealias Group = AppleMusicPlayerPanGroup
    static let targetName = "_TtC19MainUI_TabBarUIImpl25CompactGestureCoordinator"

    func handlePresentPan(_ recognizer: UIPanGestureRecognizer) {
        if #available(iOS 15.0, *),
           AppleMusicPlayerPresenter.shouldInterceptNowPlayingForCurrentTrack() {
            if recognizer.state == .began || recognizer.state == .changed {
                let velocityY = recognizer.velocity(in: recognizer.view).y
                let translationY = recognizer.translation(in: recognizer.view).y
                if recognizer.state == .began || velocityY < -120 || translationY < -14 {
                    if #available(iOS 26.0, *), GlassDockCollapse.isCollapsed {
                        GlassDockCollapse.setCollapsed(false, animated: false)
                    }
                    recognizer.isEnabled = false
                    recognizer.isEnabled = true
                    presentUnifiedPlayerOnMain()
                }
            }
            return
        }
        orig.handlePresentPan(recognizer)
    }
}

/// Captures Spotify's NowPlayingManagerImplementation for the native escape hatch and
/// intercepts programmatic `setNowPlayingUIVisibleWithNavigationReason:completion:` calls.
class AppleMusicNowPlayingManagerHook: ClassHook<NSObject> {
    typealias Group = AppleMusicPlayerManagerGroup
    static let targetName = "_TtC19NowPlaying_ViewImpl31NowPlayingManagerImplementation"

    // Verified on Spotify 9.2.6: v32@0:8@"SPTUBINavigationReason"16@?<v@?>24
    func setNowPlayingUIVisibleWithNavigationReason(
        _ reason: AnyObject?,
        completion: (@convention(block) () -> Void)?
    ) {
        if #available(iOS 15.0, *) {
            AppleMusicPlayerPresenter.registerNowPlayingManager(target)
            if AppleMusicPlayerPresenter.shouldInterceptNowPlayingForCurrentTrack() {
                presentUnifiedPlayerOnMain()
                completion?()
                return
            }
        }
        orig.setNowPlayingUIVisibleWithNavigationReason(reason, completion: completion)
    }

    // Verified on Spotify 9.2.6: v40@0:8q16@"SPTUBINavigationReason"24@?<v@?>32
    func setExpandedUIVisibility(
        _ visibility: Int64,
        navigationReason reason: AnyObject?,
        completion: (@convention(block) () -> Void)?
    ) {
        if #available(iOS 15.0, *) {
            AppleMusicPlayerPresenter.registerNowPlayingManager(target)
        }
        orig.setExpandedUIVisibility(visibility, navigationReason: reason, completion: completion)
    }
}

/// Unconditionally captures Spotify's internal link dispatcher so the custom player can
/// navigate to albums, artists, queue, and Spotify Connect even when Custom Tabs are off.
class AppleMusicLinkDispatcherCaptureHook: ClassHook<NSObject> {
    typealias Group = AppleMusicPlayerLinkCaptureGroup
    static let targetName = "SPTLinkDispatcherImplementation"

    func setMainUILoaded(_ loaded: Bool) {
        orig.setMainUILoaded(loaded)
        KaraokePlaybackController.shared.registerLinkDispatcher(target)
    }

    func navigateToURI(
        _ uri: NSURL?,
        options: Int64,
        reason: AnyObject?,
        completionHandler: AnyObject?,
        resultHandler: AnyObject?
    ) {
        KaraokePlaybackController.shared.registerLinkDispatcher(target)
        if #available(iOS 15.0, *),
           isPureNowPlayingURI(uri),
           AppleMusicPlayerPresenter.shouldInterceptNowPlayingForCurrentTrack() {
            presentUnifiedPlayerOnMain()
            EeveeInvokeBoolCompletionBlock(completionHandler, true)
            return
        }
        orig.navigateToURI(uri, options: options, reason: reason, completionHandler: completionHandler, resultHandler: resultHandler)
    }

    func navigateToInternalURI(
        _ uri: NSURL?,
        options: Int64,
        reason: AnyObject?,
        resultHandler: AnyObject?
    ) -> Bool {
        KaraokePlaybackController.shared.registerLinkDispatcher(target)
        if #available(iOS 15.0, *),
           isPureNowPlayingURI(uri),
           AppleMusicPlayerPresenter.shouldInterceptNowPlayingForCurrentTrack() {
            presentUnifiedPlayerOnMain()
            return true
        }
        return orig.navigateToInternalURI(uri, options: options, reason: reason, resultHandler: resultHandler)
    }
}

private func methodHasObjectArguments(_ cls: AnyClass, selector: Selector, count: Int) -> Bool {
    guard let method = class_getInstanceMethod(cls, selector) else { return false }
    // Objective-C argument indices: 0 = self, 1 = _cmd, 2..<(2 + count) = explicit arguments.
    guard Int(method_getNumberOfArguments(method)) == count + 2 else { return false }
    for idx in 0..<count {
        guard let raw = method_copyArgumentType(method, UInt32(idx + 2)) else { return false }
        let encoding = String(cString: raw)
        free(raw)
        guard encoding.hasPrefix("@") else { return false }
    }
    return true
}

func activateAppleMusicPlayer() {
    guard #available(iOS 15.0, *) else { return }
    let start = CFAbsoluteTimeGetCurrent()
    EeveePixieInstallArtistFollow()

    var active: [String] = []
    if let cls = NSClassFromString(AppleMusicNowPlayingBarTapHook.targetName),
       class_getInstanceMethod(cls, NSSelectorFromString("didPerformTap")) != nil {
        AppleMusicPlayerBarTapGroup().activate()
        active.append("bar-tap")
    }
    if let cls = NSClassFromString(AppleMusicCompactPresentPanHook.targetName),
       class_getInstanceMethod(cls, NSSelectorFromString("handlePresentPan:")) != nil {
        AppleMusicPlayerPanGroup().activate()
        active.append("bar-pan")
    }
    if let cls = NSClassFromString(AppleMusicNowPlayingManagerHook.targetName),
       class_getInstanceMethod(cls, NSSelectorFromString("setNowPlayingUIVisibleWithNavigationReason:completion:")) != nil,
       class_getInstanceMethod(cls, NSSelectorFromString("setExpandedUIVisibility:navigationReason:completion:")) != nil {
        AppleMusicPlayerManagerGroup().activate()
        active.append("manager")
    }
    if let cls = NSClassFromString(AppleMusicLinkDispatcherCaptureHook.targetName),
       class_getInstanceMethod(cls, NSSelectorFromString("setMainUILoaded:")) != nil,
       class_getInstanceMethod(cls, NSSelectorFromString("navigateToURI:options:reason:completionHandler:resultHandler:")) != nil,
       class_getInstanceMethod(cls, NSSelectorFromString("navigateToInternalURI:options:reason:resultHandler:")) != nil {
        AppleMusicPlayerLinkCaptureGroup().activate()
        active.append("link-dispatcher")
    }
    if let cls = NSClassFromString(EeveeImageLoaderCacheHook.targetName),
       methodHasObjectArguments(
           cls,
           selector: NSSelectorFromString("dispatchSuccessCallbackWithImage:forURL:startTime:context:"),
           count: 4
       ) {
        EeveeImageLoaderCacheGroup().activate()
        active.append("artwork-cache")
    }
    eeveeLog(
        "[EeveeSpotify][AppleMusicPlayer] Active: %@ (%.2f ms)",
        active.isEmpty ? "none" : active.joined(separator: ", "),
        (CFAbsoluteTimeGetCurrent() - start) * 1000
    )
}
