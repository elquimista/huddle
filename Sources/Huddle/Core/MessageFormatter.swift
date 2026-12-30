import Foundation
import MatrixRustSDK
import SwiftUI
import Perception

/// A rendered message and the derived slices its row reads every time it draws: its segments
/// (tables, code blocks, text), custom-emoji sources, VoiceOver link actions, first previewable
/// web link, and whether it is large custom-emoji-only. Computed once when cached rather than
/// re-walking `AttributedString.runs` on every cell body evaluation.
struct RenderedMessage {
    let attributed: AttributedString
    let segments: [MessageSegments.Segment]
    let segmentEmojiSources: [[String]]
    let allEmojiSources: [String]
    let links: [MessageLinks.Link]
    let previewableLink: URL?
    let isOnlyEmoji: Bool
    /// How wide it is in one line (`LineWidth`), once that's been asked.
    let widths = LineWidth.Known()

    init(_ attributed: AttributedString) {
        self.init(attributed, segments: MessageSegments.split(attributed))
    }

    /// Some of a message's pieces (`LongText`).
    init(segments: [MessageSegments.Segment]) {
        var attributed = AttributedString()
        for segment in segments {
            switch segment {
            case .text(let text), .code(let text, _, _): attributed += text
            case .table(let table): table.rows.joined().forEach { attributed += $0 }
            }
            attributed += AttributedString("\n")
        }
        self.init(attributed, segments: segments)
    }

    private init(_ attributed: AttributedString, segments: [MessageSegments.Segment]) {
        self.attributed = attributed
        self.segments = segments
        var perSegment: [[String]] = []
        perSegment.reserveCapacity(segments.count)
        var combined: [String] = []
        var seen: Set<String> = []
        for segment in segments {
            if case .text(let piece) = segment {
                let sources = MessageText.emojiSources(in: piece)
                perSegment.append(sources)
                for source in sources where seen.insert(source).inserted {
                    combined.append(source)
                }
            } else {
                perSegment.append([])
            }
        }
        if segments.count != 1 || !(segments.first.map { if case .text = $0 { true } else { false } } ?? false) {
            for source in MessageText.emojiSources(in: attributed) where seen.insert(source).inserted {
                combined.append(source)
            }
        }
        self.segmentEmojiSources = perSegment
        self.allEmojiSources = combined
        let links = MessageLinks.links(in: attributed)
        self.links = links
        self.previewableLink = links.lazy.map(\.url).first(where: LinkPreviews.isPreviewable)
        self.isOnlyEmoji = MessageText.isOnlyEmoji(attributed)
    }
}

/// Turns a message into styled text: Matrix's HTML formatting (bold, code, lists, quotes),
/// clickable links, and mentions drawn as pills with the person's name.
enum MessageFormatter {
    /// - Parameters:
    ///   - text: the plain body, used when there is no HTML.
    ///   - html: the formatted body, if the sender's client provided one.
    ///   - mentionsRoom: whether the message is flagged as mentioning the whole room.
    ///   - name: the display name for a user ID, if known.
    ///   - keepsLinkText: for plain text, where mentions read as the sender wrote them.
    ///   - shownSpoilers: the spoilers clicked to show, by number in the message (`Spoiler`).
    ///   - toggledSections: the collapsible sections clicked open, or shut if they came open, by
    ///     number in the message (`CollapsibleSection`).
    ///   - roomName: the name of a room linked to, by its address or ID, if the account is in it.
    static func render(text: String, html: String?, mentionsRoom: Bool, ownUserID: String,
                       keepsLinkText: Bool = false, shownSpoilers: Set<Int> = [], toggledSections: Set<Int> = [],
                       name: @escaping (String) -> String?,
                       roomName: @escaping (String) -> String? = { _ in nil }) -> AttributedString {
        var result: AttributedString
        if let html {
            var parser = HTMLParser(html: html, ownUserID: ownUserID, keepsLinkText: keepsLinkText,
                                    shownSpoilers: shownSpoilers, toggledSections: toggledSections,
                                    name: name, roomName: roomName)
            result = parser.parse()
            if result.characters.isEmpty { result = AttributedString(text) }
        } else {
            result = AttributedString(text)
        }
        pillBareUserIDs(in: &result, ownUserID: ownUserID, name: name)
        if mentionsRoom { pillRoomMention(in: &result) }
        linkBareURLs(in: &result)
        return result
    }

    /// `render`, remembered: a message is drawn again whenever anything about its row changes
    /// (a reaction, a read receipt, the pointer passing over it), and its text rarely has.
    /// - Parameter names: changes whenever the names `name` knows change, so text that named
    ///   someone by their ID is drawn again once their name is known.
    static func renderCached(text: String, html: String?, mentionsRoom: Bool, ownUserID: String,
                             names: Int, shownSpoilers: Set<Int> = [], toggledSections: Set<Int> = [],
                             name: @escaping (String) -> String?,
                             roomName: @escaping (String) -> String? = { _ in nil }) -> AttributedString {
        renderMessageCached(text: text, html: html, mentionsRoom: mentionsRoom, ownUserID: ownUserID,
                            names: names, shownSpoilers: shownSpoilers, toggledSections: toggledSections,
                            name: name, roomName: roomName).attributed
    }

    static func renderMessageCached(text: String, html: String?, mentionsRoom: Bool, ownUserID: String,
                                    names: Int, shownSpoilers: Set<Int> = [], toggledSections: Set<Int> = [],
                                    name: @escaping (String) -> String?,
                                    roomName: @escaping (String) -> String? = { _ in nil }) -> RenderedMessage {
        let spoilers = shownSpoilers.sorted().map(String.init).joined(separator: ",")
            + "|" + toggledSections.sorted().map(String.init).joined(separator: ",")
        // The names of the rooms it links to, as now: one joined or renamed since, drawn again.
        let rooms = html.map { roomsLinked(in: $0).map { roomName($0) ?? "" }.joined(separator: "\u{2}") } ?? ""
        let key = "\(names)\u{1}\(ownUserID)\u{1}\(mentionsRoom)\u{1}\(spoilers)\u{1}\(rooms)\u{1}\(html ?? "")\u{1}\(text)" as NSString
        if let cached = renderCache.object(forKey: key) { return cached.value }
        let attributed = render(text: text, html: html, mentionsRoom: mentionsRoom, ownUserID: ownUserID,
                                shownSpoilers: shownSpoilers, toggledSections: toggledSections,
                                name: name, roomName: roomName)
        let rendered = RenderedMessage(attributed)
        renderCache.setObject(RenderedText(rendered), forKey: key)
        return rendered
    }

