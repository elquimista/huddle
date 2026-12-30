import AppKit
import Perception
import SwiftUI

/// What the conversation shows, top to bottom: the edge of the history loaded so far, the rows,
/// and what follows the newest message.
enum ConversationItem: Equatable, Identifiable {
    /// The spinner above the first row drawn, while there's more history to draw or load.
    case historyEdge
    /// With a thin line over it, or not (`isRuled`).
    case row(TimelineRow, isRuled: Bool = false)
    /// Pictures sent one after another, side by side.
    case pictures(PictureBurst, in: MessageLayout)
    /// In the IRC layout, a message or pictures side by side, and yours beside them.
    case line(IRCLine)
    /// In a thread, between the root message and its replies.
    case repliesDivider(count: Int)
    /// Reminders come due in the room.
    case reminders
    case typing([Typist])

    var id: String {
        switch self {
        case .historyEdge: "conversation-history-edge"
        case .row(let row, _): row.id
        case .pictures(let burst, _): burst.id
        case .line(let line): line.id
        case .repliesDivider: "conversation-replies-divider"
        case .reminders: "conversation-due-reminders"
        case .typing: "conversation-typing"
        }
    }

    /// The timeline's rows it shows, its own ID first: several where messages are side by side.
    var rowIDs: [String] {
        switch self {
        case .row(let row, _): [row.id]
        case .pictures(let burst, _): burst.rows.map(\.id)
        case .line(let line): line.rowIDs
        default: [id]
        }
    }

    /// The message whose read receipts it shows, if it's of messages.
    var receiptMessage: MessageRow? {
        switch self {
        case .row(let row, _): row.message
        case .pictures(let burst, _): burst.receiptMessage
        case .line(let line): line.receiptMessage
        default: nil
        }
    }

    /// Whether a thin line goes between it and the one above, in the IRC layout.
    var isRuled: Bool {
        switch self {
        case .row(_, let isRuled): isRuled
        case .line(let line): line.isRuled
        default: false
        }
    }
}

/// Whether conversations are shown in the AppKit table (`ConversationTableController`): always,
/// but in Huddle Dev with HUDDLE_DEV_SCROLL_VIEW, which shows SwiftUI's scroll view as before,
/// to compare the two.
@MainActor
enum ConversationTableSwitch {
    static let isOn = !DevHooks.scrollViewTimeline
}

/// Where the end of the conversation is: in view, within a few points of it (the reader's nudge,
/// or a jump that landed short), or out of sight.
enum ConversationEnd: Equatable { case atEnd, nearEnd, away }

/// Where the "New" line is, from the part of the conversation in view; or that it isn't drawn.
enum NewLinePlace: Equatable { case above, inView, below, notDrawn }

