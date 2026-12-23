import UIKit

/// Credits footer rendered natively at the bottom of the lyrics canvas.
final class AppleMusicCreditsRowView: UIView {
    private let stack = UIStackView()
    private(set) var computedHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        stack.axis = .vertical
        stack.spacing = 4
        addSubview(stack)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        writers: [String],
        provider: String?,
        maker: String?,
        uploader: String?,
        alignment: KaraokeTextAlignment,
        trackIsRTL: Bool,
        containerWidth: CGFloat,
        horizontalInset: CGFloat
    ) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let textAlign: NSTextAlignment = {
            switch alignment {
            case .leading: return trackIsRTL ? .right : .left
            case .center: return .center
            case .trailing: return trackIsRTL ? .left : .right
            }
        }()

        func addLine(_ text: String, size: CGFloat, weight: UIFont.Weight, alpha: CGFloat) {
            let label = UILabel()
            label.numberOfLines = 0
            label.text = text
            label.font = .systemFont(ofSize: size, weight: weight)
            label.textColor = UIColor.white.withAlphaComponent(alpha)
            label.textAlignment = textAlign
            stack.addArrangedSubview(label)
        }

        if !writers.isEmpty {
            addLine("\("lyrics_written_by".localized) \(writers.joined(separator: ", "))", size: 13, weight: .semibold, alpha: 0.42)
        }
        if let provider, !provider.isEmpty {
            addLine("\("lyrics_provided_by".localized) \(provider)", size: 12, weight: .medium, alpha: 0.34)
        }
        if let maker, !maker.isEmpty {
            addLine("\("lyrics_made_by".localized) \(maker)", size: 11, weight: .regular, alpha: 0.28)
        }
        if let uploader, !uploader.isEmpty {
            addLine("\("lyrics_uploaded_by".localized) \(uploader)", size: 11, weight: .regular, alpha: 0.28)
        }

        let usableWidth = max(60, containerWidth - horizontalInset * 2)
        let size = stack.systemLayoutSizeFitting(
            CGSize(width: usableWidth, height: UIView.layoutFittingCompressedSize.height),
            withHorizontalFittingPriority: .required,
            verticalFittingPriority: .fittingSizeLevel
        )
        stack.frame = CGRect(x: horizontalInset, y: 18, width: usableWidth, height: ceil(size.height))
        computedHeight = ceil(size.height) + 42
    }
}

/// 120Hz CADisplayLink-driven Apple Music lyrics canvas with:
/// - Per-line independent second-order spring physics + wave stagger delay
/// - Native iOS inertial scrolling & rubber-banding when the user drags
/// - Instant unblur on touch, 3.5s idle auto-return to live sync
/// - Tap-to-seek on any vocal line with light haptic & spring feedback
/// - Top & bottom soft gradient edge fade mask + visible-window culling
final class AppleMusicLyricsCanvasView: UIView, UIGestureRecognizerDelegate {
    private final class RowRecord {
        let item: AppleMusicTimelineItem
        let view: UIView
        var contentY: CGFloat = 0
        var height: CGFloat = 0
        var spring: AppleMusicSpringState
        var currentBlur: Double = 0

        init(item: AppleMusicTimelineItem, view: UIView) {
            self.item = item
            self.view = view
            self.spring = AppleMusicSpringState(initialValue: 0, stiffness: 132.0, damping: 21.5)
        }
    }

    var onSeekToMs: ((Int) -> Void)?
    var onTapEmptySpace: (() -> Void)?
    var shouldInterceptBottomRightRevealTap: (() -> Bool)?
    var shouldInterceptChromeRevealTap: ((CGPoint, CGSize) -> Bool)?
    var onUserScrollStateChanged: ((Bool) -> Void)?

    private let contentContainer = UIView()
    private let edgeMaskLayer = CAGradientLayer()
    private var embeddedHeaderBottomInset: CGFloat = 0
    private var embeddedFooterTopInset: CGFloat = 0
    private var isEmbeddedChromeMasked: Bool = false
    private var pendingEdgeMaskWorkItem: DispatchWorkItem?

    private var lyrics: KaraokeLyricsDto?
    private var timeline: [AppleMusicTimelineItem] = []
    private var rows: [RowRecord] = []
    private var totalContentHeight: CGFloat = 0

    private var options: KaraokeOptions = UserDefaults.karaokeOptions
    private var showPronunciation: Bool = UserDefaults.karaokeOptions.showPronunciation
    private var activeTranslations: [Int: String] = [:]
    private var showTranslation: Bool = UserDefaults.karaokeOptions.showTranslation

    private var displayLink: CADisplayLink?
    private var lastTickTimestamp: CFTimeInterval = 0

    private var currentFocusIndex: Int?
    private var activeIndices: Set<Int> = []
    private var isUserScrolling = false
    private var isDragging = false
    private var manualScrollOffset: CGFloat = 0
    private var scrollVelocity: CGFloat = 0
    private var panStartOffset: CGFloat = 0
    private var resumeAutoFollowDeadline: CFTimeInterval = 0
    private var lastLaidOutWidth: CGFloat = 0

    private let horizontalInset: CGFloat = 24
    private let lineSpacing: CGFloat = 24
    private var trackSupportsPronunciation = false

