import AppKit

/// Text pasted into a message field with its formatting: what a web page, Notes, Mail, Pages or
/// another app puts on the pasteboard (HTML, or RTF where there's no HTML), written as the
/// Markdown a message is typed in (MarkdownHTML.swift), so it's sent as it was copied: bold,
/// italics, struck-out text, links, code, headings, lists, quotes and tables, and people linked
/// as Matrix apps link them as mentions. Fonts, sizes and colours stay behind, as they do in
/// every message.
///
/// Nil when there's nothing of that kind in it: it's pasted as the plain text it is then. So is a
/// line of code on its own, a word copied from Terminal or Xcode, rather than marked as code.
/// Lines of code are a code block.
enum PastedText {
    struct Result: Equatable {
        var markdown: String
        /// The people it mentions, each as the label it's written with.
        var mentions: [Mention] = []
        /// Whether it begins with something that has to start a line (a list, a quote, a heading,
        /// code), and ends with something that has to end one.
        var startsWithBlock = false
        var endsWithBlock = false
    }

    struct Mention: Equatable {
        /// How it's written: "@" and a name.
        let label: String
        let userID: String
        /// The person's name, as the link to them had it.
        let name: String
    }

    /// How a mention of someone (a user ID, and the name the link had) is to be written.
    typealias Label = (_ userID: String, _ name: String) -> String

    static func defaultLabel(_ userID: String, _ name: String) -> String { "@" + name }

    /// Larger than this, what's copied is pasted as text: reading it would hold up typing.
    static let longest = 2_000_000

    // MARK: Reading the pasteboard

    /// What's on `pasteboard`, as Markdown; nil if it has no formatting worth keeping.
    static func read(from pasteboard: NSPasteboard, label: @escaping Label = defaultLabel) -> Result? {
        // A link copied as a link pastes as its address.
        if let plain = pasteboard.string(forType: .string), isAddress(plain) { return nil }
        if let data = pasteboard.data(forType: .html), data.count <= longest {
            let html = pasteboard.string(forType: .html) ?? String(decoding: data, as: UTF8.self)
            return markdown(fromHTML: html, label: label)
        }
        if let data = pasteboard.data(forType: .rtf), data.count <= longest,
           let text = NSAttributedString(rtf: data, documentAttributes: nil) {
            return markdown(from: text, label: label)
        }
        if let data = pasteboard.data(forType: .rtfd), data.count <= longest,
           let text = NSAttributedString(rtfd: data, documentAttributes: nil) {
            return markdown(from: text, label: label)
        }
        return nil
    }

    /// Whether text is one web or email address, and nothing else.
    static func isAddress(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(where: \.isWhitespace), let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased() else { return false }
        return ["http", "https", "mailto", "matrix"].contains(scheme)
    }

    // MARK: What's read

    struct Style: Equatable {
        var bold = false
        var italic = false
        var strike = false
        var code = false
        /// Where it links to: an address with a scheme.
        var link: String?
        /// Whom it mentions, by user ID: a link to them.
        var mention: String?
    }

    struct Run: Equatable {
        var text: String
        var style: Style
    }

    indirect enum Block: Equatable {
        /// Separated from what's around it by a blank line, as a paragraph is.
        case paragraph([Run])
        /// A line of its own (a <div>'s, an RTF paragraph): lines one after another aren't spaced.
        case line([Run])
        case heading(Int, [Run])
        case list(ordered: Bool, start: Int, items: [[Block]])
        /// An item of a list known only by its depth (RTF, Word), put into lists before writing.
        case item(level: Int, ordered: Bool, [Run])
        case quote([Block])
        case code(String, language: String?)
        case rule
        case table([[[Run]]])

        /// Text alone: a paragraph or a line.
        var isText: Bool {
            switch self {
            case .paragraph, .line: true
            default: false
            }
        }

        var isEmptyLine: Bool {
            if case .line(let runs) = self { return runs.isEmpty }
            return false
        }

        var isLineOfText: Bool {
            if case .line(let runs) = self { return !PastedText.isBlank(runs) }
            return false
        }
    }

    // MARK: HTML

    static func markdown(fromHTML html: String, label: @escaping Label = defaultLabel) -> Result? {
        guard html.utf8.count <= longest else { return nil }
        var reader = HTMLReader()
        reader.walkChildren(of: HTMLNode.parse(html), Context())
        reader.flush()
        return finish(reader.blocks, label: label)
    }

    // MARK: RTF

