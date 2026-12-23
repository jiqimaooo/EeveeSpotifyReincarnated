import AVFoundation
import AVKit
import EeveeSpotifyC
import SwiftUI
import UIKit

/// Unified full-screen Apple Music-style player container holding a single persistent
/// `AppleMusicFluidBackgroundView` and driving zero-flash spring hero transitions between
/// `.nowPlaying` and full-screen bilingual `.lyrics`.
@available(iOS 15.0, *)
final class AppleMusicPlayerContainerViewController: UIViewController {
    // MARK: - Shared Backdrop & Dismiss Chrome
    private let backgroundView = AppleMusicFluidBackgroundView()
    private let albumArtProvider = AppleMusicAlbumArtProvider()
    private let topDismissArea = UIView()
    private let grabberView = UIView()

    // MARK: - Shared Hero Elements (morph continuously between .nowPlaying and .lyrics)
    private let artworkShadowContainer = UIView()
    private let artworkImageView = UIImageView()
    private let titleLabel = UILabel()
    private let explicitBadge = UILabel()
    private let artistButton = UIButton(type: .system)
    private let likeButton = AppleMusicGlassIconButton(alwaysShowGlass: true)
    private let moreButton = AppleMusicGlassIconButton(alwaysShowGlass: true)

    // MARK: - Now Playing Controls Layer
    private let controlsLayer = UIView()
    private let scrubber = AppleMusicFluidSlider()
    private let elapsedLabel = UILabel()
    private let statusPillLabel = UILabel()
    private let remainingLabel = UILabel()
    private let shuffleButton = AppleMusicGlassIconButton(alwaysShowGlass: false)
    private let prevButton = AppleMusicTransportButton(haloDiameter: 54)
    private let playPauseButton = AppleMusicTransportButton(haloDiameter: 68)
    private let nextButton = AppleMusicTransportButton(haloDiameter: 54)
    private let repeatButton = AppleMusicGlassIconButton(alwaysShowGlass: false)
    private let volumeBar = AppleMusicVolumeBarView()

    // MARK: - Persistent Bottom Toolbar (Lyrics / Audio Output / Queue)
    private let bottomToolbar = UIView()
    private let lyricsToggleButton = AppleMusicGlassIconButton(alwaysShowGlass: false)
    private let outputButton = AppleMusicGlassIconButton(alwaysShowGlass: false)
    private let outputNameLabel = UILabel()
    private let queueButton = AppleMusicGlassIconButton(alwaysShowGlass: false)
    private let hiddenRoutePicker = AVRoutePickerView(frame: CGRect(x: -1000, y: -1000, width: 32, height: 32))

    // MARK: - Embedded Lyrics Stage
    private let lyricsContainerView = UIView()
    private var embeddedLyricsVC: AppleMusicLyricsViewController?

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
    private var displayLink: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    private let modeFeedback = UIImpactFeedbackGenerator(style: .medium)
    private let tapFeedback = UIImpactFeedbackGenerator(style: .light)

    private var dominantColors: [UIColor] = []
    private var lastRenderedTrackId: String?

    init(initialMode: AppleMusicPlayerMode = .nowPlaying) {
        self.mode = initialMode
        super.init(nibName: nil, bundle: nil)
        overrideUserInterfaceStyle = .dark
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .coverVertical
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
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
        view.backgroundColor = .clear
        setupHierarchy()
        setupActions()
        setupGestures()
        installObservers()

        let karaokeOptions = UserDefaults.karaokeOptions
        backgroundView.setBackgroundStyle(karaokeOptions.backgroundStyle)
        backgroundView.setDimAmount(mode == .lyrics ? 0.14 : 0.0)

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
        backgroundView.setBackgroundStyle(UserDefaults.karaokeOptions.backgroundStyle)
        backgroundView.setActive(true)
        view.layoutIfNeeded()
        syncFromSnapshot(animated: false)
        volumeBar.refreshFromSystem()
        if mode == .lyrics {
            embeddedLyricsVC?.setCanvasActive(true)
        }
        startDisplayLinkIfNeeded()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        hasAppeared = true
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        hasAppeared = false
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
        guard !isDismissing, !isAnimatingMode, view.transform == .identity else { return }
        layoutAllElements(for: mode)
    }

