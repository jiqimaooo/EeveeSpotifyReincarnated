import ObjectiveC.runtime
import Orion
import UIKit

struct KaraokeNativeEntryGroup: HookGroup {}
struct KaraokeCardExpandInterceptGroup: HookGroup {}
struct KaraokeCardBodyInterceptGroup: HookGroup {}
struct KaraokeSyncedLineInterceptGroup: HookGroup {}
struct KaraokeLinkRedirectGroup: HookGroup {}

private var expandOverlayButtonKey: UInt8 = 0
private var bodyOverlayViewKey: UInt8 = 0

private func shouldRedirectNativeLyricsEntry() -> Bool {
    let options = UserDefaults.karaokeOptions
    return options.enabled
        && options.replaceNativeLyricsEntry
        && KaraokeOverlayPresenter.isAvailableForCurrentTrack()
}

private func isFullscreenLyricsURI(_ uri: NSURL?) -> Bool {
    guard let raw = uri?.absoluteString?.lowercased(), !raw.isEmpty else { return false }
    // Match pure fullscreen lyrics navigation while preserving share-selector, vocal removal, and translation routes.
    return raw == "spotify:lyrics:fullscreen" || raw.hasPrefix("spotify:lyrics:fullscreen?")
}

private func presentCustomLyricsOnMainThread(from host: UIViewController? = nil) {
    if Thread.isMainThread {
        KaraokeOverlayPresenter.present(from: host)
    } else {
        DispatchQueue.main.async {
            KaraokeOverlayPresenter.present(from: host)
        }
    }
}

private func containsNativeFullscreenLyricsVC(_ vc: UIViewController) -> Bool {
    let name = NSStringFromClass(type(of: vc))
    if name.contains("FullscreenElementViewController") && name.contains("Lyrics") {
        return true
    }
    if let nav = vc as? UINavigationController {
        for child in nav.viewControllers where containsNativeFullscreenLyricsVC(child) {
            return true
        }
    }
    for child in vc.children where containsNativeFullscreenLyricsVC(child) {
        return true
    }
    return false
}

/// Transparent non-UIControl tap shield so parent UIScrollView vertical drags cancel smoothly
/// (UIControl blocks UIScrollView.touchesShouldCancel by default) while taps open custom lyrics
/// immediately without firing Spotify's native card zoom transition.
@available(iOS 15.0, *)
private final class KaraokeTapShieldView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @objc private func handleTap() {
        guard shouldRedirectNativeLyricsEntry() else {
            isHidden = true
            return
        }
        KaraokeOverlayPresenter.present()
    }
}

/// Primary zero-flash gate: intercepts UIViewController.present(_:animated:completion:) whenever
/// Spotify tries to present its native FullscreenElementViewController, routing directly to
/// KaraokeOverlayPresenter.present() so the native fullscreen lyrics page never flashes on screen.
class KaraokeNativePresentRedirectHook: ClassHook<UIViewController> {
    typealias Group = KaraokeNativeEntryGroup

    func present(_ viewControllerToPresent: UIViewController, animated flag: Bool, completion: (() -> Void)?) {
        if #available(iOS 15.0, *),
           !(viewControllerToPresent is AppleMusicLyricsViewController),
           shouldRedirectNativeLyricsEntry(),
           containsNativeFullscreenLyricsVC(viewControllerToPresent) {
            KaraokeOverlayPresenter.present(from: target)
            completion?()
            return
        }
        orig.present(viewControllerToPresent, animated: flag, completion: completion)
    }
}

/// Universal route gate: every native lyrics expansion trigger (card body tap, "Show lyrics" button,
/// header expand icon, inline synced line, etc.) dispatches `spotify:lyrics:fullscreen` via
/// SPTLinkDispatcherImplementation. Intercepting here guarantees zero-flash redirection for all paths.
class KaraokeLinkDispatcherRedirectHook: ClassHook<NSObject> {
    typealias Group = KaraokeLinkRedirectGroup
    static let targetName = "SPTLinkDispatcherImplementation"

