import MatrixRustSDK
import SwiftUI
import Perception

/// A scrolling list of messages with a composer: a room's timeline, or one thread's.
struct TimelineView: View {
    let timeline: RoomTimeline
    let media: MediaLoader
    var placeholder = "Message"
    /// Opens a message's thread. Nil inside a thread, where there is nothing further to open.
    var onOpenThread: ((String) -> Void)?
    /// The room around the conversation, for the room's own timeline (live, or a stretch around
    /// an older message); nil in a thread.
    var room: RoomContext?

    init(timeline: RoomTimeline, media: MediaLoader, placeholder: String = "Message",
         onOpenThread: ((String) -> Void)? = nil, room: RoomContext? = nil) {
        self.timeline = timeline
        self.media = media
        self.placeholder = placeholder
        self.onOpenThread = onOpenThread
        self.room = room
        // A view around an older message isn't at the newest one, from the very start; nor is
        // one going back to where the room was left, up its history.
        let spot = timeline.returnSpot
        _returnSpot = State(initialValue: spot)
        _followsNewest = State(initialValue: timeline.focusedEvent == nil && spot == nil)
        if spot != nil {
            _isAtBottom = State(initialValue: false)
            _isAtEnd = State(initialValue: false)
        }
        // Only the newest rows of a long timeline are drawn, from the very first frame: from a
        // few dozen above the message going back to, when there is one.
        let rows = timeline.rows
        if let spot, let index = rows.lastIndex(where: { $0.eventID == spot.eventID }) {
            let first = index - Self.rowsAtFirst
            _firstShownID = State(initialValue: first > rows.startIndex ? rows[first].id : nil)
        } else if timeline.focusedEvent == nil, rows.count > Self.rowsAtFirst {
            _firstShownID = State(initialValue: rows[rows.count - Self.rowsAtFirst].id)
        }
    }
    @State private var composerState = ComposerDraftState()
    private var draft: String {
        get { composerState.draft }
        nonmutating set { composerState.draft = newValue }
    }
    private var draftBinding: Binding<String> {
        Binding(get: { composerState.draft }, set: { composerState.draft = $0 })
    }
    /// Asking when to send what's written (Schedule Message ▸ Custom…).
    @State private var isScheduling = false
    /// The message being replied to, while writing a reply.
    @State private var replyTarget: ReplyPreview?
    /// The row just jumped to from a reply's quote, lit up for a moment.
    @State private var highlightedRow: String?
    /// While the view scrolls to a row just chosen (a pinned message, a reply's original): no
    /// earlier rows are drawn meanwhile.
    @State private var showingRowUntil = Date.distantPast
    /// A row just gone to (`show`), kept in the middle while the rows around it settle: pictures
    /// taking their true shape as they load, earlier rows just drawn. Until the reader scrolls,
    /// or the moment has passed.
    @State private var settling: SettlingRow?

    private struct SettlingRow {
        let id: String
        let since: Date
        let until: Date
    }
    /// Looking for the start of the history (Home), while the server is asked, and whether it has
    /// taken long enough to say so.
    @State private var startTask: Task<Void, Never>?
    @State private var isGoingToStart = false
    /// When the start was gone to.
    @State private var startShown: Date?
    /// The message being looked for after clicking a quote, while older history loads.
    @State private var searchingFor: String?
    /// Images waiting in the composer to be sent.
    @State private var stagedImages: [StagedImage] = []
    /// Other files waiting in the composer to be sent, read from disk as they upload.
    @State private var stagedFiles: [StagedFile] = []
    /// Something about attaching or opening an image that the user should know.
    @State private var imageNotice: String?
    /// What a command typed in the composer came to: what went wrong, or what it shows (/topic).
    @State private var commandNotice: CommandNotice?
    /// A command that asks first, while it asks: leaving, or a change of role that can't be undone.
    @State private var pendingCommand: PendingCommand?
    @State private var isDropTarget = false
    @State private var pasteInterceptor = PasteInterceptor()
    @State private var typeToCompose = TypeToCompose()
    /// Where the rows on screen are; kept out of SwiftUI's state so scrolling doesn't redraw.
    @State private var place = ReadingPlace()
    /// The AppKit table the conversation is in (`ConversationTableSwitch`).
    @State private var tableBox = ConversationTableBox()
    /// What covers the table's top and foot (the banners, the composer).
    @State private var tableInsets = EdgeInsets()
    /// The conversation in an AppKit table rather than SwiftUI's scroll view (`ConversationTableSwitch`).
    private var usesTable: Bool { ConversationTableSwitch.isOn }
    /// Lets a reader's avatar move from one message to another instead of vanishing and
    /// reappearing.
    @Namespace private var receipts
    private static let mostAttachmentsAtOnce = 10
    /// Mentions picked from the suggestions for the message being written.
    private var composedMentions: [ComposedMention] {
        get { composerState.composedMentions }
        nonmutating set { composerState.composedMentions = newValue }
    }
    private var suggestionIndex: Int {
        get { composerState.suggestionIndex }
        nonmutating set { composerState.suggestionIndex = newValue }
    }
    /// Suggestions the user closed with Escape ("@name" or ":name", as `activeQuery` has them);
    /// they stay closed until the user types on.
    private var dismissedQuery: String? {
        get { composerState.dismissedQuery }
        nonmutating set { composerState.dismissedQuery = newValue }
    }
    /// The message being edited in the composer, while one is.
    @State private var editTarget: EditTarget?
    /// What was in the composer when editing began, put back when it ends.
    private var stashedDraft: StashedDraft {
        get { composerState.stashedDraft }
        nonmutating set { composerState.stashedDraft = newValue }
    }
    /// Text just put back in the composer, rather than typed: it doesn't say you're typing.
    private var restoredDraft: String? {
        get { composerState.restoredDraft }
        nonmutating set { composerState.restoredDraft = newValue }
    }
    /// Whether the newest message was being followed when editing began, to go back to it after.
    @State private var followedBeforeEdit = false
    /// Set when editing ends to bring the conversation back to its newest message.
    @State private var returnsToNewest = false
    /// The message the user has asked to delete, while they confirm.
    @State private var pendingDeletion: MessageRow?
    /// Someone about to be ignored, from one of their messages' menu.
    @State private var pendingIgnore: IgnoreRequest?
    /// The message being forwarded, while the room picker is open.
    @State private var forwarding: ForwardRequest?
    /// Whether the pinned banner slides in or out when it comes or goes: not while the room is
    /// still opening.
    @State private var bannerAnimates = false
    /// Focused timeline: whether the message it was opened for has been shown.
    @State private var hasShownFocus = false
    /// Where the room was left, up its history, to open there rather than at the newest
    /// message; until it has.
    @State private var returnSpot: ReadingSpot?
    /// Focused timeline: until when that message stays in the middle as earlier messages load
    /// above it, unless the reader scrolls first.
    @State private var centersFocusUntil: Date?
    /// Paging back through a thread for a message, while it goes on.
    @State private var searchTask: Task<Void, Never>?
    @Environment(\.accountSession) private var account
    @AppSetting(MessageLayout.key) private var chosenLayout = MessageLayout.modern
    @AppSetting(LinkPreviewSettings.enabledKey) private var previewsLinks = true
    @AppSetting(LinkPreviewSettings.encryptedKey) private var previewsLinksWhenEncrypted = false
    @Environment(\.forcedMessageLayout) private var forcedLayout
    @AppSetting(EmojiSize.key) private var emojiSize = EmojiSize.large
    /// Which message shows its hover actions.
    @State private var hoverState = MessageHoverState()
    @Environment(\.controlActiveState) private var windowState
    /// False while this is kept drawn out of sight, another room open or another account shown
    /// (`AccountDetail`, `MainView`): then nothing here is read, and the keyboard and its keys are
    /// the room shown's.
    @Environment(\.isShown) private var isShown
    /// The names' width while it is being dragged; saved for the room when the drag ends.
    @State private var draggedNameWidth: CGFloat?
    /// Whether the composer has the keyboard (`CompatMultilineField.isFocused`).
    @State private var composerFocused = false
    /// What's selected in the composer, as its editor last had it (an empty range: where the
    /// cursor is). Where a mention or an emoji's name is looked for as it's typed. Nil until the
    /// composer has had the keyboard, or once its text changes without it.
    private var composerSelection: NSRange? {
        get { composerState.selection }
        nonmutating set { composerState.selection = newValue }
    }
    /// The composer's own field. The window has one editor that all its fields share, so this
    /// tells the composer's selection apart from another field's.
    @State private var composerField = ComposerFieldRef()
    /// The recording bar, or the recording waiting to be sent, while there's a voice message.
    @FocusState private var voiceFocused: Bool
    @State private var asksToDeleteVoice = false
    private var isHoveringSend: Bool {
        get { composerState.isHoveringSend }
        nonmutating set { composerState.isHoveringSend = newValue }
    }

