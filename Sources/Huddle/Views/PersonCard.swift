import MatrixRustSDK
import Perception
import SwiftUI

/// Someone's card, shown over a mention of them or by their name or picture beside a message
/// they sent, as Slack's, Discord's and Element's are: who they are (your name for them, their
/// own, their Matrix ID), whether they're around, and where they stand in the room; with a
/// direct chat with them a click away, and what their row in Room Info offers besides.
struct PersonCard: View {
    let userID: String
    let timeline: RoomTimeline
    let account: AccountSession
    let media: MediaLoader
    /// What the conversation already knows of them, shown until the room says more.
    var knownName: String?
    var knownAvatarURL: String?
    /// Closes the card: before going elsewhere, or asking something in the window.
    let close: () -> Void

    @State private var found: Found?
    @State private var isNaming = false
    @State private var draftName = ""
    @State private var isOpeningChat = false
    @FocusState private var nameFocused: Bool

    /// What the room (or, for someone not in it, the server) says of them.
    private struct Found: Equatable {
        var name: String?
        var avatarURL: String?
        var standing: String
        /// Invited, or not in the room at all: not someone to verify from here.
        var isMember: Bool
    }

    private var isOwn: Bool { userID == account.userID }
    private var contactName: String? { isOwn ? nil : account.contactName(for: userID) }
    /// Their own name: in the room, else their profile's, else what the conversation calls them.
    private var ownName: String {
        found?.name.flatMap(ShownName.clean) ?? knownName.flatMap(ShownName.clean) ?? userID.matrixLocalpart
    }
    private var title: String { contactName ?? ownName }
    private var avatarURL: String? { found?.avatarURL ?? knownAvatarURL }
    private var presence: PresenceInfo? { account.presence.info(for: userID) }

