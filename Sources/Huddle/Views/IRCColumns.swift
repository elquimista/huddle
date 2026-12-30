import AppKit
import Perception
import SwiftUI

/// The IRC layout's columns: a message's time, its sender's name, then what it says. Yours are the
/// same the other way round, from the row's other end.
enum IRCColumns {
    static let time: CGFloat = 54
    /// Between the time and the name.
    static let afterTime: CGFloat = 8
    /// From the name to the words.
    static let gap: CGFloat = 12

    /// How far into a row the words start; or, for yours, how far short of its end they stop, but
    /// for the read receipts' gutter.
    static func words(names nameWidth: CGFloat) -> CGFloat { IRCNameColumn.leading + nameWidth + gap }
}

/// Which side of the IRC layout a message is at, and how far it goes towards the other: never under
/// the names and times over there.
struct IRCSide: Equatable {
    /// How wide its names column is, and the one across; nil where there's none, as your messages
    /// are with everyone's (`OwnSide`).
    let names: CGFloat
    let across: CGFloat?
    /// Yours, but there.
    let isAtRight: Bool

    init(isAtRight: Bool, names: CGFloat, ownNames: CGFloat, ownAtLeft: Bool) {
        self.isAtRight = isAtRight
        self.names = isAtRight ? ownNames : names
        across = ownAtLeft ? nil : isAtRight ? names : ownNames
    }

    /// The widest anything gets, of the room there is from its names to the row's other end: blocks
    /// of code and tables take all of it. In a window so narrow that hardly any would be left, others'
    /// go on under your name after all; yours stop short of the row's start, to read as yours.
    func widest(in room: CGFloat) -> CGFloat {
        guard let across else { return room }
        return max(room - IRCColumns.words(names: across), min(200, isAtRight ? max(room - 40, 100) : room))
    }

    /// The widest words get: a long message of yours as wide as the conversation would start where
    /// others' do, and not read as yours.
    func widestWords(in room: CGFloat) -> CGFloat {
        isAtRight ? min(widest(in: room), max(330, (room * 0.6).rounded())) : widest(in: room)
    }

    /// The widest pictures side by side get: yours wider than your words, or they'd be small.
    func widestPictures(in room: CGFloat) -> CGFloat {
        isAtRight ? min(widest(in: room), max(560, (room * 0.6).rounded())) : widest(in: room)
    }
}

/// The thin line between two rows of the IRC layout (`IRCLine.isRuled`), for the eye to follow
/// from a short message to yours, far off in a wide window. It takes no room, and is under all
/// that's in the row.
struct IRCRule: View {
    @Environment(\.displayScale) private var scale

    var body: some View { WithPerceptionTracking {
        Color(nsColor: .separatorColor)
            .frame(height: 1 / max(scale, 1))
            .accessibilityHidden(true)
    } }
}

/// A message's words with what goes with them on the same line: its chips (reactions, thread)
/// right after the words, and what it answers after those. For yours, at the right, all of it the
/// other way round.
///
/// All of it is level with the words, halfway down where they take several lines, or are a picture,
/// and so are the name and the time (`VerticalAlignment.rowMiddle`). The chips don't make a line
/// taller: they reach a little into the space above and below, so that nothing moves as someone
/// reacts. Words that would fill the row wrap beside the chips, which go under them only where that
/// would leave them too little; beside a picture, the chips go in rows first. The quote is cut short
/// if it must be; words with no room for it wrap beside it too, or have it over them.
///
/// Where yours are at the left as everyone's (`OwnSide`), the chips are at the row's other end
/// instead (`chipsAtEnd`): with one short message under another, many of them reacted to, they'd be
/// all over the place right after the words.
struct BesideWordsLayout {
    enum Part { case words, chips, quote }