    /// Whether the newest message is on screen.
    @State private var isAtBottom = true
    /// Where the "New" line is, from what's in view.
    @State private var newLinePlace = NewLinePlace.notDrawn
    /// Older messages are loading, to go to where the new ones start.
    @State private var isLoadingToNew = false
    /// Whether any of the window shows: not behind other windows, on another Space, on a
    /// display that's asleep or a Mac that's locked.
    @State private var isWindowVisible = true
    /// All the way at the end, not only near it (`isAtBottom` allows a few points' slack, so
    /// that the reader nudging the view doesn't stop it following the newest message).
    @State private var isAtEnd = true
    /// The intent to stay on the newest message. Unlike `isAtBottom` it survives a batch of
    /// messages, a reload or a resize pushing the newest one out of view, so the view can follow.
    /// Only the user scrolling away ends it.
    @State private var followsNewest = true
    @State private var input = ScrollInputTracker()
    @State private var readCheck = ReadCheck()
    /// Notices the view scrolling itself over and over, for the log.
    @State private var jumps = JumpCounter()
    /// Whether the top of the loaded history is on screen, which is when to fetch more.
    @State private var historyEdgeVisible = false
    /// The same, without the slack: really in view, so the room doesn't reach the top of it.
    @State private var historyEdgeInView = false
    /// How many times each edge has come on screen (`HistoryTrigger.arrivals`).
    @State private var historyEdgeArrivals = 0
    @State private var bottomArrivals = 0
    private static let bottomID = "timeline-bottom"
    @Environment(\.timelineWidth) private var timelineWidth
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// How the ways back to the newest messages come and go.
    private var jumpTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.7, anchor: .bottomTrailing).combined(with: .opacity)
    }

    /// Whether the conversation is in front of the user: its window the one in front, showing,
    /// and no picture open over it. Messages arriving otherwise (the app in the background,
    /// Settings in front, the Mac locked, a picture being looked at, a sheet over the room) stay
    /// unread until it is.
    private var isInFrontOfUser: Bool {
        isShown && (windowState == .key || DevHooks.assumesActive) && isWindowVisible
            && ImageViewerState.shared.item == nil
    }

    /// The same, from AppKit as things are this moment, for checks made after SwiftUI's own
    /// update (`windowState` is as the view was last drawn).
    private var isInFrontNow: Bool {
        guard isShown, let window = place.scrollView?.window else { return false }
        return (DevHooks.assumesActive || (NSApp.isActive && window.isKeyWindow))
            && window.occlusionState.contains(.visible) && ImageViewerState.shared.item == nil
    }

    private struct ReadTrigger: Equatable {
        let lastRow: String?
        let isAtBottom: Bool
        let isInFrontOfUser: Bool
    }

    private struct HistoryTrigger: Equatable {
        let edgeVisible: Bool
        let finishedRequests: Int
        var shown = 0
        var edgeInView = false
        /// Each time the edge has come on screen, so its coming back is always a change. SwiftUI
        /// may not run the task again for the values it last ran it for, when they changed twice
        /// in one update (a page of messages arriving pushes the edge off just as it's drawn):
        /// scrolled back up to it, the view then never asked for more, its spinner turning for good.
        var arrivals = 0
    }

    /// While following the newest message, a room that doesn't reach the top of the view is
    /// filled until it does, up to this many rows; scrolling up to the top asks for more.
    private static let mostRowsToFill = 80

    /// The first row drawn, when the newest ones are drawn and not all of those loaded. A room
    /// opens with its newest few dozen messages drawn, however many are loaded, since every
    /// row drawn adds to the time it takes to show the room; scrolling up draws more.
    @State private var firstShownID: String?
    private static let rowsAtFirst = 30

    /// The names column (IRC's): as dragged just now, or as the room has it.
    private var nameWidth: CGFloat { draggedNameWidth ?? Self.nameWidth(in: timeline) }

    /// As it was dragged to in the room, or as wide as the names in the conversation need.
    private static func nameWidth(in timeline: RoomTimeline) -> CGFloat {
        IRCNameWidths.shared.width(for: timeline.roomID) ?? timeline.nameColumn.width(hasYours: timeline.putsOwnAtLeft)
    }

    /// Your own name's, at the right.
    private var ownNameWidth: CGFloat { timeline.nameColumn.ownWidth }

    /// A double-click on the edge: back to as wide as the names need, after a drag. The longest
    /// name may need more than the column takes by itself: then as wide as that, and back again.
    private func fitNames() {
        let hasYours = timeline.putsOwnAtLeft
        let all = timeline.nameColumn.width(atMost: IRCNameColumn.widths.upperBound, hasYours: hasYours)
        let isCutOff = all > timeline.nameColumn.width(hasYours: hasYours)
        let widths = IRCNameWidths.shared
        widths.setWidth(isCutOff && widths.width(for: timeline.roomID) != all ? all : nil, for: timeline.roomID)
    }

    /// The rows drawn: from `firstShownID` on, or all of them.
    private var shownRows: ArraySlice<TimelineRow> {
        guard let firstShownID, let start = timeline.rows.firstIndex(where: { $0.id == firstShownID }) else {
            return timeline.rows[...]
        }
        return timeline.rows[start...]
    }

    /// Whether earlier rows are loaded but not drawn.
    private var hasUndrawnRows: Bool { shownRows.startIndex > timeline.rows.startIndex }

    /// Draws the next few dozen earlier rows, keeping the message being read where it is.
    private func drawEarlierRows(_ proxy: ScrollViewProxy) {
        let start = shownRows.startIndex
        guard start > timeline.rows.startIndex else { return }
        let newStart = max(timeline.rows.startIndex, start - Self.rowsAtFirst)
        firstShownID = newStart == timeline.rows.startIndex ? nil : timeline.rows[newStart].id
        // Following the newest message, the view goes back to it whatever is drawn above.
        if !followsNewest { holdReadingPlace(proxy, rowsKeepTheirSize: true) }
    }

    /// Makes sure a row is drawn, drawing it and a few dozen before it if it was among the
    /// undrawn: enough that the top of what's drawn isn't in view once the row is, which would
    /// draw more above it as the view gets there, and move it.
    /// Returns whether anything changed, in which case it is on screen only after the next layout.
    private func drawRow(_ rowID: String) -> Bool {
        guard let index = timeline.rows.firstIndex(where: { $0.id == rowID }),
              index < shownRows.startIndex else { return false }
        let newStart = max(timeline.rows.startIndex, index - Self.rowsAtFirst)
        firstShownID = newStart == timeline.rows.startIndex ? nil : timeline.rows[newStart].id
        return true
    }

    var body: some View { WithPerceptionTracking {
        ScrollViewReader { proxy in WithPerceptionTracking { scrollContent(proxy) } }
        // When a new message arrives, the newest one scrolls into view, or the window comes in
        // front (see `readSoon`, which also hears of the first two in other ways).
        .task(id: ReadTrigger(lastRow: timeline.rows.last?.id, isAtBottom: isAtBottom, isInFrontOfUser: isInFrontOfUser)) {
            readSoon()
        }
        // What arrives while it's watched isn't "New".
        .onChanged(of: isInFrontOfUser && followsNewest, initial: true) { _, watched in
            timeline.setWatched(watched)
        }
        .onAppear {
            restoreDraft()
            // Ready to type in. Not when the room was reached with the arrow keys or a click in the
            // room list, though: the keyboard stays in the list, as a Mac sidebar keeps it, so its
            // row stays highlighted and the arrows carry on through it (typing and ⌘V still land
            // here, by way of `typeToCompose`). Coming back to the account, or a room chosen in Go
            // to Room, goes to the one composer meant (`wantsComposerFocus`), key or click.
            takeKeyboardIfMeant()
            if timeline.threadRoot == nil {
                typeToCompose.focus = { composerFocused = true }
                typeToCompose.placeCursor = { [account, draftKey] editor in
                    // Where it was, but after anything that was selected rather than over it.
                    let left = account?.composerSelections[draftKey].map { NSRange(location: NSMaxRange($0), length: 0) }
                    Self.placeCursor(left, in: editor)
                }
                typeToCompose.takeAttachments = { [pasteInterceptor] in pasteInterceptor.takeAttachments() }
                typeToCompose.pasteText = { pasteFormatted(into: $0) }
                typeToCompose.start()
            }
            input.onInput = { [weak input, tableBox, usesTable] in
                viewWillMove(for: 0.15)
                if usesTable { tableBox.controller.readerMoved(paging: input?.lastKind == "key") }
            }
            timeline.willAddAbove = olderRowsWillArrive()
            input.start()
            pasteInterceptor.onImages = { stage($0) }
            pasteInterceptor.onFiles = { attach($0) }
            pasteInterceptor.onText = { composerEditor.map { pasteFormatted(into: $0) } ?? false }
            pasteInterceptor.start()
            _ = media.uploadLimit       // learn the server's size limit before it is needed
            if timeline.threadRoot == nil, DevHooks.stagesFiles(inRoomNamed: timeline.room.displayName()) {
                DevHooks.didStageImages = true
                attach(DevHooks.stagedImagePaths.map { URL(fileURLWithPath: $0) })
            }
        }
        .onChanged(of: composerFocused, initial: true) {
            pasteInterceptor.isActive = composerFocused
            ComposerFormat.shared.composer(draftKey, isFocused: composerFocused)
            guard composerFocused else { return }
            account?.lastComposer = draftKey
            // The field has the keyboard by now, unless it's still coming: its editor is learned
            // here too, as the first selection in it can come before the focus does.
            DispatchQueue.main.async {
                if let editor = place.scrollView?.window?.firstResponder as? NSTextView { followSelection(in: editor) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSTextView.didChangeSelectionNotification)) { note in
            guard isShown else { return }
            if let editor = note.object as? NSTextView { followSelection(in: editor) }
        }
        .alert(pendingDeletion?.isOwn == false ? "Remove this message?" : "Delete this message?",
               isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }),
               presenting: pendingDeletion) { message in WithPerceptionTracking {
            Button(message.isOwn ? "Delete" : "Remove", role: .destructive) {
                if editTarget?.itemID == message.itemID { finishEdit() }
                Task { await timeline.delete(message.itemID) }
            }
            Button("Cancel", role: .cancel) {}
        } } message: { _ in
            Text("It will be removed for everyone in the room. This can’t be undone.")
        }
        .ignoreQuestion($pendingIgnore, account: account)
        .sheet(item: $forwarding) { request in WithPerceptionTracking {
            if let account {
                ForwardSheet(account: account, request: request)
            }
        } }
        .background { WindowReader { typeToCompose.window = $0 } }
        .background { InputArea(tracker: input) }
        // Images dragged anywhere over the conversation land in the composer.
        .onDrop(of: ImageDrop.types, isTargeted: $isDropTarget) { providers in
            Task {
                let dropped = await ImageDrop.sources(from: providers)
                stage(dropped.images)
                attach(dropped.files)
            }
            return true
        }
        .overlay {
            if isDropTarget { DropTargetOverlay() }
        }
        .animation(.easeOut(duration: 0.12), value: isDropTarget)
        .onDisappear {
            ComposerFormat.shared.composer(draftKey, isFocused: false)
            keepDraft()
            // The room's own conversation opens here again, if it was up its history.
            if room != nil { account?.keepReadingSpot(readingSpot, for: timeline.roomID) }
            searchTask?.cancel()
            stopGoingToStart()
            input.letGo()
            pasteInterceptor.letGo()
            typeToCompose.letGo()
            AudioPlayback.shared.stop(owner: timeline)
            VideoPlayback.shared.stop(owner: timeline)
            PlayingLinkVideo.shared.stop(owner: timeline)
            // A recording going on here stops and waits here, for coming back to, and the room
            // list says it's waiting.
            let key = draftKey
            let account = account
            Task {
                await VoiceRecorder.shared.stop(key)
                account?.voiceRecordingChanged(forDraftKey: key)
            }
            timeline.setTyping(false)
            timeline.setWatched(false)
            timeline.wentOutOfSight()
            let timeline = timeline
            Task { await timeline.leave() }
        }
        // Another room opened, or another account shown, this kept drawn out of sight
        // (`AccountDetail`, `MainView`): left as a room is left, and back as it was when shown
        // again, the composer taking the keyboard as on opening a room.
        .onChanged(of: isShown) { _, shown in
            if shown { cameBackIntoSight() } else { wentOutOfSight() }
            if shown { timeline.cameIntoSight() } else { timeline.wentOutOfSight() }
        }
    } }

    /// What the scroll view reader holds: kept apart from `body`, where the compiler, with
    /// macOS 13's tracking around it, can't work out its type in time.
    @ViewBuilder private func scrollContent(_ proxy: ScrollViewProxy) -> some View {
            // macOS 13 works out what's in view from the scroll view's size (Compat.swift).
            conversation(proxy)
            // Under the banners, over the part of the conversation in view: with a panel beside
            // it, the conversation runs on under the panel.
            .overlay(alignment: .topLeading) {
                VStack(spacing: 0) {
                    if isGoingToStart { GoingToStartPill() }
                    newMessagesAbove(proxy)
                    newThreadReplies
            }
                .frame(width: messagesWidth)
            }
            .modifier(NewMessagesWatch(live: room?.live, isLive: timeline.isLive, isShown: isShown, place: newLinePlace,
                                       isInFront: isInFrontOfUser) {
                // Around an older message: back to the room as it is now, whose view goes there.
                guard timeline.isLive else { return room?.returnToLive() ?? () }
                room?.live.isAskedForNew = false
                // After the view has settled on its newest message.
                DispatchQueue.main.async { goToNew(proxy) }
            })
            .modifier(ConversationKeysWatch(timeline: room?.live ?? timeline, isThread: room == nil, field: composerField,
                                       isShown: isShown, page: page) { go(to: $0, proxy) })
            .safeAreaInset(edge: .top, spacing: 0) {
                VStack(spacing: 0) {
                    if let room, room.isMarkedUnread {
                        MarkedUnreadBar(markRead: room.markRead)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    pinnedBanner(proxy)
                }
                .animation(.snappy(duration: 0.25), value: room?.isMarkedUnread)
                .compatOnGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    let changed = height != place.topInset
                    place.topInset = height
                    // A banner arriving (the room's pins load a moment after it opens; the
                    // marked-unread bar) makes the view shorter: back to the very end, once
                    // it has settled.
                    guard changed, followsNewest else { return }
                    for delay in [0.0, 0.3] {
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                            if followsNewest { jump(proxy, to: Self.bottomID, anchor: .bottom) }
                        }
                    }
                }
            }
            // Slides in when a message is pinned while the room is open; just there when the room
            // opens with pins already.
            .animation(bannerAnimates ? .snappy(duration: 0.25) : nil, value: pinnedMessages.isEmpty)
            // The message being edited stays in sight: Up arrow can reach one scrolled away, and
            // the editing bar, as the composer grows, can push one at the edge out of view.
            .onChanged(of: editTarget?.itemID) { _, itemID in
                guard let itemID else { return }
                // Once the composer has grown.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    guard editTarget?.itemID == itemID,
                          let row = timeline.rows.first(where: { $0.message?.itemID == itemID }),
                          !(usesTable ? tableBox.controller.isFullyVisible(row.id) : place.isFullyVisible(row.id)) else { return }
                    if row.id == timeline.rows.last(where: \.isMessage)?.id {
                        // The newest message: the end of the conversation shows it.
                        scrollToBottom(proxy)
                    } else {
                        followsNewest = false
                        viewWillMove(for: 0.4)
                        if usesTable {
                            tableJump(to: row.id, anchor: .bottom, animated: true)
                        } else {
                            withAnimation(.snappy(duration: 0.3)) { proxy.scrollTo(row.id, anchor: .bottom) }
                        }
                    }
                }
            }
            // Done editing, having started at the newest message: back there, once the composer
            // has shrunk again.
            .onChanged(of: returnsToNewest) { _, returns in
                guard returns else { return }
                returnsToNewest = false
                scrollToBottom(proxy)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    if followsNewest { jump(proxy, to: Self.bottomID, anchor: .bottom) }
                }
            }
            // Asked for from elsewhere (the pinned messages in the side panel): through the room's
            // live timeline, so it reaches whichever view of the room is on screen.
            // Also when this view has only just appeared, sent back here to show one.
            .onChanged(of: (room?.live ?? timeline).requestedJump, initial: true) { _, eventID in
                guard let eventID else { return }
                (room?.live ?? timeline).requestedJump = nil
                // After the view has settled on its newest message.
                DispatchQueue.main.async { jump(to: eventID, proxy) }
            }
            .onChanged(of: timeline.rows.last?.id) { previousLast, _ in
                readSoon()
                // The first content, or a new message while following the newest.
                guard timeline.focusedEvent == nil else { return }
                if previousLast == nil {
                    // Messages that arrive after the room is on screen are drawn only the newest
                    // few dozen at first too, as those already loaded are (see `init`).
                    let rows = timeline.rows
                    if firstShownID == nil, rows.count > Self.rowsAtFirst {
                        firstShownID = rows[rows.count - Self.rowsAtFirst].id
                    }
                    TimelineLog.log.notice("First \(rows.count) rows arrived, \(shownRows.count) drawn")
                }
                if previousLast == nil || followsNewest {
                    scrollToBottom(proxy)
                    // The first rows arriving all at once is when the view can land short.
                    if previousLast == nil { settleOnNewest(proxy) }
                }
            }
            // A view around an older message opens on that message, lit up.
            .onChanged(of: timeline.rows.count, initial: true) {
                // Or at the room's very start, whatever is there, nothing lit up.
                if timeline.isAtStart, !hasShownFocus, !timeline.rows.isEmpty {
                    hasShownFocus = true
                    DispatchQueue.main.async { showStart(proxy) }
                    return
                }
                guard let focus = timeline.focusedEvent, !hasShownFocus,
                      let row = timeline.rows.first(where: { $0.eventID == focus }) else { return }
                hasShownFocus = true
                // Back where the room was left: as it was, nothing lit up.
                if let spot = returnSpot, spot.eventID == focus {
                    returnSpot = nil
                    DispatchQueue.main.async { returnToSpot(row.id, top: spot.top, proxy) }
                    return
                }
                centersFocusUntil = Date().addingTimeInterval(2)
                DispatchQueue.main.async { show(row.id, proxy, animated: false) }
            }
            // The stretch the room was left at couldn't be loaded (offline, say): the room as it
            // is now, then, rather than an empty view.
            .onChanged(of: timeline.error) { _, error in
                if error != nil, returnSpot != nil, timeline.focusedEvent != nil, timeline.rows.isEmpty {
                    room?.returnToLive()
                }
                // Nor the room's start: as far back as is loaded, then.
                if error != nil, timeline.isAtStart, timeline.rows.isEmpty, let room {
                    room.live.requestedEnd = .startOfLoaded
                    room.returnToLive()
                }
            }
            .task {
                try? await Task.sleep(seconds: 1)
                bannerAnimates = true
            }
            .onAppear {
                if isShown { timeline.cameIntoSight() }
                // Opened again after being marked unread: read as usual from here.
                if timeline.isLive { timeline.holdsUnread = false }
                if room?.hasUnread == true { timeline.openedUnread() }
                if timeline.threadRoot == nil { PerfLog.markDrawn("room on screen, \(shownRows.count) of \(timeline.rows.count) rows drawn") }
                TimelineLog.log.notice("Opened a \(timeline.threadRoot == nil ? "room" : "thread", privacy: .public) with \(timeline.rows.count) rows loaded")
                timeline.returnSpot = nil
                if timeline.focusedEvent != nil {
                    followsNewest = false
                } else if let spot = returnSpot, let row = timeline.rows.last(where: { $0.eventID == spot.eventID }) {
                    returnSpot = nil
                    returnToSpot(row.id, top: spot.top, proxy)
                } else if !timeline.rows.isEmpty {
                    returnSpot = nil
                    scrollToBottom(proxy)
                }
            }
            .compatOnGeometryChange(for: CGFloat.self, of: \.size.height) { place.viewport = $0 }
            .onChanged(of: messagesWidth) { old, new in
                if isShown, old != nil, old != new { messagesWillRewrap(proxy) }
            }
            .onChanged(of: timeline.prependCount) {
                defer {
                    if AppEnvironment.isDev, timeline.threadRoot == nil {
                        print("DEV_TIMELINE_PREPEND rows=\(timeline.rows.count) drawn=\(shownRows.count) following=\(followsNewest) atTop=\(historyEdgeVisible)")
                        fflush(stdout)
                    }
                    // Not asked for here (the view isn't at its top): something else loaded the
                    // room's history (an indexing pass, the SDK's own), which can slow the room.
                    if !historyEdgeVisible, timeline.threadRoot == nil, timeline.focusedEvent == nil {
                        TimelineLog.log.notice("Older messages arrived above the open room unasked: \(timeline.rows.count, privacy: .public) rows loaded, \(shownRows.count, privacy: .public) drawn, following newest \(followsNewest, privacy: .public)")
                    }
                }
                // Older messages were added above. Unless the view is at its top, where they were
                // asked for, they came on their own (the SDK fetches history in the background,
                // for search) and aren't drawn until scrolled to, so the room doesn't grow and
                // slow down for them. Only the rows that just arrived; those drawn stay drawn.
                if timeline.focusedEvent == nil, firstShownID == nil, followsNewest || !historyEdgeVisible,
                   let previousFirst = timeline.prependAnchorID {
                    firstShownID = previousFirst
                }
                // While following the newest message, stay there; otherwise stay on the message
                // being read, wherever it is in the view.
                if followsNewest {
                    scrollToBottom(proxy)
                } else if let start = startShown, Date() < start.addingTimeInterval(3), !input.hasInput(since: start) {
                    // Gone to the start, and there was more before it: on to that.
                    DispatchQueue.main.async { showStart(proxy) }
                } else if let until = centersFocusUntil, Date() < until, !input.isRecent,
                          let focus = timeline.focusedEvent,
                          let row = timeline.rows.first(where: { $0.eventID == focus }) {
                    // Still settling on the message it was opened for: keep that in the middle.
                    DispatchQueue.main.async { jump(proxy, to: row.id, anchor: .center) }
                } else {
                    holdReadingPlace(proxy, rowsKeepTheirSize: true)
                }
            }
            // Fetches history while its top edge is on screen, again after each request finishes.
            .task(id: HistoryTrigger(edgeVisible: historyEdgeVisible, finishedRequests: timeline.historyRequests,
                                     shown: shownRows.count, edgeInView: historyEdgeInView,
                                     arrivals: historyEdgeArrivals)) {
                // Step after step while the edge stays on screen: what one step draws or loads can
                // leave it there (a short thread, all of it in view), and SwiftUI doesn't always
                // run this again for the change, which left the spinner turning with nothing asked.
                while historyEdgeVisible, !Task.isCancelled {
                    // What was just drawn or loaded takes its place first. Asked again before the
                    // layout caught up, the edge would still look in view, and a room opening with
                    // a few messages loaded would draw a hundred or more, scrolling itself all the
                    // while.
                    try? await Task.sleep(milliseconds: 120)
                    guard !Task.isCancelled, historyEdgeVisible else { return }
                    // Filling a room that doesn't reach the top of the view: only while the edge
                    // is really in view, and only so far. The reader scrolling up to it asks for
                    // more, a little before it's reached.
                    if followsNewest, timeline.focusedEvent == nil {
                        guard historyEdgeInView, shownRows.count < Self.mostRowsToFill else { return }
                    }
                    // Not while the view is on its way to a message just chosen: rows drawn above
                    // it then would move it from under the view as it gets there.
                    let wait = showingRowUntil.timeIntervalSinceNow
                    if wait > 0 {
                        try? await Task.sleep(seconds: wait)
                        guard !Task.isCancelled, historyEdgeVisible else { return }
                    }
                    if hasUndrawnRows {
                        // Already loaded: drawn at once, no need to ask the server.
                        drawEarlierRows(proxy)
                    } else if timeline.hasMoreHistory {
                        await timeline.loadOlder()
                    } else {
                        return
                    }
                }
            }
            // A view around an older message fills in newer ones as its end comes into sight.
            .task(id: HistoryTrigger(edgeVisible: isAtBottom, finishedRequests: timeline.newerRequests,
                                     arrivals: bottomArrivals)) {
                // As many as it takes for the end to leave the view, as history is above.
                while timeline.focusedEvent != nil, isAtBottom, timeline.hasMoreNewer, !Task.isCancelled {
                    await timeline.loadNewer()
                    // The newer messages take their place before the end is looked at again.
                    try? await Task.sleep(milliseconds: 120)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                // Each fades in growing a little (only fading, with Reduce Motion), and out again.
                ZStack(alignment: .bottomTrailing) {
                if timeline.focusedEvent != nil, let room {
                    // Looking at an older stretch of the room: the way back to now.
                    Button(action: room.returnToLive) {
                        Label("Jump to Latest", systemImage: "arrow.down")
                            .font(.callout.weight(.medium))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(.regularMaterial, in: Capsule())
                            .overlay { Capsule().strokeBorder(.separator) }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                    .help("Back to the newest messages")
                    .transition(jumpTransition)
                } else if !isAtBottom, !followsNewest, !timeline.rows.isEmpty {
                    Button {
                        scrollToBottom(proxy)
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 30, height: 30)
                            .background(.regularMaterial, in: Circle())
                            .overlay { Circle().strokeBorder(.separator) }
                    }
                    .buttonStyle(.plain)
                    .padding(12)
                    .help("Jump to latest")
                    .accessibilityLabel("Jump to Latest")
                    .transition(jumpTransition)
                }
                }
                .animation(.snappy(duration: 0.2), value: timeline.focusedEvent != nil)
                .animation(.snappy(duration: 0.2), value: !isAtBottom && !followsNewest)
            }
            .overlay {
                if timeline.isLoading { ProgressView() }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    // Someone's identity changed: said over the composer, before anything is sent.
                    if let warning = identityWarning {
                        IdentityWarningBar(warning: warning, account: account)
                            .id(warning.userID)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    ComposerHost {
                        composer(proxy)
                    }
                }
                .animation(.snappy(duration: 0.2), value: identityWarning?.userID)
                .compatOnGeometryChange(for: CGFloat.self, of: \.size.height) { place.bottomInset = $0 }
            }
            // The window coming to the front, or back into view (the Mac unlocked, the display
            // awake): what arrived meanwhile is read if the room is at its newest message.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
                guard let window = note.object as? NSWindow, window === place.scrollView?.window else { return }
                cameToFront(proxy)
            }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
                guard let window = note.object as? NSWindow, window === place.scrollView?.window else { return }
                let visible = window.occlusionState.contains(.visible)
                if visible != isWindowVisible { isWindowVisible = visible }
                if visible { cameToFront(proxy) }
            }
    }

    /// The composer takes the keyboard, as the room comes up, unless the room was reached with the
    /// arrow keys or a click in the room list (see `onAppear`); or, coming back to the account or
    /// a room chosen in Go to Room, if it's the one meant (`wantsComposerFocus`).
    private func takeKeyboardIfMeant() {
        let wanted = account?.composerToFocus
        let event = NSApp.currentEvent
        let takesKeyboard = wanted.map { $0 == draftKey }
            ?? (event?.type != .keyDown && !Self.isClickInRoomList(event))
        guard takesKeyboard else { return }
        composerFocused = true
        // A click elsewhere can leave the keyboard where it was for a moment.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { composerFocused = true }
        // A draft put back is carried on with where it was left, not typed over: a field
        // taking the keyboard selects all it holds.
        if !draft.isEmpty {
            let left = account?.composerSelections[draftKey]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { putCursorBack(left) }
        }
    }

    /// Out of sight, kept drawn: what leaving the room does (`onDisappear`), but for what only
    /// its view going for good needs.
    private func wentOutOfSight() {
        stopGoingToStart()
        composerFocused = false
        ComposerFormat.shared.composer(draftKey, isFocused: false)
        // The room list says what was being written.
        keepDraft()
        input.stop()
        pasteInterceptor.stop()
        typeToCompose.stop()
        AudioPlayback.shared.stop(owner: timeline)
        VideoPlayback.shared.stop(owner: timeline)
        PlayingLinkVideo.shared.stop(owner: timeline)
        // A recording going on here stops and waits here, for coming back to, and the room list
        // says it's waiting.
        let key = draftKey
        let account = account
        Task {
            await VoiceRecorder.shared.stop(key)
            account?.voiceRecordingChanged(forDraftKey: key)
        }
        timeline.setTyping(false)
        timeline.setWatched(false)
        // Read to the end, the "New" line moves to the end.
        let timeline = timeline
        Task { await timeline.leave() }
    }

    /// Back in sight, as it was left.
    private func cameBackIntoSight() {
        if room?.hasUnread == true { timeline.openedUnread() }
        restoreDraft()
        input.start()
        pasteInterceptor.start()
        if timeline.threadRoot == nil { typeToCompose.start() }
        takeKeyboardIfMeant()
    }

    /// The conversation: the AppKit table, or in Huddle Dev with HUDDLE_DEV_SCROLL_VIEW, SwiftUI's
    /// scroll view as it was.
    @ViewBuilder private func conversation(_ proxy: ScrollViewProxy) -> some View {
        if usesTable {
            tableConversation(proxy)
        } else {
            scrollConversation(proxy)
        }
    }

    @ViewBuilder private func scrollConversation(_ proxy: ScrollViewProxy) -> some View {
        ViewportReader { viewport in
        ScrollView {
            // Not lazy on purpose. A lazy stack only estimates the height of rows it hasn't
            // drawn, so scrolling to the newest message lands in the wrong place, gets
            // corrected a frame later (flicker), and sometimes leaves the view blank.
            VStack(alignment: .leading, spacing: 0) {
                if timeline.hasMoreHistory || hasUndrawnRows, !timeline.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(12)
                        .compatOnGeometryChange(for: Bool.self, of: { Self.isOnScreen($0, viewport: viewport) }) { historyEdgeChanged(onScreen: $0) }
                        .compatOnGeometryChange(for: Bool.self, of: { Self.isInView($0, viewport: viewport) }) { historyEdgeInView = $0 }
                }
                ForEach(shownRows) { row in WithPerceptionTracking {
                    TimelineRowView(row: row, timeline: timeline, media: media, actions: messageActions(proxy),
                                    isHighlighted: row.id == highlightedRow,
                                    editingItem: editTarget?.itemID,
                                    searchingFor: searchingFor,
                                    receipts: receipts)
                        .equatable()
                        .id(row.id)
                        .compatOnGeometryChange(for: CGRect?.self, of: { proxy in
                            guard let visible = ScrollSpace.visibleBounds(proxy, viewport: viewport) else { return nil }
                            let frame = proxy.frame(in: .local)
                            return visible.intersects(frame) ? frame.offsetBy(dx: 0, dy: -visible.minY) : nil
                        }) { frame in
                            place.rows[row.id] = frame
                            if row.id == place.anchor?.id { readingRowMoved(proxy) }
                        }
                    if row.id == threadRootRowID {
                        RepliesDivider(count: replyCount)
                    }
                } }
                // Reminders come due in the room, under its newest message, only for you; not
                // in a thread's panel, or history far back from it (DueReminderCards).
                if let account, room?.live === timeline {
                    DueReminderCards(account: account, roomID: timeline.roomID)
                }
                // Under the newest message, like the next one on its way. Only for someone
                // who shares their own typing, as in most messaging apps.
                if account?.sharesTyping ?? true, !timeline.typists.isEmpty {
                    TypingRow(typists: timeline.typists, isOneToOne: timeline.isOneToOne)
                        .padding(.top, 6)
                }
                // The very last thing in the scroll view, with nothing below it: scrolling to it
                // is scrolling to the end. The gap under the newest message sits above it.
                Color.clear
                    .frame(height: 8)
                Color.clear
                    .frame(height: 1)
                    .background { ScrollViewProbe(place: place) }
                    .id(Self.bottomID)
                    .compatOnGeometryChange(for: EndPlace.self, of: { Self.endPlace($0, viewport: viewport) }) { endChanged($0, proxy) }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .overlay(alignment: .topLeading) {
                if layout == .irc {
                        // The messages re-wrap for the new width: keep the one being read in place.
                    NameColumnHandle(width: nameWidth, dragged: $draggedNameWidth, fit: {
                        fitNames()
                        messagesWillRewrap(proxy)
                    }) { width in
                        IRCNameWidths.shared.setWidth(width, for: timeline.roomID)
                        messagesWillRewrap(proxy)
                    }
                    .offset(x: nameColumnEdge)
                }
            }
            .environment(\.messageLayout, layout)
            .environment(\.emojiSize, emojiSize)
            .environment(\.mediaLoader, media)
            .environment(\.ircNameWidth, nameWidth)
            .environment(\.ircOwnNameWidth, ownNameWidth)
            .environment(\.messageHover, hoverState)
            .environment(\.messageOpenings, timeline.openings)
            .environment(\.showsLinkPreviews, showsLinkPreviews)
            .environment(\.readingPlace, place)
            // A popover of the window's own (an emoji picker) leaves it active, not inactive.
            .onChanged(of: windowState, initial: true) { _, state in
                hoverState.isWindowActive = state != .inactive || DevHooks.assumesActive
            }
            // Laid out at the width the timeline is heading for, not at each width it passes
            // through on the way: as the thread panel opens or closes, the messages re-wrap
            // once, at the start, instead of again and again as the conversation narrows,
            // each time jolting everything above the newest message.
            .modifier(LaidOutAtWidth(width: messagesWidth))
            // Rows keep changing height after they first appear: messages decrypt, reactions
            // and thread summaries arrive, more batches load. Whenever the content's height
            // changes while following the newest message, go back to the end.
            .compatOnGeometryChange(for: CGFloat.self, of: { $0.size.height.rounded() }) { _ in
                if let settling, Date() < settling.until, !input.hasInput(since: settling.since) {
                    // Back to the middle, once this layout has taken its place.
                    DispatchQueue.main.async { recentre(proxy) }
                } else if followsNewest {
                    jump(proxy, to: Self.bottomID, anchor: .bottom)
                    settleOnNewest(proxy)
                } else if place.heldRow != nil {
                    restoreReadingPlace(proxy)
                } else {
                    place.contentChanged = Date()
                    keepReadingPlace(proxy)
                }
            }
        }
        .coordinateSpace(name: ScrollSpace.name)
        }
        // A room opens at its newest message. A thread starts at its root message, so a short
        // one sits under the header; a long one is then scrolled to its newest reply.
        .startsScrolled(at: timeline.threadRoot == nil && timeline.focusedEvent == nil ? .bottom : .top)
        .modifier(NewestMessageHold(isOn: followsNewest))
    }

    /// The conversation in an AppKit table: the same rows, the place kept by the table
    /// (`ConversationTableController`) rather than by scrolling SwiftUI's view after each change.
    private func tableConversation(_ proxy: ScrollViewProxy) -> some View {
        let controller = tableBox.controller
        return ConversationTableHost(box: tableBox, controller: controller, items: { conversationItems },
                                     itemsRevision: conversationItemsRevision, width: messagesWidth ?? 0,
                                     insets: NSEdgeInsets(top: tableInsets.top + 8, left: 0,
                                                          bottom: tableInsets.bottom + 8, right: 0),
                                     nameColumnEdge: layout == .irc
                                         ? nameColumnEdge...(nameColumnEdge + NameColumnHandle.width) : nil,
                                     configuration: rowConfiguration, followsNewest: followsNewest,
                                     alignsToBottom: timeline.threadRoot == nil && timeline.focusedEvent == nil) { item in
            conversationItemView(item, proxy)
        }
        // Under the banners and the composer, as a scroll view runs on under them; told how
        // much of it they cover.
        .ignoresSafeArea(.container, edges: .vertical)
        .compatOnGeometryChange(for: EdgeInsets.self, of: { $0.safeAreaInsets }) { tableInsets = $0 }
        .overlay(alignment: .topLeading) {
            if layout == .irc {
                NameColumnHandle(width: nameWidth, dragged: $draggedNameWidth, fit: fitNames) { width in
                    IRCNameWidths.shared.setWidth(width, for: timeline.roomID)
                }
                .offset(x: nameColumnEdge)
            }
        }
        // A popover of the window's own (an emoji picker) leaves it active, not inactive.
        .onChanged(of: windowState, initial: true) { _, state in
            hoverState.isWindowActive = state != .inactive || DevHooks.assumesActive
        }
        .onAppear {
            controller.onEndChange = { end in endChanged(end.place, proxy) }
            controller.onNewLineChange = { newLinePlace = $0 }
            controller.onHistoryEdgeChange = { onScreen, inView in
                historyEdgeChanged(onScreen: onScreen)
                historyEdgeInView = inView
            }
            controller.hasMoreNewer = { [weak timeline] in timeline.map { $0.focusedEvent != nil && $0.hasMoreNewer } ?? false }
            controller.onPageGoingOn = { [weak input] in input?.paged(towardNewest: $0) }
            controller.rowOpening.willChange = { id, opens in rowWillOpen(id, opens) }
            controller.comesIn = { [timeline] item in item.rowIDs.contains { timeline.justSent.contains($0) } }
            controller.hoverBars = { [hoverState] in hoverState.bars }
            controller.onPointerOrRowsMoved = { [hoverState] in hoverState.resolveSoon() }
            hoverState.locate = { [weak controller] in controller?.messagePointedAt(active: $0, bars: $1) }
            controller.estimate = { [timeline] item, width in
                Self.estimatedHeight(of: item, width: width, in: timeline)
            }
            controller.receiptsContent = { [media] layout in AnyView(ReceiptsLayer(layout: layout, media: media)) }
            place.scrollView = controller.scrollView
            if AppEnvironment.isDev { DevHooks.conversationScrollView = controller.scrollView }
        }
    }

    /// Where the handle for the names' width starts, across the rows, in the IRC layout: between
    /// the names and the words.
    private var nameColumnEdge: CGFloat {
        ConversationTableController.margin + IRCColumns.words(names: nameWidth) - (IRCColumns.gap + NameColumnHandle.width) / 2
    }

    /// Cheap token summarizing every input to `conversationItems`, while touching `timeline.rows`
    /// and `timeline.typists` so SwiftUI Observation tracks them without building `[ConversationItem]`
    /// on non-row updates.
    private var conversationItemsRevision: AnyHashable {
        _ = timeline.rows.count
        _ = timeline.typists.count
        return [
            AnyHashable(timeline.rowsRevision),
            AnyHashable(firstShownID ?? ""),
            AnyHashable(timeline.hasMoreHistory),
            AnyHashable(timeline.isLoading),
            AnyHashable(account != nil && room?.live === timeline),
            AnyHashable(account?.sharesTyping ?? true),
            AnyHashable(timeline.typistsRevision),
            AnyHashable(layout),
            layout == .irc ? linesRevision : 0,
        ]
    }

    /// The same, for which messages share a row in the IRC layout (`IRCLineFit`).
    private var linesRevision: AnyHashable {
        [AnyHashable(messagesWidth ?? 0), AnyHashable(nameWidth), AnyHashable(ownNameWidth), AnyHashable(emojiSize),
         AnyHashable(timeline.isOneToOne), AnyHashable(timeline.putsOwnAtLeft),
         AnyHashable(showsLinkPreviews), AnyHashable(timeline.hiddenMedia), AnyHashable(timeline.hiddenPreviews)]
    }

    /// What the table shows, top to bottom.
    private var conversationItems: [ConversationItem] {
        var items: [ConversationItem] = []
        if timeline.hasMoreHistory || hasUndrawnRows, !timeline.isLoading { items.append(.historyEdge) }
        let rootID = threadRootRowID
        let shown = PictureBurst.items(for: timeline.rows, from: shownRows.startIndex, alone: rootID)
        if layout == .irc {
            // Not where the messages aren't one after another (the pinned ones).
            let fit = IRCLineFit(timeline: timeline, width: timeline.isPinnedList || rootID != nil ? 0 : messagesWidth ?? 0,
                                 names: nameWidth, ownName: ownNameWidth, emojiSize: emojiSize,
                                 showsLinkPreviews: showsLinkPreviews)
            for item in fit.lines(shown) {
                switch item {
                case .line(let line): items.append(.line(line))
                case .row(let row, let isRuled): items.append(.row(row, isRuled: isRuled))
                }
                if let rootID, items.last?.id == rootID { items.append(.repliesDivider(count: replyCount)) }
            }
        } else {
            for item in shown {
                switch item {
                case .burst(let burst): items.append(.pictures(burst, in: layout))
                case .row(let row): items.append(.row(row))
                }
                if let rootID, items.last?.id == rootID { items.append(.repliesDivider(count: replyCount)) }
            }
        }
        if account != nil, room?.live === timeline { items.append(.reminders) }
        if account?.sharesTyping ?? true, !timeline.typists.isEmpty { items.append(.typing(timeline.typists)) }
        return items
    }

    /// What changes how every row in view is drawn.
    private var rowConfiguration: AnyHashable {
        let editing = editTarget.map { String(describing: $0.itemID) } ?? ""
        var parts = [highlightedRow ?? "", editing, searchingFor ?? "", "\(layout)", "\(emojiSize)", "\(showsLinkPreviews)"]
        if layout == .irc { parts += ["\(nameWidth)", "\(ownNameWidth)", "\(timeline.isOneToOne)", "\(timeline.putsOwnAtLeft)"] }
        return parts
    }

    /// The layout messages are drawn in here.
    private var layout: MessageLayout { forcedLayout ?? chosenLayout }

    /// Whether messages' links get previews here: as Settings has it for a room that's
    /// encrypted, or one that isn't (`LinkPreviewSettings`).
    private var showsLinkPreviews: Bool {
        // A room not (yet) in the account's list counts as encrypted, to be safe.
        let encrypted = account?.summary(of: timeline.roomID)?.isEncrypted ?? true
        return LinkPreviewSettings.shows(enabled: previewsLinks, inEncryptedRooms: previewsLinksWhenEncrypted,
                                         inEncryptedRoom: encrypted)
    }

    /// Opens a message's picture in the viewer, which goes on to those sent with it, one after
    /// another; but not to any hidden on this Mac.
    private func openImage(_ image: ImageAttachment, of message: MessageRow, placeholder: NSImage?) {
        guard let eventID = message.eventID, message.sendState == nil else {
            return ImageViewerState.shared.open(image, media: media, placeholder: placeholder)
        }
        ImageViewerState.shared.open(image, media: media, placeholder: placeholder, id: eventID,
                                     hide: { [timeline] in timeline.setMediaHidden(true, eventID) }) { [timeline] in
            PictureBurst.messages(around: eventID, in: timeline.rows).compactMap { message in
                guard let id = message.eventID, message.sendState == nil, case .image(let image) = message.body,
                      id == eventID || !timeline.hiddenMedia.contains(id) else { return nil }
                return .init(id: id, image: image, hide: { timeline.setMediaHidden(true, id) })
            }
        }
    }

    /// What a message's menu and buttons do here.
    private func messageActions(_ proxy: ScrollViewProxy) -> MessageActions {
        MessageActions(openThread: onOpenThread,
                       reply: { startReply(to: $0) },
                       showOriginal: { showOriginal($0, proxy) },
                       openImage: { openImage($1, of: $0, placeholder: $2) },
                       edit: { startEdit($0) },
                       delete: { askToDelete($0) },
                       forward: { startForward($0) },
                       ignore: { pendingIgnore = IgnoreRequest(userID: $0.sender, name: $0.senderName) },
                       remind: { setReminder(for: $0, at: $1) },
                       remindAtTime: { askReminderTime(for: $0) })
    }

    /// The message lit up, if it's one of these; and the one being edited.
    private func highlighted(in rows: [TimelineRow]) -> String? {
        highlightedRow.flatMap { id in rows.contains { $0.id == id } ? id : nil }
    }

    private func edited(in rows: [TimelineRow]) -> String? {
        editTarget.flatMap { target in rows.first { $0.message?.itemID == target.itemID }?.id }
    }

    /// One item's view, in its cell of the table.
    private func conversationItemView(_ item: ConversationItem, _ proxy: ScrollViewProxy) -> AnyView {
        let view: AnyView
        switch item {
        case .historyEdge:
            view = AnyView(ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(12))
        case .row(let row, _):
            view = AnyView(TimelineRowView(row: row, timeline: timeline, media: media, actions: messageActions(proxy),
                                           isHighlighted: row.id == highlightedRow,
                                           editingItem: editTarget?.itemID,
                                           searchingFor: searchingFor,
                                           receipts: receipts)
                .equatable())
        case .pictures(let burst, _):
            view = AnyView(PicturesRow(burst: burst, timeline: timeline, media: media, actions: messageActions(proxy),
                                       highlightedRow: highlighted(in: burst.rows), editingRow: edited(in: burst.rows),
                                       searchingFor: searchingFor,
                                       receipts: receipts)
                .equatable())
        case .line(let line):
            let rows = line.first.rows + line.answers
            view = AnyView(IRCLineView(line: line, timeline: timeline, media: media, actions: messageActions(proxy),
                                       highlightedRow: highlighted(in: rows), editingRow: edited(in: rows),
                                       searchingFor: searchingFor,
                                       receipts: receipts)
                .equatable())
        case .repliesDivider(let count):
            view = AnyView(RepliesDivider(count: count))
        case .reminders:
            view = account.map { AnyView(DueReminderCards(account: $0, roomID: timeline.roomID)) } ?? AnyView(EmptyView())
        case .typing(let typists):
            view = AnyView(TypingRow(typists: typists, isOneToOne: timeline.isOneToOne).padding(.top, 6))
        }
        return AnyView(view
            .background(alignment: .top) { if item.isRuled { IRCRule() } }
            .padding(.horizontal, ConversationTableController.margin)
            .environment(\.messageLayout, layout)
            .environment(\.emojiSize, emojiSize)
            .environment(\.mediaLoader, media)
            .environment(\.ircNameWidth, nameWidth)
            .environment(\.ircOwnNameWidth, ownNameWidth)
            .environment(\.messageHover, hoverState)
            .environment(\.messageOpenings, timeline.openings)
            .environment(\.rowOpening, tableBox.controller.rowOpening)
            .environment(\.showsLinkPreviews, showsLinkPreviews)
            // The table keeps the place itself as pictures take their size.
            .environment(\.readingPlace, nil))
    }

    /// A guess at an item's height before it has been drawn, close enough that the scroll bar
    /// and a jump far back are about right; the row being read is put back in place as each
    /// row tells its own.
    private static func estimatedHeight(of item: ConversationItem, width: CGFloat, in timeline: RoomTimeline) -> CGFloat {
        switch item {
        case .historyEdge: return 40
        case .repliesDivider: return 32
        case .reminders: return 1
        case .typing: return 30
        case .pictures(let burst, let layout):
            return PicturesRow.estimatedHeight(of: burst, layout: layout, width: width,
                                               names: nameWidth(in: timeline), ownNames: timeline.nameColumn.ownWidth, in: timeline)
        case .line(let line):
            return IRCLineView.estimatedHeight(of: line, width: width, names: nameWidth(in: timeline),
                                               ownName: timeline.nameColumn.ownWidth, in: timeline)
        case .row(let row, _):
            switch row.kind {
            case .dateDivider: return 20
            case .notice: return 30
            case .readMarker: return 20
            case .message(let message):
                var height: CGFloat = message.showsHeader ? 44 : 24
                switch message.body {
                case .text(let text), .emote(let text):
                    let perLine = max(20, (max(width, 300) - 90) / 7.5)
                    height += (LongText.shown(of: ceil(CGFloat(text.count) / perLine)) - 1) * 18
                case .image: height += 220
                case .audio: height += 36
                case .file: height += 40
                default: break
                }
                if !message.reactions.isEmpty { height += 28 }
                return height
            }
        }
    }

    /// Where the end of the conversation has got to: in view, the newest message is followed and
    /// read; scrolled away from by the reader, it isn't followed; moved away from under the view
    /// while following, the view goes back to it.
    private func endChanged(_ end: EndPlace, _ proxy: ScrollViewProxy) {
        let visible = end != .away
        if visible, !isAtBottom { bottomArrivals += 1 }
        isAtBottom = visible
        if visible { readSoon() }
        isAtEnd = end == .atEnd
        if visible {
            // Not while the messages re-wrap around a held reading place:
            // rows above it shrinking can bring the end into view for a
            // moment, but the reader hasn't gone there. (Once it has
            // settled, `messagesWillRewrap` follows again if it is still in view.)
            if place.heldRow == nil, timeline.focusedEvent == nil { followsNewest = true }
            // Near the end but short of it, with the reader not scrolling: a
            // jump that landed short as rows changed height. All the way, or
            // the newest message sits on the composer's edge until something
            // else moves.
            if end == .nearEnd, followsNewest, !input.isRecent, place.heldRow == nil {
                DispatchQueue.main.async {
                    if followsNewest, !isAtEnd { jump(proxy, to: Self.bottomID, anchor: .bottom) }
                }
            }
        } else if input.leftRecently {
            // The user scrolled away. (Not while scrolling down: rows growing
            // under it then pushed the end away, and the view follows on.)
            if followsNewest {
                TimelineLog.log.notice("Stopped following the newest message: reader's \(input.lastKind, privacy: .public) input, \(shownRows.count) rows drawn")
            }
            followsNewest = false
        } else if followsNewest {
            // The content moved under the view; go back to the end.
            DispatchQueue.main.async {
                if followsNewest { jump(proxy, to: Self.bottomID, anchor: .bottom) }
            }
            settleOnNewest(proxy)
        }
    }

    /// The top of the history drawn has come on screen, or left it.
    private func historyEdgeChanged(onScreen visible: Bool) {
        if visible, !historyEdgeVisible { historyEdgeArrivals += 1 }
        historyEdgeVisible = visible
    }

    /// Whether a view inside the scroll view is within, or just outside, the visible area.
    /// Where the end of the conversation is: in view, within a few points of it (the reader's
    /// nudge, or a jump that landed short), or out of sight.
    fileprivate enum EndPlace: Equatable { case atEnd, nearEnd, away }

    private static func endPlace(_ geometry: GeometryProxy, viewport: CGSize) -> EndPlace {
        guard let visible = ScrollSpace.visibleBounds(geometry, viewport: viewport) else { return .away }
        let marker = geometry.frame(in: .local)
        if visible.maxY >= marker.maxY - 0.5, visible.intersects(marker.insetBy(dx: 0, dy: -0.5)) { return .atEnd }
        return isOnScreen(geometry, viewport: viewport) ? .nearEnd : .away
    }

    private static func isInView(_ geometry: GeometryProxy, viewport: CGSize) -> Bool {
        guard let visible = ScrollSpace.visibleBounds(geometry, viewport: viewport) else { return false }
        return visible.intersects(geometry.frame(in: .local))
    }

    private static func isOnScreen(_ geometry: GeometryProxy, viewport: CGSize) -> Bool {
        guard let visible = ScrollSpace.visibleBounds(geometry, viewport: viewport) else { return false }
        return visible.insetBy(dx: 0, dy: -24).intersects(geometry.frame(in: .local))
    }

    /// In a thread, the root message's row: replies are set off below it.
    private var threadRootRowID: String? {
        // The root itself, not whichever message loaded first: replies can arrive before it.
        guard let root = timeline.threadRoot else { return nil }
        return timeline.rows.first(where: { $0.eventID == root })?.id
    }

    private var replyCount: Int {
        max(timeline.rows.filter(\.isMessage).count - 1, 0)
    }

    /// Opens on the message the room was left at, its top where it was in the view. Near there
    /// first, at once (the row's height, which lining its top up exactly takes, is known once
    /// it has been drawn); then exactly there, and held there as the rows around it settle.
    private func returnToSpot(_ rowID: String, top: CGFloat, _ proxy: ScrollViewProxy) {
        TimelineLog.log.notice("Opened where the room was left\(timeline.focusedEvent == nil ? "" : ", in a view around it", privacy: .public): \(shownRows.count, privacy: .public) of \(timeline.rows.count, privacy: .public) rows drawn")
        followsNewest = false
        // No earlier rows drawn or loaded meanwhile: they would move it from under the view.
        showingRowUntil = Date().addingTimeInterval(0.6)
        if usesTable {
            // Exactly there, and held there as the rows around it settle.
            tableBox.controller.show(rowID, at: .top(top), holdFor: 0.6)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                // The newest message in view after all (a taller window): follow it again.
                if isAtBottom, timeline.focusedEvent == nil { followsNewest = true }
            }
            return
        }
        place.heldRow = (rowID, top)
        place.heldSince = Date()
        place.returningUntil = Date().addingTimeInterval(0.6)
        // The view's height isn't known yet as it opens: in the middle, then, where the message
        // nearest the middle was.
        let span = place.viewport - place.topInset
        jump(proxy, to: rowID, anchor: UnitPoint(x: 0, y: span > 0 ? min(max(top / span, 0), 1) : 0.5))
        for delay in [0.0, 0.05, 0.15, 0.3, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                restoreReadingPlace(proxy)
                guard delay == 0.6, place.heldRow?.id == rowID else { return }
                place.heldRow = nil
                viewWillMove(for: 0)
                // The newest message in view after all (a taller window): follow it again.
                if isAtBottom, timeline.focusedEvent == nil { followsNewest = true }
            }
        }
    }

    /// A message is about to be shown in full, or cut short again: it stays where it is, even at
    /// the newest message, whose end would go to the foot of the view otherwise, and its start out
    /// of it. One cut short comes into view, if it was read further down.
    private func rowWillOpen(_ rowID: String, _ opens: Bool) {
        followsNewest = false
        tableBox.controller.hold(rowID, inView: !opens, for: 0.6)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            // The newest message in view still: follow it again.
            if isAtBottom, timeline.focusedEvent == nil { followsNewest = true }
        }
    }

    /// Where the conversation is being read, unless it's at the newest message: the message
    /// nearest the middle of the view, and where its top is.
    private var readingSpot: ReadingSpot? {
        let atNewest = timeline.focusedEvent == nil ? followsNewest : isAtBottom && !timeline.hasMoreNewer
        guard !atNewest else { return nil }
        let messages = shownRows.filter { $0.eventID != nil }
        let middleRow = usesTable ? tableBox.controller.middleRow(among: Set(messages.map(\.id)))
                                  : place.middleRow(among: messages.map(\.id))
        guard let middle = middleRow,
              let eventID = messages.first(where: { $0.id == middle.id })?.eventID else { return nil }
        return ReadingSpot(eventID: eventID, top: middle.top)
    }

    private func scrollToBottom(_ proxy: ScrollViewProxy) {
        isAtBottom = true
        followsNewest = true
        jump(proxy, to: Self.bottomID, anchor: .bottom)
    }

    /// Reads the room if its newest message is in view with the window in front: by how things
    /// are a turn after whatever asked, once the frame's changes have all been made, rather than
    /// by the values `ReadTrigger` was handed. SwiftUI drops changes of that trigger when several
    /// come in one frame, as they do when a room's first messages arrive: the view lands short
    /// of the end, then reaches it, and the change that would have read the room never runs. So
    /// this is asked for by each thing that can bring the end into view, as well as the trigger.
    private func readSoon() {
        guard !readCheck.isPending else { return }
        readCheck.isPending = true
        DispatchQueue.main.async {
            readCheck.isPending = false
            guard isAtBottom, isInFrontNow, !timeline.rows.isEmpty else { return }
            // SwiftUI may have dropped this change too.
            if followsNewest { timeline.setWatched(true) }
            Task { await timeline.markAsRead() }
        }
    }

    /// The window has come to the front, or back into view. Following the newest message, the
    /// view goes to the end, with what arrived meanwhile, and the room is read: by AppKit's own
    /// news of the window, not only `ReadTrigger`'s. SwiftUI drops a change of that when several
    /// come in one frame, as they can while the window comes forward and lays out what arrived;
    /// and the view can be short of the end for that moment, there in a frame or two.
    private func cameToFront(_ proxy: ScrollViewProxy) {
        if room?.hasUnread == true { timeline.openedUnread() }
        guard timeline.focusedEvent == nil, followsNewest || isAtBottom else {
            if isInFrontNow { TimelineLog.log.notice("Came to the front away from the newest message: left unread") }
            return
        }
        if followsNewest, !isAtEnd { jump(proxy, to: Self.bottomID, anchor: .bottom) }
        for delay in [0.15, 0.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard isInFrontNow, followsNewest || isAtBottom, !timeline.rows.isEmpty else { return }
                if delay == 0.15 {
                    TimelineLog.log.notice("Came to the front at the newest message: marking it read (end in view \(isAtBottom, privacy: .public), \(shownRows.count) rows drawn)")
                }
                Task { await timeline.markAsRead() }
            }
        }
    }

    /// Scrolls at once, even in the middle of an animation (the thread panel sliding): a
    /// scroll that animates trails the content it is meant to hold in place, and the
    /// conversation bobs.
    private func jump(_ proxy: ScrollViewProxy, to id: some Hashable, anchor: UnitPoint) {
        jumps.count(rowsDrawn: shownRows.count, follows: followsNewest, atBottom: isAtBottom)
        if usesTable, let id = id as? String {
            tableJump(to: id, anchor: anchor)
            return
        }
        viewWillMove(for: 0.4)
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) { proxy.scrollTo(id, anchor: anchor) }
        // macOS 13 lines the end up with the scroll view's own foot, under the composer, so a
        // new line there stays hidden: AppKit's view, which knows the composer's inset, goes
        // the rest of the way once SwiftUI's scroll has landed.
        if #unavailable(macOS 14), AnyHashable(id) == AnyHashable(Self.bottomID) {
            DispatchQueue.main.async { [place] in place.scrollViewToEnd() }
        }
    }

    /// A jump in the table: to the end, or a row to where `anchor` would have SwiftUI put it
    /// (the point that far down the row at the point that far down the view).
    private func tableJump(to id: String, anchor: UnitPoint, animated: Bool = false, holdFor seconds: TimeInterval = 0) {
        let controller = tableBox.controller
        if id == Self.bottomID {
            controller.scrollToEnd()
            return
        }
        let placeInView: ConversationTableController.Place
        if anchor.y >= 0.999 {
            placeInView = .bottom
        } else if abs(anchor.y - 0.5) < 0.001 {
            placeInView = .center
        } else {
            let height = controller.frame(of: id)?.height ?? 0
            let span = place.viewport - place.topInset
            placeInView = .top(anchor.y * max(0, span - height))
        }
        controller.show(id, at: placeInView, holdFor: seconds, animated: animated)
    }

    /// The width messages are laid out at: the timeline's whole width, less a scroll bar that
    /// takes room of its own, from the moment the timeline is given it.
    private var messagesWidth: CGFloat? {
        timelineWidth > 0 ? Self.messagesWidth(in: timelineWidth) : nil
    }

    static func messagesWidth(in timelineWidth: CGFloat) -> CGFloat {
        timelineWidth > 0 ? max(0, timelineWidth - scrollerWidth) : 0
    }

    /// What a scroll bar that's always there takes of the timeline's width.
    static var scrollerWidth: CGFloat {
        NSScroller.preferredScrollerStyle == .legacy
            ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0
    }

    /// Makes sure the end is in view once things have settled, while following the newest
    /// message. A jump to it can land short when rows change height in that same moment (one
    /// arriving as another decrypts or gains a note), and nothing would try again until
    /// something else moved: the newest message would sit half under the composer until the
    /// reader scrolled. Each call puts the check off again, so it runs once, after the last change;
    /// a jump of its own that lands short too gets one more look.
    private func settleOnNewest(_ proxy: ScrollViewProxy, retry: Bool = false) {
        // The table keeps the place itself, in the pass that changes it.
        guard !usesTable else { return }
        place.settleCheck?.cancel()
        let check = DispatchWorkItem {
            guard followsNewest, place.heldRow == nil, timeline.focusedEvent == nil else { return }
            guard isAtEnd else {
                TimelineLog.log.notice("The newest message was out of view while following it, \(shownRows.count, privacy: .public) rows drawn: going back to it\(retry ? " again" : "", privacy: .public)")
                jump(proxy, to: Self.bottomID, anchor: .bottom)
                if !retry { settleOnNewest(proxy, retry: true) }
                return
            }
            // SwiftUI has the end in view; AppKit's view, under it, may not (ReadingPlace.scrollView).
            // A jump of SwiftUI's would change nothing, it being there already: move AppKit's.
            if let short = place.scrollViewShortOfEnd, short > 2 {
                TimelineLog.log.notice("The scroll view was \(Int(short), privacy: .public) points short of the end while following it, \(shownRows.count, privacy: .public) rows drawn: moved it there")
                place.scrollViewToEnd()
            }
        }
        place.settleCheck = check
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: check)
    }

    /// The messages are about to re-wrap for a new width: the thread panel opening or closing,
    /// or the window resized. If the newest message was in view, it stays there. If the reader
    /// was further up, the message in the middle of the view goes back to exactly where it was
    /// once every row has changed height, rather than the conversation sliding away under them.
    private func messagesWillRewrap(_ proxy: ScrollViewProxy) {
        // The table keeps the newest message, or the one being read, in place as rows re-wrap.
        guard !usesTable else { return }
        if followsNewest {
            for delay in [0.05, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    if followsNewest { jump(proxy, to: Self.bottomID, anchor: .bottom) }
                }
            }
            return
        }
        holdReadingPlace(proxy)
    }

    /// Keeps the message in the middle of the view where it is through a change to the rows
    /// around it. Called before the change is laid out, while the rows' places are still the
    /// ones the reader sees.
    /// - Parameter rowsKeepTheirSize: true when rows are only being added above (history, or
    ///   rows drawn), so the held one is the same height after: it is put back in that same
    ///   update, before anything is drawn. Otherwise (the text re-wrapping) once laid out anew.
    /// Older messages are about to be put above the oldest one. Where they will be drawn at once
    /// (see `onChanged(of: timeline.prependCount)`) and the view holds its place, AppKit's view
    /// gets ready to move by them now: with macOS 13's tracking (Perception) around the
    /// conversation, they can be laid out before that handler runs, and the view would be
    /// moved by everything they add. The timeline keeps this, so it holds the view's state, not
    /// the view, which holds the timeline.
    private func olderRowsWillArrive() -> () -> Void {
        // The table keeps the place itself as rows arrive above.
        guard !usesTable else { return {} }
        let (follows, firstShown, edgeVisible) = ($followsNewest, $firstShownID, $historyEdgeVisible)
        return { [weak timeline, weak place] in
            guard let timeline, !follows.wrappedValue, firstShown.wrappedValue == nil,
                  edgeVisible.wrappedValue || timeline.focusedEvent != nil else { return }
            place?.changeAbove()
        }
    }

    private func holdReadingPlace(_ proxy: ScrollViewProxy, rowsKeepTheirSize: Bool = false) {
        // The table keeps the place itself, in the pass that changes it.
        guard !usesTable else { return }
        // Still on the way to where the room was left: that's the place, not wherever the view
        // has got to.
        let returning = Date() < place.returningUntil && !input.hasInput(since: place.heldSince)
        guard let middle = (returning ? place.heldRow : nil) ?? place.middleRow(among: shownRows.map(\.id)) else { return }
        place.heldRow = middle
        place.heldSince = Date()
        // Rows only being added above: the view moves down by them as they are laid out.
        let movesWithRows = rowsKeepTheirSize && place.changeAbove()
        if rowsKeepTheirSize, !movesWithRows, let frame = place.rows[middle.id] ?? nil {
            let span = place.viewport - place.topInset
            if span > frame.height {
                jump(proxy, to: middle.id, anchor: UnitPoint(x: 0, y: middle.top / (span - frame.height)))
            }
        }
        // Moved with the rows by AppKit, the view is where it was: SwiftUI's measure of the rows
        // can lag that by everything drawn above (the more so on a busy main thread), and a jump
        // back by it would undo the move. Not on the way back to where the room was left, which
        // isn't where the view is yet.
        let checksPlace = !movesWithRows || returning
        for delay in [0.0, 0.05, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                if checksPlace { restoreReadingPlace(proxy) }
                if delay == 0.3 {
                    place.heldRow = nil
                    viewWillMove(for: 0)
                    // Back in place and the newest message in view after all: follow it again.
                    if isAtBottom, timeline.focusedEvent == nil { followsNewest = true }
                }
            }
        }
    }

    /// Reading older messages, the row in the middle of the view stays where it is when rows
    /// above it change height: a picture arriving without a size, a message decrypting,
    /// reactions or a thread summary loading. The view only keeps its distance from the top of
    /// the conversation, so otherwise what's being read slides down, as if the view had
    /// jumped up. The place is noted once the reader stops scrolling (and after the view's own
    /// moves), and the row put back whenever it moves for any other reason.
    private func keepReadingPlace(_ proxy: ScrollViewProxy) {
        // The table keeps the place itself, in the pass that changes it.
        guard !usesTable else { return }
        // Not while AppKit's view moves with rows laid out above (`restoreReadingPlace`).
        guard !followsNewest, place.heldRow == nil, !place.movesWithRows, let anchor = place.anchor,
              let frame = place.rows[anchor.id] ?? nil, abs(frame.minY - anchor.top) > 0.5 else { return }
        let span = place.viewport - place.topInset
        guard span > frame.height else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            proxy.scrollTo(anchor.id, anchor: UnitPoint(x: 0, y: anchor.top / (span - frame.height)))
        }
    }

    /// The row being read has moved. Just after the content changed height, that's what moved
    /// it: it goes back. Otherwise the view was scrolled (its scroll bar's track clicked, say,
    /// which isn't noticed as scrolling), and where the row is now is the place.
    private func readingRowMoved(_ proxy: ScrollViewProxy) {
        // The table keeps the place itself, in the pass that changes it.
        guard !usesTable else { return }
        // Moved by rows laid out above, with AppKit's view moving by as much: it's where it was,
        // whatever SwiftUI's measure of it, which can lag, says (`restoreReadingPlace`).
        guard !place.movesWithRows else { return }
        if Date().timeIntervalSince(place.contentChanged) < 0.15 {
            keepReadingPlace(proxy)
        } else if let anchor = place.anchor, let frame = place.rows[anchor.id] ?? nil {
            place.anchor = (anchor.id, frame.minY)
        } else {
            place.anchor = nil
        }
    }

    /// The view is about to move (the reader scrolling, or the view itself): the reading place
    /// isn't held while it does, and is noted again once it has stopped.
    private func viewWillMove(for seconds: Double) {
        place.anchor = nil
        place.anchorWork?.cancel()
        let work = DispatchWorkItem {
            guard !followsNewest, place.heldRow == nil else { return }
            place.anchor = place.middleRow(among: shownRows.map(\.id))
        }
        place.anchorWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    /// Scrolls so the held row's top is where it was before the rows around it changed. If the
    /// reader has scrolled since the place was taken, where they are now is the place: it is
    /// taken again there, and the view isn't pulled back.
    private func restoreReadingPlace(_ proxy: ScrollViewProxy) {
        // The table keeps the place itself, in the pass that changes it.
        guard !usesTable else { return }
        guard !followsNewest, place.heldRow != nil else { return }
        if input.hasInput(since: place.heldSince) {
            if let middle = place.middleRow(among: shownRows.map(\.id)) {
                place.heldRow = middle
                place.heldSince = Date()
            }
            return
        }
        // AppKit's view is still moving with rows laid out above (`ReadingPlace.changeAbove`),
        // ahead of the rows' places as SwiftUI measures them: going by those, the row would seem
        // out of place, and the jump back would undo the move. The last pass checks it.
        guard !place.movesWithRows else { return }
        guard let held = place.heldRow, let frame = place.rows[held.id] ?? nil,
              abs(frame.minY - held.top) > 0.5 else { return }    // already where it was
        // Rows are measured from just below the pinned banner, and scrolling to a point of a row
        // lines it up with the point as far down the rest of the view (the composer counts in
        // that rest: it floats over the scroll view's foot).
        let span = place.viewport - place.topInset
        guard span > frame.height else { return }
        let fraction = held.top / (span - frame.height)
        jump(proxy, to: held.id, anchor: UnitPoint(x: 0, y: fraction))
    }

    /// The first of the room's identity warnings still standing: one answered here (verified,
    /// accepted, withdrawn) goes at once, without waiting for the room to hear of it, which
    /// takes until the SDK next looks at their keys.
    private var identityWarning: IdentityWarning? {
        timeline.identityWarnings.first { account?.peopleIdentities[$0.userID]?.isChange ?? true }
    }

    private func composer(_ proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if let error = timeline.error {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(error)
                        .foregroundStyle(.red)
                    Button {
                        timeline.dismissError()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help("Dismiss")
                    .accessibilityLabel("Dismiss")
                }
                .font(.caption)
                .padding(.leading, 36)
            }
            if let imageNotice {
                Text(imageNotice)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(.leading, 36)
            }
            if let commandNotice {
                Text(commandNotice.text)
                    .font(.caption)
                    .foregroundStyle(commandNotice.isProblem ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 36)
            }
            if !stagedImages.isEmpty || !stagedFiles.isEmpty {
                StagedImagesRow(images: stagedImages, files: stagedFiles) { image in
                    stagedImages.removeAll { $0.id == image.id }
                } removeFile: { file in
                    stagedFiles.removeAll { $0.id == file.id }
                }
                .padding(.leading, 36)
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if let editTarget {
                EditComposerBar(original: editTarget.original, isCaption: editTarget.kind == .caption) { finishEdit() }
                    .padding(.leading, 46)
                    .padding(.trailing, 42)
                    .padding(.bottom, 2)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if editTarget == nil, let account, case let scheduled = account.scheduledMessages(forDraftKey: draftKey),
               !scheduled.isEmpty {
                ScheduledComposerBar(messages: scheduled) { account.sheet = .scheduled }
                    .padding(.leading, 46)
                    .padding(.trailing, 42)
                    .padding(.bottom, 2)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if let replyTarget {
                ReplyComposerBar(reply: replyTarget) { self.replyTarget = nil }
                    // Lined up with the text field below: its text on the left, its edge on the right.
                    .padding(.leading, 46)
                    .padding(.trailing, 42)
                    .padding(.bottom, 2)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            HStack(alignment: .bottom, spacing: 8) {
                Group {
                    if hasVoiceMessage {
                        DeleteRecordingButton { deleteVoice() }
                    } else if editTarget == nil {
                        AttachButton { pickFiles() }
                    } else {
                        // Nothing to attach to an edit: the place says what the field is doing.
                        Image(systemName: "pencil")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                            .frame(width: 28, height: 28)
                            .background(Color.accentColor.opacity(0.14), in: Circle())
                            .accessibilityHidden(true)
                    }
                }
                // Level with the middle of a one-line field, and with its last line as it grows.
                .frame(height: ComposerField.oneLine)
                if let phase = recordingPhase {
                    VoiceRecordingBar(phase: phase, elapsed: voice.elapsed, levels: voice.levels) {
                        let key = draftKey
                        Task { await voice.stop(key) }
                    }
                    .frame(height: ComposerField.line)
                    .modifier(ComposerField())
                    .modifier(VoiceKeys(focus: $voiceFocused, send: { sendVoice(proxy) }, escape: escapeVoice))
                } else if let recording = voiceRecording {
                    HStack(spacing: 0) {
                        AudioMessageView(id: VoiceRecorder.playbackID(for: recording), audio: recording.attachment,
                                         media: media, owner: timeline, isEmbedded: true)
                        Spacer(minLength: 0)
                    }
                    .frame(height: ComposerField.line)
                    .modifier(ComposerField())
                    .modifier(VoiceKeys(focus: $voiceFocused, send: { sendVoice(proxy) }, escape: escapeVoice))
                } else {
                HStack(alignment: .level, spacing: 6) {
                    // Whether what's typed here will be encrypted, at a glance, where it's typed.
                    EncryptionGlyph(encryption: timeline.encryption, showInfo: room?.showInfo)
                    CompatMultilineField(
                        title: composerPlaceholder,
                        text: draftBinding,
                        prompt: composerPlaceholder,
                        minLines: 1,
                        maxLines: 8,
                        bordered: false,
                        onSubmit: { send(proxy) },
                        isFocused: $composerFocused,
                        onEditing: { view in
                            composerField.field = view
                            ComposerFormat.shared.register(view)
                            ComposerFormat.shared.composer(draftKey, isFocused: true)
                            // Its text is what it's to have by now, the cursor at its end.
                            if let cursor = composerField.cursor, Date() < cursor.until {
                                composerField.cursor = nil
                                Self.placeCursor(cursor.range, in: view)
                            }
                            followSelection(in: view)
                        }
                    )
                        .level()
                        .background(MenuAnchorView(anchor: composerField.place))
                        .accessibilityHint(composerKeysHint)
                        .onSubmit { send(proxy) }
                        .onReceive(NotificationCenter.default.publisher(for: DevHooks.sendText)) { note in
                            guard AppEnvironment.isDev, isShown, let text = note.object as? String,
                                  text.hasPrefix("thread:") == (timeline.threadRoot != nil) else { return }
                            draft = String(text.dropFirst(timeline.threadRoot == nil ? 0 : 7))
                            DispatchQueue.main.async { send(proxy) }
                        }
                        // While suggestions (people, rooms or emoji) are showing, the arrows move through
                        // them and Return or Tab picks one instead of sending. Shift-Return starts a new line, as
                        // in Element and most chat apps (Option-Return does too, as in any field).
                        .onKeyDown(.upArrow, focused: composerFocused) { _ in upArrow() }
                        .onKeyDown(.downArrow, focused: composerFocused) { _ in moveSuggestion(1) }
                        .onKeyDown(.return, focused: composerFocused) { modifiers in
                            if !modifiers.isDisjoint(with: [.shift, .option]) { return insertLineBreak() }
                            // Element's "Use ⌘ + Enter to send": Return starts a new line, as in Mail.
                            guard account?.sendsWithCommandReturn == true else { return pickSelectedSuggestion() }
                            if modifiers.contains(.command) {
                                send(proxy)
                                return .handled
                            }
                            return pickSelectedSuggestion() == .handled ? .handled : insertLineBreak()
                        }
                        .onKeyDown(.tab, focused: composerFocused) { _ in pickSelectedSuggestion() }
                        .onKeyDown(.escape, focused: composerFocused) { _ in
                            // Escape closes the suggestions if they are open; otherwise it cancels a reply.
                            if suggestionCount > 0 {
                                dismissedQuery = activeQuery
                                return .handled
                            }
                            if editTarget != nil {
                                finishEdit()
                                return .handled
                            }
                            guard replyTarget != nil else { return .ignored }
                            replyTarget = nil
                            return .handled
                        }
                        .onChanged(of: draft) { old, new in
                            // Changed while the composer hasn't the keyboard: its cursor no longer fits.
                            if composerEditor == nil { composerSelection = nil }
                            completeShortcode(from: old, to: new)
                            replaceEmoticon(from: old, to: new)
                            keepCodeAsTyped(from: old, to: new)
                            // Typing on, the command's notice has had its say.
                            if let notice = commandNotice, new != notice.draft { commandNotice = nil }
                            keepDraft()
                            suggestionIndex = 0
                            if activeQuery != dismissedQuery { dismissedQuery = nil }
                            if mentionQuery != nil { Task { await timeline.loadMembers() } }
                            // An emoji's name begun: your own sets read again, in case they've changed.
                            if emojiQuery?.count == 2 { timeline.refreshEmoticons() }
                            noteTyping()
                        }
                    // Stickers, unless Element's "Show stickers button" is off (ElementPreferences.swift).
                    ComposerEmojiButton(emoticons: timeline.emoticons(), media: media,
                                        allowsStickers: editTarget == nil && account?.showsStickers != false,
                                        insert: insertEmoji,
                                        sendSticker: { sendSticker($0, proxy) },
                                        addStickers: { account?.sheet = .emojiSet },
                                        refresh: timeline.refreshEmoticons)
                        // Within a line of text wherever it's centred on it, for the field to be no taller.
                        .frame(height: ComposerField.line - 2)
                }
                // Text stands a little low on its line: level with the buttons either side.
                .padding(.top, -0.5)
                .padding(.bottom, 0.5)
                .modifier(ComposerField())
                }
                sendButton(proxy)
                    .frame(height: ComposerField.oneLine)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .animation(.snappy(duration: 0.2), value: replyTarget?.eventID)
        .animation(.snappy(duration: 0.2), value: editTarget?.itemID)
        .animation(.snappy(duration: 0.2), value: stagedImages.map(\.id))
        .animation(.snappy(duration: 0.2), value: stagedFiles.map(\.id))
        .animation(.snappy(duration: 0.2), value: hasVoiceMessage)
        .onChanged(of: hasVoiceMessage) {
            // The keys follow what's in the composer: Return sends the recording, Escape deletes it.
            if hasVoiceMessage { voiceFocused = true } else { composerFocused = true }
        }
        .confirmationDialog(pendingCommand?.question ?? "", isPresented: Binding(
            get: { pendingCommand != nil }, set: { if !$0 { pendingCommand = nil } }
        ), presenting: pendingCommand) { pending in WithPerceptionTracking {
            Button(pending.confirmation, role: .destructive) { confirm(pending) }
        } } message: { pending in
            Text(pending.explanation)
        }
        .confirmationDialog("Delete this voice message?", isPresented: $asksToDeleteVoice) { WithPerceptionTracking {
            Button("Delete", role: .destructive) { voice.discard(draftKey) }
        } } message: {
            Text("You can’t get it back.")
        }
        .alert(voice.failure?.reason.title ?? "", isPresented: Binding(
            get: { voice.failure?.key == draftKey },
            set: { if !$0 { voice.failure = nil } }
        ), presenting: voice.failure?.reason) { reason in WithPerceptionTracking {
            if let url = reason.settingsURL {
                Button("Open System Settings") { NSWorkspace.shared.open(url) }
            }
            Button("OK", role: .cancel) {}
        } } message: { reason in
            Text(reason.message)
        }
        .background(.bar)
        // Not Divider: inside the room's HStack it would draw itself vertically.
        .overlay(alignment: .top) { Rectangle().fill(.separator).frame(height: 1) }
        // Floats over the messages, its bottom edge on the composer's top, so nothing moves.
        .overlay(alignment: .top) {
            // A zero-height line along the composer's top edge; the list hangs upward from it.
            Color.clear.frame(height: 0).overlay(alignment: .bottom) {
                let people = suggestions
                if !people.isEmpty {
                    MentionSuggestions(candidates: people, selected: suggestionIndex, media: media,
                                       contactName: timeline.contactName) { pick($0) }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 4)
                } else if case let emojis = emojiSuggestions, !emojis.isEmpty {
                    EmojiSuggestions(choices: emojis, selected: suggestionIndex, media: media) { pick(emoji: $0) }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 4)
                } else if case let commands = commandSuggestions, !commands.isEmpty {
                    CommandSuggestions(commands: commands, selected: suggestionIndex) { pick(command: $0) }
                        .padding(.horizontal, 14)
                        .padding(.bottom, 4)
                }
            }
        }
    }

    /// Tells the room whether you're writing: while there's text you typed in the composer
    /// (sending clears it), and not while editing an earlier message.
    private func noteTyping() {
        defer { restoredDraft = nil }
        let isWriting = editTarget == nil && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if isWriting, draft == restoredDraft { return }
        timeline.setTyping(isWriting)
    }

    // MARK: Voice messages

    private var voice: VoiceRecorder { .shared }
    /// Whether this composer is recording, and how far it has got.
    private var recordingPhase: VoiceRecorder.Phase? { voice.phase(for: draftKey) }
    /// A recording stopped here and waiting to be sent.
    private var voiceRecording: VoiceRecording? { voice.recordings[draftKey] }
    private var hasVoiceMessage: Bool { recordingPhase != nil || voiceRecording != nil }

    /// Send, Save, or with nothing to send, Record: one button, its symbol changing in place.
    private func sendButton(_ proxy: ScrollViewProxy) -> some View {
        let records = editTarget == nil && !hasVoiceMessage && !canSend
        // The microphone is a plain glyph, not a filled circle: a grey circle is how a send
        // button that can't send looks.
        let symbol = editTarget != nil ? "checkmark.circle.fill" : records ? "mic.fill" : "arrow.up.circle.fill"
        let isReady = canSend || hasVoiceMessage
        let button = Button {
            if hasVoiceMessage {
                sendVoice(proxy)
            } else if records {
                startRecording()
            } else {
                send(proxy)
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: records ? 17 : 24, weight: records ? .medium : .regular))
                .symbolReplaceTransition(symbol)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isReady ? Color.accentColor : records && isHoveringSend ? Color.primary : Color.secondary)
        .onHoverInFrontWindow { isHoveringSend = $0 }
        .disabled(editTarget != nil && !canSend || recordingPhase == .starting || recordingPhase == .finishing)
        .help(records ? "Record a voice message (⇧⌘R)"
              : hasVoiceMessage ? "Send voice message (Return). Esc to delete it."
              : editTarget == nil ? "Send (Return). Shift-Return for a new line."
              : "Save (Return). Shift-Return for a new line, Esc to cancel.")
        .accessibilityLabel(records ? "Record voice message" : hasVoiceMessage ? "Send voice message"
                            : editTarget == nil ? "Send" : "Save")
        return withScheduling(button)
    }

    /// Send's menu: later instead, at a time chosen, as Slack's Send has it; and what's
    /// scheduled. With the sheet that asks when, and Room ▸ Schedule Message… heard.
    private func withScheduling(_ button: some View) -> some View {
        button
        .contextMenu {
            if canSchedule {
                Section("Schedule Message") {
                    ForEach(ScheduleTime.choices, id: \.self) { time in
                        Button(time.title()) { schedule(at: ScheduleTime.date(of: time)) }
                    }
                    Button("Custom…") { isScheduling = true }
                }
            }
            if account?.scheduledMessages.isEmpty == false {
                Button("Scheduled Messages…") { account?.sheet = .scheduled }
            }
        }
        .accessibilityAction(named: "Schedule Message") { if canSchedule { isScheduling = true } }
        .sheet(isPresented: $isScheduling) {
            ScheduleSheet(text: draft.trimmingCharacters(in: .whitespacesAndNewlines), roomName: timeline.room.displayName() ?? "") {
                schedule(at: $0)
            }
        }
        // Room ▸ Schedule Message… asks this composer.
        .onChanged(of: account?.scheduleRequest) { _, key in
            guard key == draftKey else { return }
            account?.scheduleRequest = nil
            if canSchedule {
                isScheduling = true
            } else {
                commandNotice = CommandNotice(text: "Write a message to schedule it.", isProblem: false, draft: draft)
            }
        }
        // A scheduled message back to edit, after what's being written here.
        .onChanged(of: account?.composerInsert?.id) { takeInsert() }
        .onAppear { takeInsert() }
    }

    /// Whether what's written can be scheduled: a message, not a picture or a file, a voice
    /// message, or an edit.
    private var canSchedule: Bool {
        editTarget == nil && !hasVoiceMessage && stagedImages.isEmpty && stagedFiles.isEmpty
            && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Schedules what's written, as Send would send it, and clears the composer. Not a command:
    /// those happen as they're sent.
    private func schedule(at due: Date) {
        guard canSchedule, let account else { return }
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        commandNotice = nil
        if case .message(let message) = SlashCommand.read(text) {
            text = message
        } else {
            commandNotice = CommandNotice(text: "Commands can’t be scheduled, only messages. To send one starting with “/”, start it with “//”.",
                                          draft: draft)
            return
        }
        if account.replacesEmoticons {
            text = TextEmoticons.replacingLast(in: text) { ComposerFormat.isInCode($0, in: text as NSString) }
        }
        let mentions = composedMentions
        let replyTo = replyTarget?.eventID
        draft = ""
        composedMentions = []
        replyTarget = nil
        // The emptied composer kept, and no longer typing, said here, as `send` does: on macOS 13
        // the change can go by without `onChanged(of: draft)` hearing of it, and the scheduled
        // text would stay on as the room's draft, back in the composer next time.
        keepDraft()
        noteTyping()
        Task { await account.schedule(text, mentions: mentions, replyTo: replyTo, in: timeline,
                                      roomName: timeline.room.displayName() ?? "", at: due) }
    }

    /// Takes in text meant for this composer (a scheduled message to edit): after what's here.
    private func takeInsert() {
        guard let insert = account?.composerInsert, insert.key == draftKey else { return }
        account?.composerInsert = nil
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            draft = insert.text
            composedMentions = insert.mentions
        } else {
            draft += "\n\n" + insert.text
            composedMentions += insert.mentions
        }
        // Kept as the room's draft here, for the same reason: on macOS 13 the change can go by
        // unheard, and the text taken back could be lost on quitting before anything is typed.
        keepDraft()
    }

    private func startRecording() {
        let key = draftKey
        Task { await voice.start(key: key) }
    }

    /// Sends the recording (stopping it first if it's still going), as a reply if one is set up.
    private func sendVoice(_ proxy: ScrollViewProxy) {
        let key = draftKey
        let replyTo = replyTarget?.eventID
        Task {
            await voice.stop(key)
            guard let recording = voice.take(key) else { return }
            if AudioPlayback.shared.currentID == VoiceRecorder.playbackID(for: recording) { AudioPlayback.shared.stop() }
            replyTarget = nil
            timeline.send([.file(recording.staged)], caption: "", replyTo: replyTo)
            scrollToBottom(proxy)
            if timeline.focusedEvent != nil { room?.returnToLive() }
        }
    }

    /// The trash button: away with it, at once.
    private func deleteVoice() {
        if recordingPhase != nil { voice.cancel() } else { voice.discard(draftKey) }
    }

    /// Escape deletes too, but a recording worth keeping (five seconds or more) is stopped and
    /// asked about first: Escape is easily pressed by mistake.
    private func escapeVoice() {
        let key = draftKey
        let length = recordingPhase != nil ? voice.elapsed : voiceRecording?.duration ?? 0
        guard length >= 5 else {
            deleteVoice()
            return
        }
        Task {
            await voice.stop(key)
            if voice.recordings[key] != nil { asksToDeleteVoice = true }
        }
    }

    private var canSend: Bool {
        if let editTarget {
            // A caption can be emptied; a message can't.
            return editTarget.kind == .caption || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !stagedImages.isEmpty || !stagedFiles.isEmpty || !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var composerPlaceholder: String {
        if let editTarget { return editTarget.kind == .caption ? "Edit caption" : "Edit message" }
        return stagedImages.isEmpty && stagedFiles.isEmpty ? placeholder : "Add a caption…"
    }

    private func send(_ proxy: ScrollViewProxy) {
        if let edit = editTarget {
            saveEdit(edit)
            return
        }
        var text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        // Pictures first, then other files, each in the order it was added.
        let attachments = stagedImages.map(RoomTimeline.StagedAttachment.image)
            + stagedFiles.map(RoomTimeline.StagedAttachment.file)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        commandNotice = nil
        // A command, unless it's a caption: a picture's or a file's.
        if attachments.isEmpty {
            switch SlashCommand.read(text) {
            case .message(let message):
                text = message
            case .unknown(let name):
                commandNotice = CommandNotice(text: "There’s no /\(name) command. To send a message starting with “/”, start it with “//”.", draft: draft)
                keepCommand()
                return
            case .command(let command, let arguments):
                let arguments = command.takesUserID
                    ? SlashCommand.replacingLeadingMention(in: arguments, composedMentions) : arguments
                switch command.action(arguments: arguments, ownServer: timeline.ownUserID.matrixServer) {
                case .failure(let problem):
                    commandNotice = CommandNotice(text: problem.message, draft: draft)
                    keepCommand()
                case .success(let action): perform(action, of: command, proxy)
                }
                return
            }
        }
        // An emoticon at the very end, with no space typed after it, as Element does.
        if account?.replacesEmoticons == true {
            text = TextEmoticons.replacingLast(in: text) { ComposerFormat.isInCode($0, in: text as NSString) }
        }
        let mentions = composedMentions
        let replyTo = replyTarget?.eventID
        draft = ""
        composedMentions = []
        replyTarget = nil
        stagedImages = []
        stagedFiles = []
        imageNotice = nil
        // The emptied composer kept, and no longer typing, said here: on macOS 13 the change
        // can go by without `onChanged(of: draft)` hearing of it, and the sent text would stay
        // on as the room's draft, back in the composer next time.
        keepDraft()
        noteTyping()
        scrollToBottom(proxy)
        if attachments.isEmpty {
            Task { await timeline.send(text, mentions: mentions, replyTo: replyTo) }
        } else {
            // With attachments, what was typed is their caption.
            timeline.send(attachments, caption: text, mentions: mentions, replyTo: replyTo)
        }
        // Sent from a view of older messages: it arrives at the end of the room, so go there.
        if timeline.focusedEvent != nil { room?.returnToLive() }
    }

    // MARK: Images

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.prompt = "Attach"
        panel.message = "Choose pictures or files to send"
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            if response == .OK { attach(panel.urls) }
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    /// Readies picked, pasted or dropped images and puts them in the composer.
    private func stage(_ sources: [ImageSource]) {
        guard !sources.isEmpty else { return }
        guard editTarget == nil else {
            imageNotice = "Finish editing to attach images."
            return
        }
        imageNotice = nil
        Task {
            // If the server's size limit isn't known yet, the server itself will say so on upload.
            let limit = media.uploadLimit
            for source in sources {
                guard stagedImages.count + stagedFiles.count < Self.mostAttachmentsAtOnce else {
                    imageNotice = "Up to \(Self.mostAttachmentsAtOnce) pictures and files can be sent at once."
                    break
                }
                // Decoding and scaling can take a moment for a large photo: not on the main thread.
                let result = await Task.detached(priority: .userInitiated) {
                    Result { try ImagePreparer.prepare(source, uploadLimit: limit) }
                }.value
                switch result {
                case .success(let image): stagedImages.append(image)
                case .failure(let error):
                    imageNotice = (error as? ImagePreparationError)?.message ?? "That image couldn’t be read."
                }
            }
            focusComposer()
        }
    }

    /// Readies picked, dropped or pasted files and puts them in the composer: pictures as
    /// pictures (shown in the conversation), anything else as a file. A picture Huddle can't
    /// read (an SVG, say) goes as a file too.
    private func attach(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        guard editTarget == nil else {
            imageNotice = "Finish editing to attach files."
            return
        }
        imageNotice = nil
        Task {
            let limit = media.uploadLimit
            for url in urls {
                guard stagedImages.count + stagedFiles.count < Self.mostAttachmentsAtOnce else {
                    imageNotice = "Up to \(Self.mostAttachmentsAtOnce) pictures and files can be sent at once."
                    break
                }
                let isPicture = (try? url.resourceValues(forKeys: [.contentTypeKey]).contentType)?.conforms(to: .image) == true
                if isPicture {
                    let result = await Task.detached(priority: .userInitiated) {
                        Result { try ImagePreparer.prepare(.file(url), uploadLimit: limit) }
                    }.value
                    switch result {
                    case .success(let image):
                        stagedImages.append(image)
                        continue
                    case .failure(let error):
                        if let error = error as? ImagePreparationError, case .tooLarge = error {
                            imageNotice = error.message
                            continue
                        }
                        // Not one Huddle can draw: send it as a file.
                    }
                }
                do {
                    stagedFiles.append(try await FilePreparer.prepare(url, uploadLimit: limit))
                } catch {
                    imageNotice = (error as? FilePreparationError)?.message ?? "“\(url.lastPathComponent)” couldn’t be read."
                }
            }
            focusComposer()
        }
    }

    // MARK: Replies

    private func startReply(to message: MessageRow) {
        guard let target = ReplyPreview(replyingTo: message, contactName: timeline.contactName) else { return }
        if editTarget != nil { finishEdit() }
        replyTarget = target
        focusComposer()
    }

    /// Goes to the message a reply answers and lights it up, loading older history if it has to.
    /// One already in view, all of it, only lights up: moving the conversation would lose the
    /// reader's place for nothing.
    private func showOriginal(_ reply: ReplyPreview, _ proxy: ScrollViewProxy) {
        if let row = timeline.rows.first(where: { $0.eventID == reply.eventID }),
           usesTable ? tableBox.controller.isFullyVisible(row.id) : place.isFullyVisible(row.id) {
            withAnimation(.easeOut(duration: 0.2)) { highlightedRow = row.id }
            fadeHighlight(of: row.id)
            return
        }
        jump(to: reply.eventID, proxy)
    }

    /// Goes to a message and lights it up. In the room, one that isn't loaded opens in a view
    /// of its own, around it: loading the room's history up to a message far back would be
    /// slow, and leave every later moment in the room slow too. A thread is short enough to
    /// page back through.
    private func jump(to eventID: String, _ proxy: ScrollViewProxy) {
        stopGoingToStart()
        if let row = timeline.rows.first(where: { $0.eventID == eventID }) {
            if drawRow(row.id) {
                DispatchQueue.main.async { show(row.id, proxy) }
            } else {
                show(row.id, proxy)
            }
            return
        }
        if let room {
            if timeline.focusedEvent != nil, room.live.rows.contains(where: { $0.eventID == eventID }) {
                // Recent enough to be in the room as it is now: back there, to it.
                room.live.requestedJump = eventID
                room.returnToLive()
            } else {
                room.focus(eventID)
            }
            return
        }
        guard searchingFor == nil else { return }
        searchingFor = eventID
        searchTask = Task {
            let rowID = await timeline.rowID(forEvent: eventID)
            searchingFor = nil
            guard !Task.isCancelled else { return }
            guard let rowID else {
                // Too far back, or not something the server will give us.
                if !DevHooks.mutesAudio { NSSound.beep() }
                return
            }
            if drawRow(rowID) {
                DispatchQueue.main.async { show(rowID, proxy) }
            } else {
                show(rowID, proxy)
            }
        }
    }

    /// Scrolls to a row and lights it up for a moment.
    private func show(_ rowID: String, _ proxy: ScrollViewProxy, animated: Bool = true) {
        // Leaving the newest message on purpose: don't follow it back, and don't let a held
        // reading place pull the view back to where it was.
        followsNewest = false
        place.heldRow = nil
        showingRowUntil = Date().addingTimeInterval(0.6)
        viewWillMove(for: 0.7)
        // Where the row will be once what's around it has loaded isn't known yet: it's put back
        // in the middle as that changes, and once more as the scroll comes to rest.
        settling = SettlingRow(id: rowID, since: .now, until: .now.addingTimeInterval(3))
        if usesTable {
            // In the middle, and kept there as what's around it loads, until the reader scrolls.
            tableJump(to: rowID, anchor: .center, animated: animated, holdFor: 3)
            withAnimation(.easeOut(duration: 0.2)) { highlightedRow = rowID }
        } else if animated {
            withAnimation(.snappy(duration: 0.3)) {
                proxy.scrollTo(rowID, anchor: .center)
                highlightedRow = rowID
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { recentre(proxy) }
        } else {
            jump(proxy, to: rowID, anchor: .center)
            withAnimation(.easeOut(duration: 0.2)) { highlightedRow = rowID }
        }
        fadeHighlight(of: rowID)
    }

    /// A row just lit up goes back to how it was, after a moment.
    private func fadeHighlight(of rowID: String) {
        Task {
            try? await Task.sleep(seconds: 1.8)
            if highlightedRow == rowID {
                withAnimation(.easeOut(duration: 0.6)) { highlightedRow = nil }
            }
        }
    }

    /// Puts the row just gone to back in the middle, while it settles.
    private func recentre(_ proxy: ScrollViewProxy) {
        // The table keeps the place itself, in the pass that changes it.
        guard !usesTable else { return }
        guard let settling else { return }
        guard Date() < settling.until, !input.hasInput(since: settling.since) else {
            self.settling = nil
            return
        }
        jump(proxy, to: settling.id, anchor: .center)
    }

    // MARK: Editing

    /// Puts a message in the composer to be changed. Whatever was being written is set aside
    /// and comes back when the edit is saved or cancelled.
    private func startEdit(_ message: MessageRow) {
        guard let kind = message.editKind,
              let original = ReplyPreview(replyingTo: message, contactName: timeline.contactName) else { return }
        if editTarget == nil {
            stashedDraft = StashedDraft(text: draft, mentions: composedMentions, reply: replyTarget, images: stagedImages,
                                        files: stagedFiles)
            followedBeforeEdit = followsNewest
        }
        let restored = kind == .text
            ? MentionComposer.draft(body: message.editableText, html: message.html, mentionsRoom: message.mentionsRoom,
                                    contactName: timeline.contactName)
            : (text: message.editableText, mentions: [])
        draft = restored.text
        composedMentions = restored.mentions
        replyTarget = nil
        stagedImages = []
        stagedFiles = []
        imageNotice = nil
        dismissedQuery = nil
        editTarget = EditTarget(itemID: message.itemID, kind: kind, text: restored.text, original: original)
        focusComposer(at: NSRange(location: (restored.text as NSString).length, length: 0))
    }

    private func saveEdit(_ edit: EditTarget) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard edit.kind == .caption || !text.isEmpty else { return }
        let mentions = composedMentions
        finishEdit()
        guard text != edit.text.trimmingCharacters(in: .whitespacesAndNewlines) else { return }
        Task { await timeline.edit(edit.itemID, kind: edit.kind, to: text, mentions: mentions) }
    }

    /// Where this composer's unsent message is kept: the room, or the thread in it.
    private var draftKey: String {
        timeline.threadRoot.map { "\(timeline.roomID)|\($0)" } ?? timeline.roomID
    }

    /// What was being written here before going elsewhere, back in the composer.
    private func restoreDraft() {
        guard draft.isEmpty, stagedImages.isEmpty, stagedFiles.isEmpty,
              let saved = account?.draft(for: draftKey) else { return }
        // Back as it was left, not animated in: the send button turned from the microphone into
        // the arrow every time the room was opened.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            restoredDraft = saved.text
            draft = saved.text
            composedMentions = saved.mentions
            replyTarget = saved.reply
            stagedImages = saved.images
            stagedFiles = saved.files
        }
    }

    /// Whether a room was chosen by clicking it in the room list, which took the keyboard as it
    /// was clicked. The list is the window's only table (SwiftUI's List is one underneath).
    private static func isClickInRoomList(_ event: NSEvent?) -> Bool {
        guard let event, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event.type),
              let list = event.window?.firstResponder as? NSTableView else { return false }
        return list.visibleRect.contains(list.convert(event.locationInWindow, from: nil))
    }

    /// The cursor back where it was left in the composer (`left`), or at the end of what's there,
    /// once the composer has the keyboard: a thread's comes a moment after its room's, as the
    /// panel fades in, so this checks back a few times.
    private func putCursorBack(_ left: NSRange?, attempt: Int = 0) {
        if let editor = composerEditor ?? (NSApp.keyWindow ?? MainWindow.window)?.firstResponder as? NSTextView,
           editor.isEditable, editor.string == draft {
            Self.placeCursor(left, in: editor)
            return
        }
        guard attempt < 16 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { putCursorBack(left, attempt: attempt + 1) }
    }

    /// Puts back what was selected in a composer as it was left, or else the cursor at the end.
    /// Never everything selected, as a field taking the keyboard leaves it, to be typed over.
    static func placeCursor(_ left: NSRange?, in editor: NSTextView) {
        let length = (editor.string as NSString).length
        var range = NSRange(location: length, length: 0)
        if let left, NSMaxRange(left) <= length, left.length < length { range = left }
        editor.setSelectedRange(range)
        editor.scrollRangeToVisible(range)
    }

    /// The composer's editor, while the composer has the keyboard.
    private var composerEditor: NSTextView? {
        composerField.field?.messageEditor
    }

    /// A message as its reminder will say it: who wrote it, where, and a line of it.
    private func reminderSubject(for message: MessageRow) -> ReminderSubject? {
        guard let eventID = message.eventID else { return nil }
        return ReminderSubject(roomID: timeline.roomID, eventID: eventID, threadRootID: message.threadRootID,
                               senderName: message.senderName, roomName: timeline.room.displayName() ?? "",
                               text: ReplyPreview(replyingTo: message, contactName: timeline.contactName)?.text ?? "",
                               due: timeline.reminders[eventID])
    }

    /// Sets a reminder for a message, or (nil) takes it off.
    private func setReminder(for message: MessageRow, at due: Date?) {
        guard let account, let subject = reminderSubject(for: message) else { return }
        if let due {
            account.remind(about: subject, at: due)
        } else if let reminder = account.reminder(forEvent: subject.eventID) {
            account.removeReminder(reminder.id)
        }
    }

    /// Asks when to be reminded of a message, on a calendar and a clock.
    private func askReminderTime(for message: MessageRow) {
        guard let account, account.sheet == nil, let subject = reminderSubject(for: message) else { return }
        account.sheet = .reminder(subject)
    }

    /// Pastes text copied with its formatting into the composer, as Markdown, the people it
    /// mentions as mentions; false to paste it as text.
    private func pasteFormatted(into editor: NSTextView) -> Bool {
        // Without Markdown, its formatting would arrive as Markdown sent as typed.
        guard timeline.usesMarkdown() else { return false }
        let pasted = ComposerPaste.paste(into: editor) { userID, name in
            "@" + (timeline.contactName(userID) ?? name)
        }
        guard let pasted else { return false }
        for each in pasted {
            let mention = ComposedMention(label: each.label, userID: each.userID, name: each.name)
            if !composedMentions.contains(mention) { composedMentions.append(mention) }
        }
        return true
    }

    /// Follows the cursor in the composer: for the suggestions, and to put it back on coming back.
    private func followSelection(in editor: NSTextView) {
        if editor is GrowingTextView {
            // macOS 12's field, known since it took the keyboard (`onEditing`).
            guard editor === composerField.field else { return }
        } else {
            guard editor.isFieldEditor, let field = editor.delegate as? NSTextField,
                  field === composerField.field || composerField.isComposers(field) else { return }
            ComposerWrapWidth.keep(editor)
            // Told apart by its text the first time it's seen, as it takes the keyboard (all of it
            // selected); by the field after that, as its text runs a moment ahead of `draft`.
            if field !== composerField.field {
                guard composerFocused, editor.string == draft, editor === editor.window?.firstResponder else { return }
                composerField.field = field
                ComposerFormat.shared.register(field)
            }
        }
        let range = editor.selectedRange()
        if composerSelection != range { composerSelection = range }
        // Not everything selected as the field took the keyboard: that's not where the cursor was.
        if range.length == 0 || range.length < (editor.string as NSString).length {
            account?.composerSelections[draftKey] = range
        } else if let cursor = composerField.cursor, Date() < cursor.until {
            // Once the field has finished taking it (`focusComposer`).
            DispatchQueue.main.async {
                guard editor.selectedRange() == range, composerEditor === editor else { return }
                Self.placeCursor(cursor.range, in: editor)
            }
        }
    }

    /// Gives the composer the keyboard, the cursor at `cursor`, or else where it was left. A field
    /// that takes the keyboard selects all it holds, and the next letter typed, or emoji picked,
    /// would take the place of the whole message.
    private func focusComposer(at cursor: NSRange? = nil) {
        composerField.cursor = (cursor ?? account?.composerSelections[draftKey], Date().addingTimeInterval(1))
        composerFocused = true
    }

    /// Keeps what is being written here (while editing, what was set aside for it).
    private func keepDraft() {
        guard let account else { return }
        let current = editTarget != nil ? stashedDraft
            : StashedDraft(text: draft, mentions: composedMentions, reply: replyTarget,
                           images: stagedImages, files: stagedFiles)
        account.keepDraft(current, for: draftKey)
    }

    /// Leaves editing and puts back what was being written before.
    private func finishEdit() {
        let stash = stashedDraft
        stashedDraft = StashedDraft()
        editTarget = nil
        if followedBeforeEdit { returnsToNewest = true }
        followedBeforeEdit = false
        draft = stash.text
        restoredDraft = stash.text
        composedMentions = stash.mentions
        replyTarget = stash.reply
        stagedImages = stash.images
        stagedFiles = stash.files
    }

    /// Up arrow: moves through suggestions; in an empty composer, edits your last message.
    private func upArrow() -> KeyResult {
        if suggestionCount > 0 { return moveSuggestion(-1) }
        guard draft.isEmpty, editTarget == nil, stagedImages.isEmpty, stagedFiles.isEmpty,
              let message = timeline.rows.reversed().lazy.compactMap(\.message)
                .first(where: { $0.isOwn && ($0.editKind == .text || $0.editKind == .emote) })
        else { return .ignored }
        startEdit(message)
        return .handled
    }

    // MARK: Deleting and forwarding

    private func askToDelete(_ message: MessageRow) {
        if message.sendState != nil {
            // Never reached anyone: nothing to confirm.
            Task { await timeline.discard(message.itemID) }
        } else {
            pendingDeletion = message
        }
    }

    private func startForward(_ message: MessageRow) {
        guard let preview = ReplyPreview(replyingTo: message, contactName: timeline.contactName),
              let content = timeline.forwardableContent(for: message.itemID) else {
            if !DevHooks.mutesAudio { NSSound.beep() }
            return
        }
        forwarding = ForwardRequest(preview: preview, content: content)
    }

    // MARK: New thread replies

    /// Replies to threads you haven't seen. A reply to an old thread shows only under its root
    /// message, which may be far back or not loaded at all; this says there is one, and opens
    /// it (or the list of threads, for several).
    @ViewBuilder private var newThreadReplies: some View {
        if let room, timeline.threadRoot == nil {
            let threads = room.live.newThreads
            ZStack {
                if !threads.isEmpty {
                    NewThreadRepliesPill(threads: threads) {
                        if threads.count == 1, let open = onOpenThread {
                            open(threads[0].id)
                        } else {
                            room.showThreads?()
                        }
                    }
                    .padding(.top, 10)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy(duration: 0.25), value: threads.isEmpty)
        }
    }

    // MARK: What's new

    /// What's new and starts above what's in view, if the user hasn't been there yet.
    private var newAbove: NewLine.Messages? {
        guard room != nil, timeline.isLive, let new = timeline.unseenNew else { return nil }
        return switch newLinePlace {
        case .inView, .below: nil
        // Not drawn: not loaded yet, or further up than what's drawn; or about to be, when it's
        // told to be in view before the pill is due.
        case .above, .notDrawn: new
        }
    }

    /// A room opens at its newest message, however much is new: this says how much, and goes to
    /// where it starts.
    @ViewBuilder private func newMessagesAbove(_ proxy: ScrollViewProxy) -> some View {
        if room != nil, timeline.isLive {
            NewMessagesPillPlace(new: newAbove, isLooking: timeline.isLookingForNew, isLoading: isLoadingToNew,
                                 go: { goToNew(proxy) }, dismiss: timeline.markNewSeen)
        }
    }

    /// To where what's new starts, its "New" line near the top of the view with the end of what
    /// was read before it; loading up to there first if need be.
    private func goToNew(_ proxy: ScrollViewProxy) {
        guard timeline.isLive, let new = timeline.newMessages, !isLoadingToNew else { return }
        guard new.first == nil else { return showNewLine(proxy) }
        isLoadingToNew = true
        Task {
            let isLoaded = await timeline.loadToNew()
            isLoadingToNew = false
            guard isShown else { return }
            if isLoaded {
                showNewLine(proxy)
            } else if let eventID = timeline.fullyReadEventID {
                // Further back than is worth loading: around the last message read, on its own.
                timeline.markNewSeen()
                room?.focus(eventID)
            }
        }
    }

    private func showNewLine(_ proxy: ScrollViewProxy) {
        timeline.markNewSeen()
        // Leaving the newest message on purpose, as for any message gone to (`show`): from now, not
        // to be taken back to it by what has only just loaded.
        followsNewest = false
        place.heldRow = nil
        showingRowUntil = Date().addingTimeInterval(0.6)
        viewWillMove(for: 0.7)
        _ = drawRow(NewLine.id)
        if usesTable {
            // Now, or as soon as the table has it.
            tableBox.controller.show(NewLine.id, at: .top(Self.readAboveNew), holdFor: 3, animated: !reduceMotion)
        } else {
            DispatchQueue.main.async { proxy.scrollTo(NewLine.id, anchor: .top) }
        }
    }

    // MARK: Paging (Page Up, Page Down)

    /// A screenful back, or on. Not the view itself, only what it moves: held while it's on screen.
    private var page: (_ towardNewest: Bool) -> Void {
        { [weak input, weak tableBox, weak place, usesTable] towardNewest in
            input?.paged(towardNewest: towardNewest)
            if usesTable {
                tableBox?.controller.page(towardNewest: towardNewest,
                                          animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            } else if towardNewest {
                place?.scrollView?.scrollPageDown(nil)
            } else {
                place?.scrollView?.scrollPageUp(nil)
            }
        }
    }

    // MARK: The two ends (Home, End)

    private func go(to end: HistoryEnd, _ proxy: ScrollViewProxy) {
        switch end {
        case .start: goToStart(proxy)
        case .startOfLoaded: showStart(proxy)
        case .newest:
            stopGoingToStart()
            if timeline.focusedEvent != nil { room?.returnToLive() } else { scrollToBottom(proxy) }
        }
    }

    /// To the very start of the room, or thread. Paging back through all of a room would take
    /// minutes, and leave it slow: unless it's nearly all loaded, the server says what its first
    /// event is, and the history opens there, in a view of its own (as for a message far back). A
    /// thread is short enough to page through.
    private func goToStart(_ proxy: ScrollViewProxy) {
        guard startTask == nil else { return }
        guard timeline.hasMoreHistory, !timeline.isAtStart else { return showStart(proxy) }
        if timeline.focusedEvent != nil, let room, !room.live.hasMoreHistory {
            // All of it is loaded in the room as it is now: back there, to its start.
            room.live.requestedEnd = .start
            room.returnToLive()
            return
        }
        let asked = Date()
        // Gone on reading instead, the server taking its time: they stay where they are. (Not for
        // what's left of the scroll the key came in the middle of.)
        let isWanted = { [input] in !input.hasInput(since: asked.addingTimeInterval(1)) }
        startTask = Task {
            let said = Task {
                try? await Task.sleep(seconds: 0.4)
                if !Task.isCancelled { withAnimation(.snappy(duration: 0.25)) { isGoingToStart = true } }
            }
            defer {
                said.cancel()
                // Stopped, another may have begun.
                if !Task.isCancelled { stopGoingToStart() }
            }
            var first: String?
            if let room, let account {
                async let found = try? account.firstEvent(inRoom: timeline.roomID)
                // A short room's start may be this near.
                if timeline.isLive, await timeline.loadOlder(quietly: true) {
                    try? await Task.sleep(milliseconds: 120)
                }
                first = await found
                guard !Task.isCancelled, isWanted() else { return }
                if timeline.hasMoreHistory, let first { return room.focusStart(first) }
            } else {
                _ = await timeline.loadToStart(while: isWanted)
                guard !Task.isCancelled, isWanted() else { return }
            }
            showStart(proxy)
        }
    }

    private func stopGoingToStart() {
        startTask?.cancel()
        startTask = nil
        if isGoingToStart { withAnimation(.snappy(duration: 0.25)) { isGoingToStart = false } }
    }

    /// The first there is, at the top of the view.
    private func showStart(_ proxy: ScrollViewProxy) {
        guard let first = timeline.rows.first else { return }
        // Leaving the newest message on purpose, as for any message gone to (`show`).
        followsNewest = false
        place.heldRow = nil
        settling = nil
        centersFocusUntil = nil
        showingRowUntil = Date().addingTimeInterval(0.6)
        viewWillMove(for: 0.7)
        startShown = Date()
        _ = drawRow(first.id)
        if usesTable {
            // Now, or as soon as the table has it; and there still as what's under it loads.
            tableBox.controller.show(first.id, at: .top(0), holdFor: 3)
        } else {
            DispatchQueue.main.async { proxy.scrollTo(first.id, anchor: .top) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            // All of it fits in the view, the newest message too: that's followed still.
            if isAtBottom, timeline.focusedEvent == nil { followsNewest = true }
        }
    }

    /// How much of what was read shows above the "New" line gone to, in points.
    private static let readAboveNew: CGFloat = 64

    // MARK: Pinned messages

    /// The pinned messages that have loaded, most recently pinned first.
    private var pinnedMessages: [MessageRow] {
        guard let pins = room?.pins else { return [] }
        var byID: [String: MessageRow] = [:]
        for case let message? in pins.rows.map(\.message) {
            if let id = message.eventID { byID[id] = message }
        }
        return pins.pinnedEventIDs.reversed().compactMap { byID[$0] }
    }

    @ViewBuilder private func pinnedBanner(_ proxy: ScrollViewProxy) -> some View {
        let messages = pinnedMessages
        if let room, !messages.isEmpty, account?.hiddenPinBanners.contains(timeline.roomID) != true {
            let index = min(room.pinIndex.wrappedValue, messages.count - 1)
            PinnedBanner(messages: messages, index: index, contactName: timeline.contactName, showAll: room.showPinned) {
                guard let eventID = messages[index].eventID else { return }
                jump(to: eventID, proxy)
            } step: { step in
                withAnimation(.snappy(duration: 0.3)) {
                    room.pinIndex.wrappedValue = (index + step + messages.count) % messages.count
                }
            } hide: {
                withAnimation(.snappy(duration: 0.25)) { _ = account?.hiddenPinBanners.insert(timeline.roomID) }
            }
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    // MARK: Mentions

    /// The draft up to the cursor, where a mention or an emoji's name is typed: anywhere in it,
    /// not only at the end. All of it until the cursor is known (the composer hasn't had the
    /// keyboard); nothing while text is selected.
    private var typedBeforeCursor: Substring? {
        guard let selection = composerSelection else { return draft[...] }
        guard selection.length == 0,
              let cursor = Range(selection, in: draft)?.lowerBound else { return nil }
        return draft[..<cursor]
    }

    /// What follows an "@" just before the cursor, while a mention is being typed.
    private var mentionQuery: String? {
        mentionStart.flatMap { at in typedBeforeCursor.map { String($0[$0.index(after: at)...]) } }
    }

    /// Where the "@" of a mention being typed is.
    private var mentionStart: String.Index? {
        guard let typed = typedBeforeCursor, let at = typed.lastIndex(of: "@") else { return nil }
        if at > typed.startIndex, !typed[typed.index(before: at)].isWhitespace { return nil }
        return typed[typed.index(after: at)...].contains(where: \.isWhitespace) ? nil : at
    }

    /// What follows a "#" just before the cursor while a room is being linked to ("#gen"): a
    /// letter at least, so a heading being begun ("# ", "##") isn't taken for one.
    private var roomQuery: String? {
        roomStart.flatMap { hash in typedBeforeCursor.map { String($0[$0.index(after: hash)...]) } }
    }

    /// Where the "#" of a room being linked to is: at the start of a word, with no space after.
    private var roomStart: String.Index? {
        guard let typed = typedBeforeCursor, let hash = typed.lastIndex(of: "#") else { return nil }
        if hash > typed.startIndex, !typed[typed.index(before: hash)].isWhitespace { return nil }
        let query = typed[typed.index(after: hash)...]
        return query.isEmpty || query.contains(where: \.isWhitespace) ? nil : hash
    }

    /// People for an "@", or rooms for a "#".
    private var suggestions: [MentionCandidate] {
        if roomQuery != nil { return roomSuggestions }
        guard let query = mentionQuery, "@" + query != dismissedQuery else { return [] }
        return MentionCandidate.match(query: query, members: timeline.members, contactName: timeline.contactName)
    }

    /// The rooms (not direct chats, nor spaces) this account is in whose name or address
    /// starts with what's typed after a "#", or has a word that does; the most recently
    /// active first.
    private var roomSuggestions: [MentionCandidate] {
        guard let query = roomQuery, "#" + query != dismissedQuery, let account else { return [] }
        let needle = query.lowercased()
        let server = timeline.ownUserID.matrixServer
        var starts: [RoomSummary] = []
        var words: [RoomSummary] = []
        for room in account.allRooms where !room.isDirect && !room.isSpace && !room.isInvite {
            let name = room.name.lowercased()
            let address = room.alias.map { $0.dropFirst().lowercased() } ?? ""
            if name.hasPrefix(needle) || address.hasPrefix(needle) {
                starts.append(room)
            } else if name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains(where: { $0.hasPrefix(needle) }) {
                words.append(room)
            }
        }
        let recent: (RoomSummary, RoomSummary) -> Bool = { ($0.timestamp ?? .distantPast) > ($1.timestamp ?? .distantPast) }
        return (starts.sorted(by: recent) + words.sorted(by: recent)).prefix(6).map { room in
            MentionCandidate(id: room.id, name: room.name, avatarURL: room.avatarURL,
                             link: RoomLink.target(alias: room.alias, roomID: room.id, server: server),
                             address: room.alias)
        }
    }

    private func moveSuggestion(_ step: Int) -> KeyResult {
        let count = suggestionCount
        guard count > 0 else { return .ignored }
        suggestionIndex = (suggestionIndex + step + count) % count
        return .handled
    }

    /// A line break where the cursor is, put in by the field's own editor, so the field grows and
    /// the text stays where it was typed. In a list or a quote, the next line carries it on (or,
    /// from an empty item, ends it: ComposerFormat.lineBreak).
    private func insertLineBreak() -> KeyResult {
        // The window the key went to: the key window, while Huddle is the app in front.
        let window = NSApp.currentEvent?.window ?? NSApp.keyWindow
        guard let editor = window?.firstResponder as? NSTextView else { return .ignored }
        if let carried = ComposerFormat.lineBreak(at: editor.selectedRange(), in: editor.string as NSString) {
            ComposerFormat.perform(carried, in: editor)
        } else {
            editor.insertNewlineIgnoringFieldEditor(nil)
        }
        return .handled
    }

    private func pickSelectedSuggestion() -> KeyResult {
        let people = suggestions
        if !people.isEmpty {
            pick(people[min(suggestionIndex, people.count - 1)])
            return .handled
        }
        let emoji = emojiSuggestions
        if !emoji.isEmpty {
            pick(emoji: emoji[min(suggestionIndex, emoji.count - 1)])
            return .handled
        }
        let commands = commandSuggestions
        guard !commands.isEmpty else { return .ignored }
        // Typed in full, one that runs with nothing after it ("/who"): Return runs it.
        if SlashCommand.typedInFull(draft) != nil { return .ignored }
        pick(command: commands[min(suggestionIndex, commands.count - 1)])
        return .handled
    }

    private func pick(_ candidate: MentionCandidate) {
        guard let at = candidate.isRoomLink ? roomStart : mentionStart, let typed = typedBeforeCursor else { return }
        let mention = ComposedMention(candidate, contactName: candidate.isRoom || candidate.isRoomLink ? nil : timeline.contactName(candidate.id))
        // Followed by a space, unless one is already there: then the cursor goes past it. A person
        // starting the message, with a dash: who it's for, where Element's colon ("Bob:") reads as
        // if they said what follows (its "Insert a trailing colon", ElementPreferences.swift).
        let spaced = typed.endIndex < draft.endIndex && draft[typed.endIndex] == " "
        let dashed = at == draft.startIndex && !candidate.isRoom && !candidate.isRoomLink
            && account?.addsDashAfterLeadingMention != false
        replaceInDraft(NSRange(at..<typed.endIndex, in: draft),
                       with: mention.label + (dashed ? (spaced ? " -" : " - ") : (spaced ? "" : " ")))
        if spaced { composerEditor?.moveForward(nil) }
        if !composedMentions.contains(mention) { composedMentions.append(mention) }
        composerFocused = true
    }

    // MARK: Emoji by name

    /// What follows a ":" just before the cursor while an emoji is being typed by name (":thu"):
    /// two characters at least, the colon at the start or after something other than a letter or
    /// digit, so a time ("10:30") or a link ("https://") isn't taken for one.
    private var emojiQuery: String? {
        emojiStart.flatMap { colon in typedBeforeCursor.map { String($0[$0.index(after: colon)...]) } }
    }

    /// Where the ":" of an emoji's name being typed is.
    private var emojiStart: String.Index? {
        guard let typed = typedBeforeCursor, let colon = typed.lastIndex(of: ":"),
              Self.opensShortcode(typed, at: colon) else { return nil }
        let query = typed[typed.index(after: colon)...]
        return query.count >= 2 && query.allSatisfy(Self.isShortcodeCharacter) ? colon : nil
    }

    private static func isShortcodeCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_" || character == "+" || character == "-"
    }

    /// Whether the colon at `colon` can start a shortcode: at the start, or after anything but a
    /// letter or digit (a space, punctuation, another emoji).
    private static func opensShortcode(_ text: some StringProtocol, at colon: String.Index) -> Bool {
        guard colon > text.startIndex else { return true }
        let before = text[text.index(before: colon)]
        return !(before.isLetter || before.isNumber)
    }

    /// The suggestions being typed for, as `dismissedQuery` keeps them: "@name", "#room" or
    /// ":name".
    private var activeQuery: String? {
        roomQuery.map { "#" + $0 } ?? mentionQuery.map { "@" + $0 } ?? emojiQuery.map { ":" + $0 }
            ?? commandQuery.map { "/" + $0 }
    }

    /// Emoji for a name typed after a ":": Unicode's, and the custom ones to write with here.
    private var emojiSuggestions: [EmojiChoice] {
        // Element's "Enable Emoji suggestions while typing" (ElementPreferences.swift).
        guard account?.suggestsEmoji != false, mentionQuery == nil, roomQuery == nil, let query = emojiQuery,
              ":" + query != dismissedQuery else { return [] }
        return EmojiChoice.suggestions(for: query, custom: timeline.emoticons(), limit: 6)
    }

    /// How many suggestions are showing: people for an "@", rooms for a "#", emoji for a ":", or
    /// commands for a "/" at the start.
    private var suggestionCount: Int {
        let people = suggestions.count
        if people > 0 { return people }
        let emoji = emojiSuggestions.count
        return emoji > 0 ? emoji : commandSuggestions.count
    }

    /// Puts the emoji picked in place of its name being typed: one of Unicode's as itself, a
    /// custom one as its name in colons (":blobcat:"), which is sent as its picture.
    private func pick(emoji choice: EmojiChoice) {
        guard let colon = emojiStart, let typed = typedBeforeCursor else { return }
        let range = NSRange(colon..<typed.endIndex, in: draft)
        switch choice {
        case .unicode(let entry): replaceInDraft(range, with: entry.emoji)
        case .custom(let emoticon): replaceInDraft(range, with: emoticon.code)
        }
        EmojiCatalog.noteUse(of: choice.key)
        composerFocused = true
    }

    /// Code stays as typed: where macOS's double-space period has just gone into code
    /// (ComposerFormat.doubleSpacePeriodInCode), the two spaces typed go back, once the field has
    /// finished with the second. Plain text keeps it, if the Mac is set to. The next keys can come
    /// first: so long as all before the period is as it was, the two spaces go back in its place
    /// (as long as it), the cursor staying where those keys left it.
    private func keepCodeAsTyped(from old: String, to new: String) {
        guard let range = ComposerFormat.doubleSpacePeriodInCode(from: old, to: new) else { return }
        let upToIt = (new as NSString).substring(to: NSMaxRange(range))
        DispatchQueue.main.async {
            let current = draft as NSString
            guard NSMaxRange(range) <= current.length, current.substring(to: NSMaxRange(range)) == upToIt else { return }
            if let editor = composerEditor, editor.string == draft {
                let selection = editor.selectedRange()
                editor.insertText("  ", replacementRange: range)
                editor.setSelectedRange(selection)
            } else if let swiftRange = Range(range, in: draft) {
                draft.replaceSubrange(swiftRange, with: "  ")
            }
        }
    }

    /// A shortcode closed with its colon as it's typed (":tada:", ":fire:") becomes its emoji,
    /// as in Slack, wherever in the message it's typed. Only as the closing colon is typed: a
    /// message put in to be edited, or text pasted, keeps what it says.
    private func completeShortcode(from old: String, to new: String) {
        let oldUTF8 = old.utf8, newUTF8 = new.utf8
        guard newUTF8.count == oldUTF8.count + 1 else { return }
        var oldEnd = oldUTF8.endIndex, newEnd = newUTF8.endIndex
        while oldEnd > oldUTF8.startIndex {
            let prevOld = oldUTF8.index(before: oldEnd)
            let prevNew = newUTF8.index(before: newEnd)
            guard oldUTF8[prevOld] == newUTF8[prevNew] else { break }
            oldEnd = prevOld
            newEnd = prevNew
        }
        var closing = newUTF8.index(before: newEnd)
        guard newUTF8[closing] == UInt8(ascii: ":") else { return }
        while newEnd < newUTF8.endIndex, newUTF8[newEnd] == UInt8(ascii: ":") {
            closing = newEnd
            oldEnd = oldUTF8.index(after: oldEnd)
            newEnd = newUTF8.index(after: newEnd)
        }
        guard old[..<oldEnd] == new[..<closing] else { return }
        let body = new[..<closing]
        guard let colon = body.lastIndex(of: ":"), Self.opensShortcode(body, at: colon) else { return }
        let code = body[body.index(after: colon)...]
        guard !code.isEmpty, code.allSatisfy(Self.isShortcodeCharacter),
              // A custom emoji's, for one to write with here, stays as typed: it's sent as its picture.
              timeline.emoticons().emoticon(forShortcode: String(code)) == nil,
              let emoji = EmojiCatalog.emoji(forShortcode: String(code)) else { return }
        let range = NSRange(colon...closing, in: new)
        EmojiCatalog.noteUse(of: emoji)
        // Once the field has finished with the colon typed, and only if nothing came after it.
        DispatchQueue.main.async {
            guard draft == new else { return }
            replaceInDraft(range, with: emoji)
        }
    }

    /// An emoticon (":)", "<3") becomes its emoji as a space or a new line is typed after it, when
    /// Element's "Automatically replace plain text emoji" is on (TextEmoticons). Not in code.
    private func replaceEmoticon(from old: String, to new: String) {
        guard account?.replacesEmoticons == true, !new.isEmpty,
              new.utf8.count > old.utf8.count, new.utf8.count <= old.utf8.count + 3 else { return }
        var oldEnd = old.endIndex, newEnd = new.endIndex
        while oldEnd > old.startIndex, newEnd > new.startIndex {
            let prevOld = old.index(before: oldEnd)
            let prevNew = new.index(before: newEnd)
            guard old[prevOld] == new[prevNew] else { break }
            oldEnd = prevOld
            newEnd = prevNew
        }
        guard newEnd > new.startIndex else { return }
        var typed = new.index(before: newEnd)
        guard new[typed].isWhitespace else { return }
        while newEnd < new.endIndex, new[newEnd] == new[typed] {
            typed = newEnd
            oldEnd = old.index(after: oldEnd)
            newEnd = new.index(after: newEnd)
        }
        guard old[..<oldEnd] == new[..<typed],
              let found = TextEmoticons.match(endingAt: typed, in: new) else { return }
        let range = NSRange(found.range, in: new)
        guard !ComposerFormat.isInCode(range.location, in: new as NSString) else { return }
        // Once the field has finished with the key typed, and only if nothing came after it.
        DispatchQueue.main.async {
            guard draft == new else { return }
            replaceInDraft(range, with: found.emoji)
        }
    }

    /// What Return and Shift-Return do in the message field, for VoiceOver.
    private var composerKeysHint: String {
        let does = editTarget == nil ? "sends" : "saves"
        return account?.sendsWithCommandReturn == true ? "Command-Return \(does). Return starts a new line."
                                                       : "Return \(does). Shift-Return starts a new line."
    }

    /// Puts `replacement` in place of part of the draft: through the field's own editor while it
    /// has the keyboard, as if typed there, so the cursor ends up just after it and Undo can
    /// take it back; otherwise in the draft itself.
    // MARK: Commands

    /// The name of a command being typed: what follows a "/" at the very start of the message,
    /// while the cursor is in it. Not in a caption, nor while editing a message.
    private var commandQuery: String? {
        guard editTarget == nil, stagedImages.isEmpty, stagedFiles.isEmpty, let typed = typedBeforeCursor,
              typed.hasPrefix("/"), !typed.hasPrefix("//"), !typed.contains(where: \.isWhitespace) else { return nil }
        return String(typed.dropFirst())
    }

    /// The commands whose names start with what's typed, those this account may use.
    private var commandSuggestions: [SlashCommand] {
        guard mentionQuery == nil, emojiQuery == nil, let query = commandQuery,
              "/" + query != dismissedQuery else { return [] }
        return SlashCommand.matching(query, allowed: timeline.permissions.allows)
    }

    /// A command picked from the suggestions, in place of its name as typed, with a space after
    /// it for what it takes.
    private func pick(command: SlashCommand) {
        guard let typed = typedBeforeCursor else { return }
        let wordEnd = draft[typed.endIndex...].firstIndex(where: \.isWhitespace) ?? draft.endIndex
        let spaced = wordEnd < draft.endIndex && draft[wordEnd] == " "
        replaceInDraft(NSRange(draft.startIndex..<wordEnd, in: draft), with: "/\(command.rawValue)" + (spaced ? "" : " "))
        if spaced { composerEditor?.moveForward(nil) }
        composerFocused = true
    }

    /// Does what a command says, for someone typed by their username alone ("bob") once it's
    /// known whose: the one person in the room with that username, or (for /invite, /msg and
    /// /whois) someone on this account's server that the server says has it. Otherwise the
    /// command stays, saying why.
    private func perform(_ action: SlashCommand.Action, of command: SlashCommand, _ proxy: ScrollViewProxy) {
        guard let typed = action.person, !SlashCommand.isUserID(typed) else { return perform(action, proxy) }
        let room = timeline.room
        let ownServer = timeline.ownUserID.matrixServer
        let typedDraft = draft
        Task {
            do {
                let userIDs: [String]
                if command.pool == .ignored {
                    userIDs = account?.ignoredUserIDs ?? []
                } else {
                    let pool = command.pool
                    userIDs = await Task.detached(priority: .userInitiated) {
                        guard let iterator = try? await room.members() else { return [String]() }
                        var ids: [String] = []
                        while let chunk = iterator.nextChunk(chunkSize: 500) {
                            for member in chunk where pool.includes(member.membership) {
                                ids.append(member.userId)
                            }
                        }
                        return ids
                    }.value
                }
                let userID: String
                switch SlashCommand.match(typed, among: userIDs) {
                case .one(let found):
                    userID = found
                case .nobody where command.looksBeyondRoom:
                    let guess = "@\(SlashCommand.username(typed)):\(ownServer)"
                    switch await account?.userExists(guess) {
                    case true?: userID = guess
                    case false?: throw AccountSession.AddressError.nobody(guess)
                    case nil: throw SlashCommand.Problem(message: "Your server won’t say whether \(guess) exists. To go ahead, type it in full.")
                    }
                case let match:
                    throw command.problem(with: typed, match)
                }
                // Typed over meanwhile: that's what's wanted now.
                guard draft == typedDraft else { return }
                perform(action.with(person: userID), proxy)
            } catch {
                guard draft == typedDraft else { return }
                commandNotice = CommandNotice(text: error.actionMessage, draft: draft)
                keepCommand()
            }
        }
    }

    /// Does what a command says. One that sends goes as a message does: as a reply, if one is
    /// being written. One that changes the room, or this account, shows in the room's history
    /// as the change is made; one that goes wrong is put back, saying why.
    private func perform(_ action: SlashCommand.Action, _ proxy: ScrollViewProxy) {
        let mentions = composedMentions
        let content: RoomMessageEventContentWithoutRelation
        switch action {
        case .emote(let text):
            content = MentionComposer.emoteContent(for: text, mentions: mentions, emoticons: timeline.emoticons(),
                                                   markdown: timeline.usesMarkdown())
        case .spoiler(let text):
            content = MentionComposer.spoilerContent(for: text, mentions: mentions, emoticons: timeline.emoticons(),
                                                     markdown: timeline.usesMarkdown())
        case .plain(let text): content = MentionComposer.plainContent(for: text, mentions: mentions)
        case .html(let html): content = MentionComposer.htmlContent(html)
        case .rainbow(let text, let isEmote):
            content = isEmote ? messageEventContentFromHtmlAsEmote(body: text, htmlBody: Rainbow.html(for: text))
                              : messageEventContentFromHtml(body: text, htmlBody: Rainbow.html(for: text))
        case .effect(let effect, let text):
            if let text {
                content = (try? messageEventContentNew(msgtype: .other(msgtype: effect.messageType, body: text)))
                    ?? MentionComposer.plainContent(for: text, mentions: [])
            } else {
                content = MentionComposer.emoteContent(for: effect.fallback, mentions: [], markdown: false)
            }
            // Played here at once, as Element plays it for whoever sends it: in the room, not a thread.
            if let live = room?.live, account?.showsChatEffects != false { live.effectToPlay = PlayedEffect(effect: effect) }
        case .showTopic:
            let topic = timeline.room.topic()?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            clearDraftForCommand()
            commandNotice = CommandNotice(text: topic.isEmpty ? "This room has no topic." : "Topic: \(topic)",
                                          isProblem: false, draft: "")
            return
        case .setTopic(let topic):
            runCommand("Couldn’t change the topic.") { try await timeline.room.setTopic(topic: topic) }
            return
        case .setRoomName(let name):
            runCommand("Couldn’t rename the room.") { try await timeline.room.setName(name: name) }
            return
        case .invite(let userID):
            runCommand("Couldn’t invite \(userID).") {
                if let failure = await account?.invite([userID], to: timeline.roomID).first { throw failure.error }
            }
            return
        case .join(let address):
            runCommand("Couldn’t join the room.") {
                guard let account else { return }
                let roomID = try await account.join(address: address)
                // Its composer takes the keyboard, as with Go to Room: you were writing.
                account.wantsComposerFocus = roomID
                account.showRoom(roomID, atNewest: true)
            }
            return
        case .leave:
            pendingCommand = .leave(name: timeline.room.displayName() ?? "this room")
            keepCommand()
            return
        case .remove(let userID, let reason):
            runCommand("Couldn’t remove \(userID).") { try await timeline.room.kickUser(userId: userID, reason: reason) }
            return
        case .ban(let userID, let reason):
            pendingCommand = .ban(userID: userID, reason: reason, room: timeline.room.displayName() ?? "this room")
            keepCommand()
            return
        case .unban(let userID):
            let room = timeline.room
            runCommand("Couldn’t unban \(userID).") {
                // Said plainly, rather than as the server says it ("membership=leave").
                if let member = try? await room.member(userId: userID), member.membership != .ban {
                    throw SlashCommand.Problem(message: "They aren’t banned from this room.")
                }
                try await room.unbanUser(userId: userID, reason: nil)
            }
            return
        case .ignore(let userID):
            runCommand("Couldn’t ignore \(userID).") {
                guard let account else { return }
                if account.isIgnoring(userID) { throw SlashCommand.Problem(message: "You’re ignoring them already.") }
                try await account.ignore(userID)
                commandNotice = CommandNotice(text: "You’re ignoring \(userID). Settings ▸ Ignored lists everyone you ignore.",
                                              isProblem: false, draft: "")
            }
            return
        case .unignore(let userID):
            runCommand("Couldn’t stop ignoring \(userID).") {
                guard let account else { return }
                guard account.isIgnoring(userID) else { throw SlashCommand.Problem(message: "You aren’t ignoring them.") }
                try await account.unignore(userID)
                commandNotice = CommandNotice(text: "You’re no longer ignoring \(userID).", isProblem: false, draft: "")
            }
            return
        case .whois(let userID):
            let room = timeline.room
            runCommand("") {
                let standing: String
                let name: String?
                if let member = try? await room.member(userId: userID) {
                    // Someone who has left has no name in the room: their own, then.
                    if let shown = member.displayName {
                        name = shown
                    } else {
                        name = try? await account?.profile(of: userID).displayName
                    }
                    standing = SlashCommand.standing(member.membership, role: member.suggestedRoleForPowerLevel,
                                                     powerLevel: member.powerLevel, reason: member.membershipChangeReason)
                } else {
                    // Never in the room: whoever has the ID, if anyone does.
                    guard let account else { return }
                    if await account.userExists(userID) == false { throw AccountSession.AddressError.nobody(userID) }
                    name = (try? await account.profile(of: userID))?.displayName
                    standing = SlashCommand.standing(nil)
                }
                commandNotice = CommandNotice(text: SlashCommand.whoIs(userID, name: name, standing: standing),
                                              isProblem: false, draft: "")
            }
            return
        case .setPowerLevel(let userID, let level):
            keepCommand()
            askOrSetPowerLevel(level, for: userID)
            return
        case .setDisplayName(let name):
            runCommand("Couldn’t change your display name.") { try await account?.setDisplayName(name) }
            return
        case .setRoomDisplayName(let name):
            let room = timeline.room
            runCommand("Couldn’t change your name in this room.") {
                // Back to your own name, as you're called everywhere else.
                try await room.setOwnMemberDisplayName(displayName: name ?? account?.displayName)
                commandNotice = CommandNotice(text: name.map { "You’re “\($0)” in this room." }
                                                ?? "You go by your own name in this room again.",
                                              isProblem: false, draft: "")
            }
            return
        case .setAvatar(let address):
            guard let account else { return }
            if let address {
                runCommand("Couldn’t change your picture.") { try await account.setPicture(address: address) }
            } else if let file = ImagePicker.choose(message: "Choose a picture for yourself.") {
                runCommand("Couldn’t change your picture.") { try await account.setPicture(await AvatarImage.load(contentsOf: file)) }
            }
            return
        case .setRoomAvatar(let address):
            let room = timeline.room
            if let address {
                runCommand("Couldn’t change the room’s picture.") {
                    let content = String(decoding: try JSONSerialization.data(withJSONObject: ["url": address]), as: UTF8.self)
                    _ = try await room.sendStateEventRaw(eventType: "m.room.avatar", stateKey: "", content: content)
                }
            } else if let file = ImagePicker.choose(message: "Choose a picture for this room.") {
                runCommand("Couldn’t change the room’s picture.") {
                    let image = try await AvatarImage.load(contentsOf: file)
                    try await room.uploadAvatar(mimeType: image.mimeType, data: image.data, mediaInfo: image.info)
                }
            }
            return
        case .setRoomMemberAvatar(let address):
            guard let account else { return }
            let room = timeline.room
            let file = address == nil ? ImagePicker.choose(message: "Choose a picture of you for this room.") : nil
            guard address != nil || file != nil else { return }
            runCommand("Couldn’t change your picture in this room.") {
                var url = address
                if let file {
                    let image = try await AvatarImage.load(contentsOf: file)
                    url = try await account.client.uploadMedia(mimeType: image.mimeType, data: image.data, progressWatcher: nil)
                }
                // Your membership as it is, with the picture: a room's own, as a room's name for
                // you is (/myroomnick).
                let member = try await room.member(userId: account.userID)
                var content: [String: Any] = ["membership": "join"]
                if let name = member.displayName { content["displayname"] = name }
                content["avatar_url"] = url
                let json = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
                _ = try await room.sendStateEventRaw(eventType: "m.room.member", stateKey: account.userID, content: json)
            }
            return
        case .toggleAway:
            guard let account else { return }
            clearDraftForCommand()
            guard OwnPresence.isSharing else {
                commandNotice = CommandNotice(text: "Sharing whether you’re online is off (Settings ▸ Privacy), so nobody sees you as away or active.",
                                              draft: "")
                return
            }
            account.isAway.toggle()
            commandNotice = CommandNotice(text: account.isAway
                                            ? "You’re away, until you /away again (or Account ▸ Set Yourself as Active)."
                                            : "You’re active again.",
                                          isProblem: false, draft: "")
            return
        case .setMuted(let muted):
            guard let account else { return }
            let roomID = timeline.roomID
            runCommand(muted ? "Couldn’t mute this room." : "Couldn’t unmute this room.") {
                let isMuted = account.notificationModes[roomID] == .mute
                if muted == isMuted {
                    throw SlashCommand.Problem(message: muted ? "This room is muted already." : "This room isn’t muted.")
                }
                try await account.setNotificationMode(muted ? .mute : nil, for: roomID)
                commandNotice = CommandNotice(text: muted ? "This room is muted: no alerts from it. /unmute to hear from it again."
                                                          : "This room isn’t muted any more.",
                                              isProblem: false, draft: "")
            }
            return
        case .listMembers:
            let room = timeline.room
            let ownUserID = timeline.ownUserID
            runCommand("Couldn’t list who’s in this room.") {
                let (names, invited) = await Task.detached(priority: .userInitiated) {
                    var names: [String] = []
                    var invited = 0
                    var isIn = false
                    if let iterator = try? await room.members() {
                        while let chunk = iterator.nextChunk(chunkSize: 500) {
                            for member in chunk {
                                if member.membership == .invite { invited += 1 }
                                guard member.membership == .join else { continue }
                                if member.userId == ownUserID {
                                    isIn = true
                                } else {
                                    names.append(ShownName.clean(member.displayName) ?? member.userId)
                                }
                            }
                        }
                    }
                    names.sort { $0.localizedStandardCompare($1) == .orderedAscending }
                    if isIn { names.insert("you", at: 0) }
                    return (names, invited)
                }.value
                commandNotice = CommandNotice(text: SlashCommand.whoIsHere(names, invited: invited), isProblem: false, draft: "")
            }
            return
        case .search(let words):
            guard let account else { return }
            clearDraftForCommand()
            account.showSearch(scope: .room)
            if !words.isEmpty { account.search.query = words }
            return
        case .jumpToDate(let day):
            let roomID = timeline.roomID
            runCommand("Couldn’t go to that day.") {
                guard let account else { return }
                guard let eventID = try await account.firstEvent(inRoom: roomID, from: day) else {
                    throw SlashCommand.Problem(message: DateJump.nothingSaid(since: day))
                }
                jump(to: eventID, proxy)
            }
            return
        case .fileAsDirect(let isDirect):
            let roomID = timeline.roomID
            let room = timeline.room
            runCommand(isDirect ? "Couldn’t make this a direct chat." : "Couldn’t make this a room.") {
                guard let account else { return }
                if !isDirect, account.allRooms.first(where: { $0.id == roomID })?.isDirect != true {
                    throw SlashCommand.Problem(message: "This isn’t a direct chat. /converttodm makes it one.")
                }
                let (people, isChanged) = try await account.fileAsDirectChat(roomID, isDirect)
                var names: [String] = []
                for userID in people {
                    let member = try? await room.member(userId: userID)
                    names.append(account.contactName(for: userID) ?? ShownName.clean(member?.displayName) ?? userID)
                }
                let together = ListFormatter.localizedString(byJoining: names)
                let text = switch (isDirect, people.count, isChanged) {
                case (true, 1, true): "This is now your direct chat with \(together)."
                case (true, 1, false): "This is your direct chat with \(together) already."
                case (true, _, true): "This is now a group chat with \(together)."
                case (true, _, false): "This is a group chat with \(together) already."
                default: "This is now a room, not a direct chat."
                }
                // m.direct is the account's own: nobody else's list changes.
                commandNotice = CommandNotice(text: isChanged ? text + " Only for you: the others in it keep it as they have it."
                                                              : text,
                                              isProblem: false, draft: "")
            }
            return
        case .message(let userID, let text):
            runCommand("Couldn’t open a chat with \(userID).") {
                guard let account else { return }
                if await account.userExists(userID) == false { throw AccountSession.AddressError.nobody(userID) }
                let roomID = try await account.directChat(with: userID)
                if let text {
                    let content = MentionComposer.content(for: text, mentions: mentions,
                                                          emoticons: account.emoticons(inRoom: roomID),
                                                          markdown: account.usesMarkdown)
                    try await account.send(content, toRoom: roomID)
                }
                account.wantsComposerFocus = roomID
                account.showRoom(roomID, atNewest: true)
            }
            return
        }
        // Sent, as a message is.
        let replyTo = replyTarget?.eventID
        draft = ""
        composedMentions = []
        replyTarget = nil
        scrollToBottom(proxy)
        Task { await timeline.send(content, replyTo: replyTo) }
        if timeline.focusedEvent != nil { room?.returnToLive() }
    }

    /// A command staying in the composer, to be put right or until it's confirmed: the cursor at
    /// its end. (Return leaves a field's text all selected, for the next key to replace.)
    private func keepCommand() {
        DispatchQueue.main.async {
            guard let editor = composerEditor else { return }
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
    }

    /// The command done with: out of the composer.
    private func clearDraftForCommand() {
        draft = ""
        composedMentions = []
    }

    /// Takes a command out of the composer and does it; if it goes wrong, puts it back (unless
    /// something else has been typed since) and says why.
    private func runCommand(_ failure: String, _ work: @escaping () async throws -> Void) {
        let typed = draft
        let mentions = composedMentions
        clearDraftForCommand()
        Task {
            do {
                try await work()
            } catch {
                if draft.isEmpty {
                    restoredDraft = typed
                    draft = typed
                    composedMentions = mentions
                }
                commandNotice = CommandNotice(text: failure.isEmpty ? error.actionMessage : "\(failure) \(error.actionMessage)",
                                              draft: draft)
            }
        }
    }

    /// /op and /deop: first asking about a change that can't be undone, as Room Info does:
    /// lowering this account's own level, or raising someone to the same level as it.
    private func askOrSetPowerLevel(_ wanted: Int64?, for userID: String) {
        let room = timeline.room
        let ownUserID = timeline.ownUserID
        Task {
            do {
                let levels = try await room.getPowerLevels()
                let level = wanted ?? levels.values().usersDefault
                let own: Int64 = switch try await room.member(userId: ownUserID).powerLevel {
                case .infinite: .max
                case .value(let value): value
                }
                if userID == ownUserID, level < own {
                    pendingCommand = .role(userID: userID, level: level, isOwnAccount: true)
                } else if userID != ownUserID, level == own {
                    pendingCommand = .role(userID: userID, level: level, isOwnAccount: false)
                } else {
                    setPowerLevel(level, for: userID)
                }
            } catch {
                commandNotice = CommandNotice(text: "Couldn’t change \(userID)’s power level. \(error.actionMessage)", draft: draft)
            }
        }
    }

    private func setPowerLevel(_ level: Int64, for userID: String) {
        let room = timeline.room
        runCommand("Couldn’t change \(userID)’s power level.") {
            try await room.updatePowerLevelsForUsers(updates: [UserPowerLevelUpdate(userId: userID, powerLevel: level)])
        }
    }

    private func confirm(_ pending: PendingCommand) {
        switch pending {
        case .leave:
            let roomID = timeline.roomID
            runCommand("Couldn’t leave the room.") { try await account?.leave(roomID: roomID) }
        case .role(let userID, let level, _):
            setPowerLevel(level, for: userID)
        case .ban(let userID, let reason, _):
            let room = timeline.room
            runCommand("Couldn’t ban \(userID).") { try await room.banUser(userId: userID, reason: reason) }
        }
    }

    /// Puts an emoji picked from the emoji button where the cursor is (or was, last time the
    /// field had the keyboard): itself, or a custom one's name in colons, after a space if it
    /// follows a letter or digit, where it wouldn't be read as one.
    private func insertEmoji(_ key: String) {
        let length = (draft as NSString).length
        var range = composerEditor.flatMap { $0.string == draft ? $0.selectedRange() : nil }
            ?? composerSelection ?? account?.composerSelections[draftKey] ?? NSRange(location: length, length: 0)
        if Range(range, in: draft) == nil { range = NSRange(location: length, length: 0) }
        var text = key
        if key.hasPrefix("mxc://") {
            guard let emoticon = timeline.emoticons().emoticon(forURL: key) else { return }
            text = emoticon.code
            if range.location > 0, let before = (draft as NSString).substring(with: NSRange(location: range.location - 1, length: 1)).first,
               before.isLetter || before.isNumber {
                text = " " + text
            }
        }
        replaceInDraft(range, with: text)
        focusComposer(at: NSRange(location: range.location + (text as NSString).length, length: 0))
    }

    /// Sends a sticker picked from the emoji button: as a reply, if one is being written.
    private func sendSticker(_ sticker: Emoticon, _ proxy: ScrollViewProxy) {
        let replyTo = replyTarget?.eventID
        replyTarget = nil
        scrollToBottom(proxy)
        Task { await timeline.sendSticker(sticker, replyTo: replyTo) }
        if timeline.focusedEvent != nil { room?.returnToLive() }
        focusComposer()
    }

    private func replaceInDraft(_ range: NSRange, with replacement: String) {
        if let editor = composerEditor, editor.string == draft {
            editor.insertText(replacement, replacementRange: range)
        } else if let range = Range(range, in: draft) {
            draft.replaceSubrange(range, with: replacement)
        }
    }
}

private struct RepliesDivider: View {
    let count: Int

    var body: some View { WithPerceptionTracking {
        HStack(alignment: .level, spacing: 8) {
            Text(count == 0 ? "No replies yet" : count == 1 ? "1 reply" : "\(count) replies")
                .font(.caption)
                .foregroundStyle(.secondary)
                .level(.caption1)
            VStack { Divider() }
        }
        .padding(.top, 10)
        .padding(.bottom, 4)
    } }
}

private struct TimelineRowView: View, Equatable {
    /// Drawn again only when what it shows has changed. The closures in `actions` are made anew
    /// each time the timeline is drawn (on every keystroke in the composer, for one) but always
    /// do the same, and closures can't be compared: counted, they would redraw every message on
    /// every keystroke. Settings and names reach the message directly, and still redraw it.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.row == rhs.row && lhs.isHighlighted == rhs.isHighlighted && lhs.editingItem == rhs.editingItem
            && lhs.searchingFor == rhs.searchingFor && lhs.receipts == rhs.receipts
            && lhs.timeline === rhs.timeline && lhs.media === rhs.media
            && (lhs.actions.openThread == nil) == (rhs.actions.openThread == nil)
    }

    let row: TimelineRow
    let timeline: RoomTimeline
    let media: MediaLoader
    let actions: MessageActions
    let isHighlighted: Bool
    /// The message being edited in the composer, if any.
    let editingItem: EventOrTransactionId?
    let searchingFor: String?
    let receipts: Namespace.ID

    var body: some View { WithPerceptionTracking {
        switch row.kind {
        case .message(let message):
            MessageView(rowID: row.id, message: message, timeline: timeline, media: media, actions: actions,
                        isHighlighted: isHighlighted, isBeingEdited: editingItem == message.itemID,
                        searchingFor: searchingFor, receipts: receipts)
        case .notice(let text):
            NoticeRow(text: text)
        case .dateDivider(let date):
            DayRow(date: date)
        case .readMarker(let day):
            HStack(alignment: .level, spacing: 10) {
                if let day {
                    VStack { Divider() }.frame(maxWidth: .infinity)
                    DayText(date: day)
                }
                // As wide as the line before the day, so that's in the middle as others are.
                HStack(alignment: .level, spacing: 8) {
                VStack { Divider() }
                Text("New")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                        .level(.caption1)
                }
                .frame(maxWidth: .infinity)
            }
            .padding(.vertical, 4)
        }
    } }
}

/// The day what's under it was said: no more to the eye than a message's time, as in a quiet room
/// there's one over every message. In the IRC layout it's on the thin line between two rows
/// (`IRCRule`).
private struct DayRow: View {
    let date: Date
    @Environment(\.messageLayout) private var layout

    var body: some View { WithPerceptionTracking {
        let isOnLine = layout == .irc
        HStack(alignment: .level, spacing: 10) {
            if isOnLine { IRCRule() }
            DayText(date: date)
            if isOnLine { IRCRule() }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, isOnLine ? 2 : 8)
        .padding(.bottom, 2)
    } }
}

/// A day's name, and all of it when pointed at.
private struct DayText: View {
    let date: Date

    var body: some View { WithPerceptionTracking {
        Text(DayLabel.short(date))
            .font(.caption)
            .foregroundStyle(.tertiary)
            .fixedSize()
            .level(.caption1)
            .help(DayLabel.full(date))
            .accessibilityLabel(DayLabel.full(date))
    } }
}

/// Something that happened in the room: centred, or, in the IRC layout, a line like any other,
/// where the messages are.
private struct NoticeRow: View {
    let text: String
    @Environment(\.messageLayout) private var layout
    @Environment(\.ircNameWidth) private var nameWidth

    var body: some View { WithPerceptionTracking {
        let isLine = layout == .irc
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: isLine ? .leading : .center)
            .padding(.leading, isLine ? IRCColumns.words(names: nameWidth) : 0)
            .padding(.trailing, isLine ? ReceiptView.gutter : 0)
            .padding(.vertical, isLine ? 3 : 6)
    } }
}

struct MessageView: View {
    /// The timeline row it is, which names it to the conversation's hover state.
    let rowID: String
    let message: MessageRow
    let timeline: RoomTimeline
    let media: MediaLoader
    let actions: MessageActions
    /// Lit up briefly after being jumped to from a reply.
    let isHighlighted: Bool
    /// Tinted while its text is in the composer being edited.
    let isBeingEdited: Bool
    let searchingFor: String?
    let receipts: Namespace.ID
    /// The part of the message this draws, where its picture is side by side with others
    /// (`PictureStripView`); nil for all of it, in a row of its own.
    var piece: StripPiece?
    /// Told when its picture turns out to be of another shape than its sender said.
    var pictureReshaped: () -> Void = {}

    /// How much of its row it has, in the IRC layout (`IRCLine`).
    enum Share {
        case whole
        /// All up to yours, beside it.
        case first
        /// Yours, beside another's.
        case answer
    }
    var share = Share.whole
    /// The read receipts of the row, where it's the last of several on it.
    var rowReceipts: RowReceipts?
    /// Whether it shows what it answers: not where that's right beside it.
    var showsReply = true

    /// Opens this message's thread, when it can have one from here.
    private var openThread: (() -> Void)? {
        guard let onOpenThread = actions.openThread, let eventID = message.eventID else { return nil }
        return { onOpenThread(eventID) }
    }

    /// A picture or file, which shows how its upload is going rather than fading while it goes.
    private var isImage: Bool {
        switch message.body {
        case .image, .file: return true
        default: return false
        }
    }

    /// Starts a reply to this message. Nil for one that hasn't been sent yet or was deleted.
    private var reply: (() -> Void)? {
        guard message.eventID != nil, message.body != .redacted else { return nil }
        return { actions.reply(message) }
    }
    /// Which message shows its actions: this one, while the pointer is on it or its action bar.
    @Environment(\.messageHover) private var hover
    @Environment(\.accountSession) private var account
    /// Whether its link gets a preview under it (`LinkPreviewCard`).
    @Environment(\.showsLinkPreviews) private var showsLinkPreviews
    @State private var showsPicker = false
    /// The emoji picker of the add-reaction chip after the reactions.
    @State private var showsReactionPicker = false
    /// True while the "More" menu is open, which keeps the actions up under it.
    @State private var isMenuOpen = false
    /// Its spoilers shown, sections opened or shut, code blocks shown in full: kept with the
    /// conversation (`MessageOpenings`), so they stay as they are when this view is made again.
    @Environment(\.messageOpenings) private var openings
    /// In the conversation's table, which draws the read receipts over its rows (`ReceiptPlacement`).
    @Environment(\.receiptPlacement) private var receiptPlacement
    private var opened: MessageOpenings.Row { openings.row(rowID) }
    /// Its spoilers clicked to show, by number.
    private var shownSpoilers: Set<Int> { opened.spoilers }
    /// The collapsible sections clicked open, or shut (CollapsibleSection).
    private var toggledSections: Set<Int> { opened.sections }
    /// The bubble layout's measurements, to put the hover actions beside the bubble.
    @State private var bubbleSizes = BubbleSizes()
    /// Beside other pictures: how far the row goes on from this one's start, for its hover actions.
    @State private var roomForActions = RoomForActions()
    private static let bubbleRowSpace = "bubbleRow"
    @Environment(\.messageLayout) private var layout
    @Environment(\.emojiSize) private var emojiSize
    @Environment(\.ircNameWidth) private var nameWidth
    @Environment(\.ircOwnNameWidth) private var ownNameWidth
    @Environment(\.timelineWidth) private var timelineWidth
    @Environment(\.bubblesOnContentBackground) private var onContentBackground
    @Environment(\.rowOffer) private var rowOffer
    /// All of it, for what's measured before it's laid out (macOS 12).
    @Environment(\.self) private var environment

    /// The conversation's width, but for a scroll bar that's always there.
    private var messagesWidth: CGFloat { TimelineView.messagesWidth(in: timelineWidth) }

    /// What is left for the message itself.
    private var contentWidth: CGFloat {
        layout == .irc ? side.widest(in: room) : room
    }

    /// The same for its words, which in the IRC layout stop shorter still if they're yours.
    private var textWidth: CGFloat {
        layout == .irc ? side.widestWords(in: room) : room
    }

    /// Where it is in the IRC layout.
    private var side: IRCSide { timeline.ircSide(of: message, names: nameWidth, ownNames: ownNameWidth) }

    /// From one side to the other, whoever's it is.
    private var room: CGFloat {
        MessageLayoutWidths.content(in: messagesWidth, layout: layout, names: side.names,
                                    showsSender: bubbleShowsSender, isOneToOne: timeline.isOneToOne)
    }

    /// The read receipts' room at the row's end.
    private var gutter: CGFloat { MessageLayoutWidths.gutter(layout, isOneToOne: timeline.isOneToOne) }

    /// Yours in the IRC layout, which end at the row's right (`IRCColumns`), in most rooms.
    private var isAtRight: Bool { layout == .irc && timeline.isAtRight(message) }

    /// The bubble layout: others' messages carry their avatar and name, in rooms of more than two.
    static func bubbleShowsSender(_ message: MessageRow, in timeline: RoomTimeline) -> Bool {
        !message.isOwn && !timeline.isOneToOne
    }

    private var bubbleShowsSender: Bool { Self.bubbleShowsSender(message, in: timeline) }

    /// What it goes by to the conversation's hover state: its row, or the words of one.
    private var hoverID: String {
        piece == .caption ? MessageHoverState.wordsID(of: rowID) : rowID
    }

    /// The action bar stays up while an emoji picker of this message's is open, even with the
    /// pointer elsewhere.
    private var showsActions: Bool {
        // Not under the image viewer: the pointer that opened it is still over this message,
        // and no "left" arrives once the viewer is in the way.
        (hover.row(hoverID).isActive || showsPicker || showsReactionPicker || isMenuOpen || isDevHovered)
            && message.sendState == nil
            && ImageViewerState.shared.item == nil
    }

    private var isDevHovered: Bool {
        guard let wanted = DevHooks.hoverText, case .text(let text) = message.body else { return false }
        return text == wanted.trimmingCharacters(in: ["!"])
    }

    /// The read receipts, or the ticks. In the conversation's table, laid out here but not drawn,
    /// the table drawing them in that place over its rows, where someone's avatar can glide from
    /// one message to the next (`ReceiptPlacement`). For Accessibility they're these, in their
    /// message, as in SwiftUI's scroll view: the table's layer is beside the rows.
    @ViewBuilder private func receiptMarks() -> some View {
        if let receiptPlacement {
            ReceiptView(message: message, media: media, space: receipts)
                // Not drawn, but there for Accessibility (which a view at no opacity isn't).
                .mask { Color.clear }
                .allowsHitTesting(false)
                // Where they went, as each layout works it out, for the table to draw them there;
                // only while the row is drawn in the layout these were laid out in. Switched from
                // Bubbles to Modern, say, the Bubbles ones can be worked out once more after the
                // Modern ones, and would put them back beside the bubble.
                .compatOnGeometryChange(for: CGRect.self, of: { [rowID, layout] proxy in
                    let frame = proxy.frame(in: .named(ConversationCell.space))
                    receiptPlacement.note(rowID, frame, of: rowID, in: layout)
                    return frame
                }) { _ in }
        } else {
            ReceiptView(message: message, media: media, space: receipts)
        }
    }

    var body: some View { WithPerceptionTracking {
        let _ = receiptPlacement?.layout = layout
        // A picture among others isn't the one with the row's: they're those of all (`PicturesRow`).
        let _ = share == .whole && piece == nil ? receiptPlacement?.message = rowID : nil
        // Not asked for while it's hidden.
        let link = shownPreviewLink
        Group {
            if let piece { inStrip(piece) } else { row }
        }
        .onAppear {
            if isDevHovered, DevHooks.hoverText?.hasSuffix("!") == true { showsPicker = true }
        }
        .onDisappear { hover.forget(hoverID) }
        .onHover { hover.pointer(isOver: $0, message: hoverID) }
        .modifier(MessageActionsMenus(sections: { menuSections(includingReplies: true) }))
        .animation(.easeOut(duration: 0.15), value: isBeingEdited)
        // Asks the server what its link leads to, once for each link while Huddle runs.
        .task(id: link) {
            guard let link, let account else { return }
            await account.linkPreviews.load(link, sentAt: message.date, from: account)
        }
    } }

    /// The message as a row of its own.
    private var row: some View {
        Group {
            switch layout {
            case .modern: modernRow
            case .bubbles: bubbleRow
            case .irc: ircRow
            }
        }
        .environment(\.messageContentWidth, contentWidth)
        .environment(\.messageIsHovered, hover.row(hoverID).isActive || isDevHovered)
        .environment(\.messageOpenRow, opened)
        // Gone to, a very long one is shown whole: what was looked for may be past its first lines.
        .onChanged(of: isHighlighted, initial: true) { if isHighlighted { opened.showsAllText = true } }
        .modifier(MessageRowSpace(layout: layout, startsRun: message.showsHeader, gutter: share == .first ? 0 : gutter))
        .modifier(arrival)
        // The whole row is the message, gaps and all. Set here, before the action bar goes on,
        // so the half of the bar that sits over the message above is this message's too: there
        // the pointer is still on this message, and the bar's buttons take clicks.
        .contentShape(Rectangle())
        .background {
            if isBeingEdited {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.1))
                    .padding(shadeInsets)
                    .padding(.top, layout == .modern && message.showsHeader ? 4 : 0)
                    .transition(.fade)
            }
            if isHighlighted {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.accentColor.opacity(0.2))
                    .padding(shadeInsets)
                    .padding(.top, layout == .modern && message.showsHeader ? 4 : 0)
                    .transition(.fade)
            }
            // Ties the floating actions to the message they act on. Not in the bubble layout,
            // where they sit beside the bubble itself.
            if showsActions, layout != .bubbles {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.045))
                    .padding(shadeInsets)
                    // The row's own padding is the breathing room around the text. A row that
                    // starts a group has extra space above its avatar, so trim that side.
                    .padding(.top, layout == .modern && message.showsHeader ? 4 : 0)
            }
        }
        .overlay(alignment: Alignment(horizontal: .trailing, vertical: layout == .irc ? .rowMiddle : .receiptLine)) {
            if layout != .bubbles {
                Group {
                    switch share {
                    case .whole: receiptMarks()
                    case .answer: rowReceipts
                    case .first: EmptyView()
                    }
                }
                .levelWithLastLine()
            }
        }
        .overlay(alignment: .topTrailing) {
            // Bubbles have theirs beside the bubble.
            if showsActions, layout != .bubbles, share != .first {
                actionBar
                    // Rides the top edge of the row, to the left of the receipts column so it
                    // covers neither this message's read receipts nor the previous one's.
                    .offset(x: -gutter - clearOfReactions, y: actionBarOffset)
            }
        }
        .overlay {
            // Before yours, or from the row's start on where it's wider than there's room for.
            if showsActions, share == .first {
                ActionsAbove(room: .infinity, foot: topPadding + 1) { actionBar.fixedSize() }
            }
        }
    }

    /// How far what's lit up behind the row reaches past it: up to where yours beside it would be,
    /// so that the two meet.
    private var shadeInsets: EdgeInsets {
        EdgeInsets(top: 0, leading: -8, bottom: 0, trailing: share == .first ? 8 - IRCLine.gap : -8)
    }

    /// How tall the hover bar is: its buttons and the padding around them.
    private static let actionBarHeight: CGFloat = 32

    /// The hover bar's foot sits just inside the row, above its first line (the name, where a
    /// run of one person's messages starts, or else the text): on the message before rather
    /// than over the one it's for, and still overlapping the row, so the pointer can go from
    /// one to the other.
    private var actionBarOffset: CGFloat { topPadding + 1 - Self.actionBarHeight }

    /// How much further left the hover bar is where reactions are at the rows' right end: it would
    /// be over those of the message above, and in the way of clicking them coming from below. By the
    /// widest there are, for it to be in the same place from one message to the next.
    private var clearOfReactions: CGFloat {
        guard layout == .irc, timeline.putsOwnAtLeft, timeline.widestReactions > 0 else { return 0 }
        let bar = CGFloat(barReactions.count) * 29 + 105
        return max(0, min(timeline.widestReactions + 6, contentWidth / 2, contentWidth - bar))
    }

    /// Space above the message.
    private var topPadding: CGFloat { MessageRowSpace.top(layout, startsRun: message.showsHeader) }

    // MARK: Menus

    /// Everything that can be done to this message, in groups: answering it, changing it,
    /// passing it on, and deleting it. The hover bar has its own buttons for answering, so its
    /// "More" menu leaves those out.
    private func menuSections(includingReplies: Bool, includingThread: Bool? = nil) -> [[MessageMenuItem]] {
        var respond: [MessageMenuItem] = []
        if includingReplies, let reply { respond.append(.init("Reply", action: reply)) }
        if includingThread ?? includingReplies, let openThread {
            respond.append(.init(message.thread == nil ? "Reply in Thread" : "Open Thread", action: openThread))
        }

        var change: [MessageMenuItem] = []
        if let kind = message.editKind {
            let title = kind != .caption ? "Edit" : message.editableText.isEmpty ? "Add Caption" : "Edit Caption"
            change.append(.init(title) { actions.edit(message) })
        }
        if timeline.permissions.canPin, !timeline.isPinnedList, let eventID = message.eventID,
           message.body != .redacted {
            change.append(.init(message.isPinned ? "Unpin" : "Pin") {
                Task { await timeline.setPinned(!message.isPinned, eventID: eventID) }
            })
        }
        if let eventID = message.eventID, message.sendState == nil, message.body != .redacted, !timeline.isPinnedList {
            change.append(.remindMe(due: timeline.reminders[eventID],
                                    remind: { actions.remind(message, $0) },
                                    custom: { actions.remindAtTime(message) }))
        }

        var share: [MessageMenuItem] = []
        if message.canForward { share.append(.init("Forward…") { actions.forward(message) }) }
        switch message.body {
        case .text(let text), .emote(let text):
            share.append(.init("Copy Text") { MessageClipboard.copy(text: text, html: message.html) })
        case .image(let image) where message.sendState == nil:
            share.append(.init("Open") { actions.openImage(message, image, nil) })
            share.append(.init("Copy Image") {
                Task {
                    if let data = try? await media.imageFile(source: image.media.source) { ImagePasteboard.copy(data) }
                }
            })
            share.append(.init("Save Image As…") { AttachmentSaver.save(image, media: media) })
        case .audio(let audio) where message.sendState == nil && audio.localURL == nil:
            share.append(.init("Save Audio As…") { AttachmentSaver.save(audio, media: media) })
        case .file(let file) where message.sendState == nil && file.media != nil:
            share.append(.init(file.openTitle) { Task { try? await media.open(file) } })
            if file.isVideo {
                share.append(.init("Copy Video") { Task { try? await media.copy(file) } })
            }
            share.append(.init(file.isVideo ? "Save Video As…" : "Save File As…") {
                AttachmentSaver.save(file, media: media)
            })
        default:
            break
        }

        // How it shows on this Mac: its picture, or its link's preview, hidden or shown again.
        var view: [MessageMenuItem] = []
        if let kind = HiddenMediaKind(message.body), message.eventID != nil, message.sendState == nil {
            let isHidden = isMediaHidden
            view.append(.init(kind.menuTitle(isHidden: isHidden)) { setMediaHidden(!isHidden) })
        }
        if previewedLink != nil, message.eventID != nil, message.sendState == nil {
            let isHidden = isPreviewHidden
            view.append(.init(isHidden ? "Show Link Preview" : "Hide Link Preview") { setPreviewHidden(!isHidden) })
        }

        var remove: [MessageMenuItem] = []
        if canDelete { remove.append(.init(message.isOwn ? "Delete…" : "Remove…") { actions.delete(message) }) }

        // Whoever sent it, rather than the message.
        var sender: [MessageMenuItem] = []
        if !message.isOwn, message.sendState == nil {
            sender.append(.init("Ignore \(message.senderName)…") { actions.ignore(message) })
        }

        return [respond, change, share, view, remove, sender].filter { !$0.isEmpty }
    }

    /// Whether this message's picture is hidden on this Mac (HiddenMedia.swift). Read only for a
    /// message that shows one, so hiding a picture redraws only messages with pictures.
    var isMediaHidden: Bool {
        guard let eventID = message.eventID, message.sendState == nil,
              HiddenMediaKind(message.body) != nil else { return false }
        return timeline.hiddenMedia.contains(eventID)
    }

    /// Hides this message's picture on this Mac, or shows it again.
    func setMediaHidden(_ isHidden: Bool) {
        guard let eventID = message.eventID else { return }
        timeline.setMediaHidden(isHidden, eventID)
    }

    /// When this account is to be reminded of the message, if it is, and whether that's now.
    private var reminderDue: Date? { message.eventID.flatMap { timeline.reminders[$0] } }
    private var reminderIsDue: Bool { message.eventID.map { timeline.dueReminders.contains($0) } ?? false }

    /// Whether it's marked as pinned, or as having a reminder.
    private var hasMarks: Bool { MessageMarks.shows(isPinned: message.isPinned, reminder: reminderDue) }

    /// Your own messages, if the room lets you; anyone's, if you are a moderator here.
    private var canDelete: Bool {
        guard message.body != .redacted, !timeline.isPinnedList else { return false }
        if message.sendState != nil { return message.isOwn }
        guard message.eventID != nil else { return false }
        return message.isOwn ? timeline.permissions.canDeleteOwn : timeline.permissions.canDeleteOthers
    }

    private var modernRow: some View {
        ModernRow(message: message, timeline: timeline, media: media,
                  marks: hasMarks ? MessageMarks(isPinned: message.isPinned, reminder: reminderDue, reminderIsDue: reminderIsDue) : nil) {
            content
        }
    }

    private var ircRow: some View {
        IRCRow(message: message, date: message.date, timeline: timeline, media: media) {
            BesideWords(rules: BesideWordsLayout(isWords: isWords, chipsAtEnd: timeline.putsOwnAtLeft, endsAtRight: isAtRight,
                                                 isShared: share != .whole, widestWords: widestWords,
                                                 widest: share == .whole ? contentWidth : .infinity),
                        width: rowRoom, showing: shown,
                        tallest: isOpenedLongText ? LongText.shortHeight : BesideWordsLayout.tallest,
                        extra: message.reactions.isEmpty ? 0 : AddReactionChip.smallWidth + ChipRows.spacing,
                        words: bodyView,
                        chips: hasMarks || !message.reactions.isEmpty || threadToOpen != nil ? chips : nil,
                        quote: showsReply && message.replyTo != nil ? replyAside : nil)
            linkPreview(maxWidth: contentWidth)
            problems
        }
    }

    /// The room there is for it on its row, from its name to the other end (`BesideWords.width`).
    private var rowRoom: CGFloat? {
        switch rowOffer {
        case .whole: room
        case .ideal: nil
        case .least: 0
        case .part(let width): max(0, width - IRCColumns.words(names: side.names) - (share == .first ? 0 : gutter))
        }
    }

    /// What decides how wide it is and what's beside it, for the rows measured before they're laid
    /// out (`MeasureCache`).
    private var shown: AnyHashable {
        [AnyHashable(Shown(message)), AnyHashable(shownSpoilers), AnyHashable(toggledSections), AnyHashable(opened.showsAllText),
         AnyHashable(opened.codeBlocks), AnyHashable(isMediaHidden), AnyHashable(emojiSize), AnyHashable(textWidth),
         AnyHashable(searchingFor), AnyHashable(hasMarks), AnyHashable(isAtRight), AnyHashable(timeline.nameVersion),
         AnyHashable(message.replyTo.map { timeline.hiddenMedia.contains($0.eventID) } ?? false)]
    }

    /// Yours keep to the right however long they are, tables and blocks of code less so. Two on one
    /// row fit on one line (`IRCLineFit`), and take it.
    private var widestWords: CGFloat {
        guard share == .whole else { return .infinity }
        switch message.body {
        case .text(let text):
            let segments = rendered(text).segments
            if segments.count == 1, case .text = segments[0] { return textWidth }
            return contentWidth
        case .emote: return textWidth
        default: return contentWidth
        }
    }

    /// How wide its words are beside its reactions, near enough, for cutting it short: about 47
    /// points for each.
    private var textWidthBesideChips: CGFloat {
        guard layout == .irc, !message.reactions.isEmpty || threadToOpen != nil else { return textWidth }
        let chips = CGFloat(message.reactions.count) * 47 + (threadToOpen == nil ? 0 : 60) + AddReactionChip.smallWidth + BesideWordsLayout.gap
        let left = contentWidth - chips
        return left >= max(BesideWordsLayout.leastWords, contentWidth / 2) ? min(left, textWidth) : textWidth
    }

    /// Whether it's one that's cut short otherwise.
    private var isOpenedLongText: Bool {
        guard opened.showsAllText, case .text(let text) = message.body, !isLargeEmoji else { return false }
        return LongText.short(rendered(text), width: textWidth) != nil
    }

    /// Whether it's words, which have what's beside them on their line, rather than a picture, a file or a player.
    private var isWords: Bool {
        switch message.body {
        case .image, .file, .audio, .attachment: false
        default: true
        }
    }

    /// The IRC layout: what goes beside a message's words. Whether it's pinned or has a reminder,
    /// its reactions, and its thread.
    private var chips: some View {
        let size: ChipSize = timeline.putsOwnAtLeft ? .quiet : .small
        var chips: [ChipRows.Chip] = []
        if hasMarks {
            chips.append(.init("marks", width: "marks \(message.isPinned) \(reminderDue != nil)") {
                MessageMarks(isPinned: message.isPinned, reminder: reminderDue, reminderIsDue: reminderIsDue, isCompact: true)
                    .frame(height: ChipRows.rowHeight)
                    .padding(.trailing, 2)
            })
        }
        let thread = threadToOpen.map { thread, open in
            ChipRows.Chip("thread", width: "thread \(thread.replyCount) \(thread.hasNewReplies)") { ThreadLink(thread: thread, action: open) }
        }
        // At the rows' end, the reactions line up from one row to the next, a thread before them.
        if timeline.putsOwnAtLeft, let thread { chips.append(thread) }
        chips += message.reactions.map { chip($0, size: size) }
        if !timeline.putsOwnAtLeft, let thread { chips.append(thread) }
        // The chip that adds a reaction, after those there are; its room is kept for it.
        if !message.reactions.isEmpty {
            chips.append(.init("add", width: "add", isExtra: true) {
                if showsActions { addReactionChip(size: size) } else { Color.clear.frame(width: AddReactionChip.smallWidth, height: 1) }
            })
        }
        return ChipRows(endsAtRight: isAtRight || timeline.putsOwnAtLeft, chips)
        .compatOnGeometryChange(for: CGFloat.self, of: \.size.width) { [timeline, extra = message.reactions.isEmpty ? 0 : AddReactionChip.smallWidth] width in
            timeline.widestReactions = max(timeline.widestReactions, width - extra)
        }
    }

    /// Its thread, where that can be opened from here.
    private var threadToOpen: (ThreadInfo, () -> Void)? {
        guard let thread = message.thread, let openThread else { return nil }
        return (thread, openThread)
    }

    /// The IRC layout: what it answers, after its words and its reactions.
    @ViewBuilder private var replyAside: some View {
        if let reply = message.replyTo {
            ReplyAside(reply: reply, media: media, isPictureHidden: timeline.hiddenMedia.contains(reply.eventID),
                       isSearching: searchingFor == reply.eventID) {
                actions.showOriginal(reply)
            }
        }
    }

    /// The message itself with what hangs under it, in the modern layout.
    @ViewBuilder private var content: some View {
        // A message that starts a group says so beside its time.
        if hasMarks, !message.showsHeader {
            MessageMarks(isPinned: message.isPinned, reminder: reminderDue, reminderIsDue: reminderIsDue)
        }
        replyQuote
        bodyView
            .alignmentGuide(.receiptLine, computeValue: receiptLine)
        linkPreview(maxWidth: contentWidth)
            .alignmentGuide(.receiptLine) { $0[.bottom] - 8 }
        underneath
    }

    /// Where its read receipts are centred, in the modern layout, with nothing under it: on the last
    /// line of its words, a few large emoji, or at the foot of a picture, a file or a player.
    private func receiptLine(_ laid: ViewDimensions) -> CGFloat {
        let caption: String?? = switch message.body {
        case .image(let image): .some(image.caption)
        case .file(let file): .some(file.caption)
        case .audio(let audio): .some(audio.caption)
        case .attachment: .some(nil)
        default: nil
        }
        if case .some(nil) = caption { return laid[.bottom] - ReceiptView.face / 2 }
        return isLargeEmoji || isLargeCustomEmoji ? laid[VerticalAlignment.center] : laid[.lastTextBaseline] - Capitals.half
    }

    /// The link a preview is shown for: the message's first to a web page, as Slack has it. Not
    /// for a message of large emoji, nor where the conversation doesn't preview links.
    private var previewedLink: URL? {
        guard showsLinkPreviews, !isLargeEmoji else { return nil }
        switch message.body {
        case .text(let text), .emote(let text):
            return rendered(text).previewableLink
        default:
            return nil
        }
    }

    /// What the message's link leads to, once the server has said; unless it's hidden here.
    @ViewBuilder private func linkPreview(maxWidth: CGFloat) -> some View {
        if let link = shownPreviewLink, let preview = account?.linkPreviews.preview(of: link) {
            LinkPreviewCard(preview: preview, rowID: rowID, media: media,
                            maxWidth: maxWidth.isFinite ? maxWidth : LinkPreviewCard.widest,
                            hide: message.eventID != nil && message.sendState == nil ? { setPreviewHidden(true) } : nil,
                            owner: timeline)
        }
    }

    /// The link whose preview shows: none where it's hidden on this Mac.
    private var shownPreviewLink: URL? {
        guard let link = previewedLink else { return nil }
        guard let eventID = message.eventID, message.sendState == nil else { return link }
        return timeline.hiddenPreviews.contains(eventID) ? nil : link
    }

    /// Whether this message has a link preview, hidden on this Mac.
    private var isPreviewHidden: Bool {
        guard let eventID = message.eventID, message.sendState == nil, previewedLink != nil else { return false }
        return timeline.hiddenPreviews.contains(eventID)
    }

    /// Hides this message's link preview on this Mac, or shows it again.
    private func setPreviewHidden(_ isHidden: Bool) {
        guard let eventID = message.eventID else { return }
        timeline.setPreviewHidden(isHidden, eventID)
    }

    @ViewBuilder private var replyQuote: some View {
        if let reply = message.replyTo {
            ReplyQuoteView(reply: reply, isSearching: searchingFor == reply.eventID) {
                actions.showOriginal(reply)
            }
        }
    }

    /// What hangs under a message: a doubt about its sender, reactions, its thread, and why it
    /// wasn't sent.
    @ViewBuilder private var underneath: some View {
        shieldNote.levelWithLastLine()
        if !message.reactions.isEmpty {
            // Another reaction, from right where the others are, as Slack has it: shown while
            // the message is hovered, so quiet messages stay uncluttered. On the open side of
            // the reactions, so they stay put as it comes and goes: after them, except under a
            // bubble of yours, whose reactions line up on the right.
            let addsFirst = layout == .bubbles && message.isOwn
            HStack(spacing: 4) {
                if addsFirst, showsActions { addReactionChip() }
                ForEach(message.reactions) { reaction in WithPerceptionTracking { reactionChip(reaction) } }
                if !addsFirst, showsActions { addReactionChip() }
            }
            .levelWithLastLine()
        }
        if let thread = message.thread, let openThread {
            ThreadChip(thread: thread, media: media, action: openThread).levelWithLastLine()
        }
        failureNote.levelWithLastLine()
    }

    /// A doubt about its sender, and why it wasn't sent.
    @ViewBuilder private var problems: some View {
        shieldNote
        failureNote
    }

    @ViewBuilder private var shieldNote: some View {
        if let shield = message.shield { ShieldNote(shield: shield) }
    }

    @ViewBuilder private var failureNote: some View {
        if message.sendState == .failed {
            HStack(spacing: 8) {
                Label(message.sendFailure.map { "Not sent: \($0)" } ?? "Not sent", systemImage: "exclamationmark.circle.fill")
                    .foregroundStyle(.red)
                Button("Try Again") { Task { await timeline.retry(message.itemID) } }
                    .buttonStyle(.link)
                Button("Delete") { Task { await timeline.discard(message.itemID) } }
                    .buttonStyle(.link)
            }
            .font(.caption)
        }
    }

    /// The same among others in rows (`ChipRows`).
    private func chip(_ reaction: MessageRow.ReactionChip, size: ChipSize) -> ChipRows.Chip {
        let isCustom = reaction.key.hasPrefix("mxc://")
        return .init(reaction.id, width: "\(isCustom ? "custom" : reaction.key) \(reaction.count) \(reaction.isOwn) \(size)") {
            reactionChip(reaction, size: size)
        }
    }

    private func reactionChip(_ reaction: MessageRow.ReactionChip, size: ChipSize = .regular) -> some View {
        ReactionChipView(reaction: reaction, names: reactorNames(reaction),
                         emoticon: reaction.key.hasPrefix("mxc://")
                            ? timeline.emoticons().emoticon(forURL: reaction.key) : nil, size: size) {
            Task { await timeline.toggleReaction(reaction.key, on: message.itemID) }
        }
    }

    /// The reactions you've made to this message.
    private var ownReactions: [String] { message.reactions.filter(\.isOwn).map(\.key) }

    private func addReactionChip(size: ChipSize = .regular) -> some View {
        AddReactionChip(size: size) { showsReactionPicker = true }
            .popover(isPresented: $showsReactionPicker, arrowEdge: .bottom) { WithPerceptionTracking {
                // The same picker as the hover actions' add-reaction button.
                QuickReactionPicker(reacted: ownReactions, custom: timeline.emoticons(), media: media) { emoji in
                    showsReactionPicker = false
                    Task { await timeline.toggleReaction(emoji, on: message.itemID) }
                }
                .onAppear { timeline.refreshEmoticons() }
            } }
    }

    // MARK: Side by side

    /// A part of the message, its picture being side by side with others (`PictureStripView`): lit
    /// up, and with its hover actions, on its own.
    private func inStrip(_ piece: StripPiece) -> some View {
        stripContent(piece)
            .environment(\.messageContentWidth, contentWidth)
            .environment(\.messageIsHovered, hover.row(hoverID).isActive || isDevHovered)
            .environment(\.messageOpenRow, opened)
            .modifier(arrival)
    }

    /// If it's being sent from here.
    private var arrival: SentArrival {
        SentArrival(rowID: rowID, message: message, timeline: timeline, layout: layout,
                    isSending: message.sendState != nil && message.sendState != .failed && !isImage)
    }

    @ViewBuilder private func stripContent(_ piece: StripPiece) -> some View {
        switch piece {
        case .quote(isBeside: true):
            replyAside
        case .quote(isBeside: false):
            besideStrip {
                if layout == .irc { replyAside } else { replyQuote.padding(layout == .bubbles ? bubbleSide : [], Bubble.tailWidth) }
            }
        case .caption:
            if case .image(let image) = message.body, let caption = image.caption {
                besideStrip {
                    if layout == .bubbles {
                        opensLinks(bubbled { captionText(caption).lastLineOfText() })
                    } else {
                        opensLinks(captionText(caption)).lastLineOfText()
                    }
                }
            }
        case .picture(let size, let hasActions):
            if case .image(let image) = message.body {
                let isLit = isHighlighted || isBeingEdited
                picture(image, frame: size)
                    .overlay(alignment: .bottomLeading) { reactionsOnPicture(of: size) }
                    .overlay(alignment: .topLeading) {
                        if hasMarks {
                            MessageMarks(isPinned: message.isPinned, reminder: reminderDue, reminderIsDue: reminderIsDue, isCompact: true)
                                .modifier(OnPicture())
                                .padding(5)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if let thread = message.thread, let openThread { threadOnPicture(thread, open: openThread).padding(5) }
                    }
                    .overlay {
                        if isLit || showsActions {
                            RoundedRectangle(cornerRadius: min(10, min(size.width, size.height) * 0.18), style: .continuous)
                                .strokeBorder(Color.accentColor.opacity(isLit ? 1 : 0.7), lineWidth: isLit ? 3 : 1.5)
                                .allowsHitTesting(false)
                                .transition(.fade)
                        }
                    }
                    .contentShape(Rectangle())
                    // After the picture's shape for clicks, which would leave them out, above it.
                    .overlay { if hasActions { actionsAbove } }
                    .modifier(RoomFromHere(room: roomForActions, end: rowEnd))
            }
        }
    }

    /// What's above a strip of pictures or under it, of its first one's message, lit up behind the
    /// words alone, with the hover actions.
    @ViewBuilder private func besideStrip(@ViewBuilder content: () -> some View) -> some View {
        if layout == .bubbles {
            content()
                .contentShape(Rectangle())
                // Over the bubble, not its tail.
                .overlay { actionsAbove.padding(bubbleSide, Bubble.tailWidth) }
                .modifier(RoomFromHere(room: roomForActions, end: rowEnd))
        } else {
            let inset: CGFloat = 6
            content()
                .padding(.horizontal, inset)
                .padding(.vertical, 1.5)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
                    if isBeingEdited { shape.fill(Color.accentColor.opacity(0.1)).transition(.fade) }
                    if isHighlighted { shape.fill(Color.accentColor.opacity(0.2)).transition(.fade) }
                    if showsActions { shape.fill(Color.primary.opacity(0.06)) }
                }
                .overlay { actionsAbove }
                .modifier(RoomFromHere(room: roomForActions, end: rowEnd))
                .frame(maxWidth: .infinity, alignment: isAtRight ? .trailing : .leading)
                // The rest of the row is the message's, to click as to point at. Behind the words,
                // as a shape for clicks of its own would leave out the actions above them.
                .background { Color.clear.contentShape(Rectangle()) }
                // Its highlight reaches past the words, which are in line with the pictures.
                .padding(isAtRight ? .trailing : .leading, -inset)
        }
    }

    /// Where the row ends that this is a part of: its hover actions stay within it.
    private var rowEnd: CGFloat {
        (timelineWidth > 0 ? messagesWidth : 700) - ConversationTableController.margin - gutter
    }

    @ViewBuilder private var actionsAbove: some View {
        if showsActions, roomForActions.width > 0 {
            ActionsAbove(room: roomForActions.width) {
                if layout == .bubbles {
                    roundActions.modifier(HoverBarPlace(hover: hover, rowID: hoverID)).fixedSize()
                } else {
                    actionBar.fixedSize()
                }
            }
        }
    }

    /// On a picture's lower left corner, in as many rows as they need, up to half its height;
    /// past that, how many others there are.
    @ViewBuilder private func reactionsOnPicture(of size: CGSize) -> some View {
        let reactions = message.reactions
        if !reactions.isEmpty {
            let rows = max(1, ((size.height / 2 + ChipRows.spacing) / (ChipRows.rowHeight + ChipRows.spacing)).rounded(.down))
            let width = max(20, size.width - 10)
            let height = rows * ChipRows.rowHeight + (rows - 1) * ChipRows.spacing
            Group {
                if #available(macOS 13.0, *), !MeasuredLayout.isNeeded {
                    ViewThatFits(in: .vertical) {
                        reactionRows(reactions.count)
                        ForEach((1..<max(2, reactions.count)).reversed(), id: \.self) { reactionRows($0) }
                    }
                } else {
                    let shown = (1...reactions.count).last { reactionRows($0).size(in: width, environment).height <= height }
                    reactionRows(shown ?? 1).environment(\.offeredWidth, width)
                }
            }
            .frame(width: width, height: height, alignment: .bottomLeading)
            .padding(5)
        }
    }

    /// This many of its reactions, and how many others there are.
    private func reactionRows(_ count: Int) -> ChipRows {
        var chips = message.reactions.prefix(count).map { chip($0, size: .onPicture) }
        let others = message.reactions.count - chips.count
        if others > 0 {
            chips.append(.init("others", width: "others \(others)") {
                Text("+\(others)")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .modifier(OnPicture())
            })
        }
        if showsActions {
            chips.append(.init("add", width: "add", isExtra: true) { addReactionChip(size: .onPicture) })
        }
        return ChipRows(chips)
    }

    private func threadOnPicture(_ thread: ThreadInfo, open: @escaping () -> Void) -> some View {
        Button(action: open) {
            HStack(spacing: 3) {
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 10, weight: .medium))
                Text("\(thread.replyCount)")
                    .font(.system(size: 11.5, weight: .medium))
                    .monospacedDigit()
            }
            .foregroundStyle(thread.hasNewReplies ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            .modifier(OnPicture())
        }
        .buttonStyle(.plain)
        .help(thread.replyCount == 1 ? "Open thread, 1 reply" : "Open thread, \(thread.replyCount) replies")
        .accessibilityLabel(thread.replyCount == 1 ? "Open thread, 1 reply" : "Open thread, \(thread.replyCount) replies")
    }

    // MARK: Bubbles

    private var bubbleRow: some View {
        BubbleRow(first: message, last: message, showsSender: bubbleShowsSender, timeline: timeline, media: media) {
                VStack(alignment: message.isOwn ? .trailing : .leading, spacing: 3) {
                    if hasMarks {
                        MessageMarks(isPinned: message.isPinned, reminder: reminderDue, reminderIsDue: reminderIsDue)
                            .padding(bubbleSide, Bubble.tailWidth + Bubble.textInset.leading)
                    }
                    bubbleBody
                        .alignmentGuide(.bubbleFoot) { $0[.bottom] }
                        .compatOnGeometryChange(for: CGRect.self, of: { $0.frame(in: .named(Self.bubbleRowSpace)) }) { bubbleSizes.frame = $0 }
                        // Read receipts and ticks beside the last bubble, on its open side, level
                        // with its last line (a picture's caption's, not the picture's edge):
                        // taking no room, they move from message to message without
                        // shifting anything.
                        .overlay(alignment: Alignment(horizontal: message.isOwn ? .lastBubbleLeading : .lastBubbleTrailing,
                                                      vertical: .receiptLine)) {
                            receiptMarks().modifier(BesideBubble { bubbleSizes.receiptsWidth = $0 })
                        }
                        .overlay(alignment: message.isOwn ? .leading : .trailing) {
                            if showsActions { bubbleActions }
                        }
                    linkPreview(maxWidth: contentWidth + Bubble.textInset.leading + Bubble.textInset.trailing)
                        .padding(bubbleSide, Bubble.tailWidth)
                    underneath
                        .padding(bubbleSide, Bubble.tailWidth)
                }
                .widthCap(widestBubble)
        }
        .coordinateSpace(name: Self.bubbleRowSpace)
        .compatOnGeometryChange(for: CGFloat.self, of: \.size.width) { bubbleSizes.rowWidth = $0 }
    }

    /// The widest a bubble gets, with its tail.
    private var widestBubble: CGFloat {
        MessageLayoutWidths.bubble(in: messagesWidth, showsSender: bubbleShowsSender)
    }

    /// The hover actions of the bubble layout: react, reply and more, small and round, beside
    /// the bubble on its open side and centred on it, past its read receipts. Where a wide
    /// bubble leaves no room for them there, they move in as far as they must and sit on its
    /// top edge, over the space above the text.
    private var bubbleActions: some View {
        let gap: CGFloat = 8
        // From the bubble's open edge outwards: the receipts, then the actions.
        let beyondReceipts = bubbleSizes.receiptsWidth > 0 ? gap + bubbleSizes.receiptsWidth : 0
        let room = message.isOwn ? bubbleSizes.frame.minX : bubbleSizes.rowWidth - bubbleSizes.frame.maxX
        let fits = room >= beyondReceipts + gap + bubbleSizes.actionsWidth
        let outwards = fits ? beyondReceipts + gap + bubbleSizes.actionsWidth : room
        return roundActions
            .compatOnGeometryChange(for: CGFloat.self, of: \.size.width) { bubbleSizes.actionsWidth = $0 }
            .offset(x: message.isOwn ? -outwards : outwards,
                    y: fits ? 0 : -(bubbleSizes.frame.height / 2 + 13 - Bubble.textInset.top + 1))
            // Nothing until the row has been measured, rather than a moment on top of the bubble.
            .opacity(bubbleSizes.rowWidth > 0 ? 1 : 0)
            .modifier(HoverBarPlace(hover: hover, rowID: hoverID))
    }

    /// React, reply and more: the first nearest the bubble.
    private var roundActions: some View {
        HStack(spacing: 4) {
            if message.isOwn {
                moreButton
                replyButton
                reactButton
            } else {
                reactButton
                replyButton
                moreButton
            }
        }
    }

    private var reactButton: some View {
        RoundActionButton(help: "Add Reaction") { showsPicker = true } label: { AddReactionIcon() }
            .popover(isPresented: $showsPicker, arrowEdge: .bottom) { WithPerceptionTracking {
                QuickReactionPicker(reacted: ownReactions, custom: timeline.emoticons(), media: media) { emoji in
                    showsPicker = false
                    Task { await timeline.toggleReaction(emoji, on: message.itemID) }
                }
                .onAppear { timeline.refreshEmoticons() }
            } }
    }

    @ViewBuilder private var replyButton: some View {
        if let reply {
            RoundActionButton(help: "Reply", action: reply) { Image(systemName: "arrowshape.turn.up.left") }
        }
    }

    @ViewBuilder private var moreButton: some View {
        // Reply has its own button; the thread is in here.
        if !menuSections(includingReplies: false, includingThread: true).isEmpty {
            MoreActionsButton(sections: { menuSections(includingReplies: false, includingThread: true) },
                              isOpen: $isMenuOpen, isRound: true)
        }
    }

    /// The sender's side, where the tail goes.
    private var bubbleSide: Edge.Set { message.isOwn ? .trailing : .leading }

    /// The message in its bubble. Pictures, files, voice messages and big emoji stand on their
    /// own, a caption in a bubble under them.
    @ViewBuilder private var bubbleBody: some View {
        let side: HorizontalAlignment = message.isOwn ? .trailing : .leading
        switch message.body {
        case .text where isLargeEmoji:
            VStack(alignment: side, spacing: 3) {
                replyQuote
                bodyView.levelWithLastLine()
            }
            .padding(bubbleSide, Bubble.tailWidth)
            .help(message.date.formatted(date: .abbreviated, time: .shortened))
        case .image(let image):
            VStack(alignment: side, spacing: 3) {
                replyQuote.padding(bubbleSide, Bubble.tailWidth)
                picture(image)
                    .padding(bubbleSide, Bubble.tailWidth)
                    .help(message.date.formatted(date: .abbreviated, time: .shortened))
                if let caption = image.caption { bubbled { captionText(caption).lastLineOfText() } }
            }
        case .file(let file):
            VStack(alignment: side, spacing: 3) {
                replyQuote.padding(bubbleSide, Bubble.tailWidth)
                attachedFile(file)
                    .padding(bubbleSide, Bubble.tailWidth)
                    .help(message.date.formatted(date: .abbreviated, time: .shortened))
                if let caption = file.caption { bubbled { captionText(caption).lastLineOfText() } }
            }
        case .audio(let audio):
            VStack(alignment: side, spacing: 3) {
                replyQuote.padding(bubbleSide, Bubble.tailWidth)
                bubbled {
                    AudioMessageView(id: message.eventID ?? audio.media.url, audio: audio,
                                     media: media, owner: timeline)
                    if let caption = audio.caption {
                        (Text(caption.linkified) + editedLabel).textSelection(.enabled).lastLineOfText()
                    }
                }
            }
        case .attachment:
            // Already a box of its own.
            VStack(alignment: side, spacing: 3) {
                replyQuote
                bodyView
            }
            .padding(bubbleSide, Bubble.tailWidth)
        default:
            bubbled {
                replyQuote
                if isLargeCustomEmoji { bodyView.levelWithLastLine() } else { bodyView.lastLineOfText() }
            }
        }
    }

    /// Text in a bubble of the sender's colour, its tail on the last of a run.
    private func bubbled<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) { content() }
            .padding(Bubble.textInset)
            .padding(bubbleSide, Bubble.tailWidth)
            .background {
                BubbleShape(isOwn: message.isOwn, joinsAbove: !message.showsHeader, joinsBelow: !message.endsRun)
                    .fill(message.isOwn ? Bubble.own : onContentBackground ? Bubble.othersOnContent : Bubble.others)
            }
            .receiptsBeside()
            .help(message.date.formatted(date: .abbreviated, time: .shortened))
    }

    /// The narrowest timeline whose bar has room for six quick reactions: the bar sits left of the
    /// receipts, and six (about 300 points with the rest of the bar) in less would cover the
    /// start of the message, its sender's name and time.
    private static let sixOnBarWidth: CGFloat = 540

    /// The quick reactions on the bar: as many as Settings says, but three where six won't fit
    /// (a thread beside the conversation, say).
    private var barReactions: [String] {
        let reactions = QuickReactions.shared.onBar
        guard reactions.count > 3, timelineWidth > 0, timelineWidth < Self.sixOnBarWidth else { return reactions }
        return Array(reactions.prefix(3))
    }

    private var actionBar: some View {
        HStack(spacing: 1) {
            ForEach(barReactions, id: \.self) { emoji in WithPerceptionTracking {
                ActionButton(help: "React with \(emoji)") {
                    Task { await timeline.toggleReaction(emoji, on: message.itemID) }
                } label: {
                    Text(emoji).font(.system(size: 15))
                }
                // In place of the message's own menu, as a toolbar's buttons offer to customize it.
                .contextMenu { WithPerceptionTracking { CustomizeQuickReactionsButton() } }
            } }
            ActionButton(help: "Add Reaction") {
                showsPicker = true
            } label: {
                AddReactionIcon()
            }
            .popover(isPresented: $showsPicker, arrowEdge: .bottom) { WithPerceptionTracking {
                // All six on top, any not on the bar among them.
                QuickReactionPicker(reacted: ownReactions, custom: timeline.emoticons(), media: media) { emoji in
                    showsPicker = false
                    Task { await timeline.toggleReaction(emoji, on: message.itemID) }
                }
                .onAppear { timeline.refreshEmoticons() }
            } }
            Divider().frame(height: 16).padding(.horizontal, 3)
            if let reply {
                ActionButton(help: "Reply", action: reply) {
                    Image(systemName: "arrowshape.turn.up.left")
                }
            }
            if let openThread {
                ActionButton(help: "Reply in Thread", action: openThread) {
                    Image(systemName: Symbols.threads)
                }
            }
            if !menuSections(includingReplies: false).isEmpty {
                MoreActionsButton(sections: { menuSections(includingReplies: false) }, isOpen: $isMenuOpen)
            }
        }
        .padding(3)
        .background(.background, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
        // On the bar, the pointer stays with this message, even over the message above.
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .modifier(HoverBarPlace(hover: hover, rowID: hoverID))
    }

    /// The people behind a reaction, by name, with "You" for this account and first.
    private func reactorNames(_ reaction: MessageRow.ReactionChip) -> [String] {
        let others = reaction.senders.filter { $0 != timeline.ownUserID }
            .map { timeline.knownName(for: $0) ?? $0.matrixLocalpart }
        return reaction.isOwn ? ["You"] + others : others
    }

    /// The message with its formatting, links, mention pills, segments, and custom-emoji sources.
    private func rendered(_ text: String) -> RenderedMessage {
        message.rendered(text, in: timeline, shownSpoilers: shownSpoilers, toggledSections: toggledSections)
    }

    /// Whether this is a message of nothing but a few emoji, drawn large.
    private var isLargeEmoji: Bool {
        guard emojiSize.pointSize != nil, case .text(let text) = message.body else { return false }
        return Emoji.isLargeOnly(text)
    }

    /// Whether it's nothing but a few emoji, custom ones among them: drawn large too.
    private var isLargeCustomEmoji: Bool {
        guard emojiSize.pointSize != nil, case .text(let text) = message.body,
              message.html?.contains("data-mx-emoticon") == true else { return false }
        return rendered(text).isOnlyEmoji
    }

    /// " (edited)" after a message that has been changed since it was sent.
    private var editedLabel: Text {
        Text(message.isEdited ? " (edited)" : "").font(.caption).foregroundColor(.secondary)
    }

    /// The message's content. A click on a spoiler shows it; on a room's link, opens the room
    /// (or asks to join it); other links open as LinkPolicy says. For VoiceOver, whose press on
    /// a link doesn't come as a click, Show Spoilers shows them all.
    private var bodyView: some View { opensLinks(bodyContent) }

    private func opensLinks(_ content: some View) -> some View {
        content
            // Where its links go, for a click on one before macOS 15 (LinkClicks).
            .linkClickHandler()
            // A mention shows the person's card (PersonCard).
            .mentionCards(timeline: timeline, media: media)
            .environment(\.openURL, OpenURLAction { url in
                if let room = RoomLink.target(of: url.absoluteString) {
                    timeline.openRoomLink(room)
                    return .handled
                }
                if let section = CollapsibleSection.number(in: url) {
                    opened.sections.formSymmetricDifference([section])
                    return .handled
                }
                guard let spoiler = Spoiler.number(in: url) else { return LinkPolicy.open(url) }
                opened.spoilers.insert(spoiler)
                return .handled
            })
            .compatAccessibilityActions(spoilerCount > shownSpoilers.count
                ? [VoiceOverAction("Show Spoilers") { opened.spoilers = Set(0..<spoilerCount) }] : [])
    }

    /// How many spoilers the message has: at most, as many as its HTML names.
    private var spoilerCount: Int {
        guard let html = message.html, html.contains("data-mx-spoiler") else { return 0 }
        return html.components(separatedBy: "data-mx-spoiler").count - 1
    }

    private func picture(_ image: ImageAttachment, frame: CGSize? = nil) -> some View {
        ImageMessageView(image: image, media: media, sendState: message.sendState,
                         uploadProgress: message.uploadProgress,
                         localPreview: message.localPreview,
                         open: { actions.openImage(message, image, $0) },
                         cancelUpload: message.sendState == nil ? nil : {
                             Task { await timeline.discard(message.itemID) }
                         },
                         isHidden: isMediaHidden,
                         show: { setMediaHidden(false) },
                         frame: frame,
                         reshaped: pictureReshaped)
    }

    private func captionText(_ caption: String) -> some View {
        LongMessageText(rendered: rendered(caption), trailing: message.isEdited ? editedLabel : nil, width: textWidth)
            // The widest there is but in the IRC layout, whose words stop shorter if they're yours.
            .widthCap(textWidth < contentWidth ? textWidth : .infinity, showing: shown)
    }

    @ViewBuilder private var bodyContent: some View {
        switch message.body {
        case .text(let text) where isLargeEmoji:
            // Nothing but a few emoji: drawn large, as Settings asks.
            (Text(text).font(.system(size: emojiSize.pointSize ?? 30)) + editedLabel)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 1)
        case .text(let text) where isLargeCustomEmoji:
            let size = emojiSize.pointSize ?? 30
            RichMessageText(rendered: rendered(text), trailing: message.isEdited ? editedLabel : nil, emojiHeight: size * 1.2)
                .font(.system(size: size))
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 1)
        case .text(let text):
            LongMessageText(rendered: rendered(text), trailing: message.isEdited ? editedLabel : nil, width: textWidth,
                            besideChips: textWidthBesideChips)
        case .emote(let text):
            let r = rendered(text)
            CustomEmojiText(sources: r.allEmojiSources) { drawnOver in
                (Text("* \(message.senderName) ") + MessageText.text(r.attributed, movingDrawnOver: drawnOver) + editedLabel)
                    .italic()
            }
                .linkActions(links: r.links)
                .loadsCustomEmoji(sources: r.allEmojiSources)
                .textSelection(.enabled)
        case .image(let image):
            VStack(alignment: isAtRight ? .trailing : .leading, spacing: 4) {
                picture(image)
                    .padding(.vertical, 3)
                if let caption = image.caption { captionText(caption) }
            }
        case .file(let file):
            VStack(alignment: isAtRight ? .trailing : .leading, spacing: 4) {
                attachedFile(file)
                if let caption = file.caption { captionText(caption) }
            }
            .padding(.vertical, 3)
        case .audio(let audio):
            VStack(alignment: isAtRight ? .trailing : .leading, spacing: 4) {
                AudioMessageView(id: message.eventID ?? audio.media.url, audio: audio,
                                 media: media, owner: timeline)
                if let caption = audio.caption {
                    (Text(caption.linkified) + editedLabel).textSelection(.enabled)
                }
            }
            .padding(.vertical, 2)
        case .attachment(let icon, let name):
            Label(name, systemImage: icon)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        case .undecryptable(let reason):
            // Waiting for keys that may yet come, or never to be read, and why.
            Label(reason ?? "Waiting for encryption keys", systemImage: reason == nil ? "lock" : "lock.slash")
                .foregroundStyle(.secondary)
        case .redacted:
            Label("Message deleted", systemImage: "trash")
                .foregroundStyle(.secondary)
        case .unsupported(let text):
            Text(text)
                .foregroundStyle(.secondary)
        }
    }
}

