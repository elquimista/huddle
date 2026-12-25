import Foundation

/// The messages sent from this Mac a moment ago, each of which comes in from the composer as it's
/// first drawn (`SentArrival`), and only then: not when its row is drawn again, or a conversation is
/// opened with a message in it that never got sent.
struct JustSent {
    /// How long after it was sent a message still comes in: past that it's just there.
    static let moment: TimeInterval = 2
    /// How far back from the newest one they're looked for: as many as are sent at once.
    private static let reach = 24

    /// When each was noted, and whether it's still to come in.
    private var noted: [String: (at: Date, isToCome: Bool)] = [:]

    /// - Parameter takesOver: a picture or file of the queue has just been handed to the SDK, whose
    ///   row for it takes the place of one that has come in already.
    mutating func note(_ rows: [TimelineRow], takesOver: Bool = false, now: Date = Date()) {
        if !noted.isEmpty { noted = noted.filter { now.timeIntervalSince($0.value.at) < 2 * Self.moment } }
        for row in rows.suffix(Self.reach) {
            guard let message = row.message, message.isOwn, message.sendState == .sending || message.sendState == .waiting,
                  noted[row.id] == nil, abs(now.timeIntervalSince(message.date)) < Self.moment else { continue }
            let isTakenOver = takesOver && message.sendState == .sending && message.isAttachment
            noted[row.id] = (now, !isTakenOver)
        }
    }

    /// Whether it's still to come in.
    func contains(_ row: String, now: Date = Date()) -> Bool {
        guard let noted = noted[row], noted.isToCome else { return false }
        return now.timeIntervalSince(noted.at) < Self.moment
    }

    /// It's coming in now.
    mutating func cameIn(_ row: String) { noted[row]?.isToCome = false }
}

private extension MessageRow {
    var isAttachment: Bool {
        switch body {
        case .image, .file, .audio: true
        default: false
        }
    }
}
