import SwiftUI
import Perception

/// What a message row can ask the timeline around it to do.
struct MessageActions {
    /// Opens a message's thread. Nil inside a thread, where there is nothing further to open.
    var openThread: ((String) -> Void)?
    /// Starts a reply to a message in the composer.
    var reply: (MessageRow) -> Void
    /// Goes to the message a reply answers.
    var showOriginal: (ReplyPreview) -> Void
    /// Opens an image at full size, with what the timeline is showing of it to start from, and
    /// a way to hide it there (HiddenMedia.swift) for one that's been sent.
    var openImage: (ImageAttachment, NSImage?, (() -> Void)?) -> Void
    /// Starts editing a message in the composer.
    var edit: (MessageRow) -> Void
    /// Asks whether to delete a message, and does.
    var delete: (MessageRow) -> Void
    /// Offers to send a message on to other rooms.
    var forward: (MessageRow) -> Void
    /// Asks whether to ignore whoever sent a message, and does.
    var ignore: (MessageRow) -> Void
    /// Sets a reminder for a message at a time, or (nil) takes it off (Reminders.swift).
    var remind: (MessageRow, Date?) -> Void = { _, _ in }
    /// Asks when to be reminded of a message (Remind Me About This ▸ Custom…).
    var remindAtTime: (MessageRow) -> Void = { _ in }
}

/// The message being answered, shown above a reply: a bar in the sender's colour, their name,
/// and a line of what they said. Clicking it goes to that message.
struct ReplyQuoteView: View {
    let reply: ReplyPreview
    /// True while older history is being loaded to find the message.
    var isSearching = false
    let action: () -> Void
    @State private var isHovering = false
    @Environment(\.nameColorRoom) private var room

    private static let widest: CGFloat = 460

    var body: some View { WithPerceptionTracking {
        Button(action: action) {
            HStack(spacing: 8) {
                Capsule()
                    .fill(reply.tint(inRoom: room))
                    .frame(width: 3)
                VStack(alignment: .leading, spacing: 1) {
                    if reply.state == .ready {
                        Text(reply.senderName)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(reply.tint(inRoom: room))
                    }
                    ReplySnippet(reply: reply)
                }
                if isSearching {
                    ProgressView()
                        .controlSize(.mini)
                        .padding(.leading, 2)
                }
            }
            .padding(.vertical, 3)
            .padding(.trailing, 10)
            // The bar is as tall as the text beside it, no taller.
            .fixedSize(horizontal: false, vertical: true)
            .background(isHovering && reply.state == .ready ? Color.primary.opacity(0.06) : .clear,
                        in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(reply.state != .ready)
        .onHoverInFrontWindow { isHovering = $0 }
        .help(reply.state == .ready ? "Go to this message" : "")
        // No wider than it needs: in a bubble, a short quote keeps the bubble short.
        .widthCap(Self.widest)
        .modifier(LongQuoteWidth(reply: reply, widest: Self.widest))
        .accessibilityLabel(reply.state == .ready ? "In reply to \(reply.senderName): \(reply.text)" : reply.placeholder)
        .accessibilityHint(reply.state == .ready ? "Goes to that message" : "")
    } }
}

/// A quote's width on macOS 12, where `widthCap` does nothing: one whose text is wider than a
/// quote gets is given that much, and takes all of it anyway; a shorter one is left as wide as it is.
private struct LongQuoteWidth: ViewModifier {
    let reply: ReplyPreview
    let widest: CGFloat

    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content
        } else if isLong {
            content.frame(maxWidth: widest, alignment: .leading)
        } else {
            content
        }
    }

    private var isLong: Bool {
        guard reply.state == .ready else { return false }
        // No need to measure all of a long message.
        let text = String(reply.text.prefix(200)) as NSString
        let width = text.size(withAttributes: [.font: NSFont.preferredFont(forTextStyle: .callout)]).width
        // The bar and its gap, the room after the text, and a picture's or file's symbol.
        return width + 11 + 10 + (reply.icon == nil ? 0 : 18) > widest
    }
}

/// Above the composer while writing a reply: who and what is being answered, and a way out.
struct ReplyComposerBar: View {
    let reply: ReplyPreview
    let cancel: () -> Void
    @Environment(\.nameColorRoom) private var room

    var body: some View { WithPerceptionTracking {
        HStack(spacing: 8) {
            Capsule()
                .fill(reply.tint(inRoom: room))
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text("Replying to \(reply.senderName)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(reply.tint(inRoom: room))
                ReplySnippet(reply: reply)
            }
            Spacer(minLength: 8)
            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(.quaternary, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Cancel reply (Esc)")
            .accessibilityLabel("Cancel reply")
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    } }
}

/// Above the composer while editing a message: what it said before, and a way out.
struct EditComposerBar: View {
    let original: ReplyPreview
    let isCaption: Bool
    let cancel: () -> Void

    var body: some View { WithPerceptionTracking {
        HStack(spacing: 8) {
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 3)
            VStack(alignment: .leading, spacing: 1) {
                Text(isCaption ? "Editing caption" : "Editing message")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
                ReplySnippet(reply: original)
            }
            Spacer(minLength: 8)
            Button(action: cancel) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, height: 18)
                    .background(.quaternary, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help("Cancel editing (Esc)")
            .accessibilityLabel("Cancel editing")
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .contain)
    } }
}

/// One line standing for a message: its text, or what kind of thing it is.
struct ReplySnippet: View {
    let reply: ReplyPreview

    var body: some View { WithPerceptionTracking {
        HStack(spacing: 4) {
            if reply.state == .ready, let icon = reply.icon {
                Image(systemName: icon)
                    .font(.caption)
            }
            Text(reply.state == .ready ? reply.text : reply.placeholder)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .foregroundStyle(.secondary)
    } }
}

extension ReplyPreview {
    /// The sender's colour, the same one their name has in the room's conversation.
    @MainActor func tint(inRoom roomID: String?) -> Color {
        state == .ready ? NameColors.shared.color(for: sender, inRoom: roomID) : Color.secondary.opacity(0.5)
    }

    /// What to say in place of the message while it loads, or if it can't be had.
    var placeholder: String {
        state == .loading ? "Loading message…" : "The original message isn’t available"
    }
}
