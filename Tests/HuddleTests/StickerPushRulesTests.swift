import XCTest
@testable import Huddle

/// Stickers notify as messages do: Huddle's two push rules for them, kept as the message rules
/// are (StickerPushRules).
final class StickerPushRulesTests: XCTestCase {
    private let sound: [Any] = ["notify", ["set_tweak": "sound", "value": "default"], ["set_tweak": "highlight", "value": false]]
    private let quiet: [Any] = ["notify"]

    /// The default rules as Synapse lists them, in order, and any of Huddle's put before them.
    private func underride(oneToOne: [Any]? = nil, message: [Any]? = nil, messageEnabled: Bool = true,
                           huddle: [[String: Any]] = []) -> [[String: Any]] {
        huddle + [
            ["rule_id": ".m.rule.call", "default": true, "enabled": true, "actions": sound,
             "conditions": [["kind": "event_match", "key": "type", "pattern": "m.call.invite"]]],
            ["rule_id": ".m.rule.room_one_to_one", "default": true, "enabled": true, "actions": oneToOne ?? sound,
             "conditions": [["kind": "room_member_count", "is": "2"],
                            ["kind": "event_match", "key": "type", "pattern": "m.room.message"]]],
            ["rule_id": ".m.rule.message", "default": true, "enabled": messageEnabled, "actions": message ?? quiet,
             "conditions": [["kind": "event_match", "key": "type", "pattern": "m.room.message"]]],
            ["rule_id": ".m.rule.encrypted", "default": true, "enabled": true, "actions": quiet,
             "conditions": [["kind": "event_match", "key": "type", "pattern": "m.room.encrypted"]]],
        ]
    }

    private func stickerRule(_ id: String, actions: [Any], oneToOne: Bool, enabled: Bool = true) -> [String: Any] {
        var conditions: [[String: Any]] = [["kind": "event_match", "key": "type", "pattern": "m.sticker"]]
        if oneToOne { conditions.insert(["kind": "room_member_count", "is": "2"], at: 0) }
        return ["rule_id": id, "default": false, "enabled": enabled, "actions": actions, "conditions": conditions]
    }

    private var inStep: [[String: Any]] {
        [stickerRule(StickerPushRules.oneToOneRuleID, actions: sound, oneToOne: true),
         stickerRule(StickerPushRules.ruleID, actions: quiet, oneToOne: false)]
    }

    private func body(_ change: StickerPushRules.Change) -> [String: Any]? {
        guard case .put(_, _, let body) = change else { return nil }
        return (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
    }

    func testAnAccountWithoutThemGetsBoth() {
        let changes = StickerPushRules.changes(underride: underride())
        XCTAssertEqual(changes.count, 4)
        // The one for any room first, for the one for chats of two to go before it.
        guard case .put(StickerPushRules.ruleID, nil, _) = changes[0],
              case .put(StickerPushRules.oneToOneRuleID, StickerPushRules.ruleID, _) = changes[2] else {
            return XCTFail("\(changes)")
        }
        XCTAssertEqual(changes[1], .enable(ruleID: StickerPushRules.ruleID, true))
        XCTAssertEqual(changes[3], .enable(ruleID: StickerPushRules.oneToOneRuleID, true))
        // As the message rules are, for stickers.
        XCTAssertEqual(StickerPushRules.json(body(changes[0])?["actions"] ?? []), StickerPushRules.json(quiet))
        XCTAssertEqual(StickerPushRules.json(body(changes[2])?["actions"] ?? []), StickerPushRules.json(sound))
        XCTAssertEqual(StickerPushRules.json(body(changes[2])?["conditions"] ?? []),
                       StickerPushRules.json([["kind": "room_member_count", "is": "2"],
                                              ["kind": "event_match", "key": "type", "pattern": "m.sticker"]]))
    }

    func testNothingToDoWhileInStep() {
        XCTAssertEqual(StickerPushRules.changes(underride: underride(huddle: inStep)), [])
    }

    func testGroupMessagesTurnedOffTurnsStickersOff() {
        XCTAssertEqual(StickerPushRules.changes(underride: underride(messageEnabled: false, huddle: inStep)),
                       [.enable(ruleID: StickerPushRules.ruleID, false)])
    }

    func testGroupMessagesMadeNoisyPutsBothAgainInOrder() {
        let changes = StickerPushRules.changes(underride: underride(message: sound, huddle: inStep))
        XCTAssertEqual(changes.count, 4)
        XCTAssertEqual(StickerPushRules.json(body(changes[0])?["actions"] ?? []), StickerPushRules.json(sound))
        guard case .put(StickerPushRules.oneToOneRuleID, StickerPushRules.ruleID, _) = changes[2] else {
            return XCTFail("\(changes)")
        }
    }

    func testOneToOneQuietenedChangesOnlyItsRule() {
        let changes = StickerPushRules.changes(underride: underride(oneToOne: quiet, huddle: inStep))
        XCTAssertEqual(changes.count, 2)
        guard case .put(StickerPushRules.oneToOneRuleID, StickerPushRules.ruleID, _) = changes[0] else {
            return XCTFail("\(changes)")
        }
    }

    func testTheOneForChatsOfTwoGoesBackAhead() {
        let changes = StickerPushRules.changes(underride: underride(huddle: inStep.reversed()))
        XCTAssertEqual(changes.count, 2)
        guard case .put(StickerPushRules.oneToOneRuleID, StickerPushRules.ruleID, _) = changes[0] else {
            return XCTFail("\(changes)")
        }
    }

    func testNoMessageRulesNothingToFollow() {
        XCTAssertEqual(StickerPushRules.changes(underride: []), [])
    }

    func testATypeIsAddedIfTheMessageRuleHasNone() {
        let conditions = StickerPushRules.stickerConditions([["kind": "room_member_count", "is": "2"]])
        XCTAssertEqual(StickerPushRules.json(conditions),
                       StickerPushRules.json([["kind": "room_member_count", "is": "2"],
                                              ["kind": "event_match", "key": "type", "pattern": "m.sticker"]]))
    }
}
