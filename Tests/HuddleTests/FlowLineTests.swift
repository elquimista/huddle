import AppKit
import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// The Flow layout: which messages share a line, where a strip's pictures go, and which message
/// of a line the pointer is on.
@MainActor
final class FlowLineTests: XCTestCase {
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

    /// Short, but too long for a quick answer, which would join another's line.
    private let noAnswer = "that sounds good to me"

    /// Each line's kind and rows, as "shared a b"; other rows by their ID.
    private func shape(_ rows: [TimelineRow], from first: Int = 0, lastOfLine: String? = nil,
                       standsAlone: (MessageRow) -> Bool = { _ in false }) -> [String] {
        FlowLine.items(for: rows, from: first, lastOfLine: lastOfLine, standsAlone: standsAlone).map { item in
            switch item {
            case .line(let line): "\(line.kind) " + line.rows.map(\.id).joined(separator: " ")
            case .row(let row): row.id
            }
        }
    }

    // MARK: Sharing a line

    func testShortMessagesOfOnePersonShareALine() {
        let long = String(repeating: "word ", count: 20)
        XCTAssertEqual(shape([
            row("a", starts: true), row("b"), row("c"),
            row("d", long), row("e"),
            row("f", noAnswer, from: "alice", starts: true), row("g", starts: true),
        ]), ["shared a b c", "single d", "shared e", "shared f g"])
        XCTAssertEqual(shape([row("a", starts: true), row("b", noAnswer, from: "alice", starts: true), row("c", noAnswer, starts: true)]),
                       ["shared a", "shared b", "shared c"])
    }

    func testWhatKeepsALineToItself() {
        let alone: [(String, (inout MessageRow) -> Void)] = [
            ("two lines", { $0.body = .text("one\ntwo") }),
            ("a list", { $0.html = "<ul><li>one</li></ul>" }),
            ("code", { $0.html = "<pre><code>x</code></pre>" }),
            ("two paragraphs", { $0.html = "<p>one</p><p>two</p>" }),
            ("not sent", { $0.sendState = .failed }),
            ("a file", { $0.body = .attachment(icon: "doc", name: "a.pdf") }),
            ("41 letters", { $0.body = .text(String(repeating: "a", count: 41)) }),
            ("21 wide letters", { $0.body = .text(String(repeating: "字", count: 21)) }),
        ]
        for (what, change) in alone {
            XCTAssertEqual(shape([row("a", starts: true), row("b", "ok", change), row("c")]),
                           ["shared a", "single b", "shared c"], what)
        }
        let together: [(String, (inout MessageRow) -> Void)] = [
            ("40 letters", { $0.body = .text(String(repeating: "a", count: 40)) }),
            ("bold", { $0.html = "<strong>ok</strong>" }),
            ("one paragraph", { $0.html = "<p>ok</p>" }),
            ("on its way", { $0.sendState = .sending }),
            ("deleted", { $0.body = .redacted }),
            ("pinned, edited", { $0.isPinned = true; $0.isEdited = true }),
            ("an ending newline", { $0.body = .text("ok\n") }),
        ]
        for (what, change) in together {
            XCTAssertEqual(shape([row("a", starts: true), row("b", "ok", change), row("c")]), ["shared a b c"], what)
        }
        XCTAssertEqual(shape([row("a", starts: true), row("b", "see x.org"), row("c")]) { $0.body == .text("see x.org") },
                       ["shared a", "single b", "shared c"], "a link with a preview")
    }

    // MARK: Quick answers

    func testQuickAnswersJoinTheLine() {
        XCTAssertEqual(shape([
            row("a", "lunch at 12:30?", starts: true), row("b", "the thai place"),
            row("c", "yes", from: "alice", starts: true), row("d", "in", from: "carol", starts: true),
            // Who's on the line already starts the next, going on from an answer as well.
            row("e", "I'll book it", starts: true), row("f", "perfect", from: "alice", starts: true),
            row("g", "for four?", from: "alice"), row("h", "or is Dan coming", from: "alice"), row("i", "yes", starts: true),
        ]), ["shared a b c d", "shared e f", "shared g h i"])
    }