    func navigateToURI(
        _ uri: NSURL?,
        options: Int64,
        reason: AnyObject?,
        completionHandler: AnyObject?,
        resultHandler: AnyObject?
    ) {
        if #available(iOS 15.0, *),
           isFullscreenLyricsURI(uri),
           shouldRedirectNativeLyricsEntry() {
            presentCustomLyricsOnMainThread()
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
        if #available(iOS 15.0, *),
           isFullscreenLyricsURI(uri),
           shouldRedirectNativeLyricsEntry() {
            presentCustomLyricsOnMainThread()
            return true
        }
        return orig.navigateToInternalURI(uri, options: options, reason: reason, resultHandler: resultHandler)
    }
}

/// Direct source intercept on the native lyrics card header's top-right expand button:
/// prevents Spotify's custom card-zoom transition from ever firing when custom lyrics are active,
/// making the expand icon behave identically to the footer capsule button (zero flash on open/close).
class KaraokeCardHeaderExpandHook: ClassHook<UIView> {
    typealias Group = KaraokeCardExpandInterceptGroup
    static let targetName = "_TtC22Lyrics_CardElementImpl14CardHeaderView"

    func layoutSubviews() {
        orig.layoutSubviews()
        guard #available(iOS 15.0, *) else { return }
        KaraokeCardExpandInterceptor.syncHeader(on: target)
    }
}

/// Direct source intercept on the native lyrics card body (`CardContentView`, containing the synced
/// text lines and "Show lyrics" button) while leaving `CardHeaderView` (Share / Translate / Vocal
/// removal buttons) completely untouched and preserving smooth parent UIScrollView scrolling.
class KaraokeCardBodyHook: ClassHook<UIView> {
    typealias Group = KaraokeCardBodyInterceptGroup
    static let targetName = "_TtC22Lyrics_CardElementImpl8CardView"

    func layoutSubviews() {
        orig.layoutSubviews()
        guard #available(iOS 15.0, *) else { return }
        KaraokeCardExpandInterceptor.syncCardBody(on: target)
    }
}

/// Direct source intercept on the inline synced lyric line preview under the player artwork.
class KaraokeSyncedLineHook: ClassHook<UIView> {
    typealias Group = KaraokeSyncedLineInterceptGroup
    static let targetName = "_TtC25Lyrics_NPVElementsKitImpl23SyncedLineContainerView"

    func layoutSubviews() {
        orig.layoutSubviews()
        guard #available(iOS 15.0, *) else { return }
        KaraokeCardExpandInterceptor.syncTapShield(on: target)
    }
}

@available(iOS 15.0, *)
private enum KaraokeCardExpandInterceptor {
    private static var activeOverlays = NSHashTable<UIView>.weakObjects()
    private static let observer: NSObjectProtocol = NotificationCenter.default.addObserver(
        forName: .eeveeKaraokeLyricsChanged,
        object: nil,
        queue: .main
    ) { _ in
        refreshAllOverlays()
    }

