import SwiftUI

/// The pictures someone sent one after another, side by side (`PictureStrip`), with what was said
/// with the first: a line of the Flow layout, or a row of any other (`PicturesRow`). Each picture is
/// a message of its own, with its reactions and its thread on it, and its own hover actions.
struct PictureStripView: View {
    let line: FlowLine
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
    @Environment(\.flowPlaces) private var places
    /// Counts the pictures found to be of another shape than their sender said.
    @State private var reshaped = 0

    /// Yours, in bubbles, keep to the right.
    private var endsAtRight: Bool { layout == .bubbles && line.messages.first?.isOwn == true }

    var body: some View {
        let opened = openings.row(line.id)
        // Read here, so that a picture found to be of another shape has the strip laid out again.
        let _ = reshaped
        let strip = PictureStrip(line.messages.map(Self.size), width: width, showsAll: opened.showsAllPictures,
                                 endsAtRight: endsAtRight)
        let shown = Array(zip(line.rows, strip.frames).enumerated())
        let first = line.messages.first
        // In Flow the caption is above the pictures, with the quote, level with the name; elsewhere
        // it's where one picture's is, under them.
        let above = first.map { layout == .flow ? Self.saysSomething($0) : $0.replyTo != nil } ?? false
        let under = layout != .flow && first.map(Self.hasCaption) ?? false
        let _ = places?.expect((above ? [.init(id: "above", member: line.id)] : [])
            + shown.map { index, item in
                .init(id: item.0.id, member: strip.more > 0 && index == shown.count - 1 ? nil : item.0.id)
            }
            + (under ? [.init(id: "under", member: MessageHoverState.wordsID(of: line.id))] : []), of: line.id)
        let pointedAt = line.rows.first { hover.row($0.id).isActive }?.id
        VStack(alignment: endsAtRight ? .trailing : .leading, spacing: layout == .flow ? 2 : 3) {
            if above {
                // Under the pictures, whose actions go over it.
                piece(line.rows[0], .said(quote: true, caption: layout == .flow), id: "above")
            }
            FramesLayout(frames: strip.frames, size: strip.size) {
                ForEach(shown, id: \.element.0.id) { index, item in
                    let (row, frame) = item
                    if strip.more > 0, index == shown.count - 1 {
                        MorePicturesTile(message: row.message, count: strip.more, size: frame.size, media: media,
                                         isHidden: row.eventID.map(timeline.hiddenMedia.contains) ?? false) {
                            opened.showsAllPictures = true
                        }
                        .modifier(FlowPieceFrame(places: places, id: row.id))
                    } else {
                        piece(row, .picture(frame.size, hasActions: !(above && index == 0)))
                            .zIndex(row.id == pointedAt ? 1 : 0)
                    }
                }
            }
            .modifier(StripPlace(layout: layout, isOwn: endsAtRight, lastRow: under ? nil : strip.lastRow))
            if under {
                piece(line.rows[0], .said(quote: false, caption: true), id: "under", endsRun: line.messages.last?.endsRun)
                    // Its actions go over the pictures.
                    .zIndex(1)
            }
        }
        // Gone to, a picture past those showing is shown, with the rest.
        .onChange(of: highlightedRow, initial: true) { _, wanted in
            guard let wanted, strip.more > 0, !shown.dropLast().contains(where: { $0.element.0.id == wanted }) else { return }
            opened.showsAllPictures = true
        }
    }

