import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// Rooms linked to with "#" (RoomLinks.swift), and spoilers within a message marked `||so||`
/// (MentionComposer.swift): as sent, as shown, and back in the field to edit.
final class RoomLinkAndSpoilerTests: XCTestCase {
    private let general = ComposedMention(label: "#General", userID: nil, name: "General",
                                          roomLink: "#general:example.org")
    private let bob = ComposedMention(label: "@Bob", userID: "@bob:example.org", name: "Bob")

    // MARK: Room links

    func testWhereALinkGoes() {
        XCTAssertEqual(RoomLink.target(alias: "#general:example.org", roomID: "!abc:example.org", server: "example.org"),
                       "#general:example.org")
        XCTAssertEqual(RoomLink.target(alias: nil, roomID: "!abc:example.org", server: "example.org"),
                       "!abc:example.org?via=example.org")
        XCTAssertEqual(RoomLink.url(for: "#general:example.org"), "https://matrix.to/#/%23general:example.org")
        XCTAssertEqual(RoomLink.url(for: "!abc:example.org?via=example.org"), "https://matrix.to/#/!abc:example.org?via=example.org")
    }

    func testWhichLinksGoToRooms() {
        XCTAssertEqual(RoomLink.target(of: "https://matrix.to/#/%23general:example.org"), "#general:example.org")
        XCTAssertEqual(RoomLink.target(of: "https://matrix.to/#/#general:example.org"), "#general:example.org")
        XCTAssertEqual(RoomLink.target(of: "https://matrix.to/#/!abc:example.org?via=a.org&via=b.org"),
                       "!abc:example.org?via=a.org&via=b.org")
        XCTAssertEqual(RoomLink.target(of: "matrix:r/general:example.org"), "#general:example.org")
        XCTAssertEqual(RoomLink.target(of: "matrix:roomid/abc:example.org?via=example.org"), "!abc:example.org?via=example.org")
        // An ID without its server, as since room version 12; an address must have one.
        XCTAssertEqual(RoomLink.target(of: "https://matrix.to/#/!kOcFeV7Fr2oV?via=localhost"), "!kOcFeV7Fr2oV?via=localhost")
        XCTAssertNil(RoomLink.target(of: "https://matrix.to/#/%23general"))
        // A person, a message in a room, anything else: not a room.
        XCTAssertNil(RoomLink.target(of: "https://matrix.to/#/@bob:example.org"))
        XCTAssertNil(RoomLink.target(of: "https://matrix.to/#/!abc:example.org/$event?via=example.org"))
        XCTAssertNil(RoomLink.target(of: "https://example.org/#/general"))
        XCTAssertNil(RoomLink.target(of: "https://matrix.to/#/#"))
        XCTAssertEqual(RoomLink.room(of: "!abc:example.org?via=example.org"), "!abc:example.org")
        XCTAssertEqual(RoomLinkJoin(target: "!abc?via=a.org&via=b%2Eorg&x=y").via, ["a.org", "b.org"])
    }

    func testARoomIsSentAsItsLink() {
        let parts = MentionComposer.parts(for: "see **#General** and @Bob", mentions: [general, bob])
        XCTAssertEqual(parts.plain, "see **#General** and Bob")
        XCTAssertEqual(parts.html, "see <strong><a href=\"https://matrix.to/#/%23general:example.org\">#General</a></strong>"
                       + " and <a href=\"https://matrix.to/#/@bob:example.org\">Bob</a>")
        // Linking to a room mentions nobody.
        XCTAssertEqual(parts.mentions?.userIds, ["@bob:example.org"])
        XCTAssertEqual(parts.mentions?.room, false)
        let alone = MentionComposer.parts(for: "over in #General", mentions: [general])
        XCTAssertEqual(alone.html, "over in <a href=\"https://matrix.to/#/%23general:example.org\">#General</a>")
        XCTAssertNil(alone.mentions)
        // In code it's what was typed.
        XCTAssertEqual(MentionComposer.parts(for: "`#General`", mentions: [general]).html, "<code>#General</code>")
    }

    /// /plain and the like: a room's link, all the HTML there is.
    func testAPlainMessageLinksRoomsToo() {
        let parts = MentionComposer.plainParts(for: "in #General *now*", mentions: [general])
        XCTAssertEqual(parts.plain, "in #General *now*")
        XCTAssertEqual(parts.html, "in <a href=\"https://matrix.to/#/%23general:example.org\">#General</a> *now*")
        XCTAssertNil(parts.mentions)
    }

