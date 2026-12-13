import CoreImage
import CoreText
import UIKit

/// Public-API GPU-backed transparent Gaussian blur renderer for inactive lyric rows.
/// Replaces private CAFilter("gaussianBlur") which rendered opaque black backdrops on iOS 26.
final class AppleMusicRowBlurCache {
    static let shared = AppleMusicRowBlurCache()

    private let ciContext: CIContext
    private let renderQueue = DispatchQueue(label: "com.eevee.karaoke.blur", qos: .userInitiated)
    private let stateLock = NSLock()
    private var allowsGPUWork: Bool

    private init() {
        let initialActive: Bool
        if Thread.isMainThread {
            initialActive = UIApplication.shared.applicationState != .background
        } else {
            initialActive = true
        }
        allowsGPUWork = initialActive

        if let device = MTLCreateSystemDefaultDevice() {
            ciContext = CIContext(mtlDevice: device, options: [.workingColorSpace: NSNull()])
        } else {
            ciContext = CIContext(options: [.useSoftwareRenderer: false])
        }

        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.setAllowsGPUWork(false)
        }
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [weak self] _ in
            self?.setAllowsGPUWork(false)
        }
        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: nil) { [weak self] _ in
            self?.setAllowsGPUWork(true)
        }
    }

    func canSubmitGPUWork() -> Bool {
        stateLock.lock()
        let allowed = allowsGPUWork
        stateLock.unlock()
        return allowed
    }

    private func setAllowsGPUWork(_ allowed: Bool) {
        stateLock.lock()
        allowsGPUWork = allowed
        stateLock.unlock()
    }

    func renderDualBlurImages(
        from sourceImage: UIImage,
        softRadius: CGFloat,
        deepRadius: CGFloat,
        padding: CGFloat,
        shouldContinue: @escaping () -> Bool = { true },
        completion: @escaping (UIImage?, UIImage?) -> Void
    ) {
        guard canSubmitGPUWork(), let cgImage = sourceImage.cgImage else {
            completion(nil, nil)
            return
        }
        let scale = sourceImage.scale
        let padPx = padding * scale
        renderQueue.async { [weak self, ciContext] in
            guard let self, self.canSubmitGPUWork(), shouldContinue() else {
                DispatchQueue.main.async { completion(nil, nil) }
                return
            }
            let ciInput = CIImage(cgImage: cgImage)
            let cropRect = ciInput.extent.insetBy(dx: -padPx, dy: -padPx)

            func blur(radius: CGFloat) -> UIImage? {
                guard self.canSubmitGPUWork(), shouldContinue(),
                      let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
                filter.setValue(ciInput, forKey: kCIInputImageKey)
                filter.setValue(max(0.8, radius * scale), forKey: kCIInputRadiusKey)
                guard let output = filter.outputImage,
                      let cg = ciContext.createCGImage(output, from: cropRect) else {
                    return nil
                }
                return UIImage(cgImage: cg, scale: scale, orientation: .up)
            }

            let soft = blur(radius: softRadius)
            let deep = blur(radius: deepRadius)
            DispatchQueue.main.async { completion(soft, deep) }
        }
    }
}

/// Decides when automatic pronunciation (transliteration) should be offered, matching
/// Apple Music's behavior: never force Pinyin onto Chinese lyrics on Chinese-locale devices.
enum AppleMusicPronunciationPolicy {
    static func prefersChineseLocale() -> Bool {
        guard let primary = Locale.preferredLanguages.first?.lowercased() else { return false }
        return primary.hasPrefix("zh")
    }

    static func containsJapaneseOrKoreanScript(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x309F,  // Hiragana
                 0x30A0...0x30FF,  // Katakana
                 0x31F0...0x31FF,  // Katakana Phonetic Extensions
                 0xAC00...0xD7AF,  // Hangul Syllables
                 0x1100...0x11FF,  // Hangul Jamo
                 0x3130...0x318F:  // Hangul Compatibility Jamo
                return true
            default:
                continue
            }
        }
        return false
    }

    static func containsHanOnlyWithoutKanaOrHangul(_ text: String) -> Bool {
        var hasHan = false
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF, 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
                return false
            case 0x4E00...0x9FFF, 0x3400...0x4DBF, 0xF900...0xFAFF:
                hasHan = true
            default:
                continue
            }
        }
        return hasHan
    }

    static func shouldShowAutomaticPronunciation(forTrackLines lines: [KaraokeLineDto]) -> Bool {
        if lines.contains(where: { ($0.transliteration ?? "").isEmpty == false }) {
            // Respect explicit provider transliteration only if it isn't auto-generated Pinyin on Chinese lyrics for a Chinese user.
            if prefersChineseLocale() {
                let allText = lines.map(\.plainText).joined()
                if containsHanOnlyWithoutKanaOrHangul(allText) && !UserDefaults.lyricsOptions.romanization {
                    return false
                }
            }
            return true
        }
        let joined = lines.map(\.plainText).joined(separator: "\n")
        if containsJapaneseOrKoreanScript(joined) {
            return true
        }
        if prefersChineseLocale() && containsHanOnlyWithoutKanaOrHangul(joined) {
            return UserDefaults.lyricsOptions.romanization
        }
        return lines.map(\.plainText).canBeRomanized
    }

    static func resolveLineTransliteration(
        for line: KaraokeLineDto,
        trackSupportsPronunciation: Bool,
        showPronunciation: Bool
    ) -> String? {
        guard showPronunciation, trackSupportsPronunciation else { return nil }
        if let explicit = line.transliteration?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        let plain = line.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plain.isEmpty else { return nil }
        if prefersChineseLocale() && containsHanOnlyWithoutKanaOrHangul(plain) && !UserDefaults.lyricsOptions.romanization {
            return nil
        }
        guard containsJapaneseOrKoreanScript(plain) || [plain].canBeRomanized else { return nil }
        let isJapanese = LyricsRomanization.prefersJapaneseReadings([plain])
        let generated = LyricsRomanization.romanizeLine(plain, japanese: isJapanese)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !generated.isEmpty, generated.caseInsensitiveCompare(plain) != .orderedSame else {
            return nil
        }
        return generated
    }
}

/// CoreText-backed syllable-accurate lyric line canvas with feathered gradient sweep,
/// per-character traveling wave float & micro-scale for sustained words, dual-layer soft bloom,
/// full CJK/Latin/RTL line wrapping, and zero-cost static drawing when inactive.
final class AppleMusicSyllableCanvasView: UIView {
    private struct GlyphSprite {
        let image: CGImage
        let padX: CGFloat
        let bottomExtent: CGFloat
        let width: CGFloat
        let height: CGFloat
    }

    private struct SyllableSegment {
        let ctLine: CTLine
        let originX: CGFloat
        let baselineY: CGFloat
        let width: CGFloat
        let startMs: Int
        let endMs: Int
        let wordStartMs: Int
        let wordEndMs: Int
        let charIndexInWord: Int
        let wordCharCount: Int
        let sweepMinX: CGFloat
        let sweepWidth: CGFloat
        let sweepStartMs: Int
        let sweepEndMs: Int
        let motionMode: AppleMusicWordMotionMode
        let isCJK: Bool
        let isRTL: Bool
        let containsEmoji: Bool
        var sprite: GlyphSprite?
    }

    private struct StaticLine {
        let ctLine: CTLine
        let originX: CGFloat
        let baselineY: CGFloat
    }

    private var syllables: [KaraokeSyllableDto] = []
    private var isLineSyncedOnly = false
    private var isBackgroundVocal = false
    private var font: UIFont = .systemFont(ofSize: 30, weight: .bold)
    private var textAlignment: NSTextAlignment = .left
    private var isRTL = false
    private var baseAlpha: CGFloat = 0.46
    private var activeAlpha: CGFloat = 1.0
    /// Extra transparent backing-store margin around text so wave float, micro-scale, and soft bloom never clip.
    var drawBleedInset: CGFloat = 0

