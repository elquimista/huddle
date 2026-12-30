import AppKit
import SwiftUI
import Perception

// MARK: - Shape shims (macOS 12 compat for AnyShape, UnevenRoundedRectangle)

/// Drop-in replacement for `AnyShape` (macOS 13+).
struct ErasedShape: Shape {
    private let makePath: @Sendable (CGRect) -> Path

    init<S: Shape>(_ shape: S) {
        self.makePath = { rect in shape.path(in: rect) }
    }

    func path(in rect: CGRect) -> Path {
        makePath(rect)
    }
}

/// Drop-in replacement for `UnevenRoundedRectangle` (macOS 13+).
struct UnevenRoundedShape: Shape {
    var topLeading: CGFloat
    var bottomLeading: CGFloat
    var bottomTrailing: CGFloat
    var topTrailing: CGFloat

    func path(in rect: CGRect) -> Path {
        if #available(macOS 13.0, *) {
            let radii = RectangleCornerRadii(
                topLeading: topLeading,
                bottomLeading: bottomLeading,
                bottomTrailing: bottomTrailing,
                topTrailing: topTrailing
            )
            return UnevenRoundedRectangle(cornerRadii: radii, style: .continuous).path(in: rect)
        }
        let maxR = min(rect.width, rect.height) / 2
        let tl = min(max(0, topLeading), maxR)
        let tr = min(max(0, topTrailing), maxR)
        let br = min(max(0, bottomTrailing), maxR)
        let bl = min(max(0, bottomLeading), maxR)

        var path = Path()
        path.move(to: CGPoint(x: rect.minX + tl, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - tr, y: rect.minY))
        if tr > 0 {
            path.addArc(center: CGPoint(x: rect.maxX - tr, y: rect.minY + tr),
                        radius: tr, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - br))
        if br > 0 {
            path.addArc(center: CGPoint(x: rect.maxX - br, y: rect.maxY - br),
                        radius: br, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.minX + bl, y: rect.maxY))
        if bl > 0 {
            path.addArc(center: CGPoint(x: rect.minX + bl, y: rect.maxY - bl),
                        radius: bl, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false)
        }
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + tl))
        if tl > 0 {
            path.addArc(center: CGPoint(x: rect.minX + tl, y: rect.minY + tl),
                        radius: tl, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
        }
        path.closeSubpath()
        return path
    }
}

/// All round a panel, not under it.
private struct OutsideOfPanel: Shape {
    let cornerRadius: CGFloat
    let reach: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -reach, dy: -reach))
        path.addPath(Path(roundedRect: rect, cornerRadius: cornerRadius, style: .continuous))
        return path
    }
}

// MARK: - Geometry change shim (macOS 12 compat for onGeometryChange)

private struct CompatGeometryReader<T: Equatable>: View {
    let transform: (GeometryProxy) -> T
    let action: (T) -> Void
    @State private var lastValue: T?

    var body: some View {
        GeometryReader { proxy in
            let value = transform(proxy)
            Color.clear
                .onAppear {
                    if lastValue != value {
                        lastValue = value
                        action(value)
                    }
                }
                .onChange(of: value) { newValue in
                    if lastValue != newValue {
                        lastValue = newValue
                        action(newValue)
                    }
                }
        }
    }
}

extension View {
    @ViewBuilder
    func compatOnGeometryChange<T: Equatable>(
        for type: T.Type,
        of transform: @escaping (GeometryProxy) -> T,
        action: @escaping (T) -> Void
    ) -> some View {
        if #available(macOS 13.0, *) {
            onGeometryChange(for: type, of: transform, action: action)
        } else {
            background(CompatGeometryReader(transform: transform, action: action))
        }
    }
}

// MARK: - Small SwiftUI modifier shims (macOS 12 compat)

