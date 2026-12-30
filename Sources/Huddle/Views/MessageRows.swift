import Perception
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

    var body: some View { WithPerceptionTracking {
        HStack(alignment: .top, spacing: Self.gap) {
            if message.showsHeader {
                SenderButton(message: message, timeline: timeline, media: media) {
                    AvatarView(media: media, url: message.senderAvatarURL, name: message.senderName, seed: message.sender,
                               size: Self.avatar)
                }
            } else {
                Color.clear.frame(width: Self.avatar, height: 1)
            }
            LastLineColumn(spacing: 3) {
                if message.showsHeader {
                    HStack(alignment: .level, spacing: 6) {
                        SenderButton(message: message, timeline: timeline, media: media) {
                            Text(message.senderName)
                                .fontWeight(.semibold)
                                .foregroundStyle(NameColors.shared.color(for: message.sender, inRoom: timeline.roomID))
                        }
                        .level()
                        Text(message.date.formatted(date: .omitted, time: .shortened))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .level(.caption1)
                        marks
                    }
                }
                content
            }
            Spacer(minLength: 0)
        }
    } }
}

/// The IRC layout: time, sender, text on one line, with the names in a column so the text lines up
/// (`IRCColumns`). Yours at the right, the other way round, in most rooms (`OwnSide`).
struct IRCRow<Content: View>: View {
    let message: MessageRow
    /// The time shown.
    let date: Date
    let timeline: RoomTimeline
    let media: MediaLoader
    @ViewBuilder let content: Content
    @Environment(\.ircNameWidth) private var nameWidth
    @Environment(\.ircOwnNameWidth) private var ownNameWidth

