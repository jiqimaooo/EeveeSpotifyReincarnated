import MediaPlayer
import UIKit

/// Keeps the Apple Music fluid background & player cover in sync with the active track's artwork
/// across track switches, backed by persistent disk + memory caching and Spotify's native image loader.
final class AppleMusicAlbumArtProvider {
    private static var cachedTrackId: String?
    private static var cachedImage: UIImage?
    private static var cachedColors: [UIColor] = []

    private var currentTrackId: String?
    private var currentArtworkURL: String?
    private var lastArtworkSignature: UInt64 = 0
    private var retryGeneration: UInt64 = 0
    private var observers: [NSObjectProtocol] = []

    var onArtworkUpdated: ((UIImage?, [UIColor]) -> Void)?

    /// Synchronously resolves the current track's artwork from memory, persistent disk cache,
    /// MPNowPlayingInfoCenter, or Spotify's live mini player bar so frame 0 already shows real artwork.
    static func immediateArtworkForCurrentTrack() -> (image: UIImage, colors: [UIColor])? {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let trackId = snap.trackId
        if let trackId, trackId == cachedTrackId, let image = cachedImage {
            return (image, cachedColors)
        }
        if let persisted = EeveeArtworkCache.shared.cachedImage(urlString: snap.artworkURL, trackId: trackId) {
            let colors = AlbumArtColorExtractor.dominantColors(from: persisted, count: 4)
            cachedTrackId = trackId
            cachedImage = persisted
            cachedColors = colors
            return (persisted, colors)
        }
        guard let image = AlbumArtLocator.currentAlbumArt() else { return nil }
        EeveeArtworkCache.shared.store(image, urlString: snap.artworkURL, trackId: trackId, notify: false)
        let colors = AlbumArtColorExtractor.dominantColors(from: image, count: 4)
        cachedTrackId = trackId
        cachedImage = image
        cachedColors = colors
        return (image, colors)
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
        if skipInitialLoadIfAlreadySeeded,
           let trackId = snap.trackId,
           trackId == Self.cachedTrackId,
           let cached = Self.cachedImage {
            currentTrackId = trackId
            currentArtworkURL = snap.artworkURL
            lastArtworkSignature = Self.quickImageSignature(cached)
            return
        }
        refreshIfTrackChanged(force: true)
    }

    func refreshIfTrackChanged(force: Bool) {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let trackId = snap.trackId
        let artworkURL = snap.artworkURL
        let trackChanged = trackId != currentTrackId
        let urlArrivedLater = !trackChanged && currentArtworkURL == nil && artworkURL != nil
        guard force || trackChanged || urlArrivedLater else { return }

        currentTrackId = trackId
        currentArtworkURL = artworkURL
        retryGeneration &+= 1
        let generation = retryGeneration
        let expectDifferentImage = trackChanged && !force && lastArtworkSignature != 0

        // 1. Instant hit from shared memory + persistent disk cache (0ms for previously played/viewed tracks).
        if let persisted = EeveeArtworkCache.shared.cachedImage(urlString: artworkURL, trackId: trackId) {
            deliverImage(persisted, trackId: trackId, artworkURL: artworkURL, generation: generation)
            return
        }

        // 2. Concurrent high-res URL load (persists to disk on success).
        if let artworkURL {
            EeveeArtworkCache.shared.loadImage(urlString: artworkURL, trackId: trackId) { [weak self] image in
                guard let self, let image else { return }
                self.deliverImage(image, trackId: trackId, artworkURL: artworkURL, generation: generation)
            }
        }

        // 3. Concurrent MPNowPlayingInfoCenter & mini-bar polling with extended backoff.
        attemptLocalSources(
            generation: generation,
            attempt: 0,
            expectDifferentImage: expectDifferentImage,
            trackId: trackId,
            artworkURL: artworkURL
        )
    }

    private func handleCacheDidStore(_ notification: Notification) {
        guard let storedKey = notification.userInfo?["key"] as? String else { return }
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let urlKey = AppleMusicPlayerPolicy.canonicalArtworkKey(from: snap.artworkURL)
        let trkKey = AppleMusicPlayerPolicy.trackArtworkKey(trackId: snap.trackId)
        guard storedKey == urlKey || storedKey == trkKey else { return }
        if let image = EeveeArtworkCache.shared.cachedImage(urlString: snap.artworkURL, trackId: snap.trackId) {
            deliverImage(image, trackId: snap.trackId, artworkURL: snap.artworkURL, generation: retryGeneration)
        }
    }

    private func deliverImage(_ image: UIImage, trackId: String?, artworkURL: String?, generation: UInt64) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let signature = Self.quickImageSignature(image)
            let colors = AlbumArtColorExtractor.dominantColors(from: image, count: 4)
            EeveeArtworkCache.shared.store(image, urlString: artworkURL, trackId: trackId, notify: false)
            DispatchQueue.main.async {
                guard let self, generation == self.retryGeneration else { return }
                if signature != 0 && signature == self.lastArtworkSignature && Self.cachedTrackId == trackId {
                    return
                }
                self.lastArtworkSignature = signature
                Self.cachedTrackId = trackId
                Self.cachedImage = image
                Self.cachedColors = colors
                self.onArtworkUpdated?(image, colors)
            }
        }
    }

    private func attemptLocalSources(
        generation: UInt64,
        attempt: Int,
        expectDifferentImage: Bool,
        trackId: String?,
        artworkURL: String?
    ) {
        guard generation == retryGeneration else { return }

        let retryDelays: [TimeInterval] = [0.20, 0.50, 1.00, 1.80, 3.00, 5.00]
        let baselineSignature = lastArtworkSignature
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let image = AlbumArtLocator.currentAlbumArt()
            let signature = image.map { Self.quickImageSignature($0) } ?? 0

            let shouldRetry: Bool = {
                guard attempt < retryDelays.count else { return false }
                if image == nil { return true }
                if expectDifferentImage && signature == baselineSignature {
                    return true
                }
                return false
            }()

            let colors: [UIColor] = image.map { AlbumArtColorExtractor.dominantColors(from: $0, count: 4) } ?? []

            DispatchQueue.main.async {
                guard let self, generation == self.retryGeneration else { return }
                if let image, !expectDifferentImage || signature != self.lastArtworkSignature || attempt >= retryDelays.count {
                    EeveeArtworkCache.shared.store(image, urlString: artworkURL, trackId: trackId, notify: false)
                    self.lastArtworkSignature = signature
                    Self.cachedTrackId = trackId
                    Self.cachedImage = image
                    Self.cachedColors = colors
                    self.onArtworkUpdated?(image, colors)
                } else if image == nil && attempt == 0 {
                    self.onArtworkUpdated?(nil, [])
                }

                if shouldRetry {
                    let delay = retryDelays[attempt]
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.attemptLocalSources(
                            generation: generation,
                            attempt: attempt + 1,
                            expectDifferentImage: expectDifferentImage,
                            trackId: trackId,
                            artworkURL: artworkURL
                        )
                    }
                }
            }
        }
    }

    private static func quickImageSignature(_ image: UIImage) -> UInt64 {
        guard let cgImage = image.cgImage else { return 0 }
        let size = 8
        var data = [UInt8](repeating: 0, count: size * size * 4)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &data,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return UInt64(cgImage.width) ^ (UInt64(cgImage.height) << 16)
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var hash: UInt64 = 14695981039346656037
        for byte in data {
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        return hash
    }
}
