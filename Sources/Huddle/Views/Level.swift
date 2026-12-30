import AppKit
import SwiftUI

/// Putting things of different sizes on one line by their middles: for text, halfway up its
/// capitals, where the eye has it. Standing on one baseline, smaller text (a time beside a name)
/// hangs low, and nothing that isn't text has one.
extension VerticalAlignment {
    private enum Level: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }

    /// The middle of what's on a line: that of its text, where the text says so (`level(_:)`).
    static let level = VerticalAlignment(Level.self)
}

enum Capitals {
    /// How tall they are in the system font, for each point of its size.
    private static let height = NSFont.systemFont(ofSize: 100).capHeight / 100

    /// From the line text of this size stands on up to its middle.
    static func half(_ size: CGFloat) -> CGFloat { size * height / 2 }

    /// The same for the messages' text.
    static let half = half(NSFont.systemFontSize)
}

extension View {
    /// Text in the system font of this size, on a line with other things (`VerticalAlignment.level`):
    /// of several lines, its first.
    func level(_ size: CGFloat = NSFont.systemFontSize) -> some View {
        let half = Capitals.half(size)
        return alignmentGuide(.level) { $0[.firstTextBaseline] - half }
    }

    func level(_ style: NSFont.TextStyle) -> some View {
        level(NSFont.preferredFont(forTextStyle: style).pointSize)
    }
}

/// A column of views, the read receipts beside it level with the last of them
/// (`VerticalAlignment.receiptLine`): a line of text, reactions, the foot of a picture. On macOS 12,
/// with the last that says where that is.
struct LastLineColumn<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 13.0, *), !MeasuredLayout.isNeeded {
            LastLineLayout(spacing: spacing) { content }
        } else {
            VStack(alignment: .leading, spacing: spacing) { content }
        }
    }
}

@available(macOS 13.0, *)
private struct LastLineLayout: Layout {
    private let column: AnyLayout

    init(spacing: CGFloat) { column = AnyLayout(VStackLayout(alignment: .leading, spacing: spacing)) }

    func makeCache(subviews: Subviews) -> AnyLayout.Cache { column.makeCache(subviews: subviews) }

    func updateCache(_ cache: inout AnyLayout.Cache, subviews: Subviews) { column.updateCache(&cache, subviews: subviews) }

    func spacing(subviews: Subviews, cache: inout AnyLayout.Cache) -> ViewSpacing { column.spacing(subviews: subviews, cache: &cache) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout AnyLayout.Cache) -> CGSize {
        column.sizeThatFits(proposal: proposal, subviews: subviews, cache: &cache)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout AnyLayout.Cache) {
        column.placeSubviews(in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout AnyLayout.Cache) -> CGFloat? {
        guard guide == .receiptLine, let last = subviews.last else {
            return column.explicitAlignment(of: guide, in: bounds, proposal: proposal, subviews: subviews, cache: &cache)
        }
        let laid = last.dimensions(in: ProposedViewSize(width: proposal.width ?? bounds.width, height: nil))
        return bounds.maxY - laid.height + laid[.receiptLine]
    }
}