extension View {
    /// A calendar at its own size: on macOS 12 it takes all the width it's offered, and draws its
    /// days at the left of it.
    @ViewBuilder
    func compatCalendarSize() -> some View {
        if #available(macOS 13.0, *) {
            self
        } else {
            fixedSize()
        }
    }

    /// The shadow of a panel with a see-through background. On macOS 12 what such a panel holds
    /// casts it, not the panel (a selected row, on the rows under it), so there it's drawn round it.
    @ViewBuilder
    func compatPanelShadow(cornerRadius: CGFloat, opacity: Double, radius: CGFloat, y: CGFloat) -> some View {
        if #available(macOS 13.0, *) {
            shadow(color: .black.opacity(opacity), radius: radius, y: y)
        } else {
            background {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(.black)
                    .shadow(color: .black.opacity(opacity), radius: radius, y: y)
                    .mask {
                        OutsideOfPanel(cornerRadius: cornerRadius, reach: radius * 2 + abs(y))
                            .fill(style: FillStyle(eoFill: true))
                    }
            }
        }
    }

    @ViewBuilder
    func compatAccessibilityActions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        if #available(macOS 13.0, *) {
            accessibilityActions(content)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatKeyboardShortcut(_ shortcut: KeyboardShortcut?) -> some View {
        if #available(macOS 12.3, *) {
            keyboardShortcut(shortcut)
        } else if let shortcut {
            keyboardShortcut(shortcut)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollContentBackgroundHidden() -> some View {
        if #available(macOS 13.0, *) {
            scrollContentBackground(.hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollDisabled(_ disabled: Bool) -> some View {
        if #available(macOS 13.0, *) {
            scrollDisabled(disabled)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatScrollIndicatorsHidden(_ hidden: Bool) -> some View {
        if #available(macOS 13.0, *) {
            scrollIndicators(hidden ? .never : .automatic)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatListRowSeparatorHidden() -> some View {
        if #available(macOS 13.0, *) {
            listRowSeparator(.hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatContentTransitionNumeric() -> some View {
        if #available(macOS 13.0, *) {
            contentTransition(.numericText())
        } else {
            self
        }
    }

    @ViewBuilder
    func compatContentTransitionIdentity() -> some View {
        if #available(macOS 13.0, *) {
            contentTransition(.identity)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatPushFromBottomTransition() -> some View {
        if #available(macOS 13.0, *) {
            transition(.push(from: .bottom))
        } else {
            transition(.opacity)
        }
    }

    @ViewBuilder
    func compatFontWeight(_ weight: Font.Weight) -> some View {
        if #available(macOS 13.0, *) {
            fontWeight(weight)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatLineLimit(_ number: Int, reservesSpace: Bool) -> some View {
        if #available(macOS 13.0, *) {
            lineLimit(number, reservesSpace: reservesSpace)
        } else {
            lineLimit(number)
        }
    }

    @ViewBuilder
    func compatContextMenu<Item: Hashable, MenuContent: View>(
        forSelectionType itemType: Item.Type,
        @ViewBuilder menu: @escaping (Set<Item>) -> MenuContent,
        primaryAction: ((Set<Item>) -> Void)? = nil
    ) -> some View {
        if #available(macOS 13.0, *) {
            if let primaryAction {
                contextMenu(forSelectionType: itemType, menu: menu, primaryAction: primaryAction)
            } else {
                contextMenu(forSelectionType: itemType, menu: menu)
            }
        } else {
            self
        }
    }

    @ViewBuilder
    func compatDropURLs(isTargeted: Binding<Bool>, perform: @escaping ([URL]) -> Bool) -> some View {
        if #available(macOS 13.0, *) {
            dropDestination(for: URL.self) { urls, _ in
                perform(urls)
            } isTargeted: {
                isTargeted.wrappedValue = $0
            }
        } else {
            onDrop(of: [.fileURL], isTargeted: isTargeted) { providers in
                let group = DispatchGroup()
                let lock = NSLock()
                var urls: [URL] = []
                for provider in providers where provider.canLoadObject(ofClass: URL.self) {
                    group.enter()
                    _ = provider.loadObject(ofClass: URL.self) { url, _ in
                        if let url {
                            lock.lock()
                            urls.append(url)
                            lock.unlock()
                        }
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    if !urls.isEmpty { _ = perform(urls) }
                }
                return !providers.isEmpty
            }
        }
    }
}

// MARK: - LabeledContent & ImageRenderer shims

struct CompatLabeledContent<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    init(_ title: String, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.content = content
    }

    var body: some View {
        if #available(macOS 13.0, *) {
            LabeledContent(title, content: content)
        } else {
            HStack {
                Text(title)
                Spacer(minLength: 8)
                content()
            }
        }
    }
}

@MainActor
enum CompatImageRenderer {
    static func render<V: View>(_ view: V, size: Int) -> NSImage {
        if #available(macOS 13.0, *) {
            let renderer = ImageRenderer(content: view)
            renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
            return renderer.nsImage ?? NSImage(size: NSSize(width: size, height: size))
        }
        let targetSize = NSSize(width: size, height: size)
        let host = NSHostingView(rootView: view.frame(width: targetSize.width, height: targetSize.height))
        host.frame = NSRect(origin: .zero, size: targetSize)
        host.layoutSubtreeIfNeeded()
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
            return NSImage(size: targetSize)
        }
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: targetSize)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - Multiline text field shim (macOS 12 compat for TextField(..., axis: .vertical))

/// A text field that grows with its text, up to `maxLines`: the system's from macOS 13, and an
/// `NSTextView` on macOS 12.
struct CompatMultilineField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let minLines: Int
    let maxLines: Int
    let bordered: Bool
    var onSubmit: (() -> Void)? = nil
    /// Whether it has the keyboard: kept as it is, and given or taken by setting it. Not a
    /// `FocusState`: on macOS 12 SwiftUI doesn't take a text view of AppKit's for a field with
    /// the keyboard, and took it away again, sometimes after the first letter typed.
    var isFocused: Binding<Bool>? = nil
    /// Told of the text view as it takes the keyboard (macOS 12), what there is of a field's editor.
    var onEditing: ((NSTextView) -> Void)? = nil

    var body: some View {
        if #available(macOS 13.0, *) {
            SystemMultilineField(title: title, text: $text, prompt: prompt, lines: minLines...maxLines,
                                 bordered: bordered, isFocused: isFocused)
        } else {
            MontereyMultilineField(text: $text, placeholder: prompt, minLines: minLines, maxLines: maxLines,
                                   bordered: bordered, onSubmit: onSubmit, isFocused: isFocused, onEditing: onEditing)
                .accessibilityLabel(title)
        }
    }
}

