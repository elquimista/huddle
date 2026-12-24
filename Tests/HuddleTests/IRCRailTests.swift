import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// The IRC layout's rows: what goes beside a message's words, and where.
@MainActor
final class IRCRailTests: XCTestCase {
    private typealias Beside = BesideWordsLayout

    /// Where each part was laid out, in the row.
    private final class Seen {
        var words = CGRect.null, chips = CGRect.null, quote = CGRect.null
    }

    private func laidOut(_ text: String, chips: CGFloat? = nil, extra: CGFloat = 0, quote: CGFloat? = nil,
                         picture: CGSize? = nil, width: CGFloat) -> (size: CGSize, seen: Seen) {
        let seen = Seen()
        func note(_ key: ReferenceWritableKeyPath<Seen, CGRect>) -> some ViewModifier { Note(seen: seen, key: key) }
        let host = NSHostingView(rootView: Beside(chipsBeside: picture == nil) {
            Group {
                if let picture { Color.clear.frame(width: picture.width, height: picture.height) } else { Text(text) }
            }
            .modifier(note(\.words))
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
        .frame(width: width, alignment: .leading)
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
        XCTAssertEqual(full.seen.quote.maxX, 600, accuracy: 0.5, "at the right end")
        XCTAssertEqual(full.seen.quote.width, 80, accuracy: 0.5)
        // Level with the words, on either side of them.
        XCTAssertEqual(full.seen.chips.midY, full.seen.words.midY, accuracy: 1)
        XCTAssertEqual(full.seen.quote.midY, full.seen.words.midY, accuracy: 1)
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

    /// The chip that adds a reaction moves nothing as it comes, even where it has no room.
    func testAnotherReactionMovesNothing() {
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
        XCTAssertEqual(row.seen.quote.maxX, 600, accuracy: 0.5)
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
