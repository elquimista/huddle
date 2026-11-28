import Foundation
import MatrixRustSDK

/// Someone who can be mentioned, or the whole room.
struct MentionCandidate: Identifiable, Equatable {
    static let room = MentionCandidate(id: "@room", name: "room", avatarURL: nil)

    /// The user ID, or "@room".
    let id: String
    let name: String
    let avatarURL: String?

    var isRoom: Bool { id == "@room" }
}

/// A mention picked from the suggestions while writing. It counts only if its label is still
/// in the text when the message is sent.
struct ComposedMention: Equatable {
    /// How it reads in the composer: "@" and the user's own name for the person
    /// (ContactNames.swift), where they've given one, or else the person's name in the room.
    let label: String
    /// Nil for "@room".
    let userID: String?
    /// The person's name in the room, which is what's sent: the user's own name for them is
    /// theirs alone. Nil for "@room".
    var name: String? = nil

    init(label: String, userID: String?, name: String? = nil) {
        self.label = label
        self.userID = userID
        self.name = name
    }

    /// Someone picked from the suggestions, shown by the user's name for them if there is one.
    init(_ candidate: MentionCandidate, contactName: String?) {
        if candidate.isRoom {
            self.init(label: "@room", userID: nil)
        } else {
            self.init(label: "@" + (contactName ?? candidate.name), userID: candidate.id, name: candidate.name)
        }
    }
}

enum MentionComposer {
    /// The event to send: its text as typed, with HTML too if it has formatting (Markdown) or
    /// mentions, the HTML linking each mentioned person and the message naming them, so their
    /// client notifies them.
    static func content(for text: String, mentions: [ComposedMention]) -> RoomMessageEventContentWithoutRelation {
        let parts = parts(for: text, mentions: mentions)
        let content: RoomMessageEventContentWithoutRelation
        if let html = parts.html {
            content = messageEventContentFromHtml(body: parts.plain, htmlBody: html)
        } else if let plain = try? messageEventContentNew(msgtype: .text(content: TextMessageContent(body: parts.plain, formatted: nil))) {
            content = plain
        } else {
            content = messageEventContentFromHtml(body: parts.plain, htmlBody: escape(parts.plain).replacingOccurrences(of: "\n", with: "<br>"))
        }
        guard let mentioned = parts.mentions else { return content }
        return content.withMentions(mentions: mentioned)
    }

    /// The same for an emote ("/me" in other apps), which Huddle sends only by editing one.
    static func emoteContent(for text: String, mentions: [ComposedMention]) -> RoomMessageEventContentWithoutRelation {
        let parts = parts(for: text, mentions: mentions)
        let content: RoomMessageEventContentWithoutRelation
        if let html = parts.html {
            content = messageEventContentFromHtmlAsEmote(body: parts.plain, htmlBody: html)
        } else if let plain = try? messageEventContentNew(msgtype: .emote(content: EmoteMessageContent(body: parts.plain, formatted: nil))) {
            content = plain
        } else {
            content = messageEventContentFromHtmlAsEmote(body: parts.plain, htmlBody: escape(parts.plain).replacingOccurrences(of: "\n", with: "<br>"))
        }
        guard let mentioned = parts.mentions else { return content }
        return content.withMentions(mentions: mentioned)
    }

    /// A sent message as it would have been typed: each mention back as "@Name", with the
    /// person it names, so that editing the message keeps its mentions. A person the user has
    /// named reads by that name, as they would have been picked; the name sent stays theirs.
    static func draft(body: String, html: String?, mentionsRoom: Bool,
                      contactName: (String) -> String? = { _ in nil }) -> (text: String, mentions: [ComposedMention]) {
        var text = body
        var mentions: [ComposedMention] = []
        if let html {
            let pattern = #/<a\s+href="([^"]*)"\s*>([^<]*)<\/a>/#
            var cursor = text.startIndex
            for match in html.matches(of: pattern) {
                let href = String(match.output.1).removingPercentEncoding ?? String(match.output.1)
                guard let range = href.range(of: "matrix.to/#/@") else { continue }
                let userID = String(href[href.index(before: range.upperBound)...])
                    .split(separator: "?").first.map(String.init) ?? ""
                let name = decodeEntities(String(match.output.2))
                guard !userID.isEmpty, !name.isEmpty,
                      let found = text.range(of: name, range: cursor..<text.endIndex) else { continue }
                let sent = name.hasPrefix("@") ? String(name.dropFirst()) : name
                let label = "@" + (contactName(userID) ?? sent)
                let alreadyAt = found.lowerBound > text.startIndex && text[text.index(before: found.lowerBound)] == "@"
                // "@Bob" or "Bob" in the text, whichever it has, becomes the label.
                let start = alreadyAt ? text.index(before: found.lowerBound) : found.lowerBound
                text.replaceSubrange(start..<found.upperBound, with: label)
                cursor = text.index(start, offsetBy: label.count)
                let mention = ComposedMention(label: label, userID: userID, name: sent)
                if !mentions.contains(mention) { mentions.append(mention) }
            }
        }
        if mentionsRoom, text.contains("@room") { mentions.append(ComposedMention(label: "@room", userID: nil)) }
        return (text, mentions)
    }

    private static func decodeEntities(_ text: String) -> String {
        text.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// The pieces of a message (or a picture's caption): its plain text, as typed with each
    /// mention by name; HTML if formatting (Markdown) or a mention calls for it; and who is
    /// mentioned.
    static func parts(for text: String, mentions: [ComposedMention]) -> (plain: String, html: String?, mentions: Mentions?) {
        // Longest label first, so "@Ann" doesn't claim the start of "@Anna".
        let used = mentions.filter { text.contains($0.label) }.sorted { $0.label.count > $1.label.count }
        var plain = ""
        // The text to read as Markdown: each mention a token, which nothing in Markdown can split.
        var markdown = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "@", let number = used.firstIndex(where: { text[index...].hasPrefix($0.label) }) {
                let mention = used[number]
                plain += mention.userID == nil ? "@room" : mention.name ?? String(mention.label.dropFirst())
                markdown += MarkdownHTML.token(number)
                index = text.index(index, offsetBy: mention.label.count)
            } else {
                let character = text[index]
                plain.append(character)
                if character != MarkdownHTML.tokenStart && character != MarkdownHTML.tokenEnd { markdown.append(character) }
                index = text.index(after: index)
            }
        }
        var userIDs: [String] = []
        var mentionsRoom = false
        let html = MarkdownHTML.html(from: markdown) { number, literal in
            let mention = used[number]
            // In code, or a link's text, it's only what was typed.
            guard !literal else { return escape(mention.label) }
            guard let userID = mention.userID else {
                mentionsRoom = true
                return "@room"
            }
            if !userIDs.contains(userID) { userIDs.append(userID) }
            let name = mention.name ?? String(mention.label.dropFirst())
            return "<a href=\"https://matrix.to/#/\(userID)\">\(escape(name))</a>"
        }
        let hasMentions = !userIDs.isEmpty || mentionsRoom
        return (plain, html, hasMentions ? Mentions(userIds: userIDs, room: mentionsRoom) : nil)
    }

    private static func escape(_ text: String) -> String { MarkdownHTML.escape(text) }
}