/// The conversation in an AppKit table: each row's SwiftUI view in a cell of its own, only those
/// near the view made, and the table told every row's height. Whatever changes (rows arriving
/// above or below, a picture or a reaction changing a row's height, the window narrowing), the
/// message being read stays exactly where it is on screen, or the newest message at the foot,
/// moved in the same layout pass, before anything is drawn. SwiftUI's scroll view can only be
/// asked to scroll afterwards, and knows the place of rows it hasn't drawn only as a guess.
///
/// Rows report their own height as SwiftUI lays them out, at the width the table gives them.
/// A row not yet drawn has a guess, until it comes near the view (`ConversationTableView`
/// prepares a view's height above and below it): putting the row being read back in place hides
/// the difference.
///
/// Every conversation's, room or thread; Huddle Dev can still show SwiftUI's scroll view
/// (`ConversationTableSwitch`).
@MainActor
final class ConversationTableController: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    let scrollView = ConversationScrollView()
    private let clip = ConversationClipView()
    private let table = ConversationTableView()
    /// The rows' views and the receipts' layer, over the table (`ConversationOverlayView`).
    fileprivate let overlay = ConversationOverlayView()
    private let column = NSTableColumn(identifier: .init("conversation"))

    private(set) var items: [ConversationItem] = []
    private var indexes: [String: Int] = [:]
    /// Each item's view, as the conversation draws it.
    private var content: (ConversationItem) -> AnyView = { _ in AnyView(EmptyView()) }
    /// What changes how every row is drawn (the layout, a message lit up or being edited), as last given.
    private var configuration: AnyHashable?
    private var lastItemsRevision: AnyHashable?
    /// The transaction of the update going on, if any; otherwise none, and no animation.
    private var transaction = Transaction()
    /// The conversation's environment, which views hosted in the table's cells don't inherit.
    private var environment = EnvironmentValues()
    /// Told by a row's view as what it shows is opened, or cut short.
    let rowOpening = RowOpening()
    /// A guess at an item's height, for rows not drawn yet.
    var estimate: (ConversationItem, CGFloat) -> CGFloat = { _, _ in 44 }

    /// Whether an item new to the table comes in from the composer (`SentArrival`): the rows above
    /// then move up to make room for it, rather than be there at once.
    var comesIn: (ConversationItem) -> Bool = { _ in false }
    /// Until when they're on their way, and the last of them.
    private var gliding: (row: String, until: Date)?

    /// Each row's height as it last told it, at `width`.
    private var heights: [String: CGFloat] = [:]
    /// Heights told at an earlier width, paired with the width each was measured at, kept for
    /// guessing across multi-step resizes until the rows tell them again.
    private var earlierHeights: [String: (width: CGFloat, height: CGFloat)] = [:]
    private(set) var width: CGFloat = 0
    private var isShown = true
    /// Rows inserted or updated while hidden (`scrollView.isHidden`) may skip layout measurement on
    /// macOS 12 until unhidden; re-measure available rows once when coming back into sight.
    private var needsRemeasureOnShow = false

    /// Following the newest message: it stays at the foot whatever changes.
    var followsNewest = true
    /// A short conversation sits at the foot of the view, above the composer; a thread's, under its header.
    var alignsToBottom = true {
        didSet { clip.alignsToBottom = alignsToBottom }
    }
    /// A row kept at a place in the view for a while (one just gone to, settling), until the reader scrolls.
    private var held: Held?
    private struct Held {
        let id: String
        let place: Place
        let since: Date
        let until: Date
    }
    enum Place: Equatable {
        /// Its top this far below the top of the view (under the banners).
        case top(CGFloat)
        case center
        /// At the foot of the view, above the composer.
        case bottom
    }
    /// A row to go to that isn't here yet: only just loaded or drawn, it comes with the next change.
    private var awaited: Awaited?
    private struct Awaited {
        let id: String
        let place: Place
        let seconds: TimeInterval
        let animated: Bool
        let until: Date
    }
    private var lastReaderInput = Date.distantPast
    private var isLiveScrolling = false

    /// Read receipts, drawn in one layer over the rows (`receiptsLayer`) rather than in each row:
    /// in one SwiftUI view, someone's avatar glides from the message they'd read to the next, as
    /// it does in a scroll view. Each row lays its own out, hidden, and says where it went
    /// (`ConversationRowView.receiptPlacement`).
    private var receiptFrames: [String: CGRect] = [:]
    private let receiptsHost = ReceiptsHostView(rootView: AnyView(EmptyView()))
    /// The receipts layer's view, given what's placed where; made once (`receiptsLayout`), as a
    /// view given anew in place of the old has its changes drawn without animating.
    var receiptsContent: ((ReceiptsLayout) -> AnyView)? {
        didSet { receiptsHost.rootView = receiptsContent?(receiptsLayout) ?? AnyView(EmptyView()) }
    }
    /// The receipts in the layer's stretch, and where: the layer's view watches it, so a reader
    /// moving on animates as it would in the scroll view.
    let receiptsLayout = ReceiptsLayout()
    /// The stretch of the table the layer covers: what shows, and as much again above and below,
    /// so that scrolling within it needs nothing redrawn.
    private var receiptsPage = NSRect.zero

    struct PlacedReceipt: Identifiable, Equatable {
        let id: String
        let message: MessageRow
        /// Where its receipts go, in the layer.
        let frame: CGRect
    }

    /// How far each cell's view reaches up over the row above: the hover bar rides the top edge
    /// of its message, its upper half over the one above, and it must be both drawn and clickable there.
    static let overhang: CGFloat = 40
    /// The hover bars showing, by message, each where it is in its row (`MessageHoverState.bars`):
    /// they take the clicks over the rows above.
    var hoverBars: () -> [String: CGRect] = { [:] }

    /// Told when which message the pointer is on (`messagePointedAt`) may have changed: it moved
    /// over the conversation or left it, the rows moved under it, or something over them has gone.
    var onPointerOrRowsMoved: (() -> Void)?

    /// Told when where the end is changes; and when the history edge comes on screen (with 24
    /// points' slack) or into view, or leaves.
    var onEndChange: ((ConversationEnd) -> Void)?
    var onHistoryEdgeChange: ((_ onScreen: Bool, _ inView: Bool) -> Void)?
    /// Told when the "New" line goes out of view, comes into it, or is there no more.
    var onNewLineChange: ((NewLinePlace) -> Void)?
    private var reportedNewLine = NewLinePlace.notDrawn
    private var reportedEnd: ConversationEnd?
    private var reportedEdge: (Bool, Bool)?
    private var reportPending = false

    override init() {
        super.init()
        column.resizingMask = []
        table.addTableColumn(column)
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.backgroundColor = .clear
        table.selectionHighlightStyle = .none
        table.allowsTypeSelect = false
        table.allowsEmptySelection = true
        table.refusesFirstResponder = true
        table.focusRingType = .none
        table.usesAutomaticRowHeights = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.wantsLayer = true
        table.dataSource = self
        table.delegate = self
        clip.drawsBackground = false
        clip.contentHeight = { [weak self] in self?.contentHeight ?? 0 }
        scrollView.contentView = clip
        scrollView.documentView = table
        overlay.wantsLayer = true
        overlay.frame = table.frame
        clip.addSubview(overlay, positioned: .above, relativeTo: table)
        table.overlay = overlay
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.horizontalScrollElasticity = .none
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.wantsLayer = true
        if #available(macOS 13.0, *) { receiptsHost.sizingOptions = [] }
        receiptsHost.wantsLayer = true
        overlay.addSubview(receiptsHost)
        overlay.receipts = receiptsHost
        clip.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollStarted), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrollEnded), name: NSScrollView.didEndLiveScrollNotification, object: scrollView)
        scrollView.pointerMoved = { [weak self] in self?.lookAgain() }
        // A menu, a popover or a sheet had the pointer, and has gone from over the conversation:
        // nothing else tells of where the pointer is until it next moves.
        for name in [NSMenu.didEndTrackingNotification, NSPopover.didCloseNotification, NSWindow.didEndSheetNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(uncovered), name: name, object: nil)
        }
        if AppEnvironment.isDev {
            NotificationCenter.default.addObserver(self, selector: #selector(uncovered), name: RoomListHover.devPointerMoved, object: nil)
        }
    }

    // MARK: Updating

    /// How many rows the table is making or putting away just now, one inside another.
    fileprivate var rowsInHand = 0
    /// The last update that came meanwhile.
    private var postponed: (() -> Void)?

    /// Shows these items, building them lazily only when `itemsRevision` has moved on.
    func update(makeItems: () -> [ConversationItem], itemsRevision: AnyHashable,
                width newWidth: CGFloat, insets: NSEdgeInsets,
                configuration newConfiguration: AnyHashable, environment newEnvironment: EnvironmentValues,
                transaction newTransaction: Transaction = Transaction(),
                content newContent: @escaping (ConversationItem) -> AnyView) {
        let resolved = itemsRevision == lastItemsRevision ? items : makeItems()
        update(items: resolved, itemsRevision: itemsRevision, width: newWidth, insets: insets,
               configuration: newConfiguration, environment: newEnvironment, transaction: newTransaction,
               content: newContent)
    }

    /// Shows these items, as `content` draws them, keeping the place (`followsNewest`, or the
    /// row being read) through whatever changed.
    func update(items newItems: [ConversationItem], itemsRevision: AnyHashable? = nil,
                width newWidth: CGFloat, insets: NSEdgeInsets,
                configuration newConfiguration: AnyHashable, environment newEnvironment: EnvironmentValues,
                transaction newTransaction: Transaction = Transaction(),
                content newContent: @escaping (ConversationItem) -> AnyView) {
        // Not while the table is making rows or putting them away: SwiftUI, told what they show,
        // can run an update it has waiting then and there, and AppKit throws at rows taken out at
        // that moment. A turn later, unless another has come by then.
        guard rowsInHand == 0 else {
            if postponed == nil {
                DispatchQueue.main.async { [weak self] in self?.postponed?() }
            }
            postponed = { [weak self] in
                self?.update(items: newItems, itemsRevision: itemsRevision, width: newWidth, insets: insets,
                             configuration: newConfiguration, environment: newEnvironment, transaction: newTransaction,
                             content: newContent)
            }
            return
        }
        postponed = nil
        // Rows changed in this update change as the conversation's own views do: animated, if
        // what changed them was.
        transaction = newTransaction
        defer { transaction = Transaction() }
        let place = currentPlace()
        content = newContent
        environment = newEnvironment
        let visibilityChanged = newEnvironment.isShown != isShown
        isShown = newEnvironment.isShown
        // Hide the AppKit scroll view while out of sight so NSToolTipManager ignores hidden rooms'
        // and hidden accounts' message tooltips stacked at the same window coordinates.
        if scrollView.isHidden != !isShown {
            scrollView.isHidden = !isShown
        }
        let reconfigures = newConfiguration != configuration || visibilityChanged
        configuration = newConfiguration

        if !NSEdgeInsetsEqual(insets, scrollView.contentInsets) {
            scrollView.contentInsets = insets
        }
        let newWidth = newWidth > 0 ? newWidth : clip.bounds.width
        // Hidden kept-drawn rooms hold off re-wrapping through every step of a window drag and
        // catch up in a single pass as soon as they come back into sight.
        let measuresNow = newEnvironment.isShown || width == 0
        if Self.traces, measuresNow, abs(newWidth - width) > 0.5 {
            trace("width \(Int(width)) -> \(Int(newWidth)), keeping \(place)")
        }
        var didReconfigureForWidth = false
        if measuresNow, newWidth > 0, abs(newWidth - width) > 0.5 {
            // The rows re-wrap: what they said at the old width is a guess at the new one, until
            // each says again. Those already made (in view, and a view's height either side) say
            // it now, so that none is drawn at a guess.
            if width > 0 {
                let oldWidth = width
                for (id, height) in heights {
                    earlierHeights[id] = (oldWidth, height)
                }
            }
            heights = [:]
            width = newWidth
            column.width = newWidth
            table.frame.size.width = newWidth
            reconfigureAll()
            didReconfigureForWidth = true
            measureRowsMade()
            noteAllHeights()
        }

        let itemsMayHaveChanged = itemsRevision == nil || itemsRevision != lastItemsRevision || newItems.count != items.count
        lastItemsRevision = itemsRevision
        var glidesFrom: CGFloat?
        if itemsMayHaveChanged {
            let oldIDs = items.map(\.id)
            let newIDs = newItems.map(\.id)
            if oldIDs != newIDs {
                let old = items
                items = newItems
                reindex()
                let difference = newIDs.difference(from: oldIDs)
                if case .end = place { glidesFrom = noteGlide(old, difference) }
                table.beginUpdates()
                for case let .remove(offset, _, _) in difference.removals.reversed() {
                    table.removeRows(at: [offset], withAnimation: [])
                }
                for case let .insert(offset, _, _) in difference.insertions {
                    table.insertRows(at: [offset], withAnimation: [])
                }
                table.endUpdates()
                // Rows that stayed but changed (an edit, a reaction, a receipt).
                let before = Dictionary(old.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for (index, item) in items.enumerated() where before[item.id].map({ $0 != item }) ?? false {
                    configureRow(at: index)
                }
                if !isShown { needsRemeasureOnShow = true }
            } else if newItems != items {
                let old = items
                items = newItems
                for index in items.indices where old[index] != items[index] { configureRow(at: index) }
                if !isShown { needsRemeasureOnShow = true }
            }
        }
        if reconfigures, !didReconfigureForWidth { reconfigureAll() }
        if isShown, needsRemeasureOnShow, !didReconfigureForWidth {
            needsRemeasureOnShow = false
            measureRowsMade(updatingExisting: true)
            noteAllHeights()
            table.enumerateAvailableRowViews { view, _ in (view as? ConversationRowView)?.placeHost() }
        }
        orderRowViews()
        restore(place)
        glide(from: glidesFrom)
        if let awaited, indexes[awaited.id] != nil || Date() > awaited.until {
            self.awaited = nil
            if Date() < awaited.until {
                show(awaited.id, at: awaited.place, holdFor: awaited.seconds, animated: awaited.animated)
            }
        }
        refreshReceipts(force: true)
        looked = nil
        reportSoon()
    }

    /// HUDDLE_DEV_TABLE=trace: what the table does to keep the place, to the log.
    static let traces = AppEnvironment.isDev && ProcessInfo.processInfo.environment["HUDDLE_DEV_TABLE"] == "trace"
    private func trace(_ line: String) {
        print("DEV_TABLE \(line)")
        fflush(stdout)
    }

    /// Where each of the timeline's rows is, several at one place where messages are side by side.
    private func reindex() {
        indexes = Dictionary(items.enumerated().flatMap { index, item in item.rowIDs.map { ($0, index) } },
                             uniquingKeysWith: { first, _ in first })
    }

    // MARK: Heights

    private func height(of item: ConversationItem) -> CGFloat {
        if let height = heights[item.id] { return height }
        if let earlier = earlierHeights[item.id], earlier.width > 0, width > 0 {
            // Text re-wraps about in proportion; pictures and the rest keep their height.
            guard item.receiptMessage != nil else { return earlier.height }
            return max(24, (earlier.height * min(2, earlier.width / width)).rounded())
        }
        return estimate(item, width)
    }

    /// Lays the rows already made out at the table's width, now, and keeps the height each
    /// comes to, rather than waiting for the window's next layout and the rows' reports: the
    /// table would be drawn before then at guesses (a line that doesn't re-wrap, guessed as if
    /// it did), leaving gaps, and the conversation jumping up and back as a panel opened beside
    /// it. The table is told the heights all at once afterwards (`noteAllHeights`); a row's
    /// report, coming after, finds it has the height already. One that comes at once, outside
    /// a SwiftUI update, is only kept too (`isMeasuring`).
    private func measureRowsMade(updatingExisting: Bool = false) {
        isMeasuring = true
        defer { isMeasuring = false }
        table.enumerateAvailableRowViews { view, _ in
            guard let view = view as? ConversationRowView, let id = view.itemID else { return }
            view.placeHost()
            // Kept on macOS 12, whose stand-in for `onGeometryChange` works the size out again
            // only where it changes.
            if #available(macOS 13.0, *) { view.laidOut.measured = nil }
            view.host.needsLayout = true
            view.host.layoutSubtreeIfNeeded()
            // Inside SwiftUI's update of the conversation (as the table's always is), the row's
            // report waits until that's over: read what it laid itself out at instead.
            if let measured = view.laidOut.measured, measured.id == id,
               updatingExisting || heights[id] == nil {
                heights[id] = measured.height
                earlierHeights[id] = nil
            }
        }
        if Self.traces { trace("measured \(heights.count) rows made") }
    }

    private var isMeasuring = false

    /// Whether a row view speaks for this item: the one the table shows it in. A row view the
    /// table keeps aside for reuse still draws what it showed last, as it was then (in the layout
    /// before a switch, say), and what it says would undo what the item's own row says.
    private func speaks(for id: String, at index: Int, _ view: ConversationRowView) -> Bool {
        if table.rowView(atRow: index, makeIfNecessary: false) === view { return true }
        if Self.traces { trace("ignored \(id), told by a row view showing \(view.itemID ?? "nothing") at row \(table.row(for: view)), not \(index)") }
        return false
    }

    /// A row has laid itself out at this height.
    private func rowReported(_ id: String, height: CGFloat, by view: ConversationRowView) {
        guard height >= 0, heights[id] != height, let index = indexes[id], speaks(for: id, at: index, view) else { return }
        if isMeasuring {
            heights[id] = height
            earlierHeights[id] = nil
            return
        }
        // Told again at a new width, a row often has the height the table already gives it. The
        // table's own, not what `height(of:)` would guess now: it may have taken an earlier guess
        // (the first rows come before the conversation's estimate does).
        guard max(1, height) != table.rect(ofRow: index).height else {
            heights[id] = height
            earlierHeights[id] = nil
            return
        }
        let place = currentPlace()
        let top = glidingTop()
        heights[id] = height
        earlierHeights[id] = nil
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: [index])
        }
        restore(place)
        glide(from: top)
        refreshReceipts(force: true)
        reportSoon()
    }

    // MARK: Making room for a message just sent

    /// If one of the items coming in is such a message: where the row before it is in the view, by
    /// which to tell how far they all move. The table still has the old rows.
    private func noteGlide(_ old: [ConversationItem], _ difference: CollectionDifference<String>) -> CGFloat? {
        gliding = nil
        let new = difference.insertions.lazy.compactMap { change -> Int? in
            guard case .insert(let offset, _, _) = change, self.comesIn(self.items[offset]) else { return nil }
            return offset
        }.first
        guard let new, isShown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              let before = old.lastIndex(where: { indexes[$0.id].map { $0 < new } ?? false }) else { return nil }
        // The new one's height is known a moment after it's put in.
        gliding = (old[before].id, Date().addingTimeInterval(0.15))
        return table.rect(ofRow: before).minY - clip.bounds.minY
    }

    /// Where that row is in the view.
    private func glidingTop() -> CGFloat? {
        guard let gliding, Date() < gliding.until, let index = indexes[gliding.row] else { return nil }
        return table.rect(ofRow: index).minY - clip.bounds.minY
    }

    /// The rows are where they belong already, for the pointer and for Accessibility: only what's
    /// drawn moves there, from where it was. One on top of another, if they move again meanwhile.
    private func glide(from top: CGFloat?) {
        guard let top, let now = glidingTop(), let layer = overlay.layer else { return }
        let distance = top - now
        if Self.traces { trace("glide by \(distance)") }
        guard abs(distance) > 0.5, abs(distance) < visibleRect.height else { return }
        let glide = CASpringAnimation()
        // Settling with no bounce, as `Motion.sent` does, near enough: there's no telling it so before macOS 14.
        glide.mass = 1
        glide.stiffness = pow(2 * .pi / Motion.sentDuration, 2)
        glide.damping = 4 * .pi / Motion.sentDuration
        glide.keyPath = "position.y"
        glide.isAdditive = true
        glide.fromValue = distance
        glide.toValue = 0
        glide.duration = glide.settlingDuration
        glide.speed = Float(1 / Motion.slowdown)
        glides += 1
        layer.add(glide, forKey: "\(Self.glideKey)\(glides)")
    }

    private static let glideKey = "glide "
    private var glides = 0

    /// How far the rows are drawn from where they belong as they set off, for tests.
    var glideDistance: CGFloat {
        guard let layer = overlay.layer else { return 0 }
        return (layer.animationKeys() ?? []).filter { $0.hasPrefix(Self.glideKey) }
            .compactMap { (layer.animation(forKey: $0) as? CABasicAnimation)?.fromValue as? CGFloat }.reduce(0, +)
    }

    private func noteAllHeights() {
        guard !items.isEmpty else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            table.noteHeightOfRows(withIndexesChanged: IndexSet(items.indices))
        }
    }

    /// The rows' height in all, without the slack a short table is stretched by.
    var contentHeight: CGFloat {
        guard !items.isEmpty else { return 0 }
        return table.rect(ofRow: items.count - 1).maxY
    }

    // MARK: The table

    func numberOfRows(in tableView: NSTableView) -> Int { items.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard items.indices.contains(row) else { return 1 }
        return max(1, height(of: items[row]))
    }

    /// A cell for Accessibility alone (`ConversationAccessibilityCell`): the table makes its rows'
    /// and cells' elements from its cell views, and without one a row is an empty cell to
    /// VoiceOver, Voice Control and the rest.
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: ConversationAccessibilityCell.reuseID, owner: nil)
            as? ConversationAccessibilityCell ?? ConversationAccessibilityCell()
        // The row's view is made first; if not, `didAdd` ties them.
        if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) as? ConversationRowView {
            Self.tie(cell, to: rowView)
        }
        return cell
    }

    /// A row's cell to its item's view, which it speaks for.
    private static func tie(_ cell: ConversationAccessibilityCell, to rowView: ConversationRowView) {
        cell.host = rowView.host
        rowView.host.accessibilityCell = cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let view = tableView.makeView(withIdentifier: ConversationRowView.reuseID, owner: nil) as? ConversationRowView
            ?? ConversationRowView()
        view.identifier = ConversationRowView.reuseID
        view.controller = self
        rowsInHand += 1
        defer { rowsInHand -= 1 }
        configure(view, row: row)
        return view
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        // Later rows over earlier ones, as in a stack: a row's hover bar over the row above.
        (rowView as? ConversationRowView)?.order(CGFloat(row))
        if let rowView = rowView as? ConversationRowView, let cell = rowView.view(atColumn: 0) as? ConversationAccessibilityCell {
            Self.tie(cell, to: rowView)
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    private func configure(_ view: ConversationRowView, row: Int) {
        guard items.indices.contains(row) else { return }
        let item = items[row]
        if view.cell == nil {
            let cell = CellContent()
            view.cell = cell
            // What the row says goes by its view: only the one showing an item now speaks for it.
            view.receiptPlacement.changed = { [weak self, weak view] in
                guard let self, let view, takeReceipts(of: view) else { return }
                refreshReceipts(force: true)
            }
            // A picture has moved within its burst: the pointer may be on another now, and one
            // gone to is put in its place by where it is, not the whole row.
            view.picturePlaces.changed = { [weak self, weak view] in
                guard let self, let view, let id = view.itemID, let index = indexes[id], speaks(for: id, at: index, view) else { return }
                if let held, indexes[held.id] == index { restore(currentPlace()) }
                onPointerOrRowsMoved?()
            }
            view.host.rootView = AnyView(ConversationCell(cell: cell, laidOut: view.laidOut,
                                                          receiptPlacement: view.receiptPlacement,
                                                          picturePlaces: view.picturePlaces) { [weak self, weak view] id, height in
                guard let self, let view else { return }
                rowReported(id, height: height, by: view)
            })
        }
        guard let cell = view.cell else { return }
        // As the conversation's update was animated, if it was (a message lit up, its highlight
        // fading): the animation alone, in a transaction of the cell's own. Another item in a
        // cell made for one before is drawn afresh, not animated from it. (Fades in rows are
        // `.fade`, not `.opacity`, which didn't run to its end in a cell.) By the row view's own
        // note of its item: SwiftUI follows what an update reads, and `cell.id` read here could
        // have it run another as a row was given its item (`rowsInHand`).
        let animation = transaction.disablesAnimations || view.itemID != item.id ? nil : transaction.animation
        withTransaction(Transaction(animation: animation)) {
            view.itemID = item.id
            view.receiptPlacement.item = item.id
            view.picturePlaces.item = item.id
            cell.id = item.id
            cell.view = content(item)
            cell.environment = environment
        }
    }

    private func configureRow(at index: Int) {
        guard let view = table.rowView(atRow: index, makeIfNecessary: false) as? ConversationRowView else { return }
        configure(view, row: index)
    }

    private func reconfigureAll() {
        if Self.traces { trace("reconfigure all, configuration \(String(describing: configuration).prefix(80))") }
        table.enumerateAvailableRowViews { view, row in
            if let view = view as? ConversationRowView { configure(view, row: row) }
        }
    }

    private func orderRowViews() {
        table.enumerateAvailableRowViews { view, row in (view as? ConversationRowView)?.order(CGFloat(row)) }
    }

    /// The row whose hover bar is at a point of the table's, to take a click there: one can reach
    /// over two rows above it, where they're a line of text each.
    func rowOfHoverBar(at point: NSPoint) -> Int? {
        let bars = hoverBars()
        return bars.keys.compactMap { id in place(of: id, in: bars).flatMap { $0.frame.contains(point) ? $0.row : nil } }.max()
    }

    /// Where a message's hover bar is on the table, and the message's row.
    private func place(of id: String, in bars: [String: CGRect]) -> (row: Int, frame: CGRect)? {
        guard let bar = bars[id], let row = indexes[MessageHoverState.rowID(of: id)] else { return nil }
        return (row, bar.offsetBy(dx: 0, dy: table.rect(ofRow: row).minY))
    }

    /// Whether a click at a point of a row's view (its overhang included) is the row's to take.
    fileprivate func takesClick(_ view: ConversationRowView, at point: NSPoint) -> Bool {
        let row = table.row(for: view)
        guard row >= 0 else { return point.y >= Self.overhang }
        let place = NSPoint(x: point.x, y: table.rect(ofRow: row).minY + point.y - Self.overhang)
        return rowOfHoverBar(at: place).map { $0 == row } ?? (point.y >= Self.overhang)
    }

    // MARK: The place

    private var insets: NSEdgeInsets { scrollView.contentInsets }
    /// The part of the conversation in view, clear of the banners and the composer, in the table's coordinates.
    var visibleRect: NSRect {
        let bounds = clip.bounds
        return NSRect(x: 0, y: bounds.minY + insets.top, width: bounds.width,
                      height: max(0, bounds.height - insets.top - insets.bottom))
    }

    /// The row in the middle of the view, and where its top is (from the top of the view).
    func middleRow(among ids: Set<String>? = nil) -> (id: String, top: CGFloat)? {
        let visible = visibleRect
        guard !items.isEmpty, visible.height > 0 else { return nil }
        let middle = table.row(at: NSPoint(x: 1, y: visible.midY))
        var candidates: [Int] = []
        if middle >= 0 { candidates.append(middle) }
        // The nearest one that qualifies, if the middle one doesn't (a date, the spinner).
        let range = table.rows(in: visible)
        for offset in 1..<max(2, range.length) {
            candidates.append(middle - offset)
            candidates.append(middle + offset)
        }
        for index in candidates where items.indices.contains(index) {
            guard let id = items[index].rowIDs.first(where: { ids?.contains($0) ?? true }) else { continue }
            return (id, table.rect(ofRow: index).minY - visible.minY)
        }
        return nil
    }

    /// Where a row is, from the top of the view; nil if it isn't drawn.
    func frame(of id: String) -> CGRect? {
        rect(of: id)?.offsetBy(dx: 0, dy: -visibleRect.minY)
    }

    /// Where a message is in the table: its row, or its own part of one it shares, once that has
    /// been laid out.
    private func rect(of id: String) -> NSRect? {
        guard let index = indexes[id] else { return nil }
        let row = table.rect(ofRow: index)
        guard items[index].rowIDs.count > 1,
              let view = table.rowView(atRow: index, makeIfNecessary: false) as? ConversationRowView,
              let frame = view.picturePlaces.frame(of: id, in: items[index].id) else { return row }
        return NSRect(x: row.minX, y: row.minY + frame.minY, width: row.width, height: frame.height)
    }

    /// Where a row's place in the view is told from: a picture gone to, wherever in its burst it
    /// is; else the top of its row, as the row in the middle of the view is told (`middleRow`).
    private func rect(of id: String, at place: Place) -> NSRect? {
        if case .top = place { return indexes[id].map { table.rect(ofRow: $0) } }
        return rect(of: id)
    }

    func isFullyVisible(_ id: String) -> Bool {
        guard let frame = frame(of: id) else { return false }
        return frame.minY >= -1 && frame.maxY <= visibleRect.height + 1
    }

    /// Where the place is to be kept through a change: a row held, the newest message, or the
    /// row in the middle of the view.
    private func currentPlace() -> Kept {
        if let held, Date() < held.until, lastReaderInput < held.since, indexes[held.id] != nil {
            return .row(held.id, held.place)
        }
        held = nil
        // The reader scrolling away from the end: not pulled back to it before the view hears they've left.
        let leaving = (isLiveScrolling || Date().timeIntervalSince(lastReaderInput) < 0.6) && end != .atEnd
        if followsNewest, !leaving { return .end }
        if let middle = middleRow() { return .row(middle.id, .top(middle.top)) }
        return .none
    }

    private enum Kept { case end, row(String, Place), none }

    private func restore(_ kept: Kept) {
        if Self.traces { trace("restore \(kept) from y=\(Int(clip.bounds.origin.y)) content=\(Int(contentHeight)) width=\(Int(width))") }
        switch kept {
        case .end:
            scroll(toY: contentHeight + insets.bottom - clip.bounds.height)
        case .row(let id, let place):
            guard let rect = rect(of: id, at: place) else { return }
            scroll(toY: rect.minY - top(of: rect, at: place) - insets.top)
        case .none:
            break
        }
    }

    /// Where a row's top goes, from the top of the view, to be at this place.
    private func top(of rect: NSRect, at place: Place) -> CGFloat {
        switch place {
        case .top(let value): value
        case .center: max(0, (visibleRect.height - rect.height) / 2)
        case .bottom: max(0, visibleRect.height - rect.height)
        }
    }

    private func scroll(toY y: CGFloat, animated: Bool = false) {
        var bounds = clip.bounds
        bounds.origin.y = y
        let origin = clip.constrainBoundsRect(bounds).origin
        guard abs(origin.y - clip.bounds.origin.y) > 0.25 else { return }
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                clip.animator().setBoundsOrigin(origin)
            } completionHandler: { [weak self] in
                guard let self else { return }
                scrollView.reflectScrolledClipView(clip)
            }
        } else {
            clip.setBoundsOrigin(origin)
            scrollView.reflectScrolledClipView(clip)
        }
    }

    // MARK: Asked from the conversation

    /// To the newest message, at the foot of the view.
    func scrollToEnd() {
        if Self.traces { trace("scrollToEnd from y=\(Int(clip.bounds.origin.y))") }
        held = nil
        awaited = nil
        stopPaging()
        scroll(toY: contentHeight + insets.bottom - clip.bounds.height)
        reportSoon()
    }

    /// A row to a place in the view, held there for a while as the rows around it settle
    /// (until the reader scrolls). One that isn't here yet, as soon as it is.
    func show(_ id: String, at place: Place, holdFor seconds: TimeInterval = 0, animated: Bool = false) {
        stopPaging()
        guard indexes[id] != nil else {
            awaited = Awaited(id: id, place: place, seconds: seconds, animated: animated, until: Date().addingTimeInterval(2))
            return
        }
        awaited = nil
        held = seconds > 0 ? Held(id: id, place: place, since: Date(), until: Date().addingTimeInterval(seconds)) : nil
        if animated {
            guard let rect = rect(of: id, at: place) else { return }
            scroll(toY: rect.minY - top(of: rect, at: place) - insets.top, animated: true)
        } else {
            restore(.row(id, place))
        }
        reportSoon()
    }

    // MARK: Paging

    /// How much of one page shows on the next as well, for finding the place again: about two lines.
    static let pageOverlap: CGFloat = 44
    /// How much of a page is still to go, on its way there, and what moves it on with each frame.
    private(set) var pageLeft: CGFloat = 0
    private var pageLink: FrameLink?
    private var pageMovedAt: CFTimeInterval = 0
    /// How long it has been waiting at the edge of what's loaded, for more to come in; and how long it does.
    private var pageWaited: TimeInterval = 0
    static let longestPageWait: TimeInterval = 2
    /// Whether newer messages are still to be loaded, past the last one here (around an old one).
    var hasMoreNewer: () -> Bool = { false }
    /// Told when a page that waited goes on: it's the reader's scrolling, however long ago the key was pressed.
    var onPageGoingOn: ((_ towardNewest: Bool) -> Void)?

    /// A screenful back, or on. Pressed again on the way there, the next one follows on from it.
    func page(towardNewest: Bool, animated: Bool) {
        let screen = visibleRect.height
        let step = max(screen - Self.pageOverlap, screen / 2) * (towardNewest ? 1 : -1)
        held = nil
        awaited = nil
        // The other way, what was left is no longer wanted. The key held down, it goes on at a
        // speed to be seen, and stops soon after it's let go: a page on, once more has come in.
        let before = pageLeft * step > 0 ? pageLeft : 0
        let most = abs(step) * (pageWaited > 0 ? 1 : 2)
        pageLeft = max(-most, min(most, before + step))
        guard animated else { return movePage(after: .infinity) }
        guard pageLink == nil else { return }
        pageMovedAt = CACurrentMediaTime()
        pageLink = FrameLink(scrollView) { [weak self] in
            guard let self else { return false }
            let now = CACurrentMediaTime()
            self.movePage(after: now - self.pageMovedAt)
            self.pageMovedAt = now
            return true
        }
    }

    /// On towards where the page goes, fast at first, then easing in. From wherever the view is by
    /// now: rows that turn out taller or shorter than guessed, above it, move it too, and history
    /// that comes in there.
    func movePage(after seconds: TimeInterval) {
        let pixel = 1 / (scrollView.window?.backingScaleFactor ?? 2)
        let share = max(abs(pageLeft) * (1 - exp(-seconds / 0.07)), pixel)
        let move = (min(abs(pageLeft), share) / pixel).rounded() * pixel * (pageLeft < 0 ? -1 : 1)
        var bounds = clip.bounds
        bounds.origin.y += move
        let short = clip.constrainBoundsRect(bounds).origin.y - bounds.origin.y
        scroll(toY: bounds.origin.y)
        pageLeft -= move
        if abs(short) >= pixel {
            // At the conversation's start or end; or only at the edge of what's loaded, where the
            // rest of the page is gone once more has come in.
            let hasMore = move < 0 ? indexes[ConversationItem.historyEdge.id] != nil : hasMoreNewer()
            pageWaited += seconds
            guard hasMore, pageWaited < Self.longestPageWait else { return stopPaging() }
            pageLeft -= short
        } else {
            if pageWaited > 0 { onPageGoingOn?(move > 0) }
            pageWaited = 0
            if abs(pageLeft) < pixel { stopPaging() }
        }
    }

    private func stopPaging() {
        pageLink?.invalidate()
        pageLink = nil
        pageLeft = 0
        pageWaited = 0
    }

    /// Keeps a row's top where it is for a while, as the row is about to change height.
    /// - Parameter inView: at the top of the view, if it's above that.
    func hold(_ id: String, inView: Bool, for seconds: TimeInterval) {
        guard let index = indexes[id] else { return }
        let top = table.rect(ofRow: index).minY - visibleRect.minY
        awaited = nil
        // Whether or not the reader has just scrolled.
        held = Held(id: id, place: .top(inView ? max(8, top) : top), since: Date(), until: Date().addingTimeInterval(seconds))
    }

    /// The reader scrolled, dragged or paged: nothing held is held any longer.
    /// Nor is a page still on its way, unless it's another page that's asked for.
    func readerMoved(paging: Bool = false) {
        lastReaderInput = Date()
        held = nil
        awaited = nil
        if !paging { stopPaging() }
    }

    @objc private func liveScrollStarted() { isLiveScrolling = true; held = nil; awaited = nil; stopPaging() }
    @objc private func liveScrollEnded() { isLiveScrolling = false }

    // MARK: The pointer

    /// Room at either side of the rows, which is no message's.
    static let margin: CGFloat = 16
    /// How far across the names' edge reaches in the IRC layout (`NameColumnHandle`): over the rows,
    /// but a message keeps the pointer as it crosses it.
    var nameColumnEdge: ClosedRange<CGFloat>?

    /// Where the pointer was when last looked for, and whether it was on the conversation there and
    /// not on something over it: asked anew once it moves, or what's over the conversation may have
    /// changed, but not at each step of a scroll, which it could hold up.
    private var looked: (location: NSPoint, isOnConversation: Bool)?

    private func lookAgain() {
        looked = nil
        onPointerOrRowsMoved?()
    }

    @objc private func uncovered() { lookAgain() }

    /// The message the pointer is on, if it's on one: the message whose hover bar it's on, `active`'s
    /// before another's, even over the row above, or on its way to `active`'s; else the one whose
    /// row it's on.
    func messagePointedAt(active: String?, bars: [String: CGRect]) -> String? {
        aimCheck?.cancel()
        guard let pointer else { return nil }
        let found = message(at: pointer, active: active, bars: bars)
        guard let active, found != active, let bar = place(of: active, in: bars)?.frame,
              aim.isHeading(for: bar, at: pointer, now: ProcessInfo.processInfo.systemUptime) else {
            aim.isOnMessage(at: pointer)
            return found
    }
        // If it stops there, nothing else says so.
        let check = DispatchWorkItem { [weak self] in self?.onPointerOrRowsMoved?() }
        aimCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + HoverAim.patience + 0.02, execute: check)
        return active
    }

    private var aim = HoverAim()
    private var aimCheck: DispatchWorkItem?

    /// The message at a point of the table's (`messagePointedAt`).
    func message(at point: NSPoint, active: String?, bars: [String: CGRect]) -> String? {
        func isOnBar(_ id: String) -> Bool {
            place(of: id, in: bars)?.frame.contains(point) == true
        }
        if let active, isOnBar(active) { return active }
        if let other = bars.keys.first(where: isOnBar) { return other }
        guard point.x >= Self.margin, point.x < width - Self.margin else { return nil }
        // By its height alone: the table's own width follows a panel's slide, the rows' doesn't.
        let index = table.row(at: NSPoint(x: 1, y: point.y))
        guard items.indices.contains(index) else { return nil }
        let places = (table.rowView(atRow: index, makeIfNecessary: false) as? ConversationRowView)?.picturePlaces
        let spot = CGPoint(x: point.x, y: point.y - table.rect(ofRow: index).minY)
        switch items[index] {
        case .row(let row, _):
            return row.isMessage ? row.id : nil
        case .pictures(let burst, _):
            // The picture that the point is on.
            return places.map { $0.member(at: spot, in: burst) } ?? burst.id
        case .line(let line):
            if let answer = places?.answer(at: spot, of: line.id) { return answer }
            guard case .burst(let burst) = line.first else { return line.id }
            return places.map { $0.member(at: spot, in: burst) } ?? burst.id
        default:
            return nil
        }
    }

    /// Where the pointer is on the table; nil when it's off the conversation, or on something over it.
    private var pointer: NSPoint? {
        guard isShown, let window = scrollView.window, window.isVisible else { return nil }
        let location = RoomListHover.devPointer ?? window.mouseLocationOutsideOfEventStream
        if looked?.location != location { looked = (location, isOnConversation(location, in: window)) }
        return looked?.isOnConversation == true ? table.convert(location, from: nil) : nil
    }

    /// Whether the pointer, there in the window, is on the conversation and not on something over it:
    /// the banners, the composer, a button or a panel, the image viewer, another window.
    private func isOnConversation(_ location: NSPoint, in window: NSWindow) -> Bool {
        guard window.attachedSheet == nil,
              scrollView.bounds.contains(scrollView.convert(location, from: nil)) else { return false }
        // Not for a test's pointer, nor with Huddle Dev behind the windows of whoever is at the Mac.
        if RoomListHover.devPointer == nil, !DevHooks.assumesActive,
           NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) != window.windowNumber { return false }
        // What a click there would go to.
        if let hit = window.contentView?.superview?.hitTest(location), hit.isDescendant(of: scrollView) { return true }
        return nameColumnEdge?.contains(table.convert(location, from: nil).x) == true
    }

    // MARK: Receipts

    /// Keeps where a row view last laid its item's receipts out (hidden), in its own coordinates,
    /// if it's the view showing that item; whether that moved them.
    @discardableResult private func takeReceipts(of view: ConversationRowView) -> Bool {
        // Not until it has laid out the item it now shows, if it showed another before.
        guard let (id, frame) = view.receiptPlacement.laidOut, id == view.itemID, receiptFrames[id] != frame,
              let index = indexes[id], speaks(for: id, at: index, view) else { return false }
        receiptFrames[id] = frame
        return true
    }

    /// Draws the receipts of the rows in the layer's stretch: always (`force`) when they or the
    /// rows have changed, and when scrolling takes the view out of the stretch the layer covers.
    private func refreshReceipts(force: Bool) {
        guard let receiptsContent, !items.isEmpty else { return }
        let visible = clip.bounds
        if !force, receiptsPage.minY <= visible.minY, receiptsPage.maxY >= visible.maxY { return }
        // As wide as the rows are laid out for, as their views are (`ConversationRowView.placeHost`),
        // not the table, which follows a panel's slide: the receipts go by the rows.
        let bounds = table.bounds
        let top = max(bounds.minY, visible.minY - visible.height)
        let bottom = min(bounds.maxY, visible.maxY + visible.height)
        let page = NSRect(x: 0, y: top, width: width > 0 ? width : bounds.width, height: max(0, bottom - top))
        // Where the rows made last laid theirs out, this layout's (`ReceiptPlacement`).
        table.enumerateAvailableRowViews { view, _ in
            if let view = view as? ConversationRowView { takeReceipts(of: view) }
        }
        receiptsPage = page
        receiptsHost.frame = page
        var placed: [PlacedReceipt] = []
        let rows = table.rows(in: page)
        if rows.length > 0 {
            for index in rows.location..<min(items.count, rows.location + rows.length) {
                let item = items[index]
                guard let frame = receiptFrames[item.id], let message = item.receiptMessage else { continue }
                let rowTop = table.rect(ofRow: index).minY
                placed.append(PlacedReceipt(id: item.id, message: message,
                                            frame: frame.offsetBy(dx: 0, dy: rowTop - page.minY)))
            }
        }
        if Self.traces {
            let read = placed.filter { !$0.message.readers.isEmpty }.map {
                "\($0.id)=\($0.message.readers.map(\.name))@\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))x\(Int($0.frame.height))"
            }
            trace("receipts \(placed.count) placed, read: \(read.suffix(3))")
        }
        let hitFrames = placed.map(\.frame)
        if receiptsHost.hitFrames != hitFrames { receiptsHost.hitFrames = hitFrames }
        if receiptsLayout.placed != placed { receiptsLayout.placed = placed }
        receiptsHost.layer?.zPosition = CGFloat(items.count + 1)
    }

    // MARK: Reporting

    private var end: ConversationEnd {
        let visible = visibleRect
        let height = contentHeight
        if visible.maxY >= height - 0.5 { return .atEnd }
        return visible.maxY + 24 >= height ? .nearEnd : .away
    }

    private var newLine: NewLinePlace {
        let visible = visibleRect
        // Not laid out yet, nothing is anywhere.
        guard let index = indexes[NewLine.id], visible.height > 0 else { return .notDrawn }
        let rect = table.rect(ofRow: index)
        if rect.midY < visible.minY { return .above }
        return rect.midY > visible.maxY ? .below : .inView
    }

    @objc private func scrolled() {
        refreshReceipts(force: false)
        reportSoon()
    }

    /// Once this pass's changes are done: SwiftUI's state isn't changed while it updates the view.
    private func reportSoon() {
        onPointerOrRowsMoved?()
        guard !reportPending else { return }
        reportPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            reportPending = false
            let current = self.end
            if current != reportedEnd {
                reportedEnd = current
                onEndChange?(current)
            }
            let newLine = self.newLine
            if newLine != reportedNewLine {
                reportedNewLine = newLine
                onNewLineChange?(newLine)
            }
            var edge = (false, false)
            if let index = indexes[ConversationItem.historyEdge.id] {
                let rect = table.rect(ofRow: index)
                let visible = visibleRect
                edge = (visible.insetBy(dx: 0, dy: -24).intersects(rect), visible.intersects(rect))
            }
            // Only while it's there: gone while a page loads, it's as it last was.
            if indexes[ConversationItem.historyEdge.id] != nil, reportedEdge.map({ $0 != edge }) ?? true {
                reportedEdge = edge
                onHistoryEdgeChange?(edge.0, edge.1)
            }
        }
    }
}