    /// Editing it: the room's "#Name" back as typed, still its link.
    func testARoomLinkReadsBackForEditing() {
        let html = "see <a href=\"https://matrix.to/#/%23general:example.org\">#General</a> and"
            + " <a href=\"https://matrix.to/#/@bob:example.org\">Bob</a>"
        let draft = MentionComposer.draft(body: "see #General and Bob", html: html, mentionsRoom: false)
        XCTAssertEqual(draft.text, "see #General and @Bob")
        XCTAssertEqual(draft.mentions.first, general)
        XCTAssertEqual(draft.mentions.last?.userID, "@bob:example.org")
        XCTAssertEqual(MentionComposer.parts(for: draft.text, mentions: draft.mentions).html, html)
    }

    private func render(_ html: String, rooms: [String: String] = [:]) -> AttributedString {
        MessageFormatter.render(text: "", html: html, mentionsRoom: false, ownUserID: "@me:example.org",
                                name: { _ in nil }, roomName: { rooms[$0] })
    }

    /// A room the account is in reads by its name, whatever the link says, and its pill opens it.
    func testAKnownRoomIsItsPill() throws {
        let shown = render(#"in <a href="https://matrix.to/#/%23general:example.org">#Elsewhere</a>!"#,
                           rooms: ["#general:example.org": "General"])
        XCTAssertEqual(String(shown.characters), "in \u{202F}#General\u{202F}!")
        let pill = try XCTUnwrap(shown.runs.first { $0[MentionAttribute.self] == true })
        XCTAssertEqual(pill.link?.absoluteString, "https://matrix.to/#/%23general:example.org")
        XCTAssertEqual(RoomLink.target(of: try XCTUnwrap(pill.link).absoluteString), "#general:example.org")
        // By its ID too.
        let byID = render(#"<a href="https://matrix.to/#/!abc:example.org?via=example.org">a room</a>"#,
                          rooms: ["!abc:example.org": "Plans"])
        XCTAssertEqual(String(byID.characters), "\u{202F}#Plans\u{202F}")
    }