    /// What the parts take, asked of them as it's worked out where they go.
    struct Parts {
        /// The words, in the width offered.
        let words: (CGFloat?) -> LaidOut
        var tallest = BesideWordsLayout.tallest
        var chips: ((CGFloat?) -> CGSize)?
        /// How much of the chips' width is kept, after them, for what shows only while the message is
        /// pointed at (the chip that adds a reaction): kept where there's room, so nothing ever moves.
        var extra: CGFloat = 0
        var quote: ((CGFloat?) -> CGSize)?
    }

    /// The height of the words the rest is halfway down, where they're taller: a very long message
    /// that's been opened has it where it was, near enough, not out of view.
    static let tallest: CGFloat = 480

    /// Not a picture, a file or a player, which have the rest halfway down whatever they are.
    var isWords = true
    /// The chips at the row's end, under one another from row to row, whatever they're beside.
    var chipsAtEnd = false
    /// Yours: the words at the right, the rest before them.
    var endsAtRight = false
    /// Whether another message is on the row (`IRCLine`). Asked for as little as it can do with (no
    /// width at all), it's then as wide as it is with everything beside the words, none of them
    /// wrapped and the quote cut as short as it gets.
    var isShared = false
    /// The widest the words get, and all of it.
    var widestWords = CGFloat.infinity
    var widest = CGFloat.infinity

    static let gap: CGFloat = 10
    /// Between the words and what's under or over them.
    static let lineGap: CGFloat = 3
    /// The widest a quote gets, the least it's cut to, and the least it leaves for the words.
    static let widestQuote: CGFloat = 300
    static let shortestQuote: CGFloat = 120
    static let leastWords: CGFloat = 160
    struct Places: Equatable {
        var words = CGRect.zero
        var chips: CGRect?
        /// The width the chips were offered, in as many rows as they need there.
        var chipsRoom: CGFloat?
        var quote: CGRect?
        var size = CGSize.zero
        /// Where the first line of the words stands.
        var baseline: CGFloat = 0
        /// What the rest is halfway down: the line, several of them, or a picture.
        var middle: CGFloat = 0
    }

    /// What the rest is level with: the middle of the words, from the first line's capitals to what
    /// the last one stands on; or of a picture, and all that doesn't start and end with plain lines
    /// (a block of code, large emoji).
    func middle(of laid: LaidOut, tallest: CGFloat) -> CGFloat {
        let first = laid.firstBaseline, last = laid.lastBaseline, height = laid.size.height
        guard isWords, first < Self.plainLine.above, height - last < Self.plainLine.below, height <= tallest else {
            return min(height, tallest) / 2
        }
        return (first + last) / 2 - Capitals.half
    }

