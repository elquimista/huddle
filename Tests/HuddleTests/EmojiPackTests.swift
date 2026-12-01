import XCTest
@testable import Huddle

/// Custom emoji to write with (EmojiPacks.swift): sets read as they're kept, and sent as their
/// pictures where their names are typed.
final class EmojiPackTests: XCTestCase {
    private let blob = Emoticon(shortcode: "blob", url: "mxc://example.org/blob")
    private let cat = Emoticon(shortcode: "blob_cat", url: "mxc://example.org/cat", body: "A cat")

    private var emoticons: Emoticons {
        Emoticons(packs: [EmojiPack(id: "user", name: "Mine", emoticons: [blob, cat])])
    }

    private func parts(_ text: String, mentions: [ComposedMention] = []) -> MentionComposer.Parts {
        MentionComposer.parts(for: text, mentions: mentions, emoticons: emoticons)
    }

    // MARK: Sets

    func testASetIsReadAsKept() throws {
        let json = """
        {"pack": {"display_name": "Blobs", "usage": ["emoticon", "sticker"]},
         "images": {"wave": {"url": "mxc://a/wave", "body": "Waving"},
                    "sticker_only": {"url": "mxc://a/s", "usage": ["sticker"]},
                    "bad name": {"url": "mxc://a/b"},
                    "web": {"url": "https://a/web.png"},
                    "ok": {"url": "mxc://a/ok"}}}
        """
        let pack = try XCTUnwrap(EmojiPack(id: "user", json: json, name: "Your Emoji"))
        XCTAssertEqual(pack.name, "Blobs")
        // For writing with, in order of their names: not stickers, nor names that can't be
        // typed, nor pictures that aren't on a Matrix server.
        XCTAssertEqual(pack.emoticons.map(\.shortcode), ["ok", "wave"])
        XCTAssertEqual(pack.emoticons.last?.body, "Waving")
    }

