import AppKit
import SwiftUI
import Perception

/// Which image the full-size viewer is showing, if any. One viewer for the whole window.
@MainActor @Perceptible
final class ImageViewerState {
    static let shared = ImageViewerState()

    struct Picture {
        /// The event it was sent in, for one sent in a message.
        var id: String?
        let image: ImageAttachment
        /// What the timeline was already showing, so there is something on screen at once.
        var placeholder: NSImage?
        /// Hides it on this Mac (HiddenMedia.swift), for one sent in a message.
        var hide: (() -> Void)?
    }

    struct Item: Identifiable {
        let id = UUID()
        let picture: Picture
        let media: MediaLoader
        /// The pictures it was sent with, one after another, itself among them: the viewer goes
        /// through them. Asked for anew each time, as more may be on their way.
        let burst: () -> [Picture]
    }

    private(set) var item: Item?

    func open(_ image: ImageAttachment, media: MediaLoader, placeholder: NSImage?, id: String? = nil,
              hide: (() -> Void)? = nil, burst: @escaping () -> [Picture] = { [] }) {
        item = Item(picture: Picture(id: id, image: image, placeholder: placeholder, hide: hide), media: media, burst: burst)
    }

    func close() {
        item = nil
    }
}

/// Puts the viewer over the entire window: title bar, toolbar and all. A SwiftUI overlay stops
/// below the title bar, leaving a bright strip of toolbar above a darkened window. So the
/// viewer goes in a view of its own, added to the window's frame above its other contents,
/// where the window's rounded corners still clip it.
@MainActor
final class ImageViewerPresenter {
    static let shared = ImageViewerPresenter()
    private var host: NSView?
    /// The window the viewer covers, while it's open: Save Image As… asks over it, and the
    /// viewer's keys are its alone.
    private(set) weak var window: NSWindow?

    func show(_ item: ImageViewerState.Item?) {
        guard let item else { return dismiss() }
        let window = NSApp.mainWindow ?? NSApp.keyWindow ?? NSApp.windows.first { $0.canBecomeMain && $0.isVisible }
        guard let frame = window?.contentView?.superview else { return }
        host?.removeFromSuperview()
        self.window = window

        let view = NSHostingView(rootView: ImageViewer(item: item) { ImageViewerState.shared.close() })
        // A plain view over the window: it draws under the title bar instead of keeping clear
        // of it, and it leaves the window's toolbar and title to the main content.
        if #available(macOS 13.3, *) { view.safeAreaRegions = [] }
        if #available(macOS 14, *) { view.sceneBridgingOptions = [] }
        // The SwiftUI view sits inside a plain one. Added to the window's frame directly, a
        // hosting view is taken for window content, and the sidebar loses its place under the
        // toolbar.
        let container = ViewerContainer(frame: frame.bounds)
        container.autoresizingMask = [.width, .height]
        container.alphaValue = 0
        view.frame = container.bounds
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        frame.addSubview(container, positioned: .above, relativeTo: nil)
        host = container
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.16
            container.animator().alphaValue = 1
        }
    }

    private func dismiss() {
        guard let view = host else { return }
        host = nil
        window = nil
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            view.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in view.removeFromSuperview() }
        })
    }
}

/// What the viewer sits in. A right click the viewer has no menu for comes here, the next in line
/// after it, and goes no further: passed on, it reached the conversation underneath, and the
/// message under the pointer (or a video's player) showed its menu, over the viewer.
private final class ViewerContainer: NSView {
    override func rightMouseDown(with event: NSEvent) {}
    override func rightMouseUp(with event: NSEvent) {}
    override func otherMouseDown(with event: NSEvent) {}
    override func otherMouseUp(with event: NSEvent) {}
    override func menu(for event: NSEvent) -> NSMenu? { nil }
}

/// An image at full size over the whole window: zoom, rotate, drag around, copy, save. The arrow
/// keys go through those it was sent with. Clicking outside the picture, or pressing Escape, closes it.
struct ImageViewer: View {
    let item: ImageViewerState.Item
    let close: () -> Void

