import AppKit
import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// macOS 12 lays out a conversation's rows from their parts' sizes, measured first where they go by
/// each other, later systems with layouts of Huddle's own (`MeasuredLayout`): the same row comes out
/// the same.
@MainActor
final class MeasuredRowsTests: XCTestCase {
    override func tearDown() { MeasuredLayout.isForced = false }

    private struct Missing: Error {}

    /// A room of no server's.
    private final class StubRoom: Room, @unchecked Sendable {
        private let name: String
        required init(unsafeFromHandle handle: UInt64) { fatalError() }
        init(_ name: String) {
            self.name = name
            super.init(noHandle: NoHandle())
        }
        override func id() -> String { name }
        override func ownUserId() -> String { "@me:example.org" }
        override func roomInfo() async throws -> RoomInfo { throw Missing() }
        override func timelineWithConfiguration(configuration: TimelineConfiguration) async throws -> Timeline { throw Missing() }
        override func subscribeToIdentityStatusChanges(listener: IdentityStatusChangeListener) async throws -> TaskHandle { throw Missing() }
        override func subscribeToRoomInfoUpdates(listener: RoomInfoListener) -> TaskHandle { TaskHandle(noHandle: .init()) }
    }

    /// A client of no server's: its pictures never come.
    private final class StubClient: Client, @unchecked Sendable {
        required init(unsafeFromHandle handle: UInt64) { super.init(noHandle: NoHandle()) }
        init() { super.init(noHandle: NoHandle()) }
        override func getMediaContent(mediaSource: MediaSource) async throws -> Data { throw Missing() }
        override func getMediaThumbnail(mediaSource: MediaSource, width: UInt64, height: UInt64) async throws -> Data { throw Missing() }
        override func getMaxMediaUploadSize() async throws -> UInt64 { throw Missing() }
        override func session() throws -> Session { throw Missing() }
    }

    private func message(_ id: String, _ text: String, yours: Bool = false, _ change: (inout MessageRow) -> Void = { _ in }) -> TimelineRow {
        var message = MessageRow(itemID: .eventId(eventId: id), sender: yours ? "@me:example.org" : "@bob:example.org",
                                 senderName: yours ? "me" : "Bob", isOwn: yours, date: Date(timeIntervalSince1970: 60), body: .text(text))
        change(&message)
        return TimelineRow(id: id, kind: .message(message))
    }

    private func quote(_ text: String, of id: String = "elsewhere") -> ReplyPreview {
        guard case .message(let quoted) = message(id, text).kind else { fatalError() }
        return ReplyPreview(replyingTo: quoted)!
    }

    private func picture(_ width: UInt64, _ height: UInt64) throws -> ImageAttachment {
        ImageAttachment(ImageMessageContent(filename: "road.png", caption: nil, formattedCaption: nil,
                                            source: try MediaSource.fromUrl(url: "mxc://example.org/1"),
                                            info: ImageInfo(height: height, width: width, mimetype: "image/png", size: 1, thumbnailInfo: nil,
                                                            thumbnailSource: nil, blurhash: nil, isAnimated: nil)))
    }

    private let long = String(repeating: "the road goes ever on and on, down from the door ", count: 9)

