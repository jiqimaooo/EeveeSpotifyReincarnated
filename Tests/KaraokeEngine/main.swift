import Foundation

extension String {
    var localized: String { self }
}

// 1. Timeline interlude detection, duet concurrency, and smooth handoff.
let line0 = KaraokeLineDto(
    syllables: [KaraokeSyllableDto(text: "First", startMs: 6000, endMs: 9000, isPartOfWord: false)],
    startMs: 6000,
    endMs: 9000,
    isOppositeAligned: false
)
let line1 = KaraokeLineDto(
    syllables: [KaraokeSyllableDto(text: "Duet", startMs: 8200, endMs: 11000, isPartOfWord: false)],
    startMs: 8200,
    endMs: 11000,
    isOppositeAligned: true
)
let line2 = KaraokeLineDto(
    syllables: [KaraokeSyllableDto(text: "After", startMs: 18000, endMs: 21000, isPartOfWord: false)],
    startMs: 18000,
    endMs: 21000,
    isOppositeAligned: false
)
let lyrics = KaraokeLyricsDto(
    lines: [line0, line1, line2],
    songWriters: ["Author"],
    providerCode: "spicy_lyrics"
)

let timeline = AppleMusicLyricTimeline.build(from: lyrics)
// Expect: intro interlude, vocal0, vocal1, mid-song interlude, vocal2, credits.
precondition(timeline.count == 6, "unexpected timeline item count: \(timeline.count)")
if case .interlude(_, let s, let e, _) = timeline[0] {
    precondition(s == 0 && e == 6000)
} else {
    fatalError("missing intro interlude")
}
if case .interlude(_, let s, let e, _) = timeline[3] {
    precondition(s == 11000 && e == 18000)
} else {
    fatalError("missing mid-song interlude")
}

// Intro interlude active at 2s, hands off scroll focus 360ms before vocal0 begins at 6s.
let introFocus = AppleMusicLyricTimeline.focus(at: 2000, in: timeline)
precondition(introFocus.primaryIndex == 0 && introFocus.activeIndices.contains(0))
let preScrollFocus = AppleMusicLyricTimeline.focus(at: 5750, in: timeline)
precondition(preScrollFocus.primaryIndex == 1 && !preScrollFocus.activeIndices.contains(1))

// Concurrent duet activation at 8.5s: both vocal0 (index 1) and vocal1 (index 2) active, primary follows newest.
let duetFocus = AppleMusicLyricTimeline.focus(at: 8500, in: timeline)
precondition(duetFocus.activeIndices.contains(1) && duetFocus.activeIndices.contains(2))
precondition(duetFocus.primaryIndex == 2)

// Mid-song interlude takes focus the exact millisecond vocal1 ends (11000ms) with zero tail-grace race,
// stays active through 14s, then seamlessly hands focus to vocal2 (index 4) at 450ms lead without falling back.
let midEnterExact = AppleMusicLyricTimeline.focus(at: 11000, in: timeline)
precondition(midEnterExact.primaryIndex == 3 && midEnterExact.activeIndices == [3], "interlude must take focus immediately at vocal end")
let midFocus = AppleMusicLyricTimeline.focus(at: 14000, in: timeline)
precondition(midFocus.primaryIndex == 3 && midFocus.activeIndices.contains(3))
let midCollapseHandoff = AppleMusicLyricTimeline.focus(at: 17580, in: timeline)
precondition(midCollapseHandoff.primaryIndex == 4 && !midCollapseHandoff.activeIndices.contains(3) && !midCollapseHandoff.activeIndices.contains(4))

// 2. Spring solver numerical stability and wave cascade delay.
var spring = AppleMusicSpringState(initialValue: 0, stiffness: 132.0, damping: 21.5)
spring.setTarget(420.0, delay: 0.064)
// Still delayed after 32ms.
spring.step(dt: 0.032)
precondition(spring.value == 0, "spring moved before cascade delay elapsed")
// Step 2 seconds at 60Hz and verify clean convergence without NaN.
for _ in 0..<120 {
    spring.step(dt: 1.0 / 60.0)
    precondition(!spring.value.isNaN && !spring.velocity.isNaN)
}
precondition(abs(spring.value - 420.0) < 0.2, "spring failed to converge: \(spring.value)")

// Large jump disables stagger delay; single-step advance staggers lines below.
let jumpDelay = AppleMusicCascadeDelayCalculator.delay(forRow: 12, newFocusIndex: 10, previousFocusIndex: 1)
precondition(jumpDelay == 0)
let stepDelay1 = AppleMusicCascadeDelayCalculator.delay(forRow: 6, newFocusIndex: 5, previousFocusIndex: 4)
let stepDelay2 = AppleMusicCascadeDelayCalculator.delay(forRow: 7, newFocusIndex: 5, previousFocusIndex: 4)
precondition(stepDelay1 > 0 && stepDelay2 > stepDelay1)