    func testWhatIsNoQuickAnswer() {
        let apart: [(String, (inout MessageRow) -> Void)] = [
            ("21 letters", { $0.body = .text(String(repeating: "a", count: 21)) }),
            ("two minutes later", { $0.date += FlowLine.answersWithin }),
            ("a long name", { $0.senderName = String(repeating: "a", count: 21) }),
            ("a name others have", { $0.senderName = "alice (@alice:example.org)" }),
            ("two lines", { $0.body = .text("one\ntwo") }),
            ("an action", { $0.body = .emote("waves") }),
            ("deleted", { $0.body = .redacted }),
        ]
        for (what, change) in apart {
            XCTAssertEqual(shape([row("a", starts: true), row("b", "yes", from: "alice", starts: true, change)]),
                           ["shared a", "shared b"].map { what == "two lines" && $0.hasSuffix("b") ? "single b" : $0 }, what)
        }
        let joined: [(String, (inout MessageRow) -> Void)] = [
            ("20 letters", { $0.body = .text(String(repeating: "a", count: 20)) }),
            ("within two minutes", { $0.date += FlowLine.answersWithin - 1 }),
            ("a name of 20 letters", { $0.senderName = String(repeating: "a", count: 20) }),
            ("on its way", { $0.sendState = .sending }),
        ]
        for (what, change) in joined {
            XCTAssertEqual(shape([row("a", starts: true), row("b", "yes", from: "alice", starts: true, change)]), ["shared a b"], what)
        }
        let long = String(repeating: "word ", count: 20)
        XCTAssertEqual(shape([row("a", long, starts: true), row("b", "yes", from: "alice", starts: true)]),
                       ["single a", "shared b"], "a long message keeps its line")
        XCTAssertEqual(shape([row("a", starts: true), row("b", from: "alice", starts: true)], lastOfLine: "a"),
                       ["shared a", "shared b"], "a thread's first message")
    }

    /// Whoever answered and has more to say starts a line, with their name on it: the one named
    /// beside the line above is someone else.
    func testGoingOnFromAnAnswerIsNamed() throws {
        let long = "that's the one with the garden, isn't it?"
        let items = FlowLine.items(for: [
            row("a", starts: true), row("b", "yes", from: "alice", starts: true), row("c", long, from: "alice"),
            row("d", from: "alice"), row("e", "in", from: "carol", starts: true), try picture("p") { $0.sender = "@carol:example.org" },
        ])
        let lines = items.compactMap { item -> FlowLine? in if case .line(let line) = item { line } else { nil } }
        XCTAssertEqual(lines.map(\.id), ["a", "c", "d", "p"])
        XCTAssertEqual(lines.map(\.startsTurn), [true, true, false, true])
        XCTAssertEqual(lines.map(\.standsApart), [true, true, false, true])
        XCTAssertEqual(lines.map(\.answers), [["b"], [], ["e"], []])
    }

    /// Each step adds to the last line or starts the next: what's been read stays where it is.
    func testLinesOnlyGrowAtTheirEnd() {
        let people = ["bob", "alice", "carol"]
        var rows: [TimelineRow] = [], last = ""
        for index in 0..<60 {
            let sender = people[(index * index + index / 7) % 3]
            rows.append(row("\(index)", index % 9 == 0 ? String(repeating: "word ", count: 12) : "ok", from: sender, starts: sender != last))
            last = sender
        }
        var before: [String] = []
        for count in 1...rows.count {
            let now = shape(Array(rows.prefix(count)))
            XCTAssertEqual(now.dropLast(now.count == before.count ? 1 : 2), before.dropLast())
            if now.count > before.count, let last = before.last { XCTAssertEqual(now[now.count - 2], last) }
            before = now
        }
    }

    func testDatesTheNewLineAndNotices() {
        XCTAssertEqual(shape([
            TimelineRow(id: "monday", kind: .dateDivider(.now)),
            TimelineRow(id: "n1", kind: .notice("Dan joined")), TimelineRow(id: "n2", kind: .notice("Dan left")),
            row("a", starts: true), row("b"),
            TimelineRow(id: "new", kind: .readMarker),
            row("c", starts: true),
            TimelineRow(id: "n3", kind: .notice("Eve joined")),
        ]), ["monday", "notices n1 n2", "shared a b", "new", "shared c", "notices n3"])
    }