    private func rows() throws -> [(name: String, rows: [TimelineRow])] {
        let two = [MessageRow.ReactionChip(key: "👍", count: 2, isOwn: true), .init(key: "🎉", count: 1, isOwn: false)]
        let many = ["😀", "😂", "🥰", "😎", "🤔", "👀", "🔥", "🚀", "🌈", "🍕", "☕️", "🎈"].map { MessageRow.ReactionChip(key: $0, count: 3, isOwn: false) }
        let code = "<p>As here:</p><pre><code>let boat = Boat(name: \"Seaworthy\", length: 12, masts: 2)\nboat.sail()</code></pre><p>and so on</p>"
        return [
            ("short", [message("a", "See you there")]),
            ("yours", [message("a", "See you there", yours: true)]),
            ("long", [message("a", long)]),
            ("long, yours", [message("a", long, yours: true)]),
            ("reactions", [message("a", "that's my boat!") { $0.reactions = two }]),
            ("reactions, yours", [message("a", "that's my boat!", yours: true) { $0.reactions = two }]),
            ("long, reactions", [message("a", long) { $0.reactions = two }]),
            ("long, many reactions", [message("a", long) { $0.reactions = many }]),
            ("quote", [message("a", "that's my boat!") { $0.replyTo = quote("Whose boat is that over there?") }]),
            ("quote, yours", [message("a", "that's my boat!", yours: true) { $0.replyTo = quote("Whose boat is that over there?"); $0.reactions = two }]),
            ("long, quote", [message("a", long) { $0.replyTo = quote(long); $0.reactions = two; $0.isPinned = true }]),
            ("code", [message("a", "As here") { $0.html = code; $0.reactions = two }]),
            ("code, yours", [message("a", "As here", yours: true) { $0.html = code }]),
            ("two on a row", [message("a", "Coming?"), message("b", "yes", yours: true)]),
            ("two with reactions", [message("a", "Coming?") { $0.reactions = two }, message("b", "yes", yours: true) { $0.reactions = two }]),
            ("two, the first long", [message("a", String(long.prefix(120))) { $0.reactions = two }, message("b", "on my way", yours: true)]),
            ("two, with a quote", [message("a", "Coming?") { $0.replyTo = quote("Lunch at noon") }, message("b", "yes", yours: true) { $0.replyTo = quote("Dinner at eight") }]),
            ("picture", [message("a", "") { $0.body = .image(try! picture(800, 600)); $0.reactions = two }]),
            ("picture, quote", [message("a", "", yours: true) { $0.body = .image(try! picture(300, 200)); $0.replyTo = quote("Show me") }]),
            ("picture and yours", [message("a", "") { $0.body = .image(try! picture(400, 300)); $0.reactions = two },
                                   message("b", "nice", yours: true), message("c", "very", yours: true) { $0.reactions = two }]),
            ("pictures", (0..<3).map { n in message("p\(n)", "") { $0.body = .image(try! picture(600, 800)); $0.showsHeader = n == 0; $0.startsAfterPause = n == 0; if n == 1 { $0.reactions = many } } }),
            ("pictures, quote", (0..<2).map { n in message("p\(n)", "") { $0.body = .image(try! picture(600, 800)); $0.showsHeader = n == 0; $0.startsAfterPause = n == 0; if n == 0 { $0.replyTo = quote("Show me") } } }),
        ]
    }

    /// A row of the conversation, as `TimelineView` makes it.
    private struct Row: View {
        let item: IRCLine.Item
        let timeline: RoomTimeline
        let media: MediaLoader
        @Namespace private var receipts

        private var actions: MessageActions {
            MessageActions(reply: { _ in }, showOriginal: { _ in }, openImage: { _, _, _ in }, edit: { _ in },
                           delete: { _ in }, forward: { _ in }, ignore: { _ in })
        }

        var body: some View {
            switch item {
            case .line(let line):
                IRCLineView(line: line, timeline: timeline, media: media, actions: actions,
                            highlightedRow: nil, editingRow: nil, searchingFor: nil, receipts: receipts)
            case .row(let row, _):
                if let message = row.message {
                    MessageView(rowID: row.id, message: message, timeline: timeline, media: media, actions: actions,
                                isHighlighted: false, isBeingEdited: false, searchingFor: nil, receipts: receipts)
                }
            }
        }
    }

    private struct Pictures: View {
        let burst: PictureBurst
        let timeline: RoomTimeline
        let media: MediaLoader
        @Namespace private var receipts

        var body: some View {
            PicturesRow(burst: burst, timeline: timeline, media: media,
                        actions: MessageActions(reply: { _ in }, showOriginal: { _ in }, openImage: { _, _, _ in }, edit: { _ in },
                                                delete: { _ in }, forward: { _ in }, ignore: { _ in }),
                        highlightedRow: nil, editingRow: nil, searchingFor: nil, receipts: receipts)
        }
    }

