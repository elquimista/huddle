import SwiftUI

/// The Flow layout's columns: the time, the sender's name, what they wrote, and who has read it,
/// at the right edge.
@MainActor
enum FlowColumns {
    static let gap: CGFloat = 8
    /// Room for the read receipts: two faces and how many more.
    static let receipts: CGFloat = 50
    static let mostAvatars = 2
    /// How far a message's highlight reaches past its words, either side.
    static let inset: CGFloat = 6
    /// Above and below a line, and above one where someone starts to talk: as close as the IRC
    /// layout's rows there, and a little closer where the same person goes on.
    static let lineSpacing: CGFloat = 1
    /// Around a message's words, above and below, inside its highlight. With `lineSpacing`, room
    /// for the reactions beside them, which are taller than a line of words is: the line is as
    /// tall without any, and those of two lines right under each other don't touch.
    static let wordsPadding: CGFloat = 1.5
    static let turnSpacing: CGFloat = 2

    static func spacing(above line: FlowLine) -> CGFloat {
        lineSpacing + (line.standsApart ? turnSpacing : 0)
    }

    private static let timeFont = NSFont.monospacedDigitSystemFont(
        ofSize: NSFont.preferredFont(forTextStyle: .caption1).pointSize, weight: .regular)
    /// The middle of the time's digits, above the line they stand on.
    static let middleOfTime: CGFloat = timeFont.capHeight / 2

    /// As wide as a time gets, as this Mac writes them ("23:59", "12:59 PM").
    static let time: CGFloat = {
        let day = Calendar.current.startOfDay(for: .now)
        let widths = [10, 12, 22].map { hour in
            let time = day.addingTimeInterval(Double(hour) * 3600 + 3540).formatted(date: .omitted, time: .shortened)
            return (time as NSString).size(withAttributes: [.font: timeFont]).width
        }
        return ceil(widths.max() ?? 48) + 2
    }()
    /// Where the names start: after the time.
    static let leading: CGFloat = time + gap

    /// What's left for what they wrote, in a conversation this wide.
    static func words(in timelineWidth: CGFloat, names nameWidth: CGFloat) -> CGFloat {
        let margins = 2 * ConversationTableController.margin
        return max(120, timelineWidth - margins - leading - nameWidth - gap - gap - receipts)
    }
}

/// Which part of a message a view of it draws in the Flow layout, or, of a strip of pictures, in any.
enum FlowPiece: Equatable {
    /// All of it: on a line with others, or by itself; with who it's from before it, for an answer
    /// on someone else's line.
    case whole(isShared: Bool, isAnswer: Bool = false)
    /// What the first picture of a strip is a reply to, above the strip.
    case quote
    /// What was said with the first picture of a strip, under it.
    case caption
    /// A picture in a strip, this large; with the hover actions, unless what's said above has them.
    case picture(CGSize, hasActions: Bool)

    /// Whether it's of a strip of pictures.
    var isOfStrip: Bool {
        if case .whole = self { false } else { true }
    }
}

/// A line of the Flow layout: the time, and who it's from; one message, or a few short ones side by
/// side, with others' quick answers, or a strip of pictures. The time is the first message's, or
/// that of the one the pointer is on. Short ones that go on to a next line have the time and the
/// name there too.
struct FlowLineView: View, Equatable {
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
    /// The message lit up after a jump to it, if it's on this line.
    let highlightedRow: String?
    /// The message being edited, if it's on this line.
    let editingRow: String?
    let searchingFor: String?
    let receipts: Namespace.ID

    @Environment(\.messageHover) private var hover
    @Environment(\.messageOpenings) private var openings
    @Environment(\.ircNameWidth) private var nameWidth
    @Environment(\.timelineWidth) private var timelineWidth
    @Environment(\.flowPlaces) private var places
    @Environment(\.receiptPlacement) private var receiptPlacement

    var body: some View {
        if line.kind == .notices {
            FlowNotices(line: line, opened: openings.row(line.id), leading: FlowColumns.leading + nameWidth + FlowColumns.gap)
        } else {
            messages
        }
    }

    // MARK: Messages

