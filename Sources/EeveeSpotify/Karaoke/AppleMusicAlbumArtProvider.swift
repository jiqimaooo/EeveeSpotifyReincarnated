import MediaPlayer
import UIKit

/// Keeps the Apple Music fluid background in sync with the active track's artwork across
/// track switches, with an in-memory cache for zero-flash first-frame presentation.
final class AppleMusicAlbumArtProvider {
    private static var cachedTrackId: String?
    private static var cachedImage: UIImage?
    private static var cachedColors: [UIColor] = []
    private static let remoteCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 16
        return cache
    }()

    private var currentTrackId: String?
    private var lastArtworkSignature: UInt64 = 0
    private var retryGeneration: UInt64 = 0
    private var observers: [NSObjectProtocol] = []
    private var activeURLTask: URLSessionDataTask?

    var onArtworkUpdated: ((UIImage?, [UIColor]) -> Void)?

    /// Synchronously resolves the current track's artwork from cache or MPNowPlayingInfoCenter
    /// so frame 0 of presentation already renders the real album colors instead of a purple fallback.
    static func immediateArtworkForCurrentTrack() -> (image: UIImage, colors: [UIColor])? {
        let snap = KaraokePlaybackTracker.shared.snapshot()
        let trackId = snap.trackId
        if let trackId, trackId == cachedTrackId, let image = cachedImage {
            return (image, cachedColors)
        }
        if let urlStr = snap.artworkURL,
           let cachedRemote = remoteCache.object(forKey: urlStr as NSString) {
            let colors = AlbumArtColorExtractor.dominantColors(from: cachedRemote, count: 4)
            cachedTrackId = trackId
            cachedImage = cachedRemote
            cachedColors = colors
            return (cachedRemote, colors)
        }
        guard let image = AlbumArtLocator.currentAlbumArt() else { return nil }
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
    }

    deinit {
        activeURLTask?.cancel()
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func start(skipInitialLoadIfAlreadySeeded: Bool = false) {
        if skipInitialLoadIfAlreadySeeded,
           let trackId = KaraokePlaybackTracker.shared.currentTrackId(),
           trackId == Self.cachedTrackId,
           let cached = Self.cachedImage {
            currentTrackId = trackId
            lastArtworkSignature = Self.quickImageSignature(cached)
            return
        }
        refreshIfTrackChanged(force: true)
    }

    func refreshIfTrackChanged(force: Bool) {
        let trackId = KaraokePlaybackTracker.shared.currentTrackId()
        let changed = trackId != currentTrackId
        guard force || changed else { return }

        currentTrackId = trackId
        retryGeneration &+= 1
        let generation = retryGeneration
        let expectDifferentImage = changed && !force && lastArtworkSignature != 0

        activeURLTask?.cancel()
        activeURLTask = nil

        if let artworkURLString = KaraokePlaybackTracker.shared.snapshot().artworkURL {
            fetchHighResArtwork(urlString: artworkURLString, trackId: trackId, generation: generation)
        }
        attemptLoad(generation: generation, attempt: 0, expectDifferentImage: expectDifferentImage)
    }

    private func fetchHighResArtwork(urlString: String, trackId: String?, generation: UInt64) {
        if let cached = Self.remoteCache.object(forKey: urlString as NSString) {
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let signature = Self.quickImageSignature(cached)
                let colors = AlbumArtColorExtractor.dominantColors(from: cached, count: 4)
                DispatchQueue.main.async {
                    guard let self, generation == self.retryGeneration else { return }
                    self.lastArtworkSignature = signature
                    Self.cachedTrackId = trackId
                    Self.cachedImage = cached
                    Self.cachedColors = colors
                    self.onArtworkUpdated?(cached, colors)
                }
            }
            return
        }
        guard let url = URL(string: urlString) else { return }
        let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let image = UIImage(data: data) else { return }
            Self.remoteCache.setObject(image, forKey: urlString as NSString)
            let signature = Self.quickImageSignature(image)
            let colors = AlbumArtColorExtractor.dominantColors(from: image, count: 4)
            DispatchQueue.main.async {
                guard let self, generation == self.retryGeneration else { return }
                self.lastArtworkSignature = signature
                Self.cachedTrackId = trackId
                Self.cachedImage = image
                Self.cachedColors = colors
                self.onArtworkUpdated?(image, colors)
            }
        }
        activeURLTask = task
        task.resume()
    }

    private func attemptLoad(generation: UInt64, attempt: Int, expectDifferentImage: Bool) {
        guard generation == retryGeneration else { return }

        let retryDelays: [TimeInterval] = [0.22, 0.55, 1.05, 1.8]
        let trackIdForRequest = currentTrackId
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
                    self.lastArtworkSignature = signature
                    Self.cachedTrackId = trackIdForRequest
                    Self.cachedImage = image
                    Self.cachedColors = colors
                    self.onArtworkUpdated?(image, colors)
                } else if image == nil && attempt == 0 {
                    self.onArtworkUpdated?(nil, [])
                }

                if shouldRetry {
                    let delay = retryDelays[attempt]
                    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                        self?.attemptLoad(
                            generation: generation,
                            attempt: attempt + 1,
                            expectDifferentImage: expectDifferentImage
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
