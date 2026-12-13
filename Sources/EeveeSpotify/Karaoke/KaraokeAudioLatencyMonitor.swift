import Foundation
#if canImport(AVFoundation) && canImport(UIKit)
import AVFoundation
import UIKit
import EeveeSpotifyC
#endif

enum KaraokeAudioRouteKind: String, Equatable {
    case local
    case bluetooth
    case airPlay
}

struct KaraokeAudioLatencySnapshot: Equatable {
    let routeKind: KaraokeAudioRouteKind
    let portName: String
    let reportedOutputLatencySec: Double
    let ioBufferDurationSec: Double
    let appliedLatencySec: Double
    let isLocalAudioActive: Bool
}

/// Pure, platform-independent audio latency resolution policy so host-side unit tests
/// verify every AirPlay / Bluetooth / local / Spotify Connect decision path deterministically.
enum KaraokeAudioLatencyPolicy {
    /// Apple's AVAudioSession.outputLatency documentation notes that AirPlay introduces ~2.0s of
    /// buffering delay, yet CoreAudio under RemoteIO often reports only a tiny local buffer value.
    static let airPlayFallbackLatencySec: Double = 1.95
    static let airPlayReportedMinSec: Double = 0.45
    static let airPlayReportedMaxSec: Double = 3.50
    static let bluetoothMaxLatencySec: Double = 0.60
    static let bluetoothMinEffectiveSec: Double = 0.04
    static let remoteAudioIdleThresholdSec: Double = 3.0

    static func resolveLatencySeconds(
        routeKind: KaraokeAudioRouteKind,
        reportedOutputLatencySec: Double,
        ioBufferDurationSec: Double,
        isLocalAudioActive: Bool
    ) -> Double {
        guard isLocalAudioActive else { return 0.0 }

        let safeOutput = reportedOutputLatencySec.isFinite ? max(0.0, reportedOutputLatencySec) : 0.0
        let safeBuffer = ioBufferDurationSec.isFinite ? max(0.0, ioBufferDurationSec) : 0.0
        let totalReported = safeOutput + safeBuffer

        switch routeKind {
        case .local:
            return 0.0
        case .bluetooth:
            guard totalReported >= bluetoothMinEffectiveSec else { return 0.0 }
            return min(bluetoothMaxLatencySec, totalReported)
        case .airPlay:
            if totalReported >= airPlayReportedMinSec {
                return min(airPlayReportedMaxSec, totalReported)
            }
            return airPlayFallbackLatencySec
        }
    }

    static func isLocalAudioActive(
        audioProbeAvailable: Bool,
        isTrackPlaying: Bool,
        continuousPlayingSec: Double,
        secondsSinceLocalRender: Double
    ) -> Bool {
        guard audioProbeAvailable, isTrackPlaying else { return true }
        guard continuousPlayingSec >= remoteAudioIdleThresholdSec else { return true }
        return secondsSinceLocalRender < remoteAudioIdleThresholdSec
    }
}

#if canImport(AVFoundation) && canImport(UIKit)
/// Automatically tracks iOS AVAudioSession output route changes (AirPlay / HomePod, Bluetooth,
/// built-in speaker / wired headphones) and computes real-time output latency compensation
/// with zero user configuration switches required.
final class KaraokeAudioLatencyMonitor {
    static let shared = KaraokeAudioLatencyMonitor()

    private let lock = NSLock()
    private let sampleQueue = DispatchQueue(label: "com.eevee.karaoke.audio.latency.sample", qos: .utility)
    private var started = false
    private var refreshInFlight = false
    private var lastSampleUptime: TimeInterval = 0
    private var cachedRouteKind: KaraokeAudioRouteKind = .local
    private var cachedPortName: String = "Local"
    private var cachedReportedLatencySec: Double = 0.0
    private var cachedIoBufferSec: Double = 0.0
    private var lastLoggedSnapshot: KaraokeAudioLatencySnapshot?

    private static let refreshIntervalSec: TimeInterval = 0.75

    private init() {}

