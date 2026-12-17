import Foundation

/// Element's preferences that it keeps with each account (among its settings in the account's
/// data, `im.vector.web.settings`), so Huddle follows them and Element follows what's set here, as
/// with typing notifications. For writing (Settings ▸ Composing): Markdown, on unless turned off;
/// ⌘-Return to send, Return then starting a new line; emoticons typed as text made emoji
/// (TextEmoticons); something after a person picked to start a message (Element's colon, but a
/// dash here: "Bob - see you at 3", as "Bob:" reads as if Bob said what follows); emoji suggested
/// as their names are typed; and stickers beside emoji. For reading: blocks of code in messages
/// with their lines numbered, and long ones cut short until opened unless set to show in full
/// (Settings ▸ Composing ▸ Code Blocks, MessageCodeView); and chat effects, confetti and the like,
/// as messages bring them (Settings ▸ Notifications, ChatEffects.swift).
enum ElementPreference: String, CaseIterable {
    case markdown = "MessageComposerInput.useMarkdown"
    case commandReturn = "MessageComposerInput.ctrlEnterToSend"
    case emoticons = "MessageComposerInput.autoReplaceEmoji"
    case leadingMention = "MessageComposerInput.insertTrailingColon"
    case emojiSuggestions = "MessageComposerInput.suggestEmoji"
    case stickers = "MessageComposerInput.showStickersButton"
    case chatEffects = "showChatEffects"
    case codeLineNumbers = "showCodeLineNumbers"
    case expandedCode = "expandCodeByDefault"

    /// As Element has it until it's set.
    var defaultValue: Bool {
        switch self {
        case .commandReturn, .emoticons, .expandedCode: false
        case .markdown, .leadingMention, .emojiSuggestions, .stickers, .chatEffects, .codeLineNumbers: true
        }
    }
}

extension AccountSession {
    /// Whether messages are written in Markdown, or sent as typed (mentions and custom emoji
    /// still as they are).
    var usesMarkdown: Bool { elementPreferences[.markdown] ?? ElementPreference.markdown.defaultValue }
    /// Whether ⌘-Return sends and Return starts a new line, rather than Return sending.
    var sendsWithCommandReturn: Bool { elementPreferences[.commandReturn] ?? ElementPreference.commandReturn.defaultValue }
    /// Whether ":)" becomes 🙂 as it's typed.
    var replacesEmoticons: Bool { elementPreferences[.emoticons] ?? ElementPreference.emoticons.defaultValue }
    /// Whether a person picked to start a message is followed by " - ".
    var addsDashAfterLeadingMention: Bool {
        elementPreferences[.leadingMention] ?? ElementPreference.leadingMention.defaultValue
    }
    /// Whether emoji are suggested as their names are typed (":thu").
    var suggestsEmoji: Bool { elementPreferences[.emojiSuggestions] ?? ElementPreference.emojiSuggestions.defaultValue }
    /// Whether the message field's smiley offers stickers beside emoji.
    var showsStickers: Bool { elementPreferences[.stickers] ?? ElementPreference.stickers.defaultValue }
    /// Whether confetti and the like play across the conversation as messages bring them (and
    /// Reduce Motion is off).
    var showsChatEffects: Bool { elementPreferences[.chatEffects] ?? ElementPreference.chatEffects.defaultValue }
    /// How blocks of code in messages show: their lines numbered or not, and long ones in full
    /// or cut short until opened.
    var codeBlockPreferences: CodeBlockPreferences {
        CodeBlockPreferences(numbersLines: elementPreferences[.codeLineNumbers] ?? ElementPreference.codeLineNumbers.defaultValue,
                             showsInFull: elementPreferences[.expandedCode] ?? ElementPreference.expandedCode.defaultValue)
    }

    /// Reads them from the account's own copy of its data, with the typing setting
    /// (followTypingSetting): one just changed here keeps its new value until sync brings it
    /// back, or for a minute.
    func readElementPreferences() async {
        guard let settings = try? await elementSettings() else { return }
        applyElementPreferences(from: settings)
    }

    func applyElementPreferences(from settings: [String: Any]) {
        var read: [ElementPreference: Bool] = [:]
        for setting in ElementPreference.allCases {
            var value = settings[setting.rawValue] as? Bool ?? setting.defaultValue
            if let saved = elementPreferencesSaved[setting] {
                if value == saved.value || Date.now.timeIntervalSince(saved.date) > 60 {
                    elementPreferencesSaved[setting] = nil
                } else {
                    value = saved.value
                }
            }
            read[setting] = value
        }
        if read != elementPreferences { elementPreferences = read }
    }

    /// Changes one in the account's data, leaving the rest of Element's settings as they are.
    func setElementPreference(_ setting: ElementPreference, _ isOn: Bool) async throws {
        let before = elementPreferences
        elementPreferences[setting] = isOn
        elementPreferencesSaved[setting] = (isOn, .now)
        do {
            var settings = try await elementSettings()
            settings[setting.rawValue] = isOn
            let json = try JSONSerialization.data(withJSONObject: settings)
            try await client.setAccountData(eventType: ElementSections.settingsEventType,
                                            content: String(decoding: json, as: UTF8.self))
        } catch {
            elementPreferences = before
            elementPreferencesSaved[setting] = nil
            throw error
        }
    }
}

/// Element's two preferences for blocks of code in messages (MessageCodeView), as the account has
/// them: "Show line numbers in code blocks", on unless turned off; and "Expand code blocks by
/// default", off unless turned on.
struct CodeBlockPreferences: Equatable {
    var numbersLines = ElementPreference.codeLineNumbers.defaultValue
    var showsInFull = ElementPreference.expandedCode.defaultValue
}
