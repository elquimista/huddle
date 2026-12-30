import Perception
import SwiftUI

// MARK: - When

/// The times a message can be scheduled for with one choice, as Slack offers them, then Custom…
/// for any other (ScheduleSheet).
enum ScheduleTime {
    static let choices: [ReminderTime] = [.oneHour, .tomorrow, .nextWeek]

    /// When a choice is for; in Dev, the first a few seconds away if HUDDLE_DEV_SCHEDULE_SOON says.
    static func date(of time: ReminderTime) -> Date {
        if time == choices[0], let soon = DevHooks.scheduleSoon { return Date().addingTimeInterval(soon) }
        return time.date()
    }
}

/// When to send what's written, chosen on a calendar and a clock: Schedule Message ▸ Custom…,
/// or Change Time… for one scheduled already.
struct ScheduleSheet: View {
    private let title: String
    private let action: String
    private let text: String
    private let roomName: String
    private let schedule: (Date) -> Void
    @State private var due: Date
    @Environment(\.dismiss) private var dismiss

    /// - Parameters:
    ///   - due: the time it's for already, to change it; else tomorrow morning.
    init(text: String, roomName: String, due: Date? = nil, schedule: @escaping (Date) -> Void) {
        title = due == nil ? "Schedule Message" : "Change Scheduled Time"
        action = due == nil ? "Schedule" : "Change Time"
        self.text = text
        self.roomName = roomName
        self.schedule = schedule
        _due = State(initialValue: due.flatMap { $0 > .now ? $0 : nil } ?? ReminderTime.tomorrow.date())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text("To \(roomName)")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(text)
                .lineLimit(3)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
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
                    schedule(due)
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

// MARK: - Above the composer

/// Above a room's composer while it has messages scheduled: when the next goes, how many more,
/// and the list of them. One that wasn't sent says so, in orange.
struct ScheduledComposerBar: View {
    let messages: [ScheduledMessage]
    let show: () -> Void

    var body: some View {
        let failed = messages.filter { $0.failure != nil }
        let next = messages.first { $0.failure == nil }
        HStack(spacing: 8) {
            Capsule()
                .fill(failed.isEmpty ? Color.accentColor : Color.orange)
                .frame(width: 3)
            Image(systemName: failed.isEmpty ? "clock" : "exclamationmark.circle")
                .font(.caption.weight(.semibold))
                .foregroundStyle(failed.isEmpty ? Color.accentColor : Color.orange)
            Group {
                if !failed.isEmpty {
                    Text(failed.count == 1 ? "A scheduled message wasn’t sent" : "\(failed.count) scheduled messages weren’t sent")
                } else if let next {
                    let more = messages.count - 1
                    Text("Scheduled for \(ReminderTime.describe(next.due))")
                        + Text(more > 0 ? " and \(more) more" : "").foregroundColor(.secondary)
                }
            }
            .font(.caption)
            .lineLimit(1)
            Spacer(minLength: 8)
            Button("Show", action: show)
                .buttonStyle(.link)
                .font(.caption)
                .help("Scheduled messages")
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Show Scheduled Messages", show)
    }
}

// MARK: - The list

/// The account's scheduled messages, soonest first: where each goes, what it says, when, and
/// who sends it (the server, or Huddle if it's open then). Each can be sent now, put back in its
/// composer to edit, given another time, or deleted.
struct ScheduledMessagesSheet: View {
    let account: AccountSession
    @State private var selection: Set<UUID> = []
    /// One Change Time… asks another time for, on a sheet over the list.
    @State private var changing: ScheduledMessage?
    @Environment(\.dismiss) private var dismiss

    var body: some View { WithPerceptionTracking {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Scheduled Messages")
                    .font(.headline)
                Text("Sent at their time by your server where it can, otherwise by Huddle while it’s open")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 20)
            .padding(.bottom, 10)
            Divider()
            Group {
                if account.scheduledMessages.isEmpty {
                    EmptyState("No Scheduled Messages", systemImage: "clock",
                               description: Text("Right-click Send, or choose Room ▸ Schedule Message…, to send what you’ve written later."))
                } else {
                    List(selection: $selection) {
                        ForEach(account.scheduledMessages) { message in
                            ScheduledMessageRow(message: message, account: account) { changing = message }
                                .compatListRow(message.id, selection: selection)
                                .tag(message.id)
                        }
                    }
                    .listStyle(.inset)
                    .compatContextMenu(forSelectionType: UUID.self) { ids in
                        menu(for: ids)
                    }
                    .onDeleteCommand { delete(selection) }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 480, height: 440)
        .sheet(item: $changing) { message in
            ScheduleSheet(text: message.text, roomName: message.roomName, due: message.due) { due in
                Task { await account.reschedule(message.id, to: due) }
            }
        }
    } }

    @ViewBuilder private func menu(for ids: Set<UUID>) -> some View {
        let chosen = account.scheduledMessages.filter { ids.contains($0.id) }
        if chosen.count == 1, let message = chosen.first {
            Button("Send Now") { Task { await account.sendScheduledNow(message.id) } }
            Button("Edit in Composer") {
                Task { await account.editScheduled(message.id) }
                dismiss()
            }
            Button("Change Time…") { changing = message }
            Divider()
        }
        if !chosen.isEmpty {
            Button(chosen.count == 1 ? "Delete" : "Delete \(chosen.count) Messages", role: .destructive) { delete(ids) }
        }
    }

    private func delete(_ ids: Set<UUID>) {
        for id in ids { Task { await account.cancelScheduled(id) } }
        selection.subtract(ids)
    }
}

private struct ScheduledMessageRow: View {
    let message: ScheduledMessage
    let account: AccountSession
    let changeTime: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: message.failure != nil ? "exclamationmark.circle" : "clock")
                .foregroundStyle(message.failure != nil ? Color.orange : Color.secondary)
                .frame(width: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .level, spacing: 4) {
                    Text(message.roomName).fontWeight(.semibold).level()
                    if message.threadRoot != nil {
                        Text("in a thread").foregroundStyle(.secondary).level()
                    }
                    Spacer(minLength: 8)
                    Text(ReminderTime.describe(message.due))
                        .font(.caption)
                        .foregroundStyle(message.failure != nil ? Color.orange : Color.secondary)
                        .level(.caption1)
                }
                .lineLimit(1)
                Text(message.text)
                    .lineLimit(2)
                    .foregroundStyle(.secondary)
                Group {
                    if let failure = message.failure {
                        Text(failure).foregroundStyle(.orange)
                    } else {
                        Label(message.isHeldByServer ? "Your server sends it" : "Huddle sends it if it’s open then",
                              systemImage: message.isHeldByServer ? "server.rack" : "laptopcomputer")
                            .foregroundStyle(.tertiary)
                    }
                }
                .font(.caption)
            }
            // While pointed at: send it now, or delete it.
            HStack(spacing: 2) {
                Button {
                    Task { await account.sendScheduledNow(message.id) }
                } label: {
                    Image(systemName: "paperplane")
                }
                .help("Send Now")
                Button {
                    Task { await account.cancelScheduled(message.id) }
                } label: {
                    Image(systemName: "trash")
                }
                .help("Delete")
            }
            .buttonStyle(.borderless)
            .opacity(isHovering ? 1 : 0)
            .accessibilityHidden(true)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .accessibilityElement(children: .combine)
        .compatAccessibilityActions([
            VoiceOverAction("Send Now") { Task { await account.sendScheduledNow(message.id) } },
            VoiceOverAction("Edit in Composer") { Task { await account.editScheduled(message.id) } },
            VoiceOverAction("Change Time…", perform: changeTime),
            VoiceOverAction("Delete") { Task { await account.cancelScheduled(message.id) } },
        ])
    }
}