    private var cachedWidth: CGFloat = -1
    private var cachedHeight: CGFloat = 0
    private var staticLines: [StaticLine] = []
    private var segments: [SyllableSegment] = []
    private var hasCachedSprites = false

    private var currentMs: Double = 0
    private var isActive = false
    private var lineActivationBlend: CGFloat = 0
    private var lastDrawnKey: Int = Int.min

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        contentMode = .redraw
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        syllables: [KaraokeSyllableDto],
        isLineSyncedOnly: Bool,
        isBackgroundVocal: Bool = false,
        font: UIFont,
        textAlignment: NSTextAlignment,
        isRTL: Bool,
        baseAlpha: CGFloat = 0.42,
        activeAlpha: CGFloat = 1.0
    ) {
        self.syllables = syllables
        self.isLineSyncedOnly = isLineSyncedOnly
        self.isBackgroundVocal = isBackgroundVocal
        self.font = font
        self.textAlignment = textAlignment
        self.isRTL = isRTL
        self.baseAlpha = baseAlpha
        self.activeAlpha = activeAlpha
        self.cachedWidth = -1
        self.lastDrawnKey = Int.min
    }

    @discardableResult
    func layoutText(forWidth maxWidth: CGFloat) -> CGSize {
        let safeWidth = max(40, floor(maxWidth))
        if abs(safeWidth - cachedWidth) < 0.5 && cachedHeight > 0 {
            return CGSize(width: safeWidth, height: cachedHeight)
        }
        cachedWidth = safeWidth
        rebuildCoreTextLayout(maxWidth: safeWidth)
        return CGSize(width: safeWidth, height: cachedHeight)
    }

    func update(currentMs: Double, isActive: Bool, activationBlend: CGFloat) {
        self.currentMs = currentMs
        self.isActive = isActive
        self.lineActivationBlend = activationBlend

        if isActive || activationBlend > 0.01 {
            setNeedsDisplay()
            lastDrawnKey = Int.min
        } else {
            if hasCachedSprites {
                releaseGlyphSprites()
            }
            let staticKey = Int(round(activationBlend * 1000))
            if staticKey != lastDrawnKey {
                lastDrawnKey = staticKey
                setNeedsDisplay()
            }
        }
    }

    /// Renders a clean white transparent snapshot of the static text for off-screen Gaussian blur caching.
    func renderTransparentSnapshot(size: CGSize) -> UIImage? {
        guard size.width > 1, size.height > 1, !staticLines.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 1.0
        let renderer = UIGraphicsImageRenderer(size: size, format: format)
        return renderer.image { rendererCtx in
            let ctx = rendererCtx.cgContext
            ctx.textMatrix = .identity
            for item in staticLines {
                drawSingleLine(item.ctLine, atX: item.originX, baselineY: item.baselineY, alpha: 1.0, in: ctx)
            }
        }
    }

    private func rebuildCoreTextLayout(maxWidth: CGFloat) {
        staticLines.removeAll(keepingCapacity: true)
        segments.removeAll(keepingCapacity: true)
        hasCachedSprites = false

        guard !syllables.isEmpty else {
            cachedHeight = 0
            return
        }

        // Expand multi-character CJK syllables into individual timed characters so Chinese/Japanese/Korean
        // highlights flow smoothly character-by-character instead of jumping phrase-by-phrase.
        let renderSyllables = isLineSyncedOnly ? syllables : Self.expandMultiCharCJKSyllables(syllables)

        var fullText = ""
        struct RawSpan {
            let range: NSRange
            let startMs: Int
            let endMs: Int
            let wordStartMs: Int
            let wordEndMs: Int
            let wordId: Int
            let isCJKUnit: Bool
        }

        // Only group multi-syllable Latin/Cyrillic words (e.g. "beau"+"ti"+"ful").
        // CJK scripts set isPartOfWord=true simply to omit spaces between characters — each CJK character
        // must remain its own independent animation unit so an entire phrase never bounces together.
        var wordIds = [Int](repeating: 0, count: renderSyllables.count)
        var wordBounds: [(start: Int, end: Int)] = []
        var isCJKFlags = [Bool](repeating: false, count: renderSyllables.count)
        var currentWordIdx = -1
        for i in renderSyllables.indices {
            let isCJK = Self.containsCJKScript(renderSyllables[i].text)
            isCJKFlags[i] = isCJK
            let glueToPrevious = i > 0
                && renderSyllables[i - 1].isPartOfWord
                && !isCJK
                && !isCJKFlags[i - 1]
            if !glueToPrevious {
                currentWordIdx += 1
                wordBounds.append((renderSyllables[i].startMs, renderSyllables[i].endMs))
            } else {
                wordBounds[currentWordIdx].start = min(wordBounds[currentWordIdx].start, renderSyllables[i].startMs)
                wordBounds[currentWordIdx].end = max(wordBounds[currentWordIdx].end, renderSyllables[i].endMs)
            }
            wordIds[i] = currentWordIdx
        }

        var spans: [RawSpan] = []
        spans.reserveCapacity(renderSyllables.count)
        var utf16Cursor = 0
        var prevPartOfWord = false
        for (i, syl) in renderSyllables.enumerated() {
            if !fullText.isEmpty && !prevPartOfWord {
                fullText += " "
                utf16Cursor += 1
            }
            let len = (syl.text as NSString).length
            let wid = wordIds[i]
            let wb = wordBounds[wid]
            spans.append(RawSpan(
                range: NSRange(location: utf16Cursor, length: len),
                startMs: syl.startMs,
                endMs: syl.endMs,
                wordStartMs: wb.start,
                wordEndMs: wb.end,
                wordId: wid,
                isCJKUnit: isCJKFlags[i]
            ))
            fullText += syl.text
            utf16Cursor += len
            prevPartOfWord = syl.isPartOfWord
        }

        // Pre-count composed character clusters per word so multi-syllable sustained words
        // (e.g. "out"+"side", "any"+"more") share a seamless per-character wave coordinate.
        let nsText = fullText as NSString
        var wordCharTotals = [Int](repeating: 0, count: max(1, wordBounds.count))
        var spanCharOffsets = [Int](repeating: 0, count: spans.count)
        for (sIdx, span) in spans.enumerated() {
            spanCharOffsets[sIdx] = wordCharTotals[span.wordId]
            var pos = span.range.location
            let endPos = span.range.location + span.range.length
            var count = 0
            while pos < endPos {
                let r = nsText.rangeOfComposedCharacterSequence(at: pos)
                pos = max(pos + 1, r.location + r.length)
                count += 1
            }
            wordCharTotals[span.wordId] += max(1, count)
        }

        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = textAlignment
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.lineHeightMultiple = 1.05
        paragraph.baseWritingDirection = isRTL ? .rightToLeft : .leftToRight

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
            .foregroundColor: UIColor.white,
        ]
        let attributed = NSAttributedString(string: fullText, attributes: baseAttributes)
        let framesetter = CTFramesetterCreateWithAttributedString(attributed)

        let topPad: CGFloat = 5
        let bottomPad: CGFloat = 5
        let suggested = CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRangeMake(0, 0),
            nil,
            CGSize(width: maxWidth, height: 4000),
            nil
        )
        let textHeight = ceil(suggested.height) + 4
        let pathRect = CGRect(x: 0, y: 0, width: maxWidth, height: textHeight)
        let path = CGPath(rect: pathRect, transform: nil)
        let ctFrame = CTFramesetterCreateFrame(framesetter, CFRangeMake(0, 0), path, nil)

        let ctLines = (CTFrameGetLines(ctFrame) as? [CTLine]) ?? []
        var origins = [CGPoint](repeating: .zero, count: ctLines.count)
        CTFrameGetLineOrigins(ctFrame, CFRangeMake(0, 0), &origins)

        for (lineIdx, line) in ctLines.enumerated() {
            let origin = origins[lineIdx]
            let uiBaselineY = topPad + (textHeight - origin.y)
            staticLines.append(StaticLine(ctLine: line, originX: origin.x, baselineY: uiBaselineY))

            if isLineSyncedOnly { continue }

            let lineCFRange = CTLineGetStringRange(line)
            let lineStart = lineCFRange.location
            let lineEnd = lineCFRange.location + lineCFRange.length

            for (spanIdx, span) in spans.enumerated() {
                let overlapStart = max(span.range.location, lineStart)
                let overlapEnd = min(span.range.location + span.range.length, lineEnd)
                guard overlapEnd > overlapStart else { continue }

                let subRange = NSRange(location: overlapStart, length: overlapEnd - overlapStart)
                let subStr = nsText.substring(with: subRange)
                guard !subStr.isEmpty else { continue }

                let x1 = CTLineGetOffsetForStringIndex(line, overlapStart, nil)
                let x2 = CTLineGetOffsetForStringIndex(line, overlapEnd, nil)
                let segMinX = origin.x + min(x1, x2)
                let segWidth = max(1, abs(x2 - x1))
                let segIsRTL = x2 < x1
                let hasEmoji = Self.hasEmojiScalar(subStr)

                let totalLen = max(1, span.range.length)
                let fracStart = Double(overlapStart - span.range.location) / Double(totalLen)
                let fracEnd = Double(overlapEnd - span.range.location) / Double(totalLen)
                let spanDur = Double(max(0, span.endMs - span.startMs))
                let segStartMs = span.startMs + Int(spanDur * fracStart)
                let segEndMs = span.startMs + Int(spanDur * fracEnd)

                let wordTotalChars = max(1, wordCharTotals[span.wordId])
                let wordDurMs = max(0, span.wordEndMs - span.wordStartMs)
                let isComplexScript = Self.containsComplexShapingScript(subStr)
                let motionMode = AppleMusicWordWaveMotion.classifyMode(
                    wordDurationMs: wordDurMs,
                    charCount: wordTotalChars,
                    isCJK: span.isCJKUnit,
                    isBackground: isBackgroundVocal,
                    isRTL: segIsRTL,
                    containsEmoji: hasEmoji,
                    containsComplexScript: isComplexScript
                )

                // Match native iOS Apple Music: only split sustained non-BG emphasis words (>= 1000ms, <= 7 chars).
                // Normal words remain intact whole-word units and rise smoothly together on a 2s damped spring.
                let shouldSplitChars = (motionMode == .sustainedEmphasis && wordTotalChars > 1)

                if shouldSplitChars {
                    // Advance char cursor if this wrapped slice starts mid-span.
                    var charIdx = spanCharOffsets[spanIdx]
                    var prePos = span.range.location
                    while prePos < overlapStart {
                        let r = nsText.rangeOfComposedCharacterSequence(at: prePos)
                        prePos = max(prePos + 1, r.location + r.length)
                        charIdx += 1
                    }

                    var pos = overlapStart
                    while pos < overlapEnd {
                        let rawR = nsText.rangeOfComposedCharacterSequence(at: pos)
                        let clampedEnd = min(overlapEnd, rawR.location + rawR.length)
                        let charRange = NSRange(location: pos, length: max(1, clampedEnd - pos))
                        let chStr = nsText.substring(with: charRange)
                        let cx1 = CTLineGetOffsetForStringIndex(line, charRange.location, nil)
                        let cx2 = CTLineGetOffsetForStringIndex(line, charRange.location + charRange.length, nil)
                        let charMinX = origin.x + min(cx1, cx2)
                        let charW = max(1, abs(cx2 - cx1))

                        let chAttr = NSAttributedString(string: chStr, attributes: [
                            .font: font,
                            .foregroundColor: UIColor.white,
                        ])
                        let chLine = CTLineCreateWithAttributedString(chAttr)

                        let cFracStart = Double(charRange.location - overlapStart) / Double(max(1, overlapEnd - overlapStart))
                        let cFracEnd = Double(charRange.location + charRange.length - overlapStart) / Double(max(1, overlapEnd - overlapStart))
                        let segSpanMs = Double(max(0, segEndMs - segStartMs))
                        let cStartMs = segStartMs + Int(segSpanMs * cFracStart)
                        let cEndMs = segStartMs + Int(segSpanMs * cFracEnd)

                        segments.append(SyllableSegment(
                            ctLine: chLine,
                            originX: charMinX,
                            baselineY: uiBaselineY,
                            width: charW,
                            startMs: cStartMs,
                            endMs: cEndMs,
                            wordStartMs: span.wordStartMs,
                            wordEndMs: span.wordEndMs,
                            charIndexInWord: charIdx,
                            wordCharCount: wordTotalChars,
                            sweepMinX: segMinX,
                            sweepWidth: segWidth,
                            sweepStartMs: segStartMs,
                            sweepEndMs: segEndMs,
                            motionMode: motionMode,
                            isCJK: false,
                            isRTL: false,
                            containsEmoji: false,
                            sprite: nil
                        ))

                        pos = charRange.location + charRange.length
                        charIdx += 1
                    }
                } else {
                    let segAttr = NSAttributedString(string: subStr, attributes: [
                        .font: font,
                        .foregroundColor: UIColor.white,
                    ])
                    let segLine = CTLineCreateWithAttributedString(segAttr)

                    segments.append(SyllableSegment(
                        ctLine: segLine,
                        originX: segMinX,
                        baselineY: uiBaselineY,
                        width: segWidth,
                        startMs: segStartMs,
                        endMs: segEndMs,
                        wordStartMs: span.wordStartMs,
                        wordEndMs: span.wordEndMs,
                        charIndexInWord: spanCharOffsets[spanIdx],
                        wordCharCount: wordTotalChars,
                        sweepMinX: segMinX,
                        sweepWidth: segWidth,
                        sweepStartMs: segStartMs,
                        sweepEndMs: segEndMs,
                        motionMode: motionMode,
                        isCJK: span.isCJKUnit,
                        isRTL: segIsRTL,
                        containsEmoji: hasEmoji,
                        sprite: nil
                    ))
                }
            }
        }

        cachedHeight = max(font.lineHeight + topPad + bottomPad, textHeight + topPad + bottomPad)
    }

    /// Pre-rasterizes active segments once into supersampled CGImage sprites so 120Hz subpixel
    /// translation and scaling use smooth continuous bilinear filtering with zero CoreText pixel
    /// quantization or font-hinting jitter. Released automatically once the row settles inactive.
    private func ensureGlyphSprites(colorSpace: CGColorSpace) {
        guard !hasCachedSprites else { return }
        hasCachedSprites = true
        let screenScale = window?.screen.scale ?? UIScreen.main.scale
        let rasterScale = min(4.0, max(2.0, screenScale * 1.25))
        let padX: CGFloat = 6

        for i in segments.indices {
            if segments[i].sprite != nil { continue }
            let ctLine = segments[i].ctLine
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let typoW = CGFloat(CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading))
            let imgW = ceil(max(segments[i].width, typoW)) + padX * 2
            let topExt = ceil(max(font.ascender, ascent)) + 4
            let botExt = ceil(max(-font.descender, descent)) + 4
            let imgH = topExt + botExt
            let pxW = max(2, Int(ceil(imgW * rasterScale)))
            let pxH = max(2, Int(ceil(imgH * rasterScale)))

            guard let bmp = CGContext(
                data: nil,
                width: pxW,
                height: pxH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { continue }

            bmp.scaleBy(x: rasterScale, y: rasterScale)
            bmp.setAllowsAntialiasing(true)
            bmp.setShouldAntialias(true)
            bmp.setAllowsFontSubpixelPositioning(true)
            bmp.setShouldSubpixelPositionFonts(true)
            bmp.setAllowsFontSubpixelQuantization(false)
            bmp.setShouldSubpixelQuantizeFonts(false)
            bmp.textMatrix = .identity
            bmp.textPosition = CGPoint(x: padX, y: botExt)
            CTLineDraw(ctLine, bmp)

            if let cgImg = bmp.makeImage() {
                segments[i].sprite = GlyphSprite(
                    image: cgImg,
                    padX: padX,
                    bottomExtent: botExt,
                    width: imgW,
                    height: imgH
                )
            }
        }
    }

    private func releaseGlyphSprites() {
        hasCachedSprites = false
        for i in segments.indices {
            segments[i].sprite = nil
        }
    }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), !staticLines.isEmpty else { return }

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.interpolationQuality = .high
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setAllowsFontSubpixelPositioning(true)
        ctx.setShouldSubpixelPositionFonts(true)
        ctx.setAllowsFontSubpixelQuantization(false)
        ctx.setShouldSubpixelQuantizeFonts(false)
        if drawBleedInset != 0 {
            ctx.translateBy(x: drawBleedInset, y: drawBleedInset)
        }

        if isLineSyncedOnly || (!isActive && lineActivationBlend <= 0.01) {
            let alpha = baseAlpha + (activeAlpha - baseAlpha) * lineActivationBlend
            drawWholeLines(in: ctx, alpha: alpha)
            ctx.restoreGState()
            return
        }

        // Native iOS Apple Music glyph-only feathered sweep + whole-word 2s spring rise +
        // coupled critically-damped sustained-word wave with symmetric horizontal breathing & soft bloom.
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        ensureGlyphSprites(colorSpace: colorSpace)
        let opticalCenterOffsetY = font.capHeight * 0.45
        let baseBloomRadius = font.pointSize * 0.30
        let innerBloomRadius = font.pointSize * 0.11

        for seg in segments {
            let motion = AppleMusicWordWaveMotion.sample(
                mode: seg.motionMode,
                charIndex: seg.charIndexInWord,
                charCount: seg.wordCharCount,
                wordStartMs: seg.wordStartMs,
                wordEndMs: seg.wordEndMs,
                currentMs: currentMs,
                fontSize: Double(font.pointSize),
                lineActivationBlend: Double(lineActivationBlend)
            )
            let offsetX = CGFloat(motion.offsetX)
            let liftY = CGFloat(motion.liftY)
            let glyphScale = CGFloat(motion.scale)
            let glow = CGFloat(motion.glowIntensity)
            let drawX = seg.originX + offsetX
            let drawBaselineY = seg.baselineY + liftY

            let featherPx: CGFloat
            if seg.isCJK {
                featherPx = max(8, font.pointSize * 0.32)
            } else {
                let extraEm = min(1.0, max(0.0, CGFloat(seg.wordCharCount - 6) / 10.0)) * 0.45
                featherPx = max(14, font.pointSize * (0.75 + extraEm))
            }

            let sweepProgress = syllableProgress(startMs: seg.sweepStartMs, endMs: seg.sweepEndMs, currentMs: currentMs)
            let sweepSpan = seg.sweepWidth + featherPx
            let sweepPos = CGFloat(sweepProgress) * sweepSpan - featherPx * 0.5
            let baseGradStartX: CGFloat = seg.isRTL
                ? (seg.sweepMinX + seg.sweepWidth - (sweepPos - featherPx * 0.5))
                : (seg.sweepMinX + sweepPos - featherPx * 0.5)
            let baseGradEndX: CGFloat = seg.isRTL
                ? (seg.sweepMinX + seg.sweepWidth - (sweepPos + featherPx * 0.5))
                : (seg.sweepMinX + sweepPos + featherPx * 0.5)

            if seg.containsEmoji {
                let progress = syllableProgress(startMs: seg.startMs, endMs: seg.endMs, currentMs: currentMs)
                let alpha = baseAlpha + (activeAlpha - baseAlpha) * CGFloat(progress)
                drawSegmentGlyph(seg, atX: drawX, baselineY: drawBaselineY, opticalCenterOffsetY: opticalCenterOffsetY, scale: glyphScale, alpha: alpha, in: ctx)
                continue
            }

            // Fast path: character/word is completely ahead of the feathered sweep edge.
            let isUnlit: Bool = seg.isRTL
                ? (seg.originX + seg.width <= baseGradEndX - 0.5)
                : (seg.originX >= baseGradEndX + 0.5)
            if sweepProgress <= 0.0005 || isUnlit {
                drawSegmentGlyph(seg, atX: drawX, baselineY: drawBaselineY, opticalCenterOffsetY: opticalCenterOffsetY, scale: glyphScale, alpha: baseAlpha, in: ctx)
                continue
            }

            // Fast path: character/word is completely behind the feathered sweep edge (fully illuminated).
            let isFullyLit: Bool = seg.isRTL
                ? (seg.originX >= baseGradStartX + 0.5)
                : (seg.originX + seg.width <= baseGradStartX - 0.5)
            if sweepProgress >= 0.9995 || isFullyLit {
                let litAlpha = baseAlpha + (activeAlpha - baseAlpha) * lineActivationBlend
                if glow > 0.012 {
                    // Restrained native 0.30em soft white bloom (capped at <= 0.40 alpha).
                    ctx.saveGState()
                    ctx.setShadow(
                        offset: .zero,
                        blur: baseBloomRadius,
                        color: UIColor.white.withAlphaComponent(glow).cgColor
                    )
                    drawSegmentGlyph(seg, atX: drawX, baselineY: drawBaselineY, opticalCenterOffsetY: opticalCenterOffsetY, scale: glyphScale, alpha: litAlpha, in: ctx)
                    ctx.restoreGState()

                    // Crisp foreground glyph with a very subtle tight velvet inner rim.
                    ctx.saveGState()
                    ctx.setShadow(
                        offset: .zero,
                        blur: innerBloomRadius,
                        color: UIColor.white.withAlphaComponent(glow * 0.40).cgColor
                    )
                    drawSegmentGlyph(seg, atX: drawX, baselineY: drawBaselineY, opticalCenterOffsetY: opticalCenterOffsetY, scale: glyphScale, alpha: litAlpha, in: ctx)
                    ctx.restoreGState()
                } else {
                    drawSegmentGlyph(seg, atX: drawX, baselineY: drawBaselineY, opticalCenterOffsetY: opticalCenterOffsetY, scale: glyphScale, alpha: litAlpha, in: ctx)
                }
                continue
            }

            // Active gradient frontier: shift gradient endpoints with offsetX so wipe ink stays locked to glyph.
            let gradStartX = baseGradStartX + offsetX
            let gradEndX = baseGradEndX + offsetX

            if let sprite = seg.sprite {
                // Zero-jitter supersampled mask path: clip gradient directly against fixed bitmap silhouette.
                if glow > 0.012 {
                    let pad = max(12.0, seg.width * 0.20)
                    let layerRect = CGRect(
                        x: drawX - pad,
                        y: drawBaselineY - font.ascender - 12,
                        width: seg.width + pad * 2,
                        height: font.lineHeight + 24
                    )
                    ctx.saveGState()
                    ctx.setShadow(
                        offset: .zero,
                        blur: baseBloomRadius,
                        color: UIColor.white.withAlphaComponent(glow).cgColor
                    )
                    ctx.beginTransparencyLayer(in: layerRect, auxiliaryInfo: nil)
                    drawMaskedSpriteGradient(
                        sprite,
                        segWidth: seg.width,
                        drawX: drawX,
                        drawBaselineY: drawBaselineY,
                        opticalCenterOffsetY: opticalCenterOffsetY,
                        scale: glyphScale,
                        gradStartX: gradStartX,
                        gradEndX: gradEndX,
                        startColor: UIColor.white.withAlphaComponent(activeAlpha).cgColor,
                        endColor: UIColor.white.withAlphaComponent(0.0).cgColor,
                        colorSpace: colorSpace,
                        in: ctx
                    )
                    ctx.endTransparencyLayer()
                    ctx.restoreGState()
                }

                drawMaskedSpriteGradient(
                    sprite,
                    segWidth: seg.width,
                    drawX: drawX,
                    drawBaselineY: drawBaselineY,
                    opticalCenterOffsetY: opticalCenterOffsetY,
                    scale: glyphScale,
                    gradStartX: gradStartX,
                    gradEndX: gradEndX,
                    startColor: UIColor.white.withAlphaComponent(activeAlpha).cgColor,
                    endColor: UIColor.white.withAlphaComponent(baseAlpha).cgColor,
                    colorSpace: colorSpace,
                    in: ctx
                )
            } else {
                let pad = max(10.0, seg.width * 0.18)
                let layerRect = CGRect(
                    x: drawX - pad,
                    y: drawBaselineY - font.ascender - 10,
                    width: seg.width + pad * 2,
                    height: font.lineHeight + 20
                )
                ctx.saveGState()
                ctx.beginTransparencyLayer(in: layerRect, auxiliaryInfo: nil)
                drawGlyph(seg.ctLine, atX: drawX, width: seg.width, baselineY: drawBaselineY, opticalCenterOffsetY: opticalCenterOffsetY, scale: glyphScale, alpha: 1.0, in: ctx)
                ctx.setBlendMode(.sourceIn)
                let litColor = UIColor.white.withAlphaComponent(activeAlpha).cgColor
                let dimColor = UIColor.white.withAlphaComponent(baseAlpha).cgColor
                if let gradient = CGGradient(colorsSpace: colorSpace, colors: [litColor, dimColor] as CFArray, locations: [0.0, 1.0]) {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: gradStartX, y: drawBaselineY),
                        end: CGPoint(x: gradEndX, y: drawBaselineY),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                    )
                }
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            }
        }

        ctx.restoreGState()
    }

    private func drawSegmentGlyph(
        _ seg: SyllableSegment,
        atX drawX: CGFloat,
        baselineY drawBaselineY: CGFloat,
        opticalCenterOffsetY: CGFloat,
        scale: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        if let sprite = seg.sprite {
            ctx.saveGState()
            if abs(scale - 1.0) > 0.0005 {
                let cx = drawX + seg.width * 0.5
                let cy = drawBaselineY - opticalCenterOffsetY
                ctx.translateBy(x: cx, y: cy)
                ctx.scaleBy(x: scale, y: scale)
                ctx.translateBy(x: -cx, y: -cy)
            }
            ctx.translateBy(x: drawX - sprite.padX, y: drawBaselineY + sprite.bottomExtent)
            ctx.scaleBy(x: 1.0, y: -1.0)
            ctx.setAlpha(alpha)
            ctx.draw(sprite.image, in: CGRect(x: 0, y: 0, width: sprite.width, height: sprite.height))
            ctx.restoreGState()
        } else {
            drawGlyph(seg.ctLine, atX: drawX, width: seg.width, baselineY: drawBaselineY, opticalCenterOffsetY: opticalCenterOffsetY, scale: scale, alpha: alpha, in: ctx)
        }
    }

    private func drawMaskedSpriteGradient(
        _ sprite: GlyphSprite,
        segWidth: CGFloat,
        drawX: CGFloat,
        drawBaselineY: CGFloat,
        opticalCenterOffsetY: CGFloat,
        scale: CGFloat,
        gradStartX: CGFloat,
        gradEndX: CGFloat,
        startColor: CGColor,
        endColor: CGColor,
        colorSpace: CGColorSpace,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        if abs(scale - 1.0) > 0.0005 {
            let cx = drawX + segWidth * 0.5
            let cy = drawBaselineY - opticalCenterOffsetY
            ctx.translateBy(x: cx, y: cy)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -cx, y: -cy)
        }
        let originX = drawX - sprite.padX
        ctx.translateBy(x: originX, y: drawBaselineY + sprite.bottomExtent)
        ctx.scaleBy(x: 1.0, y: -1.0)
        let localRect = CGRect(x: 0, y: 0, width: sprite.width, height: sprite.height)
        ctx.clip(to: localRect, mask: sprite.image)
        if let gradient = CGGradient(colorsSpace: colorSpace, colors: [startColor, endColor] as CFArray, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                gradient,
                start: CGPoint(x: gradStartX - originX, y: 0),
                end: CGPoint(x: gradEndX - originX, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        ctx.restoreGState()
    }

    private func drawWholeLines(in ctx: CGContext, alpha: CGFloat) {
        for item in staticLines {
            drawSingleLine(item.ctLine, atX: item.originX, baselineY: item.baselineY, alpha: alpha, in: ctx)
        }
    }

    private func drawSingleLine(_ line: CTLine, atX x: CGFloat, baselineY: CGFloat, alpha: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: baselineY)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.textPosition = .zero
        ctx.setAlpha(alpha)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private func drawGlyph(
        _ line: CTLine,
        atX x: CGFloat,
        width: CGFloat,
        baselineY: CGFloat,
        opticalCenterOffsetY: CGFloat,
        scale: CGFloat,
        alpha: CGFloat,
        in ctx: CGContext
    ) {
        ctx.saveGState()
        if abs(scale - 1.0) > 0.001 {
            let cx = x + width * 0.5
            let cy = baselineY - opticalCenterOffsetY
            ctx.translateBy(x: cx, y: cy)
            ctx.scaleBy(x: scale, y: scale)
            ctx.translateBy(x: -cx, y: -cy)
        }
        ctx.translateBy(x: x, y: baselineY)
        ctx.scaleBy(x: 1.0, y: -1.0)
        ctx.textPosition = .zero
        ctx.setAlpha(alpha)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private func syllableProgress(startMs: Int, endMs: Int, currentMs: Double) -> Double {
        let startD = Double(startMs)
        if currentMs <= startD { return 0 }
        let span = Double(endMs - startMs)
        if span <= 0 { return currentMs >= startD ? 1 : 0 }
        return min(1.0, max(0.0, (currentMs - startD) / span))
    }

    /// Complex shaping scripts (Arabic, Devanagari, Thai, Indic) depend on cross-character ligatures
    /// and must remain grouped per syllable rather than split into isolated grapheme CTFrames.
    private static func containsComplexShapingScript(_ string: String) -> Bool {
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x0600...0x06FF, 0x0750...0x077F, 0x08A0...0x08FF, 0xFB50...0xFDFF, 0xFE70...0xFEFF, // Arabic
                 0x0900...0x0DFF, // Indic (Devanagari, Bengali, Tamil, etc.)
                 0x0E00...0x0E7F, // Thai
                 0x1780...0x17FF: // Khmer
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func expandMultiCharCJKSyllables(_ source: [KaraokeSyllableDto]) -> [KaraokeSyllableDto] {
        var expanded: [KaraokeSyllableDto] = []
        expanded.reserveCapacity(source.count * 2)

        for syl in source {
            let chars = Array(syl.text)
            guard chars.count > 1, containsCJKScript(syl.text) else {
                expanded.append(syl)
                continue
            }
            // Split multi-character CJK tokens into individual characters with proportional timing.
            let totalMs = max(0, syl.endMs - syl.startMs)
            for (idx, ch) in chars.enumerated() {
                let sMs = syl.startMs + (totalMs * idx) / chars.count
                let eMs = syl.startMs + (totalMs * (idx + 1)) / chars.count
                let isLast = (idx == chars.count - 1)
                expanded.append(KaraokeSyllableDto(
                    text: String(ch),
                    startMs: sMs,
                    endMs: max(sMs, eMs),
                    isPartOfWord: isLast ? syl.isPartOfWord : true,
                    transliteration: nil
                ))
            }
        }
        return expanded
    }

    private static func containsCJKScript(_ string: String) -> Bool {
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x3040...0x30FF, 0x31F0...0x31FF,
                 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF,
                 0xAC00...0xD7AF, 0x1100...0x11FF, 0x3130...0x318F:
                return true
            default:
                continue
            }
        }
        return false
    }

    private static func hasEmojiScalar(_ string: String) -> Bool {
        for scalar in string.unicodeScalars {
            if scalar.properties.isEmojiPresentation || (scalar.value >= 0x1F300 && scalar.value <= 0x1FAFF) {
                return true
            }
        }
        return false
    }
}

