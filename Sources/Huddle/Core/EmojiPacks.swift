import Foundation
import MatrixRustSDK

/// A custom emoji to write with: one of a set of them (an image pack, MSC2545, as Cinny,
/// FluffyChat and Nheko make), a person's own or a room's. It's typed by its shortcode
/// (":blobcat:") and sent as its picture (`<img data-mx-emoticon>`), which other apps draw.
struct Emoticon: Hashable, Identifiable {
    /// Without its colons: "blobcat".
    let shortcode: String
    /// Its picture on the server: an mxc:// address.
    let url: String
    /// What it shows, if its set says.
    var body: String?
    /// Its picture's size and kind, where its set says: what it's sent with as a sticker.
    var info: PictureInfo?
    /// The pack it was brought in with (a Telegram sticker pack, a folder of pictures), where a
    /// set holds several: its own section in the pickers.
    var group: String?

    var id: String { shortcode + " " + url }

    /// As it's typed, and as it reads where its picture can't go: ":blobcat:".
    var code: String { ":\(shortcode):" }

    /// What's sent in its place in a message's HTML.
    var html: String {
        let code = MarkdownHTML.escape(code)
        return "<img data-mx-emoticon src=\"\(MarkdownHTML.escape(url))\" alt=\"\(code)\" title=\"\(code)\" height=\"32\">"
    }

    /// Whether a set's name for one can be typed: anything but spaces and colons.
    static func isUsable(_ shortcode: String) -> Bool {
        !shortcode.isEmpty && !shortcode.contains { $0.isWhitespace || $0 == ":" }
    }

    /// Where a set keeps the pack a picture was brought in with: Huddle's own key, which other
    /// apps leave alone.
    static let groupKey = "app.huddle.pack"
}

/// A picture's size and kind, as Matrix events give them (`info`).
struct PictureInfo: Hashable {
    var width: Int?
    var height: Int?
    var mimetype: String?
    var size: Int?

    init(width: Int? = nil, height: Int? = nil, mimetype: String? = nil, size: Int? = nil) {
        self.width = width
        self.height = height
        self.mimetype = mimetype
        self.size = size
    }

    init?(json: Any?) {
        guard let info = json as? [String: Any] else { return nil }
        width = (info["w"] as? NSNumber)?.intValue
        height = (info["h"] as? NSNumber)?.intValue
        mimetype = info["mimetype"] as? String
        size = (info["size"] as? NSNumber)?.intValue
    }

    var json: [String: Any] {
        var info: [String: Any] = [:]
        if let width { info["w"] = width }
        if let height { info["h"] = height }
        if let mimetype { info["mimetype"] = mimetype }
        if let size { info["size"] = size }
        return info
    }
}

/// A set of custom emoji, as a person keeps their own (in their account's data) or a room keeps
/// its (in its state, under a key of its own: a room can have several).
struct EmojiPack: Identifiable, Hashable {
    /// Where it's from: "user", or "<room ID>|<state key>".
    let id: String
    var name: String
    /// Its pictures for writing with, and those for sending as stickers: each set says which
    /// are which, most being both.
    var emoticons: [Emoticon]
    var stickers: [Emoticon] = []

    /// Its id for a room's set.
    static func id(room roomID: String, stateKey: String) -> String { "\(roomID)|\(stateKey)" }

    init(id: String, name: String, emoticons: [Emoticon], stickers: [Emoticon] = []) {
        self.id = id
        self.name = name
        self.emoticons = emoticons
        self.stickers = stickers
    }

    /// A set as its event's content has it, its emoji for writing with and its stickers, in
    /// order of their names; nil if it has none. `name` names it if it doesn't.
    init?(id: String, json: String, name: String) {
        guard let data = json.data(using: .utf8),
              let content = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        self.init(id: id, content: content, name: name)
    }

