import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// The IRC layout's rows: what goes beside a message's words, and where.
@MainActor
final class IRCColumnsTests: XCTestCase {
    private typealias Beside = BesideWordsLayout

    /// Where each part was laid out, in the row.
    private final class Seen {
        var words = CGRect.null, chips = CGRect.null, quote = CGRect.null
    }

    private func laidOut(_ text: String, chips: CGFloat? = nil, extra: CGFloat = 0, quote: CGFloat? = nil,
                         picture: CGSize? = nil, yours: Bool = false, widest: CGFloat = .infinity,
                         all: CGFloat = .infinity, atEnd: Bool = false, lastLine: CGFloat? = nil, width: CGFloat) -> (size: CGSize, seen: Seen) {
        let seen = Seen()
        func note(_ key: ReferenceWritableKeyPath<Seen, CGRect>) -> some ViewModifier { Note(seen: seen, key: key) }
        let host = NSHostingView(rootView: Beside(chipsBeside: picture == nil, chipsAtEnd: atEnd, endsAtRight: yours, widestWords: widest, widest: all) {
            Group {
                if let picture { Color.clear.frame(width: picture.width, height: picture.height) } else { Text(text) }
            }
            .modifier(note(\.words))
            .layoutValue(key: Beside.LastLineWidth.self, value: lastLine)
            if let chips {
                Color.clear.frame(width: chips + extra, height: 20)
                    .modifier(note(\.chips))
                    .layoutValue(key: Beside.PartKey.self, value: .chips)
                    .layoutValue(key: Beside.ExtraWidth.self, value: extra)
            }
            if let quote {
                Color.clear.frame(minWidth: 40, idealWidth: quote, maxWidth: .infinity).frame(height: 18)
                    .modifier(note(\.quote))
                    .layoutValue(key: Beside.PartKey.self, value: .quote)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: width, alignment: yours ? .trailing : .leading)
        .coordinateSpace(.named("row")))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        return (host.fittingSize, seen)
    }

    private struct Note: ViewModifier {
        let seen: Seen
        let key: ReferenceWritableKeyPath<Seen, CGRect>
        func body(content: Content) -> some View {
            content.onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("row")) }) { seen[keyPath: key] = $0 }
        }
    }

    private let long = String(repeating: "word ", count: 40)

    /// Neither reactions nor what it answers make a short message taller.
    func testWhatGoesBesideShortWordsTakesNoHeight() {
        let plain = laidOut("that's my boat!", width: 600)
        let full = laidOut("that's my boat!", chips: 60, quote: 80, width: 600)
        XCTAssertGreaterThan(plain.size.height, 0)
        XCTAssertEqual(full.size.height, plain.size.height)
        XCTAssertEqual(full.seen.chips.minX, full.seen.words.maxX + Beside.gap, accuracy: 1)
        XCTAssertEqual(full.seen.quote.minX, full.seen.chips.maxX + Beside.gap, accuracy: 1, "right after them")
        XCTAssertEqual(full.seen.quote.width, 80, accuracy: 0.5)
        // Level with the words, on either side of them.
        XCTAssertEqual(full.seen.chips.midY, full.seen.words.midY, accuracy: 1)
        XCTAssertEqual(full.seen.quote.midY, full.seen.words.midY, accuracy: 1)
    }

    /// Yours: the same the other way round, from the right end.
    func testYoursAreMirrored() {
        let theirs = laidOut("that's my boat!", chips: 60, quote: 80, width: 600).seen
        let yours = laidOut("that's my boat!", chips: 60, quote: 80, yours: true, width: 600).seen
        XCTAssertEqual(yours.words.maxX, 600, accuracy: 0.5)
        for (one, other) in [(theirs.words, yours.words), (theirs.chips, yours.chips), (theirs.quote, yours.quote)] {
            XCTAssertEqual(other.maxX, 600 - one.minX, accuracy: 1)
            XCTAssertEqual(other.width, one.width, accuracy: 1)
            XCTAssertEqual(other.minY, one.minY, accuracy: 0.5)
        }
        // A long one keeps to its side, its reactions under it, there too.
        let long = laidOut(long, chips: 60, yours: true, widest: 360, width: 600).seen
        XCTAssertEqual(long.words.maxX, 600, accuracy: 0.5)
        XCTAssertGreaterThan(long.words.minX, 239)
        XCTAssertEqual(long.chips.maxX, long.words.minX - Beside.gap, accuracy: 1)
    }

    /// Yours don't reach under others' times and names, nor, but for blocks of code, across a wide window.
    func testYoursStopShortOfTheOtherSide() {
        let names: CGFloat = 40, theirs = IRCColumns.words(names: names)
        let side = IRCSide(isAtRight: true, names: names, ownNames: 70, ownAtLeft: false)
        XCTAssertEqual(side.names, 70)
        func widths(in room: CGFloat) -> [CGFloat] {
            [side.widestWords(in: room), side.widestPictures(in: room), side.widest(in: room)]
        }
        XCTAssertEqual(widths(in: 1500), [900, 900, 1500 - theirs])
        XCTAssertEqual(widths(in: 730), [438, 560, 730 - theirs])
        XCTAssertEqual(widths(in: 500), [330, 500 - theirs, 500 - theirs])
        XCTAssertEqual(widths(in: 400), Array(repeating: 400 - theirs, count: 3), "in a narrow one")
        XCTAssertEqual(widths(in: 260), [200, 200, 200], "but not tiny")
        XCTAssertEqual(widths(in: 185), [145, 145, 145], "still short of the row's start")
        XCTAssertEqual(widths(in: 120), [100, 100, 100])
    }

    /// Nor do others' reach under your name and times: they stop where your words do, on every row.
    func testTheirsStopShortOfYourName() {
        let theirs = IRCSide(isAtRight: false, names: 70, ownNames: 40, ownAtLeft: false)
        let yours = IRCSide(isAtRight: true, names: 70, ownNames: 40, ownAtLeft: false)
        func widths(in room: CGFloat) -> [CGFloat] {
            [theirs.widestWords(in: room), theirs.widestPictures(in: room), theirs.widest(in: room)]
        }
        for row: CGFloat in [1700, 900, 600] {
            let room = row - IRCColumns.words(names: theirs.names), end = row - IRCColumns.words(names: yours.names)
            XCTAssertEqual(widths(in: room), Array(repeating: end - IRCColumns.words(names: theirs.names), count: 3))
        }
        XCTAssertEqual(widths(in: 260), [200, 200, 200], "in a narrow window, wide enough to read comes first")
        XCTAssertEqual(widths(in: 164), [164, 164, 164])
        // Nobody across: all of it.
        for isOwn in [true, false] {
            let side = IRCSide(isAtRight: false, names: 70, ownNames: isOwn ? 40 : 90, ownAtLeft: true)
            XCTAssertEqual(side.widestWords(in: 1500), 1500)
            XCTAssertEqual(side.widestPictures(in: 1500), 1500)
        }
    }

    /// With reactions beside them too, words go no further than they may; the reactions go under them.
    func testWhatGoesBesideTheWordsStopsWithThem() {
        let all = laidOut("that's my boat!", chips: 60, all: 130, width: 600)
        XCTAssertEqual(all.seen.chips.minX, 0, accuracy: 0.5)
        XCTAssertGreaterThan(all.seen.chips.minY, all.seen.words.maxY)
        XCTAssertLessThanOrEqual(laidOut(long, chips: 60, quote: 300, all: 400, width: 600).size.width, 600)
        let quoted = laidOut("that's my boat!", quote: 300, all: 300, width: 600).seen
        XCTAssertLessThanOrEqual(quoted.quote.maxX, 300.5)
    }

    /// Where all messages are at the left: reactions at the row's end, wherever the words stop.
    func testReactionsAtTheEnd() {
        let plain = laidOut("ok", width: 600)
        for text in ["ok", "that's my boat!"] {
            let row = laidOut(text, chips: 60, atEnd: true, width: 600)
            XCTAssertEqual(row.seen.chips.maxX, 600, accuracy: 0.5)
            XCTAssertEqual(row.seen.words.minX, 0, accuracy: 0.5)
            XCTAssertEqual(row.seen.chips.midY, row.seen.words.midY, accuracy: 1)
            XCTAssertEqual(row.size.height, plain.size.height)
        }
        // What it answers stays by its words.
        let quoted = laidOut("ok", chips: 60, quote: 80, atEnd: true, width: 600).seen
        XCTAssertEqual(quoted.quote.minX, quoted.words.maxX + Beside.gap, accuracy: 1)
        XCTAssertEqual(quoted.chips.maxX, 600, accuracy: 0.5)
        // Long words make room, the reactions level with their last line.
        let wrapped = laidOut(long, chips: 60, atEnd: true, width: 600).seen
        XCTAssertLessThanOrEqual(wrapped.words.maxX, 600 - 60 - Beside.gap + 0.5)
        XCTAssertEqual(wrapped.chips.maxX, 600, accuracy: 0.5)
        XCTAssertLessThan(abs(wrapped.chips.maxY - wrapped.words.maxY), 5)
        // Not where the last line is a button: it has room for them.
        let cut = laidOut(long, chips: 60, atEnd: true, lastLine: 150, width: 600).seen
        XCTAssertEqual(cut.words, laidOut(long, width: 600).seen.words)
        XCTAssertEqual(cut.chips.maxX, 600, accuracy: 0.5)
        XCTAssertLessThan(abs(cut.chips.maxY - cut.words.maxY), 5)
        // A lot of them, or little room: under the words, still at the end.
        let many = laidOut(long, chips: 400, atEnd: true, width: 600).seen
        XCTAssertGreaterThan(many.words.width, 500)
        XCTAssertGreaterThanOrEqual(many.chips.minY, many.words.maxY)
        XCTAssertEqual(many.chips.maxX, 600, accuracy: 0.5)
    }

    /// Beside a picture, at its foot; under one there's no room beside.
    func testReactionsAtTheEndOfAPicture() {
        let beside = laidOut("", chips: 60, picture: CGSize(width: 300, height: 200), atEnd: true, width: 600)
        XCTAssertEqual(beside.seen.chips.maxX, 600, accuracy: 0.5)
        XCTAssertEqual(beside.seen.chips.maxY, 200, accuracy: 0.5)
        XCTAssertEqual(beside.size.height, 200, accuracy: 0.5)
        let under = laidOut("", chips: 60, picture: CGSize(width: 560, height: 200), atEnd: true, width: 600)
        XCTAssertEqual(under.seen.words.width, 560, accuracy: 0.5, "no smaller for them")
        XCTAssertEqual(under.seen.chips.minY, 200 + Beside.lineGap, accuracy: 0.5)
        XCTAssertEqual(under.seen.chips.maxX, 600, accuracy: 0.5)
    }

    /// The chips of yours: each row up to the words, the one that adds a reaction before the rest.
    func testChipsFromTheRight() {
        let chips: [(width: CGFloat, isExtra: Bool)] = [(40, false), (50, false), (30, true)]
        let one = ChipRows.places(chips, width: 200)
        XCTAssertEqual(ChipRows.fromRight(one.places, chips, width: one.size.width).map { $0?.x }, [33, 76, 0])
        // Without the extra, those there are stay where they were, from the right.
        let without = ChipRows.places(Array(chips.dropLast()), width: 200)
        XCTAssertEqual(ChipRows.fromRight(without.places, Array(chips.dropLast()), width: without.size.width).map { $0?.x }, [0, 43])
        // In two rows, the shorter one up to the words as well.
        let two = ChipRows.places(chips, width: 95)
        XCTAssertEqual(ChipRows.fromRight(two.places, chips, width: two.size.width).map { $0?.x }, [0, 43, nil])
        let narrow = ChipRows.places(chips, width: 60)
        XCTAssertEqual(narrow.places.map { $0?.y }, [0, 23, nil])
        XCTAssertEqual(ChipRows.fromRight(narrow.places, chips, width: narrow.size.width).map { $0?.x }, [10, 0, nil])
    }

    /// Reactions go under words that fill the line; what's answered stays on the first.
    func testLongWords() {
        let plain = laidOut(long, width: 600)
        let reacted = laidOut(long, chips: 60, width: 600)
        XCTAssertEqual(reacted.size.height, plain.size.height + Beside.lineGap + 20, accuracy: 1)
        XCTAssertEqual(reacted.seen.chips.minX, 0)
        let answer = laidOut(long, quote: 280, width: 600)
        XCTAssertEqual(answer.seen.quote.width, Beside.shortestQuote, accuracy: 1, "cut short")
        XCTAssertLessThanOrEqual(answer.seen.words.maxX + Beside.gap, answer.seen.quote.minX + 0.5)
        XCTAssertLessThan(answer.seen.quote.midY, 14, "level with the first line")
    }

    /// In a column too narrow for both, what's answered goes over the words.
    func testNoRoomForBoth() {
        let narrow = laidOut(long, quote: 280, width: 240)
        XCTAssertEqual(narrow.seen.quote.minY, 0)
        XCTAssertEqual(narrow.seen.quote.width, 240, accuracy: 0.5)
        XCTAssertGreaterThanOrEqual(narrow.seen.words.minY, narrow.seen.quote.maxY)
        XCTAssertGreaterThan(narrow.seen.words.width, 200)
    }

    /// The room kept for the chip that adds a reaction puts none of the rest elsewhere, where there's
    /// none to spare.
    func testRoomForAnotherReaction() {
        for width in [600, 175] as [CGFloat] {
            let without = laidOut("that's my boat!", chips: 60, width: width)
            let with = laidOut("that's my boat!", chips: 60, extra: 33, width: width)
            XCTAssertEqual(with.size, without.size)
            XCTAssertEqual(with.seen.chips.minX, without.seen.chips.minX)
            XCTAssertEqual(with.seen.chips.minY, without.seen.chips.minY)
        }
    }

    /// Beside a picture there's only what it answers, level with its top; its reactions go under it.
    func testBesideAPicture() {
        let picture = CGSize(width: 300, height: 200)
        let row = laidOut("", chips: 60, quote: 80, picture: picture, width: 600)
        XCTAssertEqual(row.size.height, 200 + Beside.lineGap + 20)
        XCTAssertEqual(row.seen.quote.minX, 300 + Beside.gap, accuracy: 0.5)
        XCTAssertEqual(row.seen.quote.minY, 3)
        XCTAssertEqual(laidOut("", quote: 80, picture: picture, width: 340).seen.words.minY, 18 + Beside.lineGap, "no room beside it")
    }

    /// The quoted picture, enlarged: in its own shape, no larger than it is, under the small one,
    /// and on the screen.
    func testWhereAnEnlargedPictureGoes() {
        XCTAssertEqual(PicturePeek.size(of: CGSize(width: 2600, height: 1300)), CGSize(width: 260, height: 130))
        XCTAssertEqual(PicturePeek.size(of: CGSize(width: 1000, height: 2200)), CGSize(width: 100, height: 220))
        XCTAssertEqual(PicturePeek.size(of: CGSize(width: 100, height: 80)), CGSize(width: 100, height: 80))
        XCTAssertEqual(PicturePeek.size(of: .zero), CGSize(width: 180, height: 135))
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800), size = CGSize(width: 260, height: 200)
        XCTAssertEqual(PicturePeek.frame(under: CGRect(x: 700, y: 500, width: 80, height: 18), size: size, on: screen),
                       CGRect(x: 520, y: 296, width: 260, height: 200))
        XCTAssertEqual(PicturePeek.frame(under: CGRect(x: 700, y: 100, width: 80, height: 18), size: size, on: screen).minY, 122,
                       "over it, near the screen's foot")
        XCTAssertEqual(PicturePeek.frame(under: CGRect(x: 20, y: 500, width: 80, height: 18), size: size, on: screen).minX, 4)
    }

    /// Beside pictures, a quoted picture needs only its own width; words, and one hidden on this
    /// Mac (which is named instead), as much as words are cut to.
    func testHowLittleAQuoteNeeds() throws {
        func quote(_ body: MessageRow.Body, of sender: String = "Bob") throws -> ReplyPreview {
            try XCTUnwrap(ReplyPreview(replyingTo: MessageRow(itemID: .eventId(eventId: "$1"), sender: "@bob:example.org",
                                                              senderName: sender, isOwn: false, date: Date(), body: body)))
        }
        let source = try MediaSource.fromUrl(url: "mxc://example.org/1")
        let info = ImageInfo(height: 600, width: 800, mimetype: "image/png", size: 1, thumbnailInfo: nil,
                             thumbnailSource: nil, blurhash: nil, isAnimated: nil)
        let image = ImageAttachment(ImageMessageContent(filename: "road.png", caption: nil, formattedCaption: nil,
                                                        source: source, info: info))
        let words = try quote(.text("I talked to the bakery"))
        XCTAssertNil(words.image)
        XCTAssertEqual(ReplyAside.leastWidth(for: words, isPictureHidden: false), Beside.shortestQuote)
        let picture = try quote(.image(image))
        XCTAssertEqual(picture.image, image)
        let least = ReplyAside.leastWidth(for: picture, isPictureHidden: false)
        XCTAssertGreaterThan(least, ReplyAside.pictureSize.width + 20)
        XCTAssertLessThan(least, 90)
        XCTAssertEqual(ReplyAside.leastWidth(for: picture, isPictureHidden: true), Beside.shortestQuote)
        // A long name is cut short rather than taking the picture's place.
        XCTAssertEqual(ReplyAside.leastWidth(for: try quote(.image(image), of: "Wilhelmina van der Berg"), isPictureHidden: false),
                       Beside.shortestQuote)
    }
}
