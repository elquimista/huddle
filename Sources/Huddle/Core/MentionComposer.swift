import Foundation
import MatrixRustSDK

/// Someone who can be mentioned, or the whole room; or (after a "#") a room to link to.
struct MentionCandidate: Identifiable, Equatable, Sendable {
    static let room = MentionCandidate(id: "@room", name: "room", avatarURL: nil)

    /// The user ID, "@room", or a room's ID.
    let id: String
    let name: String
    let avatarURL: String?
    /// For a room to link to: where its link goes (`RoomLink.target`), and its address to show,
    /// if it has one.
    var link: String? = nil
    var address: String? = nil
    /// Precomputed lowercase search keys so `@` autocomplete avoids per-keystroke allocations.
    let lowercasedName: String
    let lowercasedLocalpart: String

    init(id: String, name: String, avatarURL: String?, link: String? = nil, address: String? = nil) {
        self.id = id
        self.name = name
        self.avatarURL = avatarURL
        self.link = link
        self.address = address
        self.lowercasedName = name.lowercased()
        self.lowercasedLocalpart = id.matrixLocalpart.lowercased()
    }

    /// "@room": everyone in this room.
    var isRoom: Bool { id == "@room" }
    /// A room to link to ("#").
    var isRoomLink: Bool { link != nil }

    /// Up to `limit` candidates matching `query`, prefix matches before substring matches,
    /// without copying `members` or allocating temporary search arrays per member.
    static func match(query: String, members: [MentionCandidate], limit: Int = 6,
                      contactName: (String) -> String?) -> [MentionCandidate] {
        guard limit > 0 else { return [] }
        if query.isEmpty {
            if members.count >= limit { return Array(members.prefix(limit)) }
            var out = members
            out.append(.room)
            return Array(out.prefix(limit))
        }
        let needle = query.lowercased()
        var starts: [MentionCandidate] = []
        var contains: [MentionCandidate] = []
        starts.reserveCapacity(limit)
        contains.reserveCapacity(limit)

        @inline(__always)
        func check(_ candidate: MentionCandidate) -> Bool {
            let contact = contactName(candidate.id)?.lowercased()
            if candidate.lowercasedName.hasPrefix(needle)
                || candidate.lowercasedLocalpart.hasPrefix(needle)
                || (contact?.hasPrefix(needle) == true) {
                starts.append(candidate)
                return starts.count >= limit
            } else if starts.count + contains.count < limit,
                      candidate.lowercasedName.contains(needle)
                        || candidate.lowercasedLocalpart.contains(needle)
                        || (contact?.contains(needle) == true) {
                contains.append(candidate)
            }
            return false
        }

        for member in members {
            if check(member) { return starts }
        }
        _ = check(.room)
        if starts.count >= limit { return starts }
        let remaining = limit - starts.count
        return starts + contains.prefix(remaining)
    }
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
    /// theirs alone. Nil for "@room". For a room linked to, its name.
    var name: String? = nil
    /// For a room linked to ("#General"): where its link goes (`RoomLink.target`).
    var roomLink: String? = nil

    init(label: String, userID: String?, name: String? = nil, roomLink: String? = nil) {
        self.label = label
        self.userID = userID
        self.name = name
        self.roomLink = roomLink
    }

