import AppKit
import Foundation
import ImageIO
import MatrixRustSDK
import UniformTypeIdentifiers

/// A set of custom emoji and stickers to change: your own, or one of a room's.
enum EmojiSetPlace: Hashable, Identifiable {
    case own
    case room(roomID: String, stateKey: String)

    var id: String {
        switch self {
        case .own: "user"
        case .room(let roomID, let stateKey): EmojiPack.id(room: roomID, stateKey: stateKey)
        }
    }
}

/// A set as it's kept, for changing: every picture in it, stickers too, and everything else its
/// event says, kept as it was where Huddle doesn't change it, so another app's own keys survive.
struct EmojiSetContent {
    private(set) var raw: [String: Any]

    init(raw: [String: Any] = [:]) { self.raw = raw }

    init(json: String?) {
        let data = json?.data(using: .utf8) ?? Data()
        self.init(raw: (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }

    var json: String {
        let data = (try? JSONSerialization.data(withJSONObject: raw, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// What one of its pictures is for.
    enum Usage: String, CaseIterable, Identifiable {
        case both, emoji, sticker

        var id: String { rawValue }

        var title: String {
            switch self {
            case .both: "Emoji and Sticker"
            case .emoji: "Emoji Only"
            case .sticker: "Sticker Only"
            }
        }

        fileprivate var json: [String] {
            switch self {
            case .both: ["emoticon", "sticker"]
            case .emoji: ["emoticon"]
            case .sticker: ["sticker"]
            }
        }

        fileprivate init(_ usage: [String]?) {
            let usage = usage ?? []
            switch (usage.contains("emoticon"), usage.contains("sticker")) {
            case (true, false): self = .emoji
            case (false, true): self = .sticker
            default: self = .both
            }
        }
    }

    struct Picture: Identifiable, Hashable {
        var shortcode: String
        var url: String
        var body: String?
        var usage: Usage = .both
        var info: PictureInfo?
        var group: String?

        var id: String { shortcode }
        var code: String { ":\(shortcode):" }
    }

    /// The set's own name, if it has one.
    var name: String? {
        get { (raw["pack"] as? [String: Any])?["display_name"] as? String }
        set {
            var pack = raw["pack"] as? [String: Any] ?? [:]
            let name = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            pack["display_name"] = name.isEmpty ? nil : name
            raw["pack"] = pack.isEmpty ? nil : pack
        }
    }

    private var images: [String: Any] {
        get { raw["images"] as? [String: Any] ?? [:] }
        set { raw["images"] = newValue }
    }

    /// Its pictures, in order of their names.
    var pictures: [Picture] {
        let packUsage = (raw["pack"] as? [String: Any])?["usage"] as? [String]
        return images.compactMap { shortcode, value -> Picture? in
            guard let image = value as? [String: Any], let url = image["url"] as? String else { return nil }
            return Picture(shortcode: shortcode, url: url, body: image["body"] as? String,
                           usage: Usage((image["usage"] as? [String]) ?? packUsage),
                           info: PictureInfo(json: image["info"]), group: image[Emoticon.groupKey] as? String)
        }
        .sorted { $0.shortcode.localizedStandardCompare($1.shortcode) == .orderedAscending }
    }

    func contains(_ shortcode: String) -> Bool { images[shortcode] != nil }

    /// Adds a picture, under a name of its own: `picture`'s, or with a number after it where the
    /// set has one by that name already. Returns the name it's under.
    @discardableResult
    mutating func add(_ picture: Picture) -> String {
        let shortcode = freeShortcode(for: picture.shortcode)
        var image: [String: Any] = ["url": picture.url, "usage": picture.usage.json]
        if let body = picture.body, !body.isEmpty { image["body"] = body }
        if let info = picture.info?.json, !info.isEmpty { image["info"] = info }
        if let group = picture.group, !group.isEmpty { image[Emoticon.groupKey] = group }
        images[shortcode] = image
        return shortcode
    }

    mutating func remove(_ shortcodes: Set<String>) {
        var images = images
        for shortcode in shortcodes { images[shortcode] = nil }
        self.images = images
    }

    /// Gives a picture another name; false if the name can't be typed or another has it.
    mutating func rename(_ shortcode: String, to new: String) -> Bool {
        guard new != shortcode else { return true }
        guard Emoticon.isUsable(new), images[new] == nil, let image = images[shortcode] else { return false }
        var images = images
        images[shortcode] = nil
        images[new] = image
        self.images = images
        return true
    }

    mutating func setUsage(_ usage: Usage, for shortcodes: Set<String>) {
        var images = images
        for shortcode in shortcodes {
            guard var image = images[shortcode] as? [String: Any] else { continue }
            image["usage"] = usage.json
            images[shortcode] = image
        }
        self.images = images
    }

    /// `wanted`, or with a number after it if the set has one by that name already.
    func freeShortcode(for wanted: String) -> String {
        let base = Self.shortcode(from: wanted)
        guard images[base] != nil else { return base }
        var number = 2
        while images["\(base)_\(number)"] != nil { number += 1 }
        return "\(base)_\(number)"
    }

    /// A name to type for a picture, from its file's name or a pack's title: in lowercase, words
    /// joined by "_", nothing but letters, digits, "_", "-" and "+".
    static func shortcode(from name: String) -> String {
        var result = ""
        for character in name.lowercased() {
            if character.isLetter || character.isNumber || character == "-" || character == "+" || character == "_" {
                result.append(character)
            } else if result.last != "_" {
                result.append("_")
            }
        }
        let trimmed = result.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return trimmed.isEmpty ? "emoji" : trimmed
    }
}

// MARK: - Bringing pictures in

/// Pictures to bring into a set: from files and folders (each folder's own pictures under its
/// name), a .zip of them, or a Telegram sticker pack made with maunium's stickerpicker.
enum EmojiImport {
    /// A picture file found, and the pack it came in (the folder or .zip), if any.
    struct File: Equatable {
        let url: URL
        var group: String?

        /// Its name, without its kind.
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    /// The picture files among `urls`: each file that's a picture; every picture in a folder,
    /// however deep, under the folder's name; every picture in a .zip, under its name, unpacked
    /// into `scratch`. In order of their names, within each.
    static func files(at urls: [URL], scratch: URL) throws -> [File] {
        var found: [File] = []
        for url in urls {
            let type = UTType(filenameExtension: url.pathExtension.lowercased())
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
            if isFolder.boolValue {
                found += pictures(in: url, group: url.lastPathComponent)
            } else if type?.conforms(to: .zip) == true {
                let folder = scratch.appendingCompatPath(UUID().uuidString, isDirectory: true)
                try unzip(url, into: folder)
                found += pictures(in: folder, group: url.deletingPathExtension().lastPathComponent)
            } else if type?.conforms(to: .image) == true {
                found.append(File(url: url))
            }
        }
        return found
    }

    private static func pictures(in folder: URL, group: String) -> [File] {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                          options: [.skipsHiddenFiles]) else { return [] }
        var found: [File] = []
        for case let url as URL in walker {
            // The resource forks a Mac puts in a .zip it makes.
            if url.pathComponents.contains("__MACOSX") { continue }
            guard UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .image) == true else { continue }
            found.append(File(url: url, group: group))
        }
        return found.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    }

    private static func unzip(_ zip: URL, into folder: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, folder.path]
        try ditto.run()
        ditto.waitUntilExit()
        guard ditto.terminationStatus == 0 else { throw ImportError.unreadable(zip.lastPathComponent) }
    }

    /// A picture made ready to upload: no more than `largest` pixels on a side (a larger one made
    /// smaller, as a PNG), unless it moves, which is kept as it is.
    struct Prepared {
        let data: Data
        let info: PictureInfo
    }

    static func prepare(_ url: URL, largest: Int) throws -> Prepared {
        let data = try Data(contentsOf: url)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else {
            throw ImportError.notAPicture(url.lastPathComponent)
        }
        let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue ?? 0
        let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue ?? 0
        let type = (CGImageSourceGetType(source) as String?).flatMap(UTType.init) ?? .png
        let moves = CGImageSourceGetCount(source) > 1
        if moves || max(width, height) <= largest {
            return Prepared(data: data, info: PictureInfo(width: width, height: height,
                                                          mimetype: type.preferredMIMEType ?? "image/png", size: data.count))
        }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: largest]
        guard let smaller = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ImportError.notAPicture(url.lastPathComponent)
        }
        let out = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else {
            throw ImportError.notAPicture(url.lastPathComponent)
        }
        CGImageDestinationAddImage(destination, smaller, nil)
        guard CGImageDestinationFinalize(destination) else { throw ImportError.notAPicture(url.lastPathComponent) }
        return Prepared(data: out as Data, info: PictureInfo(width: smaller.width, height: smaller.height,
                                                             mimetype: "image/png", size: out.length))
    }

    // MARK: Telegram sticker packs

    /// A sticker pack as maunium's stickerpicker keeps one: its title, and its stickers, each
    /// already on a Matrix server.
    struct StickerPack: Equatable {
        let title: String
        let stickers: [EmojiSetContent.Picture]
    }

    /// The packs at an address: a pack's own file, a stickerpicker's list of them (index.json),
    /// or the stickerpicker's page, whose list is in its "packs" folder.
    static func stickerPacks(at address: URL, fetch: (URL) async throws -> Data = Self.fetch) async throws -> [StickerPack] {
        var url = address
        if var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            // The widget's address carries "?theme=$theme" and the like.
            components.query = nil
            components.fragment = nil
            url = components.url ?? url
        }
        if url.pathExtension.lowercased() != "json" {
            url = url.appendingCompatPath("packs", isDirectory: true).appendingCompatPath("index.json", isDirectory: false)
        }
        let json = try object(from: try await fetch(url))
        if let packs = json["packs"] as? [String] {
            var found: [StickerPack] = []
            for file in packs {
                let packURL = file.hasPrefix("https://") || file.hasPrefix("http://")
                    ? URL(string: file) : URL(string: file, relativeTo: url.deletingLastPathComponent())
                guard let packURL, let pack = stickerPack(try object(from: try await fetch(packURL.absoluteURL))) else { continue }
                found.append(pack)
            }
            guard !found.isEmpty else { throw ImportError.noStickers }
            return found
        }
        guard let pack = stickerPack(json) else { throw ImportError.noStickers }
        return [pack]
    }

