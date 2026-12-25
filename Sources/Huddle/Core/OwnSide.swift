import Foundation

/// Which side of the IRC layout your messages go at, in a room: at the right, across from those they
/// answer; or, in one where you do nearly all the writing (announcements, notes), at the left as
/// anyone's do, as there's hardly anything across from them.
///
/// It's settled while the room is out of sight, and kept with it (`OwnSides`): nothing changes sides in
/// front of the reader. Only a room never seen before settles it as its messages load.
struct OwnSide: Equatable {
    /// The newest messages are what counts.
    static let recent = 50
    /// How many it takes to tell, with older ones still to load; and in a room that has no more.
    static let enough = 20
    static let enoughInAll = 5
    /// The share of them that are yours for them to go to the left, and under which they go back: not
    /// the same, or a room near it would change from one visit to the next.
    static let nearlyAll = 0.9
    static let notNearlyAll = 0.75
    /// How long after a room never seen before is opened its messages are waited for.
    static let patience: TimeInterval = 3

    private(set) var isLeft: Bool
    /// Settled on an earlier visit.
    private var isKnown: Bool
    private var openedAt: Date?
    /// When the newest message was sent, of the first ones seen on a first visit: those that come in
    /// after it, in front of the reader, don't count until the next.
    private var newest: Date?

    /// - Parameter known: as it was last time; nil for a room not seen before.
    init(known: Bool? = nil) {
        isLeft = known ?? false
        isKnown = known != nil
    }

    /// What the messages say, up to the one sent at some time: nil if there are too few to tell.
    static func isLeft(_ rows: [TimelineRow], upTo newest: Date? = nil, isAll: Bool, now isLeft: Bool) -> Bool? {
        var count = 0, own = 0
        for row in rows.reversed() {
            guard let message = row.message else { continue }
            if let newest, message.date > newest { continue }
            count += 1
            if message.isOwn { own += 1 }
            if count == recent { break }
        }
        guard count >= (isAll ? enoughInAll : enough) else { return isAll ? false : nil }
        return Double(own) >= Double(count) * (isLeft ? notNearlyAll : nearlyAll)
    }

    /// The room has these messages now, all there are or not. Returns whether it's settled by them.
    mutating func note(_ rows: [TimelineRow], isAll: Bool, at now: Date = Date()) -> Bool {
        if let openedAt, isKnown || now.timeIntervalSince(openedAt) > Self.patience { return false }
        // First in sight, it goes by however few there are, rather than change sides once there are more.
        let isFirst = openedAt != nil
        if isFirst, newest == nil { newest = rows.last { $0.message != nil }?.message?.date }
        guard let isLeft = Self.isLeft(rows, upTo: isFirst ? newest : nil, isAll: isAll || isFirst,
                                       now: isKnown && self.isLeft) else { return false }
        self.isLeft = isLeft
        // While it's first open, more of them can still say otherwise.
        if !isFirst { isKnown = true }
        return true
    }

    mutating func opened(at now: Date = Date()) { openedAt = openedAt ?? now }
    mutating func left() { openedAt = nil }
}

/// The side in each room that has been opened, by room ID.
@MainActor
final class OwnSides {
    static let shared = OwnSides()
    private static let key = "ircOwnAtLeft"
    private var sides: [String: Bool]

    private init() {
        sides = (UserDefaults.standard.dictionary(forKey: Self.key) ?? [:]).compactMapValues { $0 as? Bool }
    }

    func isLeft(in roomID: String) -> Bool? { sides[roomID] }

    func set(_ isLeft: Bool, in roomID: String) {
        guard sides[roomID] != isLeft else { return }
        sides[roomID] = isLeft
        UserDefaults.standard.set(sides, forKey: Self.key)
    }
}
