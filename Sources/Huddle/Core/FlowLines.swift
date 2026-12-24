import Foundation

/// A line of the Flow layout, one row of the conversation's table: a message with it to itself,
/// a few short ones side by side, one person's and the quick answers to them, the pictures
/// someone sent one after another, or what happened in the room. It goes by its first row's ID,
/// so it's the same line as more joins it. The other layouts have one for pictures only
/// (`itemsWithPicturesTogether`).
struct FlowLine: Equatable, Identifiable {
    enum Kind: Equatable {
        /// A message by itself: a long one, a reply, one with a link or a thread, a picture, a file.
        case single
        /// Short messages, one after another as words are, going on to a next line as they must.
        case shared
        /// Pictures in rows of one height (`PictureStrip`).
        case pictures
        /// What happened in the room: people joining, changing their names, calls.
        case notices
    }

    let kind: Kind
    /// Never empty; all messages, or all notices. One person's run, but for the answers on a line
    /// of short ones.
    let rows: [TimelineRow]
    /// Whether a date or the "New" line is right above it.
    var isUnderDivider = false
    /// Whether the messages before it ended with an answer: whoever goes on from theirs starts a
    /// turn here, as the line above starts with someone else.
    var followsAnswer = false

    var id: String { rows[0].id }
    var messages: [MessageRow] { rows.compactMap(\.message) }

    /// Whether it's where someone starts to talk, or goes on from an answer on a line of another's.
    var startsTurn: Bool { rows[0].message.map { $0.showsHeader || followsAnswer } ?? false }
    /// Whether it stands a little apart from the line above: a turn and a notice do, but for under
    /// a date or the "New" line, which has space of its own around it.
    var standsApart: Bool { (startsTurn || kind == .notices) && !isUnderDivider }

    /// The rows that are someone else's answers, who is named before them.
    var answers: Set<String> {
        Set(zip(rows, rows.dropFirst()).compactMap { $0.message?.sender == $1.message?.sender ? nil : $1.id })
    }

    /// The message whose read receipts the line shows, at its end: the last one's ticks, and
    /// everyone who has read up to any message of the line, so that nobody goes missing. Someone
    /// who has read only part of it is said to have, in the list of readers (`Reader.upTo`).
    var receiptMessage: MessageRow? {
        let messages = messages
        guard var last = messages.last else { return nil }
        guard messages.count > 1 else { return last }
        for message in messages.dropLast().reversed() {
            for var reader in message.readers where !last.readers.contains(where: { $0.id == reader.id }) {
                reader.upTo = Self.name(of: message)
                last.readers.append(reader)
            }
        }
        // Yours, answered on the same line, keeps its ticks.
        if !last.isOwn, last.delivery == nil, let own = messages.last(where: { $0.delivery != nil }) {
            last.delivery = own.delivery
            last.readDate = own.readDate
            last.readDateIsExact = own.readDateIsExact
        }
        return last
    }

    /// What a message is called where one of several is meant: its words, or that it's a picture.
    private static func name(of message: MessageRow) -> String {
        switch message.body {
        case .text(let text), .emote(let text): "“\(text.trimmingCharacters(in: .whitespacesAndNewlines))”"
        case .image: "an earlier picture"
        default: "an earlier message"
        }
    }

    // MARK: Which messages share a line

    /// The longest message that shares a line with others, in letters: about a third of a
    /// conversation of ordinary width.
    static let longestShared = 40
    /// The longest quick answer, in letters, which goes on the line of what it answers though it's
    /// from someone else; and the longest name to go before it.
    static let longestAnswer = 20
    /// How soon after the message before it an answer comes, in seconds.
    static let answersWithin: TimeInterval = 120

    /// Tags whose text stands on lines of its own. (A single paragraph is only how some apps wrap
    /// every message; several aren't.)
    private static let blockTags = ["<pre", "<ul", "<ol", "<blockquote", "<table", "<details", "<hr", "<br",
                                    "<h1", "<h2", "<h3", "<h4", "<h5", "<h6"]

