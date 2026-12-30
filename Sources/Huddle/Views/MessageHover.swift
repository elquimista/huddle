import SwiftUI
import Perception

/// Which message in a conversation shows its hover actions: one at a time, the one under the
/// pointer, unless the pointer is on a message's action bar, when that message keeps them.
///
/// The bar rides the top edge of its message, its upper half over the message above. On that
/// half the pointer is over the message above as well, and on its own each message would take
/// it as being hovered: the bar would jump to the message above just as the pointer reached for
/// one of its buttons. Here the bar's own message wins, and the message above only gets its
/// actions once the pointer leaves the bar. On its way to the bar from beside it, the pointer
/// crosses the message above too: the bar waits for it, while it's heading there (`HoverAim`).
///
/// Worked out from where the pointer is (`locate`) each time it moves over the conversation or
/// leaves it, the conversation scrolls or its rows change, or something over it goes away. Each
/// message hearing for itself that the pointer had come and gone (SwiftUI's `onHover`) left one
/// behind now and then: scrolled along under a still pointer, a message can hear it come and never
/// hear it leave. Each message the pointer came to after that still showed its actions, but once
/// it was off the conversation, they went back to the one left behind (2026-12-23). The room list
/// had the same (`RoomListHover`).
///
/// Each message watches only its own flag, so a move from one message to the next redraws those
/// two and no others.
final class MessageHoverState {
    @Perceptible final class Row {
        fileprivate(set) var isActive = false
    }

    /// For views shown outside a conversation, which have no actions to show.
    static let unattached = MessageHoverState()

    private var rows: [String: Row] = [:]
    /// Which message the pointer is on now, given the one showing its actions and where the action
    /// bars showing are (`ConversationTableController.messagePointedAt`). Without it (SwiftUI's
    /// scroll view, which only Huddle Dev can show), it goes by what the messages hear.
    var locate: (@MainActor (_ active: String?, _ bars: [String: CGRect]) -> String?)?
    /// Where each action bar showing is, in its message's row (`ConversationCell.space`): the
    /// active message's, and that of one with its menu or emoji picker open.
    private(set) var bars: [String: CGRect] = [:]
    /// Without `locate`: the messages under the pointer, the one it came to last at the end.
    private var hovered: [String] = []
    /// Without `locate`: the message whose action bar is under the pointer.
    private var barOwner: String?
    private var active: String?
    private var isResolving = false

    /// False while the window is behind another (Settings in front, say, or another app): no
    /// message shows its actions then, as a Mac window behind doesn't answer the pointer, and a
    /// first click there only brings the window forward. Where the pointer is is still followed,
    /// so the message under it shows them as soon as the window comes to the front.
    var isWindowActive = true {
        didSet { if isWindowActive != oldValue { resolveSoon() } }
    }

    /// What the words under a strip of pictures go by: they're its first picture's message, but
    /// show their own actions, over them, not over a picture the pointer may have to cross others to.
    static func wordsID(of rowID: String) -> String { rowID + wordsSuffix }
    private static let wordsSuffix = "#words"
    /// The timeline row of what has this ID: a message, or the words of one.
    static func rowID(of id: String) -> String {
        id.hasSuffix(wordsSuffix) ? String(id.dropLast(wordsSuffix.count)) : id
    }

    /// Whether a message shows its actions, over any part of it.
    func showsActions(_ rowID: String) -> Bool { active.map { Self.rowID(of: $0) == rowID } ?? false }

    func row(_ id: String) -> Row {
        if let row = rows[id] { return row }
        let row = Row()
        rows[id] = row
        return row
    }

    /// An action bar has come up, or moved in its row, or gone (nil).
    func barMoved(to frame: CGRect?, of id: String) {
        guard bars[id] != frame else { return }
        bars[id] = frame
        resolveSoon()
    }

    func pointer(isOver hovering: Bool, message id: String) {
        guard locate == nil else { return }
        hovered.removeAll { $0 == id }
        if hovering { hovered.append(id) }
        resolveSoon()
    }

    func pointer(isOverBar hovering: Bool, of id: String) {
        guard locate == nil else { return }
        if hovering {
            barOwner = id
        } else if barOwner == id {
            barOwner = nil
        }
        resolveSoon()
    }

    /// A message's view has gone: scrolled out of the drawn rows, or made anew elsewhere in the
    /// table. Its flag stays, as a view made anew may be watching it already.
    func forget(_ id: String) {
        hovered.removeAll { $0 == id }
        if barOwner == id { barOwner = nil }
        bars[id] = nil
        resolveSoon()
    }

