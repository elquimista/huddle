import MatrixRustSDK
import XCTest
@testable import Huddle

/// Which rooms the room list's filters keep (its chips, and View ▸ Show Only Unread Rooms or
/// Mentions): those with news, which their rows show in bold, or those mentioning you; and the
/// order it lists them in (View ▸ Sort Rooms By).
final class RoomListFilterTests: XCTestCase {
    private func room(_ change: (inout RoomSummary) -> Void = { _ in }) -> RoomSummary {
        var summary = RoomSummary(id: "!a:example.org", name: "General")
        change(&summary)
        return summary
    }

    func testWhatHasNews() {
        XCTAssertFalse(room().hasNews)
        XCTAssertTrue(room { $0.hasUnread = true; $0.hasNewMessages = true }.hasNews)
        XCTAssertTrue(room { $0.notifications = 2 }.hasNews)
        XCTAssertTrue(room { $0.mentions = 1 }.hasNews)
        XCTAssertTrue(room { $0.isInvite = true }.hasNews)
        XCTAssertTrue(room { $0.hasUnread = true; $0.isMarkedUnread = true }.hasNews)
        // Replies in a thread, unread, though the conversation itself is read.
        XCTAssertTrue(room { $0.unreadThreads = 1 }.hasNews)
    }

    /// Each filter's rooms: all; those with news; those mentioning you, unread (not an
    /// invitation, nor news alone, as Element's Mentions has it).
    func testWhatEachFilterKeeps() {
        let quiet = room(), news = room { $0.notifications = 3 }, mention = room { $0.mentions = 1; $0.notifications = 1 }
        let invite = room { $0.isInvite = true }
        XCTAssertEqual([quiet, news, mention, invite].map(RoomListFilter.all.keeps), [true, true, true, true])
        XCTAssertEqual([quiet, news, mention, invite].map(RoomListFilter.unread.keeps), [false, true, true, true])
        XCTAssertEqual([quiet, news, mention, invite].map(RoomListFilter.mentions.keeps), [false, false, true, false])
        // A mention in a muted room is still one.
        XCTAssertTrue(RoomListFilter.mentions.keeps(room { $0.notificationMode = .mute; $0.mentions = 2 }))
    }

    /// The Unread filter, when it was the only one, left on: the choice of it now, and the old
    /// setting gone; left off, nothing chosen.
    func testTheOldUnreadSettingCarriesOver() throws {
        let name = "RoomListFilterTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: RoomListFilter.oldUnreadKey)
        RoomListFilter.adoptOldSetting(defaults)
        XCTAssertEqual(defaults.string(forKey: RoomListFilter.key), "unread")
        XCTAssertNil(defaults.object(forKey: RoomListFilter.oldUnreadKey))
        defaults.removeObject(forKey: RoomListFilter.key)
        defaults.set(false, forKey: RoomListFilter.oldUnreadKey)
        RoomListFilter.adoptOldSetting(defaults)
        XCTAssertNil(defaults.string(forKey: RoomListFilter.key))
        XCTAssertNil(defaults.object(forKey: RoomListFilter.oldUnreadKey))
    }

    /// View ▸ Sort Rooms By: as they come (the most recent first), or by name, as Finder
    /// orders names, two of a name by ID.
    func testSortingByName() {
        let rooms = [("!1", "room 10"), ("!2", "Émile"), ("!3", "Room 2"), ("!4", "alpha"), ("!5", "Emile"), ("!0", "Emile")]
            .map { RoomSummary(id: $0.0, name: $0.1) }
        XCTAssertEqual(RoomListSort.activity.ordered(rooms).map(\.id), rooms.map(\.id))
        XCTAssertEqual(RoomListSort.name.ordered(rooms).map(\.name), ["alpha", "Emile", "Emile", "Émile", "Room 2", "room 10"])
        XCTAssertEqual(RoomListSort.name.ordered(rooms).prefix(3).map(\.id), ["!4", "!0", "!5"])
    }

    /// A muted room is meant to be quiet: its new messages aren't news, but a mention of you,
    /// or marking it unread yourself, is.
    func testAMutedRoom() {
        XCTAssertFalse(room { $0.notificationMode = .mute; $0.hasUnread = true; $0.hasNewMessages = true }.hasNews)
        XCTAssertTrue(room { $0.notificationMode = .mute; $0.mentions = 1 }.hasNews)
        XCTAssertTrue(room { $0.notificationMode = .mute; $0.hasUnread = true; $0.isMarkedUnread = true }.hasNews)
    }
}