// Rigid shift(by:) preserves in-flight cascade delay & velocity so expanding background vocals never freeze/overlap rows.
var shiftedSpring = AppleMusicSpringState(initialValue: 100.0, stiffness: 132.0, damping: 21.5)
shiftedSpring.setTarget(20.0, delay: 0.032)
shiftedSpring.step(dt: 0.016)
precondition(abs(shiftedSpring.delayRemaining - 0.016) < 0.0001)
shiftedSpring.shift(by: 24.0)
precondition(abs(shiftedSpring.value - 124.0) < 0.0001 && abs(shiftedSpring.target - 44.0) < 0.0001)
precondition(abs(shiftedSpring.delayRemaining - 0.016) < 0.0001, "shift(by:) must not reset cascade delay")
shiftedSpring.step(dt: 0.020)
precondition(shiftedSpring.delayRemaining == 0 && shiftedSpring.value < 124.0)

// Depth-of-field blur scales by distance and zeroes instantly while user drags.
let blurActive = AppleMusicCascadeDelayCalculator.targetBlurRadius(
    forRow: 5, primaryFocusIndex: 5, activeIndices: [5], blurMultiplier: 1.5, isUserScrolling: false
)
let blurNear = AppleMusicCascadeDelayCalculator.targetBlurRadius(
    forRow: 6, primaryFocusIndex: 5, activeIndices: [5], blurMultiplier: 1.5, isUserScrolling: false
)
let blurFar = AppleMusicCascadeDelayCalculator.targetBlurRadius(
    forRow: 8, primaryFocusIndex: 5, activeIndices: [5], blurMultiplier: 1.5, isUserScrolling: false
)
let blurZero = AppleMusicCascadeDelayCalculator.targetBlurRadius(
    forRow: 8, primaryFocusIndex: 5, activeIndices: [5], blurMultiplier: 0.0, isUserScrolling: false
)
let blurDouble = AppleMusicCascadeDelayCalculator.targetBlurRadius(
    forRow: 8, primaryFocusIndex: 5, activeIndices: [5], blurMultiplier: 3.0, isUserScrolling: false
)
let blurWhileDragging = AppleMusicCascadeDelayCalculator.targetBlurRadius(
    forRow: 8, primaryFocusIndex: 5, activeIndices: [5], blurMultiplier: 1.5, isUserScrolling: true
)
precondition(blurActive == 0 && blurNear > 0 && blurFar > blurNear && blurZero == 0 && abs(blurDouble - blurFar * 2.0) < 0.001 && blurWhileDragging == 0)

// 3. Legacy KaraokeOptions backward compatibility (removed reversedDirection is ignored, blurIntensity preserved/defaulted).
let defaultOptions = KaraokeOptions()
precondition(defaultOptions.blurIntensity == 1.5)
let legacyOptionsJson = #"{"textAlignment":"center","reversedDirection":true,"enabled":true,"blurIntensity":2.0}"#
let decodedOptions = try JSONDecoder().decode(KaraokeOptions.self, from: Data(legacyOptionsJson.utf8))
precondition(decodedOptions.textAlignment == .center)
precondition(decodedOptions.enabled == true)
precondition(decodedOptions.blurIntensity == 2.0)
precondition(decodedOptions.showPronunciation == true)
precondition(decodedOptions.showControls == true)
precondition(decodedOptions.backgroundStyle == .fluidArtwork)
precondition(decodedOptions.replaceNativeLyricsEntry == true)
precondition(decodedOptions.showTranslation == false)

// 4. Static / unsynced lyrics timeline & backward-compatible KaraokeLyricsDto decoding.
let staticLyrics = KaraokeLyricsDto(
    lines: [
        KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "Verse", startMs: 0, endMs: 0, isPartOfWord: false)], startMs: 0, endMs: 0, isLineSyncedOnly: true),
        KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "Chorus", startMs: 0, endMs: 0, isPartOfWord: false)], startMs: 0, endMs: 0, isLineSyncedOnly: true),
    ],
    songWriters: [],
    providerCode: nil,
    providerName: "Genius",
    isTimeSynced: false
)
let staticTimeline = AppleMusicLyricTimeline.build(from: staticLyrics)
// Static lyrics must never insert intro or mid-song interlude dots: 2 vocal rows + 1 credits row.
precondition(staticTimeline.count == 3, "unexpected static timeline count: \(staticTimeline.count)")
for item in staticTimeline {
    if case .interlude = item {
        fatalError("static lyrics timeline must not contain interlude items")
    }
}
let encodedStatic = try JSONEncoder().encode(staticLyrics)
let decodedStatic = try JSONDecoder().decode(KaraokeLyricsDto.self, from: encodedStatic)
precondition(decodedStatic.isTimeSynced == false && decodedStatic.lines.count == 2)

// Legacy persisted KaraokeLyricsDto JSON without `isTimeSynced` must default to true.
let legacyLyricsJson = #"{"lines":[{"syllables":[{"text":"Hi","startMs":1000,"endMs":1500,"isPartOfWord":false}],"startMs":1000,"endMs":1500}],"songWriters":[],"providerCode":"spicy_lyrics"}"#
let decodedLegacyLyrics = try JSONDecoder().decode(KaraokeLyricsDto.self, from: Data(legacyLyricsJson.utf8))
precondition(decodedLegacyLyrics.isTimeSynced == true)

