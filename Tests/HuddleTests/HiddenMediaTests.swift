import MatrixRustSDK
import XCTest
@testable import Huddle

/// Pictures hidden on this Mac (HiddenMedia.swift): which are, what can be, and the file they're
/// kept in.
final class HiddenMediaTests: XCTestCase {
    func testHidingAndShowingByRoomAndMessage() {
        var hidden = HiddenMedia()
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertTrue(hidden.set(true, "$cat", inRoom: "!general"))
        XCTAssertTrue(hidden.contains("$cat", inRoom: "!general"))
        // The same event ID in another room is another message.
        XCTAssertFalse(hidden.contains("$cat", inRoom: "!random"))
        XCTAssertEqual(hidden.events(inRoom: "!general"), ["$cat"])
        XCTAssertEqual(hidden.events(inRoom: "!random"), [])

        // Asked again, nothing changes, and it says so: nothing to save, no timeline to tell.
        XCTAssertFalse(hidden.set(true, "$cat", inRoom: "!general"))
        XCTAssertFalse(hidden.set(false, "$dog", inRoom: "!general"))

        XCTAssertTrue(hidden.set(true, "$dog", inRoom: "!general"))
        XCTAssertTrue(hidden.set(false, "$cat", inRoom: "!general"))
        XCTAssertEqual(hidden.events(inRoom: "!general"), ["$dog"])
        // The last shown again leaves no room behind.
        XCTAssertTrue(hidden.set(false, "$dog", inRoom: "!general"))
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(hidden, HiddenMedia())
    }

    /// Kept encrypted: read back with the key, nothing without it, and no file for none.
    func testTheFileIsEncryptedAndRoundTrips() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("hidden-media")
        let file = HiddenMediaFile(url: url, passphrase: "secret")
        XCTAssertEqual(file.read(), HiddenMedia(), "no file, nothing hidden")

        var hidden = HiddenMedia()
        hidden.set(true, "$picture:localhost", inRoom: "!secretroom:localhost")
        hidden.set(true, "$sticker:localhost", inRoom: "!secretroom:localhost")
        hidden.set(true, "$video:localhost", inRoom: "!other:localhost")
        try file.write(hidden)
        XCTAssertEqual(file.read(), hidden)

        let raw = try Data(contentsOf: url)
        XCTAssertNil(raw.range(of: Data("secretroom".utf8)), "the room is in the file as written")
        XCTAssertNil(raw.range(of: Data("$picture".utf8)), "the message is in the file as written")
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        // Another account's key (or another kind of file's) reads nothing.
        XCTAssertEqual(HiddenMediaFile(url: url, passphrase: "other").read(), HiddenMedia())
        XCTAssertEqual(RemindersFile(url: url, passphrase: "secret").read(), [])

