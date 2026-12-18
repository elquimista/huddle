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
    nonisolated private static let mxReplyRegex = CompatRegex(#"<mx-reply\b.*?</mx-reply\s*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    nonisolated private static let imgTagRegex = CompatRegex(#"<img\b[^>]*>"#, options: [.caseInsensitive, .dotMatchesLineSeparators])
    nonisolated private static let altAttrRegex = CompatRegex(#"\balt\s*=\s*(?:"([^"]*)"|'([^']*)')"#, options: [.caseInsensitive])
    nonisolated fileprivate static let listItemPrefixRegex = CompatRegex(#"( *)(•  |[0-9]{1,4}\. )"#)

    /// Nil if nothing's left.
    nonisolated static func copiedHTML(_ html: String) -> String? {
        var html = mxReplyRegex.replacing(in: html, with: "")
        html = imgTagRegex.replacing(in: html) { match in
            guard let alt = altAttrRegex.firstMatch(in: match.full) else { return "" }
            return alt.group(1) ?? alt.group(2) ?? ""
        }
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return "<meta charset=\"utf-8\">" + html
    }
}

/// Text selected in what Huddle shows (a message, a topic) and copied, by Copy or ⌘C, is the
/// text as it's drawn: rich text in its colours (white, in dark mode, so pasted into Word or Pages
/// on white it was invisible; black, in light mode, in a document that's dark), a quote's bar
/// ("▎") before each of its lines, a list's items indented with spaces, and a mention's name
/// padded for its pill. After a copy it's made what it says: its colours out, so wherever it's
/// pasted gives it its own; a quote indented (in plain text, "> " before its lines); a list's
/// items hanging from their bullets and numbers; a mention its name alone; and a hidden spoiler's
/// pill no link, as it opens nothing outside Huddle. Bold, italics, the code font and links stay.
@MainActor
final class CopiedSelection: NSObject {
    static let shared = CopiedSelection()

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
        Self.tidy(pasteboard)
        rewritten = pasteboard.changeCount
    }

    /// Rewrites the text copied on `pasteboard`, rich and plain, leaving whatever else is there.
    /// Only a copy of what's shown is rich text: the message field's own copies are plain.
    static func tidy(_ pasteboard: NSPasteboard) {
        guard let items = pasteboard.pasteboardItems, items.count == 1, let item = items.first,
              item.types.contains(.rtf) || item.types.contains(.rtfd) else { return }
        let rewritten = NSPasteboardItem()
        // Each kind under its own name: AppKit gives the old names ("NSStringPboardType", "NeXT
        // Rich Text Format v1.0 pasteboard type") from these, so the old text can't come back.
        for type in item.types where !type.rawValue.contains(" ") && type.rawValue.contains(".") {
            guard var data = item.data(forType: type) else { continue }
            switch type {
            case .rtf:
                if let text = NSAttributedString(rtf: data, documentAttributes: nil) {
                    let tidy = tidied(withoutColours(text))
                    data = tidy.rtf(from: NSRange(location: 0, length: tidy.length), documentAttributes: [:]) ?? data
                }
            case .rtfd:
                if let text = NSAttributedString(rtfd: data, documentAttributes: nil) {
                    let tidy = tidied(withoutColours(text))
                    data = tidy.rtfd(from: NSRange(location: 0, length: tidy.length), documentAttributes: [:]) ?? data
                }
            case .string:
                if let text = String(data: data, encoding: .utf8) { data = Data(tidied(text).utf8) }
            case NSPasteboard.PasteboardType("public.utf16-external-plain-text"):
                if let text = String(data: data, encoding: .utf16), let tidy = tidied(text).data(using: .utf16) {
                    data = tidy
                }
            default: break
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

    /// Plain text copied: a quote's lines begin "> ", and mentions are their names alone.
    nonisolated static func tidied(_ text: String) -> String {
        let result = NSMutableString(string: text)
        for match in quoteBars.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
            let depth = match.range.length / (MessageFormatter.quoteBar as NSString).length
            result.replaceCharacters(in: match.range, with: String(repeating: "> ", count: depth))
        }
        unpad(result)
        return result as String
    }

    /// Rich text copied: a quote indented rather than barred, a list's items hanging from their
    /// bullets and numbers, mentions their names alone, and a spoiler's or a mention's pill no link.
    nonisolated static func tidied(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        unpad(result.mutableString)
        result.enumerateAttribute(.link, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            let link = (value as? URL)?.absoluteString ?? value as? String
            if link?.hasPrefix(Spoiler.scheme + ":") == true || link?.hasPrefix(PersonLink.scheme + ":") == true
                || link?.hasPrefix(CollapsibleSection.scheme + ":") == true {
                result.removeAttribute(.link, range: range)
            }
        }
        let bar = MessageFormatter.quoteBar as NSString
        var starts: [Int] = []
        var location = 0
        while location < result.length {
            let paragraph = result.mutableString.paragraphRange(for: NSRange(location: location, length: 0))
            starts.append(paragraph.location)
            location = NSMaxRange(paragraph)
        }
        // From the end, so taking marks out doesn't move the paragraphs still to come.
        for start in starts.reversed() {
            var depth = 0
            while start + bar.length <= result.length,
                  result.mutableString.substring(with: NSRange(location: start, length: bar.length)) == bar as String {
                result.deleteCharacters(in: NSRange(location: start, length: bar.length))
                depth += 1
            }
            guard start < result.length else { continue }
            var level = 0
            var isItem = false
            let paragraph = result.mutableString.paragraphRange(for: NSRange(location: start, length: 0))
            let line = result.mutableString.substring(with: paragraph)
            if let item = MessageClipboard.listItemPrefixRegex.prefixMatch(in: line) {
                let indent = item.group(1) ?? ""
                let rawMarker = item.group(2) ?? ""
                level = indent.count / 4
                let marker = rawMarker.hasPrefix("•") ? "•" : String(rawMarker.dropLast())
                let length = (String(line[item.range]) as NSString).length
                result.replaceCharacters(in: NSRange(location: start, length: length), with: marker + "\t")
                isItem = true
            }
            guard depth > 0 || isItem else { continue }
            let style = (result.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle)?
                .mutableCopy() as? NSMutableParagraphStyle ?? NSMutableParagraphStyle()
            let indent = CGFloat(depth) * 18 + CGFloat(level) * 24
            style.firstLineHeadIndent = indent
            style.headIndent = isItem ? indent + 22 : indent
            if isItem { style.tabStops = [NSTextTab(textAlignment: .left, location: indent + 22)] }
            result.addAttribute(.paragraphStyle, value: style,
                                range: result.mutableString.paragraphRange(for: NSRange(location: start, length: 0)))
        }
        return result
    }

    /// The bars at a line's start, however many quotes deep.
    private nonisolated static let quoteBars = try! NSRegularExpression(
        pattern: "^(?:" + NSRegularExpression.escapedPattern(for: MessageFormatter.quoteBar) + ")+",
        options: .anchorsMatchLines)

    /// Takes the narrow spaces padding each pill's label out.
    private nonisolated static func unpad(_ text: NSMutableString) {
        let matches = MessageFormatter.paddedPill.matches(in: text as String, range: NSRange(location: 0, length: text.length))
        for match in matches.reversed() {
            text.deleteCharacters(in: NSRange(location: NSMaxRange(match.range) - 1, length: 1))
            text.deleteCharacters(in: NSRange(location: match.range.location, length: 1))
        }
    }
}
