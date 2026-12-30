import AppKit
import SwiftUI
import Testing
import XCTest
@testable import Huddle

/// What Huddle does its own way on macOS 12, where the system has nothing for it.
@MainActor
final class Monterey12Tests: XCTestCase {
    override func tearDown() { MeasuredLayout.isForced = false }

    // MARK: Settings

    func testSettingsWindowKeepsItsTopEdge() {
        let window = NSWindow(contentRect: NSRect(x: 100, y: 300, width: 560, height: 250), styleMask: [.titled, .closable],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let top = window.frame.maxY
        let resize = WindowHeightAnimation()
        resize.window = window
        // Out of sight, at once.
        for height in [610, 180] as [CGFloat] {
            resize.moveWindow(to: height)
            XCTAssertEqual(window.contentLayoutRect.height, height)
            XCTAssertEqual(window.frame.maxY, top)
            XCTAssertEqual(window.frame.width, 560)
        }
    }

    // MARK: The room list's search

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

    // MARK: The To field

    func testChipsStartARowWhereOneIsFull() {
        func places(_ widths: [CGFloat]) -> ChipPlaces { ChipPlaces(widths: widths, width: 362, rowHeight: 20) }
        XCTAssertEqual(places([]).field, .zero)
        // Room beside them for the field.
        XCTAssertEqual(places([60, 70]).chips, [CGPoint(x: 0, y: 0), CGPoint(x: 64, y: 0)])
        XCTAssertEqual(places([60, 70]).field, CGPoint(x: 138, y: 0))
        // None: on a row of its own.
        XCTAssertEqual(places([100, 100, 100]).chips.map(\.y), [0, 0, 0])
        XCTAssertEqual(places([100, 100, 100]).field, CGPoint(x: 0, y: 24))
        // A full row.
        XCTAssertEqual(places([150, 150, 90]).chips, [CGPoint(x: 0, y: 0), CGPoint(x: 154, y: 0), CGPoint(x: 0, y: 24)])
        XCTAssertEqual(places([150, 150, 90]).field, CGPoint(x: 94, y: 24))
        // A name longer than the field.
        XCTAssertEqual(places([900, 50]).chips, [CGPoint(x: 0, y: 0), CGPoint(x: 0, y: 24)])
    }

    // MARK: A narrow sidebar

    /// The first where there's width for it, the second where there isn't, as `ViewThatFits`.
    func testTheFirstThatFits() async throws {
        for isForced in [false, true] {
            MeasuredLayout.isForced = isForced
            for (width, isWide) in [(200, true), (140, false), (150, true)] as [(CGFloat, Bool)] {
                let view = NSHostingView(rootView: FirstThatFitsAcross {
                    Color.red.frame(width: 150, height: 10)
                } narrow: {
                    Color.blue.frame(width: 60, height: 30)
                })
                let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 100), styleMask: .borderless,
                                      backing: .buffered, defer: true)
                window.isReleasedWhenClosed = false
                window.contentView = view
                for _ in 0..<3 {
                    view.layoutSubtreeIfNeeded()
                    try await Task.sleep(milliseconds: 30)
                }
                let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                view.cacheDisplay(in: view.bounds, to: picture)
                let color = picture.colorAt(x: 20 * picture.pixelsWide / Int(width), y: picture.pixelsHigh / 2)!
                    .usingColorSpace(.deviceRGB)!
                XCTAssertEqual(color.redComponent > color.blueComponent, isWide, "\(width) wide, forced \(isForced)")
            }
        }
    }
}

/// Settings growing and shrinking from tab to tab.
@MainActor
struct WindowHeightAnimationTests {
    /// A tab that takes longer to draw than the whole animation still gets there in steps.
    @Test(.enabled(if: !Motion.isReduced, "Reduce Motion goes straight there"))
    func stepsHoweverSlowATabIs() async {
        let resize = WindowHeightAnimation()
        var heights: [CGFloat] = []
        await withCheckedContinuation { isThere in
            resize.run(from: 200, to: 600) { height in
                heights.append(height)
                Thread.sleep(forTimeInterval: heights.count == 1 ? 0.4 : 0.04)
                if height == 600 { isThere.resume() }
            }
        }
        #expect(heights.count >= 7)
        #expect(heights == heights.sorted())
        let largest = zip(heights, heights.dropFirst()).map { $1 - $0 }.max() ?? 0
        #expect(largest < 200)
    }
}
