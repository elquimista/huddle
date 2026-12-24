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
    func testDoesNotShrinkButForANewName() {
        var fit = NameColumnFit()
        _ = fit.note([row("Bob", from: "bob"), row("Carolina", from: "carol")])
        let wide = fit.width(hasColon: true)
        XCTAssertFalse(fit.note([row("Bob", from: "bob")]), "her messages are no longer loaded")
        XCTAssertEqual(fit.width(hasColon: true), wide)

        // Next time, before anything has loaded, and with only his messages loaded.
        var next = NameColumnFit(start: fit.needed)
        XCTAssertEqual(next.width(hasColon: true), wide)
        _ = next.note([row("Bob", from: "bob")])
        XCTAssertEqual(next.width(hasColon: true), wide)
        XCTAssertNil(next.toRemember(rowsLoaded: 20), "she may be further back")
        XCTAssertEqual(next.toRemember(rowsLoaded: 200), next.needed, "no wider than he needs, the time after that")
        _ = next.note([row("Carolina the Second", from: "carol")])
        XCTAssertEqual(next.toRemember(rowsLoaded: 20), next.needed)

        // Known by an ID at first.
        var named = NameColumnFit()
        _ = named.note([row("telegram_123456789", from: "eve")])
        XCTAssertTrue(named.note([row("Eve", from: "eve")]))
        XCTAssertEqual(named.width(hasColon: true), IRCNameColumn.widths.lowerBound)
    }

    func testAnIDUnderTheNameIsNotTakenForPartOfIt() {
        var fit = NameColumnFit(), whole = NameColumnFit()
        _ = fit.note([row("Bob (@bob:example.org)", from: "bob")])
        _ = whole.note([row("Bob (@bob:example.net)", from: "bob")])
        XCTAssertLessThan(fit.needed, whole.needed)
    }

    /// Whoever goes on isn't named again.
    func testOnlyNamesThatShow() {
        var fit = NameColumnFit()
        XCTAssertFalse(fit.note([row("Bob", from: "bob", starts: false), TimelineRow(id: "n", kind: .notice("Dan joined"))]))
    }
}