    /// A little more than there is above and below what a line of the messages' text stands on.
    private static let plainLine: (above: CGFloat, below: CGFloat) = {
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize)
        return (font.ascender + 2, 2 - font.descender)
    }()

    func places(_ proposed: CGFloat?, _ parts: Parts) -> Places {
        let words = parts.words, chips = parts.chips, quote = parts.quote, extra = parts.extra
        let quoteIdeal = quote.map { min($0(nil).width, Self.widestQuote) } ?? 0
        let quoteLeast = min(quoteIdeal, Self.shortestQuote)
        let chipsWidth = (chips?(nil).width ?? 0) - extra

        var width = min(proposed ?? .infinity, widest)
        if isShared, width <= 0 {
            width = min(words(nil).size.width, widestWords)
                + (chips != nil ? Self.gap + chipsWidth : 0) + (quote != nil ? Self.gap + quoteLeast : 0)
        }
        func laidOut(in width: CGFloat) -> LaidOut {
            let width = min(width, widestWords)
            return words(width.isFinite ? width : nil)
        }

        // The chips beside the words, which wrap sooner for them if that leaves enough of the row; not
        // where another message is on it, whose words are on one line with these.
        let whole = width
        let chipsAtEnd = chipsAtEnd && whole.isFinite
        var chipsFit = false
        if let chips {
            let left = whole - Self.gap - chipsWidth, least = max(Self.leastWords, whole / 2)
            let full = laidOut(in: whole), quoted = quote != nil ? Self.gap + quoteLeast : 0
            if full.size.width + (isShared ? quoted : 0) <= left {
                chipsFit = true
                width = left
            } else if !isShared, left >= least, isWords || laidOut(in: left).size.width <= left {
                chipsFit = true
                // Wrapping anyway, with the extra's room too.
                width = left - extra >= least ? left - extra : left
            } else if !isWords {
                // In rows, no taller than the picture.
                let room = whole - full.size.width - Self.gap - quoted
                if room >= Self.leastWords, chips(room).height <= full.size.height {
                    chipsFit = true
                    width = full.size.width + quoted
                }
            }
        }

        // The words beside the quote; or, too narrow for both, under it.
        var over: CGFloat = 0
        var quoteIsBeside = quote != nil
        var laid = laidOut(in: width)
        if quote != nil, width.isFinite, laid.size.width + Self.gap + quoteLeast > width {
            let beside = width - Self.gap - quoteLeast
            let narrowed = beside >= Self.leastWords ? laidOut(in: beside) : nil
            if let narrowed, narrowed.size.width <= beside {
                laid = narrowed
            } else {
                quoteIsBeside = false
            }
        }

        var result = Places()
        let quoteHeight = quote?(max(quoteLeast, 1)).height ?? 0
        if quote != nil, !quoteIsBeside {
            result.quote = CGRect(x: 0, y: 0, width: min(quoteIdeal, width), height: quoteHeight)
            over = quoteHeight + Self.lineGap
        }
        result.words = CGRect(origin: CGPoint(x: 0, y: over), size: laid.size)
        result.baseline = over + laid.firstBaseline
        let line = over + middle(of: laid, tallest: parts.tallest)
        result.middle = line
        var taken = laid.size.width
        // Where what's beside the words ends.
        var end = whole
        var height = over + laid.size.height

        if let chips, chipsFit {
            let x = laid.size.width + Self.gap
            let room = whole - x - (quoteIsBeside ? Self.gap + quoteLeast : 0)
            let size = chips(room.isFinite ? room : nil)
            result.chipsRoom = room.isFinite ? room : nil
            result.chips = CGRect(origin: CGPoint(x: chipsAtEnd ? whole - size.width : x, y: line - size.height / 2), size: size)
            if chipsAtEnd { end = whole - size.width - Self.gap } else { taken = x + size.width }
        } else if let chips {
            let size = chips(whole.isFinite ? whole : nil)
            result.chipsRoom = whole.isFinite ? whole : nil
            result.chips = CGRect(origin: CGPoint(x: chipsAtEnd ? whole - size.width : 0, y: height + Self.lineGap), size: size)
            height += Self.lineGap + size.height
        }
        if quote != nil, quoteIsBeside {
            let x = taken + Self.gap
            result.quote = CGRect(x: x, y: line - quoteHeight / 2, width: min(quoteIdeal, end - x), height: quoteHeight)
        }
        result.size = CGSize(width: max(laid.size.width, result.chips?.maxX ?? 0, result.quote?.maxX ?? 0), height: height)
        if endsAtRight {
            func mirrored(_ frame: CGRect) -> CGRect {
                CGRect(origin: CGPoint(x: result.size.width - frame.maxX, y: frame.minY), size: frame.size)
            }
            result.words = mirrored(result.words)
            result.chips = result.chips.map(mirrored)
            result.quote = result.quote.map(mirrored)
        }
        return result
    }
}

/// A message's words with what goes beside them (`BesideWordsLayout`).
struct BesideWords<Words: View, Chips: View, Quote: View>: View {
    let rules: BesideWordsLayout
    /// The width there is for it all, and what it shows, on macOS 12, where it's measured for that.
    let width: CGFloat?
    let showing: AnyHashable
    var tallest = BesideWordsLayout.tallest
    /// The chips' extra (`BesideWordsLayout.Parts`).
    var extra: CGFloat = 0
    let words: Words
    let chips: Chips?
    let quote: Quote?