extension MessageRow {
    /// A text of the message's (its words, or a caption) with its formatting, links and mentions.
    @MainActor func rendered(_ text: String, in timeline: RoomTimeline, shownSpoilers: Set<Int> = [],
                             toggledSections: Set<Int> = []) -> RenderedMessage {
        let names = !mentionedNames.isEmpty || text.contains("@")
            || html?.contains("@") == true || html?.contains("%40") == true ? timeline.nameVersion : 0
        return MessageFormatter.renderMessageCached(text: text, html: html, mentionsRoom: mentionsRoom,
                                                    ownUserID: timeline.ownUserID, names: names,
                                                    shownSpoilers: shownSpoilers, toggledSections: toggledSections,
                                                    name: timeline.knownName(for:), roomName: timeline.roomName)
    }
}

/// The sender, in a narrow column (the IRC layout's). A name someone else here goes by
/// too comes with the sender's Matrix ID (ShownName.person): here on a line of its own under the
/// name, shortened in the middle if it must be, so that both what tells two people on one server
/// apart ("@alice", "@alice_") and the server ("…:example.org", "…:evil.org") stay in view.
/// Cut short on one line, one or the other would go.
struct SenderColumnName: View {
    let message: MessageRow
    let roomID: String

    var body: some View { WithPerceptionTracking {
        let idSuffix = " (\(message.sender))"
        if message.senderName.hasSuffix(idSuffix) {
            VStack(alignment: message.isOwn ? .leading : .trailing, spacing: 0) {
                name(message.senderName.dropLast(idSuffix.count))
                Text(message.sender)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } else {
            name(message.senderName[...])
        }
    } }

    private func name(_ name: Substring) -> some View {
        Text(name)
            .fontWeight(.medium)
            .foregroundStyle(NameColors.shared.color(for: message.sender, inRoom: roomID))
            .lineLimit(1)
            .truncationMode(.tail)
    }
}

/// Behind what sits on a picture (its reactions, a thread's count), to read on any picture.
private struct OnPicture: ViewModifier {
    func body(content: Content) -> some View { WithPerceptionTracking {
        content
            .padding(.horizontal, 7)
            // As tall as the reactions there.
            .frame(height: 20)
            .background(.background.opacity(0.92), in: Capsule())
            .overlay { Capsule().strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5) }
            .contentShape(Capsule())
    } }
}

