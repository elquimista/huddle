import AppKit
import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// Pictures sent one after another: which go together, where each goes, and which one the pointer
/// is on.
@MainActor
final class PictureBurstTests: XCTestCase {
    private func row(_ id: String, _ text: String = "ok", from sender: String = "bob", starts: Bool = false,
                     _ change: (inout MessageRow) -> Void = { _ in }) -> TimelineRow {
        var message = MessageRow(itemID: .eventId(eventId: id), sender: "@\(sender):example.org", senderName: sender,
                                 isOwn: false, date: Date(timeIntervalSince1970: 0), body: .text(text))
        message.showsHeader = starts
        change(&message)
        return TimelineRow(id: id, kind: .message(message))
    }

    private func picture(_ id: String, starts: Bool = false, caption: String? = nil, isSticker: Bool = false,
                         _ change: (inout MessageRow) -> Void = { _ in }) throws -> TimelineRow {
        let source = try MediaSource.fromUrl(url: "mxc://example.org/\(id)")
        let info = ImageInfo(height: 600, width: 800, mimetype: "image/png", size: 1, thumbnailInfo: nil,
                             thumbnailSource: nil, blurhash: nil, isAnimated: nil)
        let image = isSticker ? ImageAttachment(sticker: source, info: info, name: id)
            : ImageAttachment(ImageMessageContent(filename: "\(id).png", caption: caption, formattedCaption: nil,
                                                  source: source, info: info))
        return row(id, starts: starts) {
            $0.body = .image(image)
            change(&$0)
        }
    }

    /// Each row's messages: a burst's as "c d e", any other row's ID.
    private func shape(_ rows: [TimelineRow], from first: Int = 0, alone: String? = nil) -> [String] {
        PictureBurst.items(for: rows, from: first, alone: alone).map { item in
            switch item {
            case .burst(let burst): burst.rows.map(\.id).joined(separator: " ")
            case .row(let row): row.id
            }
        }
    }

    /// On a picture, reactions go on in rows, and the chip that adds one never starts a row.
    func testReactionsOnAPictureWrap() {
        let three = ChipRows.places([(40, false), (40, false), (40, false)], width: 129)
        XCTAssertEqual(three.places, [CGPoint(x: 0, y: 0), CGPoint(x: 43, y: 0), CGPoint(x: 86, y: 0)])
        XCTAssertEqual(three.size, CGSize(width: 126, height: 20))
        let four = ChipRows.places([(40, false), (40, false), (40, false), (40, false), (30, true)], width: 129)
        XCTAssertEqual(four.places[3], CGPoint(x: 0, y: 23))
        XCTAssertEqual(four.places[4], CGPoint(x: 43, y: 23))
        XCTAssertEqual(four.size.height, 43)
        XCTAssertEqual(ChipRows.places([(40, false), (40, false), (40, false), (30, true)], width: 129).places[3], nil)
    }

    // MARK: Which go together

    func testPicturesInARowMakeAStrip() throws {
        XCTAssertEqual(shape([
            try picture("p", starts: true, caption: "the offsite"), try picture("q"), try picture("r") { $0.reactions = [.init(key: "👍", count: 1, isOwn: false)] },
            row("a"), try picture("s"),
            try picture("t", caption: "and this"), try picture("u"),
            try picture("v", isSticker: true), try picture("w", isSticker: true),
            try picture("x") { $0.sendState = .failed },
        ]), ["p q r", "a", "s", "t u", "v w", "x"])
    }

    /// The viewer goes through the pictures of one strip, from whichever was opened.
    func testABurstIsItsStrip() throws {
        let rows = [
            try picture("a", starts: true), row("b"),
            try picture("c"), try picture("d"), try picture("e"),
            try picture("f", caption: "look"), try picture("g"),
            try picture("h", isSticker: true),
            try picture("i") { $0.sendState = .failed },
            try picture("j", starts: true), try picture("k"),
            TimelineRow(id: "date", kind: .dateDivider(Date(timeIntervalSince1970: 0))),
            try picture("l", starts: true),
        ]
        XCTAssertEqual(shape(rows), ["a", "b", "c d e", "f g", "h", "i", "j k", "date", "l"])
        func burst(_ id: String) -> String { PictureBurst.messages(around: id, in: rows).compactMap(\.eventID).joined() }
        for item in PictureBurst.items(for: rows) {
            switch item {
            case .burst(let shown): for row in shown.rows { XCTAssertEqual(burst(row.id), shown.rows.map(\.id).joined(), row.id) }
            case .row(let row) where row.isMessage && row.id != "b": XCTAssertEqual(burst(row.id), row.id)
            case .row: break
            }
        }
        XCTAssertEqual(burst("gone"), "")
    }

