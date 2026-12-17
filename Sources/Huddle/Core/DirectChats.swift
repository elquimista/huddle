import Foundation
import MatrixRustSDK

/// Whether a direct chat is with one other person, or is a group with one other person left.
///
/// A direct chat is filed in the account's list of them (m.direct) under the person it was
/// begun with; a group chat Huddle starts, under everyone it invited. When all but one of a
/// group's others leave, the server names it after the one left, as it would a chat with them,
/// but it's still filed under them all: so it stays a group, as it does in Messages, rather
/// than becoming a second chat with the one still there. Filed under one person alone is how
/// the SDK knows a chat with someone, for Message and New Message.
///
/// Only the filing tells: who has been in a chat doesn't, as a chat with one person may have
/// had someone else invited for a while.
enum DirectChats {
    /// The one other person in a direct chat with them alone, or nil: in a room, a group, or a
    /// group with one other person left. An invitation is taken at its word, being filed only
    /// once accepted.
    /// - Parameters:
    ///   - heroIDs: those the server names the chat after.
    ///   - isFiledAlone: whether the account files the chat under this person alone.
    static func otherPerson(isDirect: Bool, isInvite: Bool, heroIDs: [String],
                            isFiledAlone: (String) -> Bool) -> String? {
        guard isDirect, heroIDs.count == 1 else { return nil }
        return isInvite || isFiledAlone(heroIDs[0]) ? heroIDs[0] : nil
    }

    /// Whether a direct chat is a group with one other person left.
    static func isGroupWithOneLeft(isDirect: Bool, isInvite: Bool, heroIDs: [String],
                                   isFiledAlone: (String) -> Bool) -> Bool {
        isDirect && heroIDs.count == 1
            && otherPerson(isDirect: isDirect, isInvite: isInvite, heroIDs: heroIDs, isFiledAlone: isFiledAlone) == nil
    }

    /// Whether the account files a room as a direct chat with this person alone.
    static func isFiled(_ roomID: String, withOnly userID: String, client: Client) -> Bool {
        ((try? client.getDmRooms(userId: userID)) ?? []).contains { $0.id() == roomID }
    }

    /// Every room filed under *exactly one* person in `m.direct`, mapped `roomID -> userID`.
    /// Rooms filed under multiple people (group DMs) are omitted.
    static func soloFiledRooms(from direct: [String: [String]]) -> [String: String] {
        var owners: [String: String?] = [:]
        for (userID, roomIDs) in direct {
            for roomID in roomIDs {
                if let existing = owners[roomID] {
                    if existing != userID { owners[roomID] = .some(nil) }
                } else {
                    owners[roomID] = .some(userID)
                }
            }
        }
        var solo: [String: String] = [:]
        solo.reserveCapacity(owners.count)
        for (roomID, owner) in owners {
            if let userID = owner { solo[roomID] = userID }
        }
        return solo
    }

    /// Reads the account's local copy of `m.direct` once so `RoomSummary.make` can check solo-DM
    /// filing in `O(1)` instead of calling `client.getDmRooms(userId:)` (which locks every joined
    /// room in Rust) for every direct chat in a sync batch.
    static func soloFiledRooms(client: Client) async -> [String: String]? {
        guard let json = try? await client.accountData(eventType: "m.direct"),
              let raw = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            return nil
        }
        var direct: [String: [String]] = [:]
        direct.reserveCapacity(raw.count)
        for (userID, value) in raw {
            if let rooms = value as? [String] { direct[userID] = rooms }
        }
        return soloFiledRooms(from: direct)
    }

    /// Which of the rooms filed as direct chats with someone alone is a chat with them: one the
    /// room list knows as theirs, else one it doesn't list yet, rather than a group it does
    /// (for those invited to one, it's filed under whoever invited them).
    static func chat(with userID: String, among roomIDs: [String], listed: [String: RoomSummary]) -> String? {
        roomIDs.first { listed[$0]?.directUserID == userID } ?? roomIDs.first { listed[$0] == nil }
    }
}

// MARK: - Filing a room as a direct chat, or not

extension DirectChats {
    /// The account's list of direct chats (`m.direct`: each person, and the rooms filed under
    /// them) with a room filed under these people and nobody else; under nobody, if none.
    static func refiled(_ direct: [String: [String]], room roomID: String, under people: [String]) -> [String: [String]] {
        var result = direct.mapValues { $0.filter { $0 != roomID } }.filter { !$0.value.isEmpty }
        for person in people where !(result[person]?.contains(roomID) ?? false) {
            result[person, default: []].append(roomID)
        }
        return result
    }
}

extension AccountSession {
    /// Files a room as a direct chat with those in it now, joined or invited (with one other
    /// person, a chat with them alone; with more, a group, as Huddle files one it starts), or
    /// as no direct chat at all: /converttodm and /converttoroom, as in Element. Only as this
    /// account has it: the others in the room keep it as they have it. Returns those it's
    /// filed under now, and whether that's a change.
    func fileAsDirectChat(_ roomID: String, _ isDirect: Bool) async throws -> (people: [String], isChanged: Bool) {
        let people = isDirect ? (await memberships(in: roomID)).keys.filter { $0 != userID }.sorted() : []
        if isDirect, people.isEmpty {
            throw SlashCommand.Problem(message: "Nobody else is in this room to have a direct chat with.")
        }
        let path = "user/\(Self.pathComponent(userID))/account_data/m.direct"
        let (status, current) = try await clientAPI("GET", path)
        guard status == 200 || status == 404 else {
            throw ClientAPIError.refused(status: status, message: current["error"] as? String)
        }
        let direct = (status == 200 ? current : [:]).compactMapValues { $0 as? [String] }
        let filed = DirectChats.refiled(direct, room: roomID, under: people)
        guard filed != direct else { return (people, false) }
        let (written, reply) = try await clientAPI("PUT", path, body: filed)
        guard written == 200 else { throw ClientAPIError.refused(status: written, message: reply["error"] as? String) }
        return (people, true)
    }
}