    private let impactFeedback = UIImpactFeedbackGenerator(style: .light)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        contentContainer.backgroundColor = .clear
        addSubview(contentContainer)

        setupEdgeFadeMask()
        setupGestures()
    }

    private final class WeakDisplayLinkProxy: NSObject {
        weak var target: AppleMusicLyricsCanvasView?

        init(target: AppleMusicLyricsCanvasView) {
            self.target = target
        }

        @objc func tick(_ link: CADisplayLink) {
            guard let target else {
                link.invalidate()
                return
            }
            target.handleFrame(link)
        }
    }

    private var isDisplayLinkWanted = false
    private var isAppInForeground = UIApplication.shared.applicationState != .background
    private var lifecycleObservers: [NSObjectProtocol] = []

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        pendingEdgeMaskWorkItem?.cancel()
        pendingEdgeMaskWorkItem = nil
        for observer in lifecycleObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        lifecycleObservers.removeAll()
        tearDownDisplayLink()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        contentContainer.frame = bounds
        updateEdgeMaskFrame()
        if abs(bounds.width - lastLaidOutWidth) > 0.5 && lyrics != nil {
            lastLaidOutWidth = bounds.width
            rebuildRows()
        }
    }

    func updateViewportBoundsChanged(snap: Bool) {
        updateEdgeMaskFrame()
        guard !rows.isEmpty else { return }
        recomputeAllTargetPositions(snap: snap, previousFocus: currentFocusIndex)
        if snap {
            applySnappedRowFrames(currentMs: KaraokePlaybackTracker.shared.currentPositionMs())
        }
    }

    func setOptions(_ newOptions: KaraokeOptions, showPronunciation: Bool) {
        let changed = (newOptions.textAlignment != options.textAlignment)
            || (newOptions.blurIntensity != options.blurIntensity)
            || (showPronunciation != self.showPronunciation)
        self.options = newOptions
        self.showPronunciation = showPronunciation
        if changed && lyrics != nil {
            rebuildRows()
        }
    }

    func updateTranslations(_ map: [Int: String], showTranslation: Bool, animated: Bool) {
        self.activeTranslations = map
        self.showTranslation = showTranslation

        guard !rows.isEmpty, bounds.width > 40 else { return }

        // Preserve anchor row position if the user is manually browsing lyrics.
        var manualAnchorIndex: Int?
        var manualAnchorDelta: CGFloat = 0
        if isUserScrolling {
            var bestIdx = 0
            var bestDist = CGFloat.greatestFiniteMagnitude
            for (idx, record) in rows.enumerated() {
                let d = abs(record.contentY - manualScrollOffset)
                if d < bestDist {
                    bestDist = d
                    bestIdx = idx
                }
            }
            manualAnchorIndex = bestIdx
            manualAnchorDelta = manualScrollOffset - rows[bestIdx].contentY
        }

        var anyChanged = false
        for record in rows {
            if case .vocal(_, let lineIndex, _) = record.item,
               let vocal = record.view as? AppleMusicLyricsRowView {
                let text = showTranslation ? map[lineIndex] : nil
                if vocal.updateTranslation(text, containerWidth: bounds.width, horizontalInset: horizontalInset) {
                    anyChanged = true
                }
            }
        }

        guard anyChanged else { return }

        recalculateVerticalStack()
        if let anchorIdx = manualAnchorIndex, anchorIdx < rows.count {
            let shifted = rows[anchorIdx].contentY + manualAnchorDelta
            manualScrollOffset = min(maxScrollOffset(), max(minScrollOffset(), shifted))
        }

        if isStaticLyricsMode {
            recomputeAllTargetPositions(snap: true, previousFocus: nil, disableCascadeDelay: true)
            applySnappedRowFrames(currentMs: 0)
            return
        }

        recomputeAllTargetPositions(snap: !animated, previousFocus: currentFocusIndex, disableCascadeDelay: true)
        if !animated {
            applySnappedRowFrames(currentMs: KaraokePlaybackTracker.shared.currentPositionMs())
        }
    }

    private var isStaticLyricsMode: Bool {
        lyrics?.isTimeSynced == false
    }

    func setLyrics(_ newLyrics: KaraokeLyricsDto?) {
        self.lyrics = newLyrics
        self.activeTranslations = [:]
        self.currentFocusIndex = nil
        self.activeIndices = []
        self.isUserScrolling = (newLyrics?.isTimeSynced == false)
        self.isDragging = false
        self.manualScrollOffset = 0
        self.scrollVelocity = 0
        self.lastLaidOutWidth = bounds.width
        rebuildRows()
    }

    func startDisplayLink() {
        installLifecycleObserversIfNeeded()
        isDisplayLinkWanted = true
        isAppInForeground = UIApplication.shared.applicationState != .background
        updateDisplayLinkState()
    }

    func stopDisplayLink() {
        isDisplayLinkWanted = false
        tearDownDisplayLink()
    }

    private func installLifecycleObserversIfNeeded() {
        guard lifecycleObservers.isEmpty else { return }
        let nc = NotificationCenter.default
        lifecycleObservers.append(nc.addObserver(
            forName: UIApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.isAppInForeground = false
            self?.updateDisplayLinkState()
        })
        lifecycleObservers.append(nc.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.isAppInForeground = false
            self?.updateDisplayLinkState()
        })
        lifecycleObservers.append(nc.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.isAppInForeground = true
            self?.updateDisplayLinkState()
        })
    }

    private func updateDisplayLinkState() {
        let shouldRun = isDisplayLinkWanted && isAppInForeground
        if shouldRun {
            guard displayLink == nil else { return }
            let proxy = WeakDisplayLinkProxy(target: self)
            let link = CADisplayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.tick(_:)))
            if #available(iOS 15.0, *) {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            }
            link.add(to: .main, forMode: .common)
            lastTickTimestamp = 0
            displayLink = link
        } else {
            tearDownDisplayLink()
        }
    }

    private func tearDownDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    func snapToLivePosition() {
        guard !isStaticLyricsMode else { return }
        isUserScrolling = false
        isDragging = false
        scrollVelocity = 0
        onUserScrollStateChanged?(false)
        let currentMs = KaraokePlaybackTracker.shared.currentPositionMs()
        let focus = AppleMusicLyricTimeline.focus(at: currentMs, in: timeline)
        currentFocusIndex = focus.primaryIndex
        activeIndices = focus.activeIndices
        recomputeAllTargetPositions(snap: true, previousFocus: nil, disableCascadeDelay: true)
        applySnappedRowFrames(currentMs: currentMs)
    }

    /// Configures the static top/bottom host chrome clearance bounds (in canvas coordinates)
    /// used whenever embedded player chrome is visible.
    func configureEmbeddedChromeBounds(headerBottomInset: CGFloat, footerTopInset: CGFloat) {
        let clampedHeader = max(0, headerBottomInset)
        let clampedFooter = max(0, footerTopInset)
        let changed = abs(clampedHeader - embeddedHeaderBottomInset) > 0.5
            || abs(clampedFooter - embeddedFooterTopInset) > 0.5
        let oldAnchor = focusAnchorY()
        embeddedHeaderBottomInset = clampedHeader
        embeddedFooterTopInset = clampedFooter
        guard changed else { return }
        if !rows.isEmpty {
            let newAnchor = focusAnchorY()
            if abs(newAnchor - oldAnchor) > 0.5 {
                if isUserScrolling && !isStaticLyricsMode {
                    manualScrollOffset = min(maxScrollOffset(), max(minScrollOffset(), manualScrollOffset + (newAnchor - oldAnchor)))
                }
                recomputeAllTargetPositions(snap: true, previousFocus: nil, disableCascadeDelay: true)
                applySnappedRowFrames(currentMs: isStaticLyricsMode ? 0 : KaraokePlaybackTracker.shared.currentPositionMs())
            }
        }
        if isEmbeddedChromeMasked && edgeMaskLayer.animation(forKey: "eeveeEdgeMaskLocations") == nil {
            applyEdgeMaskLocations(animated: false)
        }
    }

    func cancelPendingEdgeMaskTransition() {
        pendingEdgeMaskWorkItem?.cancel()
        pendingEdgeMaskWorkItem = nil
    }

    /// Smoothly restricts lyrics strictly below the host header and above the host footer while
    /// controls are visible, then expands to full-bleed only once the artwork header fades away.
    func setEmbeddedChromeMasked(
        _ masked: Bool,
        animated: Bool,
        duration: CFTimeInterval = 0.32,
        delay: TimeInterval = 0
    ) {
        pendingEdgeMaskWorkItem?.cancel()
        pendingEdgeMaskWorkItem = nil

        let applyNow = { [weak self] in
            guard let self else { return }
            let oldAnchor = self.focusAnchorY()
            let maskChanged = (self.isEmbeddedChromeMasked != masked)
            self.isEmbeddedChromeMasked = masked
            let newAnchor = self.focusAnchorY()

            if maskChanged && !self.rows.isEmpty && abs(newAnchor - oldAnchor) > 0.5 {
                if self.isUserScrolling {
                    // Keep the line under the user's eyes steady while manually scrolling.
                    self.manualScrollOffset = min(
                        self.maxScrollOffset(),
                        max(self.minScrollOffset(), self.manualScrollOffset + (newAnchor - oldAnchor))
                    )
                } else {
                    self.recomputeAllTargetPositions(
                        snap: !animated,
                        previousFocus: nil,
                        disableCascadeDelay: true
                    )
                    if !animated {
                        self.applySnappedRowFrames(currentMs: KaraokePlaybackTracker.shared.currentPositionMs())
                    }
                }
            }
            self.applyEdgeMaskLocations(animated: animated, duration: duration)
        }

        if animated && delay > 0.001 {
            let item = DispatchWorkItem { [weak self] in
                self?.pendingEdgeMaskWorkItem = nil
                applyNow()
            }
            pendingEdgeMaskWorkItem = item
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        } else {
            applyNow()
        }
    }

    private func currentEffectiveTopClear() -> CGFloat {
        guard isEmbeddedChromeMasked else { return 0 }
        if isStaticLyricsMode {
            return embeddedHeaderBottomInset
        }
        // Keep lyrics strictly below the compact artwork header AND hide the previous line cleanly
        // until the artwork header fades away, preventing half-clipped text beneath the artwork.
        let hidePreviousLineY = max(0, focusAnchorY() - lineSpacing + 2)
        return max(embeddedHeaderBottomInset, hidePreviousLineY)
    }

    private func currentEffectiveBottomClear() -> CGFloat {
        guard isEmbeddedChromeMasked else { return 0 }
        return embeddedFooterTopInset
    }

    // MARK: - Setup

    private func setupEdgeFadeMask() {
        edgeMaskLayer.colors = [
            UIColor.clear.cgColor,
            UIColor.clear.cgColor,
            UIColor.black.withAlphaComponent(0.45).cgColor,
            UIColor.black.cgColor,
            UIColor.black.cgColor,
            UIColor.black.withAlphaComponent(0.45).cgColor,
            UIColor.clear.cgColor,
            UIColor.clear.cgColor,
        ]
        edgeMaskLayer.startPoint = CGPoint(x: 0.5, y: 0.0)
        edgeMaskLayer.endPoint = CGPoint(x: 0.5, y: 1.0)
        layer.mask = edgeMaskLayer
    }

    private func updateEdgeMaskFrame() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        edgeMaskLayer.frame = bounds
        CATransaction.commit()
        if edgeMaskLayer.animation(forKey: "eeveeEdgeMaskLocations") == nil {
            applyEdgeMaskLocations(animated: false)
        }
    }

    private func applyEdgeMaskLocations(animated: Bool, duration: CFTimeInterval = 0.34) {
        let h = max(120, bounds.height)
        let topClearPx = currentEffectiveTopClear()
        let bottomClearPx = currentEffectiveBottomClear()

        let topClear = min(0.36, Double(topClearPx / h))
        let topFadeSpan: Double
        if topClearPx > 1 {
            let maxRoomToFocus = isStaticLyricsMode
                ? 15.0
                : max(12.0, Double(focusAnchorY() - topClearPx - 3.0))
            topFadeSpan = min(0.055, Double(min(18.0, maxRoomToFocus)) / Double(h))
        } else {
            topFadeSpan = 0.085
        }
        let topMid = min(0.42, topClear + topFadeSpan * 0.52)
        let topOpaque = min(0.46, topClear + topFadeSpan)

        let bottomClear = min(0.28, Double(bottomClearPx / h))
        let bottomFadeSpan = bottomClearPx > 1 ? min(0.075, Double(42.0 / h)) : 0.13
        let bottomOpaque = max(topOpaque + 0.08, 1.0 - bottomClear - bottomFadeSpan)
        let bottomEnd = max(bottomOpaque + 0.01, 1.0 - bottomClear)
        let bottomMid = bottomOpaque + (bottomEnd - bottomOpaque) * 0.48

        let targetLocations: [NSNumber] = [
            NSNumber(value: 0.0),
            NSNumber(value: topClear),
            NSNumber(value: topMid),
            NSNumber(value: topOpaque),
            NSNumber(value: bottomOpaque),
            NSNumber(value: bottomMid),
            NSNumber(value: bottomEnd),
            NSNumber(value: 1.0),
        ]

        if animated,
           let currentLocations = edgeMaskLayer.presentation()?.locations ?? edgeMaskLayer.locations,
           currentLocations.count == targetLocations.count {
            let anim = CABasicAnimation(keyPath: "locations")
            anim.fromValue = currentLocations
            anim.toValue = targetLocations
            anim.duration = max(0.08, duration)
            anim.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            edgeMaskLayer.removeAnimation(forKey: "eeveeEdgeMaskLocations")
            edgeMaskLayer.locations = targetLocations
            edgeMaskLayer.add(anim, forKey: "eeveeEdgeMaskLocations")
        } else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            edgeMaskLayer.removeAnimation(forKey: "eeveeEdgeMaskLocations")
            edgeMaskLayer.locations = targetLocations
            CATransaction.commit()
        }
    }

    private func setupGestures() {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.require(toFail: pan)
        addGestureRecognizer(tap)
    }

    // MARK: - Row Building & Layout

    private func rebuildRows() {
        for row in rows {
            row.view.removeFromSuperview()
        }
        rows.removeAll()
        timeline.removeAll()

        guard let lyrics, bounds.width > 40 else { return }

        timeline = AppleMusicLyricTimeline.build(from: lyrics)
        let baseFontSize = adaptiveFontSize(forWidth: bounds.width)
        let trackIsRTL = lyrics.isRTL
        trackSupportsPronunciation = AppleMusicPronunciationPolicy.shouldShowAutomaticPronunciation(forTrackLines: lyrics.lines)
        let initialMs = KaraokePlaybackTracker.shared.currentPositionMs()

        for item in timeline {
            let rowView: UIView
            switch item {
            case .interlude(_, let startMs, let endMs, let opposite):
                let interludeView = AppleMusicInterludeDotsView(frame: CGRect(x: 0, y: 0, width: bounds.width, height: 0))
                interludeView.configure(
                    startMs: startMs,
                    endMs: endMs,
                    isOppositeAligned: opposite,
                    alignmentOverride: options.textAlignment,
                    trackIsRTL: trackIsRTL,
                    horizontalInset: horizontalInset
                )
                interludeView.snapInitialState(currentMs: initialMs)
                rowView = interludeView
            case .vocal(_, let lineIndex, let line):
                let vocalView = AppleMusicLyricsRowView(frame: CGRect(x: 0, y: 0, width: bounds.width, height: 40))
                vocalView.configure(
                    line: line,
                    fontSize: baseFontSize,
                    alignmentOverride: options.textAlignment,
                    trackIsRTL: trackIsRTL,
                    trackSupportsPronunciation: trackSupportsPronunciation,
                    showPronunciation: showPronunciation,
                    blurMultiplier: options.blurIntensity,
                    isStaticMode: isStaticLyricsMode,
                    translationText: showTranslation ? activeTranslations[lineIndex] : nil,
                    containerWidth: bounds.width,
                    horizontalInset: horizontalInset
                )
                rowView = vocalView
            case .credits(_, let writers, let provider, let maker, let uploader):
                let creditsView = AppleMusicCreditsRowView(frame: CGRect(x: 0, y: 0, width: bounds.width, height: 40))
                creditsView.configure(
                    writers: writers,
                    provider: provider,
                    maker: maker,
                    uploader: uploader,
                    alignment: options.textAlignment,
                    trackIsRTL: trackIsRTL,
                    containerWidth: bounds.width,
                    horizontalInset: horizontalInset
                )
                rowView = creditsView
            }
            contentContainer.addSubview(rowView)
            rows.append(RowRecord(item: item, view: rowView))
        }

        recalculateVerticalStack()

        if isStaticLyricsMode {
            isUserScrolling = true
            manualScrollOffset = min(maxScrollOffset(), max(minScrollOffset(), manualScrollOffset))
            currentFocusIndex = nil
            activeIndices = []
            recomputeAllTargetPositions(snap: true, previousFocus: nil)
            applySnappedRowFrames(currentMs: 0)
            applyEdgeMaskLocations(animated: false)
            return
        }

        let focus = AppleMusicLyricTimeline.focus(at: initialMs, in: timeline)
        currentFocusIndex = focus.primaryIndex
        activeIndices = focus.activeIndices
        // Snap initial background harmony expansion so frame 0 starts at exact final heights.
        for (index, record) in rows.enumerated() {
            if let vocal = record.view as? AppleMusicLyricsRowView {
                vocal.stepBackgroundExpansion(
                    currentMs: initialMs,
                    isActive: activeIndices.contains(index),
                    isFocus: currentFocusIndex == index,
                    dt: 1.0,
                    containerWidth: bounds.width,
                    horizontalInset: horizontalInset
                )
            }
        }
        recalculateVerticalStack()
        recomputeAllTargetPositions(snap: true, previousFocus: nil)
        applySnappedRowFrames(currentMs: initialMs)
        applyEdgeMaskLocations(animated: false)
    }

    /// Synchronously applies exact bounds, centers, visibility, and initial blur/highlight
    /// immediately after row creation so the very first frame of modal presentation never
    /// shows stacked lines or a downward jump.
    private func applySnappedRowFrames(currentMs: Int) {
        let visibleMinY: CGFloat = -280
        let visibleMaxY: CGFloat = bounds.height + 280

        for (index, record) in rows.enumerated() {
            let y = CGFloat(record.spring.value)
            let isVisible = (y + record.height >= visibleMinY) && (y <= visibleMaxY)
            record.view.isHidden = !isVisible || record.height < 0.5

            if isVisible {
                let targetBlur: Double = isStaticLyricsMode ? 0 : AppleMusicCascadeDelayCalculator.targetBlurRadius(
                    forRow: index,
                    primaryFocusIndex: currentFocusIndex,
                    activeIndices: activeIndices,
                    blurMultiplier: options.blurIntensity,
                    isUserScrolling: false
                )
                record.currentBlur = targetBlur
                if let vocal = record.view as? AppleMusicLyricsRowView {
                    let isFocus = (currentFocusIndex == index)
                    let isPast = (currentFocusIndex != nil) && (index < currentFocusIndex!) && !activeIndices.contains(index)
                    vocal.updateFrame(
                        currentMs: Double(currentMs),
                        isActive: activeIndices.contains(index),
                        isFocus: isFocus,
                        isPast: isPast,
                        blurRadius: CGFloat(targetBlur),
                        dt: 1.0,
                        containerWidth: bounds.width,
                        horizontalInset: horizontalInset
                    )
                }
            }

            let targetHeight = max(0, record.height)
            let targetFrame = CGRect(x: 0, y: y, width: bounds.width, height: targetHeight)
            let anchor = record.view.layer.anchorPoint
            record.view.bounds = CGRect(x: 0, y: 0, width: targetFrame.width, height: targetFrame.height)
            record.view.center = CGPoint(
                x: targetFrame.minX + targetFrame.width * anchor.x,
                y: targetFrame.minY + targetFrame.height * anchor.y
            )
        }
    }

    private func occupiedVerticalSpan(forHeight height: CGFloat) -> CGFloat {
        height > 1.0 ? (height + lineSpacing) : 0
    }

    private func recalculateVerticalStack() {
        var cursorY: CGFloat = 0
        for record in rows {
            let h: CGFloat
            if let vocal = record.view as? AppleMusicLyricsRowView {
                h = vocal.computedHeight
            } else if let interlude = record.view as? AppleMusicInterludeDotsView {
                h = interlude.computedHeight
            } else if let credits = record.view as? AppleMusicCreditsRowView {
                h = credits.computedHeight
            } else {
                h = 0
            }
            record.contentY = cursorY
            record.height = h
            cursorY += occupiedVerticalSpan(forHeight: h)
        }
        totalContentHeight = max(0, cursorY)
    }

    private func focusAnchorY() -> CGFloat {
        if isStaticLyricsMode {
            // Keep static plain-text lyrics tight and clean right beneath the compact artwork header.
            return embeddedHeaderBottomInset > 1 ? (embeddedHeaderBottomInset + 18) : 24
        }
        if isEmbeddedChromeMasked && embeddedHeaderBottomInset > 1 {
            // While the compact artwork header is visible, start the active line right below it
            // with crisp breathing room (~26pt below artwork bottom) instead of a large empty gap.
            return embeddedHeaderBottomInset + 18
        }
        // Full-screen immersive reading zone (~17.5% into viewport, revealing the softly blurred
        // previous line above once the compact artwork header fades away).
        let h = max(200, bounds.height)
        return min(156, max(124, h * 0.175))
    }

    private func scrollOffsetForFocus(_ focusIndex: Int?) -> CGFloat {
        guard let idx = focusIndex, idx >= 0, idx < rows.count else { return 0 }
        return rows[idx].contentY
    }

    private func minScrollOffset() -> CGFloat { 0 }

    private func maxScrollOffset() -> CGFloat {
        let h = max(120, bounds.height)
        if isStaticLyricsMode {
            let visibleSpan = max(120, h - focusAnchorY() - 28)
            return max(0, totalContentHeight - visibleSpan)
        }
        return max(0, totalContentHeight - h * 0.52)
    }

    private func recomputeAllTargetPositions(snap: Bool, previousFocus: Int?, disableCascadeDelay: Bool = false) {
        let baseOffset = isUserScrolling ? manualScrollOffset : scrollOffsetForFocus(currentFocusIndex)
        let anchorY = focusAnchorY()

        for (index, record) in rows.enumerated() {
            let targetY = Double(anchorY + record.contentY - baseOffset)
            if snap {
                record.spring.snap(to: targetY)
            } else if isUserScrolling || disableCascadeDelay {
                record.spring.setTarget(targetY, delay: 0)
            } else {
                let focusIdx = currentFocusIndex ?? 0
                let delay = AppleMusicCascadeDelayCalculator.delay(
                    forRow: index,
                    newFocusIndex: focusIdx,
                    previousFocusIndex: previousFocus
                )
                record.spring.setTarget(targetY, delay: delay)
            }
        }
    }

    // MARK: - 120Hz Frame Loop

    @objc private func handleFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt: Double = lastTickTimestamp == 0 ? (1.0 / 60.0) : min(0.05, max(0.001, now - lastTickTimestamp))
        lastTickTimestamp = now

        guard !rows.isEmpty else { return }

        let staticMode = isStaticLyricsMode

        // 1. Update live timeline focus (skipped for static plain-text lyrics).
        let preciseMs: Double
        let currentMs: Int
        let previousFocus = currentFocusIndex
        let focusChanged: Bool
        if staticMode {
            preciseMs = 0
            currentMs = 0
            currentFocusIndex = nil
            activeIndices = []
            focusChanged = false
            isUserScrolling = true
        } else {
            let rawMs = KaraokePlaybackTracker.shared.currentPositionMsPrecise()
            preciseMs = rawMs.isFinite ? max(0.0, min(rawMs, Double(Int.max / 2))) : 0.0
            currentMs = Int(preciseMs)
            let focus = AppleMusicLyricTimeline.focus(at: currentMs, in: timeline)
            focusChanged = focus.primaryIndex != currentFocusIndex
            currentFocusIndex = focus.primaryIndex
            activeIndices = focus.activeIndices
        }

        // 2. Advance dynamic row heights BEFORE stepping row springs:
        //    - Interlude rows toggle binary slot height once on entry/collapse and animate smoothly
        //      through the normal spring targets (entry pushes past lines up while upcoming lines
        //      stay steady; exit fades dots out first, then collapses so upcoming lines spring up
        //      while past lines remain stationary).
        //    - Background harmony vocals expand continuously and propagate deltas rigidly via
        //      spring.shift(by:) so adjacent rows never freeze or overlap.
        var anyHeightChanged = false
        var interludeLayoutChanged = false
        var newlyExpandedInterludeIndices = Set<Int>()
        let heightAnchorIndex = previousFocus ?? currentFocusIndex ?? 0
        for (index, record) in rows.enumerated() {
            if let interlude = record.view as? AppleMusicInterludeDotsView {
                // Avoid shifting layout under the user's finger while manually scrolling.
                if !isUserScrolling && interlude.updateFrame(currentMs: preciseMs, dt: dt) {
                    record.height = interlude.computedHeight
                    anyHeightChanged = true
                    interludeLayoutChanged = true
                    if interlude.isLayoutExpanded {
                        newlyExpandedInterludeIndices.insert(index)
                    }
                } else if isUserScrolling {
                    // Keep dot fade/pulse updated in place without mutating manual scroll heights.
                    _ = interlude.updateFrame(currentMs: preciseMs, dt: dt)
                }
            } else if let vocal = record.view as? AppleMusicLyricsRowView, !staticMode {
                let oldSpan = occupiedVerticalSpan(forHeight: record.height)
                let isFocus = (currentFocusIndex == index)
                if vocal.stepBackgroundExpansion(
                    currentMs: currentMs,
                    isActive: activeIndices.contains(index),
                    isFocus: isFocus,
                    dt: dt,
                    containerWidth: bounds.width,
                    horizontalInset: horizontalInset
                ) {
                    let newHeight = vocal.computedHeight
                    anyHeightChanged = true
                    let newSpan = occupiedVerticalSpan(forHeight: newHeight)
                    let deltaSpan = Double(newSpan - oldSpan)
                    record.height = newHeight
                    if !isUserScrolling && abs(deltaSpan) > 0.001 {
                        if index >= heightAnchorIndex {
                            if index + 1 < rows.count {
                                for j in (index + 1)..<rows.count {
                                    rows[j].spring.shift(by: deltaSpan)
                                }
                            }
                        } else {
                            for j in 0...index {
                                rows[j].spring.shift(by: -deltaSpan)
                            }
                        }
                    }
                }
            }
        }
        if anyHeightChanged {
            recalculateVerticalStack()
        }

        // 3. Handle manual inertial scroll decay & 3.5s idle auto-return (timed lyrics only).
        if isUserScrolling {
            if !isDragging {
                if abs(scrollVelocity) > 8.0 {
                    manualScrollOffset -= scrollVelocity * CGFloat(dt)
                    let decay = pow(0.08, dt) // smooth iOS-like friction
                    scrollVelocity *= CGFloat(decay)
                } else {
                    scrollVelocity = 0
                }
                // Soft spring pull back inside [minScrollOffset, maxScrollOffset].
                let clamped = min(maxScrollOffset(), max(minScrollOffset(), manualScrollOffset))
                if abs(clamped - manualScrollOffset) > 0.5 {
                    manualScrollOffset += (clamped - manualScrollOffset) * CGFloat(min(1.0, dt * 12.0))
                    scrollVelocity *= 0.72
                }
                if !staticMode && now >= resumeAutoFollowDeadline {
                    isUserScrolling = false
                    scrollVelocity = 0
                    onUserScrollStateChanged?(false)
                    var syncedInterludeHeight = false
                    for record in rows {
                        if let interlude = record.view as? AppleMusicInterludeDotsView,
                           abs(interlude.computedHeight - record.height) > 0.5 {
                            record.height = interlude.computedHeight
                            syncedInterludeHeight = true
                        }
                    }
                    if syncedInterludeHeight {
                        recalculateVerticalStack()
                    }
                    recomputeAllTargetPositions(snap: false, previousFocus: nil)
                }
            }
        } else if focusChanged || interludeLayoutChanged {
            recomputeAllTargetPositions(snap: false, previousFocus: previousFocus)
            // Snap a newly expanded interlude slot directly to its resting center (while its dots are
            // still at opacity 0) so the 3 dots fade in cleanly in place instead of gliding up from below.
            for idx in newlyExpandedInterludeIndices where idx < rows.count {
                rows[idx].spring.snap(to: rows[idx].spring.target)
            }
        }

        let anchorY = focusAnchorY()
        let visibleMinY: CGFloat = -280
        let visibleMaxY: CGFloat = bounds.height + 280

        for (index, record) in rows.enumerated() {
            if isUserScrolling {
                let targetY = Double(anchorY + record.contentY - manualScrollOffset)
                record.spring.snap(to: targetY)
            } else {
                record.spring.step(dt: dt)
            }

            let y = CGFloat(record.spring.value)
            let isVisible = (y + record.height >= visibleMinY) && (y <= visibleMaxY)
            record.view.isHidden = !isVisible || record.height < 0.5

            guard isVisible else {
                record.currentBlur = 0
                if let vocal = record.view as? AppleMusicLyricsRowView,
                   (y + record.height < visibleMinY - 480 || y > visibleMaxY + 480) {
                    vocal.releaseBlurImagesIfOffscreen()
                }
                continue
            }

            let targetBlur: Double = staticMode ? 0 : AppleMusicCascadeDelayCalculator.targetBlurRadius(
                forRow: index,
                primaryFocusIndex: currentFocusIndex,
                activeIndices: activeIndices,
                blurMultiplier: options.blurIntensity,
                isUserScrolling: isUserScrolling
            )
            let blurRate = min(1.0, dt * (isUserScrolling ? 16.0 : (targetBlur < record.currentBlur ? 12.0 : 7.0)))
            record.currentBlur += (targetBlur - record.currentBlur) * blurRate
            if abs(targetBlur - record.currentBlur) < 0.05 {
                record.currentBlur = targetBlur
            }

            if let vocal = record.view as? AppleMusicLyricsRowView {
                let isFocus = (currentFocusIndex == index)
                let isPast = (currentFocusIndex != nil) && (index < currentFocusIndex!) && !activeIndices.contains(index)
                vocal.updateFrame(
                    currentMs: preciseMs,
                    isActive: activeIndices.contains(index),
                    isFocus: isFocus,
                    isPast: isPast,
                    blurRadius: CGFloat(record.currentBlur),
                    dt: dt,
                    containerWidth: bounds.width,
                    horizontalInset: horizontalInset
                )
            }

            // Position via center + bounds so transform scaling stays stable.
            let targetHeight = max(0, record.height)
            let targetFrame = CGRect(x: 0, y: y, width: bounds.width, height: targetHeight)
            let anchor = record.view.layer.anchorPoint
            record.view.bounds = CGRect(x: 0, y: 0, width: targetFrame.width, height: targetFrame.height)
            record.view.center = CGPoint(
                x: targetFrame.minX + targetFrame.width * anchor.x,
                y: targetFrame.minY + targetFrame.height * anchor.y
            )
        }
    }

    // MARK: - Gestures

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        let translationY = gesture.translation(in: self).y
        let velocityY = gesture.velocity(in: self).y

        switch gesture.state {
        case .began:
            isDragging = true
            if !isUserScrolling {
                // Capture current visual offset seamlessly so there is zero jump on touch down.
                if let focusIdx = currentFocusIndex, focusIdx < rows.count {
                    let liveY = CGFloat(rows[focusIdx].spring.value)
                    manualScrollOffset = rows[focusIdx].contentY - (liveY - focusAnchorY())
                } else {
                    manualScrollOffset = scrollOffsetForFocus(currentFocusIndex)
                }
                isUserScrolling = true
                onUserScrollStateChanged?(true)
            }
            scrollVelocity = 0
            panStartOffset = manualScrollOffset

        case .changed:
            let raw = panStartOffset - translationY
            manualScrollOffset = rubberBand(raw, minVal: minScrollOffset(), maxVal: maxScrollOffset())

        case .ended, .cancelled, .failed:
            isDragging = false
            scrollVelocity = max(-2800, min(2800, velocityY))
            resumeAutoFollowDeadline = CACurrentMediaTime() + 3.5

        default:
            break
        }
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        if isStaticLyricsMode {
            onTapEmptySpace?()
            return
        }
        let pt = gesture.location(in: contentContainer)
        // When the unified player's top/bottom chrome is auto-hidden in immersive lyrics mode,
        // tapping the bottom or top edge zones cleanly reveals the controls instead of seeking a blurred edge line.
        if shouldInterceptChromeRevealTap?(pt, bounds.size) == true {
            onTapEmptySpace?()
            return
        }
        // If the floating translate button is hidden on a translatable track, tapping the
        // bottom-right corner reveals it cleanly instead of accidentally seeking a distant line,
        // while panning from that corner still scrolls freely.
        if shouldInterceptBottomRightRevealTap?() == true,
           pt.x >= bounds.width - 96,
           pt.y >= bounds.height - 96 {
            onTapEmptySpace?()
            return
        }
        // While host chrome is visible, ignore taps in the masked-out header/footer zones
        // so hidden lines behind the artwork header or bottom toolbar cannot accidentally seek.
        if isEmbeddedChromeMasked {
            let maskedTop = currentEffectiveTopClear()
            let maskedBottom = bounds.height - currentEffectiveBottomClear()
            if pt.y < maskedTop || pt.y > maskedBottom {
                onTapEmptySpace?()
                return
            }
        }
        for (index, record) in rows.enumerated() {
            guard !record.view.isHidden else { continue }
            let hitRect = CGRect(x: 0, y: CGFloat(record.spring.value) - 8, width: bounds.width, height: record.height + 16)
            if hitRect.contains(pt) {
                if case .vocal(_, _, let line) = record.item {
                    impactFeedback.impactOccurred()
                    (record.view as? AppleMusicLyricsRowView)?.pulseTapFeedback()
                    isUserScrolling = false
                    isDragging = false
                    scrollVelocity = 0
                    onUserScrollStateChanged?(false)
                    let prev = currentFocusIndex
                    currentFocusIndex = index
                    activeIndices = [index]
                    recomputeAllTargetPositions(snap: false, previousFocus: prev)
                    onSeekToMs?(line.startMs)
                    return
                }
            }
        }
        onTapEmptySpace?()
    }

    private func rubberBand(_ value: CGFloat, minVal: CGFloat, maxVal: CGFloat) -> CGFloat {
        if value < minVal {
            let diff = minVal - value
            return minVal - (diff * 0.35) / (1.0 + diff / 420.0)
        }
        if value > maxVal {
            let diff = value - maxVal
            return maxVal + (diff * 0.35) / (1.0 + diff / 420.0)
        }
        return value
    }

    private func adaptiveFontSize(forWidth width: CGFloat) -> CGFloat {
        if width <= 360 { return 28 }
        if width <= 405 { return 31.5 }
        return 33.5
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        false
    }
}
