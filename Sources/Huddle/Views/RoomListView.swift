import MatrixRustSDK
import SwiftUI
import Perception

struct RoomListView: View {
    @Perception.Bindable var account: AccountSession
    /// Naming a new section, and the room to put in it, if it was made for one.
    @State private var newSection: NewSection?
    @State private var sectionName = ""
    @State private var renaming: RoomSection?
    @State private var deleting: RoomSection?
    @State private var failure: Failure?
    @AppSetting(RoomListStyle.key) private var rowStyle = RoomListStyle.standard
    @AppSetting(RoomListFilter.key) private var filter = RoomListFilter.all
    @AppSetting(RoomListSort.key) private var sort = RoomListSort.activity

    private struct NewSection {
        var roomID: String?
    }

    private struct Failure {
        let title: String
        let message: String
    }

    var body: some View { WithPerceptionTracking {
        dialogs(on: list)
            // The Mac's choices, for the account shown.
            .onAppear {
                account.roomFilter = filter
                account.roomOrder = sort
            }
            .onChanged(of: filter) { account.roomFilter = filter }
            .onChanged(of: sort) { account.roomOrder = sort }
    } }

    /// The list of each space shown lately, the one showing over the others, which stay drawn
    /// out of sight (`AccountSession.keptSpaceKeys`): going back to a space shows its list at
    /// once, as it was, rather than SwiftUI working out the change from one to the other.
    private var list: some View {
        ZStack {
            ForEach(account.keptSpaceKeys, id: \.self) { key in WithPerceptionTracking {
                SpaceRoomList(account: account, spaceKey: key, list: account.keptList(key),
                              filter: $filter, sort: $sort, actions: actions, rowStyle: rowStyle)
                    .equatable()
                    .keptDrawn(shown: key == account.shownSpaceKey, tellsContent: false)
            } }
        }
        // Its search field is the window's, for the account shown (`MainView`), except on macOS 12.
        .overlay { RoomListEmptyState(account: account, filter: $filter) }
        .modifier(ListInset(edge: .top) {
            if let space = account.selectedSpaceID {
                SpaceListHeader(account: account, spaceID: space)
            }
            if #available(macOS 13, *) {} else {
                SidebarSearchField(text: account.searchText, prompt: "Search rooms") { account.searchText = $0 }
                    .frame(height: 28)
                    .padding(.horizontal, 8)
            }
        })
        .modifier(ListInset(edge: .bottom) {
            VStack(spacing: 0) {
                let verification = account.verificationFlow
                if verification.step == .incoming, !verification.isShown, let request = verification.requestSummary {
                    // A request that came in while something else was open.
                    Banner(icon: "checkmark.shield", text: request, action: "Review") { account.sheet = .verify }
                } else if account.verification == .unverified {
                    Banner(icon: Symbols.unverified,
                           text: "This Mac isn’t verified",
                           action: "Verify") { account.sheet = .verify }
                } else if account.suggestsRecoveryKey, !account.recoveryNudgeDismissed {
                    Banner(icon: Symbols.recoveryKey,
                           text: "No recovery key yet",
                           action: "Set Up",
                           dismiss: { account.recoveryNudgeDismissed = true }) { account.sheet = .recoveryKey }
                }
                if let status {
                    Banner(icon: "exclamationmark.triangle", text: status, action: nil) {}
                }
                // Calls going on, whichever account's and wherever you are.
                ForEach(CallCenter.shared.calls, id: \.identity) { call in WithPerceptionTracking {
                    CallStrip(call: call)
                } }
            }
        })
        .onChanged(of: account.asksForNewSection) { _, asks in
            guard asks else { return }
            account.asksForNewSection = false
            actions.newSection(nil)
        }
    }

    /// Naming, renaming and deleting sections, and what went wrong changing anything.
    private func dialogs(on content: some View) -> some View {
        content
            .textPrompt("New Section", isPresented: Binding(get: { newSection != nil }, set: { if !$0 { newSection = nil } }),
                        text: $sectionName, placeholder: "Name",
                        message: newSection?.roomID == nil ? "Name the section. Put rooms in it from their Move To menu, or drag them there."
                            : "Name the section. The room goes in it.",
                        action: "Create", needsText: true) { createSection() }
            .textPrompt("Rename Section", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                        text: $sectionName, placeholder: "Name", action: "Rename", needsText: true) {
                guard let section = renaming else { return }
                let name = sectionName
                run { try await account.renameSection(section.id, to: name) }
            }
            .confirmationDialog("Delete the “\(deleting?.title ?? "")” section?",
                                isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                presenting: deleting) { section in WithPerceptionTracking {
                Button("Delete Section", role: .destructive) { run { try await account.deleteSection(section.id) } }
            } } message: { _ in
                Text("Its rooms go back to People and Rooms.")
            }
            .alert(failure?.title ?? "", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } }),
                   presenting: failure) { _ in WithPerceptionTracking {
                Button("OK") {}
            } } message: { failure in
                Text(failure.message)
            }
    }

    /// What the sections and their rooms ask the list to do.
    private var actions: RoomListSection.Actions {
        .init(move: { roomID, place in run { try await account.move(roomID, to: place) } },
              newSection: { roomID in
                  sectionName = ""
                  newSection = NewSection(roomID: roomID)
              },
              rename: { section in
                  sectionName = section.title
                  renaming = section
              },
              moveSection: { section, offset in
                  guard let orderTag = section.orderTag else { return }
                  run { try await account.moveSection(orderTag, by: offset) }
              },
              delete: { deleting = $0 },
              setNotifications: { roomID, mode in
                  run(failing: "Couldn’t Change Notifications") { try await account.setNotificationMode(mode, for: roomID) }
              })
    }

    private func createSection() {
        let name = sectionName.trimmingCharacters(in: .whitespacesAndNewlines)
        let roomID = newSection?.roomID
        guard !name.isEmpty else { return }
        run {
            let id = try await account.createSection(named: name)
            if let roomID { try await account.move(roomID, to: .custom(id)) }
        }
    }

    private func run(failing title: String = "Couldn’t Change the Sections", _ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { failure = Failure(title: title, message: error.actionMessage) }
        }
    }

    private var status: String? {
        if account.needsReauth { return "Session expired. Sign out and back in." }
        if let error = account.startError { return error }
        switch account.syncState {
        case .offline: return "Offline. Reconnecting…"
        case .error, .terminated: return "Connection lost. Reconnecting…"
        default: return nil
        }
    }
}