// 5. Automatic AirPlay (HomePod) & Bluetooth audio latency policy.
let localDelay = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
    routeKind: .local, reportedOutputLatencySec: 0.015, ioBufferDurationSec: 0.012, isLocalAudioActive: true
)
precondition(localDelay == 0.0)

// AirPlay with full system-reported outputLatency (~1.98s + 0.02s buffer = 2.00s): trust dynamic system value.
let airPlayReported = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
    routeKind: .airPlay, reportedOutputLatencySec: 1.98, ioBufferDurationSec: 0.02, isLocalAudioActive: true
)
precondition(abs(airPlayReported - 2.00) < 0.001)

// AirPlay when RemoteIO under-reports outputLatency (e.g. 25ms): fall back cleanly to 1.95s AirPlay 2 baseline.
let airPlayFallback = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
    routeKind: .airPlay, reportedOutputLatencySec: 0.025, ioBufferDurationSec: 0.012, isLocalAudioActive: true
)
precondition(abs(airPlayFallback - KaraokeAudioLatencyPolicy.airPlayFallbackLatencySec) < 0.001)

// AirPlay excessive/corrupt value clamped safely to 3.5s max.
let airPlayClamped = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
    routeKind: .airPlay, reportedOutputLatencySec: 9.0, ioBufferDurationSec: 0.1, isLocalAudioActive: true
)
precondition(abs(airPlayClamped - KaraokeAudioLatencyPolicy.airPlayReportedMaxSec) < 0.001)

// Bluetooth A2DP (e.g. AirPods ~200ms) applies reported latency; tiny noise <40ms ignored; capped at 600ms.
let btNormal = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
    routeKind: .bluetooth, reportedOutputLatencySec: 0.19, ioBufferDurationSec: 0.02, isLocalAudioActive: true
)
precondition(abs(btNormal - 0.21) < 0.001)
let btTiny = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
    routeKind: .bluetooth, reportedOutputLatencySec: 0.01, ioBufferDurationSec: 0.01, isLocalAudioActive: true
)
precondition(btTiny == 0.0)
let btCapped = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
    routeKind: .bluetooth, reportedOutputLatencySec: 1.2, ioBufferDurationSec: 0.05, isLocalAudioActive: true
)
precondition(abs(btCapped - KaraokeAudioLatencyPolicy.bluetoothMaxLatencySec) < 0.001)

// Spotify Connect remote playback guard: when local RemoteIO is idle while playing, never subtract AirPlay delay.
let remoteGuardOff = KaraokeAudioLatencyPolicy.isLocalAudioActive(
    audioProbeAvailable: true, isTrackPlaying: true, continuousPlayingSec: 5.0, secondsSinceLocalRender: 4.5
)
precondition(remoteGuardOff == false)
let remoteZeroDelay = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
    routeKind: .airPlay, reportedOutputLatencySec: 2.0, ioBufferDurationSec: 0.02, isLocalAudioActive: remoteGuardOff
)
precondition(remoteZeroDelay == 0.0)
let localActive = KaraokeAudioLatencyPolicy.isLocalAudioActive(
    audioProbeAvailable: true, isTrackPlaying: true, continuousPlayingSec: 5.0, secondsSinceLocalRender: 0.05
)
precondition(localActive == true)
// When probe is unavailable (future Spotify layout change), fail-open to local active so AirPlay sync still works.
let probeUnavailable = KaraokeAudioLatencyPolicy.isLocalAudioActive(
    audioProbeAvailable: false, isTrackPlaying: true, continuousPlayingSec: 10.0, secondsSinceLocalRender: .infinity
)
precondition(probeUnavailable == true)

// 6. Native iOS Apple Music whole-word spring, CJK gentle rise, and coupled sustained-word emphasis wave.
// Eligibility gates match native iOS Apple Music: only non-BG non-CJK words >= 1000ms & <= 7 chars emphasize.
precondition(AppleMusicWordWaveMotion.classifyMode(wordDurationMs: 650, charCount: 5, isCJK: false, isBackground: false, isRTL: false, containsEmoji: false, containsComplexScript: false) == .normalWord)
precondition(AppleMusicWordWaveMotion.classifyMode(wordDurationMs: 1800, charCount: 8, isCJK: false, isBackground: false, isRTL: false, containsEmoji: false, containsComplexScript: false) == .normalWord)
precondition(AppleMusicWordWaveMotion.classifyMode(wordDurationMs: 1800, charCount: 4, isCJK: false, isBackground: true, isRTL: false, containsEmoji: false, containsComplexScript: false) == .normalWord)
precondition(AppleMusicWordWaveMotion.classifyMode(wordDurationMs: 1800, charCount: 1, isCJK: true, isBackground: false, isRTL: false, containsEmoji: false, containsComplexScript: false) == .cjkRise)
precondition(AppleMusicWordWaveMotion.classifyMode(wordDurationMs: 1800, charCount: 4, isCJK: false, isBackground: false, isRTL: false, containsEmoji: false, containsComplexScript: false) == .sustainedEmphasis)