    private var messages: some View {
        let _ = receiptPlacement?.layout = .flow
        let pointedAt = line.rows.first { hover.row($0.id).isActive }
        return HStack(alignment: .firstTextBaseline, spacing: 0) {
            if line.kind == .shared {
                // Its times are its messages', each line of them its own (`words`).
                Color.clear.frame(width: FlowColumns.leading, height: 1)
            } else {
                FlowTime(date: (pointedAt ?? line.rows[0]).messageDate)
                    .frame(width: FlowColumns.time, height: FlowTime.height)
                    .alignmentGuide(.firstTextBaseline) { _ in FlowTime.baseline }
                    .padding(.trailing, FlowColumns.gap)
            }
            if let first = line.messages.first {
                // With their ID, where the name needs it, only as they start to talk.
                sender(first, showsID: line.startsTurn)
                    .help(first.sender)
                    .frame(width: nameWidth, alignment: .trailing)
            }
            words(pointedAt: pointedAt?.id)
                .frame(maxWidth: .infinity, alignment: .leading)
                // The highlights reach a little past the words, which start in line with the rest.
                .padding(.leading, FlowColumns.gap - FlowColumns.inset)
            // Level with the time, by their middles, however tall the line; and without a say in
            // how tall it is.
            Color.clear.frame(width: FlowColumns.gap + FlowColumns.receipts, height: 0)
                .overlay(alignment: .trailing) {
                    LineReceipts(line: line, layout: .flow, media: media, space: receipts, mostAvatars: FlowColumns.mostAvatars)
                        .fixedSize()
                }
                .alignmentGuide(.firstTextBaseline) { _ in FlowColumns.middleOfTime }
        }
        .padding(.top, FlowColumns.spacing(above: line))
        .padding(.bottom, FlowColumns.lineSpacing)
    }

    private func sender(_ message: MessageRow, showsID: Bool) -> some View {
        SenderButton(message: message, timeline: timeline, media: media) {
            SenderColumnName(message: message, roomID: timeline.roomID, alignment: .trailing, hasColon: true, showsID: showsID)
        }
    }

    // MARK: What they wrote

    @ViewBuilder private func words(pointedAt: String?) -> some View {
        if line.kind == .pictures {
            PictureStripView(line: line, timeline: timeline, media: media, actions: actions, highlightedRow: highlightedRow,
                             editingRow: editingRow, searchingFor: searchingFor, receipts: receipts,
                             width: FlowColumns.words(in: timelineWidth > 0 ? timelineWidth : 700, names: nameWidth))
                .modifier(TopBaseline(isOn: line.messages.first?.replyTo == nil))
        } else {
            let _ = places?.expect(line.rows.map { .init(id: $0.id, member: $0.id) }, of: line.id)
            let answers = line.answers
            let hasTimes = line.kind == .shared
            SharedLineLayout(times: hasTimes ? .init(lead: FlowColumns.leading + nameWidth + FlowColumns.gap - FlowColumns.inset,
                                                     width: FlowColumns.time,
                                                     pointedAt: line.rows.firstIndex { $0.id == pointedAt }) : nil,
                             names: hasTimes ? nameWidth : nil) {
                ForEach(line.rows) { row in
                    if row.id != line.id {
                        FlowDivider(isBeforeAnswer: answers.contains(row.id))
                    }
                    if hasTimes {
                        FlowTime(date: row.messageDate)
                        // For the line it may start further down. The first one's is beside the
                        // whole, and an answer has its own.
                        if let message = row.message, row.id != line.id, !answers.contains(row.id) {
                            FlowName { sender(message, showsID: false).help(message.sender) }
                        } else {
                            Color.clear
                        }
                    }
                    piece(row, .whole(isShared: line.kind == .shared, isAnswer: answers.contains(row.id)))
                        .zIndex(row.id == pointedAt ? 1 : 0)
                        .layoutValue(key: SharedLineLayout.Hang.self, value: answers.contains(row.id)
                            ? NameColumnFit.answerWidth(of: row.message?.senderName ?? "") + FlowColumns.gap : 0)
                }
            }
            .modifier(TopBaseline(isOn: !startsWithWords))
        }
    }

