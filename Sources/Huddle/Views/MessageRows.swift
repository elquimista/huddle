import SwiftUI

/// Where a message's sender, its time and what it says go in each layout, whatever that is: one
/// message (`MessageView`), or pictures side by side (`PicturesRow`).

/// The modern layout: the sender's picture, and their name and the time above what they wrote.
struct ModernRow<Content: View>: View {
    let message: MessageRow
    let timeline: RoomTimeline
    let media: MediaLoader
    /// Beside the time, where someone starts to talk.
    var marks: MessageMarks?
    @ViewBuilder let content: Content

    static var avatar: CGFloat { 32 }
    static var gap: CGFloat { 10 }

    var body: some View {
        HStack(alignment: .top, spacing: Self.gap) {
            if message.showsHeader {
                SenderButton(message: message, timeline: timeline, media: media) {
                    AvatarView(media: media, url: message.senderAvatarURL, name: message.senderName, seed: message.sender,
                               size: Self.avatar)
                }
            } else {
                Color.clear.frame(width: Self.avatar, height: 1)
            }
            VStack(alignment: .leading, spacing: 3) {
                if message.showsHeader {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        SenderButton(message: message, timeline: timeline, media: media) {
                            Text(message.senderName)
                                .fontWeight(.semibold)
                                .foregroundStyle(NameColors.shared.color(for: message.sender, inRoom: timeline.roomID))
                        }
                        Text(message.date.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        marks
                    }
                }
                content
            }
            Spacer(minLength: 0)
        }
    }
}

/// The IRC layout: time, sender, text on one line, with the names in a column so the text lines up,
/// and between them a bar in the sender's colour (`IRCRail`).
struct IRCRow<Content: View>: View {
    let message: MessageRow
    /// The time shown.
    let date: Date
    /// Whether someone else goes on after it.
    let endsRun: Bool
    let timeline: RoomTimeline
    let media: MediaLoader
    var alignment = VerticalAlignment.top
    @ViewBuilder let content: Content
    @Environment(\.ircNameWidth) private var nameWidth

    var body: some View {
        // Time and name share a baseline with each other, and sit at the top of the message. The
        // name is set in the body's own size, so against text its baseline matches the first
        // line; against a picture or an audio player, which have no baseline, it marks the top.
        HStack(alignment: alignment, spacing: IRCRail.gap) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(date.formatted(date: .omitted, time: .shortened))
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .frame(width: 54, alignment: .trailing)
                SenderButton(message: message, timeline: timeline, media: media) {
                    SenderColumnName(message: message, roomID: timeline.roomID)
                }
                .frame(width: nameWidth, alignment: .trailing)
                .help(message.sender)
            }
            // To the row's end, where what a message answers goes.
            VStack(alignment: .leading, spacing: 3) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(alignment: .leading) {
            IRCBar(color: NameColors.shared.color(for: message.sender, inRoom: timeline.roomID),
                   startsRun: message.showsHeader, endsRun: endsRun)
                .padding(.leading, IRCRail.edge(names: nameWidth))
        }
    }
}

/// The bubble layout: yours on the right, others' on the left, each person's run of messages
/// hugging together, the time said over the first after a pause.
struct BubbleRow<Content: View>: View {
    /// The first message of the row, and the last: the same one, but for pictures side by side.
    let first: MessageRow
    let last: MessageRow
    /// Others' messages carry their avatar and name, in rooms of more than two.
    let showsSender: Bool
    let timeline: RoomTimeline
    let media: MediaLoader
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: first.isOwn ? .trailing : .leading, spacing: 3) {
            if first.startsAfterPause {
                Text(first.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .padding(.bottom, 5)
            }
            if first.showsHeader, showsSender {
                SenderButton(message: first, timeline: timeline, media: media) {
                    Text(first.senderName)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(NameColors.shared.color(for: first.sender, inRoom: timeline.roomID))
                }
                .padding(.leading, Bubble.avatarSize + Bubble.avatarGap + Bubble.tailWidth + Bubble.textInset.leading)
            }
            HStack(alignment: .bubbleFoot, spacing: Bubble.avatarGap) {
                if first.isOwn { Spacer(minLength: 56) }
                if showsSender {
                    if last.endsRun {
                        SenderButton(message: last, timeline: timeline, media: media) {
                            AvatarView(media: media, url: last.senderAvatarURL, name: last.senderName, seed: last.sender,
                                       size: Bubble.avatarSize)
                        }
                    } else {
                        Color.clear.frame(width: Bubble.avatarSize, height: 1)
                    }
                }
                content
                if !first.isOwn { Spacer(minLength: 56) }
            }
        }
    }
}

