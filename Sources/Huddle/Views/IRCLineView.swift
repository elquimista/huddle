import AppKit
import Perception
import SwiftUI

/// What decides which messages share a row of the IRC layout (`IRCLine`): how wide the rows are,
/// and how wide each message is, drawn as it is here.
@MainActor
struct IRCLineFit {
    let timeline: RoomTimeline
    /// The conversation's width, and its columns' (`IRCColumns`).
    let width: CGFloat
    let names: CGFloat
    let ownName: CGFloat
    let emojiSize: EmojiSize
    let showsLinkPreviews: Bool

    /// Where others' messages are.
    private var theirs: IRCSide {
        IRCSide(isAtRight: false, names: names, ownNames: ownName, ownAtLeft: timeline.putsOwnAtLeft)
    }

    /// The conversation's rows, yours beside the messages they came right after.
    func lines(_ items: [PictureBurst.Item]) -> [IRCLine.Item] {
        // The pinned ones don't come one after another.
        IRCLine.items(for: timeline.isPinnedList ? items : IRCLine.withoutPlainQuotes(items),
                      room: width - 2 * ConversationTableController.margin, ownAtLeft: timeline.putsOwnAtLeft, size: size)
    }

    /// A row of one line, its space above and below included.
    private static let line: CGFloat = 16
    private static let space = MessageRowSpace.top(.irc, startsRun: true) + MessageRowSpace.bottom(.irc)

    /// How wide a message is at the least, its columns and the read receipts' gutter included, and
    /// how tall; nil for one that has its row to itself.
    func size(_ item: PictureBurst.Item, _ beside: MessageRow?) -> CGSize? {
        guard width > 0 else { return nil }
        switch item {
        case .burst(let burst):
            let strip = PictureStrip(burst.messages.map(PictureStripView.size),
                                     width: MessageLayoutWidths.strip(in: width, layout: .irc, side: theirs, showsSender: false,
                                                                      isOneToOne: timeline.isOneToOne))
            guard let first = burst.messages.first, let least = leastUnderPicture(first, picture: strip.size.width) else { return nil }
            return CGSize(width: IRCColumns.words(names: names) + least, height: strip.size.height + Self.space)
        case .row(let row):
            guard let message = row.message, message.sendState != .failed, message.shield == nil else { return nil }
            var height = Self.line
            var least: CGFloat
            if let words = words(of: message) {
                least = words
            } else if !message.isOwn, let picture = picture(of: message),
                      let under = leastUnderPicture(message, picture: picture.width) {
                least = under
                height = picture.height
            } else {
                return nil
            }
            if let reply = message.replyTo, !IRCLine.isAnswer(message, to: beside) {
                least += BesideWordsLayout.gap
                    + ReplyAside.leastWidth(for: reply, isPictureHidden: timeline.hiddenMedia.contains(reply.eventID))
            }
            let columns = IRCColumns.words(names: message.isOwn ? ownName : names) + (message.isOwn ? MessageLayoutWidths.gutter(.irc, isOneToOne: timeline.isOneToOne) : 0)
            return CGSize(width: ceil(columns + least), height: height + Self.space)
        }
    }

    /// A picture or a video, drawn as large as it is by itself. One hidden on this Mac is a small tile.
    private func picture(of message: MessageRow) -> CGSize? {
        if let eventID = message.eventID, timeline.hiddenMedia.contains(eventID) { return nil }
        let room = theirs.widest(in: MessageLayoutWidths.content(in: width, layout: .irc, names: names, showsSender: false,
                                                                 isOneToOne: timeline.isOneToOne))
        switch message.body {
        case .image(let image):
            return image.displaySize(for: ImageShapes.corrected(for: image) ?? image.pixelSize, maxWidth: room)
        case .file(let file):
            guard let video = file.video, file.isPlayableVideo, file.media != nil || video.localURL != nil else { return nil }
            return VideoMessageView.frameSize(of: video, in: room)
        default:
            return nil
        }
    }

