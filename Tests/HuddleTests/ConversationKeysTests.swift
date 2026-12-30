import AppKit
import SwiftUI
import XCTest
@testable import Huddle

/// Home, End, Page Up and Page Down (`ConversationKeys`): which conversation they're for, when they're
/// not one's, and where they take it.
@MainActor
final class ConversationKeysTests: XCTestCase {
    private var window: NSWindow!
    private var went: [String] = []

    override func setUp() async throws {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 400), styleMask: [.titled],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        went = []
    }

    private func field(_ frame: NSRect) -> NSTextField {
        let field = NSTextField(frame: frame)
        window.contentView?.addSubview(field)
        return field
    }

    /// A conversation with its message field laid out there.
    private func conversation(_ name: String, isThread: Bool = false, _ frame: NSRect,
                              in keys: ConversationKeys) -> (field: NSTextField, id: UUID) {
        let ref = ComposerFieldRef(), place = NSView(frame: frame), id = UUID()
        window.contentView?.addSubview(place)
        ref.place.view = place
        keys.shows(.init(id: id, isThread: isThread, field: ref) { [weak self] key in
            switch key {
            case .end(let end): self?.went.append("\(name) \(end)")
            case .page(let towardNewest): self?.went.append("\(name) \(towardNewest ? "on" : "back")")
            }
        }, in: id)
        return (field(frame), id)
    }

    func testTheKeysAloneAreTheConversations() {
        // As a keyboard sends them: with fn, and as keys of the number pad.
        XCTAssertEqual(ConversationKeys.key(for: 115, [.function, .numericPad]), .end(.start))
        XCTAssertEqual(ConversationKeys.key(for: 119, [.function]), .end(.newest))
        XCTAssertEqual(ConversationKeys.key(for: 116, [.function]), .page(towardNewest: false))
        XCTAssertEqual(ConversationKeys.key(for: 121, [.function]), .page(towardNewest: true))
        XCTAssertNil(ConversationKeys.key(for: 115, [.function, .shift]), "selects to the start of what's written")
        XCTAssertNil(ConversationKeys.key(for: 119, [.command]))
        XCTAssertNil(ConversationKeys.key(for: 116, [.function, .option]), "moves the cursor")
        XCTAssertNil(ConversationKeys.key(for: 126, [.function]), "an arrow")
    }

    func testTheyAreTheRoomsWhileItsMessageIsWrittenOrNothingIs() {
        let keys = ConversationKeys()
        XCTAssertFalse(keys.press(.end(.start), in: window), "no room open")
        XCTAssertFalse(keys.hasConversation)
        let room = conversation("room", NSRect(x: 250, y: 10, width: 600, height: 20), in: keys)
        XCTAssertTrue(keys.hasConversation)

        window.makeFirstResponder(nil)
        XCTAssertTrue(keys.press(.end(.start), in: window))
        window.makeFirstResponder(room.field)
        XCTAssertTrue(keys.press(.end(.newest), in: window))
        XCTAssertTrue(keys.press(.page(towardNewest: false), in: window))
        XCTAssertEqual(went, ["room start", "room newest", "room back"])

        // The room list's search keeps them.
        window.makeFirstResponder(field(NSRect(x: 10, y: 360, width: 200, height: 20)))
        XCTAssertFalse(keys.press(.end(.start), in: window))
        XCTAssertFalse(keys.press(.page(towardNewest: true), in: window))
        XCTAssertEqual(went.count, 3)

        keys.shows(nil, in: room.id)
        window.makeFirstResponder(nil)
        XCTAssertFalse(keys.press(.end(.start), in: window), "the room closed")
    }

    /// macOS 12's message field is a text view, with no field it's the editor of; another such field (a
    /// room's topic) keeps them.
    func testTheyAreTheRoomsWithATextViewForAField() {
        let keys = ConversationKeys()
        let frame = NSRect(x: 250, y: 10, width: 600, height: 20)
        _ = conversation("room", frame, in: keys)
        let field = GrowingTextView(frame: frame), topic = GrowingTextView(frame: NSRect(x: 300, y: 200, width: 200, height: 40))
        for view in [field, topic] { window.contentView?.addSubview(view) }
        window.makeFirstResponder(field)
        XCTAssertTrue(keys.press(.end(.start), in: window))
        XCTAssertTrue(keys.press(.page(towardNewest: false), in: window))
        window.makeFirstResponder(topic)
        XCTAssertFalse(keys.press(.end(.start), in: window))
        XCTAssertEqual(went, ["room start", "room back"])
    }

    func testLettersStillBeingPutTogetherKeepThem() throws {
        let keys = ConversationKeys()
        let room = conversation("room", NSRect(x: 250, y: 10, width: 600, height: 20), in: keys)
        window.makeFirstResponder(room.field)
        let editor = try XCTUnwrap(room.field.currentEditor() as? NSTextView)
        editor.setMarkedText("か", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: 0, length: 0))
        XCTAssertFalse(keys.press(.end(.start), in: window))
        editor.unmarkText()
        XCTAssertTrue(keys.press(.end(.start), in: window))
    }

    /// With a thread open, the one being written in; in a narrow window, where the thread's field
    /// lies over the room's, too.
    func testAThreadHasThemWhileItIsWrittenIn() {
        for threadFrame in [NSRect(x: 600, y: 10, width: 250, height: 20), NSRect(x: 400, y: 10, width: 450, height: 20)] {
            let keys = ConversationKeys()
            went = []
            let room = conversation("room", NSRect(x: 250, y: 10, width: threadFrame.minX == 600 ? 300 : 600, height: 20), in: keys)
            let thread = conversation("thread", isThread: true, threadFrame, in: keys)
            window.makeFirstResponder(thread.field)
            keys.press(.end(.start), in: window)
            window.makeFirstResponder(room.field)
            keys.press(.end(.start), in: window)
            window.makeFirstResponder(nil)
            keys.press(.end(.start), in: window)
            XCTAssertEqual(went, ["thread start", "room start", "room start"], "\(threadFrame)")
            window.contentView?.subviews.forEach { $0.removeFromSuperview() }
        }
    }

    /// The first message stays at the very top as the spinner over it goes, the server having said
    /// there's nothing before it.
    func testTheFirstStaysAtTheTopAsTheSpinnerOverItGoes() {
        let rows = (0..<60).map { ConversationItem.row(TimelineRow(id: "row \($0)", kind: .notice("\($0)"))) }
        let controller = ConversationTableController()
        controller.followsNewest = false
        controller.estimate = { _, _ in 40 }
        func update(_ items: [ConversationItem]) {
            controller.update(items: items, width: 400, insets: NSEdgeInsets(top: 30, left: 0, bottom: 20, right: 0),
                              configuration: "", environment: EnvironmentValues()) { item in
                AnyView(Text(item.id).frame(height: 40))
            }
        }
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        update([.historyEdge] + rows)
        window.layoutIfNeeded()
        controller.scrollToEnd()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))

        controller.show("row 0", at: .top(0), holdFor: 3)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(controller.scrollView.contentView.bounds.minY, 40 - 30, accuracy: 0.5)
        update(rows)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(controller.scrollView.contentView.bounds.minY, -30, accuracy: 0.5)
        controller.scrollView.removeFromSuperview()
    }

    // MARK: Paging

    /// A table of rows this tall, guessed at 40 until they're laid out, at its end.
    private func table(rows: Int, height: CGFloat, hasMore: Bool = false) -> ConversationTableController {
        let controller = ConversationTableController()
        controller.followsNewest = false
        controller.estimate = { _, _ in 40 }
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 400, height: 400)
        window.contentView?.addSubview(controller.scrollView)
        fill(controller, 0..<rows, height: height, hasMore: hasMore)
        window.layoutIfNeeded()
        controller.scrollToEnd()
        turn()
        controller.scrollToEnd()
        turn()
        return controller
    }

    /// These rows, and the edge of what's loaded over them if there's more.
    private func fill(_ controller: ConversationTableController, _ rows: Range<Int>, height: CGFloat, hasMore: Bool) {
        let items = rows.map { ConversationItem.row(TimelineRow(id: "row \($0)", kind: .notice("\($0)"))) }
        controller.update(items: (hasMore ? [.historyEdge] : []) + items, width: 400,
                          insets: NSEdgeInsets(top: 30, left: 0, bottom: 20, right: 0), configuration: "",
                          environment: EnvironmentValues()) { item in AnyView(Text(item.id).frame(height: height)) }
    }

    private func turn() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

    private func top(_ id: String, in table: ConversationTableController) throws -> CGFloat {
        try XCTUnwrap(table.frame(of: id)?.minY)
    }

    func testAPageGoesBackAScreenfulLessTwoLines() throws {
        let controller = table(rows: 90, height: 40)
        defer { controller.scrollView.removeFromSuperview() }
        let page = controller.visibleRect.height - ConversationTableController.pageOverlap
        let start = try top("row 80", in: controller)
        controller.page(towardNewest: false, animated: false)
        XCTAssertEqual(try top("row 80", in: controller), start + page, accuracy: 0.5)
        controller.page(towardNewest: true, animated: false)
        XCTAssertEqual(try top("row 80", in: controller), start, accuracy: 0.5)
        // No further than the end, or the start.
        controller.page(towardNewest: true, animated: false)
        XCTAssertEqual(try top("row 80", in: controller), start, accuracy: 0.5)
        for _ in 0..<20 { controller.page(towardNewest: false, animated: false) }
        XCTAssertEqual(try top("row 0", in: controller), 0, accuracy: 0.5)
        XCTAssertEqual(controller.pageLeft, 0)
    }

    /// Rows that turn out taller than guessed as they're drawn, above the view: what was at its top
    /// is still at its foot, for finding the place again.
    func testWhatWasAtTheTopIsStillInViewAfterAPage() throws {
        let controller = table(rows: 90, height: 70)
        defer { controller.scrollView.removeFromSuperview() }
        for _ in 0..<6 {
            let height = controller.visibleRect.height
            let first = try XCTUnwrap((0..<90).first { controller.frame(of: "row \($0)").map { $0.maxY > 1 } ?? false })
            let start = try top("row \(first)", in: controller)
            controller.page(towardNewest: false, animated: true)
            // Frame by frame, the rows laid out on the way.
            for _ in 0..<60 where controller.pageLeft != 0 {
                controller.movePage(after: 1 / 60)
                RunLoop.main.run(until: Date().addingTimeInterval(0.002))
            }
            XCTAssertEqual(controller.pageLeft, 0)
            XCTAssertEqual(try top("row \(first)", in: controller), start + height - ConversationTableController.pageOverlap, accuracy: 2)
        }
    }

    func testPressedAgainOnTheWayItGoesOnFromThere() throws {
        let controller = table(rows: 90, height: 40)
        defer { controller.scrollView.removeFromSuperview() }
        let page = controller.visibleRect.height - ConversationTableController.pageOverlap
        let start = try top("row 60", in: controller)
        func finish() { while controller.pageLeft != 0 { controller.movePage(after: 1 / 60) } }
        controller.page(towardNewest: false, animated: true)
        controller.movePage(after: 1 / 60)
        controller.page(towardNewest: false, animated: true)
        finish()
        XCTAssertEqual(try top("row 60", in: controller), start + 2 * page, accuracy: 0.5)
        // Held down, it doesn't run on long after it's let go.
        for _ in 0..<30 { controller.page(towardNewest: false, animated: true) }
        XCTAssertEqual(controller.pageLeft, -2 * page, accuracy: 0.5)
        // The other way, at once.
        controller.page(towardNewest: true, animated: true)
        XCTAssertEqual(controller.pageLeft, page, accuracy: 0.5)
        // The wheel turned on the way there: it's the reader's from then on.
        controller.readerMoved(paging: true)
        XCTAssertEqual(controller.pageLeft, page, accuracy: 0.5)
        controller.readerMoved()
        XCTAssertEqual(controller.pageLeft, 0)
        controller.page(towardNewest: false, animated: true)
        // Gone to the end meanwhile, it stays there.
        controller.scrollToEnd()
        XCTAssertEqual(controller.pageLeft, 0)
    }

    /// At the oldest message loaded, the rest of the page is gone once older ones have come in.
    func testAPageCutShortByWhatsLoadedGoesOnOnceMoreHasComeIn() throws {
        let controller = table(rows: 12, height: 40, hasMore: true)
        defer { controller.scrollView.removeFromSuperview() }
        var goesOn: [Bool] = []
        controller.onPageGoingOn = { goesOn.append($0) }
        let page = controller.visibleRect.height - ConversationTableController.pageOverlap
        let start = try top("row 8", in: controller)
        controller.page(towardNewest: false, animated: true)
        for _ in 0..<60 { controller.movePage(after: 1 / 60) }
        let edge = try top("row 8", in: controller)
        XCTAssertLessThan(edge, start + page - 50)
        XCTAssertEqual(controller.pageLeft, -(start + page - edge), accuracy: 0.5)
        XCTAssertEqual(goesOn, [])

        fill(controller, -40..<12, height: 40, hasMore: true)
        turn()
        while controller.pageLeft != 0 { controller.movePage(after: 1 / 60) }
        XCTAssertEqual(try top("row 8", in: controller), start + page, accuracy: 1)
        XCTAssertEqual(goesOn, [false])
    }

    func testAPageWaitsForMoreOnlySoLong() throws {
        let controller = table(rows: 12, height: 40, hasMore: true)
        defer { controller.scrollView.removeFromSuperview() }
        controller.page(towardNewest: false, animated: true)
        for _ in 0..<60 { controller.movePage(after: 1 / 60) }
        XCTAssertNotEqual(controller.pageLeft, 0)
        for _ in 0..<70 { controller.movePage(after: 1 / 60) }
        XCTAssertEqual(controller.pageLeft, 0)
        // Nor on past the newest message, unless there are newer ones to load.
        controller.scrollToEnd()
        controller.page(towardNewest: true, animated: true)
        controller.movePage(after: 1 / 60)
        XCTAssertEqual(controller.pageLeft, 0)
        controller.hasMoreNewer = { true }
        controller.page(towardNewest: true, animated: true)
        controller.movePage(after: 1 / 60)
        XCTAssertGreaterThan(controller.pageLeft, 0)
    }
}