    // MARK: - External Mode Switching

    func switchMode(_ targetMode: AppleMusicPlayerMode, animated: Bool) {
        guard targetMode != mode else { return }
        if targetMode == .lyrics {
            ensureEmbeddedLyricsLoaded()
        }
        mode = targetMode
        modeFeedback.impactOccurred(intensity: 0.5)

        if targetMode == .lyrics {
            updateEmbeddedLyricsInsets()
            embeddedLyricsVC?.view.layoutIfNeeded()
            embeddedLyricsVC?.setCanvasActive(true)
        }

        backgroundView.setDimAmount(targetMode == .lyrics ? 0.14 : 0.0)
        startDisplayLinkIfNeeded()

        guard animated else {
            layoutAllElements(for: targetMode)
            applyModeVisuals(for: targetMode)
            if targetMode == .nowPlaying {
                embeddedLyricsVC?.setCanvasActive(false)
            }
            return
        }

        isAnimatingMode = true
        if targetMode == .lyrics {
            lyricsContainerView.isHidden = false
            lyricsContainerView.alpha = 0
            lyricsContainerView.transform = CGAffineTransform(translationX: 0, y: 26)
        } else {
            controlsLayer.isHidden = false
        }

        let animator = UIViewPropertyAnimator(duration: 0.52, dampingRatio: 0.86) {
            self.layoutAllElements(for: targetMode)
            self.applyModeVisuals(for: targetMode)
            self.lyricsContainerView.transform = targetMode == .lyrics
                ? .identity
                : CGAffineTransform(translationX: 0, y: 22)
        }
        animator.addCompletion { [weak self] _ in
            guard let self else { return }
            self.isAnimatingMode = false
            self.lyricsContainerView.transform = .identity
            if self.mode == .nowPlaying {
                self.lyricsContainerView.isHidden = true
                self.embeddedLyricsVC?.setCanvasActive(false)
            } else {
                self.controlsLayer.isHidden = true
            }
            self.setNeedsLayoutWithoutJitter()
        }
        animator.startAnimation()
    }

    private func setNeedsLayoutWithoutJitter() {
        layoutAllElements(for: mode)
    }

    // MARK: - View Hierarchy

    private func setupHierarchy() {
        view.addSubview(backgroundView)

        lyricsContainerView.backgroundColor = .clear
        lyricsContainerView.isHidden = (mode != .lyrics)
        view.addSubview(lyricsContainerView)

        controlsLayer.backgroundColor = .clear
        controlsLayer.isHidden = (mode != .nowPlaying)
        view.addSubview(controlsLayer)

        topDismissArea.backgroundColor = .clear
        view.addSubview(topDismissArea)

        grabberView.backgroundColor = UIColor.white.withAlphaComponent(0.32)
        grabberView.layer.cornerRadius = 2.5
        grabberView.isUserInteractionEnabled = false
        topDismissArea.addSubview(grabberView)

        // Shared Hero Artwork
        artworkShadowContainer.backgroundColor = .clear
        artworkShadowContainer.layer.shadowColor = UIColor.black.cgColor
        artworkShadowContainer.layer.shadowOpacity = 0.52
        artworkShadowContainer.layer.shadowRadius = 28
        artworkShadowContainer.layer.shadowOffset = CGSize(width: 0, height: 18)
        view.addSubview(artworkShadowContainer)

        artworkImageView.contentMode = .scaleAspectFill
        artworkImageView.clipsToBounds = true
        artworkImageView.backgroundColor = UIColor.white.withAlphaComponent(0.08)
        artworkImageView.layer.cornerCurve = .continuous
        artworkImageView.layer.cornerRadius = 14
        artworkImageView.isUserInteractionEnabled = true
        artworkShadowContainer.addSubview(artworkImageView)

        // Shared Hero Metadata
        titleLabel.textColor = .white
        titleLabel.numberOfLines = 1
        titleLabel.lineBreakMode = .byTruncatingTail
        view.addSubview(titleLabel)

        explicitBadge.text = "E"
        explicitBadge.font = .systemFont(ofSize: 10, weight: .bold)
        explicitBadge.textColor = UIColor(white: 0.08, alpha: 0.92)
        explicitBadge.backgroundColor = UIColor.white.withAlphaComponent(0.60)
        explicitBadge.textAlignment = .center
        explicitBadge.layer.cornerRadius = 3
        explicitBadge.clipsToBounds = true
        explicitBadge.isHidden = true
        view.addSubview(explicitBadge)

        artistButton.contentHorizontalAlignment = .leading
        artistButton.setTitleColor(UIColor.white.withAlphaComponent(0.68), for: .normal)
        artistButton.setTitleColor(UIColor.white.withAlphaComponent(0.95), for: .highlighted)
        artistButton.titleLabel?.lineBreakMode = .byTruncatingTail
        view.addSubview(artistButton)

        likeButton.setSymbol("heart", pointSize: 14.5, weight: .semibold)
        likeButton.activeTintColor = UIColor(red: 1.0, green: 0.22, blue: 0.37, alpha: 1.0)
        likeButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.88)
        likeButton.activeBackgroundColor = UIColor(red: 1.0, green: 0.22, blue: 0.37, alpha: 0.22)
        view.addSubview(likeButton)

