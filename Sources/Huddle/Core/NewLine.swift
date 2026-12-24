import AppKit
import Observation

/// Where a conversation's "New" line goes: above the first message the user hasn't seen. The
/// account's read marker is at the message it has read up to, moved as they leave the room or
/// write in it; so in a conversation going on, whatever came next would have the line above
/// it, though the user watched it arrive. What came while they were watching isn't new to them.
struct NewLine {
    /// The line's own row.
    static let id = "huddle-new"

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

    // MARK: What's under it

    /// What's new to the user, for the way to it (`NewMessagesPill`).
    struct Messages: Equatable {
        /// The first new message, which tells one "New" line from the next; nil while where the
        /// new ones start isn't loaded.
        var first: String?
        /// How many there are, from others; those loaded, while their start isn't.
        var count: Int
    }

    /// The messages under the line in these rows, if it's there with any under it.
    static func messages(in rows: [TimelineRow]) -> Messages? {
        guard let line = rows.lastIndex(where: { $0.id == id }) else { return nil }
        let new = rows[line...].filter { $0.message?.isOwn == false }
        return new.first.map { Messages(first: $0.id, count: new.count) }
    }

    /// The room on screen, for Go ▸ Jump to New Messages: the way up to its "New" line.
    @MainActor @Observable
    final class OpenRoom {
        static let shared = OpenRoom()
        private var timeline: RoomTimeline?
        @ObservationIgnored private var view: UUID?

        /// A view of the room has come on screen, or gone: another may have taken its place already.
        func shows(_ timeline: RoomTimeline?, in view: UUID) {
            guard timeline != nil || view == self.view else { return }
            self.view = timeline == nil ? nil : view
            self.timeline = timeline
        }

        var hasNew: Bool { timeline?.newMessages != nil }
        func goToNew() { timeline?.isAskedForNew = true }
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
