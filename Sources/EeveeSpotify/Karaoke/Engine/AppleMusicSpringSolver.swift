import Foundation

/// Second-order damped harmonic spring solver with fixed-substep stability and
/// wave-cascade stagger delay support, mirroring Apple Music / AMLL scroll feel.
struct AppleMusicSpringState: Equatable {
    var value: Double
    var velocity: Double
    var target: Double
    var delayRemaining: Double

    var stiffness: Double
    var damping: Double
    var mass: Double

    init(
        initialValue: Double = 0,
        stiffness: Double = 132.0,
        damping: Double = 21.5,
        mass: Double = 1.0
    ) {
        self.value = initialValue
        self.velocity = 0
        self.target = initialValue
        self.delayRemaining = 0
        self.stiffness = stiffness
        self.damping = damping
        self.mass = max(0.1, mass)
    }

    mutating func snap(to newValue: Double) {
        value = newValue
        target = newValue
        velocity = 0
        delayRemaining = 0
    }

    mutating func setTarget(_ newTarget: Double, delay: Double = 0) {
        if abs(newTarget - target) < 0.001 && delayRemaining <= 0 {
            return
        }
        target = newTarget
        delayRemaining = max(0, delay)
    }

    /// Rigidly shifts both current value and target by `delta` when an adjacent row changes height
    /// (e.g. background vocal or interlude expansion/collapse) without resetting wave stagger delays
    /// or disrupting in-flight scroll velocity.
    mutating func shift(by delta: Double) {
        value += delta
        target += delta
    }

    @discardableResult
    mutating func step(dt rawDt: Double) -> Bool {
        let clampedDt = min(0.05, max(0, rawDt))
        guard clampedDt > 0 else { return !isAtRest }

        var remaining = clampedDt
        if delayRemaining > 0 {
            if remaining <= delayRemaining {
                delayRemaining -= remaining
                return true
            }
            remaining -= delayRemaining
            delayRemaining = 0
        }

        let maxSubstep = 1.0 / 120.0
        while remaining > 0.00001 {
            let h = min(remaining, maxSubstep)
            let displacement = value - target
            let springForce = -stiffness * displacement
            let dampingForce = -damping * velocity
            let acceleration = (springForce + dampingForce) / mass

            // Semi-implicit Euler: unconditionally smooth at h <= 1/120 for our stiffness/damping range.
            velocity += acceleration * h
            value += velocity * h
            remaining -= h
        }

        if isAtRest {
            value = target
            velocity = 0
            return false
        }
        return true
    }

    var isAtRest: Bool {
        delayRemaining <= 0 && abs(value - target) < 0.08 && abs(velocity) < 0.35
    }
}

/// Computes Apple Music's signature staggered wave delay per lyric line when focus advances.
enum AppleMusicCascadeDelayCalculator {
    static func delay(
        forRow rowIndex: Int,
        newFocusIndex: Int,
        previousFocusIndex: Int?
    ) -> Double {
        if let prev = previousFocusIndex, abs(newFocusIndex - prev) > 3 {
            // Large jump / tap-to-seek: respond immediately without cascading lag.
            return 0
        }
        let delta = rowIndex - newFocusIndex
        if delta == 0 {
            return 0
        }
        if delta > 0 {
            // Lines below follow in a cascading wave (~32ms per line, capped at 240ms).
            return min(0.24, Double(delta) * 0.032)
        } else {
            // Lines above glide upward slightly staggered (~18ms per line, capped at 140ms).
            return min(0.14, Double(-delta) * 0.018)
        }
    }

    /// Distance-based depth-of-field blur radius (in points) matching Apple Music's lens progression:
    /// ±1 gently softened, ±2 medium blur, ±3/+4 progressively deeper atmospheric bokeh.
    static func targetBlurRadius(
        forRow rowIndex: Int,
        primaryFocusIndex: Int?,
        activeIndices: Set<Int>,
        blurMultiplier: Double,
        isUserScrolling: Bool
    ) -> Double {
        guard !isUserScrolling, blurMultiplier > 0.01 else { return 0 }
        if activeIndices.contains(rowIndex) { return 0 }
        guard let focus = primaryFocusIndex else { return 0 }
        let dist = abs(rowIndex - focus)
        if dist == 0 { return 0 }
        let base: Double
        switch dist {
        case 1: base = 1.35
        case 2: base = 2.45
        case 3: base = 3.65
        default: base = 4.80
        }
        // User's slider ranges 0.0...4.0 (default 1.5 -> 1.0x Apple Music baseline).
        let factor = max(0.0, blurMultiplier / 1.5)
        return base * factor
    }
}