    /// The rooms an HTML message links to, by address or ID.
    private static let hrefRegex = CompatRegex(#"href\s*=\s*["']([^"']*)["']"#, options: [.caseInsensitive])
    fileprivate static let codeLanguageRegex = CompatRegex(#"language-([A-Za-z0-9_+#.\-]+)"#)

    static func roomsLinked(in html: String) -> [String] {
        guard html.contains("matrix:r/") || html.contains("matrix:roomid/")
            || html.contains("matrix.to/#/#") || html.contains("matrix.to/#/%23")
            || html.contains("matrix.to/#/!") || html.contains("matrix.to/#/%21")
            || html.contains("matrix.to/#/&") else { return [] }
        return Self.hrefRegex.matches(in: html).compactMap { match in
            RoomLink.target(of: HTMLParser.decodeEntities(match.group(1) ?? "")).map(RoomLink.room(of:))
        }
    }

    private final class RenderedText {
        let value: RenderedMessage
        init(_ value: RenderedMessage) { self.value = value }
    }

    private static let renderCache: NSCache<NSString, RenderedText> = {
        let cache = NSCache<NSString, RenderedText>()
        cache.countLimit = 3000
        return cache
    }()

    /// The same message as one line of plain text, for room list previews and notifications:
    /// mentions read "@Name" and formatting is dropped.
    /// - Parameter contactName: the user's own names for people (ContactNames.swift): a mention
    ///   of someone they've named reads by that name, as their pill does, rather than as the
    ///   sender wrote it.
    static func plainText(text: String, formatted: FormattedBody?,
                          contactName: (String) -> String? = { _ in nil }) -> String {
        let html = formatted.flatMap { $0.format == .html ? $0.body : nil }
        // Only used while rendering, which is over before this returns.
        let styled = withoutActuallyEscaping(contactName) { name in
            render(text: text, html: html, mentionsRoom: false, ownUserID: "", keepsLinkText: true, name: name)
        }
        var plain = String(styled.characters)
        if styled.runs[TableCellAttribute.self].contains(where: { $0.0 != nil }) {
            // A table row's empty cells at its end say nothing.
            plain = plain.replacingOccurrences(of: #"(?: \| ?)+(?=\n|$)"#, with: "", options: .regularExpression)
        }
        return plain
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: "\n", with: " ")
    }

    /// Older clients begin a reply's plain text with the quoted message, each line prefixed
    /// with ">", then a blank line. Removes that, leaving what the sender wrote.
    static func strippingReplyFallback(_ body: String) -> String {
        var lines = body.split(separator: "\n", omittingEmptySubsequences: false)[...]
        guard lines.first?.hasPrefix("> ") == true else { return body }
        while lines.first?.hasPrefix(">") == true { lines = lines.dropFirst() }
        if lines.first?.isEmpty == true { lines = lines.dropFirst() }
        return lines.isEmpty ? body : lines.joined(separator: "\n")
    }

    /// What each line of a quote begins with, drawn as its bar.
    static let quoteBar = "▎ "

    /// A pill's label as drawn: padded either side by a narrow no-break space (`pill`), round a
    /// mention ("@…") or a spoiler ("Spoiler", "Spoiler: why"), as copied text has it.
    static let paddedPill = try! NSRegularExpression(
        pattern: "\u{202F}([@#][^\u{202F}\n]{1,100}|Spoiler(?:: [^\u{202F}\n]{0,100})?)\u{202F}")

    // MARK: Pills

    /// - Parameter person: whose it is, for a click on it to show their card.
    static func pill(_ label: String, isOwn: Bool, person: String? = nil) -> AttributedString {
        // Narrow no-break spaces pad the coloured background.
        var pill = AttributedString("\u{202F}\(label)\u{202F}")
        if let person { pill.link = PersonLink.link(person) }
        // Other people: coloured text, nothing more. A mention of you (or the room): bold on an
        // amber wash, so it is the one that stands out.
        if isOwn {
            pill.inlinePresentationIntent = .stronglyEmphasized
            pill.foregroundColor = Color(nsColor: .systemOrange)
            pill.backgroundColor = Color(nsColor: .systemYellow).opacity(0.28)
        } else {
            pill.foregroundColor = .accentColor
        }
        pill[MentionAttribute.self] = true
        return pill
    }

    /// A pill reads as the person it points to: their name in the room, else their username.
    /// Not the link's own text, which the sender wrote: `<a href="…/@mallory:evil">@Alice</a>`
    /// would otherwise pass for a mention of Alice. Plain text (`keepsLinkText`: previews and
    /// alerts) has no pill to pass off, so there the sender's words stand, as typed text would,
    /// unless the user has a name of their own for the person, which `name` then gives.
    static func mentionLabel(for userID: String, given label: String?, keepsLinkText: Bool = false,
                             name: (String) -> String?) -> String {
        if keepsLinkText, let own = name(userID)?.trimmingCharacters(in: .whitespacesAndNewlines), !own.isEmpty {
            return "@" + own
        }
        var shown = keepsLinkText ? label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" : ""
        // Some clients put the raw ID in the link text; a name reads better.
        if shown.isEmpty || shown.hasPrefix("@") && shown.contains(":") {
            let known = name(userID)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            shown = known.isEmpty ? userID.matrixLocalpart : known
        }
        return shown.hasPrefix("@") ? shown : "@" + shown
    }

    private static let userIDPattern = try! NSRegularExpression(
        pattern: #"(?<![\w/@.])@[A-Za-z0-9._=\-/+]+:[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*(:\d+)?"#)

    /// The people a message mentions, by user ID, in the order they first come: linked to, as
    /// Matrix apps mention someone, or written out ("@alice:example.org"). Their pills show
    /// their names.
    static func mentionedUserIDs(text: String, html: String?) -> [String] {
        var found: [String] = []
        if let html, html.contains("matrix.to/#/") || html.contains("matrix:u/") {
            for match in Self.hrefRegex.matches(in: html) {
                if let user = HTMLParser.mentionedUser(match.group(1) ?? ""), !found.contains(user) { found.append(user) }
            }
        }
        if text.contains("@") {
            let nsText = text as NSString
            for match in userIDPattern.matches(in: text, range: NSRange(location: 0, length: nsText.length)) {
                let user = nsText.substring(with: match.range)
                if !found.contains(user) { found.append(user) }
            }
        }
        return found
    }

    /// "@alice:example.org" typed or pasted into plain text.
    private static func pillBareUserIDs(in text: inout AttributedString, ownUserID: String, name: (String) -> String?) {
        replaceMatches(of: userIDPattern, in: &text) { id in
            pill(mentionLabel(for: id, given: nil, name: name), isOwn: id == ownUserID, person: id)
        }
    }

    private static let roomPattern = try! NSRegularExpression(pattern: #"(?<![\w@])@room\b"#)

    private static func pillRoomMention(in text: inout AttributedString) {
        replaceMatches(of: roomPattern, in: &text) { _ in pill("@room", isOwn: true) }
    }

    private static func replaceMatches(of pattern: NSRegularExpression, in text: inout AttributedString,
                                       with replacement: (String) -> AttributedString) {
        let plain = String(text.characters)
        let matches = pattern.matches(in: plain, range: NSRange(plain.startIndex..., in: plain))
        // Back to front, so earlier ranges stay valid.
        for match in matches.reversed() {
            guard let range = Range(match.range, in: plain),
                  let lower = AttributedString.Index(range.lowerBound, within: text),
                  let upper = AttributedString.Index(range.upperBound, within: text) else { continue }
            // Leave existing pills, links and code alone.
            let slice = text[lower..<upper]
            if slice.runs.contains(where: { $0[MentionAttribute.self] == true || $0.link != nil
                || $0.inlinePresentationIntent?.contains(.code) == true }) { continue }
            var replaced = replacement(String(plain[range]))
            // In a table, it stays in its cell.
            if let cell = slice.runs.first?[TableCellAttribute.self] { replaced[TableCellAttribute.self] = cell }
            text.replaceSubrange(lower..<upper, with: replaced)
        }
    }

    /// Made once: building a detector is costly, and every message on screen goes through one.
    static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    private static func linkBareURLs(in text: inout AttributedString) {
        guard let detector = linkDetector else { return }
        let plain = String(text.characters)
        for match in detector.matches(in: plain, range: NSRange(plain.startIndex..., in: plain)) {
            guard let url = match.url,
                  let range = Range(match.range, in: plain),
                  let lower = AttributedString.Index(range.lowerBound, within: text),
                  let upper = AttributedString.Index(range.upperBound, within: text) else { continue }
            if text[lower..<upper].runs.contains(where: { $0.link != nil || $0[MentionAttribute.self] == true }) { continue }
            text[lower..<upper].link = url
        }
    }
}

/// How an attached file reads in one line of text: the room list, an alert, a reply's quote.
enum AttachmentText {
    /// The file's name, then its caption if it has one: "sunset.jpg · Look at this".
    ///
    /// - Parameter kind: what to call it if it has no name, such as "Image".
    static func line(name: String, caption: String?, kind: String) -> String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let shown = name.isEmpty ? kind : name
        let caption = caption?.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return caption.isEmpty || caption == name ? shown : "\(shown) · \(caption)"
    }

    /// A sticker in a line, by what it shows (its sender's words for it: a name, or a Telegram
    /// pack's emoji): "Party time sticker", "😀 sticker", or "Sticker" if it says nothing. Not
    /// "Sticker: Party time", which after "Bob: " in the room list reads as a message from
    /// someone called Sticker.
    static func sticker(_ body: String) -> String {
        let name = stickerName(body)
        return name.isEmpty ? "Sticker" : "\(name) sticker"
    }

    /// What a sticker shows, in one line: empty if it says nothing.
    static func stickerName(_ body: String) -> String {
        body.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// A custom emoji (`<img data-mx-emoticon>`, from a room's or a person's own set): its picture
/// on the server, drawn in place of its name once loaded (MessageText), and its name
/// (":blobcat:"), the text it is everywhere else: previews, notifications, copies.
struct CustomEmoji: Hashable {
    var source: String
    var name: String
    /// Its place among the message's custom emoji: the same emoji twice running is two, not one
    /// run of text, which would be drawn as one picture.
    var number = 0

    /// For VoiceOver: the name without its colons.
    var label: String {
        let bare = name.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
        return bare.isEmpty ? "Custom emoji" : bare
    }
}

enum CustomEmojiAttribute: AttributedStringKey {
    typealias Value = CustomEmoji
    static let name = "huddle.customEmoji"
}

/// Marks a run as a mention pill, so later passes leave it alone.
enum MentionAttribute: AttributedStringKey {
    typealias Value = Bool
    static let name = "huddle.mention"
}

/// Where in a table a run of text is: its cell, or (column -1) what stands between cells, for
/// the timeline to draw the table as one (MessageSegments). In plain text, its cells read in
/// rows, " | " between them.
struct TableCell: Hashable {
    var table: Int
    var row: Int
    var column: Int
    var isHeader: Bool
}

enum TableCellAttribute: AttributedStringKey {
    typealias Value = TableCell
    static let name = "huddle.tableCell"
}

/// A block of code (`<pre>`), for the timeline to draw in a box of its own (MessageSegments):
/// its number in the message, and, in a list, the bullet or number of the item it's in, to line
/// up with that item's text; and the language its sender named, for its corner. In a quote or
/// a table, code keeps to their lines, unmarked.
struct CodeBlock: Hashable {
    var number: Int
    var indent: String
    var language: String?
}

enum CodeBlockAttribute: AttributedStringKey {
    typealias Value = CodeBlock
    static let name = "huddle.codeBlock"
}

/// How code looks: in a monospaced font a little smaller than the text round it, as it reads
/// at the same size; in a line of text, on a faint wash of its own.
enum CodeStyle {
    static let font = Font.callout.monospaced()
    static let wash = Color.primary.opacity(0.07)
}

/// Headings: bold, and the first three levels a size up each, as the Mac's own title styles
/// are, so a heading reads as one rather than as a bold line.
enum HeadingStyle {
    static func font(level: Int) -> Font? {
        switch level {
        case 1: .title
        case 2: .title2
        case 3: .title3
        default: nil
        }
    }
}

/// A spoiler (`<span data-mx-spoiler>`): hidden behind a pill until it's clicked. The pill links
/// to its number in the message, which the timeline takes as the click (not a link to open).
/// A mention's pill, as a link: a click on it shows the person's card (PersonCard).
enum PersonLink {
    static let scheme = "x-huddle-person"

    static func link(_ userID: String) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#")
        return userID.addingPercentEncoding(withAllowedCharacters: allowed).flatMap { URL(string: "\(scheme):\($0)") }
    }

    /// The person a click on a pill is for.
    static func userID(in url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        let id = String(url.absoluteString.dropFirst(scheme.count + 1))
        return (id.removingPercentEncoding ?? id).hasPrefix("@") ? id.removingPercentEncoding ?? id : nil
    }
}

/// A collapsible section (`<details>`, with its `<summary>`), as bots and HTML pasted from the
/// web send them: folded away behind its summary, with a disclosure triangle (▸), unless sent
/// open; a click on the summary, a link to its number in the message, opens or shuts it (▾).
enum CollapsibleSection {
    static let scheme = "x-huddle-section"
    static let closedMark = "▸\u{00A0}"
    static let openMark = "▾\u{00A0}"

    static func link(_ number: Int) -> URL { URL(string: "\(scheme):\(number)")! }

    /// The section a click on a summary is for.
    static func number(in url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}

enum Spoiler {
    static let scheme = "x-huddle-spoiler"

    static func link(_ number: Int) -> URL { URL(string: "\(scheme):\(number)")! }

    /// The spoiler a click on its pill is for.
    static func number(in url: URL) -> Int? {
        guard url.scheme == scheme else { return nil }
        return Int(url.absoluteString.dropFirst(scheme.count + 1))
    }
}

/// Colours a sender gave their text (`data-mx-color` and `data-mx-bg-color`, or the older
/// `<font color>`): as sent, but darkened or lightened as little as it takes to read, the contrast
/// WCAG asks of text (4.5 to 1), so that navy still reads in the dark and yellow in the light.
enum SenderColor {
    static let contrast: CGFloat = 4.5

    /// The lightest background text is on in each appearance: others' bubbles, white in the
    /// light, and a grey over the window in the dark. Text that reads on it reads on the rest.
    static let lightBackground = NSColor.white
    static let darkBackground = NSColor(srgbRed: 0.21, green: 0.21, blue: 0.22, alpha: 1)

    /// "#rrggbb", as Matrix has it, or "#rgb". Nothing else: no colour names.
    static func parse(_ value: String) -> NSColor? {
        var hex = value.trimmingCharacters(in: .whitespaces)
        guard hex.hasPrefix("#") else { return nil }
        hex.removeFirst()
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, hex.allSatisfy(\.isHexDigit), let rgb = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255,
                       blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }

    /// Text in `color` on the timeline's own background, as the appearance has it.
    static func readable(_ color: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            adjusted(color, on: appearance.isDark ? darkBackground : lightBackground)
        })
    }

    /// Text on a background the sender gave it: in their colour, if they gave one, or else in
    /// black or white, whichever reads on it.
    static func readable(_ color: NSColor?, on background: NSColor) -> Color {
        Color(nsColor: adjusted(color ?? farthest(from: background), on: background))
    }

    /// `color`, taken toward black or white (whichever is farther from `background`) as little as
    /// it takes to read on it.
    static func adjusted(_ color: NSColor, on background: NSColor) -> NSColor {
        guard ratio(color, background) < contrast else { return color }
        let target = farthest(from: background)
        var enough: CGFloat = 1, short: CGFloat = 0
        for _ in 0..<12 {
            let middle = (enough + short) / 2
            if ratio(mix(color, target, middle), background) >= contrast { enough = middle } else { short = middle }
        }
        return mix(color, target, enough)
    }

    /// The contrast between two colours, as WCAG measures it: 1 to 21.
    static func ratio(_ first: NSColor, _ second: NSColor) -> CGFloat {
        let (a, b) = (luminance(first), luminance(second))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    private static func farthest(from background: NSColor) -> NSColor {
        ratio(.black, background) >= ratio(.white, background) ? .black : .white
    }

    private static func luminance(_ color: NSColor) -> CGFloat {
        guard let srgb = color.usingColorSpace(.sRGB) else { return 0 }
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(srgb.redComponent) + 0.7152 * linear(srgb.greenComponent)
            + 0.0722 * linear(srgb.blueComponent)
    }

    private static func mix(_ color: NSColor, _ other: NSColor, _ fraction: CGFloat) -> NSColor {
        guard let from = color.usingColorSpace(.sRGB), let to = other.usingColorSpace(.sRGB) else { return color }
        return from.blended(withFraction: fraction, of: to) ?? color
    }
}

/// A small, forgiving reader for the subset of HTML that Matrix messages use.
private struct HTMLParser {
    let html: String
    let ownUserID: String
    /// Plain text (previews and alerts): mentions read as the sender wrote them, not as the
    /// person's name, and quotes have no bars.
    let keepsLinkText: Bool
    let shownSpoilers: Set<Int>
    let toggledSections: Set<Int>
    let name: (String) -> String?
    let roomName: (String) -> String?

    private var output = AttributedString()
    private var bold = 0, italic = 0, strike = 0, code = 0, pre = 0, quote = 0, underline = 0
    private var raised = 0, lowered = 0   // <sup>, <sub>
    /// The level of the heading being read, if any (1 for <h1>).
    private var heading = 0
    /// For each <span> and <font> open, in order: which it is, whether it's a spoiler's, and the
    /// colours it gives its text, if any.
    private var spans: [OpenSpan] = []

    private struct OpenSpan {
        let tag: String
        let isSpoiler: Bool
        let color: NSColor?
        let background: NSColor?
    }
    /// The spoiler being read, if any: its number, why it's hidden, and where its text began
    /// in `output`, in characters. (Spoilers inside it are part of it.)
    private var openSpoiler: (number: Int, reason: String, start: Int)?
    private var spoilerCount = 0
    /// The collapsible sections being read, innermost last: each one's number, whether it shows,
    /// and where its summary and what it holds began in `output`, in characters.
    private var sections: [(number: Int, isOpen: Bool, summaryStart: Int?, contentStart: Int)] = []
    private var sectionCount = 0
    /// The table being read (only the outermost, if one is inside another): its number and
    /// where in it the text is. `cell` is nil between cells.
    private var table: (number: Int, row: Int, column: Int, inHeader: Bool, cell: TableCell?)?
    private var tableDepth = 0
    private var tableCount = 0
    /// The code block being read, if it's one drawn in a box.
    private var codeBlock: CodeBlock?
    private var codeBlockCount = 0
    /// Where the boxed block's text began in `output`, in characters, and the language its
    /// sender named (`<code class="language-swift">`), to colour it once it ends.
    private var codeBlockStart: Int?
    /// Custom emoji so far, to number each.
    private var emojiCount = 0
    private var codeLanguage: String?
    /// The link being read, if any: where it goes, and where its text began in `output`, in
    /// characters, to check the text against where the link goes once it ends.
    private var openLink: (target: URL?, start: Int)?
    /// Collects a mention link's text until its closing tag.
    private var mention: (userID: String, label: String)?
    /// Collects a link to a room's text until its closing tag: where it goes (`RoomLink.target`).
    private var roomMention: (target: String, label: String)?
    private var lists: [Int?] = []          // nil for bullets, a counter for numbered lists
    /// For each list open, its latest item's bullet or number, as written, indent and all.
    private var itemPrefixes: [String] = []
    private var skipDepth = 0               // inside <mx-reply>
    private var atLineStart = true
    private var paragraphJustEnded = false
    private static let quoteBar = MessageFormatter.quoteBar
    private static let deepestIndent = 6

    init(html: String, ownUserID: String, keepsLinkText: Bool, shownSpoilers: Set<Int>,
         toggledSections: Set<Int> = [],
         name: @escaping (String) -> String?, roomName: @escaping (String) -> String? = { _ in nil }) {
        self.html = html
        self.ownUserID = ownUserID
        self.keepsLinkText = keepsLinkText
        self.shownSpoilers = shownSpoilers
        self.toggledSections = toggledSections
        self.name = name
        self.roomName = roomName
    }

    mutating func parse() -> AttributedString {
        var index = html.startIndex
        while index < html.endIndex {
            if html[index] == "<", let close = html[index...].firstIndex(of: ">") {
                handleTag(String(html[html.index(after: index)..<close]))
                index = html.index(after: close)
            } else if html[index] == "<" {
                // No ">" anywhere after this "<", so none after any later one either: the rest
                // is text. (Looking again from each "<" would take time growing with the square
                // of the message's length, which a message of nothing but "<" could use to hang
                // the app.)
                handleText(String(html[index...]))
                break
            } else {
                let next = html[html.index(after: index)...].firstIndex(of: "<") ?? html.endIndex
                handleText(String(html[index..<next]))
                index = next
            }
        }
        endLink()
        endSpoiler()
        // Drop trailing line breaks left by closing block tags.
        while let last = output.characters.last, last.isNewline {
            output.removeSubrange(output.index(beforeCharacter: output.endIndex)..<output.endIndex)
        }
        return output
    }

    private mutating func handleText(_ raw: String) {
        guard skipDepth == 0 else { return }
        var text = Self.decodeEntities(raw)
        if pre == 0 {
            // HTML treats any run of whitespace, line breaks included, as one space.
            text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            if atLineStart { text = String(text.drop(while: { $0 == " " })) }
        }
        guard !text.isEmpty else { return }
        if mention != nil {
            mention?.label += text
            return
        }
        if roomMention != nil {
            roomMention?.label += text
            return
        }
        // Between a table's cells, only the HTML's own layout.
        if table != nil, table?.cell == nil, text.allSatisfy(\.isWhitespace) { return }
        append(text)
    }

    private mutating func append(_ text: String) {
        // Every quoted line starts with a bar: each of a block of code's too, which come in one.
        if quote > 0, text.dropLast().contains(where: \.isNewline) {
            let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            for (index, line) in lines.enumerated() where index < lines.count - 1 || !line.isEmpty {
                appendLine(index < lines.count - 1 ? line + "\n" : String(line))
            }
            return
        }
        appendLine(text)
    }

    private mutating func appendLine(_ text: String) {
        // Where a line really begins: after a list item's number, or in a table's cell, the text
        // is taken to begin a line too (for the spaces it drops), but the line has its bar.
        if quote > 0, !keepsLinkText, output.characters.last?.isNewline ?? true {
            // The bar as it is, whatever the line is in: code, a link.
            var bar = AttributedString(Self.quoteBar)
            bar.foregroundColor = .secondary
            output.append(placed(bar))
            atLineStart = false
        }
        var piece = AttributedString(text)
        var intent: InlinePresentationIntent = []
        if bold > 0 { intent.insert(.stronglyEmphasized) }
        if italic > 0 { intent.insert(.emphasized) }
        if strike > 0 { intent.insert(.strikethrough) }
        let headingFont = HeadingStyle.font(level: heading)
        if let headingFont { piece.font = headingFont }
        if code > 0 || pre > 0 {
            intent.insert(.code)
            // In a heading, as big as the heading.
            piece.font = headingFont?.monospaced() ?? CodeStyle.font
            // A block has its box; elsewhere code is on a wash of its own.
            if pre == 0 { piece.backgroundColor = CodeStyle.wash }
        }
        if !intent.isEmpty { piece.inlinePresentationIntent = intent }
        if underline > 0 { piece.underlineStyle = .single }
        if raised > 0 || lowered > 0 {
            piece.font = code > 0 || pre > 0 ? Font.footnote.monospaced() : .footnote
            piece.swiftUI.baselineOffset = raised > 0 ? 4 : -2
        }
        if quote > 0 { piece.foregroundColor = .secondary }
        if !keepsLinkText { colored(&piece) }
        if let target = openLink?.target { piece.link = target }
        output.append(placed(piece))
        atLineStart = text.last?.isNewline == true
        paragraphJustEnded = false
    }

    /// `piece` in the colours the sender gave it, if any (the innermost <span> or <font> that
    /// says), each made to read on what it's on (SenderColor).
    private func colored(_ piece: inout AttributedString) {
        let color = spans.last { $0.color != nil }?.color
        if let background = spans.last(where: { $0.background != nil })?.background {
            piece.backgroundColor = Color(nsColor: background)
            piece.foregroundColor = SenderColor.readable(color, on: background)
        } else if let color {
            piece.foregroundColor = SenderColor.readable(color)
        }
    }

    /// `piece`, marked with where it is: in the table being read, or the code block, if any.
    private func placed(_ piece: AttributedString) -> AttributedString {
        guard table != nil || codeBlock != nil else { return piece }
        var marked = piece
        if let table {
            marked[TableCellAttribute.self] = table.cell
                ?? TableCell(table: table.number, row: max(0, table.row), column: -1, isHeader: false)
        }
        if let codeBlock { marked[CodeBlockAttribute.self] = codeBlock }
        return marked
    }

    /// Makes sure the output ends with at least `count` line breaks, unless it is empty.
    private mutating func breakLine(_ count: Int = 1) {
        guard !output.characters.isEmpty else { return }
        var existing = 0
        for character in output.characters.reversed() {
            guard character == "\n" else { break }
            existing += 1
        }
        if existing < count { output.append(placed(AttributedString(String(repeating: "\n", count: count - existing)))) }
        atLineStart = true
    }

    private mutating func handleTag(_ raw: String) {
        let isClosing = raw.hasPrefix("/")
        let body = raw.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let tag = body.prefix { !$0.isWhitespace }.lowercased()

        if tag == "mx-reply" {
            skipDepth = max(0, skipDepth + (isClosing ? -1 : 1))
            return
        }
        guard skipDepth == 0 else { return }

        defer { if tag != "p" && tag != "div" || !isClosing { paragraphJustEnded = false } }
        switch tag {
        case "b", "strong": bold = max(0, bold + (isClosing ? -1 : 1))
        case "i", "em": italic = max(0, italic + (isClosing ? -1 : 1))
        case "del", "s", "strike": strike = max(0, strike + (isClosing ? -1 : 1))
        case "code":
            code = max(0, code + (isClosing ? -1 : 1))
            if !isClosing, codeBlock != nil, codeLanguage == nil {
                codeLanguage = Self.attribute("class", in: body)
                    .flatMap { MessageFormatter.codeLanguageRegex.firstMatch(in: $0)?.group(1) }
            }
        case "pre":
            if isClosing {
                pre = max(0, pre - 1)
                if pre == 0 {
                    nameLanguage()
                    colorCode()
                    codeBlock = nil
                }
                breakLine()
            } else {
                breakLine()
                pre += 1
                // In a box, unless it's in a quote or a table, whose lines it keeps to.
                if pre == 1, quote == 0, table == nil {
                    codeBlock = CodeBlock(number: codeBlockCount, indent: itemPrefixes.last ?? "")
                    codeBlockCount += 1
                    codeBlockStart = output.characters.count
                    codeLanguage = nil
                }
            }
        case "br":
            output.append(placed(AttributedString("\n")))
            atLineStart = true
        case "u", "ins": underline = max(0, underline + (isClosing ? -1 : 1))
        case "sup": raised = max(0, raised + (isClosing ? -1 : 1))
        case "sub": lowered = max(0, lowered + (isClosing ? -1 : 1))
        case "span", "font":
            if isClosing {
                guard let index = spans.lastIndex(where: { $0.tag == tag }) else { break }
                let closed = spans.remove(at: index)
                if closed.isSpoiler, !spans.contains(where: \.isSpoiler) { endSpoiler() }
            } else {
                let isSpoiler = tag == "span" && Self.hasAttribute("data-mx-spoiler", in: body)
                if isSpoiler, !spans.contains(where: \.isSpoiler) {
                    endLink()
                    openSpoiler = (spoilerCount, Self.attribute("data-mx-spoiler", in: body).map(Self.decodeEntities) ?? "",
                                   output.characters.count)
                    spoilerCount += 1
                }
                // Matrix's own attributes, and the old <font color> that some clients send.
                let color = (Self.attribute("data-mx-color", in: body) ?? Self.attribute("color", in: body))
                    .flatMap(SenderColor.parse)
                let background = Self.attribute("data-mx-bg-color", in: body).flatMap(SenderColor.parse)
                // Not nested without end: a message of nothing but <span> would otherwise
                // keep thousands of them.
                if spans.count < 64 {
                    spans.append(OpenSpan(tag: tag, isSpoiler: isSpoiler, color: color, background: background))
                }
            }
        case "table":
            tableDepth = max(0, tableDepth + (isClosing ? -1 : 1))
            if isClosing, tableDepth == 0 {
                endCell()
                table = nil
                breakLine()
            } else if !isClosing, tableDepth == 1 {
                breakLine()
                table = (tableCount, -1, -1, false, nil)
                tableCount += 1
            }
        case "thead":
            if tableDepth == 1 { table?.inHeader = !isClosing }
        case "tr":
            guard tableDepth == 1, table != nil else { break }
            endCell()
            guard !isClosing, var current = table else { break }
            current.row += 1
            current.column = -1
            table = current
            // Each row on a line of its own, in plain text.
            if current.row > 0 { output.append(placed(AttributedString("\n"))) }
            atLineStart = true
        case "th", "td":
            guard tableDepth == 1, table != nil else {
                // A table in a table's cell: its cells read along the line.
                if !isClosing, tableDepth > 1 { append(" ") }
                break
            }
            endCell()
            guard !isClosing, var current = table else { break }
            current.column += 1
            table = current
            if current.column > 0 { append(" | ") }
            let header = tag == "th" || current.inHeader
            table?.cell = TableCell(table: current.number, row: max(0, current.row), column: current.column, isHeader: header)
            if header { bold += 1 }
            atLineStart = true
        case "p", "div":
            // A blank line between two paragraphs, but not between a paragraph and a list,
            // quote or code block next to it.
            if isClosing {
                breakLine()
                paragraphJustEnded = true
                return
            }
            breakLine(paragraphJustEnded ? 2 : 1)
        case "h1", "h2", "h3", "h4", "h5", "h6":
            // A blank line before a heading; what it heads follows straight after.
            breakLine(isClosing ? 1 : 2)
            bold = max(0, bold + (isClosing ? -1 : 1))
            heading = isClosing ? 0 : Int(tag.dropFirst()) ?? 0
        case "blockquote":
            breakLine()
            quote = max(0, quote + (isClosing ? -1 : 1))
        case "ul", "ol":
            breakLine()
            if isClosing {
                _ = lists.popLast()
                _ = itemPrefixes.popLast()
            } else {
                lists.append(tag == "ol" ? 1 : nil)
                itemPrefixes.append("")
            }
        case "li":
            breakLine()
            guard !isClosing else { return }
            // Indented no deeper than a few levels: a message nesting thousands of lists would
            // otherwise grow to hundreds of millions of characters.
            let indent = String(repeating: "    ", count: min(max(0, lists.count - 1), Self.deepestIndent))
            let prefix: String
            if let last = lists.indices.last, let number = lists[last] {
                prefix = "\(indent)\(number). "
                lists[last] = number + 1
            } else {
                prefix = "\(indent)•  "
            }
            append(prefix)
            if !itemPrefixes.isEmpty { itemPrefixes[itemPrefixes.count - 1] = prefix }
            atLineStart = true
        case "hr":
            breakLine()
            append("———")
            breakLine()
        case "a":
            // Links don't nest: one opened inside another ends that one first, as in a browser.
            // (Each link's text is checked as it ends, so thousands of links nested in one another
            // would check the same long text thousands of times: one message could hang the app.)
            endLink()
            guard !isClosing else { return }
            let href = Self.attribute("href", in: body).map(Self.decodeEntities)
            if let userID = href.flatMap(Self.mentionedUser) {
                mention = (userID, "")
            } else if let target = href.flatMap(RoomLink.target(of:)), Self.isPilled(target, roomName: roomName) {
                roomMention = (target, "")
            } else {
                openLink = (href.flatMap { URL(string: $0) }, output.characters.count)
            }
        case "img":
            let alt = Self.attribute("alt", in: body) ?? ""
            if !keepsLinkText, Self.hasAttribute("data-mx-emoticon", in: body),
               let source = Self.attribute("src", in: body).map(Self.decodeEntities), source.hasPrefix("mxc://") {
                // Its name, marked as the emoji it stands for.
                let name = Self.decodeEntities(alt).trimmingCharacters(in: .whitespacesAndNewlines)
                let shown = name.isEmpty ? Self.decodeEntities(Self.attribute("title", in: body) ?? ":emoji:") : name
                let before = output.characters.count
                handleText(shown)
                let added = output.characters.count - before
                if added > 0, String(output.characters.suffix(added)).hasSuffix(shown) {
                    let lower = output.characters.index(output.endIndex, offsetBy: -shown.count)
                    output[lower...][CustomEmojiAttribute.self] = CustomEmoji(source: source, name: shown, number: emojiCount)
                    emojiCount += 1
                }
            } else if !alt.isEmpty {
                handleText(alt)
            }
        case "details":
            if isClosing {
                endSection()
            } else {
                breakLine()
                let number = sectionCount
                sectionCount += 1
                let isOpen = Self.hasAttribute("open", in: body) != toggledSections.contains(number)
                sections.append((number, isOpen, nil, output.characters.count))
            }
        case "summary":
            guard !sections.isEmpty else { break }
            breakLine()
            if isClosing {
                sections[sections.count - 1].contentStart = output.characters.count
            } else if sections[sections.count - 1].summaryStart == nil {
                sections[sections.count - 1].summaryStart = output.characters.count
            }
        default:
            break   // anything unknown: keep the text, drop the tag
        }
    }

    /// The block of code just ended, marked with the language its sender named, which comes only
    /// after it has begun (`<pre><code class="language-swift">`).
    private mutating func nameLanguage() {
        guard let start = codeBlockStart, let language = codeLanguage, var block = codeBlock,
              start < output.characters.count else { return }
        block.language = language
        let lower = output.characters.index(output.startIndex, offsetBy: start)
        output[lower...][CodeBlockAttribute.self] = block
    }

    /// The block of code just ended in its language's colours, if its sender named one this
    /// knows (SyntaxHighlighter). Not in plain text, which has no colours.
    private mutating func colorCode() {
        defer {
            codeBlockStart = nil
            codeLanguage = nil
        }
        guard !keepsLinkText, let start = codeBlockStart, let language = codeLanguage,
              let grammar = SyntaxHighlighter.Grammar.named(language),
              start < output.characters.count else { return }
        let lower = output.characters.index(output.startIndex, offsetBy: start)
        let code = String(output.characters[lower...])
        guard code.count <= SyntaxHighlighter.longest else { return }
        // Each token's place found from the last one's, not from the start: once through.
        var cursor = lower
        var position = 0
        for token in SyntaxHighlighter.tokens(in: code, grammar: grammar) {
            let from = output.characters.index(cursor, offsetBy: token.range.lowerBound - position)
            let to = output.characters.index(from, offsetBy: token.range.count)
            output[from..<to].foregroundColor = SyntaxHighlighter.color(token.kind)
            cursor = to
            position = token.range.upperBound
        }
    }

    /// Ends the open link or mention, if there is one. A mention becomes its pill. A link whose
    /// text is itself an address, of somewhere other than where it goes, asks before going there
    /// (LinkPolicy); plain text has no links, so nothing to check.
    private mutating func endLink() {
        if let mention {
            self.mention = nil
            var pill = MessageFormatter.pill(
                MessageFormatter.mentionLabel(for: mention.userID, given: mention.label,
                                              keepsLinkText: keepsLinkText, name: name),
                isOwn: mention.userID == ownUserID, person: keepsLinkText ? nil : mention.userID)
            // Bold or italic round it, as the text round it is.
            var intent = pill.inlinePresentationIntent ?? []
            if bold > 0 { intent.insert(.stronglyEmphasized) }
            if italic > 0 { intent.insert(.emphasized) }
            if !intent.isEmpty { pill.inlinePresentationIntent = intent }
            if let font = HeadingStyle.font(level: heading) { pill.font = font }
            output.append(placed(pill))
            atLineStart = false
        } else if let roomMention {
            self.roomMention = nil
            endRoomLink(roomMention)
        } else if let openLink {
            self.openLink = nil
            guard !keepsLinkText, let target = openLink.target, openLink.start < output.characters.count else { return }
            let lower = output.characters.index(output.startIndex, offsetBy: openLink.start)
            let checked = LinkPolicy.link(to: target, shown: String(output.characters[lower...]))
            if checked != target { output[lower...].link = checked }
        }
    }

    /// Whether a link to a room reads as its pill: a room the account is in, or one with an
    /// address. A link to a room by its ID alone, which the account isn't in, stays the
    /// sender's words, a link: there's nothing better to say it by.
    private static func isPilled(_ target: String, roomName: (String) -> String?) -> Bool {
        let room = RoomLink.room(of: target)
        return room.hasPrefix("#") || roomName(room) != nil
    }

    /// A link to a room ended: its pill. A room the account is in reads as "#" and its name, as
    /// a mention reads as the person's; one it isn't in, as its address. Either opens it, or
    /// offers to join it, on a click (RoomLinks.swift). Plain text (previews and alerts) says
    /// what the sender wrote, unless the account is in the room.
    private mutating func endRoomLink(_ link: (target: String, label: String)) {
        let room = RoomLink.room(of: link.target)
        let given = link.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let label: String
        if let known = roomName(room)?.trimmingCharacters(in: .whitespacesAndNewlines), !known.isEmpty {
            label = known.hasPrefix("#") ? known : "#" + known
        } else {
            label = keepsLinkText && !given.isEmpty ? given : room
        }
        guard !keepsLinkText else { return append(label) }
        var pill = MessageFormatter.pill(label, isOwn: false)
        pill.link = URL(string: RoomLink.url(for: link.target))
        var intent = pill.inlinePresentationIntent ?? []
        if bold > 0 { intent.insert(.stronglyEmphasized) }
        if italic > 0 { intent.insert(.emphasized) }
        if !intent.isEmpty { pill.inlinePresentationIntent = intent }
        if let font = HeadingStyle.font(level: heading) { pill.font = font }
        output.append(placed(pill))
        atLineStart = false
    }

    /// Ends the table cell being read, if any, whether or not its closing tag said so.
    private mutating func endCell() {
        guard let cell = table?.cell else { return }
        endLink()
        if cell.isHeader { bold = max(0, bold - 1) }
        table?.cell = nil
    }

    /// Ends the collapsible section being read. Its summary (or, with none, "Details", as a
    /// browser says) is marked as one that opens and shuts, and links to its number; folded, what
    /// it holds goes. Plain text, and copies, have it all.
    private mutating func endSection() {
        guard let section = sections.popLast() else { return }
        endLink()
        breakLine()
        let count = output.characters.count
        let summaryStart = min(section.summaryStart ?? section.contentStart, count)
        var contentStart = max(summaryStart, min(section.contentStart, count))
        if section.summaryStart == nil {
            // No summary sent: a line of its own, before what it holds.
            let index = output.characters.index(output.startIndex, offsetBy: summaryStart)
            output.insert(placed(AttributedString("Details\n")), at: index)
            contentStart = summaryStart + "Details\n".count
        }
        guard !keepsLinkText else { return }
        if !section.isOpen, contentStart < output.characters.count {
            output.removeSubrange(output.characters.index(output.startIndex, offsetBy: contentStart)...)
        }
        // The summary's own line, without the break after it.
        var summaryEnd = contentStart
        while summaryEnd > summaryStart,
              output.characters[output.characters.index(output.startIndex, offsetBy: summaryEnd - 1)] == "\n" {
            summaryEnd -= 1
        }
        let mark = AttributedString(section.isOpen ? CollapsibleSection.openMark : CollapsibleSection.closedMark)
        output.insert(placed(mark), at: output.characters.index(output.startIndex, offsetBy: summaryStart))
        summaryEnd += mark.characters.count
        let lower = output.characters.index(output.startIndex, offsetBy: summaryStart)
        let upper = output.characters.index(output.startIndex, offsetBy: summaryEnd)
        output[lower..<upper].link = CollapsibleSection.link(section.number)
        if output.characters.last != "\n" { output.append(AttributedString("\n")) }
        atLineStart = true
    }

    /// Ends the spoiler being read, if any. Unless it's been clicked to show, its text gives way
    /// to a pill saying it's a spoiler (and why, if the sender said), which shows it on a click;
    /// shown, it keeps a faint wash, to say it was one. Plain text says only that it's there.
    private mutating func endSpoiler() {
        guard let spoiler = openSpoiler else { return }
        openSpoiler = nil
        endLink()
        let start = min(spoiler.start, output.characters.count)
        let lower = output.characters.index(output.startIndex, offsetBy: start)
        if shownSpoilers.contains(spoiler.number), !keepsLinkText {
            output[lower...].backgroundColor = Color.secondary.opacity(0.15)
            return
        }
        // The cell it began in, if it's in a table.
        let cell = lower < output.endIndex ? output[lower...].runs.first?[TableCellAttribute.self] : nil
        output.removeSubrange(lower...)
        let reason = spoiler.reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = reason.isEmpty ? "Spoiler" : "Spoiler: \(reason)"
        var pill = AttributedString(keepsLinkText ? label : "\u{202F}\(label)\u{202F}")
        if !keepsLinkText {
            pill.link = Spoiler.link(spoiler.number)
            pill.backgroundColor = Color.secondary.opacity(0.2)
            pill[MentionAttribute.self] = true
        }
        if let cell { pill[TableCellAttribute.self] = cell }
        output.append(pill)
        atLineStart = false
    }

    private static func hasAttribute(_ name: String, in tag: String) -> Bool {
        tag.range(of: "\\b\(name)\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The user ID in a matrix.to (or matrix:) link to a person, if that is what it is.
    fileprivate static func mentionedUser(_ href: String) -> String? {
        let decoded = href.removingPercentEncoding ?? href
        if let range = decoded.range(of: "matrix.to/#/") {
            let target = decoded[range.upperBound...].prefix { $0 != "?" && $0 != "/" }
            return target.hasPrefix("@") ? String(target) : nil
        }
        if decoded.hasPrefix("matrix:u/") {
            return "@" + decoded.dropFirst("matrix:u/".count).prefix { $0 != "?" }
        }
        return nil
    }

    /// Made once each, rather than for every tag of every message. A name is a whole one:
    /// "color" isn't the end of "data-mx-color".
    private static let attributePatterns: [String: NSRegularExpression] = Dictionary(uniqueKeysWithValues:
        ["href", "alt", "src", "title", "data-mx-spoiler", "data-mx-color", "data-mx-bg-color", "color", "class"].compactMap { name in
            (try? NSRegularExpression(pattern: "(?<![-\\w])\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)')", options: .caseInsensitive))
                .map { (name, $0) }
        })

    private static func attribute(_ name: String, in tag: String) -> String? {
        guard let regex = attributePatterns[name],
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for group in [2, 3] {
            if let range = Range(match.range(at: group), in: tag) { return String(tag[range]) }
        }
        return nil
    }

    private static let entities = ["&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'",
                                   "&nbsp;": "\u{00A0}", "&amp;": "&"]

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
        // "&amp;" goes last (it is last in the list below) so "&amp;lt;" stays "&lt;".
        for key in ["&lt;", "&gt;", "&quot;", "&#39;", "&apos;", "&nbsp;", "&amp;"] {
            result = result.replacingOccurrences(of: key, with: entities[key]!)
        }
        // Numeric forms: &#8217; and &#x2019;
        guard let regex = try? NSRegularExpression(pattern: "&#(x[0-9A-Fa-f]+|[0-9]+);") else { return result }
        for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
            guard let whole = Range(match.range, in: result), let digits = Range(match.range(at: 1), in: result) else { continue }
            let token = result[digits]
            let value = token.hasPrefix("x") ? UInt32(token.dropFirst(), radix: 16) : UInt32(token)
            if let value, let scalar = Unicode.Scalar(value) {
                result.replaceSubrange(whole, with: String(Character(scalar)))
            }
        }
        return result
    }
}
