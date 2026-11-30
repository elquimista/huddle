import Foundation
import MatrixRustSDK

/// Ignoring someone: the server sends this account nothing of theirs, in any room, on any of its
/// devices (their messages, their invitations), and doesn't tell them. The list is kept with the
/// account, so Element, and Huddle on other Macs, follow it too.
extension AccountSession {
    func isIgnoring(_ userID: String) -> Bool { ignoredUserIDs.contains(userID) }

    func ignore(_ userID: String) async throws {
        guard userID != self.userID else { throw IgnoreError.yourself }
        try await client.ignoreUser(userId: userID)
        // Listed at once; the server's list says the same when sync brings it.
        if !ignoredUserIDs.contains(userID) { ignoredUserIDs = (ignoredUserIDs + [userID]).sorted() }
    }

    func unignore(_ userID: String) async throws {
        try await client.unignoreUser(userId: userID)
        ignoredUserIDs.removeAll { $0 == userID }
    }

    enum IgnoreError: LocalizedError {
        case yourself

        var errorDescription: String? { "You can’t ignore yourself." }
    }
}

final class IgnoredPeopleListener: IgnoredUsersListener, @unchecked Sendable {
    private let handler: ([String]) -> Void
    init(_ handler: @escaping ([String]) -> Void) { self.handler = handler }
    func call(ignoredUserIds: [String]) { handler(ignoredUserIds) }
}

/// What's said of ignoring wherever it's asked about, so it reads the same.
enum IgnoreWording {
    static let explanation = "You won’t see their messages or invitations, in any room, and they won’t be told. "
        + "Settings ▸ Ignored lists everyone you ignore, to stop ignoring them."
}