/// Complete lyric row hosting the sharp vocal canvas, a public-API transparent CIGaussianBlur
/// crossfade layer (zero opaque black boxes on iOS 26), collapsible background harmonies,
/// optional pronunciation (transliteration) and future translation subtitle lines.
final class AppleMusicLyricsRowView: UIView {
    private let sharpContainer = UIView()
    private let softBlurImageView = UIImageView()
    private let deepBlurImageView = UIImageView()

    let leadCanvas = AppleMusicSyllableCanvasView()
    private struct BackgroundVocalSlot {
        let vocal: KaraokeBackgroundVocalDto
        let clipView: UIView
        let canvas: AppleMusicSyllableCanvasView
        var height: CGFloat
        var currentExpand: CGFloat
    }
    private var backgroundCanvases: [BackgroundVocalSlot] = []
    private let transliterationLabel = UILabel()
    private let translationLabel = UILabel()

    private(set) var lineDto: KaraokeLineDto?
    private(set) var computedHeight: CGFloat = 44
    private var showPronunciation = true
    private var trackSupportsPronunciation = false
    private var alignmentOverride: KaraokeTextAlignment = .leading
    private var trackIsRTL = false
    private var isStaticMode = false
    private var currentFontSize: CGFloat = 28
    private var lastResolvedTextAlignment: NSTextAlignment = .left
    private var displayedTranslation: String?
    private var lastLeadTextRect: CGRect = .zero
    private var lastBlurContentRect: CGRect = .zero

