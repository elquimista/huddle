import MatrixRustSDK
import SwiftUI
import Perception

// MARK: - Rail

/// Down the left of the sidebar: Home (direct chats and rooms in no space), then the account's
/// spaces, the spaces it has been invited to, and a way to make a new one. There for every
/// account, one without spaces too, as Element's and Slack's are: where spaces are found, and
/// made, and the sidebar the same shape whichever account is shown.
struct SpaceRail: View {
    let account: AccountSession

    var body: some View { WithPerceptionTracking {
        VStack(spacing: 0) {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 2) {
                    RailSpaceButton(account: account, kind: .home)
                    ForEach(account.spaces, id: \.roomId) { space in WithPerceptionTracking {
                        RailSpaceButton(account: account, kind: .space(space))
                    } }
                    ForEach(account.invitedSpaces) { invite in WithPerceptionTracking {
                        RailSpaceButton(account: account, kind: .invite(invite))
                    } }
                }
                .padding(.vertical, 3)
            }
            // At the foot of the rail, as Mac sidebars keep their add buttons: a tile among the
            // spaces looked like one more space.
            NewSpaceButton { account.sheet = .newSpace }
                .padding(.vertical, 4)
        }
        .frame(width: 54)
    } }
}

/// A plain plus, with a light background while pointed at.
private struct NewSpaceButton: View {
    let action: () -> Void
    @Environment(\.isShown) private var isShown
    @State private var isHovering = false