    static func syncHeader(on header: UIView) {
        _ = observer
        guard let expandContainer = findExpandButtonContainer(in: header) else { return }

        let button: UIButton
        if let existing = objc_getAssociatedObject(expandContainer, &expandOverlayButtonKey) as? UIButton {
            button = existing
        } else {
            let created = UIButton(type: .custom)
            created.backgroundColor = .clear
            created.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            created.addAction(UIAction { [weak created] _ in
                guard shouldRedirectNativeLyricsEntry() else {
                    created?.isHidden = true
                    return
                }
                KaraokeOverlayPresenter.present()
            }, for: .touchUpInside)
            objc_setAssociatedObject(expandContainer, &expandOverlayButtonKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            activeOverlays.add(created)
            button = created
        }

        if button.superview !== expandContainer {
            expandContainer.addSubview(button)
        }
        let targetFrame = expandContainer.bounds
        if button.frame != targetFrame {
            button.frame = targetFrame
        }
        expandContainer.bringSubviewToFront(button)
        button.isHidden = !shouldRedirectNativeLyricsEntry()
    }

    static func syncCardBody(on cardView: UIView) {
        _ = observer
        guard let contentView = findCardContentView(in: cardView) else { return }
        syncTapShield(on: contentView)
    }

    static func syncTapShield(on container: UIView) {
        _ = observer
        guard container.bounds.width > 1, container.bounds.height > 1 else { return }

        let shield: KaraokeTapShieldView
        if let existing = objc_getAssociatedObject(container, &bodyOverlayViewKey) as? KaraokeTapShieldView {
            shield = existing
        } else {
            let created = KaraokeTapShieldView(frame: container.bounds)
            objc_setAssociatedObject(container, &bodyOverlayViewKey, created, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            activeOverlays.add(created)
            shield = created
        }

        if shield.superview !== container {
            container.addSubview(shield)
        }
        let targetFrame = container.bounds
        if shield.frame != targetFrame {
            shield.frame = targetFrame
        }
        container.bringSubviewToFront(shield)
        shield.isHidden = !shouldRedirectNativeLyricsEntry()
    }

    private static func refreshAllOverlays() {
        let shouldIntercept = shouldRedirectNativeLyricsEntry()
        for overlay in activeOverlays.allObjects {
            overlay.isHidden = !shouldIntercept
        }
    }

    private static func findCardContentView(in cardView: UIView) -> UIView? {
        for child in Mirror(reflecting: cardView).children {
            if let label = child.label,
               label.contains("contentView"),
               let view = unwrapOptionalView(child.value),
               view.bounds.width > 1, view.bounds.height > 1 {
                return view
            }
        }
        return cardView.eeveeFirst(UIView.self) {
            NSStringFromClass(type(of: $0)).contains("CardContentView")
        }
    }

    private static func findExpandButtonContainer(in header: UIView) -> UIView? {
        // 1. Prefer the exact Swift lazy storage ivar verified on Spotify 9.2.6.
        for child in Mirror(reflecting: header).children {
            if let label = child.label,
               label.contains("expandButtonContainerView"),
               let view = unwrapOptionalView(child.value),
               view.bounds.width > 1, view.bounds.height > 1 {
                return view
            }
        }
        // 2. Fallback: the rightmost visible expand-like arranged view inside the header's horizontal stack view.
        if let stack = header.eeveeFirst(UIStackView.self, where: { $0.axis == .horizontal && $0.arrangedSubviews.count >= 2 }) {
            let candidates = stack.arrangedSubviews.filter { view in
                guard !view.isHidden, view.bounds.width > 1 else { return false }
                let id = (view.accessibilityIdentifier ?? "").lowercased()
                let label = (view.accessibilityLabel ?? "").lowercased()
                if id.contains("share") || id.contains("translate") || id.contains("more")
                    || label.contains("share") || label.contains("translate") {
                    return false
                }
                return true
            }
            if let rightmost = candidates.max(by: { $0.frame.maxX < $1.frame.maxX }) {
                return rightmost
            }
        }
        return nil
    }

    private static func unwrapOptionalView(_ value: Any) -> UIView? {
        if let view = value as? UIView { return view }
        let mirror = Mirror(reflecting: value)
        guard mirror.displayStyle == .optional, let first = mirror.children.first else { return nil }
        return unwrapOptionalView(first.value)
    }
}

func activateNativeLyricsEntryHook() {
    guard #available(iOS 15.0, *), UserDefaults.lyricsSource.supportsCustomLyricsView else { return }
    KaraokeNativeEntryGroup().activate()
    if NSClassFromString(KaraokeLinkDispatcherRedirectHook.targetName) != nil {
        KaraokeLinkRedirectGroup().activate()
    }
    if NSClassFromString(KaraokeCardHeaderExpandHook.targetName) != nil {
        KaraokeCardExpandInterceptGroup().activate()
    }
    if NSClassFromString(KaraokeCardBodyHook.targetName) != nil {
        KaraokeCardBodyInterceptGroup().activate()
    }
    if NSClassFromString(KaraokeSyncedLineHook.targetName) != nil {
        KaraokeSyncedLineInterceptGroup().activate()
    }
}
