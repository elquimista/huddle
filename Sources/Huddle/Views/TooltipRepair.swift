import AppKit
import os

/// Keeps tooltips showing in Huddle's windows.
///
/// AppKit counts the scroll animations under way in each window (SwiftUI's animated `scrollTo`,
/// a page down) and shows no tooltips in it while any is. A scroll that comes while one is under
/// way, as the conversation's do (going back to the newest message, holding the reader's place as
/// messages arrive above it), throws the count out: stopped short, an animation stays counted;
/// sent somewhere new, its end can be counted twice, taking the count below none, which AppKit
/// reads as very many. Either way no tooltip shows anywhere in that window again, hovering still
/// working, until Huddle is quit. AppKit's doing, on macOS 13 and 15 alike.
///
/// So as the pointer moves over a window whose tooltips are off while nothing is scrolling in
/// it (no animation under way, no button held on a scroll bar, no scrolling a moment ago), the
/// count is put back to none. Without AppKit's private parts this relies on (a later macOS that
/// has changed them), nothing is done.
@MainActor
final class TooltipRepair {
    static let shared = TooltipRepair()
    private static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.huddle.Huddle", category: "tooltips")

    private let isOn = NSSelectorFromString("_isToolTipCreationAndDisplayEnabled")
    private let turnOn = NSSelectorFromString("_enableToolTipCreationAndDisplay")
    private let turnOff = NSSelectorFromString("_disableToolTipCreationAndDisplay")
    private let isAnimating = NSSelectorFromString("_isAnimatingScroll")
    private var monitor: Any?
    /// When a window last had a look, at most every half second: while an animation is under
    /// way its tooltips are rightly off, and each move would otherwise look through its views.
    private var lastLook = Date.distantPast
    /// How many times a window's count has been put right, for tests in Huddle Dev.
    private(set) var repairs = 0

    func install() {
        guard monitor == nil, NSWindow.instancesRespond(to: isOn), NSWindow.instancesRespond(to: turnOn),
              NSWindow.instancesRespond(to: turnOff), NSClipView.instancesRespond(to: isAnimating) else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.pointerMoved(over: event.window)
            return event
        }
    }

    private func pointerMoved(over window: NSWindow?) {
        guard let window, !flag(window, isOn), Date().timeIntervalSince(lastLook) > 0.5 else { return }
        lastLook = Date()
        guard NSEvent.pressedMouseButtons == 0,
              CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel) > 1,
              let frame = window.contentView?.superview ?? window.contentView,
              !isScrolling(in: frame) else { return }
        repair(window)
    }

    /// Whether a scroll animation is under way in the view or under it.
    private func isScrolling(in view: NSView) -> Bool {
        if let clip = view as? NSClipView, flag(clip, isAnimating) { return true }
        return view.subviews.contains { isScrolling(in: $0) }
    }

    /// Puts the window's count back to none, which can't be read, only whether it's none: from
    /// below none, turning tooltips off once more each time brings it round (it's held in 16
    /// bits); else down from above, turning them on. Tried a little way each way, and left as it
    /// was if neither gets there.
    func repair(_ window: NSWindow) {
        let tries = 64
        for turned in 1...tries {
            call(window, turnOff)
            if flag(window, isOn) {
                // At none, but come to by turning off, which doesn't tell the window's views
                // that tooltips may show again: once more off and on, which does.
                call(window, turnOff)
                call(window, turnOn)
                done(window, "\(turned) below none")
                return
            }
        }
        for _ in 0..<tries { call(window, turnOn) }
        for turned in 1...tries {
            call(window, turnOn)
            if flag(window, isOn) {
                done(window, "\(turned) left counted")
                return
            }
        }
        for _ in 0..<tries { call(window, turnOff) }
        Self.log.error("Tooltips are off in a window with nothing scrolling, and couldn't be turned back on")
    }

    private func done(_ window: NSWindow, _ how: String) {
        repairs += 1
        Self.log.notice("Tooltips were off in a window with nothing scrolling (\(how, privacy: .public)): turned back on")
    }

    private func flag(_ object: NSObject, _ selector: Selector) -> Bool {
        typealias Flag = @convention(c) (NSObject, Selector) -> Bool
        return unsafeBitCast(object.method(for: selector), to: Flag.self)(object, selector)
    }

    private func call(_ object: NSObject, _ selector: Selector) {
        typealias Action = @convention(c) (NSObject, Selector) -> Void
        unsafeBitCast(object.method(for: selector), to: Action.self)(object, selector)
    }
}
