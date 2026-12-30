import SwiftUI
import Perception

// MARK: - The message menu's Remind Me About This

extension MessageMenuItem {
    /// Remind Me About This, as a submenu: the times one choice sets (ReminderTime), Custom… for
    /// any other, and, with one set, when it's for and Remove Reminder.
    static func remindMe(due: Date?, remind: @escaping (Date?) -> Void, custom: @escaping () -> Void) -> MessageMenuItem {
        var items: [MessageMenuItem] = []
        if let due {
            items.append(MessageMenuItem("Set for \(ReminderTime.describe(due))", isEnabled: false))
            items.append(.separator)
        }
        for time in ReminderTime.allCases {
            items.append(MessageMenuItem(time.title()) { remind(time.date()) })
        }
        items.append(MessageMenuItem("Custom…", action: custom))
        if due != nil {
            items.append(.separator)
            items.append(MessageMenuItem("Remove Reminder") { remind(nil) })
        }
        return MessageMenuItem("Remind Me About This", children: items)
    }
}

// MARK: - A message's mark

/// Beside a message with a reminder set: an alarm clock, and when, or that it's due. Whether it
/// is comes from what draws it, which is drawn again as one comes due: worked out here, from the
/// time, it would stay as first drawn, nothing it's given having changed.
struct ReminderMark: View {
    let due: Date
    let isDue: Bool
    /// The clock alone, in a line of messages.
    var isCompact = false

    private var words: String { isDue ? "Reminder due" : "Reminder · \(ReminderTime.describe(due))" }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "alarm.fill")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(isDue ? Color.orange : Color.secondary)
            if !isCompact {
                Text(words)
                .font(.caption)
                .foregroundStyle(.secondary)
                // On one line, beside a name in a narrow thread: shortened rather than wrapped.
                .lineLimit(1)
                .truncationMode(.tail)
        }
        }
        // What it's beside (the sender's name, the time) keeps its room first.
        .layoutPriority(-1)
        .help(isDue ? "Reminder was due \(ReminderTime.describe(due))" : "You'll be reminded of this \(ReminderTime.describe(due))")
        .accessibilityElement(children: .combine)
        .accessibilityLabel(words)
    }
}

/// What a message is marked with above it: pinned, a reminder set (and whether it's due), or both.
struct MessageMarks: View {
    let isPinned: Bool
    let reminder: Date?
    let reminderIsDue: Bool
    /// Their symbols alone, in a line of messages.
    let isCompact: Bool

    init(isPinned: Bool, reminder: Date?, reminderIsDue: Bool, isCompact: Bool = false) {
        self.isPinned = isPinned
        self.reminder = reminder
        self.reminderIsDue = reminderIsDue
        self.isCompact = isCompact
    }

    static func shows(isPinned: Bool, reminder: Date?) -> Bool { isPinned || reminder != nil }

    var body: some View {
        HStack(spacing: isCompact ? 4 : 10) {
            if isPinned { PinnedMark(isCompact: isCompact) }
            if let reminder { ReminderMark(due: reminder, isDue: reminderIsDue, isCompact: isCompact) }
        }
    }
}

// MARK: - Custom…

/// When to be reminded of a message, or of reminders again, chosen on a calendar and a clock.
struct ReminderSheet: View {
    private let title: String
    private let action: String
    /// The message, quoted; or, for several, how many.
    private let quote: ReminderQuote?
    private let count: Int
    private let set: (Date) -> Void
    @State private var due: Date
    @Environment(\.dismiss) private var dismiss

    /// From a message's menu: a reminder for it, or another time for the one it has (again,
    /// if it's come due, as from its card in the room).
    init(account: AccountSession, subject: ReminderSubject) {
        let again = subject.due.map { $0 <= .now } ?? false
        title = again ? "Remind Me Again" : subject.due == nil ? "Remind Me About This Message" : "Change Reminder"
        action = subject.due == nil || again ? "Set Reminder" : "Change Reminder"
        quote = ReminderQuote(senderName: subject.senderName, roomName: subject.roomName, text: subject.text)
        count = 1
        set = { account.remind(about: subject, at: $0) }
        _due = State(initialValue: Self.start(subject.due))
    }

