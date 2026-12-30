import SwiftUI
import Perception

@main
struct HuddleApp: App {
    @State private var store = AccountStore()
    /// Started with the app, so it can look for updates on its schedule.
    private let updater = AppUpdater.shared
    /// Opens the window at launch if macOS couldn't put it back (MainWindow.swift).
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup { WithPerceptionTracking {
            RootView()
                .environment(store)
                .frame(minWidth: 720, idealWidth: 1040, minHeight: 540, idealHeight: 680)
                .task { await store.restore() }
                .onChanged(of: store.totalBadgeCount, initial: true) { _, count in
                    NSApp.dockTile.badgeLabel = count > 0 ? "\(count)" : nil
                }
        } }
        .commands { menus }

        Settings {
            SettingsView()
                .environment(store)
        }
    }

    /// The menu bar's menus: kept apart from `body`, where the compiler can't work out its
    /// type in time.
    @CommandsBuilder private var menus: some Commands {
            CommandGroup(replacing: .appInfo) { WithPerceptionTracking {
                Button("About \(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Huddle")") {
                    AboutPanel.show()
                }
            } }
            CommandGroup(after: .appInfo) { WithPerceptionTracking {
                Button("Check for Updates…") { updater.checkForUpdates() }
                    .disabled(!updater.canCheck)
            } }
            CommandGroup(replacing: .newItem) { NewItemCommands(store: store) }
            CommandGroup(after: .pasteboard) { FindCommands(store: store) }
            // Format: Markdown in the message field, from its menu or its keys.
            CommandGroup(replacing: .textFormatting) { FormatCommands(store: store) }
            // View ▸ Show/Hide Sidebar (⌃⌘S).
            SidebarCommands()
            // Window ▸ Huddle (⌘0): the window back after closing it.
            CommandGroup(before: .windowList) { WithPerceptionTracking {
                MainWindowCommand()
                Divider()
            } }
            // There is no help book: no Huddle Help item that only says so. The Help menu keeps
            // its search of the menus.
            CommandGroup(replacing: .help) {}
            // Grouped, as the menu bar takes ten parts at most.
            Group {
                // View ▸ Show Only Unread Rooms (⌥⌘U), under Show Sidebar.
                CommandGroup(after: .sidebar) { WithPerceptionTracking {
                    RoomFilterToggle(filter: .unread, title: "Show Only Unread Rooms")
                        .keyboardShortcut("u", modifiers: [.command, .option])
                    RoomFilterToggle(filter: .mentions, title: "Show Only Mentions")
                    // Element's, for the account showing, kept with it.
                    SelectedSectionSwitches(store: store)
                    RoomSortPicker()
                } }
                // Moving around: rooms, spaces, and the way back. Paused while something is over the
                // conversation, which has keys of its own.
                CommandMenu("Go") { GoCommands(store: store) }
                CommandMenu("Account") {
                    AccountCommands(store: store)
                }
            }
            CommandMenu("Room") { RoomCommands(store: store) }
    }
}

struct RootView: View {
    @Environment(AccountStore.self) private var store

