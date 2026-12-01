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
    /// The event to send: its text as typed, with HTML too if it has formatting (Markdown),
    /// mentions or custom emoji, the HTML linking each mentioned person and the message naming
    /// them, so their client notifies them, and showing each custom emoji's picture.
    static func content(for text: String, mentions: [ComposedMention],
                        emoticons: Emoticons = .none) -> RoomMessageEventContentWithoutRelation {
        content(from: parts(for: text, mentions: mentions, emoticons: emoticons))
    }

    /// The event for a message's pieces: plain text, HTML if any, and who's mentioned.
    private static func content(from parts: Parts) -> RoomMessageEventContentWithoutRelation {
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

    /// The same for an emote: /me, or an edited one.
    static func emoteContent(for text: String, mentions: [ComposedMention],
                             emoticons: Emoticons = .none) -> RoomMessageEventContentWithoutRelation {
        let parts = parts(for: text, mentions: mentions, emoticons: emoticons)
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
    /// mention by name; HTML if formatting (Markdown), a mention or a custom emoji (its
    /// ":name:", typed for one of `emoticons`) calls for it; and who is mentioned.
    static func parts(for text: String, mentions: [ComposedMention], emoticons: Emoticons = .none) -> Parts {
        /// What each token in the Markdown stands for.
        enum Token { case mention(ComposedMention), emoticon(Emoticon) }
        var tokens: [Token] = []
        var plain = ""
        // The text to read as Markdown: each mention and custom emoji a token, which nothing in
        // Markdown can split.
        var markdown = ""
        for piece in pieces(of: text, mentions: mentions) {
            switch piece {
            case .text(let run):
                plain += run
                for part in emoticons.pieces(of: run) {
                    switch part {
                    case .text(let typed):
                        markdown += typed.filter { $0 != MarkdownHTML.tokenStart && $0 != MarkdownHTML.tokenEnd }
                    case .emoticon(let emoticon):
                        tokens.append(.emoticon(emoticon))
                        markdown += MarkdownHTML.token(tokens.count - 1)
                    }
                }
            case .mention(let mention):
                plain += sentName(of: mention)
                tokens.append(.mention(mention))
                markdown += MarkdownHTML.token(tokens.count - 1)
            }
        }
        var userIDs: [String] = []
        var mentionsRoom = false
        let html = MarkdownHTML.html(from: markdown) { number, literal in
            // In code, or a link's text, either is only what was typed.
            let mention: ComposedMention
            switch tokens[number] {
            case .emoticon(let emoticon): return literal ? escape(emoticon.code) : emoticon.html
            case .mention(let found): mention = found
            }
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

    typealias Parts = (plain: String, html: String?, mentions: Mentions?)

    /// A message sent as typed, Markdown and all (/plain, /shrug and the like).
    static func plainContent(for text: String, mentions: [ComposedMention]) -> RoomMessageEventContentWithoutRelation {
        content(from: plainParts(for: text, mentions: mentions))
    }

    /// Its pieces: HTML only to link the people it mentions.
    static func plainParts(for text: String, mentions: [ComposedMention]) -> Parts {
        var plain = ""
        var html = ""
        var userIDs: [String] = []
        var mentionsRoom = false
        for piece in pieces(of: text, mentions: mentions) {
            switch piece {
            case .text(let run):
                plain += run
                html += escape(run).replacingOccurrences(of: "\n", with: "<br>")
            case .mention(let mention):
                plain += sentName(of: mention)
                guard let userID = mention.userID else {
                    mentionsRoom = true
                    html += "@room"
                    continue
                }
                if !userIDs.contains(userID) { userIDs.append(userID) }
                html += "<a href=\"https://matrix.to/#/\(userID)\">\(escape(sentName(of: mention)))</a>"
            }
        }
        guard !userIDs.isEmpty || mentionsRoom else { return (plain, nil, nil) }
        return (plain, html, Mentions(userIds: userIDs, room: mentionsRoom))
    }

    /// A message hidden until it's clicked (/spoiler), Markdown and mentions and all.
    static func spoilerContent(for text: String, mentions: [ComposedMention],
                               emoticons: Emoticons = .none) -> RoomMessageEventContentWithoutRelation {
        content(from: spoilerParts(for: text, mentions: mentions, emoticons: emoticons))
    }

    /// Its pieces. Its plain text says only that there's a spoiler, as the spec asks: plain text
    /// is what notifications, and apps without HTML, show.
    static func spoilerParts(for text: String, mentions: [ComposedMention], emoticons: Emoticons = .none) -> Parts {
        let parts = parts(for: text, mentions: mentions, emoticons: emoticons)
        let inner = parts.html ?? escape(parts.plain).replacingOccurrences(of: "\n", with: "<br>")
        return ("[Spoiler]", "<span data-mx-spoiler>\(inner)</span>", parts.mentions)
    }

    /// A message written in HTML (/html), sent as written.
    static func htmlContent(_ html: String) -> RoomMessageEventContentWithoutRelation {
        content(from: htmlParts(html))
    }

    /// Its pieces. Its plain text is what the HTML reads as, or the HTML itself if it reads as
    /// nothing.
    static func htmlParts(_ html: String) -> Parts {
        let shown = MessageFormatter.render(text: "", html: html, mentionsRoom: false, ownUserID: "",
                                            keepsLinkText: true) { _ in nil }
        let plain = String(shown.characters).replacingOccurrences(of: "\u{202F}", with: "")
        return (plain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? html : plain, html, nil)
    }

    /// What's typed, cut where the mentions picked from the suggestions are.
    private enum Piece {
        case text(String)
        case mention(ComposedMention)
    }

    private static func pieces(of text: String, mentions: [ComposedMention]) -> [Piece] {
        // Longest label first, so "@Ann" doesn't claim the start of "@Anna".
        let used = mentions.filter { text.contains($0.label) }.sorted { $0.label.count > $1.label.count }
        var pieces: [Piece] = []
        var run = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "@", let mention = used.first(where: { text[index...].hasPrefix($0.label) }) {
                if !run.isEmpty { pieces.append(.text(run)) }
                run = ""
                pieces.append(.mention(mention))
                index = text.index(index, offsetBy: mention.label.count)
            } else {
                run.append(text[index])
                index = text.index(after: index)
            }
        }
        if !run.isEmpty { pieces.append(.text(run)) }
        return pieces
    }

    /// How a mention reads in what's sent: the person's name in the room, or "@room".
    private static func sentName(of mention: ComposedMention) -> String {
        mention.userID == nil ? "@room" : mention.name ?? String(mention.label.dropFirst())
    }

    private static func escape(_ text: String) -> String { MarkdownHTML.escape(text) }
}