@available(macOS 13.0, *)
private struct SystemMultilineField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let lines: ClosedRange<Int>
    let bordered: Bool
    let isFocused: Binding<Bool>?
    @FocusState private var hasKeyboard: Bool

    var body: some View {
        Group {
            if bordered {
                TextField(title, text: $text, prompt: Text(prompt), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
            } else {
                TextField(prompt, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
            }
        }
        .lineLimit(lines)
        .focused($hasKeyboard)
        .onChanged(of: isFocused?.wrappedValue ?? false, initial: true) { _, wanted in
            if isFocused != nil, hasKeyboard != wanted { hasKeyboard = wanted }
        }
        .onChanged(of: hasKeyboard) { _, has in
            if let isFocused, isFocused.wrappedValue != has { isFocused.wrappedValue = has }
        }
    }
}

private struct MontereyMultilineField: View {
    @Binding var text: String
    let placeholder: String
    let minLines: Int
    let maxLines: Int
    let bordered: Bool
    let onSubmit: (() -> Void)?
    let isFocused: Binding<Bool>?
    let onEditing: ((NSTextView) -> Void)?

    /// Its text's height, once laid out.
    @State private var textHeight: CGFloat = 0

    private static let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
    private static let line = ceil(NSLayoutManager().defaultLineHeight(for: font))
    private static let baseline = NSLayoutManager().defaultBaselineOffset(for: font)

    /// Above and below the text, inside the border.
    private var inset: CGFloat { bordered ? 4 : 0 }
    private var tallest: CGFloat { CGFloat(max(1, minLines, maxLines)) * Self.line }
    private var height: CGFloat {
        min(max(textHeight, CGFloat(max(1, minLines)) * Self.line), tallest) + 2 * inset
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MontereyTextView(text: $text, textHeight: $textHeight, tallest: tallest, font: Self.font,
                             inset: NSSize(width: bordered ? 2 : 0, height: inset), padding: bordered ? 4 : 2,
                             onSubmit: onSubmit, isFocused: isFocused, onEditing: onEditing)
                .frame(height: height)

            if text.isEmpty && !placeholder.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, bordered ? 6 : 2)
                    .padding(.top, inset)
                    .allowsHitTesting(false)
            }
        }
        // Its text starts where the system's field has it, not in by the text view's own margin.
        .padding(.leading, bordered ? 0 : -2)
        // Its first line's, for what's beside it to line up with: SwiftUI sees no text in it.
        .alignmentGuide(.firstTextBaseline) { _ in inset + Self.baseline }
        .background(bordered ? Color(nsColor: .textBackgroundColor) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: bordered ? 5 : 0, style: .continuous))
        .overlay {
            if bordered {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 1)
            }
        }
    }
}