/// One cell's SwiftUI view: the item's own view at its ideal height for the width given, at the
/// top of the cell, under room for a hover bar from the row below; telling the table its height.
struct ConversationCell: View {
    /// The cell's own coordinates, from its row's top.
    static let space = "conversation-cell"

    let cell: CellContent
    let laidOut: LaidOutSize
    /// Its row's (`ConversationRowView.receiptPlacement`).
    let receiptPlacement: ReceiptPlacement
    let picturePlaces: PicturePlaces
    let reportHeight: (String, CGFloat) -> Void

    var body: some View { WithPerceptionTracking {
        // Read here, inside macOS 13's tracking, so the cell is drawn again as they change.
        let id = cell.id
        let view = cell.view
        HostedEnvironment(environment: cell.environment) {
            // In a stack, so that a row drawing nothing (an event that isn't shown) still tells
            // its height, which is none: the table makes it a single point. Made anew for each
            // item, so nothing of one item's view (a picker it had open) carries over to the next.
            VStack(spacing: 0) { view }
                .environment(\.receiptPlacement, receiptPlacement)
                .environment(\.picturePlaces, picturePlaces)
                .id(id)
                .fixedSize(horizontal: false, vertical: true)
                .modifier(MeasuredWhole())
                .coordinateSpace(name: Self.space)
                // With the item's ID: a cell reused for another item of the same height tells it all
                // the same. And with its width: a row the same height at a new width (a line that
                // doesn't re-wrap) tells it again, as the table forgets every height when the width
                // changes and would otherwise keep its guess.
                .compatOnGeometryChange(for: Measured.self, of: { [laidOut] proxy in
                    let measured = Measured(id: id, width: proxy.size.width, height: ceil(proxy.size.height))
                    laidOut.measured = measured
                    return measured
                }) {
                    reportHeight($0.id, $0.height)
                }
                // The cell's size, whatever the row's, and the row at its top leading corner, as in
                // a scroll view's stack: a row wider than the table (a picture as wide as the IRC
                // layout's room for it, which is 8 points too generous) runs off the right edge,
                // into the receipts' gutter. Without the minimums the frame grows to the row, and
                // the hosting view centers it, a few points left of the rest.
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
                .padding(.top, ConversationTableController.overhang)
        }
    } }
}