    var body: some View { WithPerceptionTracking {
        @Perception.Bindable var store = store
        Group {
            if store.isRestoring {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let account = store.selected {
                // Not rebuilt for each account (its columns' contents are): a rebuilt split view
                // puts its toolbar items back at the far end, the account bar included.
                MainView(account: account)
            } else {
                LoginView(isFirstAccount: true)
            }
        }
        .background { CallPages() }
        .background { MainWindowFrame() }
        .overlay {
            // Fades in and out quickly, as Spotlight or Open Quickly do.
            ZStack {
                if store.isGoingToRoom { GoToRoomPanel().transition(.opacity) }
            }
            .animation(.easeOut(duration: store.isGoingToRoom ? 0.12 : 0.1), value: store.isGoingToRoom)
        }
        // The full-size image viewer covers the whole window, title bar included, which an
        // overlay here can't reach. `ImageViewerPresenter` puts it above everything, where it
        // takes every click. (Don't switch hit-testing off on this content instead: that makes
        // the sidebar lose its place under the toolbar and jump upward.)
        .onChanged(of: ImageViewerState.shared.item?.id) {
            ImageViewerPresenter.shared.show(ImageViewerState.shared.item)
        }
        .sheet(isPresented: Binding(
            // Read as the view is drawn, where it's tracked (macOS 13), not when SwiftUI asks.
            get: { [isAdding = store.isAddingAccount && !store.accounts.isEmpty] in isAdding },
            set: { store.isAddingAccount = $0 })) { WithPerceptionTracking {
            LoginView(isFirstAccount: false)
                .frame(width: 440, height: 520)
        } }
        // Links in messages open only web pages and email (LinkPolicy). Set here, inside the
        // window's view, not on it in the scene: macOS reopens the window by a name made from
        // the type of the scene's view, and a modifier added there would change it, so after an
        // update the window wouldn't come back.
        .environment(\.openURL, LinkPolicy.action)
    } }
}

struct MainView: View {
    @Environment(AccountStore.self) private var store
    @Perception.Bindable var account: AccountSession
    @State private var sidebar = SidebarWidth()
    /// The accounts shown since launch. Each one's columns stay drawn, out of sight, while
    /// another is shown, so that going back to it shows them as they were, at once, rather than
    /// building its room list and conversation anew, which took a third of a second.
    @State private var drawn: [String] = []

    /// The accounts whose columns are drawn, the one shown among them, in the store's order: each
    /// keeps its place as the one shown changes.
    private var kept: [AccountSession] {
        store.accounts.filter { $0.id == account.id || drawn.contains($0.id) }
    }

    /// The sidebar: each kept account's spaces and room list, the one shown's over the others.
    /// Apart from `body`, where the compiler can't work out its type in time.
    private var sidebarColumns: some View {
        ZStack {
            ForEach(kept, id: \.id) { kept in WithPerceptionTracking {
                HStack(spacing: 0) {
                    SpaceRail(account: kept)
                    Divider()
                    RoomListView(account: kept)
                }
                .keptDrawn(shown: kept.id == account.id)
            } }
        }
        // The window's, once, for the account shown (each account's list kept drawn would
        // otherwise add its own).
        .searchable(text: $account.searchText, placement: .sidebar, prompt: "Search rooms")
        .navigationTitle(account.displayName ?? account.userID)
    }

    /// The main area: each kept account's room or space, the one shown's over the others.
    private var detailColumns: some View {
        // The edge between the toolbar and the conversation, drawn here because AppKit's
        // own separator is turned off (see `detailTitlebarSeparatorHidden`). Above the
        // content rather than over it: pictures scrolling up under it would cover it.
        VStack(spacing: 0) {
            Rectangle()
                .fill(.separator)
                .frame(height: 1)
            ZStack {
                ForEach(kept, id: \.id) { kept in WithPerceptionTracking {
                    AccountDetail(account: kept)
                        .keptDrawn(shown: kept.id == account.id)
                } }
            }
            // The window's title, once, from what the account shown has open (`ShownTitle`);
            // with nothing open, the account's name.
            .overlayPreferenceValue(ShownTitleKey.self) { shown in WithPerceptionTracking {
                Color.clear
                    .navigationTitle(shown?.title ?? account.displayName ?? account.userID)
                    .navigationSubtitle(shown?.subtitle ?? "")
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } }
        }
    }

