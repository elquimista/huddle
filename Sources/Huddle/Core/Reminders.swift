import CryptoKit
import Foundation

/// A message to be reminded of at a time, as Slack's "Remind me about this": kept on this Mac
/// only, with the account's other private things (RemindersFile), and handed to macOS as an
/// alert for its time, which comes whether or not Huddle is open then (ReminderAlerts).
struct Reminder: Codable, Identifiable, Equatable {
    var id = UUID()
    let roomID: String
    let eventID: String
    /// The thread the message is in, for a reply in one.
    var threadRootID: String?
    var due: Date
    /// What the reminder says of the message: who wrote it, where, and the start of it.
    var senderName: String
    var roomName: String
    var text: String
    var created = Date()

    func isDue(at now: Date = .now) -> Bool { due <= now }

    /// Those come due by a time, in the order given; or only a room's.
    static func due(_ reminders: [Reminder], at now: Date = .now, inRoom roomID: String? = nil) -> [Reminder] {
        reminders.filter { $0.isDue(at: now) && (roomID == nil || $0.roomID == roomID) }
    }
}

/// An account's reminders, kept across launches, encrypted, in its store's folder, as its drafts
/// are (DraftsFile): what they quote is as private as the messages. Signing out deletes the
/// folder, and them with it.
struct RemindersFile {
    private let url: URL
    private let key: SymmetricKey

    init(storeID: String, passphrase: String) {
        self.init(url: StorePaths(storeID: storeID).data.appendingPathComponent("reminders"), passphrase: passphrase)
    }

    init(url: URL, passphrase: String) {
        self.url = url
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(passphrase.utf8)),
                                     salt: Data("app.huddle.reminders".utf8), info: Data(), outputByteCount: 32)
    }

    /// Empty if there are none, or the file can't be read.
    func read() -> [Reminder] {
        guard let sealed = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: key),
              let reminders = try? JSONDecoder().decode([Reminder].self, from: plain) else { return [] }
        return reminders
    }

    /// Replaces what's kept. No reminders, no file.
    func write(_ reminders: [Reminder]) throws {
        let manager = FileManager.default
        guard !reminders.isEmpty else {
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
            return
        }
        guard let sealed = try AES.GCM.seal(try JSONEncoder().encode(reminders), using: key).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sealed.write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// The times a reminder can be set for with one choice, as Slack and Mail offer them.
enum ReminderTime: CaseIterable {
    case twentyMinutes, oneHour, threeHours, tomorrow, nextWeek

    /// The hour a reminder for a day is for: the start of a working day.
    static let morning = 9

    func date(from now: Date = .now, calendar: Calendar = .current) -> Date {
        switch self {
        case .twentyMinutes: return now.addingTimeInterval(20 * 60)
        case .oneHour: return now.addingTimeInterval(60 * 60)
        case .threeHours: return now.addingTimeInterval(3 * 60 * 60)
        case .tomorrow:
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            return calendar.date(bySettingHour: Self.morning, minute: 0, second: 0, of: tomorrow) ?? tomorrow
        case .nextWeek:
            // The coming Monday's morning, a week on if today is Monday.
            let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
            return calendar.nextDate(after: tomorrow.addingTimeInterval(-1),
                                     matching: DateComponents(hour: Self.morning, minute: 0, weekday: 2),
                                     matchingPolicy: .nextTime) ?? tomorrow
        }
    }

    /// As a menu names it, with when that is for the ones a day or more away.
    func title(from now: Date = .now, calendar: Calendar = .current) -> String {
        switch self {
        case .twentyMinutes: return "In 20 Minutes"
        case .oneHour: return "In 1 Hour"
        case .threeHours: return "In 3 Hours"
        case .tomorrow: return "Tomorrow, " + Self.time(date(from: now, calendar: calendar), calendar: calendar)
        case .nextWeek:
            let monday = date(from: now, calendar: calendar)
            return "Next \(Self.weekday(monday, calendar: calendar)), " + Self.time(monday, calendar: calendar)
        }
    }

    /// When a reminder is for, as short as it can be said: "Today, 3:00 PM", "Tomorrow, 9:00 AM",
    /// "Monday, 9:00 AM" within the week, "Dec 12, 9:00 AM" further off (with its year in
    /// another year).
    static func describe(_ date: Date, from now: Date = .now, calendar: Calendar = .current) -> String {
        let time = time(date, calendar: calendar)
        let day = calendar.startOfDay(for: date)
        let today = calendar.startOfDay(for: now)
        let days = calendar.dateComponents([.day], from: today, to: day).day ?? 0
        switch days {
        case 0: return "Today, " + time
        case 1: return "Tomorrow, " + time
        case -1: return "Yesterday, " + time
        case 2...6: return weekday(date, calendar: calendar) + ", " + time
        default:
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            let locale = calendar.locale ?? .current
            let dayText = sameYear
                ? date.formatted(Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                    .month(.abbreviated).day())
                : date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: locale,
                                                  calendar: calendar, timeZone: calendar.timeZone))
            return dayText + ", " + time
        }
    }

    private static func time(_ date: Date, calendar: Calendar) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: calendar.locale ?? .current,
                                        calendar: calendar, timeZone: calendar.timeZone))
    }

    private static func weekday(_ date: Date, calendar: Calendar) -> String {
        date.formatted(Date.FormatStyle(locale: calendar.locale ?? .current, calendar: calendar,
                                        timeZone: calendar.timeZone).weekday(.wide))
    }
}
