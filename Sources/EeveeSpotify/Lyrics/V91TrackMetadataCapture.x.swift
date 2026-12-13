import Orion
import UIKit
import MediaPlayer

private struct CapturedTrackSnapshot {
    let trackId: String
    let title: String
    let artist: String
}

private let capturedTrackLock = NSLock()
private var capturedTrackSnapshot: CapturedTrackSnapshot?

func getCapturedTrackMetadata(forTrackId trackId: String) -> (title: String, artist: String)? {
    capturedTrackLock.lock()
    defer { capturedTrackLock.unlock() }
    guard let snap = capturedTrackSnapshot, snap.trackId == trackId else { return nil }
    return (snap.title, snap.artist)
}

func setCapturedTrackMetadata(trackId: String, title: String?, artist: String?) {
    capturedTrackLock.lock()
    defer { capturedTrackLock.unlock() }
    if let title, let artist, !title.isEmpty, !artist.isEmpty {
        capturedTrackSnapshot = CapturedTrackSnapshot(trackId: trackId, title: title, artist: artist)
    } else if capturedTrackSnapshot?.trackId == trackId {
        capturedTrackSnapshot = nil
    }
}

func clearCapturedTrackMetadataIfMismatch(trackId: String) {
    capturedTrackLock.lock()
    defer { capturedTrackLock.unlock() }
    if capturedTrackSnapshot?.trackId != trackId {
        capturedTrackSnapshot = nil
    }
}

private final class TrackDetailsResultBox {
    private let lock = NSLock()
    private var value: (title: String, artist: String)?

    func set(_ result: (title: String, artist: String)?) {
        lock.lock()
        value = result
        lock.unlock()
    }

    func get() -> (title: String, artist: String)? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

// Function to fetch track details using Spotify API if we have a token
func fetchTrackDetails(trackId: String, token: String) -> (title: String, artist: String)? {
    guard let encodedId = trackId.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
          let url = URL(string: "https://api.spotify.com/v1/tracks/\(encodedId)") else { return nil }

    var request = URLRequest(url: url)
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.timeoutInterval = 3.0

    let resultBox = TrackDetailsResultBox()
    let semaphore = DispatchSemaphore(value: 0)

    let task = URLSession.shared.dataTask(with: request) { data, _, error in
        defer { semaphore.signal() }

        guard let data = data, error == nil else { return }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let name = json["name"] as? String,
           let artists = json["artists"] as? [[String: Any]],
           let firstArtist = artists.first,
           let artistName = firstArtist["name"] as? String {
            resultBox.set((name, artistName))
        }
    }

    task.resume()
    guard semaphore.wait(timeout: .now() + 3.0) == .success else {
        task.cancel()
        return nil
    }

    return resultBox.get()
}