/// macOS 12: a stack around what's made anew for each item, for its size to be taken of the
/// stack. Made anew with its item, what takes the size (`compatOnGeometryChange`) was there twice
/// for a moment, as a row was used again: the item before's told its size after the item's own,
/// as the item's, and it was that of nothing at all. Rows were then drawn over one another.
private struct MeasuredWhole: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content
        } else {
            ZStack(alignment: .topLeading) { content }
        }
    }
}

/// What a cell of the table shows: its view is made once and watches this, as a view given anew
/// in place of the old has its changes drawn without animating.
@MainActor @Perceptible
final class CellContent {
    var id = ""
    var view = AnyView(EmptyView())
    var environment = EnvironmentValues()
}

/// The conversation's environment, for a view hosted in the table, which doesn't inherit it: the
/// values Huddle's own views go by (the account, the layout, media, link checks), each by name.
/// Not the whole environment: that carries SwiftUI's own record of the view it came from, and a
/// cell given it stopped redrawing as what it showed changed. Light or dark, and whether the window
/// is in front, are the cell's own window's, as they should be.
struct HostedEnvironment<Content: View>: View {
    let environment: EnvironmentValues
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .environment(\.accountSession, environment.accountSession)
            .environment(\.isShown, environment.isShown)
            .environment(\.timelineWidth, environment.timelineWidth)
            .environment(\.nameColorRoom, environment.nameColorRoom)
            .environment(\.codeBlockPreferences, environment.codeBlockPreferences)
            .environment(\.forcedMessageLayout, environment.forcedMessageLayout)
            .environment(\.bubblesOnContentBackground, environment.bubblesOnContentBackground)
            .environment(\.openURL, environment.openURL)
            .environment(\.locale, environment.locale)
            .environment(\.timeZone, environment.timeZone)
            .environment(\.calendar, environment.calendar)
    }
}