    /// The picture showing: the one opened, or another of its burst since.
    @State private var current: ImageViewerState.Picture
    @State private var full: NSImage?
    @State private var hasFailed = false
    /// Too large to decode at all (MediaLoader.largestShownPixels): it can only be saved.
    @State private var tooLarge: MediaLoader.Withheld?
    @State private var attempt = 0
    /// Whether it's taking long enough to say so: most are there at once.
    @State private var isSlow = false
    /// 1 is the size that fits the window.
    @State private var zoom: CGFloat = 1
    /// The last click on the picture, so a double-click's second click is let go.
    @State private var lastClick = Date.distantPast
    @State private var isPointing = false
    /// Quarter turns clockwise. Not kept within 0…3, so each turn animates the short way round.
    @State private var turns = 0
    @State private var offset: CGSize = .zero
    @State private var dragOrigin: CGSize?
    @State private var container: CGRect = .zero
    @State private var input = ViewerInput()
    @State private var notice: String?

    /// Longest edge, in pixels, an image is decoded at for viewing.
    private static let largestSide = 8192
    /// Space kept clear around the picture for the bars at the top and bottom.
    private static let margin = CGSize(width: 48, height: 76)

    init(item: ImageViewerState.Item, close: @escaping () -> Void) {
        self.item = item
        self.close = close
        _current = State(initialValue: item.picture)
    }

    private struct LoadKey: Equatable {
        /// Which message's: the same picture may have been sent twice in a row.
        let id: String?
        let url: String
        let attempt: Int
    }

