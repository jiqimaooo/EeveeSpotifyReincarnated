import UIKit

/// Presents the native Apple Music-style lyrics view as a full-screen modal.
final class KaraokeOverlayPresenter {
    private static weak var activeController: AppleMusicLyricsViewController?

    static var isPresented: Bool {
        guard let controller = activeController else { return false }
        return controller.presentingViewController != nil || controller.isBeingPresented
    }

    static func clearIfActive(_ controller: AppleMusicLyricsViewController) {
        if activeController === controller {
            activeController = nil
        }
    }

    static func present(from hostOverride: UIViewController? = nil) {
        guard !isPresented else { return }
        guard UserDefaults.karaokeOptions.enabled, UserDefaults.lyricsSource.supportsCustomLyricsView else {
            writeDebugLog("[Karaoke] present() skipped: custom lyrics view disabled in settings or unsupported by the lyrics source")
            return
        }
        guard #available(iOS 15.0, *) else {
            writeDebugLog("[Karaoke] present() skipped: requires iOS 15+")
            return
        }

        // Route into the unified single-backdrop player when enabled and not already inside Spotify's native NPV.
        if AppleMusicPlayerPresenter.shouldInterceptNowPlayingForCurrentTrack(),
           !isInsideNativeNowPlaying(host: resolvePresenterHost(preferred: hostOverride)) {
            AppleMusicPlayerPresenter.present(initialMode: .lyrics, from: hostOverride)
            return
        }

        guard let host = resolvePresenterHost(preferred: hostOverride),
              host.viewIfLoaded?.window != nil,
              !host.isBeingPresented,
              !host.isBeingDismissed,
              host.presentedViewController == nil else {
            writeDebugLog("[Karaoke] present() called but no ready top view controller found")
            return
        }
        guard let trackId = KaraokePlaybackTracker.shared.currentTrackId(),
              let lyrics = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) else {
            writeDebugLog("[Karaoke] present() called but no karaoke data available for current track")
            return
        }

        let controller = AppleMusicLyricsViewController(
            trackId: trackId,
            lyrics: lyrics,
            isEmbeddedInNative: false,
            onDismiss: { animated in
                guard let target = activeController else { return }
                activeController = nil
                target.dismiss(animated: animated)
            }
        )

        // Always use .overFullScreen so interactive swipe-down seamlessly reveals Spotify underneath.
        controller.modalPresentationStyle = .overFullScreen
        controller.modalTransitionStyle = .coverVertical

        activeController = controller
        host.present(controller, animated: true)
    }

    static func isAvailableForCurrentTrack() -> Bool {
        guard UserDefaults.karaokeOptions.enabled, UserDefaults.lyricsSource.supportsCustomLyricsView else { return false }
        guard let trackId = KaraokePlaybackTracker.shared.currentTrackId() else { return false }
        return KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) != nil
    }

    private static func isInsideNativeNowPlaying(host: UIViewController?) -> Bool {
        guard let host else { return false }
        let name = NSStringFromClass(type(of: host))
        if name.contains("NowPlaying_") && !name.contains("NowPlaying_BarImpl") {
            return true
        }
        for child in host.children {
            let childName = NSStringFromClass(type(of: child))
            if childName.contains("NowPlaying_") && !childName.contains("NowPlaying_BarImpl") {
                return true
            }
        }
        return false
    }

    private static func resolvePresenterHost(preferred: UIViewController?) -> UIViewController? {
        if let preferred, preferred.presentedViewController == nil, preferred.viewIfLoaded?.window != nil {
            return preferred
        }
        return topVC()
    }

    private static func topVC() -> UIViewController? {
        guard var top = WindowHelper.shared.currentRootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
