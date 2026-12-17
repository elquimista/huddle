import AppKit
import UserNotifications

/// A reply in a thread to go to, in the thread's panel (`AccountSession.threadJump`).
struct ThreadJump: Equatable {
    let roomID: String
    let root: String
    let eventID: String
}

/// A message to set a reminder for, as the reminder will say it.
struct ReminderSubject: Equatable {
    let roomID: String
    let eventID: String
    var threadRootID: String?
    var senderName: String
    var roomName: String
    /// One line of the message.
    var text: String
    /// When it's for now, if a reminder is set for it.
    var due: Date?
}

// MARK: - An account's reminders

extension AccountSession {
    /// The reminder set for a message, if there is one.
    func reminder(forEvent eventID: String) -> Reminder? {
        reminders.first { $0.eventID == eventID }
    }

    /// Reminders come due and not yet done with: counted in the account's badge and the Dock's,
    /// as they come due.
    var dueReminderCount: Int {
        dueReminders().count
    }

    /// Reminders come due and not yet done with, soonest first: all of them, or a room's.
    /// Read again as one comes due, when nothing else about them changes.
    func dueReminders(inRoom roomID: String? = nil) -> [Reminder] {
        _ = remindersCameDue
        return Reminder.due(reminders, inRoom: roomID)
    }

    /// Rooms with a reminder come due, which their rows in the room list mark.
    var dueReminderRoomIDs: Set<String> {
        Set(dueReminders().map(\.roomID))
    }

    /// Takes back a reminder just done with (Undo, on its card in the room): as it was, due,
    /// and without its alert again, which was seen.
    func restoreReminder(_ reminder: Reminder) {
        guard !reminders.contains(where: { $0.id == reminder.id || $0.eventID == reminder.eventID }) else { return }
        reminders.append(reminder)
        reminders.sort { $0.due < $1.due }
        try? remindersFile.write(reminders)
        markReminders(inRooms: [reminder.roomID])
        watchReminders()
    }

    /// Sets a reminder for a message, or moves the one it has.
    func remind(about subject: ReminderSubject, at due: Date) {
        if let index = reminders.firstIndex(where: { $0.eventID == subject.eventID }) {
            reminders[index].due = due
            remember(changed: [reminders[index]])
        } else {
            let reminder = Reminder(roomID: subject.roomID, eventID: subject.eventID, threadRootID: subject.threadRootID,
                                    due: due, senderName: subject.senderName, roomName: subject.roomName,
                                    text: subject.text)
            reminders.append(reminder)
            remember(changed: [reminder])
        }
    }

    func moveReminder(_ id: UUID, to due: Date) {
        guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
        reminders[index].due = due
        remember(changed: [reminders[index]])
    }

    /// Done with, or no longer wanted.
    func removeReminder(_ id: UUID) {
        guard let index = reminders.firstIndex(where: { $0.id == id }) else { return }
        let gone = reminders.remove(at: index)
        remember(changed: [], removed: [gone])
    }

    /// Goes to the reminder's message: its room, and the message in it (its thread, for a reply
    /// in one). From its alert, Huddle comes to the front too. One that's come due is done with
    /// then, as a clicked alert is: it's brought you back to the message, as it was for. (Its
    /// alert's later buttons, or its menu in the list, put it off instead.)
    func openReminder(_ reminder: Reminder, fromAlert: Bool = false) {
        sheet = nil
        Notifier.shared.showMessage(accountID: id, roomID: reminder.roomID, thread: reminder.threadRootID,
                                    eventID: reminder.eventID, activates: fromAlert)
        if reminder.isDue() { removeReminder(reminder.id) }
    }

    /// At launch: each reminder to come handed to macOS again (it keeps them, but may have lost
    /// some), and the next watched for here.
    func startReminders() {
        for reminder in reminders where !reminder.isDue() {
            Notifier.shared.schedule(reminder, account: self)
        }
        watchReminders()
    }

    /// Saved, their alerts set or taken back, and what shows them told.
    private func remember(changed: [Reminder], removed: [Reminder] = []) {
        reminders.sort { $0.due < $1.due }
        try? remindersFile.write(reminders)
        for reminder in changed { Notifier.shared.schedule(reminder, account: self) }
        if !removed.isEmpty { Notifier.shared.unschedule(removed.map(\.id), accountID: id) }
        markReminders(inRooms: Set((changed + removed).map(\.roomID)))
        watchReminders()
    }