/// The text view of a field on macOS 12: its own editor, where a text field has one lent to it.
final class GrowingTextView: NSTextView {
    var onSubmit: (() -> Void)?
    /// It took the keyboard, or gave it up.
    var keyboardMoved: (() -> Void)?
    /// It's in a window, where it can take the keyboard.
    var movedToWindow: (() -> Void)?
    /// Its lines may break elsewhere now.
    var widthChanged: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        // Not while an input method (Chinese, Japanese) has the Return, to choose what's typed.
        if let onSubmit, !hasMarkedText(), event.keyCode == 36 || event.keyCode == 76,
           event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty {
            onSubmit()
            return
        }
        super.keyDown(with: event)
    }

    override func becomeFirstResponder() -> Bool {
        let took = super.becomeFirstResponder()
        if took { keyboardMoved?() }
        return took
    }

    override func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        if gave { keyboardMoved?() }
        return gave
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { movedToWindow?() }
    }

    override func setFrameSize(_ size: NSSize) {
        let width = frame.width
        super.setFrameSize(size)
        if abs(frame.width - width) > 0.5 { widthChanged?() }
    }
}

private struct MontereyTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var textHeight: CGFloat
    /// The most of it that's shown: past that, it scrolls.
    let tallest: CGFloat
    let font: NSFont
    let inset: NSSize
    let padding: CGFloat
    let onSubmit: (() -> Void)?
    let isFocused: Binding<Bool>?
    let onEditing: ((NSTextView) -> Void)?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        // Given one once there's more than it shows (`measure`). Hiding itself, it came and went
        // while the field changed size, and where it takes up room the lines broke differently.
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let view = GrowingTextView()
        let coordinator = context.coordinator
        view.delegate = coordinator
        view.keyboardMoved = { [weak coordinator] in coordinator?.keyboardMoved() }
        view.movedToWindow = { [weak coordinator] in coordinator?.moveKeyboardIfAsked() }
        view.widthChanged = { [weak coordinator] in coordinator?.measureSoon() }
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.drawsBackground = false
        view.font = font
        view.textColor = .labelColor
        view.insertionPointColor = .labelColor
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainerInset = inset
        view.textContainer?.lineFragmentPadding = padding
        view.textContainer?.widthTracksTextView = true
        view.string = text

        scroll.documentView = view
        coordinator.view = view
        coordinator.measureSoon()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.field = self
        guard let view = coordinator.view else { return }
        view.onSubmit = onSubmit == nil ? nil : { [weak coordinator] in coordinator?.field.onSubmit?() }
        if view.string != text {
            // Given its text, rather than typed in: a message to edit, a draft put back, sent and
            // empty again. The cursor goes to its end, as in the system's field.
            view.string = text
            coordinator.undo.removeAllActions()
            let end = NSRange(location: (text as NSString).length, length: 0)
            view.setSelectedRange(end)
            view.scrollRangeToVisible(end)
            coordinator.measureSoon()
        }
        coordinator.moveKeyboardIfAsked()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var field: MontereyTextView
        weak var view: GrowingTextView?
        /// Its own: what's undone is typing here, and not in a text that's since been replaced.
        let undo = UndoManager()
        /// What `isFocused` last said, or the view last told it.
        private var hasKeyboard = false
        /// Counts what's asked for, and whether the last of it is still to be done.
        private var asked = 0
        private var isMoving = false

        init(_ field: MontereyTextView) { self.field = field }

        func undoManager(for view: NSTextView) -> UndoManager? { undo }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            if field.text != view.string { field.text = view.string }
            measure()
        }

        /// `isFocused` set to something else: the keyboard follows, once SwiftUI is done.
        func moveKeyboardIfAsked() {
            guard let wanted = field.isFocused?.wrappedValue, wanted != hasKeyboard, view?.window != nil else { return }
            hasKeyboard = wanted
            asked += 1
            isMoving = true
            DispatchQueue.main.async { [weak self, asked] in
                guard let self, asked == self.asked else { return }
                self.isMoving = false
                guard let view = self.view, let window = view.window,
                      (window.firstResponder === view) != wanted else { return }
                window.makeFirstResponder(wanted ? view : nil)
            }
        }

        /// The keyboard has come or gone, whoever moved it: `isFocused` says so. Not while it's
        /// about to be moved again: as Huddle opens, a room being put away would say it has it,
        /// after the room taking its place.
        func keyboardMoved() {
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isMoving, let view = self.view else { return }
                let has = view.window?.firstResponder === view
                self.hasKeyboard = has
                if let isFocused = self.field.isFocused, isFocused.wrappedValue != has { isFocused.wrappedValue = has }
                if has { self.field.onEditing?(view) }
            }
        }

        func measureSoon() {
            DispatchQueue.main.async { [weak self] in self?.measure() }
        }

        private func measure() {
            guard let view, let layout = view.layoutManager, let container = view.textContainer else { return }
            layout.ensureLayout(for: container)
            let height = ceil(layout.usedRect(for: container).height)
            let scrolls = height > field.tallest + 0.5
            if let scroll = view.enclosingScrollView, scroll.hasVerticalScroller != scrolls { scroll.hasVerticalScroller = scrolls }
            if abs(field.textHeight - height) > 0.5 { field.textHeight = height }
        }
    }
}

