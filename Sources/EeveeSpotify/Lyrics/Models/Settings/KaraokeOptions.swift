import Foundation

enum KaraokeTextAlignment: String, Codable, CaseIterable {
    case leading
    case center
    case trailing

    var displayName: String {
        "karaoke_alignment_\(rawValue)".localized
    }
}

enum KaraokeBackgroundStyle: String, Codable, CaseIterable {
    case fluidArtwork
    case darkGlass

    var displayName: String {
        "karaoke_bg_style_\(rawValue)".localized
    }
}

struct KaraokeOptions: Codable, Hashable {
    var textAlignment: KaraokeTextAlignment = .leading
    var enabled = true
    var blurIntensity: Double = 1.5
    var showPronunciation = true
    var showControls = true
    var backgroundStyle: KaraokeBackgroundStyle = .fluidArtwork
    var replaceNativeLyricsEntry = true
    var showTranslation = false

    init(
        textAlignment: KaraokeTextAlignment = .leading,
        enabled: Bool = true,
        blurIntensity: Double = 1.5,
        showPronunciation: Bool = true,
        showControls: Bool = true,
        backgroundStyle: KaraokeBackgroundStyle = .fluidArtwork,
        replaceNativeLyricsEntry: Bool = true,
        showTranslation: Bool = false
    ) {
        self.textAlignment = textAlignment
        self.enabled = enabled
        self.blurIntensity = blurIntensity
        self.showPronunciation = showPronunciation
        self.showControls = showControls
        self.backgroundStyle = backgroundStyle
        self.replaceNativeLyricsEntry = replaceNativeLyricsEntry
        self.showTranslation = showTranslation
    }

    private enum CodingKeys: String, CodingKey {
        case textAlignment
        case enabled
        case blurIntensity
        case showPronunciation
        case showControls
        case backgroundStyle
        case replaceNativeLyricsEntry
        case showTranslation
    }

    // Settings saved before new fields existed (or containing removed legacy keys such as
    // reversedDirection) keep decoding cleanly without errors.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        textAlignment = try container.decodeIfPresent(KaraokeTextAlignment.self, forKey: .textAlignment) ?? .leading
        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        blurIntensity = try container.decodeIfPresent(Double.self, forKey: .blurIntensity) ?? 1.5
        showPronunciation = try container.decodeIfPresent(Bool.self, forKey: .showPronunciation) ?? true
        showControls = try container.decodeIfPresent(Bool.self, forKey: .showControls) ?? true
        backgroundStyle = try container.decodeIfPresent(KaraokeBackgroundStyle.self, forKey: .backgroundStyle) ?? .fluidArtwork
        replaceNativeLyricsEntry = try container.decodeIfPresent(Bool.self, forKey: .replaceNativeLyricsEntry) ?? true
        showTranslation = try container.decodeIfPresent(Bool.self, forKey: .showTranslation) ?? false
    }
}
