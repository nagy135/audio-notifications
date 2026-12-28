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
    var active: Bool { releaseMute != nil }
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

enum MicrophoneActivity {
    // Read only Core Audio metadata, without opening a device or receiving samples.
    static func isInUse() async -> Bool {
        guard #available(macOS 14.2, *) else { return false }
        let system = AudioObjectID(kAudioObjectSystemObject)
        let processes = objects(system, kAudioHardwarePropertyProcessObjectList,
                                scope: kAudioObjectPropertyScopeGlobal)
        return hasExternalInput(
            processes, excluding: audioProcess(for: getpid()),
            isRecording: { flag($0, kAudioProcessPropertyIsRunningInput) },
            inputDevices: { objects($0, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput) },
            isRunning: { flag($0, kAudioDevicePropertyDeviceIsRunningSomewhere) }
        )
    }

    // Ignore our own mute tap. A helper can report running input with no device,
    // so only count a running device on that same process's input list.
    static func hasExternalInput(_ processes: [AudioObjectID], excluding own: AudioObjectID?,
                                 isRecording: (AudioObjectID) -> Bool,
                                 inputDevices: (AudioObjectID) -> [AudioObjectID],
                                 isRunning: (AudioObjectID) -> Bool) -> Bool {
        processes.contains { process in
            process != own && isRecording(process) && inputDevices(process).contains(where: isRunning)
        }
    }

    private static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope) -> [AudioObjectID] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let stride = MemoryLayout<AudioObjectID>.stride
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return Array(ids.prefix(Int(size) / stride))
    }

    private static func flag(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool {
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout.size(ofValue: running))
        var address = AudioObjectPropertyAddress(mSelector: selector,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        return AudioObjectGetPropertyData(object, &address, 0, nil, &size, &running) == noErr && running != 0
    }
}

@available(macOS 14.2, *)
private func audioProcess(for pid: pid_t) -> AudioObjectID? {
    var pid = pid
    var process = AudioObjectID(kAudioObjectUnknown)
    var size = UInt32(MemoryLayout.size(ofValue: process))
    var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslatePIDToProcessObject,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                     UInt32(MemoryLayout.size(ofValue: pid)), &pid, &size, &process) == noErr,
          process != kAudioObjectUnknown else { return nil }
    return process
}

@available(macOS 14.2, *)
private final class OtherAudioTap {
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var io: AudioDeviceIOProcID?

    func start() -> Bool {
        // Never tap everything if Core Audio can't identify our own playback process.
        guard let process = audioProcess(for: getpid()) else { return false }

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