/// How far a row of pictures goes on from where one of them starts, for its hover actions to stay
/// within the row (`ActionsAboveLayout`).
private struct RoomFromHere: ViewModifier {
    let room: RoomForActions
    /// Where the row ends.
    let end: CGFloat

    func body(content: Content) -> some View { WithPerceptionTracking {
        content.compatOnGeometryChange(for: CGFloat.self, of: { proxy in
            max(1, end - proxy.frame(in: .named(ConversationCell.space)).minX)
        }) { room.width = $0 }
    } }
}

/// People matching the "@…" being typed, listed above the composer.
/// Emoji for a name typed after a colon, above the composer as people are for an "@": each with
/// its name, and its shortcode where it has a well-known one.
/// What a command typed in the composer came to, under it: what went wrong, in red, or what it
/// shows (/topic).
private struct CommandNotice: Equatable {
    let text: String
    var isProblem = true
    /// What was in the composer as it was said: it goes once that changes.
    let draft: String
}

/// A command that asks first.
private enum PendingCommand: Equatable {
    case leave(name: String)
    case role(userID: String, level: Int64, isOwnAccount: Bool)
    case ban(userID: String, reason: String?, room: String)

    var question: String {
        switch self {
        case .leave(let name): "Leave “\(name)”?"
        case .role(let userID, let level, let isOwnAccount):
            isOwnAccount ? "Lower Your Own Power Level to \(level)?" : "Give \(userID) Your Power Level (\(level))?"
        case .ban(let userID, _, let room): "Ban \(userID) from “\(room)”?"
        }
    }

