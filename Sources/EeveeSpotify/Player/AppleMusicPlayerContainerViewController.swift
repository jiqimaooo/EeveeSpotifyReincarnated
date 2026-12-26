import AVFoundation
import AVKit
import EeveeSpotifyC
import SwiftUI
import UIKit

/// Unified full-screen Apple Music-style player container holding a single opaque
/// `AppleMusicFluidBackgroundView` and driving zero-flash spring hero transitions between
/// `.nowPlaying`, full-screen auto-immersive bilingual `.lyrics`, and in-backdrop `.queue`.
@available(iOS 15.0, *)
final class AppleMusicPlayerContainerViewController: UIViewController {
    // MARK: - Opaque Card Shell & Shared Fluid Backdrop
    private let cardShellView = UIView()
    private let backgroundView = AppleMusicFluidBackgroundView()
    private let albumArtProvider = AppleMusicAlbumArtProvider()
    private let topDismissArea = UIView()
    private let grabberView = UIView()

    // MARK: - Shared Hero Elements (morph continuously between .nowPlaying and compact header in .lyrics / .queue)
    private let artworkShadowContainer = UIView()
    private let artworkImageView = UIImageView()
    private let artworkHairlineBorder = CALayer()
    private let titleFadeContainer = UIView()
    private let titleFadeMask = CAGradientLayer()
    private let titleLabel = UILabel()
    private let explicitBadge = UILabel()
    private let artistButton = UIButton(type: .system)
    private let likeButton = AppleMusicIconPillButton(shape: .circle, restingFillColor: .clear)
    private let moreButton = AppleMusicIconPillButton(shape: .circle, restingFillColor: .clear)

    // MARK: - Now Playing Controls Layer
    private let controlsLayer = UIView()
    private let scrubber = AppleMusicFluidSlider()
    private let elapsedLabel = UILabel()
    private let statusPillContainer = UIView()
    private let statusPillLabel = UILabel()
    private let remainingLabel = UILabel()
    private let shuffleButton = AppleMusicIconPillButton(shape: .roundedSquare(9), restingFillColor: .clear)
    private let prevButton = AppleMusicTransportButton(haloDiameter: 58)
    private let playPauseButton = AppleMusicTransportButton(haloDiameter: 74)
    private let nextButton = AppleMusicTransportButton(haloDiameter: 58)
    private let repeatButton = AppleMusicIconPillButton(shape: .roundedSquare(9), restingFillColor: .clear)
    private let volumeBar = AppleMusicVolumeBarView()

    // MARK: - Persistent Bottom Toolbar (Lyrics / Audio Output / Queue)
    private let bottomToolbar = UIView()
    private let lyricsToggleButton = AppleMusicIconPillButton(shape: .roundedSquare(10), restingFillColor: .clear)
    private let outputButton = AppleMusicIconPillButton(shape: .circle, restingFillColor: .clear)
    private let outputNameLabel = UILabel()
    private let queueButton = AppleMusicIconPillButton(shape: .roundedSquare(10), restingFillColor: .clear)
    private let hiddenRoutePicker = AVRoutePickerView(frame: CGRect(x: -1000, y: -1000, width: 32, height: 32))

    // MARK: - Embedded Lyrics & In-Backdrop Queue Stages
    private let lyricsContainerView = UIView()
    private var embeddedLyricsVC: AppleMusicLyricsViewController?
    private let queueView = AppleMusicQueueView()

    // MARK: - Transient Mode Feedback Toast
    private let modeToastContainer = UIView()
    private let modeToastLabel = UILabel()
    private var modeToastHideWorkItem: DispatchWorkItem?

    // MARK: - State
    private var mode: AppleMusicPlayerMode
    private var currentSnapshot = KaraokePlaybackTracker.shared.snapshot()
    private var currentTrackId: String?
    private var isSavedTrack: Bool = false
    private var hasKnownSavedState: Bool = false
    private var isPlayingVisual: Bool = false
    private var isScrubbing: Bool = false
    private var isDismissing: Bool = false
    private var isAnimatingMode: Bool = false
    private var hasAppeared: Bool = false
    private var isLyricsChromeVisible: Bool = true
    private var lyricsChromeAutoHideWorkItem: DispatchWorkItem?
    private var modeTransitionToken: UInt64 = 0
    private var displayLink: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    private let modeFeedback = UIImpactFeedbackGenerator(style: .medium)
    private let tapFeedback = UIImpactFeedbackGenerator(style: .light)

    private var dominantColors: [UIColor] = []

    init(initialMode: AppleMusicPlayerMode = .nowPlaying) {
        self.mode = initialMode
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = .dark
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .coverVertical
        modalPresentationCapturesStatusBarAppearance = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        cancelLyricsChromeAutoHide()
        modeToastHideWorkItem?.cancel()
        stopDisplayLink()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
        AppleMusicPlayerPresenter.clearIfActive(self)
    }

    override var preferredStatusBarStyle: UIStatusBarStyle { .lightContent }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        EeveeMarkGlassOwnView(view)
        view.backgroundColor = .clear
        setupHierarchy()
        setupActions()
        setupGestures()
        installObservers()

        backgroundView.setBackgroundStyle(.fluidArtwork)
        backgroundView.setDimAmount(targetDimAmount(for: mode))

        var seededInitialArt = false
        if let immediate = AppleMusicAlbumArtProvider.immediateArtworkForCurrentTrack() {
            applyArtworkImage(immediate.image, colors: immediate.colors, animated: false, isInitial: true)
            seededInitialArt = true
        }
        albumArtProvider.onArtworkUpdated = { [weak self] image, colors in
            self?.applyArtworkImage(image, colors: colors, animated: true, isInitial: false)
        }
        albumArtProvider.start(skipInitialLoadIfAlreadySeeded: seededInitialArt)

        if mode == .lyrics {
            ensureEmbeddedLyricsLoaded()
        }
        syncFromSnapshot(animated: false)
        applyModeVisuals(for: mode)
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        backgroundView.setBackgroundStyle(.fluidArtwork)
        backgroundView.setActive(true)
        view.layoutIfNeeded()
        syncFromSnapshot(animated: false)
        volumeBar.refreshFromSystem()
        if mode == .lyrics {
            embeddedLyricsVC?.setCanvasActive(true)
            setLyricsChromeVisible(true, animated: false)
            scheduleLyricsChromeAutoHide(after: 2.0)
        }
        startDisplayLinkIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
        startDisplayLinkIfNeeded()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hasAppeared = false
        cancelLyricsChromeAutoHide()
        stopDisplayLink()
        backgroundView.setActive(false)
        embeddedLyricsVC?.setCanvasActive(false)
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if isBeingDismissed || presentingViewController == nil {
            AppleMusicPlayerPresenter.clearIfActive(self)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard !isDismissing, !isAnimatingMode, cardShellView.transform == .identity else { return }
        layoutAllElements(for: mode)
    }

    // MARK: - External & Internal Three-Mode Hero Switching (.nowPlaying <-> .lyrics <-> .queue)

