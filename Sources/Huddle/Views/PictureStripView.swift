import Perception
import SwiftUI

/// Which part of a picture's message a view of it draws, where it's in a burst (`PictureStripView`).
enum StripPiece: Equatable {
    /// What the first picture is a reply to, above the strip with the hover actions, or beside it in
    /// the IRC layout, where there's room.
    case quote(isBeside: Bool)
    /// What was said with the first picture, under the strip.
    case caption
    /// The picture, this large; with the hover actions, unless the quote above has them.
    case picture(CGSize, hasActions: Bool)
}

/// The pictures of a burst side by side (`PictureStrip`), with what was said with the first. Each is
/// a message of its own, with its reactions and its thread on it, and its own hover actions.
struct PictureStripView: View {
    let burst: PictureBurst
    let timeline: RoomTimeline
    let media: MediaLoader
    let actions: MessageActions
    let highlightedRow: String?
    let editingRow: String?
    let searchingFor: String?
    let receipts: Namespace.ID
    /// The widest it can be, and the room there is for it and what it answers beside it.
    let width: CGFloat
    let room: CGFloat

    @Environment(\.messageLayout) private var layout
    @Environment(\.messageHover) private var hover
    @Environment(\.messageOpenings) private var openings
    @Environment(\.rowOpening) private var rowOpening
    @Environment(\.picturePlaces) private var places
    @Environment(\.rowOffer) private var rowOffer
    @Environment(\.ircNameWidth) private var nameWidth
    @Environment(\.ircOwnNameWidth) private var ownNameWidth
    /// Counts the pictures found to be of another shape than their sender said.
    @State private var reshaped = 0

    /// Yours, in bubbles and in the IRC layout, keep to the right.
    private var endsAtRight: Bool {
        guard let first = burst.messages.first else { return false }
        return switch layout {
        case .modern: false
        case .bubbles: first.isOwn
        case .irc: timeline.isAtRight(first)
        }
    }

    var body: some View { WithPerceptionTracking {
        let opened = openings.row(burst.id)
        // Read here, so that a picture found to be of another shape has the strip laid out again.
        let _ = reshaped
        let strip = PictureStrip(burst.messages.map(Self.size), width: width, showsAll: opened.showsAllPictures,
                                 endsAtRight: endsAtRight)
        let shown = Array(zip(burst.rows, strip.frames).enumerated())
        let first = burst.messages.first
        // What it's a reply to, and its caption, are where one picture has them.
        let above = first?.replyTo != nil
        let under = first.map(Self.hasCaption) ?? false
        let isBeside = Self.quoteFits(beside: strip.size, in: room, layout: layout, answering: first?.replyTo, in: timeline)
        let _ = places?.expect((above ? [.init(id: "above", member: burst.id)] : [])
            + shown.map { index, item in
                .init(id: item.0.id, member: strip.more > 0 && index == shown.count - 1 ? nil : item.0.id)
            }
            + (under ? [.init(id: "under", member: MessageHoverState.wordsID(of: burst.id))] : []), of: burst.id)
        let pointedAt = burst.rows.first { hover.row($0.id).isActive }?.id
        let pictures = VStack(alignment: endsAtRight ? .trailing : .leading, spacing: 3) {
            if above, !isBeside {
                // Under the pictures, whose actions go over it.
                piece(burst.rows[0], .quote(isBeside: false), id: "above")
            }
            ZStack(alignment: .topLeading) {
                ForEach(shown, id: \.element.0.id) { index, item in WithPerceptionTracking {
                    let (row, frame) = item
                    Group {
                        if strip.more > 0, index == shown.count - 1 {
                            MorePicturesTile(message: row.message, count: strip.more, size: frame.size, media: media,
                                             isHidden: row.eventID.map(timeline.hiddenMedia.contains) ?? false) {
                                rowOpening?.willChange(burst.id, true)
                                opened.showsAllPictures = true
                            }
                            .modifier(PiecePlace(places: places, id: row.id))
                        } else {
                            piece(row, .picture(frame.size, hasActions: !(above && !isBeside && index == 0)))
                        }
                    }
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .zIndex(row.id == pointedAt ? 1 : 0)
                } }
            }
            .frame(width: strip.size.width, height: strip.size.height, alignment: .topLeading)
            .modifier(StripPlace(layout: layout, isOwn: endsAtRight, lastRow: under ? nil : strip.lastRow))
            if under {
                piece(burst.rows[0], .caption, id: "under", endsRun: burst.messages.last?.endsRun)
                    // Its actions go over the pictures.
                    .zIndex(1)
            }
        }
        // The IRC layout: the name and the time halfway down.
        .alignmentGuide(.rowMiddle) { min($0.height, BesideWordsLayout.tallest) / 2 }
        Group {
            if isBeside {
                BesideWords(rules: BesideWordsLayout(isWords: false, endsAtRight: endsAtRight), width: rowRoom,
                            showing: [AnyHashable(Shown(burst)), AnyHashable(width), AnyHashable(opened.showsAllPictures),
                                      AnyHashable(reshaped), AnyHashable(searchingFor)],
                            words: pictures, chips: EmptyView?.none,
                            quote: piece(burst.rows[0], .quote(isBeside: true), id: "above"))
            } else {
                pictures
            }
        }
        // Gone to, a picture past those showing is shown, with the rest.
        .onChanged(of: highlightedRow, initial: true) { _, wanted in
            guard let wanted, strip.more > 0, !shown.dropLast().contains(where: { $0.element.0.id == wanted }) else { return }
            opened.showsAllPictures = true
        }
    } }