    /// Once every change a single pointer move brings has arrived: leaving one message, coming
    /// to the next and onto a bar come one by one, and judged one by one the bar would go before
    /// the news that the pointer is on it.
    func resolveSoon() {
        guard !isResolving else { return }
        isResolving = true
        DispatchQueue.main.async { [self] in
            isResolving = false
            let next: String? = if !isWindowActive {
                nil
            } else if let locate {
                locate(active, bars)
            } else {
                barOwner ?? hovered.last
            }
            guard next != active else { return }
            if let active { rows[active]?.isActive = false }
            if let next { row(next).isActive = true }
            active = next
        }
    }
}

/// Whether the pointer, off a message now, is on its way to that message's action bar, which is over
/// the message above, or beside the pointer: the bar stays for it then, whatever it crosses.
///
/// It's on its way while it goes more towards the bar than past it, no higher than the bar, and
/// doesn't stop short of it.
struct HoverAim {
    /// How long the pointer may stop on its way.
    static let patience: TimeInterval = 0.3
    /// How far over the bar, or under where it left the message, it may stray.
    private static let margin: CGFloat = 8

    /// Where it was last on the message.
    private var start: CGPoint?
    /// The closest it has come to the bar since, and when.
    private var closest = CGFloat.infinity
    private var closestSince: TimeInterval = 0

    mutating func isOnMessage(at point: CGPoint) {
        start = point
        closest = .infinity
    }

    mutating func isHeading(for bar: CGRect, at point: CGPoint, now: TimeInterval) -> Bool {
        guard let start, point.y > bar.minY - Self.margin, point.y < max(start.y, bar.maxY) + Self.margin else { return false }
        let left = Self.distance(from: point, to: bar)
        let covered = Self.distance(from: start, to: bar) - left
        guard covered >= 0.6 * hypot(point.x - start.x, point.y - start.y) - 2 else { return false }
        if left < closest - 0.5 {
            closest = left
            closestSince = now
        }
        return now - closestSince < Self.patience
    }

    private static func distance(from point: CGPoint, to bar: CGRect) -> CGFloat {
        hypot(max(bar.minX - point.x, 0, point.x - bar.maxX), max(bar.minY - point.y, 0, point.y - bar.maxY))
    }
}

/// On a message's action bar: tells the conversation where it is, for the pointer on it to stay
/// with its message (`MessageHoverState`).
struct HoverBarPlace: ViewModifier {
    let hover: MessageHoverState
    let rowID: String

    func body(content: Content) -> some View {
        content
            .compatOnGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(ConversationCell.space)) }) {
                hover.barMoved(to: $0, of: rowID)
            }
            .onHover { hover.pointer(isOverBar: $0, of: rowID) }
            .onDisappear {
                hover.barMoved(to: nil, of: rowID)
                hover.pointer(isOverBar: false, of: rowID)
            }
    }
}

extension EnvironmentValues {
    @Entry var messageHover: MessageHoverState = .unattached
}

extension View {
    /// `onHover`, but only while the window is in front: a Mac window behind another doesn't
    /// answer the pointer. Told again when the window comes forward or goes behind with the
    /// pointer still over the view.
    func onHoverInFrontWindow(_ action: @escaping (Bool) -> Void) -> some View {
        modifier(FrontWindowHover(action: action))
    }
}

private struct FrontWindowHover: ViewModifier {
    let action: (Bool) -> Void
    @Environment(\.controlActiveState) private var windowState
    @State private var isOver = false

    /// A popover of the window's own (an emoji picker) leaves it active, not inactive.
    private var isInFront: Bool { windowState != .inactive || DevHooks.assumesActive }

    func body(content: Content) -> some View { WithPerceptionTracking {
        content
            .onHover { over in
                isOver = over
                action(over && isInFront)
            }
            .onChanged(of: isInFront) { _, inFront in
                if isOver { action(inFront) }
            }
            .background { if DevHooks.simulatesPointer { DevPointerHover { action($0 && isInFront) } } }
    } }
}

/// In Huddle Dev, told where the pointer is from outside (HUDDLE_DEV_POINTER): hover that follows
/// that, as SwiftUI's own follows only the real one.
private struct DevPointerHover: NSViewRepresentable {
    let action: (Bool) -> Void

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) { view.action = action }

    final class Probe: NSView {
        var action: (Bool) -> Void = { _ in }
        private var isOver = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            NotificationCenter.default.addObserver(self, selector: #selector(moved), name: RoomListHover.devPointerMoved, object: nil)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        @objc private func moved() {
            let over = RoomListHover.devPointer.map { window != nil && convert(bounds, to: nil).contains($0) } ?? false
            guard over != isOver else { return }
            isOver = over
            action(over)
        }
    }
}
