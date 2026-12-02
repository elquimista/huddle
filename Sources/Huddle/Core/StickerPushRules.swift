import Foundation
import MatrixRustSDK

/// Push rules so a sticker notifies as a message does.
///
/// Matrix's default push rules have none for stickers (`m.sticker`): one matched nothing, so it
/// raised no alert and counted in no badge, in Huddle or anywhere else the rules decide, and
/// sent nothing to a phone. Huddle adds two rules of its own to the account, where Element and
/// every other app find them too: one for stickers in chats of two (`room_member_count` 2), as
/// `.m.rule.room_one_to_one` is for messages, and one for stickers anywhere else, as
/// `.m.rule.message` is. Each is kept as its message rule is (its conditions, for a sticker; its
/// actions; on or off), so that how messages notify, set here or in Element, is how stickers
/// do. They come after the account's rules for rooms (muted, mentions only), as the message
/// rules do, so those keep stickers quiet too.
enum StickerPushRules {
    /// For chats of two. Ahead of `ruleID`, as `.m.rule.room_one_to_one` is ahead of `.m.rule.message`.
    static let oneToOneRuleID = "app.huddle.sticker_one_to_one"
    static let ruleID = "app.huddle.sticker"

    /// A change to make to the account's underride rules.
    enum Change: Equatable {
        /// Adds a rule, or puts it right: its conditions and actions (as JSON), ahead of
        /// another rule if `before` is set.
        case put(ruleID: String, before: String?, body: String)
        case enable(ruleID: String, Bool)
    }

    /// What to change for the sticker rules to be as the message rules are, given the account's
    /// underride rules in order (each a push rule as JSON). Nothing if they are, or if the
    /// message rules aren't there to follow.
    static func changes(underride: [[String: Any]]) -> [Change] {
        func rule(_ id: String) -> [String: Any]? { underride.first { $0["rule_id"] as? String == id } }
        guard let message = rule(".m.rule.message"), let oneToOne = rule(".m.rule.room_one_to_one") else { return [] }
        let index = { (id: String) in underride.firstIndex { $0["rule_id"] as? String == id } }
        var changes: [Change] = []
        for (id, source, before) in [(ruleID, message, nil), (oneToOneRuleID, oneToOne, ruleID)] {
            let conditions = stickerConditions(source["conditions"] as? [[String: Any]] ?? [])
            let actions = source["actions"] as? [Any] ?? []
            let enabled = source["enabled"] as? Bool ?? true
            let existing = rule(id)
            // The one for chats of two must come first, or the other would take its stickers; and
            // the other, put again, goes to the top of the account's rules, ahead of it.
            let isOutOfOrder = before.flatMap(index).map { other in index(id).map { $0 > other } ?? false } ?? false
            let isOtherPut = before != nil && changes.contains { if case .put = $0 { true } else { false } }
            if let existing, json(existing["conditions"] ?? []) == json(conditions),
               json(existing["actions"] ?? []) == json(actions), !isOutOfOrder, !isOtherPut {
                if (existing["enabled"] as? Bool ?? true) != enabled { changes.append(.enable(ruleID: id, enabled)) }
            } else {
                changes.append(.put(ruleID: id, before: before, body: json(["conditions": conditions, "actions": actions])))
                // On or off as its message rule is, whatever a rule put again was before.
                changes.append(.enable(ruleID: id, enabled))
            }
        }
        return changes
    }

    /// A message rule's conditions, for stickers: its event type made `m.sticker`.
    static func stickerConditions(_ conditions: [[String: Any]]) -> [[String: Any]] {
        var hasType = false
        var result = conditions.map { condition -> [String: Any] in
            guard condition["kind"] as? String == "event_match", condition["key"] as? String == "type" else { return condition }
            hasType = true
            var sticker = condition
            sticker["pattern"] = "m.sticker"
            return sticker
        }
        if !hasType { result.append(["kind": "event_match", "key": "type", "pattern": "m.sticker"]) }
        return result
    }

    /// JSON with its keys in order, to compare as text.
    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .fragmentsAllowed]) else {
            return ""
        }
        return String(decoding: data, as: UTF8.self)
    }
}

extension AccountSession {
    /// Puts the sticker rules in step with the message rules, if they aren't (StickerPushRules):
    /// as the account starts, and whenever its push rules change. The same changes aren't made
    /// twice running, should the server keep a rule otherwise than it was asked to.
    func keepStickerRulesInStep() async {
        guard !isKeepingStickerRules else { return }
        let settings = await notificationSettings()
        // The account's `m.push_rules`, as sync brought them: none yet just after launch (their
        // arrival is a change, which brings this back).
        guard let raw = try? await settings.getRawPushRules(),
              let content = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
              let ruleset = content["global"] as? [String: Any] ?? content as [String: Any]?,
              let underride = ruleset["underride"] as? [[String: Any]] else { return }
        let changes = StickerPushRules.changes(underride: underride)
        guard !changes.isEmpty, changes != stickerRuleChangesMade else { return }
        isKeepingStickerRules = true
        defer { isKeepingStickerRules = false }
        stickerRuleChangesMade = changes
        for change in changes {
            let status: Int
            switch change {
            case .put(let id, let before, let body):
                let content = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) ?? [:]
                status = (try? await clientAPI("PUT", "pushrules/global/underride/" + Self.pathComponent(id),
                                               query: before.map { [URLQueryItem(name: "before", value: $0)] } ?? [],
                                               body: content).0) ?? 0
            case .enable(let id, let enabled):
                status = (try? await clientAPI("PUT", "pushrules/global/underride/" + Self.pathComponent(id) + "/enabled",
                                               body: ["enabled": enabled]).0) ?? 0
            }
            if AppEnvironment.isDev {
                print("DEV_STICKER_RULE \(change) status=\(status)")
                fflush(stdout)
            }
            guard status == 200 else { return }
        }
    }
}
