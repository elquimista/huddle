import Foundation

/// Going to a day in a room's history, as Element's Jump to Date does (/jumptodate, and Go ▸ Go
/// to Date…): the first thing said on or after the start of that day, which the server finds
/// (Matrix 1.6's `timestamp_to_event`), shown in the room's history around it as a search
/// result is.
enum DateJump {
    /// The day a date typed after /jumptodate means, at its start: "2026-11-20", or as it's
    /// usually written, "Nov 20", "20 November 2025", "yesterday", "Monday" (as macOS reads
    /// them: "last Monday" is the one in the week before this). Nil for anything else, or for
    /// text with more than a date in it. Going back in a room's history, a day named without
    /// its year, or a weekday alone, is the last one there was, not the next to come.
    static func day(from text: String, now: Date = .now, calendar: Calendar = .current) -> Date? {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard !typed.isEmpty else { return nil }
        let iso = DateFormatter()
        iso.locale = Locale(identifier: "en_US_POSIX")
        iso.calendar = calendar
        iso.timeZone = calendar.timeZone
        iso.dateFormat = "yyyy-MM-dd"
        if let date = iso.date(from: typed) { return calendar.startOfDay(for: date) }
        if typed.lowercased() == "today" { return calendar.startOfDay(for: now) }
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue) else { return nil }
        let whole = NSRange(typed.startIndex..., in: typed)
        guard let match = detector.firstMatch(in: typed, range: whole), match.range == whole,
              let date = match.date else { return nil }
        var day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let words = typed.lowercased()
        let weekdays = (calendar.weekdaySymbols + calendar.shortWeekdaySymbols).map { $0.lowercased() }
        if day > today, weekdays.contains(where: words.contains) {
            while day > today, let earlier = calendar.date(byAdding: .day, value: -7, to: day) { day = earlier }
        } else if day > today, typed.contains(where: \.isNumber),
                  typed.range(of: #"\d{4}"#, options: .regularExpression) == nil,
                  let earlier = calendar.date(byAdding: .year, value: -1, to: day) {
            // A month and day ("Dec 25"): last year's. ("Tomorrow" has no day to go back a year on.)
            day = earlier
        }
        return day
    }

    /// What's said when nothing in the room is as late as the start of a day.
    static func nothingSaid(since day: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        calendar.isDate(day, inSameDayAs: now) ? "Nothing has been said here today."
            : "Nothing has been said here since \(describe(day, now: now, calendar: calendar))."
    }

    /// A day as said back: "Friday, November 20", with its year if it isn't this one.
    static func describe(_ day: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        var style = Date.FormatStyle.dateTime.weekday(.wide).month(.wide).day()
        if calendar.component(.year, from: day) != calendar.component(.year, from: now) { style = style.year() }
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return day.formatted(style)
    }
}

extension AccountSession {
    /// The first thing in a room, for Home (`ConversationKeys`): as a rule, someone making it.
    func firstEvent(inRoom roomID: String) async throws -> String? {
        try await firstEvent(inRoom: roomID, from: Date(timeIntervalSince1970: 0))
    }

    /// The first event in a room at or after a moment, as the server finds it; nil if nothing
    /// in the room is that late.
    func firstEvent(inRoom roomID: String, from moment: Date) async throws -> String? {
        let milliseconds = Int64((moment.timeIntervalSince1970 * 1000).rounded())
        let (status, reply) = try await clientAPI(
            "GET", "../v1/rooms/\(Self.pathComponent(roomID))/timestamp_to_event",
            query: [URLQueryItem(name: "ts", value: String(milliseconds)), URLQueryItem(name: "dir", value: "f")])
        // Nothing that late; a server too old to look (M_UNRECOGNIZED) says 404 as well.
        if status == 404, reply["errcode"] as? String == "M_NOT_FOUND" { return nil }
        guard status == 200, let eventID = reply["event_id"] as? String else {
            throw ClientAPIError.refused(status: status, message: status == 404 || status == 400
                                         ? "Your server can’t find messages by date."
                                         : reply["error"] as? String)
        }
        return eventID
    }
}