    private var activationBlend: CGFloat = 0
    private var pressScale: CGFloat = 1.0
    private var pressScaleVelocity: CGFloat = 0
    private let blurGenerationLock = NSLock()
    private var blurGeneration: UInt64 = 0
    private var hasRequestedBlurImage = false
    private var blurMultiplier: CGFloat = 1.5

    private var blurScaleFactor: CGFloat { max(0.0, blurMultiplier / 1.5) }
    private var softBlurRadius: CGFloat { max(0.8, 1.55 * blurScaleFactor) }
    private var deepBlurRadius: CGFloat { max(1.6, 4.75 * blurScaleFactor) }
    private var blurPadding: CGFloat { max(16, ceil(deepBlurRadius * 3.0) + 4) }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        sharpContainer.backgroundColor = .clear
        sharpContainer.isOpaque = false
        addSubview(sharpContainer)

        for blurView in [softBlurImageView, deepBlurImageView] {
            blurView.backgroundColor = .clear
            blurView.isOpaque = false
            blurView.contentMode = .scaleToFill
            blurView.isUserInteractionEnabled = false
            blurView.alpha = 0
            blurView.isHidden = true
            addSubview(blurView)
        }

        sharpContainer.addSubview(leadCanvas)

        transliterationLabel.numberOfLines = 0
        transliterationLabel.textColor = UIColor.white.withAlphaComponent(0.72)
        transliterationLabel.font = .systemFont(ofSize: 15, weight: .medium)
        sharpContainer.addSubview(transliterationLabel)

