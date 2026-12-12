import UIKit

/// Apple Music-style 3-dot breathing indicator shown during long instrumental intros
/// and mid-song interludes.
/// Matches native Apple Music choreography:
/// - Entry: opens full row slot immediately so the previous line glides upward cleanly while
///   upcoming lines remain steady, then the 3 dots stagger-fade into the newly opened space.
/// - Active: gentle synchronized breathing with sequential left-to-right countdown illumination.
/// - Exit: dots swell softly, converge slightly inward and fade completely to zero BEFORE the
///   slot collapses (`interludeCollapseLeadMs`), letting upcoming lines spring smoothly upward
///   while past lines stay stationary above.
final class AppleMusicInterludeDotsView: UIView {
    private let dotLayers: [CALayer] = (0..<3).map { _ in CALayer() }
    private let dotDiameter: CGFloat = 12.0
    private let dotSpacing: CGFloat = 11.0
    /// Matched to a standard single lyric line height so opening the gap pushes past lines up
    /// while leaving upcoming lines visually anchored below.
    private let expandedHeight: CGFloat = 48.0

    private var startMs: Int = 0
    private var endMs: Int = 0
    private var isOppositeAligned = false
    private var horizontalInset: CGFloat = 26
    private var alignmentOverride: KaraokeTextAlignment = .leading
    private var trackIsRTL = false

    private(set) var isLayoutExpanded: Bool = false
    private(set) var computedHeight: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        for dot in dotLayers {
            dot.backgroundColor = UIColor.white.cgColor
            dot.cornerRadius = dotDiameter * 0.5
            dot.opacity = 0
            layer.addSublayer(dot)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        startMs: Int,
        endMs: Int,
        isOppositeAligned: Bool,
        alignmentOverride: KaraokeTextAlignment,
        trackIsRTL: Bool,
        horizontalInset: CGFloat
    ) {
        self.startMs = startMs
        self.endMs = endMs
        self.isOppositeAligned = isOppositeAligned
        self.alignmentOverride = alignmentOverride
        self.trackIsRTL = trackIsRTL
        self.horizontalInset = horizontalInset
    }