    func switchMode(_ targetMode: AppleMusicPlayerMode, animated: Bool) {
        guard targetMode != mode else { return }
        let previousMode = mode
        modeTransitionToken &+= 1
        let transitionToken = modeTransitionToken
        cancelLyricsChromeAutoHide()
        embeddedLyricsVC?.cancelPendingChromeMaskAnimations()

        if targetMode == .lyrics {
            ensureEmbeddedLyricsLoaded()
        }
        mode = targetMode
        isLyricsChromeVisible = true
        modeFeedback.impactOccurred(intensity: 0.5)

        if targetMode == .lyrics {
            updateEmbeddedLyricsInsets()
            embeddedLyricsVC?.view.layoutIfNeeded()
            embeddedLyricsVC?.setEmbeddedChromeVisible(true, animated: false)
            embeddedLyricsVC?.setCanvasActive(true)
        } else if targetMode == .queue {
            KaraokePlaybackTracker.shared.refreshFullQueueIfNeeded(force: true)
            queueView.update(snapshot: currentSnapshot)
            queueView.scrollToTop(animated: false)
        }

        backgroundView.setDimAmount(targetDimAmount(for: targetMode))
        startDisplayLinkIfNeeded()

        guard animated else {
            layoutAllElements(for: targetMode)
            applyModeVisuals(for: targetMode)
            applyHeroChromeOpacity(visible: true)
            if targetMode != .lyrics {
                embeddedLyricsVC?.setCanvasActive(false)
            }
            controlsLayer.isHidden = (targetMode != .nowPlaying)
            lyricsContainerView.isHidden = (targetMode != .lyrics)
            queueView.isHidden = (targetMode != .queue)
            if targetMode == .lyrics {
                scheduleLyricsChromeAutoHide(after: 2.0)
            }
            return
        }

        isAnimatingMode = true
        let shellCenter = CGPoint(x: cardShellView.bounds.midX, y: cardShellView.bounds.midY)
        if targetMode == .lyrics {
            lyricsContainerView.transform = .identity
            lyricsContainerView.bounds = cardShellView.bounds
            lyricsContainerView.center = shellCenter
            lyricsContainerView.isHidden = false
            lyricsContainerView.alpha = 0
            lyricsContainerView.transform = CGAffineTransform(translationX: 0, y: 12)
        } else if targetMode == .queue {
            queueView.transform = .identity
            queueView.isHidden = false
            queueView.alpha = 0
            queueView.transform = CGAffineTransform(translationX: 0, y: 14)
        } else {
            controlsLayer.isHidden = false
            controlsLayer.alpha = 0
        }

        // Always restore full chrome visibility when leaving immersive lyrics or entering a new mode.
        if previousMode == .lyrics {
            setHeroChromeInteractionEnabled(true)
        }

        // Stage 1: Fade outgoing content out promptly so flying hero artwork never collides with text.
        if previousMode == .nowPlaying {
            UIView.animate(
                withDuration: 0.16,
                delay: 0,
                options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]
            ) {
                self.controlsLayer.alpha = 0.0
            }
        } else if previousMode == .lyrics {
            UIView.animate(
                withDuration: 0.16,
                delay: 0,
                options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]
            ) {
                self.lyricsContainerView.alpha = 0.0
                self.lyricsContainerView.transform = CGAffineTransform(translationX: 0, y: 10)
            }
        } else if previousMode == .queue {
            UIView.animate(
                withDuration: 0.16,
                delay: 0,
                options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]
            ) {
                self.queueView.alpha = 0.0
                self.queueView.transform = CGAffineTransform(translationX: 0, y: 12)
            }
        }

        // Stage 2: Morph shared hero artwork, metadata, and toolbar with spring physics.
        let animator = UIViewPropertyAnimator(duration: 0.48, dampingRatio: 0.90) {
            self.layoutAllElements(for: targetMode)
            self.applyModeChromeVisuals(for: targetMode)
            self.applyHeroChromeOpacity(visible: true)
        }

        // Stage 3: Fade incoming content in slightly after the artwork clears center stage so
        // lyrics and queue strictly appear below the settled artwork header with zero overlap.
        if targetMode == .lyrics {
            UIView.animate(
                withDuration: 0.30,
                delay: 0.14,
                options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]
            ) {
                self.lyricsContainerView.alpha = 1.0
                self.lyricsContainerView.transform = .identity
            }
        } else if targetMode == .queue {
            UIView.animate(
                withDuration: 0.28,
                delay: 0.12,
                options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]
            ) {
                self.queueView.alpha = 1.0
                self.queueView.transform = .identity
            }
        } else {
            UIView.animate(
                withDuration: 0.26,
                delay: 0.10,
                options: [.allowUserInteraction, .curveEaseOut, .beginFromCurrentState]
            ) {
                self.controlsLayer.alpha = 1.0
            }
        }

        animator.addCompletion { [weak self] _ in
            guard let self, self.modeTransitionToken == transitionToken else { return }
            self.isAnimatingMode = false
            self.lyricsContainerView.transform = .identity
            self.queueView.transform = .identity
            self.applyModeVisuals(for: self.mode)
            self.controlsLayer.isHidden = (self.mode != .nowPlaying)
            self.lyricsContainerView.isHidden = (self.mode != .lyrics)
            self.queueView.isHidden = (self.mode != .queue)
            if self.mode != .lyrics {
                self.embeddedLyricsVC?.setCanvasActive(false)
            }
            self.layoutAllElements(for: self.mode)
            if self.mode == .lyrics {
                self.scheduleLyricsChromeAutoHide(after: 2.0)
            }
        }
        animator.startAnimation()
    }

    private func targetDimAmount(for targetMode: AppleMusicPlayerMode) -> Float {
        switch targetMode {
        case .nowPlaying: return 0.0
        case .lyrics: return 0.14
        case .queue: return 0.16
        }
    }

    // MARK: - Immersive Lyrics Auto-Hide Chrome

    private func scheduleLyricsChromeAutoHide(after delay: TimeInterval) {
        cancelLyricsChromeAutoHide()
        guard mode == .lyrics else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.mode == .lyrics, !self.isAnimatingMode, !self.isDismissing else { return }
            // Keep chrome visible while a modal sheet (Equalizer, Speed/Pitch, Share) is presented on top.
            if self.presentedViewController != nil {
                self.scheduleLyricsChromeAutoHide(after: 3.0)
                return
            }
            self.setLyricsChromeVisible(false, animated: true)
        }
        lyricsChromeAutoHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cancelLyricsChromeAutoHide() {
        lyricsChromeAutoHideWorkItem?.cancel()
        lyricsChromeAutoHideWorkItem = nil
    }

    private func toggleLyricsChromeFromTap() {
        guard mode == .lyrics, !isAnimatingMode else { return }
        if isLyricsChromeVisible {
            cancelLyricsChromeAutoHide()
            setLyricsChromeVisible(false, animated: true)
        } else {
            setLyricsChromeVisible(true, animated: true)
            scheduleLyricsChromeAutoHide(after: 3.5)
        }
    }

    private func setLyricsChromeVisible(_ visible: Bool, animated: Bool) {
        guard mode == .lyrics else { return }
        isLyricsChromeVisible = visible
        setHeroChromeInteractionEnabled(visible)

        // Two-phase choreography so top/bottom lyrics NEVER collide with the artwork header or toolbar:
        // - Hiding chrome: artwork header & toolbar fade out first (0.30s), then the lyrics mask
        //   opens to full-bleed (delay 0.18s, duration 0.38s) once the artwork is nearly gone.
        // - Revealing chrome: lyrics mask retracts first (0.18s, delay 0) to clear space, then the
        //   artwork header & toolbar ease in cleanly (delay 0.08s, duration 0.26s).
        embeddedLyricsVC?.setEmbeddedChromeVisible(
            visible,
            animated: animated,
            maskDuration: visible ? 0.18 : 0.38,
            maskDelay: visible ? 0.0 : 0.18,
            buttonDelay: visible ? 0.08 : 0.0
        )

        let apply = {
            self.applyHeroChromeOpacity(visible: visible)
            self.applyLyricsChromeOffsets(visible: visible)
        }

        if animated {
            if visible {
                UIView.animate(
                    withDuration: 0.26,
                    delay: 0.08,
                    usingSpringWithDamping: 0.88,
                    initialSpringVelocity: 0.35,
                    options: [.allowUserInteraction, .beginFromCurrentState],
                    animations: apply
                )
            } else {
                UIView.animate(
                    withDuration: 0.30,
                    delay: 0,
                    options: [.allowUserInteraction, .curveEaseInOut, .beginFromCurrentState],
                    animations: apply
                )
            }
        } else {
            apply()
        }
    }

    private func setHeroChromeInteractionEnabled(_ enabled: Bool) {
        let headerViews: [UIView] = [
            artworkShadowContainer,
            titleFadeContainer,
            explicitBadge,
            artistButton,
            likeButton,
            moreButton,
            bottomToolbar,
        ]
        for v in headerViews {
            v.isUserInteractionEnabled = enabled
        }
    }

    private func applyHeroChromeOpacity(visible: Bool) {
        let alpha: CGFloat = (mode == .lyrics && !visible) ? 0.0 : 1.0
        artworkShadowContainer.alpha = alpha
        titleFadeContainer.alpha = alpha
        explicitBadge.alpha = alpha
        artistButton.alpha = alpha
        likeButton.alpha = alpha * ((currentTrackId != nil && EeveeCollectionCanMutateSavedState()) ? 1.0 : 0.55)
        moreButton.alpha = alpha
        bottomToolbar.alpha = alpha
        grabberView.alpha = (mode == .lyrics && !visible) ? 0.22 : 1.0
    }

    private func applyLyricsChromeOffsets(visible: Bool) {
        guard mode == .lyrics else {
            resetChromeTransforms()
            return
        }
        let topShift: CGAffineTransform = visible ? .identity : CGAffineTransform(translationX: 0, y: -8)
        let bottomShift: CGAffineTransform = visible ? .identity : CGAffineTransform(translationX: 0, y: 12)
        artworkShadowContainer.transform = topShift
        titleFadeContainer.transform = topShift
        explicitBadge.transform = topShift
        artistButton.transform = topShift
        likeButton.transform = topShift
        moreButton.transform = topShift
        bottomToolbar.transform = bottomShift
    }

    private func resetChromeTransforms() {
        titleFadeContainer.transform = .identity
        explicitBadge.transform = .identity
        artistButton.transform = .identity
        likeButton.transform = .identity
        moreButton.transform = .identity
        bottomToolbar.transform = .identity
    }

    // MARK: - View Hierarchy

    private func setupHierarchy() {
        cardShellView.backgroundColor = UIColor(red: 0.08, green: 0.08, blue: 0.11, alpha: 1.0)
        cardShellView.clipsToBounds = true
        cardShellView.layer.cornerCurve = .continuous
        cardShellView.overrideUserInterfaceStyle = .dark
        EeveeMarkGlassOwnView(cardShellView)
        view.addSubview(cardShellView)

        cardShellView.addSubview(backgroundView)

        lyricsContainerView.backgroundColor = .clear
        lyricsContainerView.isHidden = (mode != .lyrics)
        cardShellView.addSubview(lyricsContainerView)

        queueView.isHidden = (mode != .queue)
        cardShellView.addSubview(queueView)

        controlsLayer.backgroundColor = .clear
        controlsLayer.isHidden = (mode != .nowPlaying)
        cardShellView.addSubview(controlsLayer)

        topDismissArea.backgroundColor = .clear
        cardShellView.addSubview(topDismissArea)

        grabberView.backgroundColor = UIColor.white.withAlphaComponent(0.36)
        grabberView.layer.cornerRadius = 2.5
        grabberView.isUserInteractionEnabled = false
        topDismissArea.addSubview(grabberView)

        // Shared Hero Artwork
        artworkShadowContainer.backgroundColor = .clear
        artworkShadowContainer.layer.shadowColor = UIColor.black.cgColor
        artworkShadowContainer.layer.shadowOpacity = 0.42
        artworkShadowContainer.layer.shadowRadius = 36
        artworkShadowContainer.layer.shadowOffset = CGSize(width: 0, height: 18)
        cardShellView.addSubview(artworkShadowContainer)

        artworkImageView.contentMode = .scaleAspectFill
        artworkImageView.clipsToBounds = true
        artworkImageView.backgroundColor = UIColor(white: 0.14, alpha: 1.0)
        artworkImageView.layer.cornerCurve = .continuous
        artworkImageView.layer.cornerRadius = 11
        artworkImageView.isUserInteractionEnabled = true
        artworkShadowContainer.addSubview(artworkImageView)

        artworkHairlineBorder.borderColor = UIColor.white.withAlphaComponent(0.08).cgColor
        artworkHairlineBorder.borderWidth = 0.5
        artworkHairlineBorder.cornerCurve = .continuous
        artworkHairlineBorder.cornerRadius = 11
        artworkImageView.layer.addSublayer(artworkHairlineBorder)

        // Shared Hero Metadata
        titleFadeContainer.backgroundColor = .clear
        titleFadeContainer.clipsToBounds = true
        cardShellView.addSubview(titleFadeContainer)

        titleFadeMask.startPoint = CGPoint(x: 0, y: 0.5)
        titleFadeMask.endPoint = CGPoint(x: 1, y: 0.5)
        titleFadeMask.colors = [UIColor.white.cgColor, UIColor.white.cgColor, UIColor.clear.cgColor]
        titleFadeMask.locations = [0.0, 0.90, 1.0]

        titleLabel.textColor = .white
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byClipping
        titleFadeContainer.addSubview(titleLabel)

        explicitBadge.text = "E"
        explicitBadge.font = .systemFont(ofSize: 9.5, weight: .bold)
        explicitBadge.textColor = UIColor(white: 0.08, alpha: 0.92)
        explicitBadge.backgroundColor = UIColor.white.withAlphaComponent(0.62)
        explicitBadge.textAlignment = .center
        explicitBadge.layer.cornerRadius = 3
        explicitBadge.clipsToBounds = true
        explicitBadge.isHidden = true
        cardShellView.addSubview(explicitBadge)

        artistButton.contentHorizontalAlignment = .leading
        artistButton.setTitleColor(UIColor.white.withAlphaComponent(0.72), for: .normal)
        artistButton.setTitleColor(UIColor.white.withAlphaComponent(0.98), for: .highlighted)
        artistButton.titleLabel?.lineBreakMode = .byTruncatingTail
        cardShellView.addSubview(artistButton)

        likeButton.setSymbol("heart", pointSize: 19.5, weight: .medium)
        likeButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.90)
        likeButton.activeTintColor = .white
        likeButton.activeFillColor = .clear
        cardShellView.addSubview(likeButton)

        moreButton.setSymbol("ellipsis", pointSize: 19.5, weight: .semibold)
        moreButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.90)
        moreButton.button.showsMenuAsPrimaryAction = true
        cardShellView.addSubview(moreButton)

        // Scrubber + Time Row
        controlsLayer.addSubview(scrubber)

        let timeFont = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        elapsedLabel.font = timeFont
        elapsedLabel.textColor = UIColor.white.withAlphaComponent(0.48)
        elapsedLabel.textAlignment = .left
        elapsedLabel.text = "0:00"
        controlsLayer.addSubview(elapsedLabel)

        // Shown ONLY when an active sleep timer countdown is running.
        statusPillContainer.backgroundColor = UIColor.white.withAlphaComponent(0.14)
        statusPillContainer.layer.cornerCurve = .continuous
        statusPillContainer.layer.cornerRadius = 5.5
        statusPillContainer.isHidden = true
        controlsLayer.addSubview(statusPillContainer)

        statusPillLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        statusPillLabel.textColor = UIColor.white.withAlphaComponent(0.68)
        statusPillLabel.textAlignment = .center
        statusPillLabel.lineBreakMode = .byTruncatingTail
        statusPillContainer.addSubview(statusPillLabel)

        remainingLabel.font = timeFont
        remainingLabel.textColor = UIColor.white.withAlphaComponent(0.48)
        remainingLabel.textAlignment = .right
        remainingLabel.text = "-0:00"
        controlsLayer.addSubview(remainingLabel)

        // Transport Controls Row
        shuffleButton.setSymbol("shuffle", pointSize: 16.5, weight: .semibold)
        shuffleButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.62)
        shuffleButton.activeTintColor = UIColor(white: 0.10, alpha: 1.0)
        shuffleButton.activeFillColor = UIColor.white.withAlphaComponent(0.86)
        controlsLayer.addSubview(shuffleButton)

        prevButton.setSymbol("backward.fill", pointSize: 31, weight: .bold)
        controlsLayer.addSubview(prevButton)

        playPauseButton.setSymbol("play.fill", pointSize: 44, weight: .bold)
        controlsLayer.addSubview(playPauseButton)

        nextButton.setSymbol("forward.fill", pointSize: 31, weight: .bold)
        controlsLayer.addSubview(nextButton)

        repeatButton.setSymbol("repeat", pointSize: 16.5, weight: .semibold)
        repeatButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.62)
        repeatButton.activeTintColor = UIColor(white: 0.10, alpha: 1.0)
        repeatButton.activeFillColor = UIColor.white.withAlphaComponent(0.86)
        controlsLayer.addSubview(repeatButton)

        // Volume Bar
        controlsLayer.addSubview(volumeBar)

        // Bottom Persistent Toolbar
        bottomToolbar.backgroundColor = .clear
        cardShellView.addSubview(bottomToolbar)

        lyricsToggleButton.setSymbol("quote.bubble", pointSize: 19.5, weight: .semibold)
        lyricsToggleButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.66)
        lyricsToggleButton.activeTintColor = UIColor(white: 0.12, alpha: 1.0)
        lyricsToggleButton.activeFillColor = UIColor.white.withAlphaComponent(0.86)
        bottomToolbar.addSubview(lyricsToggleButton)

        outputButton.setSymbol("airplayaudio", pointSize: 19.5, weight: .semibold)
        outputButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.66)
        bottomToolbar.addSubview(outputButton)

        outputNameLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        outputNameLabel.textColor = UIColor.white.withAlphaComponent(0.62)
        outputNameLabel.textAlignment = .center
        outputNameLabel.lineBreakMode = .byTruncatingTail
        bottomToolbar.addSubview(outputNameLabel)

        queueButton.setSymbol("list.bullet", pointSize: 19.5, weight: .semibold)
        queueButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.66)
        queueButton.activeTintColor = UIColor(white: 0.12, alpha: 1.0)
        queueButton.activeFillColor = UIColor.white.withAlphaComponent(0.86)
        bottomToolbar.addSubview(queueButton)

        hiddenRoutePicker.alpha = 0.01
        hiddenRoutePicker.prioritizesVideoDevices = false
        cardShellView.addSubview(hiddenRoutePicker)

        modeToastContainer.backgroundColor = UIColor(white: 0.10, alpha: 0.82)
        modeToastContainer.layer.cornerCurve = .continuous
        modeToastContainer.layer.cornerRadius = 15
        modeToastContainer.layer.borderColor = UIColor.white.withAlphaComponent(0.14).cgColor
        modeToastContainer.layer.borderWidth = 0.5
        modeToastContainer.isUserInteractionEnabled = false
        modeToastContainer.alpha = 0
        modeToastContainer.isHidden = true
        cardShellView.addSubview(modeToastContainer)

        modeToastLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        modeToastLabel.textColor = .white
        modeToastLabel.textAlignment = .center
        modeToastLabel.numberOfLines = 1
        modeToastContainer.addSubview(modeToastLabel)
    }

    // MARK: - Layout Calculation

    private func layoutAllElements(for targetMode: AppleMusicPlayerMode) {
        let bounds = view.bounds
        let safeTop = view.safeAreaInsets.top
        let safeBottom = view.safeAreaInsets.bottom
        let horizontalPad: CGFloat = min(32, max(26, bounds.width * 0.072))
        let contentW = max(200, bounds.width - horizontalPad * 2)

        cardShellView.frame = bounds
        let shellCenter = CGPoint(x: cardShellView.bounds.midX, y: cardShellView.bounds.midY)
        backgroundView.frame = cardShellView.bounds
        // Always position transform-animated stage containers via bounds+center so UIKit never
        // counter-shifts center.y while a translation transform is active.
        controlsLayer.bounds = cardShellView.bounds
        controlsLayer.center = shellCenter
        lyricsContainerView.bounds = cardShellView.bounds
        lyricsContainerView.center = shellCenter

        let grabberAreaH: CGFloat = 28
        topDismissArea.frame = CGRect(x: 0, y: safeTop, width: bounds.width, height: grabberAreaH + 14)
        grabberView.frame = CGRect(x: (bounds.width - 38) * 0.5, y: 7, width: 38, height: 5)

        let toolbarH: CGFloat = 54
        let toolbarBottomPad = max(12, safeBottom + 4)
        let toolbarRect = CGRect(
            x: horizontalPad,
            y: bounds.height - toolbarBottomPad - toolbarH,
            width: contentW,
            height: toolbarH
        )
        bottomToolbar.bounds = CGRect(origin: .zero, size: toolbarRect.size)
        bottomToolbar.center = CGPoint(x: toolbarRect.midX, y: toolbarRect.midY)
        let toolW: CGFloat = 40
        let toolH: CGFloat = 36
        let thirdW = contentW / 3.0
        lyricsToggleButton.frame = CGRect(x: thirdW * 0.5 - toolW * 0.5, y: 2, width: toolW, height: toolH)
        outputButton.frame = CGRect(x: thirdW * 1.5 - toolW * 0.5, y: 2, width: toolW, height: toolH)
        outputNameLabel.frame = CGRect(x: thirdW * 0.78, y: toolH + 2, width: thirdW * 1.44, height: 15)
        queueButton.frame = CGRect(x: thirdW * 2.5 - toolW * 0.5, y: 2, width: toolW, height: toolH)

        // Queue container sits cleanly between compact header and bottom toolbar (positioned via bounds+center).
        let queueTop = safeTop + grabberAreaH + 4 + 52 + 12
        let queueBottom = bounds.height - toolbarBottomPad - toolbarH - 8
        let queueRect = CGRect(x: 0, y: queueTop, width: bounds.width, height: max(140, queueBottom - queueTop))
        queueView.bounds = CGRect(origin: .zero, size: queueRect.size)
        queueView.center = CGPoint(x: queueRect.midX, y: queueRect.midY)

        let actionBtnSize: CGFloat = 34
        let actionGap: CGFloat = 8

        resetChromeTransforms()

        if targetMode == .nowPlaying {
            let side = CGFloat(AppleMusicPlayerPolicy.artworkSideLength(
                containerWidth: Double(bounds.width),
                containerHeight: Double(bounds.height)
            ))
            let controlsBlockH: CGFloat = 236
            let metadataBlockH: CGFloat = 56
            let topLimit = safeTop + grabberAreaH + 12
            let bottomLimit = bounds.height - toolbarBottomPad - toolbarH - 12
            let availableH = max(side + metadataBlockH + controlsBlockH, bottomLimit - topLimit)
            let extraSpace = max(0, availableH - (side + metadataBlockH + controlsBlockH))
            let artTopGap = min(32, extraSpace * 0.30)
            let artToMetaGap = min(38, max(20, extraSpace * 0.36))
            let metaToControlsGap = min(22, max(12, extraSpace * 0.20))

            let artFrame = CGRect(
                x: (bounds.width - side) * 0.5,
                y: topLimit + artTopGap,
                width: side,
                height: side
            )
            artworkShadowContainer.transform = .identity
            artworkShadowContainer.frame = artFrame
            artworkImageView.frame = artworkShadowContainer.bounds
            artworkImageView.layer.cornerRadius = 11
            artworkHairlineBorder.frame = artworkImageView.bounds
            artworkHairlineBorder.cornerRadius = 11
            applyArtworkScale(playing: isPlayingVisual, forMode: .nowPlaying)

            let metaY = artFrame.maxY + artToMetaGap
            moreButton.frame = CGRect(x: bounds.width - horizontalPad - actionBtnSize + 4, y: metaY + 9, width: actionBtnSize, height: actionBtnSize)
            likeButton.frame = CGRect(x: moreButton.frame.minX - actionGap - actionBtnSize, y: metaY + 9, width: actionBtnSize, height: actionBtnSize)

            let textMaxW = max(100, likeButton.frame.minX - horizontalPad - 12)
            titleLabel.font = .systemFont(ofSize: 22, weight: .bold)
            artistButton.titleLabel?.font = .systemFont(ofSize: 19, weight: .regular)

            layoutTitleAndExplicitBadge(originX: horizontalPad, originY: metaY, maxWidth: textMaxW, rowHeight: 28)
            artistButton.frame = CGRect(x: horizontalPad, y: metaY + 29, width: textMaxW, height: 24)

            var y = metaY + metadataBlockH + metaToControlsGap
            scrubber.frame = CGRect(x: horizontalPad, y: y, width: contentW, height: 28)
            y += 28
            let timeOffsetY: CGFloat = isScrubbing ? 3.5 : 0
            let timeW: CGFloat = 54
            elapsedLabel.frame = CGRect(x: horizontalPad, y: y + timeOffsetY, width: timeW, height: 17)
            remainingLabel.frame = CGRect(x: bounds.width - horizontalPad - timeW, y: y + timeOffsetY, width: timeW, height: 17)
            layoutStatusPill(centerX: bounds.midX, y: y + timeOffsetY, maxWidth: max(60, contentW - timeW * 2 - 16))

            let volumeH: CGFloat = 34
            let volumeY = (bounds.height - toolbarBottomPad - toolbarH) - volumeH - 16
            let transportCenterY = (elapsedLabel.frame.maxY + volumeY) * 0.5
            let playW: CGFloat = 74
            let skipW: CGFloat = 58
            let sideBtnW: CGFloat = 40
            let sideBtnH: CGFloat = 34
            let skipOffset = min(96, contentW * 0.28)

            playPauseButton.frame = CGRect(x: bounds.midX - playW * 0.5, y: transportCenterY - playW * 0.5, width: playW, height: playW)
            prevButton.frame = CGRect(x: bounds.midX - skipOffset - skipW * 0.5, y: transportCenterY - skipW * 0.5, width: skipW, height: skipW)
            nextButton.frame = CGRect(x: bounds.midX + skipOffset - skipW * 0.5, y: transportCenterY - skipW * 0.5, width: skipW, height: skipW)
            shuffleButton.frame = CGRect(x: horizontalPad - 2, y: transportCenterY - sideBtnH * 0.5, width: sideBtnW, height: sideBtnH)
            repeatButton.frame = CGRect(x: bounds.width - horizontalPad - sideBtnW + 2, y: transportCenterY - sideBtnH * 0.5, width: sideBtnW, height: sideBtnH)

            volumeBar.frame = CGRect(x: horizontalPad, y: volumeY, width: contentW, height: volumeH)
        } else {
            // Compact Hero Header shared cleanly by both `.lyrics` and `.queue` modes.
            let miniSide: CGFloat = 52
            let headerY = safeTop + grabberAreaH + 4
            artworkShadowContainer.transform = .identity
            artworkShadowContainer.frame = CGRect(x: horizontalPad, y: headerY, width: miniSide, height: miniSide)
            artworkImageView.frame = artworkShadowContainer.bounds
            artworkImageView.layer.cornerRadius = 7
            artworkHairlineBorder.frame = artworkImageView.bounds
            artworkHairlineBorder.cornerRadius = 7
            applyArtworkScale(playing: true, forMode: targetMode)

            moreButton.frame = CGRect(x: bounds.width - horizontalPad - actionBtnSize + 4, y: headerY + (miniSide - actionBtnSize) * 0.5, width: actionBtnSize, height: actionBtnSize)
            likeButton.frame = CGRect(x: moreButton.frame.minX - actionGap - actionBtnSize, y: headerY + (miniSide - actionBtnSize) * 0.5, width: actionBtnSize, height: actionBtnSize)

            let textX = artworkShadowContainer.frame.maxX + 12
            let textMaxW = max(80, likeButton.frame.minX - textX - 10)
            titleLabel.font = .systemFont(ofSize: 16.5, weight: .bold)
            artistButton.titleLabel?.font = .systemFont(ofSize: 14.5, weight: .regular)

            layoutTitleAndExplicitBadge(originX: textX, originY: headerY + 5, maxWidth: textMaxW, rowHeight: 21)
            artistButton.frame = CGRect(x: textX, y: headerY + 27, width: textMaxW, height: 19)

            updateEmbeddedLyricsInsets()
            if targetMode == .lyrics && !isLyricsChromeVisible {
                applyLyricsChromeOffsets(visible: false)
            }
        }
        layoutModeToast()
    }

    private func layoutTitleAndExplicitBadge(originX: CGFloat, originY: CGFloat, maxWidth: CGFloat, rowHeight: CGFloat) {
        let showExplicit = currentSnapshot.isExplicit
        explicitBadge.isHidden = !showExplicit
        let badgeSize: CGFloat = showExplicit ? 14 : 0
        let badgeGap: CGFloat = showExplicit ? 6 : 0
        let titleMaxW = max(20, maxWidth - badgeSize - badgeGap)
        let naturalW = ceil(titleLabel.sizeThatFits(CGSize(width: CGFloat.greatestFiniteMagnitude, height: rowHeight)).width)
        let finalTitleW = min(titleMaxW, naturalW)

        titleFadeContainer.frame = CGRect(x: originX, y: originY, width: finalTitleW, height: rowHeight)
        titleLabel.frame = CGRect(x: 0, y: 0, width: max(finalTitleW, naturalW), height: rowHeight)

        if naturalW > titleMaxW + 2 {
            titleFadeMask.frame = titleFadeContainer.bounds
            titleFadeContainer.layer.mask = titleFadeMask
        } else {
            titleFadeContainer.layer.mask = nil
        }

        if showExplicit {
            explicitBadge.frame = CGRect(
                x: titleFadeContainer.frame.maxX + badgeGap,
                y: originY + (rowHeight - badgeSize) * 0.5,
                width: badgeSize,
                height: badgeSize
            )
        }
    }

    private func layoutStatusPill(centerX: CGFloat, y: CGFloat, maxWidth: CGFloat) {
        guard !statusPillContainer.isHidden else { return }
        let fit = statusPillLabel.sizeThatFits(CGSize(width: max(40, maxWidth - 16), height: 17))
        let pillW = min(maxWidth, ceil(fit.width) + 16)
        statusPillContainer.frame = CGRect(x: centerX - pillW * 0.5, y: y, width: pillW, height: 17)
        statusPillLabel.frame = statusPillContainer.bounds.insetBy(dx: 8, dy: 0)
    }

    private func applyModeVisuals(for targetMode: AppleMusicPlayerMode) {
        controlsLayer.alpha = (targetMode == .nowPlaying) ? 1.0 : 0.0
        lyricsContainerView.alpha = (targetMode == .lyrics) ? 1.0 : 0.0
        queueView.alpha = (targetMode == .queue) ? 1.0 : 0.0
        applyModeChromeVisuals(for: targetMode)
    }

    private func applyModeChromeVisuals(for targetMode: AppleMusicPlayerMode) {
        let isNowPlaying = (targetMode == .nowPlaying)
        let isLyrics = (targetMode == .lyrics)
        let isQueue = (targetMode == .queue)

        lyricsToggleButton.isSelectedState = isLyrics
        lyricsToggleButton.setSymbol(isLyrics ? "quote.bubble.fill" : "quote.bubble", pointSize: 19.5, weight: .semibold)
        queueButton.isSelectedState = isQueue

        artworkShadowContainer.layer.shadowOpacity = isNowPlaying ? (isPlayingVisual ? 0.42 : 0.28) : 0.24
        artworkShadowContainer.layer.shadowRadius = isNowPlaying ? (isPlayingVisual ? 36 : 18) : 10
        artworkShadowContainer.layer.shadowOffset = isNowPlaying
            ? CGSize(width: 0, height: isPlayingVisual ? 18 : 10)
            : CGSize(width: 0, height: 4)
    }

    private func applyArtworkScale(playing: Bool, forMode targetMode: AppleMusicPlayerMode) {
        if targetMode != .nowPlaying {
            artworkShadowContainer.transform = .identity
            return
        }
        let scale: CGFloat = playing ? 1.0 : 0.80
        artworkShadowContainer.transform = CGAffineTransform(scaleX: scale, y: scale)
    }

    // MARK: - Embedded Lyrics Management

    private func ensureEmbeddedLyricsLoaded() {
        guard embeddedLyricsVC == nil else { return }
        let trackId = KaraokePlaybackTracker.shared.currentTrackId()
        let lyrics = trackId.flatMap { KaraokeLyricsStore.shared.lyrics(forTrackId: $0) }
        let vc = AppleMusicLyricsViewController(
            trackId: trackId,
            lyrics: lyrics,
            isEmbeddedInNative: false,
            usesSharedBackdrop: true,
            onDismiss: { [weak self] animated in
                self?.dismissPlayer(animated: animated)
            }
        )
        vc.onToggleHostChrome = { [weak self] in
            self?.toggleLyricsChromeFromTap()
        }
        vc.isHostChromeHidden = { [weak self] in
            guard let self else { return false }
            return self.mode == .lyrics && !self.isLyricsChromeVisible
        }
        vc.onUserScrollStateChanged = { [weak self] isScrolling in
            guard let self, self.mode == .lyrics, self.isLyricsChromeVisible else { return }
            if isScrolling {
                self.scheduleLyricsChromeAutoHide(after: 2.5)
            }
        }
        vc.onTranslateInteraction = { [weak self] in
            guard let self, self.mode == .lyrics else { return }
            self.scheduleLyricsChromeAutoHide(after: 3.5)
        }

        addChild(vc)
        vc.view.frame = lyricsContainerView.bounds
        vc.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        lyricsContainerView.addSubview(vc.view)
        vc.didMove(toParent: self)
        embeddedLyricsVC = vc
        updateEmbeddedLyricsInsets()
    }

    private func updateEmbeddedLyricsInsets() {
        guard let embeddedLyricsVC else { return }
        let safeTop = view.safeAreaInsets.top
        let safeBottom = view.safeAreaInsets.bottom
        // Compact header ends at safeTop + 28 + 4 + 52; keep a crisp 8pt clearance below artwork.
        let topInset = safeTop + 28 + 4 + 52 + 8
        // Bottom toolbar occupies max(12, safeBottom + 4) + 54; add 14pt breathing clearance above toolbar.
        let bottomInset = max(12, safeBottom + 4) + 54 + 14
        embeddedLyricsVC.hostSafeTop = safeTop
        embeddedLyricsVC.hostSafeBottom = safeBottom
        embeddedLyricsVC.customTopInset = topInset
        embeddedLyricsVC.customBottomInset = bottomInset
    }

    // MARK: - Actions & Menus

    private func setupActions() {
        let artworkTap = UITapGestureRecognizer(target: self, action: #selector(handleArtworkTap))
        artworkImageView.addGestureRecognizer(artworkTap)

        artistButton.addTarget(self, action: #selector(handleArtistTap), for: .touchUpInside)
        likeButton.button.addTarget(self, action: #selector(handleLikeTap), for: .touchUpInside)
        shuffleButton.button.addTarget(self, action: #selector(handleShuffleTap), for: .touchUpInside)
        prevButton.addTarget(self, action: #selector(handlePrevTap), for: .touchUpInside)
        playPauseButton.addTarget(self, action: #selector(handlePlayPauseTap), for: .touchUpInside)
        nextButton.addTarget(self, action: #selector(handleNextTap), for: .touchUpInside)
        repeatButton.button.addTarget(self, action: #selector(handleRepeatTap), for: .touchUpInside)
        lyricsToggleButton.button.addTarget(self, action: #selector(handleLyricsToggleTap), for: .touchUpInside)
        outputButton.button.addTarget(self, action: #selector(handleOutputTap), for: .touchUpInside)
        queueButton.button.addTarget(self, action: #selector(handleQueueTap), for: .touchUpInside)

        let connectLongPress = UILongPressGestureRecognizer(target: self, action: #selector(handleOutputLongPress(_:)))
        connectLongPress.minimumPressDuration = 0.45
        outputButton.addGestureRecognizer(connectLongPress)

        queueView.onSelectTrack = { [weak self] index, uri in
            KaraokePlaybackController.shared.skipToUpcomingTrack(at: index, expectedURI: uri)
            self?.queueView.scrollToTop(animated: true)
        }
        queueView.onToggleShuffle = { [weak self] in
            self?.performShuffleToggle(fromQueue: true)
        }
        queueView.onCycleRepeat = { [weak self] in
            self?.performRepeatCycle(fromQueue: true)
        }
        queueView.onOpenNativeQueue = { [weak self] in
            self?.dismissAndOpenURI("spotify:now-playing:queue")
        }

        scrubber.onValueChanged = { [weak self] ratio in
            guard let self else { return }
            let dur = self.currentSnapshot.durationMs
            let previewMs = Int(Double(dur) * Double(ratio))
            self.elapsedLabel.text = AppleMusicPlayerPolicy.formatElapsedTime(ms: previewMs)
            self.remainingLabel.text = AppleMusicPlayerPolicy.formatRemainingTime(currentMs: previewMs, durationMs: dur)
        }
        scrubber.onInteractionChanged = { [weak self] active, ratio in
            guard let self else { return }
            self.isScrubbing = active
            self.animateScrubberLabels(active: active)
            if !active {
                let dur = self.currentSnapshot.durationMs
                if dur > 0 {
                    let targetMs = Int(Double(dur) * Double(ratio))
                    KaraokePlaybackController.shared.seek(toMs: targetMs)
                }
            }
        }

        rebuildMoreMenu()
    }

    private func animateScrubberLabels(active: Bool) {
        UIView.animate(
            withDuration: 0.24,
            delay: 0,
            usingSpringWithDamping: 0.78,
            initialSpringVelocity: 0.3,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            let color = UIColor.white.withAlphaComponent(active ? 0.94 : 0.48)
            self.elapsedLabel.textColor = color
            self.remainingLabel.textColor = color
            self.layoutAllElements(for: self.mode)
        }
    }

    private func rebuildMoreMenu() {
        let snap = currentSnapshot
        var navActions: [UIAction] = []
        if let albumURI = snap.albumURI, !albumURI.isEmpty {
            navActions.append(UIAction(
                title: "player_go_to_album".localized,
                image: UIImage(systemName: "square.stack")
            ) { [weak self] _ in
                self?.dismissAndOpenURI(albumURI)
            })
        }
        if let artistURI = snap.artistURI, !artistURI.isEmpty {
            navActions.append(UIAction(
                title: "player_go_to_artist".localized,
                image: UIImage(systemName: "music.mic")
            ) { [weak self] _ in
                self?.dismissAndOpenURI(artistURI)
            })
        }
        if let trackId = snap.trackId, !trackId.isEmpty {
            navActions.append(UIAction(
                title: "player_share_track".localized,
                image: UIImage(systemName: "square.and.arrow.up")
            ) { [weak self] _ in
                self?.presentShareSheet(trackId: trackId)
            })
        }

        let audioChildren: [UIMenuElement] = [
            UIAction(
                title: "equalizer".localized,
                image: UIImage(systemName: "slider.vertical.3")
            ) { [weak self] _ in
                self?.presentEqualizerSheet()
            },
            UIAction(
                title: "speed_pitch".localized,
                image: UIImage(systemName: "speedometer")
            ) { [weak self] _ in
                self?.presentSpeedPitchSheet()
            },
            buildSleepTimerMenu(),
            UIAction(
                title: "player_spotify_connect".localized,
                image: UIImage(systemName: "hifispeaker.2")
            ) { [weak self] _ in
                self?.dismissAndOpenURI("spotify:connect-device-picker")
            },
        ]

        let fallbackAction = UIAction(
            title: "player_open_native".localized,
            image: UIImage(systemName: "arrow.up.forward.app")
        ) { [weak self] _ in
            self?.openNativePlayerEscapeHatch()
        }

        var sections: [UIMenuElement] = []
        if !navActions.isEmpty {
            sections.append(UIMenu(title: "", options: .displayInline, children: navActions))
        }
        sections.append(UIMenu(title: "", options: .displayInline, children: audioChildren))
        sections.append(UIMenu(title: "", options: .displayInline, children: [fallbackAction]))
        moreButton.button.menu = UIMenu(title: "", children: sections)
    }

    private func buildSleepTimerMenu() -> UIMenu {
        let timer = PlayerSleepTimer.shared
        let subtitle = timer.remainingMinutesText
        let minuteChoices = [15, 30, 45, 60]
        var items: [UIAction] = minuteChoices.map { mins in
            UIAction(title: "player_sleep_minutes".localizeWithFormat(mins)) { [weak self] _ in
                PlayerSleepTimer.shared.setMinutes(mins)
                self?.rebuildMoreMenu()
                self?.updateStatusPill()
            }
        }
        let isEndOfTrack: Bool = {
            if case .endOfTrack = timer.mode { return true }
            return false
        }()
        items.append(UIAction(
            title: "player_sleep_end_of_track".localized,
            state: isEndOfTrack ? .on : .off
        ) { [weak self] _ in
            PlayerSleepTimer.shared.setEndOfTrack()
            self?.rebuildMoreMenu()
            self?.updateStatusPill()
        })
        if timer.isActive {
            items.append(UIAction(
                title: "player_sleep_turn_off".localized,
                image: UIImage(systemName: "xmark.circle"),
                attributes: .destructive
            ) { [weak self] _ in
                PlayerSleepTimer.shared.cancel()
                self?.rebuildMoreMenu()
                self?.updateStatusPill()
            })
        }
        let menuTitle = subtitle.map { "\("player_sleep_timer".localized) (\($0))" } ?? "player_sleep_timer".localized
        return UIMenu(
            title: menuTitle,
            image: UIImage(systemName: timer.isActive ? "moon.fill" : "moon"),
            children: items
        )
    }

    @objc private func handleArtworkTap() {
        if mode != .nowPlaying {
            switchMode(.nowPlaying, animated: true)
        }
    }

    @objc private func handleArtistTap() {
        guard let artistURI = currentSnapshot.artistURI, !artistURI.isEmpty else { return }
        dismissAndOpenURI(artistURI)
    }

    @objc private func handleLikeTap() {
        if mode == .lyrics {
            scheduleLyricsChromeAutoHide(after: 3.5)
        }
        guard let uri = currentSnapshot.saveTrackURI
            ?? currentSnapshot.trackId.map({ "spotify:track:\($0)" }) else { return }
        let targetSaved = !isSavedTrack
        isSavedTrack = targetSaved
        hasKnownSavedState = true
        updateLikeButtonVisual(animated: true)
        likeButton.pulse()

        KaraokePlaybackController.shared.setTrackSaved(targetSaved, uri: uri) { [weak self] ok in
            guard let self, !ok else { return }
            self.refreshSavedStateSubscription()
        }
    }

    @objc private func handleShuffleTap() {
        tapFeedback.impactOccurred(intensity: 0.5)
        performShuffleToggle(fromQueue: false)
    }

    @objc private func handlePrevTap() {
        KaraokePlaybackController.shared.skipToPrevious()
    }

    @objc private func handlePlayPauseTap() {
        KaraokePlaybackController.shared.togglePlayPause()
    }

    @objc private func handleNextTap() {
        KaraokePlaybackController.shared.skipToNext()
    }

    @objc private func handleRepeatTap() {
        tapFeedback.impactOccurred(intensity: 0.5)
        performRepeatCycle(fromQueue: false)
    }

    private func localizedToast(_ key: String, fallback: String) -> String {
        let value = key.localized
        return value == key ? fallback : value
    }

    private func performShuffleToggle(fromQueue: Bool) {
        KaraokePlaybackController.shared.toggleShuffle { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .updated(let isOn):
                let msg = isOn
                    ? self.localizedToast("player_shuffle_on", fallback: "Shuffle On")
                    : self.localizedToast("player_shuffle_off", fallback: "Shuffle Off")
                self.showModeToast(msg)
            case .restricted, .failed:
                if fromQueue {
                    self.queueView.shakeShuffleRejected()
                } else {
                    self.shuffleButton.shakeRejected()
                }
                self.showModeToast(self.localizedToast("player_shuffle_unavailable", fallback: "Shuffle Unavailable"))
            }
        }
    }

    private func performRepeatCycle(fromQueue: Bool) {
        KaraokePlaybackController.shared.cycleRepeatMode { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .updated(let nextMode):
                switch nextMode {
                case .off:
                    self.showModeToast(self.localizedToast("player_repeat_off", fallback: "Repeat Off"))
                case .context:
                    self.showModeToast(self.localizedToast("player_repeat_context", fallback: "Repeat All"))
                case .track:
                    self.showModeToast(self.localizedToast("player_repeat_track", fallback: "Repeat One"))
                }
            case .restricted, .failed:
                if fromQueue {
                    self.queueView.shakeRepeatRejected()
                } else {
                    self.repeatButton.shakeRejected()
                }
                self.showModeToast(self.localizedToast("player_repeat_unavailable", fallback: "Repeat Unavailable"))
            }
        }
    }

    private func layoutModeToast() {
        guard !modeToastContainer.isHidden else { return }
        let bounds = view.bounds
        let safeTop = view.safeAreaInsets.top
        let maxW = max(140, bounds.width - 64)
        let fit = modeToastLabel.sizeThatFits(CGSize(width: maxW - 28, height: 22))
        let toastW = min(maxW, ceil(fit.width) + 28)
        let toastH: CGFloat = 30
        let toastY = safeTop + 26
        modeToastContainer.bounds = CGRect(x: 0, y: 0, width: toastW, height: toastH)
        modeToastContainer.center = CGPoint(x: bounds.midX, y: toastY + toastH * 0.5)
        modeToastLabel.frame = modeToastContainer.bounds.insetBy(dx: 14, dy: 0)
    }

    private func showModeToast(_ text: String) {
        guard !text.isEmpty else { return }
        modeToastHideWorkItem?.cancel()
        modeToastLabel.text = text
        modeToastContainer.isHidden = false
        modeToastContainer.transform = CGAffineTransform(translationX: 0, y: -6).scaledBy(x: 0.96, y: 0.96)
        layoutModeToast()
        cardShellView.bringSubviewToFront(modeToastContainer)

        UIView.animate(
            withDuration: 0.24,
            delay: 0,
            usingSpringWithDamping: 0.84,
            initialSpringVelocity: 0.4,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) {
            self.modeToastContainer.alpha = 1.0
            self.modeToastContainer.transform = .identity
        }

        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            UIView.animate(
                withDuration: 0.24,
                delay: 0,
                options: [.allowUserInteraction, .curveEaseIn, .beginFromCurrentState]
            ) {
                self.modeToastContainer.alpha = 0.0
                self.modeToastContainer.transform = CGAffineTransform(translationX: 0, y: -4)
            } completion: { finished in
                guard finished, self.modeToastContainer.alpha < 0.02 else { return }
                self.modeToastContainer.isHidden = true
                self.modeToastContainer.transform = .identity
            }
        }
        modeToastHideWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.35, execute: work)
    }

    @objc private func handleLyricsToggleTap() {
        switchMode(mode == .lyrics ? .nowPlaying : .lyrics, animated: true)
    }

    @objc private func handleOutputTap() {
        if mode == .lyrics {
            scheduleLyricsChromeAutoHide(after: 3.5)
        }
        tapFeedback.impactOccurred(intensity: 0.5)
        for subview in hiddenRoutePicker.subviews {
            if let button = subview as? UIButton {
                button.sendActions(for: .touchUpInside)
                return
            }
        }
        dismissAndOpenURI("spotify:connect-device-picker")
    }

    @objc private func handleOutputLongPress(_ gesture: UILongPressGestureRecognizer) {
        guard gesture.state == .began else { return }
        modeFeedback.impactOccurred(intensity: 0.7)
        dismissAndOpenURI("spotify:connect-device-picker")
    }

    @objc private func handleQueueTap() {
        switchMode(mode == .queue ? .nowPlaying : .queue, animated: true)
    }

    private func presentShareSheet(trackId: String) {
        guard presentedViewController == nil, !isDismissing, !isBeingDismissed else { return }
        guard let url = URL(string: "https://open.spotify.com/track/\(trackId)") else { return }
        let shareVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = shareVC.popoverPresentationController {
            popover.sourceView = moreButton
            popover.sourceRect = moreButton.bounds
        }
        present(shareVC, animated: true)
    }

    private func presentEqualizerSheet() {
        guard presentedViewController == nil, !isDismissing, !isBeingDismissed else { return }
        let host = UIHostingController(rootView: EqualizerSettingsView())
        host.title = "equalizer".localized
        host.overrideUserInterfaceStyle = .dark
        let nav = UINavigationController(rootViewController: host)
        nav.overrideUserInterfaceStyle = .dark
        host.navigationItem.rightBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .done,
            target: self,
            action: #selector(dismissPresentedSheet)
        )
        if let sheet = nav.sheetPresentationController {
            sheet.detents = [.large()]
            sheet.prefersGrabberVisible = true
        }
        present(nav, animated: true)
    }

    private func presentSpeedPitchSheet() {
        guard presentedViewController == nil, !isDismissing, !isBeingDismissed else { return }
        let sheetVC = AppleMusicSpeedPitchSheetViewController()
        if let sheet = sheetVC.sheetPresentationController {
            sheet.detents = [.medium()]
            sheet.prefersGrabberVisible = true
            sheet.preferredCornerRadius = 24
        }
        present(sheetVC, animated: true)
    }

    @objc private func dismissPresentedSheet() {
        presentedViewController?.dismiss(animated: true)
    }

    private func dismissAndOpenURI(_ uri: String) {
        dismissPlayer(animated: true) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                KaraokePlaybackController.shared.openInternalURI(uri)
            }
        }
    }

    private func openNativePlayerEscapeHatch() {
        dismissPlayer(animated: true) {
            AppleMusicPlayerPresenter.openNativeNowPlayingBypassingInterception()
        }
    }

    // MARK: - Pull-to-Dismiss Gestures

    private func setupGestures() {
        let headerPan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        topDismissArea.addGestureRecognizer(headerPan)

        let headerTap = UITapGestureRecognizer(target: self, action: #selector(handleGrabberTap))
        headerTap.require(toFail: headerPan)
        topDismissArea.addGestureRecognizer(headerTap)

        let bodyPan = UIPanGestureRecognizer(target: self, action: #selector(handleDismissPan(_:)))
        bodyPan.delegate = self
        cardShellView.addGestureRecognizer(bodyPan)
    }

    @objc private func handleGrabberTap() {
        dismissPlayer(animated: true)
    }

    @objc private func handleDismissPan(_ gesture: UIPanGestureRecognizer) {
        guard !isDismissing, !isAnimatingMode else { return }
        let translationY = max(0, gesture.translation(in: view).y)
        let velocityY = gesture.velocity(in: view).y

        switch gesture.state {
        case .changed:
            let progress = min(1.0, translationY / 160.0)
            cardShellView.layer.cornerRadius = 38.0 * progress
            cardShellView.transform = CGAffineTransform(translationX: 0, y: translationY)
        case .ended, .cancelled:
            if translationY > 92 || velocityY > 680 {
                isDismissing = true
                UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut, animations: {
                    self.cardShellView.layer.cornerRadius = 38.0
                    self.cardShellView.transform = CGAffineTransform(translationX: 0, y: self.view.bounds.height + 24)
                }) { _ in
                    self.view.isHidden = true
                    self.dismissPlayer(animated: false)
                }
            } else {
                UIView.animate(
                    withDuration: 0.36,
                    delay: 0,
                    usingSpringWithDamping: 0.84,
                    initialSpringVelocity: 0.5,
                    options: [.allowUserInteraction]
                ) {
                    self.cardShellView.layer.cornerRadius = 0
                    self.cardShellView.transform = .identity
                }
            }
        default:
            break
        }
    }

    private func dismissPlayer(animated: Bool, completion: (() -> Void)? = nil) {
        cancelLyricsChromeAutoHide()
        stopDisplayLink()
        backgroundView.setActive(false)
        embeddedLyricsVC?.setCanvasActive(false)
        AppleMusicPlayerPresenter.clearIfActive(self)
        dismiss(animated: animated, completion: completion)
    }

    // MARK: - Live State & Clock Sync

    private func installObservers() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .eeveeKaraokePlaybackStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.syncFromSnapshot(animated: true)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.updateAudioOutputDisplay()
            self?.volumeBar.refreshFromSystem()
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .eeveeSleepTimerChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.rebuildMoreMenu()
            self?.updateStatusPill()
        })
    }

    private func syncFromSnapshot(animated: Bool) {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let trackChanged = snap.trackId != currentTrackId
        let playingChanged = snap.isEffectivelyPlaying != isPlayingVisual
        currentSnapshot = snap
        currentTrackId = snap.trackId
        isPlayingVisual = snap.isEffectivelyPlaying

        backgroundView.setPlaying(isPlayingVisual)
        queueView.update(snapshot: snap)
        // Warm local disk/memory cache for the next few tracks so track switches & queue opens feel instantaneous.
        for upcoming in snap.upcomingTracks.prefix(5) {
            if EeveeArtworkCache.shared.cachedImage(urlString: upcoming.artworkURL, trackId: upcoming.trackId) == nil,
               let url = upcoming.artworkURL {
                EeveeArtworkCache.shared.loadImage(urlString: url, trackId: upcoming.trackId) { _ in }
            }
        }

        if trackChanged || titleLabel.text != snap.trackTitle {
            titleLabel.text = snap.trackTitle.isEmpty ? "Spotify" : snap.trackTitle
            artistButton.setTitle(snap.artistName, for: .normal)
            artistButton.isEnabled = (snap.artistURI != nil)
            if !isAnimatingMode {
                layoutAllElements(for: mode)
            }
            rebuildMoreMenu()
        }

        if trackChanged {
            hasKnownSavedState = false
            isSavedTrack = false
            refreshSavedStateSubscription()
            albumArtProvider.refreshIfTrackChanged(force: false)
        }

        let symbolName = isPlayingVisual ? "pause.fill" : "play.fill"
        playPauseButton.setSymbol(symbolName, pointSize: 44, weight: .bold, animated: animated && playingChanged)

        if playingChanged && mode == .nowPlaying && !isAnimatingMode {
            if animated {
                UIView.animate(
                    withDuration: 0.50,
                    delay: 0,
                    usingSpringWithDamping: 0.74,
                    initialSpringVelocity: 0.35,
                    options: [.allowUserInteraction, .beginFromCurrentState]
                ) {
                    self.applyArtworkScale(playing: self.isPlayingVisual, forMode: .nowPlaying)
                    self.applyModeVisuals(for: .nowPlaying)
                }
            } else {
                applyArtworkScale(playing: isPlayingVisual, forMode: .nowPlaying)
                applyModeVisuals(for: .nowPlaying)
            }
        }

        shuffleButton.isSelectedState = snap.isShuffling
        shuffleButton.alpha = snap.canToggleShuffle ? 1.0 : 0.42
        shuffleButton.isUserInteractionEnabled = true

        switch snap.repeatMode {
        case .off:
            repeatButton.setSymbol("repeat", pointSize: 16.5, weight: .semibold)
            repeatButton.isSelectedState = false
        case .context:
            repeatButton.setSymbol("repeat", pointSize: 16.5, weight: .semibold)
            repeatButton.isSelectedState = true
        case .track:
            repeatButton.setSymbol("repeat.1", pointSize: 16.5, weight: .semibold)
            repeatButton.isSelectedState = true
        }
        repeatButton.alpha = snap.canToggleRepeat ? 1.0 : 0.42
        repeatButton.isUserInteractionEnabled = true

        scrubber.isEnabled = snap.canSeek && snap.durationMs > 0
        prevButton.alpha = snap.canSkipPrevious ? 1.0 : 0.38
        nextButton.alpha = snap.canSkipNext ? 1.0 : 0.38

        updateProgressUI()
        updateAudioOutputDisplay()
        updateStatusPill()
        startDisplayLinkIfNeeded()
    }

    private func refreshSavedStateSubscription() {
        let uri = currentSnapshot.saveTrackURI ?? currentTrackId.map { "spotify:track:\($0)" }
        guard let uri, !uri.isEmpty else {
            updateLikeButtonVisual(animated: false)
            return
        }
        let state = EeveePixieSavedState(view, uri) { [weak self] in
            self?.refreshSavedStateSubscription()
        }
        if state == 0 || state == 1 {
            hasKnownSavedState = true
            isSavedTrack = (state == 1)
        }
        updateLikeButtonVisual(animated: true)
    }

    private func updateLikeButtonVisual(animated: Bool) {
        let isSaved = hasKnownSavedState && isSavedTrack
        let symbol = isSaved ? "heart.fill" : "heart"
        likeButton.setSymbol(symbol, pointSize: 19.5, weight: isSaved ? .semibold : .medium)
        likeButton.isSelectedState = isSaved
        let baseAlpha: CGFloat = (currentTrackId != nil && EeveeCollectionCanMutateSavedState()) ? 1.0 : 0.55
        likeButton.alpha = (mode == .lyrics && !isLyricsChromeVisible) ? 0.0 : baseAlpha
    }

    private func applyArtworkImage(_ image: UIImage?, colors: [UIColor], animated: Bool, isInitial: Bool) {
        dominantColors = colors
        if let base = colors.first {
            cardShellView.backgroundColor = base.blendedWithBlack(fraction: 0.78)
            artworkShadowContainer.layer.shadowColor = base.blendedWithBlack(fraction: 0.50).cgColor
        }
        if let image {
            if isInitial {
                backgroundView.setInitialArtwork(image, dominantColors: colors)
            } else {
                backgroundView.updateArtwork(image, dominantColors: colors)
            }
            if animated && artworkImageView.image != nil {
                UIView.transition(
                    with: artworkImageView,
                    duration: 0.34,
                    options: [.transitionCrossDissolve, .allowUserInteraction]
                ) {
                    self.artworkImageView.image = image
                }
            } else {
                artworkImageView.image = image
            }
        }
    }

    private func updateAudioOutputDisplay() {
        let output = AVAudioSession.sharedInstance().currentRoute.outputs.first
        let portName = output?.portName ?? ""
        let portType = output?.portType
        let symbol: String
        let showExternalName: Bool
        if portType == .airPlay {
            symbol = "airplayaudio"
            showExternalName = true
        } else if portType == .bluetoothA2DP || portType == .bluetoothHFP || portType == .bluetoothLE || portType == .headphones {
            symbol = "headphones"
            showExternalName = true
        } else if portType == .carAudio {
            symbol = "car.fill"
            showExternalName = true
        } else {
            symbol = "airplayaudio"
            showExternalName = false
        }
        outputButton.setSymbol(symbol, pointSize: 19.5, weight: .semibold)
        outputNameLabel.text = showExternalName ? portName : nil
        outputNameLabel.isHidden = !showExternalName || portName.isEmpty
    }

    private func updateStatusPill() {
        // Keep the center below the progress bar completely clean; only show an active sleep timer badge.
        if let sleepText = PlayerSleepTimer.shared.remainingMinutesText, !sleepText.isEmpty {
            statusPillLabel.text = "\u{263E} \(sleepText)"
            statusPillContainer.isHidden = false
            if !isAnimatingMode {
                let bounds = view.bounds
                let horizontalPad: CGFloat = min(32, max(26, bounds.width * 0.072))
                let contentW = max(200, bounds.width - horizontalPad * 2)
                layoutStatusPill(centerX: bounds.midX, y: elapsedLabel.frame.minY, maxWidth: max(60, contentW - 124))
            }
        } else {
            statusPillLabel.text = nil
            statusPillContainer.isHidden = true
        }
    }

    private final class WeakDisplayLinkProxy: NSObject {
        weak var target: AppleMusicPlayerContainerViewController?

        init(target: AppleMusicPlayerContainerViewController) {
            self.target = target
        }

        @objc func tick() {
            guard let target else { return }
            target.handleDisplayTick()
        }
    }

    private func startDisplayLinkIfNeeded() {
        let shouldTick = hasAppeared
            && !isDismissing
            && !isBeingDismissed
            && (mode == .nowPlaying)
            && isPlayingVisual
            && viewIfLoaded?.window != nil
        if shouldTick {
            if displayLink == nil {
                let proxy = WeakDisplayLinkProxy(target: self)
                let link = CADisplayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.tick))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        } else {
            stopDisplayLink()
        }
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayTick() {
        guard !isScrubbing else { return }
        updateProgressUI()
    }

    private func updateProgressUI() {
        guard !isScrubbing else { return }
        let dur = currentSnapshot.durationMs
        let posMs = KaraokePlaybackTracker.shared.currentPositionMs()
        let ratio = AppleMusicPlayerPolicy.clampedProgress(positionMs: posMs, durationMs: dur)
        scrubber.value = CGFloat(ratio)
        elapsedLabel.text = AppleMusicPlayerPolicy.formatElapsedTime(ms: posMs)
        remainingLabel.text = AppleMusicPlayerPolicy.formatRemainingTime(currentMs: posMs, durationMs: dur)
    }
}

@available(iOS 15.0, *)
extension AppleMusicPlayerContainerViewController: UIGestureRecognizerDelegate {
    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        let loc = pan.location(in: cardShellView)
        if mode == .lyrics || mode == .queue {
            return loc.y < view.safeAreaInsets.top + 96
        }
        if scrubber.frame.insetBy(dx: -8, dy: -12).contains(loc)
            || volumeBar.frame.insetBy(dx: -8, dy: -12).contains(loc) {
            return false
        }
        let velocity = pan.velocity(in: cardShellView)
        return velocity.y > 0 && abs(velocity.y) > abs(velocity.x) * 1.15
    }
}

private extension UIColor {
    func blendedWithBlack(fraction: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return UIColor(white: 0.08, alpha: 1.0) }
        let keep = max(0, min(1, 1 - fraction))
        return UIColor(red: r * keep, green: g * keep, blue: b * keep, alpha: 1.0)
    }
}