    /// The room there is for them on their row (`BesideWords.width`), which yours may be beside them on.
    private var rowRoom: CGFloat? {
        switch rowOffer {
        case .whole: room
        case .ideal: nil
        case .least: 0
        case .part(let width): max(0, width - IRCColumns.words(names: endsAtRight ? ownNameWidth : nameWidth))
        }
    }

    /// The IRC layout: whether there's room beside the pictures for what they answer.
    static func quoteFits(beside strip: CGSize, in width: CGFloat, layout: MessageLayout, answering reply: ReplyPreview?,
                          in timeline: RoomTimeline) -> Bool {
        guard layout == .irc, let reply else { return false }
        let least = ReplyAside.leastWidth(for: reply, isPictureHidden: timeline.hiddenMedia.contains(reply.eventID))
        return strip.width + BesideWordsLayout.gap + least <= width
    }

    /// - Parameter endsRun: whether someone's run ends with the strip, for what goes under it: its
    ///   bubble has the tail then.
    @ViewBuilder private func piece(_ row: TimelineRow, _ piece: StripPiece, id: String? = nil, endsRun: Bool? = nil) -> some View {
        // Always a message, as a burst has only those.
        if let message = row.message.map({ message in
            var message = message
            message.endsRun = endsRun ?? message.endsRun
            return message
        }) {
            MessageView(rowID: row.id, message: message, timeline: timeline, media: media, actions: actions,
                        isHighlighted: row.id == highlightedRow, isBeingEdited: row.id == editingRow,
                        searchingFor: searchingFor, receipts: receipts, piece: piece,
                        pictureReshaped: { reshaped += 1 })
                .modifier(PiecePlace(places: places, id: id ?? row.id))
        }
    }

    /// The space around the pictures themselves, as each layout has it around one.
    private struct StripPlace: ViewModifier {
        let layout: MessageLayout
        let isOwn: Bool
        /// The last row, for the read receipts to go beside its last picture in bubbles; nil where
        /// they go beside the caption under it.
        let lastRow: CGRect?

        func body(content: Content) -> some View { WithPerceptionTracking {
            switch layout {
            case .modern, .irc:
                Group {
                    if lastRow != nil {
                        // The read receipts end with the pictures, as with one.
                        content.alignmentGuide(.receiptLine) { $0[.bottom] - ReceiptView.face / 2 }
                    } else {
                        content
                    }
                }
                .padding(.vertical, 3)
            case .bubbles:
                Group {
                    if let lastRow {
                        content
                            .alignmentGuide(.lastBubbleLeading) { _ in lastRow.minX }
                            .alignmentGuide(.lastBubbleTrailing) { _ in lastRow.maxX }
                    } else {
                        content
                    }
                }
                .padding(isOwn ? .trailing : .leading, Bubble.tailWidth)
            }
        } }
    }