// Before word start: strictly zero motion and zero bloom.
let preWord = AppleMusicWordWaveMotion.sample(
    mode: .sustainedEmphasis, charIndex: 0, charCount: 4, wordStartMs: 1000, wordEndMs: 2800, currentMs: 1000, fontSize: 32.0, lineActivationBlend: 1.0
)
precondition(preWord.offsetX == 0.0 && preWord.liftY == 0.0 && preWord.scale == 1.0 && preWord.glowIntensity == 0.0)

// Normal word (< 1000ms): unified whole-word 2s damped spring rise (-2.0pt), never scaled or split.
let normalEarly = AppleMusicWordWaveMotion.sample(
    mode: .normalWord, charIndex: 0, charCount: 5, wordStartMs: 1000, wordEndMs: 1650, currentMs: 1200, fontSize: 32.0, lineActivationBlend: 1.0
)
let normalSettled = AppleMusicWordWaveMotion.sample(
    mode: .normalWord, charIndex: 0, charCount: 5, wordStartMs: 1000, wordEndMs: 1650, currentMs: 3200, fontSize: 32.0, lineActivationBlend: 1.0
)
precondition(normalEarly.offsetX == 0.0 && normalEarly.scale == 1.0 && normalEarly.glowIntensity == 0.0)
precondition(normalEarly.liftY < -0.2 && normalEarly.liftY > -0.6)
precondition(abs(normalSettled.liftY - (-2.0)) < 0.03)

// CJK character rise: gentle 2s spring without scale distortion or bloom.
let cjkSettled = AppleMusicWordWaveMotion.sample(
    mode: .cjkRise, charIndex: 0, charCount: 1, wordStartMs: 1000, wordEndMs: 1400, currentMs: 3200, fontSize: 32.0, lineActivationBlend: 1.0
)
precondition(cjkSettled.offsetX == 0.0 && cjkSettled.scale == 1.0 && cjkSettled.glowIntensity == 0.0)
precondition(abs(cjkSettled.liftY - (-1.84)) < 0.03)

// Sustained word "side" (1800ms, 4 chars): coupled critically-damped wave keeps adjacent letters within ~0.85pt
// while symmetrically expanding outward (left negative offsetX, right positive offsetX) and capping bloom <= 0.40.
let sideMidChars = (0..<4).map { idx in
    AppleMusicWordWaveMotion.sample(
        mode: .sustainedEmphasis, charIndex: idx, charCount: 4, wordStartMs: 1000, wordEndMs: 2800, currentMs: 2100, fontSize: 32.0, lineActivationBlend: 1.0
    )
}
precondition(sideMidChars[0].offsetX < -1.0 && sideMidChars[3].offsetX > 0.5, "sustained word must breathe symmetrically outward")
for idx in 0..<3 {
    precondition(abs(sideMidChars[idx].liftY - sideMidChars[idx + 1].liftY) < 0.85, "adjacent letters must stay smoothly coupled")
}
precondition(sideMidChars[0].scale > 1.05 && sideMidChars[0].scale < 1.12)
precondition(sideMidChars[0].glowIntensity > 0.15 && sideMidChars[0].glowIntensity <= AppleMusicWordWaveMotion.maxGlowOpacity)

// Sustained word release settles smoothly to resting -1.84pt, offsetX ~ 0, scale ~ 1.0, glow ~ 0 with no NaN.
let sideSettled = AppleMusicWordWaveMotion.sample(
    mode: .sustainedEmphasis, charIndex: 3, charCount: 4, wordStartMs: 1000, wordEndMs: 2800, currentMs: 5500, fontSize: 32.0, lineActivationBlend: 1.0
)
precondition(abs(sideSettled.offsetX) < 0.05 && abs(sideSettled.liftY - (-1.84)) < 0.05)
precondition(abs(sideSettled.scale - 1.0) < 0.005 && sideSettled.glowIntensity < 0.01)
precondition(!sideSettled.offsetX.isNaN && !sideSettled.liftY.isNaN && !sideSettled.scale.isNaN && !sideSettled.glowIntensity.isNaN)

// Continuity at hold boundary (no glow flash/jump when entering deglow phase).
let atHold = AppleMusicWordWaveMotion.sample(
    mode: .sustainedEmphasis, charIndex: 0, charCount: 4, wordStartMs: 1000, wordEndMs: 2800, currentMs: 2080, fontSize: 32.0, lineActivationBlend: 1.0
)
let justAfterHold = AppleMusicWordWaveMotion.sample(
    mode: .sustainedEmphasis, charIndex: 0, charCount: 4, wordStartMs: 1000, wordEndMs: 2800, currentMs: 2081, fontSize: 32.0, lineActivationBlend: 1.0
)
precondition(abs(atHold.glowIntensity - justAfterHold.glowIntensity) < 0.01, "glow discontinuity across hold boundary")

