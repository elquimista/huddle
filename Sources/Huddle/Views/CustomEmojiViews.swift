import AppKit
import Perception
import SwiftUI

/// The pictures of custom emoji in messages, loaded once each, by their address on the server.
/// Read where a message is drawn, so a picture that arrives draws its emoji.
///
/// One that moves (a GIF) moves wherever it's shown: a clock moves each one being shown on to
/// its next frame when it's due, every copy of it to the same frame. Nothing the conversation
/// lays out changes as it does, as laying it out again costs far more than drawing: text leaves
/// a space for it, and a copy of the text over it draws its frames there (`MovingEmojiText`);
/// an emoji on its own is a layer given each frame (`EmojiLayerView`). The clock stops while
/// none that move are shown, or Huddle's windows can't be seen.
@MainActor @Perceptible
final class CustomEmojiImages {
    static let shared = CustomEmojiImages()

    /// Each picture, or the first frame of one that moves.
    private(set) var images: [String: CGImage] = [:]
    @PerceptionIgnored private var animations: [String: EmojiAnimation] = [:]
    @PerceptionIgnored private var loading: Set<String> = []
    /// Not to be asked for again this run: no picture there, or none that decodes.
    @PerceptionIgnored private var failed: Set<String> = []
    /// The layers showing each picture on its own, given each frame as it comes.
    @PerceptionIgnored private var layers: [String: NSHashTable<EmojiLayerView>] = [:]
    /// How many texts are showing each picture, to move on.
    @PerceptionIgnored private var inText: [String: Int] = [:]
    @PerceptionIgnored private var clock: Task<Void, Never>?

    /// Pixels on a side asked for: as sharp as the largest it's drawn (a message of nothing but
    /// emoji, extra large), on a Retina screen.
    private static let pixels = 112

    private init() {
        // Moving on again once a window can be seen again.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CustomEmojiImages.shared.startClock() }
        }
    }

    func load(_ sources: [String], with media: MediaLoader) async {
        for source in sources where images[source] == nil && !failed.contains(source) && !loading.contains(source) {
            loading.insert(source)
            let picture = await media.emojiPicture(url: source, pixels: Self.pixels)
            loading.remove(source)
            if let picture, let first = picture.frames.first {
                if picture.isMoving { animations[source] = EmojiAnimation(picture) }
                images[source] = first
                if picture.isMoving { startClock() }
            } else {
                failed.insert(source)
            }
        }
    }

    /// Whether the picture at `source` moves, once it's loaded.
    func moves(_ source: String) -> Bool {
        animations[source] != nil
    }

    /// The emoji's picture, `height` points tall, if it's loaded: for one that moves, its first
    /// frame, or with `clearIfMoving`, nothing the same size, for its frames to be drawn over
    /// (MovingEmojiText).
    func image(for emoji: CustomEmoji, height: CGFloat, clearIfMoving: Bool = false) -> Image? {
        guard var picture = images[emoji.source], picture.height > 0 else { return nil }
        if clearIfMoving, animations[emoji.source] != nil, let clear = Self.clear(width: picture.width, height: picture.height) {
            picture = clear
        }
        return Image(picture, scale: CGFloat(picture.height) / height, label: Text(emoji.label))
    }

    private static var clearImages: [String: CGImage] = [:]

    /// A picture with nothing in it, of this many pixels.
    private static func clear(width: Int, height: Int) -> CGImage? {
        let key = "\(width)x\(height)"
        if let clear = clearImages[key] { return clear }
        let clear = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                              space: CGColorSpaceCreateDeviceRGB(),
                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        clearImages[key] = clear
        return clear
    }

    /// Whether any of `sources` moves, once loaded: read where it's drawn, so it knows once
    /// they are.
    func anyMoves(_ sources: [String]) -> Bool {
        sources.contains { images[$0] != nil && animations[$0] != nil }
    }

    /// The frames those among `sources` that move are at, for text to draw: read where it's
    /// drawn, so it draws again as they move on.
    func frames(for sources: [String]) -> [String: CGImage] {
        var frames: [String: CGImage] = [:]
        for source in sources {
            guard images[source] != nil, let animation = animations[source] else { continue }
            frames[source] = animation.picture.frames[animation.index]
        }
        return frames
    }

    // MARK: Moving

    /// Pictures a text has begun showing: those that move, move.
    func play(_ sources: [String]) {
        for source in sources { inText[source, default: 0] += 1 }
        startClock()
    }

    /// Pictures a text has stopped showing.
    func pause(_ sources: [String]) {
        for source in sources {
            guard let count = inText[source] else { continue }
            inText[source] = count > 1 ? count - 1 : nil
        }
    }

    /// A layer showing the picture at `source` on its own: the frame it's at now, if it moves
    /// and `plays`, after which it's given each as it comes. Its first, otherwise.
    func attach(_ view: EmojiLayerView, to source: String, plays: Bool) -> CGImage? {
        guard let animation = animations[source], plays else { return images[source] }
        let views = layers[source] ?? .weakObjects()
        views.add(view)
        layers[source] = views
        startClock()
        return animation.picture.frames[animation.index]
    }

    func detach(_ view: EmojiLayerView, from source: String) {
        layers[source]?.remove(view)
    }

    private func startClock() {
        guard clock == nil else { return }
        clock = Task { [weak self] in
            while let self, !Task.isCancelled, let wait = self.advance() {
                try? await Task.sleep(for: .seconds(wait))
            }
            self?.clock = nil
        }
    }

    /// Moves each picture being shown on to the frame it's at now: how long until the next is
    /// due, or nil if none is (none that move are shown, or no window can be seen).
    private func advance() -> Double? {
        guard DevHooks.assumesActive || NSApp.occlusionState.contains(.visible) else { return nil }
        let now = ProcessInfo.processInfo.systemUptime
        var next = Double.infinity
        for (source, animation) in animations {
            let views = layers[source]?.allObjects ?? []
            guard inText[source] != nil || !views.isEmpty else { continue }
            let (index, due) = animation.picture.frame(at: now)
            if animation.index != index {
                animation.index = index
                for view in views { view.show(animation.picture.frames[index]) }
            }
            next = min(next, due)
        }
        return next.isFinite ? max(next - now, 1.0 / 60) : nil
    }
}