    @ViewBuilder private var splitSidebar: some View {
        sidebarColumns
            // Measured inside the column-width modifier: outside it, the split view no longer
            // sees the width and opens the sidebar far narrower than its minimum.
            .compatOnGeometryChange(for: CGFloat.self, of: { $0.size.width }) { sidebar.width = $0 }
            .sidebarColumnWidth()
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    AccountBar(sidebar: sidebar)
                }
                ToolbarItem(placement: .primaryAction) {
                    if !account.reminders.isEmpty {
                        RemindersButton(account: account)
                    }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        account.sheet = .newMessage
                    } label: {
                        Label("New Message", systemImage: "square.and.pencil")
                    }
                    .help("New message (⌘N)")
                }
            }
    }

    @ViewBuilder private var splitDetail: some View {
        if #available(macOS 13.0, *) {
            detailColumns
                // The open room's buttons: one set, following the room (`RoomToolbar`).
                .toolbar {
                    RoomToolbar(account: account, roomID: account.roomShowingConversation)
                }
        } else {
            detailColumns
                .toolbar {
                    // A split view on macOS 13 brings its own.
                    ToolbarItem(placement: .navigation) {
                        Button {
                            NSApp.sendAction(#selector(NSSplitViewController.toggleSidebar(_:)), to: nil, from: nil)
                        } label: {
                            Label("Hide or Show the Sidebar", systemImage: "sidebar.leading")
                        }
                        .help("Hide or show the sidebar (⌃⌘S)")
                    }
                    RoomToolbar(account: account, roomID: account.roomShowingConversation)
                }
        }
    }

    var body: some View { WithPerceptionTracking {
        Group {
            if #available(macOS 13.0, *) {
                NavigationSplitView {
                    splitSidebar
                } detail: {
                    splitDetail
                }
            } else {
                NavigationView {
                    splitSidebar
                    splitDetail
                }
                .navigationViewStyle(.columns)
            }
        }
        .onChanged(of: account.id, initial: true) {
            if !drawn.contains(account.id) { drawn.append(account.id) }
        }
        .sheet(item: $account.sheet) { sheet in WithPerceptionTracking {
            AccountSheetView(account: account, sheet: sheet)
        } }
        .alert(account.roomLinkQuestion?.title ?? "", isPresented: Binding(
            get: { account.roomLinkQuestion != nil }, set: { if !$0 { account.roomLinkQuestion = nil } }
        ), presenting: account.roomLinkQuestion) { question in WithPerceptionTracking {
            if case .join(let join) = question {
                Button("Join") { account.joinRoomLink(join) }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } } message: { question in
            Text(question.message)
        }
        .ignoreQuestion($account.ignoreRequest, account: account)
        // Leave…, from a room's menu in the list: as Room Info asks it.
        .confirmationDialog("Leave “\(account.leaveRequest?.name ?? "")”?", isPresented: Binding(
            get: { account.leaveRequest != nil }, set: { if !$0 { account.leaveRequest = nil } }
        ), presenting: account.leaveRequest) { request in WithPerceptionTracking {
            Button("Leave", role: .destructive) {
                FailureAlert.run("Couldn’t Leave “\(request.name)”") { try await account.leave(roomID: request.roomID) }
            }
        } } message: { _ in
            Text("You’ll stop getting its messages, and may need an invitation to come back.")
        }
        .detailTitlebarSeparatorHidden()
    } }
}

/// An account's main area: the space being browsed, the room open, or neither. The rooms last
/// opened stay drawn under the one open, out of sight (`AccountSession.keptRoomIDs`), so that
/// going back to one shows it as it was, at once, rather than building it anew.
private struct AccountDetail: View {
    let account: AccountSession

