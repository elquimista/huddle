import AVKit
import Perception
import SwiftUI
import WebKit

extension EnvironmentValues {
    /// Whether this conversation previews its messages' links (`LinkPreviewSettings`).
    @Entry var showsLinkPreviews = false
}

/// Under a message, what its link leads to, as the server previews it: a bar down the side, the
/// site, the title (a link) and a line or two about it, beside a small picture or over a wide one,
/// as Slack and Element have them. A video's picture plays it, in place: its site's own player
/// (YouTube's, Vimeo's) or the system's, for a file. Its title, and the button beside its site,
/// open it in the browser instead.
struct LinkPreviewCard: View {
    let preview: LinkPreview
    /// Which message it's under: one video plays at a time (`PlayingLinkVideo`).
    let rowID: String
    let media: MediaLoader
    /// The most the card may take across.
    let maxWidth: CGFloat
    /// Hides it on this Mac (HiddenMedia.swift), for a message that's been sent.
    var hide: (() -> Void)?
    /// The conversation owning this card, so leaving the room stops any video playing in it.
    var owner: AnyObject?
    @State private var picture: NSImage?
    /// This card's own, in the playing video's key: a copy of the message drawn elsewhere (a row
    /// view the conversation's table keeps for reuse, still drawing the message it showed)
    /// doesn't play too, unseen.
    @State private var drawing = UUID()
    @Environment(\.isShown) private var isShown
    private var playing: PlayingLinkVideo { .shared }
    private var videoKey: String { "\(rowID) \(preview.link.absoluteString) \(drawing)" }
    private var isPlaying: Bool { playing.key == videoKey }

    private var width: CGFloat { min(maxWidth, Self.widest) }
    /// The card's text and media, past its bar.
    private var innerWidth: CGFloat { max(120, width - Self.barWidth - Self.barGap) }
    static let widest: CGFloat = 420
    private static let barWidth: CGFloat = 3
    private static let barGap: CGFloat = 10

