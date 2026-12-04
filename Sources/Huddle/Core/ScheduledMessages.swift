import CryptoKit
import Foundation
import MatrixRustSDK

/// A message written now and sent later, at a time chosen (Schedule Message, beside Send), as
/// Slack schedules one.
///
/// Where the server can, it holds it (Matrix's delayed events, MSC4140) and sends it at its
/// time, whether or not Huddle is open then; the SDK encrypts it as it's scheduled, as a message
/// sent then would be. Where it can't (it doesn't offer them, as matrix.org doesn't, or not that
/// far ahead: Synapse sets a longest wait), Huddle holds it and sends it at its time if it's
/// open; one whose time passed while it wasn't waits to be sent or deleted, rather than going
/// out late.
struct ScheduledMessage: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let roomID: String
    /// What the room was called, for the list of them.
    var roomName: String
    /// In a thread: its root.
    var threadRoot: String?
    /// A reply: the message it answers.
    var replyTo: String?
    /// As typed, to edit it again, with the mentions picked as it was.
    var text: String
    var mentions: [Mention]
    /// The event as it's sent (m.room.message, as JSON), made as it was scheduled.
    var content: String
    var due: Date
    /// The server's name for it, while the server holds it; nil while Huddle does.
    var delayID: String?
    /// Why it wasn't sent, if it wasn't: its time passed while Huddle was closed, or sending
    /// failed. It waits, to be sent or deleted.
    var failure: String?

    var isHeldByServer: Bool { delayID != nil }

    /// A mention as picked (ComposedMention), kept.
    struct Mention: Codable, Equatable, Sendable {
        var label: String
        var userID: String?
        var name: String?
        var roomLink: String?

        init(_ mention: ComposedMention) {
            label = mention.label
            userID = mention.userID
            name = mention.name
            roomLink = mention.roomLink
        }

        var composed: ComposedMention {
            ComposedMention(label: label, userID: userID, name: name, roomLink: roomLink)
        }
    }

    /// The draft key of the composer it was written in: "room", or "room|thread root".
    var draftKey: String { threadRoot.map { "\(roomID)|\($0)" } ?? roomID }

    /// The event for a message's pieces (MentionComposer.parts): its text, HTML if it has any,
    /// who it mentions, and, in a thread or as a reply, how it relates.
    static func content(plain: String, html: String?, mentions: Mentions?, threadRoot: String?,
                        replyTo: String?, repliedSender: String?) -> String {
        var content: [String: Any] = ["msgtype": "m.text", "body": plain]
        if let html {
            content["format"] = "org.matrix.custom.html"
            content["formatted_body"] = html
        }
        // Who it means to notify, and no one else (Matrix 1.7's intentional mentions): the person
        // a reply answers too, as a reply sent at once mentions them.
        var userIDs = mentions?.userIds ?? []
        if let repliedSender, !userIDs.contains(repliedSender) { userIDs.append(repliedSender) }
        var mentioned: [String: Any] = ["user_ids": userIDs]
        if mentions?.room == true { mentioned["room"] = true }
        content["m.mentions"] = mentioned
        if let threadRoot {
            content["m.relates_to"] = ["rel_type": "m.thread", "event_id": threadRoot,
                                       "is_falling_back": replyTo == nil,
                                       "m.in_reply_to": ["event_id": replyTo ?? threadRoot]]
        } else if let replyTo {
            content["m.relates_to"] = ["m.in_reply_to": ["event_id": replyTo]]
        }
        let data = (try? JSONSerialization.data(withJSONObject: content, options: [.sortedKeys])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// Whether Huddle, holding it, still sends it at its time: up to a quarter of an hour late
    /// (the Mac waking, say). Later than that, it waits to be sent or deleted.
    static let latestLate: TimeInterval = 15 * 60
}

/// An account's scheduled messages, encrypted in its store's folder as its drafts are: what's
/// to be sent in an encrypted room is as private as what's been sent there.
struct ScheduledMessagesFile {
    private let url: URL
    private let key: SymmetricKey

    init(storeID: String, passphrase: String) {
        self.init(url: StorePaths(storeID: storeID).data.appendingPathComponent("scheduled"), passphrase: passphrase)
    }

    init(url: URL, passphrase: String) {
        self.url = url
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(passphrase.utf8)),
                                     salt: Data("app.huddle.scheduled".utf8), info: Data(), outputByteCount: 32)
    }

    /// Empty if there are none, or the file can't be read.
    func read() -> [ScheduledMessage] {
        guard let sealed = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: key),
              let messages = try? JSONDecoder().decode([ScheduledMessage].self, from: plain) else { return [] }
        return messages
    }

    /// Replaces what's kept. None, no file.
    func write(_ messages: [ScheduledMessage]) throws {
        let manager = FileManager.default
        guard !messages.isEmpty else {
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
            return
        }
        guard let sealed = try AES.GCM.seal(try JSONEncoder().encode(messages), using: key).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sealed.write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// Text for a composer to take in, by its draft key.
struct ComposerInsert: Equatable {
    let id = UUID()
    let key: String
    let text: String
    let mentions: [ComposedMention]
}

// MARK: - An account's

extension AccountSession {
    /// Its scheduled messages in a room (or a thread of it), soonest first.
    func scheduledMessages(forDraftKey key: String) -> [ScheduledMessage] {
        scheduledMessages.filter { $0.draftKey == key }
    }

    /// Schedules what's written in a room's composer (or a thread's), to be sent at `due`.
    func schedule(_ text: String, mentions: [ComposedMention], replyTo: String?, in timeline: RoomTimeline,
                  roomName: String, at due: Date) async {
        let parts = MentionComposer.parts(for: text, mentions: mentions, emoticons: timeline.emoticons(),
                                          markdown: timeline.usesMarkdown())
        let replied = replyTo.flatMap { id in timeline.rows.lazy.compactMap(\.message).first { $0.eventID == id } }
        let content = ScheduledMessage.content(plain: parts.plain, html: parts.html, mentions: parts.mentions,
                                               threadRoot: timeline.threadRoot, replyTo: replyTo,
                                               repliedSender: replied?.sender == userID ? nil : replied?.sender)
        var message = ScheduledMessage(id: UUID(), roomID: timeline.roomID, roomName: roomName,
                                       threadRoot: timeline.threadRoot, replyTo: replyTo, text: text,
                                       mentions: mentions.map(ScheduledMessage.Mention.init), content: content,
                                       due: due, delayID: nil, failure: nil)
        message.delayID = await holdOnServer(message)
        scheduledMessages.append(message)
        rememberScheduled()
    }

    /// The server's delayed event for it, if it takes one: nil where it doesn't offer them, or
    /// not so far ahead, for Huddle to hold it instead.
    private func holdOnServer(_ message: ScheduledMessage) async -> String? {
        guard !DevHooks.schedulesHere, let room = room(id: message.roomID) else { return nil }
        let wait = max(1000, message.due.timeIntervalSinceNow * 1000)
        do {
            let id = try await room.sendDelayedEvent(eventType: "m.room.message", content: message.content,
                                                     delayMs: UInt64(wait))
            if AppEnvironment.isDev { print("DEV_SCHEDULED server \(message.id) delay=\(id)"); fflush(stdout) }
            return id
        } catch {
            if AppEnvironment.isDev { print("DEV_SCHEDULED held here \(message.id): \(error)"); fflush(stdout) }
            return nil
        }
    }

    /// Another time for it: held anew, the server's taken back.
    func reschedule(_ id: UUID, to due: Date) async {
        guard let index = scheduledMessages.firstIndex(where: { $0.id == id }) else { return }
        var message = scheduledMessages[index]
        await letGo(message)
        message.due = due
        message.failure = nil
        message.delayID = await holdOnServer(message)
        if let index = scheduledMessages.firstIndex(where: { $0.id == id }) { scheduledMessages[index] = message }
        rememberScheduled()
    }

    /// Sends it now.
    func sendScheduledNow(_ id: UUID) async {
        guard let message = scheduledMessages.first(where: { $0.id == id }) else { return }
        if let delayID = message.delayID {
            do {
                try await client.updateDelayedEvent(delayId: delayID, action: .send)
                removeScheduled(id)
            } catch {
                // Gone from the server already (sent at its time, say): sent as it was written.
                await sendHeld(message)
            }
        } else {
            await sendHeld(message)
        }
    }

    /// Takes it back, unsent: deleted, or to edit in the composer.
    func cancelScheduled(_ id: UUID) async {
        guard let message = scheduledMessages.first(where: { $0.id == id }) else { return }
        await letGo(message)
        removeScheduled(id)
    }

    /// Takes it back into the composer it was written in, unsent, to change: its room opened (and
    /// its thread), its text after anything being written there.
    func editScheduled(_ id: UUID) async {
        guard let message = scheduledMessages.first(where: { $0.id == id }) else { return }
        await cancelScheduled(id)
        // The list it was chosen in closed, the composer in sight.
        if sheet == .scheduled { sheet = nil }
        showInList(message.roomID)
        selectedRoomID = message.roomID
        if let root = message.threadRoot { sidePanels[message.roomID] = .thread(root) }
        composerInsert = ComposerInsert(key: message.draftKey, text: message.text,
                                        mentions: message.mentions.map(\.composed))
    }

    /// The server told it won't be sent; nothing to do for one Huddle holds.
    private func letGo(_ message: ScheduledMessage) async {
        guard let delayID = message.delayID else { return }
        try? await client.updateDelayedEvent(delayId: delayID, action: .cancel)
    }

    /// Sends one Huddle holds, as it's written; on failure it stays, saying why.
    private func sendHeld(_ message: ScheduledMessage) async {
        guard let room = room(id: message.roomID) else {
            markScheduled(message.id, failure: "Not sent: the room isn’t available.")
            return
        }
        do {
            _ = try await room.sendRaw(eventType: "m.room.message", content: message.content)
            if AppEnvironment.isDev { print("DEV_SCHEDULED sent \(message.id)"); fflush(stdout) }
            removeScheduled(message.id)
        } catch {
            markScheduled(message.id, failure: "Not sent: \(error.actionMessage)")
        }
    }

    private func markScheduled(_ id: UUID, failure: String) {
        guard let index = scheduledMessages.firstIndex(where: { $0.id == id }) else { return }
        scheduledMessages[index].failure = failure
        rememberScheduled()
    }

    private func removeScheduled(_ id: UUID) {
        scheduledMessages.removeAll { $0.id == id }
        rememberScheduled()
    }

    /// Saved, and the next one's time watched for.
    private func rememberScheduled() {
        scheduledMessages.sort { $0.due < $1.due }
        try? scheduledFile.write(scheduledMessages)
        watchScheduled()
    }

    /// At launch: those whose time came while Huddle was closed dealt with, and the next watched.
    func startScheduled() {
        watchScheduled()
    }

    /// Wakes at the next one's time: one the server held has been sent by it, and goes; one
    /// Huddle holds is sent, unless its time is long past (Huddle was closed, the Mac asleep),
    /// when it waits to be sent or deleted.
    private func watchScheduled() {
        scheduledWatch?.cancel()
        let now = Date()
        // Those whose time has come.
        for message in scheduledMessages where message.failure == nil && message.due <= now {
            if message.isHeldByServer {
                scheduledMessages.removeAll { $0.id == message.id }
            } else if now.timeIntervalSince(message.due) > ScheduledMessage.latestLate {
                if let index = scheduledMessages.firstIndex(where: { $0.id == message.id }) {
                    scheduledMessages[index].failure = "Not sent at \(ReminderTime.describe(message.due)): Huddle wasn’t open."
                }
            } else {
                Task { await sendHeld(message) }
            }
        }
        try? scheduledFile.write(scheduledMessages)
        guard let next = scheduledMessages.first(where: { $0.failure == nil && $0.due > now }) else { return }
        scheduledWatch = Task { [weak self] in
            // A moment after, for the server to have sent its own.
            try? await Task.sleep(for: .seconds(next.due.timeIntervalSinceNow + (next.isHeldByServer ? 2 : 0)))
            guard !Task.isCancelled else { return }
            self?.watchScheduled()
        }
    }
}