    /// As wide as a picture, or as what's said under it, in one line.
    private func leastUnderPicture(_ message: MessageRow, picture: CGFloat) -> CGFloat? {
        let caption: String? = switch message.body {
        case .image(let image): image.caption
        case .file(let file): file.caption
        default: nil
        }
        guard let caption else { return picture }
        return LineWidth.words(rendered(caption, of: message), isEdited: message.isEdited).map { max($0, picture) }
    }

    /// The width of a message's words in one line; nil for anything else, or with a preview of its
    /// link under it.
    private func words(of message: MessageRow) -> CGFloat? {
        switch message.body {
        case .text(let text), .emote(let text):
            if message.html == nil, LineWidth.isTooLong(text, for: width) { return nil }
        default: break
        }
        switch message.body {
        case .text(let text):
            let large = emojiSize.pointSize
            if let large, Emoji.isLargeOnly(text) {
                return ceil(LineWidth.width(text, .systemFont(ofSize: large))
                    + (message.isEdited ? LineWidth.width(" (edited)", .preferredFont(forTextStyle: .caption1)) : 0)) + 1
            }
            let rendered = rendered(text, of: message)
            guard large == nil || !rendered.isOnlyEmoji, !hasPreview(message, rendered) else { return nil }
            return LineWidth.words(rendered, isEdited: message.isEdited)
        case .emote(let text):
            let rendered = rendered(text, of: message)
            guard !hasPreview(message, rendered) else { return nil }
            return LineWidth.words(rendered, prefix: "* \(message.senderName) ", isEdited: message.isEdited, isItalic: true)
        case .redacted:
            // As its label is: the words, after a symbol.
            return ceil(LineWidth.width("Message deleted", .systemFont(ofSize: NSFont.systemFontSize))) + 24
        default:
            return nil
        }
    }

    private func hasPreview(_ message: MessageRow, _ rendered: RenderedMessage) -> Bool {
        showsLinkPreviews && rendered.previewableLink != nil
            && !(message.eventID.map(timeline.hiddenPreviews.contains) ?? false)
    }

    private func rendered(_ text: String, of message: MessageRow) -> RenderedMessage {
        message.rendered(text, in: timeline)
    }
}

