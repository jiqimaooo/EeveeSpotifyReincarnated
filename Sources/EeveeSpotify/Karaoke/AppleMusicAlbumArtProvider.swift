import MediaPlayer
import UIKit

/// Keeps the Apple Music fluid background & player cover in sync with the active track's artwork
/// across track switches, strictly guarded against stale artwork from rapid next/previous skips.
final class AppleMusicAlbumArtProvider {
    private static let cacheLock = NSLock()
    private static var cachedTrackId: String?
    private static var cachedArtworkURL: String?
    private static var cachedImage: UIImage?
    private static var cachedColors: [UIColor] = []

    private static func readCachedSnapshot() -> (trackId: String?, artworkURL: String?, image: UIImage?, colors: [UIColor]) {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return (cachedTrackId, cachedArtworkURL, cachedImage, cachedColors)
    }

    private static func writeCachedSnapshot(trackId: String?, artworkURL: String?, image: UIImage, colors: [UIColor]) {
        cacheLock.lock()
        cachedTrackId = trackId
        cachedArtworkURL = artworkURL
        cachedImage = image
        cachedColors = colors
        cacheLock.unlock()
    }

    private var currentTrackId: String?
    private var currentArtworkURL: String?
    private var currentTrackTitle: String = ""
    private var lastDeliveredTrackId: String?
    private var lastDeliveredArtworkKey: String?
    private var retryGeneration: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    var onArtworkUpdated: ((UIImage?, [UIColor]) -> Void)?

    /// Synchronously resolves the current track's verified artwork from memory, persistent disk cache,
    /// or title-verified MPNowPlayingInfoCenter so frame 0 renders accurate album colors.
    static func immediateArtworkForCurrentTrack() -> (image: UIImage, colors: [UIColor])? {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let trackId = snap.trackId
        let cached = readCachedSnapshot()
        if let trackId, trackId == cached.trackId, snap.artworkURL == cached.artworkURL, let image = cached.image {
            return (image, cached.colors)
        }
        if let persisted = EeveeArtworkCache.shared.cachedImage(urlString: snap.artworkURL, trackId: trackId) {
            let colors = AlbumArtColorExtractor.dominantColors(from: persisted, count: 4)
            writeCachedSnapshot(trackId: trackId, artworkURL: snap.artworkURL, image: persisted, colors: colors)
            return (persisted, colors)
        }
        // Only accept MPNowPlayingInfoCenter when its title matches the current track (never cache stale art).
        if let verified = AlbumArtLocator.currentAlbumArt(matchingTitle: snap.trackTitle, allowUnverifiedFallback: false) {
            EeveeArtworkCache.shared.store(verified, urlString: snap.artworkURL, trackId: trackId, notify: false)
            let colors = AlbumArtColorExtractor.dominantColors(from: verified, count: 4)
            writeCachedSnapshot(trackId: trackId, artworkURL: snap.artworkURL, image: verified, colors: colors)
            return (verified, colors)
        }
        return nil
    }

