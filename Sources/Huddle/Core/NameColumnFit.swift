import AppKit

/// How wide the names column has to be for the names in a conversation (the IRC layout and Flow),
/// where the user hasn't dragged it to a width of their own.
///
/// It starts as wide as the room's longest name needed when it was last open, and gets wider as
/// longer names turn up in what loads, but no narrower while it's open: the messages would move
/// sideways. Someone's new name counts instead of their old one, though, last time's too: at first
/// a person can be known by their ID alone.
struct NameColumnFit: Equatable {
    /// The widest the column gets by itself. A longer name is cut off, so that one person's long
    /// name doesn't take the room from everyone's messages.
    static let widest: CGFloat = 120

    /// The longest name: whose it is, by user ID, and what it takes by itself.
    struct Longest: Equatable {
        let person: String
        let width: CGFloat
    }

    /// The longest when the room was last open, if that's known.
    let start: Longest?
    /// The people whose messages have loaded, by user ID, as their messages name them.
    private var names: [String: String] = [:]
    /// The longest of those names.
    private var loaded: Longest?

    init(start: Longest? = nil) { self.start = start }

    /// The one the column is as wide as: last time's until that person's messages load, which say
    /// what they're called now.
    var longest: Longest? {
        guard let start, names[start.person] == nil, start.width > loaded?.width ?? 0 else { return loaded }
        return start
    }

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
        if changed {
            loaded = names.map { Longest(person: $0, width: Self.width(of: $1, userID: $0)) }.max { $0.width < $1.width }
        }
        return changed
    }

    /// What the column is to start at when the room is next opened. Last time's longest is dropped
    /// only with enough of the conversation loaded, or all of it, and nothing from that person: a
    /// room only looked into has its newest few messages, and the column would widen again as more
    /// load.
    func toRemember(rowsLoaded: Int, isAll: Bool) -> Longest? {
        isAll || rowsLoaded >= Self.enoughRows ? loaded ?? start : longest
    }
    static let enoughRows = 150

    /// The column's width, with a colon after each name or without.
    func width(hasColon: Bool, atMost limit: CGFloat = widest) -> CGFloat {
        guard let longest else { return IRCNameColumn.defaultWidth }
        return min(IRCNameColumn.clamped(ceil(longest.width + (hasColon ? Self.colon : 0)) + 1), limit)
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
