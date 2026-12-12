import Darwin
import Foundation
import SwiftUI
import EeveeSpotifyC

class BundleHelper {
    private let bundleName = "EeveeSpotify"
    
    // Make properties optional to prevent init crash
    private var bundle: Bundle?
    private var enBundle: Bundle?
    
    static let shared = BundleHelper()

    static func tweakDirectoryPath() -> String? {
        var info = Dl_info()
        let sym = unsafeBitCast(BundleHelper.self as AnyObject, to: UnsafeRawPointer.self)
        guard dladdr(sym, &info) != 0, let fname = info.dli_fname else { return nil }
        let dylibPath = String(cString: fname)
        return (dylibPath as NSString).deletingLastPathComponent
    }
    
    private init() {
        // Try locating in main bundle first
        if let path = Bundle.main.path(forResource: bundleName, ofType: "bundle"),
           let b = Bundle(path: path) {
            self.bundle = b
            eeveeLog("[EeveeSpotify] Loaded bundle from main bundle: \(path)")
        }
        // Then try alongside EeveeSpotify.dylib (e.g. LiveContainer Tweaks folder)
        else if let dir = Self.tweakDirectoryPath(),
                let b = Bundle(path: (dir as NSString).appendingPathComponent("\(bundleName).bundle")) {
            self.bundle = b
            eeveeLog("[EeveeSpotify] Loaded bundle alongside dylib: \(b.bundlePath)")
        }
        // If not found, try locating in file system (jailbreak path)
        else {
            let jbPath = EeveeJBRootPath("/Library/Application Support/\(bundleName).bundle")
            if let b = Bundle(path: jbPath) {
                self.bundle = b
                eeveeLog("[EeveeSpotify] Loaded bundle from filesystem: \(jbPath)")
            } else {
                eeveeLog("[EeveeSpotify] ERROR: Could not find EeveeSpotify.bundle!")
                self.bundle = nil
            }
        }
        
        // Load English localization if available
        if let b = self.bundle, let enPath = b.path(forResource: "en", ofType: "lproj"),
           let enB = Bundle(path: enPath) {
            self.enBundle = enB
        } else {
            eeveeLog("[EeveeSpotify] WARNING: Could not load en.lproj from bundle")
            self.enBundle = nil
        }
    }
    
    func uiImage(_ name: String) -> UIImage? {
        guard let bundle = self.bundle else { return nil }
        
        if let path = bundle.path(forResource: name, ofType: "png") {
            return UIImage(contentsOfFile: path)
        }
        return nil
    }
    
    func localizedString(_ key: String) -> String {
        guard let bundle = self.bundle else { return key }

        let value = bundle.localizedString(forKey: key, value: "No translation", table: nil)
        
        if value != "No translation" {
            return value
        }

        // An IPA or hot-reload setup shipping an older strings bundle still gets localized text for new keys.
        if let adaptive = Self.localizedBuiltInString(for: key) {
            return adaptive
        }

        let fallback = enBundle?.localizedString(forKey: key, value: nil, table: nil) ?? key
        return fallback == key ? (Self.builtInStrings[key] ?? key) : fallback
    }

    private static func localizedBuiltInString(for key: String) -> String? {
        for raw in Locale.preferredLanguages {
            let lang = raw.lowercased()
            if lang.hasPrefix("zh-hant") || lang.hasPrefix("zh-tw") || lang.hasPrefix("zh-hk") || lang.hasPrefix("zh-mo") {
                return builtIn_zhHant[key]
            }
            if lang.hasPrefix("zh") {
                return builtIn_zhHans[key]
            }
            if lang.hasPrefix("ja") {
                return builtIn_ja[key]
            }
            if lang.hasPrefix("ko") {
                return builtIn_ko[key]
            }
            if lang.hasPrefix("en") {
                return builtInStrings[key]
            }
        }
        return nil
    }

