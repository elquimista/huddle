import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Huddle

/// Changing a set of custom emoji and stickers, and bringing pictures into one
/// (EmojiSetEditing.swift).
final class EmojiSetEditingTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("EmojiSetEditingTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: A set's content

    func testChangesKeepWhatOtherAppsWrote() throws {
        var set = EmojiSetContent(json: """
        {"pack": {"display_name": "Blobs", "attribution": "by someone"},
         "images": {"wave": {"url": "mxc://a/wave", "body": "Waving", "im.other.key": 1}},
         "com.example.extra": true}
        """)
        XCTAssertEqual(set.name, "Blobs")
        XCTAssertEqual(set.pictures.map(\.shortcode), ["wave"])
        XCTAssertEqual(set.pictures.first?.usage, .both)

        set.add(EmojiSetContent.Picture(shortcode: "Cat Wave!", url: "mxc://a/cat", usage: .sticker,
                                        info: PictureInfo(width: 64, height: 32, mimetype: "image/png", size: 100), group: "Cats"))
        XCTAssertTrue(set.rename("wave", to: "hello"))
        set.name = "My Blobs"

        let saved = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(set.json.utf8)) as? [String: Any])
        XCTAssertEqual(saved["com.example.extra"] as? Bool, true)
        let pack = try XCTUnwrap(saved["pack"] as? [String: Any])
        XCTAssertEqual(pack["display_name"] as? String, "My Blobs")
        XCTAssertEqual(pack["attribution"] as? String, "by someone")
        let images = try XCTUnwrap(saved["images"] as? [String: [String: Any]])
        XCTAssertEqual(Set(images.keys), ["hello", "cat_wave"])
        // Renamed, it keeps all it had.
        XCTAssertEqual(images["hello"]?["im.other.key"] as? Int, 1)
        let cat = try XCTUnwrap(images["cat_wave"])
        XCTAssertEqual(cat["usage"] as? [String], ["sticker"])
        XCTAssertEqual(cat[Emoticon.groupKey] as? String, "Cats")
        XCTAssertEqual((cat["info"] as? [String: Any])?["w"] as? Int, 64)
    }

    func testNamesStayTheirOwn() {
        var set = EmojiSetContent()
        XCTAssertEqual(set.add(EmojiSetContent.Picture(shortcode: "blob", url: "mxc://a/1")), "blob")
        XCTAssertEqual(set.add(EmojiSetContent.Picture(shortcode: "blob", url: "mxc://a/2")), "blob_2")
        XCTAssertEqual(set.add(EmojiSetContent.Picture(shortcode: "Blob", url: "mxc://a/3")), "blob_3")
        // Not to a name another has, nor one that can't be typed.
        XCTAssertFalse(set.rename("blob", to: "blob_2"))
        XCTAssertFalse(set.rename("blob", to: "two words"))
        XCTAssertTrue(set.rename("blob", to: "blob"))
        set.remove(["blob_2", "blob_3"])
        XCTAssertEqual(set.pictures.map(\.shortcode), ["blob"])
        set.setUsage(.emoji, for: ["blob"])
        XCTAssertEqual(set.pictures.first?.usage, .emoji)
    }

    func testANameFromAFile() {
        XCTAssertEqual(EmojiSetContent.shortcode(from: "Cat Wave"), "cat_wave")
        XCTAssertEqual(EmojiSetContent.shortcode(from: "neofox_happy"), "neofox_happy")
        XCTAssertEqual(EmojiSetContent.shortcode(from: "  ablob-cat (2)  "), "ablob-cat_2")
        XCTAssertEqual(EmojiSetContent.shortcode(from: "🎉"), "emoji")
    }

    /// A set's stickers as well as its emoji; and the packs brought into it, as sections.
    func testASetsStickersAndPacks() throws {
        let set = """
        {"images": {"a": {"url": "mxc://x/a", "usage": ["emoticon"]},
                    "b": {"url": "mxc://x/b", "usage": ["sticker"], "app.huddle.pack": "Moods", "info": {"w": 256, "h": 128}},
                    "c": {"url": "mxc://x/c"}}}
        """
        let pack = try XCTUnwrap(EmojiPack(id: "user", json: set, name: "Mine"))
        XCTAssertEqual(pack.emoticons.map(\.shortcode), ["a", "c"])
        XCTAssertEqual(pack.stickers.map(\.shortcode), ["b", "c"])
        XCTAssertEqual(pack.stickers.first?.info?.width, 256)
        let sections = pack.sections(of: pack.stickers)
        XCTAssertEqual(sections.map(\.title), ["Mine", "Moods"])
        XCTAssertEqual(sections.map { $0.pictures.map(\.shortcode) }, [["c"], ["b"]])
        // Only stickers: no emoji to write with, but a set still.
        XCTAssertNotNil(EmojiPack(id: "x", json: #"{"images": {"s": {"url": "mxc://x/s", "usage": ["sticker"]}}}"#, name: "x"))
    }

    // MARK: Bringing pictures in

    private func png(_ name: String, width: Int, height: Int, in folder: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0.5, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return url
    }

    func testFilesFoldersAndZips() throws {
        let loose = try png("loose.png", width: 8, height: 8, in: folder)
        try png("Cats/b.png", width: 8, height: 8, in: folder)
        try png("Cats/deeper/a.png", width: 8, height: 8, in: folder)
        try Data("not a picture".utf8).write(to: folder.appendingPathComponent("Cats/readme.txt"))
        // A .zip as a Mac makes one, with its resource forks.
        let zipped = folder.appendingPathComponent("zipped")
        try png("Foxes/fox.png", width: 8, height: 8, in: zipped)
        try png("__MACOSX/Foxes/._fox.png", width: 8, height: 8, in: zipped)
        let zip = folder.appendingPathComponent("Foxes.zip")
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-c", "-k", "--sequesterRsrc", zipped.path, zip.path]
        try ditto.run()
        ditto.waitUntilExit()

        let scratch = folder.appendingPathComponent("scratch")
        let found = try EmojiImport.files(at: [loose, folder.appendingPathComponent("Cats"), zip], scratch: scratch)
        XCTAssertEqual(found.map(\.name), ["loose", "b", "a", "fox"])
        XCTAssertEqual(found.map(\.group), [nil, "Cats", "Cats", "Foxes"])
    }

    func testALargePictureIsMadeSmaller() throws {
        let large = try EmojiImport.prepare(try png("large.png", width: 1200, height: 600, in: folder), largest: 512)
        XCTAssertEqual(large.info.width, 512)
        XCTAssertEqual(large.info.height, 256)
        XCTAssertEqual(large.info.mimetype, "image/png")
        XCTAssertEqual(large.info.size, large.data.count)

        let small = try png("small.png", width: 64, height: 64, in: folder)
        let kept = try EmojiImport.prepare(small, largest: 512)
        XCTAssertEqual(kept.data, try Data(contentsOf: small))
        XCTAssertEqual(kept.info.width, 64)

        let text = folder.appendingPathComponent("text.png")
        try Data("nope".utf8).write(to: text)
        XCTAssertThrowsError(try EmojiImport.prepare(text, largest: 512))
    }

    // MARK: A sticker in a line

    /// The room list, alerts and VoiceOver say what a sticker shows, not only that it's one.
    @MainActor func testAStickerByWhatItShows() {
        XCTAssertEqual(AttachmentText.sticker("Party time"), "Party time sticker")
        XCTAssertEqual(AttachmentText.sticker(" 😀\n"), "😀 sticker")
        XCTAssertEqual(AttachmentText.sticker("  "), "Sticker")
        // An alert has the event as sent, as the SDK gives a sticker's content nothing else.
        XCTAssertEqual(Notifier.stickerBody(#"{"type": "m.sticker", "content": {"body": "Party time", "url": "mxc://x/a"}}"#), "Party time")
        XCTAssertNil(Notifier.stickerBody(#"{"type": "m.room.encrypted", "content": {"ciphertext": "…"}}"#))
        XCTAssertNil(Notifier.stickerBody("not json"))
    }

    // MARK: Telegram sticker packs

    private let moods = """
    {"title": "Moods", "id": "tg-1", "net.maunium.telegram.pack": {"short_name": "Moods", "hash": "1"},
     "stickers": [
       {"body": "😀", "url": "mxc://maunium.net/a", "info": {"w": 256, "h": 256, "mimetype": "image/png", "size": 10,
        "thumbnail_url": "mxc://maunium.net/a"}, "msgtype": "m.sticker", "id": "tg-1"},
       {"body": "😢", "url": "mxc://maunium.net/b", "info": {"w": 256, "h": 200}, "msgtype": "m.sticker"},
       {"body": "no picture", "url": "https://example.org/c.png"}]}
    """

    func testAStickerPack() throws {
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(moods.utf8)) as? [String: Any])
        let pack = try XCTUnwrap(EmojiImport.stickerPack(json))
        XCTAssertEqual(pack.title, "Moods")
        XCTAssertEqual(pack.stickers.map(\.shortcode), ["moods_01", "moods_02"])
        XCTAssertEqual(pack.stickers.map(\.body), ["😀", "😢"])
        XCTAssertEqual(pack.stickers.map(\.usage), [.sticker, .sticker])
        XCTAssertEqual(pack.stickers.map(\.group), ["Moods", "Moods"])
        XCTAssertEqual(pack.stickers.last?.info?.height, 200)
    }

    /// From a stickerpicker's page (as its widget's address has it), its list, or a pack's file.
    func testFindingPacks() async throws {
        var asked: [String] = []
        let fetch: (URL) async throws -> Data = { url in
            asked.append(url.absoluteString)
            switch url.absoluteString {
            case "https://stickers.example/picker/packs/index.json": return Data(#"{"packs": ["moods.json"], "homeserver_url": "x"}"#.utf8)
            case "https://stickers.example/picker/packs/moods.json": return Data(self.moods.utf8)
            default: throw EmojiImport.ImportError.noStickers
            }
        }
        let fromPage = try await EmojiImport.stickerPacks(at: URL(string: "https://stickers.example/picker/?theme=$theme")!, fetch: fetch)
        XCTAssertEqual(fromPage.map(\.title), ["Moods"])
        XCTAssertEqual(asked, ["https://stickers.example/picker/packs/index.json", "https://stickers.example/picker/packs/moods.json"])

        let fromFile = try await EmojiImport.stickerPacks(at: URL(string: "https://stickers.example/picker/packs/moods.json")!, fetch: fetch)
        XCTAssertEqual(fromFile.first?.stickers.count, 2)

        do {
            _ = try await EmojiImport.stickerPacks(at: URL(string: "https://elsewhere.example/")!, fetch: fetch)
            XCTFail("found packs where there are none")
        } catch {}
    }
}
