import Foundation
import Orion
import UIKit
import ObjectiveC.runtime

private let karaokeObserverLock = NSLock()
private var karaokeObserverTagKey: UInt8 = 0
private let karaokeObserver = EeveeKaraokeObserver()

private func markObserverRegistered(on object: AnyObject) -> Bool {
    karaokeObserverLock.lock()
    defer { karaokeObserverLock.unlock() }
    if objc_getAssociatedObject(object, &karaokeObserverTagKey) != nil {
        return false
    }
    objc_setAssociatedObject(object, &karaokeObserverTagKey, NSNumber(value: true), .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
    return true
}

private func registerKaraokeObserverIfNeeded(on observable: AnyObject) {
    let inserted = markObserverRegistered(on: observable)

    KaraokePlaybackTracker.shared.registerEsperantoPlayer(observable)
    guard inserted else { return }

    let addSel = NSSelectorFromString("addPlayerObserver:")
    if observable.responds(to: addSel) {
        writeDebugLog("[Karaoke] registering playback observer on SPTEsperantoPlayer")
        _ = observable.perform(addSel, with: karaokeObserver)
    }
    // Subscribe to Spotify's uncapped SPTPlayerQueue stream so Up Next displays the entire queue
    // rather than SPTPlayerState.future's 2-track observation cap.
    let addQueueSel = NSSelectorFromString("addPlayerQueueObserver:")
    if observable.responds(to: addQueueSel) {
        writeDebugLog("[Karaoke] registering full queue observer on SPTEsperantoPlayer")
        _ = observable.perform(addQueueSel, with: karaokeObserver)
    }
    KaraokePlaybackTracker.shared.refreshFullQueueIfNeeded()
}

@objc final class EeveeKaraokeObserver: NSObject {
    @objc func didChangeState(_ newState: AnyObject) {
        KaraokePlaybackTracker.shared.processStateChange(state: newState)
        DispatchQueue.main.async {
            KaraokeGestureTrigger.shared.attachIfNeeded()
        }
    }

    @objc func player(_ player: AnyObject, stateDidChange newState: AnyObject) {
        KaraokePlaybackTracker.shared.processStateChange(state: newState)
        DispatchQueue.main.async {
            KaraokeGestureTrigger.shared.attachIfNeeded()
        }
    }

    @objc func player(_ player: AnyObject, stateDidChange newState: AnyObject, fromState oldState: AnyObject) {
        KaraokePlaybackTracker.shared.processStateChange(state: newState)
        DispatchQueue.main.async {
            KaraokeGestureTrigger.shared.attachIfNeeded()
        }
    }

    @objc func player(_ player: AnyObject, didEncounterError error: AnyObject) {}
    @objc func player(_ player: AnyObject, didMoveToRelativeTrack relativeIndex: Int) {}
    @objc func player(_ player: AnyObject, queueDidChange queue: AnyObject) {
        KaraokePlaybackTracker.shared.processQueueChange(queue: queue)
    }
}

class KaraokePlayerServiceObserverHook: ClassHook<NSObject> {
    typealias Group = KaraokeGroup

    static var targetName: String {
        if NSClassFromString("SPTPlayerServiceImplementation") != nil {
            return "SPTPlayerServiceImplementation"
        }
        if NSClassFromString("_TtC17Player_CommonImpl30SPTPlayerServiceImplementation") != nil {
            return "_TtC17Player_CommonImpl30SPTPlayerServiceImplementation"
        }
        return "SPTPlayerServiceImplementation"
    }

    func addPlayerObserver(_ observer: AnyObject) {
        orig.addPlayerObserver(observer)
        if markObserverRegistered(on: target) {
            writeDebugLog("[Karaoke] registering playback observer on service")
            orig.addPlayerObserver(karaokeObserver)
        }
    }
}

struct KaraokeGroup: HookGroup {}

private var didDumpStateObservable = false

class KaraokeStateObservableProbeHook: ClassHook<NSObject> {
    typealias Group = KaraokeGroup
    static var targetName: String { KaraokePlayerServiceObserverHook.targetName }

    func provideStateObservable() -> AnyObject {
        let observable = orig.provideStateObservable()
        let shouldDump: Bool = {
            karaokeObserverLock.lock()
            defer { karaokeObserverLock.unlock() }
            if didDumpStateObservable { return false }
            didDumpStateObservable = true
            return true
        }()
        if shouldDump {
            karaokeDumpClassMethods("stateObservable", of: observable)
        }
        registerKaraokeObserverIfNeeded(on: observable)
        return observable
    }
}

func activateKaraokeHooks() {
    _ = LyricsLaunchSource.value
    let legacyName = "SPTPlayerServiceImplementation"
    let mangledName = "_TtC17Player_CommonImpl30SPTPlayerServiceImplementation"
    let resolvedClass: AnyClass? = NSClassFromString(legacyName) ?? NSClassFromString(mangledName)
    let resolvedName = resolvedClass.map { NSStringFromClass($0) }
    writeDebugLog("[Karaoke] activate: class=\(resolvedName ?? "<missing>")")
    KaraokeGroup().activate()
    activatePlaybackControllerCaptureIfNeeded()
    writeDebugLog("[Karaoke] hook group activated")

    if let resolvedClass = resolvedClass {
        karaokeDumpClassMethods("PlayerService(\(resolvedName ?? "?"))", ofClass: resolvedClass)
    }

    KaraokeAudioLatencyMonitor.shared.start()
    activateKaraokeFooterButton()
    activateNativeLyricsEntryHook()
}