    /// From the reminders list: another time for those chosen, as their menu's times are. One
    /// done with meanwhile (from its alert) stays done with.
    init(account: AccountSession, reminders: [Reminder]) {
        let ids = reminders.map(\.id)
        let again = reminders.contains { $0.isDue() }
        title = again ? "Remind Me Again" : reminders.count == 1 ? "Change Reminder" : "Change Reminders"
        action = again ? (reminders.count == 1 ? "Set Reminder" : "Set Reminders")
                       : (reminders.count == 1 ? "Change Reminder" : "Change Reminders")
        quote = reminders.count == 1 ? reminders.first.map {
            ReminderQuote(senderName: $0.senderName, roomName: $0.roomName, text: $0.text)
        } : nil
        count = reminders.count
        set = { due in for id in ids { account.moveReminder(id, to: due) } }
        _due = State(initialValue: Self.start(reminders.count == 1 ? reminders.first?.due : nil))
    }

    /// The time a reminder is for, while it's to come; otherwise tomorrow morning.
    private static func start(_ due: Date?) -> Date {
        due.flatMap { $0 > .now ? $0 : nil } ?? ReminderTime.tomorrow.date()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                if quote == nil {
                    Text("For \(count) messages")
                        .foregroundStyle(.secondary)
                }
            }
            if let quote { quote }
            DatePicker("Day", selection: $due, in: Date()..., displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .compatCalendarSize()
                .frame(maxWidth: .infinity)
            HStack {
                Text("Time")
                DatePicker("Time", selection: $due, displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    .fixedSize()
                Spacer()
                Text(ReminderTime.describe(due))
                    .foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(action) {
                    set(due)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(due <= .now)
            }
        }
        .padding(20)
        .frame(width: 320)
    }
}

/// The message a reminder is for, quoted: who wrote it and where, and its start.
private struct ReminderQuote: View {
    let senderName: String
    let roomName: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(senderName).fontWeight(.semibold)
                if !roomName.isEmpty, roomName != senderName {
                    Text("in \(roomName)").foregroundStyle(.secondary)
                }
            }
            .lineLimit(1)
            if !text.isEmpty {
                Text(text)
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

// MARK: - In the room, as it comes due

/// At the end of a room's conversation, under its newest message: each of its reminders come
/// due, as a card only you see, as Slack's notes "only visible to you" are. Nothing of it is
/// sent: reminders are this Mac's alone. It stays there, below whatever comes after, until it's
/// dealt with: Go to Message (which is it done with, as its alert is), Done, or Later. One done
/// here leaves a line to take it back, until the room is left.
struct DueReminderCards: View {
    let account: AccountSession
    let roomID: String
    /// Those done with here, for Undo: gone as the room is left, with this view.
    @State private var doneHere: [Reminder] = []

    /// A card, or the line left by one done with.
    struct Item: Equatable {
        let reminder: Reminder
        let isDone: Bool
    }

    /// What shows: the room's reminders come due, and those done with here and not set again
    /// since (from a message's menu, say), in the order they came due.
    static func items(due: [Reminder], doneHere: [Reminder], all: [Reminder]) -> [Item] {
        let done = doneHere.filter { gone in !all.contains { $0.eventID == gone.eventID } }
        return (due.map { Item(reminder: $0, isDone: false) } + done.map { Item(reminder: $0, isDone: true) })
            .sorted { $0.reminder.due < $1.reminder.due }
    }

    var body: some View { WithPerceptionTracking {
        let shown = Self.items(due: account.dueReminders(inRoom: roomID), doneHere: doneHere, all: account.reminders)
        if !shown.isEmpty {
            VStack(spacing: 8) {
                ForEach(shown, id: \.reminder.id) { item in
                    if item.isDone {
                        DoneReminderLine {
                            withAnimation(.easeOut(duration: 0.2)) {
                                account.restoreReminder(item.reminder)
                                doneHere.removeAll { $0.id == item.reminder.id }
                            }
                        }
                    } else {
                        DueReminderCard(reminder: item.reminder, account: account) {
                            withAnimation(.easeOut(duration: 0.2)) {
                                doneHere.append(item.reminder)
                                account.removeReminder(item.reminder.id)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
    } }
}

/// A reminder come due, in its room: the message quoted, and what to do about it.
private struct DueReminderCard: View {
    let reminder: Reminder
    let account: AccountSession
    let done: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 5) {
                Image(systemName: "alarm.fill")
                    .foregroundStyle(.orange)
                Text("Reminder").fontWeight(.semibold)
                Text(ReminderTime.describe(reminder.due))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Text("Only visible to you")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            // The message, quoted as a reply quotes one: a bar beside who wrote it and its start.
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.orange.opacity(0.6))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 4) {
                        Text(reminder.senderName).fontWeight(.semibold)
                        if reminder.threadRootID != nil {
                            Text("in a thread").foregroundStyle(.secondary)
                        }
                    }
                    .lineLimit(1)
                    if !reminder.text.isEmpty {
                        Text(reminder.text)
                            .lineLimit(2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Go to Message") { account.openReminder(reminder) }
                Button("Done", action: done)
                Menu("Later") {
                    ForEach(ReminderTime.allCases, id: \.self) { time in
                        Button(time.title()) { account.moveReminder(reminder.id, to: time.date()) }
                    }
                    Divider()
                    Button("Custom…") {
                        guard account.sheet == nil else { return }
                        account.sheet = .reminder(reminder.subject)
                    }
                }
                .fixedSize()
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: 480, alignment: .leading)
        .background(Color.orange.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.35))
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Reminder, only visible to you")
    }
}

/// Where a reminder's card was, once it's done with there: so a click on Done can be taken back.
private struct DoneReminderLine: View {
    let undo: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            Group {
                Image(systemName: "checkmark.circle.fill")
                Text("Reminder done")
            }
            .foregroundStyle(.secondary)
            Button("Undo", action: undo)
                .buttonStyle(.link)
        }
        .font(.callout)
        .frame(maxWidth: .infinity)
    }
}

extension Reminder {
    /// The message it's for, as a reminder for it is set: for Custom…, to set it again.
    var subject: ReminderSubject {
        ReminderSubject(roomID: roomID, eventID: eventID, threadRootID: threadRootID, senderName: senderName,
                        roomName: roomName, text: text, due: due)
    }
}

// MARK: - The title bar's button

/// In the sidebar's title bar, beside New Message, while the account has reminders: the way to
/// them (as Go ▸ Reminders… is), with a dot while one is due.
struct RemindersButton: View {
    let account: AccountSession

    /// Room it takes in the title bar, for the account avatars beside it to leave.
    static let width: CGFloat = 36

    var body: some View { WithPerceptionTracking {
        // Drawn again as one comes due.
        let _ = account.remindersCameDue
        let due = account.reminders.filter { $0.isDue() }.count
        Button {
            account.sheet = .reminders
        } label: {
            // The dot on the icon, the label left a plain one: the title bar draws its icon as
            // its other buttons', which it wouldn't for a label inside something else.
            Label {
                Text("Reminders")
            } icon: {
                Image(systemName: "alarm")
                    .overlay(alignment: .topTrailing) {
                        if due > 0 {
                            Circle()
                                .fill(.orange)
                                .frame(width: 7, height: 7)
                                .offset(x: 3, y: -2)
                        }
                    }
            }
        }
        .help(due > 0 ? "Reminders: \(due) due (⇧⌘L)" : "Reminders (⇧⌘L)")
        .accessibilityLabel(due > 0 ? "Reminders, \(due) due" : "Reminders")
        .disabled(account.sheet != nil)
    } }
}

// MARK: - Go ▸ Reminders…

/// The account's reminders: those due, and those to come, soonest first, as a Mac list. A click
/// selects one; a double-click, or Go to Message (Return), goes to its message; Delete removes
/// those selected; and their menu does any of that, or puts them off.
struct RemindersSheet: View {
    let account: AccountSession
    @State private var selection: Set<UUID> = []
    /// Reminders their menu's Custom… asks another time for, on a sheet over the list: the
    /// account's own sheet is the list.
    @State private var asking: AskedTime?
    @Environment(\.dismiss) private var dismiss

    private struct AskedTime: Identifiable {
        let id = UUID()
        let reminders: [Reminder]
    }

    var body: some View { WithPerceptionTracking {
        // Drawn again as one comes due.
        let _ = account.remindersCameDue
        let now = Date()
        let due = account.reminders.filter { $0.isDue(at: now) }
        let coming = account.reminders.filter { !$0.isDue(at: now) }
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Reminders")
                    .font(.headline)
                Text("Kept on this Mac only")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 10)
            Divider()
            Group {
                if account.reminders.isEmpty {
                    EmptyState("No Reminders", systemImage: "alarm",
                               description: Text("Choose Remind Me About This in a message’s menu to be reminded of it later."))
                } else {
                    List(selection: $selection) {
                        if !due.isEmpty {
                            Section("Due") {
                                ForEach(due) { row($0, isDue: true) }
                            }
                        }
                        if !coming.isEmpty {
                            Section("Upcoming") {
                                ForEach(coming) { row($0, isDue: false) }
                            }
                        }
                    }
                    .listStyle(.inset)
                    .compatContextMenu(forSelectionType: UUID.self, menu: { ids in WithPerceptionTracking {
                        menu(for: ids, now: now)
                    } }, primaryAction: { ids in
                        open(ids)
                    })
                    .onDeleteCommand { remove(selection) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text(account.reminders.isEmpty ? "" : "Double-click a reminder to go to its message.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                if account.reminders.isEmpty {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                } else {
                    // Escape closes the list, as Cancel does a sheet; Return goes to the reminder
                    // selected, as the one button that's blue says, and does nothing until one is.
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                    Button("Go to Message") { open(selection) }
                        .keyboardShortcut(.defaultAction)
                        .disabled(selection.count != 1)
                }
            }
            .padding(14)
        }
        .frame(width: 460, height: 440)
        .sheet(item: $asking) { ReminderSheet(account: account, reminders: $0.reminders) }
        // Escape, with no reminders.
        .onExitCommand { dismiss() }
        // One done with, or gone, is no longer selected.
        .onChanged(of: account.reminders.map(\.id)) { _, ids in selection.formIntersection(ids) }
    } }

    private func row(_ reminder: Reminder, isDue: Bool) -> some View {
        ReminderRow(reminder: reminder, isDue: isDue, account: account)
            .compatListRow(reminder.id, selection: selection)
            .tag(reminder.id)
    }

    @ViewBuilder private func menu(for ids: Set<UUID>, now: Date) -> some View {
        let chosen = account.reminders.filter { ids.contains($0.id) }
        if chosen.count == 1, let reminder = chosen.first {
            Button("Go to Message") { account.openReminder(reminder) }
            Menu(reminder.isDue(at: now) ? "Remind Me Again" : "Change Reminder") {
                ForEach(ReminderTime.allCases, id: \.self) { time in
                    Button(time.title()) { account.moveReminder(reminder.id, to: time.date()) }
                }
                Button("Custom…") { asking = AskedTime(reminders: [reminder]) }
            }
            Divider()
            Button(reminder.isDue(at: now) ? "Done" : "Remove Reminder") { account.removeReminder(reminder.id) }
        } else if !chosen.isEmpty {
            Menu("Remind Me Again") {
                ForEach(ReminderTime.allCases, id: \.self) { time in
                    Button(time.title()) { for reminder in chosen { account.moveReminder(reminder.id, to: time.date()) } }
                }
                Button("Custom…") { asking = AskedTime(reminders: chosen) }
            }
            Divider()
            Button("Remove \(chosen.count) Reminders") { remove(ids) }
        }
    }

    /// Goes to the reminder's message: one, if several are chosen, the first of them.
    private func open(_ ids: Set<UUID>) {
        guard let reminder = account.reminders.first(where: { ids.contains($0.id) }) else { return }
        account.openReminder(reminder)
    }

    private func remove(_ ids: Set<UUID>) {
        for id in ids { account.removeReminder(id) }
    }
}

private struct ReminderRow: View {
    let reminder: Reminder
    let isDue: Bool
    let account: AccountSession
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: isDue ? "alarm.fill" : "alarm")
                .foregroundStyle(isDue ? Color.orange : Color.secondary)
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .level, spacing: 4) {
                    Text(reminder.senderName).fontWeight(.semibold).level()
                    if !reminder.roomName.isEmpty, reminder.roomName != reminder.senderName {
                        Text("in \(reminder.roomName)").foregroundStyle(.secondary).level()
                    }
                    Spacer(minLength: 8)
                    Text(ReminderTime.describe(reminder.due))
                        .font(.caption)
                        .foregroundStyle(isDue ? Color.orange : Color.secondary)
                        .level(.caption1)
                }
                .lineLimit(1)
                if !reminder.text.isEmpty {
                    Text(reminder.text)
                        .lineLimit(2)
                        .foregroundStyle(.secondary)
                }
            }
            // Its own button while pointed at: done with it, or no longer wanted.
            Button {
                account.removeReminder(reminder.id)
            } label: {
                Image(systemName: isDue ? "checkmark.circle" : "xmark.circle")
            }
            .buttonStyle(.borderless)
            .help(isDue ? "Done" : "Remove Reminder")
            .opacity(isHovering ? 1 : 0)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .compatAccessibilityActions([
            VoiceOverAction("Go to Message") { account.openReminder(reminder) },
            VoiceOverAction(isDue ? "Done" : "Remove Reminder") { account.removeReminder(reminder.id) },
        ])
    }
}
