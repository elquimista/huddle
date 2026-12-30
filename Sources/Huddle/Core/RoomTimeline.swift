import AppKit
import Foundation
import MatrixRustSDK
import Perception

struct TimelineRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case message(MessageRow)
        case notice(String)
        case dateDivider(Date)
        /// The "New" line; in the IRC layout, with the day that starts there on it (`IRCLine.items`).
        case readMarker(day: Date? = nil)
    }

    let id: String
    var kind: Kind
    /// When what a notice says happened.
    var noticeDate: Date?

    /// The server's ID for the message in this row, if it is one that has been sent.
    var eventID: String? {
        if case .message(let message) = kind { return message.eventID }
        return nil
    }

    var isMessage: Bool {
        if case .message = kind { return true }
        return false
    }

    var message: MessageRow? {
        if case .message(let message) = kind { return message }
        return nil
    }

    var messageDate: Date? {
        if case .message(let message) = kind { return message.date }
        return nil
    }
}

struct MessageRow: Equatable {
    enum Body: Equatable {
        case text(String)
        case emote(String)
        case image(ImageAttachment)
        case audio(AudioAttachment)
        /// A document, archive, video or other file, shown as a tile to open or save.
        case file(FileAttachment)
        case attachment(icon: String, name: String)
        /// Not decrypted: waiting for its keys (nil), or never to be, and why.
        case undecryptable(String?)
        case redacted
        case unsupported(String)
    }

    enum SendState: Equatable {
        /// Queued behind another attachment that is still uploading.
        case waiting
        case sending
        case failed
    }

    enum Delivery: Equatable { case sending, sent, read }

    struct RawReceipt: Equatable {
        var userID: String
        var date: Date?
    }

    struct Reader: Equatable, Identifiable {
        let id: String
        var name: String
        var avatarURL: String?
        var date: Date?
        /// Where messages on one row share their receipts: what they've read up to, when it isn't the
        /// last of them.
        var upTo: String?
    }

    struct ReactionChip: Equatable, Identifiable {
        var key: String
        var count: Int
        var isOwn: Bool
        /// Everyone who reacted this way, earliest first.
        var senders: [String] = []
        /// Who added this reaction most recently, and when.
        var latestSender: String?
        var latestDate: Date?
        var id: String { key }
    }

    var itemID: EventOrTransactionId
    /// The server's event ID, once the message has been sent. Threads hang off this.
    var eventID: String? {
        if case .eventId(let id) = itemID { return id }
        return nil
    }
    var sender: String
    var senderName: String
    var senderAvatarURL: String?
    var isOwn: Bool
    var date: Date
    var body: Body
    var isEdited = false
    /// Whether the SDK will let this account change the message: its own text, or a caption.
    var isEditable = false
    /// Whether the message is one of the room's pinned messages.
    var isPinned = false
    var reactions: [ReactionChip] = []
    var sendState: SendState?
    /// Present on a message that has thread replies.
    var thread: ThreadInfo?
    /// A reply in a thread: its root message's event ID.
    var threadRootID: String?
    /// Read receipts placed on this message, as the SDK reports them. Resolved into `readers`.
    var receipts: [RawReceipt] = []

    /// Those of the people whose faces go beside it, of the receipts it has: not its sender's. That
    /// they've read what they wrote goes without saying, and in the IRC layout, where yours can be
    /// beside it on its row, it would look as if they'd read yours.
    func shownReceipts(_ receipts: [RawReceipt]) -> [RawReceipt] {
        receipts.filter { $0.userID != sender }
    }
    /// The sender's HTML formatting for a text message, if their client sent any.
    var html: String?
    var mentionsRoom = false
    /// The names of the people it mentions, as known when the row was made (blank where not
    /// yet): a name learned makes the row a different one, so its pills are drawn again with it.
    var mentionedNames: [String] = []
    /// The message this one answers, if it is a reply.
    var replyTo: ReplyPreview?
    /// While an attachment is being sent: how much has been uploaded, from 0 to 1, if known.
    var uploadProgress: Double?
    /// A doubt about who really sent it, in an encrypted room: from a device its owner hasn't
    /// verified, say. Nil when there's nothing to say.
    var shield: Shield?
    /// Why it couldn't be sent, when the SDK says something worth passing on.
    var sendFailure: String?
    /// For an image waiting its turn to upload: the picture to show, since there is nothing
    /// to load yet.
    var localPreview: NSImage?
    /// Group rooms: other people whose latest read message is this one, most recent first.
    var readers: [Reader] = []
    /// Your own messages: how far this one has got. Nil when no indicator should show.
    var delivery: Delivery?
    /// For a read message: when it is known to have been read. Exact if the receipt sits on
    /// this message; otherwise the time of the later receipt or reply that covers it.
    var readDate: Date?
    var readDateIsExact = false
    /// False when this message continues a run from the same sender.
    var showsHeader = true
    /// False when the next message continues this one's run: the bubble layout puts the
    /// sender's avatar, and a bubble's tail, on the last of a run.
    var endsRun = true
    /// The first message after a quarter of an hour or more without any: the bubble layout
    /// says the time above it.
    var startsAfterPause = true
}

/// Summary of the thread hanging off a message, shown under it in the room.
struct ThreadInfo: Equatable {
    var replyCount: Int
    /// Someone else has replied since you last looked at this thread or read the room.
    var hasNewReplies = false
    var latestSender: String?
    var latestSenderName: String?
    var latestSenderAvatarURL: String?
    var latestDate: Date?

    init?(_ summary: ThreadSummary?) {
        guard let summary, summary.numReplies() > 0 else { return nil }
        replyCount = Int(summary.numReplies())
        if case .ready(_, let sender, let profile, let timestamp, _) = summary.latestEvent() {
            latestSender = sender
            latestSenderName = profile.name(fallback: sender)
            latestSenderAvatarURL = profile.avatarURL
            latestDate = Date(matrixTimestamp: timestamp)
        }
    }
}

/// Equatable wrapper around the SDK's reference-typed media source, keeping what's asked of it
/// on every redraw and comparison so those don't cross into the SDK each time.
struct MediaRef: Equatable {
    let source: MediaSource
    let url: String
    let isEncrypted: Bool

    init(source: MediaSource) {
        self.source = source
        url = source.url()
        isEncrypted = source.toJson().contains("\"key\"")
    }

    static func == (lhs: MediaRef, rhs: MediaRef) -> Bool { lhs.url == rhs.url }
}

/// Live, paginated view of one room's events, or of a single thread within it.
/// A reaction newer than a room's newest message, worded for the room list.
struct ReactionPreview: Equatable {
    var text: String
    var date: Date

    /// The newest reaction among these messages, if it came after the newest of them. Found
    /// first, then worded: wording one means formatting the message it's on.
    @MainActor
    static func newest(in rows: [TimelineRow], ownUserID: String, name: @escaping (String) -> String?) -> ReactionPreview? {
        var newest: (message: MessageRow, reaction: MessageRow.ReactionChip, sender: String, date: Date)?
        var lastMessageDate = Date.distantPast
        for row in rows {
            guard case .message(let message) = row.kind else { continue }
            lastMessageDate = max(lastMessageDate, message.date)
            for reaction in message.reactions {
                guard let sender = reaction.latestSender, let date = reaction.latestDate,
                      date > (newest?.date ?? .distantPast) else { continue }
                newest = (message, reaction, sender, date)
            }
        }
        guard let (message, reaction, sender, date) = newest, date > lastMessageDate else { return nil }
        let target: String
        switch message.body {
        case .text(let text), .emote(let text):
            let plain = MessageFormatter.plainText(
                text: text, formatted: message.html.map { FormattedBody(format: .html, body: $0) }, contactName: name)
            target = "“\(plain.prefix(60))”"
        case .image(let image) where image.isSticker:
            let name = AttachmentText.stickerName(image.filename)
            // Its name first, where a narrow row still shows it.
            target = name.isEmpty ? "a sticker" : "the \(name) sticker"
        case .image(let image): target = image.filename.isEmpty ? "an image" : image.filename
        case .audio(let audio): target = audio.isVoice ? "a voice message" : audio.filename
        case .file(let file): target = file.filename
        case .attachment(_, let name): target = name
        default: target = "a message"
        }
        let who = sender == ownUserID ? "You" : (name(sender) ?? sender.matrixLocalpart)
        let what = reaction.key.hasPrefix("mxc://") ? "with a custom emoji" : reaction.key
        return ReactionPreview(text: "\(who) reacted \(what) to \(target)", date: date)
    }
}

extension String {
    /// "alice" from "@alice:example.org".
    var matrixLocalpart: String {
        guard hasPrefix("@"), let colon = firstIndex(of: ":") else { return self }
        return String(self[index(after: startIndex)..<colon])
    }

    /// "example.org" from "@alice:example.org": the server, with any port.
    var matrixServer: String {
        guard let colon = firstIndex(of: ":") else { return self }
        return String(self[index(after: colon)...])
    }
}

/// Where a room was left, scrolled up through its history: the message nearest the middle of
/// the view, and how far down the view its top was.
struct ReadingSpot: Equatable {
    let eventID: String
    let top: CGFloat
}

@MainActor @Perceptible
final class RoomTimeline {
    let room: Room
    let roomID: String
    /// What's been opened in its messages (spoilers, sections, code), kept while the timeline is.
    let openings = MessageOpenings()
    /// Set for a thread's timeline: the root message's event ID.
    let threadRoot: String?
    /// True for the timeline of the room's pinned messages, which is only read, never sent to.
    let isPinnedList: Bool
    /// True for the timeline of the room's pictures, videos, audio and files, thread replies
    /// among them (`MediaListView`): only read, never sent to.
    let isMediaList: Bool
    /// Set for a timeline around one message far back in the room, opened to show it without
    /// loading everything since: that message's event ID.
    let focusedEvent: String?
    /// Whether that's the first there is, for a view that opens at the very start of the room.
    let isAtStart: Bool
    /// The room's own conversation as it is now, rather than a thread, the pinned messages, or
    /// a stretch around an older message.
    var isLive: Bool { threadRoot == nil && !isPinnedList && !isMediaList && focusedEvent == nil }
    /// Focused timeline only: whether there are newer messages still to load before the present.
    private(set) var hasMoreNewer = true
    /// Focused timeline only: counts finished requests for newer messages.
    private(set) var newerRequests = 0
    @PerceptionIgnored private var isPaginatingForwards = false
    /// Set when the user marks the room unread while it is open: it stays unread (nothing is
    /// marked read, here or on leaving) until it is opened again or they write in it.
    @PerceptionIgnored var holdsUnread = false
    /// Since when the user has been watching the end of the conversation: it's in front of them,
    /// following its newest message. Nil while they aren't.
    @PerceptionIgnored private var watchedSince: Date?
    @PerceptionIgnored private var newLine = NewLine()
    /// The event the account has read the room up to (`m.fully_read`). Around an older message, had
    /// read it up to as it was opened: going there from the newest message reads the room.
    @PerceptionIgnored private(set) var fullyReadEventID: String?

    /// What's new to the user in the room, under its "New" line.
    private(set) var newMessages: NewLine.Messages?
    /// The first message of those the user has been to the start of, or doesn't care to be taken to.
    private(set) var newMessagesSeen: NewLine.Messages?
    /// Whether the room had unread messages as it was opened; until the message it was read up to
    /// turns out to be loaded, which says where they start.
    @PerceptionIgnored private var hasUnreadBeforeLoaded = false
    /// Where the event read up to is, when the SDK's marker is here without it. The SDK holds more
    /// messages than it has told of, and its marker can be among those told of, too low, before the
    /// event it belongs under is: then it's no use. It is where the event isn't one that shows (a
    /// reaction, say).
    private enum ReadEvent: Equatable { case above(String?), notShown(String?) }
    @PerceptionIgnored private var readEvent: ReadEvent?
    @PerceptionIgnored private var isLookingForReadEvent = false
    @PerceptionIgnored private var hasLookedForNew = false
    /// Where the unread messages start is being looked for, up the history, as the room opens.
    private(set) var isLookingForNew = false
    /// Whether it's known where in the loaded messages the room has been read up to.
    @PerceptionIgnored private var hasReadEvent = false

    /// What's new that the user hasn't been to the start of.
    var unseenNew: NewLine.Messages? {
        if let newMessagesSeen, newMessagesSeen.first == newMessages?.first { return nil }
        return newMessages
    }

    func markNewSeen() { newMessagesSeen = newMessages }

    /// The room has come up on screen, with unread messages.
    func openedUnread() {
        guard isLive, !hasReadEvent else { return }
        hasUnreadBeforeLoaded = true
        hasLookedForNew = false
        // Not the ones dismissed on an earlier visit, whose start wasn't loaded either.
        if newMessagesSeen?.first == nil { newMessagesSeen = nil }
        updateNewMessages()
        Task { await askForReadEvent() }
    }