    @ViewBuilder private func piece(_ row: TimelineRow, _ piece: FlowPiece) -> some View {
        // Always a message: a line of notices has no pieces.
        if let message = row.message {
            MessageView(rowID: row.id, message: message, timeline: timeline, media: media, actions: actions,
                        isHighlighted: row.id == highlightedRow, isBeingEdited: row.id == editingRow,
                        searchingFor: searchingFor, receipts: receipts, piece: piece)
                .modifier(FlowPieceFrame(places: places, id: row.id))
        }
    }

    /// Whether the line starts with words for the name and the time to sit level with, rather
    /// than a picture, a file or a block of code: they're level with its top then.
    private var startsWithWords: Bool {
        guard let message = line.messages.first else { return true }
        if message.replyTo != nil { return true }
        return switch message.body {
        case .text: message.html.map { !$0.hasPrefix("<pre") && !$0.hasPrefix("<table") } ?? true
        case .emote, .redacted, .undecryptable, .unsupported: true
        case .image, .audio, .file, .attachment: false
        }
    }

    // MARK: Before it's drawn

    /// A guess at a line's height, for the table (`TimelineView.estimatedHeight`).
    static func estimatedHeight(of line: FlowLine, width: CGFloat, names nameWidth: CGFloat) -> CGFloat {
        let words = FlowColumns.words(in: width, names: nameWidth)
        let above = FlowColumns.spacing(above: line) + FlowColumns.lineSpacing
        func textHeight(_ text: String) -> CGFloat {
            2 * FlowColumns.wordsPadding + max(1, ceil(CGFloat(text.count) * 6.8 / words)) * 16
        }
        switch line.kind {
        case .notices:
            return above + 14
        case .shared:
            var lines: CGFloat = 1, x: CGFloat = 0
            let answers = line.answers
            for (row, message) in zip(line.rows, line.messages) {
                var length = 20
                if case .text(let text) = message.body { length = text.count }
                if answers.contains(row.id) { length += message.senderName.count + 3 }
                let width = CGFloat(length) * 6.8 + 21
                if x > 0, x + width > words { lines += 1; x = 0 }
                x += width
            }
            return above + lines * (16 + 2 * FlowColumns.wordsPadding)
        case .pictures:
            var height = above + 4 + PictureStrip(line.messages.map(PictureStripView.size), width: words).size.height
            if case .image(let image)? = line.messages.first?.body, let caption = image.caption { height += textHeight(caption) + 2 }
            if line.messages.first?.replyTo != nil { height += 40 }
            return height
        case .single:
            guard let message = line.messages.first else { return above + 18 }
            var height = above
            switch message.body {
            case .text(let text), .emote(let text): height += textHeight(text)
            case .image(let image):
                height += PictureStripView.size(message).height + 8 + (image.caption.map { textHeight($0) + 3 } ?? 0)
            case .audio: height += 52
            case .file: height += 58
            default: height += 24
            }
            if message.replyTo != nil { height += 40 }
            if message.thread != nil { height += 30 }
            return height
        }
    }
}

// MARK: - What happened

/// What happened in the room, small and gray where the messages are, several on a line; past a
/// few, the newest, and how many came before, which show when clicked.
private struct FlowNotices: View {
    let line: FlowLine
    let opened: MessageOpenings.Row
    let leading: CGFloat
    /// The most that show at first, and how many of the newest do when there are more.
    private static let most = 3
    private static let shown = 2