    /// Every other row is by itself, and what's drawn starts with a whole burst.
    func testFromARowInTheMiddleOfABurst() throws {
        let rows = [
            row("a", starts: true), row("b"),
            try picture("c"), try picture("d"), try picture("e"),
            try picture("f", caption: "look"), try picture("g"),
            try picture("h", starts: true), row("i"), try picture("j"),
            TimelineRow(id: "date", kind: .dateDivider(Date(timeIntervalSince1970: 0))),
            try picture("k", starts: true), try picture("l"),
        ]
        XCTAssertEqual(shape(rows), ["a", "b", "c d e", "f g", "h", "i", "j", "date", "k l"])
        XCTAssertEqual(shape(rows, from: 4), ["c d e", "f g", "h", "i", "j", "date", "k l"],
                       "a burst the first one drawn is in is whole")
        XCTAssertEqual(shape(rows, from: 11), ["k l"])
        XCTAssertEqual(shape(rows, from: 11, alone: "k"), ["k", "l"], "a thread's first message is by itself")
        XCTAssertEqual(shape(rows, from: rows.count), [])
    }

    // MARK: Where they go

    /// Yours, in bubbles: a row that isn't full ends where the full ones do.
    func testAStripEndingAtTheRight() {
        let pictures = Array(repeating: CGSize(width: 360, height: 270), count: 5)
        let left = PictureStrip(pictures, width: 780), right = PictureStrip(pictures, width: 780, endsAtRight: true)
        XCTAssertEqual(left.lastRow.minX, 0)
        XCTAssertLessThan(left.lastRow.maxX, 780)
        XCTAssertEqual(right.lastRow.maxX, 780)
        XCTAssertEqual(right.lastRow.width, left.lastRow.width)
        XCTAssertEqual(right.frames.prefix(3), left.frames.prefix(3))
        let one = PictureStrip(Array(pictures.prefix(2)), width: 780, endsAtRight: true)
        XCTAssertEqual(one.frames, PictureStrip(Array(pictures.prefix(2)), width: 780).frames, "no wider than its pictures")
        XCTAssertEqual(one.lastRow.size, one.size)
    }

    /// The words under a strip show actions of their own, for its first picture's message.
    func testTheWordsUnderAStripAreTheFirstPictures() {
        let words = MessageHoverState.wordsID(of: "a")
        XCTAssertNotEqual(words, "a")
        XCTAssertEqual(MessageHoverState.rowID(of: words), "a")
        XCTAssertEqual(MessageHoverState.rowID(of: "a"), "a")
        let hover = MessageHoverState()
        hover.locate = { _, _ in words }
        hover.resolveSoon()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertTrue(hover.row(words).isActive)
        XCTAssertFalse(hover.row("a").isActive, "not over the picture")
        XCTAssertTrue(hover.showsActions("a"), "its row's bar is up")
        XCTAssertFalse(hover.showsActions("b"))
    }

    /// As tall as they'd be by themselves, until they fill the row.
    func testPicturesInAStripAreAsTallAsByThemselves() {
        let screenshot = CGSize(width: 139, height: 300), landscape = CGSize(width: 360, height: 270), wide = CGSize(width: 360, height: 203)
        XCTAssertEqual(PictureStrip([screenshot, screenshot, screenshot], width: 700).frames.map(\.size), Array(repeating: screenshot, count: 3))
        XCTAssertEqual(PictureStrip([landscape, landscape], width: 780).frames.map(\.size), [landscape, landscape])
        let mixed = PictureStrip([screenshot, landscape], width: 780).frames
        XCTAssertEqual(mixed.map(\.height), [270, 270], "none larger than by itself")
        XCTAssertEqual(PictureStrip([screenshot, wide], width: 780).frames.map(\.height), [PictureStrip.mixedHeight, PictureStrip.mixedHeight],
                       "but for a wide one, or the tall one would be a sliver")
        XCTAssertEqual(PictureStrip([landscape, landscape], width: 290).frames.map(\.height), [107, 107], "two at least, where there's little room")
    }

    /// One very wide picture doesn't squeeze those before it: it starts a row.
    func testAWidePictureStartsARow() {
        let screenshot = CGSize(width: 139, height: 300), panorama = CGSize(width: 360, height: 72)
        let strip = PictureStrip(Array(repeating: screenshot, count: 4) + [panorama], width: 600)
        XCTAssertEqual(strip.frames.prefix(4).map(\.height), Array(repeating: PictureStrip.mixedHeight, count: 4))
        XCTAssertEqual(strip.frames[4].minY, PictureStrip.mixedHeight + PictureStrip.spacing)
        XCTAssertEqual(strip.frames[4].width, 600)
        let right = PictureStrip(Array(repeating: screenshot, count: 4) + [panorama], width: 600, endsAtRight: true)
        XCTAssertEqual(right.frames[3].maxX, 600, "each row of yours in bubbles ends at the right")
    }

