import AppKit
import XCTest
@testable import Huddle

/// Text pasted with its formatting, as Markdown (PastedText.swift): HTML as browsers and apps put
/// it on the pasteboard, and rich text.
final class PastedTextTests: XCTestCase {
    private func markdown(_ html: String) -> String? {
        PastedText.markdown(fromHTML: html)?.markdown
    }

    // MARK: Web pages

    func testChromeParagraphs() {
        let html = """
        <meta charset='utf-8'><p style="margin: 0px 0px 1em; color: rgb(31, 35, 40);">Some <strong>bold</strong> \
        and <em>italic</em> text with a <a href="https://example.com/x">link</a>.</p>
        <p style="margin: 0px;">Second</p>
        """
        XCTAssertEqual(markdown(html), "Some **bold** and _italic_ text with a [link](https://example.com/x).\n\nSecond")
    }

    func testSafariInlineStyles() {
        let html = """
        <span style="caret-color: rgb(0, 0, 0); font-family: -apple-system; font-size: 17px; font-weight: 400;">\
        Plain, </span><span style="font-family: -apple-system; font-weight: 700;">bold</span><span \
        style="font-family: -apple-system;">, </span><span style="font-style: italic;">leaning</span><span \
        style="text-decoration: line-through;"> gone</span><span class="Apple-converted-space">&nbsp;</span>\
        <br class="Apple-interchange-newline">
        """
        XCTAssertEqual(markdown(html), "Plain, **bold**, _leaning_ ~~gone~~")
    }

    func testUnformattedPastesAsText() {
        XCTAssertNil(markdown("<p>Just text</p><p>and more</p>"))
        XCTAssertNil(markdown("<span style=\"font-weight: 400\">plain</span>"))
        // Formatting with nothing in it.
        XCTAssertNil(markdown("a<b> </b>b"))
    }

    func testEmphasisKeepsSpacesOutside() {
        XCTAssertEqual(markdown("<b>bold </b>text and<i> leaning</i>"), "**bold** text and _leaning_")
        XCTAssertEqual(markdown("<b>a <i>b</i></b> c"), "**a _b_** c")
        XCTAssertEqual(markdown("un<i>believ</i>able"), "un*believ*able")
        XCTAssertEqual(markdown("<s>old</s> new"), "~~old~~ new")
    }

    func testHeadingsQuotesAndRules() {
        let html = "<h2 style=\"font-weight: 700\">Head</h2><blockquote><p>q1</p><p><b>q2</b></p></blockquote><hr><p>after</p>"
        XCTAssertEqual(markdown(html), "## Head\n\n> q1\n>\n> **q2**\n\n---\n\nafter")
    }

    func testLists() {
        XCTAssertEqual(markdown("<ul>\n  <li>one</li>\n  <li><b>two</b></li>\n</ul>"), "- one\n- **two**")
        XCTAssertEqual(markdown("<ol start=\"3\"><li>a<ul><li>b</li></ul></li><li>c</li></ol>"), "3. a\n   - b\n4. c")
        // An item left open, as HTML allows.
        XCTAssertEqual(markdown("<p>Shopping:</p><ul><li>milk<li>eggs</ul>"), "Shopping:\n\n- milk\n- eggs")
    }

    func testGoogleDocs() {
        let html = """
        <meta charset="utf-8"><b style="font-weight:normal;" id="docs-internal-guid-1234"><p dir="ltr" \
        style="line-height:1.38;margin-top:0pt;"><span style="font-size:11pt;font-family:Arial,sans-serif;\
        font-weight:700;white-space:pre-wrap;">Title</span><span style="font-size:11pt;font-family:Arial;\
        font-weight:400;white-space:pre-wrap;"> text</span></p><ul style="margin-top:0;"><li dir="ltr" \
        style="list-style-type:disc;" aria-level="1"><p dir="ltr" role="presentation"><span \
        style="font-weight:400;white-space:pre-wrap;">one</span></p></li><ul><li aria-level="2"><p><span \
        style="font-style:italic;font-weight:400;">nested</span></p></li></ul><li><p><span \
        style="font-weight:400;">two</span></p></li></ul><p><span style="font-family:'Courier New',monospace;\
        font-weight:400;white-space:pre-wrap;">let x = 1</span></p><p><span style="font-family:'Courier New';\
        font-weight:400;white-space:pre-wrap;">  print(x)</span></p></b>
        """
        XCTAssertEqual(markdown(html), "**Title** text\n\n- one\n  - _nested_\n- two\n\n```\nlet x = 1\n  print(x)\n```")
    }