    init?(id: String, content: [String: Any], name: String) {
        let pack = content["pack"] as? [String: Any]
        let packUsage = pack?["usage"] as? [String]
        var emoticons: [Emoticon] = []
        var stickers: [Emoticon] = []
        for (shortcode, value) in content["images"] as? [String: Any] ?? [:] {
            guard Emoticon.isUsable(shortcode), let image = value as? [String: Any],
                  let url = image["url"] as? String, url.hasPrefix("mxc://") else { continue }
            let found = Emoticon(shortcode: shortcode, url: url, body: image["body"] as? String,
                                 info: PictureInfo(json: image["info"]),
                                 group: (image[Emoticon.groupKey] as? String).flatMap { $0.isEmpty ? nil : $0 })
            // Its own uses, else the set's; with none given, it's for both.
            let usage = (image["usage"] as? [String]) ?? packUsage ?? []
            if usage.isEmpty || usage.contains("emoticon") { emoticons.append(found) }
            if usage.isEmpty || usage.contains("sticker") { stickers.append(found) }
        }
        guard !emoticons.isEmpty || !stickers.isEmpty else { return nil }
        self.id = id
        let given = (pack?["display_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = given?.isEmpty == false ? given! : name
        let byName = { (a: Emoticon, b: Emoticon) in a.shortcode.localizedStandardCompare(b.shortcode) == .orderedAscending }
        self.emoticons = emoticons.sorted(by: byName)
        self.stickers = stickers.sorted(by: byName)
    }

    /// Pictures of the set in sections, as the pickers show them: those brought in with a pack
    /// under its name, the rest under the set's.
    func sections(of pictures: [Emoticon]) -> [Section] {
        var sections: [Section] = []
        let loose = pictures.filter { $0.group == nil }
        if !loose.isEmpty { sections.append(Section(id: id, title: name, pictures: loose)) }
        let groups = Set(pictures.compactMap(\.group)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        for group in groups {
            sections.append(Section(id: id + " " + group, title: group, pictures: pictures.filter { $0.group == group }))
        }
        return sections
    }

    struct Section: Identifiable {
        let id: String
        let title: String
        let pictures: [Emoticon]
    }

    /// The rooms' sets someone has chosen to have everywhere (`im.ponies.emote_rooms`): each
    /// room's ID and the state key of the set, in order.
    static func roomsListed(in json: String?) -> [(roomID: String, stateKey: String)] {
        guard let data = json?.data(using: .utf8),
              let content = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let rooms = content["rooms"] as? [String: Any] else { return [] }
        var listed: [(roomID: String, stateKey: String)] = []
        for roomID in rooms.keys.sorted() {
            for stateKey in (rooms[roomID] as? [String: Any] ?? [:]).keys.sorted() {
                listed.append((roomID, stateKey))
            }
        }
        return listed
    }
}

/// The custom emoji one can write with somewhere: their sets in order (your own, the room's,
/// then the rooms' you've chosen to have everywhere), each emoji found by its shortcode (the
/// first set's, where two have the same) or its picture.
struct Emoticons: Equatable {
    static let none = Emoticons(packs: [])

    let packs: [EmojiPack]
    private let byShortcode: [String: Emoticon]
    private let byURL: [String: Emoticon]

    /// - Parameter extra: emoji to know by name beyond the sets: those of a message being edited,
    ///   so it keeps them though they've gone from the sets since.
    init(packs: [EmojiPack], extra: [Emoticon] = []) {
        self.packs = packs
        var byShortcode: [String: Emoticon] = [:]
        var byURL: [String: Emoticon] = [:]
        for emoticon in packs.flatMap(\.emoticons) + extra {
            if byShortcode[emoticon.shortcode] == nil { byShortcode[emoticon.shortcode] = emoticon }
            if byURL[emoticon.url] == nil { byURL[emoticon.url] = emoticon }
        }
        self.byShortcode = byShortcode
        self.byURL = byURL
    }

    var isEmpty: Bool { byShortcode.isEmpty }

    func emoticon(forShortcode shortcode: String) -> Emoticon? { byShortcode[shortcode] }

    func emoticon(forURL url: String) -> Emoticon? { byURL[url] }

    /// These, knowing too the emoji in a message's HTML.
    func adding(_ extra: [Emoticon]) -> Emoticons {
        extra.isEmpty ? self : Emoticons(packs: packs, extra: extra)
    }

    static func == (a: Emoticons, b: Emoticons) -> Bool { a.packs == b.packs && a.byShortcode == b.byShortcode }

    /// Emoji for what's typed after a ":", best first, each shortcode once: the one it names
    /// exactly, those whose shortcodes start with it, then those with a word in their shortcode
    /// or description that does ("cat" for "blob_cat").
    func search(_ query: String, limit: Int? = nil) -> [Emoticon] {
        let typed = Self.squeezed(query)
        guard !typed.isEmpty else { return [] }
        var found: [(rank: Int, emoticon: Emoticon)] = []
        var seen: Set<String> = []
        for emoticon in packs.flatMap(\.emoticons) where seen.insert(emoticon.shortcode).inserted {
            let code = Self.squeezed(emoticon.shortcode)
            let words = Self.words(emoticon.shortcode) + Self.words(emoticon.body ?? "")
            let rank: Int
            if code == typed { rank = 0 }
            else if code.hasPrefix(typed) { rank = 1 }
            else if words.contains(where: { $0.hasPrefix(typed) }) { rank = 2 }
            else { continue }
            found.append((rank, emoticon))
        }
        // Stably: the sets' own order within each rank.
        let ranked = found.enumerated().sorted { a, b in
            a.element.rank != b.element.rank ? a.element.rank < b.element.rank : a.offset < b.offset
        }.map(\.element.emoticon)
        return limit.map { Array(ranked.prefix($0)) } ?? ranked
    }

    private static func squeezed(_ text: String) -> String {
        String(text.lowercased().filter { $0 != " " && $0 != "_" && $0 != "-" })
    }

    private static func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }

    // MARK: In what's written

    enum Piece: Equatable {
        case text(String)
        case emoticon(Emoticon)
    }

    /// Text cut where it names these emoji: ":blobcat:", its first colon at the start or after
    /// anything but a letter or digit, so a time ("10:30:45") isn't taken for one.
    func pieces(of text: String) -> [Piece] {
        guard !isEmpty, text.contains(":") else { return [.text(text)] }
        var pieces: [Piece] = []
        var run = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == ":", Self.opens(text, at: index),
               let close = text[text.index(after: index)...].firstIndex(of: ":"),
               let emoticon = byShortcode[String(text[text.index(after: index)..<close])] {
                if !run.isEmpty { pieces.append(.text(run)) }
                run = ""
                pieces.append(.emoticon(emoticon))
                index = text.index(after: close)
            } else {
                run.append(text[index])
                index = text.index(after: index)
            }
        }
        if !run.isEmpty { pieces.append(.text(run)) }
        return pieces
    }

    private static func opens(_ text: String, at colon: String.Index) -> Bool {
        guard colon > text.startIndex else { return true }
        let before = text[text.index(before: colon)]
        return !(before.isLetter || before.isNumber)
    }

    /// The custom emoji in a message's HTML, as it was sent: each picture and its name.
    static func used(inHTML html: String?) -> [Emoticon] {
        guard let html, html.contains("data-mx-emoticon") else { return [] }
        var found: [Emoticon] = []
        let imgTagRegex = CompatRegex(#"<img\b[^>]*>"#, options: [.caseInsensitive])
        for tagMatch in imgTagRegex.matches(in: html) {
            let tag = tagMatch.full
            guard tag.contains("data-mx-emoticon"), let url = attribute("src", in: tag), url.hasPrefix("mxc://"),
                  let alt = attribute("alt", in: tag) ?? attribute("title", in: tag) else { continue }
            let shortcode = alt.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
            guard Emoticon.isUsable(shortcode) else { continue }
            let emoticon = Emoticon(shortcode: shortcode, url: url)
            if !found.contains(emoticon) { found.append(emoticon) }
        }
        return found
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let range = tag.range(of: "\(name)=\""),
              let end = tag[range.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(tag[range.upperBound..<end])
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }
}

// MARK: - An account's sets

/// Hears a room's sets of custom emoji change.
final class RoomStateEventsObserver: RoomStateEventsListener, @unchecked Sendable {
    private let handler: ([RoomStateEvent]) -> Void
    init(_ handler: @escaping ([RoomStateEvent]) -> Void) { self.handler = handler }
    func onUpdate(events: [RoomStateEvent]) { handler(events) }
}

extension AccountSession {
    static let userEmotesType = "im.ponies.user_emotes"
    static let emoteRoomsType = "im.ponies.emote_rooms"
    static let roomEmotesType = "im.ponies.room_emotes"

    /// The custom emoji to write with in a room: your own, the room's, and the rooms' you've
    /// chosen to have everywhere.
    func emoticons(inRoom roomID: String) -> Emoticons {
        let room = roomEmojiPacks[roomID] ?? []
        let roomIDs = Set(room.map(\.id))
        let packs = (userEmojiPack.map { [$0] } ?? []) + room + everywhereEmojiPacks.filter { !roomIDs.contains($0.id) }
        // Asked for wherever a reaction or a suggestion is drawn: made once while the sets stay.
        if let made = emoticonsMade[roomID], made.packs == packs { return made }
        let made = Emoticons(packs: packs)
        emoticonsMade[roomID] = made
        return made
    }

    /// Reads your own set, and the rooms' you've chosen to have everywhere, again: as a room
    /// opens, or the emoji picker. Your own comes with sync; the rooms', each asked of the
    /// server, are asked again once the list of them changes, or every few minutes.
    func refreshOwnEmojiPacks() {
        guard ownEmojiPacksTask == nil else { return }
        ownEmojiPacksTask = Task { [weak self] in
            guard let self else { return }
            defer { self.ownEmojiPacksTask = nil }
            let own = (try? await self.client.accountData(eventType: Self.userEmotesType)) ?? nil
            let pack = own.flatMap { EmojiPack(id: "user", json: $0, name: "Your Emoji") }
            if self.userEmojiPack != pack { self.userEmojiPack = pack }

            let listedJSON = (try? await self.client.accountData(eventType: Self.emoteRoomsType)) ?? nil
            let listed = EmojiPack.roomsListed(in: listedJSON)
            let ids = Set(listed.map { EmojiPack.id(room: $0.roomID, stateKey: $0.stateKey) })
            if self.everywhereEmojiPackIDs != ids { self.everywhereEmojiPackIDs = ids }
            let key = listed.map { "\($0.roomID)|\($0.stateKey)" }.joined(separator: "\n")
            if let asked = self.everywhereEmojiPacksAsked, asked.key == key, Date().timeIntervalSince(asked.date) < 300 { return }
            self.everywhereEmojiPacksAsked = (key, Date())
            var packs: [EmojiPack] = []
            for (roomID, stateKey) in listed {
                if let pack = await self.roomEmojiPack(roomID: roomID, stateKey: stateKey) { packs.append(pack) }
            }
            if self.everywhereEmojiPacks != packs { self.everywhereEmojiPacks = packs }
        }
    }

    /// A room's set, asked of the server: the room needn't be open, nor even joined, if it's
    /// public.
    private func roomEmojiPack(roomID: String, stateKey: String) async -> EmojiPack? {
        let path = "rooms/\(Self.pathComponent(roomID))/state/\(Self.roomEmotesType)/\(Self.pathComponent(stateKey))"
        guard let reply = try? await clientAPI("GET", path), reply.0 == 200 else { return nil }
        return EmojiPack(id: EmojiPack.id(room: roomID, stateKey: stateKey), content: reply.1,
                         name: emojiPackName(roomID: roomID, stateKey: stateKey))
    }

    /// A room's set's name where it gives none: its key, if it has one, or the room's name.
    func emojiPackName(roomID: String, stateKey: String) -> String {
        if !stateKey.isEmpty { return stateKey }
        return rooms.first { $0.id == roomID }?.name ?? "Custom Emoji"
    }

    /// Follows an open room's sets, as sync brings them and any change to them.
    func watchEmojiPacks(in room: Room) {
        let roomID = room.id()
        guard emojiPackWatches[roomID] == nil else { return }
        emojiPackWatches[roomID] = room.subscribeToStateEvents(
            eventType: stateEventTypeFromString(s: Self.roomEmotesType),
            listener: RoomStateEventsObserver { [weak self] events in
                let found = events.map { (stateKey: $0.stateKey, json: $0.contentJson) }
                Task { @MainActor in self?.setRoomEmojiPacks(found, in: roomID) }
            })
        refreshOwnEmojiPacks()
    }

    /// Stops following a room's sets, its timeline let go.
    func stopWatchingEmojiPacks(in roomID: String) {
        emojiPackWatches.removeValue(forKey: roomID)?.cancel()
        roomEmojiPacks[roomID] = nil
        emoticonsMade[roomID] = nil
    }

    private func setRoomEmojiPacks(_ events: [(stateKey: String, json: String)], in roomID: String) {
        guard emojiPackWatches[roomID] != nil else { return }
        let packs = events.sorted { $0.stateKey < $1.stateKey }.compactMap {
            EmojiPack(id: EmojiPack.id(room: roomID, stateKey: $0.stateKey), json: $0.json,
                      name: emojiPackName(roomID: roomID, stateKey: $0.stateKey))
        }
        if AppEnvironment.isDev {
            print("DEV_EMOJI_PACKS \(roomID) \(packs.map { "\($0.name):\($0.emoticons.count)+\($0.stickers.count)" }.joined(separator: " "))")
            fflush(stdout)
        }
        if (roomEmojiPacks[roomID] ?? []) != packs { roomEmojiPacks[roomID] = packs.isEmpty ? nil : packs }
    }
}
