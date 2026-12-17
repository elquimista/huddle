import AppKit
import Foundation
import os
import Perception

/// What a link in a message leads to, as the account's server describes it (`LinkPreviews`): the
/// page's title, its site, a line or two about it and its picture, and the video it plays, if
/// any. Synapse's preview of a YouTube or Vimeo link names its player; a link straight to a video
/// file, which servers don't preview, is a video of its own (`videoFile`).
struct LinkPreview: Equatable, Sendable {
    /// The page's picture, uploaded by the server: an mxc address, loaded as any other media.
    struct Picture: Equatable, Sendable {
        let url: String
        var width: Double?
        var height: Double?
    }

    struct Video: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// The site's own player, a web page (YouTube's, Vimeo's).
            case player
            /// A file the system plays.
            case file
        }

        let url: URL
        let kind: Kind
        var width: Double?
        var height: Double?

        /// Width over height, as the site gives it; 16:9 when it doesn't.
        var aspect: Double {
            guard let width, let height, width > 0, height > 0 else { return 16.0 / 9.0 }
            return min(max(width / height, 0.5), 2.4)
        }
    }

    /// The link as written in the message.
    let link: URL
    var title: String?
    var siteName: String?
    var summary: String?
    var picture: Picture?
    /// A picture this Mac loads itself, from its site: only a YouTube video's, and only when the
    /// server's doesn't come (`YouTubeVideo`).
    var pictureAddress: URL?
    var video: Video?

    /// Nothing worth a card: no title, no picture, no video.
    var isEmpty: Bool { title == nil && picture == nil && video == nil }
}

extension LinkPreview {
    /// From the server's answer, OpenGraph's names for things ("og:title", "og:image", …). Only a
    /// picture the server took in (mxc) is used: one elsewhere would be fetched from this Mac.
    init(link: URL, openGraph og: [String: Any]) {
        func text(_ key: String, most: Int) -> String? {
            guard let value = og[key] as? String else { return nil }
            let line = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !line.isEmpty else { return nil }
            return line.count > most ? String(line.prefix(most - 1)) + "…" : line
        }
        func number(_ key: String) -> Double? {
            if let value = og[key] as? NSNumber { return value.doubleValue }
            if let value = og[key] as? String { return Double(value) }
            return nil
        }
        self.link = link
        title = text("og:title", most: 200)
        siteName = text("og:site_name", most: 60) ?? Self.siteName(of: link)
        summary = text("og:description", most: 300)
        if let image = og["og:image"] as? String, image.hasPrefix("mxc://") {
            picture = Picture(url: image, width: number("og:image:width"), height: number("og:image:height"))
        }
        video = Self.video(in: og, number: number)
    }

    /// The video a page plays: its player (a web page), or a file.
    private static func video(in og: [String: Any], number: (String) -> Double?) -> Video? {
        let candidates = ["og:video:secure_url", "og:video:url", "og:video", "og:player"]
        guard let address = candidates.lazy.compactMap({ og[$0] as? String }).first,
              let url = URL(string: address), url.scheme?.lowercased() == "https" else { return nil }
        let type = (og["og:video:type"] as? String)?.lowercased() ?? ""
        let kind: Video.Kind
        if type == "text/html" || og["og:player"] as? String == address {
            kind = .player
        } else if playableTypes.contains(type) || playableExtensions.contains(url.pathExtension.lowercased()) {
            kind = .file
        } else if type.isEmpty, (og["og:type"] as? String)?.hasPrefix("video") == true {
            kind = .player
        } else {
            return nil
        }
        return Video(url: url, kind: kind,
                     width: number("og:video:width") ?? number("og:player:width"),
                     height: number("og:video:height") ?? number("og:player:height"))
    }

    /// A link straight to a video file the system plays, which servers don't preview: its name
    /// for a title, its site under it.
    static func videoFile(_ link: URL) -> LinkPreview? {
        guard link.scheme?.lowercased() == "https", playableExtensions.contains(link.pathExtension.lowercased()) else {
            return nil
        }
        return LinkPreview(link: link, title: link.lastPathComponent.removingPercentEncoding ?? link.lastPathComponent,
                           siteName: siteName(of: link), video: Video(url: link, kind: .file))
    }