/// One section of the room list: a header that folds it away (with a badge for what needs
/// attention while folded) and its rooms. Rooms can be dragged onto a section, or onto the
/// rooms in it, to put them there.
private struct RoomListSection: View {
    struct Actions {
        let move: (String, SectionPlace) -> Void
        /// For a room (to put in it) or none.
        let newSection: (String?) -> Void
        let rename: (RoomSection) -> Void
        let moveSection: (RoomSection, Int) -> Void
        let delete: (RoomSection) -> Void
        /// A room's own notification setting, or nil for the default.
        let setNotifications: (String, RoomNotificationMode?) -> Void
    }

    let account: AccountSession
    let section: RoomSection
    let actions: Actions

    /// Where a room dropped here goes; nil for invitations and Elsewhere, and for a room whose
    /// usual section this isn't (a direct chat dropped on Rooms).
    private func place(for room: RoomSummary) -> SectionPlace? {
        switch section.kind {
        case .invites, .elsewhere, .all: nil
        case .favourites: .favourites
        case .custom: .custom(section.id)
        case .lowPriority: .lowPriority
        case .people: room.isDirect ? .usual : nil
        // Chats, without a People section, holds direct chats too.
        case .rooms: room.isDirect && account.showsPeopleSection ? nil : .usual
        }
    }

    private var isExpanded: Binding<Bool> {
        Binding(get: { !account.searchText.isEmpty || !account.collapsedSections.contains(section.id) },
                set: { expanded in
                    // Its rooms slide in and out, as a Finder sidebar's do.
                    withAnimation(.snappy(duration: 0.25)) {
                        if expanded { account.collapsedSections.remove(section.id) } else { account.collapsedSections.insert(section.id) }
                    }
                })
    }

    var body: some View { WithPerceptionTracking {
        if section.kind == .all {
            // Every room, without a heading to fold it by (Element's "Show sections" off).
            ForEach(section.rooms) { room in WithPerceptionTracking {
                RoomListRow(account: account, room: room, actions: actions)
            } }
        } else {
            sectioned
        }
    } }

    private var sectioned: some View {
        FoldingSection(isExpanded: isExpanded) {
            if #available(macOS 13.0, *) {
                ForEach(section.rooms) { room in WithPerceptionTracking {
                    RoomListRow(account: account, room: room, actions: actions)
                } }
                .dropDestination(for: String.self) { roomIDs, _ in _ = drop(roomIDs) }
            } else {
                ForEach(section.rooms) { room in WithPerceptionTracking {
                    RoomListRow(account: account, room: room, actions: actions)
                } }
                .onInsert(of: [.plainText]) { _, dragged in RoomDropDestination.rooms(from: dragged) { _ = drop($0) } }
            }
            if section.rooms.isEmpty {
                let emptyHint = Text("Drag rooms here, or use a room’s Move To menu.")
                    .font(.callout)
                    .foregroundStyle(.tertiary)
                    .padding(.vertical, 6)
                if #available(macOS 13.0, *) {
                    emptyHint.dropDestination(for: String.self) { roomIDs, _ in drop(roomIDs) }
                } else {
                    emptyHint.modifier(RoomDropDestination(drop: drop))
                }
            }
        } header: {
            header
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text(section.title)
            Spacer(minLength: 4)
            if !isExpanded.wrappedValue {
                // Lined up with the rooms' badges, clear of the show/hide button on hover.
                Group {
                    let attention = section.attention
                    if attention.count > 0 {
                        Text("\(min(attention.count, 99))")
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .frame(minWidth: 16, minHeight: 15)
                            .background(attention.urgent ? Color.red : Color.accentColor, in: Capsule())
                            .accessibilityLabel("\(attention.count) with notifications")
                    } else if attention.hasUnread {
                        Circle()
                            .fill(attention.markedUnread ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                            .frame(width: 7, height: 7)
                            .accessibilityLabel("Unread")
                    }
                }
                .frame(minWidth: 20)
                .padding(.trailing, 14)
            }
        }
        .contentShape(Rectangle())
        .background(SectionHeaderKeeper())
        .modifier(RoomDropDestination(drop: drop))
        .contextMenu { WithPerceptionTracking { headerMenu } }
        .accessibilityElement(children: .combine)
        .modifier(VoiceOverOnlyActions { headerActions })
    }

    /// The heading's menu, for VoiceOver: what of it can be done now.
    private var headerActions: [VoiceOverAction] {
        var offered: [VoiceOverAction] = []
        if let orderTag = section.orderTag {
            if section.kind == .custom { offered.append(VoiceOverAction("Rename") { actions.rename(section) }) }
            if account.canMoveSection(orderTag, by: -1) {
                offered.append(VoiceOverAction("Move Up") { actions.moveSection(section, -1) })
            }
            if account.canMoveSection(orderTag, by: 1) {
                offered.append(VoiceOverAction("Move Down") { actions.moveSection(section, 1) })
            }
        }
        if section.kind != .invites && section.kind != .elsewhere {
            if section.rooms.contains(where: AccountSession.isUnread) {
                offered.append(VoiceOverAction("Mark All as Read") { account.markAllRead(in: section) })
            }
            offered.append(VoiceOverAction("New Section") { actions.newSection(nil) })
        }
        if section.kind == .custom { offered.append(VoiceOverAction("Delete Section") { actions.delete(section) }) }
        return offered
    }

    @ViewBuilder private var headerMenu: some View {
        if let orderTag = section.orderTag {
            if section.kind == .custom {
                Button("Rename…") { actions.rename(section) }
            }
            Button("Move Up") { actions.moveSection(section, -1) }
                .disabled(!account.canMoveSection(orderTag, by: -1))
            Button("Move Down") { actions.moveSection(section, 1) }
                .disabled(!account.canMoveSection(orderTag, by: 1))
            Divider()
        }
        if section.kind != .invites && section.kind != .elsewhere {
            Button("Mark All as Read") { account.markAllRead(in: section) }
                .disabled(!section.rooms.contains(where: AccountSession.isUnread))
            Divider()
            Button("New Section…") { actions.newSection(nil) }
        }
        if section.kind == .custom {
            Button("Delete Section…", role: .destructive) { actions.delete(section) }
        }
    }

    /// Puts dropped rooms in this section. Only rooms of this account count.
    private func drop(_ roomIDs: [String]) -> Bool {
        var moved = false
        for roomID in roomIDs {
            guard let room = account.allRooms.first(where: { $0.id == roomID }), !room.isInvite,
                  let place = place(for: room), account.place(of: room) != place else { continue }
            actions.move(roomID, place)
            moved = true
        }
        return moved
    }
}

