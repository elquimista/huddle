import MatrixRustSDK
import XCTest
@testable import Huddle

/// Commands typed in a message field (SlashCommands.swift), and the messages they send
/// (MentionComposer.swift).
final class SlashCommandTests: XCTestCase {
    private func action(_ typed: String) -> Result<SlashCommand.Action, SlashCommand.Problem>? {
        guard case .command(let command, let arguments) = SlashCommand.read(typed) else { return nil }
        return command.action(arguments: arguments, ownServer: "example.org")
    }

    private func succeeds(_ typed: String) -> SlashCommand.Action? {
        guard case .success(let action)? = action(typed) else { return nil }
        return action
    }

    private func fails(_ typed: String) -> Bool {
        if case .failure? = action(typed) { return true }
        return false
    }

    func testReadingWhatsTyped() {
        XCTAssertEqual(SlashCommand.read("hello"), .message("hello"))
        XCTAssertEqual(SlashCommand.read("/me waves\nhello"), .command(.me, arguments: "waves\nhello"))
        XCTAssertEqual(SlashCommand.read("/KICK @a:b.org"), .command(.remove, arguments: "@a:b.org"))
        XCTAssertEqual(SlashCommand.read("/j #room"), .command(.join, arguments: "#room"))
        // "//" sends a message starting with "/"; a "/" and a word that's no command, nothing.
        XCTAssertEqual(SlashCommand.read("//usr/bin is where"), .message("/usr/bin is where"))
        XCTAssertEqual(SlashCommand.read("/usr/bin is where"), .unknown("usr/bin"))
        XCTAssertEqual(SlashCommand.read("/"), .message("/"))
    }

    func testSending() {
        XCTAssertEqual(succeeds("/me waves"), .emote("waves"))
        XCTAssertEqual(succeeds("/spoiler **he** did it"), .spoiler("**he** did it"))
        XCTAssertEqual(succeeds("/plain *as typed*"), .plain("*as typed*"))
        XCTAssertEqual(succeeds("/html <b>hi</b>"), .html("<b>hi</b>"))
        XCTAssertTrue(fails("/me"))
        XCTAssertEqual(succeeds("/shrug"), .plain("¯\\_(ツ)_/¯"))
        XCTAssertEqual(succeeds("/shrug oh well"), .plain("¯\\_(ツ)_/¯ oh well"))
    }

    /// Character for character as Element sends them, which other people's apps may know.
    func testEmoticonsAreElements() {
        let scalars: [SlashCommand: [UInt32]] = [
            .shrug: [0xaf, 0x5c, 0x5f, 0x28, 0x30c4, 0x29, 0x5f, 0x2f, 0xaf],
            .tableflip: [0x28, 0x256f, 0xb0, 0x25a1, 0xb0, 0xff09, 0x256f, 0xfe35, 0x20, 0x253b, 0x2501, 0x253b],
            .unflip: [0x252c, 0x2500, 0x2500, 0x252c, 0x20, 0x30ce, 0x28, 0x20, 0x309c, 0x2d, 0x309c, 0x30ce, 0x29],
            .lenny: [0x28, 0x20, 0x361, 0xb0, 0x20, 0x35c, 0x296, 0x20, 0x361, 0xb0, 0x29],
        ]
        for (command, expected) in scalars {
            XCTAssertEqual(command.emoticon?.unicodeScalars.map(\.value), expected, command.rawValue)
        }
    }

    func testChangingTheRoom() {
        XCTAssertEqual(succeeds("/topic"), .showTopic)
        XCTAssertEqual(succeeds("/topic Lunch plans"), .setTopic("Lunch plans"))
        XCTAssertEqual(succeeds("/roomname Lunch"), .setRoomName("Lunch"))
        XCTAssertTrue(fails("/roomname"))
        XCTAssertEqual(succeeds("/invite @alex:example.org"), .invite(userID: "@alex:example.org"))
        XCTAssertTrue(fails("/invite alex:example.org"))
        XCTAssertTrue(fails("/invite @alex:example.org @sam:example.org"))
        XCTAssertEqual(succeeds("/leave"), .leave)
        XCTAssertTrue(fails("/leave #elsewhere:example.org"))
        XCTAssertEqual(succeeds("/remove @alex:example.org"), .remove(userID: "@alex:example.org", reason: nil))
        XCTAssertEqual(succeeds("/kick @alex:example.org being rude"),
                       .remove(userID: "@alex:example.org", reason: "being rude"))
        XCTAssertEqual(succeeds("/op @alex:example.org"), .setPowerLevel(userID: "@alex:example.org", level: 50))
        XCTAssertEqual(succeeds("/op @alex:example.org 100"), .setPowerLevel(userID: "@alex:example.org", level: 100))
        XCTAssertTrue(fails("/op @alex:example.org lots"))
        XCTAssertEqual(succeeds("/deop @alex:example.org"), .setPowerLevel(userID: "@alex:example.org", level: nil))
        XCTAssertEqual(succeeds("/nick Alex"), .setDisplayName("Alex"))
        XCTAssertEqual(succeeds("/msg @alex:example.org"), .message(userID: "@alex:example.org", text: nil))
        XCTAssertEqual(succeeds("/msg @alex:example.org hi there"), .message(userID: "@alex:example.org", text: "hi there"))
        XCTAssertEqual(succeeds("/ban @alex:example.org"), .ban(userID: "@alex:example.org", reason: nil))
        XCTAssertEqual(succeeds("/ban @alex:example.org spamming links"),
                       .ban(userID: "@alex:example.org", reason: "spamming links"))
        XCTAssertTrue(fails("/ban"))
        XCTAssertEqual(succeeds("/unban @alex:example.org"), .unban(userID: "@alex:example.org"))
        XCTAssertTrue(fails("/unban @alex:example.org sorry"))
        XCTAssertEqual(succeeds("/whois @alex:example.org"), .whois(userID: "@alex:example.org"))
        XCTAssertTrue(fails("/whois al ex"))
    }