    func testASetWithoutANameOrUsesIsForWritingWith() throws {
        let pack = try XCTUnwrap(EmojiPack(id: "!r|", json: #"{"images": {"a": {"url": "mxc://a/a"}}}"#, name: "General"))
        XCTAssertEqual(pack.name, "General")
        XCTAssertEqual(pack.emoticons.map(\.shortcode), ["a"])
        // Only for stickers, the set as a whole: nothing to write with, but stickers to send.
        let stickers = EmojiPack(id: "x", json: #"{"pack": {"usage": ["sticker"]}, "images": {"a": {"url": "mxc://a/a"}}}"#, name: "x")
        XCTAssertEqual(stickers?.emoticons.count, 0)
        XCTAssertEqual(stickers?.stickers.map(\.shortcode), ["a"])
        XCTAssertNil(EmojiPack(id: "x", json: "{}", name: "x"))
    }

    func testRoomsChosenForEverywhere() {
        let json = #"{"rooms": {"!b:x": {"": {}}, "!a:x": {"cats": {}, "": {}}}}"#
        let listed = EmojiPack.roomsListed(in: json)
        XCTAssertEqual(listed.map(\.roomID), ["!a:x", "!a:x", "!b:x"])
        XCTAssertEqual(listed.map(\.stateKey), ["", "cats", ""])
        XCTAssertTrue(EmojiPack.roomsListed(in: nil).isEmpty)
    }

    /// Two sets with an emoji of the same name: the first's is the one its name sends.
    func testTheFirstSetsEmojiWinsItsName() {
        let other = Emoticon(shortcode: "blob", url: "mxc://example.org/other")
        let both = Emoticons(packs: [EmojiPack(id: "user", name: "Mine", emoticons: [blob]),
                                     EmojiPack(id: "!r|", name: "Room", emoticons: [other])])
        XCTAssertEqual(both.emoticon(forShortcode: "blob")?.url, blob.url)
        XCTAssertEqual(both.emoticon(forURL: other.url)?.shortcode, "blob")
        XCTAssertEqual(both.search("blob").map(\.url), [blob.url])
    }

    func testSearch() {
        XCTAssertEqual(emoticons.search("blob").map(\.shortcode), ["blob", "blob_cat"])
        XCTAssertEqual(emoticons.search("blobc").map(\.shortcode), ["blob_cat"])
        // A word of its name, or of its description.
        XCTAssertEqual(emoticons.search("cat").map(\.shortcode), ["blob_cat"])
        XCTAssertTrue(emoticons.search("dog").isEmpty)
    }

    // MARK: Sending

    func testANameTypedSendsItsPicture() {
        let sent = parts("Morning :blob: all")
        XCTAssertEqual(sent.plain, "Morning :blob: all")
        XCTAssertEqual(sent.html, "Morning \(blob.html) all")
        XCTAssertEqual(blob.html, #"<img data-mx-emoticon src="mxc://example.org/blob" alt=":blob:" title=":blob:" height="32">"#)
    }

    func testOnlyNamesOfEmojiInTheSets() {
        XCTAssertNil(parts("Morning :unknown: all").html)
        XCTAssertNil(parts("at 10:30:45 and a:blob:").html)
        XCTAssertEqual(parts(":blob::blob_cat:").html, blob.html + cat.html)
        XCTAssertEqual(parts("(:blob:)").html, "(\(blob.html))")
    }

    /// In code, or a link's text, a name is only what was typed.
    func testNamesInCodeStayAsTyped() {
        XCTAssertEqual(parts("`:blob:` and :blob:").html, "<code>:blob:</code> and \(blob.html)")
        XCTAssertEqual(parts("```\n:blob:\n```").html, "<pre><code>:blob:\n</code></pre>")
    }

    func testWithMarkdownAndMentions() {
        let bob = ComposedMention(label: "@Bob", userID: "@bob:example.org", name: "Bob")
        let sent = parts("**hi** @Bob :blob:", mentions: [bob])
        XCTAssertEqual(sent.plain, "**hi** Bob :blob:")
        XCTAssertEqual(sent.html, "<strong>hi</strong> <a href=\"https://matrix.to/#/@bob:example.org\">Bob</a> \(blob.html)")
        XCTAssertEqual(sent.mentions?.userIds, ["@bob:example.org"])
    }

    func testWithNoSetsNothingChanges() {
        XCTAssertNil(MentionComposer.parts(for: "Morning :blob: all", mentions: []).html)
    }

    /// Editing a message keeps its custom emoji, though gone from the sets since.
    func testEmojiInAMessagesHTML() {
        let html = "Hi \(blob.html) and <img src=\"mxc://x/plain\" alt=\"pic\"> and <IMG data-mx-emoticon alt=\":cat:\" src=\"mxc://x/cat\">"
        let used = Emoticons.used(inHTML: html)
        XCTAssertEqual(used.map(\.shortcode), ["blob", "cat"])
        XCTAssertEqual(used.map(\.url), [blob.url, "mxc://x/cat"])
        let editing = Emoticons.none.adding(used)
        XCTAssertEqual(MentionComposer.parts(for: ":cat:", mentions: [], emoticons: editing).html,
                       Emoticon(shortcode: "cat", url: "mxc://x/cat").html)
    }

    // MARK: Suggestions

    @MainActor func testSuggestionsMixBoth() {
        let tada = Emoticon(shortcode: "tada", url: "mxc://x/tada")
        let tadaWave = Emoticon(shortcode: "tada_wave", url: "mxc://x/tw")
        let set = Emoticons(packs: [EmojiPack(id: "user", name: "Mine", emoticons: [tada, tadaWave])])
        let found = EmojiChoice.suggestions(for: "tada", custom: set, limit: 6)
        // The custom one it names exactly, then Unicode's, then other custom ones.
        guard found.count >= 3 else { return XCTFail("\(found.map(\.key))") }
        XCTAssertEqual(found[0].key, tada.url)
        XCTAssertEqual(found[1].key, "🎉")
        XCTAssertEqual(found[2].key, tadaWave.url)
        XCTAssertEqual(EmojiChoice.suggestions(for: "tada", custom: .none, limit: 6).first?.key, "🎉")
    }
}
