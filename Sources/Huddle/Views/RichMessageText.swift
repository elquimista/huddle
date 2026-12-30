import Perception
import SwiftUI

/// A message's text as the timeline shows it: one Text, or, for a message holding a table or a
/// block of code, its pieces in turn, each table drawn as a grid and each block of code in a box.
/// `trailing` (" (edited)"), if any, follows the last of them. Custom emoji are their pictures,
/// `emojiHeight` points tall, once loaded.
struct RichMessageText: View {
    let rendered: RenderedMessage
    let trailing: Text?
    var emojiHeight: CGFloat = MessageText.emojiHeight
    /// How wide its text gets between tables and blocks of code, which get as wide as there's room for.
    var widestText = CGFloat.infinity

    init(rendered: RenderedMessage, trailing: Text?, emojiHeight: CGFloat = MessageText.emojiHeight,
         widestText: CGFloat = .infinity) {
        self.rendered = rendered
        self.trailing = trailing
        self.emojiHeight = emojiHeight
        self.widestText = widestText
    }

    init(text: AttributedString, trailing: Text?, emojiHeight: CGFloat = MessageText.emojiHeight) {
        self.init(rendered: RenderedMessage(text), trailing: trailing, emojiHeight: emojiHeight)
    }

    var body: some View { WithPerceptionTracking {
        content
            .modifier(LinkActions(links: rendered.links))
            .loadsCustomEmoji(sources: rendered.allEmojiSources)
    } }

    @ViewBuilder private var content: some View {
        let segments = rendered.segments
        if segments.count == 1, case .text(let only)? = segments.first {
            CustomEmojiText(sources: rendered.segmentEmojiSources.first ?? []) { drawnOver in
                let shown = MessageText.text(only, emojiHeight: emojiHeight, movingDrawnOver: drawnOver)
                return trailing.map { shown + $0 } ?? shown
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    let isLast = index == segments.count - 1
                    switch segment {
                    case .text(let piece):
                        let sources = rendered.segmentEmojiSources.indices.contains(index)
                            ? rendered.segmentEmojiSources[index] : []
                        CustomEmojiText(sources: sources) { drawnOver in
                            let shown = MessageText.text(piece, emojiHeight: emojiHeight, movingDrawnOver: drawnOver)
                            return isLast ? trailing.map { shown + $0 } ?? shown : shown
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        // By itself, it's as wide as the message, which sees to it.
                        .widthCap(segments.count > 1 ? widestText : .infinity, showing: Shown(piece))
                    case .table(let table):
                        MessageTableView(table: table)
                        if isLast, let trailing { trailing }
                    case .code(let code, let indent, let language):
                        MessageCodeView(code: code, indent: indent, language: language, number: index)
                        if isLast, let trailing { trailing }
                    }
                }
            }
        }
    }
}

/// A message's text in a conversation; one that's very long, its first lines, with a button under
/// them for the rest (and, open, one to cut it short again).
struct LongMessageText: View {
    let rendered: RenderedMessage
    /// " (edited)", if it has been: after the text, or beside the button of one cut short.
    let trailing: Text?
    /// How wide its text gets, and how wide it is beside its reactions, near enough.
    let width: CGFloat
    var besideChips: CGFloat?
    @Environment(\.messageOpenRow) private var openRow
    @Environment(\.rowOpening) private var rowOpening
    @State private var isOverButton = false

    var body: some View { WithPerceptionTracking {
        // Not without a message to keep whether it was opened.
        let short = openRow == nil ? nil : LongText.short(rendered, width: width, shown: besideChips ?? width)
        let isShort = short != nil && openRow?.showsAllText != true
        VStack(alignment: .leading, spacing: 2) {
            RichMessageText(rendered: isShort ? short ?? rendered : rendered, trailing: isShort ? nil : trailing, widestText: width)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if short != nil {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    button(isShort: isShort)
                    if isShort { trailing }
                }
            }
        }
    } }

    private func button(isShort: Bool) -> some View {
        Button {
            guard let openRow else { return }
            rowOpening?.willChange(openRow.id, isShort)
            openRow.showsAllText = isShort
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isShort ? "chevron.down" : "chevron.up")
                    .font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
                Text(isShort ? "Show More" : "Show Less")
                    .font(.system(size: 11, weight: .medium))
            }
            .foregroundStyle(isOverButton ? .primary : .secondary)
            .padding(.vertical, 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isOverButton = $0 }
    }
}

