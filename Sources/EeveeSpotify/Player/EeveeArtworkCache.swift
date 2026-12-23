import Foundation
import UIKit

extension Notification.Name {
    static let eeveeArtworkCacheDidStore = Notification.Name("EeveeArtworkCacheDidStore")
}

/// Shared memory + persistent disk cache (`Library/Caches/EeveeArtworkCache`) for album artwork.
/// Deduplicates in-flight downloads, prefers higher-resolution cached versions, and persists across launches.
final class EeveeArtworkCache {
    static let shared = EeveeArtworkCache()

    private let memoryCache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 140
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private let ioQueue = DispatchQueue(label: "com.eevee.artwork.cache.io", qos: .utility)
    private let stateLock = NSLock()
    private var inFlightCallbacks: [String: [(UIImage?) -> Void]] = [:]
    private var didTrimDiskCache = false

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 20
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: cfg)
    }()

    private let cacheDirectory: URL?

    private init() {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        let dir = base?.appendingPathComponent("EeveeArtworkCache_v2", isDirectory: true)
        if let dir {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        self.cacheDirectory = dir

        let legacyDir = base?.appendingPathComponent("EeveeArtworkCache", isDirectory: true)
        ioQueue.async {
            if let legacyDir, FileManager.default.fileExists(atPath: legacyDir.path) {
                try? FileManager.default.removeItem(at: legacyDir)
            }
        }
        ioQueue.asyncAfter(deadline: .now() + 8.0) { [weak self] in
            self?.trimDiskCacheIfNeeded()
        }
    }

    /// Synchronously checks memory first, then persistent disk cache.
    func cachedImage(urlString: String?, trackId: String?) -> UIImage? {
        let keys = lookupKeys(urlString: urlString, trackId: trackId)
        for key in keys {
            if let mem = memoryCache.object(forKey: key as NSString) {
                return mem
            }
        }
        for key in keys {
            if let disk = readFromDiskSync(key: key) {
                for alias in keys {
                    memoryCache.setObject(disk, forKey: alias as NSString, cost: imageCost(disk))
                }
                return disk
            }
        }
        return nil
    }

    /// Stores an image in memory and persists it asynchronously to disk under all provided keys.
    /// Avoids overwriting a crisp high-res cached image with a low-res thumbnail.
    func store(_ image: UIImage, urlString: String?, trackId: String?, notify: Bool = false) {
        let keys = lookupKeys(urlString: urlString, trackId: trackId)
        guard !keys.isEmpty else { return }

        let newPixels = pixelDimension(image)
        var shouldWrite = false
        for key in keys {
            if let existing = memoryCache.object(forKey: key as NSString) {
                if newPixels >= pixelDimension(existing) {
                    memoryCache.setObject(image, forKey: key as NSString, cost: imageCost(image))
                    shouldWrite = true
                }
            } else {
                memoryCache.setObject(image, forKey: key as NSString, cost: imageCost(image))
                shouldWrite = true
            }
        }

        guard shouldWrite else { return }

        ioQueue.async { [weak self] in
            guard let self else { return }
            self.writeToDisk(image: image, keys: keys)
        }

        if notify {
            let primaryKey = keys[0]
            DispatchQueue.main.async {
                NotificationCenter.default.post(
                    name: .eeveeArtworkCacheDidStore,
                    object: nil,
                    userInfo: ["key": primaryKey]
                )
            }
        }
    }

    /// Loads artwork from memory -> persistent disk -> network (with retry & in-flight deduplication).
    func loadImage(urlString: String?, trackId: String?, completion: @escaping (UIImage?) -> Void) {
        let keys = lookupKeys(urlString: urlString, trackId: trackId)
        for key in keys {
            if let mem = memoryCache.object(forKey: key as NSString) {
                completion(mem)
                return
            }
        }

        ioQueue.async { [weak self] in
            guard let self else { return }
            for key in keys {
                if let disk = self.readFromDiskSync(key: key) {
                    for alias in keys {
                        self.memoryCache.setObject(disk, forKey: alias as NSString, cost: self.imageCost(disk))
                    }
                    DispatchQueue.main.async { completion(disk) }
                    return
                }
            }

            guard let resolvedURL = self.resolveDownloadURL(from: urlString) else {
                DispatchQueue.main.async { completion(nil) }
                return
            }

            let dedupKey = keys.first ?? resolvedURL.absoluteString
            self.stateLock.lock()
            if var existing = self.inFlightCallbacks[dedupKey] {
                existing.append(completion)
                self.inFlightCallbacks[dedupKey] = existing
                self.stateLock.unlock()
                return
            }
            self.inFlightCallbacks[dedupKey] = [completion]
            self.stateLock.unlock()

            self.downloadWithRetry(
                url: resolvedURL,
                dedupKey: dedupKey,
                urlString: urlString,
                trackId: trackId,
                attempt: 0
            )
        }
    }

    private func downloadWithRetry(
        url: URL,
        dedupKey: String,
        urlString: String?,
        trackId: String?,
        attempt: Int
    ) {
        let task = session.dataTask(with: url) { [weak self] data, response, error in
            guard let self else { return }
            if let data,
               let image = UIImage(data: data),
               let cg = image.cgImage,
               cg.width > 1, cg.height > 1 {
                self.store(image, urlString: urlString, trackId: trackId, notify: false)
                self.finishInFlight(dedupKey: dedupKey, image: image)
                return
            }

            // Retry once on transient network hiccup.
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            if attempt < 1 && (error != nil || statusCode >= 500 || statusCode == 429) {
                self.ioQueue.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                    self?.downloadWithRetry(
                        url: url,
                        dedupKey: dedupKey,
                        urlString: urlString,
                        trackId: trackId,
                        attempt: attempt + 1
                    )
                }
                return
            }

            self.finishInFlight(dedupKey: dedupKey, image: nil)
        }
        task.resume()
    }

    private func finishInFlight(dedupKey: String, image: UIImage?) {
        stateLock.lock()
        let callbacks = inFlightCallbacks.removeValue(forKey: dedupKey) ?? []
        stateLock.unlock()
        DispatchQueue.main.async {
            for cb in callbacks {
                cb(image)
            }
        }
    }

    private func lookupKeys(urlString: String?, trackId: String?) -> [String] {
        // When an authoritative image URL is known, key strictly by its canonical image ID so
        // rapid skips can never cross-contaminate one track's artwork onto another track.
        if let urlKey = AppleMusicPlayerPolicy.canonicalArtworkKey(from: urlString) {
            return [urlKey]
        }
        if let trkKey = AppleMusicPlayerPolicy.trackArtworkKey(trackId: trackId) {
            return [trkKey]
        }
        return []
    }

    private func resolveDownloadURL(from raw: String?) -> URL? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") {
            return URL(string: raw)
        }
        if raw.lowercased().hasPrefix("spotify:image:") {
            let id = String(raw.dropFirst("spotify:image:".count))
            guard !id.isEmpty else { return nil }
            return URL(string: "https://i.scdn.co/image/\(id)")
        }
        return nil
    }

    private func fileURL(for key: String) -> URL? {
        cacheDirectory?.appendingPathComponent("\(key).jpg", isDirectory: false)
    }

    private func readFromDiskSync(key: String) -> UIImage? {
        guard let path = fileURL(for: key),
              let data = try? Data(contentsOf: path),
              let image = UIImage(data: data),
              let cg = image.cgImage,
              cg.width > 1, cg.height > 1 else {
            return nil
        }
        return image
    }

    private func writeToDisk(image: UIImage, keys: [String]) {
        guard let jpeg = image.jpegData(compressionQuality: 0.88) else { return }
        for key in keys {
            guard let dest = fileURL(for: key) else { continue }
            if let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path),
               let existingSize = attrs[.size] as? Int,
               existingSize >= jpeg.count {
                // Keep existing higher-resolution file and just touch modification date for LRU.
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dest.path)
                continue
            }
            try? jpeg.write(to: dest, options: .atomic)
        }
    }

    private func trimDiskCacheIfNeeded() {
        guard !didTrimDiskCache, let dir = cacheDirectory else { return }
        didTrimDiskCache = true
        let fm = FileManager.default
        let resourceKeys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let urls = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: resourceKeys, options: .skipsHiddenFiles) else {
            return
        }
        let maxBytes: Int64 = 120 * 1024 * 1024
        var entries: [(url: URL, size: Int64, date: Date)] = []
        var total: Int64 = 0
        for url in urls {
            guard let vals = try? url.resourceValues(forKeys: Set(resourceKeys)) else { continue }
            let sz = Int64(vals.fileSize ?? 0)
            let dt = vals.contentModificationDate ?? .distantPast
            total += sz
            entries.append((url, sz, dt))
        }
        guard total > maxBytes else { return }
        entries.sort { $0.date < $1.date }
        let targetBytes: Int64 = 80 * 1024 * 1024
        for entry in entries where total > targetBytes {
            try? fm.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    private func pixelDimension(_ image: UIImage) -> CGFloat {
        if let cg = image.cgImage {
            return CGFloat(max(cg.width, cg.height))
        }
        return max(image.size.width, image.size.height) * image.scale
    }

    private func imageCost(_ image: UIImage) -> Int {
        if let cg = image.cgImage {
            return max(0, min(64 * 1024 * 1024, cg.bytesPerRow * cg.height))
        }
        let bytes = image.size.width * image.size.height * 4.0
        guard bytes.isFinite, bytes > 0 else { return 0 }
        return Int(min(bytes, Double(64 * 1024 * 1024)))
    }
}
