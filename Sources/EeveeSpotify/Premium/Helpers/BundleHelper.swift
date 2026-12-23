import Darwin
import Foundation
import SwiftUI
import EeveeSpotifyC

class BundleHelper {
    private let bundleName = "EeveeSpotify"
    
    // Make properties optional to prevent init crash
    private var bundle: Bundle?
    private var preferredBundle: Bundle?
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
        
        // Load preferred localization sub-bundle so missing keys in older hot-reload
        // bundles fall back to built-in localized strings instead of en.lproj.
        if let b = self.bundle {
            let preferred = Bundle.preferredLocalizations(
                from: b.localizations,
                forPreferences: Locale.preferredLanguages
            ).first ?? b.preferredLocalizations.first
            if let preferred, preferred != "en",
               let locPath = b.path(forResource: preferred, ofType: "lproj"),
               let locBundle = Bundle(path: locPath) {
                self.preferredBundle = locBundle
            } else {
                self.preferredBundle = nil
            }
        } else {
            self.preferredBundle = nil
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
        guard let bundle = self.bundle else {
            return Self.localizedBuiltInString(for: key) ?? Self.builtInStrings[key] ?? key
        }

        if let preferredBundle = self.preferredBundle {
            let localized = preferredBundle.localizedString(forKey: key, value: "No translation", table: nil)
            if localized != "No translation" {
                return localized
            }
            // An IPA or hot-reload setup shipping an older strings bundle still gets localized text for new keys.
            if let adaptive = Self.localizedBuiltInString(for: key) {
                return adaptive
            }
        } else {
            let value = bundle.localizedString(forKey: key, value: "No translation", table: nil)
            if value != "No translation" {
                return value
            }
            if let adaptive = Self.localizedBuiltInString(for: key) {
                return adaptive
            }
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
        "karaoke_translation_unavailable": "\u{6682}\u{65E0}\u{4EBA}\u{5DE5}\u{8BD1}\u{6587}",
        "player_apple_music_style": "Apple Music \u{6C89}\u{6D78}\u{5F0F}\u{64AD}\u{653E}\u{9875}",
        "player_apple_music_style_subtitle": "\u{5171}\u{4EAB}\u{6D41}\u{5149}\u{80CC}\u{666F}\u{4E0E}\u{4E00}\u{955C}\u{5230}\u{5E95}\u{53CC}\u{8BED}\u{6B4C}\u{8BCD}\u{5207}\u{6362}",
        "player_apple_music_style_footer": "\u{4F7F}\u{7528}\u{91CD}\u{65B0}\u{8BBE}\u{8BA1}\u{7684} Apple Music \u{98CE}\u{683C}\u{64AD}\u{653E}\u{9875}\u{FF0C}\u{70B9}\u{51FB}\u{5E95}\u{90E8}\u{6B4C}\u{8BCD}\u{6309}\u{94AE}\u{53EF}\u{4E0E}\u{5168}\u{5C4F}\u{53CC}\u{8BED}\u{6B4C}\u{8BCD}\u{65E0}\u{7F1D}\u{5207}\u{6362}\u{FF1B}\u{64AD}\u{5BA2}\u{4E0E}\u{89C6}\u{9891}\u{4FDD}\u{7559}\u{539F}\u{7248}\u{64AD}\u{653E}\u{9875}\u{FF0C}\u{4E5F}\u{53EF}\u{5728}\u{66F4}\u{591A}\u{83DC}\u{5355}\u{968F}\u{65F6}\u{5207}\u{56DE}\u{539F}\u{7248}\u{3002}\u{66F4}\u{6539}\u{7ACB}\u{5373}\u{751F}\u{6548}\u{3002}",
        "player_lyrics_unavailable": "\u{6682}\u{65E0}\u{6B4C}\u{8BCD}",
        "player_go_to_album": "\u{67E5}\u{770B}\u{4E13}\u{8F91}",
        "player_go_to_artist": "\u{67E5}\u{770B}\u{827A}\u{4EBA}",
        "player_share_track": "\u{5206}\u{4EAB}\u{6B4C}\u{66F2}",
        "player_sleep_timer": "\u{7761}\u{7720}\u{5B9A}\u{65F6}",
        "player_sleep_minutes": "%d \u{5206}\u{949F}\u{540E}\u{505C}\u{6B62}",
        "player_sleep_minutes_short": "%d \u{5206}\u{949F}",
        "player_sleep_end_of_track": "\u{5F53}\u{524D}\u{6B4C}\u{66F2}\u{64AD}\u{5B8C}\u{540E}",
        "player_sleep_turn_off": "\u{5173}\u{95ED}\u{5B9A}\u{65F6}",
        "player_spotify_connect": "Spotify Connect \u{8BBE}\u{5907}",
        "player_open_native": "\u{6253}\u{5F00}\u{539F}\u{7248}\u{64AD}\u{653E}\u{9875}",
        "player_playing_next": "\u{5F85}\u{64AD}\u{6E05}\u{5355}",
        "player_queue_empty": "\u{6682}\u{65E0}\u{5F85}\u{64AD}\u{6B4C}\u{66F2}",
        "player_manage_full_queue": "\u{7BA1}\u{7406}\u{5B8C}\u{6574}\u{961F}\u{5217}",
        "local_playlist_download_button": "\u{663E}\u{793A}\u{6B4C}\u{5355}\u{4E0B}\u{8F7D}\u{6309}\u{94AE}",
        "local_playlist_download_setting_hint": "\u{6B64}\u{6B4C}\u{5355}\u{6309}\u{94AE}\u{4EC5}\u{7528}\u{4E8E}\u{901A}\u{8FC7} Wi-Fi \u{540C}\u{6B65}\u{672C}\u{5730}\u{6587}\u{4EF6}\u{3002}\u{4F60}\u{53EF}\u{4EE5}\u{5728} EeveeSpotify \u{8BBE}\u{7F6E} \u{2192} \u{6742}\u{9879}\u{8BBE}\u{5B9A} \u{2192} \u{663E}\u{793A}\u{6B4C}\u{5355}\u{4E0B}\u{8F7D}\u{6309}\u{94AE} \u{4E2D}\u{5C06}\u{5176}\u{9690}\u{85CF}\u{3002}",
        "manage_downloads": "\u{4E0B}\u{8F7D}\u{7BA1}\u{7406}",
        "manage_downloads_subtitle": "Pixie \u{79BB}\u{7EBF}\u{4E0B}\u{8F7D}",
        "home_episode_carousels": "\u{9690}\u{85CF}\u{64AD}\u{5BA2}\u{4E0E}\u{89C6}\u{9891}\u{63A8}\u{8350}",
        "home_episode_carousels_footer": "\u{9690}\u{85CF}\u{4E3B}\u{9875}\u{4E2D}\u{8BC6}\u{522B}\u{5230}\u{7684}\u{64AD}\u{5BA2}\u{3001}\u{5355}\u{96C6}\u{548C}\u{89C6}\u{9891}\u{63A8}\u{8350}\u{3002}\u{66F4}\u{6539}\u{6B64}\u{8BBE}\u{7F6E}\u{540E}\u{8BF7}\u{91CD}\u{542F} Spotify\u{3002}\u{641C}\u{7D22}\u{3001}\u{97F3}\u{4E50}\u{5E93}\u{548C}\u{64AD}\u{653E}\u{529F}\u{80FD}\u{4E0D}\u{53D7}\u{5F71}\u{54CD}\u{3002}",
        "home_unwanted_shelves": "\u{9690}\u{85CF}\u{4E0D}\u{9700}\u{8981}\u{7684}\u{4E3B}\u{9875}\u{680F}\u{76EE}",
        "home_unwanted_shelves_footer": "\u{9690}\u{85CF}\u{5217}\u{8868}\u{4E2D}\u{7684}\u{901A}\u{7528}\u{680F}\u{76EE}\u{548C}\u{63A8}\u{5E7F}\u{6807}\u{9898}\u{3002}\u{4F60}\u{7684}\u{4E13}\u{5C5E}\u{6B4C}\u{5355}\u{4E0E}\u{5176}\u{4ED6}\u{97F3}\u{4E50}\u{63A8}\u{8350}\u{4F1A}\u{4FDD}\u{7559}\u{FF0C}\u{65B0}\u{6B4C}\u{901F}\u{9012}\u{4E5F}\u{4F1A}\u{4FDD}\u{7559}\u{4EE5}\u{786E}\u{4FDD}\u{65B0}\u{6B4C}\u{96F7}\u{8FBE}\u{6B63}\u{5E38}\u{53EF}\u{7528}\u{3002}\u{66F4}\u{6539}\u{540E}\u{8BF7}\u{91CD}\u{542F} Spotify \u{5E76}\u{5237}\u{65B0}\u{4E3B}\u{9875}\u{3002}",
        "home_hidden_shelf_titles": "\u{9690}\u{85CF}\u{7684}\u{680F}\u{76EE}\u{6807}\u{9898}",
        "home_hidden_shelf_titles_footer": "\u{5DE6}\u{6ED1}\u{53EF}\u{79FB}\u{9664}\u{6807}\u{9898}\u{FF0C}\u{6216}\u{6DFB}\u{52A0}\u{4F60}\u{4E0D}\u{60F3}\u{770B}\u{5230}\u{7684}\u{680F}\u{76EE}\u{3002}\u{5DF2}\u{77E5}\u{7684}\u{4E2A}\u{4EBA}\u{4E13}\u{5C5E}\u{6B4C}\u{5355}\u{6807}\u{9898}\u{53D7}\u{4FDD}\u{62A4}\u{4E0D}\u{4F1A}\u{88AB}\u{9690}\u{85CF}\u{3002}\u{9690}\u{85CF}\u{680F}\u{76EE}\u{4F1A}\u{540C}\u{65F6}\u{9690}\u{85CF}\u{5176}\u{4E0B}\u{7684}\u{5361}\u{7247}\u{3002}\u{7F16}\u{8F91}\u{5217}\u{8868}\u{540E}\u{8BF7}\u{91CD}\u{542F} Spotify\u{3002}",
        "home_hidden_shelf_placeholder": "\u{680F}\u{76EE}\u{6807}\u{9898}",
        "home_hidden_shelf_add": "\u{6DFB}\u{52A0}\u{6807}\u{9898}",
        "home_hidden_shelf_defaults": "\u{6062}\u{590D}\u{9ED8}\u{8BA4}\u{6807}\u{9898}",
        "speed_pitch": "\u{500D}\u{901F}\u{4E0E}\u{97F3}\u{8C03}",
        "speed_pitch_speed": "\u{500D}\u{901F}",
        "speed_pitch_pitch": "\u{97F3}\u{8C03}",
        "speed_pitch_semitones": "%@ \u{534A}\u{97F3}",
        "speed_pitch_follows": "\u{97F3}\u{8C03}\u{968F}\u{500D}\u{901F}\u{53D8}\u{5316}",
        "speed_pitch_follows_value": "\u{968F}\u{500D}\u{901F}",
        "speed_pitch_unavailable": "\u{4E0D}\u{53EF}\u{7528}",
        "speed_pitch_reset_hint": "\u{91CD}\u{7F6E}\u{4E3A}\u{9ED8}\u{8BA4}\u{503C}",
        "speed_pitch_type": "\u{8F93}\u{5165}\u{6570}\u{503C}",
        "speed_pitch_range": "\u{8303}\u{56F4}\u{FF1A}%@ \u{81F3} %@",
        "speed_pitch_expanded": "\u{5DF2}\u{5C55}\u{5F00}",
        "speed_pitch_collapsed": "\u{5DF2}\u{6536}\u{8D77}",
        "equalizer": "\u{5747}\u{8861}\u{5668}",
        "equalizer_custom": "\u{81EA}\u{5B9A}\u{4E49}",
        "equalizer_preset": "\u{9884}\u{8BBE}",
        "equalizer_bands": "\u{9891}\u{6BB5}",
        "equalizer_hz": "%@ Hz",
        "equalizer_khz": "%@ kHz",
        "equalizer_db": "%@ dB",
        "equalizer_headroom": "\u{6700}\u{9AD8}\u{589E}\u{76CA}\u{8FBE} %@ dB\u{3002}\u{8FC7}\u{9AD8}\u{7684}\u{97F3}\u{9891}\u{5CF0}\u{503C}\u{4F1A}\u{81EA}\u{52A8}\u{9650}\u{5E45}\u{FF0C}\u{907F}\u{514D}\u{5931}\u{771F}\u{3002}",
        "equalizer_prevent_clipping": "\u{9632}\u{6B62}\u{524A}\u{6CE2}\u{5931}\u{771F}",
        "equalizer_clipping": "\u{5F53}\u{524D}\u{672A}\u{5BF9}\u{6700}\u{9AD8} %@ dB \u{7684}\u{589E}\u{76CA}\u{8FDB}\u{884C}\u{9650}\u{5E45}\u{FF0C}\u{54CD}\u{5EA6}\u{8F83}\u{5927}\u{7684}\u{6B4C}\u{66F2}\u{53EF}\u{80FD}\u{51FA}\u{73B0}\u{5931}\u{771F}\u{3002}",
        "equalizer_clipping_warning_title": "\u{5173}\u{95ED}\u{201C}\u{9632}\u{6B62}\u{524A}\u{6CE2}\u{5931}\u{771F}\u{201D}\u{FF1F}",
        "equalizer_clipping_warning_message": "\u{8FC7}\u{9AD8}\u{7684}\u{589E}\u{76CA}\u{5CF0}\u{503C}\u{5C06}\u{4E0D}\u{518D}\u{53D7}\u{5230}\u{9650}\u{5236}\u{FF0C}\u{54CD}\u{5EA6}\u{8F83}\u{5927}\u{7684}\u{6B4C}\u{66F2}\u{53EF}\u{80FD}\u{4EA7}\u{751F}\u{5931}\u{771F}\u{548C}\u{7834}\u{97F3}\u{FF0C}\u{4E0D}\u{4EC5}\u{523A}\u{8033}\u{FF0C}\u{8FD8}\u{53EF}\u{80FD}\u{635F}\u{4F24}\u{542C}\u{529B}\u{548C}\u{626C}\u{58F0}\u{5668}\u{3002}",
        "equalizer_clipping_warning_confirm": "\u{4ECD}\u{8981}\u{5173}\u{95ED}",
        "equalizer_unavailable": "\u{5F53}\u{524D}\u{7248}\u{672C}\u{7684} Spotify \u{4E0D}\u{652F}\u{6301}\u{6B64}\u{529F}\u{80FD}\u{3002}",
        "equalizer_preset_flat": "\u{5E73}\u{5766}",
        "equalizer_preset_bass": "\u{91CD}\u{4F4E}\u{97F3}",
        "equalizer_preset_loudness": "\u{7B49}\u{54CD}\u{5EA6}",
        "equalizer_preset_treble": "\u{9AD8}\u{97F3}\u{589E}\u{5F3A}",
        "equalizer_preset_vocal": "\u{4EBA}\u{58F0}\u{589E}\u{5F3A}",
        "equalizer_preset_warm": "\u{6E29}\u{6696}",
        "equalizer_preset_bright": "\u{660E}\u{4EAE}",
        "equalizer_preset_rock": "\u{6447}\u{6EDA}",
        "equalizer_preset_electronic": "\u{7535}\u{5B50}",
        "equalizer_preset_acoustic": "\u{539F}\u{58F0}",
        "equalizer_preset_classical": "\u{53E4}\u{5178}",
        "equalizer_preset_podcast": "\u{64AD}\u{5BA2}",
        "equalizer_subtitle": "\u{9891}\u{6BB5}\u{3001}\u{9884}\u{8BBE}\u{4E0E}\u{8033}\u{673A}\u{6821}\u{6B63}",
        "equalizer_headphones": "\u{8033}\u{673A}\u{6821}\u{6B63}",
        "equalizer_headphones_footer": "\u{4F7F}\u{7528} AutoEq \u{6821}\u{6B63}\u{8033}\u{673A}\u{9891}\u{54CD}\u{66F2}\u{7EBF}\u{3002}\u{6BCF}\u{4E2A}\u{97F3}\u{9891}\u{8BBE}\u{5907}\u{4F1A}\u{72EC}\u{7ACB}\u{8BB0}\u{4F4F}\u{5404}\u{81EA}\u{914D}\u{7F6E}\u{FF0C}\u{4E14}\u{4EC5}\u{5728}\u{5747}\u{8861}\u{5668}\u{5F00}\u{542F}\u{65F6}\u{751F}\u{6548}\u{3002}\u{5DE6}\u{6ED1}\u{53EF}\u{79FB}\u{9664}\u{8BB0}\u{5F55}\u{3002}",
        "equalizer_no_correction": "\u{672A}\u{542F}\u{7528}\u{6821}\u{6B63}",
        "equalizer_your_presets": "\u{6211}\u{7684}\u{9884}\u{8BBE}",
        "equalizer_save_preset": "\u{4FDD}\u{5B58}\u{4E3A}\u{9884}\u{8BBE}",
        "equalizer_save_preset_message": "\u{82E5}\u{5B58}\u{5728}\u{540C}\u{540D}\u{9884}\u{8BBE}\u{FF0C}\u{5C06}\u{4F1A}\u{8986}\u{76D6}\u{539F}\u{9884}\u{8BBE}\u{3002}",
        "equalizer_preset_name": "\u{9884}\u{8BBE}\u{540D}\u{79F0}",
        "autoeq_search": "\u{641C}\u{7D22}\u{8033}\u{673A}\u{578B}\u{53F7}",
        "autoeq_now": "\u{5F53}\u{524D}\u{4F7F}\u{7528}\u{FF1A}%@",
        "autoeq_loading": "\u{6B63}\u{5728}\u{52A0}\u{8F7D}\u{8033}\u{673A}\u{5217}\u{8868}...",
        "autoeq_retry": "\u{91CD}\u{8BD5}",
        "autoeq_all": "\u{5168}\u{90E8} %@ \u{6B3E}\u{8033}\u{673A}",
        "autoeq_found": "\u{627E}\u{5230} %@ \u{4E2A}\u{7ED3}\u{679C}",
        "autoeq_no_match": "\u{672A}\u{627E}\u{5230}\u{5339}\u{914D}\u{7684}\u{8033}\u{673A}",
        "autoeq_unreadable": "\u{65E0}\u{6CD5}\u{8BFB}\u{53D6}\u{8BE5}\u{6821}\u{6B63}\u{914D}\u{7F6E}\u{6587}\u{4EF6}\u{3002}",
        "autoeq_list_failed": "\u{65E0}\u{6CD5}\u{52A0}\u{8F7D}\u{8033}\u{673A}\u{5217}\u{8868}\u{3002}",
        "autoeq_no_parametric": "AutoEq \u{6682}\u{672A}\u{6536}\u{5F55}\u{8BE5}\u{578B}\u{53F7}\u{8033}\u{673A}\u{7684}\u{53C2}\u{6570}\u{6821}\u{6B63}\u{6570}\u{636E}\u{3002}",
        "autoeq_failed": "\u{52A0}\u{8F7D}\u{6821}\u{6B63}\u{5931}\u{8D25}",
        "autoeq_credit": "\u{6821}\u{6B63}\u{6570}\u{636E}\u{6765}\u{81EA} Jaakko Pasanen \u{7684} AutoEq \u{9879}\u{76EE}\u{FF0C}\u{57FA}\u{4E8E}\u{5404}\u{578B}\u{53F7}\u{4E0B}\u{65B9}\u{6807}\u{6CE8}\u{7684}\u{8BC4}\u{6D4B}\u{8005}\u{5B9E}\u{6D4B}\u{6570}\u{636E}\u{3002}\u{5217}\u{8868}\u{4ECE} GitHub \u{4E0B}\u{8F7D}\u{FF0C}\u{6BCF}\u{6708}\u{66F4}\u{65B0}\u{4E00}\u{6B21}\u{3002}",
    ]

    private static let builtIn_zhHant: [String: String] = [
        "karaoke_replace_native_entry": "\u{63A5}\u{7BA1}\u{539F}\u{751F}\u{5168}\u{87A2}\u{5E55}\u{6B4C}\u{8A5E}\u{5165}\u{53E3}",
        "karaoke_background_style": "\u{80CC}\u{666F}\u{98A8}\u{683C}",
        "karaoke_bg_style_fluidArtwork": "\u{5C01}\u{9762}\u{52D5}\u{614B}\u{6D41}\u{5149}",
        "karaoke_bg_style_darkGlass": "\u{6697}\u{8272}\u{6DB2}\u{614B}\u{73BB}\u{7483}",
        "karaoke_show_pronunciation": "\u{986F}\u{793A}\u{97F3}\u{8B6F}/\u{767C}\u{97F3}",
        "karaoke_show_controls": "\u{986F}\u{793A}\u{9802}\u{90E8}\u{8CC7}\u{8A0A}\u{8207}\u{64AD}\u{63A7}\u{5217}",
        "karaoke_section_footer_v2": "\u{63D0}\u{4F9B} Apple Music \u{98A8}\u{683C}\u{6D41}\u{5149}\u{9010}\u{5B57}\u{6B4C}\u{8A5E}\u{9801}\u{FF0C}\u{652F}\u{63F4}\u{81EA}\u{7531}\u{6ED1}\u{52D5}\u{700F}\u{89BD}\u{8207}\u{9EDE}\u{64CA}\u{4EFB}\u{610F}\u{6B4C}\u{8A5E}\u{8DF3}\u{8F49}\u{9032}\u{5EA6}\u{3002}",
        "karaoke_translation_unavailable": "\u{66AB}\u{7121}\u{4EBA}\u{5DE5}\u{8B6F}\u{6587}",
        "player_apple_music_style": "Apple Music \u{6C89}\u{6D78}\u{5F0F}\u{64AD}\u{653E}\u{9801}",
        "player_apple_music_style_subtitle": "\u{5171}\u{4EAB}\u{6D41}\u{5149}\u{80CC}\u{666F}\u{8207}\u{4E00}\u{93E1}\u{5230}\u{5E95}\u{96D9}\u{8A9E}\u{6B4C}\u{8A5E}\u{5207}\u{63DB}",
        "player_apple_music_style_footer": "\u{4F7F}\u{7528}\u{91CD}\u{65B0}\u{8A2D}\u{8A08}\u{7684} Apple Music \u{98A8}\u{683C}\u{64AD}\u{653E}\u{9801}\u{FF0C}\u{9EDE}\u{64CA}\u{5E95}\u{90E8}\u{6B4C}\u{8A5E}\u{6309}\u{9215}\u{53EF}\u{8207}\u{5168}\u{87A2}\u{5E55}\u{96D9}\u{8A9E}\u{6B4C}\u{8A5E}\u{7121}\u{7E2B}\u{5207}\u{63DB}\u{FF1B}Podcast \u{8207}\u{5F71}\u{7247}\u{4FDD}\u{7559}\u{539F}\u{7248}\u{64AD}\u{653E}\u{9801}\u{FF0C}\u{4E5F}\u{53EF}\u{5728}\u{66F4}\u{591A}\u{9078}\u{55AE}\u{96A8}\u{6642}\u{5207}\u{56DE}\u{539F}\u{7248}\u{3002}\u{8B8A}\u{66F4}\u{7ACB}\u{5373}\u{751F}\u{6548}\u{3002}",
        "player_lyrics_unavailable": "\u{66AB}\u{7121}\u{6B4C}\u{8A5E}",
        "player_go_to_album": "\u{6AA2}\u{8996}\u{5C08}\u{8F2F}",
        "player_go_to_artist": "\u{6AA2}\u{8996}\u{85DD}\u{4EBA}",
        "player_share_track": "\u{5206}\u{4EAB}\u{6B4C}\u{66F2}",
        "player_sleep_timer": "\u{7761}\u{7720}\u{5B9A}\u{6642}",
        "player_sleep_minutes": "%d \u{5206}\u{9418}\u{5F8C}\u{505C}\u{6B62}",
        "player_sleep_minutes_short": "%d \u{5206}\u{9418}",
        "player_sleep_end_of_track": "\u{76EE}\u{524D}\u{6B4C}\u{66F2}\u{64AD}\u{5B8C}\u{5F8C}",
        "player_sleep_turn_off": "\u{95DC}\u{9589}\u{5B9A}\u{6642}",
        "player_spotify_connect": "Spotify Connect \u{88DD}\u{7F6E}",
        "player_open_native": "\u{958B}\u{555F}\u{539F}\u{7248}\u{64AD}\u{653E}\u{9801}",
        "player_playing_next": "\u{5F85}\u{64AD}\u{6E05}\u{55AE}",
        "player_queue_empty": "\u{66AB}\u{7121}\u{5F85}\u{64AD}\u{6B4C}\u{66F2}",
        "player_manage_full_queue": "\u{7BA1}\u{7406}\u{5B8C}\u{6574}\u{4F47}\u{5217}",
        "local_playlist_download_button": "\u{986F}\u{793A}\u{6B4C}\u{55AE}\u{4E0B}\u{8F09}\u{6309}\u{9215}",
        "local_playlist_download_setting_hint": "\u{6B64}\u{6B4C}\u{55AE}\u{6309}\u{9215}\u{50C5}\u{7528}\u{65BC}\u{900F}\u{904E} Wi-Fi \u{540C}\u{6B65}\u{672C}\u{6A5F}\u{6A94}\u{6848}\u{3002}\u{4F60}\u{53EF}\u{4EE5}\u{5728} EeveeSpotify \u{8A2D}\u{5B9A} \u{2192} \u{96DC}\u{9805}\u{8A2D}\u{5B9A} \u{2192} \u{986F}\u{793A}\u{6B4C}\u{55AE}\u{4E0B}\u{8F09}\u{6309}\u{9215} \u{4E2D}\u{5C07}\u{5176}\u{96B1}\u{85CF}\u{3002}",
        "manage_downloads": "\u{4E0B}\u{8F09}\u{7BA1}\u{7406}",
        "manage_downloads_subtitle": "Pixie \u{96E2}\u{7DDA}\u{4E0B}\u{8F09}",
        "home_episode_carousels": "\u{96B1}\u{85CF} Podcast \u{8207}\u{5F71}\u{7247}\u{63A8}\u{85A6}",
        "home_episode_carousels_footer": "\u{96B1}\u{85CF}\u{4E3B}\u{9801}\u{4E2D}\u{8FA8}\u{8B58}\u{5230}\u{7684} Podcast\u{3001}\u{55AE}\u{96C6}\u{548C}\u{5F71}\u{7247}\u{63A8}\u{85A6}\u{3002}\u{8B8A}\u{66F4}\u{6B64}\u{8A2D}\u{5B9A}\u{5F8C}\u{8ACB}\u{91CD}\u{65B0}\u{555F}\u{52D5} Spotify\u{3002}\u{641C}\u{5C0B}\u{3001}\u{97F3}\u{6A02}\u{5EAB}\u{548C}\u{64AD}\u{653E}\u{529F}\u{80FD}\u{4E0D}\u{53D7}\u{5F71}\u{97FF}\u{3002}",
        "home_unwanted_shelves": "\u{96B1}\u{85CF}\u{4E0D}\u{9700}\u{8981}\u{7684}\u{4E3B}\u{9801}\u{6B04}\u{76EE}",
        "home_unwanted_shelves_footer": "\u{96B1}\u{85CF}\u{5217}\u{8868}\u{4E2D}\u{7684}\u{901A}\u{7528}\u{6B04}\u{76EE}\u{548C}\u{63A8}\u{5EE3}\u{6A19}\u{984C}\u{3002}\u{4F60}\u{7684}\u{5C08}\u{5C6C}\u{6B4C}\u{55AE}\u{8207}\u{5176}\u{4ED6}\u{97F3}\u{6A02}\u{63A8}\u{85A6}\u{6703}\u{4FDD}\u{7559}\u{FF0C}\u{65B0}\u{6B4C}\u{901F}\u{905E}\u{4E5F}\u{6703}\u{4FDD}\u{7559}\u{4EE5}\u{78BA}\u{4FDD}\u{65B0}\u{6B4C}\u{96F7}\u{9054}\u{6B63}\u{5E38}\u{53EF}\u{7528}\u{3002}\u{8B8A}\u{66F4}\u{5F8C}\u{8ACB}\u{91CD}\u{65B0}\u{555F}\u{52D5} Spotify \u{4E26}\u{91CD}\u{65B0}\u{6574}\u{7406}\u{4E3B}\u{9801}\u{3002}",
        "home_hidden_shelf_titles": "\u{96B1}\u{85CF}\u{7684}\u{6B04}\u{76EE}\u{6A19}\u{984C}",
        "home_hidden_shelf_titles_footer": "\u{5DE6}\u{6ED1}\u{53EF}\u{79FB}\u{9664}\u{6A19}\u{984C}\u{FF0C}\u{6216}\u{65B0}\u{589E}\u{4F60}\u{4E0D}\u{60F3}\u{770B}\u{5230}\u{7684}\u{6B04}\u{76EE}\u{3002}\u{5DF2}\u{77E5}\u{7684}\u{500B}\u{4EBA}\u{5C08}\u{5C6C}\u{6B4C}\u{55AE}\u{6A19}\u{984C}\u{53D7}\u{4FDD}\u{8B77}\u{4E0D}\u{6703}\u{88AB}\u{96B1}\u{85CF}\u{3002}\u{96B1}\u{85CF}\u{6B04}\u{76EE}\u{6703}\u{540C}\u{6642}\u{96B1}\u{85CF}\u{5176}\u{4E0B}\u{7684}\u{5361}\u{7247}\u{3002}\u{7DE8}\u{8F2F}\u{5217}\u{8868}\u{5F8C}\u{8ACB}\u{91CD}\u{65B0}\u{555F}\u{52D5} Spotify\u{3002}",
        "home_hidden_shelf_placeholder": "\u{6B04}\u{76EE}\u{6A19}\u{984C}",
        "home_hidden_shelf_add": "\u{65B0}\u{589E}\u{6A19}\u{984C}",
        "home_hidden_shelf_defaults": "\u{6062}\u{5FA9}\u{9810}\u{8A2D}\u{6A19}\u{984C}",
        "speed_pitch": "\u{500D}\u{901F}\u{8207}\u{97F3}\u{8ABF}",
        "speed_pitch_speed": "\u{500D}\u{901F}",
        "speed_pitch_pitch": "\u{97F3}\u{8ABF}",
        "speed_pitch_semitones": "%@ \u{534A}\u{97F3}",
        "speed_pitch_follows": "\u{97F3}\u{8ABF}\u{96A8}\u{500D}\u{901F}\u{8B8A}\u{5316}",
        "speed_pitch_follows_value": "\u{96A8}\u{500D}\u{901F}",
        "speed_pitch_unavailable": "\u{7121}\u{6CD5}\u{4F7F}\u{7528}",
        "speed_pitch_reset_hint": "\u{91CD}\u{7F6E}\u{70BA}\u{9810}\u{8A2D}\u{503C}",
        "speed_pitch_type": "\u{8F38}\u{5165}\u{6578}\u{503C}",
        "speed_pitch_range": "\u{7BC4}\u{570D}\u{FF1A}%@ \u{81F3} %@",
        "speed_pitch_expanded": "\u{5DF2}\u{5C55}\u{958B}",
        "speed_pitch_collapsed": "\u{5DF2}\u{6536}\u{5408}",
        "equalizer": "\u{7B49}\u{5316}\u{5668}",
        "equalizer_custom": "\u{81EA}\u{8A02}",
        "equalizer_preset": "\u{9810}\u{8A2D}",
        "equalizer_bands": "\u{983B}\u{6BB5}",
        "equalizer_hz": "%@ Hz",
        "equalizer_khz": "%@ kHz",
        "equalizer_db": "%@ dB",
        "equalizer_headroom": "\u{6700}\u{9AD8}\u{589E}\u{76CA}\u{9054} %@ dB\u{3002}\u{904E}\u{9AD8}\u{7684}\u{97F3}\u{8A0A}\u{5CF0}\u{503C}\u{6703}\u{81EA}\u{52D5}\u{9650}\u{5E45}\u{FF0C}\u{907F}\u{514D}\u{5931}\u{771F}\u{3002}",
        "equalizer_prevent_clipping": "\u{9632}\u{6B62}\u{524A}\u{6CE2}\u{5931}\u{771F}",
        "equalizer_clipping": "\u{76EE}\u{524D}\u{672A}\u{5C0D}\u{6700}\u{9AD8} %@ dB \u{7684}\u{589E}\u{76CA}\u{9032}\u{884C}\u{9650}\u{5E45}\u{FF0C}\u{97FF}\u{5EA6}\u{8F03}\u{5927}\u{7684}\u{6B4C}\u{66F2}\u{53EF}\u{80FD}\u{51FA}\u{73FE}\u{5931}\u{771F}\u{3002}",
        "equalizer_clipping_warning_title": "\u{95DC}\u{9589}\u{300C}\u{9632}\u{6B62}\u{524A}\u{6CE2}\u{5931}\u{771F}\u{300D}\u{FF1F}",
        "equalizer_clipping_warning_message": "\u{904E}\u{9AD8}\u{7684}\u{589E}\u{76CA}\u{5CF0}\u{503C}\u{5C07}\u{4E0D}\u{518D}\u{53D7}\u{5230}\u{9650}\u{5236}\u{FF0C}\u{97FF}\u{5EA6}\u{8F03}\u{5927}\u{7684}\u{6B4C}\u{66F2}\u{53EF}\u{80FD}\u{7522}\u{751F}\u{5931}\u{771F}\u{548C}\u{7834}\u{97F3}\u{FF0C}\u{4E0D}\u{50C5}\u{523A}\u{8033}\u{FF0C}\u{9084}\u{53EF}\u{80FD}\u{640D}\u{50B7}\u{807D}\u{529B}\u{548C}\u{63DA}\u{8072}\u{5668}\u{3002}",
        "equalizer_clipping_warning_confirm": "\u{4ECD}\u{8981}\u{95DC}\u{9589}",
        "equalizer_unavailable": "\u{76EE}\u{524D}\u{7248}\u{672C}\u{7684} Spotify \u{4E0D}\u{652F}\u{63F4}\u{6B64}\u{529F}\u{80FD}\u{3002}",
        "equalizer_preset_flat": "\u{5E73}\u{5766}",
        "equalizer_preset_bass": "\u{91CD}\u{4F4E}\u{97F3}",
        "equalizer_preset_loudness": "\u{7B49}\u{97FF}\u{5EA6}",
        "equalizer_preset_treble": "\u{9AD8}\u{97F3}\u{589E}\u{5F37}",
        "equalizer_preset_vocal": "\u{4EBA}\u{8072}\u{589E}\u{5F37}",
        "equalizer_preset_warm": "\u{6EAB}\u{6696}",
        "equalizer_preset_bright": "\u{660E}\u{4EAE}",
        "equalizer_preset_rock": "\u{6416}\u{6EFE}",
        "equalizer_preset_electronic": "\u{96FB}\u{5B50}",
        "equalizer_preset_acoustic": "\u{539F}\u{8072}",
        "equalizer_preset_classical": "\u{53E4}\u{5178}",
        "equalizer_preset_podcast": "Podcast",
        "equalizer_subtitle": "\u{983B}\u{6BB5}\u{3001}\u{9810}\u{8A2D}\u{8207}\u{8033}\u{6A5F}\u{6821}\u{6B63}",
        "equalizer_headphones": "\u{8033}\u{6A5F}\u{6821}\u{6B63}",
        "equalizer_headphones_footer": "\u{4F7F}\u{7528} AutoEq \u{6821}\u{6B63}\u{8033}\u{6A5F}\u{983B}\u{97FF}\u{66F2}\u{7DDA}\u{3002}\u{6BCF}\u{500B}\u{97F3}\u{8A0A}\u{88DD}\u{7F6E}\u{6703}\u{7368}\u{7ACB}\u{8A18}\u{4F4F}\u{5404}\u{81EA}\u{8A2D}\u{5B9A}\u{FF0C}\u{4E14}\u{50C5}\u{5728}\u{7B49}\u{5316}\u{5668}\u{958B}\u{555F}\u{6642}\u{751F}\u{6548}\u{3002}\u{5DE6}\u{6ED1}\u{53EF}\u{79FB}\u{9664}\u{8A18}\u{9304}\u{3002}",
        "equalizer_no_correction": "\u{672A}\u{555F}\u{7528}\u{6821}\u{6B63}",
        "equalizer_your_presets": "\u{6211}\u{7684}\u{9810}\u{8A2D}",
        "equalizer_save_preset": "\u{5132}\u{5B58}\u{70BA}\u{9810}\u{8A2D}",
        "equalizer_save_preset_message": "\u{82E5}\u{5B58}\u{5728}\u{540C}\u{540D}\u{9810}\u{8A2D}\u{FF0C}\u{5C07}\u{6703}\u{8986}\u{84CB}\u{539F}\u{9810}\u{8A2D}\u{3002}",
        "equalizer_preset_name": "\u{9810}\u{8A2D}\u{540D}\u{7A31}",
        "autoeq_search": "\u{641C}\u{5C0B}\u{8033}\u{6A5F}\u{578B}\u{865F}",
        "autoeq_now": "\u{76EE}\u{524D}\u{4F7F}\u{7528}\u{FF1A}%@",
        "autoeq_loading": "\u{6B63}\u{5728}\u{8F09}\u{5165}\u{8033}\u{6A5F}\u{5217}\u{8868}...",
        "autoeq_retry": "\u{91CD}\u{8A66}",
        "autoeq_all": "\u{5168}\u{90E8} %@ \u{6B3E}\u{8033}\u{6A5F}",
        "autoeq_found": "\u{627E}\u{5230} %@ \u{500B}\u{7D50}\u{679C}",
        "autoeq_no_match": "\u{627E}\u{4E0D}\u{5230}\u{7B26}\u{5408}\u{7684}\u{8033}\u{6A5F}",
        "autoeq_unreadable": "\u{7121}\u{6CD5}\u{8B80}\u{53D6}\u{8A72}\u{6821}\u{6B63}\u{8A2D}\u{5B9A}\u{6A94}\u{3002}",
        "autoeq_list_failed": "\u{7121}\u{6CD5}\u{8F09}\u{5165}\u{8033}\u{6A5F}\u{5217}\u{8868}\u{3002}",
        "autoeq_no_parametric": "AutoEq \u{66AB}\u{672A}\u{6536}\u{9304}\u{8A72}\u{578B}\u{865F}\u{8033}\u{6A5F}\u{7684}\u{53C3}\u{6578}\u{6821}\u{6B63}\u{8CC7}\u{6599}\u{3002}",
        "autoeq_failed": "\u{8F09}\u{5165}\u{6821}\u{6B63}\u{5931}\u{6557}",
        "autoeq_credit": "\u{6821}\u{6B63}\u{8CC7}\u{6599}\u{4F86}\u{81EA} Jaakko Pasanen \u{7684} AutoEq \u{5C08}\u{6848}\u{FF0C}\u{57FA}\u{65BC}\u{5404}\u{578B}\u{865F}\u{4E0B}\u{65B9}\u{6A19}\u{8A3B}\u{7684}\u{8A55}\u{6E2C}\u{8005}\u{5BE6}\u{6E2C}\u{8CC7}\u{6599}\u{3002}\u{5217}\u{8868}\u{5F9E} GitHub \u{4E0B}\u{8F09}\u{FF0C}\u{6BCF}\u{6708}\u{66F4}\u{65B0}\u{4E00}\u{6B21}\u{3002}",
    ]

    private static let builtIn_ja: [String: String] = [
        "karaoke_replace_native_entry": "\u{7D14}\u{6B63}\u{306E}\u{5168}\u{753B}\u{9762}\u{6B4C}\u{8A5E}\u{3092}\u{7F6E}\u{304D}\u{63DB}\u{3048}\u{308B}",
        "karaoke_background_style": "\u{80CC}\u{666F}\u{30B9}\u{30BF}\u{30A4}\u{30EB}",
        "karaoke_bg_style_fluidArtwork": "\u{30A2}\u{30FC}\u{30C8}\u{30EF}\u{30FC}\u{30AF}\u{6D41}\u{4F53}",
        "karaoke_bg_style_darkGlass": "\u{30C0}\u{30FC}\u{30AF}\u{30AC}\u{30E9}\u{30B9}",
        "karaoke_show_pronunciation": "\u{767A}\u{97F3}\u{30FB}\u{30ED}\u{30FC}\u{30DE}\u{5B57}\u{3092}\u{8868}\u{793A}",
        "karaoke_show_controls": "\u{30D7}\u{30EC}\u{30FC}\u{30E4}\u{30FC}\u{64CD}\u{4F5C}\u{3092}\u{8868}\u{793A}",
        "karaoke_section_footer_v2": "Apple Music \u{98A8}\u{306E}\u{6D41}\u{4F53}\u{30AB}\u{30E9}\u{30AA}\u{30B1}\u{6B4C}\u{8A5E}\u{30DA}\u{30FC}\u{30B8}\u{3092}\u{8868}\u{793A}\u{3057}\u{3001}\u{81EA}\u{7531}\u{30B9}\u{30AF}\u{30ED}\u{30FC}\u{30EB}\u{3084}\u{30BF}\u{30C3}\u{30D7}\u{3067}\u{306E}\u{30B7}\u{30FC}\u{30AF}\u{306B}\u{5BFE}\u{5FDC}\u{3057}\u{307E}\u{3059}\u{3002}",
        "karaoke_translation_unavailable": "\u{7FFB}\u{8A33}\u{6B4C}\u{8A5E}\u{304C}\u{898B}\u{3064}\u{304B}\u{308A}\u{307E}\u{305B}\u{3093}",
        "player_apple_music_style": "Apple Music \u{30B9}\u{30BF}\u{30A4}\u{30EB}\u{518D}\u{751F}\u{753B}\u{9762}",
        "player_apple_music_style_subtitle": "\u{6D41}\u{4F53}\u{80CC}\u{666F}\u{3068}\u{30B7}\u{30FC}\u{30E0}\u{30EC}\u{30B9}\u{306A}\u{6B4C}\u{8A5E}\u{5207}\u{308A}\u{66FF}\u{3048}",
        "player_apple_music_style_footer": "\u{518D}\u{8A2D}\u{8A08}\u{3055}\u{308C}\u{305F} Apple Music \u{98A8}\u{30D7}\u{30EC}\u{30A4}\u{30E4}\u{30FC}\u{3067}\u{3001}\u{6B4C}\u{8A5E}\u{753B}\u{9762}\u{3068}\u{30B7}\u{30FC}\u{30E0}\u{30EC}\u{30B9}\u{306B}\u{5207}\u{308A}\u{66FF}\u{3048}\u{3089}\u{308C}\u{307E}\u{3059}\u{3002}\u{30DD}\u{30C3}\u{30C9}\u{30AD}\u{30E3}\u{30B9}\u{30C8}\u{3068}\u{52D5}\u{753B}\u{306F}\u{6A19}\u{6E96}\u{30D7}\u{30EC}\u{30A4}\u{30E4}\u{30FC}\u{3092}\u{7DAD}\u{6301}\u{3057}\u{3001}\u{30E1}\u{30CB}\u{30E5}\u{30FC}\u{304B}\u{3089}\u{3044}\u{3064}\u{3067}\u{3082}\u{6A19}\u{6E96}\u{753B}\u{9762}\u{3092}\u{958B}\u{3051}\u{307E}\u{3059}\u{3002}",
        "player_lyrics_unavailable": "\u{6B4C}\u{8A5E}\u{304C}\u{3042}\u{308A}\u{307E}\u{305B}\u{3093}",
        "player_go_to_album": "\u{30A2}\u{30EB}\u{30D0}\u{30E0}\u{3092}\u{8868}\u{793A}",
        "player_go_to_artist": "\u{30A2}\u{30FC}\u{30C6}\u{30A3}\u{30B9}\u{30C8}\u{3092}\u{8868}\u{793A}",
        "player_share_track": "\u{66F2}\u{3092}\u{5171}\u{6709}",
        "player_sleep_timer": "\u{30B9}\u{30EA}\u{30FC}\u{30D7}\u{30BF}\u{30A4}\u{30DE}\u{30FC}",
        "player_sleep_minutes": "%d \u{5206}\u{5F8C}\u{306B}\u{505C}\u{6B62}",
        "player_sleep_minutes_short": "%d \u{5206}",
        "player_sleep_end_of_track": "\u{3053}\u{306E}\u{66F2}\u{306E}\u{7D42}\u{4E86}\u{6642}",
        "player_sleep_turn_off": "\u{30BF}\u{30A4}\u{30DE}\u{30FC}\u{3092}\u{30AA}\u{30D5}",
        "player_spotify_connect": "Spotify Connect \u{30C7}\u{30D0}\u{30A4}\u{30B9}",
        "player_open_native": "\u{6A19}\u{6E96}\u{30D7}\u{30EC}\u{30A4}\u{30E4}\u{30FC}\u{3092}\u{958B}\u{304F}",
        "player_playing_next": "\u{6B21}\u{306B}\u{518D}\u{751F}",
        "player_queue_empty": "\u{6B21}\u{306B}\u{518D}\u{751F}\u{3059}\u{308B}\u{66F2}\u{304C}\u{3042}\u{308A}\u{307E}\u{305B}\u{3093}",
        "player_manage_full_queue": "\u{30AD}\u{30E5}\u{30FC}\u{3092}\u{7DE8}\u{96C6}",
    ]

    private static let builtIn_ko: [String: String] = [
        "karaoke_replace_native_entry": "\u{AE30}\u{BCF8} \u{C804}\u{CCB4} \u{D654}\u{BA74} \u{AC00}\u{C0AC} \u{B300}\u{CCB4}",
        "karaoke_background_style": "\u{BC30}\u{ACBD} \u{C2A4}\u{D0C0}\u{C77C}",
        "karaoke_bg_style_fluidArtwork": "\u{C568}\u{BC94} \u{C544}\u{D2B8}\u{C6CC}\u{D06C} \u{C720}\u{CCB4}",
        "karaoke_bg_style_darkGlass": "\u{B2E4}\u{D06C} \u{AE00}\u{B798}\u{C2A4}",
        "karaoke_show_pronunciation": "\u{BC1C}\u{C74C} \u{D45C}\u{AE30} \u{D45C}\u{C2DC}",
        "karaoke_show_controls": "\u{C7AC}\u{C0DD} \u{CEE8}\u{D2B8}\u{B864} \u{D45C}\u{C2DC}",
        "karaoke_section_footer_v2": "Apple Music \u{C2A4}\u{D0C0}\u{C77C}\u{C758} \u{C720}\u{CCB4} \u{AC00}\u{C0AC} \u{D654}\u{BA74}\u{C744} \u{C81C}\u{ACF5}\u{D558}\u{BA70} \u{C790}\u{C720} \u{C2A4}\u{D06C}\u{B864}\u{ACFC} \u{AC00}\u{C0AC} \u{D0ED} \u{C774}\u{B3D9}\u{C744} \u{C9C0}\u{C6D0}\u{D569}\u{B2C8}\u{B2E4}.",
        "karaoke_translation_unavailable": "\u{BC88}\u{C5ED} \u{AC00}\u{C0AC}\u{AC00} \u{C5C6}\u{C2B5}\u{B2C8}\u{B2E4}",
        "player_apple_music_style": "Apple Music \u{C2A4}\u{D0C0}\u{C77C} \u{C7AC}\u{C0DD} \u{D654}\u{BA74}",
        "player_apple_music_style_subtitle": "\u{C720}\u{CCB4} \u{BC30}\u{ACBD}\u{ACFC} \u{B04A}\u{AE40} \u{C5C6}\u{B294} \u{AC00}\u{C0AC} \u{C804}\u{D658}",
        "player_apple_music_style_footer": "\u{C7AC}\u{C124}\u{ACC4}\u{B41C} Apple Music \u{C2A4}\u{D0C0}\u{C77C} \u{D50C}\u{B808}\u{C774}\u{C5B4}\u{C5D0}\u{C11C} \u{C804}\u{CCB4} \u{D654}\u{BA74} \u{AC00}\u{C0AC}\u{B85C} \u{C790}\u{C5F0}\u{C2A4}\u{B7FD}\u{AC8C} \u{C804}\u{D658}\u{D569}\u{B2C8}\u{B2E4}. \u{D31F}\u{CE90}\u{C2A4}\u{D2B8}\u{C640} \u{B3D9}\u{C601}\u{C0C1}\u{C740} \u{AE30}\u{BCF8} \u{D50C}\u{B808}\u{C774}\u{C5B4}\u{B97C} \u{C720}\u{C9C0}\u{D558}\u{BA70} \u{BA54}\u{B274}\u{C5D0}\u{C11C} \u{C5B8}\u{C81C}\u{B4E0} \u{AE30}\u{BCF8} \u{D654}\u{BA74}\u{C744} \u{C5F4} \u{C218} \u{C788}\u{C2B5}\u{B2C8}\u{B2E4}.",
        "player_lyrics_unavailable": "\u{AC00}\u{C0AC} \u{C5C6}\u{C74C}",
        "player_go_to_album": "\u{C568}\u{BC94}\u{C73C}\u{B85C} \u{C774}\u{B3D9}",
        "player_go_to_artist": "\u{C544}\u{D2F0}\u{C2A4}\u{D2B8}\u{B85C} \u{C774}\u{B3D9}",
        "player_share_track": "\u{ACE1} \u{ACF5}\u{C720}",
        "player_sleep_timer": "\u{CDE8}\u{CE68} \u{D0C0}\u{C774}\u{BA38}",
        "player_sleep_minutes": "%d\u{BD84} \u{D6C4} \u{C911}\u{C9C0}",
        "player_sleep_minutes_short": "%d\u{BD84}",
        "player_sleep_end_of_track": "\u{D604}\u{C7AC} \u{ACE1} \u{C885}\u{B8CC} \u{C2DC}",
        "player_sleep_turn_off": "\u{D0C0}\u{C774}\u{BA38} \u{B044}\u{AE30}",
        "player_spotify_connect": "Spotify Connect \u{AE30}\u{AE30}",
        "player_open_native": "\u{AE30}\u{BCF8} \u{D50C}\u{B808}\u{C774}\u{C5B4} \u{C5F4}\u{AE30}",
        "player_playing_next": "\u{B2E4}\u{C74C} \u{C7AC}\u{C0DD} \u{BAA9}\u{B85D}",
        "player_queue_empty": "\u{B300}\u{AE30} \u{C911}\u{C778} \u{ACE1}\u{C774} \u{C5C6}\u{C2B5}\u{B2C8}\u{B2E4}",
        "player_manage_full_queue": "\u{C804}\u{CCB4} \u{C7AC}\u{C0DD} \u{BAA9}\u{B85D} \u{AD00}\u{B9AC}",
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
        "karaoke_translation_unavailable": "No curated translation available",
        "player_apple_music_style": "Apple Music Player",
        "player_apple_music_style_subtitle": "Shared fluid backdrop & seamless lyrics transition",
        "player_apple_music_style_footer": "Uses the redesigned Apple Music-style Now Playing screen with seamless hero transitions into full-screen bilingual lyrics. Podcasts and videos keep Spotify's native player, and you can open the native player anytime from the More menu. Takes effect immediately.",
        "player_lyrics_unavailable": "No lyrics available",
        "player_go_to_album": "Go to Album",
        "player_go_to_artist": "Go to Artist",
        "player_share_track": "Share Track",
        "player_sleep_timer": "Sleep Timer",
        "player_sleep_minutes": "Stop in %d min",
        "player_sleep_minutes_short": "%d min",
        "player_sleep_end_of_track": "End of track",
        "player_sleep_turn_off": "Turn off timer",
        "player_spotify_connect": "Spotify Connect Devices",
        "player_open_native": "Open Original Player",
        "player_playing_next": "Playing Next",
        "player_queue_empty": "Nothing queued next",
        "player_manage_full_queue": "Manage Full Queue",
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