/// A row of the IRC layout: its first message, or pictures side by side, and yours beside them.
struct IRCLineView: View, Equatable {
    /// As `TimelineRowView` has it: the closures always do the same.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.line == rhs.line && lhs.highlightedRow == rhs.highlightedRow && lhs.editingRow == rhs.editingRow
            && lhs.searchingFor == rhs.searchingFor && lhs.receipts == rhs.receipts
            && lhs.timeline === rhs.timeline && lhs.media === rhs.media
            && (lhs.actions.openThread == nil) == (rhs.actions.openThread == nil)
    }

    let line: IRCLine
    let timeline: RoomTimeline
    let media: MediaLoader
    let actions: MessageActions
    /// The message lit up after a jump to it, and the one being edited, if it's one of these.
    let highlightedRow: String?
    let editingRow: String?
    let searchingFor: String?
    let receipts: Namespace.ID

    @Environment(\.messageHover) private var hover
    @Environment(\.picturePlaces) private var places
    @Environment(\.receiptPlacement) private var receiptPlacement
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.timelineWidth) private var timelineWidth
    @Environment(\.ircNameWidth) private var names
    @Environment(\.ircOwnNameWidth) private var ownName
    @Environment(\.emojiSize) private var emojiSize

    var body: some View { WithPerceptionTracking {
        let isShared = !line.answers.isEmpty
        let _ = line.answers.last.map { receiptPlacement?.message = $0.id }
        let _ = places?.expect(answers: line.answers.map(\.id), of: line.id)
        // The same views whether or not yours are beside it: its picture stays as it is as they come.
        SideBySide(rules: SideBySideLayout(leastFirst: line.leastFirst, leastAnswers: line.leastAnswers, alignsLines: isLine),
                   width: max(0, TimelineView.messagesWidth(in: timelineWidth) - 2 * ConversationTableController.margin),
                   isPlain: isPlain, showing: showing, answers: line.answers) {
            switch line.first {
            case .row(let row):
                message(row, isShared ? .first : .whole)
            case .burst(let burst):
                PicturesRow(burst: burst, timeline: timeline, media: media, actions: actions, highlightedRow: highlightedRow,
                            editingRow: editingRow, searchingFor: searchingFor, receipts: receipts, endsRow: !isShared)
            }
        } answer: { row in
            message(row, .answer)
                .modifier(PiecePlace(places: places, id: row.id))
                // Its actions go over the one above it.
                .zIndex(hover.row(row.id).isActive ? 1 : 0)
                // It comes in by itself (`SentArrival`).
                .transition(.identity)
        }
        // Halfway down a picture, those there already move up for one just sent, as rows do.
        .animation(isLine || reduceMotion || !(line.answers.last.map { timeline.justSent.contains($0.id) } ?? false) ? nil : Motion.sent,
                   value: line.answers.count)
    } }

    /// Whether it starts with a line of words, on which yours stand too, however tall either is;
    /// they're halfway down a picture.
    private var isLine: Bool {
        switch line.firstMessage?.body {
        case .image, .file, .audio, nil: false
        default: true
        }
    }

    /// Whether nothing is beside the words on either side, which are then as wide as `IRCLineFit` has them.
    private var isPlain: Bool {
        (line.first.rows + line.answers).compactMap(\.message).allSatisfy { message in
            message.reactions.isEmpty && message.thread == nil && message.replyTo == nil && !message.isPinned
                && !(message.eventID.map { timeline.reminders[$0] != nil } ?? false)
        }
    }

    /// What decides how wide both sides are, besides what's read as they're drawn.
    private var showing: AnyHashable {
        [AnyHashable(searchingFor), AnyHashable(names), AnyHashable(ownName), AnyHashable(emojiSize),
         AnyHashable(ObjectIdentifier(timeline)), AnyHashable(Shown(line))]
    }

    @ViewBuilder private func message(_ row: TimelineRow, _ share: MessageView.Share) -> some View {
        // Always a message, as a line has only those.
        if let message = row.message {
            MessageView(rowID: row.id, message: message, timeline: timeline, media: media, actions: actions,
                        isHighlighted: row.id == highlightedRow, isBeingEdited: row.id == editingRow,
                        searchingFor: searchingFor, receipts: receipts, share: share,
                        rowReceipts: share == .answer && row.id == line.answers.last?.id
                            ? RowReceipts(id: line.id, rowID: row.id, message: line.receiptMessage, layout: .irc,
                                          media: media, space: receipts) : nil,
                        showsReply: share != .answer || !IRCLine.isAnswer(message, to: line.firstMessage))
        }
    }

    /// A guess at its height, for the table (`TimelineView.estimatedHeight`).
    static func estimatedHeight(of line: IRCLine, width: CGFloat, names: CGFloat, ownName: CGFloat,
                                in timeline: RoomTimeline) -> CGFloat {
        let space = MessageRowSpace.top(.irc, startsRun: true) + MessageRowSpace.bottom(.irc)
        let answers = CGFloat(line.answers.count) * (16 + space)
        guard case .row(let row) = line.first, let message = row.message else {
            guard case .burst(let burst) = line.first else { return 22 }
            return max(answers, PicturesRow.estimatedHeight(of: burst, layout: .irc, width: width, names: names,
                                                            ownNames: ownName, in: timeline))
        }
        let side = timeline.ircSide(of: message, names: names, ownNames: ownName)
        let whole = MessageLayoutWidths.content(in: width, layout: .irc, names: side.names,
                                                showsSender: false, isOneToOne: timeline.isOneToOne)
        let room = side.widest(in: whole)
        var height: CGFloat
        switch message.body {
        case .text(let text), .emote(let text):
            height = LongText.shown(of: max(1, ceil(CGFloat(text.count) * 6.8 / side.widestWords(in: whole)))) * 16
        case .image(let image):
            height = image.displaySize(for: ImageShapes.corrected(for: image) ?? image.pixelSize, maxWidth: room).height
                + 6 + (image.caption == nil ? 0 : 20)
        case .file(let file):
            height = (file.video.map { VideoMessageView.frameSize(of: $0, in: room).height } ?? 44) + 6
        case .audio: height = 52
        default: height = 16
        }
        return max(answers, height + space)
    }
}

