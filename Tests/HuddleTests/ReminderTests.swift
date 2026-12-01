import XCTest
@testable import Huddle

/// Reminders (Reminders.swift): the times they're set for, how a time is said, and keeping them.
final class ReminderTests: XCTestCase {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    /// "2026-12-02 14:30", in London.
    private func date(_ text: String) -> Date {
        let parts = text.split(whereSeparator: { $0 == "-" || $0 == " " || $0 == ":" }).compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                                  hour: parts[3], minute: parts[4]))!
    }

    /// Times as formatters write them, with a plain space before "AM" rather than a narrow one.
    private func plain(_ text: String) -> String { text.replacingOccurrences(of: "\u{202F}", with: " ") }

    func testTimes() {
        let wednesday = date("2026-12-02 14:30")
        XCTAssertEqual(ReminderTime.twentyMinutes.date(from: wednesday, calendar: calendar), wednesday.addingTimeInterval(1200))
        XCTAssertEqual(ReminderTime.oneHour.date(from: wednesday, calendar: calendar), date("2026-12-02 15:30"))
        XCTAssertEqual(ReminderTime.threeHours.date(from: wednesday, calendar: calendar), date("2026-12-02 17:30"))
        XCTAssertEqual(ReminderTime.tomorrow.date(from: wednesday, calendar: calendar), date("2026-12-03 09:00"))
        XCTAssertEqual(ReminderTime.nextWeek.date(from: wednesday, calendar: calendar), date("2026-12-07 09:00"))
        // On a Monday, next week's Monday, even before its morning; on a Sunday, tomorrow.
        XCTAssertEqual(ReminderTime.nextWeek.date(from: date("2026-12-07 08:00"), calendar: calendar), date("2026-12-14 09:00"))
        XCTAssertEqual(ReminderTime.nextWeek.date(from: date("2026-12-06 20:00"), calendar: calendar), date("2026-12-07 09:00"))
        // Late at night, tomorrow is still the next day's morning.
        XCTAssertEqual(ReminderTime.tomorrow.date(from: date("2026-12-02 23:50"), calendar: calendar), date("2026-12-03 09:00"))
    }

    func testTitles() {
        let wednesday = date("2026-12-02 14:30")
        XCTAssertEqual(ReminderTime.allCases.map { plain($0.title(from: wednesday, calendar: calendar)) },
                       ["In 20 Minutes", "In 1 Hour", "In 3 Hours", "Tomorrow, 9:00 AM", "Next Monday, 9:00 AM"])
    }

    func testDescriptions() {
        let now = date("2026-12-02 14:30")
        func said(_ text: String) -> String { plain(ReminderTime.describe(date(text), from: now, calendar: calendar)) }
        XCTAssertEqual(said("2026-12-02 15:00"), "Today, 3:00 PM")
        XCTAssertEqual(said("2026-12-03 09:00"), "Tomorrow, 9:00 AM")
        XCTAssertEqual(said("2026-12-01 18:15"), "Yesterday, 6:15 PM")
        XCTAssertEqual(said("2026-12-05 09:00"), "Saturday, 9:00 AM")
        XCTAssertEqual(said("2026-12-20 09:00"), "Dec 20, 9:00 AM")
        XCTAssertEqual(said("2027-01-05 09:00"), "Jan 5, 2027, 9:00 AM")
    }

    func testKeptEncrypted() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("reminders-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("reminders")
        let file = RemindersFile(url: url, passphrase: "secret")
        let reminder = Reminder(roomID: "!r:x", eventID: "$e", threadRootID: nil, due: date("2026-12-03 09:00"),
                                senderName: "Bob", roomName: "General", text: "Lunch at noon?")
        try file.write([reminder])
        XCTAssertEqual(file.read(), [reminder])
        // Not to be read without the account's key, nor in plain sight.
        XCTAssertEqual(RemindersFile(url: url, passphrase: "other").read(), [])
        XCTAssertFalse(String(decoding: try Data(contentsOf: url), as: UTF8.self).contains("Lunch"))
        // None left, no file.
        try file.write([])
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    /// For VoiceOver, a submenu's items are actions of their own, named with it.
    func testRemindMeMenu() {
        let item = MessageMenuItem.remindMe(due: nil, remind: { _ in }, custom: {})
        XCTAssertEqual(item.title, "Remind Me About This")
        XCTAssertEqual(item.children.map(\.title).first, "In 20 Minutes")
        XCTAssertEqual(item.children.last?.title, "Custom…")
        XCTAssertEqual(item.accessibilityActions.first?.title, "Remind Me About This: In 20 Minutes")
        let set = MessageMenuItem.remindMe(due: Date().addingTimeInterval(3600), remind: { _ in }, custom: {})
        XCTAssertFalse(set.children[0].isEnabled)
        XCTAssertEqual(set.children.last?.title, "Remove Reminder")
        // The line saying when it's set for isn't an action.
        XCTAssertFalse(set.accessibilityActions.contains { $0.title.contains("Set for") })
    }
}