/// Keeps each section header the sidebar shows alive a while after its section goes.
///
/// AppKit's sidebar remembers which section header the pointer is on, for its Show/Hide button,
/// without holding on to it. SwiftUI lets a section's header go as soon as the section leaves the
/// list, so a section that goes while the pointer rests on its header (the last invitation
/// answered, a search narrowing the list, a space switched to) leaves the sidebar remembering
/// something that no longer exists, and the app crashes the next time the sidebar looks at it.
/// Kept alive, the header is simply no longer in the list when the sidebar next looks, and it
/// forgets it. Only headers that have been on screen can be under the pointer, so those are the
/// ones kept: the last few dozen, far more than come and go before the sidebar next looks.
private struct SectionHeaderKeeper: NSViewRepresentable {
    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ marker: Marker, context: Context) {
        marker.keepHeaderSoon()
    }

    final class Marker: NSView {
        private static var kept: [AnyObject] = []
        private static let keptAtMost = 64

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { keepHeaderSoon() }
        }

        /// Once the sidebar has put the header's row in place.
        func keepHeaderSoon() {
            DispatchQueue.main.async { [weak self] in self?.keepHeader() }
        }

        private func keepHeader() {
            var view = superview
            while let current = view, !(current is NSOutlineView) { view = current.superview }
            guard let sidebar = view as? NSOutlineView else { return }
            let row = sidebar.row(for: self)
            guard row >= 0, let header = sidebar.item(atRow: row) else { return }
            let object = header as AnyObject
            guard !Self.kept.contains(where: { $0 === object }) else { return }
            Self.kept.append(object)
            if Self.kept.count > Self.keptAtMost { Self.kept.removeFirst(Self.kept.count - Self.keptAtMost) }
        }
    }
}

/// What the room list says when nothing is in it: nothing found, nothing unread, an empty space.
/// Its own view: what it reads of the list (the sections showing) changes with every space.
private struct RoomListEmptyState: View {
    let account: AccountSession
    @Binding var filter: RoomListFilter

    var body: some View { WithPerceptionTracking {
        if account.sections.isEmpty {
            if !account.searchText.isEmpty {
                SearchEmptyState(text: account.searchText)
            } else if account.activeFilter != .all, account.hasLoadedRooms {
                EmptyState {
                    if account.activeFilter == .mentions {
                        Label("No Mentions", systemImage: "at")
                    } else {
                        Label("No Unread Rooms", systemImage: "checkmark.circle")
                    }
                } description: {
                    Text(account.activeFilter == .mentions
                         ? "Nobody has mentioned you since you last read \(account.selectedSpaceID == nil ? "your rooms" : "this space")."
                         : account.selectedSpaceID == nil ? "You’re all caught up." : "Everything in this space is read.")
                } actions: {
                    Button("Show All Rooms") { filter = .all }
                }
            } else if let space = account.selectedSpaceID, account.hasLoadedRooms {
                SpaceEmptyList(account: account, spaceID: space)
            } else if account.hasLoadedRooms {
                EmptyState("No Rooms Yet",
                           systemImage: "tray",
                           description: Text("Invitations and rooms you join will appear here."))
            } else if account.syncState == .running || account.syncState == .idle {
                ProgressView()
            }
        }
    } }
}

/// A space's list of rooms (or Home's): shown, or kept drawn out of sight (`RoomListView.list`).
/// Another space showing changes nothing it reads, so it isn't drawn again for it: its sections
/// are its own (`KeptRoomList`), and whether it's the one showing is asked as it acts, not as it's
/// drawn. Drawn again, SwiftUI would go over all its rows (a tenth of a second, for Home's).
private struct SpaceRoomList: View, Equatable {
    let account: AccountSession
    let spaceKey: String
    let list: KeptRoomList
    @Binding var filter: RoomListFilter
    @Binding var sort: RoomListSort
    let actions: RoomListSection.Actions
    let rowStyle: RoomListStyle
    /// The row the pointer is on, which shows a wash.
    @State private var hover = RoomListHover()
    /// Its rows on screen, told the account while it's the one showing.
    @State private var onScreen = RoomListRowsOnScreen()

    /// The same list, drawn the same way: the actions, made anew with each drawing of the room
    /// list, do the same.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.account === b.account && a.spaceKey == b.spaceKey && a.list === b.list
            && a.filter == b.filter && a.sort == b.sort && a.rowStyle == b.rowStyle
    }

    private var isShowing: Bool { account.shownSpaceKey == spaceKey }

    var body: some View { WithPerceptionTracking {
        let sections = list.sections
        ScrollViewReader { proxy in WithPerceptionTracking {
            List(selection: selection) { WithPerceptionTracking {
                // Under the search field, as Element's room list has its filters: a row of the
                // list's own, which can't be chosen, rather than over it.
                RoomListFilters(account: account, filter: $filter, sort: $sort)
                    .background(RoomListScrollViewProbe(hover: hover))
                ForEach(sections) { section in WithPerceptionTracking {
                    RoomListSection(account: account, section: section, actions: actions)
                } }
            } }
            // A room chosen some other way (Next Room, a notification) is brought into view. One
            // chosen from a search's Elsewhere takes the list to the space it's in (or Home).
            .onChanged(of: account.selectedRoomID) { _, roomID in
                guard isShowing, let roomID else { return }
                if !account.searchText.isEmpty { account.showInList(roomID) }
                proxy.scrollTo(roomID)
            }
            .environment(\.roomListHover, hover)
            .environment(\.roomListStyle, rowStyle)
            .environment(\.roomListRowsOnScreen, onScreen)
            .background(RoomListPointerArea(hover: hover))
            .background(ShownWatcher(hover: hover, onScreen: onScreen, account: account, spaceKey: spaceKey))
            // Rooms changing places under a still pointer: the wash goes to the row now there.
            .onChanged(of: sections.flatMap { $0.rooms.map(\.id) }) { hover.rowsMoved() }
        } }
        .listStyle(.sidebar)
    } }

    /// The room open. Out of sight, the list only follows it: it doesn't change it, as AppKit
    /// would, unselecting a room it hasn't.
    private var selection: Binding<String?> {
        // Read as the list is drawn, where it's tracked (macOS 13), not when SwiftUI asks.
        Binding(get: { [selected = account.selectedRoomID] in selected }, set: { [account, spaceKey] in
            if account.shownSpaceKey == spaceKey { account.selectedRoomID = $0 }
        })
    }

    /// Tells the list's hover and its rows on screen whether the list is in sight: its space the
    /// one showing, in the account shown (`KeptDrawn`). A view of its own, drawn again for that alone.
    private struct ShownWatcher: View {
        let hover: RoomListHover
        let onScreen: RoomListRowsOnScreen
        let account: AccountSession
        let spaceKey: String
        @Environment(\.isShown) private var isAccountShown

        var body: some View { WithPerceptionTracking {
            let isShown = isAccountShown && account.shownSpaceKey == spaceKey
            Color.clear
                .onChanged(of: isShown, initial: true) { _, shown in
                    hover.isShown = shown
                    onScreen.account = account
                    onScreen.isShown = shown
                }
        } }
    }
}