    /// - Parameter endsRun: whether someone's run ends with the strip, for what goes under it: its
    ///   bubble has the tail then.
    @ViewBuilder private func piece(_ row: TimelineRow, _ piece: FlowPiece, id: String? = nil, endsRun: Bool? = nil) -> some View {
        // Always a message, as a line of pictures has only those.
        if let message = row.message.map({ message in
            var message = message
            message.endsRun = endsRun ?? message.endsRun
            return message
        }) {
            MessageView(rowID: row.id, message: message, timeline: timeline, media: media, actions: actions,
                        isHighlighted: row.id == highlightedRow, isBeingEdited: row.id == editingRow,
                        searchingFor: searchingFor, receipts: receipts, piece: piece,
                        pictureReshaped: { reshaped += 1 })
                .modifier(FlowPieceFrame(places: places, id: id ?? row.id))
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
            case .flow:
                content.padding(.leading, FlowColumns.inset).padding(.vertical, 2)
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

    /// Whether something was said with a picture: a caption, or that it's a reply.
    static func saysSomething(_ message: MessageRow) -> Bool {
        hasCaption(message) || message.replyTo != nil
    }

    /// A picture's size as it would be by itself, in the shape it's known to have.
    static func size(_ message: MessageRow) -> CGSize {
        guard case .image(let image) = message.body else { return .zero }
        return image.displaySize(for: ImageShapes.corrected(for: image) ?? image.pixelSize)
    }
}

/// In every layout but Flow, the pictures someone sent one after another, where a message of
/// theirs would be: with the sender's picture and name where they start to talk, or the time and
/// the name before them, or on the side bubbles are on.
struct PicturesRow: View, Equatable {
    /// As `TimelineRowView` has it: the closures always do the same.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.highlightedRow == rhs.highlightedRow && lhs.editingRow == rhs.editingRow
            && lhs.searchingFor == rhs.searchingFor && lhs.receipts == rhs.receipts
            && lhs.timeline === rhs.timeline && lhs.media === rhs.media
            && (lhs.actions.openThread == nil) == (rhs.actions.openThread == nil)
    }

    let line: FlowLine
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
        // Always there: a line is never empty.
        if let first = line.messages.first, let last = line.messages.last {
            let _ = receiptPlacement?.layout = layout
            Group {
                switch layout {
                case .modern:
                    ModernRow(message: first, timeline: timeline, media: media) { strip(first) }
                case .irc, .flow:
                    let pointedAt = line.rows.first { hover.row($0.id).isActive }
                    IRCRow(message: first, date: (pointedAt ?? line.rows[0]).messageDate ?? first.date, timeline: timeline,
                           media: media) { strip(first) }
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
        PictureStripView(line: line, timeline: timeline, media: media, actions: actions, highlightedRow: highlightedRow,
                         editingRow: editingRow, searchingFor: searchingFor, receipts: receipts,
                         width: MessageLayoutWidths.strip(in: timelineWidth, layout: layout, names: nameWidth,
                                                          showsSender: MessageView.bubbleShowsSender(first, in: timeline)))
    }

    private var receiptMarks: some View {
        LineReceipts(line: line, layout: layout, media: media, space: receipts)
    }

    /// A guess at its height, for the table (`TimelineView.estimatedHeight`).
    static func estimatedHeight(of line: FlowLine, layout: MessageLayout, width: CGFloat, names nameWidth: CGFloat,
                                isOneToOne: Bool) -> CGFloat {
        guard let first = line.messages.first else { return 0 }
        let showsSender = !first.isOwn && !isOneToOne
        let strip = PictureStrip(line.messages.map(PictureStripView.size),
                                 width: MessageLayoutWidths.strip(in: width, layout: layout, names: nameWidth, showsSender: showsSender))
        var height = strip.size.height + MessageRowSpace.top(layout, startsRun: first.showsHeader) + MessageRowSpace.bottom(layout)
        if case .image(let image) = first.body, let caption = image.caption {
            let words = MessageLayoutWidths.content(in: width, layout: layout, names: nameWidth, showsSender: showsSender)
            height += max(1, ceil(CGFloat(caption.count) * 6.8 / words)) * 16 + (layout == .bubbles ? 16 : 3)
        }
        if first.replyTo != nil { height += 40 }
        switch layout {
        case .modern: height += 6 + (first.showsHeader ? 19 : 0)
        case .irc, .flow: height += 6
        case .bubbles: height += (first.startsAfterPause ? 30 : 0) + (first.showsHeader && showsSender ? 17 : 0)
        }
        return height
    }
}

/// The read receipts of messages that share a row, or the last one's ticks, as
/// `MessageView.receiptMarks` has a message's: laid out here, drawn by the table.
struct LineReceipts: View {
    let line: FlowLine
    /// The layout this is of: what's laid out in another isn't noted.
    let layout: MessageLayout
    let media: MediaLoader
    let space: Namespace.ID
    var mostAvatars = 3
    @Environment(\.receiptPlacement) private var receiptPlacement

    var body: some View {
        if let message = line.receiptMessage {
            if let receiptPlacement {
                ReceiptView(message: message, media: media, space: space, mostAvatars: mostAvatars)
                    .mask { Color.clear }
                    .allowsHitTesting(false)
                    .onGeometryChange(for: CGRect.self, of: { [id = line.id, layout] proxy in
                        let frame = proxy.frame(in: .named(ConversationCell.space))
                        if receiptPlacement.layout == layout { receiptPlacement.note(id, frame) }
                        return frame
                    }) { _ in }
            } else {
                ReceiptView(message: message, media: media, space: space, mostAvatars: mostAvatars)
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
