import AppKit
import AVFoundation
import CoreAudio
import UserNotifications

/// The sound Huddle's alerts make, chosen in Settings ▸ Notifications ▸ Sound: one of Huddle's own,
/// made for it (Scripts/make-sounds.swift), one of macOS's alert tones (the iPhone's, which Messages
/// offers), or none.
///
/// macOS plays an alert's sound by name, from the app or a Sounds folder; its tones are in neither,
/// and with more than one copy of Huddle on a Mac (builds, a download) it may look in the wrong
/// app. So the sound chosen is copied into ~/Library/Sounds, as "Huddle" or "Huddle Note" (16-bit
/// PCM, as alerts take), and the copy of the one before it taken away. Sound settings lists it
/// there too. The Dev build's copies are its own ("Huddle Dev Note").
struct AlertSound: Hashable, Identifiable, Sendable {
    enum Kind: String, Sendable { case none, huddle, tone }

    let kind: Kind
    /// What the menu calls it: "Huddle", "Bubble", "Note".
    let title: String
    /// The file it's made from: in Huddle, or in macOS's tone library.
    let source: URL?

    /// How it's kept in Settings: "none", "huddle:Bubble", "tone:Note".
    var id: String { kind == .none ? "none" : "\(kind.rawValue):\(title)" }

    static let none = AlertSound(kind: .none, title: "None", source: nil)

    /// Huddle's own, the first of them the default.
    static let huddle: [AlertSound] = [("Huddle", "Huddle"), ("Bubble", "Huddle Bubble"), ("Glint", "Huddle Glint")].map {
        AlertSound(kind: .huddle, title: $0.0, source: Bundle.main.url(forResource: $0.1, withExtension: "caf"))
    }

    private static let toneFolder = URL(fileURLWithPath:
        "/System/Library/PrivateFrameworks/ToneLibrary.framework/Versions/A/Resources/AlertTones", isDirectory: true)

    /// macOS's alert tones, A to Z: the iPhone's own (Note, Rebound…), and its Classic ones
    /// (Tri-Tone…). None where this macOS doesn't have them.
    static let tones = tones(in: ["Modern", "EncoreInfinitum"])
    static let classicTones = tones(in: ["Classic"])

