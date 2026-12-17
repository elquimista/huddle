import Foundation

/// A link to a room, as Matrix apps make them: matrix.to, to its address (#room:server) or its ID
/// (!id:server, with the server to ask by). `target` is what follows "matrix.to/#/", unencoded.
enum RoomLink {
    /// Where a link to a room goes: its address if it has one, or its ID and the server to ask.
    static func target(alias: String?, roomID: String, server: String) -> String {
        if let alias, alias.hasPrefix("#") { return alias }
        return "\(roomID)?via=\(server)"
    }

    /// The link itself, its "#" and "!" encoded as matrix.to has them.
    static func url(for target: String) -> String {
        var allowed = CharacterSet.urlFragmentAllowed
        allowed.remove(charactersIn: "#")
        let parts = target.split(separator: "?", maxSplits: 1)
        let room = String(parts[0]).addingPercentEncoding(withAllowedCharacters: allowed) ?? String(parts[0])
        return "https://matrix.to/#/" + room + (parts.count > 1 ? "?" + parts[1] : "")
    }

    /// The room a matrix.to (or matrix:) link goes to, as `target` has it, if it goes to one:
    /// nil for a person, a message in a room, or anything else.
    static func target(of href: String) -> String? {
        let decoded = href.removingPercentEncoding ?? href
        if let range = decoded.range(of: "matrix.to/#/") {
            let rest = decoded[range.upperBound...]
            let room = rest.prefix { $0 != "?" && $0 != "/" }
            // An address has its server; an ID, since room version 12, needn't.
            guard room.count > 1, room.first == "#" && room.contains(":") || room.first == "!" else { return nil }
            // A message in the room ("…/$event"): not the room itself.
            if rest.dropFirst(room.count).hasPrefix("/") { return nil }
            let query = rest.dropFirst(room.count)
            return query.hasPrefix("?") ? String(room) + query : String(room)
        }
        for (prefix, sigil) in [("matrix:r/", "#"), ("matrix:roomid/", "!")] where decoded.hasPrefix(prefix) {
            let room = decoded.dropFirst(prefix.count).prefix { $0 != "?" && $0 != "/" }
            let rest = decoded.dropFirst(prefix.count + room.count)
            guard !room.isEmpty, !rest.hasPrefix("/") else { return nil }
            return sigil + room + (rest.hasPrefix("?") ? rest : "")
        }
        return nil
    }

    /// The room's address or ID in a target, without the servers to ask by.
    static func room(of target: String) -> String {
        String(target.split(separator: "?", maxSplits: 1).first ?? "")
    }
}

/// What clicking a link to a room asks, where it can't just open it.
enum RoomLinkQuestion: Identifiable {
    /// Whether to join a room this account isn't in.
    case join(RoomLinkJoin)
    /// Joining it didn't work: why.
    case failed(String)

    var id: String {
        switch self {
        case .join(let join): "join-\(join.target)"
        case .failed(let reason): "failed-\(reason)"
        }
    }

    var title: String {
        switch self {
        case .join(let join): join.title
        case .failed: "Couldn’t Join the Room"
        }
    }

    var message: String {
        switch self {
        case .join(let join): join.message
        case .failed(let reason): reason
        }
    }
}

/// A room to join from a link: where the link goes (`RoomLink.target`), and what the server
/// says of the room, if it can say.
struct RoomLinkJoin {
    let target: String
    var name: String?
    var members: Int?
    var isSpace = false

    var title: String {
        let kind = isSpace ? "the space " : ""
        if let name = name.flatMap(ShownName.clean) { return "Join \(kind)“\(name)”?" }
        let room = RoomLink.room(of: target)
        if room.hasPrefix("#") { return "Join \(kind)\(room)?" }
        return isSpace ? "Join this space?" : "Join this room?"
    }

    var message: String {
        let notIn = "You’re not in this \(isSpace ? "space" : "room") yet."
        guard let members, members > 0 else { return notIn }
        return notIn + (members == 1 ? " 1 person is in it." : " \(members) people are in it.")
    }

    /// The servers to ask for the room, as the link names them.
    var via: [String] {
        guard let query = target.split(separator: "?", maxSplits: 1).dropFirst().first else { return [] }
        return query.split(separator: "&").compactMap { pair in
            let parts = pair.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0] == "via" else { return nil }
            return String(parts[1]).removingPercentEncoding ?? String(parts[1])
        }
    }
}

/// A room about to be left from its menu in the room list, to ask about first in the window.
struct LeaveRoomRequest: Identifiable, Equatable {
    let roomID: String
    let name: String
    var id: String { roomID }
}

extension AccountSession {
    /// A link to a room, as its "#" mention sends it: by its address, or by its ID and this
    /// account's server (Copy Link, in its menu in the room list).
    func link(toRoom room: RoomSummary) -> String {
        RoomLink.url(for: RoomLink.target(alias: room.alias, roomID: room.id, server: userID.matrixServer))
    }

    /// The room (or space) a link's address or ID is, among those this account is in.
    func joinedRoom(_ room: String) -> RoomSummary? {
        allRooms.first { !$0.isInvite && ($0.id == room || $0.alias == room) }
    }

    /// The name of a room linked to, if this account is in it: what its pill says.
    func roomName(forLink room: String) -> String? {
        _ = roomNamesVersion
        return joinedRoomNamesByLink[room]
    }

    /// A link to a room clicked: the room opened, if this account is in it (or invited to it);
    /// a space, its rooms; otherwise a question whether to join it, saying what the server
    /// says of it.
    func openRoomLink(_ target: String) {
        let room = RoomLink.room(of: target)
        if let known = allRooms.first(where: { $0.id == room || $0.alias == room }) {
            return open(known)
        }
        var join = RoomLinkJoin(target: target)
        Task { [weak self] in
            guard let self else { return }
            // An address other than the one the room shows (an old one, another of its
            // addresses) may still be a room this account is in.
            if room.hasPrefix("#"), let resolved = try? await self.client.resolveRoomAlias(roomAlias: room),
               let known = self.allRooms.first(where: { $0.id == resolved.roomId }) {
                return self.open(known)
            }
            let preview = room.hasPrefix("#")
                ? try? await self.client.getRoomPreviewFromRoomAlias(roomAlias: room)
                : try? await self.client.getRoomPreviewFromRoomId(roomId: room, viaServers: join.via)
            if let info = preview?.info() {
                if let known = self.allRooms.first(where: { $0.id == info.roomId }) { return self.open(known) }
                join.name = info.name
                join.members = Int(info.numJoinedMembers)
                join.isSpace = info.roomType == .space
            }
            self.roomLinkQuestion = .join(join)
        }
    }

    private func open(_ room: RoomSummary) {
        if room.isSpace, !room.isInvite {
            browse(space: room.id)
        } else {
            showRoom(room.id)
        }
    }

    /// Joins the room a link goes to, as asked, and opens it (a space, its rooms).
    func joinRoomLink(_ join: RoomLinkJoin) {
        let room = RoomLink.room(of: join.target)
        Task { [weak self] in
            guard let self else { return }
            do {
                let roomID: String
                if room.hasPrefix("#") {
                    roomID = try await self.join(address: room)
                } else {
                    try await self.join(roomID: room, via: join.via)
                    roomID = room
                }
                if join.isSpace {
                    self.browse(space: roomID)
                } else {
                    self.showRoom(roomID, atNewest: true)
                }
            } catch {
                self.roomLinkQuestion = .failed(error.localizedDescription)
            }
        }
    }
}