    func testAStripsRowsFillItsWidth() {
        let landscape = CGSize(width: 360, height: 270), portrait = CGSize(width: 225, height: 300)
        let pictures = [landscape, portrait, landscape, landscape, portrait]
        let strip = PictureStrip(pictures, width: 780)
        XCTAssertEqual(strip.frames.count, 5)
        XCTAssertEqual(strip.more, 0)
        let first = strip.frames.filter { $0.minY == 0 }
        XCTAssertEqual(first.count, 3)
        XCTAssertEqual(first.last?.maxX, 780)
        XCTAssertLessThan(first[0].height, 270)
        XCTAssertEqual(Set(first.map(\.height)).count, 1)
        for (a, b) in zip(first, first.dropFirst()) { XCTAssertEqual(b.minX - a.maxX, PictureStrip.spacing, accuracy: 1) }
        for (frame, size) in zip(strip.frames, pictures) {
            XCTAssertEqual(frame.width / frame.height, size.width / size.height, accuracy: 0.03, "in its own shape")
        }
        // The last row isn't stretched, and is as tall as the one above.
        XCTAssertEqual(strip.frames[4].height, first[0].height)
        XCTAssertLessThan(strip.frames[4].maxX, 780)
        XCTAssertEqual(strip.size.height, strip.frames[4].maxY)
    }

    /// A last picture that would be by itself goes on the row above, unless that makes it too short.
    func testTheLastPictureIsntLeftByItself() {
        let landscape = CGSize(width: 360, height: 270), wide = CGSize(width: 360, height: 203)
        func rows(_ picture: CGSize, _ count: Int, _ width: CGFloat) -> [Int] {
            let frames = PictureStrip(Array(repeating: picture, count: count), width: width).frames
            return Dictionary(grouping: frames, by: \.minY).sorted { $0.key < $1.key }.map(\.value.count)
        }
        XCTAssertEqual(rows(landscape, 3, 560), [3])
        XCTAssertEqual(PictureStrip(Array(repeating: landscape, count: 3), width: 560).size.width, 560)
        XCTAssertEqual(rows(landscape, 5, 560), [2, 3], "which shows them all")
        XCTAssertEqual(rows(landscape, 4, 560), [2, 2])
        XCTAssertEqual(rows(wide, 3, 560), [2, 1], "they'd be slivers")
        XCTAssertEqual(rows(landscape, 3, 420), [2, 1])
    }

    func testALongBurstStopsAtTwoRows() {
        let pictures = Array(repeating: CGSize(width: 360, height: 270), count: 14)
        let strip = PictureStrip(pictures, width: 780)
        XCTAssertEqual(Set(strip.frames.map(\.minY)).count, 2)
        // The tile stands for the picture in its place, and those after it.
        XCTAssertEqual(strip.frames.count - 1 + strip.more, 14)
        let all = PictureStrip(pictures, width: 780, showsAll: true)
        XCTAssertEqual(all.frames.count, 14)
        XCTAssertEqual(all.more, 0)
        XCTAssertEqual(PictureStrip(Array(pictures.prefix(5)), width: 780).more, 0, "no tile where all fit")
    }

    func testSmallPicturesArentEnlarged() {
        let strip = PictureStrip([CGSize(width: 64, height: 64), CGSize(width: 48, height: 48)], width: 500)
        XCTAssertEqual(strip.size.height, 64)
        XCTAssertEqual(PictureStrip([], width: 500).frames, [])
        XCTAssertEqual(PictureStrip([.zero, CGSize(width: 10, height: 0)], width: 500).frames.count, 2, "of no known size")
    }

    // MARK: Receipts

    func testABurstsReceiptsAreAllOfItsPictures() throws {
        let burst = PictureBurst(rows: [
            try picture("a") { $0.readers = [.init(id: "x", name: "X"), .init(id: "y", name: "Y")] },
            try picture("b") { $0.delivery = .sent; $0.readers = [.init(id: "z", name: "Z")] },
        ])
        let shown = try XCTUnwrap(burst.receiptMessage)
        XCTAssertEqual(shown.eventID, "b")
        XCTAssertEqual(shown.delivery, .sent)
        XCTAssertEqual(shown.readers.map(\.id), ["z", "x", "y"])
        XCTAssertEqual(shown.readers.map { $0.upTo != nil }, [false, true, true])
    }

    // MARK: The pointer

    func testTheActionsStayByTheirPicture() {
        XCTAssertEqual(ActionsAboveLayout.x(message: 40, actions: 200, room: 600), 0, "from a narrow picture's start")
        XCTAssertEqual(ActionsAboveLayout.x(message: 500, actions: 200, room: 600), 300, "at a wide one's end")
        XCTAssertEqual(ActionsAboveLayout.x(message: 40, actions: 200, room: 120), -80, "moved in from the row's end")
    }

