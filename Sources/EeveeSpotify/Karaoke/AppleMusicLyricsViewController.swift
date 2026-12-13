import UIKit

/// Native UIKit root controller delivering a clean, distraction-free 1:1 Apple Music lyrics page:
/// - Multi-pass fluid artwork Metal background with crossfade & pause deceleration
/// - 120Hz CADisplayLink spring-cascade syllable lyrics canvas (tap-to-seek, drag-to-browse)
/// - Minimal centered top grabber pill only (swipe down or tap grabber to dismiss cleanly without flash)
final class AppleMusicLyricsViewController: UIViewController {
    private let backgroundView = AppleMusicFluidBackgroundView()
    private let canvasView = AppleMusicLyricsCanvasView()
    private let topDismissArea = UIView()
    private let grabberView = UIView()
    private let loadingIndicator = UIActivityIndicatorView(style: .medium)

    private let albumArtProvider = AppleMusicAlbumArtProvider()

    private var currentTrackId: String?
    private var currentLyrics: KaraokeLyricsDto?
    private var options: KaraokeOptions = UserDefaults.karaokeOptions

    private var observers: [NSObjectProtocol] = []
    private var missingLyricsRetries = 0
    private var retryWorkItem: DispatchWorkItem?
    private var isDismissing = false
    private var hasAppeared = false
    private var pendingAutoDismiss = false

    private let onDismissCallback: (Bool) -> Void
    private let onFallbackToNative: (() -> Void)?
    private let isEmbeddedInNative: Bool

    init(
        trackId: String?,
        lyrics: KaraokeLyricsDto?,
        isEmbeddedInNative: Bool = false,
        onDismiss: @escaping (Bool) -> Void,
        onFallbackToNative: (() -> Void)? = nil
    ) {
        self.currentTrackId = trackId
        self.currentLyrics = lyrics
        self.isEmbeddedInNative = isEmbeddedInNative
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

        view.backgroundColor = .clear
        setupHierarchy()
        wireCallbacks()
        setupPullToDismiss()
        installObservers()

        backgroundView.setBackgroundStyle(options.backgroundStyle)
        var seededInitialArt = false
        if let immediate = AppleMusicAlbumArtProvider.immediateArtworkForCurrentTrack() {
            backgroundView.setInitialArtwork(immediate.image, dominantColors: immediate.colors)
            seededInitialArt = true
        }
        applyLyrics(currentLyrics)
        refreshPlaybackState()
        albumArtProvider.start(skipInitialLoadIfAlreadySeeded: seededInitialArt)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        options = UserDefaults.karaokeOptions
        backgroundView.setBackgroundStyle(options.backgroundStyle)
        canvasView.setOptions(options, showPronunciation: false)
        backgroundView.setActive(true)
        // Lay out immediately before the presentation transition starts so frame 0 has exact line spacing.
        view.layoutIfNeeded()
        canvasView.startDisplayLink()
        syncTrackAndLyricsIfNeeded()
        refreshPlaybackState()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        if pendingAutoDismiss {
            pendingAutoDismiss = false
            dismissSelf(animated: true)
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hasAppeared = false
        backgroundView.setActive(false)
        canvasView.stopDisplayLink()
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            stopTimersAndObservers()
            KaraokeOverlayPresenter.clearIfActive(self)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        // Never overwrite frames while interactively sliding the view off-screen.
        guard !isDismissing, view.transform == .identity else { return }

        backgroundView.frame = view.bounds

        let safeTop = view.safeAreaInsets.top
        let safeBottom = view.safeAreaInsets.bottom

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

        let canvasTop = safeTop + topBarH
        let canvasBottom = view.bounds.height - max(10, safeBottom)
        canvasView.frame = CGRect(
            x: 0,
            y: canvasTop,
            width: view.bounds.width,
            height: max(160, canvasBottom - canvasTop)
        )
        canvasView.updateViewportBoundsChanged(snap: !hasAppeared)

        loadingIndicator.center = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
    }

    // MARK: - Setup

    private func setupHierarchy() {
        view.addSubview(backgroundView)
        view.addSubview(canvasView)

        topDismissArea.backgroundColor = .clear
        view.addSubview(topDismissArea)

        grabberView.backgroundColor = UIColor.white.withAlphaComponent(0.30)
        grabberView.layer.cornerRadius = 2.5
        topDismissArea.addSubview(grabberView)

        loadingIndicator.color = UIColor.white.withAlphaComponent(0.75)
        loadingIndicator.hidesWhenStopped = true
        view.addSubview(loadingIndicator)
    }

    private func wireCallbacks() {
        albumArtProvider.onArtworkUpdated = { [weak self] image, colors in
            self?.backgroundView.updateArtwork(image, dominantColors: colors)
        }

        canvasView.onSeekToMs = { ms in
            KaraokePlaybackController.shared.seek(toMs: ms)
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
        canvasView.stopDisplayLink()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        observers.removeAll()
    }

    private func refreshPlaybackState() {
        backgroundView.setPlaying(KaraokePlaybackTracker.shared.isPlaying())
    }

    private func syncTrackAndLyricsIfNeeded() {
        let liveTrackId = KaraokePlaybackTracker.shared.currentTrackId()
        let trackChanged = liveTrackId != currentTrackId
        if trackChanged {
            currentTrackId = liveTrackId
            missingLyricsRetries = 0
            retryWorkItem?.cancel()
            retryWorkItem = nil
            albumArtProvider.refreshIfTrackChanged(force: false)
        }

        guard let liveTrackId else {
            applyLyrics(nil)
            if isEmbeddedInNative {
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
            loadingIndicator.startAnimating()
            prefetchLyricsIfNeeded(trackId: liveTrackId)
            scheduleMissingLyricsRetry(trackId: liveTrackId)
        }
    }

    private func scheduleMissingLyricsRetry(trackId: String) {
        retryWorkItem?.cancel()
        guard missingLyricsRetries < 4 else {
            loadingIndicator.stopAnimating()
            if isEmbeddedInNative {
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
        if lyrics != nil {
            loadingIndicator.stopAnimating()
        }
        canvasView.setOptions(options, showPronunciation: false)
        canvasView.setLyrics(lyrics)
    }

    private func dismissSelf(animated: Bool) {
        stopTimersAndObservers()
        onDismissCallback(animated)
    }
}