/// The read receipts in the stretch of the table its receipts layer covers, and where each goes.
@MainActor @Perceptible
final class ReceiptsLayout {
    var placed: [ConversationTableController.PlacedReceipt] = []
}

/// Where a row's view in the conversation's table last laid its read receipts out (hidden), for
/// the table's receipts layer to draw them there: one for each row view
/// (`ConversationRowView.receiptPlacement`). Noted as SwiftUI works it out in each layout, the
/// last of which holds, rather than told by the receipts' geometry callback: switching layouts,
/// that came after the last layout's with an earlier one's (from a pass at the row's old height),
/// and nothing came after. Written in layout and read after it, both on the main thread.
final class ReceiptPlacement: @unchecked Sendable {
    /// The layout the row was last drawn in: what's laid out in another is of a view on its way
    /// out, or an earlier pass, and isn't noted. Set as the row is drawn; not watched, so setting
    /// it draws nothing again.
    var layout: MessageLayout?
    /// The item the row shows now. The one it showed before can be laid out once more after it,
    /// on its way out, and isn't noted either: it would leave the row's own receipts nowhere.
    var item: String?
    /// The message whose receipts are the row's, of those on it (or its first picture): set as they're
    /// drawn, as the layout is. As yours joins another's row, in the IRC layout, the other's are laid
    /// out once more on their way out, with nobody's among them.
    var message: String?
    /// The item and where, in the row's own coordinates (`ConversationCell.space`).
    fileprivate(set) var laidOut: (id: String, frame: CGRect)?
    /// Told soon after they move, once the layout is done.
    fileprivate var changed: @MainActor () -> Void = {}
    private var isPending = false

