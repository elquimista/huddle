import Foundation
import MatrixRustSDK

/// The commands that can be typed in a message field, as in Element: a "/" and the command's
/// name at the start of the message, then what it needs. "/me waves" sends an action, "/topic
/// Lunch plans" sets the room's topic. A message that's to start with a "/" starts with two
/// ("//"), and is sent with one.
enum SlashCommand: String, CaseIterable, Identifiable {
    // Sending a message, of a kind
    case me, spoiler, shrug, tableflip, unflip, lenny, plain, html
    // Changing the room
    case topic, roomname, invite, join, leave, remove, ban, unban, op, deop
    // Yourself, and others
    case nick, msg, whois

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
        case .me, .spoiler, .plain: "<message>"
        case .html: "<html>"
        case .shrug, .tableflip, .unflip, .lenny: "[<message>]"
        case .topic: "[<topic>]"
        case .roomname: "<name>"
        case .invite, .deop, .unban, .whois: "<user-id>"
        case .join: "<room-address>"
        case .leave: ""
        case .remove, .ban: "<user-id> [<reason>]"
        case .op: "<user-id> [<power-level>]"
        case .nick: "<display-name>"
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
        case .topic: "Sets the room’s topic, or shows it"
        case .roomname: "Renames the room"
        case .invite: "Invites someone to the room"
        case .join: "Joins a room by its address, or goes to it"
        case .leave: "Leaves the room"
        case .remove: "Removes someone from the room"
        case .ban: "Bans someone from the room, until they’re unbanned"
        case .unban: "Lifts someone’s ban from the room"
        case .op: "Gives someone a power level: a moderator’s (50) if not given"
        case .deop: "Takes someone back to a member’s power level"
        case .nick: "Changes your display name"
        case .msg: "Opens a direct chat with someone, sending a message if given"
        case .whois: "Shows who someone is, and where they stand in the room"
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

    /// What it needs this account to be allowed in the room, if anything.
    var needs: Need? {
        switch self {
        case .roomname: .name
        case .invite: .invite
        case .remove: .remove
        case .op, .deop: .roles
        case .ban, .unban: .ban
        default: nil
        }
    }

    enum Need {
        case name, invite, remove, ban, roles
    }

    /// Whether what's typed after it starts with someone's Matrix ID, which a mention picked
    /// from the suggestions stands for.
    var takesUserID: Bool { [.invite, .remove, .ban, .unban, .op, .deop, .msg, .whois].contains(self) }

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
        case message(userID: String, text: String?)
        case whois(userID: String)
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
        case .join:
            guard words.count == 1, let address = Self.roomAddress(words[0], ownServer: ownServer) else {
                return problem("Type a room’s address after /join, like /join #room:\(ownServer).")
            }
            return .success(.join(address: address))
        case .invite, .deop, .unban, .whois:
            guard words.count == 1, Self.isUserID(words[0]) else {
                return problem("Type someone’s Matrix ID after /\(rawValue), like /\(rawValue) @someone:\(ownServer).")
            }
            let userID = words[0]
            let action: Action = switch self {
            case .invite: .invite(userID: userID)
            case .unban: .unban(userID: userID)
            case .whois: .whois(userID: userID)
            default: .setPowerLevel(userID: userID, level: nil)
            }
            return .success(action)
        case .remove, .ban:
            guard let userID = words.first, Self.isUserID(userID) else {
                return problem("Type someone’s Matrix ID after /\(rawValue), and a reason if you like.")
            }
            return .success(self == .ban ? .ban(userID: userID, reason: rest) : .remove(userID: userID, reason: rest))
        case .op:
            guard let userID = words.first, Self.isUserID(userID) else {
                return problem("Type someone’s Matrix ID after /op, and a power level if not 50.")
            }
            guard let rest else { return .success(.setPowerLevel(userID: userID, level: 50)) }
            guard let level = Int64(rest) else { return problem("A power level is a whole number, like 50 or 100.") }
            return .success(.setPowerLevel(userID: userID, level: level))
        case .msg:
            guard let userID = words.first, Self.isUserID(userID) else {
                return problem("Type someone’s Matrix ID after /msg, and a message if you like.")
            }
            return .success(.message(userID: userID, text: rest))
        }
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

    /// "@name:server.org": an "@", a name, a ":" and a server.
    static func isUserID(_ text: String) -> Bool {
        text.wholeMatch(of: #/@[^\s:]+:[^\s:]+(:\d+)?/#) != nil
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