    func start() {
        lock.lock()
        let shouldStart = !started
        started = true
        lock.unlock()
        guard shouldStart else { return }

        let nc = NotificationCenter.default
        nc.addObserver(
            self,
            selector: #selector(handleAudioRouteOrSessionChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleAudioRouteOrSessionChange),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleAudioRouteOrSessionChange),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )

        scheduleRouteSampleRefresh(force: true)
    }

    @objc private func handleAudioRouteOrSessionChange() {
        scheduleRouteSampleRefresh(force: true)
    }

    /// Returns the effective audio output latency (seconds) to subtract from Spotify's
    /// RemoteIO decoder position so lyrics align with the speaker's actual acoustic output.
    func effectiveLatencySeconds(
        isTrackPlaying: Bool,
        continuousPlayingSec: Double,
        nowUptime: TimeInterval
    ) -> Double {
        let shouldRefresh: Bool
        lock.lock()
        shouldRefresh = !refreshInFlight && (!started || (nowUptime - lastSampleUptime) >= Self.refreshIntervalSec)
        lock.unlock()

        if shouldRefresh {
            scheduleRouteSampleRefresh(force: false, nowUptime: nowUptime)
        }

        let probeAvailable = EeveeSpeedPitchPitchAvailable()
        let secondsSinceRendered = EeveeSpeedPitchSecondsSinceAudioRendered()
        let localAudioActive = KaraokeAudioLatencyPolicy.isLocalAudioActive(
            audioProbeAvailable: probeAvailable,
            isTrackPlaying: isTrackPlaying,
            continuousPlayingSec: continuousPlayingSec,
            secondsSinceLocalRender: secondsSinceRendered
        )

        lock.lock()
        let routeKind = cachedRouteKind
        let portName = cachedPortName
        let reported = cachedReportedLatencySec
        let ioBuffer = cachedIoBufferSec
        let prevLogged = lastLoggedSnapshot
        lock.unlock()

        let applied = KaraokeAudioLatencyPolicy.resolveLatencySeconds(
            routeKind: routeKind,
            reportedOutputLatencySec: reported,
            ioBufferDurationSec: ioBuffer,
            isLocalAudioActive: localAudioActive
        )

        let snapshot = KaraokeAudioLatencySnapshot(
            routeKind: routeKind,
            portName: portName,
            reportedOutputLatencySec: reported,
            ioBufferDurationSec: ioBuffer,
            appliedLatencySec: applied,
            isLocalAudioActive: localAudioActive
        )

        let meaningfullyChanged: Bool = {
            guard let prev = prevLogged else { return routeKind != .local || applied > 0.001 }
            return prev.routeKind != snapshot.routeKind
                || prev.portName != snapshot.portName
                || prev.isLocalAudioActive != snapshot.isLocalAudioActive
                || abs(prev.appliedLatencySec - snapshot.appliedLatencySec) >= 0.025
        }()

        if meaningfullyChanged {
            lock.lock()
            lastLoggedSnapshot = snapshot
            lock.unlock()
            let repMs = reported.isFinite ? Int(round(max(0.0, min(reported, 60.0)) * 1000.0)) : 0
            let bufMs = ioBuffer.isFinite ? Int(round(max(0.0, min(ioBuffer, 60.0)) * 1000.0)) : 0
            let appMs = applied.isFinite ? Int(round(max(0.0, min(applied, 60.0)) * 1000.0)) : 0
            writeDebugLog(
                "[Karaoke][AudioLatency] route=\(routeKind.rawValue) port=\"\(portName)\" reported=\(repMs)ms ioBuffer=\(bufMs)ms applied=\(appMs)ms localAudio=\(localAudioActive)"
            )
        }

        return applied
    }

    private func scheduleRouteSampleRefresh(force: Bool, nowUptime: TimeInterval? = nil) {
        lock.lock()
        if refreshInFlight && !force {
            lock.unlock()
            return
        }
        refreshInFlight = true
        lock.unlock()

        sampleQueue.async { [weak self] in
            self?.refreshRouteSample(force: force, nowUptime: nowUptime)
        }
    }

    private func refreshRouteSample(force: Bool, nowUptime: TimeInterval? = nil) {
        defer {
            lock.lock()
            refreshInFlight = false
            lock.unlock()
        }
        let now = nowUptime ?? (Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000.0)
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs

        var resolvedKind: KaraokeAudioRouteKind = .local
        var resolvedName: String = outputs.first?.portName ?? "Local"

        for port in outputs {
            if port.portType == .airPlay {
                resolvedKind = .airPlay
                resolvedName = port.portName
                break
            }
            if port.portType == .bluetoothA2DP
                || port.portType == .bluetoothLE
                || port.portType == .bluetoothHFP {
                resolvedKind = .bluetooth
                resolvedName = port.portName
            }
        }

        let rawLatency = session.outputLatency
        let rawBuffer = session.ioBufferDuration
        let outputLatency = rawLatency.isFinite ? max(0.0, rawLatency) : 0.0
        let ioBuffer = rawBuffer.isFinite ? max(0.0, rawBuffer) : 0.0

        lock.lock()
        if force || (now - lastSampleUptime) >= Self.refreshIntervalSec {
            lastSampleUptime = now
            cachedRouteKind = resolvedKind
            cachedPortName = resolvedName
            cachedReportedLatencySec = outputLatency
            cachedIoBufferSec = ioBuffer
        }
        lock.unlock()
    }
}
#endif
