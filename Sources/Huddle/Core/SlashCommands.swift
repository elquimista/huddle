import Foundation
import MatrixRustSDK

/// The commands that can be typed in a message field, as in Element: a "/" and the command's
/// name at the start of the message, then what it needs. "/me waves" sends an action, "/topic
/// Lunch plans" sets the room's topic. A message that's to start with a "/" starts with two
/// ("//"), and is sent with one.
enum SlashCommand: String, CaseIterable, Identifiable {
    // Sending a message, of a kind
    case me, spoiler, shrug, tableflip, unflip, lenny, plain, html, rainbow, rainbowme
    // Sending one with an effect (ChatEffects.swift)
    case confetti, fireworks, rainfall, snowfall, spaceinvaders, hearts
    // Changing the room
    case topic, roomname, roomavatar, invite, join, leave, remove, ban, unban, op, deop
    // The room, as you have it
    case mute, unmute, who, search, jumptodate, converttodm, converttoroom
    // Yourself, and others
    case nick, myroomnick, myavatar, myroomavatar, away, msg, whois, ignore, unignore

    var id: String { rawValue }

    /// Other names it goes by, as in Element.
    var aliases: [String] {
        switch self {
        case .join: ["j", "goto"]
        case .leave: ["part"]
        case .remove: ["kick"]
        default: []
        }
    }

    /// What it takes, as Element writes it: <needed>, [<if you like>].
    var usage: String {
        switch self {
        case .me, .spoiler, .plain, .rainbow, .rainbowme: "<message>"
        case .confetti, .fireworks, .rainfall, .snowfall, .spaceinvaders, .hearts: "[<message>]"
        case .html: "<html>"
        case .shrug, .tableflip, .unflip, .lenny: "[<message>]"
        case .topic: "[<topic>]"
        case .roomname: "<name>"
        case .invite, .deop, .unban, .whois, .ignore, .unignore: "<user-id>"
        case .join: "<room-address>"
        case .leave, .mute, .unmute, .who, .away, .converttodm, .converttoroom: ""
        case .jumptodate: "<date>"
        case .remove, .ban: "<user-id> [<reason>]"
        case .op: "<user-id> [<power-level>]"
        case .nick: "<display-name>"
        case .myroomnick: "[<display-name>]"
        case .roomavatar, .myavatar, .myroomavatar: "[<mxc-url>]"
        case .search: "[<words>]"
        case .msg: "<user-id> [<message>]"
        }
    }

    /// What it does, in a few words.
    var summary: String {
        switch self {
        case .me: "Sends an action, as “* You waves”"
        case .spoiler: "Sends the message hidden until it’s clicked"
        case .shrug, .tableflip, .unflip, .lenny: "Puts \(emoticon ?? "") before the message"
        case .plain: "Sends the message as typed, without Markdown"
        case .html: "Sends the message as HTML"
        case .rainbow: "Sends the message coloured as a rainbow"
        case .rainbowme: "Sends an action coloured as a rainbow"
        case .confetti, .fireworks, .rainfall, .snowfall, .spaceinvaders, .hearts: chatEffect?.summary ?? ""
        case .topic: "Sets the room’s topic, or shows it"
        case .roomname: "Renames the room"
        case .roomavatar: "Changes the room’s picture, choosing one"
        case .invite: "Invites someone to the room"
        case .join: "Joins a room by its address, or goes to it"
        case .leave: "Leaves the room"
        case .remove: "Removes someone from the room"
        case .ban: "Bans someone from the room, until they’re unbanned"
        case .unban: "Lifts someone’s ban from the room"
        case .op: "Gives someone a power level: a moderator’s (50) if not given"
        case .deop: "Takes someone back to a member’s power level"
        case .nick: "Changes your display name"
        case .myroomnick: "Changes your display name in this room only, or back"
        case .myavatar: "Changes your picture, choosing one"
        case .myroomavatar: "Changes your picture in this room only, choosing one"
        case .away: "Sets you as away, or as active again"
        case .mute: "Mutes this room: no alerts from it"
        case .unmute: "Unmutes this room"
        case .who: "Says who’s in this room"
        case .search: "Searches this room’s messages"
        case .jumptodate: "Goes to the first message on a day: 2026-11-20, Nov 20, Monday"
        case .converttodm: "Makes this room a direct chat with those in it, as you have it"
        case .converttoroom: "Makes this direct chat a room, as you have it"
        case .msg: "Opens a direct chat with someone, sending a message if given"
        case .whois: "Shows who someone is, and where they stand in the room"
        case .ignore: "Hides someone’s messages and invitations from you, everywhere"
        case .unignore: "Stops ignoring someone"
        }
    }