    var body: some View { WithPerceptionTracking {
        ZStack {
            ForEach(account.keptRoomIDs, id: \.self) { roomID in WithPerceptionTracking {
                RoomView(account: account, roomID: roomID)
                    .keptDrawn(shown: account.browsingSpaceID == nil && roomID == account.selectedRoomID)
            } }
            if let spaceID = account.browsingSpaceID {
                SpaceBrowserView(account: account, spaceID: spaceID)
                    .id(spaceID)
                    .zIndex(2)
            } else if account.selectedRoomID == nil {
                EmptyState("No Room Selected",
                           systemImage: "bubble.left.and.bubble.right",
                           description: Text("Pick a conversation from the list."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .zIndex(2)
            }
        }
    } }
}

extension EnvironmentValues {
    /// False in what's kept drawn out of sight: an account's columns while another account is
    /// shown (`MainView`), a room's conversation while another room is open (`AccountDetail`).
    /// Nothing in them is read, has the keyboard, or adds to the window's toolbar.
    @Entry var isShown = true
}

/// The window's title and subtitle, from what the account shown has open (a room, a space): set
/// once, in `MainView`, as an account kept drawn out of sight would otherwise set its own over it.
struct ShownTitle: Equatable {
    let title: String
    var subtitle = ""
}

struct ShownTitleKey: PreferenceKey {
    static let defaultValue: ShownTitle? = nil
    static func reduce(value: inout ShownTitle?, nextValue: () -> ShownTitle?) {
        value = value ?? nextValue()
    }
}

/// Shown, or kept drawn out of sight (`keptDrawn`): over the rest, or under it, invisible, taking
/// no clicks or keys, and not there for VoiceOver. Out of sight inside something itself out of
/// sight (a room of an account not shown) all the same.
private struct KeptDrawn: ViewModifier {
    let isShown: Bool
    /// Whether what's in it hears of it (`isShown`, and disabled out of sight). Not for a room
    /// list (`SpaceRoomList`): any change around a list has SwiftUI go over all its rows.
    let tellsContent: Bool
    @Environment(\.isShown) private var isInShown

    func body(content: Content) -> some View {
        content
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .disabled(tellsContent && !isShown)
            .hiddenFromAccessibility(!isShown)
            .zIndex(isShown ? 1 : 0)
            .environment(\.isShown, isInShown && (isShown || !tellsContent))
    }
}

private extension View {
    /// Hidden from VoiceOver and the rest, or left as it is. Not `accessibilityHidden(false)`:
    /// SwiftUI goes by the outermost, so that would show all inside it, what's hidden in it too
    /// (a room kept out of sight in the account shown). The two are one type of view, so the
    /// content stays the same views either way.
    func hiddenFromAccessibility(_ hidden: Bool) -> ModifiedContent<Self, AccessibilityAttachmentModifier> {
        hidden ? accessibilityHidden(true) : accessibilityAddTraits([])
    }
}

private struct ShownTitleModifier: ViewModifier {
    let title: ShownTitle
    @Environment(\.isShown) private var isShown

    func body(content: Content) -> some View {
        content.preference(key: ShownTitleKey.self, value: isShown ? title : nil)
    }
}

extension View {
    /// The window's title and subtitle while this is the account shown's (`ShownTitle`).
    func shownTitle(_ title: String, subtitle: String = "") -> some View {
        modifier(ShownTitleModifier(title: ShownTitle(title: title, subtitle: subtitle)))
    }

    /// Shown, or kept drawn out of sight: an account's columns (`MainView`), a room's
    /// conversation (`AccountDetail`).
    func keptDrawn(shown: Bool, tellsContent: Bool = true) -> some View {
        modifier(KeptDrawn(isShown: shown, tellsContent: tellsContent))
    }
}

// The menus' items, each a view of its own: what they read of the account showing (its room,
// its sheet, its rooms) is followed by the menu alone. Read in the scene's body, every change to
// it (another account, another room, a room's news) made SwiftUI update the whole window.

private struct NewItemCommands: View {
    let store: AccountStore

    var body: some View { WithPerceptionTracking {
        let account = store.selected
        Button("New Message…") { account?.sheet = .newMessage }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(account == nil || account?.sheet != nil)
        Button("New Room…") {
            // In the space whose rooms are showing, where that's allowed.
            let space = account?.browsingSpaceID ?? account?.selectedSpaceID
            account?.sheet = .newRoom(inSpace: space)
        }
        .keyboardShortcut("n", modifiers: [.command, .option])
        .disabled(account == nil || account?.sheet != nil)
        Button("New Space…") { account?.sheet = .newSpace }
            .disabled(account == nil || account?.sheet != nil)
        Button("New Section…") { account?.asksForNewSection = true }
            .disabled(account == nil || account?.sheet != nil)
    } }
}

private struct FindCommands: View {
    let store: AccountStore

    var body: some View { WithPerceptionTracking {
        let account = store.selected
        let canSearch = account?.selectedRoomID != nil && account?.browsingSpaceID == nil
        Divider()
        Menu("Find") { WithPerceptionTracking {
            Button("Find…") { account?.showSearch(scope: .room) }
                .keyboardShortcut("f", modifiers: .command)
                .disabled(!canSearch)
            Button("Find in All Rooms…") { account?.showSearch(scope: .all) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(!canSearch)
            Divider()
            Button("Find Next") { account?.showSearchResult(after: 1) }
                .keyboardShortcut("g", modifiers: .command)
                .disabled(!canSearch)
            Button("Find Previous") { account?.showSearchResult(after: -1) }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(!canSearch)
        } }
    } }
}

private struct FormatCommands: View {
    let store: AccountStore

    var body: some View { WithPerceptionTracking {
        let format = ComposerFormat.shared
        // Markdown turned off (Settings ▸ Composing), there's nothing for them to put in.
        let off = !format.isComposing || store.selected?.usesMarkdown == false
        Button("Bold") { format.apply(.bold) }
            .keyboardShortcut("b", modifiers: .command)
            .disabled(off)
        // ⌘I is Room Info's, except while writing. (An item of its own each way: one
        // made without a shortcut isn't given one later.)
        if off {
            Button("Italic") {}.disabled(true)
        } else {
            Button("Italic") { format.apply(.italic) }
                .keyboardShortcut("i", modifiers: .command)
        }
        Button("Strikethrough") { format.apply(.strikethrough) }
            .keyboardShortcut("x", modifiers: [.command, .shift])
            .disabled(off)
        Button("Spoiler") { format.apply(.spoiler) }
            .disabled(off)
        Button("Code") { format.apply(.code) }
            .keyboardShortcut("e", modifiers: .command)
            .disabled(off)
        // Slack's key.
        Button("Code Block") { format.apply(.codeBlock) }
            .keyboardShortcut("c", modifiers: [.command, .option, .shift])
            .disabled(off)
        Divider()
        Button("Add Link") { format.apply(.link) }
            .keyboardShortcut("k", modifiers: [.command, .shift])
            .disabled(off)
        Divider()
        // Notes' keys for these.
        Button("Heading") { format.apply(.heading) }
            .keyboardShortcut("h", modifiers: [.command, .shift])
            .disabled(off)
        Button("Quote") { format.apply(.quote) }
            .keyboardShortcut("'", modifiers: .command)
            .disabled(off)
        Button("Bulleted List") { format.apply(.bulletedList) }
            .keyboardShortcut("7", modifiers: [.command, .shift])
            .disabled(off)
        Button("Numbered List") { format.apply(.numberedList) }
            .keyboardShortcut("9", modifiers: [.command, .shift])
            .disabled(off)
    } }
}

/// Element's section switches, for the account showing.
private struct SelectedSectionSwitches: View {
    let store: AccountStore

    var body: some View { WithPerceptionTracking {
        SectionSwitches(account: store.selected)
    } }
}

private struct GoCommands: View {
    let store: AccountStore

    var body: some View { WithPerceptionTracking {
        let account = store.selected
        let paused = store.navigationPaused
        let history = RoomHistory.shared
        Button("Go to Room…") { store.isGoingToRoom.toggle() }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(store.accounts.isEmpty || (paused && !store.isGoingToRoom))
        // The messages you asked to be reminded of (Remind Me About This).
        Button("Reminders…") { account?.sheet = .reminders }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(account == nil || account?.sheet != nil || paused)
        // The open room's history, from a day: as Calendar goes to one (and with its keys).
        Button("Go to Date…") {
            if let roomID = account?.selectedRoomID { account?.sheet = .goToDate(roomID: roomID) }
        }
        .keyboardShortcut("t", modifiers: [.command, .shift])
        // Not for an invitation: its history is the room's, once joined.
        .disabled(account?.selectedRoomID == nil || account?.sheet != nil || paused
                  || account?.allRooms.first { $0.id == account?.selectedRoomID }?.isInvite == true)
        Divider()
        Button("Back") { history.go(-1) }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!history.canGoBack || paused)
        Button("Forward") { history.go(1) }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!history.canGoForward || paused)
        Divider()
        // As Element goes from room to room.
        Button("Next Room") { account?.showRoom(step: 1) }
            .keyboardShortcut(.downArrow, modifiers: .option)
            .disabled(account == nil || paused)
        Button("Previous Room") { account?.showRoom(step: -1) }
            .keyboardShortcut(.upArrow, modifiers: .option)
            .disabled(account == nil || paused)
        Button("Next Unread Room") { account?.showRoom(step: 1, unreadOnly: true) }
            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            .disabled(!(account?.hasUnreadRooms ?? false) || paused)
        Button("Previous Unread Room") { account?.showRoom(step: -1, unreadOnly: true) }
            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
            .disabled(!(account?.hasUnreadRooms ?? false) || paused)
        if let account {
            Divider()
            // Home and the account's spaces, as the rail has them: ⌘1 to ⌘9 (RailShortcut).
            Toggle("Home", isOn: Binding(get: { account.selectedSpaceID == nil },
                                         set: { _ in account.choose(inRail: .home) }))
                .keyboardShortcut(RailShortcut.home)
                .disabled(paused)
            ForEach(Array(account.spaces.enumerated()), id: \.element.roomId) { index, space in WithPerceptionTracking {
                Toggle(space.shownName, isOn: Binding(
                    get: { account.selectedSpaceID == space.roomId },
                    set: { _ in account.choose(inRail: .space(space.roomId)) }))
                    .compatKeyboardShortcut(RailShortcut.space(at: index))
                    .disabled(paused)
            } }
        }
    } }
}

private struct RoomCommands: View {
    let store: AccountStore

