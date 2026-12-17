import AppKit
import Perception
import SwiftUI

/// The pictures of custom emoji in messages, loaded once each, by their address on the server.
/// Read where a message is drawn, so a picture that arrives draws its emoji.
///
/// One that moves (a GIF) moves wherever it's shown: a clock moves each one being shown on to
/// its next frame when it's due, every copy of it to the same frame. Nothing the conversation
/// lays out changes as it does, as laying it out again costs far more than drawing: text leaves
/// a space for it, and a copy of the text over it draws its frames there (`CustomEmojiText`);
/// an emoji on its own is a layer given each frame (`EmojiLayerView`). The clock stops while
/// none that move are shown, or Huddle's windows can't be seen.
/// One custom emoji or sticker's loaded image, observed on its own so loading one picture in a
/// picker doesn't redraw every other cell and custom-emoji message.
@MainActor @Perceptible
final class EmojiSlot {
    var image: CGImage?
    var animation: EmojiAnimation?
}

@MainActor @Perceptible
final class CustomEmojiImages {
    static let shared = CustomEmojiImages()

    /// Decoded frames kept in memory at once; inactive entries beyond this are evicted least-recently-used.
    nonisolated static let memoryLimit = 64 * 1024 * 1024

    @PerceptionIgnored private var slots: [String: EmojiSlot] = [:]
    @PerceptionIgnored private var costs: [String: Int] = [:]
    @PerceptionIgnored private var lruOrder: [String] = []
    @PerceptionIgnored private(set) var totalBytes = 0
    @PerceptionIgnored private var inFlight: [String: Task<EmojiPicture?, Never>] = [:]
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
    private static let maxConcurrentLoads = 8