    private static let builtIn_zhHans: [String: String] = [
        "karaoke_replace_native_entry": "\u{63A5}\u{7BA1}\u{539F}\u{751F}\u{5168}\u{5C4F}\u{6B4C}\u{8BCD}\u{5165}\u{53E3}",
        "karaoke_background_style": "\u{80CC}\u{666F}\u{98CE}\u{683C}",
        "karaoke_bg_style_fluidArtwork": "\u{5C01}\u{9762}\u{52A8}\u{6001}\u{6D41}\u{5149}",
        "karaoke_bg_style_darkGlass": "\u{6697}\u{8272}\u{6DB2}\u{6001}\u{73BB}\u{7483}",
        "karaoke_show_pronunciation": "\u{663E}\u{793A}\u{97F3}\u{8BD1}/\u{53D1}\u{97F3}",
        "karaoke_show_controls": "\u{663E}\u{793A}\u{9876}\u{90E8}\u{4FE1}\u{606F}\u{4E0E}\u{64AD}\u{63A7}\u{680F}",
        "karaoke_section_footer_v2": "\u{63D0}\u{4F9B} Apple Music \u{98CE}\u{683C}\u{6D41}\u{5149}\u{9010}\u{5B57}\u{6B4C}\u{8BCD}\u{9875}\u{FF0C}\u{652F}\u{6301}\u{81EA}\u{7531}\u{6ED1}\u{52A8}\u{6D4F}\u{89C8}\u{4E0E}\u{70B9}\u{51FB}\u{4EFB}\u{610F}\u{6B4C}\u{8BCD}\u{8DF3}\u{8F6C}\u{8FDB}\u{5EA6}\u{3002}",
    ]

    private static let builtIn_zhHant: [String: String] = [
        "karaoke_replace_native_entry": "\u{63A5}\u{7BA1}\u{539F}\u{751F}\u{5168}\u{87A2}\u{5E55}\u{6B4C}\u{8A5E}\u{5165}\u{53E3}",
        "karaoke_background_style": "\u{80CC}\u{666F}\u{98A8}\u{683C}",
        "karaoke_bg_style_fluidArtwork": "\u{5C01}\u{9762}\u{52D5}\u{614B}\u{6D41}\u{5149}",
        "karaoke_bg_style_darkGlass": "\u{6697}\u{8272}\u{6DB2}\u{614B}\u{73BB}\u{7483}",
        "karaoke_show_pronunciation": "\u{986F}\u{793A}\u{97F3}\u{8B6F}/\u{767C}\u{97F3}",
        "karaoke_show_controls": "\u{986F}\u{793A}\u{9802}\u{90E8}\u{8CC7}\u{8A0A}\u{8207}\u{64AD}\u{63A7}\u{5217}",
        "karaoke_section_footer_v2": "\u{63D0}\u{4F9B} Apple Music \u{98A8}\u{683C}\u{6D41}\u{5149}\u{9010}\u{5B57}\u{6B4C}\u{8A5E}\u{9801}\u{FF0C}\u{652F}\u{63F4}\u{81EA}\u{7531}\u{6ED1}\u{52D5}\u{700F}\u{89BD}\u{8207}\u{9EDE}\u{64CA}\u{4EFB}\u{610F}\u{6B4C}\u{8A5E}\u{8DF3}\u{8F49}\u{9032}\u{5EA6}\u{3002}",
    ]

