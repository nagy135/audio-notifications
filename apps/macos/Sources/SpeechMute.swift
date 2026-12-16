import Combine
import CoreAudio
import Foundation

@MainActor final class SpeechMute: ObservableObject {
    static var supported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    private let defaults: UserDefaults
    private var releaseMute: (() -> Void)?
    @Published private(set) var warning = ""
    @Published var enabled: Bool {
        didSet {
            defaults.set(enabled, forKey: "muteOtherAudio")
            if !enabled {
                end()
                warning = ""
            }
        }
    }

    init(defaults: UserDefaults) {
        self.defaults = defaults
        enabled = Self.supported && defaults.bool(forKey: "muteOtherAudio")
    }

    func begin() {
        guard enabled, releaseMute == nil, #available(macOS 14.2, *) else { return }
        let tap = OtherAudioTap()
        if tap.start() {
            releaseMute = { tap.stop() }
            warning = ""
        } else {
            tap.stop()
            warning = "Could not mute other apps. Check System Audio Recording access in Privacy & Security."
        }
    }

    func end() {
        releaseMute?()
        releaseMute = nil
    }
}

@available(macOS 14.2, *)
private final class OtherAudioTap {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var io: AudioDeviceIOProcID?

    func start() -> Bool {
        // Never tap everything if Core Audio can't identify our own playback process.
        var pid = getpid()
        var process = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout.size(ofValue: process))
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                         UInt32(MemoryLayout.size(ofValue: pid)), &pid, &size, &process) == noErr,
              process != kAudioObjectUnknown else { return false }

        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [process])
        description.name = "Audio Notifications"
        description.isPrivate = true
        // Core Audio restores the other processes as soon as the reader stops.
        description.muteBehavior = .mutedWhenTapped
        guard AudioHardwareCreateProcessTap(description, &tap) == noErr else { return false }
        let device: [String: Any] = [
            kAudioAggregateDeviceNameKey: description.name,
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString]]
        ]
        guard AudioHardwareCreateAggregateDevice(device as CFDictionary, &aggregate) == noErr else { return false }
        // No physical input or output. The callback discards every buffer without inspecting it.
        guard AudioDeviceCreateIOProcIDWithBlock(&io, aggregate, nil, { _, _, _, _, _ in }) == noErr,
              let io else { return false }
        return AudioDeviceStart(aggregate, io) == noErr
    }

    func stop() {
        if let io {
            AudioDeviceStop(aggregate, io)
            AudioDeviceDestroyIOProcID(aggregate, io)
            self.io = nil
        }
        if aggregate != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = kAudioObjectUnknown
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = kAudioObjectUnknown
        }
    }
}
