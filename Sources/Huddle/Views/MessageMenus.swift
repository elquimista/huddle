import AppKit
import SwiftUI
import Perception

/// One thing that can be done to a message, as a menu item: or a submenu of them, a line that
/// only says something, or a line between groups in a submenu. The same list makes the
/// message's context menu and the menu behind its "More" button, so the two always agree.
struct MessageMenuItem: Identifiable {
    let title: String
    let action: () -> Void
    /// A submenu's items.
    var children: [MessageMenuItem] = []
    var isEnabled = true
    var isSeparator = false
    var id: String { title }

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    init(_ title: String, children: [MessageMenuItem]) {
        self.title = title
        action = {}
        self.children = children
    }

    /// A line that says something, and can't be chosen.
    init(_ title: String, isEnabled: Bool) {
        self.title = title
        action = {}
        self.isEnabled = isEnabled
    }

    static let separator: MessageMenuItem = {
        var item = MessageMenuItem("—", isEnabled: false)
        item.isSeparator = true
        return item
    }()

    /// For VoiceOver, which has no submenus: each of a submenu's items an action of its own,
    /// named with the submenu ("Remind Me About This: In 1 Hour").
    var accessibilityActions: [MessageMenuItem] {
        guard !children.isEmpty else { return isEnabled && !isSeparator ? [self] : [] }
        return children.flatMap(\.accessibilityActions).map { child in
            MessageMenuItem("\(title): \(child.title)", action: child.action)
        }
    }

    /// As an AppKit menu item, submenus and all.
    var menuItem: NSMenuItem {
        if isSeparator { return .separator() }
        guard children.isEmpty else {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            let submenu = NSMenu(title: title)
            submenu.autoenablesItems = false
            for child in children { submenu.addItem(child.menuItem) }
            item.submenu = submenu
            return item
        }
        let item = ClosureMenuItem(title: title, handler: action)
        item.isEnabled = isEnabled
        return item
    }
}

/// A message's items as a context menu: one group after another, with a line between groups.
struct MessageContextMenu: View {
    let sections: [[MessageMenuItem]]

    var body: some View { WithPerceptionTracking {
        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in WithPerceptionTracking {
            if index > 0 { Divider() }
            ForEach(section) { item in WithPerceptionTracking {
                MessageMenuEntry(item: item)
            } }
        } }
    } }
}

/// One item of a message's context menu, or a submenu of them.
private struct MessageMenuEntry: View {
    let item: MessageMenuItem

    var body: some View {
        if item.isSeparator {
            Divider()
        } else if item.children.isEmpty {
            Button(item.title, action: item.action)
                .disabled(!item.isEnabled)
        } else {
            Menu(item.title) {
                ForEach(Array(item.children.enumerated()), id: \.offset) { _, child in
                    MessageMenuEntry(item: child)
                }
            }
        }
    }
}

/// The "More" button at the end of a message's hover actions. Its menu is an AppKit menu
/// rather than a SwiftUI one so that the hover actions can stay up while it is open: the
/// pointer leaves the message for the menu, and SwiftUI doesn't say when its menus open.
struct MoreActionsButton: View {
    /// Built when the button is clicked, so the menu matches the message as it is then.
    let sections: () -> [[MessageMenuItem]]
    /// True while the menu is open.
    @Binding var isOpen: Bool
    /// A small round button of its own, as the bubble layout has them, rather than one of a bar's.
    var isRound = false
    @State private var anchor = MenuAnchor()

    var body: some View { WithPerceptionTracking {
        Group {
            if isRound {
                RoundActionButton(help: "More actions", action: open) { Image(systemName: "ellipsis") }
            } else {
                ActionButton(help: "More actions", action: open) { Image(systemName: "ellipsis") }
            }
        }
        .background(MenuAnchorView(anchor: anchor))
        .accessibilityLabel("More actions")
    } }

    private func open() {
        guard let view = anchor.view else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, section) in sections().enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for item in section { menu.addItem(item.menuItem) }
        }
        isOpen = true
        // Hangs from the button's bottom edge, lined up with its left side. Returns once the
        // menu has closed.
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: view.bounds.height + 4), in: view)
        isOpen = false
    }
}

/// Holds the AppKit view a menu is shown from.
final class MenuAnchor {
    weak var view: NSView?
}

struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = FlippedView()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }

    /// Measured from the top, like the SwiftUI view around it.
    private final class FlippedView: NSView {
        override var isFlipped: Bool { true }
    }
}