    /// Asks which event the room has been read up to: the room's news doesn't always say when it
    /// changes, or as it first comes, for a room just joined.
    private func askForReadEvent() async {
        guard let info = try? await room.roomInfo() else { return }
        apply(info)
    }

    private func lookForReadEvent() {
        guard !isLookingForReadEvent else { return }
        isLookingForReadEvent = true
        Task {
            await askForReadEvent()
            let id = fullyReadEventID
            var isAbove = false
            if let id, let timeline { isAbove = (try? await timeline.getEventTimelineItemByEventId(eventId: id)) != nil }
            isLookingForReadEvent = false
            readEvent = isAbove ? .above(id) : .notShown(id)
            rebuildRows()
        }
    }

    private func updateNewMessages() {
        guard isLive else { return }
        var new = NewLine.messages(in: rows)
        if hasReadEvent {
            hasUnreadBeforeLoaded = false
        } else if new == nil, hasUnreadBeforeLoaded, fullyReadEventID != nil, hasMoreHistory, timeline != nil,
                  rows.contains(where: \.isMessage) {
            new = .init(first: nil, count: rows.count { $0.message?.isOwn == false })
        }
        // Dismissed before where they start was known: it's the same ones.
        if let seen = newMessagesSeen, seen.first == nil, new?.first != nil { newMessagesSeen = new }
        if new != newMessages { newMessages = new }
        // Looked for as the room opens, so it can be said how many there are, and going there
        // takes no wait; as far as it takes no time to speak of.
        if let unseenNew, unseenNew.first == nil, !hasLookedForNew {
            hasLookedForNew = true
            isLookingForNew = true
            Task {
                _ = await loadToNew(within: 150, quietly: true)
                isLookingForNew = false
            }
        }
    }