/// A message's text, cut where its tables and blocks of code begin and end (MessageFormatter
/// marks them).
enum MessageSegments {
    enum Segment {
        case text(AttributedString)
        case table(Table)
        /// A block of code, the list item's bullet or number it lines up after, if any, and the
        /// language its sender named.
        case code(AttributedString, indent: String, language: String?)
    }

    struct Table {
        /// Each row's cells, in order; a row cut short has fewer.
        var rows: [[AttributedString]]
        var headerRows: Set<Int>
        var columns: Int

        /// Each column's widest cell, by its text, with a header's as heavy as it's drawn.
        var widestCells: [AttributedString] {
            let regular = NSFont.systemFont(ofSize: NSFont.systemFontSize)
            let bold = NSFont.boldSystemFont(ofSize: NSFont.systemFontSize)
            return (0..<columns).map { column in
                let cells = rows.enumerated().compactMap { row, cells -> (AttributedString, CGFloat)? in
                    guard cells.indices.contains(column) else { return nil }
                    let text = String(cells[column].characters) as NSString
                    return (cells[column], text.size(withAttributes: [.font: headerRows.contains(row) ? bold : regular]).width)
                }
                return cells.max { $0.1 < $1.1 }?.0 ?? AttributedString()
            }
        }
    }

    /// A table bigger than this reads as text, as it does in plain text: laid out, a message
    /// could otherwise be thousands of cells across or down.
    static let largestTable = (columns: 24, rows: 300)

    static func split(_ text: AttributedString) -> [Segment] {
        let marked = text.runs[TableCellAttribute.self, CodeBlockAttribute.self]
        guard marked.contains(where: { $0.0 != nil || $0.1 != nil }) else { return [.text(text)] }
        var segments: [Segment] = []
        var pending = AttributedString()
        var table: (number: Int, cells: [Int: [Int: AttributedString]], headerRows: Set<Int>, asText: AttributedString)?
        var code: (block: CodeBlock, text: AttributedString)?

        func endText() {
            let trimmed = trimmingNewlines(pending)
            if !trimmed.characters.isEmpty { segments.append(.text(trimmed)) }
            pending = AttributedString()
        }
        func endTable() {
            guard let found = table else { return }
            table = nil
            let columns = (found.cells.values.compactMap { $0.keys.max() }.max() ?? -1) + 1
            guard columns > 0, !found.cells.isEmpty else { return }
            guard columns <= largestTable.columns, found.cells.count <= largestTable.rows else {
                pending = found.asText
                endText()
                return
            }
            let rows = found.cells.keys.sorted().map { row in
                (0..<columns).map { trimmingWhitespace(found.cells[row]?[$0] ?? AttributedString()) }
            }
            segments.append(.table(Table(rows: rows, headerRows: found.headerRows, columns: columns)))
        }

        func endCode() {
            guard let found = code else { return }
            code = nil
            // Its last line's break, and any blank lines round it; not its indentation.
            let trimmed = trimmingNewlines(found.text)
            if !trimmed.characters.isEmpty {
                segments.append(.code(trimmed, indent: found.block.indent, language: found.block.language))
            }
        }

        for (cell, block, range) in marked {
            if let cell {
                if table?.number != cell.table {
                    endTable()
                    endCode()
                    endText()
                    table = (cell.table, [:], [], AttributedString())
                }
                table?.asText.append(text[range])
                // What stands between cells (column -1) is only for plain text.
                guard cell.column >= 0 else { continue }
                table?.cells[cell.row, default: [:]][cell.column, default: AttributedString()].append(text[range])
                if cell.isHeader { table?.headerRows.insert(cell.row) }
            } else if let block {
                endTable()
                if code?.block != block {
                    endCode()
                    endText()
                    code = (block, AttributedString())
                }
                code?.text.append(text[range])
            } else {
                endTable()
                endCode()
                pending.append(text[range])
            }
        }
        endTable()
        endCode()
        endText()
        return segments
    }

    private static func trimmingNewlines(_ text: AttributedString) -> AttributedString {
        trimming(text) { $0.isNewline }
    }

    /// Spaces and line breaks, not the narrow ones padding a pill.
    private static func trimmingWhitespace(_ text: AttributedString) -> AttributedString {
        trimming(text) { $0 == " " || $0 == "\t" || $0.isNewline }
    }

