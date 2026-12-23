import AppKit
import XCTest
@testable import Huddle

/// The message field's text view on macOS 12 (Compat12.swift), as what's outside it finds it.
@MainActor
final class GrowingTextViewTests: XCTestCase {
    private var window: NSWindow!
    private var view: GrowingTextView!

    override func setUp() async throws {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 100), styleMask: [.titled],
                          backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        view = GrowingTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 16))
        window.contentView?.addSubview(view)
    }

    private func press(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = []) {
        view.keyDown(with: NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                            windowNumber: window.windowNumber, context: nil, characters: characters,
                                            charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!)
    }

    func testIsItsOwnEditorOnlyWithTheKeyboard() {
        XCTAssertNil(view.messageEditor)
        window.makeFirstResponder(view)
        XCTAssertTrue(view.messageEditor === view)
        window.makeFirstResponder(nil)
        XCTAssertNil(view.messageEditor)
    }

    func testSaysTheKeyboardCameAndWent() {
        var moves = 0
        view.keyboardMoved = { moves += 1 }
        window.makeFirstResponder(view)
        XCTAssertEqual(moves, 1)
        window.makeFirstResponder(nil)
        XCTAssertEqual(moves, 2)
    }

    func testFormatMenuReachesIt() {
        view.string = "hello world"
        ComposerFormat.shared.register(view)
        window.makeFirstResponder(view)
        view.setSelectedRange(NSRange(location: 0, length: 5))
        ComposerFormat.shared.apply(.bold)
        XCTAssertEqual(view.string, "**hello** world")
        XCTAssertEqual(view.selectedRange(), NSRange(location: 2, length: 5))
    }

    func testReturnSendsUnlessAnInputMethodHasIt() {
        var sent = 0
        view.onSubmit = { sent += 1 }
        window.makeFirstResponder(view)
        press(36, "\r")
        XCTAssertEqual(sent, 1)
        XCTAssertEqual(view.string, "")
        view.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0),
                           replacementRange: NSRange(location: NSNotFound, length: 0))
        press(36, "\r")
        XCTAssertEqual(sent, 1)
    }

    func testSaysItsWidthChangedAndNotItsHeight() {
        var changes = 0
        view.widthChanged = { changes += 1 }
        view.setFrameSize(NSSize(width: 300, height: 48))
        XCTAssertEqual(changes, 0)
        view.setFrameSize(NSSize(width: 200, height: 48))
        XCTAssertEqual(changes, 1)
    }
}