/// Coordinates presentation, mode switching, and native escape-hatch handoff for the unified Apple Music player.
@available(iOS 15.0, *)
final class AppleMusicPlayerPresenter {
    private static let stateLock = NSLock()
    private static weak var activeController: AppleMusicPlayerContainerViewController?
    private static weak var capturedNowPlayingManager: NSObject?
    private static var bypassNativeUntil: CFTimeInterval = 0

    static var isPresented: Bool {
        stateLock.lock()
        let controller = activeController
        stateLock.unlock()
        guard let controller else { return false }
        return controller.presentingViewController != nil || controller.isBeingPresented
    }

    static var isBypassingNativeInterception: Bool {
        stateLock.lock()
        let until = bypassNativeUntil
        stateLock.unlock()
        return CACurrentMediaTime() < until
    }

    static func registerNowPlayingManager(_ manager: NSObject) {
        stateLock.lock()
        if capturedNowPlayingManager !== manager {
            capturedNowPlayingManager = manager
        }
        stateLock.unlock()
    }

    static func clearIfActive(_ controller: AppleMusicPlayerContainerViewController) {
        stateLock.lock()
        if activeController === controller {
            activeController = nil
        }
        stateLock.unlock()
    }

    static func shouldInterceptNowPlayingForCurrentTrack() -> Bool {
        guard !isBypassingNativeInterception else { return false }
        let snap = KaraokePlaybackTracker.shared.snapshot()
        return AppleMusicPlayerPolicy.shouldTakeOverNowPlaying(
            useAppleMusicPlayer: UserDefaults.playerOptions.useAppleMusicPlayer,
            isPodcast: snap.isPodcast,
            isMusicVideo: snap.isMusicVideo
        )
    }

