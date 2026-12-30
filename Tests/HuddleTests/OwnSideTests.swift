import XCTest
@testable import Huddle

/// Which side of the IRC layout your messages go at (`OwnSide`).
final class OwnSideTests: XCTestCase {
    /// Rows of messages, oldest first: "m" yours, "o" another's, "-" something that happened.
    private func rows(_ who: String, from first: Int = 0) -> [TimelineRow] {
        who.enumerated().map { index, letter in
            guard letter != "-" else { return TimelineRow(id: "\(index)", kind: .notice("joined")) }
            return TimelineRow(id: "\(index)", kind: .message(MessageRow(
                itemID: .eventId(eventId: "$\(index)"), sender: letter == "m" ? "@me:x" : "@a:x", senderName: "A", senderAvatarURL: nil,
                isOwn: letter == "m", date: Date(timeIntervalSince1970: Double(first + index)), body: .text("hello"))))
        }
    }

    private func many(_ letter: String, _ count: Int) -> String { String(repeating: letter, count: count) }

    func testWhereYouDoNearlyAllTheWriting() {
        func isLeft(_ who: String, isAll: Bool = true, now: Bool = false) -> Bool? { OwnSide.isLeft(rows(who), isAll: isAll, now: now) }
        XCTAssertEqual(isLeft("--" + many("m", 9)), true)
        // Someone's odd "thanks!" changes nothing.
        XCTAssertEqual(isLeft(many("m", 9) + "o"), true)
        XCTAssertEqual(isLeft(many("m", 8) + "oo"), false)
        XCTAssertEqual(isLeft("momomomomo"), false)
        // The newest ones count, not how it was long ago.
        XCTAssertEqual(isLeft(many("o", 200) + many("m", OwnSide.recent)), true)
        XCTAssertEqual(isLeft(many("m", 200) + many("mo", OwnSide.recent)), false)
    }

    /// A few of yours one after another are no sign of it.
    func testTooFewToTell() {
        XCTAssertEqual(OwnSide.isLeft(rows("mmm"), isAll: true, now: false), false)
        XCTAssertNil(OwnSide.isLeft(rows(many("m", 10)), isAll: false, now: false))
        XCTAssertEqual(OwnSide.isLeft(rows(many("m", OwnSide.enough)), isAll: false, now: false), true)
        XCTAssertNil(OwnSide.isLeft([], isAll: false, now: true))
    }

    /// Once at the left, it takes more for them to go back.
    func testDoesntGoBackAndForth() {
        let some = rows(many("m", 8) + "oo")
        XCTAssertEqual(OwnSide.isLeft(some, isAll: true, now: false), false)
        XCTAssertEqual(OwnSide.isLeft(some, isAll: true, now: true), true)
        XCTAssertEqual(OwnSide.isLeft(rows(many("m", 7) + "ooo"), isAll: true, now: true), false)
    }

    /// A room settled before stays as it is while it's in sight, and changes once it's out of it.
    func testNothingMovesWhileItsRead() {
        var side = OwnSide(known: true)
        side.opened()
        XCTAssertFalse(side.note(rows(many("m", 10) + many("o", 10)), isAll: true))
        XCTAssertTrue(side.isLeft)
        side.left()
        XCTAssertTrue(side.note(rows(many("m", 10) + many("o", 10)), isAll: true))
        XCTAssertFalse(side.isLeft)
    }

    /// One never seen before is settled as its messages load, a page at a time; not later, in front
    /// of the reader.
    func testAsAPageLoads() {
        let start = Date()
        var side = OwnSide()
        side.opened(at: start)
        // By the first few there are, or they'd change sides with the next page.
        XCTAssertTrue(side.note(rows(many("m", 6), from: 44), isAll: false, at: start.addingTimeInterval(0.1)))
        XCTAssertTrue(side.isLeft)
        XCTAssertTrue(side.note(rows(many("m", 25), from: 25), isAll: false, at: start.addingTimeInterval(0.3)))
        XCTAssertTrue(side.isLeft)
        XCTAssertTrue(side.note(rows(many("o", 25) + many("m", 25)), isAll: false, at: start.addingTimeInterval(0.6)))
        XCTAssertFalse(side.isLeft)
        XCTAssertFalse(side.note(rows(many("m", 50)), isAll: false, at: start.addingTimeInterval(OwnSide.patience + 1)))
        XCTAssertFalse(side.isLeft)
        // Opened again, it's as it was settled in between.
        side.left()
        XCTAssertTrue(side.note(rows(many("m", 50)), isAll: false, at: start.addingTimeInterval(20)))
        side.opened(at: start.addingTimeInterval(30))
        XCTAssertFalse(side.note(rows(many("o", 50)), isAll: false, at: start.addingTimeInterval(30.1)))
        XCTAssertTrue(side.isLeft)
    }

    /// Answers coming in as a room is first opened don't move yours either; they count from the next visit.
    func testAnswersRightAfterOpening() {
        let start = Date()
        var side = OwnSide()
        side.opened(at: start)
        XCTAssertTrue(side.note(rows(many("m", 10)), isAll: true, at: start.addingTimeInterval(0.2)))
        _ = side.note(rows(many("m", 10) + many("o", 5)), isAll: true, at: start.addingTimeInterval(1))
        XCTAssertTrue(side.isLeft)
        side.left()
        XCTAssertTrue(side.note(rows(many("m", 10) + many("o", 5)), isAll: true, at: start.addingTimeInterval(2)))
        XCTAssertFalse(side.isLeft)
        // Nor do yours, in a group just made.
        var new = OwnSide()
        new.opened(at: start)
        for count in 0...8 { _ = new.note(rows(many("m", count)), isAll: true, at: start.addingTimeInterval(0.2 * Double(count))) }
        XCTAssertFalse(new.isLeft)
    }
}