    var body: some View { WithPerceptionTracking {
        let account = store.selected
        let roomID = account?.selectedRoomID
        let toggleInfo = {
            if let account, let roomID {
                account.sidePanels[roomID] = account.sidePanels[roomID] == .info ? nil : .info
            }
        }
        // While writing, ⌘I is Italic (Format).
        if ComposerFormat.shared.isComposing {
            Button("Room Info", action: toggleInfo)
                .disabled(roomID == nil || account?.browsingSpaceID != nil)
        } else {
            Button("Room Info", action: toggleInfo)
                .keyboardShortcut("i", modifiers: .command)
                .disabled(roomID == nil || account?.browsingSpaceID != nil)
        }
        Button("Media and Files") {
            if let account, let roomID {
                account.sidePanels[roomID] = account.sidePanels[roomID] == .media ? nil : .media
            }
        }
        .disabled(roomID == nil || account?.browsingSpaceID != nil)
        Button("Pinned Messages") {
            if let account, let roomID {
                account.sidePanels[roomID] = account.sidePanels[roomID] == .pinned ? nil : .pinned
            }
        }
        .keyboardShortcut("p", modifiers: [.command, .shift])
        .disabled(roomID == nil || account?.browsingSpaceID != nil)
        let hasPins = roomID.flatMap { account?.timeline(for: $0)?.pinnedEventIDs.isEmpty == false } ?? false
        let bannerHidden = roomID.map { account?.hiddenPinBanners.contains($0) ?? false } ?? false
        Button(bannerHidden ? "Show Pinned Banner" : "Hide Pinned Banner") {
            guard let account, let roomID else { return }
            if bannerHidden { account.hiddenPinBanners.remove(roomID) } else { account.hiddenPinBanners.insert(roomID) }
        }
        .disabled(roomID == nil || account?.browsingSpaceID != nil || !hasPins)
        // Into the room's own composer, as its microphone button does.
        let voice = VoiceRecorder.shared
        let isRecording = roomID.map { voice.key == $0 } ?? false
        Button(isRecording ? "Stop Recording" : "Record Voice Message") {
            guard let roomID else { return }
            Task { isRecording ? await voice.stop(roomID) : await voice.start(key: roomID) }
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(roomID == nil || account?.browsingSpaceID != nil
                  || roomID.map { voice.recordings[$0] != nil } ?? false)
        // What's written in the room's composer (or its thread's, if that was the one in
        // use), to send later; and what's waiting to.
        Button("Schedule Message…") {
            guard let account, let roomID else { return }
            let last = account.lastComposer
            account.scheduleRequest = last.map { $0 == roomID || $0.hasPrefix(roomID + "|") } == true ? last : roomID
        }
        .disabled(roomID == nil || account?.browsingSpaceID != nil || account?.sheet != nil)
        Button("Scheduled Messages…") { account?.sheet = .scheduled }
            .disabled(account == nil || account?.sheet != nil)
        Divider()
        let unread = roomID.map { account?.isUnread($0) ?? false } ?? false
        Button(unread ? "Mark as Read" : "Mark as Unread") {
            if let account, let roomID { account.setRoom(roomID, unread: !unread) }
        }
        .keyboardShortcut("u", modifiers: [.command, .shift])
        .disabled(roomID == nil)
        Button("Mark All as Read") { account?.markAllRead() }
            .disabled(!(account?.hasUnreadRooms ?? false))
        Divider()
        // The open room's, as its menu in the list has them.
        let place = roomID.flatMap { id in account?.allRooms.first { $0.id == id } }.map { account?.place(of: $0) }
        ForEach([("Favourite", SectionPlace.favourites), ("Low Priority", .lowPriority)], id: \.0) { title, target in WithPerceptionTracking {
            Toggle(title, isOn: Binding(get: { place == target }, set: { isOn in
                guard let account, let roomID else { return }
                FailureAlert.run("Couldn’t Move the Room") { try await account.move(roomID, to: isOn ? target : .usual) }
            }))
            .disabled(roomID == nil || account?.browsingSpaceID != nil)
        } }
    } }
}

/// The Account menu: going between accounts and adding one, then the account showing's own
/// items, as its menu in the title bar has them (AccountMenu), so each is in the menu bar too,
/// where the Help menu's search finds it. Each opens in the main window, brought forward first.
private struct AccountCommands: View {
    let store: AccountStore

