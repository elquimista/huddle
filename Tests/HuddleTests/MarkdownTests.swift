import MatrixRustSDK
import XCTest
@testable import Huddle

/// What's typed in a message field, as the message sent (MarkdownHTML.swift, MentionComposer.swift).
final class MarkdownTests: XCTestCase {
    private func html(_ markdown: String) -> String? { MarkdownHTML.html(from: markdown) }

    private let bob = ComposedMention(label: "@Bob", userID: "@bob:example.org", name: "Bob")

    func testPlainTextHasNoHTML() {
        XCTAssertNil(html("just words"))
        XCTAssertNil(html("two lines\nof words"))
        XCTAssertNil(html("one paragraph\n\nand another"))
        XCTAssertNil(html("snake_case and 3 * 4 and a_b_c"))
        XCTAssertNil(html("see https://example.org/a_b?c=d"))
    }

    func testInlineFormatting() {
        XCTAssertEqual(html("**bold** _it_ ~~gone~~ `code`"),
                       "<strong>bold</strong> <em>it</em> <del>gone</del> <code>code</code>")
        XCTAssertEqual(html("[a link](https://example.org)"), "<a href=\"https://example.org\">a link</a>")
    }

    /// A line break stays one, as in every Matrix client.
    func testLineBreaksAreKept() {
        XCTAssertEqual(html("**one**\ntwo"), "<strong>one</strong><br>two")
    }

    func testBlocks() {
        XCTAssertEqual(html("# Title\n\nSome text"), "<h1>Title</h1><p>Some text</p>")
        XCTAssertEqual(html("- one\n- two\n  - nested"),
                       "<ul><li>one</li><li>two<ul><li>nested</li></ul></li></ul>")
        XCTAssertEqual(html("3. three\n4. four"), "<ol start=\"3\"><li>three</li><li>four</li></ol>")
        XCTAssertEqual(html("> quoted\n> more"), "<blockquote><p>quoted<br>more</p></blockquote>")
        XCTAssertEqual(html("```swift\nlet a = 1 < 2\n\nlet b = 2\n```"),
                       "<pre><code class=\"language-swift\">let a = 1 &lt; 2\n\nlet b = 2\n</code></pre>")
        XCTAssertEqual(html("above\n\n---\n\nbelow"), "<p>above</p><hr><p>below</p>")
    }

    /// A cell left empty, or a row cut short, still has its place.
    func testTables() {
        XCTAssertEqual(html("| A | B | C |\n|---|---|---|\n| 1 |   | 3 |\n| x |"),
                       "<table><thead><tr><th>A</th><th>B</th><th>C</th></tr></thead>"
                       + "<tbody><tr><td>1</td><td></td><td>3</td></tr><tr><td>x</td><td></td><td></td></tr></tbody></table>")
    }

    /// HTML typed into a message is shown as typed, not obeyed.
    func testTypedHTMLIsText() {
        XCTAssertEqual(html("**a** <b>b</b>"), "<strong>a</strong> &lt;b&gt;b&lt;/b&gt;")
        XCTAssertEqual(html("**a**\n\n<script>x</script>"), "<p><strong>a</strong></p>&lt;script&gt;x&lt;/script&gt;")
    }

