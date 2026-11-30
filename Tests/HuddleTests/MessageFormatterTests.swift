import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// Turning a message's HTML into what the timeline shows (MessageFormatter.swift).
final class MessageFormatterTests: XCTestCase {
    private func render(_ html: String, text: String = "", name: @escaping (String) -> String? = { _ in nil }) -> AttributedString {
        MessageFormatter.render(text: text, html: html, mentionsRoom: false, ownUserID: "@me:example.org", name: name)
    }

    private func links(in text: AttributedString) -> [URL] {
        text.runs.compactMap(\.link)
    }

    /// Links nested inside each other around a long run of text froze Huddle for a minute or more,
    /// each closing tag going back over the whole text. It must take moments.
    func testNestedLinksDontFreezeIt() {
        let depth = 1500
        let html = String(repeating: "<a href='//a.b'>", count: depth)
            + String(repeating: "a.b/", count: 30_000 / 4)
            + String(repeating: "</a>", count: depth)
        let started = Date()
        _ = render(html, text: "x")
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "rendering nested links took too long")
    }

    func testDeepNestingIsCutShortNotFollowed() {
        let html = String(repeating: "<blockquote><ul><li>", count: 2000) + "deep" + String(repeating: "</li></ul></blockquote>", count: 2000)
        let started = Date()
        let shown = render(html)
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertTrue(String(shown.characters).contains("deep"))
    }

    func testALinkWhoseTextNamesAnotherAddressAsks() throws {
        let shown = render(#"<a href="https://evil.example/">https://bank.com/login</a>"#)
        let link = try XCTUnwrap(links(in: shown).first)
        XCTAssertEqual(link.scheme, "x-huddle-check")
    }

    func testAnHonestLinkGoesStraightThere() throws {
        let shown = render(#"<a href="https://example.org/page">the page</a>"#)
        XCTAssertEqual(links(in: shown), [URL(string: "https://example.org/page")!])
    }

    func testAMentionNamesWhoItPointsTo() {
        // Written as "Alice", but it's Bob's: the pill says Bob.
        let shown = render(#"Hi <a href="https://matrix.to/#/@bob:example.org">Alice</a>"#,
                           name: { $0 == "@bob:example.org" ? "Bob" : nil })
        let text = String(shown.characters)
        XCTAssertTrue(text.contains("Bob"), text)
        XCTAssertFalse(text.contains("Alice"), text)
    }

    func testPlainTextDropsFormatting() {
        let plain = MessageFormatter.plainText(text: "fallback",
                                               formatted: FormattedBody(format: .html, body: "<p><b>Ship</b> it <i>today</i></p>"))
        XCTAssertEqual(plain, "Ship it today")
    }

    func testAReplysQuotedFallbackIsDropped() {
        let body = "> <@bob:example.org> the original\n> second line\n\nmy answer"
        XCTAssertEqual(MessageFormatter.strippingReplyFallback(body), "my answer")
    }

    func testUnderline() {
        let text = render("a <u>b</u> c")
        let underlined = text.runs.filter { $0.underlineStyle != nil }.map { String(text[$0.range].characters) }
        XCTAssertEqual(underlined, ["b"])
    }

    /// A spoiler is hidden behind a pill until it's clicked, and plain text only says it's there.
    func testASpoilerIsHiddenUntilShown() throws {
        let html = "before <span data-mx-spoiler=\"the ending\">he was a <b>ghost</b></span> after"
        let hidden = render(html)
        XCTAssertFalse(String(hidden.characters).contains("ghost"))
        XCTAssertTrue(String(hidden.characters).contains("Spoiler: the ending"))
        XCTAssertEqual(links(in: hidden), [Spoiler.link(0)])
        XCTAssertEqual(Spoiler.number(in: Spoiler.link(0)), 0)

        let shown = MessageFormatter.render(text: "", html: html, mentionsRoom: false, ownUserID: "@me:example.org",
                                            shownSpoilers: [0]) { _ in nil }
        XCTAssertEqual(String(shown.characters), "before he was a ghost after")

        let plain = MessageFormatter.plainText(text: "", formatted: FormattedBody(format: .html, body: html))
        XCTAssertEqual(plain, "before Spoiler: the ending after")
        XCTAssertEqual(MessageFormatter.plainText(text: "", formatted: FormattedBody(format: .html, body: "<span data-mx-spoiler>x</span>")),
                       "Spoiler")
    }

    /// A table's cells are marked for the timeline to draw it as one; in plain text it reads by rows.
    func testATableIsSplitIntoCells() throws {
        let html = "<p>Scores</p><table><thead><tr><th>Name</th><th>Points</th></tr></thead>"
            + "<tbody><tr><td>Bob</td><td><b>3</b></td></tr><tr><td><a href=\"https://matrix.to/#/@me:example.org\">x</a></td><td></td></tr></tbody></table><p>done</p>"
        let text = render(html)
        let segments = MessageSegments.split(text)
        XCTAssertEqual(segments.count, 3)
        guard case .text(let before) = segments[0], case .table(let table) = segments[1], case .text(let after) = segments[2] else {
            return XCTFail("expected text, table, text")
        }
        XCTAssertEqual(String(before.characters), "Scores")
        XCTAssertEqual(String(after.characters), "done")
        XCTAssertEqual(table.columns, 2)
        XCTAssertEqual(table.headerRows, [0])
        XCTAssertEqual(table.rows.map { $0.map { String($0.characters) } },
                       [["Name", "Points"], ["Bob", "3"], ["\u{202F}@me\u{202F}", ""]])
        let plain = MessageFormatter.plainText(text: "", formatted: FormattedBody(format: .html, body: html))
        XCTAssertEqual(plain, "Scores Name | Points Bob | 3 @x done")
    }

    /// A table too big to lay out reads as text.
    func testAHugeTableIsText() {
        let html = "<table><tr>" + String(repeating: "<td>a</td>", count: 5000) + "</tr></table>"
        let segments = MessageSegments.split(render(html))
        XCTAssertEqual(segments.count, 1)
        guard case .text(let text) = segments.first else { return XCTFail("expected text") }
        XCTAssertTrue(String(text.characters).hasPrefix("a | a | a"))
    }

    /// VoiceOver gets an action for each link (RichMessageText.swift), a link in several runs
    /// taken as one, and none for a spoiler's pill or a mention.
    func testEachLinkHasItsAction() {
        let text = render("<a href=\"https://a.example\">one <b>link</b></a> and <a href=\"https://b.example\">two</a>, "
                          + "<span data-mx-spoiler>s</span>, <a href=\"https://matrix.to/#/@bob:example.org\">Bob</a>, https://c.example")
        let links = MessageLinks.links(in: text)
        XCTAssertEqual(links.map(\.text), ["one link", "two", "https://c.example"])
        XCTAssertEqual(links.map(\.url.absoluteString), ["https://a.example", "https://b.example", "https://c.example"])
        let many = render(String(repeating: "<a href=\"https://a.example\">x</a> ", count: 100))
        XCTAssertEqual(MessageLinks.links(in: many).count, MessageLinks.most)
    }

    /// A block of code is drawn in a box of its own, its indentation kept. Code in a line of text
    /// stays in it, on a wash.
    func testABlockOfCodeIsSplitOut() throws {
        let text = render("<p>Run <code>ls</code>:</p><pre><code class=\"language-sh\">  ls -la\n\n  cd ..\n</code></pre><p>done</p>")
        let segments = MessageSegments.split(text)
        XCTAssertEqual(segments.count, 3)
        guard case .text(let before) = segments[0], case .code(let code, let indent) = segments[1],
              case .text(let after) = segments[2] else { return XCTFail("expected text, code, text") }
        XCTAssertEqual(String(before.characters), "Run ls:")
        XCTAssertEqual(String(code.characters), "  ls -la\n\n  cd ..")
        XCTAssertEqual(indent, "")
        XCTAssertEqual(String(after.characters), "done")
        typealias Wash = AttributeScopes.SwiftUIAttributes.BackgroundColorAttribute
        let inline = try XCTUnwrap(before.range(of: "ls"))
        XCTAssertEqual(before[inline][Wash.self], CodeStyle.wash)
        XCTAssertTrue(code.runs.allSatisfy { $0[Wash.self] == nil })
    }

    /// In a list, a block of code lines up with its item's text. In a quote or a table, it keeps
    /// to their lines.
    func testWhereABlockOfCodeIsDrawn() {
        let listed = MessageSegments.split(render("<ol><li>Install:<pre><code>brew install x\n</code></pre></li>"
                                                  + "<li>Then<ul><li>run:<pre><code>x\n</code></pre></li></ul></li></ol>"))
        let indents = listed.compactMap { segment -> String? in
            if case .code(_, let indent) = segment { indent } else { nil }
        }
        XCTAssertEqual(indents, ["1. ", "    •  "])
        let quoted = render("<blockquote><pre><code>a\nb\n</code></pre></blockquote>")
        XCTAssertEqual(MessageSegments.split(quoted).count, 1)
        XCTAssertEqual(String(quoted.characters), "▎ a\n▎ b")
        let tabled = render("<table><tr><td><pre><code>a</code></pre></td></tr></table>")
        XCTAssertFalse(MessageSegments.split(tabled).contains { if case .code = $0 { true } else { false } })
    }

    /// The first three levels of heading are a size up each; the rest are bold, as all are. Code
    /// and mentions in one are as big as it.
    func testHeadings() throws {
        typealias FontKey = AttributeScopes.SwiftUIAttributes.FontAttribute
        let text = render("<h1>Big</h1><h2>Use <code>x</code></h2><h3>Small</h3><h4>Bold</h4><p>text</p>")
        func run(_ shown: String) throws -> AttributedSubstring { text[try XCTUnwrap(text.range(of: shown))] }
        XCTAssertEqual(try run("Big")[FontKey.self], .title)
        XCTAssertEqual(try run("Use")[FontKey.self], .title2)
        XCTAssertEqual(try run("x")[FontKey.self], Font.title2.monospaced())
        XCTAssertEqual(try run("Small")[FontKey.self], .title3)
        XCTAssertNil(try run("Bold")[FontKey.self])
        XCTAssertEqual(try run("Bold").inlinePresentationIntent, .stronglyEmphasized)
        XCTAssertNil(try run("text")[FontKey.self])
    }

    /// In a preview or an alert, a quote reads as its words, without bars.
    func testPlainTextHasNoQuoteBars() {
        let html = "<blockquote><p>quoted</p><pre><code>x = 1\n</code></pre></blockquote><p>and after</p>"
        XCTAssertEqual(MessageFormatter.plainText(text: "", formatted: FormattedBody(format: .html, body: html)),
                       "quoted x = 1 and after")
    }

    func testTextWithoutATableIsOnePiece() {
        XCTAssertEqual(MessageSegments.split(render("<b>just</b> text")).count, 1)
    }
}
