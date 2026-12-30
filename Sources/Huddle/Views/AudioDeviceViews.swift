import Perception
import SwiftUI

/// A choice of microphone or speaker (AudioDevices): macOS's own, as Sound settings has it, or
/// one of the Mac's. A pop-up in Settings ▸ Audio; checkmarked items in a call's menu.
struct AudioDevicePicker<Label: View>: View {
    enum Kind { case microphone, speaker }

    let kind: Kind
    @ViewBuilder let label: Label

    var body: some View { WithPerceptionTracking {
        let devices = AudioDevices.shared
        let chosen = kind == .microphone ? devices.microphone : devices.speaker
        let options = AudioDevices.options(chosen: chosen,
                                           connected: kind == .microphone ? devices.inputs : devices.outputs)
        let system = kind == .microphone ? devices.systemInput : devices.systemOutput
        GroupedPicker(selection: Binding(get: { chosen?.uid ?? "" }, set: { tag in
            let device = options.first { $0.tag == tag }?.device
            if kind == .microphone { devices.microphone = device } else { devices.speaker = device }
        })) {
            ForEach(options, id: \.self) { option in
                Text(option.title(system: system)).tag(option.tag)
                if option.device == nil, options.count > 1 { Divider() }
            }
        } label: {
            label
        }
    } }
}

/// A call's menu of microphones and speakers, on the strip at the foot of the room list: the
/// same choice as Settings ▸ Audio, taken up by the call at once.
struct CallAudioMenu: View {
    var body: some View { WithPerceptionTracking {
        if #available(macOS 14, *) {
            menu
                .menuStyle(.button)
                .buttonStyle(.plain)
        } else {
            // macOS 13 draws no more of a menu's label than its picture: the circle goes behind it.
            menu
                .menuStyle(.borderlessButton)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.1), in: Circle())
        }
    } }

    private var menu: some View {
        Menu {
            // Each a section of its own, headed by its name.
            AudioDevicePicker(kind: .microphone) { Text("Microphone") }
                .pickerStyle(.inline)
            AudioDevicePicker(kind: .speaker) { Text("Speaker") }
                .pickerStyle(.inline)
            Divider()
            AudioSettingsButton()
        } label: {
            Image(systemName: "speaker.wave.2.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 28, height: 28)
                .background(Color.primary.opacity(0.1), in: Circle())
                .contentShape(Circle())
        }
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Microphone and Speaker")
        .accessibilityLabel("Microphone and Speaker")
    }
}

/// Audio Settings…: Settings, at Audio.
private struct AudioSettingsButton: View {
    var body: some View { WithPerceptionTracking {
        if #available(macOS 14, *) {
            OpensSettings()
        } else {
            Button("Audio Settings…") {
                UserDefaults.standard.set(SettingsView.Tab.audio.rawValue, forKey: SettingsView.tabKey)
                // macOS 13's way to Settings: the app menu's own command.
                NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
            }
        }
    } }

    @available(macOS 14, *)
    private struct OpensSettings: View {
        @Environment(\.openSettings) private var openSettings

        var body: some View {
            Button("Audio Settings…") {
                UserDefaults.standard.set(SettingsView.Tab.audio.rawValue, forKey: SettingsView.tabKey)
                openSettings()
            }
        }
    }
}