    init() {
        observers.append(NotificationCenter.default.addObserver(
            forName: .eeveeKaraokePlaybackStateChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshIfTrackChanged(force: false)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .eeveeKaraokeLyricsChanged,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshIfTrackChanged(force: false)
        })
        observers.append(NotificationCenter.default.addObserver(
            forName: .eeveeArtworkCacheDidStore,
            object: nil,
            queue: .main
        ) { [weak self] note in
            self?.handleCacheDidStore(note)
        })
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func start(skipInitialLoadIfAlreadySeeded: Bool = false) {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let cached = Self.readCachedSnapshot()
        if skipInitialLoadIfAlreadySeeded,
           let trackId = snap.trackId,
           trackId == cached.trackId,
           snap.artworkURL == cached.artworkURL,
           cached.image != nil {
            currentTrackId = trackId
            currentArtworkURL = snap.artworkURL
            currentTrackTitle = snap.trackTitle
            lastDeliveredTrackId = trackId
            lastDeliveredArtworkKey = AppleMusicPlayerPolicy.canonicalArtworkKey(from: snap.artworkURL)
            return
        }
        refreshIfTrackChanged(force: true)
    }

    func refreshIfTrackChanged(force: Bool) {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let trackId = snap.trackId
        let artworkURL = snap.artworkURL
        let trackTitle = snap.trackTitle
        let trackChanged = trackId != currentTrackId
        let urlChanged = artworkURL != currentArtworkURL && artworkURL != nil
        let titleArrivedLater = !trackChanged && currentTrackTitle.isEmpty && !trackTitle.isEmpty
        guard force || trackChanged || urlChanged || titleArrivedLater else { return }

        currentTrackId = trackId
        currentArtworkURL = artworkURL
        currentTrackTitle = trackTitle
        retryGeneration &+= 1
        let generation = retryGeneration

        // 1. Instant hit from authoritative URL/track persistent disk + memory cache (0ms, never stale).
        if let persisted = EeveeArtworkCache.shared.cachedImage(urlString: artworkURL, trackId: trackId) {
            deliverImage(persisted, trackId: trackId, artworkURL: artworkURL, generation: generation, allowPersist: false)
            return
        }

        // 2. Authoritative network fetch by exact track artworkURL (100% bound to this track).
        if let artworkURL {
            EeveeArtworkCache.shared.loadImage(urlString: artworkURL, trackId: trackId) { [weak self] image in
                guard let self, let image else { return }
                self.deliverImage(image, trackId: trackId, artworkURL: artworkURL, generation: generation, allowPersist: false)
            }
        }

        // 3. Title-verified MPNowPlayingInfoCenter polling (rejects stale previous-track images).
        attemptVerifiedNowPlayingInfo(
            generation: generation,
            attempt: 0,
            trackId: trackId,
            artworkURL: artworkURL,
            expectedTitle: trackTitle
        )
    }

    private func handleCacheDidStore(_ notification: Notification) {
        guard let storedKey = notification.userInfo?["key"] as? String else { return }
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let urlKey = AppleMusicPlayerPolicy.canonicalArtworkKey(from: snap.artworkURL)
        let trkKey = AppleMusicPlayerPolicy.trackArtworkKey(trackId: snap.trackId)
        guard storedKey == urlKey || storedKey == trkKey else { return }
        if let image = EeveeArtworkCache.shared.cachedImage(urlString: snap.artworkURL, trackId: snap.trackId) {
            deliverImage(image, trackId: snap.trackId, artworkURL: snap.artworkURL, generation: retryGeneration, allowPersist: false)
        }
    }

    private func deliverImage(
        _ image: UIImage,
        trackId: String?,
        artworkURL: String?,
        generation: UInt64,
        allowPersist: Bool
    ) {
        let artKey = AppleMusicPlayerPolicy.canonicalArtworkKey(from: artworkURL)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let colors = AlbumArtColorExtractor.dominantColors(from: image, count: 4)
            if allowPersist {
                EeveeArtworkCache.shared.store(image, urlString: artworkURL, trackId: trackId, notify: false)
            }
            DispatchQueue.main.async {
                guard let self, generation == self.retryGeneration else { return }
                // Double-verify live track identity so delayed async completions never overwrite a newer skip.
                let liveTrackId = KaraokePlaybackTracker.shared.currentTrackId()
                if let trackId, let liveTrackId, trackId != liveTrackId {
                    return
                }
                if self.lastDeliveredTrackId == trackId && artKey != nil && self.lastDeliveredArtworkKey == artKey {
                    return
                }
                self.lastDeliveredTrackId = trackId
                self.lastDeliveredArtworkKey = artKey
                Self.writeCachedSnapshot(trackId: trackId, artworkURL: artworkURL, image: image, colors: colors)
                self.onArtworkUpdated?(image, colors)
            }
        }
    }

    private func attemptVerifiedNowPlayingInfo(
        generation: UInt64,
        attempt: Int,
        trackId: String?,
        artworkURL: String?,
        expectedTitle: String
    ) {
        guard generation == retryGeneration else { return }

        let retryDelays: [TimeInterval] = [0.18, 0.42, 0.85, 1.50, 2.50, 4.00]
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            // Strict title verification guarantees we NEVER accept previous-track artwork after a skip.
            let verifiedImage = AlbumArtLocator.currentAlbumArt(
                matchingTitle: expectedTitle,
                allowUnverifiedFallback: false
            )

            DispatchQueue.main.async {
                guard let self, generation == self.retryGeneration else { return }
                if let verifiedImage {
                    self.deliverImage(
                        verifiedImage,
                        trackId: trackId,
                        artworkURL: artworkURL,
                        generation: generation,
                        allowPersist: true
                    )
                    return
                }

                if attempt < retryDelays.count {
                    let delay = retryDelays[attempt]
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.attemptVerifiedNowPlayingInfo(
                            generation: generation,
                            attempt: attempt + 1,
                            trackId: trackId,
                            artworkURL: artworkURL,
                            expectedTitle: expectedTitle
                        )
                    }
                }
            }
        }
    }
}
