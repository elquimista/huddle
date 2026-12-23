import AppKit
import Perception

/// Formatting in a message field, from the Format menu or its keys (⌘B, ⌘I and the rest), as
/// other Mac apps format text: here written as the Markdown that's sent, round what's selected,
/// or round the cursor to type into. Again on what it formatted, it takes the formatting off.
@MainActor @Perceptible
final class ComposerFormat {
    static let shared = ComposerFormat()

    /// Whether a message field has the keyboard: the Format menu is for it then, and ⌘I is
    /// Italic rather than Room Info.
    private(set) var isComposing = false
    /// The draft key of the message field that has the keyboard.
    @PerceptionIgnored private var composing: String?
    /// The message fields: only these are formatted, not a search field or a sheet's.
    @PerceptionIgnored private let fields = NSHashTable<NSView>.weakObjects()

    /// Takes ⌘I in a message field (`register`).
    @PerceptionIgnored private var italicKey: Any?

    enum Style { case bold, italic, strikethrough, spoiler, code, codeBlock, link, heading, quote, bulletedList, numberedList }

    /// A message field: a text field, or macOS 12's text view (`messageEditor`).
    func register(_ field: NSView) {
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
            guard let editor = field.messageEditor, field.window?.firstResponder === editor else { return nil }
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
        // Hidden until clicked: "||" round it (MentionComposer's InlineSpoilers).
        case .spoiler: edit = toggle("|", count: 2, range: range, in: text)
        case .code:
            edit = text.substring(with: range).contains("\n") ? codeBlock(range: range, in: text)
                : toggle("`", count: 1, range: range, in: text)
        case .codeBlock: edit = fencedBlock(range: range, in: text)
        case .link: edit = link(range: range, in: text)
        case .heading: edit = heading(range: range, in: text)
        case .quote, .bulletedList, .numberedList: edit = lines(style, range: range, in: text)
        }
        perform(edit, in: editor)
    }

    static func perform(_ edit: Edit, in editor: NSTextView) {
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

    /// Code Block: the lines selected (the cursor's line, if nothing's selected and it has
    /// anything on it) fenced, each fence on a line of its own; or, an empty block to type into.
    /// Again on a block's lines, between their fences, it takes the fences off.
    static func fencedBlock(range: NSRange, in text: NSString) -> Edit {
        var touched = range
        if touched.length > 0, isNewline(at: NSMaxRange(touched) - 1, in: text) { touched.length -= 1 }
        let first = line(at: touched.location, in: text)
        let last = line(at: NSMaxRange(touched), in: text)
        let block = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        // Fenced already: a fence just above, and just below.
        if first.location > 0, NSMaxRange(last) < text.length {
            let above = line(at: first.location - 1, in: text)
            let below = line(at: NSMaxRange(last) + 1, in: text)
            if text.substring(with: above).hasPrefix("```"), text.substring(with: below) == "```" {
                let inner = text.substring(with: block)
                let whole = NSRange(location: above.location, length: NSMaxRange(below) - above.location)
                return Edit(range: whole, replacement: inner,
                            selection: NSRange(location: above.location, length: (inner as NSString).length))
            }
        }
        if block.length == 0 {
            let opens = "```\n"
            return Edit(range: block, replacement: opens + "\n```",
                        selection: NSRange(location: block.location + (opens as NSString).length, length: 0))
        }
        return codeBlock(range: block, in: text)
    }

    /// Heading on the lines selected (the cursor's line, if nothing's selected): "# " before
    /// each, in place of a heading of another size; or taken off, if each is a heading already.
    /// Blank lines stay blank. After a quote's ">"s, as a quoted heading is written.
    static func heading(range: NSRange, in text: NSString) -> Edit {
        var touched = range
        if touched.length > 0, isNewline(at: NSMaxRange(touched) - 1, in: text) { touched.length -= 1 }
        let first = line(at: touched.location, in: text)
        let last = line(at: NSMaxRange(touched), in: text)
        let block = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let lines = text.substring(with: block).components(separatedBy: "\n")
        func split(_ line: String) -> (quote: String, marks: Int, body: String) {
            let quote = lineStart(of: line).quote
            let rest = line.dropFirst(quote.count)
            let hashes = rest.prefix { $0 == "#" }
            let after = rest.dropFirst(hashes.count)
            guard (1...6).contains(hashes.count), after.first == " " || after.isEmpty else {
                return (quote, 0, String(rest))
            }
            return (quote, hashes.count, String(after.drop { $0 == " " }))
        }
        let parts = lines.map(split)
        let considered = lines.indices.filter { !lines[$0].allSatisfy(\.isWhitespace) || lines.count == 1 }
        let takesOff = considered.allSatisfy { parts[$0].marks > 0 }
        let changed = lines.indices.map { index -> String in
            guard considered.contains(index) else { return lines[index] }
            let part = parts[index]
            return takesOff ? part.quote + part.body : part.quote + "# " + part.body
        }
        let replacement = changed.joined(separator: "\n")
        let selection: NSRange
        if range.length == 0 {
            // The cursor stays in the text it was in.
            let moved = (changed[0] as NSString).length - (lines[0] as NSString).length
            let floor = takesOff ? (parts[0].quote as NSString).length : (parts[0].quote as NSString).length + 2
            let offset = max(floor, range.location - block.location + moved)
            selection = NSRange(location: block.location + min(offset, (changed[0] as NSString).length), length: 0)
        } else {
            selection = NSRange(location: block.location, length: (replacement as NSString).length)
        }
        return Edit(range: block, replacement: replacement, selection: selection)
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

    // MARK: Lists and quotes

    /// How a line of Markdown begins, as typed: its quote's ">"s, then a list item's bullet or
    /// number.
    struct LineStart: Equatable {
        /// A ">" for each level of quote, each with the space after it, if any: "> > ".
        var quote = ""
        /// Before a list item's bullet or number: how deep in the list it is.
        var indent = ""
        /// "- ", "* " or "+ ", or "1. " or "1) ", with the spaces after it; "" for no list item.
        var marker = ""
        var number: Int?

        var text: String { quote + indent + marker }
        var isListItem: Bool { !marker.isEmpty }
        var isBullet: Bool { isListItem && number == nil }

        /// The next item's marker: the same bullet, or the next number, as written.
        var nextMarker: String {
            guard let number else { return marker }
            return String(number + 1) + marker.drop { $0.isNumber }
        }
    }

    static func lineStart(of line: String) -> LineStart {
        var start = LineStart()
        var rest = Substring(line)
        while rest.first == ">" {
            var level = String(rest.removeFirst())
            if rest.first == " " { level.append(rest.removeFirst()) }
            start.quote += level
        }
        let indent = rest.prefix { $0 == " " || $0 == "\t" }
        rest = rest.dropFirst(indent.count)
        var marker: Substring
        if let bullet = rest.first, "-*+".contains(bullet) {
            marker = rest.prefix(1)
        } else {
            let digits = rest.prefix { $0.isASCII && $0.isNumber }
            let delimiter = rest.dropFirst(digits.count).first
            guard (1...9).contains(digits.count), delimiter == "." || delimiter == ")" else { return start }
            marker = rest.prefix(digits.count + 1)
            start.number = Int(digits)
        }
        // A space after it, or it's text: "-1", "**bold**", "1.5".
        let spaces = rest.dropFirst(marker.count).prefix { $0 == " " }
        guard !spaces.isEmpty else {
            start.number = nil
            return start
        }
        start.indent = String(indent)
        start.marker = String(marker) + spaces
        return start
    }

    /// What Shift-Return (or Option-Return) puts in at the cursor, on a line of a list or a
    /// quote: a line break and the next item's bullet or number, or the quote's ">"s, to carry
    /// it on. On an item (or a quoted line) with nothing in it, it ends the list (or the quote)
    /// instead: its marker comes off, and a blank line follows, as Markdown needs for what's
    /// typed after it not to join it. Nil anywhere else, and in code, for a plain line break.
    static func lineBreak(at range: NSRange, in text: NSString) -> Edit? {
        guard range.length == 0, range.location <= text.length else { return nil }
        let current = line(at: range.location, in: text)
        let content = text.substring(with: current)
        let start = lineStart(of: content)
        let startLength = (start.text as NSString).length
        guard !start.quote.isEmpty || start.isListItem, range.location - current.location >= startLength,
              !isInCodeBlock(current.location, in: text) else { return nil }
        let rest = (content as NSString).substring(from: startLength)
        guard rest.allSatisfy(\.isWhitespace) else {
            let carried = "\n" + start.quote + start.indent + start.nextMarker
            return Edit(range: range, replacement: carried,
                        selection: NSRange(location: range.location + (carried as NSString).length, length: 0))
        }
        // The item's marker off; or, a quoted line, its innermost ">".
        let kept = start.isListItem ? start.quote
            : String(start.quote[..<(start.quote.lastIndex(of: ">") ?? start.quote.startIndex)])
        // The blank line (in a quote, a ">" alone), unless there's nothing above to keep apart.
        let above = current.location > 0 ? text.substring(with: line(at: current.location - 1, in: text)) : ""
        var blank = kept
        while blank.last == " " { blank.removeLast() }
        let ended = above.allSatisfy { $0 == ">" || $0.isWhitespace } ? kept : blank + "\n" + kept
        return Edit(range: current, replacement: ended,
                    selection: NSRange(location: current.location + (ended as NSString).length, length: 0))
    }

    /// Quote, Bulleted List or Numbered List on the lines the selection is on (the cursor's line,
    /// if nothing's selected): put on, or taken off if every line has it already. A list's
    /// bullets or numbers go after a quote's ">"s, in place of the other kind's; numbers count
    /// from 1. Blank lines are quoted too, so the quote stays one; in a list they stay blank.
    static func lines(_ style: Style, range: NSRange, in text: NSString) -> Edit {
        var touched = range
        // A selection ending just after a line break isn't on the line after it.
        if touched.length > 0, isNewline(at: NSMaxRange(touched) - 1, in: text) { touched.length -= 1 }
        let first = line(at: touched.location, in: text)
        let last = line(at: NSMaxRange(touched), in: text)
        let block = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let lines = text.substring(with: block).components(separatedBy: "\n")
        let starts = lines.map(lineStart)
        func isBlank(_ line: String) -> Bool { line.allSatisfy(\.isWhitespace) }
        func has(_ start: LineStart) -> Bool {
            switch style {
            case .quote: !start.quote.isEmpty
            case .bulletedList: start.isBullet
            default: start.number != nil
            }
        }
        let allBlank = lines.allSatisfy(isBlank)
        let considered = lines.indices.filter { allBlank || !isBlank(lines[$0]) }
        let takesOff = considered.allSatisfy { has(starts[$0]) }
        var number = 0
        let changed = lines.indices.map { index -> String in
            let line = lines[index], start = starts[index]
            guard considered.contains(index) || (style == .quote && !takesOff) else { return line }
            let body = String(line.dropFirst(start.text.count))
            switch style {
            case .quote:
                guard !takesOff else {
                    // Its outermost level.
                    var quote = Substring(start.quote).dropFirst()
                    if quote.first == " " { quote = quote.dropFirst() }
                    return String(quote) + start.indent + start.marker + body
                }
                return isBlank(line) && !allBlank ? ">" + line : "> " + line
            case .bulletedList, .numberedList:
                if takesOff { return start.quote + body }
                if style == .bulletedList { return start.quote + start.indent + "- " + body }
                number += 1
                return start.quote + start.indent + "\(number). " + body
            default:
                return line
            }
        }
        let replacement = changed.joined(separator: "\n")
        let selection: NSRange
        if range.length == 0 {
            // The cursor stays in the text it was in, after the line's new start.
            let old = (starts[0].text as NSString).length
            let new = (lineStart(of: changed[0]).text as NSString).length
            let offset = max(new, range.location - block.location - old + new)
            selection = NSRange(location: block.location + min(offset, (changed[0] as NSString).length), length: 0)
        } else {
            selection = NSRange(location: block.location, length: (replacement as NSString).length)
        }
        return Edit(range: block, replacement: replacement, selection: selection)
    }

    // MARK: Code as typed

    /// Where macOS's "Add period with double-space" (Keyboard ▸ Text Input) has just put ". " in
    /// place of a space, in code: the change from `old` to `new`, if that's all it was and it's in
    /// a fenced block or between backticks, where it changes what the code says. Nil anywhere
    /// else, where the setting is the user's to have. It's the input system's own doing, as the
    /// second space is typed, and no switch of the field's turns it off: this is to undo it.
    static func doubleSpacePeriodInCode(from old: String, to new: String) -> NSRange? {
        let old = old as NSString, new = new as NSString
        guard new.length == old.length + 1, old.length > 0 else { return nil }
        // Most typing is at the end of the draft: step back from the end first so ordinary
        // keystrokes bail out in a couple of comparisons without scanning the whole message.
        var oldEnd = old.length, newEnd = new.length
        while oldEnd > 0, old.character(at: oldEnd - 1) == new.character(at: newEnd - 1) {
            oldEnd -= 1
            newEnd -= 1
        }
        if newEnd > 0 {
            let inserted = new.character(at: newEnd - 1)
            while oldEnd < old.length, newEnd < new.length, new.character(at: newEnd) == inserted {
                oldEnd += 1
                newEnd += 1
            }
        }
        let index = oldEnd
        guard index > 0, index < old.length, index + 1 < new.length,
              old.character(at: index) == 0x20,
              new.character(at: index) == 0x2E,
              new.character(at: index + 1) == 0x20,
              old.substring(to: index) == new.substring(to: index),
              isInCode(index, in: new) else { return nil }
        return NSRange(location: index, length: 2)
    }

    /// Whether `location` is in code: in a fenced block, or after an odd number of backticks on
    /// its line.
    nonisolated static func isInCode(_ location: Int, in text: NSString) -> Bool {
        let current = line(at: location, in: text)
        if isInCodeBlock(current.location, in: text) { return true }
        let before = text.substring(with: NSRange(location: current.location, length: location - current.location))
        return before.filter { $0 == "`" }.count % 2 == 1
    }

    /// Whether the line starting at `location` is inside a fenced block of code (```), whose
    /// lines are only what they say.
    nonisolated private static func isInCodeBlock(_ location: Int, in text: NSString) -> Bool {
        var inside = false
        for line in text.substring(to: location).split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
            let bare = line.drop { $0 == ">" || $0 == " " }
            if bare.hasPrefix("```") || bare.hasPrefix("~~~") { inside.toggle() }
        }
        return inside
    }

    /// The line `location` is on, without its line break.
    nonisolated private static func line(at location: Int, in text: NSString) -> NSRange {
        var start = 0, end = 0, contentsEnd = 0
        text.getLineStart(&start, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: location, length: 0))
        return NSRange(location: start, length: contentsEnd - start)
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