    var body: some View { WithPerceptionTracking {
        // Everything that isn't the picture or a control is "outside": clicking it closes.
        Color.black.opacity(0.84)
            .contentShape(Rectangle())
            .onTapGesture(perform: close)
            .accessibilityElement()
            .accessibilityLabel("Close image")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, close)
            // Laid over the backdrop, not beside it: zoomed in, the picture is far larger than
            // the window, and must not stretch the viewer to match.
            .overlay { picture }
            .overlay { bars }
            .clipped()
            .compatOnGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) {
                container = $0
                input.container = $0
                offset = clamped(offset)
            }
            // Light controls on the dark backdrop, whatever the app's own appearance.
            .environment(\.colorScheme, .dark)
            .onAppear {
                input.onKey = handle(key:)
                input.onZoom = { factor, anchor in setZoom(zoom * factor, anchor: anchor) }
                input.onPan = { delta in offset = clamped(CGSize(width: offset.width + delta.width, height: offset.height + delta.height)) }
                input.start()
            }
            .onDisappear { input.stop() }
            .task(id: LoadKey(id: current.id, url: current.image.media.url, attempt: attempt)) {
                await load()
                await loadNeighbors()
            }
            .accessibilityAddTraits(.isModal)
    } }

    private var bars: some View {
            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 0)
                if let notice {
                    Text(notice)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.regularMaterial, in: Capsule())
                        .padding(.bottom, 10)
                        .transition(.opacity)
                }
                controls
            }
            .padding(16)
    }

    // MARK: Picture

    private var shown: NSImage? { full ?? current.placeholder }

    /// The image's own size, one point per pixel: from the image once loaded, from the message
    /// until then. (The loaded image is given its pixel dimensions as its size. Its list of
    /// representations is no guide: AppKit adds a double-sized one after drawing on a Retina screen.)
    private var naturalSize: CGSize {
        if let full, full.size.width > 0, full.size.height > 0 { return full.size }
        // Until then the timeline's idea of its shape, which corrects a wrongly reported size.
        if let size = ImageShapes.corrected(for: current.image) ?? current.image.pixelSize { return size }
        return current.placeholder?.size ?? CGSize(width: 400, height: 300)
    }

    private var isSideways: Bool { abs(turns) % 2 == 1 }

    /// How much the image is scaled to fit the window, never above its own size.
    private var fitScale: CGFloat {
        let natural = naturalSize
        let turned = isSideways ? CGSize(width: natural.height, height: natural.width) : natural
        let room = CGSize(width: max(container.width - Self.margin.width * 2, 80),
                          height: max(container.height - Self.margin.height * 2, 80))
        return min(1, room.width / max(turned.width, 1), room.height / max(turned.height, 1))
    }

    /// The size the picture takes on screen, after turning.
    private var displayedSize: CGSize {
        let scale = fitScale * zoom
        let natural = naturalSize
        return isSideways ? CGSize(width: natural.height * scale, height: natural.width * scale)
                          : CGSize(width: natural.width * scale, height: natural.height * scale)
    }

    private var picture: some View {
        let scale = fitScale * zoom
        let natural = naturalSize
        return ZStack {
            if let shown {
                Group {
                    if current.image.isAnimated, let full {
                        AnimatedImage(image: full, isPlaying: true)
                    } else {
                        Image(nsImage: shown)
                            .resizable()
                            .interpolation(.high)
                    }
                }
                .frame(width: natural.width * scale, height: natural.height * scale)
                .shadow(color: .black.opacity(0.5), radius: 24, y: 8)
                .rotationEffect(.degrees(Double(turns) * 90))
                .offset(offset)
                .contentShape(Rectangle())
                // The picture's own menu: what the bar at the foot does with it.
                .contextMenu {
                    Button("Copy Image", action: copy)
                    Button("Save Image As…") { AttachmentSaver.save(current.image, media: item.media) }
                    Divider()
                    Button("Rotate Left") { turn(-1) }
                        .disabled(tooLarge != nil)
                    Button("Rotate Right") { turn(1) }
                        .disabled(tooLarge != nil)
                    if current.hide != nil {
                        Divider()
                        Button("Hide \(hiddenNoun)", action: hide)
                    }
                }
                // A click zooms in on where it was, at once; zoomed in, it goes back to fit.
                // (So it isn't a click outside the picture, either.)
                .modifier(ImageViewerTapHover(container: container, clickZoom: clickZoom, onPointing: { pointing in
                    isPointing = pointing
                    showZoomCursor()
                }))
                .onChanged(of: zoom) { showZoomCursor() }
                // VoiceOver's press does what a click does, about the middle.
                .accessibilityAction { clickZoom(at: .zero) }
                .gesture(
                    DragGesture(minimumDistance: 2)
                        .onChanged { value in
                            let origin = dragOrigin ?? offset
                            dragOrigin = origin
                            offset = clamped(CGSize(width: origin.width + value.translation.width,
                                                    height: origin.height + value.translation.height))
                        }
                        .onEnded { _ in dragOrigin = nil }
                )
                .accessibilityLabel(current.image.caption ?? current.image.filename)
                .accessibilityAddTraits(.isImage)
            }
            if let tooLarge, case .pixels(let width, let height) = tooLarge {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 26))
                    Text("This picture is too large to show in Huddle.")
                        .font(.headline)
                    Text("It’s \(width.formatted()) × \(height.formatted()) pixels. Save it to open it in another app.")
                        .foregroundStyle(.white.opacity(0.75))
                    Button("Save Image As…") { AttachmentSaver.save(current.image, media: item.media) }
                        .controlSize(.large)
                        .padding(.top, 4)
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .frame(maxWidth: 360)
                .padding(24)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else if hasFailed {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 26))
                    Text("This image couldn’t be loaded.")
                    Button("Try Again") { attempt += 1 }
                        .controlSize(.large)
                }
                .foregroundStyle(.white)
                .padding(24)
                .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            } else if full == nil, isSlow {
                ProgressView()
                    .controlSize(shown == nil ? .regular : .small)
                    .padding(10)
                    .background(.black.opacity(0.5), in: Circle())
            }
        }
    }

    private func load() async {
        hasFailed = false
        let progress = Task {
            try? await Task.sleep(milliseconds: 250)
            if !Task.isCancelled { isSlow = true }
        }
        defer { progress.cancel() }
        do {
            let data = try await item.media.imageFile(source: current.image.media.source)
            guard !Task.isCancelled else { return }
            // Read from its header before anything is decoded: a small file can unpack to gigabytes.
            if let excess = MediaLoader.excessPixels(in: data, limit: MediaLoader.largestShownPixels) {
                tooLarge = excess
                return
            }
            let isAnimated = current.image.isAnimated
            let side = Self.largestSide
            let decoded = await Task.detached(priority: .userInitiated) { () -> NSImage? in
                // An animation keeps its frames. Anything else is decoded the right way up (a
                // phone photo is often stored on its side, with a note saying so), and no larger
                // than is useful, so a huge photo doesn't take hundreds of megabytes.
                if isAnimated, MediaLoader.decodes(data, within: MediaLoader.viewerMemory) { return NSImage(data: data) }
                guard let image = ImagePreparer.scaled(data, to: side) else { return nil }
                return NSImage(cgImage: image, size: CGSize(width: image.width, height: image.height))
            }.value
            // Another has been gone to since.
            guard !Task.isCancelled else { return }
            guard let decoded else { throw CocoaError(.fileReadCorruptFile) }
            full = decoded
            isSlow = false
        } catch {
            if !Task.isCancelled { hasFailed = true }
        }
    }

    // MARK: The others sent with it

    /// The pictures it was sent with, itself among them, and where it is in them.
    private var burst: (pictures: [ImageViewerState.Picture], index: Int)? {
        guard let id = current.id else { return nil }
        let pictures = item.burst()
        guard pictures.count > 1, let index = pictures.firstIndex(where: { $0.id == id }) else { return nil }
        return (pictures, index)
    }

    /// Goes to the picture before this one, or after it, if there is one.
    private func go(_ step: Int) {
        guard let burst, burst.pictures.indices.contains(burst.index + step) else { return }
        var next = burst.pictures[burst.index + step]
        next.placeholder = item.media.cachedDisplayImage(for: next.image)
        // Not in the conversation yet: the sender's blur of it, where its size is known to draw it at.
        if next.placeholder == nil, let size = next.image.pixelSize, let blur = next.image.blurhash.flatMap(BlurCache.image(for:)) {
            next.placeholder = NSImage(cgImage: blur, size: size)
        }
        current = next
        full = nil
        hasFailed = false
        tooLarge = nil
        isSlow = false
        zoom = 1
        turns = 0
        offset = .zero
        dragOrigin = nil
    }

    /// Fetches the picture after this one and the one before, so that they're there when gone to;
    /// none so large that the conversation wouldn't fetch it unasked.
    private func loadNeighbors() async {
        guard let burst else { return }
        for index in [burst.index + 1, burst.index - 1] where burst.pictures.indices.contains(index) && !Task.isCancelled {
            let image = burst.pictures[index].image
            guard await item.media.exceeds(image.media.source, claimed: image.byteCount,
                                           limit: MediaLoader.largestAutomaticPicture) == nil else { continue }
            _ = try? await item.media.imageFile(source: image.media.source)
        }
    }

    // MARK: Zoom, turn, move

    private var zoomRange: ClosedRange<CGFloat> {
        // Out to a quarter of the fitted size; in to at least 8 times it, and always far enough
        // to see a large photo at 5 times its own size.
        0.25...max(8, 5 / max(fitScale, 0.01))
    }

    /// - Parameter anchor: the point to zoom about, measured from the middle of the window.
    private func setZoom(_ value: CGFloat, anchor: CGPoint = .zero) {
        let target = min(max(value, zoomRange.lowerBound), zoomRange.upperBound)
        guard zoom > 0, target != zoom else { return }
        let ratio = target / zoom
        // What is under the anchor stays under it.
        let moved = CGSize(width: (offset.width - anchor.x) * ratio + anchor.x,
                           height: (offset.height - anchor.y) * ratio + anchor.y)
        zoom = target
        offset = clamped(moved)
    }

    private func step(_ factor: CGFloat) {
        withAnimation(.snappy(duration: 0.18)) { setZoom(zoom * factor) }
    }

    private func fit() {
        withAnimation(.snappy(duration: 0.2)) {
            zoom = 1
            offset = .zero
        }
    }

    /// One image point per screen point: "100%".
    private func actualSize() {
        withAnimation(.snappy(duration: 0.2)) { setZoom(1 / max(fitScale, 0.01)) }
    }

    /// A click on the picture: in about the point clicked, to its own size or twice the fitted
    /// size, whichever is more; zoomed in, back to fit. A double-click zooms in as a click does:
    /// its second click is let go.
    private func clickZoom(at anchor: CGPoint) {
        let now = Date()
        defer { lastClick = now }
        guard now.timeIntervalSince(lastClick) > NSEvent.doubleClickInterval else { return }
        if abs(zoom - 1) > 0.01 {
            fit()
        } else {
            withAnimation(.snappy(duration: 0.2)) { setZoom(max(2, 1 / max(fitScale, 0.01)), anchor: anchor) }
        }
    }

    /// Over the picture, the pointer says what a click will do: a magnifier to zoom in, or out.
    private func showZoomCursor() {
        guard isPointing else {
            NSCursor.arrow.set()
            return
        }
        if #available(macOS 15.0, *) {
            (abs(zoom - 1) > 0.01 ? NSCursor.zoomOut : NSCursor.zoomIn).set()
        }
    }

    private func turn(_ quarters: Int) {
        withAnimation(.snappy(duration: 0.25)) {
            turns += quarters
            offset = clamped(offset)
        }
    }

    /// Keeps the picture from being dragged off: it can move only as far as it overflows.
    private func clamped(_ value: CGSize) -> CGSize {
        guard overflows else { return .zero }
        let size = displayedSize
        let limitX = max(0, (size.width - container.width) / 2 + Self.margin.width)
        let limitY = max(0, (size.height - container.height) / 2 + Self.margin.height)
        return CGSize(width: min(max(value.width, -limitX), limitX), height: min(max(value.height, -limitY), limitY))
    }

    /// Whether the picture is larger than the room there is for it, and so can be moved.
    private var overflows: Bool {
        let size = displayedSize
        return size.width > container.width - Self.margin.width * 2 + 0.5
            || size.height > container.height - Self.margin.height * 2 + 0.5
    }

    // MARK: Keys

    /// True if the key was used, so it goes no further.
    private func handle(key: ViewerInput.Key) -> Bool {
        switch key {
        case .close: close()
        case .zoomIn: step(1.25)
        case .zoomOut: step(0.8)
        case .fit: fit()
        case .actualSize: actualSize()
        case .turnRight: turn(1)
        case .turnLeft: turn(-1)
        case .copy: copy()
        case .save: AttachmentSaver.save(current.image, media: item.media)
        case .move(let dx, _) where dx != 0 && !overflows:
            // Nothing of it out of sight to move to: the next one, or the one before.
            go(dx > 0 ? -1 : 1)
        case .move(let dx, let dy):
            withAnimation(.snappy(duration: 0.12)) {
                offset = clamped(CGSize(width: offset.width + dx, height: offset.height + dy))
            }
        }
        return true
    }

    private func copy() {
        Task {
            guard let data = try? await item.media.imageFile(source: current.image.media.source) else { return }
            ImagePasteboard.copy(data)
            withAnimation(.easeOut(duration: 0.15)) { notice = "Copied" }
            try? await Task.sleep(seconds: 1.4)
            withAnimation(.easeOut(duration: 0.3)) { notice = nil }
        }
    }

    // MARK: Bars

    private var topBar: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(current.image.suggestedFilename)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            Spacer(minLength: 12)
            ViewerButton(symbol: "xmark", help: "Close (Esc)", action: close)
                .background(.regularMaterial, in: Circle())
                .clipShape(Circle())
        }
    }

    private var details: String {
        let size = naturalSize
        var parts = ["\(Int(size.width)) × \(Int(size.height))"]
        if let bytes = current.image.byteCount {
            parts.append(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
        }
        return parts.joined(separator: " · ")
    }

    private var controls: some View {
        HStack(spacing: 2) {
            if let burst {
                ViewerButton(symbol: "chevron.left", help: "Previous Image (←)") { go(-1) }
                    .disabled(burst.index == 0)
                // As wide as it gets, so that the arrows stay where they are.
                Text("\(burst.pictures.count) of \(burst.pictures.count)")
                    .hidden()
                    .overlay { Text("\(burst.index + 1) of \(burst.pictures.count)").fixedSize() }
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .padding(.horizontal, 4)
                    .accessibilityElement()
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel("Image \(burst.index + 1) of \(burst.pictures.count)")
                ViewerButton(symbol: "chevron.right", help: "Next Image (→)") { go(1) }
                    .disabled(burst.index == burst.pictures.count - 1)
                separator
            }
            ViewerButton(symbol: "minus.magnifyingglass", help: "Zoom Out (−)") { step(0.8) }
                .disabled(zoom <= zoomRange.lowerBound || tooLarge != nil)
            Button(action: fit) {
                Text("\(Int((fitScale * zoom * 100).rounded()))%")
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                    .frame(width: 54, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(tooLarge != nil)
            .help("Fit to Window (0)")
            .accessibilityLabel("Zoom")
            .accessibilityValue("\(Int((fitScale * zoom * 100).rounded())) percent")
            .accessibilityHint("Fits the image to the window")
            ViewerButton(symbol: "plus.magnifyingglass", help: "Zoom In (+)") { step(1.25) }
                .disabled(zoom >= zoomRange.upperBound || tooLarge != nil)
            separator
            // Nothing to zoom or turn in a picture too large to show.
            ViewerButton(symbol: "rotate.left", help: "Rotate Left (L)") { turn(-1) }
                .disabled(tooLarge != nil)
            ViewerButton(symbol: "rotate.right", help: "Rotate Right (R)") { turn(1) }
                .disabled(tooLarge != nil)
            separator
            ViewerButton(symbol: "doc.on.doc", help: "Copy Image (⌘C)", action: copy)
            ViewerButton(symbol: "square.and.arrow.down", help: "Save Image As… (⌘S)") {
                AttachmentSaver.save(current.image, media: item.media)
            }
            if current.hide != nil {
                separator
                ViewerButton(symbol: "eye.slash", help: "Hide \(hiddenNoun)", action: hide)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: Capsule())
        .overlay { Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 0.5) }
        .onTapGesture {}      // the gaps between buttons are not "outside"
    }

    /// "Image", or "Sticker".
    private var hiddenNoun: String {
        (current.image.isSticker ? HiddenMediaKind.sticker : .image).noun
    }

    /// Hidden in the conversation, and so no longer shown here either.
    private func hide() {
        current.hide?()
        close()
    }

    private var separator: some View {
        Rectangle()
            .fill(.white.opacity(0.18))
            .frame(width: 1, height: 18)
            .padding(.horizontal, 5)
    }
}

/// A round-cornered symbol button for the viewer's bars.
private struct ViewerButton: View {
    let symbol: String
    let help: String
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View { WithPerceptionTracking {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.primary)
                .opacity(isEnabled ? 1 : 0.35)
                .frame(width: 34, height: 30)
                .background(isHovering && isEnabled ? Color.white.opacity(0.16) : .clear,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        .help(help)
        .accessibilityLabel(help.components(separatedBy: " (").first ?? help)
    } }
}

/// Keys, the scroll wheel and pinches while the viewer is open. Everything is taken here, so
/// nothing reaches the conversation underneath: typing doesn't land in the composer, and
/// scrolling doesn't move the messages.
@MainActor
final class ViewerInput {
    enum Key {
        case close, zoomIn, zoomOut, fit, actualSize, turnRight, turnLeft, copy, save
        case move(CGFloat, CGFloat)
    }

    var onKey: ((Key) -> Bool)?
    /// A zoom factor, and the point to zoom about, measured from the middle of the viewer.
    var onZoom: ((CGFloat, CGPoint) -> Void)?
    var onPan: ((CGSize) -> Void)?
    /// The viewer's frame in the window, measured from the window's top left.
    var container: CGRect = .zero
    private var monitor: Any?

    func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel, .magnify]) { [weak self] event in
            // Only the viewer's window's, and not while a sheet is over it: Save Image As…'s
            // panel takes its own typing (the name, Return, Escape) and scrolling.
            guard let self, let window = ImageViewerPresenter.shared.window, event.window === window,
                  window.attachedSheet == nil else { return event }
            switch event.type {
            case .keyDown: return self.keyDown(event)
            case .scrollWheel:
                // A mouse wheel zooms; two fingers on a trackpad move the picture, or zoom with ⌘ held.
                if event.hasPreciseScrollingDeltas, !event.modifierFlags.contains(.command) {
                    self.onPan?(CGSize(width: event.scrollingDeltaX, height: event.scrollingDeltaY))
                } else {
                    let amount = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.1
                    self.onZoom?(exp(amount), self.anchor(for: event))
                }
                return nil
            case .magnify:
                self.onZoom?(1 + event.magnification, self.anchor(for: event))
                return nil
            default:
                return event
            }
        }
    }

    /// As the viewer closes. What it calls goes too: it holds the viewer's view, whose state holds
    /// this, and neither would ever go, nor the picture shown full size.
    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        onKey = nil
        onZoom = nil
        onPan = nil
    }

    private func keyDown(_ event: NSEvent) -> NSEvent? {
        let command = event.modifierFlags.contains(.command)
        let character = event.charactersIgnoringModifiers?.lowercased() ?? ""
        let key: Key?
        switch (event.keyCode, character) {
        case (53, _), (49, _): key = command ? nil : .close       // Escape, Space
        // The arrows move the picture, or go to the next.
        case (123, _): key = .move(80, 0)
        case (124, _): key = .move(-80, 0)
        case (125, _): key = .move(0, -80)
        case (126, _): key = .move(0, 80)
        case (_, "+"), (_, "="): key = .zoomIn
        case (_, "-"): key = .zoomOut
        case (_, "0"): key = .fit
        case (_, "1"): key = .actualSize
        case (_, "r"): key = .turnRight
        case (_, "l"): key = .turnLeft
        case (_, "c") where command: key = .copy
        case (_, "s") where command: key = .save
        case (_, "w") where command: key = .close
        default: key = nil
        }
        if let key, onKey?(key) == true { return nil }
        // Other shortcuts (Quit, Hide, Minimise) still work; plain typing goes nowhere.
        return command ? event : nil
    }

    /// Where the pointer is, measured from the middle of the viewer.
    private func anchor(for event: NSEvent) -> CGPoint {
        // The viewer fills the window, so the window's own coordinates will do, turned to
        // measure down from the top as the viewer does.
        guard let window = event.window, container.width > 0 else { return .zero }
        let point = event.locationInWindow
        return CGPoint(x: point.x - container.midX, y: (window.frame.height - point.y) - container.midY)
    }
}