    var body: some View {
        let folds = line.rows.count > Self.most && !opened.showsAllNotices
        let rows = folds ? Array(line.rows.suffix(Self.shown)) : line.rows
        SharedLineLayout(times: .init(lead: leading - FlowColumns.inset, width: FlowColumns.time)) {
            if folds {
                // As the first of those shown: these came before it.
                FlowTime(date: rows.first?.noticeDate)
                Button { opened.showsAllNotices = true } label: {
                    Text("\(line.rows.count - Self.shown) earlier")
                        .underline()
                }
                .buttonStyle(.plain)
                .linkPointer()
                .help("Show them all")
                .modifier(NoticePiece())
            }
            ForEach(rows) { row in
                if folds || row.id != rows.first?.id {
                    FlowDivider()
                }
                FlowTime(date: row.noticeDate)
                if case .notice(let text) = row.kind {
                    Text(text).modifier(NoticePiece())
                }
            }
        }
        .padding(.leading, leading - FlowColumns.inset)
        .padding(.top, FlowColumns.spacing(above: line))
        .padding(.bottom, FlowColumns.lineSpacing)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private struct NoticePiece: ViewModifier {
        func body(content: Content) -> some View {
            content
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, FlowColumns.inset)
                .padding(.vertical, 1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Between two messages on one line: a dot, level with the middle of the words, where the same
/// person goes on; only space, and more of it, before someone else's answer, which starts with
/// their name. Given no height where a new line starts, it draws nothing.
struct FlowDivider: View {
    var isBeforeAnswer = false
    static let width: CGFloat = 3

    var body: some View {
        Dot()
            .fill(Color.primary.opacity(isBeforeAnswer ? 0 : 0.35))
            .accessibilityHidden(true)
            .layoutValue(key: Space.self, value: isBeforeAnswer ? 16 : Space.defaultValue)
    }

    /// The space between the two, the dot's own included; the messages' insets come on top.
    struct Space: LayoutValueKey {
        static let defaultValue: CGFloat = 9
    }

    private struct Dot: Shape {
        func path(in rect: CGRect) -> Path {
            guard rect.height >= FlowDivider.width else { return Path() }
            let radius = FlowDivider.width / 2
            return Path(ellipseIn: CGRect(x: rect.midX - radius, y: rect.midY - radius, width: 2 * radius, height: 2 * radius))
        }
    }
}

/// When a message was sent, or what a notice says happened, in the column of times. Given no
/// room, it draws nothing.
struct FlowTime: View {
    var date: Date?
    /// The time as written, where there's no date (the preview in Settings).
    var written: String?
    static let height: CGFloat = 14
    /// Where the digits stand, from its top.
    static let baseline: CGFloat = 11

    var body: some View {
        Color.clear
            .overlay(alignment: .bottomTrailing) {
                Text(written ?? date?.formatted(date: .omitted, time: .shortened) ?? "")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .fixedSize()
                    .alignmentGuide(.bottom) { $0[.firstTextBaseline] + Self.height - Self.baseline }
            }
            .clipped()
            .allowsHitTesting(false)
    }
}

/// Who it's from again, in the column of names, where short messages go on to a next line. Given no
/// room, it draws nothing and takes no clicks.
private struct FlowName<Name: View>: View {
    @ViewBuilder let name: Name

    var body: some View {
        Color.clear
            .overlay(alignment: .bottomTrailing) {
                name.alignmentGuide(.bottom) { $0[.firstTextBaseline] + SharedLineLayout.nameHeight - SharedLineLayout.nameBaseline }
            }
            .clipped()
            .contentShape(Rectangle())
            // Said once, before the first of the messages.
            .accessibilityHidden(true)
    }
}

// MARK: - Laying lines out

/// Messages one after another, as words are, each whole: one that doesn't fit what's left of a
/// line starts the next. Given for each: a divider from the one before it (not for the first),
/// which only shows between two on one line; its time, where there are `times`; its sender's name,
/// where there are `names`; and the message. A line's last message is given what's left of it, so
/// that all of the line is some message's.
struct SharedLineLayout: Layout {
    /// The column of times, before the messages: on each line its first message's, or that of the
    /// one pointed at.
    struct Times {
        /// How far before the messages it starts.
        var lead: CGFloat
        var width: CGFloat
        /// The message pointed at, by its place among them.
        var pointedAt: Int?
    }

    var times: Times?
    /// How wide the column of names is, which ends right before the messages: on each line but the
    /// first, whose name is beside it, its first message's (an answer has its own: `Hang`).
    var names: CGFloat?

    /// A name's height in that column, and where its letters stand from the top.
    static let nameHeight: CGFloat = 18
    static let nameBaseline: CGFloat = 14

    /// How far an answer's words are after its start, its sender's name before them: at the start
    /// of a line, the name goes in the column of names, and the words where all lines' are.
    struct Hang: LayoutValueKey {
        static let defaultValue: CGFloat = 0
    }

    struct Row: Equatable {
        var members: [Int] = []
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var height: CGFloat { ascent + descent }
    }

    struct Member: Equatable {
        var width: CGFloat
        var height: CGFloat
        var baseline: CGFloat
        /// Before it, where it's not the first on its line.
        var space = FlowDivider.Space.defaultValue
        /// How far before the words' column it starts, where it starts a line after the first.
        var hang: CGFloat = 0
    }

    struct Cache {
        var width: CGFloat?
        var members: [Member] = []
        var rows: [Row] = []
    }

    /// How many views each message comes with, itself among them, and where the message is.
    private var views: Int { 2 + (times == nil ? 0 : 1) + (names == nil ? 0 : 1) }
    private func message(_ index: Int) -> Int { views * index + views - 2 }

    func makeCache(subviews: Subviews) -> Cache { Cache() }
    func updateCache(_ cache: inout Cache, subviews: Subviews) { cache = Cache() }

    /// Which messages go on which line, in this width.
    static func rows(of members: [Member], width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        var x: CGFloat = 0
        for (index, member) in members.enumerated() {
            let gap = row.members.isEmpty ? 0 : member.space
            if !row.members.isEmpty, x + gap + member.width > width {
                rows.append(row)
                row = Row()
                x = -member.hang
            } else {
                x += gap
            }
            row.members.append(index)
            row.ascent = max(row.ascent, member.baseline)
            row.descent = max(row.descent, member.height - member.baseline)
            x += member.width
        }
        if !row.members.isEmpty { rows.append(row) }
        return rows
    }

    private func arrange(_ width: CGFloat, _ subviews: Subviews, _ cache: inout Cache) {
        guard cache.width != width else { return }
        cache.width = width
        cache.members = (0..<(subviews.count + 1) / views).map { index in
            // As wide as its words, or the whole line, wrapping.
            let subview = subviews[message(index)]
            var proposal = ProposedViewSize.unspecified
            var dimensions = subview.dimensions(in: proposal)
            if dimensions.width > width {
                proposal = ProposedViewSize(width: width, height: nil)
                dimensions = subview.dimensions(in: proposal)
            }
            return Member(width: min(width, ceil(dimensions.width)), height: dimensions.height,
                          baseline: dimensions[VerticalAlignment.firstTextBaseline],
                          space: index == 0 ? 0 : subviews[views * index - 1][FlowDivider.Space.self],
                          hang: hang(of: subview))
        }
        cache.rows = Self.rows(of: cache.members, width: width)
    }

    /// A name wider than its column (dragged narrower) stays before the words, in line with them.
    private func hang(of subview: LayoutSubview) -> CGFloat {
        let hang = subview[Hang.self]
        return hang <= (names ?? 0) + FlowColumns.gap ? hang : 0
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        arrange(proposal.width ?? .infinity, subviews, &cache)
        let widest = cache.rows.map { row in
            row.members.reduce(-cache.members[row.members[0]].space) { $0 + cache.members[$1].space + cache.members[$1].width }
        }.max() ?? 0
        let width = proposal.width.map { $0.isFinite ? $0 : widest } ?? widest
        return CGSize(width: width, height: cache.rows.reduce(0) { $0 + $1.height })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        arrange(bounds.width, subviews, &cache)
        var y = bounds.minY
        for (line, row) in cache.rows.enumerated() {
            // An answer that starts a line has its name in the column of names.
            let hang = line > 0 ? row.members.first.map { cache.members[$0].hang } ?? 0 : 0
            var x = bounds.minX - hang
            let timed = times?.pointedAt.flatMap { row.members.contains($0) ? $0 : nil } ?? row.members.first
            for index in row.members {
                let member = cache.members[index]
                if let times {
                    subviews[views * index].place(at: CGPoint(x: bounds.minX - times.lead, y: y + row.ascent - FlowTime.baseline),
                                                  proposal: index == timed ? ProposedViewSize(width: times.width, height: FlowTime.height) : .zero)
                }
                if let names {
                    let isShown = line > 0 && index == row.members.first && hang == 0
                    subviews[message(index) - 1].place(at: CGPoint(x: bounds.minX + FlowColumns.inset - FlowColumns.gap - names,
                                                                   y: y + row.ascent - Self.nameBaseline),
                                                       proposal: isShown ? ProposedViewSize(width: names, height: Self.nameHeight) : .zero)
                }
                if index > 0 {
                    let divider = subviews[views * index - 1]
                    if index == row.members.first {
                        divider.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(width: FlowDivider.width, height: 0))
                    } else {
                        // As tall as the letters it stands between.
                        divider.place(at: CGPoint(x: x + (member.space - FlowDivider.width) / 2, y: y + row.ascent - 11),
                                      proposal: ProposedViewSize(width: FlowDivider.width, height: 13))
                        x += member.space
                    }
                }
                let isLast = index == row.members.last
                subviews[message(index)].place(at: CGPoint(x: x, y: y + row.ascent - member.baseline),
                                               proposal: ProposedViewSize(width: isLast ? max(member.width, bounds.maxX - x) : member.width,
                                                                          height: member.height))
                x += member.width
            }
            y += row.height
        }
    }

    /// The first line's, for the name and the time beside it.
    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout Cache) -> CGFloat? {
        guard guide == .firstTextBaseline else { return nil }
        arrange(bounds.width, subviews, &cache)
        return cache.rows.first.map { bounds.minY + $0.ascent }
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
            subview.place(at: place.map { CGPoint(x: bounds.minX + $0.x, y: bounds.minY + $0.y) } ?? WordsAndReactionsLayout.nowhere,
                          proposal: .unspecified)
        }
    }
}

/// Words, and their reactions right after them, on the last line; or under them, where there's no
/// room beside. Those beside the words don't make the line taller: they reach a little into the
/// space above and below it (`FlowColumns.wordsPadding`), so that nothing moves as someone reacts.
///
/// What comes third, after the reactions, is there only while the message is pointed at, and must
/// move nothing either: it's shown where there's room for it in the width given, which is just
/// what a message needs in the middle of a line, and all that's left of it at the end.
struct WordsAndReactionsLayout: Layout {
    private static let gap: CGFloat = 7
    private static let spacing: CGFloat = 3