        translationLabel.numberOfLines = 0
        translationLabel.textColor = UIColor.white.withAlphaComponent(0.80)
        translationLabel.font = .systemFont(ofSize: 17, weight: .semibold)
        sharpContainer.addSubview(translationLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        line: KaraokeLineDto,
        fontSize: CGFloat,
        alignmentOverride: KaraokeTextAlignment,
        trackIsRTL: Bool,
        trackSupportsPronunciation: Bool,
        showPronunciation: Bool,
        blurMultiplier: Double,
        isStaticMode: Bool = false,
        translationText: String? = nil,
        containerWidth: CGFloat,
        horizontalInset: CGFloat
    ) {
        self.lineDto = line
        self.alignmentOverride = alignmentOverride
        self.trackIsRTL = trackIsRTL
        self.trackSupportsPronunciation = trackSupportsPronunciation
        self.showPronunciation = showPronunciation
        self.isStaticMode = isStaticMode
        self.blurMultiplier = CGFloat(max(0.0, blurMultiplier))
        self.currentFontSize = fontSize

        bumpBlurGeneration()
        hasRequestedBlurImage = false
        softBlurImageView.image = nil
        softBlurImageView.isHidden = true
        softBlurImageView.alpha = 0
        deepBlurImageView.image = nil
        deepBlurImageView.isHidden = true
        deepBlurImageView.alpha = 0

        let lineIsRTL = (line.strongDirection == .rightToLeft) || (line.strongDirection == nil && trackIsRTL)
        let resolvedAlign = effectiveTextAlignment(for: line, lineIsRTL: lineIsRTL)
        self.lastResolvedTextAlignment = resolvedAlign

        leadCanvas.drawBleedInset = 16
        leadCanvas.configure(
            syllables: line.syllables,
            isLineSyncedOnly: isStaticMode ? true : line.isLineSyncedOnly,
            font: .systemFont(ofSize: fontSize, weight: .bold),
            textAlignment: resolvedAlign,
            isRTL: lineIsRTL,
            baseAlpha: isStaticMode ? 0.90 : 0.46,
            activeAlpha: isStaticMode ? 0.90 : 1.0
        )

        for item in backgroundCanvases {
            item.clipView.removeFromSuperview()
        }
        backgroundCanvases.removeAll()
        let bgFontSize = max(16, round(fontSize * 0.66))
        for bg in line.backgroundVocals {
            let wrappedSyllables = Self.ensureParentheses(bg.syllables)
            let clipView = UIView()
            clipView.backgroundColor = .clear
            clipView.clipsToBounds = true
            clipView.isHidden = true

            let canvas = AppleMusicSyllableCanvasView()
            canvas.configure(
                syllables: wrappedSyllables,
                isLineSyncedOnly: bg.isLineSyncedOnly,
                isBackgroundVocal: true,
                font: .systemFont(ofSize: bgFontSize, weight: .semibold),
                textAlignment: resolvedAlign,
                isRTL: lineIsRTL,
                baseAlpha: 0.36,
                activeAlpha: 0.92
            )
            clipView.addSubview(canvas)
            sharpContainer.addSubview(clipView)
            backgroundCanvases.append(BackgroundVocalSlot(
                vocal: bg,
                clipView: clipView,
                canvas: canvas,
                height: 0,
                currentExpand: 0
            ))
        }

        transliterationLabel.text = nil
        transliterationLabel.isHidden = true
        applyTranslationText(translationText)

        recalculateLayout(containerWidth: containerWidth, horizontalInset: horizontalInset)
    }