    var body: some View { WithPerceptionTracking {
        if #available(macOS 13.0, *), !MeasuredLayout.isNeeded {
            rules {
                words
                    .layoutValue(key: BesideWordsLayout.Tallest.self, value: tallest)
                if let chips {
                    chips
                        .layoutValue(key: BesideWordsLayout.PartKey.self, value: .chips)
                        .layoutValue(key: BesideWordsLayout.ExtraWidth.self, value: extra)
                }
                if let quote { quote.layoutValue(key: BesideWordsLayout.PartKey.self, value: .quote) }
            }
        } else {
            MeasuredBesideWords(row: self)
        }
    } }
}

/// The same on macOS 12, its parts measured first where one goes by another.
private struct MeasuredBesideWords<Words: View, Chips: View, Quote: View>: View {
    let row: BesideWords<Words, Chips, Quote>
    @Environment(\.self) private var environment
    @State private var cache = MeasureCache<BesideWordsLayout.Asked, BesideWordsLayout.Places>()

    var body: some View { WithPerceptionTracking {
        let places = places
        // The same views whatever is beside them: a picture stays as it is as someone reacts.
        ZStack(alignment: .topLeading) {
            row.words
                .fixedSize(horizontal: false, vertical: true)
                .compatOnGeometryChange(for: CGFloat.self, of: \.size.height) { height in
                    if let places { cache.drawn(height, expected: places.words.height) }
                }
                .frame(width: places?.words.width, height: places?.words.height, alignment: .topLeading)
                .offset(x: places?.words.minX ?? 0, y: places?.words.minY ?? 0)
                // Alone, it's as wide as it is, and its middle is where its lines have it.
                .alignmentGuide(.rowMiddle) { laid in
                    row.rules.middle(of: LaidOut(size: CGSize(width: laid.width, height: laid.height),
                                                 firstBaseline: laid[.firstTextBaseline], lastBaseline: laid[.lastTextBaseline]),
                                     tallest: row.tallest)
                }
            if let chips = row.chips, let frame = places?.chips {
                chips
                    .environment(\.offeredWidth, places?.chipsRoom)
                    .frame(width: frame.width, height: frame.height, alignment: .topLeading)
                    .offset(x: frame.minX, y: frame.minY)
            }
            if let quote = row.quote, let frame = places?.quote {
                quote
                    .frame(width: frame.width, height: frame.height, alignment: .leading)
                    .offset(x: frame.minX, y: frame.minY)
            }
        }
        .frame(width: places?.size.width, height: places?.size.height, alignment: .topLeading)
        .modifier(PlacedLines(places: places))
    } }

    /// Where the parts go; nil for words by themselves that go no further than they may, which need
    /// no measuring.
    private var places: BesideWordsLayout.Places? {
        let rules = row.rules, widest = min(rules.widest, rules.widestWords)
        if row.chips == nil, row.quote == nil, widest >= row.width ?? .infinity { return nil }
        let asked = BesideWordsLayout.Asked(width: row.width, widest: rules.widest, widestWords: rules.widestWords,
                                            isShared: rules.isShared, extra: row.extra, tallest: row.tallest)
        return cache.value(asked, showing: row.showing, scale: environment.displayScale) {
            let words = ViewMeasure(row.words, in: environment)
            let quote = row.quote.map { ViewMeasure($0, in: environment) }
            return rules.places(row.width, .init(words: words.laid, tallest: row.tallest, chips: row.chips.map(size(of:)),
                                                 extra: row.extra, quote: quote.map { quote in { quote.laid(in: $0).size } }))
        }
    }

    private func size(of chips: Chips) -> (CGFloat?) -> CGSize {
        if let chips = chips as? MeasuresItself { return { chips.size(in: $0, environment) } }
        let measure = ViewMeasure(chips, in: environment)
        return { measure.laid(in: $0).size }
    }