// 7. Playback clock PLL stabilizer absorbs +-45ms callback jitter without backward stuttering.
let jitterAbsorbed = KaraokeClockStabilizer.reconcile(reportedPositionSec: 10.48, extrapolatedPositionSec: 10.50, isContinuouslyPlaying: true)
precondition(abs(jitterAbsorbed - 10.50) < 0.0001, "tiny backward callback jitter must not rewind clock")
let forwardJitterAbsorbed = KaraokeClockStabilizer.reconcile(reportedPositionSec: 10.53, extrapolatedPositionSec: 10.50, isContinuouslyPlaying: true)
precondition(abs(forwardJitterAbsorbed - 10.50) < 0.0001, "tiny forward callback jitter must stay smooth")
let mildBackwardHeld = KaraokeClockStabilizer.reconcile(reportedPositionSec: 10.38, extrapolatedPositionSec: 10.50, isContinuouslyPlaying: true)
precondition(abs(mildBackwardHeld - 10.50) < 0.0001, "sub-160ms late callback must not step backward")
let mildForwardBlended = KaraokeClockStabilizer.reconcile(reportedPositionSec: 10.66, extrapolatedPositionSec: 10.50, isContinuouslyPlaying: true)
precondition(mildForwardBlended > 10.52 && mildForwardBlended < 10.58)
let manualSeekSnap = KaraokeClockStabilizer.reconcile(reportedPositionSec: 45.0, extrapolatedPositionSec: 10.50, isContinuouslyPlaying: true)
precondition(abs(manualSeekSnap - 45.0) < 0.0001)
let pausedSnap = KaraokeClockStabilizer.reconcile(reportedPositionSec: 10.48, extrapolatedPositionSec: 10.50, isContinuouslyPlaying: false)
precondition(abs(pausedSnap - 10.48) < 0.0001)

// 8. Spotify native fallback lyrics bridging into custom view (synced, static, restricted, empty).
let nativeSynced = KaraokeLyricsDto.fromNativeSpotifyLines(
    [
        (content: "Line one", offsetMs: 5000),
        (content: "Line two", offsetMs: 9200),
        (content: "", offsetMs: 13500),
    ],
    timeSynchronized: true,
    isRestricted: false,
    providedBy: "Musixmatch"
)
precondition(nativeSynced != nil)
precondition(nativeSynced!.isTimeSynced == true && nativeSynced!.lines.count == 2)
precondition(nativeSynced!.lines[0].isLineSyncedOnly == true && nativeSynced!.lines[0].startMs == 5000 && nativeSynced!.lines[0].endMs == 9200)
precondition(nativeSynced!.lines[1].startMs == 9200 && nativeSynced!.lines[1].endMs == 13500)
precondition(nativeSynced!.providerName == "Musixmatch")

let nativeStatic = KaraokeLyricsDto.fromNativeSpotifyLines(
    [(content: "Verse A", offsetMs: 0), (content: "   ", offsetMs: 0), (content: "Verse B", offsetMs: 0)],
    timeSynchronized: false,
    isRestricted: false,
    providedBy: ""
)
precondition(nativeStatic != nil && nativeStatic!.isTimeSynced == false && nativeStatic!.lines.count == 2 && nativeStatic!.providerName == "Spotify")

let nativeRestricted = KaraokeLyricsDto.fromNativeSpotifyLines(
    [(content: "Monthly limit reached", offsetMs: 0)],
    timeSynchronized: false,
    isRestricted: true,
    providedBy: "Spotify"
)
precondition(nativeRestricted == nil, "restricted native lyrics must not populate custom view")

let nativeEmpty = KaraokeLyricsDto.fromNativeSpotifyLines(
    [(content: "   ", offsetMs: 1000)],
    timeSynchronized: true,
    isRestricted: false,
    providedBy: "Spotify"
)
precondition(nativeEmpty == nil, "whitespace-only native lyrics must be ignored")

// 9. Human-curated bilingual translation policy, LRC/TTML parsing, and anti-drift alignment.
precondition(AppleMusicTranslationLanguagePolicy.preferredTargetLanguage(preferredLanguages: ["zh-Hans-CN"]) == .simplifiedChinese)
precondition(AppleMusicTranslationLanguagePolicy.preferredTargetLanguage(preferredLanguages: ["zh-Hans-HK"]) == .simplifiedChinese, "Simplified script must override HK/TW region")
precondition(AppleMusicTranslationLanguagePolicy.preferredTargetLanguage(preferredLanguages: ["zh-Hans-TW"]) == .simplifiedChinese, "Simplified script must override TW region")
precondition(AppleMusicTranslationLanguagePolicy.preferredTargetLanguage(preferredLanguages: ["zh-Hant-TW"]) == .traditionalChinese)
precondition(AppleMusicTranslationLanguagePolicy.preferredTargetLanguage(preferredLanguages: ["zh-HK"]) == .traditionalChinese)
precondition(AppleMusicTranslationLanguagePolicy.preferredTargetLanguage(preferredLanguages: ["en-US"]) == .other("en"))
let convertedToSimplified = AppleMusicTranslationLanguagePolicy.convertChineseScriptIfNeeded(
    "\u{9019}\u{662F}\u{7E41}\u{9AD4}\u{6B4C}\u{8A5E}\u{8B6F}\u{6587}",
    target: .simplifiedChinese
)
precondition(convertedToSimplified == "\u{8FD9}\u{662F}\u{7E41}\u{4F53}\u{6B4C}\u{8BCD}\u{8BD1}\u{6587}", "Traditional source must convert to Simplified for zh-Hans users")