    /// Put before the message, for those that put one: as Element's, character for character.
    var emoticon: String? {
        switch self {
        case .shrug: "¯\\_(ツ)_/¯"
        case .tableflip: "(╯°□°）╯︵ ┻━┻"
        case .unflip: "┬──┬ ノ( ゜-゜ノ)"
        case .lenny: "( ͡° ͜ʖ ͡°)"
        default: nil
        }
    }

    /// The effect it sends a message with, if it's one of those.
    var chatEffect: ChatEffect? {
        switch self {
        case .confetti: .confetti
        case .fireworks: .fireworks
        case .rainfall: .rainfall
        case .snowfall: .snowfall
        case .spaceinvaders: .spaceInvaders
        case .hearts: .hearts
        default: nil
        }
    }

    /// What it needs this account to be allowed in the room, if anything.
    var needs: Need? {
        switch self {
        case .roomname: .name
        case .roomavatar: .avatar
        case .invite: .invite
        case .remove: .remove
        case .op, .deop: .roles
        case .ban, .unban: .ban
        default: nil
        }
    }

    enum Need {
        case name, avatar, invite, remove, ban, roles
    }

    /// Whether what's typed after it starts with someone's Matrix ID, which a mention picked
    /// from the suggestions stands for.
    var takesUserID: Bool {
        [.invite, .remove, .ban, .unban, .op, .deop, .msg, .whois, .ignore, .unignore].contains(self)
    }

    // MARK: Reading what's typed

    /// A message as typed, read for a command.
    enum Typed: Equatable {
        /// Not a command: this is the message to send ("//" taken back to "/").
        case message(String)
        case command(SlashCommand, arguments: String)
        /// A "/" and a word that's no command's name.
        case unknown(String)
    }

    static func read(_ text: String) -> Typed {
        guard text.hasPrefix("/") else { return .message(text) }
        if text.hasPrefix("//") { return .message(String(text.dropFirst())) }
        let word = text.dropFirst().prefix { !$0.isWhitespace }
        guard !word.isEmpty else { return .message(text) }
        let arguments = text.dropFirst(1 + word.count).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let command = named(String(word)) else { return .unknown(String(word)) }
        return .command(command, arguments: arguments)
    }

    /// Whether it does something with nothing typed after it ("/who", or "/topic", which shows the
    /// topic), rather than waiting for what it needs.
    var runsAlone: Bool { usage.isEmpty || usage.hasPrefix("[") }

    /// The command a message is, typed in full with nothing after it, if it's one that runs so:
    /// Return runs it, rather than first completing what's already whole.
    static func typedInFull(_ draft: String) -> SlashCommand? {
        let typed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard typed.hasPrefix("/"), !typed.hasPrefix("//"), !typed.contains(where: \.isWhitespace),
              let command = named(String(typed.dropFirst())), command.runsAlone else { return nil }
        return command
    }

    /// The command by this name or another it goes by.
    static func named(_ name: String) -> SlashCommand? {
        let name = name.lowercased()
        return allCases.first { $0.rawValue == name || $0.aliases.contains(name) }
    }