    /// Rich text (RTF: TextEdit, Pages, Xcode, Terminal) as Markdown.
    static func markdown(from text: NSAttributedString, label: @escaping Label = defaultLabel) -> Result? {
        let string = text.string as NSString
        var blocks: [Block] = []
        var location = 0
        while location < string.length {
            let paragraph = string.paragraphRange(for: NSRange(location: location, length: 0))
            guard paragraph.length > 0 else { break }
            location = NSMaxRange(paragraph)
            var content = paragraph
            while content.length > 0, let scalar = Unicode.Scalar(string.character(at: NSMaxRange(content) - 1)),
                  CharacterSet.newlines.contains(scalar) {
                content.length -= 1
            }
            var runs = Self.runs(in: text, range: content)
            let style = text.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil) as? NSParagraphStyle
            if let lists = style?.textLists, let list = lists.last {
                dropMarker(from: &runs)
                blocks.append(.item(level: lists.count, ordered: isOrdered(list), runs))
            } else {
                blocks.append(.line(runs))
            }
        }
        return finish(blocks, label: label)
    }

    private static func runs(in text: NSAttributedString, range: NSRange) -> [Run] {
        var runs: [Run] = []
        let string = text.string as NSString
        text.enumerateAttributes(in: range) { attributes, range, _ in
            let piece = string.substring(with: range)
                .replacingOccurrences(of: "\u{FFFC}", with: "")       // a picture
                .replacingOccurrences(of: "\u{2028}", with: "\n")
                .replacingOccurrences(of: "\u{A0}", with: " ")
            guard !piece.isEmpty else { return }
            var style = Style()
            if let font = attributes[.font] as? NSFont {
                let traits = font.fontDescriptor.symbolicTraits
                style.bold = traits.contains(.bold)
                style.italic = traits.contains(.italic)
                style.code = traits.contains(.monoSpace) || isMonospaced(font.familyName ?? font.fontName)
            }
            if let strike = attributes[.strikethroughStyle] as? Int, strike != 0 { style.strike = true }
            if let link = attributes[.link] {
                let target = (link as? URL)?.absoluteString ?? link as? String
                if let target = target.flatMap(linkTarget) {
                    if let user = mentionedUser(target) { style.mention = user } else { style.link = target }
                }
            }
            append(Run(text: piece, style: style), to: &runs)
        }
        return runs
    }

    private static let rtfMarkerRegex = CompatRegex(#"^\t?[^\t\n]{0,12}\t"#)

    /// An RTF list's item starts with its marker, between tabs ("\t•\t"), which Markdown writes
    /// itself.
    private static func dropMarker(from runs: inout [Run]) {
        let text = runs.map(\.text).joined()
        guard let marker = Self.rtfMarkerRegex.firstMatch(in: text) else { return }
        var remaining = text.distance(from: text.startIndex, to: marker.range.upperBound)
        while remaining > 0, !runs.isEmpty {
            let count = runs[0].text.count
            if count <= remaining {
                remaining -= count
                runs.removeFirst()
            } else {
                runs[0].text.removeFirst(remaining)
                remaining = 0
            }
        }
    }

    private static func isOrdered(_ list: NSTextList) -> Bool {
        let marker = list.markerFormat.rawValue
        return !["disc", "circle", "square", "hyphen", "box", "check", "diamond"].contains { marker.contains($0) }
    }

    // MARK: Shared

    /// Adds a run, as part of the one before when they look the same.
    static func append(_ run: Run, to runs: inout [Run]) {
        guard !run.text.isEmpty else { return }
        if let last = runs.last, last.style == run.style {
            runs[runs.count - 1].text += run.text
        } else {
            runs.append(run)
        }
    }

    /// A link's address, if it's one to keep: one that says where it goes (not a page's own
    /// "/wiki/Thing" or "#section", which only mean something on that page), nor runs a script.
    static func linkTarget(_ href: String) -> String? {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let scheme = url.scheme?.lowercased(),
              !["javascript", "data", "file", "blob", "about", "vbscript"].contains(scheme) else { return nil }
        return trimmed
    }

    /// The person a link is to, as Matrix apps link someone they mention.
    static func mentionedUser(_ target: String) -> String? {
        let href = target.removingPercentEncoding ?? target
        var userID: String?
        if let range = href.range(of: "matrix.to/#/@") {
            userID = String(href[href.index(before: range.upperBound)...])
        } else if href.lowercased().hasPrefix("matrix:u/") {
            userID = "@" + href.dropFirst("matrix:u/".count)
        }
        guard let found = userID?.split(separator: "?").first.map(String.init),
              found.count > 3, found.dropFirst().contains(":") else { return nil }
        return found
    }

    static func isMonospaced(_ family: String) -> Bool {
        let name = family.lowercased()
        if name.contains("mono") && !name.contains("monotype") { return true }
        return ["courier", "menlo", "monaco", "consolas", "lucida console", "inconsolata", "fira code",
                "source code", "cascadia", "hack", "andale"].contains { name.contains($0) }
    }

    static func isBlank(_ runs: [Run]) -> Bool {
        runs.allSatisfy { $0.text.allSatisfy(\.isWhitespace) }
    }

    // MARK: Writing it out

    static func finish(_ blocks: [Block], label: @escaping Label) -> Result? {
        let blocks = tidy(codeLines(nest(blocks)))
        guard let first = blocks.first, let last = blocks.last else { return nil }
        // A line of code on its own pastes as it is.
        if blocks.count == 1, case .code(let text, _) = first, !text.contains("\n") { return nil }
        var writer = MarkdownWriter(label: label)
        var markdown = writer.lines(blocks).joined(separator: "\n")
        guard writer.formatted else { return nil }
        while markdown.hasPrefix("\n") { markdown.removeFirst() }
        while markdown.hasSuffix("\n") { markdown.removeLast() }
        guard !markdown.isEmpty else { return nil }
        return Result(markdown: markdown, mentions: writer.mentions,
                      startsWithBlock: !first.isText, endsWithBlock: !last.isText)
    }

    /// Items known by their depth, as the lists they make.
    static func nest(_ blocks: [Block]) -> [Block] {
        var result: [Block] = []
        var items: [(level: Int, ordered: Bool, runs: [Run])] = []
        func endItems() {
            if !items.isEmpty { result += lists(items[...]) }
            items = []
        }
        for block in blocks {
            switch block {
            case .item(let level, let ordered, let runs): items.append((level, ordered, runs))
            case .quote(let inner):
                endItems()
                result.append(.quote(nest(inner)))
            default:
                endItems()
                result.append(block)
            }
        }
        endItems()
        return result
    }

    private static func lists(_ items: ArraySlice<(level: Int, ordered: Bool, runs: [Run])>) -> [Block] {
        guard let level = items.map(\.level).min() else { return [] }
        var result: [Block] = []
        var ordered = false
        var entries: [[Block]] = []
        var deeper: [(level: Int, ordered: Bool, runs: [Run])] = []
        func endDeeper() {
            guard !deeper.isEmpty else { return }
            if entries.isEmpty { entries.append([]) }
            entries[entries.count - 1] += lists(deeper[...])
            deeper = []
        }
        for item in items {
            if item.level > level {
                deeper.append(item)
                continue
            }
            endDeeper()
            if !entries.isEmpty, item.ordered != ordered {
                result.append(.list(ordered: ordered, start: 1, items: entries))
                entries = []
            }
            if entries.isEmpty { ordered = item.ordered }
            entries.append([.line(item.runs)])
        }
        endDeeper()
        if !entries.isEmpty { result.append(.list(ordered: ordered, start: 1, items: entries)) }
        return result
    }

    /// Lines all in code (a code font, or <code>) one after another, as one block of code: how a
    /// document or rich text has it, where HTML would have had <pre>.
    static func codeLines(_ blocks: [Block]) -> [Block] {
        var result: [Block] = []
        var code: [String] = []
        func endCode() {
            while code.last?.isEmpty == true { code.removeLast() }
            if !code.isEmpty { result.append(.code(code.joined(separator: "\n"), language: nil)) }
            code = []
        }
        for block in blocks {
            switch block {
            case .line(let runs) where isBlank(runs) && !code.isEmpty:
                code.append("")
            case .line(let runs) where isAllCode(runs), .paragraph(let runs) where isAllCode(runs):
                code.append(runs.map(\.text).joined())
            case .quote(let inner):
                endCode()
                result.append(.quote(codeLines(inner)))
            case .list(let ordered, let start, let items):
                endCode()
                result.append(.list(ordered: ordered, start: start, items: items.map(codeLines)))
            default:
                endCode()
                result.append(block)
            }
        }
        endCode()
        return result
    }

    private static func isAllCode(_ runs: [Run]) -> Bool {
        runs.contains { $0.style.code && !$0.text.allSatisfy(\.isWhitespace) }
            && runs.allSatisfy { ($0.style.code && $0.style.link == nil) || $0.text.allSatisfy(\.isWhitespace) }
    }

    /// Nothing left empty; an empty line only between two lines of text, one at a time (other
    /// blocks have a blank line between them anyway).
    static func tidy(_ blocks: [Block]) -> [Block] {
        var result: [Block] = []
        for block in blocks {
            var block = block
            switch block {
            case .quote(let inner):
                let inner = tidy(inner)
                guard !inner.isEmpty else { continue }
                block = .quote(inner)
            case .list(let ordered, let start, let items):
                let items = items.map { tidy($0).filter { !$0.isEmptyLine } }.filter { !$0.isEmpty }
                guard !items.isEmpty else { continue }
                block = .list(ordered: ordered, start: start, items: items)
            case .heading(_, let runs), .paragraph(let runs):
                guard !isBlank(runs) else { continue }
            case .line(let runs) where isBlank(runs):
                guard result.last?.isLineOfText == true else { continue }
                block = .line([])
            case .table(let rows):
                guard !rows.isEmpty else { continue }
            default: break
            }
            if result.last?.isEmptyLine == true, !block.isLineOfText { result.removeLast() }
            result.append(block)
        }
        while result.last?.isEmptyLine == true { result.removeLast() }
        return result
    }
}

