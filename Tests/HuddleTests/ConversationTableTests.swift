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
}