    /// One pack's file: its stickers, named for the pack ("cats_01", in its own order), each
    /// telling what it shows (its emoji) and kept for stickers only.
    static func stickerPack(_ json: [String: Any]) -> StickerPack? {
        guard let stickers = json["stickers"] as? [[String: Any]] else { return nil }
        let title = (json["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Stickers"
        let base = EmojiSetContent.shortcode(from: title)
        let digits = max(2, String(stickers.count).count)
        var pictures: [EmojiSetContent.Picture] = []
        for (index, sticker) in stickers.enumerated() {
            guard let url = sticker["url"] as? String, url.hasPrefix("mxc://") else { continue }
            let number = String(repeating: "0", count: max(0, digits - String(index + 1).count)) + String(index + 1)
            pictures.append(EmojiSetContent.Picture(shortcode: "\(base)_\(number)", url: url, body: sticker["body"] as? String,
                                                    usage: .sticker, info: PictureInfo(json: sticker["info"]), group: title))
        }
        return pictures.isEmpty ? nil : StickerPack(title: title, stickers: pictures)
    }

    private static func object(from data: Data) throws -> [String: Any] {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ImportError.noStickers }
        return json
    }

    static func fetch(_ url: URL) async throws -> Data {
        guard url.scheme == "https" || url.scheme == "http" else { throw ImportError.badAddress }
        let (data, response) = try await URLSession.shared.data(from: url)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            throw ImportError.noStickers
        }
        return data
    }

