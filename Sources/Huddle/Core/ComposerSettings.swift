import Foundation

/// Element's settings for writing messages, which it keeps with each account (among its
/// settings in the account's data, `im.vector.web.settings`), so Huddle follows them and Element
/// follows what's set here (Settings ▸ Composing), as with typing notifications: Markdown, on
/// unless turned off; ⌘-Return to send, Return then starting a new line; emoticons typed as text
/// made emoji (TextEmoticons); something after a person picked to start a message (Element's
/// colon, but a dash here: "Bob - see you at 3", as "Bob:" reads as if Bob said what follows);
/// emoji suggested as their names are typed; and stickers beside emoji.
enum ComposerSetting: String, CaseIterable {
    case markdown = "MessageComposerInput.useMarkdown"
    case commandReturn = "MessageComposerInput.ctrlEnterToSend"
    case emoticons = "MessageComposerInput.autoReplaceEmoji"
    case leadingMention = "MessageComposerInput.insertTrailingColon"
    case emojiSuggestions = "MessageComposerInput.suggestEmoji"
    case stickers = "MessageComposerInput.showStickersButton"

    /// As Element has it until it's set.
    var defaultValue: Bool {
        switch self {
        case .commandReturn, .emoticons: false
        case .markdown, .leadingMention, .emojiSuggestions, .stickers: true
        }
    }
}

extension AccountSession {
    /// Whether messages are written in Markdown, or sent as typed (mentions and custom emoji
    /// still as they are).
    var usesMarkdown: Bool { composerSettings[.markdown] ?? ComposerSetting.markdown.defaultValue }
    /// Whether ⌘-Return sends and Return starts a new line, rather than Return sending.
    var sendsWithCommandReturn: Bool { composerSettings[.commandReturn] ?? ComposerSetting.commandReturn.defaultValue }
    /// Whether ":)" becomes 🙂 as it's typed.
    var replacesEmoticons: Bool { composerSettings[.emoticons] ?? ComposerSetting.emoticons.defaultValue }
    /// Whether a person picked to start a message is followed by " - ".
    var addsDashAfterLeadingMention: Bool {
        composerSettings[.leadingMention] ?? ComposerSetting.leadingMention.defaultValue
    }
    /// Whether emoji are suggested as their names are typed (":thu").
    var suggestsEmoji: Bool { composerSettings[.emojiSuggestions] ?? ComposerSetting.emojiSuggestions.defaultValue }
    /// Whether the message field's smiley offers stickers beside emoji.
    var showsStickers: Bool { composerSettings[.stickers] ?? ComposerSetting.stickers.defaultValue }

    /// Reads them from the account's own copy of its data, with the typing setting
    /// (followTypingSetting): one just changed here keeps its new value until sync brings it
    /// back, or for a minute.
    func readComposerSettings() async {
        guard let settings = try? await elementSettings() else { return }
        var read: [ComposerSetting: Bool] = [:]
        for setting in ComposerSetting.allCases {
            var value = settings[setting.rawValue] as? Bool ?? setting.defaultValue
            if let saved = composerSettingsSaved[setting] {
                if value == saved.value || Date.now.timeIntervalSince(saved.date) > 60 {
                    composerSettingsSaved[setting] = nil
                } else {
                    value = saved.value
                }
            }
            read[setting] = value
        }
        if read != composerSettings { composerSettings = read }
    }

    /// Changes one in the account's data, leaving the rest of Element's settings as they are.
    func setComposerSetting(_ setting: ComposerSetting, _ isOn: Bool) async throws {
        let before = composerSettings
        composerSettings[setting] = isOn
        composerSettingsSaved[setting] = (isOn, .now)
        do {
            var settings = try await elementSettings()
            settings[setting.rawValue] = isOn
            let json = try JSONSerialization.data(withJSONObject: settings)
            try await client.setAccountData(eventType: ElementSections.settingsEventType,
                                            content: String(decoding: json, as: UTF8.self))
        } catch {
            composerSettings = before
            composerSettingsSaved[setting] = nil
            throw error
        }
    }
}
