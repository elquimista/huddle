import XCTest
@testable import Huddle

/// A group chat with one other person left stays a group, rather than becoming a second chat
/// with them; and Message, or New Message, opens the chat with them alone.
final class DirectChatsTests: XCTestCase {
    private let bob = "@bob:example.org"
    private let carol = "@carol:example.org"

    func testAChatFiledUnderOnePersonAloneIsWithThem() {
        let filedUnderBob: (String) -> Bool = { $0 == self.bob }
        XCTAssertEqual(DirectChats.otherPerson(isDirect: true, isInvite: false, heroIDs: [bob],
                                               isFiledAlone: filedUnderBob), bob)
        XCTAssertFalse(DirectChats.isGroupWithOneLeft(isDirect: true, isInvite: false, heroIDs: [bob],
                                                      isFiledAlone: filedUnderBob))
    }

    func testAGroupWithOneLeftStaysAGroup() {
        // Filed under Bob and Carol, as Huddle files a group it starts: Carol left, and the
        // server names it after Bob.
        let filedUnderBoth: (String) -> Bool = { _ in false }
        XCTAssertNil(DirectChats.otherPerson(isDirect: true, isInvite: false, heroIDs: [bob],
                                             isFiledAlone: filedUnderBoth))
        XCTAssertTrue(DirectChats.isGroupWithOneLeft(isDirect: true, isInvite: false, heroIDs: [bob],
                                                     isFiledAlone: filedUnderBoth))
    }

    func testGroupsAndRoomsAreNeither() {
        let any: (String) -> Bool = { _ in true }
        XCTAssertNil(DirectChats.otherPerson(isDirect: true, isInvite: false, heroIDs: [bob, carol], isFiledAlone: any))
        XCTAssertFalse(DirectChats.isGroupWithOneLeft(isDirect: true, isInvite: false, heroIDs: [bob, carol],
                                                      isFiledAlone: any))
        XCTAssertNil(DirectChats.otherPerson(isDirect: false, isInvite: false, heroIDs: [bob], isFiledAlone: any))
        XCTAssertFalse(DirectChats.isGroupWithOneLeft(isDirect: false, isInvite: false, heroIDs: [bob],
                                                      isFiledAlone: { _ in false }))
    }

    func testAnInvitationIsTakenAtItsWord() {
        // Not filed until it's accepted.
        XCTAssertEqual(DirectChats.otherPerson(isDirect: true, isInvite: true, heroIDs: [bob],
                                               isFiledAlone: { _ in false }), bob)
        XCTAssertFalse(DirectChats.isGroupWithOneLeft(isDirect: true, isInvite: true, heroIDs: [bob],
                                                      isFiledAlone: { _ in false }))
    }

    private func listed(_ id: String, with userID: String?) -> RoomSummary {
        var summary = RoomSummary(id: id, name: "Bob")
        summary.isDirect = true
        summary.directUserID = userID
        return summary
    }

    func testTheChatWithSomeoneAloneIsChosenOverAGroup() {
        // For those invited to a group, it's filed under whoever invited them, like a chat with
        // them alone, and may come first.
        let listed = ["!group": listed("!group", with: nil), "!chat": listed("!chat", with: bob)]
        XCTAssertEqual(DirectChats.chat(with: bob, among: ["!group", "!chat"], listed: listed), "!chat")
        XCTAssertNil(DirectChats.chat(with: bob, among: ["!group"], listed: listed), "a new chat is made")
        XCTAssertNil(DirectChats.chat(with: carol, among: ["!chat"], listed: listed), "Bob's isn't Carol's")
        XCTAssertNil(DirectChats.chat(with: bob, among: [], listed: listed))
    }

    func testAChatNotListedYetStillCounts() {
        // Just after launch, or just made: better the chat there is than a second one.
        let listed = ["!group": listed("!group", with: nil)]
        XCTAssertEqual(DirectChats.chat(with: bob, among: ["!group", "!new"], listed: listed), "!new")
        XCTAssertEqual(DirectChats.chat(with: bob, among: ["!new"], listed: [:]), "!new")
    }
}