    /// "youtube.com", from "https://www.youtube.com/watch?v=…".
    static func siteName(of link: URL) -> String? {
        guard var host = link.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    private static let playableTypes: Set<String> = ["video/mp4", "video/quicktime", "video/x-m4v"]
    private static let playableExtensions: Set<String> = ["mp4", "m4v", "mov"]
}

extension LinkPreview.Video {
    /// What to load to play it in Huddle: YouTube's player at its privacy-enhanced address (no
    /// cookies until it plays), suggesting only the same channel's videos when it ends; YouTube's
    /// and Vimeo's set to start at once, as the click on the picture asked. Other sites' players
    /// as they are.
    var playerRequest: URLRequest {
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let host = components?.host?.lowercased() ?? ""
        var adds: [URLQueryItem] = []
        if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "youtube-nocookie.com" || host.hasSuffix(".youtube-nocookie.com") {
            components?.host = "www.youtube-nocookie.com"
            adds = [URLQueryItem(name: "autoplay", value: "1"), URLQueryItem(name: "playsinline", value: "1"),
                    URLQueryItem(name: "rel", value: "0")]
        } else if host == "player.vimeo.com" {
            adds = [URLQueryItem(name: "autoplay", value: "1")]
        }
        if !adds.isEmpty {
            let kept = (components?.queryItems ?? []).filter { item in !adds.contains { $0.name == item.name } }
            components?.queryItems = kept + adds
        }
        var request = URLRequest(url: components?.url ?? url)
        // YouTube's player refuses to play ("Error 153") for a page that doesn't say where it's
        // embedded; Huddle's own site is where.
        request.setValue(Self.embeddedAt, forHTTPHeaderField: "Referer")
        return request
    }

    static let embeddedAt = "https://huddle4matrix.com/"
}

/// Whether messages' links get previews, on this Mac, as Element keeps its own (on each device):
/// in rooms that aren't encrypted unless turned off, and in encrypted ones only if turned on, since
/// previewing a link sends it to the server, which an encrypted room's messages otherwise keep
/// from it.
enum LinkPreviewSettings {
    static let enabledKey = "linkPreviews"
    static let encryptedKey = "linkPreviewsInEncryptedRooms"

    static func shows(inEncryptedRoom encrypted: Bool, defaults: UserDefaults = .standard) -> Bool {
        shows(enabled: defaults.object(forKey: enabledKey) as? Bool ?? true,
              inEncryptedRooms: defaults.bool(forKey: encryptedKey), inEncryptedRoom: encrypted)
    }

    static func shows(enabled: Bool, inEncryptedRooms: Bool, inEncryptedRoom encrypted: Bool) -> Bool {
        enabled && (!encrypted || inEncryptedRooms)
    }
}

/// An account's link previews, from its server (`GET /_matrix/client/v1/media/preview_url`): each
/// link asked for once while Huddle runs, the answers kept for the conversation to draw. Nothing is
/// asked of a server that says it doesn't make them (the `m.preview_url` capability).
/// One URL's preview answer, observed on its own so answering one link doesn't redraw every
/// other link-bearing message across open and kept-drawn rooms.
@MainActor @Perceptible
final class LinkPreviewSlot {
    var value: LinkPreview?
    init(_ value: LinkPreview?) { self.value = value }
}

@MainActor @Perceptible
final class LinkPreviews {
    /// Each link's answer: a preview, or nil when there is none to show.
    private(set) var answers: [URL: LinkPreview?] = [:]
    @PerceptionIgnored private var slots: [URL: LinkPreviewSlot] = [:]
    @PerceptionIgnored private var asking: Set<URL> = []
    @PerceptionIgnored private var order: [URL] = []
    /// Whether the server makes previews; nil until it has said.
    @PerceptionIgnored private(set) var serverMakesThem: Bool?
    @PerceptionIgnored private var capabilityCheck: Task<Bool, Never>?

    /// Previews kept at once; the earliest asked for go first.
    static let most = 300

    /// The preview of a link, if it has been answered: nil while it's being asked for, or if
    /// there's none. Observed per URL so another link finishing leaves this message alone.
    func preview(of link: URL) -> LinkPreview? {
        if let slot = slots[link] { return slot.value }
        let slot = LinkPreviewSlot(_answers[link] ?? nil)
        slots[link] = slot
        return slot.value
    }

    /// Asks the server about a link sent at `date`, unless it has been asked already. A YouTube
    /// video's link is asked about at its plain address and finished here (`YouTubeVideo`): a
    /// server may get only YouTube's page about itself, with no video in it.
    func load(_ link: URL, sentAt date: Date, from account: AccountSession) async {
        guard _answers[link] == nil, !asking.contains(link) else { return }
        asking.insert(link)
        defer { asking.remove(link) }
        let youTube = YouTubeVideo(link)
        let makes = await makesPreviews(account)
        var answer: LinkPreview?
        if makes {
            answer = await ask(youTube?.watchURL ?? link, about: link, sentAt: date, account)
        }
        if let youTube {
            var finished = youTube.finishing(answer, link: link)
            // Its picture as a picture, through the server too, so this Mac asks YouTube
            // nothing until the video is played. A server YouTube won't serve may not get that
            // either, or have it and not hand it out: then this Mac loads it from YouTube, rather
            // than show none (`LinkPreviewCard`).
            if finished.picture == nil, makes,
               let picture = await ask(youTube.pictureURL, about: link, sentAt: date, account)?.picture {
                finished.picture = picture
            }
            finished.pictureAddress = youTube.pictureURL
            answer = finished
        }
        if answer == nil || answer?.isEmpty == true { answer = LinkPreview.videoFile(link) }
        keep(answer, for: link)
    }