    enum ImportError: LocalizedError {
        case unreadable(String)
        case notAPicture(String)
        case noStickers
        case badAddress

        var errorDescription: String? {
            switch self {
            case .unreadable(let name): "“\(name)” couldn’t be opened."
            case .notAPicture(let name): "“\(name)” isn’t a picture Huddle can read."
            case .noStickers: "There’s no sticker pack at that address."
            case .badAddress: "That isn’t a web address."
            }
        }
    }
}

// MARK: - Changing an account's sets

extension AccountSession {
    /// A set as the server has it now, to change.
    func emojiSetContent(_ place: EmojiSetPlace) async throws -> EmojiSetContent {
        let path: String
        switch place {
        case .own:
            path = "user/\(Self.pathComponent(userID))/account_data/\(Self.userEmotesType)"
        case .room(let roomID, let stateKey):
            path = "rooms/\(Self.pathComponent(roomID))/state/\(Self.roomEmotesType)/\(Self.pathComponent(stateKey))"
        }
        let (status, content) = try await clientAPI("GET", path)
        if status == 404 { return EmojiSetContent() }
        guard status == 200 else {
            throw ClientAPIError.refused(status: status, message: content["error"] as? String)
        }
        return EmojiSetContent(raw: content)
    }

    /// Keeps a set as changed, and uses it at once.
    func save(_ content: EmojiSetContent, to place: EmojiSetPlace) async throws {
        switch place {
        case .own:
            try await client.setAccountData(eventType: Self.userEmotesType, content: content.json)
            userEmojiPack = EmojiPack(id: "user", content: content.raw, name: "Your Emoji")
        case .room(let roomID, let stateKey):
            guard let room = room(id: roomID) else { throw RoomError.unavailable }
            _ = try await room.sendStateEventRaw(eventType: Self.roomEmotesType, stateKey: stateKey, content: content.json)
            let pack = EmojiPack(id: place.id, content: content.raw, name: emojiPackName(roomID: roomID, stateKey: stateKey))
            var packs = roomEmojiPacks[roomID] ?? []
            packs.removeAll { $0.id == place.id }
            if let pack { packs.append(pack) }
            roomEmojiPacks[roomID] = packs.isEmpty ? nil : packs.sorted { $0.id < $1.id }
            if let index = everywhereEmojiPacks.firstIndex(where: { $0.id == place.id }) {
                if let pack { everywhereEmojiPacks[index] = pack } else { everywhereEmojiPacks.remove(at: index) }
            }
        }
    }