    /// The commands for the suggestions as a name is typed: those it begins, by name first, then
    /// by another name. Those this account isn't allowed are left out.
    static func matching(_ typed: String, allowed: (Need) -> Bool = { _ in true }) -> [SlashCommand] {
        let typed = typed.lowercased()
        let usable = allCases.filter { $0.needs.map(allowed) ?? true }
        let byName = usable.filter { $0.rawValue.hasPrefix(typed) }
        let byAlias = usable.filter { command in
            !byName.contains(command) && command.aliases.contains { $0.hasPrefix(typed) }
        }
        return byName + byAlias
    }

    /// `arguments` with a mention picked from the suggestions at their start put back as the
    /// Matrix ID it stands for: "/invite @Bob" invites Bob. The longest label that fits first,
    /// so "@Ann" doesn't take the start of "@Anna Lee". Mentions after it (a message to send)
    /// stay mentions.
    static func replacingLeadingMention(in arguments: String, _ mentions: [ComposedMention]) -> String {
        for mention in mentions.sorted(by: { $0.label.count > $1.label.count }) {
            guard let userID = mention.userID, arguments.hasPrefix(mention.label) else { continue }
            let after = arguments.dropFirst(mention.label.count)
            guard after.first?.isWhitespace ?? true else { continue }
            return userID + after
        }
        return arguments
    }

    // MARK: What it does

    enum Action: Equatable {
        case emote(String)
        case spoiler(String)
        /// Sent as typed (with an emoticon before it, for those that put one).
        case plain(String)
        case html(String)
        /// Coloured as a rainbow: a message, or an action.
        case rainbow(String, isEmote: Bool)
        /// With an effect: the message, or with none, Element's action saying so.
        case effect(ChatEffect, String?)
        case showTopic
        case setTopic(String)
        case setRoomName(String)
        case invite(userID: String)
        case join(address: String)
        case leave
        case remove(userID: String, reason: String?)
        case ban(userID: String, reason: String?)
        case unban(userID: String)
        /// Nil: a member's level, the room's default.
        case setPowerLevel(userID: String, level: Int64?)
        case setDisplayName(String)
        /// Nil: back to your own display name.
        case setRoomDisplayName(String?)
        /// Each by a picture's address, or (nil) one to choose.
        case setAvatar(String?)
        case setRoomAvatar(String?)
        case setRoomMemberAvatar(String?)
        case toggleAway
        case setMuted(Bool)
        case listMembers
        case search(String)
        /// The first message on or after the start of a day.
        case jumpToDate(Date)
        /// Filed as a direct chat with those in it (true), or as none.
        case fileAsDirect(Bool)
        case message(userID: String, text: String?)
        case whois(userID: String)
        case ignore(userID: String)
        case unignore(userID: String)

        /// The person it's for, as typed: a Matrix ID, or a username to look up first.
        var person: String? {
            switch self {
            case .invite(let userID), .remove(let userID, _), .ban(let userID, _), .unban(let userID),
                 .setPowerLevel(let userID, _), .message(let userID, _), .whois(let userID),
                 .ignore(let userID), .unignore(let userID): userID
            default: nil
            }
        }

        /// The same, for this person.
        func with(person userID: String) -> Action {
            switch self {
            case .invite: .invite(userID: userID)
            case .remove(_, let reason): .remove(userID: userID, reason: reason)
            case .ban(_, let reason): .ban(userID: userID, reason: reason)
            case .unban: .unban(userID: userID)
            case .setPowerLevel(_, let level): .setPowerLevel(userID: userID, level: level)
            case .message(_, let text): .message(userID: userID, text: text)
            case .whois: .whois(userID: userID)
            case .ignore: .ignore(userID: userID)
            case .unignore: .unignore(userID: userID)
            default: self
            }
        }
    }