    private static let builtIn_ja: [String: String] = [
        "karaoke_replace_native_entry": "\u{7D14}\u{6B63}\u{306E}\u{5168}\u{753B}\u{9762}\u{6B4C}\u{8A5E}\u{3092}\u{7F6E}\u{304D}\u{63DB}\u{3048}\u{308B}",
        "karaoke_background_style": "\u{80CC}\u{666F}\u{30B9}\u{30BF}\u{30A4}\u{30EB}",
        "karaoke_bg_style_fluidArtwork": "\u{30A2}\u{30FC}\u{30C8}\u{30EF}\u{30FC}\u{30AF}\u{6D41}\u{4F53}",
        "karaoke_bg_style_darkGlass": "\u{30C0}\u{30FC}\u{30AF}\u{30AC}\u{30E9}\u{30B9}",
        "karaoke_show_pronunciation": "\u{767A}\u{97F3}\u{30FB}\u{30ED}\u{30FC}\u{30DE}\u{5B57}\u{3092}\u{8868}\u{793A}",
        "karaoke_show_controls": "\u{30D7}\u{30EC}\u{30FC}\u{30E4}\u{30FC}\u{64CD}\u{4F5C}\u{3092}\u{8868}\u{793A}",
        "karaoke_section_footer_v2": "Apple Music \u{98A8}\u{306E}\u{6D41}\u{4F53}\u{30AB}\u{30E9}\u{30AA}\u{30B1}\u{6B4C}\u{8A5E}\u{30DA}\u{30FC}\u{30B8}\u{3092}\u{8868}\u{793A}\u{3057}\u{3001}\u{81EA}\u{7531}\u{30B9}\u{30AF}\u{30ED}\u{30FC}\u{30EB}\u{3084}\u{30BF}\u{30C3}\u{30D7}\u{3067}\u{306E}\u{30B7}\u{30FC}\u{30AF}\u{306B}\u{5BFE}\u{5FDC}\u{3057}\u{307E}\u{3059}\u{3002}",
    ]

    private static let builtIn_ko: [String: String] = [
        "karaoke_replace_native_entry": "\u{AE30}\u{BCF8} \u{C804}\u{CCB4} \u{D654}\u{BA74} \u{AC00}\u{C0AC} \u{B300}\u{CCB4}",
        "karaoke_background_style": "\u{BC30}\u{ACBD} \u{C2A4}\u{D0C0}\u{C77C}",
        "karaoke_bg_style_fluidArtwork": "\u{C568}\u{BC94} \u{C544}\u{D2B8}\u{C6CC}\u{D06C} \u{C720}\u{CCB4}",
        "karaoke_bg_style_darkGlass": "\u{B2E4}\u{D06C} \u{AE00}\u{B798}\u{C2A4}",
        "karaoke_show_pronunciation": "\u{BC1C}\u{C74C} \u{D45C}\u{AE30} \u{D45C}\u{C2DC}",
        "karaoke_show_controls": "\u{C7AC}\u{C0DD} \u{CEE8}\u{D2B8}\u{B864} \u{D45C}\u{C2DC}",
        "karaoke_section_footer_v2": "Apple Music \u{C2A4}\u{D0C0}\u{C77C}\u{C758} \u{C720}\u{CCB4} \u{AC00}\u{C0AC} \u{D654}\u{BA74}\u{C744} \u{C81C}\u{ACF5}\u{D558}\u{BA70} \u{C790}\u{C720} \u{C2A4}\u{D06C}\u{B864}\u{ACFC} \u{AC00}\u{C0AC} \u{D0ED} \u{C774}\u{B3D9}\u{C744} \u{C9C0}\u{C6D0}\u{D569}\u{B2C8}\u{B2E4}.",
    ]

    private static let builtInStrings: [String: String] = [
        "manage_downloads": "Manage downloads",
        "manage_downloads_subtitle": "Pixie offline downloads",
        "karaoke_replace_native_entry": "Replace native fullscreen lyrics",
        "karaoke_background_style": "Background style",
        "karaoke_bg_style_fluidArtwork": "Fluid Artwork",
        "karaoke_bg_style_darkGlass": "Dark Glass",
        "karaoke_show_pronunciation": "Show pronunciation",
        "karaoke_show_controls": "Show player controls",
        "karaoke_section_footer_v2": "Displays an Apple Music-style fluid syllable lyrics view with free scrolling and tap-to-seek.",
    ]
    
    func resolveConfiguration() throws -> ResolveConfiguration {
        let spotifyVersion = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? ""
        let resourceName = BundledConfigurationPolicy.resourceName(for: spotifyVersion)

        guard let bundle = self.bundle,
              let url = bundle.url(forResource: resourceName, withExtension: "bnk") else {
            throw NSError(domain: "EeveeSpotify", code: 404, userInfo: [NSLocalizedDescriptionKey: "Configuration not found"])
        }

        writeDebugLog("[CONFIG] Using \(resourceName).bnk for Spotify \(spotifyVersion)")
        
        return try ResolveConfiguration(
            serializedBytes: try Data(contentsOf: url)
        )
    }
}
