import AppKit

/// The message field's editor (the text view a text field types in while it has the keyboard),
/// put right where SwiftUI's growing field leaves it short.
///
/// - Its width: the text container is wider than the editor, by as much as the field is in from
///   the start of its row: here the lock before it and its gap, 20 points. The end of a long
///   line was laid out past the field's edge and cut off, under the emoji button.
/// - Its height: the editor grows with its text as you type, but not when the field is given its
///   text (a message to edit, a draft put back), and each time the field changes size, the
///   editor is made as tall as the field again and scrolled to the top. What was past the
///   field's last line couldn't be reached, not even with the arrow keys.
/// - Its scrolling: the editor is in a bare clip view, which the scroll wheel doesn't move.
///
/// Followed from when the field takes the keyboard, its cursor moving (`keep`), the field given
/// its text (`textChanged`) or changing size.
@MainActor
enum MessageFieldEditor {
    /// Each editor followed, and how far down it was scrolled with the wheel; nil once the
    /// cursor has moved since, which it goes by then.
    private final class Place { var scrolledTo: CGFloat? }
    private static let places = NSMapTable<NSTextView, Place>.weakToStrongObjects()
    private static var wheelMonitor: Any?
    /// The editor the scroll going on (a trackpad's, its momentum included) began over.
    private static weak var scrolling: NSTextView?

    /// The field has the keyboard, or its cursor has moved.
    static func keep(_ editor: NSTextView) {
        if let place = places.object(forKey: editor) {
            place.scrolledTo = nil
            fit(editor)
            return
        }
        places.setObject(Place(), forKey: editor)
        fit(editor)
        editor.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: editor,
                                               queue: nil) { [weak editor] _ in
            MainActor.assumeIsolated {
                guard let editor else { return }
                // At once, before it's drawn at the top; and once SwiftUI has laid it all out.
                fit(editor)
                DispatchQueue.main.async { [weak editor] in
                    MainActor.assumeIsolated { editor.map(fit) }
                }
            }
        }
        guard wheelMonitor == nil else { return }
        wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated { scroll(event) } ? nil : event
        }
    }

    /// The field's text has changed: typed, or given to it, which the editor doesn't grow for.
    static func textChanged(_ editor: NSTextView?) {
        DispatchQueue.main.async { [weak editor] in
            MainActor.assumeIsolated { editor.map(fit) }
        }
    }

    private static func fit(_ editor: NSTextView) {
        let width = editor.bounds.width
        guard let container = editor.textContainer, width > 0 else { return }
        if abs(container.size.width - width) > 0.5 {
            container.size = NSSize(width: width, height: container.size.height)
        }
        // A field of one line scrolls sideways, and is as tall as it needs to be.
        guard (editor.delegate as? NSTextField)?.cell?.wraps == true else { return }
        let height = editor.frame.height
        editor.sizeToFit()
        guard editor.frame.height > height + 0.5 else { return }
        // It was at the top: back to where it was scrolled, or to the cursor, as typing would have it.
        if let scrolledTo = places.object(forKey: editor)?.scrolledTo {
            scroll(editor, to: scrolledTo)
        } else {
            editor.scrollRangeToVisible(editor.selectedRange())
        }
    }

    // MARK: Scrolling

    /// Whether a scroll is the message field's, and not the conversation's.
    static func takes(_ event: NSEvent) -> Bool { editor(for: event) != nil }

    /// Scrolls the message field, if that's what the pointer is over and it has more than it shows.
    private static func scroll(_ event: NSEvent) -> Bool {
        let editor = editor(for: event)
        if beginsGesture(event) { scrolling = editor }
        guard let editor, let clip = editor.superview else { return false }
        // A wheel's clicks count lines, a trackpad's moves points.
        let line = editor.font.map { ceil($0.ascender - $0.descender + $0.leading) } ?? 16
        let delta = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : line)
        if delta != 0 {
            scroll(editor, to: clip.bounds.minY - delta)
            places.object(forKey: editor)?.scrolledTo = clip.bounds.minY
        }
        return true
    }

    private static func scroll(_ editor: NSTextView, to y: CGFloat) {
        guard let clip = editor.superview as? NSClipView else { return }
        var bounds = clip.bounds
        bounds.origin.y = y
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
    }

    private static func beginsGesture(_ event: NSEvent) -> Bool {
        !event.phase.isDisjoint(with: [.mayBegin, .began])
    }

    /// A trackpad's scroll belongs to what it began over, wherever the pointer or the text goes
    /// meanwhile; each click of a wheel, to what's under the pointer.
    private static func editor(for event: NSEvent) -> NSTextView? {
        let goesOn = !beginsGesture(event) && !(event.phase.isEmpty && event.momentumPhase.isEmpty)
        if goesOn { return scrolling }
        return places.keyEnumerator().lazy.compactMap { $0 as? NSTextView }.first { isOver($0, event) }
    }

    private static func isOver(_ editor: NSTextView, _ event: NSEvent) -> Bool {
        guard let window = editor.window, window.firstResponder === editor,
              event.window == nil || event.window === window,
              let clip = editor.superview as? NSClipView, editor.frame.height > clip.bounds.height + 0.5,
              let field = editor.delegate as? NSView else { return false }
        // An event with no window has its location on the screen.
        let point = event.window == nil ? window.convertPoint(fromScreen: event.locationInWindow) : event.locationInWindow
        // Not under something else: a picture opened over the window.
        guard clip.bounds.contains(clip.convert(point, from: nil)),
              let hit = window.contentView?.superview?.hitTest(point) else { return false }
        return hit.isDescendant(of: field)
    }
}
