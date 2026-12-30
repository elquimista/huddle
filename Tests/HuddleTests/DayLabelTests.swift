import XCTest
@testable import Huddle

final class DayLabelTests: XCTestCase {
    private var calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/Stockholm")!
        return calendar
    }()

    private func day(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func label(_ date: Date, now: Date, _ locale: String = "en_US") -> String {
        DayLabel.short(date, now: now, calendar: calendar, locale: Locale(identifier: locale))
    }

    /// The year only where it isn't this one.
    func testAsShortAsTellsItApart() {
        let now = day(2026, 12, 25, hour: 7)
        XCTAssertEqual(label(day(2026, 12, 25, hour: 0), now: now), "Today")
        XCTAssertEqual(label(day(2026, 12, 24, hour: 23), now: now), "Yesterday")
        XCTAssertEqual(label(day(2026, 12, 23), now: now), "Wed, Dec 23")
        XCTAssertEqual(label(day(2026, 1, 2), now: now), "Fri, Jan 2")
        XCTAssertEqual(label(day(2025, 12, 23), now: now), "Tue, Dec 23, 2025")
    }

    /// Yesterday can be in another year, and a day before that is named with its year.
    func testAroundNewYear() {
        let now = day(2027, 1, 1)
        XCTAssertEqual(label(day(2026, 12, 31), now: now), "Yesterday")
        XCTAssertEqual(label(day(2026, 12, 30), now: now), "Wed, Dec 30, 2026")
    }

    /// As it's written where the Mac is set to be.
    func testElsewhere() {
        let now = day(2026, 12, 25)
        XCTAssertEqual(label(day(2026, 12, 23), now: now, "en_GB"), "Wed 23 Dec")
        XCTAssertTrue(label(day(2026, 12, 23), now: now, "de_DE").contains("23. Dez"))
    }
}