    private static func hasCaption(_ message: MessageRow) -> Bool {
        guard case .image(let image) = message.body else { return false }
        return image.caption != nil
    }

    /// A picture's size as it would be by itself, in the shape it's known to have.
    static func size(_ message: MessageRow) -> CGSize {
        guard case .image(let image) = message.body else { return .zero }
        return image.displaySize(for: ImageShapes.corrected(for: image) ?? image.pixelSize)
    }
}

/// The pictures someone sent one after another, where a message of theirs would be: with the
/// sender's picture and name where they start to talk, or the time and the name before them, or on
/// the side bubbles are on.
struct PicturesRow: View, Equatable {
    /// As `TimelineRowView` has it: the closures always do the same.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.burst == rhs.burst && lhs.highlightedRow == rhs.highlightedRow && lhs.editingRow == rhs.editingRow
            && lhs.searchingFor == rhs.searchingFor && lhs.receipts == rhs.receipts
            && lhs.timeline === rhs.timeline && lhs.media === rhs.media && lhs.endsRow == rhs.endsRow
            && (lhs.actions.openThread == nil) == (rhs.actions.openThread == nil)
    }

    let burst: PictureBurst
    let timeline: RoomTimeline
    let media: MediaLoader
    let actions: MessageActions
    /// The picture lit up after a jump to it, if it's one of these.
    let highlightedRow: String?
    /// The message whose caption is being edited, if it's one of these.
    let editingRow: String?
    let searchingFor: String?
    let receipts: Namespace.ID
    /// Whether the row ends with them: not with yours beside them, in the IRC layout (`IRCLine`).
    var endsRow = true

    @Environment(\.messageLayout) private var layout
    @Environment(\.messageHover) private var hover
    @Environment(\.ircNameWidth) private var nameWidth
    @Environment(\.ircOwnNameWidth) private var ownNameWidth
    @Environment(\.timelineWidth) private var timelineWidth
    @Environment(\.receiptPlacement) private var receiptPlacement

    var body: some View { WithPerceptionTracking {
        // Always there: a burst is never empty.
        if let first = burst.messages.first, let last = burst.messages.last {
            let _ = receiptPlacement?.layout = layout
            let _ = endsRow ? receiptPlacement?.message = burst.id : nil
            Group {
                switch layout {
                case .modern:
                    ModernRow(message: first, timeline: timeline, media: media) { strip(first) }
                case .irc:
                    let pointedAt = burst.rows.first { hover.row($0.id).isActive }
                    IRCRow(message: first, date: (pointedAt ?? burst.rows[0]).messageDate ?? first.date,
                           timeline: timeline, media: media) { strip(first) }
                case .bubbles:
                    let showsSender = MessageView.bubbleShowsSender(first, in: timeline)
                    BubbleRow(first: first, last: last, showsSender: showsSender, timeline: timeline, media: media) {
                        strip(first)
                            .widthCap(MessageLayoutWidths.bubble(in: messagesWidth, showsSender: showsSender))
                            .overlay(alignment: Alignment(horizontal: first.isOwn ? .lastBubbleLeading : .lastBubbleTrailing,
                                                          vertical: .receiptLine)) {
                                receiptMarks.modifier(BesideBubble())
                            }
                    }
                }
            }
            .modifier(MessageRowSpace(layout: layout, startsRun: first.showsHeader,
                                      gutter: endsRow ? MessageLayoutWidths.gutter(layout, isOneToOne: timeline.isOneToOne) : 0))
            .overlay(alignment: Alignment(horizontal: .trailing, vertical: layout == .irc ? .rowMiddle : .receiptLine)) {
                if layout != .bubbles, endsRow { receiptMarks.levelWithLastLine() }
            }
        }
    } }

    /// The conversation's width, but for a scroll bar that's always there.
    private var messagesWidth: CGFloat { TimelineView.messagesWidth(in: timelineWidth) }

    private func strip(_ first: MessageRow) -> some View {
        func width(isWhole: Bool) -> CGFloat {
            MessageLayoutWidths.strip(in: messagesWidth, layout: layout,
                                      side: timeline.ircSide(of: first, names: nameWidth, ownNames: ownNameWidth),
                                      showsSender: MessageView.bubbleShowsSender(first, in: timeline),
                                      isOneToOne: timeline.isOneToOne, isWhole: isWhole)
        }
        return PictureStripView(burst: burst, timeline: timeline, media: media, actions: actions, highlightedRow: highlightedRow,
                                editingRow: editingRow, searchingFor: searchingFor, receipts: receipts,
                                width: width(isWhole: false), room: width(isWhole: true))
    }

    private var receiptMarks: some View {
        RowReceipts(id: burst.id, rowID: burst.id, message: burst.receiptMessage, layout: layout, media: media, space: receipts)
    }

    /// A guess at its height, for the table (`TimelineView.estimatedHeight`).
    static func estimatedHeight(of burst: PictureBurst, layout: MessageLayout, width: CGFloat, names: CGFloat,
                                ownNames: CGFloat, in timeline: RoomTimeline) -> CGFloat {
        guard let first = burst.messages.first else { return 0 }
        let side = timeline.ircSide(of: first, names: names, ownNames: ownNames)
        let showsSender = MessageView.bubbleShowsSender(first, in: timeline)
        let room = MessageLayoutWidths.strip(in: width, layout: layout, side: side, showsSender: showsSender,
                                             isOneToOne: timeline.isOneToOne, isWhole: true)
        let stripWidth = MessageLayoutWidths.strip(in: width, layout: layout, side: side, showsSender: showsSender,
                                                   isOneToOne: timeline.isOneToOne)
        let strip = PictureStrip(burst.messages.map(PictureStripView.size), width: stripWidth)
        var height = strip.size.height + MessageRowSpace.top(layout, startsRun: first.showsHeader) + MessageRowSpace.bottom(layout)
        if case .image(let image) = first.body, let caption = image.caption {
            let words = MessageLayoutWidths.content(in: width, layout: layout, names: side.names, showsSender: showsSender,
                                                    isOneToOne: timeline.isOneToOne)
            height += max(1, ceil(CGFloat(caption.count) * 6.8 / words)) * 16 + (layout == .bubbles ? 16 : 3)
        }
        if let reply = first.replyTo,
           !PictureStripView.quoteFits(beside: strip.size, in: room, layout: layout, answering: reply, in: timeline) {
            height += layout == .irc ? 24 : 40
        }
        switch layout {
        case .modern: height += 6 + (first.showsHeader ? 19 : 0)
        case .irc: height += 6
        case .bubbles: height += (first.startsAfterPause ? 30 : 0) + (first.showsHeader && showsSender ? 17 : 0)
        }
        return height
    }
}