    /// The rooms' timelines and sidebar rows told when their messages are to be reminded of.
    private func markReminders(inRooms rooms: Set<String>) {
        for timeline in allTimelines where rooms.contains(timeline.roomID) { markReminders(on: timeline) }
        updateDueReminderCellStates(forRooms: rooms)
    }

    /// A timeline told when its messages are to be reminded of, and which reminders are due.
    func markReminders(on timeline: RoomTimeline) {
        let now = Date()
        let mine = reminders.filter { $0.roomID == timeline.roomID }
        timeline.reminders = Dictionary(mine.map { ($0.eventID, $0.due) }, uniquingKeysWith: min)
        timeline.dueReminders = Set(mine.filter { $0.isDue(at: now) }.map(\.eventID))
    }

    /// Wakes as the next reminder comes due, for what shows reminders to say so (its alert is
    /// macOS's to show), then waits for the one after.
    private func watchReminders() {
        reminderWatch?.cancel()
        guard let next = reminders.first(where: { !$0.isDue() }) else { return }
        reminderWatch = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0, next.due.timeIntervalSinceNow) + 0.25))
            guard !Task.isCancelled, let self else { return }
            let due = self.reminders.filter { $0.isDue() && $0.due > next.due.addingTimeInterval(-1) }
            if AppEnvironment.isDev {
                for reminder in due { print("DEV_REMINDER_DUE \(reminder.id) \(reminder.senderName): \(reminder.text)") }
                fflush(stdout)
            }
            self.remindersCameDue += 1
            self.markReminders(inRooms: Set(due.map(\.roomID)))
            self.watchReminders()
        }
    }
}

// MARK: - Alerts

/// A reminder's alert: handed to macOS for its time, so it comes whether or not Huddle is open
/// then (or the Mac was asleep). Clicking it goes to the message, and is the reminder done; its
/// buttons are Done, and later again: in 20 minutes, an hour, or tomorrow.
extension Notifier {
    nonisolated static let reminderCategory = "reminder"
    nonisolated static let reminderDoneAction = "reminderDone"
    /// A "later" action is this followed by how much later: seconds, or "tomorrow".
    nonisolated static let reminderLaterAction = "reminderLater:"

    /// The reminder's alert actions, for `categories`.
    static var reminderActions: [UNNotificationAction] {
        [UNNotificationAction(identifier: reminderDoneAction, title: "Done", options: []),
         UNNotificationAction(identifier: reminderLaterAction + "1200", title: "Remind Me in 20 Minutes", options: []),
         UNNotificationAction(identifier: reminderLaterAction + "3600", title: "Remind Me in 1 Hour", options: []),
         UNNotificationAction(identifier: reminderLaterAction + "tomorrow", title: "Remind Me Tomorrow", options: [])]
    }

    /// The Dev build with alerts off, as it starts: reminders are written to the log instead of
    /// shown (DEV_REMINDER_…), so testing puts nothing on the screen and makes no sound.
    static var holdsReminders: Bool { AppEnvironment.isDev && !NotificationSettings.isEnabled }

    nonisolated static func reminderIdentifier(accountID: String, id: UUID) -> String {
        "reminder|\(accountID)|\(id.uuidString)"
    }

