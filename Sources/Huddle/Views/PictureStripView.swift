import SwiftUI

/// Which part of a picture's message a view of it draws, where it's in a burst (`PictureStripView`).
enum StripPiece: Equatable {
    /// What the first picture is a reply to, above the strip with the hover actions, or at the
    /// right end of its line in the IRC layout, where there's room.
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
    /// The widest it can be.
    let width: CGFloat

    @Environment(\.messageLayout) private var layout
    @Environment(\.messageHover) private var hover
    @Environment(\.messageOpenings) private var openings
    @Environment(\.picturePlaces) private var places
    /// Counts the pictures found to be of another shape than their sender said.
    @State private var reshaped = 0

    /// Yours, in bubbles, keep to the right.
    private var endsAtRight: Bool { layout == .bubbles && burst.messages.first?.isOwn == true }

    var body: some View {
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
        let isBeside = Self.quoteFits(beside: strip.size, in: width, layout: layout, answering: first?.replyTo, in: timeline)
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
            FramesLayout(frames: strip.frames, size: strip.size) {
                ForEach(shown, id: \.element.0.id) { index, item in
                    let (row, frame) = item
                    if strip.more > 0, index == shown.count - 1 {
                        MorePicturesTile(message: row.message, count: strip.more, size: frame.size, media: media,
                                         isHidden: row.eventID.map(timeline.hiddenMedia.contains) ?? false) {
                            opened.showsAllPictures = true
                        }
                        .modifier(PiecePlace(places: places, id: row.id))
                    } else {
                        piece(row, .picture(frame.size, hasActions: !(above && !isBeside && index == 0)))
                            .zIndex(row.id == pointedAt ? 1 : 0)
                    }
                }
            }
            .modifier(StripPlace(layout: layout, isOwn: endsAtRight, lastRow: under ? nil : strip.lastRow))
            if under {
                piece(burst.rows[0], .caption, id: "under", endsRun: burst.messages.last?.endsRun)
                    // Its actions go over the pictures.
                    .zIndex(1)
            }
        }
        Group {
            if isBeside {
                BesideWordsLayout(chipsBeside: false) {
                    pictures
                    piece(burst.rows[0], .quote(isBeside: true), id: "above")
                        .layoutValue(key: BesideWordsLayout.PartKey.self, value: .quote)
                }
            } else {
                pictures
            }
        }
        // Gone to, a picture past those showing is shown, with the rest.
        .onChange(of: highlightedRow, initial: true) { _, wanted in
            guard let wanted, strip.more > 0, !shown.dropLast().contains(where: { $0.element.0.id == wanted }) else { return }
            opened.showsAllPictures = true
        }
    }

    /// The IRC layout: whether there's room at the end of the line for what the pictures answer.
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

        func body(content: Content) -> some View {
            switch layout {
            case .modern, .irc:
                content.padding(.vertical, 3)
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
        }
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
            && lhs.timeline === rhs.timeline && lhs.media === rhs.media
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

    @Environment(\.messageLayout) private var layout
    @Environment(\.messageHover) private var hover
    @Environment(\.ircNameWidth) private var nameWidth
    @Environment(\.timelineWidth) private var timelineWidth
    @Environment(\.receiptPlacement) private var receiptPlacement

    var body: some View {
        // Always there: a burst is never empty.
        if let first = burst.messages.first, let last = burst.messages.last {
            let _ = receiptPlacement?.layout = layout
            Group {
                switch layout {
                case .modern:
                    ModernRow(message: first, timeline: timeline, media: media) { strip(first) }
                case .irc:
                    let pointedAt = burst.rows.first { hover.row($0.id).isActive }
                    IRCRow(message: first, date: (pointedAt ?? burst.rows[0]).messageDate ?? first.date, endsRun: last.endsRun,
                           timeline: timeline, media: media) { strip(first) }
                case .bubbles:
                    let showsSender = MessageView.bubbleShowsSender(first, in: timeline)
                    BubbleRow(first: first, last: last, showsSender: showsSender, timeline: timeline, media: media) {
                        strip(first)
                            .widthCap(MessageLayoutWidths.bubble(in: timelineWidth, showsSender: showsSender))
                            .overlay(alignment: Alignment(horizontal: first.isOwn ? .lastBubbleLeading : .lastBubbleTrailing,
                                                          vertical: .receiptLine)) {
                                receiptMarks.modifier(BesideBubble())
                            }
                    }
                }
            }
            .modifier(MessageRowSpace(layout: layout, startsRun: first.showsHeader))
            .overlay(alignment: .bottomTrailing) {
                if layout != .bubbles { receiptMarks.padding(.bottom, 3) }
            }
        }
    }

    private func strip(_ first: MessageRow) -> some View {
        PictureStripView(burst: burst, timeline: timeline, media: media, actions: actions, highlightedRow: highlightedRow,
                         editingRow: editingRow, searchingFor: searchingFor, receipts: receipts,
                         width: MessageLayoutWidths.strip(in: timelineWidth, layout: layout, names: nameWidth,
                                                          showsSender: MessageView.bubbleShowsSender(first, in: timeline)))
    }

    private var receiptMarks: some View {
        BurstReceipts(burst: burst, layout: layout, media: media, space: receipts)
    }

    /// A guess at its height, for the table (`TimelineView.estimatedHeight`).
    static func estimatedHeight(of burst: PictureBurst, layout: MessageLayout, width: CGFloat, names nameWidth: CGFloat,
                                in timeline: RoomTimeline) -> CGFloat {
        guard let first = burst.messages.first else { return 0 }
        let showsSender = MessageView.bubbleShowsSender(first, in: timeline)
        let stripWidth = MessageLayoutWidths.strip(in: width, layout: layout, names: nameWidth, showsSender: showsSender)
        let strip = PictureStrip(burst.messages.map(PictureStripView.size), width: stripWidth)
        var height = strip.size.height + MessageRowSpace.top(layout, startsRun: first.showsHeader) + MessageRowSpace.bottom(layout)
        if case .image(let image) = first.body, let caption = image.caption {
            let words = MessageLayoutWidths.content(in: width, layout: layout, names: nameWidth, showsSender: showsSender)
            height += max(1, ceil(CGFloat(caption.count) * 6.8 / words)) * 16 + (layout == .bubbles ? 16 : 3)
        }
        if let reply = first.replyTo,
           !PictureStripView.quoteFits(beside: strip.size, in: stripWidth, layout: layout, answering: reply, in: timeline) {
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

/// The read receipts of a burst, or its last picture's ticks, as `MessageView.receiptMarks` has a
/// message's: laid out here, drawn by the table.
private struct BurstReceipts: View {
    let burst: PictureBurst
    /// The layout this is of: what's laid out in another isn't noted.
    let layout: MessageLayout
    let media: MediaLoader
    let space: Namespace.ID
    @Environment(\.receiptPlacement) private var receiptPlacement

    var body: some View {
        if let message = burst.receiptMessage {
            if let receiptPlacement {
                ReceiptView(message: message, media: media, space: space)
                    .mask { Color.clear }
                    .allowsHitTesting(false)
                    .onGeometryChange(for: CGRect.self, of: { [id = burst.id, layout] proxy in
                        let frame = proxy.frame(in: .named(ConversationCell.space))
                        if receiptPlacement.layout == layout { receiptPlacement.note(id, frame) }
                        return frame
                    }) { _ in }
            } else {
                ReceiptView(message: message, media: media, space: space)
            }
        }
    }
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

    var body: some View {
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
    }
}

/// Views each at a frame of its own.
private struct FramesLayout: Layout {
    let frames: [CGRect]
    let size: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize { size }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }
}

/// The reactions on a picture, in as many rows as they need in the width given.
struct ChipRows: Layout {
    static let rowHeight: CGFloat = 20
    static let spacing: CGFloat = 3

    /// Whether a view is there only while the picture is pointed at: it's shown where there's room
    /// for it after the others, so that they stay put.
    struct IsExtra: LayoutValueKey {
        static let defaultValue = false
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

    private func places(_ subviews: Subviews, _ proposal: ProposedViewSize) -> (places: [CGPoint?], size: CGSize) {
        Self.places(subviews.map { ($0.sizeThatFits(.unspecified).width, $0[IsExtra.self]) }, width: proposal.width ?? .infinity)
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
struct ActionsAboveLayout: Layout {
    let room: CGFloat

    static func x(message: CGFloat, actions: CGFloat, room: CGFloat) -> CGFloat {
        min(max(0, message - actions), room - actions)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            // Their foot just inside the message's top, so the pointer goes from one to the other.
            subview.place(at: CGPoint(x: bounds.minX + Self.x(message: bounds.width, actions: size.width, room: room),
                                      y: bounds.minY + 2 - size.height), proposal: ProposedViewSize(size))
        }
    }
}

// MARK: - Where each picture is

/// Where the pictures of a burst are in its row, for telling which one the pointer is on: one for
/// each row view of the conversation's table, as `ReceiptPlacement` is, and noted as that is, in layout.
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
    func frame(of member: String, in burst: PictureBurst) -> CGRect? {
        guard burstID == burst.id else { return nil }
        return pieces.filter { $0.member == member }.compactMap { frames[$0.id] }.reduce(nil) { $0?.union($1) ?? $1 }
    }
}

/// Notes where a piece of a burst is (`PicturePlaces`), as each layout works it out.
private struct PiecePlace: ViewModifier {
    let places: PicturePlaces?
    let id: String

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGRect.self, of: { [places, id] proxy in
            let frame = proxy.frame(in: .named(ConversationCell.space))
            places?.note(id, frame)
            return frame
        }) { _ in }
    }
}

extension EnvironmentValues {
    /// Set in the conversation's table (`PicturePlaces`).
    @Entry var picturePlaces: PicturePlaces? = nil
}
