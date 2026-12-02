import Foundation

/// What's typed in a message field, as the HTML a Matrix message carries (its formatted body):
/// Markdown as CommonMark has it, with GitHub's tables, strikethrough and links, read by macOS's
/// own parser. Every message is read this way, whatever else it has (mentions, a picture it's the
/// caption of), so the same typing always looks the same.
///
/// A line break stays a line break, as in every Matrix client, rather than running the lines
/// together as Markdown otherwise would. HTML typed into a message is shown as typed, not obeyed.
enum MarkdownHTML {
    /// A mention, or a custom emoji, stands in the text as one of these while it's read, so no
    /// Markdown can take it apart: its number between two private-use characters, which are
    /// taken out of what was typed first.
    static let tokenStart: Character = "\u{E000}"
    static let tokenEnd: Character = "\u{E001}"

    static func token(_ index: Int) -> String { "\(tokenStart)\(index)\(tokenEnd)" }

    /// The HTML for `markdown`, or nil if it has no formatting: if its text, as typed, says all
    /// there is to it.
    /// - Parameter mention: the HTML for the mention (or custom emoji) numbered so; `literal`
    ///   where it stands in code or a link's text, where it can only be what was typed.
    static func html(from markdown: String, mention: (_ index: Int, _ literal: Bool) -> String = { _, _ in "" }) -> String? {
        let options = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)
        guard let parsed = try? AttributedString(markdown: markdown, options: options) else { return nil }
        // Only used while writing, which is over before this returns.
        return withoutActuallyEscaping(mention) { mention in write(parsed, from: markdown, mention: mention) }
    }

    private static func write(_ parsed: AttributedString, from markdown: String,
                              mention: @escaping (Int, Bool) -> String) -> String? {
        var writer = Writer(mention: mention)
        // Paragraphs are marked as such only where there's more than one thing in the message;
        // one paragraph on its own is just its text.
        let topLevel = Set(parsed.runs.map { $0.presentationIntent?.components.last?.identity ?? -1 })
        writer.marksParagraphs = topLevel.count > 1
        var shown = ""
        for run in parsed.runs {
            let text = String(parsed[run.range].characters)
            shown += text
            writer.add(text, intent: run.presentationIntent, inline: run.inlinePresentationIntent ?? [],
                       link: run.link, image: run.imageURL)
        }
        writer.closeAll()
        // Text the parser changed (a character escaped with "\", an entity) needs the HTML to say
        // what it reads as, though nothing else is formatted.
        let differs = shown.filter { !$0.isWhitespace } != markdown.filter { !$0.isWhitespace }
        return writer.formatted || differs ? writer.html : nil
    }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private struct Writer {
        let mention: (Int, Bool) -> String
        var marksParagraphs = false
        var html = ""
        /// Whether anything is formatted: a tag beyond paragraphs and line breaks.
        var formatted = false

        private typealias Block = PresentationIntent.IntentType
        /// The blocks the text is in now, outermost first.
        private var open: [Block] = []
        /// For each list item open: whether it has had a paragraph yet.
        private var itemHasText: [Bool] = []
        /// For each table open: its number of columns, and whether its body has begun.
        private var tables: [(columns: Int, bodyBegun: Bool)] = []
        /// The column the next cell in the row is in.
        private var nextColumn = 0

        init(mention: @escaping (Int, Bool) -> String) { self.mention = mention }

        mutating func add(_ text: String, intent: PresentationIntent?, inline: InlinePresentationIntent,
                          link: URL?, image: URL?) {
            let path = Array((intent?.components ?? []).reversed())
            var shared = 0
            while shared < open.count, shared < path.count, open[shared].identity == path[shared].identity { shared += 1 }
            while open.count > shared { close(open.removeLast()) }
            for index in path.indices.dropFirst(shared) {
                begin(path[index], next: path.indices.contains(index + 1) ? path[index + 1] : nil)
                open.append(path[index])
            }
            write(text, inline: inline, link: link, image: image)
        }

        mutating func closeAll() {
            while let last = open.popLast() { close(last) }
        }

        private var parent: PresentationIntent.Kind? { open.last?.kind }

        private mutating func begin(_ block: Block, next: Block?) {
            switch block.kind {
            case .paragraph:
                if case .listItem = parent {
                    // A list item's paragraphs are its lines: a second one goes on a line of its own.
                    if itemHasText.last == true { html += "<br>" }
                    if !itemHasText.isEmpty { itemHasText[itemHasText.count - 1] = true }
                } else if parent != nil || marksParagraphs {
                    html += "<p>"
                }
            case .header(let level):
                html += "<h\(level)>"
                formatted = true
            case .orderedList:
                // Numbered from where the typing started, "3." on.
                if case .listItem(let first)? = next?.kind, first != 1 {
                    html += "<ol start=\"\(first)\">"
                } else {
                    html += "<ol>"
                }
                formatted = true
            case .unorderedList:
                html += "<ul>"
                formatted = true
            case .listItem:
                html += "<li>"
                itemHasText.append(false)
            case .blockQuote:
                html += "<blockquote>"
                formatted = true
            case .codeBlock(let language):
                let language = language?.filter { $0.isLetter || $0.isNumber || "+-_#.".contains($0) } ?? ""
                html += language.isEmpty ? "<pre><code>" : "<pre><code class=\"language-\(language)\">"
                formatted = true
            case .thematicBreak:
                html += "<hr>"
                formatted = true
            case .table(let columns):
                html += "<table>"
                tables.append((columns.count, false))
                formatted = true
            case .tableHeaderRow:
                html += "<thead><tr>"
                nextColumn = 0
            case .tableRow:
                if let last = tables.indices.last, !tables[last].bodyBegun {
                    html += "<tbody>"
                    tables[last].bodyBegun = true
                }
                html += "<tr>"
                nextColumn = 0
            case .tableCell(let column):
                // A cell left empty has no text, so it comes to nothing here: it's put back.
                let tag = isHeaderRow ? "th" : "td"
                while nextColumn < column {
                    html += "<\(tag)></\(tag)>"
                    nextColumn += 1
                }
                html += "<\(tag)>"
                nextColumn = column + 1
            default:
                break
            }
        }

        /// Whether the row a cell is in, as it begins or ends, is the header's.
        private var isHeaderRow: Bool {
            if case .tableHeaderRow = parent { return true }
            return false
        }

        private mutating func close(_ block: Block) {
            switch block.kind {
            case .paragraph:
                if case .listItem = parent { break }
                if parent != nil || marksParagraphs { html += "</p>" }
            case .header(let level): html += "</h\(level)>"
            case .orderedList: html += "</ol>"
            case .unorderedList: html += "</ul>"
            case .listItem:
                html += "</li>"
                _ = itemHasText.popLast()
            case .blockQuote: html += "</blockquote>"
            case .codeBlock: html += "</code></pre>"
            case .table:
                if tables.popLast()?.bodyBegun == true { html += "</tbody>" }
                html += "</table>"
            case .tableHeaderRow:
                fillRow(with: "th")
                html += "</tr></thead>"
            case .tableRow:
                fillRow(with: "td")
                html += "</tr>"
            case .tableCell:
                html += isHeaderRow ? "</th>" : "</td>"
            default:
                break
            }
        }

        private mutating func fillRow(with tag: String) {
            guard let columns = tables.last?.columns else { return }
            while nextColumn < columns {
                html += "<\(tag)></\(tag)>"
                nextColumn += 1
            }
        }

        private mutating func write(_ text: String, inline: InlinePresentationIntent, link: URL?, image: URL?) {
            if open.contains(where: { if case .codeBlock = $0.kind { true } else { false } }) {
                html += withMentions(MarkdownHTML.escape(text), literal: true)
                return
            }
            if case .thematicBreak = parent { return }
            if inline.contains(.softBreak) || inline.contains(.lineBreak) {
                html += "<br>"
                return
            }
            if inline.contains(.inlineHTML) || inline.contains(.blockHTML) {
                // As typed, not as HTML.
                var typed = text
                while typed.last?.isNewline == true { typed.removeLast() }
                html += withMentions(MarkdownHTML.escape(typed), literal: true).replacingOccurrences(of: "\n", with: "<br>")
                return
            }
            let target = image ?? link
            // An address typed as it is needs no link: it is one wherever it's read.
            let bare = image == nil && link.map { Self.isBare(text, $0) } == true
            let literal = inline.contains(.code) || (target != nil && !bare)
            var piece = withMentions(MarkdownHTML.escape(text), literal: literal).replacingOccurrences(of: "\n", with: "<br>")
            if inline.contains(.code) { piece = "<code>\(piece)</code>" }
            if inline.contains(.strikethrough) { piece = "<del>\(piece)</del>" }
            if inline.contains(.emphasized) { piece = "<em>\(piece)</em>" }
            if inline.contains(.stronglyEmphasized) { piece = "<strong>\(piece)</strong>" }
            if let target, !bare {
                piece = "<a href=\"\(MarkdownHTML.escape(target.absoluteString))\">\(piece)</a>"
                formatted = true
            }
            if !inline.subtracting([.softBreak, .lineBreak]).isEmpty { formatted = true }
            html += piece
        }

        private static func isBare(_ text: String, _ link: URL) -> Bool {
            let target = link.absoluteString
            return text == target || "http://" + text == target || "mailto:" + text == target
        }

        /// `text` with each mention's token replaced by its HTML.
        private mutating func withMentions(_ text: String, literal: Bool) -> String {
            guard text.contains(MarkdownHTML.tokenStart) else { return text }
            var result = ""
            var index = text.startIndex
            while index < text.endIndex {
                let character = text[index]
                if character == MarkdownHTML.tokenStart,
                   let end = text[index...].firstIndex(of: MarkdownHTML.tokenEnd),
                   let number = Int(text[text.index(after: index)..<end]) {
                    let shown = mention(number, literal)
                    if shown.contains("<a ") || shown.contains("<img ") || shown.contains("<span ") { formatted = true }
                    result += shown
                    index = text.index(after: end)
                } else {
                    result.append(character)
                    index = text.index(after: index)
                }
            }
            return result
        }
    }
}