        moreButton.setSymbol("ellipsis", pointSize: 14.5, weight: .bold)
        moreButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.90)
        moreButton.button.showsMenuAsPrimaryAction = true
        view.addSubview(moreButton)

        // Scrubber + Time Row
        controlsLayer.addSubview(scrubber)

        let timeFont = UIFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        elapsedLabel.font = timeFont
        elapsedLabel.textColor = UIColor.white.withAlphaComponent(0.56)
        elapsedLabel.textAlignment = .left
        elapsedLabel.text = "0:00"
        controlsLayer.addSubview(elapsedLabel)

        statusPillLabel.font = .systemFont(ofSize: 11, weight: .semibold)
        statusPillLabel.textColor = UIColor.white.withAlphaComponent(0.58)
        statusPillLabel.textAlignment = .center
        statusPillLabel.lineBreakMode = .byTruncatingTail
        controlsLayer.addSubview(statusPillLabel)

        remainingLabel.font = timeFont
        remainingLabel.textColor = UIColor.white.withAlphaComponent(0.56)
        remainingLabel.textAlignment = .right
        remainingLabel.text = "-0:00"
        controlsLayer.addSubview(remainingLabel)

        // Transport Controls Row
        shuffleButton.setSymbol("shuffle", pointSize: 16, weight: .semibold)
        shuffleButton.activeTintColor = .white
        shuffleButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.52)
        shuffleButton.activeBackgroundColor = UIColor.white.withAlphaComponent(0.24)
        controlsLayer.addSubview(shuffleButton)

        prevButton.setSymbol("backward.fill", pointSize: 28, weight: .bold)
        controlsLayer.addSubview(prevButton)

        playPauseButton.setSymbol("play.fill", pointSize: 40, weight: .bold)
        controlsLayer.addSubview(playPauseButton)

        nextButton.setSymbol("forward.fill", pointSize: 28, weight: .bold)
        controlsLayer.addSubview(nextButton)

        repeatButton.setSymbol("repeat", pointSize: 16, weight: .semibold)
        repeatButton.activeTintColor = .white
        repeatButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.52)
        repeatButton.activeBackgroundColor = UIColor.white.withAlphaComponent(0.24)
        controlsLayer.addSubview(repeatButton)

        // Volume Bar
        controlsLayer.addSubview(volumeBar)

        // Bottom Persistent Toolbar
        bottomToolbar.backgroundColor = .clear
        view.addSubview(bottomToolbar)

        lyricsToggleButton.setSymbol("quote.bubble", pointSize: 19, weight: .semibold)
        lyricsToggleButton.activeTintColor = .white
        lyricsToggleButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.68)
        lyricsToggleButton.activeBackgroundColor = UIColor.white.withAlphaComponent(0.24)
        bottomToolbar.addSubview(lyricsToggleButton)

        outputButton.setSymbol("airplayaudio", pointSize: 19, weight: .semibold)
        outputButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.68)
        bottomToolbar.addSubview(outputButton)

        outputNameLabel.font = .systemFont(ofSize: 10.5, weight: .semibold)
        outputNameLabel.textColor = UIColor.white.withAlphaComponent(0.56)
        outputNameLabel.textAlignment = .center
        outputNameLabel.lineBreakMode = .byTruncatingTail
        bottomToolbar.addSubview(outputNameLabel)

        queueButton.setSymbol("list.bullet", pointSize: 19, weight: .semibold)
        queueButton.inactiveTintColor = UIColor.white.withAlphaComponent(0.68)
        bottomToolbar.addSubview(queueButton)

        hiddenRoutePicker.alpha = 0.01
        hiddenRoutePicker.prioritizesVideoDevices = false
        view.addSubview(hiddenRoutePicker)
    }

    // MARK: - Layout Calculation

    private func layoutAllElements(for targetMode: AppleMusicPlayerMode) {
        let bounds = view.bounds
        let safeTop = view.safeAreaInsets.top
        let safeBottom = view.safeAreaInsets.bottom
        let horizontalPad: CGFloat = min(32, max(24, bounds.width * 0.07))
        let contentW = max(200, bounds.width - horizontalPad * 2)

        backgroundView.frame = bounds
        controlsLayer.frame = bounds
        lyricsContainerView.frame = bounds

        // Top Grabber
        let grabberAreaH: CGFloat = 30
        topDismissArea.frame = CGRect(x: 0, y: safeTop, width: bounds.width, height: grabberAreaH + 14)
        grabberView.frame = CGRect(x: (bounds.width - 38) * 0.5, y: 8, width: 38, height: 5)

        // Persistent Bottom Toolbar
        let toolbarH: CGFloat = 56
        let toolbarBottomPad = max(12, safeBottom + 4)
        bottomToolbar.frame = CGRect(
            x: horizontalPad,
            y: bounds.height - toolbarBottomPad - toolbarH,
            width: contentW,
            height: toolbarH
        )
        let toolBtnSize: CGFloat = 44
        let thirdW = contentW / 3.0
        lyricsToggleButton.frame = CGRect(x: thirdW * 0.5 - toolBtnSize * 0.5, y: 0, width: toolBtnSize, height: toolBtnSize)
        outputButton.frame = CGRect(x: thirdW * 1.5 - toolBtnSize * 0.5, y: 0, width: toolBtnSize, height: toolBtnSize)
        outputNameLabel.frame = CGRect(x: thirdW * 0.85, y: toolBtnSize - 2, width: thirdW * 1.3, height: 15)
        queueButton.frame = CGRect(x: thirdW * 2.5 - toolBtnSize * 0.5, y: 0, width: toolBtnSize, height: toolBtnSize)

        let actionBtnSize: CGFloat = 32
        let actionGap: CGFloat = 10

        if targetMode == .nowPlaying {
            let side = CGFloat(AppleMusicPlayerPolicy.artworkSideLength(
                containerWidth: Double(bounds.width),
                containerHeight: Double(bounds.height)
            ))
            let controlsBlockH: CGFloat = 248
            let metadataBlockH: CGFloat = 56
            let topLimit = safeTop + grabberAreaH + 6
            let bottomLimit = bottomToolbar.frame.minY - 12
            let availableH = max(side + metadataBlockH + controlsBlockH, bottomLimit - topLimit)
            let extraSpace = max(0, availableH - (side + metadataBlockH + controlsBlockH))
            let artTopGap = min(30, extraSpace * 0.30)
            let artToMetaGap = min(32, max(16, extraSpace * 0.32))
            let metaToControlsGap = min(28, max(14, extraSpace * 0.24))

            let artFrame = CGRect(
                x: (bounds.width - side) * 0.5,
                y: topLimit + artTopGap,
                width: side,
                height: side
            )
            artworkShadowContainer.transform = .identity
            artworkShadowContainer.frame = artFrame
            artworkImageView.frame = artworkShadowContainer.bounds
            artworkImageView.layer.cornerRadius = 14
            applyArtworkScale(playing: isPlayingVisual, forMode: .nowPlaying)

            let metaY = artFrame.maxY + artToMetaGap
            moreButton.frame = CGRect(x: bounds.width - horizontalPad - actionBtnSize, y: metaY + 10, width: actionBtnSize, height: actionBtnSize)
            likeButton.frame = CGRect(x: moreButton.frame.minX - actionGap - actionBtnSize, y: metaY + 10, width: actionBtnSize, height: actionBtnSize)

            let textMaxW = max(100, likeButton.frame.minX - horizontalPad - 12)
            titleLabel.font = .systemFont(ofSize: 21, weight: .bold)
            artistButton.titleLabel?.font = .systemFont(ofSize: 18, weight: .regular)

            layoutTitleAndExplicitBadge(originX: horizontalPad, originY: metaY, maxWidth: textMaxW, rowHeight: 27)
            artistButton.frame = CGRect(x: horizontalPad, y: metaY + 28, width: textMaxW, height: 24)

            // Controls Block (Scrubber + Transport + Volume)
            var y = metaY + metadataBlockH + metaToControlsGap
            scrubber.frame = CGRect(x: horizontalPad, y: y, width: contentW, height: 28)
            y += 28
            let timeW: CGFloat = 52
            elapsedLabel.frame = CGRect(x: horizontalPad, y: y, width: timeW, height: 16)
            remainingLabel.frame = CGRect(x: bounds.width - horizontalPad - timeW, y: y, width: timeW, height: 16)
            statusPillLabel.frame = CGRect(
                x: elapsedLabel.frame.maxX + 6,
                y: y,
                width: max(40, remainingLabel.frame.minX - elapsedLabel.frame.maxX - 12),
                height: 16
            )

            // Transport Row centered between scrubber and volume bar
            let volumeH: CGFloat = 34
            let volumeY = bottomToolbar.frame.minY - volumeH - 14
            let transportCenterY = (elapsedLabel.frame.maxY + volumeY) * 0.5
            let playW: CGFloat = 68
            let skipW: CGFloat = 56
            let sideBtnSize: CGFloat = 38
            let skipOffset = min(92, contentW * 0.27)

            playPauseButton.frame = CGRect(x: bounds.midX - playW * 0.5, y: transportCenterY - playW * 0.5, width: playW, height: playW)
            prevButton.frame = CGRect(x: bounds.midX - skipOffset - skipW * 0.5, y: transportCenterY - skipW * 0.5, width: skipW, height: skipW)
            nextButton.frame = CGRect(x: bounds.midX + skipOffset - skipW * 0.5, y: transportCenterY - skipW * 0.5, width: skipW, height: skipW)
            shuffleButton.frame = CGRect(x: horizontalPad, y: transportCenterY - sideBtnSize * 0.5, width: sideBtnSize, height: sideBtnSize)
            repeatButton.frame = CGRect(x: bounds.width - horizontalPad - sideBtnSize, y: transportCenterY - sideBtnSize * 0.5, width: sideBtnSize, height: sideBtnSize)

            volumeBar.frame = CGRect(x: horizontalPad, y: volumeY, width: contentW, height: volumeH)
        } else {
            // Compact Hero Header at Top of Shared Backdrop (Apple Music Lyrics Mode)
            let miniSide: CGFloat = 52
            let headerY = safeTop + grabberAreaH + 4
            artworkShadowContainer.transform = .identity
            artworkShadowContainer.frame = CGRect(x: horizontalPad, y: headerY, width: miniSide, height: miniSide)
            artworkImageView.frame = artworkShadowContainer.bounds
            artworkImageView.layer.cornerRadius = 8
            applyArtworkScale(playing: true, forMode: .lyrics)

            moreButton.frame = CGRect(x: bounds.width - horizontalPad - actionBtnSize, y: headerY + (miniSide - actionBtnSize) * 0.5, width: actionBtnSize, height: actionBtnSize)
            likeButton.frame = CGRect(x: moreButton.frame.minX - actionGap - actionBtnSize, y: headerY + (miniSide - actionBtnSize) * 0.5, width: actionBtnSize, height: actionBtnSize)

            let textX = artworkShadowContainer.frame.maxX + 12
            let textMaxW = max(80, likeButton.frame.minX - textX - 10)
            titleLabel.font = .systemFont(ofSize: 16, weight: .bold)
            artistButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .regular)

            layoutTitleAndExplicitBadge(originX: textX, originY: headerY + 6, maxWidth: textMaxW, rowHeight: 21)
            artistButton.frame = CGRect(x: textX, y: headerY + 27, width: textMaxW, height: 19)

            updateEmbeddedLyricsInsets()
        }
    }

    private func layoutTitleAndExplicitBadge(originX: CGFloat, originY: CGFloat, maxWidth: CGFloat, rowHeight: CGFloat) {
        let showExplicit = currentSnapshot.isExplicit
        explicitBadge.isHidden = !showExplicit
        if showExplicit {
            let badgeSize: CGFloat = 15
            let badgeGap: CGFloat = 6
            let fit = titleLabel.sizeThatFits(CGSize(width: max(40, maxWidth - badgeSize - badgeGap), height: rowHeight))
            let titleW = min(maxWidth - badgeSize - badgeGap, ceil(fit.width))
            titleLabel.frame = CGRect(x: originX, y: originY, width: max(20, titleW), height: rowHeight)
            explicitBadge.frame = CGRect(
                x: titleLabel.frame.maxX + badgeGap,
                y: originY + (rowHeight - badgeSize) * 0.5,
                width: badgeSize,
                height: badgeSize
            )
        } else {
            titleLabel.frame = CGRect(x: originX, y: originY, width: maxWidth, height: rowHeight)
        }
    }

    private func applyModeVisuals(for targetMode: AppleMusicPlayerMode) {
        let isNowPlaying = (targetMode == .nowPlaying)
        controlsLayer.alpha = isNowPlaying ? 1.0 : 0.0
        lyricsContainerView.alpha = isNowPlaying ? 0.0 : 1.0
        lyricsToggleButton.isSelectedState = !isNowPlaying
        lyricsToggleButton.setSymbol(isNowPlaying ? "quote.bubble" : "quote.bubble.fill", pointSize: 19, weight: .semibold)
        artworkShadowContainer.layer.shadowOpacity = isNowPlaying ? (isPlayingVisual ? 0.52 : 0.34) : 0.28
        artworkShadowContainer.layer.shadowRadius = isNowPlaying ? (isPlayingVisual ? 28 : 18) : 10
        artworkShadowContainer.layer.shadowOffset = isNowPlaying
            ? CGSize(width: 0, height: isPlayingVisual ? 18 : 10)
            : CGSize(width: 0, height: 4)
    }

    private func applyArtworkScale(playing: Bool, forMode targetMode: AppleMusicPlayerMode) {
        if targetMode == .lyrics {
            artworkShadowContainer.transform = .identity
            return
        }
        let scale: CGFloat = playing ? 1.0 : 0.82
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
        let topInset = view.safeAreaInsets.top + 30 + 4 + 52 + 10
        let bottomInset = max(12, view.safeAreaInsets.bottom + 4) + 56 + 6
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

        var audioChildren: [UIMenuElement] = [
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
        ]
        audioChildren.append(UIAction(
            title: "player_spotify_connect".localized,
            image: UIImage(systemName: "hifispeaker.2")
        ) { [weak self] _ in
            self?.dismissAndOpenURI("spotify:connect-device-picker")
        })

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
        if mode == .lyrics {
            switchMode(.nowPlaying, animated: true)
        }
    }

    @objc private func handleArtistTap() {
        guard let artistURI = currentSnapshot.artistURI, !artistURI.isEmpty else { return }
        dismissAndOpenURI(artistURI)
    }

    @objc private func handleLikeTap() {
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
        KaraokePlaybackController.shared.toggleShuffle()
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
        KaraokePlaybackController.shared.cycleRepeatMode()
    }

    @objc private func handleLyricsToggleTap() {
        switchMode(mode == .nowPlaying ? .lyrics : .nowPlaying, animated: true)
    }

    @objc private func handleOutputTap() {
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
        tapFeedback.impactOccurred(intensity: 0.5)
        dismissAndOpenURI("spotify:now-playing:queue")
    }

    private func presentShareSheet(trackId: String) {
        guard let url = URL(string: "https://open.spotify.com/track/\(trackId)") else { return }
        let shareVC = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        if let popover = shareVC.popoverPresentationController {
            popover.sourceView = moreButton
            popover.sourceRect = moreButton.bounds
        }
        present(shareVC, animated: true)
    }

    private func presentEqualizerSheet() {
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
        view.addGestureRecognizer(bodyPan)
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
            view.transform = CGAffineTransform(translationX: 0, y: translationY)
        case .ended, .cancelled:
            if translationY > 92 || velocityY > 680 {
                isDismissing = true
                UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseOut, animations: {
                    self.view.transform = CGAffineTransform(translationX: 0, y: self.view.bounds.height + 24)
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
                    self.view.transform = .identity
                }
            }
        default:
            break
        }
    }

    private func dismissPlayer(animated: Bool, completion: (() -> Void)? = nil) {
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

        // Play / Pause button & artwork breathing spring
        let symbolName = isPlayingVisual ? "pause.fill" : "play.fill"
        playPauseButton.setSymbol(symbolName, pointSize: 40, weight: .bold, animated: animated && playingChanged)

        if playingChanged && mode == .nowPlaying && !isAnimatingMode {
            if animated {
                UIView.animate(
                    withDuration: 0.46,
                    delay: 0,
                    usingSpringWithDamping: 0.72,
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

        // Shuffle & Repeat
        shuffleButton.isSelectedState = snap.isShuffling
        shuffleButton.alpha = snap.canToggleShuffle ? 1.0 : 0.38
        shuffleButton.isUserInteractionEnabled = snap.canToggleShuffle

        switch snap.repeatMode {
        case .off:
            repeatButton.setSymbol("repeat", pointSize: 16, weight: .semibold)
            repeatButton.isSelectedState = false
        case .context:
            repeatButton.setSymbol("repeat", pointSize: 16, weight: .semibold)
            repeatButton.isSelectedState = true
        case .track:
            repeatButton.setSymbol("repeat.1", pointSize: 16, weight: .semibold)
            repeatButton.isSelectedState = true
        }
        repeatButton.alpha = snap.canToggleRepeat ? 1.0 : 0.38
        repeatButton.isUserInteractionEnabled = snap.canToggleRepeat

        scrubber.isEnabled = snap.canSeek && snap.durationMs > 0
        prevButton.alpha = snap.canSkipPrevious ? 1.0 : 0.40
        nextButton.alpha = snap.canSkipNext ? 1.0 : 0.40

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
        let symbol = (hasKnownSavedState && isSavedTrack) ? "heart.fill" : "heart"
        likeButton.setSymbol(symbol, pointSize: 14.5, weight: .semibold)
        likeButton.isSelectedState = hasKnownSavedState && isSavedTrack
        likeButton.alpha = (currentTrackId != nil && EeveeCollectionCanMutateSavedState()) ? 1.0 : 0.55
    }

    private func applyArtworkImage(_ image: UIImage?, colors: [UIColor], animated: Bool, isInitial: Bool) {
        dominantColors = colors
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
            if let accent = colors.first {
                artworkShadowContainer.layer.shadowColor = accent.blendedWithBlack(fraction: 0.55).cgColor
            }
        }
    }

    private func updateAudioOutputDisplay() {
        let output = AVAudioSession.sharedInstance().currentRoute.outputs.first
        let portName = output?.portName ?? "iPhone"
        let portType = output?.portType
        let symbol: String
        if portType == .airPlay {
            symbol = "airplayaudio"
        } else if portType == .bluetoothA2DP || portType == .bluetoothHFP || portType == .bluetoothLE || portType == .headphones {
            symbol = "headphones"
        } else if portType == .carAudio {
            symbol = "car.fill"
        } else {
            symbol = "airplayaudio"
        }
        outputButton.setSymbol(symbol, pointSize: 19, weight: .semibold)
        outputNameLabel.text = portName
    }

    private func updateStatusPill() {
        var tags: [String] = []
        if let sleepText = PlayerSleepTimer.shared.remainingMinutesText {
            tags.append("\u{263E} \(sleepText)")
        }
        if SpeedPitch.speed != 1.0 {
            tags.append(String(format: "%.2f\u{00D7}", SpeedPitch.speed))
        }
        if UserDefaults.equalizerOptions.enabled {
            tags.append("EQ")
        }
        statusPillLabel.text = tags.joined(separator: "  \u{00B7}  ")
    }

    private func startDisplayLinkIfNeeded() {
        let shouldTick = (mode == .nowPlaying) && isPlayingVisual && viewIfLoaded?.window != nil
        if shouldTick {
            if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(handleDisplayTick))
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
        // In lyrics mode, only topDismissArea (above lyrics) drags the whole player down so lyrics scroll freely.
        if mode == .lyrics {
            let loc = pan.location(in: view)
            return loc.y < view.safeAreaInsets.top + 96
        }
        // In Now Playing mode, ignore drags starting on interactive sliders.
        let loc = pan.location(in: view)
        if scrubber.frame.insetBy(dx: -8, dy: -12).contains(loc)
            || volumeBar.frame.insetBy(dx: -8, dy: -12).contains(loc) {
            return false
        }
        let velocity = pan.velocity(in: view)
        return velocity.y > 0 && abs(velocity.y) > abs(velocity.x) * 1.15
    }
}

private extension UIColor {
    func blendedWithBlack(fraction: CGFloat) -> UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return .black }
        let keep = max(0, min(1, 1 - fraction))
        return UIColor(red: r * keep, green: g * keep, blue: b * keep, alpha: 1.0)
    }
}