private struct ImageViewerTapHover: ViewModifier {
    let container: CGRect
    let clickZoom: (CGPoint) -> Void
    let onPointing: (Bool) -> Void

    func body(content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content
                .onTapGesture(coordinateSpace: .global) { location in
                    clickZoom(CGPoint(x: location.x - container.midX, y: location.y - container.midY))
                }
                .onContinuousHover { phase in
                    if case .active = phase { onPointing(true) } else { onPointing(false) }
                }
        } else if #available(macOS 13.0, *) {
            content
                .onTapGesture(coordinateSpace: .global) { location in
                    clickZoom(CGPoint(x: location.x - container.midX, y: location.y - container.midY))
                }
                .onHover(perform: onPointing)
        } else {
            content
                .onTapGesture { clickZoom(clicked) }
                .onHover(perform: onPointing)
        }
    }

    /// Where the click was, from the picture's middle: macOS 12's tap doesn't say, so it's asked
    /// of the event it came with. VoiceOver's press comes with none, and is about the middle.
    private var clicked: CGPoint {
        guard let event = NSApp.currentEvent, event.type == .leftMouseUp || event.type == .leftMouseDown,
              let view = event.window?.contentView else { return .zero }
        let place = view.convert(event.locationInWindow, from: nil)
        return CGPoint(x: place.x - container.midX,
                       y: (view.isFlipped ? place.y : view.bounds.height - place.y) - container.midY)
    }
}