    var body: some View { WithPerceptionTracking {
        Button(action: action) {
            Image(systemName: "plus")
                .font(.system(size: 15))
                .foregroundStyle(isHovering ? .primary : .secondary)
                .frame(width: 30, height: 26)
                .background(Color.primary.opacity(isHovering ? 0.08 : 0),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(.horizontal, 12)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        .help(isShown ? "New space" : "")
        .accessibilityLabel("New Space")
    } }
}

private struct RailSpaceButton: View {
    let account: AccountSession
    let kind: Kind
    @Environment(\.isShown) private var isShown

    enum Kind: Equatable {
        case home
        case space(SpaceRoom)
        case invite(RoomSummary)
    }

    /// The corner radius of a space's 34-point square, as `AvatarView` draws it.
    static let corner: CGFloat = 34 * 0.27

    /// An invitation open in the main area is the one selected, whatever the list shows.
    private var isBrowsingInvite: Bool {
        guard let id = account.browsingSpaceID else { return false }
        return account.invitedSpaces.contains { $0.id == id }
    }

    private var isSelected: Bool {
        // Just chosen: shown at once, while the room list and the main area catch up.
        if let choice = account.railChoice {
            switch (kind, choice) {
            case (.home, .home): return true
            case (.space(let space), .space(let id)): return space.roomId == id
            case (.invite(let invite), .invite(let id)): return invite.id == id
            default: return false
            }
        }
        return switch kind {
        case .home: account.selectedSpaceID == nil && !isBrowsingInvite
        case .space(let space): account.selectedSpaceID == space.roomId && !isBrowsingInvite
        case .invite(let invite): account.browsingSpaceID == invite.id
        }
    }

    /// Its key in the Go menu, for its tooltip: ⌘1 for Home, ⌘2 to ⌘9 for the first eight spaces.
    private var shortcut: String? {
        switch kind {
        case .home: RailShortcut.homeLabel
        case .space(let space): account.spaces.firstIndex { $0.roomId == space.roomId }.flatMap(RailShortcut.spaceLabel(at:))
        case .invite: nil
        }
    }

    /// The space whose rooms this stands for; nil for Home.
    private var spaceID: String? {
        if case .space(let space) = kind { space.roomId } else { nil }
    }

    var body: some View { WithPerceptionTracking {
        let isInvite = if case .invite = kind { true } else { false }
        let badge = isInvite ? nil : account.spaceBadge(for: spaceID)
        RailIcon(kind: kind,
                 shortcut: shortcut,
                 media: account.media,
                 isSelected: isSelected,
                 isShown: isShown,
                 attention: badge.map {
                     RailIcon.Attention(count: $0.count, urgent: $0.urgent, hasUnread: $0.hasUnread, reminders: $0.reminders)
                 },
                 canEdit: spaceID.map { account.editableSpaceIDs.contains($0) } ?? false,
                 hasUnreadRooms: badge?.hasUnreadRooms ?? false,
                 actions: actions)
            .equatable()
    } }

    private var actions: RailIcon.Actions {
        let account = account
        let kind = kind
        let spaceID = spaceID
        return RailIcon.Actions(
            select: {
                switch kind {
                case .home: account.choose(inRail: .home)
                case .space(let space): account.choose(inRail: .space(space.roomId))
                case .invite(let invite): account.choose(inRail: .invite(invite.id))
                }
            },
            browse: { if let spaceID { account.browse(space: spaceID) } },
            edit: { if let spaceID { account.editDetails(ofSpace: spaceID) } },
            newRoom: { if let spaceID { account.sheet = .newRoom(inSpace: spaceID) } },
            addRooms: { if let spaceID { account.sheet = .addRooms(toSpace: spaceID) } },
            newSection: { if let spaceID { account.askForNewSection(inSpace: spaceID) } },
            markAllRead: { account.markAllRead(inSpace: spaceID) },
            leave: { if let spaceID { account.sheet = .leaveSpace(spaceID) } },
            accept: {
                guard case .invite(let invite) = kind else { return }
                FailureAlert.run("Couldn’t Join the Space") { try await account.acceptSpaceInvite(invite.id) }
            },
            decline: {
                guard case .invite(let invite) = kind else { return }
                FailureAlert.run("Couldn’t Decline the Invitation") { try await account.declineSpaceInvite(invite.id) }
            })
    }
}

/// A space, Home or an invitation in the rail, drawn from plain values so it redraws only when
/// one of them changes. Its tooltip is SwiftUI's, which starts over whenever the view it's on is
/// redrawn: reading the account itself, the icon redrew whenever any room changed, in a busy
/// account more often than the tooltip's delay, and the tooltip never came.
private struct RailIcon: View, Equatable {
    struct Attention: Equatable {
        var count: Int
        var urgent: Int
        var hasUnread: Bool
        /// Of the count, reminders come due in its rooms.
        var reminders = 0
    }

    /// What its click and its menu do. Left out of comparing: they do the same each time.
    struct Actions {
        let select: () -> Void
        let browse: () -> Void
        let edit: () -> Void
        let newRoom: () -> Void
        let addRooms: () -> Void
        let newSection: () -> Void
        let markAllRead: () -> Void
        let leave: () -> Void
        let accept: () -> Void
        let decline: () -> Void
    }

    let kind: RailSpaceButton.Kind
    /// Its key in the Go menu ("⌘1"), said in its tooltip.
    let shortcut: String?
    let media: MediaLoader
    let isSelected: Bool
    let isShown: Bool
    /// Its rooms' unread state; nil for an invitation.
    let attention: Attention?
    /// Whether the account may add rooms to the space.
    let canEdit: Bool
    let hasUnreadRooms: Bool
    let actions: Actions

    static func == (lhs: RailIcon, rhs: RailIcon) -> Bool {
        lhs.kind == rhs.kind && lhs.shortcut == rhs.shortcut && lhs.media === rhs.media
            && lhs.isSelected == rhs.isSelected && lhs.isShown == rhs.isShown
            && lhs.attention == rhs.attention && lhs.canEdit == rhs.canEdit && lhs.hasUnreadRooms == rhs.hasUnreadRooms
    }

    private static var corner: CGFloat { RailSpaceButton.corner }
    /// Home's colours: the app icon's green (Scripts/make-icon.swift).
    private static let homeTop = Color(.sRGB, red: 0.40, green: 0.90, blue: 0.42)
    private static let homeBottom = Color(.sRGB, red: 0.08, green: 0.70, blue: 0.24)

    /// The selected space's ring, and the gap between it and the space's square.
    private static let ringWidth: CGFloat = 2.5
    private static let ringGap: CGFloat = 2

    /// Its own, not part of comparing: only this icon redraws as the pointer comes and goes.
    @State private var isHovering = false

    var body: some View { WithPerceptionTracking {
        // The selected space has a ring around it, a gap apart, in the text colour: it stands out
        // against a space's picture whatever its colours, as the accent colour would not on one
        // of the same colour. It shows at once, with no animation, while the room list and the
        // conversation are drawn just after. Pointed at, another has the same ring, faint: what
        // a click will do.
        icon
            .padding(3)
            .overlay {
                if isSelected || isHovering {
                    // Out past the 3-point margin around the square.
                    let outset = Self.ringGap + Self.ringWidth - 3
                    RoundedRectangle(cornerRadius: Self.corner + Self.ringGap + Self.ringWidth, style: .continuous)
                        .strokeBorder(isSelected ? AnyShapeStyle(.primary) : AnyShapeStyle(Color.primary.opacity(0.22)),
                                      lineWidth: Self.ringWidth)
                        .padding(-outset)
                        .transition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.12), value: isHovering)
            // After the ring, so a badge on the corner cuts a gap in it too.
            .railBadge(badge)
            .contentShape(RoundedRectangle(cornerRadius: Self.corner + 3, style: .continuous))
            .onHoverInFrontWindow { isHovering = $0 }
            .onAppear { if DevHooks.hoveredNames.contains(name) { isHovering = true } }
            .padding(RailBadge.overhang)
            .onTapGesture(perform: actions.select)
            .help(isShown ? help : "")
            .contextMenu { WithPerceptionTracking { menu } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            // The tooltip's key, which VoiceOver doesn't get from the tooltip of a combined element.
            .accessibilityHint(shortcut.map { "Keyboard shortcut \($0)" } ?? "")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction(.default, actions.select)
    } }

    @ViewBuilder private var icon: some View {
        switch kind {
        case .home:
            // A space of Huddle's own, as solid as the others: the app icon's green, top to
            // bottom, under a white house.
            Image(systemName: "house.fill")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(LinearGradient(colors: [Self.homeTop, Self.homeBottom], startPoint: .top, endPoint: .bottom),
                            in: RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
        case .space(let space):
            AvatarView(media: media, url: space.avatarUrl, name: space.shownName,
                       seed: space.roomId, size: 34, isSquare: true)
        case .invite(let invite):
            // Faded until joined, and marked by its red dot.
            AvatarView(media: media, url: invite.avatarURL, name: invite.name,
                       seed: invite.id, size: 34, isSquare: true)
                .opacity(0.5)
        }
    }

    /// As the account's own badge: rooms with notifications, red when any of them needs
    /// attention now; a grey dot when there is only something unread. An invitation has a red dot.
    private var badge: RailBadge? {
        guard let attention else { return .dot(.red, size: 10) }
        if let count = RailBadge.count(urgent: attention.urgent, other: attention.count) { return count }
        return attention.hasUnread ? .dot(Color(nsColor: .tertiaryLabelColor)) : nil
    }

    /// Its name with its key, as the account avatars' tooltips have them: "Work (⌘1)".
    private var help: String {
        let key = shortcut.map { " (\($0))" } ?? ""
        return switch kind {
        case .home: "Home\(key)\nDirect chats and rooms that aren’t in a space"
        case .space(let space): space.shownName + key
        case .invite(let invite): "Invitation to \(invite.name)"
        }
    }

    private var name: String {
        switch kind {
        case .home: "Home"
        case .space(let space): space.shownName
        case .invite(let invite): invite.name
        }
    }

    private var accessibilityLabel: String {
        switch kind {
        case .invite(let invite): return "Invitation to \(invite.name)"
        case .home, .space:
            // As the account's says it: rooms and reminders apart.
            let reminders = attention?.reminders ?? 0
            let rooms = (attention?.count ?? 0) - reminders
            var parts = [name]
            if rooms > 0 { parts.append("\(rooms) with new messages") }
            if reminders > 0 { parts.append("\(reminders) reminder\(reminders == 1 ? "" : "s") due") }
            return parts.joined(separator: ", ")
        }
    }

    @ViewBuilder private var menu: some View {
        switch kind {
        case .home:
            Button("Mark All as Read", action: actions.markAllRead)
                .disabled(!hasUnreadRooms)
        case .space:
            Button("Browse Rooms", action: actions.browse)
            if canEdit {
                Button("Edit Space…", action: actions.edit)
                Button("New Room…", action: actions.newRoom)
                Button("Add Existing Rooms…", action: actions.addRooms)
            }
            // Yours alone, so whoever may change the space.
            Button("New Section…", action: actions.newSection)
            Divider()
            Button("Mark All as Read", action: actions.markAllRead)
                .disabled(!hasUnreadRooms)
            Divider()
            Button("Leave Space…", action: actions.leave)
        case .invite:
            Button("Accept Invitation", action: actions.accept)
            Button("Decline Invitation", action: actions.decline)
        }
    }
}

// MARK: - Room list header

/// Above the room list while it is narrowed to a space: whose rooms these are, a way to
/// browse all of them (joined or not), and what can be done in it.
struct SpaceListHeader: View {
    let account: AccountSession
    let spaceID: String
    @Environment(\.isShown) private var isShown
    @State private var isHovering = false

    private var space: SpaceRoom? { account.spaces.first { $0.roomId == spaceID } }
    private var isBrowsing: Bool { account.browsingSpaceID == spaceID }

    var body: some View { WithPerceptionTracking {
        HStack(spacing: 4) {
            Button {
                account.browse(space: spaceID)
            } label: {
                HStack(spacing: 8) {
                    AvatarView(media: account.media, url: space?.avatarUrl, name: account.spaceName(spaceID),
                               seed: spaceID, size: 22, isSquare: true)
                    Text(account.spaceName(spaceID))
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 5)
                .background {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isBrowsing ? AnyShapeStyle(.quaternary) : AnyShapeStyle(isHovering ? Color.primary.opacity(0.05) : .clear))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHoverInFrontWindow { isHovering = $0 }
            .help(isShown ? "Browse every room in this space" : "")
            .accessibilityHint("Shows every room in this space, including ones you haven’t joined")
            Menu { WithPerceptionTracking {
                Button("Browse Rooms") { account.browse(space: spaceID) }
                if account.editableSpaceIDs.contains(spaceID) {
                    Button("Edit Space…") { account.editDetails(ofSpace: spaceID) }
                    Button("New Room…") { account.sheet = .newRoom(inSpace: spaceID) }
                    Button("Add Existing Rooms…") { account.sheet = .addRooms(toSpace: spaceID) }
                }
                // Yours alone, so whoever may change the space.
                Button("New Section…") { account.askForNewSection(inSpace: spaceID) }
                Divider()
                Button("Mark All as Read") { account.markAllRead(inSpace: spaceID) }
                    .disabled(!account.hasUnreadRooms(inSpace: spaceID))
                Divider()
                Button("Leave Space…") { account.sheet = .leaveSpace(spaceID) }
            } } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(isShown ? "More for this space" : "")
            .accessibilityLabel("More for \(account.spaceName(spaceID))")
        }
        .padding(.leading, 10)
        .padding(.trailing, 12)
        .padding(.bottom, 4)
    } }
}

// MARK: - Browsing a space

/// One level of a space's hierarchy as the server describes it: its rooms and the spaces
/// within it, joined or not.
@MainActor @Perceptible
final class SpaceDirectory {
    let spaceID: String
    private(set) var space: SpaceRoom?
    private(set) var rooms: [SpaceRoom] = []
    private(set) var isLoading = true
    private(set) var hasMore = true
    private(set) var error: String?

    @PerceptionIgnored private var list: SpaceRoomList?
    @PerceptionIgnored private var handles: [TaskHandle] = []
    @PerceptionIgnored private let service: SpaceService?

    init(account: AccountSession, spaceID: String) {
        self.spaceID = spaceID
        service = account.spaceService
        Task { await load() }
    }

    /// Fetches the first page of the space's rooms and only then shows them, so loading
    /// again (after rooms are added, say) swaps the list in place instead of emptying it.
    private func load() async {
        guard let service else {
            isLoading = false
            return
        }
        do {
            let list = try await service.spaceRoomList(spaceId: spaceID)
            try await list.paginate()
            handles.forEach { $0.cancel() }
            handles = []
            self.list = list
            space = list.space() ?? space
            error = nil
            // Starts with everything loaded so far, then follows changes.
            handles.append(await list.subscribeToRoomUpdate(listener: SpaceRoomsListener { [weak self] updates in
                Task { @MainActor in
                    guard let self else { return }
                    var rooms = self.rooms
                    for update in updates { rooms.apply(update.diff) }
                    self.rooms = rooms
                }
            }))
            handles.append(list.subscribeToPaginationStateUpdates(listener: SpacePaginationListener { [weak self] state in
                Task { @MainActor in self?.paginationChanged(to: state) }
            }))
            paginationChanged(to: list.paginationState())
        } catch {
            if rooms.isEmpty { self.error = error.actionMessage }
            isLoading = false
        }
    }

    private func paginationChanged(to state: SpaceRoomListPaginationState) {
        switch state {
        case .loading:
            isLoading = true
        case .idle(let endReached):
            isLoading = false
            hasMore = !endReached
        }
    }

    func loadMore() async {
        guard hasMore, !isLoading, let list else { return }
        try? await list.paginate()
    }

    /// Asks the server again, to pick up rooms added or removed here.
    func reload() async {
        await load()
    }

    func stop() {
        handles.forEach { $0.cancel() }
        handles = []
    }
}

/// The main area while browsing a space: what the space is, and every room and space in it,
/// with a way into each. Spaces within it open in place, with a path back.
struct SpaceBrowserView: View {
    let account: AccountSession
    let spaceID: String
    /// The spaces opened within this one, innermost last.
    @State private var path: [String] = []

    private var currentID: String { path.last ?? spaceID }

    var body: some View { WithPerceptionTracking {
        VStack(spacing: 0) {
            if !path.isEmpty { breadcrumb }
            SpaceLevelView(account: account, spaceID: currentID, isTopLevel: path.isEmpty) { inner in
                withAnimation(.snappy(duration: 0.25)) { path.append(inner) }
            }
            .id(currentID)
            .transition(.opacity)
        }
        .shownTitle(account.spaceName(spaceID))
    } }

    /// "Work › Mobile", each part a way back to it.
    private var breadcrumb: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(.snappy(duration: 0.25)) { _ = path.removeLast() }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 22, height: 22)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Back")
            ForEach(Array(([spaceID] + path).enumerated()), id: \.offset) { index, id in WithPerceptionTracking {
                if index > 0 {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                Button(account.spaceName(id)) {
                    withAnimation(.snappy(duration: 0.25)) { path = Array(path.prefix(index)) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(index == path.count ? .primary : .secondary)
                .fontWeight(index == path.count ? .semibold : .regular)
                .disabled(index == path.count)
            } }
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 1) }
    }
}

/// One space's page: its header, and the rooms and spaces in it.
private struct SpaceLevelView: View {
    let account: AccountSession
    let spaceID: String
    let isTopLevel: Bool
    let openSpace: (String) -> Void
    @State private var directory: SpaceDirectory?
    @State private var joining: Set<String> = []
    @State private var failure: String?
    @State private var inviter: Inviter?
    /// The space's own details, once joined: its name, topic and picture as they change, and
    /// which of them this account may change.
    @State private var details: RoomDetails?
    @State private var isEditing = false
    @State private var draftName = ""
    @State private var draftTopic = ""
    @State private var isSaving = false
    @State private var isChangingPicture = false
    @FocusState private var isNameFocused: Bool

    private struct Inviter {
        let userID: String
        let name: String
        let avatarURL: String?
    }

    private var invite: RoomSummary? {
        account.allRooms.first { $0.id == spaceID && $0.isInvite }
    }

    var body: some View { WithPerceptionTracking {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.horizontal, 24)
                    .padding(.top, 24)
                    .padding(.bottom, 18)
                Divider().padding(.horizontal, 24)
                if let directory { contents(directory) }
            }
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onAppear {
            if directory == nil { directory = SpaceDirectory(account: account, spaceID: spaceID) }
            followDetails()
        }
        // Joined just now, from the invitation on this page.
        .onChanged(of: invite == nil) { followDetails() }
        // Edit Space… in the space's menu: its name and topic, ready to change, once it's known
        // which of them may be.
        .task(id: account.asksToEditSpace) {
            guard account.asksToEditSpace == spaceID else { return }
            account.asksToEditSpace = nil
            for _ in 0..<40 where !canEditText {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if canEditText { startEditing() }
        }
        .task(id: invite?.id) {
            guard invite != nil, let member = try? await account.room(id: spaceID)?.inviter() else { return }
            inviter = Inviter(userID: member.userId,
                              name: ShownName.person(member.displayName, userID: member.userId,
                                                     isAmbiguous: member.isNameAmbiguous),
                              avatarURL: member.avatarUrl)
        }
        .onDisappear {
            directory?.stop()
            directory = nil
            details?.stop()
            details = nil
        }
        // Rooms joined, added or taken out, here or on another device.
        .onChanged(of: account.roomIDs(inSpace: spaceID)) {
            Task { await directory?.reload() }
        }
    } }

    // MARK: Header

    private var canEditText: Bool { details.map { $0.canChangeName || $0.canChangeTopic } ?? false }

    /// The space's details followed once it's joined (not while only invited, or for one inside
    /// it not joined, which can't be changed from here).
    private func followDetails() {
        guard details == nil, invite == nil, let room = account.room(id: spaceID), room.membership() == .joined else { return }
        details = RoomDetails(room: room, ownUserID: account.userID, loadsMembers: false)
    }

    private var header: some View {
        let space = directory?.space
        // As the space has them now, changed here or elsewhere; the server's description of the
        // space until they're known.
        let name = details.flatMap { $0.name.isEmpty ? nil : $0.name } ?? space?.shownName ?? account.spaceName(spaceID)
        let topic = details.map(\.topic) ?? ShownName.text(space?.topic)
        return HStack(alignment: .top, spacing: 16) {
            picture(name: name, fallbackURL: space?.avatarUrl ?? invite?.avatarURL)
            VStack(alignment: .leading, spacing: 6) {
                if isEditing, let details {
                    editor(details)
                } else {
                    text(name: name, topic: topic)
                }
            }
            Spacer(minLength: 0)
        }
    }

    /// The space's picture: clicked to change it, where that's allowed.
    @ViewBuilder private func picture(name: String, fallbackURL: String?) -> some View {
        if let details {
            let url = details.avatarURL
            EditableAvatar(
                canChange: details.canChangeAvatar, isBusy: isChangingPicture, hasPicture: url != nil,
                chooseMessage: "Choose a picture for “\(name)”",
                choose: { file in changePicture { try await details.setAvatar(from: file) } },
                remove: { changePicture { try await details.removeAvatar() } },
                showLarge: url.map { url in { viewPicture(url, name: name) } },
                cornerRadius: 64 * 0.27,
                picture: {
                    AvatarView(media: account.media, url: url, name: name, seed: spaceID, size: 64, isSquare: true)
                })
        } else {
            AvatarView(media: account.media, url: fallbackURL, name: name, seed: spaceID, size: 64, isSquare: true)
        }
    }

    private func changePicture(_ work: @escaping () async throws -> Void) {
        isChangingPicture = true
        failure = nil
        Task {
            do { try await work() } catch { failure = error.actionMessage }
            isChangingPicture = false
        }
    }

    /// The picture at full size, in the viewer messages' pictures open in.
    private func viewPicture(_ url: String, name: String) {
        guard let image = ImageAttachment(picture: url, name: name) else { return }
        ImageViewerState.shared.open(image, media: account.media, placeholder: account.media.cached(url: url, size: 64))
    }

    /// The name and topic, changed where they show, as a room's are in Room Info.
    private func editor(_ details: RoomDetails) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if details.canChangeName {
                TextField("Name", text: $draftName, prompt: Text("Name"))
                    .textFieldStyle(.roundedBorder)
                    .focused($isNameFocused)
                    .onSubmit(save)
            }
            if details.canChangeTopic {
                TextField("Topic", text: $draftTopic, prompt: Text("What the space is for"), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(2...6)
            }
            if let failure {
                Text(failure)
                    .font(.callout)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if isSaving { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") {
                    isEditing = false
                    failure = nil
                }
                .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving || details.canChangeName && draftName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .frame(maxWidth: 420)
        .task {
            // Once the field is in the window: asked for as it appears, the keyboard can stay where it was.
            try? await Task.sleep(for: .milliseconds(60))
            isNameFocused = details.canChangeName
        }
    }

    private func startEditing() {
        guard let details else { return }
        draftName = details.name
        draftTopic = details.topic ?? ""
        failure = nil
        isEditing = true
    }

    private func save() {
        guard let details, !isSaving else { return }
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        let topic = draftTopic.trimmingCharacters(in: .whitespacesAndNewlines)
        isSaving = true
        failure = nil
        Task {
            do {
                if details.canChangeName, !name.isEmpty, name != details.name { try await details.setName(name) }
                if details.canChangeTopic, topic != (details.topic ?? "") { try await details.setTopic(topic) }
                isEditing = false
            } catch {
                failure = error.actionMessage
            }
            isSaving = false
        }
    }

    @ViewBuilder private func text(name: String, topic: String?) -> some View {
        let space = directory?.space
        Text(name)
            .font(.title2.weight(.semibold))
            .textSelection(.enabled)
        if let topic, !topic.isEmpty {
            Text(topic)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        if let inviter, invite != nil {
            HStack(spacing: 6) {
                AvatarView(media: account.media, url: inviter.avatarURL, name: inviter.name,
                           seed: inviter.userID, size: 18)
                Text("\(Text(inviter.name).fontWeight(.semibold)) invited you")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .help(inviter.userID)
        } else if let space, let summary = summary(of: space) {
            Text(summary)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        actions
            .padding(.top, 6)
        if let failure {
            Text(failure)
                .font(.callout)
                .foregroundStyle(.red)
        }
    }

    @ViewBuilder private var actions: some View {
        if invite != nil {
            HStack(spacing: 8) {
                Button("Accept Invitation") {
                    act {
                        try await account.acceptSpaceInvite(spaceID)
                        await directory?.reload()
                    }
                }
                .buttonStyle(.borderedProminent)
                Button("Decline") { act { try await account.declineSpaceInvite(spaceID) } }
            }
        } else if directory?.space?.state != .joined, !isTopLevel, let space = directory?.space {
            Button("Join Space") { join(space) }
                .buttonStyle(.borderedProminent)
                .disabled(joining.contains(space.roomId))
        } else {
            HStack(spacing: 8) {
                if canEditText {
                    Button("Edit Name and Topic…", action: startEditing)
                }
                if account.editableSpaceIDs.contains(spaceID) {
                    Button("New Room…") { account.sheet = .newRoom(inSpace: spaceID) }
                    Button("Add Existing Rooms…") { account.sheet = .addRooms(toSpace: spaceID) }
                }
                if isTopLevel {
                    Button("Leave Space…") { account.sheet = .leaveSpace(spaceID) }
                }
            }
        }
    }

    /// "3 members · 4 rooms · Public", leaving out what isn't known (as for a space only
    /// invited to, whose members the server doesn't share).
    private func summary(of space: SpaceRoom) -> String? {
        var parts: [String] = []
        let members = space.numJoinedMembers
        if members > 0 { parts.append(members == 1 ? "1 member" : "\(members) members") }
        // Counted from the list once it is all here: the space's own count can include rooms
        // since taken out of it.
        let loaded = directory?.rooms.filter { $0.roomId != spaceID }.count ?? 0
        let rooms = directory?.hasMore == false ? loaded : max(Int(space.childrenCount), loaded)
        if rooms > 0 { parts.append(rooms == 1 ? "1 room" : "\(rooms) rooms") }
        if space.joinRule == .public { parts.append("Public") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // MARK: Contents

    @ViewBuilder private func contents(_ directory: SpaceDirectory) -> some View {
        let rooms = directory.rooms.filter { $0.roomId != spaceID }
        if rooms.isEmpty {
            if directory.isLoading {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(40)
            } else if let error = directory.error {
                EmptyState("Can’t Show This Space", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
                    .padding(.top, 30)
            } else {
                EmptyState("No Rooms Yet", systemImage: "square.stack",
                                       description: Text(account.editableSpaceIDs.contains(spaceID)
                                                         ? "Create a room here, or add rooms you’re already in."
                                                         : "Nobody has added a room to this space yet."))
                    .padding(.top, 30)
            }
        } else {
            LazyVStack(alignment: .leading, spacing: 0) { WithPerceptionTracking {
                // Anything here can be taken out by someone who can change the space: a space
                // within it too, which goes back to the rail (the only place to do that, as the
                // room list doesn't show the spaces in a space).
                let canRemove = invite == nil && account.editableSpaceIDs.contains(spaceID)
                ForEach(rooms, id: \.roomId) { room in WithPerceptionTracking {
                    SpaceRoomRow(account: account, room: room, isJoining: joining.contains(room.roomId),
                                 isPreview: invite != nil, open: { open(room) }, join: { join(room) },
                                 removal: canRemove ? ("Remove from \(account.spaceName(spaceID))", { remove(room) }) : nil)
                        .onAppear {
                            if room.roomId == rooms.last?.roomId { Task { await directory.loadMore() } }
                        }
                    Divider().padding(.leading, 76).padding(.trailing, 24)
                } }
                if directory.isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(16)
                }
            } }
            .padding(.top, 6)
        }
    }

    private func open(_ room: SpaceRoom) {
        if room.roomType == .space {
            openSpace(room.roomId)
        } else if room.state == .joined {
            account.selectedRoomID = room.roomId
        }
    }

    private func join(_ room: SpaceRoom) {
        joining.insert(room.roomId)
        failure = nil
        Task {
            defer { joining.remove(room.roomId) }
            do {
                try await account.join(roomID: room.roomId, via: room.via)
                if room.roomId == spaceID {
                    await directory?.reload()
                } else if room.roomType != .space {
                    account.selectedRoomID = room.roomId
                }
            } catch {
                failure = "Couldn’t join \(room.shownName): \(error.actionMessage)"
            }
        }
    }

    /// Takes a room or space out of this one, for everyone in it. It stays as it is otherwise:
    /// a space taken out is in the rail again, if the account is in it.
    private func remove(_ room: SpaceRoom) {
        FailureAlert.run("Couldn’t Remove “\(room.shownName)”") {
            try await account.removeRoom(room.roomId, fromSpace: spaceID)
            await directory?.reload()
        }
    }

    private func act(_ work: @escaping () async throws -> Void) {
        failure = nil
        Task {
            do { try await work() } catch { failure = error.actionMessage }
        }
    }
}

/// A room or space in a space: what it is, how many are in it, and joining or going into it.
private struct SpaceRoomRow: View {
    let account: AccountSession
    let room: SpaceRoom
    let isJoining: Bool
    /// In a space only invited to: shown, but not to be joined or opened until it is accepted.
    let isPreview: Bool
    let open: () -> Void
    let join: () -> Void
    /// Taking it out of the space shown, where that's allowed: the menu item's title, and doing it.
    var removal: (title: String, perform: () -> Void)?
    @State private var isHovering = false

    private var isSpace: Bool { room.roomType == .space }
    private var isJoined: Bool { room.state == .joined }
    private var opens: Bool { !isPreview && (isJoined || isSpace) }

    var body: some View { WithPerceptionTracking {
        HStack(alignment: .center, spacing: 14) {
            AvatarView(media: account.media, url: room.avatarUrl, name: room.shownName,
                       seed: room.roomId, size: 38, isSquare: isSpace)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(room.shownName)
                        .fontWeight(.semibold)
                        .lineLimit(1)
                    if isSpace {
                        Text("Space")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                if let topic = ShownName.text(room.topic) {
                    Text(topic)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if !details.isEmpty {
                    Text(details)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer(minLength: 12)
            if !isPreview { trailing }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(isHovering && opens ? Color.primary.opacity(0.05) : .clear,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .padding(.horizontal, 12)
        .contentShape(Rectangle())
        .onTapGesture { if opens { open() } }
        .onHoverInFrontWindow { isHovering = $0 }
        .contextMenu { WithPerceptionTracking {
            if let removal { Button(removal.title, action: removal.perform) }
        } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isPreview ? [] : .isButton)
        .accessibilityAction(.default) {
            if opens { open() } else if !isPreview, !isJoined { join() }
        }
        .accessibilityActions {
            if !isPreview, !isJoined, !isJoining {
                Button(room.state == .invited ? "Accept" : "Join", action: join)
            }
            if let removal { Button(removal.title, action: removal.perform) }
        }
    } }

    private var details: String {
        var parts: [String] = []
        if room.numJoinedMembers > 0 {
            parts.append(room.numJoinedMembers == 1 ? "1 member" : "\(room.numJoinedMembers) members")
        }
        if isSpace, room.childrenCount > 0 {
            parts.append(room.childrenCount == 1 ? "1 room" : "\(room.childrenCount) rooms")
        }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder private var trailing: some View {
        if isJoining {
            ProgressView().controlSize(.small)
        } else if isJoined {
            if isSpace {
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.tertiary)
            } else {
                Text("Joined")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } else if room.state == .invited {
            Button("Accept", action: join)
        } else {
            HStack(spacing: 10) {
                Button("Join", action: join)
                if isSpace {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        }
    }
}

/// The Go menu's keys for the rail, in its order from the top: ⌘1 for Home, the first of the
/// rail's tiles, and ⌘2 to ⌘9 for the first eight spaces below it, as Element numbers them.
enum RailShortcut {
    static let home = KeyboardShortcut("1", modifiers: .command)
    static let homeLabel = "⌘1"

    static func space(at index: Int) -> KeyboardShortcut? {
        index < 8 ? KeyboardShortcut(KeyEquivalent(Character("\(index + 2)")), modifiers: .command) : nil
    }

    static func spaceLabel(at index: Int) -> String? {
        index < 8 ? "⌘\(index + 2)" : nil
    }
}