    init(observesOcclusion: Bool = true) {
        guard observesOcclusion else { return }
        // Moving on again once a window can be seen again.
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeOcclusionStateNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { CustomEmojiImages.shared.startClock() }
        }
    }

    private func slot(for source: String) -> EmojiSlot {
        if let existing = slots[source] {
            touch(source)
            return existing
        }
        let created = EmojiSlot()
        slots[source] = created
        return created
    }

    private func touch(_ source: String) {
        guard costs[source] != nil, lruOrder.last != source else { return }
        lruOrder.removeAll { $0 == source }
        lruOrder.append(source)
    }

    /// The picture (or first frame) at `source`, observed for `source` alone.
    func picture(for source: String) -> CGImage? {
        slot(for: source).image
    }

    func load(_ sources: [String], with media: MediaLoader) async {
        var unique: [String] = []
        for source in sources where slots[source]?.image == nil && !failed.contains(source) && !unique.contains(source) {
            unique.append(source)
        }
        guard !unique.isEmpty else { return }
        if unique.count == 1 {
            await loadOne(unique[0], with: media)
            return
        }
        await withTaskGroup(of: Void.self) { group in
            var started = 0
            for source in unique {
                if started >= Self.maxConcurrentLoads {
                    await group.next()
                }
                started += 1
                group.addTask { @MainActor in
                    await self.loadOne(source, with: media)
                }
            }
        }
    }

    private func loadOne(_ source: String, with media: MediaLoader) async {
        if slots[source]?.image != nil || failed.contains(source) { return }
        if let existing = inFlight[source] {
            _ = await existing.value
            return
        }
        let pixels = Self.pixels
        let task = Task.detached {
            await media.emojiPicture(url: source, pixels: pixels)
        }
        inFlight[source] = task
        let picture = await task.value
        inFlight[source] = nil
        if let picture, let first = picture.frames.first {
            store(picture, first: first, for: source)
        } else if !Task.isCancelled {
            failed.insert(source)
        }
    }

    /// Stores a decoded emoji picture and trims inactive entries beyond `memoryLimit`.
    func store(_ picture: EmojiPicture, first: CGImage? = nil, for source: String) {
        guard let first = first ?? picture.frames.first else { return }
        let target = slot(for: source)
        if let previous = costs.removeValue(forKey: source) {
            totalBytes -= previous
            lruOrder.removeAll { $0 == source }
        }
        let cost = picture.frames.reduce(0) { $0 + max($1.width * $1.height * 4, 64) }
        costs[source] = cost
        totalBytes += cost
        lruOrder.append(source)
        target.animation = picture.isMoving ? EmojiAnimation(picture) : nil
        target.image = first
        if picture.isMoving { startClock() }
        trimCacheIfNeeded(keeping: source)
    }

    private func isActive(_ source: String) -> Bool {
        if inText[source] != nil { return true }
        if let views = layers[source], !views.allObjects.isEmpty { return true }
        return false
    }

    func trimCacheIfNeeded(keeping protected: String? = nil, limit: Int = memoryLimit) {
        guard totalBytes > limit else { return }
        var index = 0
        while totalBytes > limit, index < lruOrder.count {
            let candidate = lruOrder[index]
            if candidate == protected || isActive(candidate) {
                index += 1
                continue
            }
            lruOrder.remove(at: index)
            if let removedCost = costs.removeValue(forKey: candidate) {
                totalBytes -= removedCost
            }
            if let slot = slots[candidate] {
                slot.animation = nil
                slot.image = nil
            }
            slots.removeValue(forKey: candidate)
        }
    }

    /// Whether the picture at `source` moves, once it's loaded.
    func moves(_ source: String) -> Bool {
        slots[source]?.animation != nil
    }

    /// The emoji's picture, `height` points tall, if it's loaded: for one that moves, its first
    /// frame, or with `clearIfMoving`, nothing the same size, for its frames to be drawn over
    /// (CustomEmojiText).
    func image(for emoji: CustomEmoji, height: CGFloat, clearIfMoving: Bool = false) -> Image? {
        let entry = slot(for: emoji.source)
        guard var picture = entry.image, picture.height > 0 else { return nil }
        if clearIfMoving, entry.animation != nil, let clear = Self.clear(width: picture.width, height: picture.height) {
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

    /// The frames those among `sources` that move are at, for text to draw: read where it's
    /// drawn, so it draws again as they move on.
    func frames(for sources: [String]) -> [String: CGImage] {
        var frames: [String: CGImage] = [:]
        for source in sources {
            let entry = slot(for: source)
            guard entry.image != nil, let animation = entry.animation else { continue }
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
        trimCacheIfNeeded()
    }

    /// A layer showing the picture at `source` on its own: the frame it's at now, if it moves
    /// and `plays`, after which it's given each as it comes. Its first, otherwise.
    func attach(_ view: EmojiLayerView, to source: String, plays: Bool) -> CGImage? {
        let entry = slot(for: source)
        guard let animation = entry.animation, plays else { return entry.image }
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
        for (source, entry) in slots {
            guard let animation = entry.animation else { continue }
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

    /// - Parameter movingDrawnOver: whether those that move are drawn over it (CustomEmojiText),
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
                // Where it is, for its frames to be drawn there if it moves, and its name to show
                // on hover (CustomEmojiText).
                if #available(macOS 15, *) {
                    picture = picture.customAttribute(EmojiRun(source: emoji.source, name: emoji.name))
                }
                piece = picture
            } else {
                piece = Text(AttributedString(text[range]))
            }
            result = result.map { $0 + piece } ?? piece
        }
        return result ?? Text(text)
    }

    /// The pictures of the custom emoji in `text`, each once.
    nonisolated static func emojiSources(in text: AttributedString) -> [String] {
        var sources: [String] = []
        for (emoji, _) in text.runs[CustomEmojiAttribute.self] {
            if let source = emoji?.source, !sources.contains(source) { sources.append(source) }
        }
        return sources
    }

    /// Whether `text` is nothing but a few emoji, custom ones among them: drawn large, as a
    /// message of a few emoji is.
    nonisolated static func isOnlyEmoji(_ text: AttributedString) -> Bool {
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
        loadsCustomEmoji(sources: MessageText.emojiSources(in: text))
    }

    func loadsCustomEmoji(sources: [String]) -> some View {
        modifier(CustomEmojiLoader(sources: sources))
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

/// Where a custom emoji is in a Text, and its name, for its frames to be drawn there and its
/// name to show on hover.
@available(macOS 15, *)
struct EmojiRun: TextAttribute {
    let source: String
    let name: String
}

/// Text with custom emoji in it: those that move moving, and each one's name (":blobcat:")
/// showing on hover, as it does in Slack, Discord and Element, its picture not saying what it's
/// called, nor what to type for it.
///
/// A copy of the text over it draws the frames of those that move, in the spaces the text leaves
/// for them (MessageText's `movingDrawnOver`), and finds where each emoji is, for the names. The
/// text below is the one read, selected and clicked (selectable text draws as it is, not through
/// a renderer); the copy draws nothing else, nor takes the pointer. As a frame changes, only the
/// copy draws again: it's laid out the same, and being over the text, nothing else is laid out
/// again with it, where the text itself changing would lay out the whole conversation again.
///
/// Not before macOS 15, which has no way to draw text's pieces or say where they are: there they
/// stand still, without names. Nor do they move where the Mac keeps animated images still
/// (Accessibility ▸ Display).
struct CustomEmojiText: View {
    let sources: [String]
    /// The text, given whether those that move are drawn over it.
    let text: (_ movingDrawnOver: Bool) -> Text
    @Environment(\.isShown) private var isShown
    @Environment(\.playsAnimatedImages) private var playsAnimatedImages

    var body: some View { WithPerceptionTracking {
        if #available(macOS 15, *), !sources.isEmpty {
            let plays = isShown && playsAnimatedImages
            let shown = text(plays)
            shown.overlay {
                EmojiOverText(text: shown, sources: sources, plays: plays)
            }
        } else {
            text(false)
        }
    } }
}

/// The copy over the text: its moving emoji at the frames they're at, and nothing else; and
/// over that, where each emoji is, for its name on hover.
@available(macOS 15, *)
private struct EmojiOverText: View {
    let text: Text
    let sources: [String]
    let plays: Bool
    @State private var places = EmojiPlaces()

    var body: some View { WithPerceptionTracking {
        let frames = plays ? CustomEmojiImages.shared.frames(for: sources) : [:]
        let moving = plays ? sources.filter(CustomEmojiImages.shared.moves) : []
        text
            .textRenderer(EmojiFrameRenderer(frames: frames, places: places))
            .textSelection(.disabled)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .overlay { EmojiNames(places: places) }
            .task(id: moving) {
                guard !moving.isEmpty else { return }
                CustomEmojiImages.shared.play(moving)
                // Shown until the task is cancelled: gone from the screen, hidden in a kept room, or showing others.
                while !Task.isCancelled { try? await Task.sleep(for: .seconds(3600)) }
                CustomEmojiImages.shared.pause(moving)
            }
    } }
}

@available(macOS 15, *)
private struct EmojiFrameRenderer: TextRenderer {
    let frames: [String: CGImage]
    let places: EmojiPlaces

    /// Only the emoji that move, at the frame they're at: the text below draws the rest. And
    /// where each emoji is, for its name.
    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        var found: [EmojiPlace] = []
        for line in layout {
            for run in line {
                guard let emoji = run[EmojiRun.self] else { continue }
                let rect = run.typographicBounds.rect
                found.append(EmojiPlace(rect: rect, name: emoji.name))
                if let frame = frames[emoji.source] {
                    context.draw(Image(decorative: frame, scale: 1), in: rect)
                }
            }
        }
        places.record(found)
    }
}