    /// Whether a message is short and plain enough to share its line. Not a reply, whose quote
    /// goes above it, nor one with something under it: a thread, a doubt about its sender, why it
    /// wasn't sent.
    static func canShare(_ message: MessageRow) -> Bool {
        guard message.replyTo == nil, message.thread == nil, message.shield == nil,
              message.sendState != .failed else { return false }
        switch message.body {
        case .text(let text):
            return isShort(text, html: message.html)
        case .emote(let text):
            return isShort(message.senderName + text, html: message.html)
        case .redacted, .undecryptable(nil):
            return true
        default:
            return false
        }
    }

    /// Whether a message is a quick answer to the line it comes right after: a few words, soon
    /// after the last, from someone who isn't on the line yet. So a line is what someone said and
    /// the answers to it, one from each; whoever speaks again starts the next. Not from someone
    /// whose name needs their Matrix ID to tell them from another's: that takes the names' column.
    private static func isAnswer(_ message: MessageRow, to line: [TimelineRow]) -> Bool {
        guard let last = line.last?.message, case .text(let text) = message.body, fits(text, longestAnswer),
              abs(message.date.timeIntervalSince(last.date)) < answersWithin,
              fits(message.senderName, longestAnswer),
              !message.senderName.hasSuffix(" (\(message.sender))") else { return false }
        return !line.contains { $0.message?.sender == message.sender }
    }

    /// Whether a text is on one line and no longer than so many letters.
    private static func fits(_ text: String, _ most: Int) -> Bool {
        // Chinese, Japanese and Korean letters, and emoji, are about two others wide.
        var letters = 0
        for character in text.trimmingCharacters(in: .whitespacesAndNewlines) {
            if character.isNewline { return false }
            letters += (character.unicodeScalars.first?.value ?? 0) >= 0x1100 ? 2 : 1
            if letters > most { return false }
        }
        return true
    }

    private static func isShort(_ text: String, html: String?) -> Bool {
        guard fits(text, longestShared) else { return false }
        guard let html = html?.lowercased() else { return true }
        return !blockTags.contains(where: html.contains) && html.components(separatedBy: "<p>").count <= 2
    }

    /// Whether a message is a picture that goes in a strip with others. Its reactions and thread
    /// go on it there.
    static func isInStrip(_ message: MessageRow) -> Bool {
        guard case .image = message.body else { return false }
        return message.shield == nil && message.sendState != .failed
    }

    /// Whether a picture goes in the strip `line` is, or would become with it: after one of the
    /// same kind (pictures with pictures, stickers with stickers), and with nothing said with it.
    /// A caption or a quote goes above the strip, so it's only ever its first picture's.
    private static func picture(_ message: MessageRow, joins last: MessageRow) -> Bool {
        guard isInStrip(message), isInStrip(last), message.replyTo == nil,
              case .image(let image) = message.body, case .image(let previous) = last.body else { return false }
        return image.caption == nil && image.isSticker == previous.isSticker
    }

    /// Whether the row there is a picture that goes in a strip with the one before it.
    private static func isPictureJoiningLast(_ index: Int, in rows: [TimelineRow]) -> Bool {
        guard rows.indices.contains(index - 1), rows.indices.contains(index),
              let message = rows[index].message, !message.showsHeader, let last = rows[index - 1].message else { return false }
        return picture(message, joins: last)
    }

    /// The pictures a message's was sent with, one after another, itself among them: those of its
    /// strip. Only itself if none go with it.
    static func burst(around eventID: String, in rows: [TimelineRow]) -> [MessageRow] {
        guard let index = rows.lastIndex(where: { $0.eventID == eventID }) else { return [] }
        var first = index, last = index
        while isPictureJoiningLast(first, in: rows) { first -= 1 }
        while isPictureJoiningLast(last + 1, in: rows) { last += 1 }
        return rows[first...last].compactMap(\.message)
    }

