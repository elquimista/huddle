import AppKit
import Foundation

/// A row of the IRC layout: a message, or pictures side by side, and beside someone else's, yours
/// that came right after it, where both fit. Beside a picture, as many of yours as it's tall, one
/// under another. Each is still a message of its own, with its own hover actions.
///
/// It's read across, then down: theirs at the left, yours at the right, and never two of either
/// beside each other. It goes by its first message's ID, so it's the same row as yours join it.
struct IRCLine: Equatable, Identifiable {
    /// What starts it: a message, or pictures side by side.
    let first: PictureBurst.Item
    /// Yours beside it.
    var answers: [TimelineRow] = []
    /// The least the first can do with, and the widest of the answers: the time, the name and the
    /// words in one line, and what's answered as short as it gets. Reactions then go under the words.
    var leastFirst: CGFloat = 0
    var leastAnswers: CGFloat = 0
    /// Whether a thin line goes between it and the row above: not under a date or the "New" line,
    /// which set it apart already.
    var isRuled = false

    var id: String { first.rows[0].id }
    var rowIDs: [String] { (first.rows + answers).map(\.id) }

    /// The message it starts with, unless that's pictures side by side.
    var firstMessage: MessageRow? {
        if case .row(let row) = first { return row.message }
        return nil
    }

    /// The message whose read receipts the row shows: its last one's, and everyone who has read up
    /// to an earlier one, as pictures side by side have them (`PictureBurst.receiptMessage`).
    var receiptMessage: MessageRow? {
        let start: MessageRow? = switch first {
        case .row(let row): row.message
        case .burst(let burst): burst.receiptMessage
        }
        guard var last = answers.last?.message else { return start }
        for message in answers.dropLast().reversed().compactMap(\.message) + [start].compactMap({ $0 }) {
            for var reader in message.readers where !last.readers.contains(where: { $0.id == reader.id }) {
                reader.upTo = reader.upTo ?? "an earlier message"
                last.readers.append(reader)
            }
        }
        return last
    }

    /// Whether one of yours answers the very message it's beside: the row says so, and it goes
    /// without a quote. Beside several pictures, the quote says which.
    static func isAnswer(_ message: MessageRow, to first: MessageRow?) -> Bool {
        guard let eventID = first?.eventID else { return false }
        return message.replyTo?.eventID == eventID
    }

    /// The messages, without what one answers where that's the very message before it: being right
    /// under or beside it says so. A date or the "New" line between them is nothing in between;
    /// something that happened is, and after several pictures, the quote says which.
    static func withoutPlainQuotes(_ items: [PictureBurst.Item]) -> [PictureBurst.Item] {
        var last: MessageRow?
        return items.map { item in
            guard var message = item.rows[0].message else {
                if case .notice = item.rows[0].kind { last = nil }
                return item
            }
            defer { last = if case .row = item { message } else { nil } }
            guard isAnswer(message, to: last) else { return item }
            message.replyTo = nil
            var rows = item.rows
            rows[0].kind = .message(message)
            return switch item {
            case .row: .row(rows[0])
            case .burst: .burst(PictureBurst(rows: rows))
            }
        }
    }

    // MARK: Which go together

    enum Item: Equatable {
        /// A date, something that happened (which can be ruled, as a line is), the "New" line.
        case row(TimelineRow, isRuled: Bool = false)
        case line(IRCLine)
    }

    /// Between the words of the first and of the answers, at the least.
    static let gap: CGFloat = 24
    /// Kept free on a row two messages share, for someone to react to either: without it the first
    /// reaction would have to go under the words.
    static let roomToReact: CGFloat = 46

    /// The rows, with yours beside the message they came right after, where they fit.
    ///
    /// Reactions and threads play no part in whether they do: a row isn't to come apart, with all
    /// under it moving down, because someone reacted.
    /// - Parameters:
    ///   - room: how wide the rows are.
    ///   - size: how wide a message is at the least, its time and name included, and how tall; nil if
    ///     it's to have its row to itself. Yours, given the message it would be beside.
    ///   - ownAtLeft: yours are where others' are (`OwnSide`), each on a row of its own.
    static func items(for items: [PictureBurst.Item], room: CGFloat, ownAtLeft: Bool = false,
                      size: (_ item: PictureBurst.Item, _ beside: MessageRow?) -> CGSize?) -> [Item] {
        var result: [Item] = []
        // What the last line starts with, its size once one of yours comes after it (measuring all there
        // is takes a while) and how much of its height is taken; nil where none can join it.
        var open: (item: PictureBurst.Item, size: CGSize?, taken: CGFloat)?
        // Whether the next one is under a message or something that happened.
        var rules = false
        for item in items {
            guard let message = item.rows[0].message else {
                // A day that starts at the "New" line goes on that line.
                if case .dateDivider(let day) = item.rows[0].kind, case .row(var line, _)? = result.last, case .readMarker = line.kind {
                    line.kind = .readMarker(day: day)
                    result[result.count - 1] = .row(line)
                    continue
                }
                let isNotice = if case .notice = item.rows[0].kind { true } else { false }
                result.append(.row(item.rows[0], isRuled: rules && isNotice))
                rules = isNotice
                open = nil
                continue
            }
            defer { rules = true }
            if message.isOwn, !ownAtLeft {
                if case .row(let row) = item, let last = open, case .line(var line)? = result.last,
                   let first = last.size ?? size(last.item, nil),
                   let own = size(item, line.firstMessage), first.width + gap + roomToReact + own.width <= room,
                   last.taken == 0 || last.taken + own.height <= first.height {
                    line.answers.append(row)
                    line.leastFirst = first.width
                    line.leastAnswers = max(line.leastAnswers, own.width)
                    result[result.count - 1] = .line(line)
                    open = (last.item, first, last.taken + own.height)
                } else {
                    result.append(.line(IRCLine(first: item, isRuled: rules)))
                    open = nil
                }
            } else {
                result.append(.line(IRCLine(first: item, isRuled: rules)))
                open = (item, nil, 0)
            }
        }
        return result
    }
}

