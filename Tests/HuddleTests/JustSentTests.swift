import XCTest
@testable import Huddle

/// Which messages come in from the composer (`JustSent`).
final class JustSentTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ id: String, isOwn: Bool = true, sentAgo: TimeInterval = 0, _ state: MessageRow.SendState? = .sending,
                     body: MessageRow.Body = .text("hello")) -> TimelineRow {
        TimelineRow(id: id, kind: .message(MessageRow(itemID: .transactionId(transactionId: id), sender: isOwn ? "@me:x" : "@a:x",
                                                      senderName: "A", senderAvatarURL: nil, isOwn: isOwn,
                                                      date: now.addingTimeInterval(-sentAgo), body: body, sendState: state)))
    }

    private let file = MessageRow.Body.file(FileAttachment(
        staged: StagedFile(url: URL(fileURLWithPath: "/a.pdf"), filename: "a.pdf", size: 10, mimetype: "application/pdf", kind: .file),
        caption: nil))

    /// Once, however often the rows are made again meanwhile.
    func testComesInOnce() {
        var sent = JustSent()
        sent.note([row("old", nil), row("new")], now: now)
        XCTAssertTrue(sent.contains("new", now: now))
        XCTAssertFalse(sent.contains("old", now: now))
        sent.cameIn("new")
        sent.note([row("old", nil), row("new")], now: now.addingTimeInterval(0.1))
        XCTAssertFalse(sent.contains("new", now: now.addingTimeInterval(0.1)))
    }

    /// Not one that's drawn only later: the reader was in another room, say.
    func testNotLater() {
        var sent = JustSent()
        sent.note([row("new")], now: now)
        XCTAssertFalse(sent.contains("new", now: now.addingTimeInterval(JustSent.moment + 0.1)))
    }

    /// Only yours, on their way, and sent just now: not one that didn't get sent an hour ago, or
    /// one from another of your devices.
    func testOnlyWhatIsSentFromHere() {
        var sent = JustSent()
        sent.note([row("theirs", isOwn: false, nil), row("stuck", sentAgo: 3600), row("elsewhere", nil), row("failed", .failed)], now: now)
        for id in ["theirs", "stuck", "elsewhere", "failed"] { XCTAssertFalse(sent.contains(id, now: now), id) }
    }

    /// A file waiting for its turn comes in; the SDK's row for it, taking its place, is just there.
    func testAFileComesInOnce() {
        var sent = JustSent()
        sent.note([row("queued-1", .waiting, body: file)], now: now)
        XCTAssertTrue(sent.contains("queued-1", now: now))
        sent.note([row("real", body: file)], takesOver: true, now: now)
        XCTAssertFalse(sent.contains("real", now: now))
        // What's typed while it uploads does come in.
        sent.note([row("real", body: file), row("words")], takesOver: true, now: now)
        XCTAssertTrue(sent.contains("words", now: now))
    }
}