    var body: some View { WithPerceptionTracking {
        HStack(alignment: .top, spacing: Self.barGap) {
            RoundedRectangle(cornerRadius: Self.barWidth / 2)
                .fill(.quaternary)
                .frame(width: Self.barWidth)
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    header
                    if let title = preview.title {
                        Button { open() } label: {
                            Text(title)
                                .fontWeight(.semibold)
                                .foregroundStyle(Color.accentColor)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }
                        .buttonStyle(.plain)
                        .linkPointer()
                        .help(preview.link.absoluteString)
                    }
                    if let summary = preview.summary, preview.video == nil {
                        Text(summary)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }
                    if let video = preview.video {
                        LinkVideoArea(video: video, isPlaying: isPlaying,
                                      play: { playing.play(videoKey, owner: owner) },
                                      picture: picture, title: preview.title, width: innerWidth, open: open)
                            .padding(.top, 4)
                    } else if isWidePicture, let picture {
                        Image(nsImage: picture)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: innerWidth, height: innerWidth / pictureAspect)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .padding(.top, 4)
                            .onTapGesture { open() }
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if preview.video == nil, !isWidePicture, let picture {
                    Image(nsImage: picture)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: Self.thumbnail, height: Self.thumbnail)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .onTapGesture { open() }
                        .accessibilityHidden(true)
                }
            }
        }
        .padding(.vertical, 2)
        .frame(width: width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .task(id: preview.picture?.url ?? preview.pictureAddress?.absoluteString) {
            let side = Int(isWidePicture || preview.video != nil ? innerWidth : Self.thumbnail)
            if let url = preview.picture?.url {
                picture = await media.thumbnail(url: url, size: side)
                if picture == nil { LinkPreviews.log.notice("A link preview's picture from the server didn't load") }
            }
            // The server's picture didn't come (or there was none): from its site, where Huddle
            // may load it itself (a YouTube video's).
            if picture == nil, let address = preview.pictureAddress {
                picture = await WebPictures.picture(at: address, side: side)
                if picture == nil { LinkPreviews.log.notice("A link preview's picture from \(address.host ?? "", privacy: .public) didn't load") }
            }
        }
        .onChanged(of: isShown) { _, shown in
            if !shown, isPlaying { playing.stop() }
        }
        .onDisappear {
            if isPlaying { playing.stop() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Link preview: " + (preview.title ?? preview.siteName ?? preview.link.absoluteString))
    } }

    /// The site's name; for a video, a button to open it in the browser instead, and one to
    /// stop it while it plays: here, not over the player, whose own controls are in its corners.
    /// Last, the card's ×, which hides it here, as Element's does (Show Link Preview, in the
    /// message's menu, brings it back).
    private var header: some View {
        HStack(spacing: 6) {
            if let site = preview.siteName {
                Text(site)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            if preview.video != nil {
                if isPlaying {
                    Button { playing.key = nil } label: {
                        Label("Stop", systemImage: "stop.circle")
                            .labelStyle(.iconOnly)
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Stop")
                    .accessibilityLabel("Stop the video")
                }
                Button { open() } label: {
                    Label("Open in Browser", systemImage: "arrow.up.forward.app")
                        .labelStyle(.iconOnly)
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Open in Browser")
            }
            if let hide {
                Button(action: hide) {
                    Label("Hide Preview", systemImage: "xmark")
                        .labelStyle(.iconOnly)
                        .font(.caption.weight(.semibold))
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.tertiary)
                .help("Hide Preview")
                .accessibilityLabel("Hide the link preview")
            }
        }
    }

    private static let thumbnail: CGFloat = 56

    /// A picture wide enough to show across the card rather than beside it, as a page's
    /// "large image" card has it.
    private var isWidePicture: Bool {
        guard let picture = preview.picture, let width = picture.width, let height = picture.height, height > 0 else {
            return false
        }
        return width >= 400 && width / height >= 1.3
    }

    private var pictureAspect: CGFloat {
        guard let picture = preview.picture, let width = picture.width, let height = picture.height, height > 0 else {
            return 16.0 / 9.0
        }
        return min(max(width / height, 1.3), 2.4)
    }

    /// In the browser: a web page's link, as only those are previewed (`LinkPreviews.isPreviewable`).
    private func open() {
        guard LinkPolicy.isOpenable(preview.link) else { return }
        NSWorkspace.shared.open(preview.link)
    }
}

/// Which link's video is playing: one at a time, as starting another stops the last.
@MainActor @Perceptible
final class PlayingLinkVideo {
    static let shared = PlayingLinkVideo()
    var key: String? {
        didSet {
            if key == nil { owner = nil }
        }
    }
    @PerceptionIgnored private var owner: ObjectIdentifier?

    func play(_ key: String, owner: AnyObject? = nil) {
        AudioPlayback.shared.stop()
        VideoPlayback.shared.pause()
        self.owner = owner.map(ObjectIdentifier.init)
        self.key = key
    }

    func stop(owner: AnyObject? = nil) {
        if let owner, self.owner != ObjectIdentifier(owner) { return }
        key = nil
    }
}

/// A video's picture with a play button, turning into its player in place when clicked: the
/// same size either way, so nothing around it moves.
private struct LinkVideoArea: View {
    let video: LinkPreview.Video
    let isPlaying: Bool
    let play: () -> Void
    let picture: NSImage?
    let title: String?
    let width: CGFloat
    let open: () -> Void

    /// As wide as the card allows, but no taller than `tallest`: an upright video (a Short) narrower.
    private var size: CGSize {
        let across = min(width, (Self.tallest * video.aspect).rounded())
        return CGSize(width: across, height: (across / video.aspect).rounded())
    }
    private static let tallest: CGFloat = 360

    var body: some View {
        ZStack {
            if isPlaying {
                switch video.kind {
                case .player: LinkVideoPlayer(request: video.playerRequest)
                case .file: LinkVideoFilePlayer(url: video.url)
                }
            } else {
                Button(action: play) {
                    ZStack {
                        Rectangle().fill(Color.black.opacity(0.85))
                        if let picture {
                            Image(nsImage: picture)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: size.width, height: size.height)
                                .clipped()
                        }
                        Image(systemName: "play.fill")
                            .font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 52, height: 52)
                            .background(Circle().fill(.black.opacity(0.55)))
                            .overlay(Circle().strokeBorder(.white.opacity(0.25)))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Play")
                .accessibilityLabel("Play " + (title ?? "the video"))
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contextMenu {
            Button("Open in Browser", action: open)
        }
    }
}

/// A site's own player (YouTube's, Vimeo's), a web page, in the conversation: playing at once,
/// as the click on its picture asked; keeping nothing between videos. A link in it opens in the
/// browser, and scrolling over it scrolls the conversation. In a view of its own that SwiftUI
/// sizes (`PlayerContainer`): going full screen, WebKit takes the web view out into a window of
/// its own, and SwiftUI, sizing the web view itself, would size it back to the card there.
private struct LinkVideoPlayer: NSViewRepresentable {
    let request: URLRequest

    func makeCoordinator() -> Coordinator { Coordinator(start: request) }

    func makeNSView(context: Context) -> PlayerContainer {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        configuration.allowsAirPlayForMediaPlayback = true
        // The player's own full-screen button: off unless asked for, when the click reaches the
        // video under it instead, playing or pausing it.
        if #available(macOS 12.3, *) {
            configuration.preferences.isElementFullscreenEnabled = true
        }
        let view = PlayerWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.uiDelegate = context.coordinator
        view.setValue(false, forKey: "drawsBackground")
        view.pageZoom = Self.cardZoom
        // Full screen, its controls the size they're made for again.
        if #available(macOS 13.0, *) {
            context.coordinator.fullScreen = view.observe(\.fullscreenState) { view, _ in
                MainActor.assumeIsolated {
                    view.pageZoom = view.fullscreenState == .notInFullscreen ? Self.cardZoom : 1
                }
            }
        }
        let container = PlayerContainer()
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        container.webView = view
        view.load(request)
        return container
    }

    /// The page drawn smaller in the card, so its controls are in proportion to a player this
    /// size: sites size theirs for a larger one.
    private static let cardZoom: CGFloat = 0.7

    func updateNSView(_ container: PlayerContainer, context: Context) {}

    static func dismantleNSView(_ container: PlayerContainer, coordinator: Coordinator) {
        coordinator.fullScreen = nil
        guard let view = container.webView else { return }
        view.pauseAllMediaPlayback(completionHandler: nil)
        view.stopLoading()
        view.loadHTMLString("", baseURL: nil)
    }

    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let start: URLRequest
        var fullScreen: NSKeyValueObservation?
        init(start: URLRequest) { self.start = start }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                     decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            // The player itself, and what it loads, stay; a click on a link in it (its title,
            // "Watch on YouTube") goes to the browser.
            if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false,
               let url = action.request.url {
                Self.openOutside(url)
                decisionHandler(.cancel)
                return
            }
            decisionHandler(.allow)
        }

        /// A link meant for a new window.
        func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                     for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
            if let url = action.request.url { Self.openOutside(url) }
            return nil
        }

        private static func openOutside(_ url: URL) {
            guard LinkPolicy.isOpenable(url) else { return }
            NSWorkspace.shared.open(url)
        }
    }
}

/// What SwiftUI sizes for a site's player, the web view in it following: WebKit takes the web
/// view out of it for full screen, and puts it back.
final class PlayerContainer: NSView {
    weak var webView: PlayerWebView?
}

/// The player's web view: scrolling over it scrolls the conversation, as a player has nothing of
/// its own to scroll.
final class PlayerWebView: WKWebView {
    override func scrollWheel(with event: NSEvent) {
        nextResponder?.scrollWheel(with: event)
    }
}

/// A video file a link goes straight to, in the system's player, playing at once.
private struct LinkVideoFilePlayer: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .inline
        view.showsFullScreenToggleButton = true
        let player = AVPlayer(url: url)
        view.player = player
        player.play()
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {}

    static func dismantleNSView(_ view: AVPlayerView, coordinator: ()) {
        view.player?.pause()
        view.player = nil
    }
}