    /// Someone by their username alone, to be looked up before the command runs.
    func testAUsernameStandsForSomeone() {
        XCTAssertEqual(succeeds("/invite alex"), .invite(userID: "alex"))
        XCTAssertEqual(succeeds("/op @alex 100"), .setPowerLevel(userID: "@alex", level: 100))
        XCTAssertEqual(succeeds("/msg alex hi there"), .message(userID: "alex", text: "hi there"))
        XCTAssertEqual(succeeds("/ban alex spamming")?.with(person: "@alex:example.org"),
                       .ban(userID: "@alex:example.org", reason: "spamming"))
        XCTAssertEqual(succeeds("/ban alex spamming")?.person, "alex")
        XCTAssertNil(succeeds("/leave")?.person)
        XCTAssertTrue(fails("/whois alex:example.org"))
        XCTAssertTrue(fails("/whois a@b"))
        XCTAssertEqual(SlashCommand.username("@Alex"), "alex")
    }

    /// A username is whoever in the room has it, whatever their server, and never a display name.
    func testFindingWhoAUsernameIs() {
        let room = ["@bob:a.org", "@bobby:a.org", "@carol:a.org"]
        XCTAssertEqual(SlashCommand.match("bob", among: room), .one("@bob:a.org"))
        XCTAssertEqual(SlashCommand.match("@Bob", among: room), .one("@bob:a.org"))
        XCTAssertEqual(SlashCommand.match("dave", among: room), .nobody)
        XCTAssertEqual(SlashCommand.match("bob", among: room + ["@bob:b.org"]), .several(["@bob:a.org", "@bob:b.org"]))
        // Whom it's looked for among, and whether it may be someone on this server instead.
        XCTAssertTrue(SlashCommand.remove.pool.includes(.invite))
        XCTAssertFalse(SlashCommand.remove.pool.includes(.leave))
        XCTAssertTrue(SlashCommand.invite.pool.includes(.leave))
        XCTAssertTrue(SlashCommand.unban.pool.includes(.ban))
        XCTAssertFalse(SlashCommand.unban.pool.includes(.join))
        XCTAssertEqual(SlashCommand.allCases.filter(\.looksBeyondRoom), [.invite, .msg, .whois, .ignore])
        // /unignore looks among those ignored, not the room.
        XCTAssertEqual(SlashCommand.unignore.pool, .ignored)
        XCTAssertFalse(SlashCommand.unignore.pool.includes(.join))
    }

    func testWhyAUsernameWontDo() {
        XCTAssertEqual(SlashCommand.ban.problem(with: "bob", .several(["@bob:a.org", "@bob:b.org"])).message,
                       "“bob” could be @bob:a.org or @bob:b.org. Type the one you mean in full.")
        let many = (1...5).map { "@bob:s\($0).org" }
        XCTAssertEqual(SlashCommand.ban.problem(with: "@bob", .several(many)).message,
                       "“bob” could be @bob:s1.org, @bob:s2.org, @bob:s3.org or 2 others. Type the one you mean in full.")
        XCTAssertEqual(SlashCommand.op.problem(with: "dave", .nobody).message,
                       "Nobody in this room has the username “dave”. Type their full Matrix ID.")
        XCTAssertEqual(SlashCommand.unban.problem(with: "dave", .nobody).message,
                       "Nobody banned from this room has the username “dave”. Type their full Matrix ID.")
        XCTAssertEqual(SlashCommand.unignore.problem(with: "dave", .nobody).message,
                       "Nobody you’re ignoring has the username “dave”. Type their full Matrix ID.")
    }

