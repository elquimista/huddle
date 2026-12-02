import AppKit
import SwiftUI

/// The pointing hand over what can be clicked in a message's text (a link, a room's pill, a
/// spoiler still hidden), as Mail and Safari show it over a link; the I-beam over the rest,
/// which can be selected. SwiftUI's selectable text shows the I-beam over all of it, links and
/// all: it's selected through a text field laid over it (`SelectableText`), which has the text
/// and its links but sets only the I-beam. This follows the pointer over such fields, and
/// where it's on a link, shows the hand. Mentions, which do nothing on a click, keep the
/// I-beam; buttons, the arrow, as Mac apps have it, except what reads as a link beside them
/// (`linkPointer`).
@MainActor
final class LinkCursor {
    static let shared = LinkCursor()
    private var monitor: Any?
    /// Whether the hand is showing, set here: off a link, the cursor goes back.
    private var showsHand = false

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.pointerMoved(event)
            return event
        }
    }

    private func pointerMoved(_ event: NSEvent) {
        let field = event.window.flatMap { SelectableText.field(in: $0, at: event.locationInWindow) }
        if let field, SelectableText.link(in: field, at: event.locationInWindow) != nil {
            // Every move while on it: the field's own I-beam comes as the pointer enters it.
            NSCursor.pointingHand.set()
            showsHand = true
        } else if showsHand {
            showsHand = false
            (field == nil ? NSCursor.arrow : NSCursor.iBeam).set()
        }
    }

    /// What the cursor is now, for tests in Huddle Dev (DevHooks).
    static var currentName: String {
        switch NSCursor.current {
        case .pointingHand: "pointingHand"
        case .iBeam: "iBeam"
        case .arrow: "arrow"
        default: "other"
        }
    }
}

extension View {
    /// The pointing hand over a button that reads as a link, as a link in the text beside it
    /// shows it: "3 replies" under a message, in the accent colour, which goes to its thread.
    func linkPointer() -> some View {
        modifier(LinkPointer())
    }
}

private struct LinkPointer: ViewModifier {
    /// Whether the hand is pushed, before macOS 15, to pop it again.
    @State private var pushed = false

    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(.link)
        } else {
            content
                .onHover { inside in
                    guard inside != pushed else { return }
                    pushed = inside
                    if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                }
                .onDisappear {
                    if pushed { NSCursor.pop() }
                    pushed = false
                }
        }
    }
}

/// SwiftUI's selectable text (a message's, a topic's), as AppKit holds it: a text field laid
/// over the text (SwiftUI's SelectionTextField), which has the text and its links, and lays it
/// out as it's drawn.
@MainActor
enum SelectableText {
    /// The selectable text under a point in a window: SwiftUI's field for it, or (once text in
    /// it has been clicked) the editor in it.
    static func field(in window: NSWindow, at locationInWindow: NSPoint) -> NSTextField? {
        guard let frame = window.contentView?.superview,
              let hit = frame.hitTest(frame.convert(locationInWindow, from: nil)) else { return nil }
        return field(at: hit)
    }

    static func field(at view: NSView) -> NSTextField? {
        var current: NSView? = view
        for _ in 0..<3 {
            guard let found = current else { return nil }
            if let field = found as? NSTextField, !field.isEditable, field.isSelectable,
               String(describing: type(of: field)).contains("SelectionTextField") {
                return field
            }
            current = found.superview
        }
        return nil
    }

    /// Where the link under a point goes, if there's one there.
    static func link(in field: NSTextField, at locationInWindow: NSPoint) -> URL? {
        let text = field.attributedStringValue
        guard hasLinks(text), let index = characterIndex(in: field, text: text, at: locationInWindow),
              let link = text.attribute(.link, at: index, effectiveRange: nil) else { return nil }
        return (link as? URL) ?? (link as? String).flatMap(URL.init(string:))
    }

    /// The character under a point in `field`'s text, laid out as the field lays it out: in its
    /// drawing area, with AppKit's two points at either end of each line (`lineFragmentPadding`).
    /// Nil past a line's end, or between lines.
    static func characterIndex(in field: NSTextField, at locationInWindow: NSPoint) -> Int? {
        characterIndex(in: field, text: field.attributedStringValue, at: locationInWindow)
    }

    private static func characterIndex(in field: NSTextField, text: NSAttributedString, at locationInWindow: NSPoint) -> Int? {
        guard text.length > 0, let cell = field.cell else { return nil }
        let area = cell.drawingRect(forBounds: field.bounds)
        var point = field.convert(locationInWindow, from: nil)
        if !field.isFlipped { point.y = field.bounds.height - point.y }
        let layout = laidOut(text, width: area.width, for: field)
        let inText = NSPoint(x: point.x - area.minX, y: point.y - (field.isFlipped ? area.minY : field.bounds.height - area.maxY))
        var fraction: CGFloat = 0
        let index = layout.manager.characterIndex(for: inText, in: layout.container,
                                                  fractionOfDistanceBetweenInsertionPoints: &fraction)
        // On the character, not past a line's end.
        guard index < text.length else { return nil }
        let glyph = layout.manager.glyphIndexForCharacter(at: index)
        guard layout.manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: layout.container)
            .insetBy(dx: -1, dy: -1).contains(inText) else { return nil }
        return index
    }

    private static func hasLinks(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttribute(.link, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil {
                found = true
                stop.pointee = true
            }
        }
        return found
    }

    /// The text laid out, kept for the field it was laid out for while it's the same and as
    /// wide: the pointer moves over the same message many times a second.
    private static var last: (field: ObjectIdentifier, width: CGFloat, text: NSAttributedString, layout: Layout)?

    struct Layout {
        let storage: NSTextStorage
        let manager: NSLayoutManager
        let container: NSTextContainer
    }

    private static func laidOut(_ text: NSAttributedString, width: CGFloat, for field: NSTextField) -> Layout {
        if let last, last.field == ObjectIdentifier(field), last.width == width, last.text.isEqual(to: text) {
            return last.layout
        }
        let storage = NSTextStorage(attributedString: text)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 2
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        let layout = Layout(storage: storage, manager: manager, container: container)
        last = (ObjectIdentifier(field), width, text, layout)
        return layout
    }
}
