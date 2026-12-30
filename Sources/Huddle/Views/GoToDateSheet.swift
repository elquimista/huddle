import Perception
import SwiftUI

/// Go ▸ Go to Date…: a day chosen on a calendar, and the room's history shown from the first
/// thing said on it, or after it (DateJump), as /jumptodate does. With nothing said since, it
/// says so and stays, for another day.
struct GoToDateSheet: View {
    let account: AccountSession
    let roomID: String
    @State private var day = Date()
    @State private var problem: String?
    @State private var isGoing = false
    @Environment(\.dismiss) private var dismiss

    var body: some View { WithPerceptionTracking {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Go to Date")
                    .font(.headline)
                Text(account.allRooms.first { $0.id == roomID }?.name ?? "")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            DatePicker("Day", selection: $day, in: ...Date(), displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .compatCalendarSize()
                .frame(maxWidth: .infinity)
            HStack(alignment: .firstTextBaseline) {
                Text(problem ?? DateJump.describe(day))
                    .foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(Color.red))
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            HStack {
                if isGoing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Go", action: go)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isGoing)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onChanged(of: day) { problem = nil }
    } }

    private func go() {
        let start = Calendar.current.startOfDay(for: day)
        isGoing = true
        problem = nil
        Task {
            defer { isGoing = false }
            do {
                guard let eventID = try await account.firstEvent(inRoom: roomID, from: start) else {
                    problem = DateJump.nothingSaid(since: start)
                    return
                }
                dismiss()
                // Through the room's live timeline, as a pinned message's jump goes: to whichever
                // view of the room is on screen.
                account.timeline(for: roomID)?.requestedJump = eventID
            } catch {
                problem = error.actionMessage
            }
        }
    }
}