    /// The rows as the other layouts have them, each by itself but for pictures sent one after
    /// another, which are a line, as in Flow.
    /// - Parameters:
    ///   - first: the first row wanted; in the middle of a strip, all of the strip is there.
    ///   - lastOfLine: as `items` has it.
    static func itemsWithPicturesTogether(_ rows: [TimelineRow], from first: Int = 0, lastOfLine: String? = nil) -> [Item] {
        func joins(_ index: Int) -> Bool {
            isPictureJoiningLast(index, in: rows) && rows[index - 1].id != lastOfLine
        }
        var start = first
        while joins(start) { start -= 1 }
        var items: [Item] = []
        while start < rows.count {
            var end = start + 1
            while joins(end) { end += 1 }
            items.append(end - start > 1 ? .line(FlowLine(kind: .pictures, rows: Array(rows[start..<end]))) : .row(rows[start]))
            start = end
        }
        return items
    }

    /// These rows in lines, each a line or, for a date and the "New" line, a row as ever.
    /// - Parameters:
    ///   - first: the first row wanted: lines before it are left out, one it's in the middle of isn't.
    ///   - lastOfLine: a row nothing after it shares a line with (a thread's first message).
    ///   - standsAlone: whether a message keeps its line for a reason of the conversation's
    ///     (a link that gets a preview).
    static func items(for rows: [TimelineRow], from first: Int = 0, lastOfLine: String? = nil,
                      standsAlone: (MessageRow) -> Bool = { _ in false }) -> [Item] {
        var items: [Item] = []
        var open: (kind: Kind, rows: [TimelineRow])?
        // Whether messages joining the open line would be short ones, as all those on it are.
        var isOpenToWords = false
        // Whether there's an answer on the open line, and whether there was on the last one of messages.
        var hasAnswers = false
        var followsAnswer = false
        var isUnderDivider = false

        func close(before index: Int) {
            if let open {
                if index > first {
                    items.append(.line(FlowLine(kind: open.kind, rows: open.rows, isUnderDivider: isUnderDivider,
                                                followsAnswer: followsAnswer && open.kind != .notices)))
                }
                isUnderDivider = false
                if open.kind != .notices { followsAnswer = hasAnswers }
            }
            open = nil
            isOpenToWords = false
            hasAnswers = false
        }

        for (index, row) in rows.enumerated() {
            switch row.kind {
            case .message(let message):
                let isWords = canShare(message) && !standsAlone(message)
                if let line = open, let last = line.rows.last?.message, line.rows.last?.id != lastOfLine {
                    let goesOn = !message.showsHeader
                    // Whoever answered and goes on starts a line, with their name first: on this
                    // one, it would be among another's.
                    if isWords, isOpenToWords, goesOn ? !hasAnswers : isAnswer(message, to: line.rows) {
                        open?.rows.append(row)
                        if !goesOn { hasAnswers = true }
                        continue
                    }
                    if goesOn, picture(message, joins: last) {
                        open = (.pictures, line.rows + [row])
                        continue
                    }
                }
                close(before: index)
                open = (isWords ? .shared : .single, [row])
                isOpenToWords = isWords
            case .notice:
                if open?.kind == .notices {
                    open?.rows.append(row)
                } else {
                    close(before: index)
                    open = (.notices, [row])
                }
            case .dateDivider, .readMarker:
                close(before: index)
                isUnderDivider = true
                if index >= first { items.append(.row(row)) }
            }
        }
        close(before: rows.count)
        return items
    }

    enum Item: Equatable {
        case line(FlowLine)
        case row(TimelineRow)
    }
}

/// Where the pictures of a strip go, in any layout: rows of one shared height, each picture in its
/// own shape. They're as tall as they'd be by themselves, until they fill a row, which is then as
/// wide as the strip. The last row isn't stretched, and a long burst stops at two rows, until it's
/// asked for whole.
struct PictureStrip: Equatable {
    /// How tall a row gets with pictures in it that are shorter by themselves, as wide ones are:
    /// tall ones beside them aren't to be slivers.
    static let mixedHeight: CGFloat = 220
    /// How short a row gets to take one more picture, which starts the next row otherwise.
    static let shortestRow: CGFloat = 100
    static let spacing: CGFloat = 4
    /// How many rows show until the rest is asked for.
    static let rowsAtFirst = 2