    func note(_ id: String, _ frame: CGRect, of message: String, in layout: MessageLayout) {
        guard layout == self.layout, message == self.message, id == item,
              laidOut?.id != id || laidOut?.frame != frame else { return }
        laidOut = (id, frame)
        guard !isPending else { return }
        isPending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.isPending = false
                self.changed()
            }
        }
    }
}

extension EnvironmentValues {
    /// Set in the conversation's table: rows lay their receipts out hidden and say where.
    @Entry var receiptPlacement: ReceiptPlacement? = nil
}

/// The layer of read receipts over the table: clicks go through it, but for those on a receipt.
final class ReceiptsHostView: NSHostingView<AnyView> {
    var hitFrames: [CGRect] = []

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard hitFrames.contains(where: { $0.insetBy(dx: -2, dy: -2).contains(local) }) else { return nil }
        return super.hitTest(point)
    }
}

/// The size a cell's row was last laid out at, kept as SwiftUI works it out, for the table to
/// read straight after laying the row out (`measureRowsMade`): the row's own report of it
/// (`onGeometryChange`'s action) waits until SwiftUI's update is over, and the table is updated
/// inside SwiftUI's update of the conversation. Written in layout and read after it, both on
/// the main thread.
final class LaidOutSize: @unchecked Sendable {
    fileprivate var measured: Measured?
}

