import AppKit

/// Pasting text into a message field (⌘V): text copied with its formatting comes in as the
/// Markdown it's sent as (PastedText.swift), and the people it mentions as mentions. Other text
/// the field pastes as it does; Paste and Match Style (⇧⌘V) pastes any as plain text.
@MainActor
enum ComposerPaste {
    /// Where pastes come from: the clipboard, or the Dev build's test pasteboard (MessageClipboard).
    static var pasteboard: NSPasteboard { MessageClipboard.pasteboard }

    /// Pastes what's copied into `editor`, formatted: the people it mentions, or nil for the
    /// field to paste it as text.
    static func paste(into editor: NSTextView, label: @escaping PastedText.Label) -> [PastedText.Mention]? {
        let text = editor.string as NSString
        let range = editor.selectedRange()
        // Into code, what's pasted is code too, as it was copied.
        guard NSMaxRange(range) <= text.length, !ComposerFormat.isInCode(range.location, in: text),
              let pasted = PastedText.read(from: pasteboard, label: label) else { return pastePlain(into: editor) }
        var markdown = pasted.markdown
        // A list, a quote or code starts a line of its own, and ends one.
        if pasted.startsWithBlock, range.location > 0, !isNewline(text.character(at: range.location - 1)) {
            markdown = "\n" + markdown
        }
        if pasted.endsWithBlock, NSMaxRange(range) < text.length, !isNewline(text.character(at: NSMaxRange(range))) {
            markdown += "\n\n"
        }
        editor.insertText(markdown, replacementRange: range)
        editor.scrollRangeToVisible(editor.selectedRange())
        return pasted.mentions
    }

    /// Text with no formatting: the field pastes it, except from the Dev build's own pasteboard,
    /// which it doesn't know.
    private static func pastePlain(into editor: NSTextView) -> [PastedText.Mention]? {
        guard let pasteboard = DevHooks.pasteboard else { return nil }
        if let text = pasteboard.string(forType: .string) {
            editor.insertText(text, replacementRange: editor.selectedRange())
        }
        return []
    }

    private static func isNewline(_ character: unichar) -> Bool {
        character == 0x0A || character == 0x0D
    }
}

/// Edit ▸ Paste and Match Style, just after Paste, as Mac apps have it (SwiftUI's Edit menu
/// leaves it out): what's copied as plain text, its formatting left behind, in whichever field
/// has the keyboard. Its key is ⇧⌘V, as in Slack, Chrome and Google Docs, being easier than
/// ⌥⇧⌘V for something done this often; ⌥⇧⌘V, other Mac apps' key for it, works in a message
/// field too.
@MainActor
final class PasteAndMatchStyle: NSObject, NSMenuItemValidation {
    static let shared = PasteAndMatchStyle()

    /// Puts the item in the Edit menu, and back whenever SwiftUI makes the menus (after launch,
    /// and again as what they hold changes): once it's done adding items, and as menus open.
    func install() {
        addItem()
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(menusMayHaveChanged(_:)), name: NSMenu.didAddItemNotification, object: nil)
        center.addObserver(self, selector: #selector(menusMayHaveChanged(_:)), name: NSMenu.didBeginTrackingNotification, object: nil)
    }

    private var isPending = false

    @objc private func menusMayHaveChanged(_ notification: Notification) {
        guard !isPending else { return }
        isPending = true
        DispatchQueue.main.async { [self] in
            isPending = false
            addItem()
        }
    }

    private func addItem() {
        let isPaste = { (item: NSMenuItem) in item.action == #selector(NSText.paste(_:)) || item.title == "Paste" }
        guard let menu = NSApp.mainMenu?.items.compactMap(\.submenu).first(where: { $0.items.contains(where: isPaste) }),
              !menu.items.contains(where: { $0.action == #selector(pasteAndMatchStyle(_:)) }),
              let paste = menu.items.firstIndex(where: isPaste) else { return }
        let item = NSMenuItem(title: "Paste and Match Style", action: #selector(pasteAndMatchStyle(_:)), keyEquivalent: "v")
        item.keyEquivalentModifierMask = [.command, .shift]
        item.target = self
        menu.insertItem(item, at: paste + 1)
        // SwiftUI makes the menu again as it first opens, leaving the item out, and it's put back
        // only once the menu shows, at the width it was laid out at without it: "Paste a…tch
        // Style". As wide as it is with the item from now on, which outlasts SwiftUI's remaking.
        menu.minimumWidth = max(menu.minimumWidth, menu.size.width)
    }

    @objc func pasteAndMatchStyle(_ sender: Any?) {
        if let editor = Self.editor { _ = Self.paste(into: editor) }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        Self.editor != nil && ComposerPaste.pasteboard.string(forType: .string) != nil
    }

    /// The field being written in.
    private static var editor: NSTextView? {
        let window = NSApp.keyWindow ?? MainWindow.window
        guard let editor = window?.firstResponder as? NSTextView, editor.isEditable else { return nil }
        return editor
    }

    /// Pastes what's copied into `editor` as plain text; false if there's no text to paste.
    static func paste(into editor: NSTextView) -> Bool {
        guard editor.isEditable, let text = ComposerPaste.pasteboard.string(forType: .string) else { return false }
        editor.insertText(text, replacementRange: editor.selectedRange())
        editor.scrollRangeToVisible(editor.selectedRange())
        return true
    }
}