/// How wide a message's words are in one line, as the conversation draws them.
enum LineWidth {
    /// - Parameter emojiSize: how large a message of nothing but a few emoji is drawn; nil for one
    ///   that isn't, or where they're drawn as any text.
    /// - Returns: nil for what doesn't go in one line of words: several lines, headings, tables,
    ///   blocks of code, a few custom emoji drawn large.
    static func words(_ rendered: RenderedMessage, prefix: String = "", isEdited: Bool, isItalic: Bool = false,
                      emojiSize: CGFloat? = nil) -> CGFloat? {
        // Asked again for every message there is, whenever something in the conversation changes.
        let key = "\(prefix)\u{1}\(isEdited)\(isItalic)\(emojiSize ?? 0)"
        if let known = rendered.widths.known[key] { return known }
        let width = measured(rendered, prefix: prefix, isEdited: isEdited, isItalic: isItalic, emojiSize: emojiSize)
        rendered.widths.known[key] = .some(width)
        return width
    }

    /// What's been worked out of a rendered message, which is kept with it.
    final class Known: @unchecked Sendable {
        fileprivate var known: [String: CGFloat?] = [:]
        /// Itself cut short, for each width it has been drawn at (`LongText`).
        var short: [CGFloat: RenderedMessage?] = [:]
    }

    /// Whether some plain text is so long that it can't go in one line this wide, without measuring
    /// it: hardly a letter is narrower than this.
    static func isTooLong(_ text: String, for width: CGFloat) -> Bool {
        CGFloat(text.count) * 2.5 > width
    }

    private static func measured(_ rendered: RenderedMessage, prefix: String, isEdited: Bool, isItalic: Bool,
                                 emojiSize: CGFloat?) -> CGFloat? {
        guard rendered.segments.count == 1, case .text(let text)? = rendered.segments.first,
              !text.characters.isEmpty, !text.characters.contains(where: \.isNewline) else { return nil }
        let size = emojiSize ?? NSFont.systemFontSize
        var width = prefix.isEmpty ? 0 : Self.width(prefix, font(size: size, isItalic: isItalic))
        for run in text.runs {
            // A font of its own: code in the line, or else a heading or the like.
            let intent = run.inlinePresentationIntent ?? []
            let isCode = run.swiftUI.font == CodeStyle.font
            guard run.swiftUI.font == nil || isCode else { return nil }
            width += Self.width(String(text[run.range].characters),
                                font(size: size, isBold: intent.contains(.stronglyEmphasized),
                                     isItalic: isItalic || intent.contains(.emphasized), isCode: isCode || intent.contains(.code)))
        }
        if isEdited { width += Self.width(" (edited)", .preferredFont(forTextStyle: .caption1)) }
        return ceil(width) + 1
    }

    /// About the font a run of a message's text is drawn in; larger for a heading.
    static func font(of run: AttributedString.Runs.Run) -> NSFont {
        let intent = run.inlinePresentationIntent ?? []
        let isCode = run.swiftUI.font == CodeStyle.font
        let isHeading = run.swiftUI.font != nil && !isCode
        return font(size: NSFont.systemFontSize * (isHeading ? 1.3 : 1), isBold: isHeading || intent.contains(.stronglyEmphasized),
                    isItalic: intent.contains(.emphasized), isCode: isCode || intent.contains(.code))
    }

    static func width(_ text: String, _ font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }

    private static func font(size: CGFloat, isBold: Bool = false, isItalic: Bool = false, isCode: Bool = false) -> NSFont {
        let weight: NSFont.Weight = isBold ? .semibold : .regular
        let font = isCode ? NSFont.monospacedSystemFont(ofSize: NSFont.preferredFont(forTextStyle: .callout).pointSize, weight: weight)
            : isBold ? NSFont.boldSystemFont(ofSize: size) : .systemFont(ofSize: size)
        guard isItalic else { return font }
        // Those given replace the font's own: a bold one would no longer be.
        let traits = font.fontDescriptor.symbolicTraits.union(.italic)
        return NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font
    }
}