    func keep(_ answer: LinkPreview?, for link: URL) {
        let cleaned = answer?.isEmpty == false ? answer : nil
        answers[link] = .some(cleaned)
        if let slot = slots[link], slot.value != cleaned {
            slot.value = cleaned
        }
        order.append(link)
        if order.count > Self.most {
            let gone = order.removeFirst()
            answers[gone] = nil
            slots[gone] = nil
        }
    }

    private func makesPreviews(_ account: AccountSession) async -> Bool {
        if let serverMakesThem { return serverMakesThem }
        let check = capabilityCheck ?? Task { [weak account] in
            guard let account,
                  let (status, json) = try? await account.clientAPI("GET", "capabilities", timeout: 15), status == 200 else {
                return true
            }
            let capability = (json["capabilities"] as? [String: Any])?["m.preview_url"] as? [String: Any]
            // Not said either way: as Element has it, assumed so.
            return capability?["enabled"] as? Bool ?? true
        }
        capabilityCheck = check
        let makes = await check.value
        serverMakesThem = makes
        return makes
    }

    /// The server's preview of `address`, for the link written in the message.
    private func ask(_ address: URL, about link: URL, sentAt date: Date, _ account: AccountSession) async -> LinkPreview? {
        let query = [URLQueryItem(name: "url", value: address.absoluteString),
                     URLQueryItem(name: "ts", value: String(Int64(date.timeIntervalSince1970 * 1000)))]
        let answer = try? await account.clientAPI("GET", "../v1/media/preview_url", query: query, timeout: 20)
        guard let (status, json) = answer, status == 200 else {
            Self.log.notice("The server made no preview of a link to \(address.host ?? "", privacy: .public): \(answer.map { "status \($0.0)" } ?? "no answer", privacy: .public)")
            return nil
        }
        let preview = LinkPreview(link: link, openGraph: json)
        Self.log.notice("The server's preview of a link to \(address.host ?? "", privacy: .public): title \(preview.title != nil, privacy: .public), picture \(preview.picture != nil, privacy: .public), video \(preview.video != nil, privacy: .public)")
        return preview
    }

    /// What servers answer for links, in the system log (`log show --predicate 'subsystem ==
    /// "app.huddle.Huddle" && category == "link-previews"'`): the site, whether a title, picture
    /// and video came. Never the link itself.
    nonisolated static let log = Logger(subsystem: Bundle.main.bundleIdentifier ?? "app.huddle.Huddle", category: "link-previews")

    /// Whether a link in a message may be previewed: a web page's, not Matrix's own (a person,
    /// a room) or one that reads as one address and goes to another (`LinkPolicy`).
    nonisolated static func isPreviewable(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !host.isEmpty else { return false }
        return host != "matrix.to"
    }
}

/// A YouTube video a link is to, however it's written (a page's, "youtu.be", Shorts, a live
/// stream's, a player's), and what Huddle needs of it whatever the server makes of the link: its
/// player, its picture, and its plain address to ask about. A server can get only YouTube's page
/// about itself ("- YouTube", "Enjoy the videos and music you love…"), with no video in it.
struct YouTubeVideo: Equatable, Sendable {
    let id: String
    /// Where to start, in seconds, as the link has it ("?t=90", "&t=1m30s").
    var start: Int?
    /// A Short: upright.
    var isShort = false

