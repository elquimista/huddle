import AppKit
import XCTest
@testable import Huddle

/// Which field is the message field (`ComposerFieldRef`): the window's fields share one editor,
/// and the emoji picker's search field takes the keyboard while a message is written.
@MainActor
final class ComposerFieldTests: XCTestCase {
    private func window() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    private func field(_ frame: NSRect, in window: NSWindow) -> NSTextField {
        let field = NSTextField(frame: frame)
        window.contentView?.addSubview(field)
        return field
    }

    /// The picker's search field, empty as the message was, was taken for the message field, and
    /// given the emoji picked: it went with the picker as it closed (2026-12-29).
    func testOnlyTheFieldInItsPlaceIsTheComposers() {
        let main = window(), picker = window()
        let frame = NSRect(x: 200, y: 10, width: 300, height: 20)
        let ref = ComposerFieldRef()
        let composer = field(frame, in: main)
        XCTAssertFalse(ref.isComposers(composer), "nothing laid out to tell by yet")

        let place = NSView(frame: frame)
        main.contentView?.addSubview(place, positioned: .below, relativeTo: nil)
        ref.place.view = place
        XCTAssertTrue(ref.isComposers(composer))
        XCTAssertFalse(ref.isComposers(field(frame, in: picker)), "in the picker's own window, wherever it is there")
        XCTAssertFalse(ref.isComposers(field(NSRect(x: 10, y: 260, width: 150, height: 20), in: main)), "the room list's search")
        XCTAssertFalse(ref.isComposers(NSTextField(frame: frame)), "in no window")

        // Grown to several lines, or moved with the window's size: still in its place.
        composer.frame.size.height = 80
        place.frame.size.height = 80
        XCTAssertTrue(ref.isComposers(composer))
        place.removeFromSuperview()
        XCTAssertFalse(ref.isComposers(composer), "the composer gone")
    }
}