    var confirmation: String {
        switch self {
        case .leave: "Leave"
        case .role(_, _, let isOwnAccount): isOwnAccount ? "Lower It" : "Give It"
        case .ban: "Ban"
        }
    }

    var explanation: String {
        switch self {
        case .leave: "You’ll stop getting its messages, and may need an invitation to come back."
        case .role(_, _, let isOwnAccount):
            isOwnAccount ? "You won’t be able to raise it again yourself."
                : "You won’t be able to lower it again: nobody can change the power level of someone at their own."
        case .ban: "They’ll be removed, and can’t come back, or be invited, until they’re unbanned (/unban)."
        }
    }
}

/// The commands for what's typed after a "/" at the start of a message: each one's name, what it
/// takes, and what it does. A few at a time, scrolling to the one picked with the arrows.
private struct CommandSuggestions: View {
    let commands: [SlashCommand]
    let selected: Int
    let onPick: (SlashCommand) -> Void

    private static let rowHeight: CGFloat = 28
    private static let mostShown = 8

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical, showsIndicators: commands.count > Self.mostShown) {
                VStack(spacing: 0) {
                    ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                        Button { onPick(command) } label: {
                            HStack(spacing: 8) {
                                Text("/" + command.rawValue)
                                    .fontWeight(.medium)
                                Text(command.usage)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                Spacer(minLength: 12)
                                Text(command.summary)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .frame(height: Self.rowHeight)
                            .background(index == selected ? Color.accentColor.opacity(0.22) : .clear,
                                        in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .id(index)
                        .accessibilityLabel("/\(command.rawValue) \(command.usage), \(command.summary)")
                    }
                }
                .padding(.horizontal, 4)
            }
            // Exactly so many rows tall, its margin outside it, so that scrolling to the one
            // picked stops on a whole row, leaving no sliver of the one above or below.
            .frame(height: CGFloat(min(commands.count, Self.mostShown)) * Self.rowHeight)
            .compatScrollIndicatorsHidden(commands.count <= Self.mostShown)
            .onChanged(of: selected) { proxy.scrollTo(selected) }
            .padding(.vertical, 4)
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }
}