    /// Loads older messages until those new to the user start, if that's within so many.
    func loadToNew(within limit: Int = 500, quietly: Bool = false) async -> Bool {
        let before = rows.count
        // A page can bring only a few: the SDK's own store gives them as it has them.
        var requests = limit / 10
        while newMessages != nil, newMessages?.first == nil, hasMoreHistory, rows.count - before < limit, requests > 0 {
            guard !isPaginating else {
                // Something else is loading a page: not another as well.
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            requests -= 1
            let count = rows.count
            guard await loadOlder(quietly: quietly) else { break }
            // What was loaded reaches `rows` through the update stream, a moment later and a few
            // dozen at a time (if there's anything in it that shows): all of it, before asking for
            // more.
            var last = count
            for _ in 0..<20 {
                try? await Task.sleep(for: .milliseconds(50))
                if newMessages?.first != nil || rows.count == last && last != count { break }
                last = rows.count
            }
        }
        return newMessages?.first != nil
    }

    /// Whether the user is watching the end of the conversation, so what arrives isn't "New".
    func setWatched(_ isWatched: Bool) {
        watchedSince = isWatched ? watchedSince ?? .now : nil
    }
    /// Changes whenever a name is learned, so text naming people by their ID is drawn again.
    @PerceptionIgnored private(set) var nameVersion = 0
    /// Goes up whenever `rows` or `typists` are rebuilt, so the conversation table can skip `O(N)`
    /// structural equality diffs when SwiftUI re-evaluates the surrounding view for other reasons.
    @PerceptionIgnored private(set) var rowsRevision = 0
    @PerceptionIgnored private(set) var typistsRevision = 0
    @PerceptionIgnored private var profileRebuildTask: Task<Void, Never>?
    /// When this account is to be reminded of its messages, by event ID (Reminders.swift), and
    /// those whose reminders are due: a reminder coming due changes no time, so this says so.
    var reminders: [String: Date] = [:]
    var dueReminders: Set<String> = []
    /// Messages whose pictures are hidden on this Mac, by event ID (HiddenMedia.swift).
    var hiddenMedia: Set<String> = []
    /// Its messages whose link preview is hidden on this Mac, by event ID (HiddenMedia.swift).
    var hiddenPreviews: Set<String> = []
    /// The room's pinned messages, by event ID, in the order they were pinned (oldest first).
    private(set) var pinnedEventIDs: [String] = []
    /// What this account may do to messages here.
    private(set) var permissions = TimelinePermissions()
    /// Whether the room is encrypted; if not, whether it's public, where that's usual.
    private(set) var encryption: RoomEncryption = .unknown
    /// A message another view wants this one to go to and light up, such as one picked from
    /// the pinned messages in the side panel. Cleared once it has been dealt with.
    var requestedJump: String?
    /// The way to what's new, asked for from the menu. Cleared once it has been dealt with.
    var isAskedForNew = false
    /// An end of its history to go to (Home, End). Cleared once it has been dealt with.
    var requestedEnd: HistoryEnd?
    /// Where a view of this timeline opens instead of at the newest message: where the room
    /// was left, up its history. The view takes it as it opens.
    @PerceptionIgnored var returnSpot: ReadingSpot?
    /// Called just before older messages are put above the oldest one (`prependCount`), for
    /// the view to get ready to hold its place as they are laid out.
    @PerceptionIgnored var willAddAbove: (() -> Void)?
    private(set) var rows: [TimelineRow] = [] {
        didSet { rowsRevision += 1 }
    }
    private(set) var isLoading = true
    private(set) var hasMoreHistory = true
    private(set) var isPaginating = false
    /// Counts finished history requests, so the view can ask again while its spinner is visible.
    private(set) var historyRequests = 0
    /// Set whenever older messages are inserted above `prependAnchorID`.
    private(set) var prependCount = 0
    private(set) var prependAnchorID: String?
    private(set) var error: String?

    @PerceptionIgnored private var timeline: Timeline?
    @PerceptionIgnored private var items: [TimelineItem] = []
    @PerceptionIgnored private var listenerHandle: TaskHandle?
    @PerceptionIgnored private var updatesTask: Task<Void, Never>?
    @PerceptionIgnored private(set) var ownUserID: String
    /// Room timeline only. When you had last marked the room read, as of opening it: how far
    /// down the list of threads their latest replies' dates are looked up.
    @PerceptionIgnored private var unreadHorizon: Date?
    /// Live room timeline only. Threads with replies from someone else you haven't read, by
    /// root event ID: what your read receipts say (`ThreadActivity`, set by the account).
    var unreadThreadRoots: Set<String> = [] {
        didSet {
            guard unreadThreadRoots != oldValue, isLive else { return }
            rebuildRows()
            refreshNewThreads()
        }
    }
    /// Live room timeline only. The room's threads, most recently active first, followed so a
    /// reply to one whose root is far back, or not loaded at all, is known about.
    @PerceptionIgnored private var threadActivity: RoomThreadList?
    /// Live room timeline only. Those of the room's threads with replies you haven't read, as
    /// listed, most recently active first.
    private(set) var newThreads: [ThreadListEntry] = []
    /// Everyone else in the room, for mention suggestions. Empty until `loadMembers()`.
    private(set) var members: [MentionCandidate] = []
    @PerceptionIgnored private var membersRequested = false
    @PerceptionIgnored private var requestedReplyDetails: Set<String> = []
    @PerceptionIgnored private var imageQueue: [QueuedImage] = []
    @PerceptionIgnored private var imageQueueTask: Task<Void, Never>?
    /// The queued image just given to the SDK, and which unsent image rows existed before it.
    @PerceptionIgnored private var handover: (id: UUID, before: Set<String>)?
    /// Told each time this timeline's room or thread has been marked read here.
    @PerceptionIgnored var onRead: (() -> Void)?
    @PerceptionIgnored var onLatestReaction: ((ReactionPreview?) -> Void)?
    @PerceptionIgnored private var latestReaction: ReactionPreview?
    /// A two-person direct chat shows ticks on your messages; other rooms show who has read.
    @PerceptionIgnored private(set) var isOneToOne = false
    /// Whether the account files this room as a direct chat with this person alone, rather than
    /// it being a group with one other person left (DirectChats). Nil: taken to be.
    @PerceptionIgnored var isFiledAlone: ((String) -> Bool)?
    /// Just two people in the room, direct chat or not: a call there is one person calling the other.
    @PerceptionIgnored private var hasTwoPeople = false
    /// One-to-one calls' events met so far, by event ID: read once each from the event itself.
    @PerceptionIgnored private var callEvents: [String: CallEvent] = [:]
    /// Names and avatars for read receipts, learned from messages and fetched for the rest.
    @PerceptionIgnored private var profiles: [String: (name: String, avatarURL: String?)] = [:]
    @PerceptionIgnored private var requestedProfiles: Set<String> = []
    /// People mentioned whose names have been asked of the room (`requestMentionedName`).
    @PerceptionIgnored private var requestedMentionNames: Set<String> = []
    @PerceptionIgnored private var infoHandle: TaskHandle?
    @PerceptionIgnored private var infoTask: Task<Void, Never>?
    /// Room timeline only: members whose identity changed, as the room's identity stream says.
    private(set) var identityWarnings: [IdentityWarning] = []
    @PerceptionIgnored private var identityStates: [String: IdentityState] = [:]
    @PerceptionIgnored private var identityHandle: TaskHandle?
    @PerceptionIgnored private var identityTask: Task<Void, Never>?
    /// Told of each change to a member's identity, so what is known of who is verified follows.
    @PerceptionIgnored var onIdentityChanges: (([IdentityStatusChange]) -> Void)?
    /// Room timeline only: who else is writing a message here now, as the account hears it.
    private(set) var typists: [Typist] = [] {
        didSet { typistsRevision += 1 }
    }
    @PerceptionIgnored private var typingUserIDs: [String] = []
    /// While this account is said to be typing here: when the user last typed.
    @PerceptionIgnored private var lastKeystroke: Date?
    /// Keeps saying this account is typing, until the user stops.
    @PerceptionIgnored private var typingKeeper: Task<Void, Never>?
    /// Whether the account shares when it's typing. Nothing is said until the account says so.
    @PerceptionIgnored var sharesTyping: () -> Bool = { false }
    /// The effect to play over the conversation, as a message brings one (ChatEffects.swift).
    var effectToPlay: PlayedEffect?
    /// The messages looked at for effects (nil until the first are in, which bring none), and
    /// when that was: only those that arrive as the room is open bring one.
    @PerceptionIgnored private var effectsSeen: Set<String>?
    @PerceptionIgnored private var effectsFrom = Date()
    /// Whether what's typed is written in Markdown (ElementPreferences.swift).
    @PerceptionIgnored var usesMarkdown: () -> Bool = { true }
    /// The typing notices sent so far, each after the one before, so the room hears them in order.
    @PerceptionIgnored private var typingNotice: Task<Void, Never>?

    init(room: Room, threadRoot: String? = nil, isPinnedList: Bool = false, isMediaList: Bool = false,
         focusedOn focusedEvent: String? = nil, isAtStart: Bool = false) {
        self.room = room
        roomID = room.id()
        ownSide = OwnSide(known: OwnSides.shared.isLeft(in: room.id()))
        putsOwnAtLeft = ownSide.isLeft
        nameColumn = NameColumnFit(start: IRCNameWidths.shared.longestName(in: room.id()), own: room.ownUserId())
        self.threadRoot = threadRoot
        self.isPinnedList = isPinnedList
        self.isMediaList = isMediaList
        self.focusedEvent = focusedEvent
        self.isAtStart = isAtStart
        ownUserID = room.ownUserId()
        updatesTask = Task { [weak self] in await self?.run() }
        infoTask = Task { [weak self] in await self?.followRoomInfo() }
        if isLive { identityTask = Task { [weak self] in await self?.followIdentityChanges() } }
    }

    private var hasReadToEnd = false

    func stop() {
        imageQueueTask?.cancel()
        profileRebuildTask?.cancel()
        profileRebuildTask = nil
        updatesTask?.cancel()
        listenerHandle?.cancel()
        infoTask?.cancel()
        infoHandle?.cancel()
        identityTask?.cancel()
        identityHandle?.cancel()
        typingKeeper?.cancel()
        threadActivity?.stop()
    }

    /// Follows the members whose identity changed since it was first seen, or since they were
    /// verified. The first update is how things stand; later ones change single members.
    private func followIdentityChanges() async {
        let (stream, continuation) = AsyncStream.makeStream(of: [IdentityStatusChange].self)
        guard let handle = try? await room.subscribeToIdentityStatusChanges(
            listener: IdentityChangeObserver { continuation.yield($0) }) else { return }
        identityHandle = handle
        var isFirst = true
        for await changes in stream {
            guard !Task.isCancelled else { break }
            for change in changes { identityStates[change.userId] = change.changedTo }
            updateIdentityWarnings()
            onIdentityChanges?(changes)
            // After how things stood: what messages are marked with (a device its owner hasn't
            // verified, say) may have changed.
            if !isFirst {
                trustVersion += 1
                rebuildRows()
            }
            isFirst = false
        }
    }

    private func updateIdentityWarnings() {
        identityWarnings = identityStates.compactMap { userID, state -> IdentityWarning? in
            switch state {
            case .pinViolation: IdentityWarning(userID: userID, name: displayName(for: userID), wasVerified: false)
            case .verificationViolation: IdentityWarning(userID: userID, name: displayName(for: userID), wasVerified: true)
            case .pinned, .verified: nil
            }
        }
        // The ones that undo a verification first, then by name.
        .sorted { ($0.wasVerified ? 0 : 1, $0.name) < ($1.wasVerified ? 0 : 1, $1.name) }
    }

    /// Who else is typing here, from the account, which follows every room.
    func setTypingUserIDs(_ userIDs: [String]) {
        typingUserIDs = userIDs
        updateTypists()
    }

    private func updateTypists() {
        let typists = typingUserIDs.map { userID in
            Typist(userID: userID, name: displayName(for: userID), avatarURL: profiles[userID]?.avatarURL)
        }
        if typists != self.typists {
            self.typists = typists
        }
    }

    /// Tells the room whether this account is writing a message (for each keystroke, or when
    /// the message is sent or cleared), if the user shares that.
    func setTyping(_ isTyping: Bool) {
        if isTyping {
            guard sharesTyping(), !isPinnedList, !isMediaList else { return }
            lastKeystroke = .now
            if typingKeeper == nil { typingKeeper = Task { [weak self] in await self?.keepTyping() } }
        } else if let keeper = typingKeeper {
            keeper.cancel()
            typingKeeper = nil
            lastKeystroke = nil
            sendTypingNotice(false)
        }
    }

    /// The room forgets that someone is typing after four seconds, and the SDK says it again
    /// only once three have passed: so it's said every 3.4 seconds, without gaps, until the user
    /// has stopped for a few seconds; then that they stopped.
    private func keepTyping() async {
        while !Task.isCancelled, sharesTyping(),
              let last = lastKeystroke, Date.now.timeIntervalSince(last) < 4 {
            sendTypingNotice(true)
            try? await Task.sleep(for: .seconds(3.4))
        }
        guard !Task.isCancelled else { return }
        typingKeeper = nil
        lastKeystroke = nil
        sendTypingNotice(false)
    }

    private func sendTypingNotice(_ isTyping: Bool) {
        let previous = typingNotice
        typingNotice = Task { [room] in
            await previous?.value
            try? await room.typingNotice(isTyping: isTyping)
        }
    }

    /// Keeps the pinned messages and this account's permissions up to date.
    private func followRoomInfo() async {
        if let info = try? await room.roomInfo() { apply(info) }
        let (stream, continuation) = AsyncStream.makeStream(of: RoomInfo.self)
        infoHandle = room.subscribeToRoomInfoUpdates(listener: RoomInfoObserver { continuation.yield($0) })
        for await info in stream {
            guard !Task.isCancelled else { break }
            apply(info)
        }
    }

    private func apply(_ info: RoomInfo) {
        let encryption: RoomEncryption = switch info.encryptionState {
        case .encrypted: .encrypted
        case .notEncrypted: .notEncrypted(isPublic: info.isPublic == true)
        case .unknown: .unknown
        }
        if encryption != self.encryption { self.encryption = encryption }
        let permissions = info.powerLevels.map(TimelinePermissions.init) ?? self.permissions
        var readUpTo = fullyReadEventID
        if isLive || focusedEvent != nil && readUpTo == nil { readUpTo = info.fullyReadEventId }
        guard info.pinnedEventIds != pinnedEventIDs || permissions != self.permissions
            || readUpTo != fullyReadEventID else { return }
        pinnedEventIDs = info.pinnedEventIds
        fullyReadEventID = readUpTo
        self.permissions = permissions
        rebuildRows()
    }

    private func run() async {
        do {
            // The room's own timeline leaves thread replies out; a thread's timeline is its root
            // message followed by its replies, and sends into that thread.
            let focus: TimelineFocus
            if isPinnedList {
                focus = .pinnedEvents
            } else if isMediaList {
                // Thread replies' too: everything sent in the room.
                focus = .live(hideThreadedEvents: false)
            } else if let focusedEvent {
                focus = .event(eventId: focusedEvent, numContextEvents: 40,
                               threadMode: .automatic(hideThreadedEvents: true))
            } else {
                focus = threadRoot.map { .thread(rootEventId: $0) } ?? .live(hideThreadedEvents: true)
            }
            let timeline = try await room.timelineWithConfiguration(configuration: TimelineConfiguration(
                focus: focus,
                filter: isMediaList ? .onlyMessage(types: [.image, .video, .audio, .file]) : .all,
                internalIdPrefix: nil,
                dateDividerMode: .daily,
                trackReadReceipts: .messageLikeEvents,
                reportUtds: false))
            self.timeline = timeline
            let (stream, continuation) = AsyncStream.makeStream(of: [TimelineDiff].self)
            listenerHandle = await timeline.addListener(listener: TimelineDiffListener { continuation.yield($0) })
            if isLive {
                unreadHorizon = await lastReadTime()
                followThreads()
            }
            let isDirect = await room.isDirect()
            isOneToOne = isDirect && room.activeMembersCount() <= 2
            // A group with one other person left still names who wrote what (DirectChats).
            if isOneToOne, let isFiledAlone, let info = try? await room.roomInfo(),
               DirectChats.isGroupWithOneLeft(isDirect: true, isInvite: info.membership == .invited,
                                              heroIDs: info.heroes.map(\.userId), isFiledAlone: isFiledAlone) {
                isOneToOne = false
            }
            hasTwoPeople = room.activeMembersCount() <= 2
            refreshNameColors()
            isLoading = false
            if isLive, let wanted = DevHooks.historyRows {
                Task { [weak self] in
                    while let self, self.rows.count < wanted, self.hasMoreHistory, !Task.isCancelled {
                        await self.loadOlder()
                        try? await Task.sleep(for: .milliseconds(50))
                    }
                }
            }
            for await diffs in stream {
                // Started over (the SDK empties every room's kept history when the people this
                // account ignores change): its start, if it had been reached, is gone with the
                // rest, so its history is to be asked for again, the view told as a request
                // ends; and the messages replies answer, fetched before, are to be fetched
                // again. (A timeline kept from an earlier visit stayed empty otherwise, and
                // quotes stayed loading.)
                if diffs.contains(where: { $0.diff.startsOver }) {
                    hasMoreHistory = true
                    historyRequests += 1
                    requestedReplyDetails.removeAll()
                }
                for diff in diffs { items.apply(diff.diff) }
                rebuildRows()
                refreshNameColors()
                if isLive { lookForEffects() }
            }
        } catch {
            self.error = error.actionMessage
            isLoading = false
        }
    }

    /// An effect brought by a message just arrived from someone else (ChatEffects.swift): one in
    /// the room itself, not a thread, sent as the room is open. The newest of them plays. One not
    /// yet readable (still to decrypt) is looked at once it is.
    private func lookForEffects() {
        let isFirst = effectsSeen == nil
        if isFirst { effectsFrom = Date() }
        var seen = effectsSeen ?? []
        var found: ChatEffect?
        for item in items.suffix(12) {
            guard let event = item.asEvent(), case .eventId(let eventID) = event.eventOrTransactionId,
                  !seen.contains(eventID), case .msgLike(let content) = event.content,
                  case .message(let message) = content.kind else { continue }
            seen.insert(eventID)
            let sent = Date(matrixTimestamp: event.timestamp)
            guard !isFirst, event.sender != ownUserID, content.threadRoot == nil,
                  sent > effectsFrom.addingTimeInterval(-10), Date().timeIntervalSince(sent) < 120 else { continue }
            let typed: (type: String, body: String)? = switch message.msgType {
            case .text(let text): ("m.text", text.body)
            case .emote(let emote): ("m.emote", emote.body)
            case .notice(let notice): ("m.notice", notice.body)
            case .other(let type, let body): (type, body)
            default: nil
            }
            if let typed, let effect = ChatEffect.brought(byType: typed.type, body: typed.body) { found = effect }
        }
        effectsSeen = seen
        if let found { effectToPlay = PlayedEffect(effect: found) }
    }

    /// When this user last marked the room read, from their read receipts. Thread replies sent
    /// after this are new. Falls back to now, so a room never read doesn't flag every thread.
    private func lastReadTime() async -> Date {
        var latest: Timestamp = 0
        for thread in [ReceiptThread.unthreaded, .main] {
            let receipt = try? await room.loadUserReceipt(receiptType: .read, thread: thread, userId: ownUserID)
            latest = max(latest, receipt?.receipt.timestamp ?? 0)
        }
        return latest > 0 ? Date(matrixTimestamp: latest) : .now
    }

    /// A call event, read from the event the first time it's met.
    private func callEvent(_ kind: CallEvent.Kind, _ event: EventTimelineItem) -> CallEvent {
        guard case .eventId(let eventID) = event.eventOrTransactionId else { return CallEvent(kind: kind, event: event) }
        if let known = callEvents[eventID] { return known }
        let callEvent = CallEvent(kind: kind, event: event)
        callEvents[eventID] = callEvent
        return callEvent
    }

    /// An item of the SDK's timeline as last read, kept for as long as the SDK keeps the same
    /// item (it changes one by replacing it): the event copied out of it, and the row made from
    /// that. Both cost (each copy crosses into the SDK and back; a row is formatted, its sender's
    /// device checked), and with a few thousand messages loaded, doing it again for every one at
    /// each update took most of a second. Now only new and changed items are read.
    private struct ItemReading {
        let item: TimelineItem
        let id: String
        let event: EventTimelineItem?
        let virtual: VirtualTimelineItem?
        let callKind: CallEvent.Kind?
        /// The row the event makes (nil: none), once worked out, and under what.
        var kind: TimelineRow.Kind?
        var madeUnder: RowContext?

        init(_ item: TimelineItem) {
            self.item = item
            id = item.uniqueId().id
            event = item.asEvent()
            virtual = event == nil ? item.asVirtual() : nil
            callKind = event.flatMap { CallEvent.kind(of: $0.content) }
        }
    }

    /// What a row made from an event depends on besides the event: people's names as known here,
    /// and who is verified (the mark on a message from a device its owner hasn't verified, or on
    /// this account's own while this Mac isn't). Rows made under another are made again.
    private struct RowContext: Equatable {
        let names: Int
        let trust: Int
        let thisMacIsVerified: Bool
    }

    /// By item, for as long as it's in the timeline.
    @PerceptionIgnored private var readings: [ObjectIdentifier: ItemReading] = [:]
    /// Goes up whenever what is known of people's identities changes.
    @PerceptionIgnored private var trustVersion = 0

    private func rebuildRows() {
        let started = PerfLog.isOn ? CACurrentMediaTime() : 0
        var (rows, converted) = makeRows()
        if DevHooks.checksRows {
            // Dev: the same rows, every one made afresh, as before items were kept.
            let kept = readings
            readings = [:]
            let (fresh, _) = makeRows()
            readings = kept
            if fresh != rows {
                let differing = zip(rows, fresh).filter { $0 != $1 }.map(\.0.id)
                print("DEV_ROWS_DIFFER count=\(rows.count)/\(fresh.count) first=\(differing.prefix(3))")
                rows = fresh
            } else {
                print("DEV_ROWS_SAME count=\(rows.count) converted=\(converted)")
            }
            fflush(stdout)
        }

        // Detect history landing above what was the oldest message, so the view can hold its place.
        let oldFirst = self.rows.first(where: \.isMessage)?.id
        let newFirst = rows.first(where: \.isMessage)?.id
        let addsAbove = oldFirst != nil && oldFirst != newFirst && rows.contains(where: { $0.id == oldFirst })
        if addsAbove { willAddAbove?() }
        justSent.note(rows, takesOver: handover != nil)
        self.rows = rows
        updateNameColumn()
        updateOwnSide()
        updateNewMessages()
        forgetDeletedHiddenMedia()
        if isLive { updateLatestReaction() }
        if addsAbove, let oldFirst {
            prependAnchorID = oldFirst
            prependCount += 1
        }
        fetchMissingReplyDetails()
        if PerfLog.isOn, isLive { PerfLog.rebuilt(items: items.count, rows: rows.count, converted: converted, started: started) }
    }

    @PerceptionIgnored private var ownSide: OwnSide

    /// Whether yours go at the left in the IRC layout, as everyone's (`OwnSide`): not in a chat
    /// between two, where there's always someone across.
    private(set) var putsOwnAtLeft: Bool

    /// The widest there has been at the right end of a row since it was opened, of the reactions
    /// that are there where yours are at the left (`BesideWordsLayout.chipsAtEnd`).
    @PerceptionIgnored var widestReactions: CGFloat = 0

    /// Whether a message is at the right in the IRC layout, the other way round.
    func isAtRight(_ message: MessageRow) -> Bool { message.isOwn && !putsOwnAtLeft }

    func ircSide(of message: MessageRow, names: CGFloat, ownNames: CGFloat) -> IRCSide {
        IRCSide(isAtRight: isAtRight(message), names: names, ownNames: ownNames, ownAtLeft: putsOwnAtLeft)
    }

    /// The conversation comes into sight, or goes out of it, when it may change sides.
    func cameIntoSight() { ownSide.opened() }

    func wentOutOfSight() {
        ownSide.left()
        updateOwnSide()
    }

    private func updateOwnSide() {
        guard isLive, ownSide.note(rows, isAll: !hasMoreHistory) else { return }
        let isLeft = ownSide.isLeft && !isOneToOne
        OwnSides.shared.set(isLeft, in: roomID)
        // Told of only when it changes: every row is drawn again.
        if isLeft != putsOwnAtLeft { putsOwnAtLeft = isLeft }
    }

    /// The messages just sent from here, which come in from the composer.
    @PerceptionIgnored var justSent = JustSent()

    /// How wide the names in it need their column to be, in the IRC layout.
    private(set) var nameColumn: NameColumnFit

    private func updateNameColumn() {
        var fit = nameColumn
        if fit.note(rows) { nameColumn = fit }
        if isLive, let longest = fit.toRemember(rowsLoaded: rows.count, isAll: !hasMoreHistory) {
            IRCNameWidths.shared.setLongestName(longest, in: roomID)
        }
    }

    /// The rows for the items, from what's kept of them where they haven't changed, and how
    /// many rows had to be made.
    private func makeRows() -> ([TimelineRow], Int) {
        let context = RowContext(names: nameVersion, trust: trustVersion, thisMacIsVerified: isThisMacVerified())
        var readings = items.map { self.readings[ObjectIdentifier($0)] ?? ItemReading($0) }
        var converted = 0
        /// The row an event makes, made again only if what it depends on has changed.
        func kind(at index: Int, _ event: EventTimelineItem) -> TimelineRow.Kind? {
            if readings[index].madeUnder != context {
                var kind = TimelineRow.Kind(event: event, ownUserID: ownUserID, name: displayName(for:),
                                            contactName: contactName, thisMacIsVerified: context.thisMacIsVerified)
                if case .message(var message)? = kind {
                    message.mentionedNames = mentionedNames(in: message)
                    kind = .message(message)
                }
                readings[index].kind = kind
                readings[index].madeUnder = context
                converted += 1
            }
            return readings[index].kind
        }

        var rows: [TimelineRow] = []
        rows.reserveCapacity(items.count)
        var previous: MessageRow?
        var lastMessageDate: Date?
        let pinned = Set(pinnedEventIDs)
        // How each one-to-one call went, for its line: from its answer, decline and end, which
        // aren't shown themselves.
        // Rows of this account's own doing, which a read marker isn't about.
        var ownRows: Set<String> = []
        // The row under what the account has read: after the event it's read up to, if that's
        // loaded. The SDK's own marker is off by some messages when the last ones load first and
        // the rest above them, a few at a time: it's put above the ones there then, for good.
        var marker: Int?
        var sdkMarker: Int?
        let callOutcomes = CallHistory.outcomes(of: readings.compactMap { reading in
            guard let event = reading.event, let kind = reading.callKind, kind != .invite else { return nil }
            return callEvent(kind, event)
        })
        for index in readings.indices {
            let id = readings[index].id
            if let event = readings[index].event {
                defer {
                    if let fullyReadEventID, case .eventId(fullyReadEventID) = event.eventOrTransactionId {
                        marker = rows.count
                    }
                }
                if event.isOwn { ownRows.insert(id) }
                if let kind = readings[index].callKind {
                    guard kind == .invite else { continue }
                    let invite = callEvent(.invite, event)
                    previous = nil
                    rows.append(TimelineRow(id: id, kind: .notice(CallHistory.line(
                        for: invite, outcome: invite.callID.flatMap { callOutcomes[$0] },
                        callerName: contactName(event.sender) ?? event.senderProfile.name(fallback: event.sender), isOwn: event.isOwn,
                        ownUserID: ownUserID)), noticeDate: Date(matrixTimestamp: event.timestamp)))
                    continue
                }
                if case .rtcNotification(_, let declinedBy, let activeMembers, _, _) = event.content {
                    previous = nil
                    rows.append(TimelineRow(id: id, kind: .notice(CallHistory.line(
                        callerName: contactName(event.sender) ?? event.senderProfile.name(fallback: event.sender), isOwn: event.isOwn,
                        isOneToOne: hasTwoPeople, declinedBy: declinedBy, activeMembers: activeMembers,
                        ownUserID: ownUserID)), noticeDate: Date(matrixTimestamp: event.timestamp)))
                    continue
                }
                switch kind(at: index, event) {
                case .message(var message):
                    // The user's own names for whoever a reply quotes, and the newest in a thread.
                    if let sender = message.replyTo?.sender, let name = contactName(sender) { message.replyTo?.senderName = name }
                    if let sender = message.thread?.latestSender, let name = contactName(sender) { message.thread?.latestSenderName = name }
                    message.isPinned = message.eventID.map(pinned.contains) ?? false
                    if let previous, previous.sender == message.sender,
                       message.date.timeIntervalSince(previous.date) < 300 {
                        message.showsHeader = false
                        Self.continueRun(in: &rows)
                    }
                    message.startsAfterPause = lastMessageDate.map { message.date.timeIntervalSince($0) >= 900 } ?? true
                    lastMessageDate = message.date
                    previous = message
                    rows.append(TimelineRow(id: id, kind: .message(message)))
                case .notice(let text)?:
                    previous = nil
                    // Pinning several messages in a row reads as one line: "pinned 3 messages".
                    if let pin = PinNotice(text), marker != rows.count, let last = rows.last, case .notice(let lastText) = last.kind,
                       let earlier = PinNotice(lastText), earlier.who == pin.who, earlier.verb == pin.verb {
                        rows[rows.count - 1].kind = .notice(PinNotice(who: pin.who, verb: pin.verb,
                                                                      count: earlier.count + pin.count).text)
                    } else {
                        rows.append(TimelineRow(id: id, kind: .notice(text), noticeDate: Date(matrixTimestamp: event.timestamp)))
                    }
                case let other?:
                    previous = nil
                    rows.append(TimelineRow(id: id, kind: other))
                case nil:
                    break
                }
            } else if let virtual = readings[index].virtual {
                switch virtual {
                case .dateDivider(let ts):
                    previous = nil
                    rows.append(TimelineRow(id: id, kind: .dateDivider(Date(matrixTimestamp: ts))))
                case .readMarker:
                    sdkMarker = rows.count
                case .timelineStart:
                    previous = nil
                    hasMoreHistory = false
                }
            }
        }
        // Around an older message, only under the event itself: the SDK's marker turned up among the
        // first messages of a room just read to its end.
        if marker == nil, focusedEvent == nil, let sdkMarker {
            if !isLive || readEvent == .notShown(fullyReadEventID) {
                marker = sdkMarker
            } else if readEvent != .above(fullyReadEventID) {
                lookForReadEvent()
            }
        }
        hasReadEvent = marker != nil
        appendQueuedImages(to: &rows, after: previous)
        // What's kept is what's in the timeline now: items gone from it go.
        self.readings = Dictionary(readings.map { (ObjectIdentifier($0.item), $0) }, uniquingKeysWith: { _, last in last })

        // A thread's history ends at its root message.
        if let threadRoot, let first = rows.first(where: \.isMessage),
           case .message(let message) = first.kind, message.eventID == threadRoot {
            hasMoreHistory = false
        }
        // The "New" line, if there is anything new to the user: not what this account did itself,
        // nor what they saw arrive. (What follows the marker may also be hidden here: thread
        // replies, reactions, a call's end.)
        if let marker, let place = newLine.place(
            in: rows, marker: marker, own: ownRows,
            isShown: self.rows.contains { if case .readMarker = $0.kind { true } else { false } },
            watchedSince: isLive && !holdsUnread && NewLine.isSomeoneThere ? watchedSince : nil) {
            // Whoever wrote on both sides of it is named again under it.
            if case .message(var message) = rows[place].kind, !message.showsHeader {
                message.showsHeader = true
                rows[place].kind = .message(message)
                if place > 0, case .message(var last) = rows[place - 1].kind {
                    last.endsRun = true
                    rows[place - 1].kind = .message(last)
                }
            }
            rows.insert(TimelineRow(id: NewLine.id, kind: .readMarker()), at: place)
        }
        // A date with nothing under it, every event of that day being one not shown (a call's
        // end just after midnight, say).
        rows = rows.indices.compactMap { index in
            guard case .dateDivider = rows[index].kind else { return rows[index] }
            let next = rows[(index + 1)...].first { if case .readMarker = $0.kind { false } else { true } }
            guard let next else { return nil }
            if case .dateDivider = next.kind { return nil }
            return rows[index]
        }

        if threadRoot == nil, !isPinnedList, !isMediaList {
            for index in rows.indices {
                guard case .message(var message) = rows[index].kind, var thread = message.thread,
                      let root = message.eventID else { continue }
                thread.hasNewReplies = unreadThreadRoots.contains(root)
                message.thread = thread
                rows[index].kind = .message(message)
            }
        }

        resolveReceipts(in: &rows)
        return (rows, converted)
    }

    /// A reply names the message it answers; if that message isn't among the loaded ones, the
    /// SDK has to be asked for it. Once per reply: the answer arrives as a timeline update.
    private func fetchMissingReplyDetails() {
        guard let timeline else { return }
        for row in rows {
            guard case .message(let message) = row.kind, message.replyTo?.needsFetch == true,
                  let eventID = message.eventID, requestedReplyDetails.insert(eventID).inserted else { continue }
            Task { try? await timeline.fetchDetailsForEvent(eventId: eventID) }
        }
    }

    /// The row showing a message, loading older history until it turns up. Nil if it isn't
    /// within a few hundred messages of what is loaded.
    func rowID(forEvent eventID: String) async -> String? {
        let limit = rows.count + 600
        for _ in 0..<60 {
            if let row = rows.first(where: { $0.eventID == eventID }) { return row.id }
            guard hasMoreHistory, rows.count < limit, !Task.isCancelled else { return nil }
            await loadOlder()
            // The loaded messages reach `rows` through the update stream, a moment later.
            try? await Task.sleep(for: .milliseconds(120))
        }
        return rows.first(where: { $0.eventID == eventID })?.id
    }

    /// A person's display name, if this timeline has come across it.
    func knownName(for userID: String) -> String? { contactName(userID) ?? profiles[userID]?.name }

    /// The names of the people a message mentions, as its pills show them. Names are otherwise
    /// learned from who wrote the messages loaded, so someone only mentioned was shown by their
    /// username for good (after a relaunch, say): those not known are asked of the room.
    private func mentionedNames(in message: MessageRow) -> [String] {
        MessageFormatter.mentionedUserIDs(text: message.editableText, html: message.html).map { userID in
            if let name = knownName(for: userID) { return name }
            requestMentionedName(userID)
            return ""
        }
    }

    /// Asks the room for the name of someone mentioned, once, the rows made again when it comes.
    private func requestMentionedName(_ userID: String) {
        guard profiles[userID] == nil, requestedMentionNames.insert(userID).inserted else { return }
        Task { [weak self, room] in
            // Only a name: someone with none here keeps their username, rather than their whole ID.
            guard let member = try? await room.member(userId: userID), ShownName.clean(member.displayName) != nil,
                  let self, self.profiles[userID] == nil else { return }
            self.profiles[userID] = (ShownName.person(member.displayName, userID: userID,
                                                      isAmbiguous: member.isNameAmbiguous),
                                     member.avatarUrl)
            self.scheduleProfileRebuild()
        }
    }

    private func scheduleProfileRebuild() {
        guard profileRebuildTask == nil else { return }
        profileRebuildTask = Task { [weak self] in
            // Gather a burst of profile lookups arriving together into a single row rebuild.
            try? await Task.sleep(for: .milliseconds(40))
            guard let self, !Task.isCancelled else { return }
            self.profileRebuildTask = nil
            self.nameVersion += 1
            self.rebuildRows()
        }
    }

    /// The user's own name for someone (ContactNames.swift), set by the account.
    @PerceptionIgnored var contactName: (String) -> String? = { _ in nil }
    /// Whether this Mac is verified (AccountSession): its own messages are marked as sent from an
    /// unverified device only once it is, as until then every one of them would be.
    @PerceptionIgnored var isThisMacVerified: () -> Bool = { true }
    /// The custom emoji to write with here (EmojiPacks.swift): `:name:` typed for one sends its
    /// picture. Read where it's drawn, so suggestions and the reaction picker have them as they come.
    @PerceptionIgnored var emoticons: () -> Emoticons = { .none }
    /// Reads your own sets again (the room's own come as they change), as the reaction picker
    /// opens or an emoji's name is begun.
    @PerceptionIgnored var refreshEmoticons: () -> Void = {}
    /// The name of a room linked to in a message ("#room:server" or its ID), if this account is
    /// in it: its pill says it (RoomLinks.swift).
    @PerceptionIgnored var roomName: (String) -> String? = { _ in nil }
    /// Opens the room a link clicked goes to, or asks whether to join it.
    @PerceptionIgnored var openRoomLink: (String) -> Void = { _ in }
    /// Hides a message's picture on this Mac, or shows it again, by its event ID: in every view
    /// of the room (HiddenMedia.swift).
    @PerceptionIgnored var setMediaHidden: (_ isHidden: Bool, _ eventID: String) -> Void = { _, _ in }
    /// Hides a message's link preview on this Mac, or shows it again.
    @PerceptionIgnored var setPreviewHidden: (_ isHidden: Bool, _ eventID: String) -> Void = { _, _ in }

    /// A hidden picture's message deleted: nothing is left to hide, or to show again from its menu
    /// (which a deleted message hasn't), so it's no longer kept as hidden (HiddenMedia.swift).
    private func forgetDeletedHiddenMedia() {
        guard !hiddenMedia.isEmpty else { return }
        for row in rows {
            guard let message = row.message, case .redacted = message.body, let eventID = message.eventID,
                  hiddenMedia.contains(eventID) else { continue }
            setMediaHidden(false, eventID)
        }
    }

    /// The user's names for people changed: everything naming them, drawn again.
    func namesChanged() {
        nameVersion += 1
        rebuildRows()
    }

    /// This Mac was verified (or no longer is): the marks on the user's own messages, drawn again.
    func thisMacVerificationChanged() {
        trustVersion += 1
        rebuildRows()
    }

    /// Someone was verified, or a device of theirs: the marks on their messages, made again.
    func trustChanged() {
        trustVersion += 1
        rebuildRows()
    }

    /// The newest reaction, if it came after the newest message: the room list shows it as the
    /// room's latest activity.
    private func updateLatestReaction() {
        let newest = ReactionPreview.newest(in: rows, ownUserID: ownUserID, name: { [profiles, contactName] in contactName($0) ?? profiles[$0]?.name })
        if newest != latestReaction {
            latestReaction = newest
            onLatestReaction?(newest)
        }
    }

    /// Turns raw receipts into what each message shows: reader avatars in group rooms, and a
    /// sending / sent / read state on your own messages.
    private func resolveReceipts(in rows: inout [TimelineRow]) {
        for row in rows {
            if case .message(let message) = row.kind, profiles[message.sender] == nil {
                profiles[message.sender] = (message.senderName, message.senderAvatarURL)
                if requestedProfiles.contains(message.sender) || requestedMentionNames.contains(message.sender) {
                    nameVersion += 1
                }
            }
        }

        var readByOthers = false      // someone else has read this message or a later one
        var passedLatestOwn = false
        var evidenceDate: Date?       // when the nearest later receipt or reply happened
        for index in rows.indices.reversed() {
            guard case .message(var message) = rows[index].kind else { continue }
            let others = message.receipts
                .filter { $0.userID != ownUserID }
                .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            // Replying is reading: a later message from someone else covers everything before it.
            if !others.isEmpty || !message.isOwn { readByOthers = true }
            if let receiptDate = others.first?.date {
                evidenceDate = receiptDate
            } else if !message.isOwn {
                evidenceDate = message.date
            }
            message.readDate = message.isOwn && readByOthers ? evidenceDate : nil
            message.readDateIsExact = !others.isEmpty

            message.readers = isOneToOne ? [] : message.shownReceipts(others).map(reader(for:))

            if !message.isOwn || message.sendState == .failed {
                message.delivery = nil
            } else if message.sendState == .sending || message.sendState == .waiting {
                message.delivery = .sending
            } else if isOneToOne {
                message.delivery = readByOthers ? .read : .sent
            } else {
                // In a group the avatars say who has read; only the newest message of yours
                // needs a "sent" tick, and only until someone reads it.
                message.delivery = !passedLatestOwn && message.readers.isEmpty ? .sent : nil
            }
            if message.isOwn { passedLatestOwn = true }
            rows[index].kind = .message(message)
        }
    }

    private func reader(for receipt: MessageRow.RawReceipt) -> MessageRow.Reader {
        let userID = receipt.userID
        if let profile = profiles[userID] {
            return .init(id: userID, name: contactName(userID) ?? profile.name, avatarURL: profile.avatarURL, date: receipt.date)
        }
        requestProfile(userID)
        return .init(id: userID, name: userID, avatarURL: nil, date: receipt.date)
    }

    /// A person's name for a line in the timeline (a role change): known already, or fetched,
    /// with the rows rebuilt when it arrives and their Matrix ID's local part meanwhile.
    private func displayName(for userID: String) -> String {
        if let name = contactName(userID) { return name }
        if let profile = profiles[userID] { return profile.name }
        requestProfile(userID)
        return userID.matrixLocalpart
    }

    /// Asks the room for someone's name and picture, once, rebuilding the rows when they come.
    private func requestProfile(_ userID: String) {
        guard requestedProfiles.insert(userID).inserted else { return }
        Task { [weak self, room] in
            // With their Matrix ID after it if someone else in the room goes by the same name.
            let member = try? await room.member(userId: userID)
            guard let self else { return }
            self.profiles[userID] = (ShownName.person(member?.displayName, userID: userID,
                                                      isAmbiguous: member?.isNameAmbiguous ?? false),
                                     member?.avatarUrl)
            self.scheduleProfileRebuild()
            if self.identityStates[userID] != nil { self.updateIdentityWarnings() }
            if self.typingUserIDs.contains(userID) { self.updateTypists() }
        }
    }

    // MARK: Actions

    /// `quietly`, for what the user didn't ask for, says nothing if it can't. Returns whether it could.
    @discardableResult
    func loadOlder(quietly: Bool = false) async -> Bool {
        guard let timeline, hasMoreHistory, !isPaginating else { return false }
        isPaginating = true
        defer {
            isPaginating = false
            historyRequests += 1
        }
        do {
            if try await timeline.paginateBackwards(numEvents: 40) {
                hasMoreHistory = false
            }
            return true
        } catch {
            if !quietly { self.error = error.actionMessage }
            return false
        }
    }

    /// Loads the rest of what's older, a thread's say, until told to stop. Returns whether there
    /// is no more.
    func loadToStart(while goesOn: () -> Bool) async -> Bool {
        while hasMoreHistory, goesOn(), !Task.isCancelled {
            // Not while something else asks for the same: once that's done.
            if !isPaginating, await !loadOlder() { return false }
            // What's loaded reaches `rows` through the update stream, a moment later.
            try? await Task.sleep(for: .milliseconds(120))
        }
        return !hasMoreHistory
    }

    /// Focused timeline: loads the next newer messages. Returns true once the present is reached.
    @discardableResult
    func loadNewer() async -> Bool {
        guard let timeline, focusedEvent != nil, hasMoreNewer, !isPaginatingForwards else { return !hasMoreNewer }
        isPaginatingForwards = true
        defer {
            isPaginatingForwards = false
            newerRequests += 1
        }
        do {
            if try await timeline.paginateForwards(numEvents: 40) { hasMoreNewer = false }
        } catch {
            self.error = error.actionMessage
        }
        return !hasMoreNewer
    }

    /// Loads the room's members for mention suggestions, once.
    /// How many people were in the room when names' colours were last worked out.
    @PerceptionIgnored private var nameColorMembers: Int?

    /// Works out names' colours for a room of up to six again (NameColors), when the number of
    /// people in it has changed: someone joined or left.
    private func refreshNameColors() {
        let count = Int(room.activeMembersCount())
        guard count != nameColorMembers else { return }
        nameColorMembers = count
        let room = room
        let roomID = roomID
        Task {
            let joined: [String]
            if count <= NameColors.largestRoom {
                joined = await Task.detached(priority: .utility) {
                    guard let iterator = try? await room.members() else { return [String]() }
                    var ids: [String] = []
                    while let chunk = iterator.nextChunk(chunkSize: 50) {
                        for member in chunk where member.membership == .join {
                            ids.append(member.userId)
                        }
                    }
                    return ids
                }.value
            } else {
                joined = []
            }
            // A bigger room, with none: Element's colours as they are.
            NameColors.shared.setMembers(joined, ofRoom: roomID)
        }
    }

    private nonisolated static func drainMembers(_ iterator: RoomMembersIterator, ownUserID: String)
        -> (candidates: [MentionCandidate], profiles: [(id: String, name: String, avatar: String?)]) {
        var found: [MentionCandidate] = []
        var learned: [(id: String, name: String, avatar: String?)] = []
        while let chunk = iterator.nextChunk(chunkSize: 500) {
            for member in chunk where member.membership == .join && member.userId != ownUserID {
                let cleaned = ShownName.clean(member.displayName)
                found.append(MentionCandidate(id: member.userId,
                                              name: cleaned ?? member.userId.matrixLocalpart,
                                              avatarURL: member.avatarUrl))
                if cleaned != nil {
                    learned.append((member.userId,
                                    ShownName.person(member.displayName, userID: member.userId,
                                                     isAmbiguous: member.isNameAmbiguous),
                                    member.avatarUrl))
                }
            }
        }
        found.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        return (found, learned)
    }

    func loadMembers() async {
        guard !membersRequested else { return }
        membersRequested = true
        let room = room
        let ownUserID = ownUserID

        func apply(_ batch: (candidates: [MentionCandidate], profiles: [(id: String, name: String, avatar: String?)])) {
            var updatedRequested = false
            for entry in batch.profiles where profiles[entry.id] == nil {
                profiles[entry.id] = (entry.name, entry.avatar)
                if requestedProfiles.contains(entry.id) || requestedMentionNames.contains(entry.id) {
                    updatedRequested = true
                }
            }
            if updatedRequested { nameVersion += 1 }
            members = batch.candidates
        }

        // First drain locally cached members off the main thread for instant `@` autocomplete,
        // then sync full membership off-main-thread and merge if needed.
        if let cached = await Task.detached(priority: .userInitiated, operation: {
            guard let iterator = try? await room.membersNoSync() else {
                return nil as (candidates: [MentionCandidate], profiles: [(id: String, name: String, avatar: String?)])?
            }
            return Self.drainMembers(iterator, ownUserID: ownUserID)
        }).value, !cached.candidates.isEmpty {
            apply(cached)
        }

        guard let synced = await Task.detached(priority: .userInitiated, operation: {
            guard let iterator = try? await room.members() else {
                return nil as (candidates: [MentionCandidate], profiles: [(id: String, name: String, avatar: String?)])?
            }
            return Self.drainMembers(iterator, ownUserID: ownUserID)
        }).value else {
            if members.isEmpty { membersRequested = false }
            return
        }
        apply(synced)
    }

    /// - Parameter replyTo: the event this message answers, to send it as a reply.
    func send(_ text: String, mentions: [ComposedMention] = [], replyTo: String? = nil) async {
        await send(MentionComposer.content(for: text, mentions: mentions, emoticons: emoticons(), markdown: usesMarkdown()),
                   replyTo: replyTo)
    }

    /// A message of any kind: text, an action (/me), a spoiler.
    func send(_ content: RoomMessageEventContentWithoutRelation, replyTo: String? = nil) async {
        guard let timeline else { return }
        do {
            if let replyTo {
                // The SDK adds the relation, mentions the person replied to, and keeps a reply
                // made inside a thread in that thread.
                _ = try await timeline.sendReply(msg: content, eventId: replyTo)
            } else {
                _ = try await timeline.send(msg: content)
            }
            error = nil
            // Having answered, the user is caught up: nothing above is "new" any more, and a
            // room they had marked unread has been dealt with.
            if isLive {
                holdsUnread = false
                try? await timeline.markAsRead(receiptType: .fullyRead)
            }
        } catch {
            self.error = error.actionMessage
        }
    }

    // MARK: Stickers

    /// Sends a sticker from a set: a reply, if one is being written; in a thread's timeline, into
    /// the thread. Sent as it is (the SDK has no way of its own to send one); it shows once the
    /// server has it.
    func sendSticker(_ sticker: Emoticon, replyTo: String? = nil) async {
        do {
            let json = String(decoding: try JSONSerialization.data(withJSONObject: stickerContent(sticker, replyTo: replyTo)),
                              as: UTF8.self)
            _ = try await room.sendRaw(eventType: "m.sticker", content: json)
            error = nil
            if isLive {
                holdsUnread = false
                try? await timeline?.markAsRead(receiptType: .fullyRead)
            }
        } catch {
            self.error = error.actionMessage
        }
    }

    /// A sticker's event: its picture and what it shows, with its size where its set says (and
    /// itself as its thumbnail, which some apps want), and how it relates to the conversation.
    func stickerContent(_ sticker: Emoticon, replyTo: String?) -> [String: Any] {
        var info = sticker.info?.json ?? [:]
        info["thumbnail_url"] = sticker.url
        if let thumbnail = sticker.info?.json, !thumbnail.isEmpty { info["thumbnail_info"] = thumbnail }
        let body = sticker.body.flatMap { $0.isEmpty ? nil : $0 } ?? sticker.code
        var content: [String: Any] = ["body": body, "url": sticker.url, "info": info]
        let replied = replyTo.flatMap { id in rows.lazy.compactMap(\.message).first { $0.eventID == id } }
        if let threadRoot {
            // In a thread, after its newest reply, as a reply to it where it's not answering one.
            let newest = rows.lazy.compactMap(\.message).last { $0.eventID != nil }?.eventID ?? threadRoot
            content["m.relates_to"] = ["rel_type": "m.thread", "event_id": threadRoot,
                                       "is_falling_back": replyTo == nil,
                                       "m.in_reply_to": ["event_id": replyTo ?? newest]]
        } else if let replyTo {
            content["m.relates_to"] = ["m.in_reply_to": ["event_id": replyTo]]
        }
        // The person answered is mentioned, as a reply in words mentions them.
        if let sender = replied?.sender, sender != ownUserID {
            content["m.mentions"] = ["user_ids": [sender]]
        }
        return content
    }

    // MARK: Images

    /// An image waiting its turn to be uploaded.
    private struct QueuedImage {
        let id = UUID()
        let queuedAt = Date()
        let item: StagedAttachment
        let caption: (plain: String, html: String?, mentions: Mentions?)?
        let replyTo: String?

        /// What its row shows until the SDK's own row for it takes over.
        var body: MessageRow.Body {
            switch item {
            case .image(let image): .image(ImageAttachment(staged: image, caption: caption?.plain, id: id))
            case .file(let file):
                if case .voice(let duration, let waveform) = file.kind {
                    .audio(AudioAttachment(voiceAt: file.url, duration: duration, waveform: waveform))
                } else {
                    .file(FileAttachment(staged: file, caption: caption?.plain))
                }
            }
        }

        var preview: NSImage? {
            if case .image(let image) = item { image.preview } else { nil }
        }
    }

    /// Something waiting in the composer to be sent: a picture, or any other file.
    enum StagedAttachment {
        case image(StagedImage)
        case file(StagedFile)
    }

    private static let queuedPrefix = "queued-"

    /// Sends pictures and files, each as a message of its own, in the order given. The caption,
    /// and the reply if this is one, go with the first.
    ///
    /// They are uploaded one at a time. Handed to the SDK together they upload side by side and
    /// arrive in whatever order they finish, which is rarely the order they were chosen in.
    func send(_ items: [StagedAttachment], caption: String, mentions: [ComposedMention] = [], replyTo: String? = nil) {
        let captionParts = caption.isEmpty ? nil : MentionComposer.parts(for: caption, mentions: mentions,
                                                                        emoticons: emoticons(), markdown: usesMarkdown())
        for (index, item) in items.enumerated() {
            imageQueue.append(QueuedImage(item: item, caption: index == 0 ? captionParts : nil,
                                          replyTo: index == 0 ? replyTo : nil))
        }
        rebuildRows()
        runImageQueue()
        if threadRoot == nil, let timeline { Task { try? await timeline.markAsRead(receiptType: .fullyRead) } }
    }

    private func runImageQueue() {
        guard imageQueueTask == nil else { return }
        imageQueueTask = Task { [weak self] in
            while let self, let next = self.imageQueue.first, let timeline = self.timeline, !Task.isCancelled {
                // Its own row, from the SDK, takes over from the placeholder once it shows up.
                self.handover = (next.id, self.unsentImageRows(in: self.rows))
                do {
                    let handle = try timeline.sendAttachment(params: Self.parameters(for: next),
                                                             attachment: Self.attachment(for: next.item))
                    try? await handle.join()
                    self.error = nil
                } catch {
                    self.error = error.actionMessage
                    self.dequeue(next.id)
                    continue
                }
                var row: String?
                for _ in 0..<40 where row == nil {
                    row = self.unsentImageRows(in: self.rows).subtracting(self.handover?.before ?? []).first
                    if row == nil { try? await Task.sleep(for: .milliseconds(75)) }
                }
                self.dequeue(next.id)
                // Wait for it to be sent, or given up on, before starting the next.
                while let row, !Task.isCancelled, self.unsentImageRows(in: self.rows).contains(row) {
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            self?.imageQueueTask = nil
        }
    }

    private func dequeue(_ id: UUID) {
        imageQueue.removeAll { $0.id == id }
        if handover?.id == id { handover = nil }
        rebuildRows()
    }

    /// Rows for pictures and files of ours that the SDK is uploading, or has failed to.
    private func unsentImageRows(in rows: [TimelineRow]) -> Set<String> {
        Set(rows.compactMap { row in
            guard case .message(let message) = row.kind,
                  message.sendState == .sending || message.sendState == .failed else { return nil }
            switch message.body {
            case .image, .file, .audio: return row.id
            default: return nil
            }
        })
    }

    /// Images still waiting are drawn after everything else, as messages of ours.
    private func appendQueuedImages(to rows: inout [TimelineRow], after last: MessageRow?) {
        guard !imageQueue.isEmpty else { return }
        var previous = last
        for queued in imageQueue {
            // The one just handed over has its real row by now: don't show it twice.
            if let handover, handover.id == queued.id, !unsentImageRows(in: rows).subtracting(handover.before).isEmpty { continue }
            let id = Self.queuedPrefix + queued.id.uuidString
            var message = MessageRow(
                itemID: .transactionId(transactionId: id),
                sender: ownUserID,
                senderName: profiles[ownUserID]?.name ?? ownUserID.matrixLocalpart,
                senderAvatarURL: profiles[ownUserID]?.avatarURL,
                isOwn: true,
                date: queued.queuedAt,
                body: queued.body,
                sendState: .waiting,
                localPreview: queued.preview)
            if let previous, previous.sender == ownUserID, message.date.timeIntervalSince(previous.date) < 300 {
                message.showsHeader = false
                Self.continueRun(in: &rows)
            }
            message.startsAfterPause = previous.map { message.date.timeIntervalSince($0.date) >= 900 } ?? true
            previous = message
            rows.append(TimelineRow(id: id, kind: .message(message)))
        }
    }

    /// The message last in the rows has another of its sender's after it, in the same run.
    private static func continueRun(in rows: inout [TimelineRow]) {
        guard let last = rows.indices.last, case .message(var message) = rows[last].kind else { return }
        message.endsRun = false
        rows[last].kind = .message(message)
    }

    private static func parameters(for queued: QueuedImage) -> UploadParameters {
        let source: UploadSource
        switch queued.item {
        case .image(let image): source = .data(bytes: image.data, filename: image.filename)
        // Read from disk as it uploads: a large file is never all in memory.
        case .file(let file): source = .file(filename: file.url.path)
        }
        return UploadParameters(
            source: source,
            caption: queued.caption?.plain,
            formattedCaption: queued.caption?.html.map { FormattedBody(format: .html, body: $0) },
            mentions: queued.caption?.mentions,
            inReplyTo: queued.replyTo,
            extraContentJson: nil)
    }

    private static func attachment(for item: StagedAttachment) -> AttachmentKind {
        switch item {
        case .image(let image): return attachment(for: image)
        case .file(let file):
            switch file.kind {
            case .file:
                return .file(fileInfo: FileInfo(mimetype: file.mimetype, size: file.size,
                                                thumbnailInfo: nil, thumbnailSource: nil))
            case .video(let duration, let size, let poster):
                let thumbnail = poster.map {
                    ThumbnailInfo(height: UInt64($0.pixelSize.height), width: UInt64($0.pixelSize.width),
                                  mimetype: "image/jpeg", size: UInt64($0.data.count))
                }
                return .video(videoInfo: VideoInfo(duration: duration, height: size.map { UInt64($0.height) },
                                                   width: size.map { UInt64($0.width) }, mimetype: file.mimetype,
                                                   size: file.size, thumbnailInfo: thumbnail, thumbnailSource: nil,
                                                   blurhash: poster?.blurhash),
                              thumbnailSource: poster.map { .data(bytes: $0.data, filename: "thumbnail.jpg") })
            case .audio(let duration):
                return .audio(audioInfo: AudioInfo(duration: duration, size: file.size, mimetype: file.mimetype))
            case .voice(let duration, let waveform):
                return .voice(audioInfo: AudioInfo(duration: duration, size: file.size, mimetype: file.mimetype),
                              waveform: waveform)
            }
        }
    }

    private static func attachment(for image: StagedImage) -> AttachmentKind {
        let info = ImageInfo(
            height: UInt64(image.pixelSize.height),
            width: UInt64(image.pixelSize.width),
            mimetype: image.mimetype,
            size: UInt64(image.data.count),
            thumbnailInfo: image.thumbnail.map {
                ThumbnailInfo(height: UInt64($0.size.height), width: UInt64($0.size.width),
                              mimetype: $0.mimetype, size: UInt64($0.data.count))
            },
            thumbnailSource: nil,
            blurhash: image.blurhash,
            isAnimated: image.isAnimated)
        return .image(imageInfo: info, thumbnailSource: image.thumbnail.map { .data(bytes: $0.data, filename: "thumbnail") })
    }

    /// Gives up on a message that hasn't been sent: stops its upload and removes it.
    func discard(_ itemID: EventOrTransactionId) async {
        if case .transactionId(let id) = itemID, id.hasPrefix(Self.queuedPrefix) {
            if let queued = imageQueue.first(where: { Self.queuedPrefix + $0.id.uuidString == id }) { dequeue(queued.id) }
            return
        }
        try? await timeline?.redactEvent(eventOrTransactionId: itemID, reason: nil)
    }

    /// Replaces a message's text, or a picture's or recording's caption, with `text`.
    func edit(_ itemID: EventOrTransactionId, kind: MessageRow.EditKind, to text: String,
              mentions: [ComposedMention]) async {
        guard let timeline else { return }
        // The custom emoji it was sent with stay, though gone from the sets since.
        let edited = rows.lazy.compactMap(\.message).first { $0.itemID == itemID }
        let emoticons = emoticons().adding(Emoticons.used(inHTML: edited?.html))
        let content: EditedContent
        switch kind {
        case .text:
            content = .roomMessage(content: MentionComposer.content(for: text, mentions: mentions, emoticons: emoticons,
                                                                    markdown: usesMarkdown()))
        case .emote:
            content = .roomMessage(content: MentionComposer.emoteContent(for: text, mentions: mentions, emoticons: emoticons,
                                                                         markdown: usesMarkdown()))
        case .caption:
            let parts = MentionComposer.parts(for: text, mentions: mentions, emoticons: emoticons, markdown: usesMarkdown())
            content = .mediaCaption(caption: parts.plain.isEmpty ? nil : parts.plain,
                                    formattedCaption: parts.html.map { FormattedBody(format: .html, body: $0) },
                                    mentions: parts.mentions)
        }
        do {
            try await timeline.edit(eventOrTransactionId: itemID, newContent: content)
            error = nil
        } catch {
            self.error = error.actionMessage
        }
    }

    /// Deletes a message for everyone. One that hasn't been sent yet is simply dropped.
    func delete(_ itemID: EventOrTransactionId) async {
        do {
            try await timeline?.redactEvent(eventOrTransactionId: itemID, reason: nil)
            error = nil
        } catch {
            self.error = error.actionMessage
        }
    }

    /// Pins or unpins a message. Shown at once; the room's own record catches up as it syncs.
    func setPinned(_ pinned: Bool, eventID: String) async {
        guard let timeline else { return }
        let before = pinnedEventIDs
        pinnedEventIDs.removeAll { $0 == eventID }
        if pinned { pinnedEventIDs.append(eventID) }
        rebuildRows()
        do {
            _ = pinned ? try await timeline.pinEvent(eventId: eventID) : try await timeline.unpinEvent(eventId: eventID)
            error = nil
        } catch {
            pinnedEventIDs = before
            rebuildRows()
            self.error = error.actionMessage
        }
    }

    /// A message's content as it can be sent again elsewhere: without what it answered or
    /// belonged to, and without its mentions, so the people it named aren't notified twice.
    func forwardableContent(for itemID: EventOrTransactionId) -> RoomMessageEventContentWithoutRelation? {
        for item in items {
            guard let event = item.asEvent(), event.eventOrTransactionId == itemID,
                  case .msgLike(let content) = event.content,
                  case .message(let message) = content.kind else { continue }
            return (try? contentWithoutRelationFromMessage(message: message))?
                .withMentions(mentions: Mentions(userIds: [], room: false))
        }
        return nil
    }

    /// The user has read what went wrong.
    func dismissError() { error = nil }

    /// Reacts with a custom emoji: its picture's address the key, as Cinny and Element send one,
    /// and its name beside it, which they show where they don't draw it. Sent as it is, the SDK's
    /// own way having no room for the name; it shows once the server has it, and taking it back
    /// is as for any other.
    private func react(withPicture url: String, to eventID: String) async throws {
        var content: [String: Any] = ["m.relates_to": ["rel_type": "m.annotation", "event_id": eventID, "key": url]]
        if let code = emoticons().emoticon(forURL: url)?.code {
            content["shortcode"] = code
            content["com.beeper.reaction.shortcode"] = code
        }
        let json = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
        _ = try await room.sendRaw(eventType: "m.reaction", content: json)
    }

    func toggleReaction(_ key: String, on itemID: EventOrTransactionId) async {
        do {
            if key.hasPrefix("mxc://"), case .eventId(let eventID) = itemID,
               let message = rows.lazy.compactMap(\.message).first(where: { $0.itemID == itemID }),
               !message.reactions.contains(where: { $0.key == key && $0.isOwn }) {
                try await react(withPicture: key, to: eventID)
                return
            }
            _ = try await timeline?.toggleReaction(itemId: itemID, key: key)
        } catch {
            // Said under the composer, as other failures here are, rather than not at all.
            self.error = error.actionMessage
        }
    }

    func retry(_ itemID: EventOrTransactionId) async {
        // After a failure the room's queue may be switched off; nothing is sent until it is on.
        room.enableSendQueue(enable: true)
        _ = try? await timeline?.retrySend(itemId: itemID, target: .event)
    }

    /// Called when the user moves away from the room. The "New" line marks where they had read
    /// up to on arriving, and stays put while they are here; if they reached the newest message,
    /// move it there so it is gone when they come back.
    func leave() async {
        guard isLive, hasReadToEnd, !holdsUnread, let timeline else { return }
        hasReadToEnd = false
        try? await timeline.markAsRead(receiptType: .fullyRead)
    }

    func markAsRead() async {
        // A stretch of older messages isn't where the room has been read up to; nor is a room
        // the user has just marked unread.
        guard let timeline, focusedEvent == nil, !isPinnedList, !isMediaList, !holdsUnread else { return }
        // The room's own timeline sends a receipt for the main conversation, a thread's for that
        // thread: each is read apart from the other, as the server counts them. (Where the
        // SDK's count, which takes the room as one line, is left behind, the account catches it
        // up: `AccountSession.noteRead`.)
        try? await timeline.markAsRead(receiptType: .read)
        hasReadToEnd = true
        onRead?()
    }

    /// Room timeline: the thread with this root has just been read in its panel. Its dot goes
    /// at once; the receipt sent for it settles it.
    func markThreadSeen(_ root: String) {
        unreadThreadRoots.remove(root)
    }

    private func followThreads() {
        let list = RoomThreadList(room: room, datesBack: unreadHorizon)
        list.contactName = { [weak self] in self?.contactName($0) }
        list.onChange = { [weak self] in self?.refreshNewThreads() }
        threadActivity = list
        refreshNewThreads()
    }

    private func refreshNewThreads() {
        let new = (threadActivity?.entries ?? []).filter { $0.replyCount > 0 && unreadThreadRoots.contains($0.id) }
        if new != newThreads { newThreads = new }
    }
}

// MARK: - Mapping SDK items to rows

extension TimelineRow.Kind {
    /// Nil for events not worth a row (join rules and other housekeeping state; of power
    /// levels, only changes to people's roles get one). `name` gives a person's name by ID.
    /// `contactName` gives the user's own name for someone, where they've given one.
    /// - Parameter thisMacIsVerified: whether this Mac's own device is verified, which decides
    ///   whether this account's own messages are marked as sent from an unverified device.
    init?(event: EventTimelineItem, ownUserID: String, name: (String) -> String = { $0.matrixLocalpart },
          contactName: (String) -> String? = { _ in nil }, thisMacIsVerified: Bool = true,
          includeShields: Bool = true) {
        // A call's answer, decline and end are told on its invite's line (`CallHistory`).
        if let kind = CallEvent.kind(of: event.content), kind != .invite { return nil }
        let senderName = contactName(event.sender) ?? event.senderProfile.name(fallback: event.sender)
        guard case .msgLike(let content) = event.content else {
            if case .state(_, .roomPowerLevels(_, _, let users, let previousUsers, let thresholds, _)) = event.content {
                guard let text = RoleChangeNotice.text(senderID: event.sender, senderName: senderName, users: users,
                                                       previousUsers: previousUsers,
                                                       usersDefault: thresholds.usersDefault, name: name)
                else { return nil }
                self = .notice(text)
                return
            }
            guard let text = event.content.preview(sender: senderName, contactName: contactName) else { return nil }
            self = .notice(text)
            return
        }
        // A request to verify, sent in the chat: a line saying so, not its fallback text for
        // apps that can't verify ("…is requesting to verify your key, but your client…").
        if case .message(let message) = content.kind, message.isVerificationRequest {
            self = .notice(event.isOwn ? "You asked to verify" : "\(senderName) asked to verify with you")
            return
        }

        let body: MessageRow.Body
        var isEdited = false
        var formatted: FormattedBody?
        var mentionsRoom = false
        switch content.kind {
        case .message(let message):
            isEdited = message.isEdited
            body = .init(message: message)
            mentionsRoom = message.mentions?.room ?? false
            switch message.msgType {
            case .text(let content): formatted = content.formatted
            case .notice(let content): formatted = content.formatted
            case .emote(let content): formatted = content.formatted
            default: break
            }
        case .sticker(let text, let info, let source):
            body = .image(ImageAttachment(sticker: source, info: info, name: text))
        case .poll(let question, _, _, _, _, _, _):
            body = .unsupported("Poll: \(question)")
        case .redacted:
            body = .redacted
        case .unableToDecrypt(let message):
            body = .undecryptable(MessageRow.Body.reason(undecryptable: message))
        case .other, .liveLocation:
            body = .unsupported("Unsupported message")
        }

        var sendState: MessageRow.SendState?
        var uploadProgress: Double?
        var sendFailure: String?
        switch event.localSendState {
        case .notSentYet(let progress):
            sendState = .sending
            if let upload = progress?.progress, upload.total > 0 {
                uploadProgress = min(Double(upload.current) / Double(upload.total), 1)
            }
        case .sendingFailed(let error, _):
            sendState = .failed
            sendFailure = MessageRow.sendFailure(error, name: name)
        default: break
        }

        self = .message(MessageRow(
            itemID: event.eventOrTransactionId,
            sender: event.sender,
            senderName: senderName,
            senderAvatarURL: event.senderProfile.avatarURL,
            isOwn: event.isOwn,
            date: Date(matrixTimestamp: event.timestamp),
            body: body,
            isEdited: isEdited,
            isEditable: event.isEditable,
            reactions: event.reactions.map { reaction in
                let latest = reaction.senders.max { $0.timestamp < $1.timestamp }
                return .init(key: reaction.key,
                             count: reaction.senders.count,
                             isOwn: reaction.senders.contains { $0.senderId == ownUserID },
                             senders: reaction.senders.sorted { $0.timestamp < $1.timestamp }.map(\.senderId),
                             latestSender: latest?.senderId,
                             latestDate: latest.map { Date(matrixTimestamp: $0.timestamp) })
            },
            sendState: sendState,
            thread: ThreadInfo(content.threadSummary),
            threadRootID: content.threadRoot,
            // Sorted so the same receipts always compare equal (dictionary order varies).
            receipts: event.readReceipts
                .map { userID, receipt in
                    MessageRow.RawReceipt(userID: userID, date: receipt.timestamp.map(Date.init(matrixTimestamp:)))
                }
                .sorted { $0.userID < $1.userID },
            html: formatted.flatMap { $0.format == .html ? $0.body : nil },
            mentionsRoom: mentionsRoom,
            replyTo: content.inReplyTo.map { ReplyPreview($0, contactName: contactName) },
            uploadProgress: uploadProgress,
            shield: includeShields ? MessageRow.Shield.of(event, thisMacIsVerified: thisMacIsVerified) : nil,
            sendFailure: sendFailure))
    }
}

extension MessageRow {
    /// Why a message wasn't sent, in a few words after "Not sent: ". Nil for a plain failure
    /// (the network, say), which Try Again is the answer to.
    static func sendFailure(_ error: QueueWedgeError, name: (String) -> String) -> String? {
        switch error {
        // Excluding unverified devices (Settings ▸ Privacy) sends only from a verified Mac.
        case .crossVerificationRequired: return "this Mac isn’t verified"
        case .identityViolations(let users):
            let names = users.map(name).sorted()
            guard let first = names.first else { return nil }
            return names.count == 1 ? "\(first)’s verified identity changed"
                : "\(first) and \(names.count - 1) more changed their verified identity"
        case .insecureDevices: return "someone here has devices they haven’t verified"
        case .expiredAccessToken: return "sign in again"
        case .missingMediaContent: return "the file is no longer on this Mac"
        case .invalidMimeType: return "the file’s type isn’t recognized"
        case .genericApiError: return nil
        }
    }

    /// What the SDK says about a message's authenticity, in words: a short label to show under
    /// it, and what that means, for its tooltip.
    struct Shield: Equatable {
        /// Red rather than grey: something is wrong, not merely unknown.
        let isSerious: Bool
        let label: String
        let detail: String

        /// The warning under a message about where it came from, if any. Not strict: people who
        /// haven't been verified are the usual case, not a warning. On this account's own
        /// messages, only a serious one: one sent unencrypted into an encrypted room (which this
        /// Mac never does, but a server could pass off as the user's), or from a device that's
        /// unknown or unverified (one the server added, say). The grey "can't be confirmed" of
        /// messages restored from key backup would mark most of the user's older messages, and
        /// asks nothing of them. While this Mac isn't verified itself, every message sent from
        /// it is from an unverified device, which the "This Mac isn't verified" bar already says.
        static func of(_ event: EventTimelineItem, thisMacIsVerified: Bool = true) -> Shield? {
            let state = event.lazyProvider.getShields(strict: false)
            guard event.isOwn else { return Shield(state) }
            switch state {
            case .red(code: .unsignedDevice) where !thisMacIsVerified: return nil
            case .red: return Shield(state)
            case .grey, .none: return nil
            }
        }

        init?(_ state: ShieldState) {
            switch state {
            case .none: return nil
            case .red(let code): self.init(code, isSerious: true)
            case .grey(let code): self.init(code, isSerious: false)
            }
        }

        private init(_ code: TimelineEventShieldStateCode, isSerious: Bool) {
            self.isSerious = isSerious
            switch code {
            case .authenticityNotGuaranteed:
                label = "Authenticity not guaranteed"
                detail = "Whether this encrypted message is genuine can’t be confirmed on this Mac."
            case .unknownDevice:
                label = "Unknown device"
                detail = "Sent from a device that is unknown or has been deleted."
            case .unsignedDevice:
                label = "Unverified device"
                detail = "Sent from a device its owner hasn’t verified."
            case .unverifiedIdentity:
                label = "Unverified sender"
                detail = "You haven’t verified who sent this."
            case .verificationViolation:
                label = "Identity changed"
                detail = "The sender’s identity changed after you verified them."
            case .mismatchedSender:
                label = "Sender doesn’t match"
                detail = "Sent from a device that belongs to someone else, so it may not be from who it says."
            case .sentInClear:
                label = "Not encrypted"
                detail = "Sent unencrypted in an encrypted room."
            }
        }
    }
}

/// Whether a room's messages are end-to-end encrypted.
enum RoomEncryption: Equatable {
    case unknown
    case encrypted
    /// Public rooms are usually unencrypted on purpose; elsewhere it's worth noticing.
    case notEncrypted(isPublic: Bool)
}

/// Someone in the room whose encryption identity changed, which needs a word from the person
/// using Huddle before it is trusted again.
struct IdentityWarning: Equatable, Identifiable {
    let userID: String
    var name: String
    /// They had been verified: the change undoes that.
    let wasVerified: Bool
    var id: String { userID }
}

extension MessageRow.Body {
    /// Why a message can't be read, when it won't be: nil while its keys may still come.
    static func reason(undecryptable message: EncryptedMessage) -> String? {
        guard case .megolmV1AesSha2(_, let cause) = message else { return nil }
        switch cause {
        // Turned away by Settings ▸ Privacy ▸ Exclude unverified devices.
        case .unsignedDevice: return "Hidden: sent from a device its owner hasn’t verified"
        case .unknownDevice: return "Hidden: sent from an unknown or deleted device"
        case .verificationViolation: return "Hidden: the sender’s verified identity changed"
        // The sender's app wouldn't share it with this Mac.
        case .withheldForUnverifiedOrInsecureDevice: return "Not shared with this Mac, which isn’t verified"
        case .withheldBySender: return "The sender didn’t share the keys for this message"
        case .sentBeforeWeJoined: return "Sent before you joined"
        case .historicalMessageAndDeviceIsUnverified: return "Verify this Mac to read older messages"
        case .historicalMessageAndBackupIsDisabled: return "Older message, not in your key backup"
        case .unknown, .malformed: return nil
        }
    }

    init(message: MessageContent) {
        switch message.msgType {
        case .text(let content): self = .text(content.body)
        case .notice(let content): self = .text(content.body)
        case .emote(let content): self = .emote(content.body)
        case .image(let content): self = .image(ImageAttachment(content))
        case .video(let content): self = .file(FileAttachment(content))
        case .audio(let content): self = .audio(AudioAttachment(content))
        case .file(let content): self = .file(FileAttachment(content))
        case .gallery: self = .attachment(icon: "photo.on.rectangle", name: message.body)
        case .location: self = .attachment(icon: "mappin.and.ellipse", name: "Location")
        case .other(_, let body): self = .text(body)
        }
    }
}

extension ImageInfo {
    var aspectRatio: Double {
        guard let width, let height, width > 0, height > 0 else { return 1.5 }
        return Double(width) / Double(height)
    }
}

extension MessageContent {
    /// A request to verify, sent in a chat (as requests to other people are).
    var isVerificationRequest: Bool {
        if case .other(let type, _) = msgType { return type == "m.key.verification.request" }
        return false
    }
}

extension TimelineItemContent {
    /// Formats both the main-timeline preview and the thread-reply preview in a single pass,
    /// avoiding a redundant `MessageFormatter.plainText` HTML/mention parse when `threadSender` is set.
    func previewPair(sender: String?, threadSender: String?,
                     contactName: (String) -> String? = { _ in nil }) -> (main: String?, inThread: String?) {
        guard let threadSender, case .msgLike(let content) = self else {
            return (preview(sender: sender, contactName: contactName), nil)
        }
        if case .message(let message) = content.kind, case .emote = message.msgType {
            return (preview(sender: sender, contactName: contactName), nil)
        }
        guard let body = preview(sender: nil, contactName: contactName) else { return (nil, nil) }
        return (sender.map { "\($0): \(body)" } ?? body, "\(threadSender): \(body)")
    }

    /// One-line description used for room list previews and state events.
    /// `contactName` gives the user's own name for someone, for whoever joined, left or was
    /// invited.
    func preview(sender: String?, contactName: (String) -> String? = { _ in nil }) -> String? {
        let who = sender ?? "Someone"
        switch self {
        case .msgLike(let content):
            let text: String
            switch content.kind {
            case .message(let message):
                switch message.msgType {
                // A file is known by its name, not by what kind of file it is.
                case .image(let image): text = AttachmentText.line(name: image.filename, caption: image.caption, kind: "Image")
                case .video(let video): text = AttachmentText.line(name: video.filename, caption: video.caption, kind: "Video")
                case .audio(let audio):
                    text = audio.voice != nil ? "Voice message"
                        : AttachmentText.line(name: audio.filename, caption: audio.caption, kind: "Audio")
                case .file(let file): text = AttachmentText.line(name: file.filename, caption: file.caption, kind: "File")
                case .emote(let emote):
                    return "* \(who) \(MessageFormatter.plainText(text: emote.body, formatted: emote.formatted, contactName: contactName))"
                case .text(let content):
                    text = MessageFormatter.plainText(text: content.body, formatted: content.formatted, contactName: contactName)
                case .notice(let content):
                    text = MessageFormatter.plainText(text: content.body, formatted: content.formatted, contactName: contactName)
                default: text = message.isVerificationRequest ? "Verification request" : message.body
                }
            case .sticker(let body, _, _): text = AttachmentText.sticker(body)
            case .poll(let question, _, _, _, _, _, _): text = "Poll: \(question)"
            case .redacted: text = "Message deleted"
            case .unableToDecrypt(let message):
                text = MessageRow.Body.reason(undecryptable: message) ?? "Waiting for encryption keys"
            case .other, .liveLocation: text = "Message"
            }
            let line = text.replacingOccurrences(of: "\n", with: " ")
            return sender.map { "\($0): \(line)" } ?? line
        case .callInvite:
            // A one-to-one call, over by the time anyone reads this. In a direct chat, as its
            // messages are, without the name the chat already has.
            return sender.map { "\($0) called" } ?? "Called you"
        case .rtcNotification:
            return sender.map { "\($0) started a call" } ?? "Started a call"
        case .roomMembership(let userID, let displayName, let change, _):
            let target = contactName(userID) ?? ShownName.clean(displayName) ?? userID
            switch change {
            case .joined, .invitationAccepted, .knockAccepted: return "\(target) joined"
            case .left: return "\(target) left"
            case .invited: return "\(who) invited \(target)"
            case .banned, .kickedAndBanned: return "\(who) banned \(target)"
            case .unbanned: return "\(who) unbanned \(target)"
            case .kicked: return "\(who) removed \(target)"
            case .invitationRejected: return "\(target) declined the invitation"
            case .invitationRevoked: return "\(who) withdrew \(target)’s invitation"
            case .knocked: return "\(target) asked to join"
            default: return nil
            }
        case .profileChange(let displayName, let previous, _, _):
            // Both made safe to show (ShownName): a name can be chosen to read as another.
            if let new = ShownName.clean(displayName), let old = ShownName.clean(previous), new != old {
                return "\(old) changed their name to \(new)"
            }
            return "\(who) updated their profile"
        case .state(_, let content):
            switch content {
            case .roomName(let name): return "\(who) renamed the room to \(ShownName.clean(name) ?? "nothing")"
            case .roomTopic(let topic):
                // What it says now, as far as a line goes.
                guard let line = ShownName.text(topic).flatMap(RoomSummary.oneLine) else { return "\(who) removed the topic" }
                let shown = line.count > 80 ? line.prefix(79).trimmingCharacters(in: .whitespaces) + "…" : line
                return "\(who) changed the topic to “\(shown)”"
            case .roomAvatar: return "\(who) changed the room picture"
            case .roomCreate: return "\(who) created the room"
            case .roomEncryption: return "Encryption enabled"
            case .roomPinnedEvents(let change):
                switch change {
                case .added: return "\(who) pinned a message"
                case .removed: return "\(who) unpinned a message"
                case .changed: return "\(who) changed the pinned messages"
                }
            default: return nil
            }
        case .failedToParseMessageLike, .failedToParseState:
            return nil
        }
    }
}

/// The line a change to people's roles reads as: "Alice made Bob a moderator", "Bob stepped
/// down as admin". Roles go by power level as everywhere else: 100 and up admin, 50 and up
/// moderator.
enum RoleChangeNotice {
    static func text(senderID: String, senderName: String, users: [String: Int64], previousUsers: [String: Int64]?,
                     usersDefault: Int64, name: (String) -> String) -> String? {
        // A room's first power levels come with its creation, which has a line of its own.
        guard let previousUsers else { return nil }
        let changed = Set(users.keys).union(previousUsers.keys)
            .filter { (users[$0] ?? usersDefault) != (previousUsers[$0] ?? usersDefault) }
        // Only what may be done in the room changed, not anyone's role.
        guard let userID = changed.first else { return nil }
        if changed.count > 1 {
            let names = changed.map(name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            return "\(senderName) changed the roles of \(ListFormatter.localizedString(byJoining: names))"
        }
        let old = previousUsers[userID] ?? usersDefault
        let new = users[userID] ?? usersDefault
        if userID == senderID {
            guard new < old else { return "\(senderName) changed their role" }
            return new >= 50 ? "\(senderName) stepped down to \(role(new))" : "\(senderName) stepped down as \(role(old))"
        }
        let target = name(userID)
        if new >= 50, role(new) != role(old) {
            return "\(senderName) made \(target) \(role(new) == "admin" ? "an" : "a") \(role(new))"
        }
        if new < 50, old >= 50 { return "\(senderName) removed \(target) as \(role(old))" }
        return "\(senderName) changed \(target)’s role"
    }

    private static func role(_ level: Int64) -> String {
        level >= 100 ? "admin" : level >= 50 ? "moderator" : "member"
    }
}

/// What this account may do to the messages in a room, from its power levels.
struct TimelinePermissions: Equatable {
    var canDeleteOwn = true
    var canDeleteOthers = false
    var canPin = false
    /// Whether it may take part in calls: post its call membership, which Element Call needs.
    var canJoinCalls = true
    /// What it may change about the room, for the commands that change it (SlashCommands.swift).
    var canRename = false
    var canChangeAvatar = false
    var canInvite = false
    var canRemove = false
    var canBan = false
    var canChangeRoles = false

    init() {}

    init(_ levels: RoomPowerLevels) {
        canDeleteOwn = levels.canOwnUserRedactOwn()
        canDeleteOthers = levels.canOwnUserRedactOther()
        canPin = levels.canOwnUserPinUnpin()
        canJoinCalls = levels.canOwnUserSendState(stateEvent: .callMember)
        canRename = levels.canOwnUserSendState(stateEvent: .roomName)
        canChangeAvatar = levels.canOwnUserSendState(stateEvent: .roomAvatar)
        canInvite = levels.canOwnUserInvite()
        canRemove = levels.canOwnUserKick()
        canBan = levels.canOwnUserBan()
        canChangeRoles = levels.canOwnUserSendState(stateEvent: .roomPowerLevels)
    }

    /// Whether a command's need is met.
    func allows(_ need: SlashCommand.Need) -> Bool {
        switch need {
        case .name: canRename
        case .avatar: canChangeAvatar
        case .invite: canInvite
        case .remove: canRemove
        case .ban: canBan
        case .roles: canChangeRoles
        }
    }
}

extension MessageRow {
    /// What editing a message changes: its text, or the caption under a picture or recording.
    enum EditKind: Equatable {
        case text
        case emote
        case caption
    }

    /// How this message can be edited, if at all.
    var editKind: EditKind? {
        guard isEditable, eventID != nil else { return nil }
        switch body {
        case .text: return .text
        case .emote: return .emote
        case .image(let image): return image.isSticker ? nil : .caption
        case .audio, .file: return .caption
        default: return nil
        }
    }

    /// The text an edit starts from.
    var editableText: String {
        switch body {
        case .text(let text), .emote(let text): return text
        case .image(let image): return image.caption ?? ""
        case .audio(let audio): return audio.caption ?? ""
        case .file(let file): return file.caption ?? ""
        default: return ""
        }
    }

    /// Whether this is something that can be sent on to another room.
    var canForward: Bool {
        guard eventID != nil else { return false }
        switch body {
        case .text, .emote, .audio, .file, .attachment: return true
        case .image(let image): return !image.isSticker
        case .undecryptable, .redacted, .unsupported: return false
        }
    }
}

/// "Alice pinned a message", or several of them: "Alice pinned 3 messages".
struct PinNotice {
    let who: String
    /// "pinned" or "unpinned".
    let verb: String
    var count = 1

    init(who: String, verb: String, count: Int) {
        self.who = who
        self.verb = verb
        self.count = count
    }

    /// Reads a notice written by this struct (or by `TimelineItemContent.preview`).
    init?(_ text: String) {
        for verb in ["unpinned", "pinned"] {
            guard let range = text.range(of: " \(verb) ") else { continue }
            let rest = text[range.upperBound...]
            if rest == "a message" {
                count = 1
            } else if rest.hasSuffix(" messages"), let number = Int(rest.dropLast(" messages".count)) {
                count = number
            } else {
                return nil
            }
            who = String(text[..<range.lowerBound])
            self.verb = verb
            return
        }
        return nil
    }

    var text: String {
        "\(who) \(verb) " + (count == 1 ? "a message" : "\(count) messages")
    }
}
