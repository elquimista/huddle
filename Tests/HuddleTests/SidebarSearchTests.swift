import AppKit
import XCTest
@testable import Huddle

/// The room list's search field on macOS 13 (`SidebarSearchField`).
@MainActor
final class SidebarSearchTests: XCTestCase {
    /// Each letter told of, and Esc ending the search.
    func testSidebarSearch() {
        var told: [String] = []
        let coordinator = SidebarSearchField.Coordinator()
        coordinator.onChange = { told.append($0) }
        let field = NSSearchField()
        field.delegate = coordinator
        for text in ["e", "en", "eng"] {
            field.stringValue = text
            coordinator.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field))
        }
        XCTAssertEqual(told, ["e", "en", "eng"])
        XCTAssertFalse(coordinator.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline)))
        XCTAssertTrue(coordinator.control(field, textView: NSTextView(), doCommandBy: #selector(NSResponder.cancelOperation)))
        XCTAssertEqual(field.stringValue, "")
        XCTAssertEqual(told.last, "")
    }
}