/// The read receipts of messages on one row, or the last one's ticks, as `MessageView.receiptMarks`
/// has a message's: laid out here, drawn by the table.
struct RowReceipts: View {
    /// The row's, in the table, and the message they're at the end of.
    let id: String
    let rowID: String
    let message: MessageRow?
    /// The layout this is of: what's laid out in another isn't noted.
    let layout: MessageLayout
    let media: MediaLoader
    let space: Namespace.ID
    @Environment(\.receiptPlacement) private var receiptPlacement

    var body: some View { WithPerceptionTracking {
        if let message {
            if let receiptPlacement {
                ReceiptView(message: message, media: media, space: space)
                    .mask { Color.clear }
                    .allowsHitTesting(false)
                    .compatOnGeometryChange(for: CGRect.self, of: { [id, rowID, layout] proxy in
                        let frame = proxy.frame(in: .named(ConversationCell.space))
                        receiptPlacement.note(id, frame, of: rowID, in: layout)
                        return frame
                    }) { _ in }
            } else {
                ReceiptView(message: message, media: media, space: space)
            }
        }
    } }
}

/// The last picture showing of a long burst, dimmed, and how many are behind it, itself among
/// them; clicked, they all show.
private struct MorePicturesTile: View {
    let message: MessageRow?
    let count: Int
    let size: CGSize
    let media: MediaLoader
    let isHidden: Bool
    let showAll: () -> Void
    @State private var isHovering = false