// MARK: - Markdown

private struct MarkdownWriter {
    let label: PastedText.Label
    var mentions: [PastedText.Mention] = []
    /// Whether anything is formatted: otherwise the text is pasted as it is.
    var formatted = false

    init(label: @escaping PastedText.Label) {
        self.label = label
    }

    mutating func lines(_ blocks: [PastedText.Block]) -> [String] {
        var result: [String] = []
        var previous: PastedText.Block?
        for block in blocks {
            let lines = self.lines(block)
            guard !lines.isEmpty else { continue }
            if let previous, !(Self.isLine(previous) && Self.isLine(block)) { result.append("") }
            result += lines
            previous = block
        }
        return result
    }

    private static func isLine(_ block: PastedText.Block) -> Bool {
        if case .line = block { return true }
        return false
    }

    private mutating func lines(_ block: PastedText.Block) -> [String] {
        switch block {
        case .line(let runs), .paragraph(let runs), .item(_, _, let runs):
            return inline(runs)
        case .heading(let level, let runs):
            let text = inline(runs).filter { !$0.isEmpty }.joined(separator: " ")
            guard !text.isEmpty else { return [] }
            formatted = true
            return [String(repeating: "#", count: min(max(level, 1), 6)) + " " + text]
        case .list(let ordered, let start, let items):
            formatted = true
            var result: [String] = []
            for (number, item) in items.enumerated() {
                let marker = ordered ? "\(start + number). " : "- "
                let indent = String(repeating: " ", count: marker.count)
                var inner: [String] = []
                for child in item { inner += lines(child) }
                guard let first = inner.first, !first.isEmpty else {
                    result.append(String(marker.dropLast()))
                    result += inner.dropFirst().map { $0.isEmpty ? "" : indent + $0 }
                    continue
                }
                result.append(marker + first)
                result += inner.dropFirst().map { $0.isEmpty ? "" : indent + $0 }
            }
            return result
        case .quote(let blocks):
            let inner = lines(blocks)
            guard !inner.isEmpty else { return [] }
            formatted = true
            return inner.map { $0.isEmpty ? ">" : "> " + $0 }
        case .code(let text, let language):
            formatted = true
            let fence = String(repeating: "`", count: max(3, Self.longestRun(of: "`", in: text) + 1))
            return [fence + (language ?? "")] + text.components(separatedBy: "\n") + [fence]
        case .rule:
            formatted = true
            return ["---"]
        case .table(let rows):
            let columns = rows.map(\.count).max() ?? 0
            guard columns > 0 else { return [] }
            formatted = true
            var result: [String] = []
            for (index, row) in rows.enumerated() {
                var cells: [String] = []
                for column in 0..<columns {
                    let runs = column < row.count ? row[column] : []
                    let flat = runs.map { PastedText.Run(text: $0.text.replacingOccurrences(of: "\n", with: " "), style: $0.style) }
                    cells.append(line(of: flat).replacingOccurrences(of: "|", with: "\\|"))
                }
                result.append("| " + cells.joined(separator: " | ") + " |")
                if index == 0 { result.append("|" + String(repeating: " --- |", count: columns)) }
            }
            return result
        }
    }

    /// A paragraph's runs, line by line.
    private mutating func inline(_ runs: [PastedText.Run]) -> [String] {
        var lines: [[PastedText.Run]] = [[]]
        for run in runs {
            for (index, piece) in run.text.components(separatedBy: "\n").enumerated() {
                if index > 0 { lines.append([]) }
                if !piece.isEmpty { lines[lines.count - 1].append(PastedText.Run(text: piece, style: run.style)) }
            }
        }
        return lines.map { line(of: $0) }
    }

    private mutating func line(of runs: [PastedText.Run]) -> String {
        var runs = runs
        // Spaces at a line's ends say nothing, and some begin code.
        while let first = runs.first, first.text.hasPrefix(" ") {
            runs[0].text = String(first.text.drop { $0 == " " })
            if runs[0].text.isEmpty { runs.removeFirst() } else { break }
        }
        while let last = runs.last, last.text.hasSuffix(" ") {
            runs[runs.count - 1].text = String(last.text.reversed().drop { $0 == " " }.reversed())
            if runs[runs.count - 1].text.isEmpty { runs.removeLast() } else { break }
        }
        var result = ""
        var index = 0
        while index < runs.count {
            let style = runs[index].style
            var end = index + 1
            if let user = style.mention, !style.code {
                while end < runs.count, runs[end].style.mention == user, !runs[end].style.code { end += 1 }
                result += mention(user, runs[index..<end].map(\.text).joined())
            } else if let link = style.link {
                while end < runs.count, runs[end].style.link == link { end += 1 }
                result += self.link(link, Array(runs[index..<end]))
            } else {
                while end < runs.count, runs[end].style.link == nil,
                      runs[end].style.mention == nil || runs[end].style.code { end += 1 }
                result += marked(Array(runs[index..<end]), inLink: false)
            }
            index = end
        }
        return result
    }

