import AppKit
import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// The IRC layout's rows: which messages of yours go beside the one before, how wide they are, and
/// which one the pointer is on.
@MainActor
final class IRCLineTests: XCTestCase {
    private func row(_ id: String, _ text: String = "ok", yours: Bool = false,
                     _ change: (inout MessageRow) -> Void = { _ in }) -> TimelineRow {
        var message = MessageRow(itemID: .eventId(eventId: id), sender: yours ? "@me:example.org" : "@bob:example.org",
                                 senderName: yours ? "me" : "Bob", isOwn: yours, date: Date(timeIntervalSince1970: 0), body: .text(text))
        change(&message)
        return TimelineRow(id: id, kind: .message(message))
    }

    /// Each row's messages, "a b": every message as wide as its text says, or 100, and a line tall.
    private func shape(_ rows: [TimelineRow], room: CGFloat = 400, heights: [String: CGFloat] = [:]) -> [String] {
        IRCLine.items(for: PictureBurst.items(for: rows), room: room) { item, _ in
            guard let row = item.rows.first, case .text(let text)? = row.message?.body, text != "alone" else { return nil }
            return CGSize(width: Double(text) ?? 100, height: heights[row.id] ?? 22)
        }.map { item in
            switch item {
            case .row(let row, _): row.id
            case .line(let line): line.rowIDs.joined(separator: " ")
            }
        }
    }

    // MARK: Which share a row

    func testYoursGoBesideTheOneTheyCameRightAfter() {
        XCTAssertEqual(shape([row("a"), row("b", yours: true), row("c"), row("d"), row("e", yours: true)]), ["a b", "c", "d e"])
        XCTAssertEqual(shape([row("a"), row("b", yours: true), row("c", yours: true)]), ["a b", "c"], "one on a line of words")
        XCTAssertEqual(shape([row("a", yours: true), row("b"), row("c")]), ["a", "b", "c"], "never theirs beside yours")
        XCTAssertEqual(shape([row("a"), TimelineRow(id: "n", kind: .notice("Dan joined")), row("b", yours: true)]), ["a", "n", "b"])
        XCTAssertEqual(shape([row("a"), TimelineRow(id: "new", kind: .readMarker()), row("b", yours: true)]), ["a", "new", "b"])
        XCTAssertEqual(shape([row("a", "alone"), row("b", yours: true)]), ["a", "b"])
        XCTAssertEqual(shape([row("a"), row("b", "alone", yours: true), row("c", yours: true)]), ["a", "b", "c"],
                       "nor one that's no longer the last")
    }

    /// Where yours are at the left as well (`OwnSide`), each message has a row of its own.
    func testNoneShareARowWithYoursAtTheLeft() {
        let rows = [row("a"), row("b", yours: true), row("c", yours: true), row("d")]
        let lines = IRCLine.items(for: PictureBurst.items(for: rows), room: 1000, ownAtLeft: true) { _, _ in
            XCTFail("nothing to measure")
            return CGSize(width: 10, height: 22)
        }
        XCTAssertEqual(lines.map { item in if case .line(let line) = item { line.rowIDs } else { [] } }, [["a"], ["b"], ["c"], ["d"]])
    }

    /// A thin line between two rows, whatever they are; not next to a date or the "New" line.
    func testLinesGoBetweenRows() {
        func ruled(_ rows: [TimelineRow]) -> [String] {
            IRCLine.items(for: PictureBurst.items(for: rows), room: 400) { _, _ in CGSize(width: 100, height: 22) }.compactMap { item in
                switch item {
                case .row(let row, let isRuled): isRuled ? row.id : nil
                case .line(let line): line.isRuled ? line.id : nil
                }
            }
        }
        let date = TimelineRow(id: "date", kind: .dateDivider(Date(timeIntervalSince1970: 0)))
        let joined = TimelineRow(id: "joined", kind: .notice("Dan joined")), left = TimelineRow(id: "left", kind: .notice("Dan left"))
        XCTAssertEqual(ruled([row("a"), row("b", yours: true), row("c"), row("d", yours: true), row("e", yours: true)]), ["c", "e"])
        XCTAssertEqual(ruled([date, row("a"), joined, left, row("b", yours: true)]), ["joined", "left", "b"])
        XCTAssertEqual(ruled([row("a"), date, joined, row("b")]), ["b"])
        XCTAssertEqual(ruled([row("a"), TimelineRow(id: "new", kind: .readMarker()), row("b"), row("c")]), ["c"])
    }