    var body: some View { WithPerceptionTracking {
        // The time and the name are level with each other, and with the middle of the words, or of a
        // picture or an audio player.
        HStack(alignment: .rowMiddle, spacing: IRCColumns.gap) {
            if timeline.isAtRight(message) {
                VStack(alignment: .trailing, spacing: 3) { content }
                    .background { SentGlow() }
                    .frame(maxWidth: .infinity, alignment: .trailing)
                HStack(alignment: .level, spacing: IRCColumns.afterTime) {
                    name.frame(width: ownNameWidth, alignment: .leading)
                    time.frame(width: IRCColumns.time, alignment: .leading)
                }
                .alignmentGuide(.rowMiddle) { $0[.level] }
            } else {
                HStack(alignment: .level, spacing: IRCColumns.afterTime) {
                    time.frame(width: IRCColumns.time, alignment: .trailing)
                    name.frame(width: nameWidth, alignment: .trailing)
                }
                .alignmentGuide(.rowMiddle) { $0[.level] }
                VStack(alignment: .leading, spacing: 3) { content }
                    .background { SentGlow() }
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    } }

    private var time: some View {
        Text(date.formatted(date: .omitted, time: .shortened))
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .lineLimit(1)
            .level(.caption1)
    }

    private var name: some View {
        SenderButton(message: message, timeline: timeline, media: media) {
            SenderColumnName(message: message, roomID: timeline.roomID)
        }
        .level()
        .help(message.sender)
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
    @Environment(\.timelineWidth) private var timelineWidth

    /// The least room kept free beside a bubble. On macOS 12, whose bubbles have no cap of their
    /// own (`widthCap`), as much as leaves the bubble no more than its widest.
    private var beside: CGFloat {
        let least: CGFloat = 56
        if #available(macOS 13.0, *), !MeasuredLayout.isNeeded { return least }
        guard timelineWidth > 0 else { return least }
        let width = TimelineView.messagesWidth(in: timelineWidth)
        let avatar = showsSender ? Bubble.avatarSize + Bubble.avatarGap : 0
        return max(least, width - 2 * ConversationTableController.margin - avatar - Bubble.avatarGap
                   - MessageLayoutWidths.bubble(in: width, showsSender: showsSender))
    }

    var body: some View { WithPerceptionTracking {
        VStack(alignment: first.isOwn ? .trailing : .leading, spacing: 3) {
            if first.startsAfterPause {
                // As a date is.
                Text(first.date.formatted(date: .omitted, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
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
                if first.isOwn { Spacer(minLength: beside) }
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
                if !first.isOwn { Spacer(minLength: beside) }
            }
        }
    } }
}

/// The sender's name or picture, which shows their card on a click.
struct SenderButton<Label: View>: View {
    let message: MessageRow
    let timeline: RoomTimeline
    let media: MediaLoader
    @ViewBuilder let label: () -> Label

    var body: some View { WithPerceptionTracking {
        PersonCardButton(userID: message.sender, timeline: timeline, media: media, avatarURL: message.senderAvatarURL, label: label)
    } }
}

/// Read receipts and ticks beside the last bubble, on its open side, level with its last line:
/// just outside the bubble's edge, either side. (From the width: a guide set first would move the
/// other.)
struct BesideBubble: ViewModifier {
    var widthChanged: (CGFloat) -> Void = { _ in }

    func body(content: Content) -> some View { WithPerceptionTracking {
        content
            .fixedSize()
            .compatOnGeometryChange(for: CGFloat.self, of: \.size.width) { widthChanged($0) }
            .alignmentGuide(.lastBubbleLeading) { $0.width + 6 }
            .alignmentGuide(.lastBubbleTrailing) { _ in -6 }
            .levelWithLastLine()
    } }
}

/// The space around a row of messages.
struct MessageRowSpace: ViewModifier {
    let layout: MessageLayout
    /// Whether someone starts to talk there.
    let startsRun: Bool
    /// Room at its end for read receipts, so they never sit on top of the text
    /// (`MessageLayoutWidths.gutter`); none where yours is beside it, which has the row's.
    let gutter: CGFloat

    /// Space above: more where a run of one person's messages starts.
    static func top(_ layout: MessageLayout, startsRun: Bool) -> CGFloat {
        switch layout {
        case .modern: startsRun ? 9 : 3
        case .bubbles: startsRun ? 8 : 1
        case .irc: 3
        }
    }

    static func bottom(_ layout: MessageLayout) -> CGFloat { layout == .bubbles ? 1 : 3 }

    func body(content: Content) -> some View { WithPerceptionTracking {
        content
            .padding(.trailing, gutter)
            .padding(.top, Self.top(layout, startsRun: startsRun))
            .padding(.bottom, Self.bottom(layout))
    } }
}

/// How wide messages can be in each layout, in a conversation of some width.
@MainActor
enum MessageLayoutWidths {
    /// The read receipts' room at the right of the rows. Bubbles have theirs beside each bubble
    /// instead, so yours reach the margin as others' do. In the IRC layout yours end at it, so it's
    /// no wider than the ticks or the one face there can be in a chat between two.
    static func gutter(_ layout: MessageLayout, isOneToOne: Bool) -> CGFloat {
        switch layout {
        case .modern: ReceiptView.gutter
        case .bubbles: 0
        case .irc: isOneToOne ? 24 : ReceiptView.gutter
        }
    }

    /// What is left for the message itself once the margins, the read-receipt gutter and the
    /// avatar (or, in the IRC layout, the time and the name, in a column this wide) have taken theirs.
    static func content(in timelineWidth: CGFloat, layout: MessageLayout, names nameWidth: CGFloat, showsSender: Bool,
                        isOneToOne: Bool) -> CGFloat {
        guard timelineWidth > 0 else { return .infinity }
        let available = timelineWidth - 32 - gutter(layout, isOneToOne: isOneToOne)
        switch layout {
        case .modern:
            // The row's empty end has a gap of its own before it.
            return max(120, available - ModernRow<EmptyView>.avatar - 2 * ModernRow<EmptyView>.gap)
        case .irc:
            return max(120, available - IRCColumns.words(names: nameWidth))
        case .bubbles:
            // A bubble takes at most four fifths of the width, and no more than reads well.
            let avatar = showsSender ? Bubble.avatarSize + Bubble.avatarGap : 0
            let bubble = min((available - avatar) * 0.8, 620)
            return max(120, bubble - Bubble.tailWidth - Bubble.textInset.leading - Bubble.textInset.trailing)
        }
    }

    /// A bubble at its widest, the room for its tail included.
    static func bubble(in timelineWidth: CGFloat, showsSender: Bool) -> CGFloat {
        content(in: timelineWidth, layout: .bubbles, names: 0, showsSender: showsSender, isOneToOne: false)
            + Bubble.tailWidth + Bubble.textInset.leading + Bubble.textInset.trailing
    }

    /// A strip of pictures, which fills its full rows: to where the words of a message wrap, or a
    /// bubble's sides.
    /// - Parameter isWhole: how wide its row is instead, in the IRC layout, up to its other end.
    static func strip(in timelineWidth: CGFloat, layout: MessageLayout, side: IRCSide, showsSender: Bool,
                      isOneToOne: Bool, isWhole: Bool = false) -> CGFloat {
        let timelineWidth = timelineWidth > 0 ? timelineWidth : 700
        let content = content(in: timelineWidth, layout: layout, names: side.names, showsSender: showsSender, isOneToOne: isOneToOne)
        return switch layout {
        case .modern: content
        case .irc: isWhole ? content : side.widestPictures(in: content)
        case .bubbles: content + Bubble.textInset.leading + Bubble.textInset.trailing
        }
    }
}