    var body: some View { WithPerceptionTracking {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 12) {
                AvatarView(media: media, url: avatarURL, name: title, seed: userID, size: 56)
                    .presenceDot(presence, avatarSize: 56)
                VStack(alignment: .leading, spacing: 2) {
                    if isNaming {
                        nameField
                    } else {
                        Text(title)
                            .font(.title3.weight(.semibold))
                            .lineLimit(2)
                    }
                    // Your name for them is yours alone: theirs, beneath it, is what the room sees.
                    if contactName != nil, !isNaming {
                        Text(ownName)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(userID)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 3) {
                if let said = presence?.description {
                    Text(said)
                }
                Text(found?.standing ?? " ")
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                if isOwn {
                    Button("Edit Profile…") {
                        close()
                        account.sheet = .profile
                    }
                } else {
                    Button(action: openChat) {
                        Text("Message").frame(minWidth: 70)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isOpeningChat)
                    .keyboardShortcut(.defaultAction)
                }
                Spacer(minLength: 0)
                Menu {
                    WithPerceptionTracking { menuItems }
                } label: {
                    Image(systemName: "ellipsis.circle")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
            }
        }
        .padding(16)
        .frame(width: 300)
        .task(id: userID) { await look() }
    } }

    @ViewBuilder private var menuItems: some View {
        if !isOwn {
            Button("Set Name…", action: startNaming)
        }
        Button("Copy User ID") {
            MessageClipboard.copy(userID)
            close()
        }
        if !isOwn, found?.isMember == true, account.canVerify(userID) {
            Button("Verify \(title)…") {
                close()
                account.verify(person: userID, name: ownName)
            }
        }
        if !isOwn {
            Divider()
            if account.isIgnoring(userID) {
                Button("Stop Ignoring \(title)") {
                    close()
                    let account = account, userID = userID, name = title
                    FailureAlert.run("Couldn’t stop ignoring \(name).") { try await account.unignore(userID) }
                }
            } else {
                Button("Ignore \(title)…") {
                    close()
                    account.ignoreRequest = IgnoreRequest(userID: userID, name: title)
                }
            }
        }
    }

    /// Where your own name for them is typed, in place of the name shown: Return keeps it,
    /// Escape doesn't, and left empty they go by their own name again.
    private var nameField: some View {
        TextField("Name", text: $draftName, prompt: Text(ownName))
            .textFieldStyle(.roundedBorder)
            .focused($nameFocused)
            .onSubmit(finishNaming)
            .onExitCommand { isNaming = false }
            .accessibilityLabel("Your name for \(ownName)")
    }

    private func startNaming() {
        draftName = contactName ?? ""
        isNaming = true
        Task { @MainActor in nameFocused = true }
    }

    private func finishNaming() {
        guard isNaming else { return }
        isNaming = false
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != (contactName ?? "") else { return }
        let account = account, userID = userID
        FailureAlert.run("Couldn’t Save the Name") { try await account.setContactName(name, for: userID) }
    }

    /// Your direct chat with them, or a new one, opened to write in.
    private func openChat() {
        isOpeningChat = true
        let account = account, userID = userID, name = title
        close()
        FailureAlert.run("Couldn’t open a chat with \(name).") {
            let roomID = try await account.directChat(with: userID)
            account.wantsComposerFocus = roomID
            account.showRoom(roomID, atNewest: true)
        }
    }

    /// Who they are in the room: their name and picture here, and where they stand, as /whois
    /// says it. Someone never in it, by their profile. Whether they're around, asked for now.
    private func look() async {
        account.presence.lookUp(userID)
        if let member = try? await timeline.room.member(userId: userID) {
            var name = member.displayName
            var avatar = member.avatarUrl
            // Someone who has left has no name or picture in the room: their own, then.
            if name == nil || avatar == nil, let profile = try? await account.profile(of: userID) {
                name = name ?? profile.displayName
                avatar = avatar ?? profile.avatarUrl
            }
            let isMember = member.membership == .join
            found = Found(name: name, avatarURL: avatar,
                          standing: SlashCommand.standing(member.membership, role: member.suggestedRoleForPowerLevel,
                                                          powerLevel: member.powerLevel, reason: member.membershipChangeReason),
                          isMember: isMember)
        } else {
            let profile = try? await account.profile(of: userID)
            found = Found(name: profile?.displayName, avatarURL: profile?.avatarUrl,
                          standing: SlashCommand.standing(nil), isMember: false)
        }
    }
}

extension PersonCard {
    /// Someone's card in a room: with what the room already knows of them (their name and
    /// picture in it), or else `avatarURL`, to show until it says more.
    static func inRoom(_ userID: String, timeline: RoomTimeline, account: AccountSession, media: MediaLoader,
                       avatarURL: String? = nil, close: @escaping () -> Void) -> PersonCard {
        let member = timeline.members.first { $0.id == userID }
        return PersonCard(userID: userID, timeline: timeline, account: account, media: media,
                          knownName: member?.name, knownAvatarURL: member?.avatarURL ?? avatarURL, close: close)
    }
}

extension View {
    /// Mentions in this text show the person's card on a click, pointing at the mention. Other
    /// links go on to whatever opened them before.
    func mentionCards(timeline: RoomTimeline, media: MediaLoader) -> some View {
        modifier(MentionCards(timeline: timeline, media: media))
    }
}

private struct MentionCards: ViewModifier {
    let timeline: RoomTimeline
    let media: MediaLoader
    @State private var request: PersonCardRequest?
    @State private var anchor = ViewAnchor()
    @Environment(\.openURL) private var openElsewhere
    @Environment(\.accountSession) private var account