    /// Why what was typed after a command won't do, and how it's used.
    struct Problem: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// What the command does with what was typed after it.
    /// - Parameter ownServer: where this account is, for a room's address typed without one.
    func action(arguments: String, ownServer: String) -> Result<Action, Problem> {
        let words = arguments.split(maxSplits: 1, whereSeparator: \.isWhitespace).map(String.init)
        let rest = words.count > 1 ? words[1].trimmingCharacters(in: .whitespacesAndNewlines) : nil
        func problem(_ message: String) -> Result<Action, Problem> { .failure(Problem(message: message)) }

        switch self {
        case .me, .spoiler, .plain, .html:
            guard !arguments.isEmpty else { return problem("Type a message after /\(rawValue).") }
            switch self {
            case .me: return .success(.emote(arguments))
            case .spoiler: return .success(.spoiler(arguments))
            case .html: return .success(.html(arguments))
            default: return .success(.plain(arguments))
            }
        case .rainbow, .rainbowme:
            guard !arguments.isEmpty else { return problem("Type a message after /\(rawValue).") }
            return .success(.rainbow(arguments, isEmote: self == .rainbowme))
        case .confetti, .fireworks, .rainfall, .snowfall, .spaceinvaders, .hearts:
            guard let effect = chatEffect else { return problem("/\(rawValue) isn't an effect.") }
            return .success(.effect(effect, arguments.isEmpty ? nil : arguments))
        case .shrug, .tableflip, .unflip, .lenny:
            let emoticon = emoticon ?? ""
            return .success(.plain(arguments.isEmpty ? emoticon : emoticon + " " + arguments))
        case .topic:
            return .success(arguments.isEmpty ? .showTopic : .setTopic(arguments))
        case .roomname:
            guard !arguments.isEmpty else { return problem("Type the room’s new name after /roomname.") }
            return .success(.setRoomName(arguments))
        case .nick:
            guard !arguments.isEmpty else { return problem("Type your new display name after /nick.") }
            return .success(.setDisplayName(arguments))
        case .leave:
            guard arguments.isEmpty else { return problem("/leave leaves this room, and takes nothing after it.") }
            return .success(.leave)
        case .mute, .unmute, .who, .away:
            guard arguments.isEmpty else { return problem("/\(rawValue) takes nothing after it.") }
            let action: Action = switch self {
            case .mute: .setMuted(true)
            case .unmute: .setMuted(false)
            case .who: .listMembers
            default: .toggleAway
            }
            return .success(action)
        case .search:
            return .success(.search(arguments))
        case .jumptodate:
            guard let day = DateJump.day(from: arguments) else {
                return problem("Type a day after /jumptodate, like /jumptodate 2026-11-20, /jumptodate Nov 20"
                               + " or /jumptodate Monday.")
            }
            guard day <= Date() else { return problem("That day hasn’t come yet.") }
            return .success(.jumpToDate(day))
        case .converttodm, .converttoroom:
            guard arguments.isEmpty else { return problem("/\(rawValue) takes nothing after it.") }
            return .success(.fileAsDirect(self == .converttodm))
        case .myroomnick:
            return .success(.setRoomDisplayName(arguments.isEmpty ? nil : arguments))
        case .myavatar, .roomavatar, .myroomavatar:
            let address: String?
            if arguments.isEmpty {
                address = nil
            } else {
                guard words.count == 1, Self.isMediaAddress(arguments) else {
                    return problem("Type a picture’s mxc:// address after /\(rawValue), or nothing, to choose one.")
                }
                address = arguments
            }
            let action: Action = switch self {
            case .myavatar: .setAvatar(address)
            case .roomavatar: .setRoomAvatar(address)
            default: .setRoomMemberAvatar(address)
            }
            return .success(action)
        case .join:
            guard words.count == 1, let address = Self.roomAddress(words[0], ownServer: ownServer) else {
                return problem("Type a room’s address after /join, like /join #room:\(ownServer).")
            }
            return .success(.join(address: address))
        case .invite, .deop, .unban, .whois, .ignore, .unignore:
            guard words.count == 1, Self.isPerson(words[0]) else {
                return problem("Type someone’s username or Matrix ID after /\(rawValue), like /\(rawValue) someone"
                               + " or /\(rawValue) @someone:\(ownServer).")
            }
            let userID = words[0]
            let action: Action = switch self {
            case .invite: .invite(userID: userID)
            case .unban: .unban(userID: userID)
            case .whois: .whois(userID: userID)
            case .ignore: .ignore(userID: userID)
            case .unignore: .unignore(userID: userID)
            default: .setPowerLevel(userID: userID, level: nil)
            }
            return .success(action)
        case .remove, .ban:
            guard let userID = words.first, Self.isPerson(userID) else {
                return problem("Type someone’s username or Matrix ID after /\(rawValue), and a reason if you like.")
            }
            return .success(self == .ban ? .ban(userID: userID, reason: rest) : .remove(userID: userID, reason: rest))
        case .op:
            guard let userID = words.first, Self.isPerson(userID) else {
                return problem("Type someone’s username or Matrix ID after /op, and a power level if not 50.")
            }
            guard let rest else { return .success(.setPowerLevel(userID: userID, level: 50)) }
            guard let level = Int64(rest) else { return problem("A power level is a whole number, like 50 or 100.") }
            return .success(.setPowerLevel(userID: userID, level: level))
        case .msg:
            guard let userID = words.first, Self.isPerson(userID) else {
                return problem("Type someone’s username or Matrix ID after /msg, and a message if you like.")
            }
            return .success(.message(userID: userID, text: rest))
        }
    }