    var body: some View { WithPerceptionTracking {
        let paused = store.navigationPaused
        // Round the accounts; with two, back and forth. ⌥⌘→ and ⌥⌘← too (NavigationKeys).
        Button("Next Account") { store.selectAccount(step: 1) }
            .keyboardShortcut(.tab, modifiers: .control)
            .disabled(store.accounts.count < 2 || paused)
        Button("Previous Account") { store.selectAccount(step: -1) }
            .keyboardShortcut(.tab, modifiers: [.control, .shift])
            .disabled(store.accounts.count < 2 || paused)
        Divider()
        // The one showing ticked; ⌃1 to ⌃9 for the first nine, and no shortcut after that
        // (rather than all of the rest sharing one).
        ForEach(Array(store.accounts.enumerated()), id: \.element.id) { index, account in WithPerceptionTracking {
            Toggle(account.displayName ?? account.userID, isOn: Binding(
                get: { store.selectedID == account.id }, set: { _ in store.selectedID = account.id }))
                .compatKeyboardShortcut(index < 9 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")),
                                                                     modifiers: .control) : nil)
                .disabled(paused)
        } }
        Button("Add Account…") {
            MainWindow.show()
            store.isAddingAccount = true
        }
        .keyboardShortcut("n", modifiers: [.command, .shift])
        .disabled(store.isAddingAccount)
        if let account = store.selected {
            Divider()
            // Not over a sheet already open.
            let busy = account.sheet != nil || store.isAddingAccount
            let sections = AccountMenu.sections(for: account, actions: actions(for: account))
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                if index > 0 { Divider() }
                ForEach(section) { item in
                    Button(item.title, action: item.action)
                        .disabled(!item.isEnabled || (busy && item.asks))
                }
            }
        }
    } }

    private func actions(for account: AccountSession) -> AccountMenu.Actions {
        let store = store
        let show = { (sheet: AccountSheet) in
            MainWindow.show()
            account.sheet = sheet
        }
        return AccountMenu.Actions(
            label: { MainWindow.show(); store.accountToLabel = account },
            editProfile: { show(.profile) },
            customEmoji: { show(.emojiSet) },
            changePassword: { show(.changePassword) },
            devices: { show(.devices) },
            verify: { show(.verify) },
            recoveryKey: { show(.recoveryKey) },
            signOut: { MainWindow.show(); store.accountToSignOut = account })
    }
}