    private static func trimming(_ text: AttributedString, where test: (Character) -> Bool) -> AttributedString {
        var text = text
        while let first = text.characters.first, test(first) {
            text.removeSubrange(text.startIndex..<text.characters.index(after: text.startIndex))
        }
        while let last = text.characters.last, test(last) {
            text.removeSubrange(text.characters.index(before: text.endIndex)..<text.endIndex)
        }
        return text
    }
}

/// A table in a message: its header over a line, and the rest of its rows each with a fainter
/// one between them, in a rounded frame.
struct MessageTableView: View {
    let table: MessageSegments.Table

    var body: some View { WithPerceptionTracking {
        Group {
            if #available(macOS 13.0, *) {
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    ForEach(table.rows.indices, id: \.self) { row in
                        if row > 0 {
                            // As wide as the table, not as all the room there is.
                            Divider()
                                .opacity(table.headerRows.contains(row - 1) ? 1 : 0.5)
                                .gridCellUnsizedAxes(.horizontal)
                        }
                        GridRow {
                            ForEach(0..<table.columns, id: \.self) { column in
                                MessageText.text(table.rows[row][column])
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
            } else {
                // With no grid on macOS 12, each cell has the widest of its column in it too,
                // unseen and with no height, so that every row's are as wide.
                let widest = table.widestCells
                VStack(alignment: .leading, spacing: 13) {
                    ForEach(table.rows.indices, id: \.self) { row in
                        HStack(alignment: .top, spacing: 16) {
                            ForEach(0..<table.columns, id: \.self) { column in
                                ZStack(alignment: .topLeading) {
                                    MessageText.text(widest[column])
                                        .lineLimit(1)
                                        .frame(height: 0)
                                        .hidden()
                                    if table.rows[row].indices.contains(column) {
                                        MessageText.text(table.rows[row][column])
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                        // As wide as the table, not as all the room there is.
                        .overlay(alignment: .top) {
                            if row > 0 {
                                Divider()
                                    .opacity(table.headerRows.contains(row - 1) ? 1 : 0.5)
                                    .offset(y: -7)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.separator)
        }
    } }
}

/// A block of code in a message: in its monospaced font, on a faint wash in a rounded frame, as
/// wide as its longest line (its lines wrapping where there isn't the room), each line numbered
/// down its side unless Element's "Show line numbers in code blocks" is off. One over `longest`
/// lines shows its first `shownShort`, fading out, with a button under them for the rest (and,
/// open, one to cut it short again), unless "Expand code blocks by default" is on
/// (ElementPreferences.swift). In a list, it lines up with its item's text. In its top corner,
/// the language its sender named ("Swift"); while the pointer is over the message, a button there
/// instead, which copies all the code. Either has room of its own on the right, so neither covers
/// the code.
struct MessageCodeView: View {
    let code: AttributedString
    let indent: String
    var language: String?
    @Environment(\.messageIsHovered) private var messageIsHovered
    @Environment(\.codeBlockPreferences) private var preferences
    @State private var isHovering = false
    @State private var isOverButton = false
    @State private var isOverToggle = false
    @State private var copied = false
    /// Its place among the message's pieces, by which the message keeps whether it was opened.
    var number: Int?
    /// The message's own record of what's been opened (`MessageOpenings`), if it's in a conversation.
    @Environment(\.messageOpenRow) private var openRow
    @Environment(\.rowOpening) private var rowOpening
    /// Opened or cut short with its button, where there's no message to keep it.
    @State private var openedHere: Bool?

    /// Opened or cut short with its button; until then, as the preference has it.
    private var opened: Bool? {
        if let openRow, let number { return openRow.codeBlocks[number] }
        return openedHere
    }

    private func setOpened(_ value: Bool) {
        if let openRow, let number {
            rowOpening?.willChange(openRow.id, value)
            openRow.codeBlocks[number] = value
        } else {
            openedHere = value
        }
    }

    /// A block longer than this is cut short to its first `shownShort` lines: about a third of the
    /// window's height, as Element cuts one.
    static let longest = 15
    static let shownShort = 12
    private static let buttonSize: CGFloat = 20
    private static let buttonInset: CGFloat = 4
    private static let toggleHeight: CGFloat = 24

    var body: some View { WithPerceptionTracking {
        let lines = Self.lines(of: code)
        let isLong = lines.count > Self.longest
        let isShort = isLong && !(opened ?? preferences.showsInFull)
        let shown = isShort ? Array(lines.prefix(Self.shownShort)) : lines
        HStack(alignment: .top, spacing: 0) {
            if !indent.isEmpty {
                // As wide as the item's bullet or number, in the text's own font. (The word
                // joiner keeps its spaces from being trailing ones, which a line's width can
                // leave out.)
                Text(indent + "\u{2060}")
                    .hidden()
                    .accessibilityHidden(true)
            }
            HStack(alignment: .top, spacing: 6) {
                codeLines(shown, among: lines.count)
                    .font(CodeStyle.font)
                    .mask(fade(isShort))
                    .padding(.leading, 10)
                    .padding(.vertical, 7)
                    // Room for the button under it.
                    .frame(minWidth: isLong ? 130 : nil, alignment: .leading)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(text(of: shown, among: lines.count)))
                    .accessibilityAction(named: "Copy Code", copy)
                    .accessibilityHint(language.map { "\(SyntaxHighlighter.Grammar.displayName(of: $0)) code" } ?? "")
                ZStack(alignment: .topTrailing) {
                    languageLabel
                    copyButton
                }
                .padding(.top, Self.buttonInset)
                .padding(.trailing, Self.buttonInset)
            }
            .padding(.bottom, isLong ? Self.toggleHeight : 0)
            .overlay(alignment: .bottom) {
                if isLong { toggleButton(lines: lines.count, isOpen: !isShort) }
            }
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.separator)
            }
            .onHoverInFrontWindow { isHovering = $0 }
            .animation(.easeOut(duration: 0.12), value: showsButton)
        }
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied = false
        }
    } }

    /// Where each line is in the code, its line break left out.
    static func lines(of code: AttributedString) -> [Range<AttributedString.Index>] {
        code.characters.split(separator: "\n", omittingEmptySubsequences: false).map { $0.startIndex..<$0.endIndex }
    }

    /// The lines shown: numbered, each its own row, so that a number stays beside its line when
    /// the line wraps; or as one text.
    @ViewBuilder private func codeLines(_ shown: [Range<AttributedString.Index>], among count: Int) -> some View {
        if preferences.numbersLines {
            // As wide as the last number, in the code's own font, so it doesn't move as it opens.
            let widest = String(repeating: "0", count: String(count).count)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(shown.indices, id: \.self) { index in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(widest)
                            .hidden()
                            .overlay(alignment: .trailing) {
                                Text(String(index + 1)).foregroundStyle(.tertiary)
                            }
                        // An empty line a space, to keep its height.
                        Text(shown[index].isEmpty ? AttributedString(" ") : AttributedString(code[shown[index]]))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        } else {
            Text(text(of: shown, among: count))
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The code of the lines shown, all of it or the first lines.
    private func text(of shown: [Range<AttributedString.Index>], among count: Int) -> AttributedString {
        guard shown.count < count, let first = shown.first, let last = shown.last else { return code }
        return AttributedString(code[first.lowerBound..<last.upperBound])
    }

    /// Cut short, its last lines fading out, as there's more.
    private func fade(_ isShort: Bool) -> LinearGradient {
        LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: isShort ? 0.82 : 1),
                               .init(color: .black.opacity(isShort ? 0.05 : 1), location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// Under a long block, across it: "Show All 40 Lines", or open, "Show Less".
    private func toggleButton(lines: Int, isOpen: Bool) -> some View {
        VStack(spacing: 0) {
            Divider()
            Button { setOpened(!isOpen) } label: {
                HStack(spacing: 5) {
                    Image(systemName: isOpen ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .accessibilityHidden(true)
                    Text(isOpen ? "Show Less" : "Show All \(lines) Lines")
                        .font(.system(size: 11, weight: .medium))
                }
                .foregroundStyle(isOverToggle ? .primary : .secondary)
                .padding(.leading, 10)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHoverInFrontWindow { isOverToggle = $0 }
        }
        .frame(height: Self.toggleHeight)
    }

    private var showsButton: Bool { messageIsHovered || isHovering || copied }

    /// The language's name, while the button isn't showing in its place.
    @ViewBuilder private var languageLabel: some View {
        if let language {
            Text(SyntaxHighlighter.Grammar.displayName(of: language))
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()
                .frame(height: Self.buttonSize)
                .padding(.horizontal, 2)
                .opacity(showsButton ? 0 : 1)
                // Said with the code, as its hint.
                .accessibilityHidden(true)
        }
    }

    private var copyButton: some View {
        Button(action: copy) {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOverButton ? .primary : .secondary)
                .frame(width: Self.buttonSize, height: Self.buttonSize)
                .background(isOverButton ? Color.primary.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isOverButton = $0 }
        .help(copied ? "Copied" : "Copy Code")
        .opacity(showsButton ? 1 : 0)
        .allowsHitTesting(showsButton)
        // VoiceOver has the code's own Copy Code action, there whether or not this shows.
        .accessibilityHidden(true)
    }

    /// The code as it reads: a mention's name without the spaces padding its pill.
    private var plain: String {
        code.runs.map { run in
            let text = String(code[run.range].characters)
            return run[MentionAttribute.self] == true ? text.replacingOccurrences(of: "\u{202F}", with: "") : text
        }.joined()
    }

    private func copy() {
        MessageClipboard.copy(plain)
        copied = true
    }
}

extension EnvironmentValues {
    /// How blocks of code show, as the account has Element's preferences for them (RoomView).
    @Entry var codeBlockPreferences = CodeBlockPreferences()
    /// Whether the pointer is over the message this is part of (its row in the timeline, its
    /// place in the pinned messages panel): its code blocks show their Copy buttons then.
    @Entry var messageIsHovered = false
}

extension View {
    /// For VoiceOver, an action opening each link in `text` as a click on it does, by way of
    /// `openURL` (LinkPolicy): VoiceOver's own press on a link in a Text does nothing at all.
    func linkActions(for text: AttributedString) -> some View {
        linkActions(links: MessageLinks.links(in: text))
    }

    func linkActions(links: [MessageLinks.Link]) -> some View {
        modifier(LinkActions(links: links))
    }
}

private struct LinkActions: ViewModifier {
    let links: [MessageLinks.Link]
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverIsOn

    /// What a link's action is called: "Open “…”", "Show “Bob”" for a mention, and "Show" or
    /// "Hide" for a collapsible section, by its summary.
    private static func title(of link: MessageLinks.Link) -> String {
        if CollapsibleSection.number(in: link.url) != nil {
            let isOpen = link.text.hasPrefix("▾")
            let summary = link.text.drop { $0 == "▸" || $0 == "▾" || $0.isWhitespace }
            return isOpen ? "Hide “\(summary)”" : "Show “\(summary)”"
        }
        return PersonLink.userID(in: link.url) == nil ? "Open “\(link.text)”" : "Show “\(link.text)”"
    }

    func body(content: Content) -> some View {
        if !links.isEmpty, voiceOverIsOn || DevHooks.accessibilityActions {
            content.compatAccessibilityActions {
                // Last first: SwiftUI lists actions back to front, and VoiceOver should read them
                // in the message's order.
                ForEach(links.reversed()) { link in
                    // A mention shows the person's card; a collapsible section's summary opens or shuts it.
                    Button(Self.title(of: link)) { openURL(link.url) }
                }
            }
        } else {
            content
        }
    }
}

/// The links in a message's text, for `linkActions`.
enum MessageLinks {
    struct Link: Identifiable {
        let id: Int
        let text: String
        let url: URL
    }

    /// No more actions than anyone would go through: a message could have thousands of links.
    static let most = 20

    /// Each link's text and where it goes, in order, a link in several runs (bold in part) taken
    /// as one. Spoilers' pills are left to Show Spoilers.
    static func links(in text: AttributedString) -> [Link] {
        var links: [Link] = []
        var current: (text: String, url: URL)?
        func end() {
            guard let found = current else { return }
            current = nil
            let shown = found.text.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\u{202F}", with: "")
            guard !shown.isEmpty, links.count < most else { return }
            links.append(Link(id: links.count, text: shown.count > 60 ? shown.prefix(59) + "…" : shown, url: found.url))
        }
        for (url, range) in text.runs[\.link] {
            if links.count >= most { break }
            guard let url, Spoiler.number(in: url) == nil else {
                end()
                continue
            }
            if current?.url == url {
                current?.text += String(text[range].characters)
            } else {
                end()
                current = (String(text[range].characters), url)
            }
        }
        end()
        return links
    }
}