    /// Puts a picture on the server, for a set.
    func uploadEmojiPicture(_ prepared: EmojiImport.Prepared) async throws -> String {
        try await client.uploadMedia(mimeType: prepared.info.mimetype ?? "image/png", data: prepared.data, progressWatcher: nil)
    }

    /// Whether a room's set is one you've chosen to have in every room.
    func isEverywhere(roomID: String, stateKey: String) -> Bool {
        everywhereEmojiPackIDs.contains(EmojiPack.id(room: roomID, stateKey: stateKey))
    }

    /// Chooses to have a room's set in every room, or no longer.
    func setEverywhere(_ everywhere: Bool, roomID: String, stateKey: String) async throws {
        let path = "user/\(Self.pathComponent(userID))/account_data/\(Self.emoteRoomsType)"
        let (status, current) = try await clientAPI("GET", path)
        guard status == 200 || status == 404 else {
            throw ClientAPIError.refused(status: status, message: current["error"] as? String)
        }
        var content = status == 200 ? current : [:]
        var rooms = content["rooms"] as? [String: Any] ?? [:]
        var keys = rooms[roomID] as? [String: Any] ?? [:]
        keys[stateKey] = everywhere ? [String: Any]() : nil
        rooms[roomID] = keys.isEmpty ? nil : keys
        content["rooms"] = rooms
        let json = String(decoding: try JSONSerialization.data(withJSONObject: content), as: UTF8.self)
        try await client.setAccountData(eventType: Self.emoteRoomsType, content: json)
        let id = EmojiPack.id(room: roomID, stateKey: stateKey)
        if everywhere { everywhereEmojiPackIDs.insert(id) } else { everywhereEmojiPackIDs.remove(id) }
        if everywhere, let pack = roomEmojiPacks[roomID]?.first(where: { $0.id == id }) {
            if !everywhereEmojiPacks.contains(where: { $0.id == id }) { everywhereEmojiPacks.append(pack) }
        } else if !everywhere {
            everywhereEmojiPacks.removeAll { $0.id == id }
        }
        // Asked of the server again next time, the list having changed.
        everywhereEmojiPacksAsked = nil
    }

    /// Whether this account may change a room's sets: as it may change its name, say.
    func canChangeEmojiSets(in roomID: String) async -> Bool {
        guard let room = room(id: roomID), let levels = try? await room.getPowerLevels() else { return false }
        return levels.canOwnUserSendState(stateEvent: stateEventTypeFromString(s: Self.roomEmotesType))
    }

    /// A key for a new set in a room, from its name: one the room hasn't a set under.
    func newEmojiSetKey(named name: String, in roomID: String) -> String {
        let base = EmojiSetContent.shortcode(from: name)
        let taken = Set((roomEmojiPacks[roomID] ?? []).map(\.id))
        var key = base
        var number = 2
        while taken.contains(EmojiPack.id(room: roomID, stateKey: key)) {
            key = "\(base)_\(number)"
            number += 1
        }
        return key
    }
}
