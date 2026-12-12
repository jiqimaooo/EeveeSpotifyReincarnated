import Foundation
import Orion
import UIKit
import ObjectiveC.runtime

private let karaokeObserverLock = NSLock()
private var registeredPlayerObjectIDs = Set<ObjectIdentifier>()
private let karaokeObserver = EeveeKaraokeObserver()

private func registerKaraokeObserverIfNeeded(on observable: AnyObject) {
    let identifier = ObjectIdentifier(observable)
    karaokeObserverLock.lock()
    let inserted = registeredPlayerObjectIDs.insert(identifier).inserted
    karaokeObserverLock.unlock()

    KaraokePlaybackTracker.shared.registerEsperantoPlayer(observable)
    guard inserted else { return }

    let addSel = NSSelectorFromString("addPlayerObserver:")
    if observable.responds(to: addSel) {
        writeDebugLog("[Karaoke] registering playback observer on SPTEsperantoPlayer")
        _ = observable.perform(addSel, with: karaokeObserver)
    }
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
    @objc func player(_ player: AnyObject, queueDidChange queue: AnyObject) {}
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
        let id = ObjectIdentifier(target)
        karaokeObserverLock.lock()
        let inserted = registeredPlayerObjectIDs.insert(id).inserted
        karaokeObserverLock.unlock()
        if inserted {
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
        if !didDumpStateObservable {
            didDumpStateObservable = true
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