    /// Where the first line stands, and the middle of it all, once worked out.
    private struct PlacedLines: ViewModifier {
        let places: BesideWordsLayout.Places?

        func body(content: Content) -> some View {
            if let places {
                content
                    .alignmentGuide(.firstTextBaseline) { _ in places.baseline }
                    .alignmentGuide(.rowMiddle) { _ in places.middle }
            } else {
                content
            }
        }
    }
}

extension BesideWordsLayout {
    /// What decides where the parts go, besides what they show.
    struct Asked: Hashable {
        let width: CGFloat?
        let widest: CGFloat
        let widestWords: CGFloat
        let isShared: Bool
        let extra: CGFloat
        let tallest: CGFloat
    }
}

@available(macOS 13.0, *)
extension BesideWordsLayout: Layout {
    struct PartKey: LayoutValueKey {
        static let defaultValue = Part.words
    }

    /// The chips' extra, and the tallest words (`Parts`).
    struct ExtraWidth: LayoutValueKey {
        static let defaultValue: CGFloat = 0
    }

    struct Tallest: LayoutValueKey {
        static let defaultValue: CGFloat = BesideWordsLayout.tallest
    }

    func makeCache(subviews: Subviews) -> [CGFloat: Places] { [:] }

    private func places(_ proposal: ProposedViewSize, _ subviews: Subviews, _ cache: inout [CGFloat: Places]) -> Places {
        let key = proposal.width ?? -1
        if let known = cache[key] { return known }
        guard let words = subviews.first(where: { $0[PartKey.self] == .words }) else { return Places() }
        let chips = subviews.first { $0[PartKey.self] == .chips }
        let quote = subviews.first { $0[PartKey.self] == .quote }
        func size(of part: LayoutSubview) -> (CGFloat?) -> CGSize {
            { part.sizeThatFits(ProposedViewSize(width: $0, height: nil)) }
        }
        let places = places(proposal.width, Parts(
            words: { width in
                let laid = words.dimensions(in: ProposedViewSize(width: width, height: nil))
                return LaidOut(size: CGSize(width: laid.width, height: laid.height),
                               firstBaseline: laid[.firstTextBaseline], lastBaseline: laid[.lastTextBaseline])
            },
            tallest: words[Tallest.self], chips: chips.map(size(of:)), extra: chips?[ExtraWidth.self] ?? 0,
            quote: quote.map(size(of:))))
        cache[key] = places
        return places
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: Places]) -> CGSize {
        places(proposal, subviews, &cache).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout [CGFloat: Places]) {
        let places = places(proposal, subviews, &cache)
        for subview in subviews {
            let frame = switch subview[PartKey.self] {
            case .words: places.words
            case .chips: places.chips ?? .zero
            case .quote: places.quote ?? .zero
            }
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    /// Where the words' first line stands, and the name and the time.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout [CGFloat: Places]) -> CGFloat? {
        switch guide {
        case .firstTextBaseline: bounds.minY + places(proposal, subviews, &cache).baseline
        case .rowMiddle: bounds.minY + places(proposal, subviews, &cache).middle
        default: nil
        }
    }
}

extension VerticalAlignment {
    private enum RowMiddle: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }

    /// The middle of a row of the IRC layout, whatever is said on it: its name, its time and its read
    /// receipts are centred there (`BesideWordsLayout`).
    static let rowMiddle = VerticalAlignment(RowMiddle.self)
}

/// What a message answers, beside its words: an arrow and the name, in that person's colour, and a
/// line of what they said, or the picture they sent, small. Pointed at, the picture shows larger;
/// clicked, the conversation goes to that message.
struct ReplyAside: View {
    let reply: ReplyPreview
    let media: MediaLoader
    /// Hidden on this Mac: named, not shown.
    var isPictureHidden = false
    /// True while older history is being loaded to find the message.
    var isSearching = false
    let action: () -> Void
    @State private var isHovering = false
    @State private var picture: NSImage?
    @State private var peek = PicturePeek()
    @Environment(\.nameColorRoom) private var room

