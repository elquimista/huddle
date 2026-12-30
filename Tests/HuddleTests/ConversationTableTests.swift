import AppKit
import Perception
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

    /// Asked to go to a row that has only just loaded, and that it's told of a moment later, the
    /// table goes there then. (It did nothing: Jump to New Messages stayed at the newest one.)
    func testGoesToARowThatComesAMomentLater() {
        let rows = (0..<90).map { ConversationItem.row(TimelineRow(id: "row \($0)", kind: .notice("\($0)"))) }
        let controller = ConversationTableController()
        controller.followsNewest = false
        controller.estimate = { _, _ in 40 }
        func update(_ items: [ConversationItem]) {
            controller.update(items: items, width: 400, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                              configuration: "", environment: EnvironmentValues()) { item in
                AnyView(Text(item.id).frame(height: 40))
            }
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        update(Array(rows[60...]))
        window.layoutIfNeeded()
        controller.scrollToEnd()
        turn(0.1)

        controller.show("row 20", at: .top(64), holdFor: 1)
        turn(0.05)
        XCTAssertNil(controller.frame(of: "row 20"))
        update(rows)
        turn(0.1)
        XCTAssertEqual(controller.frame(of: "row 20")?.minY ?? -1, 64, accuracy: 1)

        // Not once something else was asked for.
        update(Array(rows[60...]))
        controller.show("row 20", at: .top(64))
        controller.scrollToEnd()
        update(rows)
        turn(0.1)
        XCTAssertFalse(controller.isFullyVisible("row 20"))
        controller.scrollView.removeFromSuperview()
    }

    /// A message opened at the newest one stays where it is, though the conversation follows its end;
    /// cut short again from further down, it comes into view.
    func testAMessageOpenedStaysWhereItIs() {
        let rows = (0..<20).map { ConversationItem.row(TimelineRow(id: "row \($0)", kind: .notice("\($0)"))) }
        let controller = ConversationTableController()
        controller.estimate = { _, _ in 40 }
        let row = MessageOpenings().row("row 19")
        struct Opened: View {
            let row: MessageOpenings.Row
            var body: some View { WithPerceptionTracking { Text(row.id).frame(height: row.showsAllText ? 900 : 100) } }
        }
        controller.update(items: rows, width: 400, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                          configuration: "", environment: EnvironmentValues()) { item in
            item.id == row.id ? AnyView(Opened(row: row)) : AnyView(Text(item.id).frame(height: 40))
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        window.layoutIfNeeded()
        turn(0.1)
        controller.scrollToEnd()
        turn(0.1)
        XCTAssertEqual(controller.frame(of: row.id)?.minY ?? -1, 200, accuracy: 1)

        controller.hold(row.id, inView: false, for: 1)
        row.showsAllText = true
        turn(0.2)
        XCTAssertEqual(controller.frame(of: row.id)?.height ?? 0, 900, accuracy: 1)
        XCTAssertEqual(controller.frame(of: row.id)?.minY ?? -1, 200, accuracy: 1)

        // Read to its end, and cut short there. (Nothing after it: at the foot of the view, then.)
        controller.scrollToEnd()
        controller.hold(row.id, inView: true, for: 1)
        row.showsAllText = false
        turn(0.2)
        XCTAssertTrue(controller.isFullyVisible(row.id))
        controller.scrollView.removeFromSuperview()
    }

    /// The rows above a message just sent move up to make room for it: by as much as it's tall,
    /// though its height is a guess at first, and though there's always a row after it (for
    /// reminders come due). For any other, they're where they belong at once.
    func testRowsMakeRoomForAMessageJustSent() throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let rows = (0..<30).map { ConversationItem.row(TimelineRow(id: "row \($0)", kind: .notice("\($0)"))) }
        let controller = ConversationTableController()
        controller.estimate = { _, _ in 30 }
        controller.comesIn = { $0.id == "row 29" }
        func update(_ items: [ConversationItem]) {
            controller.update(items: items + [.reminders], width: 400, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                              configuration: "", environment: EnvironmentValues()) { item in
                AnyView(Text(item.id).frame(height: item == .reminders ? 1 : 40))
            }
            controller.scrollView.window?.layoutIfNeeded()
        }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        update(Array(rows[..<28]))
        controller.scrollToEnd()
        turn(0.1)

        update(Array(rows[..<29]))
        XCTAssertEqual(controller.glideDistance, 0)
        turn(0.1)
        update(rows)
        XCTAssertEqual(controller.glideDistance, 40, accuracy: 0.5)
        XCTAssertTrue(controller.isFullyVisible("row 29"), "where it belongs, for the pointer")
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

    /// A conversation closed goes, table, rows and all. (Each room opened stayed in memory, 5 MB
    /// or so, for as long as Huddle ran: what draws the rows holds the conversation's view, whose
    /// state holds the table, which holds what draws the rows.)
    func testAClosedConversationIsLetGo() {
        let seen = Seen()
        let host = NSHostingView(rootView: Conversation(isOpen: true, seen: seen))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        turn(0.1)
        XCTAssertNotNil(seen.controller)
        XCTAssertGreaterThan(seen.rowsMade, 0, "rows drawn, which hold the view too")

        host.rootView = Conversation(isOpen: false, seen: seen)
        window.layoutIfNeeded()
        turn(0.2)
        XCTAssertTrue(seen.hadTableAsItWent, "for the place it was being read at, to be kept")
        XCTAssertNil(seen.controller)
        window.contentView = nil
    }

    @MainActor private final class Seen {
        weak var controller: ConversationTableController?
        var rowsMade = 0
        var hadTableAsItWent = false
    }

    /// As the timeline's: its state has the table's box, and what draws the rows has the view.
    private struct Conversation: View {
        let isOpen: Bool
        let seen: Seen
        var body: some View { if isOpen { Open(seen: seen) } }

        private struct Open: View {
            let seen: Seen
            @State private var box = ConversationTableBox()

            var body: some View {
                let controller = box.controller
                ConversationTableHost(box: box, controller: controller,
                                      items: { (0..<20).map { .row(TimelineRow(id: "row \($0)", kind: .notice("\($0)"))) } },
                                      itemsRevision: 0, width: 400,
                                      insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0), nameColumnEdge: nil,
                                      configuration: "", followsNewest: true, alignsToBottom: true) { item in
                    seen.rowsMade += 1
                    return AnyView(Text(item.id).frame(height: 40).onTapGesture { box.controller.scrollToEnd() })
                }
                .onAppear {
                    seen.controller = controller
                    controller.onEndChange = { _ in _ = box }
                }
                .onDisappear { seen.hadTableAsItWent = box.controller === seen.controller }
            }
        }
    }
}
