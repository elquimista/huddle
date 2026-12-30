import Perception
import SwiftUI

/// A message sent from here comes in from the composer: it rises into its place as it fades in, and
/// in the IRC layout, where yours can land beside someone else's with no new row to tell of it, its
/// words are lit for a moment (`SentGlow`). At full strength, so it's plain to see that it went; it's
/// dimmed only if it hasn't got to the server a while later.
///
/// Decided as its view is first made, from then on the same: a message that was there already is
/// drawn as it is, with nothing around it.
struct SentArrival: ViewModifier {
    let rowID: String
    let timeline: RoomTimeline
    let layout: MessageLayout
    /// Not on the server yet, and not showing how far it is itself, as pictures and files do.
    let isSending: Bool

    /// How long a message can be on its way before it's dimmed.
    private static let patience: TimeInterval = 1.5
    /// From how far under its place it comes.
    private static let rise: CGFloat = 28

    @State private var wasUnsent: Bool
    @State private var progress: Double
    @State private var glow: Double
    @State private var isDim: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(rowID: String, message: MessageRow, timeline: RoomTimeline, layout: MessageLayout, isSending: Bool) {
        self.rowID = rowID
        self.timeline = timeline
        self.layout = layout
        self.isSending = isSending
        let isNew = message.sendState != nil && timeline.justSent.contains(rowID)
        _wasUnsent = State(initialValue: message.sendState != nil)
        _progress = State(initialValue: isNew ? 0 : 1)
        _glow = State(initialValue: isNew && layout == .irc ? 1 : 0)
        _isDim = State(initialValue: isSending && Date().timeIntervalSince(message.date) > Self.patience)
    }

    func body(content: Content) -> some View { WithPerceptionTracking {
        if wasUnsent {
            content
                .environment(\.sentGlow, glow)
                .modifier(Arriving(progress: progress, rise: reduceMotion ? 0 : Self.rise, grows: layout == .bubbles && !reduceMotion))
                .modifier(FadeEffect(opacity: isDim ? 0.55 : 1))
                .onAppear(perform: comeIn)
                .task(id: isSending) {
                    guard isDim != isSending else { return }
                    if isSending { try? await Task.sleep(for: .seconds(Self.patience)) }
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeOut(duration: 0.3 * Motion.slowdown)) { isDim = isSending }
                }
        } else {
            content
        }
    } }

    private func comeIn() {
        guard progress < 1 else { return }
        timeline.justSent.cameIn(rowID)
        withAnimation(reduceMotion ? .easeOut(duration: 0.2 * Motion.slowdown) : Motion.sent) { progress = 1 }
        withAnimation(.easeOut(duration: 0.9 * Motion.slowdown).delay(0.45 * Motion.slowdown)) { glow = 0 }
    }

    /// Every frame worked out by SwiftUI, as in `AnyTransition.fade`.
    private struct Arriving: ViewModifier, Animatable {
        var progress: Double
        let rise: CGFloat
        /// A bubble grows out of its tail's corner.
        let grows: Bool

        var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }

        func body(content: Content) -> some View {
            content
                .scaleEffect(grows ? 0.8 + 0.2 * progress : 1, anchor: .bottomTrailing)
                .offset(y: rise * (1 - progress))
                // There well before it has settled.
                .opacity(min(1, max(0, progress * 1.8)))
        }
    }
}

extension EnvironmentValues {
    /// How brightly the words of a message just sent are lit; nil for any other.
    @Entry var sentGlow: Double?
}

/// Behind the words of a message just sent, in the IRC layout.
struct SentGlow: View {
    @Environment(\.sentGlow) private var glow

    var body: some View { WithPerceptionTracking {
        if let glow {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.accentColor.opacity(0.22))
                .padding(.horizontal, -7)
                .padding(.vertical, -2.5)
                .modifier(FadeEffect(opacity: glow))
        }
    } }
}