/// A list's rows on screen (`SpaceRoomList`), told the account (`roomBecameVisible`) while its
/// list is in sight, and not while it's kept drawn out of sight.
@MainActor
final class RoomListRowsOnScreen {
    weak var account: AccountSession?
    private var rows: Set<String> = []
    var isShown = false {
        didSet {
            guard isShown != oldValue else { return }
            for id in rows { tell(id, isOnScreen: isShown) }
        }
    }

    func appeared(_ roomID: String) {
        guard rows.insert(roomID).inserted, isShown else { return }
        tell(roomID, isOnScreen: true)
    }

    func disappeared(_ roomID: String) {
        guard rows.remove(roomID) != nil, isShown else { return }
        tell(roomID, isOnScreen: false)
    }

    private func tell(_ roomID: String, isOnScreen: Bool) {
        if isOnScreen { account?.roomBecameVisible(roomID) } else { account?.roomBecameHidden(roomID) }
    }
}

extension EnvironmentValues {
    /// The rows on screen of the list a row is in (`RoomListRowsOnScreen`).
    @Entry var roomListRowsOnScreen: RoomListRowsOnScreen?
}

/// Attaches accessibility actions only while VoiceOver (or Dev accessibility testing) is on, as
/// `MessageActionsMenus` does for conversation rows.
struct VoiceOverOnlyActions: ViewModifier {
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverIsOn
    let actions: () -> [VoiceOverAction]

    func body(content: Content) -> some View { WithPerceptionTracking {
        if voiceOverIsOn || DevHooks.accessibilityActions {
            content.compatAccessibilityActions(actions())
        } else {
            content
        }
    } }
}

private struct RoomDropDestination: ViewModifier {
    let drop: ([String]) -> Bool

    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.dropDestination(for: String.self) { roomIDs, _ in drop(roomIDs) }
        } else {
            content.onDrop(of: [.plainText], isTargeted: nil) { dragged in
                Self.rooms(from: dragged) { _ = drop($0) }
                return true
            }
        }
    }

    /// The rooms dragged, by their IDs, once they've been handed over (macOS 12).
    static func rooms(from dragged: [NSItemProvider], then drop: @escaping @MainActor ([String]) -> Void) {
        for item in dragged {
            _ = item.loadObject(ofClass: String.self) { roomID, _ in
                guard let roomID else { return }
                DispatchQueue.main.async { drop([roomID]) }
            }
        }
    }
}

/// A room in the list, with its menu: read state, where it's kept, and its space.
private struct RoomListRow: View {
    let account: AccountSession
    let room: RoomSummary
    let actions: RoomListSection.Actions
    @Environment(\.roomListHover) private var hover
    /// Its list's rows on screen, told the account while the list is in sight.
    @Environment(\.roomListRowsOnScreen) private var onScreen