    @discardableResult
    func updateTranslation(_ text: String?, containerWidth: CGFloat, horizontalInset: CGFloat) -> Bool {
        let cleaned = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = (cleaned?.isEmpty == false) ? cleaned : nil
        guard normalized != displayedTranslation else { return false }

        applyTranslationText(normalized)
        bumpBlurGeneration()
        hasRequestedBlurImage = false
        softBlurImageView.image = nil
        softBlurImageView.isHidden = true
        softBlurImageView.alpha = 0
        deepBlurImageView.image = nil
        deepBlurImageView.isHidden = true
        deepBlurImageView.alpha = 0
        recalculateLayout(containerWidth: containerWidth, horizontalInset: horizontalInset)
        return true
    }

    private func applyTranslationText(_ text: String?) {
        let cleaned = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalText = (cleaned?.isEmpty == false) ? cleaned : nil
        displayedTranslation = finalText
        if let finalText {
            translationLabel.text = finalText
            translationLabel.textAlignment = lastResolvedTextAlignment
            let transSize = max(15, round(currentFontSize * 0.54))
            translationLabel.font = .systemFont(ofSize: transSize, weight: .semibold)
            translationLabel.textColor = UIColor.white.withAlphaComponent(isStaticMode ? 0.72 : 0.88)
            translationLabel.isHidden = false
        } else {
            translationLabel.text = nil
            translationLabel.isHidden = true
        }
    }

