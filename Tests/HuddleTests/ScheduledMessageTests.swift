import MatrixRustSDK
import XCTest
@testable import Huddle

/// Messages scheduled to send later (ScheduledMessages.swift): the event each becomes, and the
/// file they're kept in.
final class ScheduledMessageTests: XCTestCase {
    private func json(_ content: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any])
    }

    func testAPlainMessageMentionsNoOne() throws {
        let content = try json(ScheduledMessage.content(plain: "Standup in 5", html: nil, mentions: nil,
                                                        threadRoot: nil, replyTo: nil, repliedSender: nil))
        XCTAssertEqual(content["msgtype"] as? String, "m.text")
        XCTAssertEqual(content["body"] as? String, "Standup in 5")
        XCTAssertNil(content["formatted_body"])
        XCTAssertEqual((content["m.mentions"] as? [String: Any])?["user_ids"] as? [String], [])
        XCTAssertNil(content["m.relates_to"])
    }

    /// Formatting, people and the room mentioned, as Send would send them.
    func testFormattingAndMentionsGoWithIt() throws {
        let content = try json(ScheduledMessage.content(
            plain: "@room Standup, Bob", html: "@room <strong>Standup</strong>, <a href=\"https://matrix.to/#/@bob:localhost\">Bob</a>",
            mentions: Mentions(userIds: ["@bob:localhost"], room: true), threadRoot: nil, replyTo: nil, repliedSender: nil))
        XCTAssertEqual(content["format"] as? String, "org.matrix.custom.html")
        XCTAssertTrue((content["formatted_body"] as? String)?.contains("<strong>Standup</strong>") == true)
        let mentions = try XCTUnwrap(content["m.mentions"] as? [String: Any])
        XCTAssertEqual(mentions["user_ids"] as? [String], ["@bob:localhost"])
        XCTAssertEqual(mentions["room"] as? Bool, true)
    }

    /// A reply answers its message and mentions who wrote it; in a thread it stays in the thread.
    func testRepliesAndThreadsRelate() throws {
        let reply = try json(ScheduledMessage.content(plain: "Yes", html: nil, mentions: nil, threadRoot: nil,
                                                      replyTo: "$original", repliedSender: "@carol:localhost"))
        let relation = try XCTUnwrap(reply["m.relates_to"] as? [String: Any])
        XCTAssertEqual((relation["m.in_reply_to"] as? [String: Any])?["event_id"] as? String, "$original")
        XCTAssertEqual((reply["m.mentions"] as? [String: Any])?["user_ids"] as? [String], ["@carol:localhost"])

        let inThread = try json(ScheduledMessage.content(plain: "Later", html: nil, mentions: nil, threadRoot: "$root",
                                                         replyTo: nil, repliedSender: nil))
        let thread = try XCTUnwrap(inThread["m.relates_to"] as? [String: Any])
        XCTAssertEqual(thread["rel_type"] as? String, "m.thread")
        XCTAssertEqual(thread["event_id"] as? String, "$root")
        XCTAssertEqual(thread["is_falling_back"] as? Bool, true)
    }

    func testDraftKeysFollowTheComposer() {
        var message = ScheduledMessage(id: UUID(), roomID: "!room", roomName: "Room", threadRoot: nil, replyTo: nil,
                                       text: "Hi", mentions: [], content: "{}", due: .now, delayID: nil, failure: nil)
        XCTAssertEqual(message.draftKey, "!room")
        XCTAssertFalse(message.isHeldByServer)
        message.threadRoot = "$root"
        message.delayID = "syd_abc"
        XCTAssertEqual(message.draftKey, "!room|$root")
        XCTAssertTrue(message.isHeldByServer)
    }

    /// Kept encrypted: read back with the key, nothing without it, and no file for none.
    func testTheFileIsEncryptedAndRoundTrips() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("scheduled")
        let file = ScheduledMessagesFile(url: url, passphrase: "secret")
        let message = ScheduledMessage(id: UUID(), roomID: "!room", roomName: "Room", threadRoot: nil, replyTo: nil,
                                       text: "Ship it at nine", mentions: [ScheduledMessage.Mention(ComposedMention(label: "@Bob", userID: "@bob:localhost", name: "Bob"))],
                                       content: "{}", due: Date(timeIntervalSince1970: 2_000_000_000), delayID: "d1", failure: nil)
        try file.write([message])
        XCTAssertEqual(file.read(), [message])
        let raw = try Data(contentsOf: url)
        XCTAssertNil(raw.range(of: Data("Ship it".utf8)), "the text is in the file as written")
        XCTAssertEqual(ScheduledMessagesFile(url: url, passphrase: "other").read(), [])
        try file.write([])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }
}
