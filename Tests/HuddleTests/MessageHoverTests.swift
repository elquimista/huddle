import AppKit
import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// Which message shows its hover actions: the one the pointer is on, by where it is
/// (MessageHover.swift, ConversationTableController).
@MainActor
final class MessageHoverTests: XCTestCase {
    private func message(_ id: String) -> ConversationItem {
        .row(TimelineRow(id: id, kind: .message(MessageRow(
            itemID: .eventId(eventId: id), sender: "@bob:example.org", senderName: "Bob", senderAvatarURL: nil,
            isOwn: false, date: Date(timeIntervalSince1970: 100), body: .text("hello")))))
    }

    /// Four rows of 50 points, 600 wide: a, a line that is no message, b and c.
    private func makeTable() -> ConversationTableController {
        let controller = ConversationTableController()
        controller.estimate = { _, _ in 50 }
        controller.update(items: [message("a"), .row(TimelineRow(id: "joined", kind: .notice("Carol joined"))),
                                  message("b"), message("c")],
                          width: 600, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                          configuration: "", environment: EnvironmentValues()) { _ in AnyView(Color.clear.frame(height: 50)) }
        return controller
    }

    func testTheMessageAtAPoint() {
        let table = makeTable()
        func at(_ x: CGFloat, _ y: CGFloat) -> String? { table.message(at: NSPoint(x: x, y: y), active: nil, bars: [:]) }
        XCTAssertEqual(at(300, 10), "a")
        XCTAssertNil(at(300, 75), "a line that is no message")
        XCTAssertEqual(at(300, 101), "b")
        XCTAssertEqual(at(300, 199), "c")
        XCTAssertNil(at(300, 230), "under the last")
        XCTAssertNil(at(10, 10), "in the margin")
        XCTAssertNil(at(590, 10), "in the margin")
    }

    /// The hover bar's upper half is over the message above, and still its own message's.
    func testTheHoverBarKeepsItsMessage() {
        let table = makeTable()
        let bars = ["c": CGRect(x: 400, y: -28, width: 150, height: 32)]
        XCTAssertEqual(table.message(at: NSPoint(x: 450, y: 130), active: "c", bars: bars), "c")
        XCTAssertEqual(table.message(at: NSPoint(x: 450, y: 110), active: "c", bars: bars), "b", "above the bar")
        XCTAssertEqual(table.message(at: NSPoint(x: 300, y: 130), active: "c", bars: bars), "b", "beside the bar")
        // One kept up by its open menu, with the pointer come to it from another message.
        XCTAssertEqual(table.message(at: NSPoint(x: 450, y: 130), active: "a", bars: bars), "c")
        // One whose message has gone.
        XCTAssertEqual(table.message(at: NSPoint(x: 450, y: 130), active: nil, bars: ["gone": bars["c"]!]), "b")
    }

    private func settle() async {
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
    }

    /// A message that never hears the pointer leave doesn't get its actions back once the pointer
    /// is off the conversation.
    func testAMessageThatNeverHearsThePointerLeave() async {
        let hover = MessageHoverState()
        var pointedAt: String? = "a"
        hover.locate = { _, _ in pointedAt }
        hover.pointer(isOver: true, message: "a")
        hover.resolveSoon()
        await settle()
        XCTAssertTrue(hover.row("a").isActive)

        pointedAt = "b"
        hover.resolveSoon()
        await settle()
        XCTAssertFalse(hover.row("a").isActive)
        XCTAssertTrue(hover.row("b").isActive)

        pointedAt = nil
        hover.pointer(isOver: false, message: "b")
        hover.resolveSoon()
        await settle()
        XCTAssertFalse(hover.row("a").isActive)
        XCTAssertFalse(hover.row("b").isActive)
    }

    /// A message's view made anew before the old one goes watches the flag that is still used.
    func testAMessageMadeAnewKeepsItsFlag() async {
        let hover = MessageHoverState()
        hover.locate = { _, _ in "a" }
        let watched = hover.row("a")
        hover.forget("a")
        await settle()
        XCTAssertTrue(watched.isActive)
    }
}
