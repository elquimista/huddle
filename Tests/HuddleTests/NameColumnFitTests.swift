import XCTest
@testable import Huddle

/// The names column, as wide as the names in the conversation need (`NameColumnFit`).
@MainActor
final class NameColumnFitTests: XCTestCase {
    private func row(_ name: String, from sender: String, starts: Bool = true) -> TimelineRow {
        var message = MessageRow(itemID: .eventId(eventId: "\(sender) \(name)"), sender: "@\(sender):example.org",
                                 senderName: name, isOwn: false, date: Date(timeIntervalSince1970: 0), body: .text("ok"))
        message.showsHeader = starts
        return TimelineRow(id: "\(sender) \(name)", kind: .message(message))
    }

    func testAsWideAsTheLongestNameUpToALimit() {
        var fit = NameColumnFit()
        XCTAssertEqual(fit.width(), IRCNameColumn.defaultWidth, "nobody named yet")
        XCTAssertTrue(fit.note([row("Bob", from: "bob")]))
        XCTAssertEqual(fit.width(), IRCNameColumn.widths.lowerBound)
        XCTAssertTrue(fit.note([row("Bob", from: "bob"), row("Carolina", from: "carol")]))
        let carolina = fit.width()
        XCTAssertGreaterThan(carolina, IRCNameColumn.widths.lowerBound)
        XCTAssertLessThan(carolina, IRCNameColumn.defaultWidth)

        XCTAssertTrue(fit.note([row("Bartholomew Featherstonehaugh", from: "bart")]))
        XCTAssertEqual(fit.width(), NameColumnFit.widest)
        XCTAssertGreaterThan(fit.width(atMost: 260), NameColumnFit.widest)
    }

    /// It starts where it was, and gets no narrower while the conversation is open.
    func testDoesNotShrink() {
        var fit = NameColumnFit()
        _ = fit.note([row("Bob", from: "bob"), row("Carolina", from: "carol")])
        let wide = fit.width()
        XCTAssertFalse(fit.note([row("Bob", from: "bob")]), "her messages are no longer loaded")
        XCTAssertEqual(fit.width(), wide)

        // Next time, before anything has loaded, and with only his messages loaded.
        var next = NameColumnFit(start: fit.longest)
        XCTAssertEqual(next.width(), wide)
        _ = next.note([row("Bob", from: "bob")])
        XCTAssertEqual(next.width(), wide)
        XCTAssertEqual(next.toRemember(rowsLoaded: 20, isAll: false), fit.longest, "she may be further back")
        XCTAssertEqual(next.toRemember(rowsLoaded: 200, isAll: false)?.person, "@bob:example.org",
                       "no wider than he needs, the time after that")
        XCTAssertEqual(next.toRemember(rowsLoaded: 20, isAll: true)?.person, "@bob:example.org", "she isn't")
        _ = next.note([row("Carolina the Second", from: "carol")])
        XCTAssertEqual(next.toRemember(rowsLoaded: 20, isAll: false), next.longest)
        XCTAssertGreaterThan(next.width(atMost: 260), wide)
    }

    /// Someone known by an ID at first, or by a longer name than now, leaves no wide column behind.
    func testANewNameCountsInsteadOfTheOldOne() {
        var fit = NameColumnFit()
        _ = fit.note([row("telegram_123456789", from: "eve"), row("Bob", from: "bob")])
        let known = fit.longest
        XCTAssertTrue(fit.note([row("Eve", from: "eve")]))
        XCTAssertEqual(fit.width(), IRCNameColumn.widths.lowerBound)

        // Named since the room was last open: as soon as a message of hers loads, however few do.
        var next = NameColumnFit(start: known)
        _ = next.note([row("Bob", from: "bob")])
        XCTAssertGreaterThan(next.width(), IRCNameColumn.widths.lowerBound)
        _ = next.note([row("Bob", from: "bob"), row("Eve", from: "eve")])
        XCTAssertEqual(next.width(), IRCNameColumn.widths.lowerBound)
        XCTAssertEqual(next.toRemember(rowsLoaded: 2, isAll: false), next.longest)
        XCTAssertNotEqual(next.longest, known)
    }

    /// Yours has a column of its own; or, where your messages are at the left (`OwnSide`), it's in
    /// this one.
    func testYourNameCountsOnlyWhereItsInTheColumn() {
        var fit = NameColumnFit(own: "@carol:example.org")
        _ = fit.note([row("Carolina", from: "carol")])
        XCTAssertEqual(fit.width(), IRCNameColumn.defaultWidth, "nobody else named")
        let yours = fit.width(hasYours: true)
        XCTAssertGreaterThan(yours, IRCNameColumn.widths.lowerBound)
        XCTAssertLessThan(yours, IRCNameColumn.defaultWidth)
        _ = fit.note([row("Bob", from: "bob")])
        XCTAssertEqual(fit.width(), IRCNameColumn.widths.lowerBound)
        XCTAssertEqual(fit.width(hasYours: true), yours)
    }

    func testNothingToRememberWithNobodyNamed() {
        XCTAssertNil(NameColumnFit().toRemember(rowsLoaded: 0, isAll: true))
        let start = NameColumnFit.Longest(person: "@bob:example.org", width: 80)
        XCTAssertEqual(NameColumnFit(start: start).toRemember(rowsLoaded: 0, isAll: true), start)
    }

    func testAnIDUnderTheNameIsNotTakenForPartOfIt() {
        var fit = NameColumnFit(), whole = NameColumnFit()
        _ = fit.note([row("Bob (@bob:example.org)", from: "bob")])
        _ = whole.note([row("Bob (@bob:example.net)", from: "bob")])
        XCTAssertLessThan(fit.longest?.width ?? 0, whole.longest?.width ?? 0)
    }

    /// Yours stands at the row's other end, in a column of its own: however long, it doesn't widen
    /// the others'.
    func testYoursHasAColumnOfItsOwn() {
        let own = "@me:example.org"
        var fit = NameColumnFit(start: .init(person: own, width: 110), own: own)
        XCTAssertNil(fit.longest)
        _ = fit.note([row("Bob", from: "bob"), row("Bartholomew F.", from: "me")])
        XCTAssertEqual(fit.width(), IRCNameColumn.widths.lowerBound)
        XCTAssertEqual(fit.longest?.person, "@bob:example.org")
        XCTAssertGreaterThan(fit.ownWidth, 80)
        _ = fit.note([row("Al", from: "me")])
        XCTAssertLessThan(fit.ownWidth, 20, "as wide as it is, no more")
        _ = fit.note([row("Bartholomew Featherstonehaugh", from: "me")])
        XCTAssertEqual(fit.ownWidth, NameColumnFit.widest)
    }

    /// Whoever goes on isn't named again.
    func testOnlyNamesThatShow() {
        var fit = NameColumnFit()
        XCTAssertFalse(fit.note([row("Bob", from: "bob", starts: false), TimelineRow(id: "n", kind: .notice("Dan joined"))]))
    }
}
