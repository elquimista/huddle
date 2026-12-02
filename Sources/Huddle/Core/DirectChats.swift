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

    /// Which of the rooms filed as direct chats with someone alone is a chat with them: one the
    /// room list knows as theirs, else one it doesn't list yet, rather than a group it does
    /// (for those invited to one, it's filed under whoever invited them).
    static func chat(with userID: String, among roomIDs: [String], listed: [String: RoomSummary]) -> String? {
        roomIDs.first { listed[$0]?.directUserID == userID } ?? roomIDs.first { listed[$0] == nil }
    }
}