    var body: some View { WithPerceptionTracking {
        Button(action: showAll) {
            ZStack {
                if case .image(let image)? = message?.body {
                    ImageMessageView(image: image, media: media, sendState: nil, localPreview: message?.localPreview,
                                     open: { _ in }, isHidden: isHidden, frame: size)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                Color.black.opacity(isHovering ? 0.4 : 0.52)
                Text("+\(count)")
                    .font(.system(size: size.width < 60 ? 15 : 20, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: min(10, min(size.width, size.height) * 0.18), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        .help("Show \(count) more pictures")
        .accessibilityLabel("Show \(count) more pictures")
    } }
}

/// A message's reactions, in as many rows as they need in the width given.
struct ChipRows: View, MeasuresItself {
    static let rowHeight: CGFloat = 20
    static let spacing: CGFloat = 3

    struct Chip: Identifiable {
        let id: String
        /// What decides how wide it is, for its width to be worked out once (macOS 12).
        let widthKey: String
        /// Whether it's there only while the picture is pointed at: it's shown where there's room for
        /// it after the others, so that they stay put.
        var isExtra = false
        let view: AnyView

        init(_ id: String, width widthKey: String, isExtra: Bool = false, @ViewBuilder _ view: () -> some View) {
            self.id = id
            self.widthKey = widthKey
            self.isExtra = isExtra
            self.view = AnyView(view())
        }
    }

    let chips: [Chip]
    /// Yours, in the IRC layout: each row ends where the words start, an extra before the rest.
    var endsAtRight = false
    @Environment(\.self) private var environment

    init(endsAtRight: Bool = false, _ chips: [Chip]) {
        self.chips = chips
        self.endsAtRight = endsAtRight
    }

    var body: some View { WithPerceptionTracking {
        if #available(macOS 13.0, *), !MeasuredLayout.isNeeded {
            ChipRowsLayout(endsAtRight: endsAtRight) {
                ForEach(chips) { chip in chip.view.layoutValue(key: ChipRowsLayout.IsExtra.self, value: chip.isExtra) }
            }
        } else {
            let laid = laid(in: environment.offeredWidth, environment)
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(chips, laid.places)), id: \.0.id) { chip, place in
                    if let place { chip.view.fixedSize().offset(x: place.x, y: place.y) }
                }
            }
            .frame(width: laid.size.width, height: laid.size.height, alignment: .topLeading)
        }
    } }

    // MARK: Measured (macOS 12)

    /// Every width worked out so far, by what decides it and the display's scale.
    private static var widths: [String: CGFloat] = [:]

    private func laid(in width: CGFloat?, _ environment: EnvironmentValues) -> (places: [CGPoint?], size: CGSize) {
        let views = chips.map { chip in
            let key = "\(chip.widthKey) \(environment.displayScale)"
            let width = Self.widths[key] ?? ViewMeasure(chip.view, in: environment).laid(in: nil).size.width
            if Self.widths.count > 2_000 { Self.widths = [:] }
            Self.widths[key] = width
            return (width: width, isExtra: chip.isExtra)
        }
        return Self.placed(views, width: width ?? .infinity, endsAtRight: endsAtRight)
    }

    func size(in width: CGFloat?, _ environment: EnvironmentValues) -> CGSize { laid(in: width, environment).size }

    static func placed(_ views: [(width: CGFloat, isExtra: Bool)], width: CGFloat, endsAtRight: Bool) -> (places: [CGPoint?], size: CGSize) {
        let laid = places(views, width: width)
        return endsAtRight ? (fromRight(laid.places, views, width: laid.size.width), laid.size) : laid
    }

    /// Where each goes; nil for an extra there's no room for.
    static func places(_ views: [(width: CGFloat, isExtra: Bool)], width: CGFloat) -> (places: [CGPoint?], size: CGSize) {
        var x: CGFloat = 0, y: CGFloat = 0, widest: CGFloat = 0
        let places = views.map { view -> CGPoint? in
            if x > 0, x + view.width > width {
                if view.isExtra { return nil }
                x = 0
                y += rowHeight + spacing
            }
            defer { x += view.width + spacing }
            widest = max(widest, x + view.width)
            return CGPoint(x: x, y: y)
        }
        return (places, CGSize(width: widest, height: y + rowHeight))
    }

    /// The same places from the other end, in each row the same order, but for an extra, which
    /// comes first.
    static func fromRight(_ places: [CGPoint?], _ views: [(width: CGFloat, isExtra: Bool)], width: CGFloat) -> [CGPoint?] {
        places.map { place in
            guard let place else { return nil }
            let row = zip(places, views).filter { $0.0?.y == place.y }
            // How far the row's own chips reach, from its start.
            let end = row.filter { !$0.1.isExtra }.compactMap { chip in chip.0.map { $0.x + chip.1.width } }.max() ?? 0
            // An extra comes after them all, a gap between: as far before them as it was after.
            return CGPoint(x: place.x < end ? width - end + place.x : width - place.x - (row.last?.1.width ?? 0), y: place.y)
        }
    }

}

@available(macOS 13.0, *)
struct ChipRowsLayout: Layout {
    var endsAtRight = false

