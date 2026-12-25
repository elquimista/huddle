import Foundation

/// How a day is named in a conversation, over what was said that day: as short as tells it apart,
/// since in a quiet room there can be one for every message.
enum DayLabel {
    /// "Today", "Yesterday", "Wed, Dec 23", or, in another year, "Tue, Dec 23, 2025".
    static func short(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).month(.abbreviated).day()
        if !calendar.isDate(date, equalTo: now, toGranularity: .year) { style = style.year() }
        return date.formatted(style)
    }

    /// All of it: "Wednesday, December 23, 2026".
    static func full(_ date: Date) -> String { date.formatted(date: .complete, time: .omitted) }
}