    private func drawn(_ rows: [TimelineRow], _ layout: MessageLayout, width: CGFloat, _ timeline: RoomTimeline,
                       _ media: MediaLoader) throws -> NSBitmapImageRep {
        let table = width + TimelineView.scrollerWidth
        let items = PictureBurst.items(for: rows)
        var views: [AnyView] = []
        if layout == .irc {
            let fit = IRCLineFit(timeline: timeline, width: width, names: 60, ownName: 40, emojiSize: .large, showsLinkPreviews: false)
            views = fit.lines(items).map { AnyView(Row(item: $0, timeline: timeline, media: media)) }
        } else {
            views = items.map { item in
                switch item {
                case .row(let row): AnyView(Row(item: .row(row, isRuled: false), timeline: timeline, media: media))
                case .burst(let burst): AnyView(Pictures(burst: burst, timeline: timeline, media: media))
                }
            }
        }
        XCTAssertFalse(views.isEmpty)
        let host = NSHostingView(rootView: VStack(alignment: .leading, spacing: 0) {
            ForEach(views.indices, id: \.self) { views[$0] }
        }
        .fixedSize(horizontal: false, vertical: true)
        // As the table has its rows.
        .frame(width: width - 2 * ConversationTableController.margin, alignment: .topLeading)
        .environment(\.messageLayout, layout)
        .environment(\.ircNameWidth, 60)
        .environment(\.ircOwnNameWidth, 40)
        .environment(\.timelineWidth, table)
        .background(Color(nsColor: .textBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.03))
        host.frame.size = host.fittingSize
        host.layoutSubtreeIfNeeded()
        let image = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }

    /// How many points of the two differ to the eye.
    private func differences(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Int {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, let one = a.bitmapData, let other = b.bitmapData else { return .max }
        var count = 0
        for y in 0..<a.pixelsHigh where memcmp(one + y * a.bytesPerRow, other + y * b.bytesPerRow, a.bitsPerPixel / 8 * a.pixelsWide) != 0 {
            for x in 0..<a.pixelsWide {
                let i = y * a.bytesPerRow + x * a.bitsPerPixel / 8, j = y * b.bytesPerRow + x * b.bitsPerPixel / 8
                if (0..<3).contains(where: { abs(Int(one[i + $0]) - Int(other[j + $0])) > 48 }) { count += 1 }
            }
        }
        return count
    }

    private func compare(_ layout: MessageLayout, _ timeline: RoomTimeline, _ name: String, widths: [CGFloat]) throws {
        timeline.stop()
        let media = MediaLoader(client: StubClient())
        let folder = ProcessInfo.processInfo.environment["MEASURED_ROWS_TO"].map { URL(fileURLWithPath: $0) }
        for (row, rows) in try rows() {
            for width in widths {
                MeasuredLayout.isForced = false
                let one = try drawn(rows, layout, width: width, timeline, media)
                MeasuredLayout.isForced = true
                let other = try drawn(rows, layout, width: width, timeline, media)
                for (image, kind) in [(one, "system"), (other, "measured")] {
                    guard let folder else { break }
                    try image.representation(using: .png, properties: [:])?
                        .write(to: folder.appendingPathComponent("\(name) \(row)-\(Int(width))-\(kind).png"))
                }
                XCTAssertEqual(one.size, other.size, "\(name): \(row), \(width) wide")
                XCTAssertLessThan(differences(one, other), 40, "\(name): \(row), \(width) wide")
            }
        }
    }

    func testIRC() throws { try compare(.irc, RoomTimeline(room: StubRoom("!stub:example.org")), "irc", widths: [1100, 700, 430]) }

    func testIRCWithYoursAtTheLeft() throws {
        let room = "!left:example.org"
        OwnSides.shared.set(true, in: room)
        defer { OwnSides.shared.set(false, in: room) }
        let timeline = RoomTimeline(room: StubRoom(room))
        XCTAssertTrue(timeline.putsOwnAtLeft)
        try compare(.irc, timeline, "left", widths: [1100, 430])
    }

    func testModern() throws { try compare(.modern, RoomTimeline(room: StubRoom("!stub:example.org")), "modern", widths: [1100, 430]) }

    func testBubbles() throws { try compare(.bubbles, RoomTimeline(room: StubRoom("!stub:example.org")), "bubbles", widths: [1100, 430]) }
}