    /// `ChipRows.Chip.isExtra`.
    struct IsExtra: LayoutValueKey {
        static let defaultValue = false
    }

    private func places(_ subviews: Subviews, _ proposal: ProposedViewSize) -> (places: [CGPoint?], size: CGSize) {
        let views = subviews.map { (width: $0.sizeThatFits(.unspecified).width, isExtra: $0[IsExtra.self]) }
        return ChipRows.placed(views, width: proposal.width ?? .infinity, endsAtRight: endsAtRight)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        places(subviews, proposal).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, place) in zip(subviews, places(subviews, proposal).places) {
            // One that isn't to show has to go somewhere too.
            subview.place(at: place.map { CGPoint(x: bounds.minX + $0.x, y: bounds.minY + $0.y) } ?? CGPoint(x: -10_000, y: -10_000),
                          proposal: .unspecified)
        }
    }
}

/// The hover actions right above the picture they're for, over its end where it's wider than they
/// are and else from its start on: up from the picture is always on to them, where the row's edge
/// would have the pointer cross the pictures after it. Moved in where they'd run past the row's
/// end (`room`, from the picture's start).
struct ActionsAbove<Actions: View>: View {
    let room: CGFloat
    /// How far below the message's top their foot is: just inside it, so the pointer goes from one
    /// to the other.
    var foot: CGFloat = 2
    @ViewBuilder let actions: Actions

    var body: some View { WithPerceptionTracking {
        if #available(macOS 13.0, *), !MeasuredLayout.isNeeded {
            ActionsAboveLayout(room: room, foot: foot) { actions }
        } else {
            GeometryReader { [room, foot] message in WithPerceptionTracking {
                ZStack(alignment: .topLeading) {
                    // The message's corner, which they're placed from.
                    Color.clear.frame(width: 1, height: 1)
                    actions
                        // Standing on the message's top. Not by a guide of their own: macOS 12 has
                        // one for the top edge count only among these, not where they all go.
                        .frame(height: 0, alignment: .bottom)
                        .offset(y: foot)
                        .alignmentGuide(.leading) { -ActionsAbovePlace.x(message: message.size.width, actions: $0.width, room: room) }
                }
                .frame(width: 1, height: 1, alignment: .topLeading)
            } }
        }
    } }
}

enum ActionsAbovePlace {
    static func x(message: CGFloat, actions: CGFloat, room: CGFloat) -> CGFloat {
        min(max(0, message - actions), room - actions)
    }
}

@available(macOS 13.0, *)
private struct ActionsAboveLayout: Layout {
    let room: CGFloat
    let foot: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            subview.place(at: CGPoint(x: bounds.minX + ActionsAbovePlace.x(message: bounds.width, actions: size.width, room: room),
                                      y: bounds.minY + foot - size.height), proposal: ProposedViewSize(size))
        }
    }
}

