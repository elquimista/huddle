import CryptoKit
import Foundation

/// Pictures hidden in conversations on this Mac: an image, a sticker or a video's still that
/// someone would rather not see, shown as a small tile saying so ("Image Hidden") until it's
/// clicked, or shown again from its menu. As Element Web keeps its own (a setting of the device,
/// not the account), they're kept on this Mac only, by room and message, so a hidden picture
/// stays hidden across launches, in the room's conversation, its threads, its pinned messages
/// and its media list alike, and through edits of its message (the original's event ID stays).
///
/// Messages' link previews hidden on this Mac are kept here too (`previews`), as Element keeps its
/// own (closed with a preview's ×, on that device).
struct HiddenMedia: Codable, Equatable, Sendable {
    /// Each room's hidden messages, by event ID.
    private(set) var rooms: [String: Set<String>] = [:]
    /// Each room's messages whose link preview is hidden, by event ID.
    private(set) var previews: [String: Set<String>] = [:]

    var isEmpty: Bool { rooms.isEmpty && previews.isEmpty }

    init() {}

    private enum CodingKeys: String, CodingKey { case rooms, previews }

    /// Either kept or not: a file from before previews were hidden has only pictures.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rooms = try container.decodeIfPresent([String: Set<String>].self, forKey: .rooms) ?? [:]
        previews = try container.decodeIfPresent([String: Set<String>].self, forKey: .previews) ?? [:]
    }

    func contains(_ eventID: String, inRoom roomID: String) -> Bool {
        rooms[roomID]?.contains(eventID) == true
    }

    /// A room's hidden messages.
    func events(inRoom roomID: String) -> Set<String> {
        rooms[roomID] ?? []
    }

    /// Hides a message's picture, or shows it again; true if that changed anything.
    @discardableResult
    mutating func set(_ isHidden: Bool, _ eventID: String, inRoom roomID: String) -> Bool {
        Self.set(isHidden, eventID, inRoom: roomID, in: &rooms)
    }

    /// A room's messages whose link preview is hidden.
    func previewEvents(inRoom roomID: String) -> Set<String> {
        previews[roomID] ?? []
    }

    /// Hides a message's link preview, or shows it again; true if that changed anything.
    @discardableResult
    mutating func setPreview(_ isHidden: Bool, _ eventID: String, inRoom roomID: String) -> Bool {
        Self.set(isHidden, eventID, inRoom: roomID, in: &previews)
    }

    private static func set(_ isHidden: Bool, _ eventID: String, inRoom roomID: String,
                            in kept: inout [String: Set<String>]) -> Bool {
        var events = kept[roomID] ?? []
        let changed = isHidden ? events.insert(eventID).inserted : events.remove(eventID) != nil
        guard changed else { return false }
        kept[roomID] = events.isEmpty ? nil : events
        return true
    }
}

/// What a message shows that can be hidden, as its menus name it.
enum HiddenMediaKind: Equatable {
    case image, sticker, video

    /// Its message's, if it shows a picture: an image (animated or not), a sticker, or a video
    /// (its still, and the player in its place). Nil for anything else: files, voice messages
    /// and text show no picture of what was sent.
    init?(_ body: MessageRow.Body) {
        switch body {
        case .image(let image): self = image.isSticker ? .sticker : .image
        case .file(let file) where file.video != nil: self = .video
        default: return nil
        }
    }

    /// "Image", for "Hide Image" and "Image Hidden".
    var noun: String {
        switch self {
        case .image: "Image"
        case .sticker: "Sticker"
        case .video: "Video"
        }
    }

    /// "Hide Image", or "Show Image" for one that's hidden.
    func menuTitle(isHidden: Bool) -> String {
        (isHidden ? "Show " : "Hide ") + noun
    }
}

/// An account's hidden pictures, encrypted in its store's folder as its drafts are: which
/// messages they are says something of what was sent in an encrypted room. Signing out deletes
/// the folder, and them with it.
struct HiddenMediaFile {
    private let url: URL
    private let key: SymmetricKey

    init(storeID: String, passphrase: String) {
        self.init(url: StorePaths(storeID: storeID).data.appendingPathComponent("hidden-media"), passphrase: passphrase)
    }

    init(url: URL, passphrase: String) {
        self.url = url
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: Data(passphrase.utf8)),
                                     salt: Data("app.huddle.hidden-media".utf8), info: Data(), outputByteCount: 32)
    }

    /// Nothing hidden if there's no file, or it can't be read.
    func read() -> HiddenMedia {
        guard let sealed = try? Data(contentsOf: url),
              let box = try? AES.GCM.SealedBox(combined: sealed),
              let plain = try? AES.GCM.open(box, using: key),
              let hidden = try? JSONDecoder().decode(HiddenMedia.self, from: plain) else { return HiddenMedia() }
        return hidden
    }

    /// Replaces what's kept. Nothing hidden, no file.
    func write(_ hidden: HiddenMedia) throws {
        let manager = FileManager.default
        guard !hidden.isEmpty else {
            if manager.fileExists(atPath: url.path) { try manager.removeItem(at: url) }
            return
        }
        guard let sealed = try AES.GCM.seal(try JSONEncoder().encode(hidden), using: key).combined else {
            throw CocoaError(.fileWriteUnknown)
        }
        try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try sealed.write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// MARK: - An account's

extension AccountSession {
    /// Hides a message's picture on this Mac, or shows it again: kept, and every view of the
    /// room told. A video playing in place stops as it's hidden.
    func setMediaHidden(_ isHidden: Bool, eventID: String, inRoom roomID: String) {
        guard hiddenMedia.set(isHidden, eventID, inRoom: roomID) else { return }
        try? hiddenMediaFile.write(hiddenMedia)
        if isHidden { VideoPlayback.shared.stop(id: eventID) }
        for timeline in allTimelines where timeline.roomID == roomID { markHiddenMedia(on: timeline) }
        if AppEnvironment.isDev { print("DEV_HIDDEN_MEDIA \(isHidden ? "hid" : "showed") \(eventID)"); fflush(stdout) }
    }

    /// Hides a message's link preview on this Mac, or shows it again: kept, and every view of
    /// the room told.
    func setPreviewHidden(_ isHidden: Bool, eventID: String, inRoom roomID: String) {
        guard hiddenMedia.setPreview(isHidden, eventID, inRoom: roomID) else { return }
        try? hiddenMediaFile.write(hiddenMedia)
        for timeline in allTimelines where timeline.roomID == roomID { markHiddenMedia(on: timeline) }
        if AppEnvironment.isDev { print("DEV_HIDDEN_PREVIEW \(isHidden ? "hid" : "showed") \(eventID)"); fflush(stdout) }
    }

    /// A timeline told which of its messages' pictures and link previews are hidden, and how to
    /// hide or show one.
    func markHiddenMedia(on timeline: RoomTimeline) {
        let roomID = timeline.roomID
        let events = hiddenMedia.events(inRoom: roomID)
        if timeline.hiddenMedia != events { timeline.hiddenMedia = events }
        let previews = hiddenMedia.previewEvents(inRoom: roomID)
        if timeline.hiddenPreviews != previews { timeline.hiddenPreviews = previews }
        timeline.setMediaHidden = { [weak self] isHidden, eventID in
            self?.setMediaHidden(isHidden, eventID: eventID, inRoom: roomID)
        }
        timeline.setPreviewHidden = { [weak self] isHidden, eventID in
            self?.setPreviewHidden(isHidden, eventID: eventID, inRoom: roomID)
        }
    }
}
