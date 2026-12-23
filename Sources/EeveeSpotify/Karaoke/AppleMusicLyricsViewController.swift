import EeveeSpotifyC
import UIKit

/// Native UIKit root controller delivering a clean, distraction-free 1:1 Apple Music lyrics page:
/// - Multi-pass fluid artwork Metal background with crossfade & pause deceleration
/// - 120Hz CADisplayLink spring-cascade syllable lyrics canvas (tap-to-seek, drag-to-browse)
/// - Minimal centered top grabber pill only (swipe down or tap grabber to dismiss cleanly without flash)
final class AppleMusicLyricsViewController: UIViewController {
    private let backgroundView: AppleMusicFluidBackgroundView?
    private let canvasView = AppleMusicLyricsCanvasView()
    private let topDismissArea = UIView()
    private let grabberView = UIView()
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)
    private let emptyStateLabel = UILabel()

    private let translateButtonContainer = UIView()
    private let translateGlassView = UIVisualEffectView(effect: nil)
    private let translateButton = UIButton(type: .custom)
    private let translateSpinner = UIActivityIndicatorView(style: .medium)
    private let translateToastView = UIVisualEffectView(effect: nil)
    private let translateToastLabel = UILabel()
    private let translateFeedback = UIImpactFeedbackGenerator(style: .light)
    private var lastAppliedButtonActiveState: Bool?

    private let albumArtProvider: AppleMusicAlbumArtProvider?

    private var currentTrackId: String?
    private var currentLyrics: KaraokeLyricsDto?
    private var options: KaraokeOptions = UserDefaults.karaokeOptions
    private var isTranslationEnabled: Bool = UserDefaults.karaokeOptions.showTranslation
    private var translationStatus: KaraokeTranslationStatus = .idle
    private var isTranslateButtonVisible = false
    private var pendingUnavailableToast = false

    private var observers: [NSObjectProtocol] = []
    private var missingLyricsRetries = 0
    private var retryWorkItem: DispatchWorkItem?
    private var metadataRetryWorkItem: DispatchWorkItem?
    private var hideTranslateButtonWorkItem: DispatchWorkItem?
    private var toastWorkItem: DispatchWorkItem?
    private var isDismissing = false
    private var hasAppeared = false
    private var pendingAutoDismiss = false
    private var isExternalCanvasActive = true

    private let onDismissCallback: (Bool) -> Void
    private let onFallbackToNative: (() -> Void)?
    private let isEmbeddedInNative: Bool
    private let usesSharedBackdrop: Bool

    /// Custom vertical insets used when embedded inside `AppleMusicPlayerContainerViewController`
    /// so the lyrics canvas and translate pill sit cleanly between the shared header and footer.
    var customTopInset: CGFloat = 0 {
        didSet {
            if customTopInset != oldValue, isViewLoaded {
                view.setNeedsLayout()
            }
        }
    }

    var customBottomInset: CGFloat = 0 {
        didSet {
            if customBottomInset != oldValue, isViewLoaded {
                view.setNeedsLayout()
            }
        }
    }

    var hostSafeTop: CGFloat = 0 {
        didSet {
            if abs(hostSafeTop - oldValue) > 0.5, isViewLoaded {
                view.setNeedsLayout()
            }
        }
    }

    var hostSafeBottom: CGFloat = 0 {
        didSet {
            if abs(hostSafeBottom - oldValue) > 0.5, isViewLoaded {
                view.setNeedsLayout()
            }
        }
    }

    var onLyricsAvailabilityChanged: ((Bool) -> Void)?
    var onToggleHostChrome: (() -> Void)?
    var isHostChromeHidden: (() -> Bool)?
    var onUserScrollStateChanged: ((Bool) -> Void)?
    var onTranslateInteraction: (() -> Void)?
    private var isHostChromeExternallyVisible = true

    init(
        trackId: String?,
        lyrics: KaraokeLyricsDto?,
        isEmbeddedInNative: Bool = false,
        usesSharedBackdrop: Bool = false,
        onDismiss: @escaping (Bool) -> Void,
        onFallbackToNative: (() -> Void)? = nil
    ) {
        self.currentTrackId = trackId
        self.currentLyrics = lyrics
        self.isEmbeddedInNative = isEmbeddedInNative
        self.usesSharedBackdrop = usesSharedBackdrop
        self.backgroundView = usesSharedBackdrop ? nil : AppleMusicFluidBackgroundView()
        self.albumArtProvider = usesSharedBackdrop ? nil : AppleMusicAlbumArtProvider()
        self.onDismissCallback = onDismiss
        self.onFallbackToNative = onFallbackToNative
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = .dark
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        stopTimersAndObservers()
        KaraokeOverlayPresenter.clearIfActive(self)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    override func viewDidLoad() {
        super.viewDidLoad()
        options = UserDefaults.karaokeOptions
        isTranslationEnabled = options.showTranslation

        view.backgroundColor = .clear
        setupHierarchy()
        wireCallbacks()
        if !usesSharedBackdrop {
            setupPullToDismiss()
        }
        installObservers()

        if let backgroundView {
            backgroundView.setBackgroundStyle(options.backgroundStyle)
            var seededInitialArt = false
            if let immediate = AppleMusicAlbumArtProvider.immediateArtworkForCurrentTrack() {
                backgroundView.setInitialArtwork(immediate.image, dominantColors: immediate.colors)
                seededInitialArt = true
            }
            albumArtProvider?.start(skipInitialLoadIfAlreadySeeded: seededInitialArt)
        }
        applyLyrics(currentLyrics)
        refreshPlaybackState()
    }

    /// Synchronizes the floating translate button and edge fade mask with the unified player's auto-hiding chrome.
    func setEmbeddedChromeVisible(
        _ visible: Bool,
        animated: Bool,
        maskDuration: CFTimeInterval = 0.32,
        maskDelay: TimeInterval = 0,
        buttonDelay: TimeInterval = 0
    ) {
        isHostChromeExternallyVisible = visible
        guard usesSharedBackdrop, isViewLoaded else { return }
        updateEmbeddedChromeBoundsOnCanvas()
        canvasView.setEmbeddedChromeMasked(
            visible,
            animated: animated,
            duration: maskDuration,
            delay: maskDelay
        )
        if visible {
            if canShowTranslateControl {
                setTranslateButtonVisible(true, animated: animated, delay: buttonDelay)
            }
        } else {
            setTranslateButtonVisible(false, animated: animated, delay: 0)
        }
    }

    func cancelPendingChromeMaskAnimations() {
        canvasView.cancelPendingEdgeMaskTransition()
    }

    private func updateEmbeddedChromeBoundsOnCanvas() {
        guard usesSharedBackdrop else { return }
        let effectiveSafeBottom = max(view.safeAreaInsets.bottom, hostSafeBottom)
        let headerClear = max(0, customTopInset - canvasView.frame.minY)
        let footerClear = max(0, customBottomInset - max(8, effectiveSafeBottom))
        canvasView.configureEmbeddedChromeBounds(headerBottomInset: headerClear, footerTopInset: footerClear)
    }

    /// Toggles the 120Hz lyrics display link when embedded inside the unified player container
    /// so returning to Now Playing mode incurs zero extra CADisplayLink work.
    func setCanvasActive(_ active: Bool) {
        isExternalCanvasActive = active
        guard isViewLoaded else { return }
        if active {
            options = UserDefaults.karaokeOptions
            isTranslationEnabled = options.showTranslation
            canvasView.setOptions(options, showPronunciation: false)
            updateTranslateButtonAppearance()
            view.layoutIfNeeded()
            syncTrackAndLyricsIfNeeded()
            updateEmbeddedChromeBoundsOnCanvas()
            canvasView.setEmbeddedChromeMasked(isHostChromeExternallyVisible, animated: false)
            // Snap immediately to the live timestamp before fade-in so frame 0 never jumps from a stale line.
            canvasView.snapToLivePosition()
            canvasView.startDisplayLink()
            if canShowTranslateControl && isHostChromeExternallyVisible {
                setTranslateButtonVisible(true, animated: true)
            }
        } else {
            canvasView.cancelPendingEdgeMaskTransition()
            canvasView.stopDisplayLink()
            setTranslateButtonVisible(false, animated: false)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        options = UserDefaults.karaokeOptions
        isTranslationEnabled = options.showTranslation
        backgroundView?.setBackgroundStyle(options.backgroundStyle)
        canvasView.setOptions(options, showPronunciation: false)
        updateTranslateButtonAppearance()
        backgroundView?.setActive(true)
        // Lay out immediately before the presentation transition starts so frame 0 has exact line spacing.
        view.layoutIfNeeded()
        if !usesSharedBackdrop || isExternalCanvasActive {
            canvasView.startDisplayLink()
        }
        syncTrackAndLyricsIfNeeded()
        refreshPlaybackState()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        if pendingAutoDismiss && !usesSharedBackdrop {
            pendingAutoDismiss = false
            dismissSelf(animated: true)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hasAppeared = false
        backgroundView?.setActive(false)
        canvasView.stopDisplayLink()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if !usesSharedBackdrop && (isBeingDismissed || presentingViewController == nil) {
            stopTimersAndObservers()
            KaraokeOverlayPresenter.clearIfActive(self)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Never overwrite frames while interactively sliding the view off-screen.
        guard !isDismissing, view.transform == .identity else { return }

        backgroundView?.frame = view.bounds

        let safeTop = usesSharedBackdrop ? max(view.safeAreaInsets.top, hostSafeTop) : view.safeAreaInsets.top
        let safeBottom = usesSharedBackdrop ? max(view.safeAreaInsets.bottom, hostSafeBottom) : view.safeAreaInsets.bottom

        let canvasTop: CGFloat
        let canvasBottom: CGFloat
        let btnBottomMargin: CGFloat

        if usesSharedBackdrop {
            // Keep the lyrics canvas full-screen at all times so auto-hiding the host's
            // top header and bottom toolbar never triggers a vertical layout jump.
            canvasTop = safeTop + 16
            canvasBottom = view.bounds.height - max(8, safeBottom)
            btnBottomMargin = customBottomInset + 4
        } else {
            // Generous invisible swipe-down strip at the top; visually only a slim subtle grabber pill.
            let topBarH: CGFloat = 34
            topDismissArea.frame = CGRect(x: 0, y: safeTop, width: view.bounds.width, height: topBarH + 20)

            let grabberW: CGFloat = 38
            let grabberH: CGFloat = 5
            grabberView.frame = CGRect(
                x: (view.bounds.width - grabberW) * 0.5,
                y: 8,
                width: grabberW,
                height: grabberH
            )
            canvasTop = safeTop + topBarH
            canvasBottom = view.bounds.height - max(10, safeBottom)
            btnBottomMargin = max(20, safeBottom + 12)
        }

        canvasView.frame = CGRect(
            x: 0,
            y: canvasTop,
            width: view.bounds.width,
            height: max(120, canvasBottom - canvasTop)
        )
        if usesSharedBackdrop {
            updateEmbeddedChromeBoundsOnCanvas()
        }
        canvasView.updateViewportBoundsChanged(snap: !hasAppeared)

        let centerPt = CGPoint(x: view.bounds.midX, y: canvasView.frame.midY)
        loadingIndicator.center = centerPt
        emptyStateLabel.frame = CGRect(x: 32, y: centerPt.y - 28, width: max(0, view.bounds.width - 64), height: 56)

        let btnSize: CGFloat = 44
        let trailingMargin: CGFloat = 20
        let btnX = view.bounds.width - trailingMargin - btnSize
        let btnY = view.bounds.height - btnBottomMargin - btnSize

        let savedTransform = translateButtonContainer.transform
        translateButtonContainer.transform = .identity
        translateButtonContainer.frame = CGRect(x: btnX, y: btnY, width: btnSize, height: btnSize)
        translateGlassView.frame = translateButtonContainer.bounds
        if #available(iOS 26.0, *) {
            translateGlassView.cornerConfiguration = .capsule()
        } else {
            translateGlassView.layer.cornerRadius = btnSize * 0.5
        }
        translateButton.frame = translateGlassView.contentView.bounds
        translateSpinner.center = CGPoint(x: btnSize * 0.5, y: btnSize * 0.5)
        translateButtonContainer.transform = savedTransform

        layoutTranslateToast()
    }

    // MARK: - Setup

    private func setupHierarchy() {
        if let backgroundView {
            view.addSubview(backgroundView)
        }
        view.addSubview(canvasView)

        if !usesSharedBackdrop {
            topDismissArea.backgroundColor = .clear
            view.addSubview(topDismissArea)

            grabberView.backgroundColor = UIColor.white.withAlphaComponent(0.30)
            grabberView.layer.cornerRadius = 2.5
            topDismissArea.addSubview(grabberView)
        }

        loadingIndicator.color = UIColor.white.withAlphaComponent(0.75)
        loadingIndicator.hidesWhenStopped = true
        view.addSubview(loadingIndicator)

        emptyStateLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        emptyStateLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        emptyStateLabel.textAlignment = .center
        emptyStateLabel.numberOfLines = 2
        emptyStateLabel.text = "player_lyrics_unavailable".localized
        emptyStateLabel.isHidden = true
        view.addSubview(emptyStateLabel)

        setupTranslateControls()
    }

    private func setupTranslateControls() {
        translateButtonContainer.backgroundColor = .clear
        translateButtonContainer.clipsToBounds = false
        translateButtonContainer.overrideUserInterfaceStyle = .dark
        translateButtonContainer.alpha = 0
        translateButtonContainer.isUserInteractionEnabled = false
        EeveeMarkGlassOwnView(translateButtonContainer)
        view.addSubview(translateButtonContainer)

        translateGlassView.overrideUserInterfaceStyle = .dark
        translateGlassView.clipsToBounds = false
        EeveeMarkGlassOwnView(translateGlassView)
        if #available(iOS 26.0, *) {
            let effect = UIGlassEffect(style: .clear)
            effect.isInteractive = true
            translateGlassView.effect = effect
            translateGlassView.cornerConfiguration = .capsule()
        } else {
            translateGlassView.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
            translateGlassView.layer.cornerRadius = 22
            translateGlassView.layer.masksToBounds = true
            translateGlassView.layer.borderWidth = 0.5
            translateGlassView.layer.borderColor = UIColor.white.withAlphaComponent(0.22).cgColor
        }
        translateButtonContainer.addSubview(translateGlassView)

        translateButton.titleLabel?.font = .systemFont(ofSize: 16.5, weight: .semibold)
        translateButton.addTarget(self, action: #selector(handleTranslateButtonTouchDown), for: .touchDown)
        translateButton.addTarget(self, action: #selector(handleTranslateButtonTouchCancel), for: [.touchUpOutside, .touchCancel, .touchDragExit])
        translateButton.addTarget(self, action: #selector(handleTranslateButtonTap), for: .touchUpInside)
        translateGlassView.contentView.addSubview(translateButton)

        translateSpinner.color = UIColor.white.withAlphaComponent(0.92)
        translateSpinner.transform = CGAffineTransform(scaleX: 0.78, y: 0.78)
        translateSpinner.hidesWhenStopped = true
        translateSpinner.isUserInteractionEnabled = false
        translateGlassView.contentView.addSubview(translateSpinner)

        translateToastView.overrideUserInterfaceStyle = .dark
        translateToastView.alpha = 0
        translateToastView.isUserInteractionEnabled = false
        EeveeMarkGlassOwnView(translateToastView)
        if #available(iOS 26.0, *) {
            translateToastView.effect = UIGlassEffect(style: .clear)
            translateToastView.cornerConfiguration = .capsule()
            translateToastView.clipsToBounds = false
        } else {
            translateToastView.effect = UIBlurEffect(style: .systemUltraThinMaterialDark)
            translateToastView.layer.cornerRadius = 16
            translateToastView.layer.masksToBounds = true
            translateToastView.layer.borderWidth = 0.5
            translateToastView.layer.borderColor = UIColor.white.withAlphaComponent(0.18).cgColor
        }
        view.addSubview(translateToastView)

        translateToastLabel.font = .systemFont(ofSize: 13, weight: .medium)
        translateToastLabel.textColor = UIColor.white.withAlphaComponent(0.92)
        translateToastLabel.textAlignment = .center
        translateToastLabel.numberOfLines = 1
        translateToastView.contentView.addSubview(translateToastLabel)

        updateTranslateButtonAppearance()
    }

    private func layoutTranslateToast() {
        let text = translateToastLabel.text ?? ""
        let fit = translateToastLabel.sizeThatFits(CGSize(width: max(120, view.bounds.width - 104), height: 32))
        let toastW = text.isEmpty ? 0 : min(view.bounds.width - 92, ceil(fit.width) + 26)
        let toastH: CGFloat = 34
        let toastX = max(16, translateButtonContainer.frame.minX - 10 - toastW)
        let toastY = translateButtonContainer.frame.midY - toastH * 0.5
        translateToastView.frame = CGRect(x: toastX, y: toastY, width: toastW, height: toastH)
        if #available(iOS 26.0, *) {
            translateToastView.cornerConfiguration = .capsule()
        } else {
            translateToastView.layer.cornerRadius = toastH * 0.5
        }
        translateToastLabel.frame = translateToastView.contentView.bounds.insetBy(dx: 13, dy: 0)
    }

    private func wireCallbacks() {
        albumArtProvider?.onArtworkUpdated = { [weak self] image, colors in
            self?.backgroundView?.updateArtwork(image, dominantColors: colors)
        }

        canvasView.onSeekToMs = { ms in
            KaraokePlaybackController.shared.seek(toMs: ms)
        }

        canvasView.onTapEmptySpace = { [weak self] in
            self?.handleEmptySpaceTap()
        }

        canvasView.shouldInterceptChromeRevealTap = { [weak self] point, size in
            guard let self, self.usesSharedBackdrop else { return false }
            guard self.isHostChromeHidden?() == true else { return false }
            // Bottom edge zone (112pt) or top edge zone (92pt) cleanly reveals hidden controls.
            return point.y >= size.height - 112 || point.y <= 92
        }

        canvasView.shouldInterceptBottomRightRevealTap = { [weak self] in
            guard let self else { return false }
            return !self.isTranslateButtonVisible && self.canShowTranslateControl
        }

        canvasView.onUserScrollStateChanged = { [weak self] isScrolling in
            guard let self else { return }
            self.onUserScrollStateChanged?(isScrolling)
            if !self.usesSharedBackdrop, isScrolling, self.isTranslateButtonVisible {
                self.scheduleHideTranslateButton(after: 3.5)
            }
        }
    }

    private func setupPullToDismiss() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleHeaderPull(_:)))
        topDismissArea.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleGrabberTap))
        tap.require(toFail: pan)
        topDismissArea.addGestureRecognizer(tap)
    }

    @objc private func handleGrabberTap() {
        dismissSelf(animated: true)
    }

    @objc private func handleHeaderPull(_ gesture: UIPanGestureRecognizer) {
        guard !isDismissing else { return }
        let translationY = max(0, gesture.translation(in: view).y)
        let velocityY = gesture.velocity(in: view).y

        switch gesture.state {
        case .changed:
            view.transform = CGAffineTransform(translationX: 0, y: translationY)
        case .ended, .cancelled:
            if translationY > 90 || velocityY > 680 {
                isDismissing = true
                // Slide cleanly off-screen and dismiss WITHOUT animation (and WITHOUT resetting transform)
                // so the controller never flashes back onto the screen for a second transition.
                UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut, animations: {
                    self.view.transform = CGAffineTransform(translationX: 0, y: self.view.bounds.height + 24)
                }) { _ in
                    self.view.isHidden = true
                    self.dismissSelf(animated: false)
                }
            } else {
                UIView.animate(
                    withDuration: 0.34,
                    delay: 0,
                    usingSpringWithDamping: 0.84,
                    initialSpringVelocity: 0.5,
                    options: [.allowUserInteraction]
                ) {
                    self.view.transform = .identity
                }
            }
        default:
            break
        }
    }

    // MARK: - Observers & Sync

    private func installObservers() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .eeveeKaraokeLyricsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncTrackAndLyricsIfNeeded()
        })

        observers.append(NotificationCenter.default.addObserver(
            forName: .eeveeKaraokePlaybackStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshPlaybackState()
        })
    }

    private func stopTimersAndObservers() {
        retryWorkItem?.cancel()
        retryWorkItem = nil
        metadataRetryWorkItem?.cancel()
        metadataRetryWorkItem = nil
        hideTranslateButtonWorkItem?.cancel()
        hideTranslateButtonWorkItem = nil
        toastWorkItem?.cancel()
        toastWorkItem = nil
        canvasView.stopDisplayLink()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func refreshPlaybackState() {
        backgroundView?.setPlaying(KaraokePlaybackTracker.shared.isPlaying())
        retryTranslationIfMetadataArrived()
    }

    private func syncTrackAndLyricsIfNeeded() {
        let liveTrackId = KaraokePlaybackTracker.shared.currentTrackId()
        let trackChanged = liveTrackId != currentTrackId
        if trackChanged {
            currentTrackId = liveTrackId
            missingLyricsRetries = 0
            retryWorkItem?.cancel()
            retryWorkItem = nil
            albumArtProvider?.refreshIfTrackChanged(force: false)
        }

        guard let liveTrackId else {
            applyLyrics(nil)
            if usesSharedBackdrop {
                loadingIndicator.stopAnimating()
                emptyStateLabel.isHidden = false
                onLyricsAvailabilityChanged?(false)
            } else if isEmbeddedInNative {
                onFallbackToNative?()
            } else if hasAppeared {
                dismissSelf(animated: true)
            } else {
                pendingAutoDismiss = true
            }
            return
        }

        if let fetched = KaraokeLyricsStore.shared.lyrics(forTrackId: liveTrackId) {
            missingLyricsRetries = 0
            retryWorkItem?.cancel()
            retryWorkItem = nil
            if trackChanged || currentLyrics == nil || currentLyrics != fetched {
                applyLyrics(fetched)
            }
            return
        }

        if trackChanged || currentLyrics == nil {
            applyLyrics(nil)
            emptyStateLabel.isHidden = true
            loadingIndicator.startAnimating()
            prefetchLyricsIfNeeded(trackId: liveTrackId)
            scheduleMissingLyricsRetry(trackId: liveTrackId)
        }
    }

    private func scheduleMissingLyricsRetry(trackId: String) {
        retryWorkItem?.cancel()
        guard missingLyricsRetries < 4 else {
            loadingIndicator.stopAnimating()
            if usesSharedBackdrop {
                emptyStateLabel.isHidden = false
                onLyricsAvailabilityChanged?(false)
            } else if isEmbeddedInNative {
                onFallbackToNative?()
            } else {
                dismissSelf(animated: true)
            }
            return
        }
        missingLyricsRetries += 1
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.currentTrackId == trackId else { return }
            if let fetched = KaraokeLyricsStore.shared.lyrics(forTrackId: trackId) {
                self.applyLyrics(fetched)
            } else {
                prefetchLyricsIfNeeded(trackId: trackId)
                self.scheduleMissingLyricsRetry(trackId: trackId)
            }
        }
        retryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: item)
    }

    private func applyLyrics(_ lyrics: KaraokeLyricsDto?) {
        currentLyrics = lyrics
        metadataRetryWorkItem?.cancel()
        metadataRetryWorkItem = nil
        pendingUnavailableToast = false

        if lyrics != nil {
            loadingIndicator.stopAnimating()
            emptyStateLabel.isHidden = true
            onLyricsAvailabilityChanged?(true)
        }
        canvasView.setOptions(options, showPronunciation: false)
        canvasView.setLyrics(lyrics)

        guard let lyrics, let trackId = currentTrackId, !lyrics.lines.isEmpty else {
            translationStatus = .idle
            setTranslateButtonVisible(false, animated: false)
            updateTranslateButtonAppearance()
            return
        }

        let cached = AppleMusicLyricsTranslator.shared.cachedStatus(trackId: trackId, lyrics: lyrics)
        translationStatus = cached
        switch cached {
        case .sameLanguage:
            canvasView.updateTranslations([:], showTranslation: false, animated: false)
            setTranslateButtonVisible(false, animated: false)
        case .available(let payload):
            canvasView.updateTranslations(payload.lineTranslations, showTranslation: isTranslationEnabled, animated: false)
            presentTranslateButtonTemporarily(duration: 3.2)
        case .unavailable:
            canvasView.updateTranslations([:], showTranslation: false, animated: false)
            setTranslateButtonVisible(false, animated: false)
        case .idle, .loading:
            setTranslateButtonVisible(false, animated: false)
            startTranslationFetch(trackId: trackId, lyrics: lyrics)
        }
        updateTranslateButtonAppearance()
    }

    // MARK: - Human-Curated Bilingual Translation

    private var canShowTranslateControl: Bool {
        guard currentLyrics != nil, currentTrackId != nil else { return false }
        if case .sameLanguage = translationStatus { return false }
        return true
    }

    private func startTranslationFetch(trackId: String, lyrics: KaraokeLyricsDto) {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let matchesCurrentTrack = (snap.trackId == nil || snap.trackId == trackId)
        let title = matchesCurrentTrack ? snap.trackTitle : ""
        let artist = matchesCurrentTrack ? snap.artistName : ""
        let durationMs = matchesCurrentTrack ? snap.durationMs : 0

        translationStatus = .loading
        updateTranslateButtonAppearance()

        AppleMusicLyricsTranslator.shared.fetchTranslations(
            trackId: trackId,
            title: title,
            artist: artist,
            durationMs: durationMs,
            lyrics: lyrics
        ) { [weak self] status in
            guard let self, self.currentTrackId == trackId, self.currentLyrics == lyrics else { return }
            self.translationStatus = status
            self.updateTranslateButtonAppearance()

            switch status {
            case .available(let payload):
                self.pendingUnavailableToast = false
                self.canvasView.updateTranslations(
                    payload.lineTranslations,
                    showTranslation: self.isTranslationEnabled,
                    animated: true
                )
                self.presentTranslateButtonTemporarily(duration: 3.2)
            case .sameLanguage:
                self.pendingUnavailableToast = false
                self.setTranslateButtonVisible(false, animated: true)
            case .idle:
                // Track metadata was not yet populated by player observer; retry briefly.
                self.scheduleMetadataTranslationRetry(trackId: trackId)
            case .unavailable:
                if self.pendingUnavailableToast {
                    self.pendingUnavailableToast = false
                    self.showTranslateToast("karaoke_translation_unavailable".localized)
                }
            case .loading:
                break
            }
        }
    }

    private func retryTranslationIfMetadataArrived() {
        guard case .idle = translationStatus,
              let trackId = currentTrackId,
              let lyrics = currentLyrics else { return }
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let matches = (snap.trackId == nil || snap.trackId == trackId)
        guard matches, !snap.trackTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        metadataRetryWorkItem?.cancel()
        metadataRetryWorkItem = nil
        startTranslationFetch(trackId: trackId, lyrics: lyrics)
    }

    private func scheduleMetadataTranslationRetry(trackId: String) {
        metadataRetryWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.currentTrackId == trackId,
                  case .idle = self.translationStatus,
                  let lyrics = self.currentLyrics else { return }
            let snap = KaraokePlaybackTracker.shared.snapshot()
            let matches = (snap.trackId == nil || snap.trackId == trackId)
            if matches, !snap.trackTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                self.startTranslationFetch(trackId: trackId, lyrics: lyrics)
            }
        }
        metadataRetryWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.75, execute: item)
    }

    private func handleEmptySpaceTap() {
        if usesSharedBackdrop, let onToggleHostChrome {
            onToggleHostChrome()
            return
        }
        guard canShowTranslateControl else { return }
        if isTranslateButtonVisible {
            setTranslateButtonVisible(false, animated: true)
        } else {
            presentTranslateButtonTemporarily(duration: 3.5)
        }
    }

    @objc private func handleTranslateButtonTouchDown() {
        UIView.animate(withDuration: 0.14, delay: 0, options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]) {
            self.translateButtonContainer.transform = CGAffineTransform(scaleX: 0.92, y: 0.92)
        }
    }

    @objc private func handleTranslateButtonTouchCancel() {
        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            usingSpringWithDamping: 0.74,
            initialSpringVelocity: 0.45,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.translateButtonContainer.transform = .identity
        }
    }

    @objc private func handleTranslateButtonTap() {
        handleTranslateButtonTouchCancel()
        translateFeedback.impactOccurred()
        onTranslateInteraction?()
        scheduleHideTranslateButton(after: 3.5)

        switch translationStatus {
        case .available(let payload):
            isTranslationEnabled.toggle()
            persistTranslationPreference(isTranslationEnabled)
            updateTranslateButtonAppearance(animated: true)
            canvasView.updateTranslations(
                payload.lineTranslations,
                showTranslation: isTranslationEnabled,
                animated: true
            )
        case .loading:
            isTranslationEnabled.toggle()
            persistTranslationPreference(isTranslationEnabled)
            pendingUnavailableToast = isTranslationEnabled
            updateTranslateButtonAppearance(animated: true)
        case .idle:
            isTranslationEnabled = true
            persistTranslationPreference(true)
            pendingUnavailableToast = true
            if let trackId = currentTrackId, let lyrics = currentLyrics {
                startTranslationFetch(trackId: trackId, lyrics: lyrics)
            }
        case .unavailable:
            showTranslateToast("karaoke_translation_unavailable".localized)
        case .sameLanguage:
            setTranslateButtonVisible(false, animated: true)
        }
    }

    private func persistTranslationPreference(_ enabled: Bool) {
        var updated = UserDefaults.karaokeOptions
        updated.showTranslation = enabled
        UserDefaults.karaokeOptions = updated
        options = updated
    }

    private func presentTranslateButtonTemporarily(duration: TimeInterval) {
        guard canShowTranslateControl else { return }
        if usesSharedBackdrop {
            // Host container controls chrome visibility lifecycle in unified immersive mode.
            setTranslateButtonVisible(isHostChromeExternallyVisible, animated: true)
            return
        }
        setTranslateButtonVisible(true, animated: true)
        scheduleHideTranslateButton(after: duration)
    }

    private func scheduleHideTranslateButton(after seconds: TimeInterval) {
        guard !usesSharedBackdrop else { return }
        hideTranslateButtonWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            self?.setTranslateButtonVisible(false, animated: true)
        }
        hideTranslateButtonWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
    }

    private func setTranslateButtonVisible(_ visible: Bool, animated: Bool, delay: TimeInterval = 0) {
        let resolved = visible && canShowTranslateControl
        isTranslateButtonVisible = resolved
        if !resolved {
            hideTranslateButtonWorkItem?.cancel()
            hideTranslateButtonWorkItem = nil
        }

        translateButtonContainer.isUserInteractionEnabled = resolved

        let applyState = {
            self.translateButtonContainer.alpha = resolved ? 1.0 : 0.0
            self.translateButtonContainer.transform = resolved
                ? .identity
                : CGAffineTransform(scaleX: 0.86, y: 0.86)
        }

        if animated {
            UIView.animate(
                withDuration: resolved ? 0.26 : 0.28,
                delay: resolved ? delay : 0,
                usingSpringWithDamping: resolved ? 0.82 : 1.0,
                initialSpringVelocity: resolved ? 0.45 : 0.0,
                options: [.allowUserInteraction, .beginFromCurrentState],
                animations: applyState
            )
        } else {
            applyState()
        }
    }

    private func updateTranslateButtonAppearance(animated: Bool = false) {
        let isLoading: Bool
        let isActiveVisual: Bool
        switch translationStatus {
        case .loading:
            isLoading = true
            isActiveVisual = isTranslationEnabled
        case .available:
            isLoading = false
            isActiveVisual = isTranslationEnabled
        case .idle, .unavailable, .sameLanguage:
            isLoading = false
            isActiveVisual = false
        }

        if isLoading {
            translateSpinner.startAnimating()
        } else {
            translateSpinner.stopAnimating()
        }
        translateSpinner.color = UIColor.white.withAlphaComponent(0.92)

        let applyGlyph = {
            let targetLang = AppleMusicTranslationLanguagePolicy.preferredTargetLanguage()
            switch targetLang {
            case .simplifiedChinese:
                self.translateButton.setImage(nil, for: .normal)
                self.translateButton.setTitle(isActiveVisual ? "\u{539F}" : "\u{8BD1}", for: .normal)
            case .traditionalChinese:
                self.translateButton.setImage(nil, for: .normal)
                self.translateButton.setTitle(isActiveVisual ? "\u{539F}" : "\u{8B6F}", for: .normal)
            case .other:
                self.translateButton.setTitle(nil, for: .normal)
                let symbolCfg = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
                let primaryName = isActiveVisual ? "character.bubble.fill" : "translate"
                let fallbackName = isActiveVisual ? "textformat" : "character.bubble"
                let img = UIImage(systemName: primaryName, withConfiguration: symbolCfg)
                    ?? UIImage(systemName: fallbackName, withConfiguration: symbolCfg)
                self.translateButton.setImage(img, for: .normal)
            }
            let fg = UIColor.white.withAlphaComponent(isActiveVisual ? 0.96 : 0.88)
            self.translateButton.setTitleColor(fg, for: .normal)
            self.translateButton.tintColor = fg
        }

        let stateChanged = (lastAppliedButtonActiveState != isActiveVisual)
        lastAppliedButtonActiveState = isActiveVisual

        if animated && stateChanged {
            UIView.transition(
                with: translateButton,
                duration: 0.18,
                options: [.transitionCrossDissolve, .allowUserInteraction],
                animations: applyGlyph
            )
        } else {
            UIView.performWithoutAnimation {
                applyGlyph()
                self.translateButton.layoutIfNeeded()
            }
        }

        let applyAlpha = {
            self.translateButton.alpha = isLoading ? 0.0 : 1.0
        }
        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState], animations: applyAlpha)
        } else {
            applyAlpha()
        }
    }

    private func showTranslateToast(_ message: String) {
        toastWorkItem?.cancel()
        translateToastLabel.text = message
        layoutTranslateToast()
        translateToastView.transform = CGAffineTransform(translationX: 8, y: 0)
        UIView.animate(withDuration: 0.24, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            self.translateToastView.alpha = 1.0
            self.translateToastView.transform = .identity
        }
        let hideItem = DispatchWorkItem { [weak self] in
            guard let self else { return }
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseIn, .beginFromCurrentState]) {
                self.translateToastView.alpha = 0.0
            }
        }
        toastWorkItem = hideItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: hideItem)
    }

    private func dismissSelf(animated: Bool) {
        stopTimersAndObservers()
        onDismissCallback(animated)
    }
}