/// The sender's name or picture, which shows their card on a click.
struct SenderButton<Label: View>: View {
    let message: MessageRow
    let timeline: RoomTimeline
    let media: MediaLoader
    @ViewBuilder let label: () -> Label

    var body: some View {
        PersonCardButton(userID: message.sender, timeline: timeline, media: media, avatarURL: message.senderAvatarURL, label: label)
    }
}

/// Read receipts and ticks beside the last bubble, on its open side, level with its last line:
/// just outside the bubble's edge, either side. (From the width: a guide set first would move the
/// other.)
struct BesideBubble: ViewModifier {
    var widthChanged: (CGFloat) -> Void = { _ in }

    func body(content: Content) -> some View {
        content
            .fixedSize()
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { widthChanged($0) }
            .alignmentGuide(.lastBubbleLeading) { $0.width + 6 }
            .alignmentGuide(.lastBubbleTrailing) { _ in -6 }
            .alignmentGuide(.receiptLine) { $0[VerticalAlignment.center] }
    }
}

/// The space around a row of messages.
struct MessageRowSpace: ViewModifier {
    let layout: MessageLayout
    /// Whether someone starts to talk there.
    let startsRun: Bool

    /// Space above: more where a run of one person's messages starts.
    static func top(_ layout: MessageLayout, startsRun: Bool) -> CGFloat {
        switch layout {
        case .modern: startsRun ? 9 : 3
        case .bubbles: startsRun ? 8 : 1
        case .irc: 3
        }
    }

    static func bottom(_ layout: MessageLayout) -> CGFloat { layout == .bubbles ? 1 : 3 }

    func body(content: Content) -> some View {
        content
            // A gutter on the right for read receipts, so they never sit on top of the text. Bubbles
            // keep theirs beside each bubble instead, so yours reach the margin as others' do.
            .padding(.trailing, layout == .bubbles ? 0 : ReceiptView.gutter)
            .padding(.top, Self.top(layout, startsRun: startsRun))
            .padding(.bottom, Self.bottom(layout))
    }
}

/// How wide messages can be in each layout, in a conversation of some width.
@MainActor
enum MessageLayoutWidths {
    /// What is left for the message itself once the margins, the read-receipt gutter and the
    /// avatar (or, in the IRC layout, the time and name columns) have taken theirs.
    static func content(in timelineWidth: CGFloat, layout: MessageLayout, names nameWidth: CGFloat, showsSender: Bool) -> CGFloat {
        guard timelineWidth > 0 else { return .infinity }
        // Bubbles keep their read receipts beside them, not in a gutter.
        let available = timelineWidth - 32 - (layout == .bubbles ? 0 : ReceiptView.gutter)
        switch layout {
        case .modern:
            return max(120, available - 32 - 10)
        case .irc:
            return max(120, available - IRCRail.words(names: nameWidth))
        case .bubbles:
            // A bubble takes at most four fifths of the width, and no more than reads well.
            let avatar = showsSender ? Bubble.avatarSize + Bubble.avatarGap : 0
            let bubble = min((available - avatar) * 0.8, 620)
            return max(120, bubble - Bubble.tailWidth - Bubble.textInset.leading - Bubble.textInset.trailing)
        }
    }

    /// A bubble at its widest, the room for its tail included.
    static func bubble(in timelineWidth: CGFloat, showsSender: Bool) -> CGFloat {
        content(in: timelineWidth, layout: .bubbles, names: 0, showsSender: showsSender)
            + Bubble.tailWidth + Bubble.textInset.leading + Bubble.textInset.trailing
    }

    /// A strip of pictures, which fills its full rows: to where the words of a message wrap (in
    /// the modern layout the row's empty end has a gap of its own before it), or a bubble's sides.
    static func strip(in timelineWidth: CGFloat, layout: MessageLayout, names nameWidth: CGFloat, showsSender: Bool) -> CGFloat {
        let timelineWidth = timelineWidth > 0 ? timelineWidth : 700
        let content = content(in: timelineWidth, layout: layout, names: nameWidth, showsSender: showsSender)
        return switch layout {
        case .modern: content - ModernRow<EmptyView>.gap
        case .irc: content
        case .bubbles: content + Bubble.textInset.leading + Bubble.textInset.trailing
        }
    }
}
