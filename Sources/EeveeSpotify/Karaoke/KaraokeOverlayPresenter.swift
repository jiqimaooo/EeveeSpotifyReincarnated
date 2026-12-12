import UIKit

/// Presents the native Apple Music-style lyrics view as a full-screen modal.
final class KaraokeOverlayPresenter {
    private(set) static var isPresented = false
    private static weak var activeController: AppleMusicLyricsViewController?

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
        guard let host = resolvePresenterHost(preferred: hostOverride) else {
            writeDebugLog("[Karaoke] present() called but no top view controller found")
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
                guard isPresented else { return }
                isPresented = false
                let target = activeController
                activeController = nil
                target?.dismiss(animated: animated)
            }
        )

        // Always use .overFullScreen so interactive swipe-down seamlessly reveals Spotify underneath.
        controller.modalPresentationStyle = .overFullScreen
        controller.modalTransitionStyle = .coverVertical

        isPresented = true
        activeController = controller
        host.present(controller, animated: true)
    }

    static func isAvailableForCurrentTrack() -> Bool {
        guard UserDefaults.karaokeOptions.enabled, UserDefaults.lyricsSource.supportsCustomLyricsView else { return false }
        guard let trackId = KaraokePlaybackTracker.shared.currentTrackId() else { return false }
        return KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) != nil
    }

    private static func resolvePresenterHost(preferred: UIViewController?) -> UIViewController? {
        if let preferred, preferred.presentedViewController == nil, preferred.view.window != nil {
            return preferred
        }
        return topVC()
    }

    private static func topVC() -> UIViewController? {
        var top = WindowHelper.shared.rootViewController
        while let presented = top.presentedViewController {
            top = presented
        }
        return top
    }
}