let zhLyricsLines = [
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "\u{6625}\u{98CE}\u{5341}\u{91CC}\u{4E0D}\u{5982}\u{4F60}", startMs: 1000, endMs: 4000, isPartOfWord: false)], startMs: 1000, endMs: 4000),
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "\u{4E00}\u{573A}\u{6E38}\u{620F}\u{4E00}\u{573A}\u{68A6}", startMs: 4500, endMs: 7500, isPartOfWord: false)], startMs: 4500, endMs: 7500),
]
precondition(AppleMusicTranslationLanguagePolicy.isAlreadyInTargetLanguage(lines: zhLyricsLines, target: .simplifiedChinese) == true)

let jaLyricsLines = [
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "\u{5922}\u{306A}\u{3089}\u{3070}\u{3069}\u{308C}\u{307B}\u{3069}\u{3088}\u{304B}\u{3063}\u{305F}\u{3067}\u{3057}\u{3087}\u{3046}", startMs: 1000, endMs: 4000, isPartOfWord: false)], startMs: 1000, endMs: 4000),
]
precondition(AppleMusicTranslationLanguagePolicy.isAlreadyInTargetLanguage(lines: jaLyricsLines, target: .simplifiedChinese) == false, "Japanese with Kana and Kanji must not be mistaken for Chinese")

let enLyricsLines = [
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "Hello, it's me", startMs: 10_000, endMs: 13_000, isPartOfWord: false)], startMs: 10_000, endMs: 13_000),
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "I was wondering if after all these years you'd like to meet", startMs: 14_000, endMs: 19_000, isPartOfWord: false)], startMs: 14_000, endMs: 19_000),
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "To go over everything", startMs: 20_000, endMs: 24_000, isPartOfWord: false)], startMs: 20_000, endMs: 24_000),
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "Hello, can you hear me", startMs: 26_000, endMs: 30_000, isPartOfWord: false)], startMs: 26_000, endMs: 30_000),
]
precondition(AppleMusicTranslationLanguagePolicy.isAlreadyInTargetLanguage(lines: enLyricsLines, target: .simplifiedChinese) == false)

// NetEase multi-tag LRC pairing + credit filtering (including 3-char credits like producer at 00:00.000
// immediately preceding a 00:00.001 opening lyric so metadata can never steal line 1's translation).
let sampleOrigLrc = """
[00:00.000] \u{4F5C}\u{8BCD} : Adele
[00:00.000] \u{5236}\u{4F5C}\u{4EBA} : Greg Kurstin
[00:00.000] Unknown Header : Should Not Steal
[00:00.001] Hello, it's me
[00:12.20] I was wondering if after all these years you'd like to meet
[00:18.20] To go over everything
[00:24.20] Hello, can you hear me
"""
let sampleTransLrc = """
[by:tester]
[00:00.001] \u{4F60}\u{597D}\u{FF0C}\u{662F}\u{6211}
[00:12.20] \u{6211}\u{5728}\u{60F3}\u{8FC7}\u{4E86}\u{8FD9}\u{4E48}\u{591A}\u{5E74}\u{FF0C}\u{4F60}\u{662F}\u{5426}\u{613F}\u{610F}\u{89C1}\u{4E00}\u{9762}
[00:18.20] \u{53BB}\u{91CD}\u{6E29}\u{8FC7}\u{53BB}\u{7684}\u{4E00}\u{5207}
[00:24.20] \u{4F60}\u{597D}\u{FF0C}\u{4F60}\u{80FD}\u{542C}\u{89C1}\u{6211}\u{5417}
"""
let ncmPairs = AppleMusicBilingualParser.pairNetEaseLrc(originalLrc: sampleOrigLrc, translatedLrc: sampleTransLrc)
precondition(ncmPairs.count == 4, "credit headers must be skipped and exact-timestamp line 1 preserved: \(ncmPairs.count)")
precondition(ncmPairs[0].originalText == "Hello, it's me" && ncmPairs[0].translatedText == "\u{4F60}\u{597D}\u{FF0C}\u{662F}\u{6211}")
precondition(AppleMusicBilingualParser.isMetadataCreditLine("\u{5236}\u{4F5C}\u{4EBA} : Joey Moi/Charlie Handsome"))
precondition(AppleMusicBilingualParser.isMetadataCreditLine("\u{6DF7}\u{97F3}\u{5E08} : Chris Lord-Alge"))
precondition(!AppleMusicBilingualParser.isMetadataCreditLine("Last thing you said to me"))

// Anti-drift aligner compensates +1800ms intro difference between Spotify and NetEase cleanly.
let alignedWithDrift = AppleMusicTranslationAligner.align(targetLines: enLyricsLines, bilingualPairs: ncmPairs, isTimeSynced: true)
precondition(alignedWithDrift.count == 4, "expected all 4 lines aligned across +1800ms offset, got \(alignedWithDrift.count)")
precondition(alignedWithDrift[0] == "\u{4F60}\u{597D}\u{FF0C}\u{662F}\u{6211}")
precondition(alignedWithDrift[3] == "\u{4F60}\u{597D}\u{FF0C}\u{4F60}\u{80FD}\u{542C}\u{89C1}\u{6211}\u{5417}")