    /// The quoted picture as it's drawn here.
    static let pictureSize = CGSize(width: 26, height: 18)
    private static let spacing: CGFloat = 5

    /// The least it's drawn in: a picture and its sender's name in full, or as little as words are
    /// cut to.
    static func leastWidth(for reply: ReplyPreview, isPictureHidden: Bool) -> CGFloat {
        guard reply.image != nil, !isPictureHidden else { return BesideWordsLayout.shortestQuote }
        let name = ("↩\u{FE0E} " + reply.senderName) as NSString
        let width = name.size(withAttributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold)]).width
        return min(ceil(width) + spacing + pictureSize.width + 2, BesideWordsLayout.shortestQuote)
    }

    private var image: ImageAttachment? { isPictureHidden || reply.state != .ready ? nil : reply.image }

    /// What there is of the picture: a copy just for this, or the conversation's own.
    private var shown: NSImage? { image.flatMap { picture ?? media.cachedDisplayImage(for: $0) } }

    var body: some View { WithPerceptionTracking {
        Button {
            peek.hide()
            action()
        } label: {
            HStack(spacing: Self.spacing) {
                if isSearching { ProgressView().controlSize(.mini) }
                if reply.state == .ready {
                    (Text("↩\u{FE0E} ") + Text(reply.senderName).fontWeight(.semibold))
                        .foregroundStyle(reply.tint(inRoom: room))
                        .lineLimit(1)
                        .layoutPriority(1)
                }
                if let shown {
                    thumbnail(shown)
                } else {
                    if reply.state == .ready, let icon = reply.icon { Image(systemName: icon) }
                    Text(reply.state == .ready ? reply.text : reply.placeholder)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)
            .frame(height: Self.pictureSize.height)
            .background {
                if isHovering, reply.state == .ready {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(Color.primary.opacity(0.07))
                        .padding(.horizontal, -4)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reply.state != .ready)
        .onHoverInFrontWindow { hovering in
            isHovering = hovering
            if hovering, let image, let shown { peek.show(image, meanwhile: shown, media: media) } else { peek.hide() }
        }
        .background { PeekAnchor(peek: peek) }
        .onDisappear { peek.hide() }
        // All of it, as here it can be cut short.
        .help(reply.state == .ready && shown == nil ? reply.text : "")
        .accessibilityLabel(reply.state == .ready ? "In reply to \(reply.senderName): \(reply.text)" : reply.placeholder)
        .accessibilityHint(reply.state == .ready ? "Goes to that message" : "")
        .task(id: image?.media.url) {
            picture = nil
            guard let image, media.cachedDisplayImage(for: image) == nil,
                  case .shown(let loaded) = await media.displayImage(for: image, side: 128, isLocal: false) else { return }
            picture = loaded
        }
    } }

    private func thumbnail(_ picture: NSImage) -> some View {
        let shape = RoundedRectangle(cornerRadius: image?.isSticker == true ? 0 : 4, style: .continuous)
        return Image(nsImage: picture)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: image?.isSticker == true ? .fit : .fill)
            .frame(width: Self.pictureSize.width, height: Self.pictureSize.height)
            .clipShape(shape)
            .overlay { if image?.isSticker != true { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5) } }
    }
}

/// Shows a quoted picture larger under its small copy, while that's pointed at. In a window of its
/// own that takes no clicks and no keyboard: in the conversation, the rows under it would cover it.
@MainActor
final class PicturePeek {
    /// The largest it's shown, either way.
    private static let largest = CGSize(width: 260, height: 220)
    private static let border: CGFloat = 5

    fileprivate weak var anchor: NSView?
    private var panel: NSPanel?
    private var showing: Task<Void, Never>?
    private var scrolling: NSObjectProtocol?

