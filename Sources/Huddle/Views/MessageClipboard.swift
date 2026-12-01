import AppKit

/// Copying messages: the text as it was written, and with it the formatting, as HTML, which
/// Notes, Mail, Pages, a web page's fields and Matrix apps paste as it looks. Pasted back into
/// Huddle, it's Markdown again, mentions and all (PastedText.swift).
@MainActor
enum MessageClipboard {
    /// The clipboard, or in the Dev build a pasteboard of its own that a test names
    /// (HUDDLE_DEV_PASTEBOARD), so tests needn't touch the clipboard.
    static var pasteboard: NSPasteboard { DevHooks.pasteboard ?? .general }

    /// Copies a message's text, with its formatting if it has any (`html`, as sent).
    static func copy(text: String, html: String?) {
        let pasteboard = pasteboard
        pasteboard.clearContents()
        if let html, let copied = copiedHTML(html) { pasteboard.setString(copied, forType: .html) }
        pasteboard.setString(text, forType: .string)
    }

    /// Copies text as it is: code, an ID.
    static func copy(_ text: String) {
        let pasteboard = pasteboard
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    /// A message's HTML as it's copied: without the quote of what it answers that some apps
    /// put before a reply (`<mx-reply>`), its pictures (which other apps can't load from a
    /// Matrix server) by their names, and saying it's UTF-8, as apps reading it need told.
    /// Nil if nothing's left.
    nonisolated static func copiedHTML(_ html: String) -> String? {
        var html = html.replacing(#/(?is)<mx-reply\b.*?</mx-reply\s*>/#, with: "")
        html = html.replacing(#/(?is)<img\b[^>]*>/#) { match in
            let tag = String(match.output)
            guard let alt = tag.firstMatch(of: #/(?i)\balt\s*=\s*(?:"([^"]*)"|'([^']*)')/#) else { return "" }
            return String(alt.output.1 ?? alt.output.2 ?? "")
        }
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return "<meta charset=\"utf-8\">" + html
    }
}

/// Text selected in what Huddle shows (a message, a topic) and copied, as Copy or ⌘C does it, is
/// rich text in the colours it's drawn in: white, in dark mode, which pasted into Word or Pages
/// on white was invisible (and black, in light mode, in a document that's dark). So after a copy,
/// the colours come out, the text's own and the washes behind code and mentions, and wherever
/// it's pasted gives it its own; bold, italics, the code font and links stay.
@MainActor
final class CopyWithoutColours: NSObject {
    static let shared = CopyWithoutColours()

    /// The clipboard as a menu action began, to know whether it copied anything.
    private var changeCount = 0
    /// The clipboard as this last left it, not to be rewritten again.
    private var rewritten = -1
    private var keyMonitor: Any?

    /// Copy from a menu (Edit, or a text's own), and ⌘C, however it reaches the text.
    func install() {
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(willSend(_:)), name: NSMenu.willSendActionNotification, object: nil)
        center.addObserver(self, selector: #selector(didSend(_:)), name: NSMenu.didSendActionNotification, object: nil)
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
               event.charactersIgnoringModifiers == "c" {
                let before = NSPasteboard.general.changeCount
                // Once the copy is done.
                DispatchQueue.main.async { self?.copied(since: before) }
            }
            return event
        }
    }

    @objc private func willSend(_ notification: Notification) {
        changeCount = NSPasteboard.general.changeCount
    }

    @objc private func didSend(_ notification: Notification) {
        guard let item = notification.userInfo?["MenuItem"] as? NSMenuItem,
              item.action == #selector(NSText.copy(_:)) || item.title == "Copy" else { return }
        copied(since: changeCount)
    }

    private func copied(since count: Int) {
        let pasteboard = NSPasteboard.general
        guard pasteboard.changeCount != count, pasteboard.changeCount != rewritten else { return }
        Self.takeColoursOut(of: pasteboard)
        rewritten = pasteboard.changeCount
    }

    /// Rewrites the rich text on `pasteboard` without its colours, leaving what else is there.
    static func takeColoursOut(of pasteboard: NSPasteboard) {
        guard let items = pasteboard.pasteboardItems, items.count == 1, let item = items.first,
              item.types.contains(.rtf) || item.types.contains(.rtfd) else { return }
        let rewritten = NSPasteboardItem()
        // Each kind under its own name: AppKit gives the old names ("NSStringPboardType", "NeXT
        // Rich Text Format v1.0 pasteboard type") from these, so the old rich text can't come back.
        for type in item.types where !type.rawValue.contains(" ") && type.rawValue.contains(".") {
            guard var data = item.data(forType: type) else { continue }
            if type == .rtf, let text = NSAttributedString(rtf: data, documentAttributes: nil) {
                let plain = withoutColours(text)
                data = plain.rtf(from: NSRange(location: 0, length: plain.length), documentAttributes: [:]) ?? data
            } else if type == .rtfd, let text = NSAttributedString(rtfd: data, documentAttributes: nil) {
                let plain = withoutColours(text)
                data = plain.rtfd(from: NSRange(location: 0, length: plain.length), documentAttributes: [:]) ?? data
            }
            rewritten.setData(data, forType: type)
        }
        pasteboard.clearContents()
        pasteboard.writeObjects([rewritten])
    }

    nonisolated static func withoutColours(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        let whole = NSRange(location: 0, length: result.length)
        for key: NSAttributedString.Key in [.foregroundColor, .backgroundColor, .underlineColor, .strikethroughColor, .strokeColor] {
            result.removeAttribute(key, range: whole)
        }
        return result
    }
}