// Two-pass bounded gap-fill recovers mistimed [00:00.001] opening line even after a 16s intro.
let mistimedIntroTarget = [
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "Last thing you said to me", startMs: 16_500, endMs: 19_800, isPartOfWord: false)], startMs: 16_500, endMs: 19_800),
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "\"If I don't leave now, then I never will", startMs: 20_055, endMs: 23_800, isPartOfWord: false)], startMs: 20_055, endMs: 23_800),
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "I'll miss you, but I gotta see", startMs: 23_935, endMs: 27_100, isPartOfWord: false)], startMs: 23_935, endMs: 27_100),
    KaraokeLineDto(syllables: [KaraokeSyllableDto(text: "How somebody good for me feels\"", startMs: 27_255, endMs: 30_000, isPartOfWord: false)], startMs: 27_255, endMs: 30_000),
]
let mistimedIntroPairs = [
    BilingualLyricPair(startMs: 1, originalText: "Last thing you said to me", translatedText: "\u{5BF9}\u{6211}\u{8BF4}\u{8FC7}\u{7684}\u{6700}\u{540E}\u{4E00}\u{53E5}\u{8BDD}"),
    BilingualLyricPair(startMs: 20_055, originalText: "If I don't leave now then I never will", translatedText: "\u{82E5}\u{4E0D}\u{7ACB}\u{523B}\u{62BD}\u{8EAB} \u{6050}\u{6015}\u{518D}\u{96BE}\u{79BB}\u{53BB}"),
    BilingualLyricPair(startMs: 23_935, originalText: "I miss you but I gotta say", translatedText: "\u{601D}\u{5FF5}\u{7EF5}\u{957F} \u{5374}\u{4E0D}\u{5F97}\u{4E0D}\u{627F}\u{8BA4}"),
    BilingualLyricPair(startMs: 27_255, originalText: "That somebody good for me feels", translatedText: "\u{771F}\u{6B63}\u{76F8}\u{914D}\u{7684}\u{604B}\u{4EBA} \u{4F55}\u{5176}\u{73CD}\u{8D35}"),
]
let recoveredIntro = AppleMusicTranslationAligner.align(targetLines: mistimedIntroTarget, bilingualPairs: mistimedIntroPairs, isTimeSynced: true)
precondition(recoveredIntro.count == 4, "bounded gap-fill must recover [00:00.001] opening line, got \(recoveredIntro.count)")
precondition(recoveredIntro[0] == "\u{5BF9}\u{6211}\u{8BF4}\u{8FC7}\u{7684}\u{6700}\u{540E}\u{4E00}\u{53E5}\u{8BDD}")

// Wrong-song / mismatched lyrics must be rejected entirely by quality gate.
let wrongSongPairs = [
    BilingualLyricPair(startMs: 10_000, originalText: "Completely unrelated song verse one", translatedText: "\u{5B8C}\u{5168}\u{65E0}\u{5173}\u{7684}\u{6B4C}\u{8BCD}\u{4E00}"),
    BilingualLyricPair(startMs: 14_000, originalText: "Another random chorus line two", translatedText: "\u{53E6}\u{4E00}\u{53E5}\u{968F}\u{673A}\u{6B4C}\u{8BCD}\u{4E8C}"),
    BilingualLyricPair(startMs: 20_000, originalText: "Third totally different melody", translatedText: "\u{7B2C}\u{4E09}\u{53E5}\u{4E0D}\u{540C}\u{65CB}\u{5F8B}"),
]
let rejectedWrongSong = AppleMusicTranslationAligner.align(targetLines: enLyricsLines, bilingualPairs: wrongSongPairs, isTimeSynced: true)
precondition(rejectedWrongSong.isEmpty, "mismatched song translations must be rejected completely")

// AMLL-TTML-DB parser extracts x-translation while ignoring x-roman and x-bg spans.
let sampleTtml = """
<?xml version="1.0" encoding="UTF-8"?>
<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata">
  <body><div>
    <p begin="00:10.000" end="00:13.000">
      <span begin="00:10.000" end="00:11.000">Hello, </span><span begin="00:11.000" end="00:13.000">it's me</span>
      <span ttm:role="x-bg">(oh)</span>
      <span ttm:role="x-roman">he lo its me</span>
      <span ttm:role="x-translation" xml:lang="zh-Hans">\u{4F60}\u{597D}\u{FF0C}\u{662F}\u{6211}</span>
    </p>
  </div></body>
</tt>
"""
let ttmlPairs = AppleMusicBilingualParser.parseAmllTtml(Data(sampleTtml.utf8), preferredTarget: .simplifiedChinese)
precondition(ttmlPairs.count == 1)
precondition(ttmlPairs[0].startMs == 10_000)
precondition(ttmlPairs[0].originalText == "Hello, it's me")
precondition(ttmlPairs[0].translatedText == "\u{4F60}\u{597D}\u{FF0C}\u{662F}\u{6211}")

