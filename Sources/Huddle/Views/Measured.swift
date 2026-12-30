import AppKit
import Perception
import SwiftUI

/// Views measured before they're laid out, for rows whose parts go by each other's size. macOS 12
/// has no `Layout`: there each part is laid out on its own first, out of sight, and then placed by
/// the same rules (`BesideWordsLayout`, `SideBySideLayout`, `ChipRows`).
enum MeasuredLayout {
    /// Set by tests, to have on any system what macOS 12 has.
    nonisolated(unsafe) static var isForced = false

    static var isNeeded: Bool {
        if #available(macOS 13.0, *) { return isForced }
        return true
    }
}

/// What a view takes of the width it's offered, and where its lines stand.
struct LaidOut: Equatable {
    var size = CGSize.zero
    var firstBaseline: CGFloat = 0
    var lastBaseline: CGFloat = 0
}

/// A view laid out on its own, as wide as asked.
@MainActor
final class ViewMeasure {
    private final class Probe {
        var laid = LaidOut()
    }

    private let probe = Probe()
    private let root: (_ width: CGFloat?) -> AnyView
    /// One for the size it has by itself, one for those in a width.
    private var hosts: [Bool: NSHostingController<AnyView>] = [:]
    private var known: [CGFloat: LaidOut] = [:]

    init(_ view: some View, in environment: EnvironmentValues) {
        let probe = probe
        root = { width in
            AnyView(ZStack(alignment: .topLeading) {
                view
                    .fixedSize(horizontal: width == nil, vertical: true)
                    .environment(\.offeredWidth, width)
                    .alignmentGuide(.top) { laid in
                        probe.laid = LaidOut(size: CGSize(width: laid.width, height: laid.height),
                                             firstBaseline: laid[.firstTextBaseline], lastBaseline: laid[.lastTextBaseline])
                        return 0
                    }
                // What the view is lined up with, for its guide to be asked for.
                Color.clear.frame(width: 1, height: 1)
            }
            .environment(\.self, environment)
            // Nothing measured says where it is, nor counts as pointed at.
            .environment(\.receiptPlacement, nil)
            .environment(\.picturePlaces, nil)
            .environment(\.messageHover, MessageHoverState()))
        }
    }

    /// - Parameter width: what it's offered; nil for as wide as it is by itself.
    func laid(in width: CGFloat?) -> LaidOut {
        let width = width.flatMap { $0.isFinite ? max(0, $0) : nil }
        if let laid = known[width ?? -1] { return laid }
        let host: NSHostingController<AnyView>
        if let made = hosts[width == nil] {
            host = made
            if width != nil { host.rootView = root(width) }
        } else {
            host = NSHostingController(rootView: root(width))
            hosts[width == nil] = host
        }
        _ = host.sizeThatFits(in: CGSize(width: width ?? 10_000, height: 10_000))
        known[width ?? -1] = probe.laid
        return probe.laid
    }
}

/// What was worked out from measured views, kept until what they show changes.
@MainActor @Perceptible
final class MeasureCache<Key: Hashable, Value> {
    /// Changes as something the views read has: read as the row is drawn, to draw it again.
    private(set) var version = 0
    @PerceptionIgnored private var shown: AnyHashable?
    @PerceptionIgnored private var known: [Key: Value] = [:]
    @PerceptionIgnored private var rechecked: Set<CGFloat> = []

    nonisolated init() {}

    /// - Parameters:
    ///   - shown: all that the views show, as far as it's known here.
    ///   - scale: the display's: what's drawn is as wide as whole pixels of it.
    func value(_ key: Key, showing shown: AnyHashable, scale: CGFloat, work: () -> Value) -> Value {
        _ = version
        let shown = AnyHashable([shown, AnyHashable(scale)])
        if self.shown != shown {
            self.shown = shown
            known = [:]
            rechecked = []
        }
        if let value = known[key] { return value }
        let value = withPerceptionTracking(work) { [weak self] in
            // About to change: worked out again once it has.
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.forget() } }
        }
        known[key] = value
        return value
    }

    /// A part drawn isn't as tall as it was measured: something in it changed by itself. Measured
    /// again, once for each such height.
    func drawn(_ height: CGFloat, expected: CGFloat) {
        guard abs(height - expected) > 0.5, rechecked.insert(height).inserted else { return }
        forget()
    }

    private func forget() {
        known = [:]
        version += 1
    }
}

/// A view that knows what it takes of a width without being laid out.
@MainActor
protocol MeasuresItself {
    func size(in width: CGFloat?, _ environment: EnvironmentValues) -> CGSize
}

extension EnvironmentValues {
    /// The width a view is offered, for one that goes by it (`ChipRows`), where there's no asking
    /// the system (macOS 12).
    @Entry var offeredWidth: CGFloat? = nil
    /// How wide a message is to be on a row it shares, in the IRC layout (`SideBySide`).
    @Entry var rowOffer = RowOffer.whole
}

/// How much of a row of the IRC layout a message is given, columns and all.
enum RowOffer: Equatable {
    /// All of it: it's alone there.
    case whole
    /// This wide.
    case part(CGFloat)
    /// Asked how wide it is with nothing cut or wrapped, and at the least.
    case ideal, least
}

extension View {
    /// `widthCap`, on macOS 12 too, where the view is measured for it, once for what it shows: a
    /// text that may be longer.
    @ViewBuilder func widthCap(_ maxWidth: CGFloat, showing: @autoclosure () -> AnyHashable) -> some View {
        if #available(macOS 13.0, *), !MeasuredLayout.isNeeded {
            WidthCap(maxWidth: maxWidth) { self }
        } else if maxWidth.isFinite {
            MeasuredCap(maxWidth: maxWidth, showing: showing(), content: self)
        } else {
            self
        }
    }
}

private struct MeasuredCap<Content: View>: View {
    let maxWidth: CGFloat
    let showing: AnyHashable
    let content: Content
    @Environment(\.self) private var environment
    @State private var cache = MeasureCache<CGFloat, LaidOut>()

    var body: some View { WithPerceptionTracking {
        let laid = cache.value(maxWidth, showing: showing, scale: environment.displayScale) { ViewMeasure(content, in: environment).laid(in: maxWidth) }
        content.frame(maxWidth: laid.size.width, alignment: .leading)
    } }
}

/// Something a view shows, to compare with what it showed before (`MeasureCache`).
struct Shown<Value: Equatable>: Hashable {
    let value: Value

    init(_ value: Value) { self.value = value }

    func hash(into hasher: inout Hasher) {}
}
