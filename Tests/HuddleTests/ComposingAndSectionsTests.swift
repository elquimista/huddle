import XCTest
@testable import Huddle

/// Element's settings for writing messages, followed here (ElementPreferences.swift): Markdown on
/// or off, and emoticons made emoji (TextEmoticons.swift); and collapsible sections in messages
/// (`<details>`, MessageFormatter.swift).
final class ComposingAndSectionsTests: XCTestCase {
    // MARK: Settings

    func testElementsDefaults() {
        XCTAssertTrue(ElementPreference.markdown.defaultValue)
        XCTAssertFalse(ElementPreference.commandReturn.defaultValue)
        XCTAssertFalse(ElementPreference.emoticons.defaultValue)
        XCTAssertTrue(ElementPreference.leadingMention.defaultValue)
        XCTAssertTrue(ElementPreference.emojiSuggestions.defaultValue)
        XCTAssertTrue(ElementPreference.stickers.defaultValue)
        // Its own names for them, as it keeps them in the account's data.
        XCTAssertEqual(ElementPreference.allCases.map(\.rawValue),
                       ["MessageComposerInput.useMarkdown", "MessageComposerInput.ctrlEnterToSend",
                        "MessageComposerInput.autoReplaceEmoji", "MessageComposerInput.insertTrailingColon",
                        "MessageComposerInput.suggestEmoji", "MessageComposerInput.showStickersButton",
                        "showChatEffects", "showCodeLineNumbers", "expandCodeByDefault"])
        XCTAssertTrue(ElementPreference.chatEffects.defaultValue)
        XCTAssertTrue(ElementPreference.codeLineNumbers.defaultValue)
        XCTAssertFalse(ElementPreference.expandedCode.defaultValue)
    }

    // MARK: Code blocks

    func testACodeBlocksLinesAreNumberedAsTheyAre() {
        let code = AttributedString("let a = 1\n\nprint(a)")
        let lines = MessageCodeView.lines(of: code)
        XCTAssertEqual(lines.map { String(code[$0].characters) }, ["let a = 1", "", "print(a)"])
        XCTAssertEqual(MessageCodeView.lines(of: AttributedString("one")).count, 1)
    }

    func testOnlyALongBlockIsCutShort() {
        // Cut short, it keeps most of itself back, never a line or two.
        XCTAssertLessThan(MessageCodeView.shownShort, MessageCodeView.longest - 2)
        let long = AttributedString((1...40).map { "line \($0)" }.joined(separator: "\n"))
        XCTAssertGreaterThan(MessageCodeView.lines(of: long).count, MessageCodeView.longest)
        XCTAssertEqual(CodeBlockPreferences(), CodeBlockPreferences(numbersLines: true, showsInFull: false))
    }

    // MARK: Commands typed in full

    func testReturnRunsACommandTypedInFull() {
        // Ones that do something with nothing after them.
        XCTAssertEqual(SlashCommand.typedInFull("/who"), .who)
        XCTAssertEqual(SlashCommand.typedInFull("/converttodm "), .converttodm)
        XCTAssertEqual(SlashCommand.typedInFull("/part"), .leave, "by another of its names")
        XCTAssertEqual(SlashCommand.typedInFull("/topic"), .topic, "shows the topic")
        XCTAssertEqual(SlashCommand.typedInFull("/shrug"), .shrug)
        // Ones that need more, partly typed ones, and anything else: completed, as before.
        XCTAssertNil(SlashCommand.typedInFull("/invite"))
        XCTAssertNil(SlashCommand.typedInFull("/jumptodate"))
        XCTAssertNil(SlashCommand.typedInFull("/conv"))
        XCTAssertNil(SlashCommand.typedInFull("/who else"))
        XCTAssertNil(SlashCommand.typedInFull("//who"))
        XCTAssertNil(SlashCommand.typedInFull("who"))
    }

    // MARK: Emoticons

    func testEmoticonsAsElementReadsThem() {
        XCTAssertEqual(TextEmoticons.emoji(for: ":)"), "🙂")
        XCTAssertEqual(TextEmoticons.emoji(for: ":-)"), "🙂")
        XCTAssertEqual(TextEmoticons.emoji(for: "<3"), "❤️")
        // In lowercase if not as typed: ":P" and ":p" both, but "xD" isn't "XD"'s.
        XCTAssertEqual(TextEmoticons.emoji(for: ":p"), "😛")
        XCTAssertEqual(TextEmoticons.emoji(for: "xD"), "😆")
        XCTAssertNil(TextEmoticons.emoji(for: "xd"))
        XCTAssertNil(TextEmoticons.emoji(for: "hello"))
        XCTAssertNil(TextEmoticons.emoji(for: ""))
    }

