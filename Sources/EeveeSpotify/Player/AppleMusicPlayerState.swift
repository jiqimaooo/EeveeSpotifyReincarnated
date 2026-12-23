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
        switch current {
        case .off: return .context
        case .context: return .track
        case .track: return .off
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
}