    private struct Placing {
        var words: ViewDimensions
        var chips: ViewDimensions?
        var isBeside = false
        var chipsY: CGFloat = 0
        /// Where the third goes, if there's room.
        var extra: CGRect?
        var size: CGSize
    }

    private func placing(_ width: CGFloat?, _ subviews: Subviews) -> Placing? {
        guard var placing = wordsAndChips(width, subviews) else { return nil }
        if subviews.count > 2, let chips = placing.chips, let width, width.isFinite {
            let size = subviews[2].sizeThatFits(.unspecified)
            let x = (placing.isBeside ? placing.words.width + Self.gap : 0) + chips.width + Self.spacing
            if x + size.width <= width {
                placing.extra = CGRect(origin: CGPoint(x: x, y: placing.chipsY + (chips.height - size.height) / 2), size: size)
                placing.size.width = max(placing.size.width, x + size.width)
            }
        }
        return placing
    }

    private func wordsAndChips(_ width: CGFloat?, _ subviews: Subviews) -> Placing? {
        guard let first = subviews.first else { return nil }
        let words = first.dimensions(in: ProposedViewSize(width: width, height: nil))
        guard subviews.count > 1 else {
            return Placing(words: words, size: CGSize(width: words.width, height: words.height))
        }
        let chips = subviews[1].dimensions(in: ProposedViewSize(width: width, height: nil))
        if words.width + Self.gap + chips.width <= width ?? .infinity {
            // Level with the last line's letters.
            let above = words[VerticalAlignment.lastTextBaseline] - chips[VerticalAlignment.firstTextBaseline]
            return Placing(words: words, chips: chips, isBeside: true, chipsY: above,
                           size: CGSize(width: words.width + Self.gap + chips.width, height: words.height))
        }
        return Placing(words: words, chips: chips, chipsY: words.height + Self.spacing,
                       size: CGSize(width: max(words.width, chips.width),
                                    height: words.height + Self.spacing + chips.height))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        placing(proposal.width, subviews)?.size ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let placing = placing(proposal.width, subviews) else { return }
        subviews[0].place(at: CGPoint(x: bounds.minX, y: bounds.minY),
                          proposal: ProposedViewSize(width: placing.words.width, height: placing.words.height))
        guard let chips = placing.chips else { return }
        subviews[1].place(at: CGPoint(x: bounds.minX + (placing.isBeside ? placing.words.width + Self.gap : 0),
                                      y: bounds.minY + placing.chipsY),
                          proposal: ProposedViewSize(width: chips.width, height: chips.height))
        guard subviews.count > 2 else { return }
        if let extra = placing.extra {
            subviews[2].place(at: CGPoint(x: bounds.minX + extra.minX, y: bounds.minY + extra.minY), proposal: ProposedViewSize(extra.size))
        } else {
            subviews[2].place(at: Self.nowhere, proposal: .zero)
        }
    }