    func testNotesLines() {
        let html = "<div><b>Shopping</b></div><div><br></div><div>milk</div><div>eggs</div><div><br></div><div><br></div><div><i>later</i></div>"
        XCTAssertEqual(markdown(html), "**Shopping**\n\nmilk\neggs\n\n_later_")
    }

    // MARK: Code

    func testCodeBlocks() {
        XCTAssertEqual(markdown("<pre><code class=\"language-swift\">let x = 1\nprint(x)\n</code></pre>"),
                       "```swift\nlet x = 1\nprint(x)\n```")
        // GitHub names the language on the block round the code.
        XCTAssertEqual(markdown("<div class=\"highlight highlight-source-python\"><pre>a = 1\nb = 2</pre></div>"),
                       "```python\na = 1\nb = 2\n```")
        // Code with a fence in it gets a longer one.
        XCTAssertEqual(markdown("<pre>```\nx\n```</pre>"), "````\n```\nx\n```\n````")
        // A line of code on its own is pasted as it is.
        XCTAssertNil(markdown("<pre>npm install</pre>"))
        XCTAssertNil(markdown("<code>word</code>"))
    }

    func testInlineCode() {
        XCTAssertEqual(markdown("<p>Use <code>a`b</code> now, or <code>c</code>.</p>"), "Use ``a`b`` now, or `c`.")
        XCTAssertEqual(markdown("<p>Run<code> ls </code>first</p>"), "Run `ls` first")
    }

    func testCodeEditor() {
        // VS Code: a line to a <div>, spaces kept, in a code font.
        let html = """
        <div style="color: #d4d4d4;background-color: #1e1e1e;font-family: Menlo, Monaco, 'Courier New', monospace;\
        white-space: pre;"><div><span style="color: #569cd6;">let</span><span> x = </span><span>1</span></div>\
        <div><br></div><div><span>    print(x)</span></div></div>
        """
        XCTAssertEqual(markdown(html), "```\nlet x = 1\n\n    print(x)\n```")
    }

    func testCopiedFromInsideACodeBlock() {
        // Chrome, a selection inside <pre>: a span that keeps its spaces, in a code font.
        let html = "<span style=\"font-family: ui-monospace, SFMono-Regular; white-space: pre;\">if a {\n    b()\n}</span>"
        XCTAssertEqual(markdown(html), "```\nif a {\n    b()\n}\n```")
    }

    // MARK: Links and mentions

    func testLinks() {
        // An address shown as itself needs no brackets.
        XCTAssertEqual(markdown("<a href=\"https://example.com\">https://example.com</a> and <b>x</b>"),
                       "https://example.com and **x**")
        // A page's own links go nowhere off it.
        XCTAssertEqual(markdown("<a href=\"/wiki/x\">x</a> <i>y</i>"), "x _y_")
        XCTAssertNil(markdown("<a href=\"javascript:alert(1)\">x</a>"))
        XCTAssertEqual(markdown("<a href=\"https://e.com/a_(b)\">see [1] <b>here</b></a>"),
                       "[see \\[1\\] **here**](https://e.com/a_(b))")
        XCTAssertEqual(markdown("<a href=\"https://e.com/a)\"> spaced </a>!"), "[spaced](https://e.com/a%29) !")
        XCTAssertEqual(markdown("<a href=\"https://developer.apple.com/x\"><code>URL</code></a>"),
                       "[`URL`](https://developer.apple.com/x)")
    }

    func testMentions() {
        let html = """
        <a href="https://matrix.to/#/@bob:localhost" class="mx_Pill"><img class="mx_BaseAvatar" alt="" \
        src="x"><span>Bob</span></a>: see <a href="https://matrix.to/#/%40carol%3Alocalhost">@Carol</a>
        """
        let result = PastedText.markdown(fromHTML: html) { userID, name in
            userID == "@bob:localhost" ? "@Bobby" : "@" + name
        }
        XCTAssertEqual(result?.markdown, "@Bobby: see @Carol")
        XCTAssertEqual(result?.mentions, [
            PastedText.Mention(label: "@Bobby", userID: "@bob:localhost", name: "Bob"),
            PastedText.Mention(label: "@Carol", userID: "@carol:localhost", name: "Carol"),
        ])
    }

    // MARK: Tables