/// Coordinates presentation, mode switching, and native escape-hatch handoff for the unified Apple Music player.
@available(iOS 15.0, *)
final class AppleMusicPlayerPresenter {
    private static weak var activeController: AppleMusicPlayerContainerViewController?
    private static weak var capturedNowPlayingManager: NSObject?
    private static var bypassNativeUntil: CFTimeInterval = 0

    static var isPresented: Bool {
        guard let controller = activeController else { return false }
        return controller.presentingViewController != nil || controller.isBeingPresented
    }

    static var isBypassingNativeInterception: Bool {
        CACurrentMediaTime() < bypassNativeUntil
    }

    static func registerNowPlayingManager(_ manager: NSObject) {
        if capturedNowPlayingManager !== manager {
            capturedNowPlayingManager = manager
        }
    }

    static func clearIfActive(_ controller: AppleMusicPlayerContainerViewController) {
        if activeController === controller {
            activeController = nil
        }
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
        if let existing = activeController, isPresented {
            existing.switchMode(initialMode, animated: true)
            return
        }
        guard let host = resolvePresenterHost(preferred: hostOverride),
              !host.isBeingPresented,
              !host.isBeingDismissed,
              host.presentedViewController == nil else {
            return
        }
        let controller = AppleMusicPlayerContainerViewController(initialMode: initialMode)
        activeController = controller
        host.present(controller, animated: true)
    }