    @discardableResult
    func recalculateLayout(containerWidth: CGFloat, horizontalInset: CGFloat) -> CGFloat {
        guard let line = lineDto else { return 0 }
        let usableWidth = max(60, containerWidth - horizontalInset * 2)
        let isOpposite = line.isOppositeAligned
        let rowWidth = isOpposite ? usableWidth * 0.82 : usableWidth
        let originX: CGFloat = {
            if isOpposite {
                return trackIsRTL ? horizontalInset : (containerWidth - horizontalInset - rowWidth)
            }
            if alignmentOverride == .trailing {
                return containerWidth - horizontalInset - rowWidth
            }
            return horizontalInset
        }()

        var y: CGFloat = 0
        let leadSize = leadCanvas.layoutText(forWidth: rowWidth)
        let leadTextRect = CGRect(x: originX, y: y, width: rowWidth, height: leadSize.height)
        lastLeadTextRect = leadTextRect
        let bleed = leadCanvas.drawBleedInset
        leadCanvas.frame = leadTextRect.insetBy(dx: -bleed, dy: -bleed)
        y += leadSize.height

        if !transliterationLabel.isHidden {
            y += 3
            let fit = transliterationLabel.sizeThatFits(CGSize(width: rowWidth, height: 500))
            transliterationLabel.frame = CGRect(x: originX, y: y, width: rowWidth, height: ceil(fit.height))
            y += ceil(fit.height)
        }

        if !translationLabel.isHidden {
            y += 6
            let fit = translationLabel.sizeThatFits(CGSize(width: rowWidth, height: 500))
            translationLabel.frame = CGRect(x: originX, y: y, width: rowWidth, height: ceil(fit.height))
            y += ceil(fit.height)
        }

        let combinedBlurRect = translationLabel.isHidden
            ? leadTextRect
            : leadTextRect.union(translationLabel.frame)
        lastBlurContentRect = combinedBlurRect
        let blurFrame = combinedBlurRect.insetBy(dx: -blurPadding, dy: -blurPadding)
        softBlurImageView.frame = blurFrame
        deepBlurImageView.frame = blurFrame

        for idx in backgroundCanvases.indices {
            let bgSize = backgroundCanvases[idx].canvas.layoutText(forWidth: rowWidth)
            backgroundCanvases[idx].height = bgSize.height
            let expand = backgroundCanvases[idx].currentExpand
            let shownH = bgSize.height * expand
            if shownH > 0.5 {
                y += 6 * expand
            }
            // Clip strictly to `shownH` so expanding/collapsing harmony text can never bleed into adjacent rows.
            backgroundCanvases[idx].clipView.frame = CGRect(x: originX, y: y, width: rowWidth, height: shownH)
            backgroundCanvases[idx].clipView.isHidden = expand < 0.02
            let slideOffset = -4.0 * (1.0 - expand)
            backgroundCanvases[idx].canvas.frame = CGRect(x: 0, y: slideOffset, width: rowWidth, height: bgSize.height)
            backgroundCanvases[idx].canvas.alpha = expand
            y += shownH
        }

        computedHeight = max(24, ceil(y))
        sharpContainer.frame = CGRect(x: 0, y: 0, width: containerWidth, height: computedHeight)
        return computedHeight
    }

    /// Advances background harmony expansion/collapse independently before the canvas steps
    /// row springs so height deltas propagate rigidly in the very same frame without overlap.
    @discardableResult
    func stepBackgroundExpansion(
        currentMs: Int,
        isActive: Bool,
        isFocus: Bool,
        dt: Double,
        containerWidth: CGFloat,
        horizontalInset: CGFloat
    ) -> Bool {
        guard !isStaticMode, !backgroundCanvases.isEmpty else { return false }

        var heightChanged = false
        for idx in backgroundCanvases.indices {
            let bg = backgroundCanvases[idx].vocal
            let inWindow = currentMs >= (bg.startMs - 450) && currentMs <= (bg.endMs + 280)
            let targetExpand: CGFloat = (inWindow || isActive || isFocus) ? 1.0 : 0.0
            let prev = backgroundCanvases[idx].currentExpand
            let rate = targetExpand > prev ? 9.5 : 8.0
            let next = prev + (targetExpand - prev) * CGFloat(min(1.0, dt * rate))
            let snapped = abs(targetExpand - next) < 0.008 ? targetExpand : next
            if abs(snapped - prev) > 0.002 {
                backgroundCanvases[idx].currentExpand = snapped
                heightChanged = true
            }
        }

        if heightChanged {
            recalculateLayout(containerWidth: containerWidth, horizontalInset: horizontalInset)
        }
        return heightChanged
    }