// MARK: - Where each picture is

/// Where the pictures of a burst are in its row, or yours beside another's message, for telling
/// which one the pointer is on: one for each row view of the conversation's table, as `ReceiptPlacement` is, and noted as that is, in layout.
final class PicturePlaces: @unchecked Sendable {
    /// A part of the burst, and the message it's of; nil for one that's none's (the "+5" tile).
    struct Piece: Equatable {
        let id: String
        let member: String?
    }

    /// What the row shows now: a burst it showed before, on its way out, isn't noted
    /// (`ReceiptPlacement.item`).
    var item: String?
    private var burstID: String?
    private var pieces: [Piece] = []
    /// Yours beside what the row shows first, in the IRC layout (`IRCLine`), and the row's own ID.
    private var answers: (of: String, ids: [String]) = ("", [])
    private var frames: [String: CGRect] = [:]
    /// Told soon after they move, once the layout is done.
    var changed: @MainActor () -> Void = {}
    private var isPending = false

    /// What the burst being drawn has in it.
    func expect(_ pieces: [Piece], of burstID: String) {
        guard burstID == item else { return }
        if self.burstID != burstID { frames = [:] }
        self.burstID = burstID
        self.pieces = pieces
    }

    /// What there is of yours beside what the row shows first.
    func expect(answers: [String], of rowID: String) {
        guard rowID == item else { return }
        self.answers = (rowID, answers)
    }

    func note(_ id: String, _ frame: CGRect) {
        guard frames[id] != frame else { return }
        frames[id] = frame
        guard !isPending else { return }
        isPending = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                self.isPending = false
                self.changed()
            }
        }
    }

    /// Which of yours a point of the row's is on, if any: the rest of the row is what it shows first's.
    func answer(at point: CGPoint, of rowID: String) -> String? {
        guard answers.of == rowID else { return nil }
        return answers.ids.first { frames[$0]?.insetBy(dx: -8, dy: 0).contains(point) == true }
    }

    /// The message at a point of the row's, once the burst has been laid out: nil on the "+5" tile,
    /// and beside the pictures, as a click there is on none. `burst.id` until it's known.
    func member(at point: CGPoint, in burst: PictureBurst) -> String? {
        guard burstID == burst.id else { return burst.id }
        let placed = pieces.compactMap { piece in frames[piece.id].map { (piece.member, $0) } }
        guard !placed.isEmpty else { return burst.id }
        return Self.nearest(to: point, among: placed)
    }

    /// The one at the point, or as far beside it as pictures are apart.
    static func nearest(to point: CGPoint, among pieces: [(member: String?, frame: CGRect)]) -> String? {
        func distance(_ frame: CGRect) -> (CGFloat, CGFloat) {
            (max(frame.minY - point.y, 0, point.y - frame.maxY), max(frame.minX - point.x, 0, point.x - frame.maxX))
        }
        guard let nearest = pieces.min(by: { distance($0.frame) < distance($1.frame) }),
              distance(nearest.frame).1 <= PictureStrip.spacing else { return nil }
        return nearest.member
    }

    /// Where a message is in the row: all of it, a picture and its caption.
    func frame(of member: String, in rowID: String) -> CGRect? {
        if answers.of == rowID, answers.ids.contains(member) { return frames[member] }
        guard burstID == rowID else { return nil }
        return pieces.filter { $0.member == member }.compactMap { frames[$0.id] }.reduce(nil) { $0?.union($1) ?? $1 }
    }
}

/// Notes where a piece of a row is (`PicturePlaces`), as each layout works it out.
struct PiecePlace: ViewModifier {
    let places: PicturePlaces?
    let id: String

    func body(content: Content) -> some View { WithPerceptionTracking {
        content.compatOnGeometryChange(for: CGRect.self, of: { [places, id] proxy in
            let frame = proxy.frame(in: .named(ConversationCell.space))
            places?.note(id, frame)
            return frame
        }) { _ in }
    } }
}

extension EnvironmentValues {
    /// Set in the conversation's table (`PicturePlaces`).
    @Entry var picturePlaces: PicturePlaces? = nil
}
