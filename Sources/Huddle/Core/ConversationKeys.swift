import AppKit
import Perception

/// An end of a conversation, to go to.
enum HistoryEnd: Equatable {
    case start
    /// As far back as is loaded: the server can't say where the start is, or won't show it.
    case startOfLoaded
    case newest
}

/// Home and End: to the very start of the conversation's history, and to its newest message; in
/// the Go menu too, as Jump to Beginning and Jump to Latest. And Page Up and Page Down: a
/// screenful back, or on.
///
/// They're the conversation's while a message is being written as well, which is nearly always:
/// Mac apps scroll with them, and leave the cursor where it is. Only a field of something else (a
/// search, the room's name) keeps them. With a thread open, whichever of the two is being written
/// in has them.
@MainActor @Perceptible
final class ConversationKeys {
    static let shared = ConversationKeys()

    enum Key: Equatable {
        case end(HistoryEnd)
        case page(towardNewest: Bool)
    }

    /// A conversation on screen, here only while it's shown.
    struct Place {
        let id: UUID
        let isThread: Bool
        /// Its message field.
        let field: ComposerFieldRef
        let press: (Key) -> Void
    }

    private(set) var places: [Place] = []

    /// A conversation has come on screen, or gone.
    func shows(_ place: Place?, in id: UUID) {
        guard place != nil || places.contains(where: { $0.id == id }) else { return }
        places.removeAll { $0.id == id }
        if let place { places.append(place) }
    }

    var hasConversation: Bool { places.contains { !$0.isThread } }

    /// The conversation the keys are for: the one whose message field has the keyboard, or the
    /// room's when nothing is being written (the keyboard in the room list, say, where a click on
    /// the room leaves it). Nil while something else is.
    func place(in window: NSWindow?) -> Place? {
        guard let text = window?.firstResponder as? NSTextView, text.isEditable else {
            return places.last { !$0.isThread }
        }
        // Letters still being put together (Japanese, say) have the keys themselves.
        // On macOS 12 the message field is a text view itself.
        guard !text.hasMarkedText(), let field: NSView = text is GrowingTextView ? text : text.delegate as? NSTextField else { return nil }
        // In a narrow window a thread's field lies over the room's: the one laid out as it is.
        return places.compactMap { place in place.field.distance(to: field).map { (place, $0) } }
            .min { $0.1 < $1.1 }?.0
    }

    /// Does what the key does; false if there's no conversation for it.
    @discardableResult
    func press(_ key: Key, in window: NSWindow?) -> Bool {
        guard let place = place(in: window) else { return false }
        place.press(key)
        return true
    }

    /// Chosen in the Go menu. A key that gets as far as the menu isn't for the conversation: it was
    /// left to whatever is over it, or beside it (`NavigationKeys`), which had no use for it.
    func chosen(_ end: HistoryEnd) {
        if let event = NSApp.currentEvent, event.type == .keyDown,
           Self.key(for: event.keyCode, event.modifierFlags) != nil { return }
        // Nor from under a panel over the conversation, such as the one for choosing files.
        guard NSApp.modalWindow == nil, let window = MainWindow.window, window.attachedSheet == nil else { return }
        press(.end(end), in: window)
    }

    /// Which of these a key is, if it's one, with nothing held down with it.
    static func key(for keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags) -> Key? {
        guard modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return nil }
        return switch keyCode {
        case 115: .end(.start)
        case 119: .end(.newest)
        case 116: .page(towardNewest: false)
        case 121: .page(towardNewest: true)
        default: nil
        }
    }
}
