import Observation
import SwiftUI

/// What's been opened in a conversation's messages: spoilers clicked to show, collapsible sections
/// opened or shut, and long code blocks shown in full or cut short again. Kept with the room's
/// timeline (`RoomTimeline.openings`), by message, rather than in each message's view, which is
/// made anew more often than the message is: in the conversation's table as rows scroll far out
/// of view and back, and in either kind of conversation as the room is left and opened again.
///
/// Each message watches only its own, so opening something redraws that message and no others.
final class MessageOpenings {
    @Observable final class Row {
        /// Its spoilers shown, by number.
        var spoilers: Set<Int> = []
        /// Its collapsible sections clicked open, or shut (`CollapsibleSection`).
        var sections: Set<Int> = []
        /// Its code blocks, by their place among the message's pieces: shown in full (true) or
        /// cut short (false) with their button; until then, as the preference has it.
        var codeBlocks: [Int: Bool] = [:]
        /// In the Flow layout, for the line it starts: every picture of a long strip shown, and
        /// everything that happened in the room.
        var showsAllPictures = false
        var showsAllNotices = false
    }

    /// For messages shown outside a conversation (the pinned messages panel, search), which keep
    /// theirs for as long as Huddle is open.
    static let unattached = MessageOpenings()

    private var rows: [String: Row] = [:]

    func row(_ id: String) -> Row {
        if let row = rows[id] { return row }
        let row = Row()
        rows[id] = row
        return row
    }
}

extension EnvironmentValues {
    @Entry var messageOpenings: MessageOpenings = .unattached
    /// The message being drawn's own (`MessageOpenings.Row`), for its code blocks; nil outside a message.
    @Entry var messageOpenRow: MessageOpenings.Row? = nil
}