    func testThePictureAtAPoint() {
        let pieces: [(member: String?, frame: CGRect)] = [
            ("words", CGRect(x: 100, y: 126, width: 60, height: 18)),
            ("p", CGRect(x: 100, y: 2, width: 90, height: 122)), ("q", CGRect(x: 194, y: 2, width: 90, height: 122)),
            (nil, CGRect(x: 288, y: 2, width: 90, height: 122)),
        ]
        func at(_ x: CGFloat, _ y: CGFloat = 60) -> String? { PicturePlaces.nearest(to: CGPoint(x: x, y: y), among: pieces) }
        XCTAssertEqual(at(120), "p")
        XCTAssertEqual(at(191), "p", "between two pictures")
        XCTAssertEqual(at(194), "q")
        XCTAssertNil(at(300), "on the tile for more pictures")
        XCTAssertNil(at(500), "beside the pictures")
        XCTAssertNil(at(20), "beside the pictures, by the name")
        XCTAssertEqual(at(120, 135), "words")
    }

    /// A row given another message or burst goes by that one's places alone, though the one it
    /// showed before is laid out once more on its way out.
    func testAReusedRowGoesByWhatItShowsNow() {
        let receipts = ReceiptPlacement()
        (receipts.item, receipts.layout, receipts.message) = ("a", .modern, "a")
        receipts.note("a", CGRect(x: 10, y: 0, width: 16, height: 16), of: "a", in: .modern)
        (receipts.item, receipts.message) = ("b", "b")
        receipts.note("b", CGRect(x: 20, y: 0, width: 16, height: 16), of: "b", in: .modern)
        receipts.note("a", CGRect(x: 30, y: 0, width: 16, height: 16), of: "a", in: .modern)
        XCTAssertEqual(receipts.laidOut?.id, "b")
        XCTAssertEqual(receipts.laidOut?.frame.minX, 20)

        let places = PicturePlaces()
        places.item = "b"
        places.expect([.init(id: "b", member: "b"), .init(id: "c", member: "c")], of: "b")
        places.note("b", CGRect(x: 0, y: 0, width: 50, height: 18))
        places.note("c", CGRect(x: 60, y: 0, width: 50, height: 18))
        places.expect([.init(id: "a", member: "a")], of: "a")
        let burst = PictureBurst(rows: [row("b"), row("c")])
        XCTAssertEqual(places.member(at: CGPoint(x: 70, y: 9), in: burst), "c")
    }

    /// In the table: each picture of a burst is found at its own place, and a jump to one knows its row.
    func testABurstInTheTable() throws {
        let rows = [try picture("a", starts: true), try picture("b"), try picture("c"), row("d", from: "alice", starts: true)]
        let items = PictureBurst.items(for: rows).map { item -> ConversationItem in
            switch item {
            case .burst(let burst): .pictures(burst, in: .modern)
            case .row(let row): .row(row)
            }
        }
        XCTAssertEqual(items.map(\.id), ["a", "d"])
        XCTAssertEqual(items.first?.rowIDs, ["a", "b", "c"])
        let controller = ConversationTableController()
        controller.alignsToBottom = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        controller.update(items: items, width: 500, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                          configuration: "", environment: EnvironmentValues()) { item in
            AnyView(StandInRow(item: item))
        }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let top = controller.frame(of: "a")?.minY ?? -1
        func at(_ x: CGFloat) -> String? { controller.message(at: NSPoint(x: x, y: top + 10), active: nil, bars: [:]) }
        XCTAssertEqual([at(50), at(150), at(250), at(450)], ["a", "b", "c", nil])
        XCTAssertEqual(controller.middleRow(among: ["c"])?.id, "c")
        XCTAssertEqual(controller.frame(of: "c")?.height, 20)
        XCTAssertTrue(controller.isFullyVisible("b"))
        // A bar over the row above is its picture's, wherever in the row that is.
        let bar = ["b": CGRect(x: 100, y: -28, width: 200, height: 32)]
        XCTAssertEqual(controller.message(at: NSPoint(x: 280, y: top - 5), active: "b", bars: bar), "b")
        controller.scrollView.removeFromSuperview()
    }

    /// Pictures 100 points wide each, 20 high, saying where they are as `PictureStripView`'s do.
    private struct StandInRow: View {
        let item: ConversationItem
        @Environment(\.picturePlaces) private var places

        var body: some View {
            let _ = places?.expect(item.rowIDs.map { .init(id: $0, member: $0) }, of: item.id)
            HStack(spacing: 0) {
                ForEach(item.rowIDs, id: \.self) { id in
                    Color.clear.frame(width: 100, height: 20)
                        .onGeometryChange(for: CGRect.self, of: { [places] proxy in
                            let frame = proxy.frame(in: .named(ConversationCell.space))
                            places?.note(id, frame)
                            return frame
                        }) { _ in }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 4)
        }
    }
}