    func testTables() {
        let html = "<table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td>1</td><td><b>x</b>|y</td></tr><tr><td>2</td></tr></tbody></table>"
        XCTAssertEqual(markdown(html), "| A | B |\n| --- | --- |\n| 1 | **x**\\|y |\n| 2 |  |")
        // A table that only lays a page out, as an email's, is what's in it.
        XCTAssertEqual(markdown("<table><tr><td><p><b>Hi</b></p><p>there</p></td></tr></table>"), "**Hi**\n\nthere")
        XCTAssertEqual(markdown("<table><tr><td><ul><li>a</li></ul></td><td>b</td></tr></table>"), "- a\n\nb")
    }

    // MARK: Word

    func testWordLists() {
        let html = """
        <p class=MsoNormal><b>Plan<o:p></o:p></b></p>
        <p class=MsoListParagraphCxSpFirst style='text-indent:-.25in;mso-list:l0 level1 lfo1'><![if !supportLists]>\
        <span style='font-family:Symbol;mso-list:Ignore'>·<span style='font:7.0pt "Times New Roman"'>&nbsp;&nbsp;\
        </span></span><![endif]>first<o:p></o:p></p>
        <p class=MsoListParagraphCxSpLast style='mso-list:l0 level2 lfo1'><span style='mso-list:Ignore'>o<span>&nbsp;\
        </span></span>second</p>
        <p class=MsoListParagraph style='mso-list:l1 level1 lfo2'><span style='mso-list:Ignore'>1.<span>&nbsp;</span></span>\
        numbered</p>
        """
        XCTAssertEqual(markdown(html), "**Plan**\n\n- first\n  - second\n\n1. numbered")
    }

    // MARK: Odds and ends

    func testEntitiesAndWhatIsntText() {
        let html = "<style>p { color: red }</style><script>var a = '<b>';</script><p>a &amp; <b>b&nbsp;c</b> &#x1F600; &lt;x&gt;</p><!-- a <b>comment</b> -->"
        XCTAssertEqual(markdown(html), "a & **b c** 😀 <x>")
        XCTAssertEqual(markdown("<span style=\"display:none\">hidden</span><b>shown</b>"), "**shown**")
        XCTAssertEqual(markdown("<mx-reply><blockquote>quoted</blockquote></mx-reply><b>reply</b>"), "**reply**")
        XCTAssertEqual(markdown("<img alt=\"😄\" src=\"x\"><img alt=\":blobcat:\" data-mx-emoticon src=\"y\"> <b>hi</b>"),
                       "😄:blobcat: **hi**")
    }

    func testWhereItStartsAndEnds() {
        let list = PastedText.markdown(fromHTML: "<ul><li>a</li></ul><p><b>b</b></p>")
        XCTAssertEqual(list?.startsWithBlock, true)
        XCTAssertEqual(list?.endsWithBlock, false)
        let text = PastedText.markdown(fromHTML: "<b>a</b>")
        XCTAssertEqual(text?.startsWithBlock, false)
        XCTAssertEqual(text?.endsWithBlock, false)
    }

    func testAddresses() {
        XCTAssertTrue(PastedText.isAddress("https://example.com/a?b=c"))
        XCTAssertTrue(PastedText.isAddress(" mailto:a@b.c\n"))
        XCTAssertFalse(PastedText.isAddress("see https://example.com"))
        XCTAssertFalse(PastedText.isAddress("word"))
    }

    /// What's pasted, sent, is what was copied.
    func testSentAsCopied() throws {
        let html = """
        <p><b>bold</b> <i>it</i> <s>gone</s> <a href="https://e.com/a">link</a> <code>c</code></p>\
        <ul><li>a<ul><li>b</li></ul></li></ul><ol start="2"><li>x</li></ol><blockquote><p>q</p></blockquote>\
        <h3>Head</h3><pre><code class="language-swift">let a = 1
        let b = 2</code></pre><table><tr><th>A</th><th>B</th></tr><tr><td>1</td><td><i>2</i></td></tr></table>
        """
        let sent = try XCTUnwrap(MarkdownHTML.html(from: try XCTUnwrap(markdown(html))))
        XCTAssertEqual(sent, "<p><strong>bold</strong> <em>it</em> <del>gone</del> <a href=\"https://e.com/a\">link</a> "
            + "<code>c</code></p><ul><li>a<ul><li>b</li></ul></li></ul><ol start=\"2\"><li>x</li></ol>"
            + "<blockquote><p>q</p></blockquote><h3>Head</h3>"
            + "<pre><code class=\"language-swift\">let a = 1\nlet b = 2\n</code></pre>"
            + "<table><thead><tr><th>A</th><th>B</th></tr></thead><tbody><tr><td>1</td><td><em>2</em></td></tr></tbody></table>")
    }