    init?(_ link: URL) {
        guard let components = URLComponents(url: link, resolvingAgainstBaseURL: false),
              let host = components.host?.lowercased() else { return nil }
        let parts = components.path.split(separator: "/").map(String.init)
        var found: String?
        if host == "youtu.be" {
            found = parts.first
        } else if Self.hosts.contains(host) {
            if parts.first == "watch" {
                found = components.queryItems?.first(where: { $0.name == "v" })?.value
            } else if parts.count >= 2, ["shorts", "live", "embed", "v"].contains(parts[0]) {
                found = parts[1]
                isShort = parts[0] == "shorts"
            }
        }
        guard let found, found.count == 11,
              found.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }),
              found.unicodeScalars.allSatisfy(\.isASCII) else { return nil }
        id = found
        let time = components.queryItems?.first(where: { $0.name == "t" || $0.name == "start" })?.value
        start = time.flatMap(Self.seconds)
    }

    private static let hosts: Set<String> = ["youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com",
                                             "youtube-nocookie.com", "www.youtube-nocookie.com"]

    /// "90", "90s", "1m30s", "1h2m3s".
    static func seconds(_ text: String) -> Int? {
        if let plain = Int(text) { return plain >= 0 ? plain : nil }
        var total = 0, number = 0, any = false
        for character in text.lowercased() {
            if let digit = character.wholeNumberValue {
                number = number * 10 + digit
                any = true
            } else {
                switch character {
                case "h": total += number * 3600
                case "m": total += number * 60
                case "s": total += number
                default: return nil
                }
                number = 0
            }
        }
        return any ? total + number : nil
    }

    /// Its page's plain address, without what a share adds ("?si=…", which tells YouTube who
    /// shared it): what the server is asked about.
    var watchURL: URL {
        var components = URLComponents(string: "https://www.youtube.com/watch")!
        components.queryItems = [URLQueryItem(name: "v", value: id)] + (start.map { [URLQueryItem(name: "t", value: "\($0)s")] } ?? [])
        return components.url!
    }

    /// Its picture, at YouTube's address for it: asked of the server as a picture.
    var pictureURL: URL { URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")! }

    /// Its player, at its start.
    var player: LinkPreview.Video {
        var components = URLComponents(string: "https://www.youtube.com/embed/\(id)")!
        if let start, start > 0 { components.queryItems = [URLQueryItem(name: "start", value: "\(start)")] }
        return LinkPreview.Video(url: components.url!, kind: .player,
                                 width: isShort ? 9 : 16, height: isShort ? 16 : 9)
    }

    /// The server's preview made right for a YouTube video: its player whatever the server
    /// found; "YouTube" for its site; a title only if it's the video's (not "- YouTube"), and no
    /// line about it, which a video's card doesn't show.
    func finishing(_ preview: LinkPreview?, link: URL) -> LinkPreview {
        var finished = preview ?? LinkPreview(link: link)
        finished.siteName = "YouTube"
        if var title = finished.title {
            for suffix in [" - YouTube", "- YouTube"] where title.hasSuffix(suffix) {
                title = String(title.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            }
            finished.title = title.isEmpty || title == "YouTube" ? nil : title
        }
        finished.summary = nil
        if finished.video?.kind != .player || finished.video.flatMap({ YouTubeVideo($0.url) }) == nil {
            finished.video = player
        }
        return finished
    }
}

/// Pictures this Mac loads from the web itself (`LinkPreview.pictureAddress`): nothing kept of
/// the request (no cookies), nothing over a few megabytes, each kept for the next card that shows it.
enum WebPictures {
    private static let session = URLSession(configuration: .ephemeral)
    private static let cache: NSCache<NSString, NSImage> = {
        let cache = NSCache<NSString, NSImage>()
        cache.totalCostLimit = 32 * 1024 * 1024
        return cache
    }()
    private struct Box: @unchecked Sendable { let image: NSImage? }
    private static let inFlight = InFlightTasks<String, Box>()
    static let largest = 4 * 1024 * 1024

    static func picture(at address: URL, side: Int) async -> NSImage? {
        let key = "\(address.absoluteString)#\(side)"
        if let kept = cache.object(forKey: key as NSString) { return kept }
        guard address.scheme?.lowercased() == "https" else { return nil }
        return await inFlight.run(key: key) {
            if let kept = cache.object(forKey: key as NSString) { return Box(image: kept) }
            guard let (data, response) = try? await session.data(from: address),
                  (response as? HTTPURLResponse)?.statusCode == 200, data.count <= largest,
                  MediaLoader.excessPixels(in: data) == nil,
                  let scaled = ImagePreparer.scaled(data, to: side * 2) else { return Box(image: nil) }
            let image = NSImage(cgImage: scaled, size: CGSize(width: scaled.width, height: scaled.height))
            cache.setObject(image, forKey: key as NSString, cost: scaled.width * scaled.height * 4)
            return Box(image: image)
        }.image
    }
}

/// Coalesces concurrent async work for the same key so identical media or preview downloads and
/// decodes run once and share their answer with every waiting view.
actor InFlightTasks<Key: Hashable & Sendable, Value: Sendable> {
    private var tasks: [Key: Task<Value, Never>] = [:]
    private var throwingTasks: [Key: Task<Value, Error>] = [:]

    func run(key: Key, operation: @escaping @Sendable () async -> Value) async -> Value {
        if let existing = tasks[key] { return await existing.value }
        let task = Task.detached { await operation() }
        tasks[key] = task
        let value = await task.value
        tasks[key] = nil
        return value
    }

    func runThrowing(key: Key, operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
        if let existing = throwingTasks[key] { return try await existing.value }
        let task = Task.detached { try await operation() }
        throwingTasks[key] = task
        defer { throwingTasks[key] = nil }
        return try await task.value
    }
}