/// Motion class for a lyric word matching native iOS Apple Music lyrics physics.
enum AppleMusicWordMotionMode: Equatable {
    /// Standard whole-word damped spring rise (never split into per-character bouncing).
    case normalWord
    /// CJK character gentle damped spring rise (no scale distortion or bloom).
    case cjkRise
    /// Sustained non-CJK lead vocal word (>= 1000ms, <= 7 graphemes) with coupled critically-damped
    /// wave float, subtle horizontal breathing expansion, micro-scale, and restrained soft bloom.
    case sustainedEmphasis
}

/// Output sample for a word or character in an active lyric line.
struct AppleMusicGlyphMotionSample: Equatable {
    /// Horizontal breathing expansion in UIKit points (spreads gently outward from word center).
    let offsetX: Double
    /// Vertical lift in UIKit points (negative moves upward).
    let liftY: Double
    /// Uniform micro-scale around the glyph's optical center (>= 1.0).
    let scale: Double
    /// Restrained sustained-note soft bloom opacity in [0, 0.40].
    let glowIntensity: Double
}

/// Exact analytical physics matching native iOS Apple Music lyric word & sustained-note motion:
/// - Normal words & CJK: underdamped whole-unit spring (mass 1, stiffness 14, damping 7, rise -2pt).
/// - Sustained emphasis words (>= 1000ms, <= 7 chars, non-BG): critically-damped coupled wave with
///   40% tight inter-character stagger, horizontal breathing expansion, and capped 0.40 soft bloom.
enum AppleMusicWordWaveMotion {
    static let emphasisMinDurationMs: Int = 1000
    static let emphasisMaxCharCount: Int = 7
    static let normalWordRisePt: Double = -2.0
    static let maxGlowOpacity: Double = 0.40
    static let glowReleaseResponseSec: Double = 1.5

    /// Classifies a word using native iOS Apple Music eligibility gates.
    static func classifyMode(
        wordDurationMs: Int,
        charCount: Int,
        isCJK: Bool,
        isBackground: Bool,
        isRTL: Bool,
        containsEmoji: Bool,
        containsComplexScript: Bool
    ) -> AppleMusicWordMotionMode {
        if isCJK {
            return .cjkRise
        }
        if !isBackground
            && !isRTL
            && !containsEmoji
            && !containsComplexScript
            && wordDurationMs >= emphasisMinDurationMs
            && charCount >= 1
            && charCount <= emphasisMaxCharCount {
            return .sustainedEmphasis
        }
        return .normalWord
    }

    /// Exact analytical step response for native whole-word / CJK spring (mass=1, stiffness=14, damping=7).
    static func normalWordSpringProgress(elapsedSec: Double) -> Double {
        guard elapsedSec > 0 else { return 0.0 }
        if elapsedSec >= 3.0 { return 1.0 }
        let damping = 3.5 // c / (2m) = 7 / 2
        let omega = 1.3228756555322954 // sqrt(stiffness - damping^2) = sqrt(14 - 12.25) = sqrt(1.75)
        let decay = exp(-damping * elapsedSec)
        let pos = decay * (cos(omega * elapsedSec) + (damping / omega) * sin(omega * elapsedSec))
        return max(0.0, 1.0 - pos)
    }

    /// Exact analytical step response for unit-mass critically damped spring (omega = 2*pi / response).
    /// Guaranteed C1-continuous with zero initial velocity so glyphs never snap or pop on entry.
    static func criticallyDampedProgress(elapsedSec: Double, responseSec: Double) -> Double {
        guard elapsedSec > 0 else { return 0.0 }
        let safeResponse = max(0.001, responseSec)
        let phase = (2.0 * .pi * elapsedSec) / safeResponse
        if phase > 36.0 { return 1.0 }
        return 1.0 - (1.0 + phase) * exp(-phase)
    }

    static func sample(
        mode: AppleMusicWordMotionMode,
        charIndex: Int,
        charCount: Int,
        wordStartMs: Int,
        wordEndMs: Int,
        currentMs: Int,
        fontSize: Double,
        lineActivationBlend: Double
    ) -> AppleMusicGlyphMotionSample {
        sample(
            mode: mode,
            charIndex: charIndex,
            charCount: charCount,
            wordStartMs: wordStartMs,
            wordEndMs: wordEndMs,
            currentMs: Double(currentMs),
            fontSize: fontSize,
            lineActivationBlend: lineActivationBlend
        )
    }