    private mutating func mention(_ userID: String, _ text: String) -> String {
        let lead = String(text.prefix { $0 == " " })
        let trail = String(text.reversed().prefix { $0 == " " })
        var name = text.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("@") { name.removeFirst() }
        if name.isEmpty { name = String(userID.dropFirst().prefix { $0 != ":" }) }
        let label = self.label(userID, name)
        let mention = PastedText.Mention(label: label, userID: userID, name: name)
        if !mentions.contains(mention) { mentions.append(mention) }
        formatted = true
        return lead + label + trail
    }

    private mutating func link(_ target: String, _ runs: [PastedText.Run]) -> String {
        let text = runs.map(\.text).joined()
        // An address shown as itself is a link wherever it's read.
        if text == target || "mailto:" + text == target {
            return marked(runs, inLink: false)
        }
        var runs = runs
        var lead = ""
        while let first = runs.first, first.text.hasPrefix(" ") {
            lead += " "
            runs[0].text.removeFirst()
            if runs[0].text.isEmpty { runs.removeFirst() }
        }
        var trail = ""
        while let last = runs.last, last.text.hasSuffix(" ") {
            trail += " "
            runs[runs.count - 1].text.removeLast()
            if runs[runs.count - 1].text.isEmpty { runs.removeLast() }
        }
        guard !runs.isEmpty else { return lead + trail }
        formatted = true
        return lead + "[" + marked(runs, inLink: true) + "](" + Self.destination(target) + ")" + trail
    }

    private static func destination(_ target: String) -> String {
        var target = target.replacingOccurrences(of: " ", with: "%20")
        let balanced = target.filter { $0 == "(" }.count == target.filter { $0 == ")" }.count
        if !balanced || target.contains("<") || target.contains(">") {
            target = target.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
                .replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
        }
        return target
    }

    /// Runs with their emphasis marked: bold, italic and struck out, opened and closed as they
    /// change, spaces kept outside the marks (Markdown doesn't take "** bold**"); code as code.
    private mutating func marked(_ runs: [PastedText.Run], inLink: Bool) -> String {
        var marks = Marks()
        for run in runs {
            var wanted: [Marks.Kind] = []
            if run.style.bold { wanted.append(.bold) }
            if run.style.italic { wanted.append(.italic) }
            if run.style.strike { wanted.append(.strike) }
            var keep = 0
            while keep < marks.stack.count, keep < wanted.count, marks.stack[keep].kind == wanted[keep] { keep += 1 }
            while marks.stack.count > keep { if marks.end() { formatted = true } }
            var text = Substring(run.text)
            if wanted.count > marks.stack.count {
                let lead = text.prefix { $0 == " " }
                marks.write(String(lead))
                text = text.dropFirst(lead.count)
                for kind in wanted[marks.stack.count...] { marks.begin(kind) }
            }
            if run.style.code {
                let lead = text.prefix { $0 == " " }
                let core = text.dropFirst(lead.count)
                let trail = core.reversed().prefix { $0 == " " }
                let inner = core.dropLast(trail.count)
                marks.write(String(lead))
                if !inner.isEmpty {
                    marks.write(Self.codeSpan(String(inner)))
                    formatted = true
                }
                marks.write(String(trail))
            } else {
                marks.write(inLink ? text.replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
                                   : String(text))
            }
        }
        while !marks.stack.isEmpty { if marks.end() { formatted = true } }
        return marks.text
    }

    private static func codeSpan(_ text: String) -> String {
        let fence = String(repeating: "`", count: longestRun(of: "`", in: text) + 1)
        let pad = text.hasPrefix("`") || text.hasSuffix("`") ? " " : ""
        return fence + pad + text + pad + fence
    }

    private static func longestRun(of character: Character, in text: String) -> Int {
        var longest = 0
        var current = 0
        for each in text {
            current = each == character ? current + 1 : 0
            longest = max(longest, current)
        }
        return longest
    }
}

/// Emphasis being written: the marks open, and what's been written inside each.
private struct Marks {
    enum Kind { case bold, italic, strike }

    var text = ""
    /// The marks open, outermost first.
    private(set) var stack: [(kind: Kind, mark: String)] = []
    private var inside: [String] = []

    mutating func write(_ piece: String) {
        guard !piece.isEmpty else { return }
        text += piece
        for index in inside.indices { inside[index] += piece }
    }

    mutating func begin(_ kind: Kind) {
        let mark: String
        switch kind {
        case .bold: mark = "**"
        case .strike: mark = "~~"
        // "_", as the Format menu writes it; "*" after a letter, as Markdown takes "_" there for
        // part of a word.
        case .italic: mark = text.last.map { $0.isLetter || $0.isNumber } == true ? "*" : "_"
        }
        write(mark)
        stack.append((kind, mark))
        inside.append("")
    }

    /// Closes the innermost mark; false if nothing was in it, and so it was taken back.
    mutating func end() -> Bool {
        let (_, mark) = stack.removeLast()
        let content = inside.removeLast()
        if content.allSatisfy({ $0 == " " }) {
            drop(mark.count + content.count)
            write(content)
            return false
        }
        let trail = content.reversed().prefix { $0 == " " }.count
        drop(trail)
        write(mark)
        write(String(repeating: " ", count: trail))
        return true
    }

    private mutating func drop(_ count: Int) {
        guard count > 0 else { return }
        text.removeLast(count)
        for index in inside.indices { inside[index].removeLast(min(count, inside[index].count)) }
    }
}

// MARK: - HTML

/// How the text being read looks, from the elements it's in.
private struct Context {
    var style = PastedText.Style()
    /// Its spaces and line breaks are kept, as in <pre>.
    var preserves = false
}

/// HTML as blocks of styled runs.
private struct HTMLReader {
    var blocks: [PastedText.Block] = []
    /// The text being gathered, for the block it's in.
    private var runs: [PastedText.Run] = []
    /// Whether it had a line break: a line with only that is an empty line.
    private var broke = false
    private var kind: Kind = .line

    private enum Kind: Equatable {
        case line, paragraph
        case heading(Int)
        case item(level: Int, ordered: Bool)
    }

