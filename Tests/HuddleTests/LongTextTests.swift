import SwiftUI
import XCTest
@testable import Huddle

/// Very long messages, cut short (`LongText`).
@MainActor
final class LongTextTests: XCTestCase {
    private let sentence = "I believe we should look at this from the beginning. "

    private func rendered(_ text: String, html: String? = nil) -> RenderedMessage {
        RenderedMessage(MessageFormatter.render(text: text, html: html, mentionsRoom: false, ownUserID: "@me:example.org", name: { _ in nil }))
    }

    private func height(_ view: some View, width: CGFloat) -> CGFloat {
        NSHostingView(rootView: view.frame(width: width, alignment: .leading)).fittingSize.height
    }

    /// What's shown of one cut short: its text, in lines, and "code" for a block of it.
    private func short(_ message: RenderedMessage, width: CGFloat) -> [String]? {
        LongText.short(message, width: width)?.segments.map {
            if case .text(let text) = $0 { String(text.characters) } else { "code" }
        }
    }

    /// Only where that hides several lines, and shown whole again where there's more room.
    func testWhereItsCut() throws {
        XCTAssertNil(short(rendered("See you Saturday"), width: 400))
        let text = String(repeating: sentence, count: 24)
        let first = try XCTUnwrap(short(rendered(text), width: 400)?.first)
        // Between two words, and as many lines as it's meant to have.
        XCTAssertTrue(first.hasSuffix("…"))
        XCTAssertTrue(text.hasPrefix(first.dropLast() + " "))
        XCTAssertEqual(LongText.lines(of: AttributedString(first), width: 400, atMost: 100).count, LongText.shownLines)
        XCTAssertNil(short(rendered(text), width: 1200))
        XCTAssertNil(short(rendered(text), width: .infinity), "not laid out yet")
    }

    /// Where a sentence ends there, its full stop makes way for the "…".
    func testCutAfterASentence() throws {
        for width in stride(from: 300, through: 420, by: 10) as StrideThrough<CGFloat> {
            let first = try XCTUnwrap(short(rendered(String(repeating: "It is so. ", count: 160)), width: width)?.first)
            XCTAssertTrue(first.hasSuffix("…"))
            XCTAssertFalse(first.hasSuffix(".…"), first.suffix(12).description)
        }
    }

    /// Beside reactions, as many lines at the width that leaves; only one that's too long without them.
    func testBesideReactions() throws {
        let long = rendered(String(repeating: sentence, count: 24)), fits = rendered(String(repeating: sentence, count: 16))
        let short = try XCTUnwrap(LongText.short(long, width: 400, shown: 280))
        XCTAssertEqual(LongText.lines(of: short.attributed, width: 280, atMost: 100).count, LongText.shownLines, accuracy: 1)
        XCTAssertNil(LongText.short(fits, width: 400, shown: 280))
        XCTAssertNotNil(LongText.short(fits, width: 280))
        XCTAssertEqual(LongText.short(long, width: 400, shown: 400)?.attributed, LongText.short(long, width: 400)?.attributed)
    }

    /// By its lines, however short. It ends without "…" where a line of its own does, and not on
    /// the empty line between two paragraphs.
    func testShortLines() {
        func lines(_ count: Int) -> String { (1...count).map(String.init).joined(separator: "\n") }
        XCTAssertNil(short(rendered(lines(LongText.shownLines + LongText.fewestHidden - 1)), width: 400))
        XCTAssertEqual(short(rendered(lines(LongText.shownLines + LongText.fewestHidden)), width: 400), [lines(LongText.shownLines)])
        XCTAssertEqual(short(rendered(lines(LongText.shownLines - 1) + "\n\n" + lines(20)), width: 400), [lines(LongText.shownLines - 1)])
    }

    /// Words with no spaces between them, and emoji, which aren't cut in two.
    func testWithoutSpaces() throws {
        let text = String(repeating: "一二三四五👨‍👩‍👧", count: 100)
        let first = try XCTUnwrap(short(rendered(text), width: 300)?.first)
        XCTAssertTrue(first.hasSuffix("…"))
        XCTAssertTrue(text.hasPrefix(first.dropLast()))
        XCTAssertEqual(Set(first), Set("一二三四五👨‍👩‍👧…"))
    }

    /// The formatting up to there is kept, and only the links shown are offered to VoiceOver.
    func testFormattingIsKept() throws {
        let html = "<p><strong>Read</strong> <a href=\"https://example.org/a\">this</a> " + String(repeating: sentence, count: 24)
            + "<a href=\"https://example.org/b\">and this</a></p>"
        let whole = rendered("text", html: html), short = try XCTUnwrap(LongText.short(whole, width: 400))
        XCTAssertEqual(whole.links.count, 2)
        XCTAssertEqual(short.links.map(\.url.absoluteString), ["https://example.org/a"])
        XCTAssertEqual(short.attributed.runs.first?.inlinePresentationIntent, whole.attributed.runs.first?.inlinePresentationIntent)
    }

    /// The lines counted are those drawn, near enough.
    func testCountsTheLinesDrawn() {
        let line = height(Text("A"), width: 400)
        for text in [String(repeating: sentence, count: 9), "One\n\n" + String(repeating: sentence, count: 5), String(repeating: "一二三四五", count: 40)] {
            for width in [260, 415, 640] as [CGFloat] {
                let drawn = (height(Text(text).fixedSize(horizontal: false, vertical: true), width: width) / line).rounded()
                XCTAssertEqual(CGFloat(LongText.lines(of: AttributedString(text), width: width, atMost: 100).count), drawn, accuracy: 1)
            }
        }
    }

    /// Blocks of code are cut short by themselves: text before one, and it, aren't; what's after may be.
    func testWithABlockOfCode() {
        let code = "<pre><code>" + (1...40).map { "line \($0)" }.joined(separator: "\n") + "</code></pre>"
        XCTAssertNil(short(rendered("code", html: "<p>Here:</p>" + code), width: 400))
        XCTAssertNil(short(rendered("code", html: "<p>Here:</p>" + code + "<p>That's it.</p>"), width: 400))
        let long = String(repeating: sentence, count: 24)
        XCTAssertEqual(short(rendered("code", html: "<p>Here:</p>" + code + "<p>\(long)</p>"), width: 400), ["Here:", "code"])
        XCTAssertEqual(short(rendered("code", html: "<p>\(long)</p>" + code), width: 400)?.count, 1)
    }

    /// Cut short until it's opened, and as it was once it's cut short again.
    func testShownWhole() {
        let row = MessageOpenings().row("1")
        let message = rendered(String(repeating: sentence, count: 24))
        func height(_ row: MessageOpenings.Row?) -> CGFloat {
            self.height(LongMessageText(rendered: message, trailing: nil, width: 400).environment(\.messageOpenRow, row), width: 400)
        }
        let line = self.height(Text("A"), width: 400), whole = height(nil), short = height(row)
        XCTAssertEqual(short, line * CGFloat(LongText.shownLines + 1), accuracy: line * 0.6, "its button under it")
        XCTAssertGreaterThan(whole, short + line * 3)
        row.showsAllText = true
        XCTAssertEqual(height(row), whole + line, accuracy: line * 0.6)
        row.showsAllText = false
        XCTAssertEqual(height(row), short)
    }
}