/// A message and yours beside it, one under another at the right: as wide as they are, the rest the
/// first's. Where they don't both fit whole, as reactions come, what's answered is cut shorter
/// first, then the reactions of one go under its words, and then the other's.
struct SideBySideLayout {
    var leastFirst: CGFloat = 0
    var leastAnswers: CGFloat = 0
    /// Whether the first answer stands on the line the first message does; else they're all halfway
    /// down it, as its name is.
    var alignsLines = true

    /// How wide the answers are, in a row this wide.
    /// - Parameters:
    ///   - whole: as wide as each side is with nothing cut or wrapped.
    ///   - compact: the same, with what's answered as short as it gets.
    ///   - least: with its reactions under its words as well.
    static func answersWidth(in width: CGFloat, whole: (first: CGFloat, answers: CGFloat),
                             compact: (first: CGFloat, answers: CGFloat), least: (first: CGFloat, answers: CGFloat)) -> CGFloat {
        let room = width - IRCLine.gap
        if whole.first + whole.answers <= room { return whole.answers }
        if compact.first + compact.answers <= room { return min(whole.answers, max(compact.answers, room - whole.first)) }
        if compact.first + least.answers <= room { return max(least.answers, min(compact.answers, room - compact.first)) }
        return max(0, min(max(least.answers, room - least.first), compact.answers, room))
    }
}

/// The two sides of a row (`SideBySideLayout`).
struct SideBySide<First: View, Answer: View>: View {
    let rules: SideBySideLayout
    /// How wide the row is, whether both sides are as wide as `rules` has them at the least, and what
    /// they show: on macOS 12, where they're measured otherwise.
    let width: CGFloat
    let isPlain: Bool
    let showing: AnyHashable
    let answers: [TimelineRow]
    @ViewBuilder let first: First
    @ViewBuilder let answer: (TimelineRow) -> Answer

    var body: some View { WithPerceptionTracking {
        if #available(macOS 13.0, *), !MeasuredLayout.isNeeded {
            rules {
                first
                ForEach(answers) { row in WithPerceptionTracking { answer(row) } }
            }
        } else {
            MeasuredSideBySide(row: self)
        }
    } }
}

/// The same on macOS 12.
private struct MeasuredSideBySide<First: View, Answer: View>: View {
    let row: SideBySide<First, Answer>
    @Environment(\.self) private var environment
    @State private var cache = MeasureCache<CGFloat, CGFloat>()
    @State private var laid = FirstSide()

    /// Where the first side's middle is, as it was last laid out, for the answers halfway down it.
    private final class FirstSide {
        var middle: CGFloat = 0
        var height: CGFloat = 0
    }

    var body: some View { WithPerceptionTracking {
        let side = row.answers.isEmpty ? nil : answersWidth
        let left = side.map { max(0, row.width - IRCLine.gap - $0) }
        let alignsLines = row.rules.alignsLines
        ZStack(alignment: Alignment(horizontal: .leading, vertical: .sides)) {
            row.first
                .environment(\.rowOffer, left.map { .part($0) } ?? .whole)
                .frame(width: left, alignment: .leading)
                .alignmentGuide(.sides) { [laid] first in
                    laid.middle = first[.rowMiddle]
                    laid.height = first.height
                    return alignsLines ? first[.firstTextBaseline] : 0
                }
            if let side, let left {
                VStack(alignment: .trailing, spacing: 0) {
                    ForEach(row.answers) { answer in WithPerceptionTracking { row.answer(answer) } }
                }
                .environment(\.rowOffer, .part(side))
                .frame(width: side, alignment: .trailing)
                .offset(x: left + IRCLine.gap)
                .alignmentGuide(.sides) { [laid] answers in
                    // On one line; or halfway down the first side, as the name is, but no further up or
                    // down than it goes.
                    alignsLines ? answers[.firstTextBaseline]
                        : -max(0, min(laid.middle - answers.height / 2, laid.height - answers.height))
                }
            }
        }
        .frame(width: row.answers.isEmpty ? nil : row.width, alignment: .leading)
    } }