/// A menu item that runs a closure.
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void

    init(title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

/// Right-clicking a message's text (or Control-clicking it) opens the message's menu, as it does
/// beside the text. Text that can be selected answers a right-click with a menu of its own (Look
/// Up, Translate, Copy), which left the message's actions off it: on the text, where people
/// click, Reply or Copy Text were nowhere. What that menu had that matters comes first: on a
/// link, Open Link and Copy Link; with text selected, Look Up, Translate and Copy, the text's
/// own. Selectable text with no menu round it (a room's topic) keeps its own.
@MainActor
final class MessageTextMenu {
    static let shared = MessageTextMenu()
    private var monitor: Any?

    func install() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.rightMouseDown, .leftMouseDown]) { event in
            let isControlClick = event.type == .leftMouseDown
                && event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .control
            guard event.type == .rightMouseDown || isControlClick else { return event }
            return Self.showMenu(for: event) ? nil : event
        }
    }

    private static func showMenu(for event: NSEvent) -> Bool {
        guard let window = event.window, let frame = window.contentView?.superview,
              let hit = frame.hitTest(frame.convert(event.locationInWindow, from: nil)),
              let field = selectableText(at: hit) else { return false }
        // What's under the pointer, read before SwiftUI is asked for its menu, which can change it.
        var first = linkItems(in: field, at: event)
        if let editor = field.currentEditor() as? NSTextView, editor.selectedRange().length > 0 {
            first += selectionItems(of: editor, for: event)
        }
        // The menu SwiftUI has for this place: the message's (`.contextMenu` round its row).
        var view = field.superview
        while let current = view {
            if String(describing: type(of: current)).hasPrefix("NSHostingView"), let found = current.menu(for: event) {
                // A menu of this one's own, SwiftUI's items moved into it whole: SwiftUI fills the
                // menu it gives again as it opens, which would leave out what's added here.
                let menu = NSMenu()
                menu.autoenablesItems = found.autoenablesItems
                for item in first { menu.addItem(item) }
                if !first.isEmpty { menu.addItem(.separator()) }
                for item in found.items {
                    found.removeItem(item)
                    menu.addItem(item)
                }
                NSMenu.popUpContextMenu(menu, with: event, for: current)
                return true
            }
            view = current.superview
        }
        return false
    }

    /// For a link under the pointer: opening it as a click does (asking first, for one that reads
    /// as one address and goes to another), and copying where it goes.
    private static func linkItems(in field: NSTextField, at event: NSEvent) -> [NSMenuItem] {
        guard let index = characterIndex(in: field, at: event),
              let link = field.attributedStringValue.attribute(.link, at: index, effectiveRange: nil),
              let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)),
              url.scheme != Spoiler.scheme else { return [] }
        return [
            ClosureMenuItem(title: "Open Link") { LinkPolicy.action(url) },
            ClosureMenuItem(title: "Copy Link") { MessageClipboard.copy(LinkPolicy.target(of: url).absoluteString) },
        ]
    }

    /// The character under the pointer in `field`'s text, laid out as the field lays it out.
    private static func characterIndex(in field: NSTextField, at event: NSEvent) -> Int? {
        let text = field.attributedStringValue
        guard text.length > 0, let cell = field.cell else { return nil }
        let area = cell.drawingRect(forBounds: field.bounds)
        var point = field.convert(event.locationInWindow, from: nil)
        if !field.isFlipped { point.y = field.bounds.height - point.y }
        let storage = NSTextStorage(attributedString: text)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: area.width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        let inText = NSPoint(x: point.x - area.minX, y: point.y - (field.isFlipped ? area.minY : field.bounds.height - area.maxY))
        var fraction: CGFloat = 0
        let index = layout.characterIndex(for: inText, in: container, fractionOfDistanceBetweenInsertionPoints: &fraction)
        // On the character, not past a line's end.
        let glyph = layout.glyphIndexForCharacter(at: index)
        guard index < text.length, layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            .insetBy(dx: -1, dy: -1).contains(inText) else { return nil }
        return index
    }

    /// The selectable text under the pointer: SwiftUI's field for it, or the editor in it.
    private static func selectableText(at view: NSView) -> NSTextField? {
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

    /// What the text's own menu has for what's selected, as it has them: Look Up and Translate
    /// (the system's, working as they always have), and Copy.
    private static func selectionItems(of editor: NSTextView, for event: NSEvent) -> [NSMenuItem] {
        guard let own = editor.menu(for: event) else {
            return [ClosureMenuItem(title: "Copy") { editor.copy(nil) }]
        }
        let wanted = own.items.filter { item in
            item.title.hasPrefix("Look Up") || item.title.hasPrefix("Translate") || item.action == #selector(NSText.copy(_:))
        }
        for item in wanted {
            own.removeItem(item)
            // The text's, shown over the message: theirs to do still, not the message's.
            if item.target == nil { item.target = editor }
        }
        return wanted.isEmpty ? [ClosureMenuItem(title: "Copy") { editor.copy(nil) }] : wanted
    }
}