    func testIgnoring() {
        XCTAssertEqual(succeeds("/ignore @alex:example.org"), .ignore(userID: "@alex:example.org"))
        XCTAssertEqual(succeeds("/unignore alex"), .unignore(userID: "alex"))
        XCTAssertEqual(succeeds("/ignore alex")?.with(person: "@alex:example.org"), .ignore(userID: "@alex:example.org"))
        XCTAssertTrue(fails("/ignore"))
        XCTAssertTrue(fails("/ignore @alex:example.org now"))
        XCTAssertEqual(SlashCommand.matching("ig"), [.ignore])
        XCTAssertEqual(SlashCommand.matching("un"), [.unflip, .unban, .unmute, .unignore])
    }

    /// What /whois says: who, and where they stand in the room.
    func testWhoIs() {
        XCTAssertEqual(SlashCommand.whoIs("@bob:example.org", name: "Bob Lee",
                                          standing: SlashCommand.standing(.join, role: .moderator, powerLevel: .value(value: 50))),
                       "Bob Lee · @bob:example.org · Moderator in this room (power level 50)")
        // No name, or only the ID as one: the ID once.
        XCTAssertEqual(SlashCommand.whoIs("@bob:example.org", name: nil, standing: "Not in this room"),
                       "@bob:example.org · Not in this room")
        XCTAssertEqual(SlashCommand.whoIs("@bob:example.org", name: "@bob:example.org", standing: "x"), "@bob:example.org · x")
        XCTAssertEqual(SlashCommand.standing(.join, role: .creator, powerLevel: .infinite), "Owner of this room")
        XCTAssertEqual(SlashCommand.standing(.join, role: .administrator, powerLevel: .value(value: 100)),
                       "Admin in this room (power level 100)")
        XCTAssertEqual(SlashCommand.standing(.join), "Member of this room")
        XCTAssertEqual(SlashCommand.standing(.join, powerLevel: .value(value: 10)), "Member of this room (power level 10)")
        XCTAssertEqual(SlashCommand.standing(.invite), "Invited to this room")
        XCTAssertEqual(SlashCommand.standing(.leave), "No longer in this room")
        XCTAssertEqual(SlashCommand.standing(.ban, reason: " spamming "), "Banned from this room: spamming")
        XCTAssertEqual(SlashCommand.standing(.ban), "Banned from this room")
        XCTAssertEqual(SlashCommand.standing(nil), "Not in this room")
    }

    func testRoomAddresses() {
        XCTAssertEqual(succeeds("/join #lunch:example.com"), .join(address: "#lunch:example.com"))
        // Without a server, this account's.
        XCTAssertEqual(succeeds("/join #lunch"), .join(address: "#lunch:example.org"))
        XCTAssertEqual(succeeds("/join !abc:example.com"), .join(address: "!abc:example.com"))
        // A room ID of version 12 and on has no server.
        XCTAssertEqual(succeeds("/join !PfIka4PKiMdRVTV2"), .join(address: "!PfIka4PKiMdRVTV2"))
        XCTAssertEqual(succeeds("/join https://matrix.to/#/%23lunch:example.com?via=example.com"),
                       .join(address: "#lunch:example.com"))
        XCTAssertTrue(fails("/join lunch"))
        XCTAssertTrue(fails("/join #"))
    }

    /// A mention picked from the suggestions stands for the person's Matrix ID at the start of
    /// what follows a command; later ones stay mentions.
    func testAMentionStandsForItsMatrixID() {
        let bob = ComposedMention(label: "@Bob Lee", userID: "@bob:example.org", name: "Bob Lee")
        let b = ComposedMention(label: "@Bob", userID: "@b:example.org", name: "Bob")
        XCTAssertEqual(SlashCommand.replacingLeadingMention(in: "@Bob Lee spamming", [b, bob]), "@bob:example.org spamming")
        XCTAssertEqual(SlashCommand.replacingLeadingMention(in: "@Bob hi @Bob Lee", [b, bob]), "@b:example.org hi @Bob Lee")
        XCTAssertEqual(SlashCommand.replacingLeadingMention(in: "@Bobby", [b]), "@Bobby")
    }

    func testSuggestions() {
        XCTAssertEqual(SlashCommand.matching("").count, SlashCommand.allCases.count)
        XCTAssertEqual(SlashCommand.matching("to"), [.topic, .tableflip].filter { $0.rawValue.hasPrefix("to") })
        // By another name, after those by their own.
        XCTAssertEqual(SlashCommand.matching("k"), [.remove])
        XCTAssertEqual(SlashCommand.matching("p"), [.plain, .leave])
        // Those this account may not use are left out.
        XCTAssertEqual(SlashCommand.matching("o", allowed: { $0 != .roles }), [])
        XCTAssertEqual(SlashCommand.matching("o"), [.op])
        XCTAssertEqual(SlashCommand.matching("u"), [.unflip, .unban, .unmute, .unignore])
        XCTAssertEqual(SlashCommand.matching("u", allowed: { $0 != .ban }), [.unflip, .unmute, .unignore])
        XCTAssertEqual(SlashCommand.matching("w"), [.who, .whois])
        XCTAssertEqual(SlashCommand.matching("roomav", allowed: { $0 != .avatar }), [])
    }