    /// Snaps initial height & dot state synchronously on first layout so opening the overlay
    /// during an intro/interlude never causes adjacent lines to shift unexpectedly.
    func snapInitialState(currentMs: Int) {
        let collapseAt = max(startMs, endMs - AppleMusicLyricTimeline.interludeCollapseLeadMs)
        let expanded = currentMs >= startMs && currentMs < collapseAt
        isLayoutExpanded = expanded
        computedHeight = expanded ? expandedHeight : 0
        isHidden = !expanded
        positionDots()
        if expanded {
            applyDotVisuals(currentMs: Double(currentMs))
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        positionDots()
    }

    private func positionDots() {
        let totalWidth = dotDiameter * 3 + dotSpacing * 2
        let startX: CGFloat = {
            if isOppositeAligned {
                return trackIsRTL ? horizontalInset : (bounds.width - horizontalInset - totalWidth)
            }
            switch alignmentOverride {
            case .leading: return trackIsRTL ? (bounds.width - horizontalInset - totalWidth) : horizontalInset
            case .center: return (bounds.width - totalWidth) * 0.5
            case .trailing: return trackIsRTL ? horizontalInset : (bounds.width - horizontalInset - totalWidth)
            }
        }()
        let centerY = expandedHeight * 0.5
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (i, dot) in dotLayers.enumerated() {
            let cx = startX + dotDiameter * 0.5 + CGFloat(i) * (dotDiameter + dotSpacing)
            dot.bounds = CGRect(x: 0, y: 0, width: dotDiameter, height: dotDiameter)
            dot.position = CGPoint(x: cx, y: centerY)
        }
        CATransaction.commit()
    }

    /// Updates layout slot expansion and dot visuals; returns true ONLY when the binary layout
    /// height toggles (enter or collapse) so the parent canvas triggers a clean spring transition.
    @discardableResult
    func updateFrame(currentMs: Double, dt: Double) -> Bool {
        let collapseAt = Double(max(startMs, endMs - AppleMusicLyricTimeline.interludeCollapseLeadMs))
        let shouldExpand = currentMs >= Double(startMs) && currentMs < collapseAt
        let layoutChanged = (shouldExpand != isLayoutExpanded)

        if layoutChanged {
            isLayoutExpanded = shouldExpand
            computedHeight = shouldExpand ? expandedHeight : 0
        }

        if !isLayoutExpanded {
            isHidden = true
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for dot in dotLayers {
                dot.opacity = 0
                dot.transform = CATransform3DIdentity
            }
            CATransaction.commit()
            return layoutChanged
        }

        isHidden = false
        applyDotVisuals(currentMs: currentMs)
        return layoutChanged
    }

    private func applyDotVisuals(currentMs: Double) {
        let collapseLead = Double(AppleMusicLyricTimeline.interludeCollapseLeadMs)
        let activeDur = max(600.0, Double(endMs - startMs) - collapseLead)
        let elapsed = max(0.0, currentMs - Double(startMs))

        // Native Apple Music phase timings (scaled down cleanly only for shorter gaps).
        let entryFadeMs = min(800.0, activeDur * 0.24)
        let dotStaggerMs = 60.0
        let exitStage2Ms = min(320.0, activeDur * 0.14)
        let exitStage1Ms = min(780.0, max(220.0, activeDur * 0.22))
        let exitEndMs = activeDur
        let fadeOutStartMs = max(entryFadeMs, exitEndMs - exitStage2Ms)
        let exitStartMs = max(entryFadeMs, fadeOutStartMs - exitStage1Ms)

        // Overall container fade-in (0 -> 1 over 800ms) and complete fade-out before collapse.
        let containerOpacity: Double
        if elapsed < entryFadeMs {
            let t = elapsed / max(1.0, entryFadeMs)
            // Smooth ease-in-out fade so dots emerge calmly after space opens.
            containerOpacity = t * t * (3.0 - 2.0 * t)
        } else if elapsed >= fadeOutStartMs {
            let t = min(1.0, (elapsed - fadeOutStartMs) / max(1.0, exitEndMs - fadeOutStartMs))
            let easeIn = t * t
            containerOpacity = max(0.0, 1.0 - easeIn)
        } else {
            containerOpacity = 1.0
        }

        // Quantized gentle whole-cycle breathing matching native Apple Music rhythm (~4s per breath).
        let breathScale: Double = {
            if elapsed >= exitStartMs { return 0.92 }
            let usableSec = max(0.8, exitStartMs / 1000.0)
            let cycles = max(1.0, floor(usableSec * 0.25))
            let cycleMs = (usableSec / cycles) * 1000.0
            let phase = (elapsed.truncatingRemainder(dividingBy: cycleMs)) / cycleMs
            let wave = 0.5 * (1.0 - cos(phase * 2.0 * .pi))
            return 0.92 + 0.22 * wave
        }()

        // Sequential left-to-right countdown fill starting after the initial calm pause (+900ms).
        let countdownStartMs = min(exitStartMs * 0.5, 900.0)
        let countdownSpan = max(300.0, exitStartMs - countdownStartMs)
        let slotMs = countdownSpan / 3.0

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, dot) in dotLayers.enumerated() {
            let dotDelay = min(exitStartMs * 0.35, Double(index) * dotStaggerMs)
            let dotScale: Double
            var convergeX: CGFloat = 0

            if elapsed <= dotDelay {
                dotScale = 0.0
            } else if elapsed < dotDelay + entryFadeMs {
                let p = (elapsed - dotDelay) / max(1.0, entryFadeMs)
                let easeOut = 1.0 - pow(1.0 - p, 3.0)
                dotScale = breathScale * easeOut
            } else if elapsed >= exitStartMs {
                if elapsed <= fadeOutStartMs {
                    // Stage 1: gentle anticipatory swell to 1.20x before disappearing.
                    let p = (elapsed - exitStartMs) / max(1.0, fadeOutStartMs - exitStartMs)
                    let smooth = p * p * (3.0 - 2.0 * p)
                    dotScale = 0.92 + (1.20 - 0.92) * smooth
                } else {
                    // Stage 2: outer dots draw subtly inward while all 3 shrink away cleanly.
                    let p = min(1.0, (elapsed - fadeOutStartMs) / max(1.0, exitEndMs - fadeOutStartMs))
                    let easeIn = p * p
                    dotScale = 1.20 + (0.18 - 1.20) * easeIn
                    let pull = CGFloat(easeIn) * (dotDiameter + dotSpacing) * 0.28
                    if index == 0 { convergeX = pull }
                    else if index == 2 { convergeX = -pull }
                }
            } else {
                dotScale = breathScale
            }

            let dotFillStart = countdownStartMs + Double(index) * slotMs
            let fillDur = max(80.0, slotMs - 90.0)
            let fillProgress = min(1.0, max(0.0, (elapsed - dotFillStart) / fillDur))
            let dotBrightness = 0.25 + 0.75 * fillProgress

            let finalAlpha = Float(min(1.0, max(0.0, containerOpacity * dotBrightness)))
            dot.opacity = finalAlpha
            let s = CGFloat(max(0.001, dotScale))
            var t3d = CATransform3DMakeTranslation(convergeX, 0, 0)
            t3d = CATransform3DScale(t3d, s, s, 1.0)
            dot.transform = t3d
        }
        CATransaction.commit()
    }
}