    static let blockElements: Set<String> = [
        "address", "article", "aside", "blockquote", "body", "caption", "center", "dd", "details", "dialog",
        "dir", "div", "dl", "dt", "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4",
        "h5", "h6", "header", "hgroup", "hr", "html", "li", "main", "menu", "nav", "ol", "p", "pre", "section",
        "summary", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul",
    ]
    /// Elements whose content isn't text to paste: a reply's quote of what it answers, pictures
    /// drawn in code, controls.
    private static let unread: Set<String> = [
        "head", "svg", "math", "mx-reply", "button", "select", "option", "rp", "object", "audio", "video",
        "canvas", "map",
    ]

    mutating func walkChildren(of node: HTMLNode, _ context: Context) {
        for child in node.children { walk(child, context) }
    }

    mutating func walk(_ node: HTMLNode, _ outer: Context) {
        if node.isText {
            add(node.text, outer)
            return
        }
        guard !Self.isHidden(node) else { return }
        var context = outer
        Self.apply(node, to: &context)
        switch node.name {
        case "br":
            if !node.classes.contains("apple-interchange-newline") {
                PastedText.append(PastedText.Run(text: "\n", style: context.style), to: &runs)
                broke = true
            }
        case "img":
            if let alt = Self.emoji(node) { add(alt, context) }
        case "hr":
            flush()
            blocks.append(.rule)
        case "p":
            if let item = Self.wordListItem(node) {
                gather(.item(level: item.level, ordered: item.ordered), node, context)
            } else {
                gather(.paragraph, node, context)
            }
        case "h1", "h2", "h3", "h4", "h5", "h6":
            gather(.heading(Int(node.name.dropFirst()) ?? 1), node, context)
        case "ul", "ol":
            flush()
            if let list = list(node, context) { blocks.append(list) }
        case "blockquote":
            flush()
            var inner = HTMLReader()
            inner.walkChildren(of: node, context)
            inner.flush()
            blocks.append(.quote(inner.blocks))
        case "pre":
            flush()
            if let code = Self.code(node) { blocks.append(code) }
        case "table":
            flush()
            table(node, context)
        default:
            if Self.blockElements.contains(node.name) {
                if Self.isCode(node) {
                    flush()
                    if let code = Self.code(node) { blocks.append(code) }
                } else {
                    gather(.line, node, context)
                }
            } else {
                walkChildren(of: node, context)
            }
        }
    }

    /// An element's content as a block of the kind given.
    private mutating func gather(_ kind: Kind, _ node: HTMLNode, _ context: Context) {
        flush()
        let outer = self.kind
        self.kind = kind
        walkChildren(of: node, context)
        flush()
        self.kind = outer
    }

    /// Ends the text being gathered, as a block of the kind it's in.
    mutating func flush() {
        var line = runs
        let broke = self.broke
        runs = []
        self.broke = false
        // A line break at a block's end ends the line it's on, which the block does anyway.
        if let last = line.last, last.text.hasSuffix("\n") {
            line[line.count - 1].text.removeLast()
            if line[line.count - 1].text.isEmpty { line.removeLast() }
        }
        guard !PastedText.isBlank(line) else {
            if broke, kind == .line { blocks.append(.line([])) }
            return
        }
        switch kind {
        case .line: blocks.append(.line(line))
        case .paragraph: blocks.append(.paragraph(line))
        case .heading(let level):
            // Headings are bold of themselves.
            blocks.append(.heading(level, line.map { var run = $0; run.style.bold = false; return run }))
        case .item(let level, let ordered): blocks.append(.item(level: level, ordered: ordered, line))
        }
    }

    /// Text as HTML shows it: each run of spaces and line breaks one space, unless they're kept.
    private mutating func add(_ raw: String, _ context: Context) {
        var text = ""
        if context.preserves {
            text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
                .replacingOccurrences(of: "\u{A0}", with: " ")
            if text.contains("\n") { broke = true }
        } else {
            var space = runs.last.map { $0.text.last == " " || $0.text.last == "\n" } ?? true
            for character in raw {
                switch character {
                case " ", "\n", "\t", "\r", "\r\n", "\u{0C}":
                    if !space { text.append(" ") }
                    space = true
                case "\u{A0}":
                    text.append(" ")
                    space = false
                default:
                    text.append(character)
                    space = false
                }
            }
        }
        PastedText.append(PastedText.Run(text: text, style: context.style), to: &runs)
    }

    private mutating func list(_ node: HTMLNode, _ context: Context) -> PastedText.Block? {
        var items: [[PastedText.Block]] = []
        for child in node.children {
            if child.isText, child.text.allSatisfy(\.isWhitespace) { continue }
            var inner = HTMLReader()
            inner.walk(child, context)
            inner.flush()
            if child.name == "li" {
                items.append(inner.blocks)
            } else {
                // A list in a list, as Google Docs writes one, or text between items: the last item's.
                if items.isEmpty { items.append([]) }
                items[items.count - 1] += inner.blocks
            }
        }
        items.removeAll(where: \.isEmpty)
        guard !items.isEmpty else { return nil }
        let ordered = node.name == "ol"
        let start = ordered ? node.attributes["start"].flatMap { Int($0.trimmingCharacters(in: .whitespaces)) } ?? 1 : 1
        return .list(ordered: ordered, start: start, items: items)
    }

    /// A table of data as a table; one that only lays a page out (an email's), as what's in it.
    private mutating func table(_ node: HTMLNode, _ context: Context) {
        var rows: [[HTMLNode]] = []
        var caption: HTMLNode?
        func collect(_ parent: HTMLNode) {
            for child in parent.children where !child.isText {
                switch child.name {
                case "tr": rows.append(child.children.filter { $0.name == "td" || $0.name == "th" })
                case "thead", "tbody", "tfoot": collect(child)
                case "caption": caption = child
                default: break
                }
            }
        }
        collect(node)
        if let caption { gather(.line, caption, context) }
        let cells = rows.joined()
        let isData = rows.contains { $0.count >= 2 } && !cells.contains { Self.holdsBlocks($0) }
        guard isData else {
            for cell in cells { gather(.line, cell, context) }
            return
        }
        var table: [[[PastedText.Run]]] = []
        for row in rows {
            var cellRuns: [[PastedText.Run]] = []
            for cell in row {
                var inner = HTMLReader()
                inner.walk(cell, context)
                inner.flush()
                var runs: [PastedText.Run] = []
                for block in inner.blocks {
                    switch block {
                    case .line(let blockRuns), .paragraph(let blockRuns), .heading(_, let blockRuns),
                         .item(_, _, let blockRuns):
                        if !runs.isEmpty { PastedText.append(PastedText.Run(text: " ", style: PastedText.Style()), to: &runs) }
                        for run in blockRuns { PastedText.append(run, to: &runs) }
                    default: break
                    }
                }
                cellRuns.append(runs)
            }
            if !cellRuns.allSatisfy(PastedText.isBlank) { table.append(cellRuns) }
        }
        if !table.isEmpty { blocks.append(.table(table)) }
    }