// 10. Unified Apple Music Player policy, repeat cycling, time formatting, and artwork sizing.
precondition(AppleMusicPlayerPolicy.shouldTakeOverNowPlaying(useAppleMusicPlayer: true, isPodcast: false, isMusicVideo: false) == true)
precondition(AppleMusicPlayerPolicy.shouldTakeOverNowPlaying(useAppleMusicPlayer: true, isPodcast: true, isMusicVideo: false) == false)
precondition(AppleMusicPlayerPolicy.shouldTakeOverNowPlaying(useAppleMusicPlayer: true, isPodcast: false, isMusicVideo: true) == false)
precondition(AppleMusicPlayerPolicy.shouldTakeOverNowPlaying(useAppleMusicPlayer: false, isPodcast: false, isMusicVideo: false) == false)
precondition(AppleMusicPlayerPolicy.nextRepeatMode(from: .off) == .context)
precondition(AppleMusicPlayerPolicy.nextRepeatMode(from: .context) == .track)
precondition(AppleMusicPlayerPolicy.nextRepeatMode(from: .track) == .off)
// Restriction-aware repeat cycling skips disallowed modes cleanly.
precondition(AppleMusicPlayerPolicy.nextRepeatMode(from: .off, canRepeatContext: false, canRepeatTrack: true) == .track)
precondition(AppleMusicPlayerPolicy.nextRepeatMode(from: .track, canRepeatContext: false, canRepeatTrack: true) == .off)
precondition(AppleMusicPlayerPolicy.nextRepeatMode(from: .off, canRepeatContext: true, canRepeatTrack: false) == .context)
precondition(AppleMusicPlayerPolicy.nextRepeatMode(from: .context, canRepeatContext: true, canRepeatTrack: false) == .off)
precondition(AppleMusicPlayerPolicy.nextRepeatMode(from: .off, canRepeatContext: false, canRepeatTrack: false) == .off)
precondition(AppleMusicPlayerPolicy.formatElapsedTime(ms: 0) == "0:00")
precondition(AppleMusicPlayerPolicy.formatElapsedTime(ms: 65_900) == "1:05")
precondition(AppleMusicPlayerPolicy.formatElapsedTime(ms: 3_661_000) == "1:01:01")
precondition(AppleMusicPlayerPolicy.formatRemainingTime(currentMs: 65_000, durationMs: 200_000) == "-2:15")
precondition(AppleMusicPlayerPolicy.formatRemainingTime(currentMs: 250_000, durationMs: 200_000) == "-0:00")
precondition(AppleMusicPlayerPolicy.formatRemainingTime(currentMs: 0, durationMs: 0) == "-0:00")
precondition(abs(AppleMusicPlayerPolicy.clampedProgress(positionMs: 50_000, durationMs: 200_000) - 0.25) < 0.0001)
precondition(AppleMusicPlayerPolicy.clampedProgress(positionMs: 500_000, durationMs: 200_000) == 1.0)
precondition(AppleMusicPlayerPolicy.clampedProgress(positionMs: 1000, durationMs: 0) == 0.0)
let phoneArt = AppleMusicPlayerPolicy.artworkSideLength(containerWidth: 393, containerHeight: 852)
precondition(phoneArt >= 300 && phoneArt <= 340, "unexpected iPhone artwork side: \(phoneArt)")
let padArt = AppleMusicPlayerPolicy.artworkSideLength(containerWidth: 1024, containerHeight: 1366)
precondition(padArt == 380.0, "iPad artwork side must cap cleanly at 380pt")
let keyFromUri = AppleMusicPlayerPolicy.canonicalArtworkKey(from: "spotify:image:ab67616d0000b273a1b2c3d4e5f60718293a4b5c")
let keyFromHttps = AppleMusicPlayerPolicy.canonicalArtworkKey(from: "https://i.scdn.co/image/ab67616d0000b273a1b2c3d4e5f60718293a4b5c")
precondition(keyFromUri != nil && keyFromUri == keyFromHttps, "spotify:image and i.scdn.co must share identical disk cache key")
precondition(AppleMusicPlayerPolicy.trackArtworkKey(trackId: "4cOdK2wGLETKBW3PvgPWqT") == "trk_4cOdK2wGLETKBW3PvgPWqT")
precondition(AppleMusicPlayerPolicy.doesNowPlayingMetadataMatch(nowPlayingTitle: "Song B", expectedTitle: "Song B") == true)
precondition(AppleMusicPlayerPolicy.doesNowPlayingMetadataMatch(nowPlayingTitle: "Song A", expectedTitle: "Song B") == false, "stale previous-track NowPlaying title must be rejected")
precondition(AppleMusicPlayerPolicy.doesNowPlayingMetadataMatch(nowPlayingTitle: nil, expectedTitle: "Song B") == false)
precondition(AppleMusicPlayerPolicy.doesNowPlayingMetadataMatch(nowPlayingTitle: "  song b ", expectedTitle: "Song B") == true)

print("KaraokeEngine: timeline, duet overlap, spring cascade, blur depth, static lyrics, audio latency policy, native word wave physics, clock stabilizer, native Spotify fallback, bilingual translation engine, Apple Music player policy, and options compatibility passed")