fileprivate struct Measured: Equatable {
    let id: String
    let width: CGFloat
    let height: CGFloat
}

/// A row of the table. Its item's SwiftUI view (`host`) isn't inside it but over it, on the
/// table's overlay (`ConversationOverlayView`), covering the row and the strip above it where the
/// hover bar rides: a view inside the row would follow the pointer only within the row, and the
/// bar, over the row above, would never hear the pointer reach it. The message above would take
/// the pointer, its own bar coming up in its place, and the bar moving off as the pointer went to it.
final class ConversationRowView: NSTableRowView {
    static let reuseID = NSUserInterfaceItemIdentifier("conversation-row")
    let host = ConversationHostView(rootView: AnyView(EmptyView()))
    weak var controller: ConversationTableController? {
        didSet { host.controller = controller }
    }
    var itemID: String?
    /// What the hosted view shows (`CellContent`), once it has been given its view.
    var cell: CellContent?
    /// The size its hosted view last laid its row out at.
    let laidOut = LaidOutSize()
    /// Where its hosted view's row laid its read receipts out, for the table to take as this view's.
    let receiptPlacement = ReceiptPlacement()
    /// Where the pictures of a burst are in it.
    let picturePlaces = PicturePlaces()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        if #available(macOS 13.0, *) { host.sizingOptions = [] }
        host.row = self
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // The hosted view comes and goes with the row, on the overlay over it.
    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        controller?.rowsInHand += 1
        defer { controller?.rowsInHand -= 1 }
        if superview != nil, let overlay = controller?.overlay {
            if host.superview !== overlay { overlay.addSubview(host) }
            placeHost()
        } else {
            host.removeFromSuperview()
            // Drop the hosted view's content when the row leaves the table for the reuse pool so
            // media players, GIF timers and tasks inside it tear down immediately.
            itemID = nil
            cell?.id = ""
            cell?.view = AnyView(EmptyView())
        }
    }

    override var frame: NSRect {
        didSet { placeHost() }
    }

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        placeHost()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        placeHost()
    }

    override var isHidden: Bool {
        didSet { host.isHidden = isHidden }
    }

    /// Over the row, and the strip above it where its hover bar rides; as wide as the rows are
    /// laid out for (`ConversationTableController.width`), whatever the row's own width. The
    /// table stretches its rows to the scroll view, which a panel sliding in or out narrows or
    /// widens a little at a time, after the conversation has taken its new width all at once:
    /// following it, every row in view would be laid out again at each step of the slide, and
    /// lines centred in it (dates, someone changing their name) would drift along with the panel.
    fileprivate func placeHost() {
        let overhang = ConversationTableController.overhang
        let width = controller.map { $0.width > 0 ? $0.width : frame.width } ?? frame.width
        let place = NSRect(x: frame.minX, y: frame.minY - overhang, width: width, height: frame.height + overhang)
        if host.frame != place { host.frame = place }
    }

    /// Its layer's place in the stack, the hosted view's with it.
    func order(_ position: CGFloat) {
        layer?.zPosition = position
        host.layer?.zPosition = position
    }

    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}

    /// Clicks are for the hosted view, over it.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// A row's SwiftUI view, on the overlay over its row and the strip above it (`ConversationRowView`).