        // Every one shown again: no file.
        try file.write(HiddenMedia())
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
        XCTAssertEqual(file.read(), HiddenMedia())
    }

    /// Survives being read anew, as at the next launch, and a change after that.
    func testKeptAcrossLaunches() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("hidden-media")
        var hidden = HiddenMedia()
        hidden.set(true, "$a", inRoom: "!room")
        try HiddenMediaFile(url: url, passphrase: "secret").write(hidden)

        var relaunched = HiddenMediaFile(url: url, passphrase: "secret").read()
        XCTAssertTrue(relaunched.contains("$a", inRoom: "!room"))
        relaunched.set(true, "$b", inRoom: "!room")
        try HiddenMediaFile(url: url, passphrase: "secret").write(relaunched)
        XCTAssertEqual(HiddenMediaFile(url: url, passphrase: "secret").read().events(inRoom: "!room"), ["$a", "$b"])
    }

    func testAFileThatIsntOneReadsAsNothingHidden() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("hidden-media")
        try Data("not sealed".utf8).write(to: url)
        XCTAssertEqual(HiddenMediaFile(url: url, passphrase: "secret").read(), HiddenMedia())
    }

    // MARK: What can be hidden

    func testPicturesStickersAndVideosCanBeHidden() throws {
        let source = try MediaSource.fromUrl(url: "mxc://example.org/abc")
        let imageInfo = ImageInfo(height: 100, width: 100, mimetype: "image/png", size: 1000, thumbnailInfo: nil,
                                  thumbnailSource: nil, blurhash: nil, isAnimated: false)
        let image = ImageAttachment(ImageMessageContent(filename: "cat.png", caption: nil, formattedCaption: nil,
                                                        source: source, info: imageInfo))
        let sticker = ImageAttachment(sticker: source, info: imageInfo, name: "Wave")
        let video = FileAttachment(VideoMessageContent(filename: "clip.mp4", caption: nil, formattedCaption: nil, source: source,
                                                       info: VideoInfo(duration: 3, height: 720, width: 1280, mimetype: "video/mp4",
                                                                       size: 1000, thumbnailInfo: nil, thumbnailSource: nil,
                                                                       blurhash: nil)))
        let document = FileAttachment(FileMessageContent(filename: "report.pdf", caption: nil, formattedCaption: nil, source: source,
                                                         info: FileInfo(mimetype: "application/pdf", size: 1000,
                                                                        thumbnailInfo: nil, thumbnailSource: nil)))

        XCTAssertEqual(HiddenMediaKind(.image(image)), .image)
        XCTAssertEqual(HiddenMediaKind(.image(sticker)), .sticker)
        XCTAssertEqual(HiddenMediaKind(.file(video)), .video)
        // Nothing of what was sent shows: nothing to hide.
        XCTAssertNil(HiddenMediaKind(.file(document)))
        XCTAssertNil(HiddenMediaKind(.text("hi")))
        XCTAssertNil(HiddenMediaKind(.redacted))

        XCTAssertEqual(HiddenMediaKind.image.menuTitle(isHidden: false), "Hide Image")
        XCTAssertEqual(HiddenMediaKind.image.menuTitle(isHidden: true), "Show Image")
        XCTAssertEqual(HiddenMediaKind.sticker.menuTitle(isHidden: false), "Hide Sticker")
        XCTAssertEqual(HiddenMediaKind.video.menuTitle(isHidden: true), "Show Video")
    }

    // MARK: Link previews

    /// A message's link preview, hidden apart from its pictures: either can be, by room and message.
    func testHidingAndShowingLinkPreviews() {
        var hidden = HiddenMedia()
        XCTAssertTrue(hidden.setPreview(true, "$link", inRoom: "!general"))
        XCTAssertFalse(hidden.isEmpty)
        XCTAssertEqual(hidden.previewEvents(inRoom: "!general"), ["$link"])
        XCTAssertEqual(hidden.previewEvents(inRoom: "!random"), [])
        // Not a picture hidden.
        XCTAssertFalse(hidden.contains("$link", inRoom: "!general"))
        XCTAssertEqual(hidden.events(inRoom: "!general"), [])
        XCTAssertFalse(hidden.setPreview(true, "$link", inRoom: "!general"))
        XCTAssertTrue(hidden.setPreview(false, "$link", inRoom: "!general"))
        XCTAssertTrue(hidden.isEmpty)
        XCTAssertEqual(hidden, HiddenMedia())
    }

    /// Kept in the same file, and read back; a file from before previews were hidden reads too.
    func testHiddenPreviewsAreKeptAndOldFilesRead() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = HiddenMediaFile(url: folder.appendingPathComponent("hidden-media"), passphrase: "secret")
        var hidden = HiddenMedia()
        hidden.set(true, "$picture", inRoom: "!room")
        hidden.setPreview(true, "$link", inRoom: "!room")
        try file.write(hidden)
        XCTAssertEqual(file.read(), hidden)

        let old = try JSONDecoder().decode(HiddenMedia.self, from: Data(#"{"rooms":{"!room":["$picture"]}}"#.utf8))
        XCTAssertTrue(old.contains("$picture", inRoom: "!room"))
        XCTAssertEqual(old.previewEvents(inRoom: "!room"), [])
    }
}
