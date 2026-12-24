import AppKit

/// How wide the names column has to be for the names in a conversation (the IRC layout and Flow),
/// where the user hasn't dragged it to a width of their own.
///
/// It starts as wide as the room's names needed when it was last open, and gets wider as longer
/// names turn up in what loads, but no narrower while it's open: the messages would move sideways.
/// Someone's new name counts instead of their old one, though: at first a person can be known by
/// their ID alone.
struct NameColumnFit: Equatable {
    /// The widest the column gets by itself. A longer name is cut off, so that one person's long
    /// name doesn't take the room from everyone's messages.
    static let widest: CGFloat = 120

    /// What the names needed when the room was last open; 0 if that isn't known.
    let start: CGFloat
    /// The people whose messages have loaded, by user ID, as their messages name them.
    private var names: [String: String] = [:]
    /// What the longest of the names takes, by itself.
    private(set) var needed: CGFloat = 0

    init(start: CGFloat = 0) { self.start = start }

    /// Takes in who the messages in these rows are from. Returns whether that changed anything.
    mutating func note(_ rows: [TimelineRow]) -> Bool {
        var changed = false
        for row in rows {
            // Whoever goes on is named where they started.
            guard case .message(let message) = row.kind, message.showsHeader,
                  names[message.sender] != message.senderName else { continue }
            names[message.sender] = message.senderName
            changed = true
        }
        if changed { needed = names.map { Self.width(of: $1, userID: $0) }.max() ?? 0 }
        return changed
    }

    /// What the column is to start at when the room is next opened, if that has changed. Narrower
    /// than it started this time only with enough of the conversation loaded to say so: a room only
    /// looked into has its newest few messages, and the column would widen again as more load.
    func toRemember(rowsLoaded: Int) -> CGFloat? {
        needed > start || needed > 0 && needed < start && rowsLoaded >= Self.enoughRows ? needed : nil
    }
    static let enoughRows = 150

    /// The column's width, with a colon after each name or without.
    func width(hasColon: Bool, atMost limit: CGFloat = widest) -> CGFloat {
        let names = max(start, needed)
        guard names > 0 else { return IRCNameColumn.defaultWidth }
        return min(IRCNameColumn.clamped(ceil(names + (hasColon ? Self.colon : 0)) + 1), limit)
    }

    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .semibold)
    private static let colon = width(of: ":", in: font)

    /// The room for the name before an answer on another's line, in Flow, its colon included: whole
    /// points, for the layout to go by (`SharedLineLayout.Hang`).
    static func answerWidth(of name: String) -> CGFloat { ceil(width(of: name, in: font) + colon) }

    /// A name's width as `SenderColumnName` draws it: one that needs its user ID to tell it from
    /// another's has that under it, smaller.
    private static func width(of name: String, userID: String) -> CGFloat {
        let suffix = " (\(userID))"
        guard name.hasSuffix(suffix) else { return width(of: name, in: font) }
        return max(width(of: String(name.dropLast(suffix.count)), in: font),
                   width(of: userID, in: .preferredFont(forTextStyle: .caption1)))
    }

    private static func width(of text: String, in font: NSFont) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: font]).width
    }
}