    /// Someone picked from the suggestions, shown by the user's name for them if there is one;
    /// or a room, by its name after a "#".
    init(_ candidate: MentionCandidate, contactName: String?) {
        if let link = candidate.link {
            self.init(label: "#" + candidate.name, userID: nil, name: candidate.name, roomLink: link)
        } else if candidate.isRoom {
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
    /// - Parameter markdown: whether it's written in Markdown, or sent as typed (Element's
    ///   "Enable Markdown", ElementPreferences.swift).
    static func content(for text: String, mentions: [ComposedMention],
                        emoticons: Emoticons = .none, markdown: Bool = true) -> RoomMessageEventContentWithoutRelation {
        content(from: parts(for: text, mentions: mentions, emoticons: emoticons, markdown: markdown))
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
                             emoticons: Emoticons = .none, markdown: Bool = true) -> RoomMessageEventContentWithoutRelation {
        let parts = parts(for: text, mentions: mentions, emoticons: emoticons, markdown: markdown)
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
        // Spoilers first, back as typed: the mentions in them are then found as the rest are.
        var text = html.map { InlineSpoilers.restore(in: body, from: $0) } ?? body
        var mentions: [ComposedMention] = []
        if let html {
            let pattern = CompatRegex(#"<a\s+href="([^"]*)"\s*>([^<]*)</a>"#)
            var cursor = text.startIndex
            for match in pattern.matches(in: html) {
                let rawHref = match.group(1) ?? ""
                let href = rawHref.removingPercentEncoding ?? rawHref
                // A room linked to: its "#Name" as sent.
                if let link = RoomLink.target(of: href) {
                    let shown = decodeEntities(match.group(2) ?? "")
                    guard shown.hasPrefix("#"), shown.count > 1,
                          let found = text.range(of: shown, range: cursor..<text.endIndex) else { continue }
                    cursor = found.upperBound
                    let mention = ComposedMention(label: shown, userID: nil, name: String(shown.dropFirst()), roomLink: link)
                    if !mentions.contains(mention) { mentions.append(mention) }
                    continue
                }
                guard let range = href.range(of: "matrix.to/#/@") else { continue }
                let userID = String(href[href.index(before: range.upperBound)...])
                    .split(separator: "?").first.map(String.init) ?? ""
                let name = decodeEntities(match.group(2) ?? "")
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
    static func parts(for text: String, mentions: [ComposedMention], emoticons: Emoticons = .none,
                      markdown: Bool = true) -> Parts {
        guard markdown else { return plainParts(for: text, mentions: mentions, emoticons: emoticons) }
        if let withSpoilers = spoilerParts(of: text, mentions: mentions, emoticons: emoticons) { return withSpoilers }
        return parts(for: text, mentions: mentions, emoticons: emoticons, spoilers: false)
    }

    /// With the spoilers marked `||like this||` hidden: nil if there are none, or none that make
    /// whole HTML (one opening in bold and closing after it), which then stay as typed.
    private static func spoilerParts(of text: String, mentions: [ComposedMention], emoticons: Emoticons) -> Parts? {
        guard text.contains("||") else { return nil }
        let parts = parts(for: text, mentions: mentions, emoticons: emoticons, spoilers: true)
        guard let html = parts.html, html.contains("<span data-mx-spoiler>"), InlineSpoilers.isWhole(html) else { return nil }
        return parts
    }

    private static func parts(for text: String, mentions: [ComposedMention], emoticons: Emoticons,
                              spoilers: Bool) -> Parts {
        /// What each token in the Markdown stands for.
        enum Token { case mention(ComposedMention), emoticon(Emoticon), spoilerOpen, spoilerClose }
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
        if spoilers {
            // Each pair of "||" outside code, a spoiler's ends; plain text says only that it's
            // there, as a whole message's does (/spoiler).
            for range in InlineSpoilers.pairs(in: markdown).reversed() {
                tokens.append(.spoilerClose)
                markdown.replaceSubrange(range.close, with: MarkdownHTML.token(tokens.count - 1))
                tokens.append(.spoilerOpen)
                markdown.replaceSubrange(range.open, with: MarkdownHTML.token(tokens.count - 1))
            }
            plain = InlineSpoilers.hidden(plain)
        }
        var userIDs: [String] = []
        var mentionsRoom = false
        let html = MarkdownHTML.html(from: markdown) { number, literal in
            // In code, or a link's text, either is only what was typed.
            let mention: ComposedMention
            switch tokens[number] {
            case .emoticon(let emoticon): return literal ? escape(emoticon.code) : emoticon.html
            case .spoilerOpen: return literal ? "||" : "<span data-mx-spoiler>"
            case .spoilerClose: return literal ? "||" : "</span>"
            case .mention(let found): mention = found
            }
            guard !literal else { return escape(mention.label) }
            if let link = mention.roomLink {
                return "<a href=\"\(RoomLink.url(for: link))\">\(escape(mention.label))</a>"
            }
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

    /// Its pieces: HTML only to link the people it mentions, and show any custom emoji.
    static func plainParts(for text: String, mentions: [ComposedMention], emoticons: Emoticons = .none) -> Parts {
        var plain = ""
        var html = ""
        var userIDs: [String] = []
        var mentionsRoom = false
        // A room linked or a custom emoji: HTML, for its link or picture.
        var needsHTML = false
        for piece in pieces(of: text, mentions: mentions) {
            switch piece {
            case .text(let run):
                plain += run
                for part in emoticons.pieces(of: run) {
                    switch part {
                    case .text(let typed):
                        html += escape(typed).replacingOccurrences(of: "\n", with: "<br>")
                    case .emoticon(let emoticon):
                        needsHTML = true
                        html += emoticon.html
                    }
                }
            case .mention(let mention):
                plain += sentName(of: mention)
                if let link = mention.roomLink {
                    needsHTML = true
                    html += "<a href=\"\(RoomLink.url(for: link))\">\(escape(mention.label))</a>"
                    continue
                }
                guard let userID = mention.userID else {
                    mentionsRoom = true
                    html += "@room"
                    continue
                }
                if !userIDs.contains(userID) { userIDs.append(userID) }
                html += "<a href=\"https://matrix.to/#/\(userID)\">\(escape(sentName(of: mention)))</a>"
            }
        }
        guard !userIDs.isEmpty || mentionsRoom else {
            return (plain, needsHTML ? html : nil, nil)
        }
        return (plain, html, Mentions(userIds: userIDs, room: mentionsRoom))
    }

    /// A message hidden until it's clicked (/spoiler), Markdown and mentions and all.
    static func spoilerContent(for text: String, mentions: [ComposedMention],
                               emoticons: Emoticons = .none, markdown: Bool = true) -> RoomMessageEventContentWithoutRelation {
        content(from: spoilerParts(for: text, mentions: mentions, emoticons: emoticons, markdown: markdown))
    }

    /// Its pieces. Its plain text says only that there's a spoiler, as the spec asks: plain text
    /// is what notifications, and apps without HTML, show.
    static func spoilerParts(for text: String, mentions: [ComposedMention], emoticons: Emoticons = .none,
                             markdown: Bool = true) -> Parts {
        let parts = parts(for: text, mentions: mentions, emoticons: emoticons, markdown: markdown)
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
            if text[index] == "@" || text[index] == "#", let mention = used.first(where: { text[index...].hasPrefix($0.label) }) {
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

    /// How a mention reads in what's sent: the person's name in the room, "@room", or a room's
    /// "#Name".
    private static func sentName(of mention: ComposedMention) -> String {
        if mention.roomLink != nil { return mention.label }
        return mention.userID == nil ? "@room" : mention.name ?? String(mention.label.dropFirst())
    }

    private static func escape(_ text: String) -> String { MarkdownHTML.escape(text) }
}

/// Spoilers within a message, marked `||like this||` as in Discord and Cinny: sent as
/// `<span data-mx-spoiler>`, which Element and Huddle hide until clicked.
enum InlineSpoilers {
    /// The pairs of "||" in `text` that mark spoilers: each opening with the next closing it, in
    /// the same paragraph, with something but space between, neither in code.
    static func pairs(in text: String) -> [(open: Range<String.Index>, close: Range<String.Index>)] {
        let ns = text as NSString
        var marks: [Range<String.Index>] = []
        var search = text.startIndex..<text.endIndex
        while let found = text.range(of: "||", range: search) {
            let location = NSRange(found, in: text).location
            if !ComposerFormat.isInCode(location, in: ns) { marks.append(found) }
            // "|||": the first two, then on past them.
            search = found.upperBound..<text.endIndex
        }
        var pairs: [(open: Range<String.Index>, close: Range<String.Index>)] = []
        var index = 0
        while index + 1 < marks.count {
            let open = marks[index], close = marks[index + 1]
            let inside = text[open.upperBound..<close.lowerBound]
            if inside.contains("\n\n") || inside.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                index += 1
                continue
            }
            pairs.append((open, close))
            index += 2
        }
        return pairs
    }

    /// Plain text with each spoiler said to be there, and what it hides left out: what alerts,
    /// previews and apps without HTML show.
    static func hidden(_ text: String) -> String {
        var result = text
        for pair in pairs(in: text).reversed() {
            result.replaceSubrange(pair.open.lowerBound..<pair.close.upperBound, with: "[Spoiler]")
        }
        return result
    }

    /// Whether each spoiler in `html` holds whole elements, opened and closed within it: not
    /// one begun in bold and ended after it, which no app could show as meant.
    static func isWhole(_ html: String) -> Bool {
        var remaining = html[...]
        while let open = remaining.range(of: "<span data-mx-spoiler>") {
            var depth = 0
            var position = open.upperBound
            var closed = false
            while let tag = remaining[position...].range(of: #"<(/?)([a-zA-Z][a-zA-Z0-9]*)[^>]*?(/?)>"#, options: .regularExpression) {
                let text = remaining[tag]
                let isClosing = text.hasPrefix("</")
                let isVoid = text.hasSuffix("/>") || ["<br", "<img", "<hr"].contains { text.lowercased().hasPrefix($0) }
                position = tag.upperBound
                if isVoid { continue }
                if isClosing {
                    if depth == 0 {
                        guard text.lowercased() == "</span>" else { return false }
                        closed = true
                        break
                    }
                    depth -= 1
                } else {
                    depth += 1
                }
            }
            guard closed else { return false }
            remaining = remaining[position...]
        }
        return true
    }

    /// A message's spoilers back as typed, for editing it: each "[Spoiler]" in its plain text,
    /// in order, the text of the spoiler in its HTML, between "||"s, its bold, italics,
    /// strikethrough and code as Markdown again.
    static func restore(in text: String, from html: String) -> String {
        guard html.contains("data-mx-spoiler"), text.contains("[Spoiler]") else { return text }
        var result = text
        var cursor = result.startIndex
        let spoilerPattern = CompatRegex(#"<span[^>]*data-mx-spoiler[^>]*>(.*?)</span>"#, options: [.dotMatchesLineSeparators])
        for match in spoilerPattern.matches(in: html) {
            var inner = match.group(1) ?? ""
            for (tags, mark) in [("strong|b", "**"), ("em|i", "*"), ("del|s|strike", "~~"), ("code", "`")] {
                inner = inner.replacingOccurrences(of: "</?(?:\(tags))>", with: mark, options: [.regularExpression, .caseInsensitive])
            }
            let shown = MessageFormatter.plainText(text: "", formatted: FormattedBody(format: .html, body: inner))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !shown.isEmpty, let found = result.range(of: "[Spoiler]", range: cursor..<result.endIndex) else { continue }
            let replacement = "||" + shown + "||"
            result.replaceSubrange(found, with: replacement)
            cursor = result.index(found.lowerBound, offsetBy: replacement.count)
        }
        return result
    }
}