    /// An escaped character reads as itself, which only the HTML can say.
    func testEscapesNeedHTML() {
        XCTAssertEqual(html(#"not \*emphasis\*"#), "not *emphasis*")
    }

    func testAMentionKeepsItsFormatting() throws {
        let parts = MentionComposer.parts(for: "**@Bob** look:\n\n```\ncode\n```", mentions: [bob])
        XCTAssertEqual(parts.plain, "**Bob** look:\n\n```\ncode\n```")
        XCTAssertEqual(parts.html, "<p><strong><a href=\"https://matrix.to/#/@bob:example.org\">Bob</a></strong> look:</p>"
                       + "<pre><code>code\n</code></pre>")
        XCTAssertEqual(parts.mentions?.userIds, ["@bob:example.org"])
    }

    /// In code, or in a link's text, a mention is only what was typed, and mentions nobody.
    func testAMentionInCodeIsText() {
        let parts = MentionComposer.parts(for: "`@Bob` and [@Bob](https://example.org)", mentions: [bob])
        XCTAssertEqual(parts.html, "<code>@Bob</code> and <a href=\"https://example.org\">@Bob</a>")
        XCTAssertNil(parts.mentions)
    }

    func testAPlainMention() {
        let parts = MentionComposer.parts(for: "hi @Bob", mentions: [bob])
        XCTAssertEqual(parts.plain, "hi Bob")
        XCTAssertEqual(parts.html, "hi <a href=\"https://matrix.to/#/@bob:example.org\">Bob</a>")
    }

    /// The characters standing in for mentions can't be typed in to stand for one.
    func testTypedPlaceholdersAreDropped() {
        let parts = MentionComposer.parts(for: "a \u{E000}0\u{E001} **b**", mentions: [bob])
        XCTAssertEqual(parts.html, "a 0 <strong>b</strong>")
        XCTAssertNil(parts.mentions)
    }

    /// A caption is read the same way as a message.
    func testACaptionHasBlocksToo() {
        let parts = MentionComposer.parts(for: "- one\n- two", mentions: [])
        XCTAssertEqual(parts.html, "<ul><li>one</li><li>two</li></ul>")
    }

    /// The HTML sent reads back as the same thing (MessageFormatter.swift).
    func testItReadsBack() throws {
        let sent = try XCTUnwrap(html("**bold** and\n\n| A | B |\n|---|---|\n| 1 | 2 |"))
        let shown = MessageFormatter.render(text: "", html: sent, mentionsRoom: false, ownUserID: "@me:example.org") { _ in nil }
        XCTAssertTrue(String(shown.characters).hasPrefix("bold and"))
        XCTAssertTrue(String(shown.characters).contains("A"))
    }
}

/// The Format menu's Markdown, put round a selection or taken off (ComposerFormat.swift).
@MainActor
final class ComposerFormatTests: XCTestCase {
    /// The text after the edit, with the selection after it marked by "[" and "]".
    private func apply(_ style: ComposerFormat.Style, _ marked: String, clipboard: String? = nil) -> String {
        var text = marked
        let open = (text as NSString).range(of: "[")
        text = (text as NSString).replacingCharacters(in: open, with: "")
        let close = (text as NSString).range(of: "]")
        text = (text as NSString).replacingCharacters(in: close, with: "")
        let range = NSRange(location: open.location, length: close.location - open.location)
        let edit: ComposerFormat.Edit
        switch style {
        case .link: edit = ComposerFormat.link(range: range, in: text as NSString, clipboard: clipboard)
        default:
            let editor = NSTextView()
            editor.string = text
            editor.setSelectedRange(range)
            ComposerFormat.apply(style, in: editor)
            let result = editor.string as NSString
            let selection = editor.selectedRange()
            return result.substring(to: selection.location) + "[" + result.substring(with: selection) + "]"
                + result.substring(from: NSMaxRange(selection))
        }
        let result = (text as NSString).replacingCharacters(in: edit.range, with: edit.replacement) as NSString
        return result.substring(to: edit.selection.location) + "[" + result.substring(with: edit.selection) + "]"
            + result.substring(from: NSMaxRange(edit.selection))
    }

    func testBoldOnAndOff() {
        XCTAssertEqual(apply(.bold, "a [word] b"), "a **[word]** b")
        XCTAssertEqual(apply(.bold, "a **[word]** b"), "a [word] b")
        XCTAssertEqual(apply(.bold, "a [**word**] b"), "a [word] b")
        // Spaces at the ends stay outside, where Markdown needs them.
        XCTAssertEqual(apply(.bold, "a[ word ]b"), "a **[word]** b")
        // Nothing selected: a pair to type into, and off again.
        XCTAssertEqual(apply(.bold, "a []"), "a **[]**")
        XCTAssertEqual(apply(.bold, "a **[]**"), "a []")
    }

    func testItalic() {
        XCTAssertEqual(apply(.italic, "a [word] b"), "a _[word]_ b")
        XCTAssertEqual(apply(.italic, "a _[word]_ b"), "a [word] b")
        XCTAssertEqual(apply(.italic, "a *[word]* b"), "a [word] b")
        // Inside a word, "_" isn't Markdown.
        XCTAssertEqual(apply(.italic, "un[believ]able"), "un*[believ]*able")
        // Bold stays bold, and bold and italic loses only the italic.
        XCTAssertEqual(apply(.italic, "**[word]**"), "**_[word]_**")
        XCTAssertEqual(apply(.italic, "***[word]***"), "**[word]**")
        XCTAssertEqual(apply(.bold, "***[word]***"), "*[word]*")
    }

    func testStrikethroughAndCode() {
        XCTAssertEqual(apply(.strikethrough, "[gone]"), "~~[gone]~~")
        XCTAssertEqual(apply(.code, "run [ls] now"), "run `[ls]` now")
        XCTAssertEqual(apply(.code, "run `[ls]` now"), "run [ls] now")
        XCTAssertEqual(apply(.code, "see:[a\nb]"), "see:\n```\n[a\nb]\n```")
    }

    func testLink() {
        XCTAssertEqual(apply(.link, "see [the docs]", clipboard: "https://example.org/docs"),
                       "see [the docs](https://example.org/docs)[]")
        XCTAssertEqual(apply(.link, "see [the docs]", clipboard: "not a link"), "see [the docs]([url])")
        XCTAssertEqual(apply(.link, "see []", clipboard: "https://example.org"), "see [[]](https://example.org)")
        XCTAssertEqual(apply(.link, "see []", clipboard: nil), "see [[text]](url)")
    }
}