    private static func holdsBlocks(_ node: HTMLNode) -> Bool {
        node.children.contains { child in
            ["table", "ul", "ol", "pre", "blockquote", "h1", "h2", "h3", "h4", "h5", "h6", "hr"].contains(child.name)
                || holdsBlocks(child)
        }
    }

    // MARK: Elements

    private static func isHidden(_ node: HTMLNode) -> Bool {
        if unread.contains(node.name) || node.attributes["hidden"] != nil { return true }
        let css = node.css
        return css["display"] == "none" || css["visibility"] == "hidden"
            || css["mso-list"] == "ignore"      // Word's list marker, which Markdown writes itself
    }

    /// What an element makes of the text in it: its own meaning, then its style.
    private static func apply(_ node: HTMLNode, to context: inout Context) {
        switch node.name {
        case "b", "strong": context.style.bold = true
        case "i", "em", "cite", "dfn", "var": context.style.italic = true
        case "s", "strike", "del": context.style.strike = true
        case "code", "kbd", "samp", "tt": context.style.code = true
        case "a":
            if let href = node.attributes["href"], let target = PastedText.linkTarget(href) {
                if let user = PastedText.mentionedUser(target) {
                    context.style.mention = user
                    context.style.link = nil
                } else {
                    context.style.link = target
                    context.style.mention = nil
                }
            }
        default: break
        }
        let css = node.css
        guard !css.isEmpty else { return }
        if let weight = css["font-weight"] { context.style.bold = isBold(weight) }
        if let style = css["font-style"] { context.style.italic = style.hasPrefix("italic") || style.hasPrefix("oblique") }
        if let font = css["font"] {
            let words = font.split(whereSeparator: \.isWhitespace)
            if words.contains(where: { isBold(String($0)) }) { context.style.bold = true }
            if words.contains("italic") || words.contains("oblique") { context.style.italic = true }
            if PastedText.isMonospaced(font) { context.style.code = true }
        }
        // A line through doesn't come off in a child, whatever it says.
        if css["text-decoration"]?.contains("line-through") == true
            || css["text-decoration-line"]?.contains("line-through") == true {
            context.style.strike = true
        }
        if let family = css["font-family"] {
            let first = family.split(separator: ",").first.map {
                $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
            } ?? ""
            if PastedText.isMonospaced(first) {
                context.style.code = true
            } else if !["code", "kbd", "samp", "tt"].contains(node.name) {
                context.style.code = false
            }
        }
        if let space = css["white-space"] {
            context.preserves = space.hasPrefix("pre") || space == "break-spaces"
        }
    }

    private static func isBold(_ weight: String) -> Bool {
        if weight == "bold" || weight == "bolder" { return true }
        return Int(weight).map { $0 >= 600 } ?? false
    }

