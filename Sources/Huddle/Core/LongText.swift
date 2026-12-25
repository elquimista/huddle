import AppKit
import CoreText
import SwiftUI

/// Cuts a very long message short, to its first lines, so that it doesn't push the rest of the
/// conversation out of view. A button under it shows it all (`LongMessageText`).
enum LongText {
    /// How many lines are shown of one cut short.
    static let shownLines = 10
    /// The fewest lines worth hiding: a message only a little longer is shown whole.
    static let fewestHidden = 4
    /// About how tall one cut short is, its button included.
    static let shortHeight = CGFloat(shownLines + 1) * 16 + 4

    /// A message cut short to go where it's this wide; nil for one that isn't too long.
    ///
    /// Only its text counts as too long: a block of code is cut short by itself (`MessageCodeView`),
    /// so one that comes before the cut is shown as it is.
    /// - Parameter shown: how wide it's drawn, where that's narrower, for its reactions beside it.
    ///   What's shown goes by that; not whether it's too long, or it would be cut as someone reacts.
    static func short(_ rendered: RenderedMessage, width: CGFloat, shown: CGFloat) -> RenderedMessage? {
        guard let short = short(rendered, width: width) else { return nil }
        return shown < width ? self.short(rendered, width: shown) ?? short : short
    }

    static func short(_ rendered: RenderedMessage, width: CGFloat) -> RenderedMessage? {
        guard width.isFinite, width > 0, mayBeLong(rendered, width: width) else { return nil }
        let width = width.rounded(.down)
        // Asked again whenever the message is drawn.
        if let known = rendered.widths.short[width] { return known }
        let short = short(rendered.segments, width: width).map(RenderedMessage.init(segments:))
        rendered.widths.short[width] = .some(short)
        return short
    }

    /// Whether it could be, without measuring it: hardly a letter is wider than this.
    private static func mayBeLong(_ rendered: RenderedMessage, width: CGFloat) -> Bool {
        let characters = rendered.attributed.characters
        let most = CGFloat(characters.count) * 14 / width
        guard most < CGFloat(shownLines + fewestHidden) else { return true }
        return most + CGFloat(characters.lazy.filter(\.isNewline).count) + 1 >= CGFloat(shownLines + fewestHidden)
    }

    private static func short(_ segments: [MessageSegments.Segment], width: CGFloat) -> [MessageSegments.Segment]? {
        var shown = 0
        var hidden = 0
        var short: [MessageSegments.Segment]?
        for (index, segment) in segments.enumerated() {
            let count: Int
            switch segment {
            case .text(let text):
                let lines = lines(of: text, width: width, atMost: shownLines + fewestHidden)
                count = lines.count
                if short == nil, shown < shownLines, shown + count > shownLines {
                    // Not ending on an empty line.
                    var room = shownLines - shown
                    while room > 1, lines[room - 1].isEmpty { room -= 1 }
                    short = segments.prefix(index) + [.text(cut(text, after: lines[room - 1]))]
                    hidden -= room
                }
            case .code(let code, _, _): count = min(MessageCodeView.shownShort, MessageCodeView.lines(of: code).count) + 1
            case .table(let table): count = table.rows.count
            }
            if short == nil, shown >= shownLines { short = Array(segments.prefix(index)) }
            if short == nil { shown += count } else { hidden += count }
            if hidden >= fewestHidden { return short }
        }
        return nil
    }

    /// A line of some text: where it is, in UTF-16 units.
    struct Line {
        let range: NSRange
        let isEmpty: Bool
        /// Whether a paragraph ends with it.
        let endsParagraph: Bool
    }

    /// The lines some text takes this wide; no more than are asked for.
    static func lines(of text: AttributedString, width: CGFloat, atMost most: Int) -> [Line] {
        let styled = NSMutableAttributedString()
        for run in text.runs {
            styled.append(NSAttributedString(string: String(text[run.range].characters), attributes: [.font: LineWidth.font(of: run)]))
        }
        let string = styled.string as NSString
        let setter = CTTypesetterCreateWithAttributedString(styled)
        var lines: [Line] = []
        var start = 0
        while start < string.length, lines.count < most {
            let length = min(max(1, CTTypesetterSuggestLineBreak(setter, start, Double(width))), string.length - start)
            let range = NSRange(location: start, length: length)
            let line = string.substring(with: range)
            lines.append(Line(range: range, isEmpty: line.allSatisfy(\.isWhitespace),
                              endsParagraph: line.last?.isNewline == true || NSMaxRange(range) == string.length))
            start += length
        }
        return lines
    }

    /// Some text up to the end of a line of it, and "…" in place of its last word, unless a
    /// paragraph ends there. Really cut, not told to draw so many lines: clicked or selected in, a
    /// text is drawn whole, over all that's under it.
    private static func cut(_ text: AttributedString, after line: Line) -> AttributedString {
        let string = String(text.characters)
        let start = String.Index(utf16Offset: line.range.location, in: string)
        var end = String.Index(utf16Offset: NSMaxRange(line.range), in: string)
        func trim() {
            while end > start, string[string.index(before: end)].isWhitespace { end = string.index(before: end) }
        }
        trim()
        if !line.endsParagraph {
            let words = string[start..<end]
            if let space = words.lastIndex(where: \.isWhitespace), words.distance(from: space, to: words.endIndex) <= 24 {
                end = space
                trim()
            } else {
                // No spaces between its words, or one very long.
                end = string.index(end, offsetBy: -2, limitedBy: start) ?? end
            }
            // After a whole sentence, not "word.…".
            while end > start, string[string.index(before: end)] == "." { end = string.index(before: end) }
        }
        let characters = string.distance(from: string.startIndex, to: end)
        let short = AttributedString(text[text.startIndex..<text.index(text.startIndex, offsetByCharacters: characters)])
        return line.endsParagraph ? short : short + AttributedString("…")
    }

    /// A guess at how many lines are drawn of a message that takes this many, its button among them.
    static func shown(of lines: CGFloat) -> CGFloat {
        lines >= CGFloat(shownLines + fewestHidden) ? CGFloat(shownLines) + 1 : lines
    }
}