/// A custom emoji's place in a text, and its name.
struct EmojiPlace: Equatable {
    let rect: CGRect
    let name: String
}

/// Where a text's custom emoji are, as its copy lays them out (in its own points, from its top
/// left), for the view that shows their names. Written as the copy is drawn, which may not be on
/// the main thread.
final class EmojiPlaces: @unchecked Sendable {
    private let lock = NSLock()
    private var places: [EmojiPlace] = []
    @MainActor private weak var view: EmojiNamesView?

    var current: [EmojiPlace] { lock.withLock { places } }

    func record(_ found: [EmojiPlace]) {
        let changed = lock.withLock {
            guard found != places else { return false }
            places = found
            return true
        }
        guard changed else { return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.view?.show(self.current)
            }
        }
    }

    @MainActor func attach(_ view: EmojiNamesView) {
        self.view = view
        view.show(current)
    }
}

/// The names of a text's custom emoji, on hover.
private struct EmojiNames: NSViewRepresentable {
    let places: EmojiPlaces

    func makeNSView(context: Context) -> EmojiNamesView {
        EmojiNamesView()
    }

    func updateNSView(_ view: EmojiNamesView, context: Context) {
        places.attach(view)
    }
}

/// Shows each custom emoji's name while the pointer rests on it: AppKit's tooltips for parts of
/// a view, the text's own being one piece. Takes no clicks: they go to the text below, to select
/// it or follow its links.
final class EmojiNamesView: NSView, NSViewToolTipOwner {
    private var places: [EmojiPlace] = []

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ places: [EmojiPlace]) {
        guard places != self.places else { return }
        self.places = places
        removeAllToolTips()
        for place in places { addToolTip(place.rect, owner: self, userData: nil) }
        if DevHooks.showsEmojiNames { needsDisplay = true }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
              userData data: UnsafeMutableRawPointer?) -> String {
        places.first { $0.rect.contains(point) }?.name ?? ""
    }

    /// Where the names show, outlined, to check they're over their emoji (HUDDLE_DEV_EMOJI_NAMES).
    override func draw(_ dirtyRect: NSRect) {
        guard DevHooks.showsEmojiNames else { return }
        NSColor.systemRed.setStroke()
        for place in places { NSBezierPath(rect: place.rect.insetBy(dx: 0.5, dy: 0.5)).stroke() }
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
    @Environment(\.isShown) private var isShown
    @Environment(\.playsAnimatedImages) private var playsAnimatedImages

    var body: some View { WithPerceptionTracking {
        Group {
            if let picture = CustomEmojiImages.shared.picture(for: url) {
                if CustomEmojiImages.shared.moves(url) {
                    EmojiLayer(source: url, plays: isShown && playsAnimatedImages)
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
