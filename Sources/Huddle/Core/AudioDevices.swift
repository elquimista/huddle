import CoreAudio
import Foundation
import Observation

/// One of the Mac's sound devices, as macOS names it: a microphone, or something sound plays
/// through.
struct AudioDevice: Hashable, Codable, Sendable {
    /// macOS's lasting name for it, the same each time it's plugged in.
    let uid: String
    /// What Sound settings calls it ("MacBook Pro Microphone", "AirPods Pro").
    let name: String
}

/// The Mac's microphones and speakers as they come and go, the ones macOS uses (Sound settings),
/// and the ones chosen for Huddle (Settings ▸ Audio, or a call's menu): calls, their sounds and
/// voice messages use those. A choice is this Mac's, not an account's, as Element keeps its own
/// on each device; one not plugged in is kept for when it is, macOS's used meanwhile.
@MainActor @Observable
final class AudioDevices {
    static let shared = AudioDevices()

    static let microphoneKey = "audioMicrophone"
    static let speakerKey = "audioSpeaker"

    private(set) var inputs: [AudioDevice] = []
    private(set) var outputs: [AudioDevice] = []
    private(set) var systemInput: AudioDevice?
    private(set) var systemOutput: AudioDevice?

    /// The microphone chosen, or nil for macOS's.
    var microphone: AudioDevice? {
        didSet {
            guard isReady, microphone != oldValue else { return }
            Self.save(microphone, key: Self.microphoneKey)
            changed()
        }
    }

    /// What sound plays through, or nil for macOS's.
    var speaker: AudioDevice? {
        didSet {
            guard isReady, speaker != oldValue else { return }
            Self.save(speaker, key: Self.speakerKey)
            changed()
        }
    }

    /// Read from macOS and the saved choices: from then on a change is saved and the calls
    /// told. (Not before: telling them reads `shared`, which is still being made.)
    @ObservationIgnored private var isReady = false

    /// The microphone to use now: the one chosen while it's plugged in, else macOS's.
    var microphoneInUse: AudioDevice? { Self.inUse(microphone, among: inputs, system: systemInput) }
    var speakerInUse: AudioDevice? { Self.inUse(speaker, among: outputs, system: systemOutput) }

    /// The chosen microphone's device while it's plugged in, for audio that would otherwise take
    /// macOS's; nil to leave it to macOS.
    var chosenInputID: AudioDeviceID? { chosenDevice(microphone, among: inputs) }
    var chosenOutputID: AudioDeviceID? { chosenDevice(speaker, among: outputs) }

    /// The chosen speaker while it's plugged in, for a sound to play through (NSSound's
    /// playbackDeviceIdentifier); nil for macOS's.
    var chosenSpeakerUID: String? {
        guard let speaker, outputs.contains(where: { $0.uid == speaker.uid }) else { return nil }
        return speaker.uid
    }