/// A custom emoji that moves: its frames, and the one it's at. Read where text draws it, so
/// only that draws again as it moves on.
@MainActor @Perceptible
final class EmojiAnimation {
    @PerceptionIgnored let picture: EmojiPicture
    var index = 0

    init(_ picture: EmojiPicture) {
        self.picture = picture
    }
}

/// Message text as a Text: each custom emoji in it its picture, once loaded (its name until then,
/// or if it won't load), as tall as a line and centred on it as emoji are.
@MainActor
enum MessageText {
    /// A custom emoji's height in a line of ordinary text: as big as an emoji beside it. A line
    /// with a picture taller than its letters grows by as much (and by as much again as the
    /// picture is lowered), as a line with an emoji does: this one, a couple of points.
    nonisolated static let emojiHeight: CGFloat = 14

    /// - Parameter movingDrawnOver: whether those that move are drawn over it (MovingEmojiText),
    ///   leaving a space for them here.
    static func text(_ text: AttributedString, emojiHeight: CGFloat = emojiHeight, movingDrawnOver: Bool = false) -> Text {
        let runs = text.runs[CustomEmojiAttribute.self]
        guard runs.contains(where: { $0.0 != nil }) else { return Text(text) }
        var result: Text?
        for (emoji, range) in runs {
            let piece: Text
            if let emoji, let image = CustomEmojiImages.shared.image(for: emoji, height: emojiHeight, clearIfMoving: movingDrawnOver) {
                // Its middle on the text's, as an emoji's is, rather than standing on the baseline.
                var picture = Text(image).baselineOffset(-emojiHeight * 0.1)
                // Where one that moves is, for its frames to be drawn there (MovingEmojiText).
                if #available(macOS 15, *) { picture = picture.customAttribute(EmojiRun(source: emoji.source)) }
                piece = picture
            } else {
                piece = Text(AttributedString(text[range]))
            }
            result = result.map { $0 + piece } ?? piece
        }
        return result ?? Text(text)
    }

    /// The pictures of the custom emoji in `text`, each once.
    static func emojiSources(in text: AttributedString) -> [String] {
        var sources: [String] = []
        for (emoji, _) in text.runs[CustomEmojiAttribute.self] {
            if let source = emoji?.source, !sources.contains(source) { sources.append(source) }
        }
        return sources
    }

    /// Whether `text` is nothing but a few emoji, custom ones among them: drawn large, as a
    /// message of a few emoji is.
    static func isOnlyEmoji(_ text: AttributedString) -> Bool {
        var count = 0
        var custom = 0
        for (emoji, range) in text.runs[CustomEmojiAttribute.self] {
            if emoji != nil {
                custom += 1
                count += 1
            } else {
                for character in String(text[range].characters) where !character.isWhitespace {
                    guard character.isEmojiGlyph else { return false }
                    count += 1
                }
            }
            if count > Emoji.largeLimit { return false }
        }
        return custom > 0
    }
}

extension EnvironmentValues {
    /// What loads custom emoji's pictures in messages: the account's.
    @Entry var mediaLoader: MediaLoader? = nil
}

extension View {
    /// Loads the pictures of the custom emoji in `text`, for MessageText to draw, and moves
    /// those that move on while it's shown.
    func loadsCustomEmoji(in text: AttributedString) -> some View {
        modifier(CustomEmojiLoader(sources: MessageText.emojiSources(in: text)))
    }
}

private struct CustomEmojiLoader: ViewModifier {
    let sources: [String]
    @Environment(\.mediaLoader) private var media

    func body(content: Content) -> some View {
        if sources.isEmpty {
            content
        } else {
            content
                .task(id: sources) {
                    guard let media else { return }
                    await CustomEmojiImages.shared.load(sources, with: media)
                }
        }
    }
}

