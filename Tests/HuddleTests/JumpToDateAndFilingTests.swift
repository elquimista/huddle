import XCTest
@testable import Huddle

/// Going to a day in a room's history (/jumptodate, Go ▸ Go to Date…, DateJump.swift), and filing
/// a room as a direct chat or not (/converttodm, /converttoroom, DirectChats.swift).
final class JumpToDateAndFilingTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    private func day(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day))!
    }

    private func action(_ typed: String) -> Result<SlashCommand.Action, SlashCommand.Problem>? {
        guard case .command(let command, let arguments) = SlashCommand.read(typed) else { return nil }
        return command.action(arguments: arguments, ownServer: "example.org")
    }

    func testADayTypedAsElementTakesIt() {
        XCTAssertEqual(DateJump.day(from: "2026-11-20", calendar: calendar), day(2026, 11, 20))
        XCTAssertEqual(DateJump.day(from: " 2025-01-31. ", calendar: calendar), day(2025, 1, 31))
    }

    func testADayAsItsUsuallyWritten() {
        XCTAssertEqual(DateJump.day(from: "November 20, 2025", calendar: calendar), day(2025, 11, 20))
        // Today and yesterday as the Mac has them, in its own time zone, as macOS reads days in
        // it (London's may be a day on).
        let local = Calendar.current
        XCTAssertEqual(DateJump.day(from: "today", calendar: local), local.startOfDay(for: .now))
        let yesterday = local.date(byAdding: .day, value: -1, to: local.startOfDay(for: .now))!
        XCTAssertEqual(DateJump.day(from: "yesterday", calendar: local), yesterday)
    }

    func testADayNamedAloneIsTheLastOne() {
        // In the Mac's own time zone, as macOS reads days in it.
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        // A weekday: today's, or the last one, never the next.
        let monday = DateJump.day(from: "Monday", calendar: calendar)!
        XCTAssertEqual(calendar.component(.weekday, from: monday), 2)
        XCTAssertLessThanOrEqual(monday, today)
        XCTAssertGreaterThan(monday, calendar.date(byAdding: .day, value: -7, to: today)!)
        // A month and day still to come this year: last year's.
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day().locale(Locale(identifier: "en_US"))
        style.timeZone = calendar.timeZone
        let named = tomorrow.formatted(style)
        XCTAssertEqual(DateJump.day(from: named, calendar: calendar), calendar.date(byAdding: .year, value: -1, to: tomorrow))
        // Its year given, or "tomorrow": as it is, for /jumptodate to say it hasn't come.
        XCTAssertEqual(DateJump.day(from: "tomorrow", calendar: calendar), tomorrow)
    }

    func testAnythingElseIsntADay() {
        XCTAssertNil(DateJump.day(from: "", calendar: calendar))
        XCTAssertNil(DateJump.day(from: "lunch", calendar: calendar))
        // More than a date: what's meant isn't clear.
        XCTAssertNil(DateJump.day(from: "2026-11-20 after lunch with Bob", calendar: calendar))
    }

    func testADayIsSaidWithItsYearOnlyWhenNeeded() {
        let now = day(2026, 12, 2)
        XCTAssertEqual(DateJump.describe(day(2026, 11, 20), now: now, calendar: calendar), "Friday, November 20")
        XCTAssertEqual(DateJump.describe(day(2025, 11, 20), now: now, calendar: calendar), "Thursday, November 20, 2025")
    }

    func testNothingSaidSinceADay() {
        let now = day(2026, 12, 2).addingTimeInterval(15 * 3600)
        XCTAssertEqual(DateJump.nothingSaid(since: day(2026, 12, 2), now: now, calendar: calendar),
                       "Nothing has been said here today.")
        XCTAssertEqual(DateJump.nothingSaid(since: day(2026, 11, 20), now: now, calendar: calendar),
                       "Nothing has been said here since Friday, November 20.")
    }

    func testJumpToDateTakesADay() {
        guard case .success(.jumpToDate(let date))? = action("/jumptodate 2026-11-20") else {
            return XCTFail("\(String(describing: action("/jumptodate 2026-11-20")))")
        }
        XCTAssertEqual(date, Calendar.current.startOfDay(for: Calendar.current.date(from: DateComponents(year: 2026, month: 11, day: 20))!))
        guard case .failure? = action("/jumptodate") else { return XCTFail("a day is needed") }
        guard case .failure(let later)? = action("/jumptodate 2999-01-01") else { return XCTFail("still to come") }
        XCTAssertEqual(later.message, "That day hasn’t come yet.")
        guard case .failure? = action("/jumptodate whenever") else { return XCTFail("not a day") }
    }

    func testConvertingTakesNothingAfterIt() {
        guard case .success(.fileAsDirect(true))? = action("/converttodm"),
              case .success(.fileAsDirect(false))? = action("/converttoroom"),
              case .failure? = action("/converttodm @bob:example.org") else {
            return XCTFail("\(String(describing: action("/converttodm")))")
        }
    }

    func testFilingUnderThePeopleInItNow() {
        // A group Carol has left, filed under her and Bob, made a chat with Bob alone.
        let direct = ["@bob:x": ["!chat", "!group"], "@carol:x": ["!group"], "@dave:x": ["!other"]]
        XCTAssertEqual(DirectChats.refiled(direct, room: "!group", under: ["@bob:x"]),
                       ["@bob:x": ["!chat", "!group"], "@dave:x": ["!other"]])
        // Under several: a group.
        XCTAssertEqual(DirectChats.refiled(["@dave:x": ["!other"]], room: "!room", under: ["@bob:x", "@carol:x"]),
                       ["@bob:x": ["!room"], "@carol:x": ["!room"], "@dave:x": ["!other"]])
        // Under nobody: a room, and nobody left with nothing filed.
        XCTAssertEqual(DirectChats.refiled(direct, room: "!group", under: []),
                       ["@bob:x": ["!chat"], "@dave:x": ["!other"]])
        // As it is already: nothing to write.
        XCTAssertEqual(DirectChats.refiled(["@bob:x": ["!chat"]], room: "!chat", under: ["@bob:x"]), ["@bob:x": ["!chat"]])
    }
}