    /// A day that starts at the "New" line is on that line; one further on has its own.
    func testADayOnTheNewLine() {
        let days = [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 86_400)]
        let new = TimelineRow(id: "new", kind: .readMarker())
        let dates = days.map { TimelineRow(id: "\($0.timeIntervalSince1970)", kind: .dateDivider($0)) }
        func rows(_ rows: [TimelineRow]) -> [TimelineRow.Kind] {
            IRCLine.items(for: PictureBurst.items(for: rows), room: 400) { _, _ in nil }.compactMap {
                if case .row(let row, _) = $0 { row.kind } else { nil }
            }
        }
        XCTAssertEqual(rows([row("a"), new, dates[0], row("b"), dates[1], row("c")]), [.readMarker(day: days[0]), .dateDivider(days[1])])
        XCTAssertEqual(rows([row("a"), dates[0], row("b"), new, row("c")]), [.dateDivider(days[0]), .readMarker()])
        XCTAssertEqual(shape([row("a"), new, dates[0], row("b", yours: true)]), ["a", "new", "b"], "yours isn't beside one before it")
    }

    /// With room for a reaction kept, so that the first one doesn't have to go under the words.
    func testOnlyWhereBothFit() {
        let taken = IRCLine.gap + IRCLine.roomToReact
        XCTAssertEqual(shape([row("a", "200"), row("b", "130", yours: true)], room: 330 + taken), ["a b"])
        XCTAssertEqual(shape([row("a", "200"), row("b", "131", yours: true)], room: 330 + taken), ["a", "b"])
    }

    func testAsManyBesideAPictureAsItIsTall() {
        let yours = ["b", "c", "d", "e"].map { row($0, yours: true) }
        XCTAssertEqual(shape([row("a")] + yours, heights: ["a": 66]), ["a b c d", "e"])
        XCTAssertEqual(shape([row("a")] + yours, heights: ["a": 87]), ["a b c d", "e"])
        XCTAssertEqual(shape([row("a")] + yours, heights: ["a": 10]), ["a b", "c", "d", "e"], "one at least")
        XCTAssertEqual(shape([row("a")] + yours, heights: ["a": 90, "c": 46]), ["a b c d", "e"])
        let lines = IRCLine.items(for: PictureBurst.items(for: [row("a", "120"), row("b", "80", yours: true), row("c", "90", yours: true)]),
                                  room: 400) { item, _ in
            guard case .text(let text)? = item.rows[0].message?.body, let width = Double(text) else { return nil }
            return CGSize(width: width, height: item.rows[0].id == "a" ? 100 : 22)
        }
        guard case .line(let line)? = lines.first else { return XCTFail("a line") }
        XCTAssertEqual(line.leastFirst, 120)
        XCTAssertEqual(line.leastAnswers, 90, "the widest of them")
        XCTAssertEqual(line.id, "a")
    }

    /// A reaction, a thread or a read receipt keeps the row as it is.
    func testReactionsDontSplitARow() {
        let before = [row("a"), row("b", yours: true)]
        let after = [row("a") { $0.reactions = [.init(key: "👍", count: 30, isOwn: false), .init(key: "🎉", count: 4, isOwn: true)] },
                     row("b", yours: true) { $0.reactions = [.init(key: "👍", count: 2, isOwn: false)] }]
        XCTAssertEqual(shape(before), ["a b"])
        XCTAssertEqual(shape(after), ["a b"])
    }

    /// What one of yours answers is left out where it's right beside it.
    func testNoQuoteOfWhatIsBesideIt() throws {
        let first = try XCTUnwrap(row("a").message), other = try XCTUnwrap(row("z").message)
        let answer = try XCTUnwrap(row("b", yours: true) { $0.replyTo = ReplyPreview(replyingTo: first) }.message)
        XCTAssertTrue(IRCLine.isAnswer(answer, to: first))
        XCTAssertFalse(IRCLine.isAnswer(answer, to: other))
        XCTAssertFalse(IRCLine.isAnswer(answer, to: nil), "beside several pictures, it says which")
        XCTAssertFalse(IRCLine.isAnswer(try XCTUnwrap(row("c", yours: true).message), to: first))
    }

    /// Nor where it's the very message before it, whoever wrote either and whichever row it's on.
    func testNoQuoteOfTheMessageRightBefore() throws {
        let image = MessageRow.Body.image(ImageAttachment(ImageMessageContent(
            filename: "road.png", caption: nil, formattedCaption: nil, source: try MediaSource.fromUrl(url: "mxc://example.org/1"), info: nil)))
        func answer(_ id: String, to other: String, yours: Bool = false, picture: Bool = false) throws -> TimelineRow {
            let answered = try XCTUnwrap(row(other).message)
            return row(id, yours: yours) {
                $0.replyTo = ReplyPreview(replyingTo: answered)
                if picture { $0.body = image }
            }
        }
        func picture(_ id: String) -> TimelineRow { row(id) { $0.body = image; $0.showsHeader = false } }
        /// Those that still show what they answer.
        func quoting(_ rows: [TimelineRow]) -> [String] {
            IRCLine.withoutPlainQuotes(PictureBurst.items(for: rows)).flatMap(\.rows).filter { $0.message?.replyTo != nil }.map(\.id)
        }
        XCTAssertEqual(quoting([row("a"), try answer("b", to: "a"), try answer("c", to: "b", yours: true), try answer("d", to: "c", yours: true)]), [])
        XCTAssertEqual(quoting([row("a"), row("b"), try answer("c", to: "a"), try answer("d", to: "a")]), ["c", "d"], "further up")
        XCTAssertEqual(quoting([try answer("b", to: "a")]), ["b"], "not loaded yet")

        let date = TimelineRow(id: "date", kind: .dateDivider(Date(timeIntervalSince1970: 0)))
        let new = TimelineRow(id: "new", kind: .readMarker()), joined = TimelineRow(id: "joined", kind: .notice("Dan joined"))
        XCTAssertEqual(quoting([row("a"), new, date, try answer("b", to: "a")]), [])
        XCTAssertEqual(quoting([row("a"), joined, try answer("b", to: "a")]), ["b"])

        XCTAssertEqual(quoting([picture("a"), try answer("b", to: "a")]), [], "a picture by itself")
        XCTAssertEqual(quoting([picture("a"), picture("b"), try answer("c", to: "b")]), ["c"], "it says which picture")
        // Pictures that answer it, still side by side.
        let answers = [row("a"), try answer("b", to: "a", picture: true), picture("c")]
        XCTAssertEqual(quoting(answers), [])
        XCTAssertEqual(IRCLine.withoutPlainQuotes(PictureBurst.items(for: answers)).map { $0.rows.map(\.id) }, [["a"], ["b", "c"]])
    }

    /// The row's receipts: the last one's, and those who have only read the first.
    func testReceiptsOfARow() {
        func reader(_ name: String) -> MessageRow.Reader { .init(id: name, name: name) }
        var line = IRCLine(first: .row(row("a") { $0.readers = [reader("Carol"), reader("Dan")] }))
        XCTAssertEqual(line.receiptMessage?.readers.map(\.name), ["Carol", "Dan"])
        XCTAssertEqual(line.receiptMessage?.readers.map(\.upTo), [nil, nil])
        line.answers = [row("b", yours: true) { $0.readers = [reader("Eve")] }, row("c", yours: true) { $0.readers = [reader("Dan")]; $0.delivery = .read }]
        XCTAssertEqual(line.receiptMessage?.readers.map(\.name), ["Dan", "Eve", "Carol"])
        XCTAssertEqual(line.receiptMessage?.readers.map(\.upTo), [nil, "an earlier message", "an earlier message"])
        XCTAssertEqual(line.receiptMessage?.delivery, .read)
    }

    /// Someone's own message doesn't say they've read it; it does of everyone else.
    func testNobodysFaceIsOnTheirOwnMessage() throws {
        func receipt(_ name: String) -> MessageRow.RawReceipt { .init(userID: "@\(name):example.org", date: nil) }
        let bobs = try XCTUnwrap(row("a").message), yours = try XCTUnwrap(row("b", yours: true).message)
        let receipts = [receipt("carol"), receipt("bob"), receipt("dan")]
        XCTAssertEqual(bobs.shownReceipts(receipts).map(\.userID), ["@carol:example.org", "@dan:example.org"])
        XCTAssertEqual(yours.shownReceipts(receipts), receipts)
        XCTAssertEqual(bobs.shownReceipts([receipt("bob")]), [])
    }

    /// The row's receipts go where its last message has them, whatever the one before it, or another
    /// layout's, still says on its way out.
    func testWhereARowsReceiptsGo() {
        let placement = ReceiptPlacement()
        (placement.item, placement.layout, placement.message) = ("a", .irc, "a")
        placement.note("a", CGRect(x: 924, y: 18, width: 0, height: 0), of: "a", in: .irc)
        XCTAssertEqual(placement.laidOut?.frame.minX, 924)
        // Yours joins it.
        placement.message = "b"
        let ticks = CGRect(x: 908, y: 6, width: 16, height: 11)
        placement.note("a", ticks, of: "b", in: .irc)
        placement.note("a", CGRect(x: 924, y: 18, width: 0, height: 0), of: "a", in: .irc)
        XCTAssertEqual(placement.laidOut?.frame, ticks)
        placement.note("a", .zero, of: "b", in: .modern)
        placement.note("z", .zero, of: "b", in: .irc)
        XCTAssertEqual(placement.laidOut?.frame, ticks)
    }

    // MARK: How wide

    /// Words are found to be as wide as they're drawn, or a point or two wider: any less, and a row
    /// for two would have its words wrapped.
    func testWordsAreAsWideAsDrawn() throws {
        func rendered(_ text: String, _ html: String? = nil) -> RenderedMessage {
            RenderedMessage(MessageFormatter.render(text: text, html: html, mentionsRoom: false, ownUserID: "@me:example.org",
                                                    name: { $0 == "@bob:example.org" ? "Bob the Builder" : nil }))
        }
        func drawn(_ text: Text) -> CGFloat { NSHostingView(rootView: text.fixedSize()).fittingSize.width }
        let messages = [
            rendered("How much?"), rendered("The caretaker opens at eleven and wants the deposit in cash, WAVE To fjord 1234"),
            rendered("great 🎉🙌🏽 see you there 👨‍👩‍👧"), rendered("日本語のメッセージ und Übergrößenträger"),
            rendered("so bold", "so <strong>bold and heavy</strong>, <em>leaning over</em>, <strong><em>both at once</em></strong>"),
            rendered("code", "run <code>swift build --configuration release</code> first"),
            rendered("ask @bob:example.org about https://example.org/a/long/path"),
        ]
        for message in messages {
            let width = try XCTUnwrap(LineWidth.words(message, isEdited: false))
            let real = drawn(MessageText.text(message.attributed))
            XCTAssertGreaterThanOrEqual(width, real, String(message.attributed.characters))
            XCTAssertLessThan(width, real + 5, String(message.attributed.characters))
        }
        let edited = try XCTUnwrap(LineWidth.words(messages[0], isEdited: true))
        let real = drawn(MessageText.text(messages[0].attributed) + Text(" (edited)").font(.caption))
        XCTAssertGreaterThanOrEqual(edited, real)
        XCTAssertLessThan(edited, real + 5)
        let waves = try XCTUnwrap(LineWidth.words(rendered("waves at everyone"), prefix: "* Bob ", isEdited: false, isItalic: true))
        XCTAssertGreaterThanOrEqual(waves, drawn(Text("* Bob waves at everyone").italic()))
    }

    /// Only messages with one of yours right after them are measured, and yours after another's.
    func testMeasuresNoMoreThanItNeeds() {
        var asked: [String] = []
        let rows = [row("a"), row("b"), row("c"), row("d", yours: true), row("e", yours: true), row("f", yours: true), row("g")]
        _ = IRCLine.items(for: PictureBurst.items(for: rows), room: 1000) { item, _ in
            asked.append(item.rows[0].id)
            return CGSize(width: 100, height: 22)
        }
        XCTAssertEqual(asked, ["c", "d", "e"])
    }

    func testTooLongForALine() {
        XCTAssertFalse(LineWidth.isTooLong(String(repeating: "i", count: 200), for: 640))
        XCTAssertTrue(LineWidth.isTooLong(String(repeating: "i", count: 200), for: 490))
        XCTAssertGreaterThan(LineWidth.width(String(repeating: "il.,'", count: 40), .systemFont(ofSize: NSFont.systemFontSize)), 200 * 2.5)
    }

    func testWhatIsNotALineOfWords() {
        func words(_ text: String, _ html: String? = nil) -> CGFloat? {
            LineWidth.words(RenderedMessage(MessageFormatter.render(text: text, html: html, mentionsRoom: false,
                                                                    ownUserID: "@me:example.org", name: { _ in nil })), isEdited: false)
        }
        XCTAssertNotNil(words("one line"))
        XCTAssertNil(words("two\nlines"))
        XCTAssertNil(words("x", "<pre><code>let a = 1</code></pre>"))
        XCTAssertNil(words("x", "<h1>Title</h1>"))
        XCTAssertNil(words("x", "<ul><li>one</li><li>two</li></ul>"))
        XCTAssertNil(words("x", "<table><tr><td>1</td><td>2</td></tr></table>"))
    }

    /// With both whole there's nothing to share out. As reactions come, what's answered is cut
    /// shorter, then one side's reactions go under its words, and then the other's; the words, last.
    func testHowARowIsSharedOut() {
        func answers(_ width: CGFloat, whole: (CGFloat, CGFloat) = (400, 300), compact: (CGFloat, CGFloat) = (300, 250),
                     least: (CGFloat, CGFloat) = (200, 180)) -> CGFloat {
            SideBySideLayout.answersWidth(in: width + IRCLine.gap, whole: whole, compact: compact, least: least)
        }
        XCTAssertEqual(answers(900), 300)
        XCTAssertEqual(answers(700), 300)
        XCTAssertEqual(answers(660), 260, "yours cut shorter")
        XCTAssertEqual(answers(600), 250, "then theirs")
        XCTAssertEqual(answers(550), 250)
        XCTAssertEqual(answers(500), 200, "your reactions under your words")
        XCTAssertEqual(answers(460), 250, "theirs under theirs, yours beside again")
        XCTAssertEqual(answers(400), 200, "both")
        XCTAssertEqual(answers(380), 180)
    }

    // MARK: In the table

    /// Theirs is the row but for where yours are.
    func testThePointerOnARow() {
        let line = IRCLine(first: .row(row("a")), answers: [row("b", yours: true), row("c", yours: true)])
        let controller = ConversationTableController()
        controller.alignsToBottom = false
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        controller.scrollView.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        window.contentView?.addSubview(controller.scrollView)
        func update(_ items: [ConversationItem]) {
            controller.update(items: items, width: 500, insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                              configuration: "", environment: EnvironmentValues()) { AnyView(StandInRow(item: $0)) }
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        update([.line(line), .line(IRCLine(first: .row(row("d"))))])
        let top = controller.frame(of: "a")?.minY ?? -1
        func at(_ x: CGFloat, _ y: CGFloat = 10) -> String? { controller.message(at: NSPoint(x: x, y: top + y), active: nil, bars: [:]) }
        XCTAssertEqual([at(50), at(250), at(350), at(350, 30), at(350, 55)], ["a", "a", "b", "c", "a"])
        XCTAssertEqual(at(293), "b", "its shading starts a little before it")
        XCTAssertEqual(at(350, 70), "d")
        XCTAssertEqual(controller.frame(of: "c")?.minY, top + 20, "a jump goes to its own place")
        XCTAssertEqual(controller.middleRow(among: ["c"])?.id, "c")
        // The second's bar is over the first, in the same row, and still the second's.
        let bar = ["c": CGRect(x: 320, y: -8, width: 160, height: 32)]
        XCTAssertEqual(controller.message(at: NSPoint(x: 400, y: top + 5), active: "c", bars: bar), "c")
        // One of them gone, the row is the same one, and goes by what's there now.
        update([.line(IRCLine(first: .row(row("a")), answers: [row("b", yours: true)])), .line(IRCLine(first: .row(row("d"))))])
        XCTAssertEqual([at(350), at(350, 30)], ["b", "a"])
        controller.scrollView.removeFromSuperview()
    }

    /// 60 points tall, yours 20 each at the right, from 300 on, saying where they are as `IRCLineView`'s do.
    private struct StandInRow: View {
        let item: ConversationItem
        @Environment(\.picturePlaces) private var places

        var body: some View {
            if case .line(let line) = item {
                let _ = places?.expect(answers: line.answers.map(\.id), of: line.id)
                HStack(alignment: .top, spacing: 0) {
                    Color.clear.frame(width: 300, height: 60)
                    VStack(spacing: 0) {
                        ForEach(line.answers) { row in
                            Color.clear.frame(height: 20).modifier(PiecePlace(places: places, id: row.id))
                        }
                    }
                }
            }
        }
    }
}