    @MainActor private var answersWidth: CGFloat {
        let rules = row.rules
        // Room to spare for a width that's told a little short.
        let plain = rules.leastAnswers + 4
        if row.isPlain, rules.leastFirst + IRCLine.gap + plain <= row.width { return plain }
        return cache.value(row.width, showing: row.showing, scale: environment.displayScale) {
            @MainActor func widths(_ offer: RowOffer) -> (first: CGFloat, answers: CGFloat) {
                var environment = environment
                environment.rowOffer = offer
                return (ViewMeasure(row.first, in: environment).laid(in: nil).size.width,
                        row.answers.map { ViewMeasure(row.answer($0), in: environment).laid(in: nil).size.width }.max() ?? 0)
            }
            let whole = widths(.ideal)
            if whole.first + IRCLine.gap + whole.answers <= row.width { return whole.answers }
            return SideBySideLayout.answersWidth(in: row.width, whole: whole, compact: widths(.least),
                                                 least: (rules.leastFirst, rules.leastAnswers))
        }
    }
}

extension VerticalAlignment {
    private enum Sides: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[.top] }
    }

    /// Where the two sides of a row meet (`MeasuredSideBySide`).
    fileprivate static let sides = VerticalAlignment(Sides.self)
}

@available(macOS 13.0, *)
extension SideBySideLayout: Layout {
    private struct Sides {
        var first = CGRect.zero
        var answers: [CGRect] = []
        var size = CGSize.zero
        var baseline: CGFloat?
    }

    private func sides(_ proposal: ProposedViewSize, _ subviews: Subviews) -> Sides {
        guard let first = subviews.first else { return Sides() }
        let answers = subviews.dropFirst()
        guard !answers.isEmpty else {
            let size = first.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            return Sides(first: CGRect(origin: .zero, size: size), size: size)
        }
        func widest(_ width: CGFloat?) -> CGFloat {
            answers.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).width }.max() ?? 0
        }
        let whole = (first: first.sizeThatFits(.unspecified).width, answers: widest(nil))
        let width = proposal.width ?? whole.first + IRCLine.gap + whole.answers
        var side = whole.answers
        if whole.first + IRCLine.gap + whole.answers > width {
            side = Self.answersWidth(in: width, whole: whole,
                                     compact: (first.sizeThatFits(ProposedViewSize(width: 0, height: nil)).width, widest(0)),
                                     least: (leastFirst, leastAnswers))
        }
        let left = ProposedViewSize(width: max(0, width - IRCLine.gap - side), height: nil)
        let right = ProposedViewSize(width: side, height: nil)
        let laid = first.dimensions(in: left)
        var result = Sides()
        let heights = answers.map { $0.sizeThatFits(right).height }
        // On one line, where one is taller (a few emoji, drawn large).
        var shift = (answers.first?.dimensions(in: right)[.firstTextBaseline] ?? 0) - laid[.firstTextBaseline]
        if !alignsLines {
            let all = heights.reduce(0, +)
            shift = -max(0, min(laid[.rowMiddle] - all / 2, laid.height - all))
        }
        result.first = CGRect(x: 0, y: max(0, shift), width: left.width ?? laid.width, height: laid.height)
        var y = max(0, -shift)
        for height in heights {
            result.answers.append(CGRect(x: width - side, y: y, width: side, height: height))
            y += height
        }
        result.size = CGSize(width: width, height: max(result.first.maxY, y))
        return result
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        sides(proposal, subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sides = sides(ProposedViewSize(width: bounds.width, height: nil), subviews)
        for (subview, frame) in zip(subviews, [sides.first] + sides.answers) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }
}
