import AppKit
import Perception
import SwiftUI

/// The toolbar's items above the sidebar: the accounts, their reminders, New Message.
///
/// While the sidebar is hidden, the toolbar still gives what's above it no more room than its
/// minimum width, however wide the window, and puts the rest in its » menu, where New Message
/// stayed even with the sidebar shown again. So they're the conversation's then (`MainView`),
/// before the room's picture and name, which is where they stand anyway: the one becomes the
/// other unseen, once the sidebar has gone.
@available(macOS 13.0, *)
struct SidebarToolbar: ToolbarContent {
    let account: AccountSession
    let sidebar: SidebarWidth
    /// Among the conversation's items, the sidebar being hidden.
    var isInDetail = false

    var body: some ToolbarContent {
        ToolbarItem(placement: isInDetail ? .navigation : .automatic) {
            AccountBar(sidebar: sidebar)
        }
        if !account.reminders.isEmpty {
            ToolbarItem(placement: isInDetail ? .navigation : .primaryAction) {
                RemindersButton(account: account)
            }
        }
        ToolbarItem(placement: isInDetail ? .navigation : .primaryAction) {
            NewMessageButton(account: account)
        }
    }
}

/// The toolbar's items above the sidebar, on it (`SidebarToolbar`). On macOS 12 a toolbar's items
/// can't come and go: there they're always the sidebar's, one with nothing in it taking no room.
struct SidebarItems: ViewModifier {
    let account: AccountSession
    let sidebar: SidebarWidth
    let state: SidebarState

    func body(content: Content) -> some View { WithPerceptionTracking {
        if #available(macOS 13.0, *) {
            content.toolbar {
                if state != .hidden { SidebarToolbar(account: account, sidebar: sidebar) }
            }
        } else {
            content.toolbar {
                ToolbarItem(placement: .automatic) {
                    AccountBar(sidebar: sidebar)
                }
                ToolbarItem(placement: .primaryAction) {
                    if !account.reminders.isEmpty { RemindersButton(account: account) }
                }
                ToolbarItem(placement: .primaryAction) {
                    NewMessageButton(account: account)
                }
            }
        }
    } }
}

/// The toolbar's items above the conversation: the open room's picture and buttons, one set,
/// following the room; and the sidebar's, while it's hidden.
struct ConversationItems: ViewModifier {
    let account: AccountSession
    let sidebar: SidebarWidth
    let sidebarState: SidebarState

    /// The room open, or invited to.
    private var shownRoomID: String? { account.browsingSpaceID == nil ? account.selectedRoomID : nil }

    func body(content: Content) -> some View { WithPerceptionTracking {
        if #available(macOS 13.0, *) {
            content.toolbar {
                if sidebarState == .hidden {
                    SidebarToolbar(account: account, sidebar: sidebar, isInDetail: true)
                }
                if let shownRoomID {
                    RoomTitlePicture(account: account, roomID: shownRoomID, isSidebarHidden: sidebarState != .shown)
                }
                RoomToolbar(account: account, roomID: account.roomShowingConversation)
            }
        } else {
            content.toolbar {
                // A split view on macOS 13 brings its own.
                ToolbarItem(placement: .navigation) {
                    Button {
                        NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                    } label: {
                        Label("Hide or Show the Sidebar", systemImage: "sidebar.leading")
                    }
                    .help("Hide or show the sidebar (⌃⌘S)")
                }
                ToolbarItem(placement: .navigation) {
                    if let shownRoomID {
                        RoomTitleAvatar(account: account, roomID: shownRoomID, isSidebarHidden: false)
                    }
                }
                RoomToolbar(account: account, roomID: account.roomShowingConversation)
            }
        }
    } }
}

private struct NewMessageButton: View {
    let account: AccountSession

    var body: some View { WithPerceptionTracking {
        Button {
            account.sheet = .newMessage
        } label: {
            Label("New Message", systemImage: "square.and.pencil")
        }
        .help("New message (⌘N)")
    } }
}

/// Where the sidebar is, for the toolbar.
enum SidebarState {
    case shown
    /// Sliding out of sight, its toolbar items still its own.
    case hiding
    case hidden
}

extension View {
    /// Keeps to where the sidebar is, whatever shows or hides it: its button, the View menu,
    /// dragging its edge, or having been hidden as Huddle was last quit.
    func sidebarState(_ state: Binding<SidebarState>) -> some View {
        background(SidebarObserver(state: state))
    }
}

private struct SidebarObserver: NSViewRepresentable {
    let state: Binding<SidebarState>

    func makeNSView(context: Context) -> ObserverView { ObserverView(state: state) }
    func updateNSView(_ view: ObserverView, context: Context) { view.observeSidebar() }

    final class ObserverView: NSView {
        private let state: Binding<SidebarState>
        private weak var item: NSSplitViewItem?
        private var observation: NSKeyValueObservation?
        private var settling: DispatchWorkItem?

        /// A little longer than the sidebar slides.
        private static let slide: TimeInterval = 0.4

        init(state: Binding<SidebarState>) {
            self.state = state
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeSidebar()
        }

        // SwiftUI can rebuild the split view's items, so look again whenever the window lays out.
        override func layout() {
            super.layout()
            observeSidebar()
        }

        func observeSidebar() {
            guard let found = split?.splitViewItems.first, found !== item else { return }
            item = found
            observation = found.observe(\.isCollapsed, options: .prior) { [weak self] item, change in
                if change.isPrior { self?.hold(item) } else { self?.slides(item) }
            }
            // Not from within SwiftUI's own update of this view.
            DispatchQueue.main.async { [weak self] in
                guard let self, let item = self.item, self.settling == nil else { return }
                self.set(item.isCollapsed ? .hidden : .shown)
            }
        }

        /// About to go or come. The toolbar goes by its minimum width all the while, so that's as
        /// wide as it is until it's there, and nothing above it goes meanwhile. Any later than
        /// this, the toolbar has gone by the old one.
        private func hold(_ item: NSSplitViewItem) {
            settling?.cancel()
            // On macOS 12 what's above it stays its own (`SidebarItems`).
            guard #available(macOS 13.0, *) else { return }
            let width = item.viewController.view.frame.width
            if width > SidebarWidth.narrowest, fits(width) { item.minimumThickness = width }
        }

        private func slides(_ item: NSSplitViewItem) {
            hold(item)
            set(item.isCollapsed ? .hiding : .shown)
            let settling = DispatchWorkItem { [weak self, weak item] in
                guard let self, let item else { return }
                self.settling = nil
                if #available(macOS 13.0, *) { item.minimumThickness = SidebarWidth.narrowest }
                if item.isCollapsed { self.set(.hidden) }
            }
            self.settling = settling
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.slide, execute: settling)
        }

        private func set(_ new: SidebarState) {
            if state.wrappedValue != new { state.wrappedValue = new }
        }

        /// In a window made narrow while it was hidden, it comes back narrower.
        private func fits(_ width: CGFloat) -> Bool {
            guard let window, let detail = split?.splitViewItems.last else { return false }
            return width + max(detail.minimumThickness, 0) <= window.frame.width
        }

        private var split: NSSplitViewController? {
            window?.contentView.flatMap(NSSplitViewController.first(in:))
        }
    }
}

extension NSSplitViewController {
    /// The one in a window's content: `NavigationSplitView`'s.
    static func first(in view: NSView) -> NSSplitViewController? {
        if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController {
            return controller
        }
        for subview in view.subviews {
            if let found = first(in: subview) { return found }
        }
        return nil
    }
}