    var body: some View { WithPerceptionTracking {
        let isSelected = account.selection(of: room.id).isOpen
        let cell = account.cellState(for: room.id)
        let isPointedAt = hover?.row(room.id).isPointedAt == true || DevHooks.hoveredNames.contains(room.name)
        RoomRow(room: room, media: account.media, reaction: cell.reactionPreview,
                threadReply: cell.threadReplyDate,
                ringing: room.lastCallInvite.flatMap {
                    CallCenter.shared.ringingPreview(account: account, roomID: room.id, invite: $0)
                },
                presence: room.directUserID.flatMap { account.presence.info(for: $0) },
                // Seen only where this account shares its own typing, as in the conversation,
                // and not in a muted room, which is meant to be quiet.
                typists: account.sharesTyping && !room.isMuted && !room.isInvite ? account.typists(in: room.id) : nil,
                // Not on the open room's row: its composer shows it.
                draft: isSelected ? nil : cell.draftPreview,
                isSelected: isSelected,
                invitation: room.isInvite ? InvitationChoices(room: room, account: account) : nil,
                hasDueReminder: cell.hasDueReminder)
            // Pointed at, a faint wash where the selection would be: which row a click opens.
            .background {
                if isPointedAt && !isSelected {
                    RoundedRectangle(cornerRadius: RoomHoverWash.corner, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                        .padding(RoomHoverWash.outset)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isPointedAt)
            // Where the row is, as far as the wash reaches, for the list to tell which row the
            // pointer is on (RoomListHover).
            .background { RoomHoverProbe(id: room.id, hover: hover).padding(RoomHoverWash.outset) }
            .tag(room.id)
            .listRowDraggable(room.id) {
                Label(room.name, systemImage: "bubble.left")
                    .padding(6)
            }
            // Its own view, made only as the menu opens: built here, it would run its unread
            // checks across every room each time any row is drawn.
            .contextMenu { WithPerceptionTracking { RoomRowMenu(account: account, room: room, actions: actions) } }
            .modifier(VoiceOverOnlyActions { placeActions })
            // On screen while its list is in sight (`RoomListRowsOnScreen`).
            .onAppear { onScreen?.appeared(room.id) }
            .onDisappear { onScreen?.disappeared(room.id) }
    } }

    /// Everywhere the room can be put, in the list's order.
    private var destinations: [(title: String, place: SectionPlace)] {
        Self.destinations(for: room, in: account)
    }

    static func destinations(for room: RoomSummary, in account: AccountSession) -> [(title: String, place: SectionPlace)] {
        [("Favourites", .favourites)]
            + account.customSections.map { ($0.name, .custom($0.id)) }
            + [("Low Priority", .lowPriority), (account.usualSectionTitle(of: room), .usual)]
    }

    /// The menu's moves, for VoiceOver (and tests).
    private var placeActions: [VoiceOverAction] {
        guard !room.isInvite else { return [] }
        let place = account.place(of: room)
        return destinations.filter { $0.place != place }.map { destination in
            VoiceOverAction("Move to \(destination.title)") { actions.move(room.id, destination.place) }
        } + [
            VoiceOverAction("Move to New Section") { actions.newSection(room.id) },
            VoiceOverAction(room.isMuted ? "Unmute" : "Mute") { actions.setNotifications(room.id, room.isMuted ? nil : .mute) },
        ]
    }
}

/// The hover wash's shape: the sidebar's selection highlight, which reaches past a row's content
/// by the list's own margins.
private enum RoomHoverWash {
    static let corner: CGFloat = 5
    static let outset = EdgeInsets(top: -4, leading: -6, bottom: -4, trailing: -6)
}

/// A room's right-click menu: read state, notifications, where it's kept, and its space.
private struct RoomRowMenu: View {
    let account: AccountSession
    let room: RoomSummary
    let actions: RoomListSection.Actions

    var body: some View { WithPerceptionTracking {
        if room.isInvite {
            // An invitation's own choices, rather than an empty menu.
            let choices = InvitationChoices(room: room, account: account)
            Button("Accept Invitation", action: choices.accept)
            Button("Decline Invitation", action: choices.decline)
        } else {
            if account.isUnread(room.id) {
                Button("Mark as Read") { account.setRoom(room.id, unread: false) }
            } else {
                Button("Mark as Unread") { account.setRoom(room.id, unread: true) }
            }
            NotificationModeMenu(mode: room.notificationMode, defaultMode: account.defaultNotificationMode(for: room)) {
                actions.setNotifications(room.id, $0)
            }
            Divider()
            // As Element's room menu has them, ticked where the room is. A room is in one
            // section at a time, so ticking one takes it out of the other; unticking puts it
            // back in People or Rooms.
            let place = account.place(of: room)
            Toggle("Favourite", isOn: Binding(get: { place == .favourites },
                                              set: { actions.move(room.id, $0 ? .favourites : .usual) }))
            Toggle("Low Priority", isOn: Binding(get: { place == .lowPriority },
                                                 set: { actions.move(room.id, $0 ? .lowPriority : .usual) }))
            Menu("Move To") { WithPerceptionTracking {
                ForEach(RoomListRow.destinations(for: room, in: account), id: \.title) { destination in WithPerceptionTracking {
                    Toggle(destination.title, isOn: Binding(get: { place == destination.place },
                                                            set: { _ in actions.move(room.id, destination.place) }))
                } }
                Divider()
                Button("New Section…") { actions.newSection(room.id) }
            } }
            Divider()
            // Its link, as its "#" mention sends it: pasted in Huddle or Element, the room's pill.
            Button("Copy Link") { MessageClipboard.copy(account.link(toRoom: room)) }
            Divider()
            if let space = account.selectedSpaceID {
                Button("Mark All as Read") { account.markAllRead(inSpace: space) }
                    .disabled(!account.hasUnreadRooms(inSpace: space))
                if account.editableSpaceIDs.contains(space), account.isDirectChild(room.id, of: space) {
                    Divider()
                    Button("Remove from \(account.spaceName(space))") {
                        FailureAlert.run("Couldn’t Remove the Room") { try await account.removeRoom(room.id, fromSpace: space) }
                    }
                }
            } else {
                Button("Mark All as Read") { account.markAllRead(inSpace: nil) }
                    .disabled(!account.hasUnreadRooms(inSpace: nil))
            }
            Divider()
            // As Element's room menu has it, asking first, as Room Info does.
            Button(room.isDirect ? "Leave Chat…" : "Leave Room…", role: .destructive) {
                account.leaveRequest = LeaveRoomRequest(roomID: room.id, name: room.name)
            }
        }
    } }

}

/// The room list of a space with nothing in it to show: a space with no rooms yet, or
/// whose rooms the account hasn't joined.
private struct SpaceEmptyList: View {
    let account: AccountSession
    let spaceID: String

    var body: some View { WithPerceptionTracking {
        let isEmpty = (account.spaces.first { $0.roomId == spaceID }?.childrenCount ?? 0) == 0
        let canEdit = account.editableSpaceIDs.contains(spaceID)
        let name = account.spaceName(spaceID)
        EmptyState {
            Label(isEmpty ? "No Rooms Yet" : "No Rooms Joined", systemImage: "square.stack")
        } description: {
            if isEmpty {
                Text(canEdit ? "Make a room in \(name), or add one you’re in." : "Nobody has added a room to \(name) yet.")
            } else {
                Text("You haven’t joined any of the rooms in \(name) yet.")
            }
        } actions: {
            if isEmpty {
                if canEdit {
                    Button("New Room…") { account.sheet = .newRoom(inSpace: spaceID) }
                }
            } else if account.browsingSpaceID != spaceID {
                Button("Browse Rooms") { account.browse(space: spaceID) }
            }
        }
    } }
}

private struct RoomRow: View {
    let room: RoomSummary
    let media: MediaLoader
    var reaction: ReactionPreview?
    /// The date of the room's newest reply in a thread, when known.
    var threadReply: Date?
    /// Said in place of the newest message, a call's invite, while the call rings:
    /// "You’re calling", as its line in the conversation says.
    var ringing: String?
    /// The other person's, in a direct chat.
    var presence: PresenceInfo?
    /// Who is typing in the room.
    var typists: RoomTypists?
    /// A message being written in the room and not yet sent.
    var draft: DraftPreview?
    /// The open room's row, drawn in the accent colour when the list has the focus.
    var isSelected = false
    /// An invitation's Accept and Decline, on its row.
    var invitation: InvitationChoices?
    /// A reminder of one of its messages has come due: where the dot on the title bar's alarm
    /// clock is for.
    var hasDueReminder = false
    @Environment(\.roomListStyle) private var style

    /// The reaction, when it is more recent than the room's newest message.
    private var latestReaction: ReactionPreview? {
        guard let reaction, !room.isInvite, reaction.date > (room.timestamp ?? .distantPast) else { return nil }
        return reaction
    }

    private var preview: String {
        if room.isInvite { return room.lastMessage ?? "Invitation" }
        // The newest message is that reply: say it's in a thread.
        let inThread = threadReply != nil && threadReply == room.timestamp ? room.lastMessageInThread : nil
        return latestReaction?.text ?? inThread ?? ringing ?? room.lastMessage ?? " "
    }

    /// Who is typing, said in place of the newest message while they are: "typing…" in a direct
    /// chat, whose name is theirs, and "Alice is typing…" in a room.
    private var typing: String? {
        guard let names = typists?.names, !names.isEmpty else { return nil }
        if room.directUserID != nil, names.count == 1 { return "typing…" }
        return TypingRow.sentence(for: names.map { Typist(userID: $0, name: $0, avatarURL: nil) }) + "…"
    }

    /// The draft, said in place of the newest message, unless that message is news: then it's
    /// what they wrote that shows, and the draft comes back once the room has been read.
    private var draftLine: Text? {
        guard let draft else { return nil }
        let isNews = room.notifications > 0 || room.mentions > 0 || (room.hasNewMessages && !room.isMuted)
        guard !isNews else { return nil }
        var label = AttributedString(draft.inThread ? "Draft in thread: " : "Draft: ")
        label.foregroundColor = .red
        return Text(label + AttributedString(draft.text))
    }

    var body: some View { WithPerceptionTracking {
        switch style {
        case .standard: standard
        case .compact: compact
        }
    } }

    /// Whether the room has news: its name in bold, as Slack and Mail show what's unread.
    private var isNews: Bool { room.hasNews }

    /// The room's name, a room's with "#" before it, as Slack marks its channels: drawn, not
    /// part of the name. Where a section mixes rooms with direct and group chats (Favourites,
    /// your own), it tells them apart, as a picture alone doesn't. In the name's own colour,
    /// fainter unless the room has news, so it fades with the name in a window in the
    /// background, as a grey of its own wouldn't. VoiceOver says the name.
    private var name: some View {
        let shown = Text(room.name).fontWeight(isNews ? .semibold : .regular)
        // While the room has news, bold in the name's own colour, as the name is; otherwise
        // fainter than it.
        let mark = isNews ? Text("#").fontWeight(.semibold)
                          : Text("#").foregroundColor(Color.primary.opacity(Self.markOpacity))
        let marked = room.isDirect ? shown : mark + Text(" ") + shown
        return marked.accessibilityLabel(room.name)
    }

    /// One line, as Slack's sidebar has it: the room's picture, small (a direct chat's with
    /// whether they're around), its name, a room's with its "#", and its badges. No newest
    /// message or time: VoiceOver says the newest message all the same.
    private var compact: some View {
        HStack(alignment: .level, spacing: 7) {
            AvatarView(media: media, url: room.avatarURL, name: room.name, seed: room.avatarSeed,
                       size: Self.compactIcon)
                .overlay { avatarRing(lineWidth: 1.5) }
                .presenceDot(presence, avatarSize: Self.compactIcon)
                .help(presence?.description ?? "")
            name
                .lineLimit(1)
                .accessibilityValue(typing ?? preview)
                .level()
            Spacer(minLength: 4)
            if typing != nil {
                // Someone writing there: the conversation's dots, small, in the colour the
                // standard row says who in. Who it is shows on hover, as the rest of that line does.
                TypingDots(isInline: true)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
                    .transition(.opacity)
                    .accessibilityHidden(true)
            }
            if draft != nil {
                // A message being written there: where Slack marks it, beside the name.
                Image(systemName: "pencil")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .help("Draft")
                    .accessibilityLabel("Draft")
            }
            if room.hasCall {
                Image(systemName: "phone.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
                    .help("A call is going on")
                    .accessibilityLabel("Call going on")
            }
            if hasDueReminder { reminderMark }
            if room.isMuted {
                Image(systemName: "bell.slash.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                    .frame(width: Self.badgeWidth)
                    .help("Muted")
                    .accessibilityLabel("Muted")
            }
            if let invitation {
                invitationButtons(invitation)
            } else {
                badge
            }
        }
        .padding(.vertical, 1)
        // What the standard row's second line says, on hover anywhere over the row: the newest
        // message, or who's typing, or the draft. (A direct chat's picture says whether they're
        // around instead.) The whole row its shape, or the help shows only over what's drawn
        // in it, its name and badges, not the space between.
        .contentShape(Rectangle())
        .help(compactHelp)
    }

    private var compactHelp: String {
        let text = typing ?? draft.map { ($0.inThread ? "Draft in thread: " : "Draft: ") + $0.text } ?? preview
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : text
    }

    /// Accept and Decline, on an invitation's row, as Element X has them: in place of its
    /// "Invite" badge, a click away rather than in its menu.
    private func invitationButtons(_ choices: InvitationChoices) -> some View {
        HStack(spacing: 4) {
            Button("Decline", action: choices.decline)
                .accessibilityLabel("Decline the invitation to \(room.name)")
            Button("Accept", action: choices.accept)
                .buttonStyle(.borderedProminent)
                .accessibilityLabel("Accept the invitation to \(room.name)")
        }
        .controlSize(.small)
        .compatSmallButtonFont()
        .fixedSize()
    }

    private static let compactIcon: CGFloat = 18

    /// A ring on every row: the open room's picture keeps its outline on the selection, where a
    /// room's colour near the accent's own (Element's blue) melted into the row the list draws in
    /// it; and on every row alike, so it isn't the open one alone that changes. White on the
    /// accent colour, as the row's text turns.
    private func avatarRing(lineWidth: CGFloat) -> some View {
        AvatarRing(lineWidth: lineWidth)
    }

    /// A reminder come due in the room: the title bar's alarm clock, in its dot's orange. Its
    /// card is at the end of the conversation.
    private var reminderMark: some View {
        Image(systemName: "alarm.fill")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.orange)
            .help("A reminder is due here")
            .accessibilityLabel("Reminder due")
    }
    /// How strong a room's "#" is beside its name.
    private static let markOpacity = 0.5

    /// What a row's second line says: who's typing, the draft, or the newest message.
    @ViewBuilder private var secondLineText: some View {
        if let typing {
            // In colour, as it's news; on the open room's row, as the row's own text
            // is, since that row may be in the accent colour itself.
            Text(typing)
                .font(.callout)
                .foregroundStyle(isSelected ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.accentColor))
                .lineLimit(1)
        } else if let draftLine {
            draftLine
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        } else {
            Text(preview)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    /// The marks at a row's second line's end, before its badge: a reminder come due, muted.
    @ViewBuilder private var secondLineMarks: some View {
        if hasDueReminder { reminderMark }
        if room.isMuted {
            Image(systemName: "bell.slash.fill")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .frame(width: Self.badgeWidth)
                .help("Muted")
                .accessibilityLabel("Muted")
        }
    }

    private var standard: some View {
        HStack(spacing: 10) {
            AvatarView(media: media, url: room.avatarURL, name: room.name, seed: room.avatarSeed, size: 36)
                .overlay { avatarRing(lineWidth: 2) }
                .presenceDot(presence, avatarSize: 36)
                .help(presence?.description ?? "")
                .accessibilityValue(presence?.description ?? "")
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .level) {
                    name
                        .lineLimit(1)
                        .level()
                    Spacer(minLength: 4)
                    if room.hasCall {
                        // A call going on in the room.
                        Image(systemName: "phone.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                            .help("A call is going on")
                            .accessibilityLabel("Call going on")
                    }
                    if let timestamp = latestReaction?.date ?? room.timestamp {
                        Text(timestamp.roomListLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .level(.caption1)
                    }
                }
                if let invitation {
                    // Accept and Decline beside what it says where they fit; under it, on a line
                    // of their own as Element X has them, where they'd leave "Invited by Alice"
                    // as "…" (a narrow sidebar, scroll bars showing).
                    FirstThatFitsAcross {
                        HStack(alignment: .center) {
                            secondLineText
                            Spacer(minLength: 4)
                            secondLineMarks
                            invitationButtons(invitation)
                        }
                    } narrow: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(alignment: .center) {
                                secondLineText
                                Spacer(minLength: 4)
                                secondLineMarks
                            }
                            invitationButtons(invitation)
                        }
                    }
                } else {
                    HStack(alignment: .level) {
                        secondLineText.level(.callout)
                        Spacer(minLength: 4)
                        secondLineMarks
                        badge
                    }
                    // As if there were always a badge, for both lines to be as high from one row to the next.
                    .frame(height: Self.badgeHeight, alignment: Alignment(horizontal: .center, vertical: .level))
                }
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder private var badge: some View {
        if room.isInvite {
            pill(Text("Invite"), color: .red, padding: 6)
        } else if room.mentions > 0 {
            pill(Text("@"), color: .red)
        } else if room.notifications > 0 {
            pill(Text("\(min(room.notifications, 99))"), color: room.isUrgent ? .red : .accentColor)
        } else if room.hasOnlyThreadNews {
            // Only replies in threads are unread, which the newest message may not show: says
            // where they are. In colour, as a count would be; grey, as a quiet room's dot is,
            // where only mentions are told of.
            let symbol = Image(systemName: "bubble.left.and.bubble.right.fill")
            let said = room.unreadThreads == 1 ? "New replies in a thread" : "New replies in \(room.unreadThreads) threads"
            Group {
                if room.notificationMode == .mentionsAndKeywordsOnly {
                    symbol
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: Self.badgeWidth)
                } else {
                    pill(Text(symbol).font(.system(size: 9, weight: .bold)), color: .accentColor)
                }
            }
            .help(said)
            .accessibilityLabel(said)
        } else if room.showsUnread {
            // Marked unread on purpose is a reminder, in colour; new messages in a quiet room
            // only a grey dot.
            Circle()
                .fill(room.isMarkedUnread ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
                .frame(width: 8, height: 8)
                .frame(width: Self.badgeWidth)
                .accessibilityLabel(room.isMarkedUnread ? "Marked unread" : "Unread")
        }
    }

    /// Every badge is at least this wide, so they line up down the list's right edge.
    private static let badgeWidth: CGFloat = 20
    private static let badgeHeight: CGFloat = 18

    private func pill(_ text: Text, color: Color, padding: CGFloat = 4) -> some View {
        text
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, padding)
            .frame(minWidth: Self.badgeWidth, minHeight: Self.badgeHeight)
            .background(color, in: Capsule())
    }
}

/// View ▸ Show Only Unread Rooms (⌥⌘U), or Mentions: the room list narrowed to rooms with news,
/// as Mail's filter narrows a mailbox to unread mail, or to those mentioning you. On, it's the
/// filter (another one goes off); off, all rooms show. The Mac's choice.
struct RoomFilterToggle: View {
    let filter: RoomListFilter
    let title: String
    @AppStorage(RoomListFilter.key) private var chosen = RoomListFilter.all

    var body: some View {
        Toggle(title, isOn: Binding(get: { chosen == filter }, set: { chosen = $0 ? filter : .all }))
    }
}

/// View ▸ Show Sections and Show People Section: Element's own switches for the account
/// showing, kept with it, so Element's list follows them too (RoomSections.swift).
struct SectionSwitches: View {
    let account: AccountSession?

    var body: some View { WithPerceptionTracking {
        Toggle("Show Sections", isOn: Binding(get: { account?.showsSections ?? true }, set: { on in
            guard let account else { return }
            FailureAlert.run("Couldn’t Change the Sections") { try await account.setShowsSections(on) }
        }))
        .disabled(account == nil)
        Toggle("Show People Section", isOn: Binding(get: { account?.showsPeopleSection ?? true }, set: { on in
            guard let account else { return }
            FailureAlert.run("Couldn’t Change the Sections") { try await account.setShowsPeopleSection(on) }
        }))
        .disabled(account == nil || account?.showsSections == false)
    } }
}

/// View ▸ Sort Rooms By: Activity or Name (RoomListSort), the Mac's choice.
struct RoomSortPicker: View {
    @AppStorage(RoomListSort.key) private var sort = RoomListSort.activity

    var body: some View {
        Picker("Sort Rooms By", selection: $sort) {
            ForEach(RoomListSort.allCases) { order in
                Text(order.title).tag(order)
            }
        }
    }
}

/// The room list's filters, under its search field, as Element's (on the web and Element X)
/// sit over theirs: Unread, which shows only rooms with news while it's on, and Mentions, only
/// those mentioning you; one at a time, as Element's are. At the row's end, the list's options,
/// as Element has them over its room list: its order (View ▸ Sort Rooms By), which the menu's
/// label says, as Mail has its sort over its messages; and the account's Show Sections and Show
/// People Section.
private struct RoomListFilters: View {
    let account: AccountSession
    @Binding var filter: RoomListFilter
    @Binding var sort: RoomListSort

    var body: some View {
        // The filters in full whatever the width (Unread, not "Un…"); the sort order's name
        // where there's room for it, and the arrows alone where there isn't (a narrow sidebar,
        // scroll bars showing).
        FirstThatFitsAcross {
            row(namingOrder: true)
        } narrow: {
            row(namingOrder: false)
        }
        .padding(.top, 2)
        .compatListRowSeparatorHidden()
    }

    private func row(namingOrder: Bool) -> some View {
        HStack(spacing: 6) {
            FilterChip(title: "Unread", accessibilityLabel: "Show only unread rooms", isOn: isOn(.unread))
                .help(filter == .unread ? "Show all rooms (⌥⌘U)" : "Show only unread rooms (⌥⌘U)")
                .fixedSize()
            FilterChip(title: "Mentions", accessibilityLabel: "Show only rooms mentioning you", isOn: isOn(.mentions))
                .help(filter == .mentions ? "Show all rooms" : "Show only rooms where you’re mentioned")
                .fixedSize()
            Spacer(minLength: 0)
            options(namingOrder: namingOrder)
                .fixedSize()
                .help("Sort rooms, and show or hide sections")
                .accessibilityLabel("Room list options")
                .accessibilityValue("Sorted by \(sort.title.lowercased())")
        }
    }

    @ViewBuilder private func options(namingOrder: Bool) -> some View {
        if #available(macOS 13.0, *) {
            // A button's menu, plain: its label as drawn, the arrows and all, as a borderless
            // menu's isn't (that keeps only the title).
            optionsMenu(namingOrder: namingOrder)
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
        } else {
            // A button's menu can't be plain on macOS 12, but a grey box, wide enough to cut the
            // chips' titles short. So the label is drawn by itself, with a menu over it that has
            // only a blank picture for one. (Making the menu see-through would send clicks past it.)
            optionsLabel(namingOrder: namingOrder)
                .accessibilityHidden(true)
                .overlay {
                    Menu {
                        optionsItems
                    } label: {
                        Image(nsImage: Self.blank)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .accessibilityLabel(sort.title)
                }
        }
    }

    private static let blank = NSImage(size: NSSize(width: 40, height: 16))

    private func optionsMenu(namingOrder: Bool) -> some View {
        Menu {
            optionsItems
        } label: {
            optionsLabel(namingOrder: namingOrder)
        }
    }

    @ViewBuilder private var optionsItems: some View {
        Picker("Sort Rooms By", selection: $sort) {
            ForEach(RoomListSort.allCases) { order in
                Text(order.title).tag(order)
            }
        }
        .pickerStyle(.inline)
        Divider()
        SectionSwitches(account: account)
    }

    private func optionsLabel(namingOrder: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 11, weight: .medium))
            if namingOrder { Text(sort.title) }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .contentShape(Rectangle())
    }

    /// A chip's state: on while it's the filter; turned on, it's the filter, another one going off.
    private func isOn(_ chip: RoomListFilter) -> Binding<Bool> {
        Binding(get: { filter == chip }, set: { filter = $0 ? chip : .all })
    }
}

/// Something above or below a list. As part of its safe area, for the list to scroll under it, except
/// on macOS 12: a list there often misses its safe area changing, and a space's name is drawn over
/// its search field.
private struct ListInset<Inset: View>: ViewModifier {
    let edge: VerticalEdge
    @ViewBuilder let inset: () -> Inset

    func body(content: Content) -> some View { WithPerceptionTracking {
        if #available(macOS 13, *) {
            content.safeAreaInset(edge: edge, spacing: 0) { inset() }
        } else {
            VStack(spacing: 0) {
                if edge == .top { inset() }
                content
                if edge == .bottom { inset() }
            }
        }
    } }
}

/// A filter that's on or off: filled in the accent colour while it's on.
private struct FilterChip: View {
    let title: String
    let accessibilityLabel: String
    @Binding var isOn: Bool

