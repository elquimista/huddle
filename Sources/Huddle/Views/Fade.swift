import Perception
import SwiftUI

extension AnyTransition {
    /// Fades in or out, as `.opacity` does, but with SwiftUI working out every frame itself. In the
    /// conversation's table (`ConversationTableController`), `.opacity` going out ran one frame
    /// and stopped, SwiftUI waiting on an end that never came, and what was fading out (a message
    /// lit up after a jump) stayed on screen; SwiftUI seems to hand that animation to Core
    /// Animation, whose animations the table's cells don't keep. This one always runs to its end.
    /// For what a conversation's rows and read receipts show, in either kind of conversation.
    static var fade: AnyTransition {
        .modifier(active: FadeEffect(opacity: 0), identity: FadeEffect(opacity: 1))
    }
}

struct FadeEffect: ViewModifier, Animatable {
    var opacity: Double

    var animatableData: Double {
        get { opacity }
        set { opacity = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(opacity)
    }
}