    /// A turn and a notice stand a little apart from what's above, but not from a date or the
    /// "New" line, which have space of their own.
    func testOnlyWhatFollowsALineStandsApart() {
        let rows = [
            TimelineRow(id: "monday", kind: .dateDivider(Date())),
            row("a", starts: true), row("long", String(repeating: "word ", count: 20)),
            row("b", from: "alice", starts: true),
            TimelineRow(id: "n1", kind: .notice("Dan joined")),
            TimelineRow(id: "new", kind: .readMarker),
            row("c", starts: true),
        ]
        let apart = { (first: Int) in
            FlowLine.items(for: rows, from: first).compactMap { item -> String? in
                guard case .line(let line) = item, line.standsApart else { return nil }
                return line.id
            }
        }
        XCTAssertEqual(apart(0), ["b", "n1"])
        // The same however far back the conversation is drawn, so a line's height doesn't change.
        XCTAssertEqual(apart(1), ["b", "n1"])
        XCTAssertEqual(apart(6), [])
    }

    /// A reaction beside a message's words doesn't make its line taller, so nothing moves as
    /// someone reacts; one with no room beside goes under them.
    func testReactionsBesideWordsTakeNoHeight() {
        func height(_ text: String, reacted: Bool, width: CGFloat) -> CGFloat {
            NSHostingView(rootView: WordsAndReactionsLayout {
                Text(text)
                if reacted {
                    Color.clear.frame(width: 40, height: 20)
                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4.5 }
                }
            }.frame(width: width, alignment: .leading)).fittingSize.height
        }
        let long = String(repeating: "word ", count: 24)
        XCTAssertGreaterThan(height("ok", reacted: false, width: 300), 0)
        XCTAssertEqual(height("ok", reacted: true, width: 300), height("ok", reacted: false, width: 300))
        XCTAssertGreaterThan(height("ok", reacted: true, width: 50), height("ok", reacted: false, width: 50))
        XCTAssertGreaterThan(height(long, reacted: true, width: 300), height("ok", reacted: false, width: 300))
    }

    /// The chip that adds a reaction comes as a message is pointed at: only where there's room, and
    /// moving nothing.
    func testOneMoreReactionMovesNothing() {
        final class Seen { var chip = CGRect.null }
        func shown(isPointedAt: Bool, width: CGFloat?) -> (size: CGSize, chip: CGRect) {
            let seen = Seen()
            let host = NSHostingView(rootView: WordsAndReactionsLayout {
                Color.clear.frame(width: 100, height: 18)
                Color.clear.frame(width: 40, height: 20)
                if isPointedAt {
                    Color.clear.frame(width: 30, height: 20)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("row")) }) { seen.chip = $0 }
                }
            }.fixedSize(horizontal: width == nil, vertical: true).frame(width: width, alignment: .leading).coordinateSpace(.named("row")))
            let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            return (host.fittingSize, seen.chip)
        }
        let roomy = shown(isPointedAt: true, width: 300)
        XCTAssertEqual(roomy.chip.minX, 150)
        XCTAssertEqual(roomy.size, shown(isPointedAt: false, width: 300).size)
        let middle = shown(isPointedAt: true, width: 150)
        XCTAssertLessThan(middle.chip.maxX, 0, "no room in the middle of a line")
        XCTAssertEqual(middle.size, shown(isPointedAt: false, width: 150).size)
        XCTAssertEqual(shown(isPointedAt: true, width: nil).size, shown(isPointedAt: false, width: nil).size, "nor counted as lines are filled")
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

    /// Drawn from the middle of a line, all of it is there; what's before it isn't.
    func testFromARowInTheMiddleOfALine() {
        let rows = [row("a", starts: true), row("b", noAnswer, from: "alice", starts: true), row("c", from: "alice"), row("d", from: "alice")]
        XCTAssertEqual(shape(rows, from: 0).count, 2)
        XCTAssertEqual(shape(rows, from: 1), ["shared b c d"])
        XCTAssertEqual(shape(rows, from: 3), ["shared b c d"])
        XCTAssertEqual(shape(rows, lastOfLine: "c"), ["shared a", "shared b c", "shared d"])
    }

    // MARK: Pictures

    func testPicturesInARowMakeAStrip() throws {
        XCTAssertEqual(shape([
            try picture("p", starts: true, caption: "the offsite"), try picture("q"), try picture("r") { $0.reactions = [.init(key: "👍", count: 1, isOwn: false)] },
            row("a"), try picture("s"),
            try picture("t", caption: "and this"), try picture("u"),
            try picture("v", isSticker: true), try picture("w", isSticker: true),
            try picture("x") { $0.sendState = .failed },
        ]), ["pictures p q r", "shared a", "single s", "pictures t u", "pictures v w", "single x"])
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
        XCTAssertEqual(shape(rows), ["single a", "shared b", "pictures c d e", "pictures f g", "single h", "single i",
                                     "pictures j k", "date", "single l"])
        func burst(_ id: String) -> String { FlowLine.burst(around: id, in: rows).compactMap(\.eventID).joined() }
        for item in FlowLine.items(for: rows) {
            guard case .line(let line) = item, line.kind != .shared else { continue }
            for row in line.rows { XCTAssertEqual(burst(row.id), line.rows.map(\.id).joined(), row.id) }
        }
        XCTAssertEqual(burst("gone"), "")
    }

    /// The other layouts have the same strips, and every other row by itself.
    func testOtherLayoutsHaveTheStripsToo() throws {
        let rows = [
            row("a", starts: true), row("b"),
            try picture("c"), try picture("d"), try picture("e"),
            try picture("f", caption: "look"), try picture("g"),
            try picture("h", starts: true), row("i"), try picture("j"),
            TimelineRow(id: "date", kind: .dateDivider(Date(timeIntervalSince1970: 0))),
            try picture("k", starts: true), try picture("l"),
        ]
        func shape(from first: Int = 0, lastOfLine: String? = nil) -> [String] {
            FlowLine.itemsWithPicturesTogether(rows, from: first, lastOfLine: lastOfLine).map { item in
                switch item {
                case .line(let line): "\(line.kind) " + line.rows.map(\.id).joined(separator: " ")
                case .row(let row): row.id
                }
            }
        }
        XCTAssertEqual(shape(), ["a", "b", "pictures c d e", "pictures f g", "h", "i", "j", "date", "pictures k l"])
        XCTAssertEqual(shape(from: 4), ["pictures c d e", "pictures f g", "h", "i", "j", "date", "pictures k l"],
                       "a strip the first one drawn is in is whole")
        XCTAssertEqual(shape(from: 11), ["pictures k l"])
        XCTAssertEqual(shape(from: 11, lastOfLine: "k"), ["k", "l"], "a thread's first message is by itself")
        XCTAssertEqual(shape(from: rows.count), [])
        let strips = FlowLine.items(for: rows).filter { if case .line(let line) = $0 { line.kind == .pictures } else { false } }
        let same = FlowLine.itemsWithPicturesTogether(rows).filter { if case .line = $0 { true } else { false } }
        XCTAssertEqual(strips.map(Self.ids), same.map(Self.ids), "as Flow has them")
    }

    private static func ids(_ item: FlowLine.Item) -> [String] {
        switch item {
        case .line(let line): line.rows.map(\.id)
        case .row(let row): [row.id]
        }
    }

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

    func testALinesReceiptsAreAllOfItsMessages() throws {
        let line = FlowLine(kind: .shared, rows: [
            row("a", "one") { $0.readers = [.init(id: "x", name: "X"), .init(id: "y", name: "Y")] },
            row("b", "two") { $0.delivery = .sent; $0.readers = [.init(id: "z", name: "Z")] },
        ])
        let shown = try XCTUnwrap(line.receiptMessage)
        XCTAssertEqual(shown.eventID, "b")
        XCTAssertEqual(shown.delivery, .sent)
        XCTAssertEqual(shown.readers.map(\.id), ["z", "x", "y"])
        XCTAssertEqual(shown.readers.map(\.upTo), [nil, "“one”", "“one”"])
        XCTAssertNil(FlowLine(kind: .notices, rows: [TimelineRow(id: "n", kind: .notice("Dan joined"))]).receiptMessage)
    }

    func testAnAnsweredMessageKeepsItsTicks() throws {
        let line = FlowLine(kind: .shared, rows: [
            row("a", "lunch?", from: "me") { $0.isOwn = true; $0.delivery = .read; $0.readDate = Date(timeIntervalSince1970: 9) },
            row("b", "yes", from: "alice"),
        ])
        let shown = try XCTUnwrap(line.receiptMessage)
        XCTAssertEqual(shown.eventID, "b")
        XCTAssertEqual(shown.delivery, .read)
        XCTAssertEqual(shown.readDate, Date(timeIntervalSince1970: 9))
    }

    // MARK: Lines

    func testMessagesWrapWhole() {
        func member(_ width: CGFloat, baseline: CGFloat = 14, height: CGFloat = 18) -> SharedLineLayout.Member {
            .init(width: width, height: height, baseline: baseline)
        }
        let rows = SharedLineLayout.rows(of: [member(100), member(90), member(100), member(300), member(20, baseline: 32, height: 40)], width: 300)
        XCTAssertEqual(rows.map(\.members), [[0, 1], [2], [3], [4]])
        XCTAssertEqual(rows.map(\.height), [18, 18, 18, 40])
        // An answer stands further off, where it's on the same line.
        var answer = member(100)
        answer.space = 16
        XCTAssertEqual(SharedLineLayout.rows(of: [member(180), answer], width: 296).map(\.members), [[0, 1]])
        XCTAssertEqual(SharedLineLayout.rows(of: [member(180), answer], width: 295).map(\.members), [[0], [1]])
        // Large emoji and words stand on one line of letters.
        let mixed = SharedLineLayout.rows(of: [member(50), member(50, baseline: 32, height: 40)], width: 300)
        XCTAssertEqual(mixed.map(\.ascent), [32])
        XCTAssertEqual(mixed.map(\.height), [40])
    }

    /// Each line of messages has a time: its first message's, or that of the one pointed at.
    func testEachLineHasATime() {
        final class Frames { var times: [Int: CGRect] = [:] }
        func shown(pointedAt: Int?) -> [Int: CGRect] {
            let frames = Frames()
            let layout = SharedLineLayout(times: .init(lead: 60, width: 50, pointedAt: pointedAt)) {
                ForEach(0..<4, id: \.self) { index in
                    if index > 0 { FlowDivider() }
                    FlowTime(written: "\(index):00")
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("row")) }) { frames.times[index] = $0 }
                    Color.clear.frame(width: 100, height: 18)
                }
            }
            let host = NSHostingView(rootView: layout.padding(.leading, 60).frame(width: 310).coordinateSpace(.named("row")))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 310, height: 60), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            return frames.times.filter { $0.value.width > 0 }
        }
        // Two lines of two.
        let times = shown(pointedAt: nil)
        XCTAssertEqual(times.keys.sorted(), [0, 2])
        XCTAssertEqual(times[0]?.minX, 0)
        XCTAssertEqual(times[0]?.width, 50)
        XCTAssertEqual((times[2]?.minY ?? 0) - (times[0]?.minY ?? 0), 18)
        XCTAssertEqual(shown(pointedAt: 1).keys.sorted(), [1, 2])
        XCTAssertEqual(shown(pointedAt: 3).keys.sorted(), [0, 3])
    }

    /// Each line after the first has its first message's name beside it: in the column of names,
    /// or, an answer's own, hung out into it, so that its words start where all lines' do.
    func testEachLineHasAName() {
        var answer = SharedLineLayout.Member(width: 120, height: 18, baseline: 14)
        answer.space = 16
        answer.hang = 45
        let words = SharedLineLayout.Member(width: 180, height: 18, baseline: 14)
        XCTAssertEqual(SharedLineLayout.rows(of: [words, answer, words], width: 270).map(\.members), [[0], [1, 2]],
                       "only the answer's words take room on a line it starts")
        XCTAssertEqual(SharedLineLayout.rows(of: [words, answer, words], width: 260).map(\.members), [[0], [1], [2]])

        final class Frames { var names: [Int: CGRect] = [:], messages: [Int: CGRect] = [:] }
        /// Three messages, a line for each, the last an answer whose name takes this much.
        func shown(hang: CGFloat) -> Frames {
            let frames = Frames()
            let layout = SharedLineLayout(times: .init(lead: 110, width: 50), names: 40) {
                ForEach(0..<3, id: \.self) { index in
                    if index > 0 { FlowDivider(isBeforeAnswer: index == 2) }
                    FlowTime(written: "9:41")
                    Color.clear.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("row")) }) { frames.names[index] = $0 }
                    Color.clear.frame(width: 150, height: 18)
                        .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("row")) }) { frames.messages[index] = $0 }
                        .layoutValue(key: SharedLineLayout.Hang.self, value: index == 2 ? hang : 0)
                }
            }
            let host = NSHostingView(rootView: layout.padding(.leading, 110).frame(width: 310).coordinateSpace(.named("row")))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 310, height: 60), styleMask: [.titled],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            frames.names = frames.names.filter { $0.value.width > 0 }
            return frames
        }
        let fits = shown(hang: 45)
        XCTAssertEqual(fits.names.keys.sorted(), [1], "the first line's is beside the whole, the answer's its own")
        XCTAssertEqual(fits.names[1]?.width, 40)
        XCTAssertEqual(fits.names[1]?.maxX, 110 - (FlowColumns.gap - FlowColumns.inset), "right before the words")
        XCTAssertEqual(fits.messages[1]?.minX, 110)
        XCTAssertEqual(fits.messages[2]?.minX, 65)
        XCTAssertEqual(shown(hang: 60).messages[2]?.minX, 110, "wider than the column, it stays before the words")
    }

    /// The room an answer's name is given is what it takes, colon and all.
    func testTheRoomForAnAnswersName() {
        for name in ["Al", "Bob", "Carol", "Wilhelmina W."] {
            let label = HStack(spacing: 0) { Text(name); Text(verbatim: ":") }.fontWeight(.semibold).fixedSize()
            let width = NSHostingView(rootView: label).fittingSize.width
            XCTAssertEqual(NameColumnFit.answerWidth(of: name), width, accuracy: 1.5, name)
        }
    }

    func testTheActionsStayByTheirMessage() {
        XCTAssertEqual(FlowActionsLayout.x(message: 40, actions: 200, room: 600), 0, "from a short message's start")
        XCTAssertEqual(FlowActionsLayout.x(message: 500, actions: 200, room: 600), 300, "at a long one's end")
        XCTAssertEqual(FlowActionsLayout.x(message: 40, actions: 200, room: 120), -80, "moved in from the line's end")
    }

    func testTheNearestMessage() {
        let pieces: [(member: String?, frame: CGRect)] = [
            ("a", CGRect(x: 100, y: 2, width: 50, height: 18)), ("b", CGRect(x: 160, y: 2, width: 240, height: 18)),
            ("c", CGRect(x: 100, y: 20, width: 300, height: 18)), (nil, CGRect(x: 100, y: 40, width: 60, height: 60)),
        ]
        func at(_ x: CGFloat, _ y: CGFloat) -> String? { FlowPlaces.nearest(to: CGPoint(x: x, y: y), among: pieces) }
        XCTAssertEqual(at(120, 10), "a")
        XCTAssertEqual(at(153, 10), "a")
        XCTAssertEqual(at(157, 10), "b")
        XCTAssertEqual(at(20, 10), "a", "by the name")
        XCTAssertEqual(at(700, 10), "b", "by the time")
        XCTAssertEqual(at(700, 30), "c")
        XCTAssertNil(at(120, 60), "on the tile for more pictures")
        let pictures: [(member: String?, frame: CGRect)] = [
            ("p", CGRect(x: 100, y: 2, width: 90, height: 122)), ("q", CGRect(x: 194, y: 2, width: 90, height: 122)),
        ]
        func on(_ x: CGFloat) -> String? { FlowPlaces.nearest(to: CGPoint(x: x, y: 60), among: pictures, within: PictureStrip.spacing) }
        XCTAssertEqual(on(191), "p", "between two pictures")
        XCTAssertEqual(on(194), "q")
        XCTAssertNil(on(400), "beside the pictures")
        XCTAssertNil(on(20), "beside the pictures, by the name")
    }

    /// A row given another message or line goes by that one's places alone, though the one it
    /// showed before is laid out once more on its way out.
    func testAReusedRowGoesByWhatItShowsNow() {
        let receipts = ReceiptPlacement()
        receipts.item = "a"
        receipts.note("a", CGRect(x: 10, y: 0, width: 16, height: 16))
        receipts.item = "b"
        receipts.note("b", CGRect(x: 20, y: 0, width: 16, height: 16))
        receipts.note("a", CGRect(x: 30, y: 0, width: 16, height: 16))
        XCTAssertEqual(receipts.laidOut?.id, "b")
        XCTAssertEqual(receipts.laidOut?.frame.minX, 20)

        let places = FlowPlaces()
        places.item = "b"
        places.expect([.init(id: "b", member: "b"), .init(id: "c", member: "c")], of: "b")
        places.note("b", CGRect(x: 0, y: 0, width: 50, height: 18))
        places.note("c", CGRect(x: 60, y: 0, width: 50, height: 18))
        places.expect([.init(id: "a", member: "a")], of: "a")
        let line = FlowLine(kind: .shared, rows: [row("b"), row("c")])
        XCTAssertEqual(places.member(at: CGPoint(x: 70, y: 9), in: line), "c")
    }

    /// In the table: each message of a line is found at its own place, and a jump to one knows its line.
    func testALineInTheTable() {
        let rows = [row("a", "first", starts: true), row("b", "second"), row("c", "third"), row("d", noAnswer, from: "alice", starts: true)]
        let items = FlowLine.items(for: rows).map { item -> ConversationItem in
            switch item {
            case .line(let line): .line(line)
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
            AnyView(StandInLine(item: item))
        }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))

        let top = controller.frame(of: "a")?.minY ?? -1
        func at(_ x: CGFloat) -> String? { controller.message(at: NSPoint(x: x, y: top + 10), active: nil, bars: [:]) }
        XCTAssertEqual([at(50), at(150), at(250), at(450)], ["a", "b", "c", "c"])
        XCTAssertEqual(controller.middleRow(among: ["c"])?.id, "c")
        XCTAssertEqual(controller.frame(of: "c")?.height, 20)
        XCTAssertTrue(controller.isFullyVisible("b"))
        // A bar over the row above is its message's, wherever on the line that is.
        let bar = ["b": CGRect(x: 100, y: -28, width: 200, height: 32)]
        XCTAssertEqual(controller.message(at: NSPoint(x: 280, y: top - 5), active: "b", bars: bar), "b")
        controller.scrollView.removeFromSuperview()
    }

    /// Older messages loaded above may have quick answers fall on other lines, all the way down:
    /// the one in the middle of the view stays there.
    func testOlderMessagesThatRegroupAnswersKeepThePlace() throws {
        // Two people taking turns; the first of all has bob on the lines alice starts without it.
        let all = (0..<121).map { row("\($0)", from: $0 % 2 == 0 ? "bob" : "alice", starts: true) }
        func items(_ rows: [TimelineRow]) -> [ConversationItem] {
            FlowLine.items(for: rows).map { item in
                switch item {
                case .line(let line): .line(line)
                case .row(let row): .row(row)
                }
            }
        }
        let controller = ConversationTableController()
        controller.followsNewest = false
        controller.estimate = { _, _ in 28 }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        func show(_ rows: [TimelineRow]) {
            controller.update(items: items(rows), width: 500, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                              configuration: "", environment: EnvironmentValues()) { item in
                AnyView(StandInLine(item: item))
            }
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        show(Array(all[21...]))
        XCTAssertEqual(controller.items.first?.rowIDs, ["21", "22"])
        let clip = controller.scrollView.contentView
        clip.scroll(to: NSPoint(x: 0, y: 300))
        controller.scrollView.reflectScrolledClipView(clip)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let middle = try XCTUnwrap(controller.middleRow())

        show(all)
        XCTAssertEqual(controller.items.first?.rowIDs, ["0", "1"])
        XCTAssertEqual(try XCTUnwrap(controller.frame(of: middle.id)).minY, middle.top, accuracy: 5, "on another line, at the same height")
        controller.scrollView.removeFromSuperview()
    }

    /// Messages 100 points wide each, 20 high, saying where they are as `FlowLineView`'s do.
    private struct StandInLine: View {
        let item: ConversationItem
        @Environment(\.flowPlaces) private var places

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
