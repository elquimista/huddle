import Perception
import SwiftUI

/// What's been opened in a conversation's messages: spoilers clicked to show, collapsible sections
/// opened or shut, and long messages and code blocks shown in full or cut short again. Kept with the room's
/// timeline (`RoomTimeline.openings`), by message, rather than in each message's view, which is
/// made anew more often than the message is: in the conversation's table as rows scroll far out
/// of view and back, and in either kind of conversation as the room is left and opened again.
///
/// Each message watches only its own, so opening something redraws that message and no others.
final class MessageOpenings {
    @Perceptible final class Row {
        let id: String
        /// Its spoilers shown, by number.
        var spoilers: Set<Int> = []
        /// Its collapsible sections clicked open, or shut (`CollapsibleSection`).
        var sections: Set<Int> = []
        /// Its code blocks, by their place among the message's pieces: shown in full (true) or
        /// cut short (false) with their button; until then, as the preference has it.
        var codeBlocks: [Int: Bool] = [:]
        /// For the first picture of a long burst: all of them shown.
        var showsAllPictures = false
        /// For a very long message, cut short otherwise (`LongText`): all of it shown.
        var showsAllText = false

        init(id: String) { self.id = id }
    }

    /// For messages shown outside a conversation (the pinned messages panel, search), which keep
    /// theirs for as long as Huddle is open.
    static let unattached = MessageOpenings()

    private var rows: [String: Row] = [:]

    func row(_ id: String) -> Row {
        if let row = rows[id] { return row }
        let row = Row(id: id)
        rows[id] = row
        return row
    }
}

/// Tells the conversation that a message is about to be shown in full, or cut short again, so that
/// it keeps the message where it is rather than the newest one at the foot of the view.
final class RowOpening {
    var willChange: @MainActor (_ id: String, _ opens: Bool) -> Void = { _, _ in }
}

extension EnvironmentValues {
    @Entry var rowOpening: RowOpening? = nil
    @Entry var messageOpenings: MessageOpenings = .unattached
    /// The message being drawn's own (`MessageOpenings.Row`), for its code blocks; nil outside a message.
    @Entry var messageOpenRow: MessageOpenings.Row? = nil
}
