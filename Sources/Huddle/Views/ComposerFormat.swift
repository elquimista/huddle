import AppKit
import Observation

/// Formatting in a message field, from the Format menu or its keys (⌘B, ⌘I and the rest), as
/// other Mac apps format text: here written as the Markdown that's sent, round what's selected,
/// or round the cursor to type into. Again on what it formatted, it takes the formatting off.
@MainActor @Observable
final class ComposerFormat {
    static let shared = ComposerFormat()

    /// Whether a message field has the keyboard: the Format menu is for it then, and ⌘I is
    /// Italic rather than Room Info.
    private(set) var isComposing = false
    /// The draft key of the message field that has the keyboard.
    @ObservationIgnored private var composing: String?
    /// The message fields: only these are formatted, not a search field or a sheet's.
    @ObservationIgnored private let fields = NSHashTable<NSTextField>.weakObjects()

    /// Takes ⌘I in a message field (`register`).
    @ObservationIgnored private var italicKey: Any?

    enum Style { case bold, italic, strikethrough, code, link }

    func register(_ field: NSTextField) {
        if !fields.contains(field) { fields.add(field) }
        // ⌘I in a message field is Italic, whatever the menus say yet: just after launch they
        // can be a moment behind, ⌘I still Room Info's.
        guard italicKey == nil else { return }
        italicKey = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers?.lowercased() == "i",
                  let editor = self.editor(in: event.window) else { return event }
            Self.apply(.italic, in: editor)
            return nil
        }
    }

    /// A message field (by its draft key) took the keyboard, or gave it up.
    func composer(_ key: String, isFocused: Bool) {
        if isFocused {
            composing = key
        } else if composing == key {
            composing = nil
        }
        if isComposing != (composing != nil) { isComposing = composing != nil }
    }

    func apply(_ style: Style) {
        guard let editor = editor() else { return }
        Self.apply(style, in: editor)
    }

    /// The message field being written in: in `window` if one's given, otherwise the key
    /// window's, or (Huddle not in front, as when the menu's used by Accessibility) the one
    /// there is.
    private func editor(in window: NSWindow? = nil) -> NSTextView? {
        let editing = fields.allObjects.compactMap { field -> NSTextView? in
            guard let editor = field.currentEditor() as? NSTextView, field.window?.firstResponder === editor else { return nil }
            return editor
        }
        if let window { return editing.first { $0.window === window } }
        return editing.first { $0.window?.isKeyWindow == true } ?? editing.first
    }

    static func apply(_ style: Style, in editor: NSTextView) {
        let text = editor.string as NSString
        let range = editor.selectedRange()
        guard NSMaxRange(range) <= text.length else { return }
        let edit: Edit
        switch style {
        case .bold: edit = toggle("*", count: 2, range: range, in: text)
        case .italic:
            // Either way of writing it comes off. Put on, it's "_", but "*" inside a word, where
            // Markdown doesn't take "_".
            let underscores = toggle("_", count: 1, range: range, in: text)
            let stars = toggle("*", count: 1, range: range, in: text)
            let inWord = isWordCharacter(before: range.location, in: text) || isWordCharacter(at: NSMaxRange(range), in: text)
            edit = underscores.removes ? underscores : stars.removes || inWord ? stars : underscores
        case .strikethrough: edit = toggle("~", count: 2, range: range, in: text)
        case .code:
            edit = text.substring(with: range).contains("\n") ? codeBlock(range: range, in: text)
                : toggle("`", count: 1, range: range, in: text)
        case .link: edit = link(range: range, in: text)
        }
        editor.insertText(edit.replacement, replacementRange: edit.range)
        editor.setSelectedRange(edit.selection)
        editor.scrollRangeToVisible(edit.selection)
    }

    /// Text to put in place of a range, and what to select afterwards.
    struct Edit: Equatable {
        var range: NSRange
        var replacement: String
        var selection: NSRange
        /// Whether it takes formatting off.
        var removes: Bool { (replacement as NSString).length < range.length }
    }

    /// `count` of `mark` round the selection (spaces at its ends left outside, where Markdown
    /// needs them), or taken off if they're there already: just outside it, or at its ends.
    static func toggle(_ mark: Character, count: Int, range: NSRange, in text: NSString) -> Edit {
        let selected = text.substring(with: range)
        let marks = String(repeating: mark, count: count)
        let length = (marks as NSString).length
        // Outside: as many marks as this, or (for "*") a run they're the odd one out of, as
        // "***" is bold and italic both.
        let before = run(of: mark, endingAt: range.location, in: text)
        let after = run(of: mark, startingAt: NSMaxRange(range), in: text)
        if before >= count, after >= count, mark != "*" || count == 2 || (before % 2 == 1 && after % 2 == 1) {
            let outer = NSRange(location: range.location - length, length: range.length + 2 * length)
            return Edit(range: outer, replacement: selected,
                        selection: NSRange(location: outer.location, length: range.length))
        }
        // At its ends.
        let inner = selected as NSString
        if inner.length >= 2 * length, selected.hasPrefix(marks), selected.hasSuffix(marks) {
            let unmarked = inner.substring(with: NSRange(location: length, length: inner.length - 2 * length))
            return Edit(range: range, replacement: unmarked,
                        selection: NSRange(location: range.location, length: (unmarked as NSString).length))
        }
        let trimmed = trimmingSpaces(range, in: text)
        let core = text.substring(with: trimmed)
        return Edit(range: trimmed, replacement: marks + core + marks,
                    selection: NSRange(location: trimmed.location + length, length: trimmed.length))
    }

    /// Lines of code: fenced, each fence on a line of its own.
    static func codeBlock(range: NSRange, in text: NSString) -> Edit {
        let selected = text.substring(with: range)
        let opens = range.location > 0 && !isNewline(at: range.location - 1, in: text) ? "\n```\n" : "```\n"
        let closes = NSMaxRange(range) < text.length && !isNewline(at: NSMaxRange(range), in: text) ? "\n```\n" : "\n```"
        let start = range.location + (opens as NSString).length
        return Edit(range: range, replacement: opens + selected + closes,
                    selection: NSRange(location: start, length: range.length))
    }

    /// The selection as a link's text. To a web address on the clipboard, if there is one;
    /// otherwise to "url", selected, to type or paste the address over.
    static func link(range: NSRange, in text: NSString,
                     clipboard: String? = NSPasteboard.general.string(forType: .string)) -> Edit {
        let trimmed = trimmingSpaces(range, in: text)
        let selected = text.substring(with: trimmed)
        let candidate = clipboard?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let address = URL(string: candidate).flatMap { url in
            ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil ? candidate : nil
        }
        if let address {
            let replacement = "[\(selected)](\(address))"
            // Nothing selected: the cursor where the link's text goes.
            let cursor = selected.isEmpty ? trimmed.location + 1 : trimmed.location + (replacement as NSString).length
            return Edit(range: trimmed, replacement: replacement, selection: NSRange(location: cursor, length: 0))
        }
        let shown = selected.isEmpty ? "text" : selected
        let replacement = "[\(shown)](url)"
        // Nothing selected: its text to type over first.
        let selection = selected.isEmpty ? NSRange(location: trimmed.location + 1, length: 4)
            : NSRange(location: trimmed.location + (shown as NSString).length + 3, length: 3)
        return Edit(range: trimmed, replacement: replacement, selection: selection)
    }

    // MARK: Reading the text

    private static func run(of mark: Character, endingAt index: Int, in text: NSString) -> Int {
        var count = 0
        while index - count - 1 >= 0, character(at: index - count - 1, in: text) == mark { count += 1 }
        return count
    }

    private static func run(of mark: Character, startingAt index: Int, in text: NSString) -> Int {
        var count = 0
        while index + count < text.length, character(at: index + count, in: text) == mark { count += 1 }
        return count
    }

    private static func trimmingSpaces(_ range: NSRange, in text: NSString) -> NSRange {
        var start = range.location, end = NSMaxRange(range)
        while start < end, character(at: start, in: text)?.isWhitespace == true { start += 1 }
        while end > start, character(at: end - 1, in: text)?.isWhitespace == true { end -= 1 }
        return NSRange(location: start, length: end - start)
    }

    private static func character(at index: Int, in text: NSString) -> Character? {
        guard index >= 0, index < text.length,
              let scalar = Unicode.Scalar(text.character(at: index)) else { return nil }
        return Character(scalar)
    }

    private static func isNewline(at index: Int, in text: NSString) -> Bool {
        character(at: index, in: text)?.isNewline == true
    }

    private static func isWordCharacter(at index: Int, in text: NSString) -> Bool {
        guard let character = character(at: index, in: text) else { return false }
        return character.isLetter || character.isNumber
    }

    private static func isWordCharacter(before index: Int, in text: NSString) -> Bool {
        isWordCharacter(at: index - 1, in: text)
    }
}