    /// Hands a reminder's alert to macOS, in place of any it had for it.
    func schedule(_ reminder: Reminder, account: AccountSession) {
        let content = UNMutableNotificationContent()
        content.title = "Reminder"
        let place = reminder.roomName.isEmpty || reminder.roomName == reminder.senderName
            ? reminder.senderName : "\(reminder.senderName) in \(reminder.roomName)"
        content.subtitle = [place, arrival(on: account)].compactMap { $0 }.joined(separator: " · ")
        content.body = NotificationSettings.showsText ? reminder.text : "A message from \(reminder.senderName)"
        content.categoryIdentifier = Self.reminderCategory
        content.threadIdentifier = "reminders|\(account.id)"
        content.userInfo = ["account": account.id, "room": reminder.roomID, "thread": reminder.threadRootID ?? "",
                            "event": reminder.eventID, "reminder": reminder.id.uuidString, "roomName": reminder.roomName]
        content.sound = AlertSound.forAlert
        let identifier = Self.reminderIdentifier(accountID: account.id, id: reminder.id)
        if Self.holdsReminders || AppEnvironment.isDev {
            print("DEV_REMINDER_SCHEDULED \(reminder.id) due=\(ISO8601DateFormatter().string(from: reminder.due)) "
                  + "held=\(Self.holdsReminders) | \(content.title) | \(content.subtitle) | \(content.body)")
            fflush(stdout)
        }
        guard !Self.holdsReminders, let center = UNUserNotificationCenter.currentIfBundled else { return }
        let wait = reminder.due.timeIntervalSinceNow
        let trigger: UNNotificationTrigger = wait > 60
            ? UNCalendarNotificationTrigger(dateMatching: Calendar.current.dateComponents(
                [.year, .month, .day, .hour, .minute, .second], from: reminder.due), repeats: false)
            : UNTimeIntervalNotificationTrigger(timeInterval: max(1, wait), repeats: false)
        center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)) { error in
            guard AppEnvironment.isDev else { return }
            UNUserNotificationCenter.current().getPendingNotificationRequests { pending in
                let reminders = pending.filter { $0.content.categoryIdentifier == Self.reminderCategory }
                print("DEV_REMINDER_PENDING \(reminders.count) \(error.map { "error=\($0.localizedDescription)" } ?? "")")
                fflush(stdout)
            }
        }
    }

    /// Takes reminders' alerts back, waiting or shown.
    func unschedule(_ ids: [UUID], accountID: String) {
        let identifiers = ids.map { Self.reminderIdentifier(accountID: accountID, id: $0) }
        if AppEnvironment.isDev {
            print("DEV_REMINDER_UNSCHEDULED \(ids.map(\.uuidString).joined(separator: ","))")
            fflush(stdout)
        }
        guard let center = UNUserNotificationCenter.currentIfBundled else { return }
        center.removePendingNotificationRequests(withIdentifiers: identifiers)
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
        if AppEnvironment.isDev {
            center.getPendingNotificationRequests { pending in
                print("DEV_REMINDER_PENDING \(pending.filter { $0.content.categoryIdentifier == Self.reminderCategory }.count)")
                fflush(stdout)
            }
        }
    }

    /// Every one of an account's reminders' alerts taken back: it's signing out.
    func unscheduleReminders(accountID: String) {
        guard let center = UNUserNotificationCenter.currentIfBundled else { return }
        let prefix = "reminder|\(accountID)|"
        center.getPendingNotificationRequests { requests in
            UNUserNotificationCenter.current().removePendingNotificationRequests(
                withIdentifiers: requests.map(\.identifier).filter { $0.hasPrefix(prefix) })
        }
        center.getDeliveredNotifications { delivered in
            UNUserNotificationCenter.current().removeDeliveredNotifications(
                withIdentifiers: delivered.map(\.request.identifier).filter { $0.hasPrefix(prefix) })
        }
    }

    /// A reminder's alert answered: clicked, Done, or later. Also how the Dev build answers one
    /// it held (HUDDLE_DEV_CLICK's "app.huddle.dev.reminder").
    func answerReminder(_ id: UUID, accountID: String, action: String, activates: Bool = true) {
        guard let account = store?.accounts.first(where: { $0.id == accountID }),
              let reminder = account.reminders.first(where: { $0.id == id }) else { return }
        if AppEnvironment.isDev {
            print("DEV_REMINDER_ANSWER \(id) \(action)")
            fflush(stdout)
        }
        switch action {
        case Self.reminderDoneAction:
            account.removeReminder(id)
        case let later where later.hasPrefix(Self.reminderLaterAction):
            let amount = later.dropFirst(Self.reminderLaterAction.count)
            let due = amount == "tomorrow" ? ReminderTime.tomorrow.date()
                : Date().addingTimeInterval(TimeInterval(amount) ?? 3600)
            account.moveReminder(id, to: due)
        case UNNotificationDismissActionIdentifier:
            break
        default:
            account.openReminder(reminder, fromAlert: activates)
        }
    }

    /// Goes to a message: its account, room and place in the room (or its thread, for a reply
    /// in one), as a search result does.
    func showMessage(accountID: String, roomID: String, thread: String?, eventID: String, activates: Bool) {
        let thread = thread.flatMap { $0.isEmpty ? nil : $0 }
        // To the message, not to where the room was left: from its newest, as a search result.
        guard show(accountID: accountID, roomID: roomID, thread: thread, atNewest: true),
              let account = store?.accounts.first(where: { $0.id == accountID }) else { return }
        if let thread {
            // To the reply in the thread's panel, whether that's open already or opening.
            account.threadJump = ThreadJump(roomID: roomID, root: thread, eventID: eventID)
        } else {
            account.timeline(for: roomID)?.requestedJump = eventID
        }
        guard activates else { return }
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }
}

extension UNUserNotificationCenter {
    /// The center, where there is one: only inside an app bundle (not in tests).
    static var currentIfBundled: UNUserNotificationCenter? {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundlePath.hasSuffix(".app") ? .current() : nil
    }
}
