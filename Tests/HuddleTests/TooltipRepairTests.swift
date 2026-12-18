import AppKit
import XCTest
@testable import Huddle

/// Tooltips put right in a window whose count of scroll animations AppKit has thrown out
/// (TooltipRepair.swift): either way, and back at none, so the next animation turns them off and
/// on again as it should.
@MainActor
final class TooltipRepairTests: XCTestCase {
    private let isOn = NSSelectorFromString("_isToolTipCreationAndDisplayEnabled")
    private let turnOn = NSSelectorFromString("_enableToolTipCreationAndDisplay")
    private let turnOff = NSSelectorFromString("_disableToolTipCreationAndDisplay")

    private func makeWindow() -> NSWindow {
        NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled],
                 backing: .buffered, defer: true)
    }

    private func tooltipsShow(in window: NSWindow) -> Bool {
        typealias Flag = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(window.method(for: isOn), to: Flag.self)(window, isOn)
    }

    private func send(_ selector: Selector, to window: NSWindow, times: Int = 1) {
        typealias Action = @convention(c) (NSObject, Selector) -> Void
        for _ in 0..<times { unsafeBitCast(window.method(for: selector), to: Action.self)(window, selector) }
    }

    /// AppKit's parts are there to work with, on this macOS.
    private func requireAppKitParts() throws {
        try XCTSkipUnless(NSWindow.instancesRespond(to: isOn) && NSWindow.instancesRespond(to: turnOn)
                          && NSWindow.instancesRespond(to: turnOff))
    }

    /// Animations stopped short, still counted.
    func testLeftCountedIsTurnedBackOn() throws {
        try requireAppKitParts()
        let window = makeWindow()
        send(turnOff, to: window, times: 2)
        XCTAssertFalse(tooltipsShow(in: window))
        TooltipRepair.shared.repair(window)
        XCTAssertTrue(tooltipsShow(in: window))
        // At none: one animation more turns them off, and its end on again.
        send(turnOff, to: window)
        XCTAssertFalse(tooltipsShow(in: window))
        send(turnOn, to: window)
        XCTAssertTrue(tooltipsShow(in: window))
    }

    /// An animation's end counted twice: below none, which AppKit takes for very many.
    func testBelowNoneIsTurnedBackOn() throws {
        try requireAppKitParts()
        let window = makeWindow()
        send(turnOn, to: window)
        XCTAssertFalse(tooltipsShow(in: window))
        TooltipRepair.shared.repair(window)
        XCTAssertTrue(tooltipsShow(in: window))
        send(turnOff, to: window)
        XCTAssertFalse(tooltipsShow(in: window))
        send(turnOn, to: window)
        XCTAssertTrue(tooltipsShow(in: window))
    }

    /// Too far out either way to be found: left as it was.
    func testOutOfReachIsLeftAlone() throws {
        try requireAppKitParts()
        let window = makeWindow()
        send(turnOff, to: window, times: 100)
        TooltipRepair.shared.repair(window)
        XCTAssertFalse(tooltipsShow(in: window))
        send(turnOn, to: window, times: 99)
        XCTAssertFalse(tooltipsShow(in: window))
        send(turnOn, to: window)
        XCTAssertTrue(tooltipsShow(in: window))
    }

    /// Out-of-sight kept-drawn room lists must hide their AppKit `NSScrollView` so
    /// `NSToolTipManager` ignores their rows' tooltip tracking areas while preserving scroll state.
    func testRoomListHoverHidesScrollViewWhenNotShown() {
        let window = makeWindow()
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let documentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 500))
        let rowProbe = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        documentView.addSubview(rowProbe)
        scrollView.documentView = documentView
        window.contentView?.addSubview(scrollView)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: 120))
        scrollView.reflectScrolledClipView(scrollView.contentView)

        let hover = RoomListHover()
        hover.attachScrollView(of: rowProbe)
        XCTAssertFalse(scrollView.isHidden)
        XCTAssertFalse(rowProbe.isHiddenOrHasHiddenAncestor)

        hover.isShown = false
        XCTAssertTrue(scrollView.isHidden)
        XCTAssertTrue(rowProbe.isHiddenOrHasHiddenAncestor)

        hover.isShown = true
        XCTAssertFalse(scrollView.isHidden)
        XCTAssertFalse(rowProbe.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, 120, accuracy: 0.5)
    }

    /// If a room list's scroll view attaches while the list is already out of sight, it hides at once.
    func testRoomListHoverHidesScrollViewAttachedWhileHidden() {
        let window = makeWindow()
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
        let documentView = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 200))
        let rowProbe = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        documentView.addSubview(rowProbe)
        scrollView.documentView = documentView
        window.contentView?.addSubview(scrollView)

        let hover = RoomListHover()
        hover.isShown = false
        hover.attachScrollView(of: rowProbe)
        XCTAssertTrue(scrollView.isHidden)
        XCTAssertTrue(rowProbe.isHiddenOrHasHiddenAncestor)
    }
}