    /// The pictures that show, in order: one frame each.
    var frames: [CGRect] = []
    var size = CGSize.zero
    /// Around the pictures of the last row, which may end short of the strip.
    var lastRow = CGRect.zero
    /// How many pictures the last frame stands for, itself among them, when not all show: "+5".
    var more = 0

    /// - Parameters:
    ///   - pictures: each picture's size as it would be drawn by itself (never enlarged).
    ///   - endsAtRight: whether a row that isn't full keeps to the right (your own, in bubbles).
    init(_ pictures: [CGSize], width: CGFloat, showsAll: Bool = false, endsAtRight: Bool = false) {
        guard !pictures.isEmpty, width > 0 else { return }
        let shapes = pictures.map { $0.width > 0 && $0.height > 0 ? $0.width / $0.height : 4 / 3 }
        // As tall as the shortest of them is by itself, so that none is enlarged; but for one much
        // shorter than the others.
        let heights = pictures.map(\.height).filter { $0 > 0 }
        let tallest = max(24, heights.min() ?? Self.mixedHeight, min(Self.mixedHeight, heights.max() ?? 0))
        let shortest = min(tallest, Self.shortestRow)

        var rows: [(pictures: Range<Int>, height: CGFloat, isFull: Bool)] = []
        var start = 0
        var shape: CGFloat = 0
        /// How tall a row is with these pictures side by side, all of its width taken.
        func height(_ shape: CGFloat, _ count: Int) -> CGFloat {
            max(1, (width - Self.spacing * CGFloat(count - 1)) / shape)
        }
        for index in shapes.indices {
            if index > start, height(shape + shapes[index], index - start + 1) < shortest {
                let filled = height(shape, index - start)
                rows.append((start..<index, min(tallest, filled), filled <= tallest))
                start = index
                shape = 0
            }
            shape += shapes[index]
            let filled = height(shape, index - start + 1)
            guard filled <= tallest else { continue }
            // Where there's room for hardly one, two go side by side if they aren't too small.
            if index == start, index + 1 < shapes.count, height(shape + shapes[index + 1], 2) >= shortest { continue }
            rows.append((start..<index + 1, filled, true))
            start = index + 1
            shape = 0
        }
        if start < shapes.count {
            // As tall as the row above, so that they line up.
            let above = rows.last.map { max($0.height, shortest) } ?? tallest
            rows.append((start..<shapes.count, min(tallest, above), false))
        }

        if !showsAll, rows.count > Self.rowsAtFirst {
            rows.removeSubrange(Self.rowsAtFirst...)
            more = pictures.count - (rows.last?.pictures.upperBound ?? 0) + 1
        }

        var y: CGFloat = 0
        for row in rows {
            let height = row.height.rounded()
            var x: CGFloat = 0
            for index in row.pictures {
                let isLast = index == row.pictures.upperBound - 1
                let right = row.isFull && isLast ? width : x + shapes[index] * row.height
                // On whole points, so that no picture is drawn between two.
                frames.append(CGRect(x: x.rounded(), y: y, width: right.rounded() - x.rounded(), height: height))
                x = right + Self.spacing
            }
            y += height + Self.spacing
        }
        size = CGSize(width: frames.map(\.maxX).max() ?? 0, height: y - Self.spacing)
        if endsAtRight {
            for row in rows {
                let left = size.width - frames[row.pictures.upperBound - 1].maxX
                for index in row.pictures { frames[index].origin.x += left }
            }
        }
        lastRow = frames.suffix(rows.last?.pictures.count ?? 0).reduce(.null) { $0.union($1) }
    }
}
