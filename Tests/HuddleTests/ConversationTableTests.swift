import AppKit
import SwiftUI
import XCTest
@testable import Huddle

/// The conversation's table (`ConversationTableController`).
@MainActor
final class ConversationTableTests: XCTestCase {
    private func turn(_ seconds: TimeInterval) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

    /// An update that comes while the table is making rows waits until it's done. SwiftUI can run
    /// one then and there, as a row is given what it shows: older messages had come in above and
    /// were left out again as the table went to its end. AppKit throws at rows taken out at that
    /// moment ("can not happen while updating visible rows"), and the app crashed (2026-12-23).
    func testAnUpdateWhileRowsAreMadeWaits() {
        let rows = (0..<90).map { ConversationItem.row(TimelineRow(id: "row \($0)", kind: .notice("\($0)"))) }
        let controller = ConversationTableController()
        controller.followsNewest = false
        controller.estimate = { _, _ in 40 }
        var comesMeanwhile: (() -> Void)?
        func update(_ items: [ConversationItem]) {
            controller.update(items: items, width: 400, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                              configuration: "", environment: EnvironmentValues()) { item in
                let now = comesMeanwhile
                comesMeanwhile = nil
                now?()
                return AnyView(Text(item.id).frame(height: 40))
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        update(rows)
        window.layoutIfNeeded()
        turn(0.1)

        // Two of them, of which the later holds.
        comesMeanwhile = { update(Array(rows[30...])); update(Array(rows[60...])) }
        controller.scrollToEnd()
        turn(0.1)
        XCTAssertNil(comesMeanwhile, "rows made for the scroll")
        XCTAssertEqual(controller.items.map(\.id), rows[60...].map(\.id))
        controller.scrollView.removeFromSuperview()
    }

    /// A right-click on a message's text opens the message's menu, as one beside it does. (It
    /// opened the text's own, and selected a word: the table's rows weren't known for SwiftUI's.)
    func testARightClickOnTextOpensTheMessagesMenu() throws {
        let controller = ConversationTableController()
        controller.estimate = { _, _ in 40 }
        controller.update(items: [.row(TimelineRow(id: "row", kind: .notice("")))], width: 400,
                          insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                          configuration: "", environment: EnvironmentValues()) { _ in
            AnyView(Text(verbatim: "Words that can be selected").textSelection(.enabled)
                .frame(width: 400, height: 40, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu { Button("Reply") {}; Button("Copy Text") {} })
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        window.layoutIfNeeded()
        turn(0.1)

        func menu(atX x: CGFloat) throws -> [String]? {
            // The one row stands at the foot of the conversation.
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: .rightMouseDown, location: NSPoint(x: x, y: 20), modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            XCTAssertIdentical(event.window, window)
            return MessageTextMenu.menu(for: event)?.menu.items.map(\.title)
        }
        XCTAssertNotNil(SelectableText.field(in: window, at: NSPoint(x: 40, y: 20)), "text under the pointer")
        XCTAssertEqual(try menu(atX: 40), ["Reply", "Copy Text"])
        // Beside the text, SwiftUI opens the same menu by itself.
        XCTAssertNil(try menu(atX: 380))
        controller.scrollView.removeFromSuperview()
    }
}