extension NSView {
    /// The text view a message field is written in while it has the keyboard: the editor lent to
    /// a text field; or, on macOS 12, the field itself (`GrowingTextView`).
    var messageEditor: NSTextView? {
        if let field = self as? NSTextField { return field.currentEditor() as? NSTextView }
        guard let view = self as? GrowingTextView, view.window?.firstResponder === view else { return nil }
        return view
    }
}

// MARK: - Frame by frame

/// Calls back with each frame a view's display draws, until it's told to stop or says false: a
/// display link, which macOS 14 brought; before that, a timer as often as most displays draw.
@MainActor
final class FrameLink: NSObject {
    private var stop: () -> Void = {}
    private let step: @MainActor () -> Bool

    init(_ view: NSView, step: @escaping @MainActor () -> Bool) {
        self.step = step
        super.init()
        if #available(macOS 14.0, *) {
            let link = view.displayLink(target: self, selector: #selector(move))
            link.add(to: .main, forMode: .common)
            stop = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval: 1 / 60, target: self, selector: #selector(move), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            stop = { timer.invalidate() }
        }
    }

    func invalidate() { stop() }

    @objc private func move() { if !step() { stop() } }
}

// MARK: - Menu shortcuts (macOS 12)

/// On macOS 12 SwiftUI brings a menu's items up to date only as the menu opens. Until then their
/// keys go by how they were as Huddle launched, with no account or room yet: ⌘K, ⌘F, ⌘B and the
/// rest did nothing until each menu had been opened once. So they're brought up to date as a
/// menu's key is pressed, before the menus are asked about it.
@MainActor
enum MenuKeys {
    private static var monitor: Any?

    static func start() {
        if #available(macOS 13.0, *) { return }
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if !event.isARepeat, !event.modifierFlags.isDisjoint(with: [.command, .control]) {
                for menu in NSApp.mainMenu?.items.compactMap(\.submenu) ?? [] {
                    menu.delegate?.menuNeedsUpdate?(menu)
                    menu.update()
                }
            }
            return event
        }
    }
}