    private init() {
        microphone = Self.saved(Self.microphoneKey)
        speaker = Self.saved(Self.speakerKey)
        refresh()
        isReady = true
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                         kAudioHardwarePropertyDefaultOutputDevice] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { _, _ in
                MainActor.assumeIsolated { AudioDevices.shared.refresh() }
            }
        }
    }

    /// Read again from macOS, as a device comes or goes, or Sound settings changes.
    private func refresh() {
        let devices = Self.deviceIDs()
        let newInputs = devices.compactMap { Self.device($0, scope: kAudioObjectPropertyScopeInput) }
        let newOutputs = devices.compactMap { Self.device($0, scope: kAudioObjectPropertyScopeOutput) }
        let newSystemInput = Self.systemDevice(kAudioHardwarePropertyDefaultInputDevice).flatMap {
            Self.device($0, scope: kAudioObjectPropertyScopeInput)
        }
        let newSystemOutput = Self.systemDevice(kAudioHardwarePropertyDefaultOutputDevice).flatMap {
            Self.device($0, scope: kAudioObjectPropertyScopeOutput)
        }
        guard newInputs != inputs || newOutputs != outputs || newSystemInput != systemInput
                || newSystemOutput != systemOutput else { return }
        inputs = newInputs
        outputs = newOutputs
        systemInput = newSystemInput
        systemOutput = newSystemOutput
        if isReady { changed() }
    }

    /// The calls told, which take up the devices to use now.
    private func changed() {
        CallAudio.update()
    }

    private func chosenDevice(_ chosen: AudioDevice?, among devices: [AudioDevice]) -> AudioDeviceID? {
        guard let chosen, devices.contains(where: { $0.uid == chosen.uid }) else { return nil }
        return Self.deviceID(uid: chosen.uid)
    }

    // MARK: Choosing

    /// One of a menu's choices: macOS's own (no device), a device plugged in, or the one chosen
    /// while it isn't.
    struct Option: Hashable {
        let device: AudioDevice?
        let isConnected: Bool

        /// Picker tags: "" for macOS's.
        var tag: String { device?.uid ?? "" }

        func title(system: AudioDevice?) -> String {
            guard let device else { return system.map { "Same as System (\($0.name))" } ?? "Same as System" }
            return isConnected ? device.name : "\(device.name) (Not Connected)"
        }
    }

    /// What a menu offers: macOS's own first, then each device plugged in, and the one chosen
    /// after them if it isn't.
    nonisolated static func options(chosen: AudioDevice?, connected: [AudioDevice]) -> [Option] {
        var options = [Option(device: nil, isConnected: true)]
        options += connected.map { Option(device: $0, isConnected: true) }
        if let chosen, !connected.contains(where: { $0.uid == chosen.uid }) {
            options.append(Option(device: chosen, isConnected: false))
        }
        return options
    }

    /// The one chosen while it's plugged in (by the name it has now), else macOS's.
    nonisolated static func inUse(_ chosen: AudioDevice?, among devices: [AudioDevice], system: AudioDevice?) -> AudioDevice? {
        if let chosen, let connected = devices.first(where: { $0.uid == chosen.uid }) { return connected }
        return system
    }

    private static func saved(_ key: String) -> AudioDevice? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(AudioDevice.self, from: $0) }
    }

    private static func save(_ device: AudioDevice?, key: String) {
        if let device, let data = try? JSONEncoder().encode(device) {
            UserDefaults.standard.set(data, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    // MARK: Core Audio

    private static func address(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var address = address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    /// The device, if it has sound going that way (into the Mac for input, out for output) and
    /// isn't one macOS keeps out of sight.
    private static func device(_ id: AudioDeviceID, scope: AudioObjectPropertyScope) -> AudioDevice? {
        var streams = address(kAudioDevicePropertyStreams, scope: scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &size) == noErr, size > 0 else { return nil }
        var hidden = address(kAudioDevicePropertyIsHidden)
        var isHidden: UInt32 = 0
        size = UInt32(MemoryLayout<UInt32>.size)
        if AudioObjectGetPropertyData(id, &hidden, 0, nil, &size, &isHidden) == noErr, isHidden != 0 { return nil }
        guard let uid = string(kAudioDevicePropertyDeviceUID, of: id),
              let name = string(kAudioObjectPropertyName, of: id) else { return nil }
        return AudioDevice(uid: uid, name: name)
    }

    private static func string(_ selector: AudioObjectPropertySelector, of id: AudioObjectID) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }

    private static func systemDevice(_ selector: AudioObjectPropertySelector) -> AudioDeviceID? {
        var address = address(selector)
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != 0 else { return nil }
        return id
    }

    /// The device with this lasting name, while it's plugged in.
    nonisolated static func deviceID(uid: String) -> AudioDeviceID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyTranslateUIDToDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var name = uid as CFString
        var id = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = withUnsafeMutablePointer(to: &name) { qualifier in
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address,
                                       UInt32(MemoryLayout<CFString>.size), qualifier, &size, &id)
        }
        return status == noErr && id != kAudioObjectUnknown ? id : nil
    }
}