    // MARK: Who's in the room (/who)

    /// What /who says: how many are in the room, and who (you first), those after the first few
    /// counted; and how many are invited.
    static func whoIsHere(_ names: [String], invited: Int = 0) -> String {
        let count = names.count
        let shown = count > 8 ? Array(names.prefix(7)) + ["\(count - 7) others"] : names
        let list = shown.count > 1 ? shown.dropLast().joined(separator: ", ") + " and " + shown.last! : shown.joined()
        let invitedPart = invited > 0 ? "; \(invited) invited" : ""
        return (count == 1 ? "1 member: " : "\(count) members: ") + list + invitedPart
            + (count > 8 ? ". Room Info lists them all." : ".")
    }

    // MARK: Who someone is (/whois)

    /// What /whois says of someone: their name, if they have one, their Matrix ID, and where
    /// they stand in the room.
    static func whoIs(_ userID: String, name: String?, standing: String) -> String {
        let shown = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return (shown.isEmpty || shown == userID ? [userID, standing] : [shown, userID, standing])
            .joined(separator: " · ")
    }

    /// Where someone stands in the room, by their membership: its owner, an admin or a moderator
    /// (with their power level), a member (with theirs, if it's not 0), invited, asking to join,
    /// gone, or banned (and why, if the ban said). No membership: never in it.
    static func standing(_ membership: MembershipState?, role: RoomMemberRole = .user,
                         powerLevel: PowerLevel = .value(value: 0), reason: String? = nil) -> String {
        let level: Int64? = if case .value(let value) = powerLevel { value } else { nil }
        let atLevel = level.map { " (power level \($0))" } ?? ""
        switch membership {
        case .join:
            switch role {
            case .creator: return "Owner of this room"
            case .administrator: return "Admin in this room" + atLevel
            case .moderator: return "Moderator in this room" + atLevel
            case .user: return "Member of this room" + (level == 0 ? "" : atLevel)
            }
        case .invite: return "Invited to this room"
        case .knock: return "Asking to join this room"
        case .leave: return "No longer in this room"
        case .ban:
            let why = reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return "Banned from this room" + (why.isEmpty ? "" : ": \(why)")
        case .custom, nil: return "Not in this room"
        }
    }

    // MARK: Usernames

    /// Someone typed after a command: their Matrix ID, or only their username ("bob", "@bob").
    static func isPerson(_ text: String) -> Bool { isUserID(text) || isUsername(text) }

