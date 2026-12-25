import XCTest
@testable import Huddle

/// Where the "New" line goes: above the first message the user hasn't seen, and nowhere while
/// they watch the messages arrive.
final class NewLineTests: XCTestCase {
    private let opened = Date(timeIntervalSince1970: 10_000)
    private let own: Set<String> = ["left"]

    /// A message sent so many seconds after the room was opened.
    private func row(_ id: String, _ seconds: TimeInterval, isOwn: Bool = false) -> TimelineRow {
        TimelineRow(id: id, kind: .message(MessageRow(
            itemID: .eventId(eventId: id), sender: isOwn ? "@me:example.org" : "@bob:example.org", senderName: "Bob",
            isOwn: isOwn, date: opened.addingTimeInterval(seconds), body: .text(id))))
    }

    private func place(_ line: inout NewLine, _ rows: [TimelineRow], marker: Int, isShown: Bool = false, watched: Bool = true) -> Int? {
        line.place(in: rows, marker: marker, own: own, isShown: isShown, watchedSince: watched ? opened : nil)
    }

    func testWhatArrivesWhileWatchedIsNotNew() {
        var line = NewLine()
        // They wrote "mine", which moved the marker there.
        var rows = [row("old", -500), row("mine", 5, isOwn: true)]
        XCTAssertNil(place(&line, rows, marker: 2))
        rows.append(row("a", 20))
        XCTAssertNil(place(&line, rows, marker: 2))
        rows.append(row("b", 40))
        XCTAssertNil(place(&line, rows, marker: 2))
        XCTAssertEqual(line.seen, "b")
    }

    func testTheLineIsAboveWhatCameSinceTheyLookedAway() {
        var line = NewLine()
        var rows = [row("old", -500), row("a", 20)]
        XCTAssertNil(place(&line, rows, marker: 1))
        rows.append(row("b", 40))
        XCTAssertEqual(place(&line, rows, marker: 1, watched: false), 2)
        // Back again, it stays where it is, whatever arrives.
        rows.append(row("c", 60))
        XCTAssertEqual(place(&line, rows, marker: 1, isShown: true), 2)
        // They answer: the marker moves on, and what comes next isn't new.
        rows += [row("mine", 70, isOwn: true), row("d", 80)]
        XCTAssertNil(place(&line, rows, marker: 4))
        XCTAssertEqual(line.seen, "d")
    }

    func testOlderMessagesOnlyNowLoadedAreNew() {
        var line = NewLine()
        // Sent before the room was opened, as after a night with the Mac asleep; and one just now.
        let rows = [row("read", -900), row("missed", -600), row("a", 20)]
        XCTAssertEqual(place(&line, rows, marker: 1), 1)
        XCTAssertNil(line.seen)
        // A server's clock a few seconds behind this Mac's is no matter.
        XCTAssertNil(place(&line, [row("read", -900), row("a", -4)], marker: 1))
    }

    func testOnesOwnDoingIsNeverNew() {
        var line = NewLine()
        let left = TimelineRow(id: "left", kind: .notice("You changed the topic"), noticeDate: opened)
        XCTAssertNil(place(&line, [row("a", -500), row("mine", -400, isOwn: true), left], marker: 1, watched: false))
        // The line is under them, right above what is new.
        XCTAssertEqual(place(&line, [row("a", -500), row("mine", -400, isOwn: true), row("b", -300)], marker: 1, watched: false), 2)
        // Someone else's is.
        let joined = TimelineRow(id: "joined", kind: .notice("Dan joined"), noticeDate: opened)
        XCTAssertEqual(place(&line, [row("a", -500), joined], marker: 1, watched: false), 1)
    }

    func testANewDaysDateIsUnderTheLine() {
        var line = NewLine()
        let today = TimelineRow(id: "today", kind: .dateDivider(opened))
        XCTAssertEqual(place(&line, [row("a", -500), today, row("b", -300)], marker: 1), 1)
        XCTAssertNil(place(&line, [row("a", -500), today], marker: 1))
    }

    // MARK: What's under it

    private let line = TimelineRow(id: NewLine.id, kind: .readMarker())

    func testCountsWhatOthersSentUnderTheLine() {
        let rows = [row("old", 1), line, row("mine", 2, isOwn: true), row("a", 3),
                    TimelineRow(id: "joined", kind: .notice("Dan joined")), row("b", 4)]
        XCTAssertEqual(NewLine.messages(in: rows), .init(first: "a", count: 2))
    }

    func testNothingIsNewWithoutTheLineOrAMessageUnderIt() {
        XCTAssertNil(NewLine.messages(in: [row("old", 1), row("a", 2)]))
        XCTAssertNil(NewLine.messages(in: [row("old", 1), line, row("mine", 2, isOwn: true)]))
        XCTAssertNil(NewLine.messages(in: []))
    }
}
