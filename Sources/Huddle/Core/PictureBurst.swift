import Foundation

/// Pictures someone sent one after another, side by side in one row of the conversation
/// (`PictureStrip`), each still a message of its own. It goes by its first picture's ID, so it's the
/// same row as more join it.
struct PictureBurst: Equatable, Identifiable {
    /// Never empty; all pictures, or all stickers, of one person's run.
    let rows: [TimelineRow]

    var id: String { rows[0].id }
    var messages: [MessageRow] { rows.compactMap(\.message) }

    /// The message whose read receipts the row shows: the last one's ticks, and everyone who has
    /// read up to any of the pictures, so that nobody goes missing. Someone who has read only some
    /// of them is said to have, in the list of readers (`Reader.upTo`).
    var receiptMessage: MessageRow? {
        let messages = messages
        guard var last = messages.last else { return nil }
        for message in messages.dropLast().reversed() {
            for var reader in message.readers where !last.readers.contains(where: { $0.id == reader.id }) {
                reader.upTo = "an earlier picture"
                last.readers.append(reader)
            }
        }
        return last
    }

    // MARK: Which pictures go together

    /// Whether a message is a picture that goes with others. Its reactions and thread go on it there.
    private static func isInBurst(_ message: MessageRow) -> Bool {
        guard case .image = message.body else { return false }
        return message.shield == nil && message.sendState != .failed
    }

    /// Whether the row there is a picture that goes with the one before it: of the same kind
    /// (pictures with pictures, stickers with stickers), and with nothing said with it. A caption
    /// or a quote is only ever a burst's first picture's.
    private static func joinsLast(_ index: Int, in rows: [TimelineRow]) -> Bool {
        guard rows.indices.contains(index - 1), rows.indices.contains(index),
              let message = rows[index].message, !message.showsHeader, message.replyTo == nil, isInBurst(message),
              let last = rows[index - 1].message, isInBurst(last),
              case .image(let image) = message.body, case .image(let previous) = last.body else { return false }
        return image.caption == nil && image.isSticker == previous.isSticker
    }

    /// The pictures a message's was sent with, one after another, itself among them. Only itself
    /// if none go with it.
    static func messages(around eventID: String, in rows: [TimelineRow]) -> [MessageRow] {
        guard let index = rows.lastIndex(where: { $0.eventID == eventID }) else { return [] }
        var first = index, last = index
        while joinsLast(first, in: rows) { first -= 1 }
        while joinsLast(last + 1, in: rows) { last += 1 }
        return rows[first...last].compactMap(\.message)
    }

    enum Item: Equatable {
        case row(TimelineRow)
        case burst(PictureBurst)

        /// Never empty.
        var rows: [TimelineRow] {
            switch self {
            case .row(let row): [row]
            case .burst(let burst): burst.rows
            }
        }
    }

    /// The rows, each by itself but for pictures sent one after another.
    /// - Parameters:
    ///   - first: the first row wanted; in the middle of a burst, all of the burst is there.
    ///   - alone: a row no picture goes with (a thread's first message).
    static func items(for rows: [TimelineRow], from first: Int = 0, alone: String? = nil) -> [Item] {
        func joins(_ index: Int) -> Bool { joinsLast(index, in: rows) && rows[index - 1].id != alone }
        var start = first
        while joins(start) { start -= 1 }
        var items: [Item] = []
        while start < rows.count {
            var end = start + 1
            while joins(end) { end += 1 }
            items.append(end - start > 1 ? .burst(PictureBurst(rows: Array(rows[start..<end]))) : .row(rows[start]))
            start = end
        }
        return items
    }
}

/// Where the pictures of a burst go: rows of one shared height, each picture in its own shape.
/// They're as tall as they'd be by themselves, until they fill a row, which is then as wide as the
/// strip. The last row isn't stretched, and has more than one picture where the row above can take
/// it. A long burst stops at two rows, until it's asked for whole.
struct PictureStrip: Equatable {
    /// How tall a row gets with pictures in it that are shorter by themselves, as wide ones are:
    /// tall ones beside them aren't to be slivers.
    static let mixedHeight: CGFloat = 220
    /// How short a row gets to take one more picture, which starts the next row otherwise.
    static let shortestRow: CGFloat = 100
    /// How short a row gets to take the last picture, which would be in a row by itself otherwise.
    static let shortestWithLast: CGFloat = 120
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
        if rows.count > 1, let last = rows.last, last.pictures.count == 1, !last.isFull {
            let joined = rows[rows.count - 2].pictures.lowerBound..<shapes.count
            let filled = height(shapes[joined].reduce(0, +), joined.count)
            if filled >= Self.shortestWithLast, filled <= tallest {
                rows.removeLast(2)
                rows.append((joined, filled, true))
            }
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