/// Where a custom emoji is in a Text, for its frames to be drawn there.
@available(macOS 15, *)
struct EmojiRun: TextAttribute {
    let source: String
}

/// Text with custom emoji in it, those that move moving: a copy of the text over it draws
/// their frames, in the spaces the text leaves for them (MessageText's `movingDrawnOver`). The
/// text below is the one read, selected and clicked (selectable text draws as it is, not through
/// a renderer); the copy draws nothing else. As a frame changes, only the copy draws again: it's
/// laid out the same, and being over the text, nothing else is laid out again with it, where the
/// text itself changing would lay out the whole conversation again.
///
/// Not where the Mac keeps animated images still (Accessibility ▸ Display), nor before macOS 15,
/// which has no way to draw text's pieces: there they stand still.
struct MovingEmojiText: View {
    let sources: [String]
    /// The text, given whether those that move are drawn over it.
    let text: (_ movingDrawnOver: Bool) -> Text
    @Environment(\.playsAnimatedImages) private var playsAnimatedImages

    var body: some View { WithPerceptionTracking {
        if #available(macOS 15, *), !sources.isEmpty, playsAnimatedImages {
            let shown = text(true)
            shown.overlay {
                WithPerceptionTracking {
                    if CustomEmojiImages.shared.anyMoves(sources) {
                        EmojiFrames(text: shown, sources: sources)
                    }
                }
            }
        } else {
            text(false)
        }
    } }
}

/// The copy over the text: its moving emoji at the frames they're at, and nothing else.
@available(macOS 15, *)
private struct EmojiFrames: View {
    let text: Text
    let sources: [String]

    var body: some View { WithPerceptionTracking {
        text
            .textRenderer(EmojiFrameRenderer(frames: CustomEmojiImages.shared.frames(for: sources)))
            .textSelection(.disabled)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: sources) {
                CustomEmojiImages.shared.play(sources)
                // Shown until the task is cancelled: gone from the screen, or showing others.
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
                CustomEmojiImages.shared.pause(sources)
            }
    } }
}

@available(macOS 15, *)
private struct EmojiFrameRenderer: TextRenderer {
    let frames: [String: CGImage]

    /// Only the emoji that move, at the frame they're at: the text below draws the rest.
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout {
            for run in line {
                guard let emoji = run[EmojiRun.self], let frame = frames[emoji.source] else { continue }
                context.draw(Image(decorative: frame, scale: 1), in: run.typographicBounds.rect)
            }
        }
    }
}

/// A custom emoji's picture, fitted in a square `size` points on a side, loaded if need be: a
/// faint square until it's in.
struct EmoticonImage: View {
    let url: String
    let size: CGFloat
    /// What loads it, if not the one the view is given.
    var media: MediaLoader?
    @Environment(\.mediaLoader) private var environmentMedia
    @Environment(\.playsAnimatedImages) private var playsAnimatedImages

    var body: some View { WithPerceptionTracking {
        Group {
            if let picture = CustomEmojiImages.shared.images[url] {
                if CustomEmojiImages.shared.moves(url) {
                    EmojiLayer(source: url, plays: playsAnimatedImages)
                } else {
                    Image(decorative: picture, scale: 1)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                }
            } else {
                RoundedRectangle(cornerRadius: size / 6, style: .continuous)
                    .fill(.quaternary)
                    .padding(size / 8)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard let media = media ?? environmentMedia else { return }
            await CustomEmojiImages.shared.load([url], with: media)
        }
    } }
}

/// A custom emoji that moves, on its own: a layer the clock gives each frame.
private struct EmojiLayer: NSViewRepresentable {
    let source: String
    let plays: Bool

    func makeNSView(context: Context) -> EmojiLayerView {
        EmojiLayerView()
    }

    func updateNSView(_ view: EmojiLayerView, context: Context) {
        view.show(source, plays: plays)
    }
}

/// Shows a custom emoji's frames as the clock (CustomEmojiImages) gives them, while it's in a
/// window: drawn by its layer, so a frame changing changes nothing SwiftUI lays out.
final class EmojiLayerView: NSView {
    private var source: String?
    private var plays = true
    private var attached: String?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resizeAspect
        layer?.minificationFilter = .trilinear
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    /// Clicks go to what it's in (a reaction, a cell of a picker).
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ source: String, plays: Bool) {
        guard source != self.source || plays != self.plays else { return }
        self.source = source
        self.plays = plays
        reattach()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reattach()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        layer?.contentsScale = window?.backingScaleFactor ?? 2
    }

    private func reattach() {
        if let attached { CustomEmojiImages.shared.detach(self, from: attached) }
        attached = nil
        guard let source else { return }
        let frame = CustomEmojiImages.shared.attach(self, to: source, plays: plays && window != nil)
        if plays, window != nil, CustomEmojiImages.shared.moves(source) { attached = source }
        show(frame)
    }

    /// Shows a frame, at once: not faded in, as a layer's change otherwise is.
    func show(_ frame: CGImage?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.contents = frame
        CATransaction.commit()
    }
}
