import AppKit

/// Where a conversation's "New" line goes: above the first message the user hasn't seen. The
/// account's read marker is at the message it has read up to, moved as they leave the room or
/// write in it; so in a conversation going on, whatever came next would have the line above
/// it, though the user watched it arrive. What came while they were watching isn't new to them.
struct NewLine {
    /// The last message that came while the user was watching.
    private(set) var seen: String?

    /// How far the server's clock may be behind this Mac's, in seconds, for a message to still
    /// be one that came while the user was watching.
    static let clockSlack: TimeInterval = 10

    /// The row the line goes above, if anything is new.
    /// - Parameters:
    ///   - rows: the conversation, without the line.
    ///   - marker: the row under what the account has read.
    ///   - own: rows of the user's own doing, which are never new to them.
    ///   - isShown: whether the line shows already. It stays then, until they answer or leave.
    ///   - watchedSince: since when the user has been watching the conversation's end, if they are.
    mutating func place(in rows: [TimelineRow], marker: Int, own: Set<String>, isShown: Bool,
                        watchedSince: Date?) -> Int? {
        func isNews(_ row: TimelineRow) -> Bool {
            switch row.kind {
            case .message(let message): !message.isOwn
            case .notice: !own.contains(row.id)
            case .dateDivider, .readMarker: false
            }
        }
        var start = marker
        if let seen, let index = rows.lastIndex(where: { $0.id == seen }) { start = max(start, index + 1) }
        guard let first = rows[start...].firstIndex(where: isNews) else { return nil }

        // Older ones only now loaded (the Mac was asleep, or Huddle not running) are news.
        if !isShown, let watchedSince, rows[first...].allSatisfy({ row in
            !isNews(row) || (row.messageDate ?? row.noticeDate ?? .distantPast) > watchedSince - Self.clockSlack
        }) {
            seen = rows.last(where: isNews)?.id
            return nil
        }
        // A new day's date is under the line, with its messages.
        var place = first
        while place > start, case .dateDivider = rows[place - 1].kind { place -= 1 }
        return place
    }

    // MARK: Whether anyone is there

    /// How long the Mac can go untouched with someone still taken to be watching, in seconds:
    /// a conversation left on screen by someone who went for lunch has news for them.
    static let awayAfter: TimeInterval = 120

    @MainActor static var isSomeoneThere: Bool {
        if DevHooks.assumesActive { return true }
        guard NSApp.isActive, let anyInput = CGEventType(rawValue: ~0) else { return false }
        return CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput) < awayAfter
    }
}
