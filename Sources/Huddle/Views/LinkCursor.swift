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
        let onLink = field.map { SelectableText.link(in: $0, at: event.locationInWindow) != nil } ?? false
        if onLink || event.window.map({ LinkPointerView.contains(event.locationInWindow, in: $0) }) == true {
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
    func body(content: Content) -> some View {
        if #available(macOS 15, *) {
            content.pointerStyle(.link)
        } else {
            // Shown by LinkCursor, as over a link, on every move while over it: set from SwiftUI
            // (pushed as the pointer came in, or set as it moved), the window's own cursor took
            // over again straight away.
            content.background(LinkPointerArea())
        }
    }
}

private struct LinkPointerArea: NSViewRepresentable {
    func makeNSView(context: Context) -> LinkPointerView { LinkPointerView() }
    func updateNSView(_ view: LinkPointerView, context: Context) {}
}

/// Before macOS 15, where a button reads as a link (`linkPointer`), for LinkCursor to show the
/// hand over it.
final class LinkPointerView: NSView {
    private static let all = NSHashTable<LinkPointerView>.weakObjects()

    override init(frame: NSRect) {
        super.init(frame: frame)
        Self.all.add(self)
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Whether a point in a window is over one.
    static func contains(_ locationInWindow: NSPoint, in window: NSWindow) -> Bool {
        all.allObjects.contains { area in
            area.window === window && !area.isHiddenOrHasHiddenAncestor
                && area.convert(area.bounds, to: nil).contains(locationInWindow)
        }
    }
}

/// A click on a link in a message's text opens it, every time. SwiftUI opens a link clicked in
/// selectable text only when the click is the one that starts selecting in it: once text in
/// it has been clicked (a link opened, a person's card shown, words selected), clicks go to the
/// editor selecting in it, which leaves links alone, and another click on a link did nothing.
/// A click on a link there ends the selecting first, so the click is the first again.
///
/// Before macOS 15, SwiftUI hands a link clicked in selectable text to the system, never to the
/// view's `openURL`: a spoiler, a mention, a room's link or a folded section came up as a URL no
/// app opens, and other links went by LinkPolicy. There, the click is taken here and handed to
/// what handles the links in the text it's on (`linkClickHandler`), as a click would be later.
@MainActor
final class LinkClicks {
    static let shared = LinkClicks()
    private var monitor: Any?
    private var upMonitor: Any?
    /// A click on a link taken here, before macOS 15: its release is taken too, as SwiftUI,
    /// given that alone, opens the link again (a folded section shut as it opened).
    private static var takenClick: (window: Int, time: TimeInterval)?

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            Self.clickBegan(event) ? nil : event
        }
        upMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseUp) { event in
            guard let taken = Self.takenClick else { return event }
            Self.takenClick = nil
            return taken.window == event.windowNumber && event.timestamp - taken.time < 5 ? nil : event
        }
    }

    /// Whether the click was taken here, opening the link it's on.
    private static func clickBegan(_ event: NSEvent) -> Bool {
        // A plain click: Shift or Command extends what's selected, and a double click selects a word.
        guard event.clickCount == 1,
              event.modifierFlags.intersection([.shift, .command, .option, .control]).isEmpty,
              let window = event.window,
              let field = SelectableText.field(in: window, at: event.locationInWindow),
              let link = SelectableText.link(in: field, at: event.locationInWindow) else { return false }
        if field.currentEditor() != nil {
            window.endEditing(for: field)
            if field.currentEditor() != nil { window.makeFirstResponder(nil) }
        }
        if #available(macOS 15, *) { return false }
        takenClick = (event.windowNumber, event.timestamp)
        LinkHandlerView.open(link, at: event.locationInWindow, in: window)
        return true
    }
}

extension View {
    /// What handles the links in this text (its `openURL`), for a click on one before macOS 15,
    /// which LinkClicks hands to it; nothing from macOS 15, where SwiftUI hands it itself.
    @ViewBuilder func linkClickHandler() -> some View {
        if #available(macOS 15, *) {
            self
        } else {
            background(LinkHandlerAnchor())
        }
    }
}

private struct LinkHandlerAnchor: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        LinkHandlerRepresentable(action: openURL)
    }
}

private struct LinkHandlerRepresentable: NSViewRepresentable {
    let action: OpenURLAction

    func makeNSView(context: Context) -> LinkHandlerView { LinkHandlerView() }

    func updateNSView(_ view: LinkHandlerView, context: Context) {
        view.action = action
    }
}

/// Behind a text, where its links go: found by where a click is, taking nothing itself.
final class LinkHandlerView: NSView {
    var action: OpenURLAction?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Opens a link clicked at a point by what handles links there: the innermost text's, or,
    /// over none, LinkPolicy's, which is everywhere else's.
    static func open(_ link: URL, at locationInWindow: NSPoint, in window: NSWindow) {
        var found: (view: LinkHandlerView, area: CGFloat)?
        func search(_ view: NSView) {
            if let handler = view as? LinkHandlerView, !handler.isHiddenOrHasHiddenAncestor {
                let frame = handler.convert(handler.bounds, to: nil)
                let area = frame.width * frame.height
                if frame.contains(locationInWindow), area < found?.area ?? .infinity { found = (handler, area) }
            }
            view.subviews.forEach(search)
        }
        if let frame = window.contentView?.superview { search(frame) }
        (found?.view.action ?? LinkPolicy.action)(link)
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

    /// Where the link under a point is drawn, in the field's coordinates: its part on the line
    /// the point is on, for one that runs over two.
    static func linkRect(in field: NSTextField, at locationInWindow: NSPoint) -> NSRect? {
        let text = field.attributedStringValue
        guard hasLinks(text), let cell = field.cell,
              let index = characterIndex(in: field, text: text, at: locationInWindow) else { return nil }
        var range = NSRange()
        guard text.attribute(.link, at: index, effectiveRange: &range) != nil else { return nil }
        let area = cell.drawingRect(forBounds: field.bounds)
        let layout = laidOut(text, width: area.width, for: field)
        let glyphs = layout.manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let line = layout.manager.lineFragmentRect(forGlyphAt: layout.manager.glyphIndexForCharacter(at: index),
                                                   effectiveRange: nil)
        var rect = layout.manager.boundingRect(forGlyphRange: glyphs, in: layout.container).intersection(line)
        guard !rect.isNull else { return nil }
        // From the text's coordinates (down from its top) to the field's.
        rect.origin.x += area.minX
        let top = rect.minY + (field.isFlipped ? area.minY : field.bounds.height - area.maxY)
        rect.origin.y = field.isFlipped ? top : field.bounds.height - top - rect.height
        return rect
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
