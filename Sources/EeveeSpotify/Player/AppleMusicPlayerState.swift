import Foundation

enum KaraokeRepeatMode: Int, Codable, Equatable {
    case off = 0
    case context = 1
    case track = 2
}

/// Presentation modes inside the unified single-backdrop Apple Music player container.
enum AppleMusicPlayerMode: Equatable {
    case nowPlaying
    case lyrics
    case queue
}

/// Pure Foundation policy & formatting helpers for the Apple Music-style player.
/// Kept UIKit-free so host-side unit tests in `Tests/KaraokeEngine` can verify every invariant.
enum AppleMusicPlayerPolicy {
    /// Ordinary music tracks use the custom Apple Music player when enabled.
    /// Podcasts, audiobooks, and music videos fall back transparently to Spotify's native UI
    /// so video canvases, chapter lists, and SponsorBlock segments remain intact.
    static func shouldTakeOverNowPlaying(
        useAppleMusicPlayer: Bool,
        isPodcast: Bool,
        isMusicVideo: Bool
    ) -> Bool {
        guard useAppleMusicPlayer else { return false }
        return !isPodcast && !isMusicVideo
    }

    static func nextRepeatMode(from current: KaraokeRepeatMode) -> KaraokeRepeatMode {
        nextRepeatMode(from: current, canRepeatContext: true, canRepeatTrack: true)
    }

    /// Restriction-aware repeat cycle matching Spotify's native repeat button state machine:
    /// skips disallowed modes so single-track or restricted contexts reach `.track` cleanly
    /// instead of getting stuck bouncing off a rejected `.context` command.
    static func nextRepeatMode(
        from current: KaraokeRepeatMode,
        canRepeatContext: Bool,
        canRepeatTrack: Bool
    ) -> KaraokeRepeatMode {
        switch current {
        case .off:
            if canRepeatContext { return .context }
            if canRepeatTrack { return .track }
            return .off
        case .context:
            if canRepeatTrack { return .track }
            return .off
        case .track:
            return .off
        }
    }

    static func clampedProgress(positionMs: Int, durationMs: Int) -> Double {
        guard durationMs > 0 else { return 0.0 }
        let ratio = Double(positionMs) / Double(durationMs)
        guard ratio.isFinite else { return 0.0 }
        return max(0.0, min(1.0, ratio))
    }

    static func formatElapsedTime(ms: Int) -> String {
        let totalSeconds = max(0, ms / 1000)
        return formatSeconds(totalSeconds)
    }

    static func formatRemainingTime(currentMs: Int, durationMs: Int) -> String {
        guard durationMs > 0 else { return "-0:00" }
        let clampedCurrent = max(0, min(currentMs, durationMs))
        let remainingSeconds = max(0, (durationMs - clampedCurrent + 500) / 1000)
        return "-" + formatSeconds(remainingSeconds)
    }

    static func formatSeconds(_ totalSeconds: Int) -> String {
        let safe = max(0, totalSeconds)
        let hours = safe / 3600
        let minutes = (safe % 3600) / 60
        let seconds = safe % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    /// Computes a balanced square artwork edge for any iPhone or iPad viewport.
    static func artworkSideLength(containerWidth: Double, containerHeight: Double) -> Double {
        guard containerWidth > 0, containerHeight > 0 else { return 260.0 }
        let horizontalBudget = max(180.0, containerWidth - 62.0)
        let verticalBudget = max(180.0, containerHeight * 0.375)
        return min(380.0, min(horizontalBudget, verticalBudget))
    }

    /// Normalizes Spotify image URLs (`spotify:image:<id>`, `https://i.scdn.co/image/<id>`, etc.)
    /// into a stable alphanumeric disk-safe cache key so hits share across player, queue, and Spotify's native loader.
    static func canonicalArtworkKey(from rawURL: String?) -> String? {
        guard let raw = rawURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower.hasPrefix("spotify:image:") {
            let id = String(raw.dropFirst("spotify:image:".count)).split(separator: "?").first.map(String.init) ?? ""
            let cleaned = sanitizeKeySegment(id)
            return cleaned.isEmpty ? nil : "img_\(cleaned)"
        }
        if let url = URL(string: raw),
           let host = url.host?.lowercased(),
           (host.contains("scdn.co") || host.contains("spotifycdn.com")) {
            let last = url.lastPathComponent
            let cleaned = sanitizeKeySegment(last)
            if cleaned.count >= 12 {
                return "img_\(cleaned)"
            }
        }
        let hashed = stableFNV1aHex(raw)
        return "url_\(hashed)"
    }

    static func trackArtworkKey(trackId: String?) -> String? {
        guard let trackId, !trackId.isEmpty else { return nil }
        let cleaned = sanitizeKeySegment(trackId)
        return cleaned.isEmpty ? nil : "trk_\(cleaned)"
    }

    /// Prevents stale `MPNowPlayingInfoCenter` artwork from a previous track from being bound
    /// to a newly skipped track during rapid next/previous switching.
    static func doesNowPlayingMetadataMatch(nowPlayingTitle: String?, expectedTitle: String?) -> Bool {
        let expected = expectedTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !expected.isEmpty else { return true }
        let reported = nowPlayingTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !reported.isEmpty else { return false }
        return reported.caseInsensitiveCompare(expected) == .orderedSame
    }

    private static func sanitizeKeySegment(_ input: String) -> String {
        String(input.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == "-" }.prefix(64))
    }

    private static func stableFNV1aHex(_ text: String) -> String {
        var hash: UInt64 = 14695981039346656037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return String(format: "%016llx", hash)
    }
}