    private static func tones(in folders: [String]) -> [AlertSound] {
        folders.flatMap { folder -> [AlertSound] in
            let files = (try? FileManager.default.contentsOfDirectory(
                at: toneFolder.appendingPathComponent(folder), includingPropertiesForKeys: nil)) ?? []
            return files.filter { ["m4r", "caf"].contains($0.pathExtension) }.map { file in
                // "Rebound-EncoreInfinitum.caf" is Rebound.
                let name = file.deletingPathExtension().lastPathComponent
                    .replacingOccurrences(of: "-EncoreInfinitum", with: "")
                return AlertSound(kind: .tone, title: name, source: file)
            }
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    static var all: [AlertSound] { [none] + huddle + tones + classicTones }

    // MARK: Chosen

    /// Where the choice is kept: its id.
    static let key = "notificationSoundChoice"
    /// The switch it replaced (Play sound), read once: off, the choice is None.
    private static let oldKey = NotificationSettings.soundKey

    static var defaultSound: AlertSound { huddle[0] }

    /// The sound chosen: Huddle's own unless another is, None if Play sound was off.
    static var chosen: AlertSound {
        let defaults = UserDefaults.standard
        guard let id = defaults.string(forKey: key) else {
            return defaults.object(forKey: oldKey) as? Bool == false ? none : defaultSound
        }
        return all.first { $0.id == id } ?? defaultSound
    }

    /// The sound for an alert, nil for none. Its copy is made as Huddle starts and as it's chosen
    /// (`prepare`); without one (it couldn't be made), macOS's own.
    static var forAlert: UNNotificationSound? {
        let sound = chosen
        guard sound.kind != .none else { return nil }
        guard FileManager.default.fileExists(atPath: soundsFolder.appendingPathComponent(sound.copyName(prefix: prefix) + ".caf").path)
        else { return .default }
        return UNNotificationSound(named: UNNotificationSoundName(sound.copyName(prefix: prefix) + ".caf"))
    }

    // MARK: The copy macOS plays

    static let soundsFolder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Sounds", isDirectory: true)
    static var prefix: String { AppEnvironment.isDev ? "Huddle Dev" : "Huddle" }

    /// Its copy's name in the Sounds folder: "Huddle", "Huddle Bubble", "Huddle Note".
    func copyName(prefix: String) -> String {
        kind == .huddle && title == "Huddle" ? prefix : "\(prefix) \(title)"
    }

    /// Every name a copy of this app's could have, so others it made can be taken away: not the
    /// release's taking the Dev build's away, or the other way round.
    static func copyNames(prefix: String) -> Set<String> {
        Set((huddle + tones + classicTones).map { $0.copyName(prefix: prefix) + ".caf" })
    }

    /// The chosen sound's copy made (as Huddle starts, and as one's chosen or alerts are turned
    /// on), and this app's others taken away: all of them while alerts are off, as the Dev build
    /// starts. Off the main thread: a tone is decoded.
    static func prepare() {
        let sound = NotificationSettings.isEnabled ? chosen : none
        let prefix = prefix
        DispatchQueue.global(qos: .utility).async {
            let fileManager = FileManager.default
            let keep = sound.kind == .none ? nil : sound.copyName(prefix: prefix) + ".caf"
            for name in copyNames(prefix: prefix) where name != keep {
                try? fileManager.removeItem(at: soundsFolder.appendingPathComponent(name))
            }
            guard let keep, let source = sound.source else { return }
            let copy = soundsFolder.appendingPathComponent(keep)
            // Again whenever its source is newer: a new Huddle with a new sound of its own.
            let made = (try? copy.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            let changed = (try? source.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
            if let made, let changed, made >= changed { return }
            do {
                try fileManager.createDirectory(at: soundsFolder, withIntermediateDirectories: true)
                try write(source, to: copy)
                if AppEnvironment.isDev { print("DEV_ALERT_SOUND made \(keep)"); fflush(stdout) }
            } catch {
                try? fileManager.removeItem(at: copy)
                if AppEnvironment.isDev { print("DEV_ALERT_SOUND failed \(keep): \(error)"); fflush(stdout) }
            }
        }
    }

    /// The sound as 16-bit PCM in a .caf, as alerts take it (a tone is AAC).
    private static func write(_ source: URL, to copy: URL) throws {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        let temporary = copy.deletingLastPathComponent().appendingPathComponent(".\(copy.lastPathComponent)")
        try? FileManager.default.removeItem(at: temporary)
        do {
            let output = try AVAudioFile(forWriting: temporary, settings: [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: format.sampleRate,
                AVNumberOfChannelsKey: format.channelCount, AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
            ], commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_384) else { throw CocoaError(.fileWriteUnknown) }
            while input.framePosition < input.length {
                try input.read(into: buffer)
                if buffer.frameLength == 0 { break }
                try output.write(from: buffer)
            }
        }
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.moveItem(at: temporary, to: copy)
    }

    // MARK: Hearing it

    /// Held while it plays: a sound let go of stops.
    @MainActor private static var playing: NSSound?

    /// Plays it, as it's chosen, through the device macOS plays alerts through (Sound settings ▸
    /// Play sound effects through), where its alerts will be heard.
    @MainActor func preview() {
        Self.playing?.stop()
        guard let source, !DevHooks.mutesAudio, let sound = NSSound(contentsOf: source, byReference: true) else { return }
        sound.playbackDeviceIdentifier = Self.alertDeviceUID()
        if sound.play() { Self.playing = sound }
    }

    /// The device macOS plays alerts and sound effects through.
    private static func alertDeviceUID() -> String? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return nil }
        address.mSelector = kAudioDevicePropertyDeviceUID
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid) == noErr else { return nil }
        return uid?.takeRetainedValue() as String?
    }
}