    // MARK: Copied from Huddle

    func testCopiedHTML() {
        let reply = "<mx-reply><blockquote><a href=\"https://matrix.to/#/!r:x/$e\">In reply to</a> quoted</blockquote></mx-reply><b>answer</b>"
        XCTAssertEqual(MessageClipboard.copiedHTML(reply), "<meta charset=\"utf-8\"><b>answer</b>")
        XCTAssertEqual(MessageClipboard.copiedHTML("hi <img data-mx-emoticon src=\"mxc://x/y\" alt=\":blobcat:\"> <img src='mxc://x/z'>"),
                       "<meta charset=\"utf-8\">hi :blobcat: ")
        XCTAssertNil(MessageClipboard.copiedHTML("<mx-reply>only the quote</mx-reply>"))
    }

    /// Text selected and copied leaves the colours it was drawn in behind (white, in dark mode),
    /// and keeps the rest.
    @MainActor func testCopiedSelectionLosesItsColours() throws {
        let bold = NSFont.boldSystemFont(ofSize: 13)
        let text = NSMutableAttributedString(string: "Bold", attributes: [.font: bold, .foregroundColor: NSColor.white])
        text.append(NSAttributedString(string: " link", attributes: [.link: URL(string: "https://e.com")!,
                                                                    .foregroundColor: NSColor.systemBlue]))
        text.append(NSAttributedString(string: " code", attributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular),
                                                                    .backgroundColor: NSColor.white.withAlphaComponent(0.1)]))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("app.huddle.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:]), forType: .rtf)
        pasteboard.setString("Bold link code", forType: .string)
        CopiedSelection.tidy(pasteboard)

        XCTAssertEqual(pasteboard.string(forType: .string), "Bold link code")
        let copied = try XCTUnwrap(pasteboard.data(forType: .rtf).flatMap { NSAttributedString(rtf: $0, documentAttributes: nil) })
        let whole = NSRange(location: 0, length: copied.length)
        var colours = 0
        copied.enumerateAttributes(in: whole) { attributes, _, _ in
            if attributes[.foregroundColor] != nil || attributes[.backgroundColor] != nil { colours += 1 }
        }
        XCTAssertEqual(colours, 0)
        XCTAssertTrue((copied.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.bold) == true)
        XCTAssertNotNil(copied.attribute(.link, at: 6, effectiveRange: nil))
        XCTAssertTrue((copied.attribute(.font, at: 11, effectiveRange: nil) as? NSFont)?.fontDescriptor.symbolicTraits.contains(.monoSpace) == true)
    }

    /// Text selected and copied says what it says, not how it's drawn: no quote bars, lists
    /// hanging from their bullets, mentions their names alone (French spacing left as it is).
    @MainActor func testCopiedSelectionIsTidied() throws {
        let drawn = "Hi \u{202F}@Bob\u{202F}, see\n•  one\n    •  nested\n12. twelfth\n▎ A quote\n▎ ▎ deeper\n"
            + "\u{202F}Spoiler\u{202F} hidden\n«\u{202F}oui\u{202F}»"
        XCTAssertEqual(CopiedSelection.tidied(drawn),
                       "Hi @Bob, see\n•  one\n    •  nested\n12. twelfth\n> A quote\n> > deeper\nSpoiler hidden\n«\u{202F}oui\u{202F}»")

        let text = NSMutableAttributedString(string: drawn)
        let spoiler = (drawn as NSString).range(of: "Spoiler")
        text.addAttribute(.link, value: Spoiler.link(0), range: spoiler)
        let tidy = CopiedSelection.tidied(text)
        XCTAssertEqual(tidy.string, "Hi @Bob, see\n•\tone\n•\tnested\n12.\ttwelfth\nA quote\ndeeper\nSpoiler hidden\n«\u{202F}oui\u{202F}»")
        func indents(of line: String) -> (CGFloat, CGFloat)? {
            let at = (tidy.string as NSString).range(of: line).location
            guard let style = tidy.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle else { return nil }
            return (style.firstLineHeadIndent, style.headIndent)
        }
        XCTAssertTrue(indents(of: "•\tone").map { $0 == (0, 22) } ?? false)
        XCTAssertTrue(indents(of: "•\tnested").map { $0 == (24, 46) } ?? false)
        XCTAssertTrue(indents(of: "A quote").map { $0 == (18, 18) } ?? false)
        XCTAssertTrue(indents(of: "deeper").map { $0 == (36, 36) } ?? false)
        XCTAssertNil(indents(of: "Hi @Bob"))
        XCTAssertNil(tidy.attribute(.link, at: (tidy.string as NSString).range(of: "Spoiler").location, effectiveRange: nil))
    }

    /// A message copied in Huddle pastes back as it was written, its mention a mention.
    func testCopiedMessagePastesBack() throws {
        let written = "Hi @Bob, **look**:\n\n```swift\nlet a = 1\nlet b = 2\n```"
        let sent = MentionComposer.parts(for: written, mentions: [ComposedMention(label: "@Bob", userID: "@bob:localhost", name: "Bob")])
        let copied = try XCTUnwrap(MessageClipboard.copiedHTML(try XCTUnwrap(sent.html)))
        let pasted = PastedText.markdown(fromHTML: copied)
        XCTAssertEqual(pasted?.markdown, written)
        XCTAssertEqual(pasted?.mentions, [PastedText.Mention(label: "@Bob", userID: "@bob:localhost", name: "Bob")])
    }

    // MARK: Rich text

    private func rtf(_ text: NSAttributedString) -> NSAttributedString {
        let data = text.rtf(from: NSRange(location: 0, length: text.length), documentAttributes: [:])!
        return NSAttributedString(rtf: data, documentAttributes: nil)!
    }

    func testRichText() {
        let body = NSFont.systemFont(ofSize: 13)
        let bold = NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask)
        let text = NSMutableAttributedString(string: "Some ", attributes: [.font: body])
        text.append(NSAttributedString(string: "bold", attributes: [.font: bold]))
        text.append(NSAttributedString(string: " and ", attributes: [.font: body]))
        text.append(NSAttributedString(string: "gone", attributes: [.font: body, .strikethroughStyle: NSUnderlineStyle.single.rawValue]))
        text.append(NSAttributedString(string: " ", attributes: [.font: body]))
        text.append(NSAttributedString(string: "here", attributes: [.font: body, .link: URL(string: "https://example.com")!]))
        text.append(NSAttributedString(string: "\n", attributes: [.font: body]))
        let list = NSTextList(markerFormat: .disc, options: 0)
        let style = NSMutableParagraphStyle()
        style.textLists = [list]
        for item in ["milk", "eggs"] {
            text.append(NSAttributedString(string: "\t•\t\(item)\n", attributes: [.font: body, .paragraphStyle: style]))
        }
        XCTAssertEqual(PastedText.markdown(from: rtf(text))?.markdown,
                       "Some **bold** and ~~gone~~ [here](https://example.com)\n\n- milk\n- eggs")
    }

    func testRichTextCode() {
        let mono = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        let lines = NSAttributedString(string: "func a() {\n    b()\n}\n", attributes: [.font: mono])
        XCTAssertEqual(PastedText.markdown(from: rtf(lines))?.markdown, "```\nfunc a() {\n    b()\n}\n```")
        // One line copied from Xcode or Terminal is pasted as it is.
        XCTAssertNil(PastedText.markdown(from: rtf(NSAttributedString(string: "ls -la", attributes: [.font: mono]))))
        XCTAssertNil(PastedText.markdown(from: rtf(NSAttributedString(string: "plain", attributes: [.font: NSFont.systemFont(ofSize: 12)]))))
    }

    func testPasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("app.huddle.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setString("<b>bold</b>", forType: .html)
        pasteboard.setString("bold", forType: .string)
        XCTAssertEqual(PastedText.read(from: pasteboard)?.markdown, "**bold**")
        // Rich text alone, as TextEdit and Pages copy it.
        pasteboard.clearContents()
        let bold = NSAttributedString(string: "Strong", attributes: [.font: NSFont.boldSystemFont(ofSize: 13)])
        pasteboard.setData(bold.rtf(from: NSRange(location: 0, length: bold.length), documentAttributes: [:]), forType: .rtf)
        pasteboard.setString("Strong", forType: .string)
        XCTAssertEqual(PastedText.read(from: pasteboard)?.markdown, "**Strong**")
        // A link copied as a link is its address.
        pasteboard.clearContents()
        pasteboard.setString("<a href=\"https://example.com\">Example</a>", forType: .html)
        pasteboard.setString("https://example.com", forType: .string)
        XCTAssertNil(PastedText.read(from: pasteboard))
    }
}