    /// Where a view goes that isn't to show: a layout has to place all of them.
    static let nowhere = CGPoint(x: -10_000, y: -10_000)

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .firstTextBaseline, let placing = placing(proposal.width, subviews) else { return nil }
        return bounds.minY + placing.words[.firstTextBaseline]
    }
}

/// The hover actions right above the message they're for, over its end where it's longer than
/// they are and else from its start on: up from the message is always on to them, where the
/// line's edge would have the pointer cross the messages after it. Moved in where they'd run past
/// the line's end (`room`, from the message's start).
struct FlowActionsLayout: Layout {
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

/// For a line that starts with something other than words: the name and the time are level with
/// its top, as if a line of words were there.
private struct TopBaseline: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        if isOn {
            content.alignmentGuide(.firstTextBaseline) { _ in 15 }
        } else {
            content
        }
    }
}

// MARK: - Where each message is

/// Where the messages of a line are in its row, for telling which one the pointer is on: one for
/// each row view of the conversation's table, as `ReceiptPlacement` is, and noted as that is, in layout.
final class FlowPlaces: @unchecked Sendable {
    /// A part of the line, and the message it's of; nil for one that's none's (the "+5" tile).
    struct Piece: Equatable {
        let id: String
        let member: String?
    }

    /// The line the row shows now: one it showed before, on its way out, isn't noted
    /// (`ReceiptPlacement.item`).
    var item: String?
    private var lineID: String?
    private var pieces: [Piece] = []
    private var frames: [String: CGRect] = [:]
    /// Told soon after they move, once the layout is done.
    var changed: @MainActor () -> Void = {}
    private var isPending = false