    static func present(initialMode: AppleMusicPlayerMode = .nowPlaying, from hostOverride: UIViewController? = nil) {
        stateLock.lock()
        let existing = activeController
        stateLock.unlock()
        if let existing, existing.presentingViewController != nil || existing.isBeingPresented {
            existing.switchMode(initialMode, animated: true)
            return
        }
        guard let host = resolvePresenterHost(preferred: hostOverride),
              host.viewIfLoaded?.window != nil,
              !host.isBeingPresented,
              !host.isBeingDismissed,
              host.presentedViewController == nil else {
            return
        }
        let controller = AppleMusicPlayerContainerViewController(initialMode: initialMode)
        stateLock.lock()
        activeController = controller
        stateLock.unlock()
        host.present(controller, animated: true)
    }

    static func openNativeNowPlayingBypassingInterception() {
        stateLock.lock()
        bypassNativeUntil = CACurrentMediaTime() + 1.8
        let manager = capturedNowPlayingManager
        stateLock.unlock()
        if let manager, EeveeInvokeOpenNativeNowPlaying(manager) {
            return
        }
        _ = KaraokePlaybackController.shared.openInternalURI("spotify:now-playing")
    }

    private static func resolvePresenterHost(preferred: UIViewController?) -> UIViewController? {
        if let preferred, preferred.presentedViewController == nil, preferred.viewIfLoaded?.window != nil {
            return preferred
        }
        guard var top = WindowHelper.shared.currentRootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