    // MARK: The room as you have it, and yourself

    func testMutingWhoAndSearch() {
        XCTAssertEqual(succeeds("/mute"), .setMuted(true))
        XCTAssertEqual(succeeds("/unmute"), .setMuted(false))
        XCTAssertTrue(fails("/mute everything"))
        XCTAssertEqual(succeeds("/who"), .listMembers)
        XCTAssertEqual(succeeds("/search lunch plans"), .search("lunch plans"))
        XCTAssertEqual(succeeds("/search"), .search(""))
        XCTAssertEqual(succeeds("/away"), .toggleAway)
        XCTAssertTrue(fails("/away for lunch"))
    }

    func testANameAndPicturesOfYourOwn() {
        XCTAssertEqual(succeeds("/myroomnick Bobby"), .setRoomDisplayName("Bobby"))
        // Nothing after it: your own name again.
        XCTAssertEqual(succeeds("/myroomnick"), .setRoomDisplayName(nil))
        XCTAssertEqual(succeeds("/myavatar"), .setAvatar(nil))
        XCTAssertEqual(succeeds("/myavatar mxc://example.org/AbC_1-2"), .setAvatar("mxc://example.org/AbC_1-2"))
        XCTAssertEqual(succeeds("/roomavatar mxc://example.org/pic"), .setRoomAvatar("mxc://example.org/pic"))
        XCTAssertEqual(succeeds("/myroomavatar"), .setRoomMemberAvatar(nil))
        XCTAssertTrue(fails("/myavatar https://example.org/me.png"))
        XCTAssertTrue(fails("/myroomavatar mxc://example.org/a mxc://example.org/b"))
        XCTAssertEqual(SlashCommand.roomavatar.needs, .avatar)
    }

    func testWhoIsHere() {
        XCTAssertEqual(SlashCommand.whoIsHere(["you", "Bob"]), "2 members: you and Bob.")
        XCTAssertEqual(SlashCommand.whoIsHere(["you"], invited: 2), "1 member: you; 2 invited.")
        let many = ["you"] + (1...11).map { "P\($0)" }
        XCTAssertEqual(SlashCommand.whoIsHere(many),
                       "12 members: you, P1, P2, P3, P4, P5, P6 and 5 others. Room Info lists them all.")
    }

    // MARK: What's sent

    private let bob = ComposedMention(label: "@Bob", userID: "@bob:example.org", name: "Bob")

    func testPlainIsSentAsTyped() {
        let parts = MentionComposer.plainParts(for: "*not* <b>bold</b>", mentions: [])
        XCTAssertEqual(parts.plain, "*not* <b>bold</b>")
        XCTAssertNil(parts.html)
        let mentioning = MentionComposer.plainParts(for: "*hi* @Bob\nbye", mentions: [bob])
        XCTAssertEqual(mentioning.plain, "*hi* Bob\nbye")
        XCTAssertEqual(mentioning.html, "*hi* <a href=\"https://matrix.to/#/@bob:example.org\">Bob</a><br>bye")
        XCTAssertEqual(mentioning.mentions?.userIds, ["@bob:example.org"])
    }

    /// The spoiler's words aren't in the plain text, which notifications show.
    func testASpoilerHidesItsWords() {
        let parts = MentionComposer.spoilerParts(for: "**@Bob** did it", mentions: [bob])
        XCTAssertEqual(parts.plain, "[Spoiler]")
        XCTAssertEqual(parts.html, "<span data-mx-spoiler><strong><a href=\"https://matrix.to/#/@bob:example.org\">Bob</a></strong> did it</span>")
        XCTAssertEqual(parts.mentions?.userIds, ["@bob:example.org"])
        XCTAssertEqual(MentionComposer.spoilerParts(for: "plain words", mentions: []).html,
                       "<span data-mx-spoiler>plain words</span>")
        let shown = MessageFormatter.plainText(text: parts.plain, formatted: FormattedBody(format: .html, body: parts.html!))
        XCTAssertEqual(shown, "Spoiler")
    }

    func testHTMLIsSentAsWritten() {
        let parts = MentionComposer.htmlParts("<b>bold</b> and <i>so</i>")
        XCTAssertEqual(parts.html, "<b>bold</b> and <i>so</i>")
        XCTAssertEqual(parts.plain, "bold and so")
        XCTAssertEqual(MentionComposer.htmlParts("<hr>").plain, "———")
        XCTAssertEqual(MentionComposer.htmlParts("<br>").plain, "<br>")
    }
}