    func body(content: Content) -> some View {
        content
            .environment(\.openURL, OpenURLAction { url in
                guard let person = PersonLink.userID(in: url) else {
                    openElsewhere(url)
                    return .handled
                }
                request = PersonCardRequest.forClick(on: person, in: anchor.view)
                return .handled
            })
            .background(ViewAnchorReader(anchor: anchor))
            .popover(item: $request, attachmentAnchor: .rect(Self.attachment(for: request?.anchor)),
                     arrowEdge: .bottom) { request in WithPerceptionTracking {
                if let account {
                    PersonCard.inRoom(request.userID, timeline: timeline, account: account, media: media) {
                        self.request = nil
                    }
                }
            } }
    }
}

extension MentionCards {
    /// Where the card points: at the mention, or the text for VoiceOver's action. Before macOS 15,
    /// beside it instead, just left of the text on the mention's line: AppKit there, opening a
    /// popover, finds what's under the point it opens from, and looking into selectable text's
    /// links for it throws, which ends the app.
    static func attachment(for anchor: CGRect?) -> Anchor<CGRect>.Source {
        if #available(macOS 15, *) { return anchor.map { .rect($0) } ?? .bounds }
        return .rect(CGRect(x: -6, y: anchor?.midY ?? 0, width: 1, height: 1))
    }
}

/// Someone's name or picture, which shows their card on a click.
struct PersonCardButton<Label: View>: View {
    let userID: String
    let timeline: RoomTimeline
    let media: MediaLoader
    /// Their picture as shown here, for the card until the room says.
    var avatarURL: String?
    @ViewBuilder let label: Label
    @State private var showsCard = false
    @Environment(\.accountSession) private var account

    var body: some View {
        Button { showsCard = true } label: { label }
            .buttonStyle(.plain)
            .linkPointer()
            .popover(isPresented: $showsCard, arrowEdge: .bottom) { WithPerceptionTracking {
                if let account {
                    PersonCard.inRoom(userID, timeline: timeline, account: account, media: media,
                                      avatarURL: avatarURL) { showsCard = false }
                }
            } }
            .accessibilityHint("Shows who they are")
    }
}

/// A person's card asked for by a click on a mention: whose, and where it points, in the
/// coordinates of the text the mention is in (nil: at all of it, as for VoiceOver's action).
struct PersonCardRequest: Identifiable, Equatable {
    let userID: String
    var anchor: CGRect?
    var id: String { userID }

    /// The card a click on a mention's pill asks for, pointing at the pill: found from the click
    /// itself, under the pointer in the text's field (SelectableText), in `view`'s coordinates.
    @MainActor
    static func forClick(on userID: String, in view: NSView?) -> PersonCardRequest {
        PersonCardRequest(userID: userID, anchor: view.flatMap(anchor(in:)))
    }

    @MainActor
    private static func anchor(in view: NSView) -> CGRect? {
        // The click that asked, just now, in this text: not one from before, which is what
        // the app still holds when VoiceOver's action asks.
        guard let window = view.window, let event = NSApp.currentEvent, event.window === window,
              [.leftMouseDown, .leftMouseUp].contains(event.type),
              ProcessInfo.processInfo.systemUptime - event.timestamp < 1,
              view.bounds.contains(view.convert(event.locationInWindow, from: nil)) else { return nil }
        let point = event.locationInWindow
        var rect = NSRect(x: point.x - 1, y: point.y - 1, width: 2, height: 2)
        if let field = SelectableText.field(in: window, at: point),
           let link = SelectableText.linkRect(in: field, at: point) {
            rect = field.convert(link, to: nil)
        }
        var local = view.convert(rect, from: nil)
        if !view.isFlipped { local.origin.y = view.bounds.height - local.maxY }
        return local
    }
}

/// The view under a SwiftUI view, for AppKit to find where in it something is (`ViewAnchor`).
@MainActor
final class ViewAnchor {
    weak var view: NSView?
}

struct ViewAnchorReader: NSViewRepresentable {
    let anchor: ViewAnchor

    func makeNSView(context: Context) -> NSView {
        let view = PassThrough()
        anchor.view = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        anchor.view = view
    }

    /// Takes no clicks: they go to what's over it.
    private final class PassThrough: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}
