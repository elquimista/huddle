import AppKit
import SwiftUI
import Perception

/// What a click on a link may open. Links in messages are written by whoever sent them: one
/// can name any app's URL scheme (smb:, file:, ssh:, a settings pane, another app's), or read as
/// one address while going to another. So links open only to web pages and email; anything else
/// is refused, saying what it was. A link whose text is itself an address, and a different one
/// from where it goes, asks first.
enum LinkPolicy {
    /// Schemes a link may open in their usual app.
    private static let openable: Set<String> = ["http", "https", "mailto"]
    /// Stands in for a link that reads as one address and goes to another, until it is clicked.
    private static let checkScheme = "x-huddle-check"

    /// For `.environment(\.openURL, ...)` over everything that shows other people's text.
    @MainActor
    static let action = OpenURLAction { url in open(url) }

    /// What a click on a link does, as `action` has it.
    @MainActor
    static func open(_ url: URL) -> OpenURLAction.Result {
        if url.scheme == checkScheme { return confirmMisleading(url) }
        // A spoiler's pill, where nothing shows spoilers (the timeline does), or a mention's,
        // where nothing shows people's cards: nothing to open.
        if url.scheme == Spoiler.scheme || url.scheme == PersonLink.scheme || url.scheme == CollapsibleSection.scheme {
            return .handled
        }
        guard isOpenable(url) else {
            refuse(url)
            return .discarded
        }
        return .systemAction
    }

    static func isOpenable(_ url: URL) -> Bool {
        openable.contains(url.scheme?.lowercased() ?? "")
    }

    /// A web page from the server (its sign-in or account page): https only, and plain http
    /// only for a server on this Mac, as in testing.
    static func isSafeServerPage(_ url: URL) -> Bool {
        switch url.scheme?.lowercased() {
        case "https": return true
        case "http": return ["localhost", "127.0.0.1", "::1"].contains(url.host?.lowercased() ?? "")
        default: return false
        }
    }

    // MARK: Links that say one thing and do another

    /// The link to put on text that reads `shown` and goes to `target`: the target itself, or,
    /// when the text names a web address anywhere in it ("https://bank.com/login.", "Sign in at
    /// bank.com") and of somewhere else, a stand-in that asks before going there.
    static func link(to target: URL, shown: String) -> URL {
        guard let real = target.host.map(normalized),
              hosts(namedBy: shown).contains(where: { $0 != real }) else { return target }
        var components = URLComponents()
        components.scheme = checkScheme
        components.queryItems = [URLQueryItem(name: "to", value: target.absoluteString),
                                 URLQueryItem(name: "shown", value: shown)]
        return components.url ?? target
    }

    /// Where a link goes: for one that reads as one address and goes to another (`link`), the other.
    static func target(of url: URL) -> URL {
        guard url.scheme == checkScheme,
              let to = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "to" })?.value,
              let target = URL(string: to) else { return url }
        return target
    }

    /// The hosts of the web addresses the text names, wherever they are in it. Invisible
    /// characters (zero-width spaces and joiners, direction marks) are left out first, so none
    /// can split an address to hide it from the detector while it still reads as one.
    private static func hosts(namedBy text: String) -> [String] {
        let visible = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        guard !visible.isEmpty, let detector else { return [] }
        return detector.matches(in: visible, range: NSRange(visible.startIndex..., in: visible)).compactMap { match in
            guard let url = match.url, ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
                  let host = url.host else { return nil }
            return normalized(host)
        }
    }

    private static func normalized(_ host: String) -> String {
        let lowered = host.lowercased()
        return lowered.hasPrefix("www.") ? String(lowered.dropFirst(4)) : lowered
    }

    private static let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    @MainActor
    private static func confirmMisleading(_ check: URL) -> OpenURLAction.Result {
        let items = URLComponents(url: check, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let target = items.first(where: { $0.name == "to" })?.value.flatMap(URL.init(string:)) else {
            return .discarded
        }
        let shown = items.first(where: { $0.name == "shown" })?.value ?? ""
        guard isOpenable(target) else {
            refuse(target)
            return .discarded
        }
        let alert = NSAlert()
        alert.messageText = "Open This Link?"
        alert.informativeText = "It reads “\(shown)” but goes to a different place:\n\n\(target.absoluteString)"
        // The safe choice is the default one.
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open Link")
        return alert.runModal() == .alertSecondButtonReturn ? .systemAction(target) : .handled
    }

    @MainActor
    private static func refuse(_ url: URL) {
        let alert = NSAlert()
        alert.messageText = "Huddle Doesn’t Open This Kind of Link"
        alert.informativeText = "It would open another app:\n\n\(url.absoluteString)\n\n"
            + "Links in messages open only web pages and email."
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Copy Link")
        if alert.runModal() == .alertSecondButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        }
    }
}