    func testAnEmoticonStandsOnItsOwn() {
        let text = "fine :) "
        let found = TextEmoticons.match(endingAt: text.index(before: text.endIndex), in: text)
        XCTAssertEqual(found.map { String(text[$0.range]) }, ":)")
        XCTAssertEqual(found?.emoji, "🙂")
        // Part of a word or an address: not one.
        let word = "see http:/ "
        XCTAssertNil(TextEmoticons.match(endingAt: word.index(before: word.endIndex), in: word))
        let glued = "hi:) "
        XCTAssertNil(TextEmoticons.match(endingAt: glued.index(before: glued.endIndex), in: glued))
    }

    func testTheLastOneIsReplacedAsItsSent() {
        XCTAssertEqual(TextEmoticons.replacingLast(in: "thanks :D"), "thanks 😄")
        XCTAssertEqual(TextEmoticons.replacingLast(in: "<3"), "❤️")
        XCTAssertEqual(TextEmoticons.replacingLast(in: ":) said earlier"), ":) said earlier")
        XCTAssertEqual(TextEmoticons.replacingLast(in: "`code :)`"), "`code :)`")
        XCTAssertEqual(TextEmoticons.replacingLast(in: "in code :)") { _ in true }, "in code :)")
    }

    // MARK: Markdown off

    private let blob = Emoticon(shortcode: "blob", url: "mxc://example.org/blob")

    func testWithoutMarkdownMessagesGoAsTyped() {
        let parts = MentionComposer.parts(for: "**not bold** and _this_", mentions: [], markdown: false)
        XCTAssertEqual(parts.plain, "**not bold** and _this_")
        XCTAssertNil(parts.html)
        // With Markdown, as ever.
        XCTAssertEqual(MentionComposer.parts(for: "**bold**", mentions: []).html, "<strong>bold</strong>")
    }

    func testWithoutMarkdownMentionsAndCustomEmojiStay() {
        let mention = ComposedMention(label: "@Bob", userID: "@bob:example.org", name: "Bob")
        let parts = MentionComposer.parts(for: "hi @Bob *there* :blob:", mentions: [mention],
                                          emoticons: Emoticons(packs: [EmojiPack(id: "user", name: "Mine", emoticons: [blob])]),
                                          markdown: false)
        XCTAssertEqual(parts.plain, "hi Bob *there* :blob:")
        let html = parts.html ?? ""
        XCTAssertTrue(html.contains("<a href=\"https://matrix.to/#/@bob:example.org\">Bob</a>"), html)
        XCTAssertTrue(html.contains("*there*"), html)
        XCTAssertTrue(html.contains("data-mx-emoticon"), html)
        XCTAssertEqual(parts.mentions?.userIds, ["@bob:example.org"])
    }

    // MARK: Collapsible sections

    private func render(_ html: String, toggled: Set<Int> = [], keepsLinkText: Bool = false) -> AttributedString {
        MessageFormatter.render(text: "", html: html, mentionsRoom: false, ownUserID: "@me:example.org",
                                keepsLinkText: keepsLinkText, toggledSections: toggled) { _ in nil }
    }

    private let section = "<p>Build failed</p><details><summary>Log</summary><pre><code>error: nope</code></pre></details><p>Next</p>"

    func testASectionIsFoldedBehindItsSummary() {
        let shown = render(section)
        XCTAssertEqual(String(shown.characters), "Build failed\n▸\u{00A0}Log\nNext")
        XCTAssertEqual(shown.runs.compactMap(\.link), [CollapsibleSection.link(0)])
    }

    func testAClickOpensIt() {
        let shown = String(render(section, toggled: [0]).characters)
        XCTAssertTrue(shown.hasPrefix("Build failed\n▾\u{00A0}Log\n"), shown)
        XCTAssertTrue(shown.contains("error: nope"), shown)
        XCTAssertTrue(shown.hasSuffix("Next"), shown)
    }

    func testOneSentOpenIsOpenUntilShut() {
        let open = "<details open><summary>Notes</summary>Read me</details>"
        XCTAssertEqual(String(render(open).characters), "▾\u{00A0}Notes\nRead me")
        XCTAssertEqual(String(render(open, toggled: [0]).characters), "▸\u{00A0}Notes")
    }

    func testWithoutASummaryItSaysDetails() {
        XCTAssertEqual(String(render("<details>Hidden</details>").characters), "▸\u{00A0}Details")
    }

    func testSectionsInsideSectionsAreNumberedInOrder() {
        let nested = "<details><summary>Outer</summary><details><summary>Inner</summary>deep</details></details>"
        XCTAssertEqual(String(render(nested).characters), "▸\u{00A0}Outer")
        let opened = String(render(nested, toggled: [0]).characters)
        XCTAssertEqual(opened, "▾\u{00A0}Outer\n▸\u{00A0}Inner")
        XCTAssertEqual(String(render(nested, toggled: [0, 1]).characters), "▾\u{00A0}Outer\n▾\u{00A0}Inner\ndeep")
    }

    func testCopiesAndPlainTextHaveItAll() {
        let copied = String(render(section, keepsLinkText: true).characters)
        XCTAssertTrue(copied.contains("Log"), copied)
        XCTAssertTrue(copied.contains("error: nope"), copied)
        XCTAssertFalse(copied.contains("▸"), copied)
    }
}