    /// - Parameter meanwhile: what there is of it, until a sharp copy has loaded.
    func show(_ image: ImageAttachment, meanwhile: NSImage, media: MediaLoader) {
        hide()
        showing = Task { [weak self] in
            // Not on the way past.
            try? await Task.sleep(milliseconds: 180)
            guard !Task.isCancelled, let self else { return }
            let size = Self.size(of: ImageShapes.corrected(for: image) ?? image.pixelSize ?? meanwhile.size)
            self.open(meanwhile, size: size, isSticker: image.isSticker)
            let side = Int(max(size.width, size.height) * (self.anchor?.window?.backingScaleFactor ?? 2))
            guard case .shown(let sharp) = await media.displayImage(for: image, side: side, isLocal: false),
                  !Task.isCancelled else { return }
            self.draw(sharp, size: size, isSticker: image.isSticker)
        }
    }

    func hide() {
        showing?.cancel()
        showing = nil
        if let scrolling { NotificationCenter.default.removeObserver(scrolling) }
        scrolling = nil
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        self.panel = nil
    }

    /// In its own shape, no larger than `largest`, nor than it is.
    static func size(of picture: CGSize) -> CGSize {
        guard picture.width > 0, picture.height > 0 else { return CGSize(width: 180, height: 135) }
        let scale = min(largest.width / picture.width, largest.height / picture.height, 1)
        return CGSize(width: max(40, (picture.width * scale).rounded()), height: max(40, (picture.height * scale).rounded()))
    }

    /// Where the panel goes, on the screen: under the small copy, their right edges in line; over
    /// it where the screen ends first.
    static func frame(under small: CGRect, size: CGSize, on screen: CGRect) -> CGRect {
        var frame = CGRect(x: small.maxX - size.width, y: small.minY - 4 - size.height, width: size.width, height: size.height)
        if frame.minY < screen.minY { frame.origin.y = small.maxY + 4 }
        frame.origin.x = min(max(frame.minX, screen.minX + 4), screen.maxX - 4 - size.width)
        return frame
    }

    private func open(_ picture: NSImage, size: CGSize, isSticker: Bool) {
        guard let anchor, let window = anchor.window, window.isVisible else { return }
        let small = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let outer = CGSize(width: size.width + 2 * Self.border, height: size.height + 2 * Self.border)
        let frame = Self.frame(under: small, size: outer, on: (window.screen ?? NSScreen.main)?.visibleFrame ?? small)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        // Gone with the pointer, and as another window or app comes to the front (`onHoverInFrontWindow`).
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.appearance = window.effectiveAppearance
        panel.setAccessibilityElement(false)
        self.panel = panel
        draw(picture, size: size, isSticker: isSticker)
        window.addChildWindow(panel, ordered: .above)
        // It stays where it is on the screen: gone as the small copy moves from under the pointer.
        guard let clip = anchor.enclosingScrollView?.contentView else { return }
        scrolling = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.hide() }
        }
    }

    private func draw(_ picture: NSImage, size: CGSize, isSticker: Bool) {
        panel?.contentView = NSHostingView(rootView: PeekCard(picture: picture, size: size, isSticker: isSticker, border: Self.border))
        panel?.invalidateShadow()
    }
}

private struct PeekCard: View {
    let picture: NSImage
    let size: CGSize
    let isSticker: Bool
    let border: CGFloat

    var body: some View { WithPerceptionTracking {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Image(nsImage: picture)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: isSticker ? .fit : .fill)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .padding(border)
            .background(Color(nsColor: .windowBackgroundColor), in: shape)
            .overlay { shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 0.5) }
            .accessibilityHidden(true)
    } }
}

/// Tells a peek where on the screen its small copy is.
private struct PeekAnchor: NSViewRepresentable {
    let peek: PicturePeek

    func makeNSView(context: Context) -> NSView {
        let view = Anchor()
        view.peek = peek
        peek.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { peek.anchor = view }

    private final class Anchor: NSView {
        weak var peek: PicturePeek?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { peek?.hide() }
        }
    }
}