/// It takes clicks on its own row, but for where the hover bar of a row below reaches up over it;
/// and over the rows above, only on its own hover bar.
final class ConversationHostView: NSHostingView<AnyView> {
    weak var row: ConversationRowView?
    weak var controller: ConversationTableController?

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local), let row, let controller, controller.takesClick(row, at: local) else { return nil }
        return super.hitTest(point)
    }

    /// Its row's cell, which holds it for Accessibility (`ConversationAccessibilityCell`).
    weak var accessibilityCell: ConversationAccessibilityCell?

    // A group in its row's cell, of what its item shows (whose elements name it their parent).
    // The cell's element, that is, which the table makes for the cell's view.
    override func accessibilityParent() -> Any? {
        guard let holder = accessibilityCell ?? row else { return super.accessibilityParent() }
        return NSAccessibility.unignoredAncestor(of: holder)
    }

    /// Its row's, without the strip above it where its hover bar rides.
    override func accessibilityFrame() -> NSRect {
        var frame = super.accessibilityFrame()
        frame.size.height = max(0, frame.height - ConversationTableController.overhang)
        return frame
    }
}

/// A row's cell in the table, there for Accessibility alone: the table makes its rows' and
/// cells' elements from its cell views, and this one holds its item's view (`ConversationHostView`,
/// which is over the row, not in it). It draws nothing and takes no clicks: they go to the item's view.
final class ConversationAccessibilityCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("conversation-cell")
    weak var host: ConversationHostView?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseID
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityChildren() -> [Any]? { host.map { [$0] } }
}

/// Over the table, scrolling with it: the rows' views (`ConversationRowView.host`) and the read
/// receipts' layer. Beside the table rather than on it, as AppKit takes any view in a table for
/// part of a row: one outside every row (as these are, reaching up over the row above) it
/// couldn't name to Accessibility, and nothing they showed reached VoiceOver and the rest.
/// As large as the table, and as it, flipped.
final class ConversationOverlayView: NSView {
    override var isFlipped: Bool { true }
    /// The read receipts' layer, on it.
    weak var receipts: ReceiptsHostView?

    /// Clicks go to the views on it: a receipt first, drawn over the rows' views, which are on
    /// it after the receipts' layer. Where none takes them, through it to the table.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let receipts, !receipts.isHidden, let hit = receipts.hitTest(convert(point, from: superview)) { return hit }
        let hit = super.hitTest(point)
        return hit === self ? nil : hit
    }
}

/// The conversation's scroll view, which tells each time the pointer moves over it, comes onto it
/// or leaves it. It doesn't move as its rows do, so it hears the pointer leave.
final class ConversationScrollView: NSScrollView {
    var pointerMoved: () -> Void = {} {
        didSet { listener.pointerMoved = pointerMoved }
    }
    /// Apart from the scroll view, whose own tracking (of its scrollers) comes to it by the same names.
    private let listener = Listener()
    private var pointerArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard pointerArea == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                  owner: listener, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
    }

    private final class Listener: NSResponder {
        var pointerMoved: () -> Void = {}
        override func mouseMoved(with event: NSEvent) { pointerMoved() }
        override func mouseEntered(with event: NSEvent) { pointerMoved() }
        override func mouseExited(with event: NSEvent) { pointerMoved() }
    }
}

/// Keeps a conversation shorter than the view at its foot, where the newest message sits.
final class ConversationClipView: NSClipView {
    var alignsToBottom = true
    var contentHeight: () -> CGFloat = { 0 }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        let insets = enclosingScrollView?.contentInsets ?? contentInsets
        let height = contentHeight()
        let visible = rect.height - insets.top - insets.bottom
        if alignsToBottom, height < visible {
            rect.origin.y = height + insets.bottom - rect.height
        } else {
            // Not past the end of the rows: a short table is stretched to fill the view.
            rect.origin.y = min(rect.origin.y, max(-insets.top, height + insets.bottom - rect.height))
        }
        return rect
    }
}

/// Makes the rows a view's height above and below what shows, as well as those in view: each
/// lays itself out and tells its height before it scrolls into sight.
final class ConversationTableView: NSTableView {
    /// HUDDLE_DEV_WHEEL hands its scroll events straight to the scroll view, which responsive
    /// scrolling (taking them from the window's stream of events) doesn't heed: off, then, as
    /// SwiftUI's scroll view has it.
    override class var isCompatibleWithResponsiveScrolling: Bool { !devWheel }
    private static let devWheel = AppEnvironment.isDev && ProcessInfo.processInfo.environment["HUDDLE_DEV_WHEEL"] != nil

    override func prepareContent(in rect: NSRect) {
        let reach = max(visibleRect.height, 400)
        super.prepareContent(in: rect.insetBy(dx: 0, dy: -reach).intersection(bounds))
    }

    /// Its overlay, kept where it is and as large (`ConversationOverlayView`).
    weak var overlay: NSView?

    override func setFrameOrigin(_ newOrigin: NSPoint) {
        super.setFrameOrigin(newOrigin)
        overlay?.setFrameOrigin(newOrigin)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        overlay?.setFrameSize(newSize)
    }
}

/// Holds a conversation's table, made only when first asked for: SwiftUI makes a view's state
/// anew each time the view is made, and keeps only the first.
///
/// The table is let go once it's no longer shown (`ConversationTableHost`). What draws its rows,
/// and what it tells of its changes, hold the conversation's view, whose state holds this: with
/// the table still here, none of them would ever go, and each room opened stayed in memory whole.
@MainActor
final class ConversationTableBox {
    private var held: ConversationTableController?
    /// How many views show it: two for a moment, should one be made anew before the old one goes.
    private var hosts = 0

    var controller: ConversationTableController {
        if let held { return held }
        let made = ConversationTableController()
        held = made
        return made
    }

    func shown(_ controller: ConversationTableController) {
        hosts += 1
        held = controller
    }

    /// A turn later: the conversation, going too, still asks it where it was being read.
    func takenDown() {
        hosts -= 1
        DispatchQueue.main.async { [self] in
            if hosts == 0 { held = nil }
        }
    }
}