    static func sample(
        mode: AppleMusicWordMotionMode,
        charIndex: Int,
        charCount: Int,
        wordStartMs: Int,
        wordEndMs: Int,
        currentMs: Double,
        fontSize: Double,
        lineActivationBlend: Double
    ) -> AppleMusicGlyphMotionSample {
        let blend = min(1.0, max(0.0, lineActivationBlend))
        let wordStartD = Double(wordStartMs)
        guard blend > 0.001, currentMs > wordStartD else {
            return AppleMusicGlyphMotionSample(offsetX: 0.0, liftY: 0.0, scale: 1.0, glowIntensity: 0.0)
        }

        let elapsedSec = (currentMs - wordStartD) / 1000.0

        switch mode {
        case .normalWord:
            let progress = normalWordSpringProgress(elapsedSec: elapsedSec)
            return AppleMusicGlyphMotionSample(
                offsetX: 0.0,
                liftY: normalWordRisePt * progress * blend,
                scale: 1.0,
                glowIntensity: 0.0
            )

        case .cjkRise:
            let progress = normalWordSpringProgress(elapsedSec: elapsedSec)
            return AppleMusicGlyphMotionSample(
                offsetX: 0.0,
                liftY: 0.92 * normalWordRisePt * progress * blend,
                scale: 1.0,
                glowIntensity: 0.0
            )

        case .sustainedEmphasis:
            let count = max(1, charCount)
            let clampedIdx = min(count - 1, max(0, charIndex))
            let durationSec = max(0.001, Double(max(1, wordEndMs - wordStartMs)) / 1000.0)
            let countD = Double(count)

            // Tight 40% inter-character stagger keeps neighboring letters coupled as one unified wave.
            let staggerSec = min((durationSec / countD) * 0.4, 0.40)
            let startDelaySec = Double(clampedIdx + 1) * staggerSec
            let localT = elapsedSec - startDelaySec
            guard localT > 0 else {
                return AppleMusicGlyphMotionSample(offsetX: 0.0, liftY: 0.0, scale: 1.0, glowIntensity: 0.0)
            }

            let holdSec = (2.0 * durationSec) / countD
            let responseSec = min(3.0, durationSec)
            let emphasis = min(1.0, max(0.0, durationSec - 1.0))

            let riseProg = criticallyDampedProgress(elapsedSec: localT, responseSec: responseSec)
            let releaseProg = criticallyDampedProgress(elapsedSec: localT - holdSec, responseSec: responseSec)
            let envelope = max(0.0, riseProg * (1.0 - releaseProg))

            // Subtle symmetric horizontal breathing keeps scaled letters comfortably spaced as one body.
            let centeredIdx = Double(clampedIdx) - (countD - 1.0) * 0.5
            let offsetX = centeredIdx * 0.5 * 0.14 * emphasis * envelope * fontSize * blend
            let liftY = (0.92 * normalWordRisePt * riseProg - 2.25 * emphasis * envelope) * blend
            let scale = 1.0 + 0.14 * emphasis * envelope * blend

            let peakGlow = maxGlowOpacity * emphasis
            let rawGlow: Double
            if peakGlow <= 0.0001 {
                rawGlow = 0.0
            } else if localT <= holdSec {
                rawGlow = peakGlow * riseProg
            } else {
                let peakAtRelease = peakGlow * criticallyDampedProgress(elapsedSec: holdSec, responseSec: responseSec)
                let deglow = criticallyDampedProgress(elapsedSec: localT - holdSec, responseSec: glowReleaseResponseSec)
                rawGlow = peakAtRelease * (1.0 - deglow)
            }

            return AppleMusicGlyphMotionSample(
                offsetX: offsetX,
                liftY: liftY,
                scale: scale,
                glowIntensity: max(0.0, rawGlow) * blend
            )
        }
    }
}

/// Phase-locked playback clock stabilizer that absorbs Spotify's cross-thread callback jitter
/// (typically +-15-40ms) so 120Hz glyph sweeps and spring curves remain strictly smooth without
/// micro-stuttering or tiny backward jumps during continuous playback.
enum KaraokeClockStabilizer {
    /// Callback jitter below this threshold is ignored while actively playing.
    static let deadbandSec: Double = 0.045
    /// Backward drift smaller than this is never applied abruptly during continuous playback.
    static let backwardHoldSec: Double = 0.16
    /// Large discrepancies (manual scrub, track restart, buffer stall) snap immediately.
    static let hardSnapThresholdSec: Double = 0.40

    static func reconcile(
        reportedPositionSec: Double,
        extrapolatedPositionSec: Double,
        isContinuouslyPlaying: Bool
    ) -> Double {
        guard isContinuouslyPlaying else {
            return reportedPositionSec
        }
        let drift = reportedPositionSec - extrapolatedPositionSec
        let absDrift = abs(drift)

        if absDrift >= hardSnapThresholdSec {
            return reportedPositionSec
        }
        if absDrift <= deadbandSec {
            return extrapolatedPositionSec
        }
        if drift < 0 {
            // Avoid tiny backward ticks from late asynchronous Esperanto callbacks.
            if absDrift < backwardHoldSec {
                return extrapolatedPositionSec
            }
            return extrapolatedPositionSec + drift * 0.18
        }
        // Gently absorb modest forward drift without jumping visually.
        return extrapolatedPositionSec + drift * 0.25
    }
}
