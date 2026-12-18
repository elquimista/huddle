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
    func compatFormStyleGrouped() -> some View {
        if #available(macOS 13.0, *) {
            formStyle(.grouped)
        } else {
            self.padding(.vertical, 6)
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
    func compatMenuStyleButton() -> some View {
        if #available(macOS 13.0, *) {
            menuStyle(.button)
        } else {
            menuStyle(.borderedButton)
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

/// Multiline growing text field: uses native `TextField(..., axis: .vertical)` on macOS 13+,
/// and an auto-growing `NSTextView` on macOS 12.
struct CompatMultilineField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let minLines: Int
    let maxLines: Int
    let bordered: Bool
    var onSubmit: (() -> Void)? = nil
    var externalFocus: Binding<Bool>? = nil

    var body: some View {
        if #available(macOS 13.0, *) {
            if bordered {
                TextField(title, text: $text, prompt: Text(prompt), axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .lineLimit(minLines...maxLines)
            } else {
                TextField(prompt, text: $text, axis: .vertical)
                    .textFieldStyle(.plain)
                    .lineLimit(minLines...maxLines)
            }
        } else {
            MontereyMultilineTextView(
                text: $text,
                placeholder: prompt,
                minLines: minLines,
                maxLines: maxLines,
                bordered: bordered,
                onSubmit: onSubmit,
                isFocused: externalFocus
            )
            .accessibilityLabel(title)
        }
    }
}

private struct MontereyMultilineTextView: View {
    @Binding var text: String
    let placeholder: String
    let minLines: Int
    let maxLines: Int
    let bordered: Bool
    let onSubmit: (() -> Void)?
    let isFocused: Binding<Bool>?

    @State private var measuredHeight: CGFloat = 20

    private var lineHeight: CGFloat { 17 }
    private var minHeight: CGFloat { CGFloat(max(1, minLines)) * lineHeight + (bordered ? 8 : 2) }
    private var maxHeight: CGFloat { CGFloat(max(minLines, maxLines)) * lineHeight + (bordered ? 8 : 2) }

    var body: some View {
        ZStack(alignment: .topLeading) {
            MontereyNSTextViewBridge(
                text: $text,
                measuredHeight: $measuredHeight,
                bordered: bordered,
                onSubmit: onSubmit,
                isFocused: isFocused
            )
            .frame(height: min(max(measuredHeight, minHeight), maxHeight))

            if text.isEmpty && !placeholder.isEmpty {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
                    .padding(.leading, bordered ? 6 : 2)
                    .padding(.top, bordered ? 4 : 1)
                    .allowsHitTesting(false)
            }
        }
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

private struct MontereyNSTextViewBridge: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    let bordered: Bool
    let onSubmit: (() -> Void)?
    let isFocused: Binding<Bool>?

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let tv = SubmitTextView()
        tv.delegate = context.coordinator
        tv.onSubmit = { context.coordinator.parent.onSubmit?() }
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.drawsBackground = false
        tv.font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        tv.textColor = .labelColor
        tv.insertionPointColor = .labelColor
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainerInset = bordered ? NSSize(width: 2, height: 4) : NSSize(width: 0, height: 1)
        tv.textContainer?.lineFragmentPadding = bordered ? 4 : 2
        tv.textContainer?.widthTracksTextView = true
        tv.string = text

        scroll.documentView = tv
        context.coordinator.textView = tv
        DispatchQueue.main.async { context.coordinator.recomputeHeight() }
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? SubmitTextView else { return }
        tv.onSubmit = { context.coordinator.parent.onSubmit?() }
        if tv.string != text {
            let selected = tv.selectedRanges
            tv.string = text
            let maxLen = (text as NSString).length
            let clamped = selected.map { NSValue(range: NSRange(location: min($0.rangeValue.location, maxLen), length: 0)) }
            tv.selectedRanges = clamped
            DispatchQueue.main.async { context.coordinator.recomputeHeight() }
        }
        if let desired = isFocused?.wrappedValue, let window = tv.window {
            let currentlyFocused = window.firstResponder === tv
            if desired && !currentlyFocused {
                DispatchQueue.main.async { window.makeFirstResponder(tv) }
            }
        }
    }

    final class SubmitTextView: NSTextView {
        var onSubmit: (() -> Void)?

        override func keyDown(with event: NSEvent) {
            if let onSubmit,
               (event.keyCode == 36 || event.keyCode == 76),
               event.modifierFlags.intersection([.shift, .option, .command, .control]).isEmpty {
                onSubmit()
                return
            }
            super.keyDown(with: event)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MontereyNSTextViewBridge
        weak var textView: NSTextView?

        init(parent: MontereyNSTextViewBridge) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let tv = textView else { return }
            if parent.text != tv.string {
                parent.text = tv.string
            }
            recomputeHeight()
        }

        func textDidBeginEditing(_ notification: Notification) {
            parent.isFocused?.wrappedValue = true
        }

        func textDidEndEditing(_ notification: Notification) {
            parent.isFocused?.wrappedValue = false
        }

        func recomputeHeight() {
            guard let tv = textView,
                  let lm = tv.layoutManager,
                  let tc = tv.textContainer else { return }
            lm.ensureLayout(for: tc)
            let used = lm.usedRect(for: tc).height + tv.textContainerInset.height * 2
            let h = max(18, ceil(used))
            if abs(parent.measuredHeight - h) > 0.5 {
                parent.measuredHeight = h
            }
        }
    }
}