    /// One it isn't in: its address, not the sender's words; one with only an ID stays a link.
    func testAnUnknownRoom() {
        let byAddress = render(#"<a href="https://matrix.to/#/%23other:example.org">#General</a>"#)
        XCTAssertEqual(String(byAddress.characters), "\u{202F}#other:example.org\u{202F}")
        let byID = render(#"<a href="https://matrix.to/#/!abc:example.org">this one</a>"#)
        XCTAssertEqual(String(byID.characters), "this one")
        XCTAssertFalse(byID.runs.contains { $0[MentionAttribute.self] == true })
        XCTAssertNotNil(byID.runs.first?.link)
    }

    /// In a preview or an alert, the sender's words.
    func testPlainTextSaysTheLinksText() {
        let plain = MessageFormatter.plainText(text: "x", formatted: FormattedBody(
            format: .html, body: #"see <a href="https://matrix.to/#/%23general:example.org">#General</a>"#))
        XCTAssertEqual(plain, "see #General")
    }

    func testTheJoinQuestion() {
        var join = RoomLinkJoin(target: "#book:example.org")
        XCTAssertEqual(join.title, "Join #book:example.org?")
        XCTAssertEqual(join.message, "You’re not in this room yet.")
        join.name = "Book club"
        join.members = 3
        XCTAssertEqual(join.title, "Join “Book club”?")
        XCTAssertEqual(join.message, "You’re not in this room yet. 3 people are in it.")
        join.isSpace = true
        join.members = 1
        XCTAssertEqual(join.title, "Join the space “Book club”?")
        XCTAssertEqual(join.message, "You’re not in this space yet. 1 person is in it.")
        XCTAssertEqual(RoomLinkJoin(target: "!abc?via=x").title, "Join this room?")
    }

    func testTheRoomsAMessageLinksTo() {
        let html = #"<a href="https://matrix.to/#/%23a:x">#A</a> <a href='https://matrix.to/#/!b:x?via=x'>B</a>"#
            + #" <a href="https://matrix.to/#/@c:x">C</a> <a href="https://example.org">D</a>"#
        XCTAssertEqual(MessageFormatter.roomsLinked(in: html), ["#a:x", "!b:x"])
        XCTAssertEqual(MessageFormatter.roomsLinked(in: "<b>none</b>"), [])
    }

    // MARK: Spoilers

    func testASpoilerWithinAMessage() {
        let parts = MentionComposer.parts(for: "the butler ||did it|| in the end", mentions: [])
        XCTAssertEqual(parts.html, "the butler <span data-mx-spoiler>did it</span> in the end")
        // Alerts and apps without HTML say only that it's there.
        XCTAssertEqual(parts.plain, "the butler [Spoiler] in the end")
    }

    func testSpoilersWithFormattingAndMentions() {
        let parts = MentionComposer.parts(for: "||**@Bob**|| and ||two||", mentions: [bob])
        XCTAssertEqual(parts.html, "<span data-mx-spoiler><strong><a href=\"https://matrix.to/#/@bob:example.org\">Bob</a></strong></span>"
                       + " and <span data-mx-spoiler>two</span>")
        XCTAssertEqual(parts.plain, "[Spoiler] and [Spoiler]")
        XCTAssertEqual(parts.mentions?.userIds, ["@bob:example.org"])
        // Bold round it.
        XCTAssertEqual(MentionComposer.parts(for: "**||x||**", mentions: []).html,
                       "<strong><span data-mx-spoiler>x</span></strong>")
    }

    /// "||" that don't make one stay as typed: alone, round nothing, in code, across
    /// paragraphs, or crossing bold.
    func testWhatIsntASpoiler() {
        XCTAssertNil(MentionComposer.parts(for: "a || b", mentions: []).html)
        XCTAssertNil(MentionComposer.parts(for: "a |||| b", mentions: []).html)
        XCTAssertNil(MentionComposer.parts(for: "a || || b", mentions: []).html)
        XCTAssertEqual(MentionComposer.parts(for: "`a || b || c`", mentions: []).html, "<code>a || b || c</code>")
        XCTAssertEqual(MentionComposer.parts(for: "```\n||x||\n```", mentions: []).html, "<pre><code>||x||\n</code></pre>")
        XCTAssertEqual(MentionComposer.parts(for: "||one\n\ntwo||", mentions: []).plain, "||one\n\ntwo||")
        let crossing = MentionComposer.parts(for: "||a **b|| c**", mentions: [])
        XCTAssertEqual(crossing.plain, "||a **b|| c**")
        XCTAssertEqual(crossing.html, "||a <strong>b|| c</strong>")
        // One pair made, one "||" left over.
        XCTAssertEqual(MentionComposer.parts(for: "||x|| y ||", mentions: []).html,
                       "<span data-mx-spoiler>x</span> y ||")
    }

    /// Editing it: each "[Spoiler]" what it hid, between "||"s again.
    func testASpoilerReadsBackForEditing() {
        let sent = MentionComposer.parts(for: "the butler ||did **it**|| and ||@Bob|| knew", mentions: [bob])
        let draft = MentionComposer.draft(body: sent.plain, html: sent.html, mentionsRoom: false)
        XCTAssertEqual(draft.text, "the butler ||did **it**|| and ||@Bob|| knew")
        XCTAssertEqual(draft.mentions.map(\.userID), ["@bob:example.org"])
        XCTAssertEqual(MentionComposer.parts(for: draft.text, mentions: draft.mentions).html, sent.html)
        // A "[Spoiler]" typed as such, after them, stays.
        XCTAssertEqual(InlineSpoilers.restore(in: "[Spoiler] and [Spoiler]",
                                              from: "<span data-mx-spoiler>a</span> and [Spoiler]"),
                       "||a|| and [Spoiler]")
    }

    /// Shown, as any client's spoiler is: hidden until clicked.
    func testASpoilerSentIsShownHidden() throws {
        let html = try XCTUnwrap(MentionComposer.parts(for: "it was ||Bob||", mentions: []).html)
        let shown = MessageFormatter.render(text: "", html: html, mentionsRoom: false, ownUserID: "", name: { _ in nil })
        XCTAssertEqual(String(shown.characters), "it was \u{202F}Spoiler\u{202F}")
    }
}

/// Format ▸ Spoiler (ComposerFormat.swift).
@MainActor
final class SpoilerFormatTests: XCTestCase {
    private func apply(_ text: String, selecting range: NSRange) -> (String, NSRange) {
        let editor = NSTextView()
        editor.string = text
        editor.setSelectedRange(range)
        ComposerFormat.apply(.spoiler, in: editor)
        return (editor.string, editor.selectedRange())
    }

    func testOnAndOff() {
        let on = apply("the end", selecting: NSRange(location: 4, length: 3))
        XCTAssertEqual(on.0, "the ||end||")
        XCTAssertEqual(on.1, NSRange(location: 6, length: 3))
        let off = apply(on.0, selecting: on.1)
        XCTAssertEqual(off.0, "the end")
        // Nothing selected: the marks to type between.
        let empty = apply("see ", selecting: NSRange(location: 4, length: 0))
        XCTAssertEqual(empty.0, "see ||||")
        XCTAssertEqual(empty.1, NSRange(location: 6, length: 0))
    }
}
