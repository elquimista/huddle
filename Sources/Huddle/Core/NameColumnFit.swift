import AppKit

/// How wide the names column has to be for the names in a conversation (the IRC layout),
/// where the user hasn't dragged it to a width of their own.
///
/// It starts as wide as the room's longest name needed when it was last open, and gets wider as
/// longer names turn up in what loads, but no narrower while it's open: the messages would move
/// sideways. Someone's new name counts instead of their old one, though, last time's too: at first
/// a person can be known by their ID alone. Yours is at the row's other end, in a column of its own.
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
    /// You, by user ID.
    let own: String?
    /// The people whose messages have loaded, by user ID, as their messages name them.
    private var names: [String: String] = [:]
    /// The longest of those names but yours, and yours.
    private var loaded: Longest?
    private var ownName: CGFloat?

    init(start: Longest? = nil, own: String? = nil) {
        self.start = start?.person == own ? nil : start
        self.own = own
    }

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
            loaded = names.filter { $0.key != own }.map { Longest(person: $0, width: Self.width(of: $1, userID: $0)) }
                .max { $0.width < $1.width }
            ownName = own.flatMap { id in names[id].map { Self.width(of: $0, userID: id) } }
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

    /// The column's width.
    /// - Parameter hasYours: your own name is in it too (`RoomTimeline.putsOwnAtLeft`).
    func width(atMost limit: CGFloat = widest, hasYours: Bool = false) -> CGFloat {
        guard let needed = [longest?.width, hasYours ? ownName : nil].compactMap({ $0 }).max() else {
            return IRCNameColumn.defaultWidth
        }
        return min(IRCNameColumn.clamped(ceil(needed) + 1), limit)
    }

    /// Your own name's column: just as wide as it is.
    var ownWidth: CGFloat { min(ceil(ownName ?? 0) + 1, Self.widest) }

    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize, weight: .medium)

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