private struct EmojiSuggestions: View {
    let choices: [EmojiChoice]
    let selected: Int
    let media: MediaLoader
    let onPick: (EmojiChoice) -> Void

    var body: some View { WithPerceptionTracking {
        VStack(spacing: 0) {
            ForEach(Array(choices.enumerated()), id: \.element.id) { index, choice in WithPerceptionTracking {
                Button { onPick(choice) } label: {
                    HStack(spacing: 8) {
                        switch choice {
                        case .unicode(let entry):
                            Text(entry.emoji)
                                .font(.system(size: 17))
                                .frame(width: 22, height: 22)
                            Text(entry.name.prefix(1).uppercased() + entry.name.dropFirst())
                                .fontWeight(.medium)
                                .lineLimit(1)
                            if let code = EmojiCatalog.shortcode(for: entry.emoji) {
                                Text(":\(code):")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        case .custom(let emoticon):
                            EmoticonImage(url: emoticon.url, size: 22, media: media)
                            Text(emoticon.code)
                                .fontWeight(.medium)
                                .lineLimit(1)
                            if let body = emoticon.body, !body.isEmpty, body != emoticon.shortcode, body != emoticon.code {
                                Text(body)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(index == selected ? Color.accentColor.opacity(0.22) : .clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label(of: choice))
            } }
        }
        .padding(4)
        .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    } }
}

extension EmojiSuggestions {
    private func label(of choice: EmojiChoice) -> String {
        switch choice {
        case .unicode(let entry): "\(entry.emoji) \(entry.name)"
        case .custom(let emoticon): "Custom emoji \(emoticon.code)"
        }
    }
}

private struct MentionSuggestions: View {
    let candidates: [MentionCandidate]
    let selected: Int
    let media: MediaLoader
    /// The user's own name for someone: shown, with their own name beside their ID, which is
    /// what the mention sends.
    var contactName: (String) -> String? = { _ in nil }
    let onPick: (MentionCandidate) -> Void

    private func title(of candidate: MentionCandidate) -> String {
        if candidate.isRoomLink { return candidate.name }
        return candidate.isRoom ? "@room" : contactName(candidate.id) ?? candidate.name
    }

    private func detail(of candidate: MentionCandidate) -> String {
        if candidate.isRoomLink { return candidate.address ?? "" }
        if candidate.isRoom { return "Notify everyone in the room" }
        guard contactName(candidate.id) != nil else { return candidate.id }
        return "\(candidate.name) · \(candidate.id)"
    }

    var body: some View { WithPerceptionTracking {
        VStack(spacing: 0) {
            ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in WithPerceptionTracking {
                Button { onPick(candidate) } label: {
                    HStack(spacing: 8) {
                        if candidate.isRoom {
                            Image(systemName: "person.3.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .frame(width: 22, height: 22)
                                .background(.quaternary, in: Circle())
                        } else {
                            AvatarView(media: media, url: candidate.avatarURL, name: title(of: candidate),
                                       seed: candidate.id, size: 22)
                        }
                        Text(title(of: candidate))
                            .fontWeight(.medium)
                        Text(detail(of: candidate))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(index == selected ? Color.accentColor.opacity(0.22) : .clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } }
        }
        .padding(4)
        .background(.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator) }
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    } }
}

/// One reaction under a message: the emoji and how many chose it. Yours are drawn in the accent
/// colour, filled and outlined, so they stand apart from other people's at a glance. Clicking
/// adds or takes back your own.
/// How large a message's chips are: under it, beside its words, or on its picture.
enum ChipSize {
    /// `quiet`: small, with nothing around it until it's pointed at; yours tinted all the same.
    case regular, small, onPicture, quiet
}

private struct ReactionChipView: View {
    let reaction: MessageRow.ReactionChip
    /// Who reacted, "You" first if you did.
    let names: [String]
    /// The custom emoji it is, where it's one to write with here: its name.
    var emoticon: Emoticon?
    /// Smaller, the emoji are as large, the chip closer around them.
    var size = ChipSize.regular
    let toggle: () -> Void
    @State private var isHovering = false

    /// A custom emoji: its picture's address is the key.
    private var isCustom: Bool { reaction.key.hasPrefix("mxc://") }

    /// How it reads in words: the emoji, or a custom one's name.
    private var shown: String {
        guard isCustom else { return reaction.key }
        return emoticon?.code ?? "a custom emoji"
    }

    var body: some View { WithPerceptionTracking {
        Button(action: toggle) {
            let isSmall = size != .regular
            HStack(spacing: isSmall ? 3 : 4) {
                if isCustom {
                    EmoticonImage(url: reaction.key, size: isSmall ? 16 : 18)
                } else {
                    Text(reaction.key)
                        .font(.system(size: 14))
                }
                Text("\(reaction.count)")
                    .font(.system(size: isSmall ? 11.5 : 12, weight: reaction.isOwn ? .bold : .medium))
                    .monospacedDigit()
                    .foregroundStyle(reaction.isOwn ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            }
            .padding(.leading, size == .quiet ? 5 : isSmall ? 6 : 7)
            .padding(.trailing, size == .quiet ? 5 : isSmall ? 7 : 8)
            .frame(height: isSmall ? ChipRows.rowHeight : 24)
            .background(fill, in: Capsule())
            .background { if size == .onPicture { Capsule().fill(.background.opacity(0.92)) } }
            .overlay {
                Capsule().strokeBorder(stroke, lineWidth: reaction.isOwn ? 1.2 : 0.5)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        .help(summary)
        .accessibilityLabel("\(isCustom ? emoticon?.code ?? "Custom emoji" : reaction.key), \(reaction.count)")
        .accessibilityValue(summary)
        .accessibilityHint(reaction.isOwn ? "Removes your reaction" : "Adds your reaction")
        .accessibilityAddTraits(reaction.isOwn ? .isSelected : [])
    } }

    private var fill: Color {
        if size == .quiet, !isHovering, !reaction.isOwn { return .clear }
        return reaction.isOwn
            ? Color.accentColor.opacity(isHovering ? 0.26 : 0.17)
            : Color.primary.opacity(isHovering ? 0.11 : 0.06)
    }

    private var stroke: Color {
        if size == .quiet, !isHovering { return .clear }
        return reaction.isOwn ? Color.accentColor.opacity(0.85) : Color.primary.opacity(isHovering ? 0.18 : 0.1)
    }

    /// "You and Bob reacted with 👍", "Bob, Carol and 3 others reacted with 🎉".
    private var summary: String {
        let listed = names.count > 4 ? Array(names.prefix(3)) + ["\(names.count - 3) others"] : names
        let who = listed.isEmpty ? "\(reaction.count) people" : listed.formatted(.list(type: .and))
        return "\(who) reacted with \(shown)"
    }
}

/// After a message's reactions, while it is hovered: a chip like theirs that adds another.
private struct AddReactionChip: View {
    var size = ChipSize.regular
    let action: () -> Void
    @State private var isHovering = false
    static let smallWidth: CGFloat = 30

    var body: some View { WithPerceptionTracking {
        Button(action: action) {
            AddReactionIcon()
                .foregroundStyle(.secondary)
                // Centred by eye: the plus stands out past the face's top right.
                .offset(x: -1, y: 1)
                .frame(width: size == .regular ? 36 : Self.smallWidth, height: size == .regular ? 24 : ChipRows.rowHeight)
                .background(Color.primary.opacity(isHovering ? 0.11 : size == .quiet ? 0 : 0.06), in: Capsule())
                .background { if size == .onPicture { Capsule().fill(.background.opacity(0.92)) } }
                .overlay {
                    Capsule().strokeBorder(Color.primary.opacity(isHovering ? 0.18 : size == .quiet ? 0 : 0.1), lineWidth: 0.5)
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        .help("Add Reaction")
        .accessibilityLabel("Add Reaction")
    } }
}

/// A smiling face with a plus at its top right: the icon chat apps use for adding a reaction.
/// SF Symbols has none, so it is drawn the way SF Symbols draws its badges, the plus standing in
/// a gap cut out of the face, which stays a gap over any background.
struct AddReactionIcon: View {
    /// The cut-out disc the plus stands in, and where its centre sits off the face's top right.
    private static let badge: CGFloat = 9
    private static let shift: CGFloat = 3

    /// SF Symbols' smiling face as it is drawn in light mode, an outline, to be tinted like the
    /// bar's other icons. In dark mode the symbol comes filled in, a grey disc beside the
    /// outlined arrow and bubbles.
    private static let face: NSImage = {
        guard let symbol = NSImage(systemSymbolName: "face.smiling", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular))
        else { return NSImage() }
        let outline = NSImage(size: symbol.size, flipped: false) { rect in
            NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance { symbol.draw(in: rect) }
            return true
        }
        outline.isTemplate = true
        return outline
    }()

    var body: some View { WithPerceptionTracking {
        Image(nsImage: Self.face)
            .mask {
                ZStack(alignment: .topTrailing) {
                    Rectangle()
                    Circle()
                        .frame(width: Self.badge, height: Self.badge)
                        .offset(x: Self.shift, y: -Self.shift)
                        .blendMode(.destinationOut)
                }
                .compositingGroup()
            }
            .overlay(alignment: .topTrailing) {
                Image(systemName: "plus")
                    .font(.system(size: 7, weight: .bold))
                    .frame(width: Self.badge, height: Self.badge)
                    .offset(x: Self.shift, y: -Self.shift)
            }
            .accessibilityHidden(true)
    } }
}

/// One button in a message's floating action bar.
struct ActionButton<Label: View>: View {
    let help: String
    let action: () -> Void
    @ViewBuilder var label: Label
    @State private var isHovering = false

    var body: some View { WithPerceptionTracking {
        Button(action: action) {
            label
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 26)
                .background(isHovering ? Color.primary.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        .help(help)
        // Its icon says nothing to VoiceOver; what it does, as the tooltip has it, does.
        .accessibilityLabel(help)
    } }
}

/// What sits at the right of a message: who has read up to it (group rooms), or how far your
/// own message has got (one grey tick while sending, two grey when sent, two coloured when read).
struct ReceiptView: View {
    static let gutter: CGFloat = 64
    /// How large a face is.
    static let face: CGFloat = 16
    /// The most faces shown, the rest counted.
    private static let maxAvatars = 3

    let message: MessageRow
    let media: MediaLoader
    let space: Namespace.ID
    @State private var showsReaders = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View { WithPerceptionTracking {
        content
            // When someone reads further, their avatar glides down from the message they had
            // read to the new one; a newcomer pops in, and the ticks fill in.
            .animation(reduceMotion ? .easeOut(duration: 0.2) : Motion.receipt, value: message.readers.map(\.id))
            .animation(.easeOut(duration: 0.3 * Motion.slowdown), value: message.delivery)
    } }

    @ViewBuilder private var content: some View {
        if !message.readers.isEmpty {
            Button {
                showsReaders = true
            } label: {
                HStack(alignment: .level, spacing: 3) {
                    if message.readers.count > Self.maxAvatars {
                        Text("+\(message.readers.count - Self.maxAvatars)")
                            .font(.system(size: 10, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .compatContentTransitionNumeric()
                            .transition(.fade)
                            .level(10)
                    }
                    HStack(spacing: -4) {
                        ForEach(message.readers.prefix(Self.maxAvatars).reversed()) { reader in WithPerceptionTracking {
                            AvatarView(media: media, url: reader.avatarURL, name: reader.name, seed: reader.id, size: Self.face)
                                .overlay { Circle().strokeBorder(.background, lineWidth: 1.5) }
                                .matchedGeometryEffect(id: reader.id, in: space, isSource: true)
                                .transition(reduceMotion ? .fade : .scale(scale: 0.3).combined(with: .fade))
                        } }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Read by " + message.readers.map(\.name).formatted(.list(type: .and)))
            .popover(isPresented: $showsReaders, arrowEdge: .trailing) { WithPerceptionTracking {
                ReadersList(readers: message.readers, media: media)
            } }
        } else if let delivery = message.delivery {
            DeliveryMark(delivery: delivery, readDate: message.readDate,
                         readDateIsExact: message.readDateIsExact)
        }
    }
}

/// The read receipts of a stretch of the conversation's table, each where its row laid it out:
/// in one view, so an avatar glides from the message someone had read to the next, as in the
/// SwiftUI conversation.
private struct ReceiptsLayer: View {
    let layout: ReceiptsLayout
    let media: MediaLoader
    @Namespace private var space

    var body: some View { WithPerceptionTracking {
        if #available(macOS 13.0, *) {
            PlacedLayout {
                ForEach(layout.placed) { receipt in
                    ReceiptView(message: receipt.message, media: media, space: space)
                        .fixedSize()
                        .layoutValue(key: PlacedFrame.self, value: receipt.frame)
                }
            }
        } else {
            ZStack(alignment: .topLeading) {
                Color.clear
                ForEach(layout.placed) { receipt in
                    ReceiptView(message: receipt.message, media: media, space: space)
                        .fixedSize()
                        .frame(width: receipt.frame.width, height: receipt.frame.height, alignment: .topLeading)
                        .offset(x: receipt.frame.minX, y: receipt.frame.minY)
                }
            }
        }
    } }

    /// Puts each view at its frame.
    @available(macOS 13.0, *)
    private struct PlacedLayout: Layout {
        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            proposal.replacingUnspecifiedDimensions()
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            for subview in subviews {
                let frame = subview[PlacedFrame.self]
                subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                              anchor: .topLeading, proposal: ProposedViewSize(frame.size))
            }
        }
    }

    @available(macOS 13.0, *)
    private struct PlacedFrame: LayoutValueKey {
        static let defaultValue = CGRect.zero
    }
}

/// Whether `TimelineView.readSoon` has a look on its way.
@MainActor
private final class ReadCheck {
    var isPending = false
}

/// Where a message's bubble and what hangs under it sit in its row, how wide the row is, and how
/// wide the hover actions are. Watched, not the row's own `@State`: that is read only as the
/// actions show, inside `WithPerceptionTracking`, whose closure keeps the row as it was when last
/// drawn. A width told before anything had read it didn't draw the row again, so there it was
/// still none, and the actions stayed unseen.
@Perceptible private final class BubbleSizes {
    var frame = CGRect.zero
    var rowWidth: CGFloat = 0
    var actionsWidth: CGFloat = 86
    var receiptsWidth: CGFloat = 0
}

/// The same for a picture beside others: how far the row goes on from its start (`RoomFromHere`).
@Perceptible private final class RoomForActions {
    var width: CGFloat = 0
}

/// Notes when the user last scrolled (wheel or trackpad, the scroller, Page Up and Down), to
/// tell their scrolling apart from the content moving by itself.
@MainActor
/// Notices the reader scrolling the conversation: only input aimed at it counts. Scrolling the
/// room list, or the small drag in the click that opened the room, would otherwise pass for
/// the reader scrolling away while the room's messages are still arriving, and the room would
/// open short of its newest message.
private final class ScrollInputTracker {
    private var monitor: Any?
    private var lastInput = Date.distantPast
    /// What it was, for the log.
    private(set) var lastKind = ""
    /// Whether it went toward the newest message (scrolling down, Page Down): that can't
    /// take the reader away from the end, so the view keeps following it as rows grow meanwhile.
    private(set) var wentTowardNewest = false

    /// The reader moved the view recently, away from the end or not knowing which way: a drag of
    /// the scroll bar, scrolling up, Page Up.
    var leftRecently: Bool { isRecent && !wentTowardNewest }
    /// A view covering the conversation, where input has to be to count.
    weak var area: NSView?
    /// Whether the mouse went down in the conversation: its drags are the reader's.
    private var dragStartedInside = false

    var isRecent: Bool { DevHooks.freeScroll || Date().timeIntervalSince(lastInput) < 0.6 }

    /// Whether the reader has scrolled (or dragged, or paged) since then.
    func hasInput(since date: Date) -> Bool { lastInput > date }

    func start() {
        guard monitor == nil else { return }
        // Clicks themselves aren't scrolling: a click on a button (a message's actions, the
        // composer's) counted would take the composer growing under it for the user scrolling away.
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseDragged]) { [weak self] event in
            self?.note(event)
            return event
        }
    }

    private func note(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            dragStartedInside = isInside(event)
        case .leftMouseDragged:
            if dragStartedInside { counts("drag") }
        case .scrollWheel:
            // Only what moves the conversation up or down. A trackpad also sends scroll events
            // that move nothing: fingers touching down or lifting, momentum ending. Counted, they
            // made pictures growing as a room opened look like the reader scrolling away.
            if event.scrollingDeltaY != 0, isInside(event) {
                counts("scroll", towardNewest: event.scrollingDeltaY < 0)
            }
        default:
            break
        }
    }

    /// Page Up or Page Down, about to move the conversation (`ConversationKeys`).
    func paged(towardNewest: Bool) { counts("key", towardNewest: towardNewest) }

    private func counts(_ kind: String, towardNewest: Bool = false) {
        lastInput = Date()
        lastKind = kind
        wentTowardNewest = towardNewest
        onInput?()
    }

    /// Told of each bit of the reader's scrolling.
    var onInput: (() -> Void)?

    private func isInside(_ event: NSEvent) -> Bool {
        guard let area, let window = area.window else { return false }
        let location: NSPoint
        if let eventWindow = event.window {
            guard eventWindow === window else { return false }
            location = event.locationInWindow
        } else {
            // An event with no window has its location on the screen.
            location = window.convertPoint(fromScreen: event.locationInWindow)
        }
        return area.bounds.contains(area.convert(location, from: nil))
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    /// Stopped for good, the conversation closed: what it tells holds the conversation's view,
    /// whose state holds this, and neither would ever go.
    func letGo() {
        stop()
        onInput = nil
    }
}

/// The edge between the IRC layout's names and messages, all the way down the conversation:
/// dragged, it makes the names' column wider or narrower (this room's, remembered for it);
/// double-clicked, it fits the column to the longest name. A line marks it while the pointer is
/// on it, with the resizing pointer.
private struct NameColumnHandle: View {
    static let width: CGFloat = 9

    let width: CGFloat
    @Binding var dragged: CGFloat?
    let fit: () -> Void
    let commit: (CGFloat) -> Void
    @State private var isHovering = false
    @State private var dragStart: CGFloat?
    @State private var cursorShown = false

    private var isActive: Bool { isHovering || dragStart != nil }

    var body: some View { WithPerceptionTracking {
        Color.clear
            .frame(width: Self.width)
            .frame(maxHeight: .infinity)
            .overlay {
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: 2)
                    .opacity(isActive ? 1 : 0)
            }
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
                updateCursor()
            }
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? width
                        dragStart = start
                        dragged = IRCNameColumn.clamped(start + value.translation.width)
                        updateCursor()
                    }
                    .onEnded { _ in
                        let final = dragged ?? width
                        dragStart = nil
                        dragged = nil
                        commit(final)
                        updateCursor()
                    }
            )
            .onTapGesture(count: 2, perform: fit)
            .onDisappear {
                if cursorShown { NSCursor.pop() }
                cursorShown = false
            }
            .help("Drag to resize the names. Double-click to fit the longest name.")
            // A slider, to VoiceOver: the width, changed in steps.
            .accessibilityRepresentation {
                Slider(value: Binding(get: { Double(width) }, set: { commit(IRCNameColumn.clamped(CGFloat($0))) }),
                       in: Double(IRCNameColumn.widths.lowerBound)...Double(IRCNameColumn.widths.upperBound),
                       step: 8) {
                    Text("Names column width")
                }
                .accessibilityValue("\(Int(width)) points")
                .accessibilityAction(named: "Fit to Longest Name", fit)
            }
    } }

    /// The resizing pointer while on the edge or dragging it; pushed and popped in pairs so the
    /// pointer underneath comes back as it was.
    private func updateCursor() {
        let wanted = isHovering || dragStart != nil
        guard wanted != cursorShown else { return }
        cursorShown = wanted
        if wanted { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
    }
}

/// Counts the view's own scrolls. Many in a moment means something keeps moving the content
/// and the view keeps going after it: noted in the log (once a minute at most), with what it
/// was doing, as that keeps the whole app busy.
private final class JumpCounter {
    private var times: [CFTimeInterval] = []
    private var lastNoted: CFTimeInterval = 0

    func count(rowsDrawn: Int, follows: Bool, atBottom: Bool) {
        let now = CACurrentMediaTime()
        times.append(now)
        times.removeAll { now - $0 > 2 }
        guard times.count > 20, now - lastNoted > 60 else { return }
        lastNoted = now
        TimelineLog.log.notice("Scrolled itself \(self.times.count, privacy: .public) times in 2 s: \(rowsDrawn, privacy: .public) rows drawn, following newest \(follows, privacy: .public), newest on screen \(atBottom, privacy: .public)")
    }
}

/// The AppKit table the conversation is in, handed what to show as the
/// timeline changes.
struct ConversationTableHost: NSViewRepresentable {
    let box: ConversationTableBox
    let controller: ConversationTableController
    let items: () -> [ConversationItem]
    let itemsRevision: AnyHashable
    let width: CGFloat
    let insets: NSEdgeInsets
    let nameColumnEdge: ClosedRange<CGFloat>?
    let configuration: AnyHashable
    let followsNewest: Bool
    let alignsToBottom: Bool
    let content: (ConversationItem) -> AnyView

    func makeCoordinator() -> ConversationTableBox { box }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.shown(controller)
        return controller.scrollView
    }

    static func dismantleNSView(_ view: NSScrollView, coordinator: ConversationTableBox) {
        coordinator.takenDown()
    }

    func updateNSView(_ view: NSScrollView, context: Context) {
        controller.followsNewest = followsNewest
        controller.alignsToBottom = alignsToBottom
        controller.nameColumnEdge = nameColumnEdge
        controller.update(makeItems: items, itemsRevision: itemsRevision, width: width, insets: insets,
                          configuration: configuration, environment: context.environment,
                          transaction: context.transaction, content: content)
    }
}

private extension ConversationEnd {
    var place: TimelineView.EndPlace {
        switch self {
        case .atEnd: .atEnd
        case .nearEnd: .nearEnd
        case .away: .away
        }
    }
}

/// Hands the reading place AppKit's scroll view, from inside the scroll content.
private struct ScrollViewProbe: NSViewRepresentable {
    let place: ReadingPlace

    func makeNSView(context: Context) -> NSView { Probe(place: place) }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Probe: NSView {
        let place: ReadingPlace
        init(place: ReadingPlace) {
            self.place = place
            super.init(frame: .zero)
        }
        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            if let scrollView = enclosingScrollView {
                place.scrollView = scrollView
                if AppEnvironment.isDev, window != nil { DevHooks.conversationScrollView = scrollView }
                // The conversation's height, as AppKit lays it out (`ReadingPlace.changeAbove`).
                if window != nil, let document = scrollView.documentView {
                    document.postsFrameChangedNotifications = true
                    NotificationCenter.default.addObserver(self, selector: #selector(documentResized(_:)),
                                                           name: NSView.frameDidChangeNotification, object: document)
                }
            }
        }

        @objc private func documentResized(_ note: Notification) {
            if let document = note.object as? NSView { place.documentResized(document) }
        }
    }
}

/// Hands the tracker a view covering the conversation.
private struct InputArea: NSViewRepresentable {
    let tracker: ScrollInputTracker

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        tracker.area = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        tracker.area = view
    }
}

/// One grey tick while sending, two grey once the server has it, two coloured once read.
private struct DeliveryMark: View {
    let delivery: MessageRow.Delivery
    var readDate: Date?
    var readDateIsExact = false

    var body: some View { WithPerceptionTracking {
        ZStack(alignment: .leading) {
            Image(systemName: "checkmark")
            if delivery != .sending {
                Image(systemName: "checkmark")
                    .offset(x: 5)
                    .transition(.scale(scale: 0.4, anchor: .leading).combined(with: .fade))
            }
        }
        // Same width in every state, so the first tick doesn't shift when the second appears.
        .padding(.trailing, 5)
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(delivery == .read ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.tertiary))
        .help(label)
        .accessibilityLabel(label)
    } }

    /// The message's own time is already shown beside the sender, so this adds only what isn't:
    /// the state, and when it was read if that is actually known.
    private var label: String {
        switch delivery {
        case .sending:
            return "Sending…"
        case .sent:
            return "Sent"
        case .read:
            // A receipt marks only the last message someone read. Earlier messages are known to
            // be read, but not when, so they get no time.
            if let readDate, readDateIsExact {
                return "Read \(Self.describe(readDate))"
            }
            return "Read"
        }
    }

    private static func describe(_ date: Date) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "today at \(time)" }
        if calendar.isDateInYesterday(date) { return "yesterday at \(time)" }
        return "\(date.formatted(date: .abbreviated, time: .omitted)) at \(time)"
    }
}

private struct ReadersList: View {
    let readers: [MessageRow.Reader]
    let media: MediaLoader

    var body: some View { WithPerceptionTracking {
        VStack(alignment: .leading, spacing: 8) {
            Text("Read by")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ForEach(readers) { reader in WithPerceptionTracking {
                HStack(spacing: 8) {
                    AvatarView(media: media, url: reader.avatarURL, name: reader.name, seed: reader.id, size: 22)
                    VStack(alignment: .leading, spacing: 0) {
                    Text(reader.name)
                        .lineLimit(1)
                        if let upTo = reader.upTo {
                            Text("Up to \(upTo)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 16)
                    if let date = reader.date {
                        Text(date.roomListLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } }
        }
        .padding(12)
        .frame(minWidth: 220)
    } }
}

/// "3 replies · Last reply 2 hours ago" under a message, Slack style. Opens the thread.
/// A message's thread beside its words: how many replies, which opens it.
private struct ThreadLink: View {
    let thread: ThreadInfo
    let action: () -> Void
    @State private var isHovering = false

    private var count: String { thread.replyCount == 1 ? "1 reply" : "\(thread.replyCount) replies" }

    /// Who replied last, and when.
    private var last: String {
        let when = thread.latestDate.map { " \($0.formatted(.relative(presentation: .named, unitsStyle: .wide)))" } ?? ""
        return thread.latestSenderName.map { "\n\($0) replied last\(when)" } ?? ""
    }

    var body: some View { WithPerceptionTracking {
        Button(action: action) {
            HStack(spacing: 4) {
                if thread.hasNewReplies {
                    Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                }
                Text(thread.hasNewReplies ? "\(count), new" : count)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .underline(isHovering)
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 3)
            .frame(height: ChipRows.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        .linkPointer()
        .help("Open thread" + last)
        .accessibilityLabel("Open thread, \(count)\(thread.hasNewReplies ? ", new replies" : "")")
    } }
}

private struct ThreadChip: View {
    let thread: ThreadInfo
    let media: MediaLoader
    let action: () -> Void
    @State private var isHovering = false

    var body: some View { WithPerceptionTracking {
        Button(action: action) {
            HStack(spacing: 6) {
                if let sender = thread.latestSender {
                    AvatarView(media: media,
                               url: thread.latestSenderAvatarURL,
                               name: thread.latestSenderName ?? sender,
                               seed: sender,
                               size: 18)
                }
                Text(thread.replyCount == 1 ? "1 reply" : "\(thread.replyCount) replies")
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()
                if thread.hasNewReplies {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 7, height: 7)
                    Text("New replies")
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                } else if isHovering {
                    Text("View thread")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else if let date = thread.latestDate {
                    Text("Last reply \(date.formatted(.relative(presentation: .named, unitsStyle: .wide)))")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.leading, 6)
            .padding(.trailing, 22)
            .padding(.vertical, 4)
            .frame(maxWidth: 340, alignment: .leading)
            .overlay(alignment: .trailing) {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .opacity(isHovering ? 1 : 0)
                    .padding(.trailing, 8)
            }
            .background(isHovering ? AnyShapeStyle(.background) : AnyShapeStyle(.clear),
                        in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(.separator.opacity(isHovering ? 1 : 0))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        // "3 replies", in the accent colour, reads as a link, and goes where one would.
        .linkPointer()
        .padding(.leading, -6)
        .padding(.top, 1)
    } }
}

extension String {
    /// Plain text with URLs turned into clickable links.
    var linkified: AttributedString {
        var result = AttributedString(self)
        guard let detector = MessageFormatter.linkDetector else {
            return result
        }
        for match in detector.matches(in: self, range: NSRange(startIndex..., in: self)) {
            guard let url = match.url,
                  let range = Range(match.range, in: self),
                  let lower = AttributedString.Index(range.lowerBound, within: result),
                  let upper = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[lower..<upper].link = url
        }
        return result
    }
}

/// Timings shared by the timeline's small animations.
enum Motion {
    /// The Dev build can slow every animation down, to look at one frame by frame.
    static let slowdown: Double = AppEnvironment.isDev
        ? max(1, ProcessInfo.processInfo.environment["HUDDLE_DEV_SLOW_ANIMATIONS"].flatMap(Double.init) ?? 1) : 1

    /// Whether Accessibility ▸ Display ▸ Reduce motion is on.
    static var isReduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// A reader's avatar moving on: unhurried, settling without a bounce.
    static let receipt = Animation.spring(duration: 0.45, bounce: 0.12).speed(1 / slowdown)

    /// A message rising from the composer into its place, and the ones above making room for it.
    static let sent = Animation.spring(duration: sentDuration, bounce: 0.16).speed(1 / slowdown)
    static let sentDuration: TimeInterval = 0.42

    /// The thread panel arriving: a soft spring that decelerates into place, no overshoot.
    static let panelIn = Animation.spring(duration: 0.42, bounce: 0.04).speed(1 / slowdown)
    /// Leaving is a touch quicker than arriving, as things get out of the way.
    static let panelOut = Animation.spring(duration: 0.32, bounce: 0).speed(1 / slowdown)
    /// The panel's content settling, a beat after the panel itself.
    static let panelContent = Animation.spring(duration: 0.5, bounce: 0).delay(0.06).speed(1 / slowdown)
    /// Moving between the thread list and a thread inside the panel.
    static let panelPush = Animation.spring(duration: 0.36, bounce: 0).speed(1 / slowdown)
}

/// Lays its content out at a given width while taking up only the width it is offered:
/// content that is wider runs on past the edge (where the scroll view cuts it off), narrower
/// content leaves a space beside it. A plain frame would grow to fit wider content, and the
/// conversation would push the closing thread panel out of the window.
private struct LaidOutAtWidth: ViewModifier {
    let width: CGFloat?

    func body(content: Content) -> some View { WithPerceptionTracking {
        if #available(macOS 13.0, *) {
            FixedWidthLayout(width: width) { content }
        } else if let width {
            content.frame(width: width, alignment: .leading)
        } else {
            content
        }
    } }

    @available(macOS 13.0, *)
    private struct FixedWidthLayout: Layout {
        let width: CGFloat?

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let child = subviews.first else { return .zero }
            let size = child.sizeThatFits(ProposedViewSize(width: width ?? proposal.width, height: proposal.height))
            let offered = proposal.width.flatMap { $0.isFinite ? $0 : nil }
            return CGSize(width: offered ?? size.width, height: size.height)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                                  proposal: ProposedViewSize(width: width ?? bounds.width, height: bounds.height))
        }
    }
}

/// Holds the newest message in place while the content changes height, within the same
/// layout pass that changes it (macOS 15 and later). Otherwise the timeline only scrolls back
/// to it afterwards, and for a moment the conversation dips and comes back.
private struct NewestMessageHold: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View { WithPerceptionTracking {
        if #available(macOS 15.0, *) {
            content.defaultScrollAnchor(isOn ? .bottom : nil, for: .sizeChanges)
        } else {
            content
        }
    } }
}

/// Where each row on screen sits, measured from the top of the visible area. Not observed:
/// it changes on every scroll and is only read when the width changes.
@MainActor
final class ReadingPlace {
    var rows: [String: CGRect?] = [:]
    /// AppKit's scroll view under SwiftUI's (ScrollViewProbe). SwiftUI's measures of where the
    /// view is come from SwiftUI's own record of it, and the two can come apart: right after a
    /// room's first rows arrive, SwiftUI can take its jump to the end as done while AppKit's
    /// view stays short of it, every measure then saying the end is in view.
    weak var scrollView: NSScrollView?

    /// How far AppKit's view is from the end, in points, by its own content and insets (the
    /// composer's at the foot); nil without it.
    var scrollViewShortOfEnd: CGFloat? {
        guard let scrollView, let document = scrollView.documentView, document.isFlipped else { return nil }
        let clip = scrollView.contentView
        return endOrigin(of: clip).y - clip.bounds.origin.y
    }

    /// Rows are about to be added above what shows, or to change size up there, and nothing else
    /// to: as the conversation grows (or shrinks) by them, the view moves down (or up) by as much,
    /// so what's being read stays where it is on screen. Done as AppKit lays the conversation
    /// out, in the same pass and before anything is drawn. A jump of SwiftUI's to hold the place
    /// lands a frame later at best, and while the reader is scrolling with a trackpad it is lost
    /// altogether: the scroll carries on from where it was, and the conversation stays moved by
    /// everything drawn above. Returns false if AppKit's view isn't to hand.
    @discardableResult
    func changeAbove(for seconds: Double = 0.15) -> Bool {
        guard let document = scrollView?.documentView, document.isFlipped else { return false }
        let until = Date().addingTimeInterval(seconds)
        addedAbove = (document.frame.height, max(until, addedAbove?.until ?? until))
        return true
    }

    /// The conversation's height before rows were added above, and until when to follow it.
    private var addedAbove: (height: CGFloat, until: Date)?

    /// A picture above what's being read is about to change height by `delta` (taking its true
    /// shape as it loads): as AppKit lays that out, the view moves by as much, and only that.
    /// The conversation's height as a whole won't do here: pictures below can change in the same
    /// moment, and moving by them too would shift what's being read.
    func changeAbove(by delta: CGFloat) {
        guard abs(delta) > 0.5, scrollView?.documentView?.isFlipped == true else { return }
        let until = Date().addingTimeInterval(0.3)
        pictureChange = ((pictureChange?.delta ?? 0) + delta, until)
        movingUntil = max(movingUntil, until)
    }

    /// How much the pictures above have changed height in all, until laid out, and until when.
    private var pictureChange: (delta: CGFloat, until: Date)?
    /// Until when the view moves by what changes above it, ahead of SwiftUI's measure of the rows.
    private var movingUntil = Date.distantPast

    /// Whether the view is moving with rows added above, or pictures above changing size, as
    /// they are laid out (`changeAbove`).
    var movesWithRows: Bool { (addedAbove.map { Date() < $0.until } ?? false) || Date() < movingUntil }

    /// AppKit has laid the conversation out anew (ScrollViewProbe).
    func documentResized(_ document: NSView) {
        if let pending = addedAbove {
            if Date() < pending.until {
                let grown = document.frame.height - pending.height
                addedAbove = (document.frame.height, pending.until)
                // The conversation's growth takes in the pictures' as well.
                pictureChange = nil
                if abs(grown) > 0.5 { scroll(by: grown) }
                return
            }
            addedAbove = nil
        }
        if let change = pictureChange {
            pictureChange = nil
            if Date() < change.until { scroll(by: change.delta) }
        }
    }

    /// Moves the view down the conversation by this much (up, if negative), at once, as the
    /// reader scrolling would; SwiftUI follows.
    func scroll(by distance: CGFloat) {
        guard let scrollView else { return }
        let clip = scrollView.contentView
        var bounds = clip.bounds
        bounds.origin.y += distance
        clip.scroll(to: clip.constrainBoundsRect(bounds).origin)
        scrollView.reflectScrolledClipView(clip)
    }

    /// Scrolls AppKit's view to the end, as the reader dragging it there would.
    func scrollViewToEnd() {
        guard let scrollView, scrollView.documentView?.isFlipped == true else { return }
        let clip = scrollView.contentView
        clip.scroll(to: endOrigin(of: clip))
        scrollView.reflectScrolledClipView(clip)
    }

    /// Where the view's top sits with the end in view: the content's height, less what shows,
    /// plus the inset the composer takes at the foot.
    private func endOrigin(of clip: NSClipView) -> NSPoint {
        let height = scrollView?.documentView?.frame.height ?? 0
        let insets = scrollView?.contentInsets ?? NSEdgeInsetsZero
        return NSPoint(x: clip.bounds.origin.x, y: max(-insets.top, height - clip.bounds.height + insets.bottom))
    }
    /// The pending look at whether the newest message ended up in view; see `settleOnNewest`.
    var settleCheck: DispatchWorkItem?
    var viewport: CGFloat = 0
    /// What covers the top and bottom of the view: the pinned banner and the composer.
    var topInset: CGFloat = 0
    var bottomInset: CGFloat = 0

    /// Whether all of a row can be seen, clear of the banner and the composer. Rows are measured
    /// from just below the banner; the composer covers the foot of what is left.
    func isFullyVisible(_ id: String) -> Bool {
        guard let frame = rows[id] ?? nil else { return false }
        return frame.minY >= -1 && frame.maxY <= viewport - topInset - bottomInset + 1
    }
    /// The row being read and where its top was, from just before the messages re-wrapped.
    var heldRow: (id: String, top: CGFloat)?
    /// The row being read and where its top is, while reading older messages and not scrolling;
    /// see `keepReadingPlace`.
    var anchor: (id: String, top: CGFloat)?
    var anchorWork: DispatchWorkItem?
    /// When the content last changed height while reading older messages.
    var contentChanged = Date.distantPast
    /// When `heldRow` was taken: the reader's own scrolling after it wins over it.
    var heldSince = Date.distantPast
    /// Until when `heldRow` is where the room was left, as it opens there again.
    var returningUntil = Date.distantPast

    /// The row nearest the middle of the view, and where its top is: among the rows drawn, which
    /// callers pass, since one no longer drawn (as history arrives, those drawn can change) still
    /// has where it last was.
    func middleRow(among order: [String]) -> (id: String, top: CGFloat)? {
        let middle = viewport / 2
        var best: (id: String, top: CGFloat, distance: CGFloat)?
        for id in order {
            guard let frame = rows[id] ?? nil else { continue }
            let distance = abs(frame.midY - middle)
            if best == nil || distance < best!.distance { best = (id, frame.minY, distance) }
        }
        return best.map { ($0.id, $0.top) }
    }
}

/// A message being edited in the composer.
struct EditTarget: Equatable {
    let itemID: EventOrTransactionId
    let kind: MessageRow.EditKind
    /// The text the edit started from, as it was put in the composer.
    let text: String
    /// The message as it was, for the bar above the composer.
    let original: ReplyPreview
}

/// Fast-changing composer state (keystrokes, cursor movement, suggestion highlight, Send-button
/// hover), observed inside `ComposerHost` so typing never invalidates `TimelineView.body` or
/// rebuilds `conversationItems`.
@MainActor @Perceptible
private final class ComposerDraftState {
    var draft = ""
    var composedMentions: [ComposedMention] = []
    var suggestionIndex = 0
    var dismissedQuery: String?
    var selection: NSRange?
    var isHoveringSend = false
    @PerceptionIgnored var stashedDraft = StashedDraft()
    @PerceptionIgnored var restoredDraft: String?
}

/// Evaluates the composer inside its own SwiftUI observation scope so `ComposerDraftState`
/// mutations re-render only the composer bar.
private struct ComposerHost<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View { WithPerceptionTracking {
        content()
    } }
}

/// The composer's AppKit field, held without keeping it.
@MainActor
final class ComposerFieldRef {
    /// A text field; or, on macOS 12, its text view.
    weak var field: NSView?
    /// Laid out right behind the composer's field.
    let place = MenuAnchor()
    /// Where the cursor goes should the field, taking the keyboard before `until`, select all it
    /// holds; nil for the end.
    var cursor: (range: NSRange?, until: Date)?

    /// Whether a field is the composer's: the one that's where it is. What it says doesn't tell.
    /// The emoji picker's search field is as empty as a message not begun yet, and taken for the
    /// composer's, it was given the emoji picked, which went with the picker as it closed.
    func isComposers(_ field: NSView) -> Bool {
        guard let place = place.view, let window = place.window, field.window === window else { return false }
        return field.convert(field.bounds, to: nil).intersects(place.convert(place.bounds, to: nil))
    }

    /// How far a field in its place is from being laid out just as it is, to tell one from another
    /// that overlaps it; nil for a field elsewhere.
    func distance(to field: NSView) -> CGFloat? {
        guard isComposers(field), let place = place.view else { return nil }
        let (laidOut, own) = (field.convert(field.bounds, to: nil), place.convert(place.bounds, to: nil))
        return abs(laidOut.minX - own.minX) + abs(laidOut.maxX - own.maxX)
    }
}

/// What the composer held when an edit began.
struct StashedDraft {
    var text = ""
    var mentions: [ComposedMention] = []
    var reply: ReplyPreview?
    var images: [StagedImage] = []
    var files: [StagedFile] = []
}

/// A message on its way to other rooms: what it looks like, and what to send.
struct ForwardRequest: Identifiable {
    let id = UUID()
    let preview: ReplyPreview
    let content: RoomMessageEventContentWithoutRelation
}

/// A message's actions as its context menu, and the same for VoiceOver, which can't reach the
/// hover bar or the context menu. Built lazily so opening or scrolling a room doesn't allocate
/// every message's menu sections until the user right-clicks (or runs VoiceOver).
///
/// The VoiceOver actions only while VoiceOver is on: every row carrying its own accessibility
/// actions makes a room noticeably slower to open, for nobody's benefit otherwise.
private struct MessageActionsMenus: ViewModifier {
    let sections: () -> [[MessageMenuItem]]
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverIsOn

    func body(content: Content) -> some View { WithPerceptionTracking {
        let menu = content.contextMenu { WithPerceptionTracking { MessageContextMenu(sections: sections()) } }
        if voiceOverIsOn || DevHooks.accessibilityActions {
            let built = sections()
            menu
                .accessibilityElement(children: .contain)
                .compatAccessibilityActions(built.flatMap { $0 }.flatMap(\.accessibilityActions).map { item in
                    VoiceOverAction(item.title.replacingOccurrences(of: "…", with: ""), perform: item.action)
                })
        } else {
            menu
        }
    } }
}

/// What a room's main conversation shares beyond its own timeline.
struct RoomContext {
    /// The room's live timeline; a view around an older message stands in for it for a while.
    let live: RoomTimeline
    /// The room's pinned messages, while it has any.
    let pins: RoomTimeline?
    /// Which pinned message the banner shows; kept by the room, so it carries on across views.
    let pinIndex: Binding<Int>
    let showPinned: () -> Void
    /// Shows a message that isn't loaded, in a view of its own around it.
    let focus: (String) -> Void
    /// Shows the room's very start, from its first event on.
    let focusStart: (String) -> Void
    /// Back to the room as it is now.
    let returnToLive: () -> Void
    /// Whether the room has been marked unread while it is open.
    var isMarkedUnread = false
    /// Whether it has messages the user hasn't read.
    var hasUnread = false
    let markRead: () -> Void
    /// Opens the room's details beside it.
    var showInfo: (() -> Void)?
    /// Opens the list of the room's threads beside it.
    var showThreads: (() -> Void)?
}

/// Marks what's new as seen once its start has been in view for a moment, in front of the user;
/// and goes there when asked from the menu.
private struct NewMessagesWatch: ViewModifier {
    /// The room as it is now, whichever part of it this view shows; nil in a thread.
    let live: RoomTimeline?
    let isLive: Bool
    let isShown: Bool
    let place: NewLinePlace
    let isInFront: Bool
    let goToNew: () -> Void
    @State private var id = UUID()

    private struct Sight: Equatable {
        let first: String?
        let isSeen: Bool
    }

    func body(content: Content) -> some View { WithPerceptionTracking {
        content
            .task(id: Sight(first: live?.newMessages?.first, isSeen: isLive && place == .inView && isInFront)) {
                guard let live, isLive, place == .inView, isInFront, live.unseenNew?.first != nil else { return }
                // Not one only passed on the way elsewhere, or before the room has settled as it opens.
                try? await Task.sleep(seconds: 0.6)
                guard !Task.isCancelled else { return }
                live.markNewSeen()
            }
            .onChanged(of: live?.isAskedForNew, initial: true) { _, isAsked in
                if isAsked == true { goToNew() }
            }
            .onChanged(of: isShown, initial: true) { _, isShown in
                if let live { NewLine.OpenRoom.shared.shows(isShown ? live : nil, in: id) }
            }
            .onDisappear { NewLine.OpenRoom.shared.shows(nil, in: id) }
    } }
}

/// Goes to an end of the conversation when asked, or a page on (`ConversationKeys`), and says it's
/// here to be asked.
private struct ConversationKeysWatch: ViewModifier {
    /// The thread's, or the room's as it is now, whichever part of it this view shows.
    let timeline: RoomTimeline
    let isThread: Bool
    let field: ComposerFieldRef
    let isShown: Bool
    let page: (_ towardNewest: Bool) -> Void
    let go: (HistoryEnd) -> Void
    @State private var id = UUID()

    func body(content: Content) -> some View { WithPerceptionTracking {
        content
            // Also when this view has only just appeared, the room back from an older part of it.
            .onChanged(of: timeline.requestedEnd, initial: true) { _, end in
                guard let end else { return }
                timeline.requestedEnd = nil
                // After the view has settled on its newest message.
                DispatchQueue.main.async { go(end) }
            }
            .onChanged(of: isShown, initial: true) { _, isShown in
                let place = ConversationKeys.Place(id: id, isThread: isThread, field: field) { [weak timeline, page] key in
                    switch key {
                    case .end(let end): timeline?.requestedEnd = end
                    case .page(let towardNewest): page(towardNewest)
                    }
                }
                ConversationKeys.shared.shows(isShown ? place : nil, in: id)
            }
            .onDisappear { ConversationKeys.shared.shows(nil, in: id) }
    } }
}

/// Over the top of the conversation while the start of its history is looked for, once that has
/// taken a moment. Styled as the pill for new messages is.
private struct GoingToStartPill: View {
    var body: some View { WithPerceptionTracking {
        HStack(spacing: 6) {
            ProgressView().controlSize(.mini)
            Text("Going to the beginning…")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .fixedSize()
        .font(.callout.weight(.medium))
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.separator) }
        .padding(.top, 10)
        .padding(.horizontal, 16)
        .transition(.move(edge: .top).combined(with: .opacity))
    } }
}

/// The pill, once what's new has stayed out of view for a moment: a room opening is still
/// finding its place.
private struct NewMessagesPillPlace: View {
    let new: NewLine.Messages?
    /// Where they start is being looked for, which will say how many there are.
    let isLooking: Bool
    let isLoading: Bool
    let go: () -> Void
    let dismiss: () -> Void
    @State private var isDue = false

    private struct Wait: Equatable {
        let isNew: Bool
        let isLooking: Bool
    }

    var body: some View { WithPerceptionTracking {
        ZStack {
            if let new, isDue {
                NewMessagesPill(new: new, isLoading: isLoading, go: go, dismiss: dismiss)
                    .padding(.top, 10)
                    .padding(.horizontal, 16)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: new != nil && isDue)
        .task(id: Wait(isNew: new != nil, isLooking: isLooking && new?.first == nil)) {
            guard let new else { return isDue = false }
            guard !isDue else { return }
            try? await Task.sleep(seconds: isLooking && new.first == nil ? 1.5 : 0.4)
            if !Task.isCancelled { isDue = true }
        }
    } }
}

/// Over the top of the conversation while what's new in it starts further up: how much there is,
/// and the way there. Styled as Jump to Latest is.
private struct NewMessagesPill: View {
    let new: NewLine.Messages
    let isLoading: Bool
    let go: () -> Void
    let dismiss: () -> Void

    var body: some View { WithPerceptionTracking {
        HStack(spacing: 0) {
            Button(action: go) {
                HStack(spacing: 6) {
                    ZStack {
                        Image(systemName: "arrow.up")
                            .foregroundStyle(Color.accentColor)
                            .opacity(isLoading ? 0 : 1)
                        if isLoading { ProgressView().controlSize(.mini) }
                    }
                    Text(title).monospacedDigit()
                }
                .padding(.leading, 12)
                .padding(.trailing, 8)
                .padding(.vertical, 7)
                .contentShape(Rectangle())
            }
            .help("Go to the first one (⌘J)")
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
            }
            .padding(.trailing, 4)
            .help("Dismiss")
            .accessibilityLabel("Dismiss")
        }
        .buttonStyle(.plain)
        .fixedSize()
        .font(.callout.weight(.medium))
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.separator) }
    } }

    private var title: String {
        // Where they start isn't loaded, nor so how many there are.
        guard new.first != nil else { return "New messages" }
        return new.count == 1 ? "1 new message" : "\(new.count.formatted()) new messages"
    }
}

/// Over the top of the conversation while threads have replies you haven't seen: who replied
/// and to what, or how many threads, for several. Styled as Jump to Latest is.
private struct NewThreadRepliesPill: View {
    let threads: [ThreadListEntry]
    let open: () -> Void

    var body: some View { WithPerceptionTracking {
        Button(action: open) {
            HStack(spacing: 6) {
                Image(systemName: Symbols.threads)
                    .foregroundStyle(Color.accentColor)
                Text(title)
                    .layoutPriority(1)
                if threads.count == 1 {
                    Text(threads[0].preview)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: 240, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .lineLimit(1)
            .truncationMode(.tail)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay { Capsule().strokeBorder(.separator) }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(threads.count == 1 ? "Open the thread" : "Show the room’s threads")
        .accessibilityLabel(threads.count == 1 ? "\(title): \(threads[0].preview)" : title)
    } }

    private var title: String {
        guard threads.count == 1 else { return "New replies in \(threads.count) threads" }
        return "\(threads[0].latestReplierName ?? "Someone") replied in a thread"
    }
}

/// Along the top of a room the user has marked unread while in it: what that means, and the
/// way back. Without it the only sign is a dot in the room list, easily missed, and nothing
/// says why read receipts have stopped going out for messages plainly on screen.
private struct MarkedUnreadBar: View {
    let markRead: () -> Void

    var body: some View { WithPerceptionTracking {
        HStack(spacing: 8) {
            Circle()
                .fill(Color.accentColor)
                .frame(width: 8, height: 8)
            Text("Marked as unread")
                .fontWeight(.semibold)
                .layoutPriority(1)
            Text("Read receipts are paused until you come back to it.")
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            Button("Mark as Read", action: markRead)
                .controlSize(.small)
                .help("Mark this room read (⇧⌘U)")
        }
        .font(.callout)
        .padding(.leading, 16)
        .padding(.trailing, 14)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity)
        .background(Color.accentColor.opacity(0.08))
        .background(.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 1) }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Mark as Read", markRead)
    } }
}

extension MessageView {
    /// A file sent in a message: a video macOS can play, played in place, or a tile to open.
    @ViewBuilder func attachedFile(_ file: FileAttachment) -> some View {
        let cancel: (() -> Void)? = message.sendState == nil ? nil : {
            Task { await timeline.discard(message.itemID) }
        }
        if file.video != nil, isMediaHidden {
            HiddenMediaTile(kind: .video) { setMediaHidden(false) }
        } else if let video = file.video, file.isPlayableVideo, file.media != nil || video.localURL != nil {
            VideoMessageView(id: message.eventID ?? file.media?.url ?? file.filename, file: file,
                             video: video, media: media, owner: timeline, sendState: message.sendState,
                             uploadProgress: message.uploadProgress, cancelUpload: cancel)
        } else {
            FileMessageView(file: file, media: media, sendState: message.sendState,
                            uploadProgress: message.uploadProgress, cancelUpload: cancel)
        }
    }
}

/// The message field's lines laid out at the field's own width. SwiftUI gives the editor of a
/// field that grows to more lines (as the message field does) a text container wider than the
/// editor, by as much as the field is in from the start of its row: here the lock before it and
/// its gap, 20 points. The end of a long line was laid out past the field's edge and cut off,
/// under the emoji button. Put right as the field takes the keyboard (its cursor followed from
/// then on), and again whenever it changes size, after SwiftUI has laid it out.
@MainActor
enum ComposerWrapWidth {
    private static let watched = NSHashTable<NSTextView>.weakObjects()

    static func keep(_ editor: NSTextView) {
        fit(editor)
        guard !watched.contains(editor) else { return }
        watched.add(editor)
        editor.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: editor,
                                               queue: .main) { [weak editor] _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { editor.map(fit) } }
        }
    }

    private static func fit(_ editor: NSTextView) {
        let width = editor.bounds.width
        guard let container = editor.textContainer, width > 0, abs(container.size.width - width) > 0.5 else { return }
        container.size = NSSize(width: width, height: container.size.height)
    }
}

/// The message field's rounded box, which the recording bar and the recording waiting to be
/// sent take over in turn, one line high as the field is with one line in it.
private struct ComposerField: ViewModifier {
    /// A line of the field's text.
    static let line = ceil(NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: NSFont.systemFontSize)))
    /// The field with one line in it: the line, and the padding above and below.
    static let oneLine = line + 14

    func body(content: Content) -> some View { WithPerceptionTracking {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(.separator) }
    } }
}

/// Return sends a voice message from the composer, and Escape deletes it, as they would a
/// message typed there.
private struct VoiceKeys: ViewModifier {
    let focus: FocusState<Bool>.Binding
    let send: () -> Void
    let escape: () -> Void

    func body(content: Content) -> some View { WithPerceptionTracking {
        content
            .focusable()
            .noFocusEffect()
            .focused(focus)
            .onKeyDown(.return, focused: focus.wrappedValue) { _ in
                send()
                return .handled
            }
            .onKeyDown(.escape, focused: focus.wrappedValue) { _ in
                escape()
                return .handled
            }
    } }
}
