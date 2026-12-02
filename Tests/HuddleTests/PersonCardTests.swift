import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// A mention's pill, which shows the person's card on a click (PersonCard.swift): its link,
/// and where that link goes no further.
final class PersonCardTests: XCTestCase {
    func testAPersonsLink() throws {
        for userID in ["@bob:example.org", "@a/b+c=d:example.org:8448", "@ü:x"] {
            let url = try XCTUnwrap(PersonLink.link(userID), userID)
            XCTAssertEqual(url.scheme, PersonLink.scheme)
            XCTAssertEqual(PersonLink.userID(in: url), userID)
        }
        XCTAssertNil(PersonLink.userID(in: URL(string: "https://matrix.to/#/@bob:example.org")!))
        XCTAssertNil(PersonLink.userID(in: URL(string: "\(PersonLink.scheme):bob")!))
    }

    private func pillLinks(_ html: String, keepsLinkText: Bool = false) -> [URL?] {
        let shown = MessageFormatter.render(text: "", html: html, mentionsRoom: false, ownUserID: "@me:example.org",
                                            keepsLinkText: keepsLinkText, name: { _ in nil })
        return shown.runs.filter { $0[MentionAttribute.self] == true }.map(\.link)
    }

    /// Anyone's, yours too, linked or written out: each shows whose card.
    func testAMentionsPillShowsTheirCard() {
        let links = pillLinks(#"<a href="https://matrix.to/#/@bob:example.org">Bob</a>, <a href="https://matrix.to/#/@me:example.org">Me</a>"#)
        XCTAssertEqual(links.map { $0.flatMap(PersonLink.userID(in:)) }, ["@bob:example.org", "@me:example.org"])
        let written = MessageFormatter.render(text: "ask @carol:example.org", html: nil, mentionsRoom: false,
                                              ownUserID: "@me:example.org", name: { _ in nil })
        XCTAssertEqual(written.runs.compactMap(\.link).compactMap(PersonLink.userID(in:)), ["@carol:example.org"])
        // @room is nobody's.
        let room = MessageFormatter.render(text: "@room hi", html: nil, mentionsRoom: true, ownUserID: "", name: { _ in nil })
        XCTAssertTrue(room.runs.compactMap(\.link).isEmpty)
    }

    /// In plain text (previews, alerts), there's nothing to click.
    func testPlainTextHasNoCardsToShow() {
        XCTAssertEqual(pillLinks(#"<a href="https://matrix.to/#/@bob:example.org">Bob</a>"#, keepsLinkText: true), [nil])
    }

    /// Copied, a mention is its name alone, as before: the link is Huddle's own.
    func testACopiedMentionIsItsName() throws {
        let link = try XCTUnwrap(PersonLink.link("@bob:example.org"))
        let copied = CopiedSelection.tidied(NSAttributedString(string: "\u{202F}@Bob\u{202F}", attributes: [.link: link]))
        XCTAssertEqual(copied.string, "@Bob")
        XCTAssertNil(copied.attribute(.link, at: 0, effectiveRange: nil))
    }
}
