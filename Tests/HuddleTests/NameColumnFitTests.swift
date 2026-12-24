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
        XCTAssertEqual(fit.width(hasColon: true), IRCNameColumn.defaultWidth, "nobody named yet")
        XCTAssertTrue(fit.note([row("Bob", from: "bob")]))
        XCTAssertEqual(fit.width(hasColon: true), IRCNameColumn.widths.lowerBound)
        XCTAssertTrue(fit.note([row("Bob", from: "bob"), row("Carolina", from: "carol")]))
        let carolina = fit.width(hasColon: false)
        XCTAssertGreaterThan(carolina, IRCNameColumn.widths.lowerBound)
        XCTAssertLessThan(carolina, IRCNameColumn.defaultWidth)
        XCTAssertGreaterThan(fit.width(hasColon: true), carolina, "the colon goes in it too")

        XCTAssertTrue(fit.note([row("Bartholomew Featherstonehaugh", from: "bart")]))
        XCTAssertEqual(fit.width(hasColon: true), NameColumnFit.widest)
        XCTAssertGreaterThan(fit.width(hasColon: true, atMost: 260), NameColumnFit.widest)
    }

    /// It starts where it was, and gets no narrower while the conversation is open.
    func testDoesNotShrink() {
        var fit = NameColumnFit()
        _ = fit.note([row("Bob", from: "bob"), row("Carolina", from: "carol")])
        let wide = fit.width(hasColon: true)
        XCTAssertFalse(fit.note([row("Bob", from: "bob")]), "her messages are no longer loaded")
        XCTAssertEqual(fit.width(hasColon: true), wide)

        // Next time, before anything has loaded, and with only his messages loaded.
        var next = NameColumnFit(start: fit.longest)
        XCTAssertEqual(next.width(hasColon: true), wide)
        _ = next.note([row("Bob", from: "bob")])
        XCTAssertEqual(next.width(hasColon: true), wide)
        XCTAssertEqual(next.toRemember(rowsLoaded: 20, isAll: false), fit.longest, "she may be further back")
        XCTAssertEqual(next.toRemember(rowsLoaded: 200, isAll: false)?.person, "@bob:example.org",
                       "no wider than he needs, the time after that")
        XCTAssertEqual(next.toRemember(rowsLoaded: 20, isAll: true)?.person, "@bob:example.org", "she isn't")
        _ = next.note([row("Carolina the Second", from: "carol")])
        XCTAssertEqual(next.toRemember(rowsLoaded: 20, isAll: false), next.longest)
        XCTAssertGreaterThan(next.width(hasColon: true, atMost: 260), wide)
    }

    /// Someone known by an ID at first, or by a longer name than now, leaves no wide column behind.
    func testANewNameCountsInsteadOfTheOldOne() {
        var fit = NameColumnFit()
        _ = fit.note([row("telegram_123456789", from: "eve"), row("Bob", from: "bob")])
        let known = fit.longest
        XCTAssertTrue(fit.note([row("Eve", from: "eve")]))
        XCTAssertEqual(fit.width(hasColon: true), IRCNameColumn.widths.lowerBound)

        // Named since the room was last open: as soon as a message of hers loads, however few do.
        var next = NameColumnFit(start: known)
        _ = next.note([row("Bob", from: "bob")])
        XCTAssertGreaterThan(next.width(hasColon: true), IRCNameColumn.widths.lowerBound)
        _ = next.note([row("Bob", from: "bob"), row("Eve", from: "eve")])
        XCTAssertEqual(next.width(hasColon: true), IRCNameColumn.widths.lowerBound)
        XCTAssertEqual(next.toRemember(rowsLoaded: 2, isAll: false), next.longest)
        XCTAssertNotEqual(next.longest, known)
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

    /// Whoever goes on isn't named again.
    func testOnlyNamesThatShow() {
        var fit = NameColumnFit()
        XCTAssertFalse(fit.note([row("Bob", from: "bob", starts: false), TimelineRow(id: "n", kind: .notice("Dan joined"))]))
    }
}