    @discardableResult
    func updateFrame(
        currentMs: Double,
        isActive: Bool,
        isFocus: Bool,
        isPast: Bool,
        blurRadius: CGFloat,
        dt: Double,
        containerWidth: CGFloat,
        horizontalInset: CGFloat
    ) -> Bool {
        if isStaticMode {
            activationBlend = 0
            leadCanvas.update(currentMs: 0, isActive: false, activationBlend: 0)
            softBlurImageView.isHidden = true
            softBlurImageView.alpha = 0
            deepBlurImageView.isHidden = true
            deepBlurImageView.alpha = 0
            leadCanvas.alpha = 1.0
            if !translationLabel.isHidden {
                translationLabel.alpha = 0.74
            }
            if transform != .identity {
                transform = .identity
            }
            return false
        }

        let targetBlend: CGFloat = isActive ? 1.0 : 0.0
        let blendRate = CGFloat(min(1.0, dt * (isActive ? 10.0 : 5.5)))
        activationBlend += (targetBlend - activationBlend) * blendRate
        if abs(targetBlend - activationBlend) < 0.005 {
            activationBlend = targetBlend
        }

        leadCanvas.update(currentMs: currentMs, isActive: isActive, activationBlend: activationBlend)

        let subtitleAlpha = (isPast ? 0.22 : 0.30) + 0.50 * activationBlend
        if !transliterationLabel.isHidden {
            transliterationLabel.alpha = subtitleAlpha
        }
        let baseTranslationAlpha = (isPast ? 0.28 : 0.42) + 0.48 * activationBlend
        if !translationLabel.isHidden {
            translationLabel.alpha = baseTranslationAlpha
        }

        for idx in backgroundCanvases.indices {
            let bg = backgroundCanvases[idx].vocal
            let bgActive = currentMs >= Double(bg.startMs) && currentMs <= Double(bg.endMs + 220)
            backgroundCanvases[idx].canvas.update(
                currentMs: currentMs,
                isActive: bgActive,
                activationBlend: bgActive ? 1.0 : 0.0
            )
        }

        // Active vocal line stays 100% crisp; pre-focused incoming line smoothly dissolves blur via `blurRadius`.
        let effectiveBlur: CGFloat = (isActive || activationBlend > 0.5) ? 0 : max(0, blurRadius)
        if effectiveBlur > 0.12 {
            requestBlurredImagesIfNeeded()
        }

        // Soften background harmony alpha in sync when its parent line moves out of focus.
        if !backgroundCanvases.isEmpty {
            let blurDim: CGFloat = effectiveBlur > 0.08
                ? max(0.28, 1.0 - min(1.0, effectiveBlur / max(0.8, softBlurRadius)) * 0.65)
                : 1.0
            for idx in backgroundCanvases.indices {
                backgroundCanvases[idx].canvas.alpha = backgroundCanvases[idx].currentExpand * blurDim
            }
        }

        let inactiveOpacity: CGFloat = isPast ? 0.30 : 0.44
        if effectiveBlur > 0.08, softBlurImageView.image != nil, deepBlurImageView.image != nil {
            if effectiveBlur <= softBlurRadius {
                let t = effectiveBlur / softBlurRadius
                let sharpFade = max(0, 1.0 - t)
                softBlurImageView.isHidden = false
                deepBlurImageView.isHidden = true
                deepBlurImageView.alpha = 0
                softBlurImageView.alpha = inactiveOpacity * t
                leadCanvas.alpha = sharpFade * (isPast ? 0.72 : 1.0)
                if !translationLabel.isHidden {
                    translationLabel.alpha = baseTranslationAlpha * sharpFade
                }
            } else {
                let t = min(1.0, (effectiveBlur - softBlurRadius) / max(0.1, deepBlurRadius - softBlurRadius))
                // Distant lines fade slightly softer as blur deepens, matching Apple Music's optical falloff.
                let depthDim = inactiveOpacity * (1.0 - 0.24 * t)
                softBlurImageView.isHidden = t >= 0.98
                deepBlurImageView.isHidden = false
                softBlurImageView.alpha = depthDim * (1.0 - t)
                deepBlurImageView.alpha = depthDim * t
                leadCanvas.alpha = 0
                if !translationLabel.isHidden {
                    translationLabel.alpha = 0
                }
            }
        } else {
            softBlurImageView.isHidden = true
            softBlurImageView.alpha = 0
            deepBlurImageView.isHidden = true
            deepBlurImageView.alpha = 0
            leadCanvas.alpha = (isActive || isFocus) ? 1.0 : (isPast ? 0.72 : 1.0)
            if !translationLabel.isHidden {
                translationLabel.alpha = baseTranslationAlpha
            }
        }

        // Match native iOS Apple Music (`--lyric-line-rest-scale: 1`): keep row rest scale steady at 1.0
        // so incoming lines never snap horizontally to the right when focus arrives; only tap feedback scales.
        if abs(pressScale - 1.0) > 0.0005 || abs(pressScaleVelocity) > 0.0005 {
            let clampedDt = CGFloat(min(0.05, max(0.001, dt)))
            let stiffness: CGFloat = 320.0
            let damping: CGFloat = 24.0
            let accel = -stiffness * (pressScale - 1.0) - damping * pressScaleVelocity
            pressScaleVelocity += accel * clampedDt
            pressScale += pressScaleVelocity * clampedDt
            if abs(pressScale - 1.0) < 0.0005 && abs(pressScaleVelocity) < 0.005 {
                pressScale = 1.0
                pressScaleVelocity = 0
            }
        }
        let anchorX: CGFloat = {
            if let line = lineDto, line.isOppositeAligned {
                return trackIsRTL ? 0.0 : 1.0
            }
            switch alignmentOverride {
            case .leading: return trackIsRTL ? 1.0 : 0.0
            case .center: return 0.5
            case .trailing: return trackIsRTL ? 0.0 : 1.0
            }
        }()
        if layer.anchorPoint.x != anchorX || layer.anchorPoint.y != 0.5 {
            let oldCenter = center
            let oldAnchor = layer.anchorPoint
            layer.anchorPoint = CGPoint(x: anchorX, y: 0.5)
            center = CGPoint(
                x: oldCenter.x + (anchorX - oldAnchor.x) * bounds.width,
                y: oldCenter.y + (0.5 - oldAnchor.y) * bounds.height
            )
        }
        let targetTransform = abs(pressScale - 1.0) > 0.0005
            ? CGAffineTransform(scaleX: pressScale, y: pressScale)
            : .identity
        if transform != targetTransform {
            transform = targetTransform
        }

        return false
    }

    func pulseTapFeedback() {
        pressScale = 0.96
        pressScaleVelocity = 0.35
    }

    func releaseBlurImagesIfOffscreen() {
        guard hasRequestedBlurImage || softBlurImageView.image != nil || deepBlurImageView.image != nil else {
            return
        }
        bumpBlurGeneration()
        hasRequestedBlurImage = false
        softBlurImageView.image = nil
        deepBlurImageView.image = nil
        softBlurImageView.isHidden = true
        deepBlurImageView.isHidden = true
        softBlurImageView.alpha = 0
        deepBlurImageView.alpha = 0
    }

    private func bumpBlurGeneration() {
        blurGenerationLock.lock()
        blurGeneration &+= 1
        blurGenerationLock.unlock()
    }

    private func currentBlurGeneration() -> UInt64 {
        blurGenerationLock.lock()
        let gen = blurGeneration
        blurGenerationLock.unlock()
        return gen
    }

    private func requestBlurredImagesIfNeeded() {
        guard !hasRequestedBlurImage else { return }
        guard AppleMusicRowBlurCache.shared.canSubmitGPUWork() else { return }
        let leadSize = lastLeadTextRect.size
        let combinedSize = lastBlurContentRect.size
        guard leadSize.width > 10, leadSize.height > 10, combinedSize.width > 10, combinedSize.height > 10 else { return }
        hasRequestedBlurImage = true
        let gen = currentBlurGeneration()
        guard let leadSnapshot = leadCanvas.renderTransparentSnapshot(size: leadSize) else {
            hasRequestedBlurImage = false
            return
        }

        let snapshot: UIImage
        if !translationLabel.isHidden, let transText = displayedTranslation, !transText.isEmpty {
            let format = UIGraphicsImageRendererFormat()
            format.opaque = false
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: combinedSize, format: format)
            let leadRectInCombined = lastLeadTextRect.offsetBy(
                dx: -lastBlurContentRect.minX,
                dy: -lastBlurContentRect.minY
            )
            let transRectInCombined = translationLabel.frame.offsetBy(
                dx: -lastBlurContentRect.minX,
                dy: -lastBlurContentRect.minY
            )
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = lastResolvedTextAlignment
            paragraph.lineBreakMode = .byWordWrapping
            let transAttrs: [NSAttributedString.Key: Any] = [
                .font: translationLabel.font ?? UIFont.systemFont(ofSize: 17, weight: .semibold),
                .foregroundColor: UIColor.white.withAlphaComponent(0.76),
                .paragraphStyle: paragraph,
            ]
            snapshot = renderer.image { _ in
                leadSnapshot.draw(in: leadRectInCombined)
                (transText as NSString).draw(
                    with: transRectInCombined,
                    options: [.usesLineFragmentOrigin, .usesFontLeading],
                    attributes: transAttrs,
                    context: nil
                )
            }
        } else {
            snapshot = leadSnapshot
        }

        AppleMusicRowBlurCache.shared.renderDualBlurImages(
            from: snapshot,
            softRadius: softBlurRadius,
            deepRadius: deepBlurRadius,
            padding: blurPadding,
            shouldContinue: { [weak self] in
                guard let self else { return false }
                return self.currentBlurGeneration() == gen
            }
        ) { [weak self] soft, deep in
            guard let self, self.currentBlurGeneration() == gen else { return }
            if let soft, let deep {
                self.softBlurImageView.image = soft
                self.deepBlurImageView.image = deep
            } else {
                // Allow retry once the app returns to the foreground.
                self.hasRequestedBlurImage = false
            }
        }
    }

    private func effectiveTextAlignment(for line: KaraokeLineDto, lineIsRTL: Bool) -> NSTextAlignment {
        if line.isOppositeAligned {
            return lineIsRTL ? .left : .right
        }
        switch alignmentOverride {
        case .leading: return lineIsRTL ? .right : .left
        case .center: return .center
        case .trailing: return lineIsRTL ? .left : .right
        }
    }

    private static func ensureParentheses(_ syllables: [KaraokeSyllableDto]) -> [KaraokeSyllableDto] {
        guard !syllables.isEmpty else { return syllables }
        let plain = syllables.plainText.trimmingCharacters(in: .whitespacesAndNewlines)
        if plain.hasPrefix("(") && plain.hasSuffix(")") {
            return syllables
        }
        var copy = syllables
        copy[0].text = "(" + copy[0].text
        copy[copy.count - 1].text += ")"
        return copy
    }
}
