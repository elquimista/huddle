import MatrixRustSDK
import XCTest
@testable import Huddle

/// Which rooms the room list's Unread filter keeps (View ▸ Show Only Unread Rooms): those with
/// news, which their rows show in bold.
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

    /// A muted room is meant to be quiet: its new messages aren't news, but a mention of you,
    /// or marking it unread yourself, is.
    func testAMutedRoom() {
        XCTAssertFalse(room { $0.notificationMode = .mute; $0.hasUnread = true; $0.hasNewMessages = true }.hasNews)
        XCTAssertTrue(room { $0.notificationMode = .mute; $0.mentions = 1 }.hasNews)
        XCTAssertTrue(room { $0.notificationMode = .mute; $0.hasUnread = true; $0.isMarkedUnread = true }.hasNews)
    }
}