    /// A block laid out as code (a code editor's copy: each line a <div>, spaces kept, a code font).
    private static func isCode(_ node: HTMLNode) -> Bool {
        let css = node.css
        guard let space = css["white-space"], space.hasPrefix("pre"), let family = css["font-family"] else { return false }
        let first = family.split(separator: ",").first.map {
            $0.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"'")))
        } ?? ""
        return PastedText.isMonospaced(first)
    }

    private static func code(_ node: HTMLNode) -> PastedText.Block? {
        var text = ""
        rawText(of: node, into: &text)
        if text.hasPrefix("\n") { text.removeFirst() }
        while let last = text.last, last.isWhitespace { text.removeLast() }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return .code(text, language: language(of: node))
    }

    private static func rawText(of node: HTMLNode, into text: inout String) {
        for child in node.children {
            if child.isText {
                text += child.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\u{A0}", with: " ")
                continue
            }
            guard !isHidden(child) else { continue }
            if child.name == "br" {
                text += "\n"
                continue
            }
            let isBlock = blockElements.contains(child.name)
            if isBlock, !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            rawText(of: child, into: &text)
            if isBlock, !text.hasSuffix("\n") { text += "\n" }
        }
    }

    /// The language code is in, as pages name it in their classes ("language-swift", GitHub's
    /// "highlight-source-swift", "lang-swift"), or GitLab in `lang`.
    private static func language(of node: HTMLNode) -> String? {
        var candidates = [node]
        if let code = node.children.first(where: { $0.name == "code" }) { candidates.append(code) }
        var ancestor = node.parent
        for _ in 0..<3 {
            guard let found = ancestor else { break }
            candidates.append(found)
            ancestor = found.parent
        }
        for candidate in candidates {
            for name in candidate.classes {
                for prefix in ["language-", "lang-", "highlight-source-"] where name.hasPrefix(prefix) {
                    let language = name.dropFirst(prefix.count).filter { $0.isLetter || $0.isNumber || "+#-_.".contains($0) }
                    if !language.isEmpty { return String(language) }
                }
            }
        }
        if let lang = node.attributes["lang"]?.lowercased(), !lang.isEmpty, lang.count <= 20,
           lang.allSatisfy({ $0.isLetter || $0.isNumber || "+#-_.".contains($0) }) { return lang }
        return nil
    }

    /// A picture that stands for text: an emoji, or a custom one by its name.
    private static func emoji(_ node: HTMLNode) -> String? {
        guard let alt = node.attributes["alt"]?.trimmingCharacters(in: .whitespaces), !alt.isEmpty else { return nil }
        if node.attributes["data-mx-emoticon"] != nil { return alt }
        if alt.count <= 3, alt.unicodeScalars.contains(where: { $0.properties.isEmojiPresentation }) { return alt }
        if Self.shortcodeAltRegex.wholeMatch(in: alt) != nil { return alt }
        return nil
    }

    private static let shortcodeAltRegex = CompatRegex(#":[\w+-]+:"#)
    private static let wordLevelRegex = CompatRegex(#"level(\d+)"#)
    private static let wordOrderedMarkerRegex = CompatRegex(#"[0-9]{1,3}[.)]|[a-zA-Z]{1,5}[.)]"#)

    /// A paragraph Word made a list item of: its depth, and whether it's numbered.
    private static func wordListItem(_ node: HTMLNode) -> (level: Int, ordered: Bool)? {
        guard let list = node.css["mso-list"], list != "ignore",
              node.classes.contains(where: { $0.hasPrefix("msolistparagraph") }) || list.contains("level") else { return nil }
        let level = Self.wordLevelRegex.firstMatch(in: list)?.group(1).flatMap(Int.init) ?? 1
        var marker = ""
        func findMarker(_ node: HTMLNode) {
            for child in node.children where marker.isEmpty && !child.isText {
                if child.css["mso-list"] == "ignore" {
                    var text = ""
                    rawText(of: child, into: &text)
                    marker = text.trimmingCharacters(in: .whitespacesAndNewlines)
                } else {
                    findMarker(child)
                }
            }
        }
        findMarker(node)
        let ordered = Self.wordOrderedMarkerRegex.wholeMatch(in: marker) != nil
        return (level, ordered)
    }
}

// MARK: - The HTML tree

/// HTML as copied, read forgivingly into a tree: tags, attributes and text, what's left open
/// closed as browsers close it (as much of that as what apps put on the pasteboard needs).
private final class HTMLNode {
    let name: String
    let attributes: [String: String]
    let text: String
    fileprivate(set) var children: [HTMLNode] = []
    fileprivate(set) weak var parent: HTMLNode?

    init(name: String, attributes: [String: String] = [:], text: String = "") {
        self.name = name
        self.attributes = attributes
        self.text = text
    }

    var isText: Bool { name == "#text" }

    var classes: [String] {
        (attributes["class"] ?? "").lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// Its style attribute's declarations, names and values in lower case.
    lazy var css: [String: String] = {
        guard let style = attributes["style"], !style.isEmpty else { return [:] }
        var declarations: [String: String] = [:]
        for declaration in style.split(separator: ";") {
            guard let colon = declaration.firstIndex(of: ":") else { continue }
            let name = declaration[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = declaration[declaration.index(after: colon)...].lowercased()
                .replacingOccurrences(of: "!important", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            declarations[name] = value
        }
        return declarations
    }()

    private static let voids: Set<String> = [
        "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr",
    ]
    /// Elements whose content isn't HTML, and isn't to paste.
    private static let raw: Set<String> = [
        "script", "style", "title", "textarea", "xmp", "noscript", "template", "iframe", "noembed", "noframes",
    ]
    /// Elements that end a paragraph left open.
    private static let closesParagraph: Set<String> = [
        "address", "article", "aside", "blockquote", "center", "details", "dialog", "dir", "div", "dl", "fieldset",
        "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "header", "hgroup", "hr",
        "main", "menu", "nav", "ol", "p", "pre", "section", "summary", "table", "ul",
    ]
    private static let headings: Set<String> = ["h1", "h2", "h3", "h4", "h5", "h6"]

    static func parse(_ html: String) -> HTMLNode {
        let bytes = Array(html.utf8)
        let count = bytes.count
        let root = HTMLNode(name: "#root")
        var stack = [root]
        var index = 0
        var textStart = 0

        func string(_ start: Int, _ end: Int) -> String {
            String(decoding: bytes[start..<end], as: UTF8.self)
        }
        func addText(upTo end: Int) {
            guard end > textStart, let parent = stack.last else { return }
            let node = HTMLNode(name: "#text", text: decodeEntities(string(textStart, end)))
            node.parent = parent
            parent.children.append(node)
        }
        func find(_ byte: UInt8, from start: Int) -> Int? {
            var position = start
            while position < count {
                if bytes[position] == byte { return position }
                position += 1
            }
            return nil
        }
        /// Where `pattern` next is, letters in either case.
        func find(_ pattern: [UInt8], from start: Int) -> Int? {
            guard !pattern.isEmpty, count >= pattern.count else { return nil }
            var position = start
            while position <= count - pattern.count {
                var matched = true
                for offset in 0..<pattern.count where Self.lower(bytes[position + offset]) != pattern[offset] {
                    matched = false
                    break
                }
                if matched { return position }
                position += 1
            }
            return nil
        }
        /// Closes the nearest open `name`, unless one of `stops` is open inside it.
        func close(_ name: String, stops: Set<String>) {
            for position in stride(from: stack.count - 1, to: 0, by: -1) {
                let open = stack[position].name
                if open == name {
                    stack.removeSubrange(position...)
                    return
                }
                if stops.contains(open) { return }
            }
        }

        while index < count {
            guard bytes[index] == UInt8(ascii: "<"), index + 1 < count else {
                index += 1
                continue
            }
            let next = bytes[index + 1]
            if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") {
                // A comment, a doctype, Word's <![if …]>.
                addText(upTo: index)
                if next == UInt8(ascii: "!"), index + 3 < count, bytes[index + 2] == UInt8(ascii: "-"),
                   bytes[index + 3] == UInt8(ascii: "-") {
                    index = find(Array("-->".utf8), from: index + 4).map { $0 + 3 } ?? count
                } else {
                    index = find(UInt8(ascii: ">"), from: index + 2).map { $0 + 1 } ?? count
                }
                textStart = index
                continue
            }
            let closing = next == UInt8(ascii: "/")
            var position = index + (closing ? 2 : 1)
            guard position < count, Self.isLetter(bytes[position]) else {
                index += 1      // a "<" that's only text
                continue
            }
            addText(upTo: index)
            let nameStart = position
            while position < count, Self.isNameByte(bytes[position]) { position += 1 }
            let name = string(nameStart, position).lowercased()
            if closing {
                index = find(UInt8(ascii: ">"), from: position).map { $0 + 1 } ?? count
                textStart = index
                if name == "br" {
                    let node = HTMLNode(name: "br")
                    node.parent = stack.last
                    stack.last?.children.append(node)
                } else {
                    close(name, stops: [])
                }
                continue
            }
            // Attributes.
            var attributes: [String: String] = [:]
            var selfClosing = false
            while position < count {
                while position < count, Self.isSpace(bytes[position]) { position += 1 }
                guard position < count else { break }
                if bytes[position] == UInt8(ascii: ">") {
                    position += 1
                    break
                }
                if bytes[position] == UInt8(ascii: "/") {
                    selfClosing = position + 1 < count && bytes[position + 1] == UInt8(ascii: ">")
                    position += 1
                    continue
                }
                let attributeStart = position
                while position < count, !Self.isSpace(bytes[position]), bytes[position] != UInt8(ascii: "="),
                      bytes[position] != UInt8(ascii: ">"), bytes[position] != UInt8(ascii: "/") {
                    position += 1
                }
                if position == attributeStart {
                    position += 1
                    continue
                }
                let attribute = string(attributeStart, position).lowercased()
                while position < count, Self.isSpace(bytes[position]) { position += 1 }
                var value = ""
                if position < count, bytes[position] == UInt8(ascii: "=") {
                    position += 1
                    while position < count, Self.isSpace(bytes[position]) { position += 1 }
                    if position < count, bytes[position] == UInt8(ascii: "\"") || bytes[position] == UInt8(ascii: "'") {
                        let quote = bytes[position]
                        let valueStart = position + 1
                        let valueEnd = find(quote, from: valueStart) ?? count
                        value = decodeEntities(string(valueStart, valueEnd))
                        position = min(valueEnd + 1, count)
                    } else {
                        let valueStart = position
                        while position < count, !Self.isSpace(bytes[position]), bytes[position] != UInt8(ascii: ">") {
                            position += 1
                        }
                        value = decodeEntities(string(valueStart, position))
                    }
                }
                if attributes[attribute] == nil { attributes[attribute] = value }
            }
            index = position
            textStart = index
            if raw.contains(name) {
                // Skipped to its end, content and all.
                if let end = find(Array("</\(name)".utf8), from: index) {
                    index = find(UInt8(ascii: ">"), from: end).map { $0 + 1 } ?? count
                } else {
                    index = count
                }
                textStart = index
                continue
            }
            // What this element closes, as browsers have it.
            if closesParagraph.contains(name) { close("p", stops: ["table", "td", "th", "caption", "button"]) }
            switch name {
            case "li": close("li", stops: ["ul", "ol", "menu", "table", "td", "th"])
            case "dt", "dd":
                close("dt", stops: ["dl", "table", "td", "th"])
                close("dd", stops: ["dl", "table", "td", "th"])
            case "td", "th":
                close("td", stops: ["tr", "table"])
                close("th", stops: ["tr", "table"])
            case "tr": close("tr", stops: ["table"])
            case "thead", "tbody", "tfoot":
                for section in ["thead", "tbody", "tfoot"] { close(section, stops: ["table"]) }
            default:
                if headings.contains(name), let top = stack.last?.name, headings.contains(top) { stack.removeLast() }
            }
            guard let parent = stack.last else { break }
            let node = HTMLNode(name: name, attributes: attributes)
            node.parent = parent
            parent.children.append(node)
            if !voids.contains(name), !selfClosing { stack.append(node) }
        }
        addText(upTo: count)
        return root
    }

    private static func lower(_ byte: UInt8) -> UInt8 {
        byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte + 32 : byte
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        isLetter(byte) || (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9"))
            || byte == UInt8(ascii: "-") || byte == UInt8(ascii: ":") || byte == UInt8(ascii: "_")
    }

    private static func isSpace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
    }

    // MARK: Entities

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = ""
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            if character == "&", let semicolon = text[index...].prefix(34).firstIndex(of: ";"),
               let decoded = entity(text[text.index(after: index)..<semicolon]) {
                result += decoded
                index = text.index(after: semicolon)
                continue
            }
            result.append(character)
            index = text.index(after: index)
        }
        return result
    }

    private static func entity(_ name: Substring) -> String? {
        if name.hasPrefix("#") {
            let digits = name.dropFirst()
            let value = digits.first == "x" || digits.first == "X"
                ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits, radix: 10)
            guard let value, value != 0, let scalar = Unicode.Scalar(value) else { return nil }
            return String(Character(scalar))
        }
        return named[String(name)]
    }

    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "ensp": "\u{2002}",
        "emsp": "\u{2003}", "thinsp": "\u{2009}", "zwj": "\u{200D}", "zwnj": "\u{200C}", "shy": "\u{AD}",
        "lrm": "\u{200E}", "rlm": "\u{200F}", "ndash": "–", "mdash": "—", "minus": "−", "lsquo": "‘", "rsquo": "’",
        "sbquo": "‚", "ldquo": "“", "rdquo": "”", "bdquo": "„", "laquo": "«", "raquo": "»", "lsaquo": "‹",
        "rsaquo": "›", "hellip": "…", "bull": "•", "middot": "·", "prime": "′", "Prime": "″", "dagger": "†",
        "Dagger": "‡", "permil": "‰", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "plusmn": "±",
        "times": "×", "divide": "÷", "frac12": "½", "frac14": "¼", "frac34": "¾", "sup1": "¹", "sup2": "²",
        "sup3": "³", "micro": "µ", "para": "¶", "sect": "§", "euro": "€", "pound": "£", "yen": "¥", "cent": "¢",
        "curren": "¤", "iexcl": "¡", "iquest": "¿", "larr": "←", "rarr": "→", "uarr": "↑", "darr": "↓",
        "harr": "↔", "rArr": "⇒", "lArr": "⇐", "hArr": "⇔", "le": "≤", "ge": "≥", "ne": "≠", "asymp": "≈",
        "infin": "∞", "check": "✓", "hearts": "♥", "star": "☆", "acute": "´", "uml": "¨", "cedil": "¸",
        "ordf": "ª", "ordm": "º", "not": "¬", "brvbar": "¦", "agrave": "à", "aacute": "á", "acirc": "â",
        "auml": "ä", "atilde": "ã", "aring": "å", "aelig": "æ", "ccedil": "ç", "egrave": "è", "eacute": "é",
        "ecirc": "ê", "euml": "ë", "igrave": "ì", "iacute": "í", "icirc": "î", "iuml": "ï", "ntilde": "ñ",
        "ograve": "ò", "oacute": "ó", "ocirc": "ô", "ouml": "ö", "otilde": "õ", "oslash": "ø", "ugrave": "ù",
        "uacute": "ú", "ucirc": "û", "uuml": "ü", "yacute": "ý", "yuml": "ÿ", "szlig": "ß", "Agrave": "À",
        "Aacute": "Á", "Acirc": "Â", "Auml": "Ä", "Atilde": "Ã", "Aring": "Å", "AElig": "Æ", "Ccedil": "Ç",
        "Egrave": "È", "Eacute": "É", "Ecirc": "Ê", "Euml": "Ë", "Iacute": "Í", "Ntilde": "Ñ", "Oacute": "Ó",
        "Ouml": "Ö", "Oslash": "Ø", "Uacute": "Ú", "Uuml": "Ü",
    ]
}