    /// What the line being drawn has on it.
    func expect(_ pieces: [Piece], of lineID: String) {
        guard lineID == item else { return }
        if self.lineID != lineID { frames = [:] }
        self.lineID = lineID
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

    /// The message at a point of the row's, once the line has been laid out; nil on the "+5" tile.
    /// Between messages or beside them, the nearest on the same line, but beside pictures none, as
    /// a click there is on none. `line.id` until it's known.
    func member(at point: CGPoint, in line: FlowLine) -> String? {
        guard lineID == line.id else { return line.id }
        let placed = pieces.compactMap { piece in frames[piece.id].map { (piece.member, $0) } }
        guard !placed.isEmpty else { return line.id }
        return Self.nearest(to: point, among: placed, within: line.kind == .pictures ? PictureStrip.spacing : .infinity)
    }

    /// - Parameter reach: how far beside a piece still counts as on it.
    static func nearest(to point: CGPoint, among pieces: [(member: String?, frame: CGRect)],
                        within reach: CGFloat = .infinity) -> String? {
        func distance(_ frame: CGRect) -> (CGFloat, CGFloat) {
            (max(frame.minY - point.y, 0, point.y - frame.maxY), max(frame.minX - point.x, 0, point.x - frame.maxX))
        }
        guard let nearest = pieces.min(by: { distance($0.frame) < distance($1.frame) }),
              distance(nearest.frame).1 <= reach else { return nil }
        return nearest.member
    }

    /// Where a message is in the row: all of it, a picture and its caption.
    func frame(of member: String, in line: FlowLine) -> CGRect? {
        guard lineID == line.id else { return nil }
        return pieces.filter { $0.member == member }.compactMap { frames[$0.id] }.reduce(nil) { $0?.union($1) ?? $1 }
    }
}

/// Notes where a piece of a line is (`FlowPlaces`), as each layout works it out.
struct FlowPieceFrame: ViewModifier {
    let places: FlowPlaces?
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
    /// Set in the conversation's table (`FlowPlaces`).
    @Entry var flowPlaces: FlowPlaces? = nil
}