    /// Temporarily bypasses interception and opens Spotify's original Now Playing view
    /// as a clean escape hatch from the custom player's More menu.
    static func openNativeNowPlayingBypassingInterception() {
        bypassNativeUntil = CACurrentMediaTime() + 1.8
        let showSel = NSSelectorFromString("setNowPlayingUIVisibleWithNavigationReason:completion:")
        if let manager = capturedNowPlayingManager, manager.responds(to: showSel) {
            typealias ShowFn = @convention(c) (NSObject, Selector, AnyObject?, AnyObject?) -> Void
            unsafeBitCast(manager.method(for: showSel), to: ShowFn.self)(manager, showSel, nil, nil)
            return
        }
        let expandSel = NSSelectorFromString("setExpandedUIVisibility:navigationReason:completion:")
        if let manager = capturedNowPlayingManager, manager.responds(to: expandSel) {
            typealias ExpandFn = @convention(c) (NSObject, Selector, Int64, AnyObject?, AnyObject?) -> Void
            unsafeBitCast(manager.method(for: expandSel), to: ExpandFn.self)(manager, expandSel, 1, nil, nil)
            return
        }
        _ = KaraokePlaybackController.shared.openInternalURI("spotify:now-playing")
    }

    private static func resolvePresenterHost(preferred: UIViewController?) -> UIViewController? {
        if let preferred, preferred.presentedViewController == nil, preferred.view.window != nil {
            return preferred
        }
        guard var top = WindowHelper.shared.currentRootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}