    /// A Matrix ID's username, without the server: what can be in one, an "@" before it if you
    /// like.
    private static let usernameRegex = CompatRegex(#"@?[A-Za-z0-9._=\-\/+]+"#)
    private static let mediaAddressRegex = CompatRegex(#"mxc://[^\s/]+/[A-Za-z0-9_\-]+"#)
    private static let userIDRegex = CompatRegex(#"@[^\s:]+:[^\s:]+(:\d+)?"#)

    static func isUsername(_ text: String) -> Bool {
        usernameRegex.wholeMatch(in: text) != nil
    }

    /// The username as Matrix IDs have it: no "@", in lower case.
    static func username(_ typed: String) -> String {
        String(typed.drop { $0 == "@" }).lowercased()
    }

    /// Whom a username is looked for among: in the room, those in it (joined, or invited) for
    /// what acts on someone there; anyone it has had, for /invite (someone who left, say),
    /// /ban, /msg, /whois and /ignore; those banned from it, for /unban. For /unignore, those
    /// this account ignores.
    enum Pool {
        case present, known, banned, ignored

        func includes(_ membership: MembershipState) -> Bool {
            switch self {
            case .present: membership == .join || membership == .invite
            case .known: true
            case .banned: membership == .ban
            case .ignored: false
            }
        }
    }

    var pool: Pool {
        switch self {
        case .remove, .op, .deop: .present
        case .unban: .banned
        case .unignore: .ignored
        default: .known
        }
    }

    /// Whether a username nobody in the room has may be someone on this account's server, if
    /// it says they exist: for asking someone in, or after them. Not for acting on someone: a
    /// guess at who to remove, ban or give power to isn't worth the risk.
    var looksBeyondRoom: Bool { [.invite, .msg, .whois, .ignore].contains(self) }

    /// Who a username is, among these people: the one whose Matrix ID it begins (whatever their
    /// server), or those it could be, or nobody. Never by display name, which anyone can take.
    enum Match: Equatable {
        case one(String)
        case several([String])
        case nobody
    }

    static func match(_ typed: String, among userIDs: [String]) -> Match {
        let prefix = "@" + username(typed) + ":"
        var found: [String] = []
        for userID in userIDs where userID.lowercased().hasPrefix(prefix) && !found.contains(userID) {
            found.append(userID)
        }
        switch found.count {
        case 0: return .nobody
        case 1: return .one(found[0])
        default: return .several(found.sorted())
        }
    }

    /// Why a username won't do: whom it could be, or that nobody in the room has it.
    func problem(with typed: String, _ match: Match) -> Problem {
        let name = Self.username(typed)
        switch match {
        case .several(let userIDs):
            let shown = userIDs.prefix(3) + (userIDs.count > 4 ? ["\(userIDs.count - 3) others"] : userIDs.dropFirst(3))
            let list = shown.count > 1 ? shown.dropLast().joined(separator: ", ") + " or " + shown.last! : shown.joined()
            return Problem(message: "“\(name)” could be \(list). Type the one you mean in full.")
        default:
            let place = switch pool {
            case .banned: "banned from this room"
            case .ignored: "you’re ignoring"
            default: "in this room"
            }
            return Problem(message: "Nobody \(place) has the username “\(name)”. Type their full Matrix ID.")
        }
    }

    /// "mxc://server.org/id": a file on a Matrix server.
    static func isMediaAddress(_ text: String) -> Bool {
        mediaAddressRegex.wholeMatch(in: text) != nil
    }

    /// "@name:server.org": an "@", a name, a ":" and a server.
    static func isUserID(_ text: String) -> Bool {
        userIDRegex.wholeMatch(in: text) != nil
    }

    /// A room's address or ID, as the server takes it: "#room:server", or "!id" (with ":server"
    /// after it, before rooms of version 12); a room address without its server taken to be on
    /// this account's; or a matrix.to link to either.
    static func roomAddress(_ text: String, ownServer: String) -> String? {
        var address = text
        for prefix in ["https://matrix.to/#/", "http://matrix.to/#/"] where address.hasPrefix(prefix) {
            address = String(address.dropFirst(prefix.count)).components(separatedBy: "?").first ?? ""
            address = address.removingPercentEncoding ?? address
        }
        guard let first = address.first, first == "#" || first == "!", address.count > 1,
              !address.contains(where: \.isWhitespace) else { return nil }
        if first == "#", !address.contains(":") { address += ":" + ownServer }
        return address
    }
}