    var body: some View {
        Button { isOn.toggle() } label: {
            Text(title)
                .font(.callout.weight(.medium))
                .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(isOn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.quaternary), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Accepting or declining an invitation, from its row's buttons or its menu.
@MainActor
struct InvitationChoices {
    let room: RoomSummary
    let account: AccountSession

    func accept() {
        let account = account, room = room
        FailureAlert.run("Couldn’t Join “\(room.name)”") { try await account.acceptInvite(roomID: room.id) }
    }

    func decline() {
        let account = account, room = room
        FailureAlert.run("Couldn’t Decline the Invitation") { try await account.leave(roomID: room.id) }
    }
}

private struct Banner: View {
    let icon: String
    let text: String
    let action: String?
    /// Closes it for good, if it can be.
    var dismiss: (() -> Void)?
    let perform: () -> Void

    var body: some View { WithPerceptionTracking {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if let action {
                Button(action, action: perform)
                    .controlSize(.small)
            }
            if let dismiss {
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Don’t suggest this again")
                .accessibilityLabel("Close")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .top) { Rectangle().fill(.separator).frame(height: 1) }
    } }
}

extension Date {
    var roomListLabel: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(self) {
            return formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInYesterday(self) {
            return "Yesterday"
        }
        if let days = calendar.dateComponents([.day], from: self, to: .now).day, days < 7 {
            return formatted(.dateTime.weekday(.abbreviated))
        }
        return formatted(date: .numeric, time: .omitted)
    }
}
