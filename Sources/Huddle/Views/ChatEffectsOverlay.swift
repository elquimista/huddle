import SwiftUI

/// Plays chat effects over the conversation (ChatEffects.swift), drawn frame by frame
/// (EffectParticles) so each goes across the whole of it: over the messages, taking no clicks,
/// for a few seconds. Not with Reduce Motion, as Element plays none then.
struct ChatEffectsOverlay: View {
    /// The effect to play, nil for none: one that came more than a moment ago isn't played.
    let effect: PlayedEffect?
    @State private var playing: (particles: EffectParticles, start: Date, id: UUID)?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Color.clear
            if let playing {
                ChatEffectCanvas(particles: playing.particles, start: playing.start)
                    .id(playing.id)
            }
        }
        .allowsHitTesting(false)
        .onChanged(of: effect, initial: true) { _, effect in play(effect) }
        .task(id: playing?.id) {
            guard let shown = playing else { return }
            try? await Task.sleep(for: .seconds(shown.particles.duration + 0.2))
            if playing?.id == shown.id { playing = nil }
        }
    }

    private func play(_ effect: PlayedEffect?) {
        guard let effect, Date().timeIntervalSince(effect.at) < 2, !reduceMotion else { return }
        playing = (EffectParticles(effect.effect), Date(), UUID())
    }
}

/// An effect, a frame each screen refresh, from when it started.
struct ChatEffectCanvas: View {
    let particles: EffectParticles
    let start: Date
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        SwiftUI.TimelineView(.animation) { timeline in
            Canvas { context, size in
                ChatEffectCanvas.draw(particles, in: &context, size: size, at: timeline.date.timeIntervalSince(start),
                                      dark: colorScheme == .dark)
            }
        }
    }

    /// Confetti's and fireworks' colours.
    static let colors: [Color] = [.red, .orange, .yellow, .green, .teal, .blue, .purple, .pink]
    static let hearts = ["💝", "💖", "💗", "❤️"]
    static let invaders = ["👾", "👾", "👾", "🛸"]
    /// The size emoji are set at, then scaled to each one's.
    private static let emojiSize = 40.0

    /// Drops as slanting strokes; flakes as dots, white in the dark, icy blue on white; confetti
    /// as tumbling strips; sparks as streaks, shortening and fading; hearts and invaders as emoji, rocking.
    static func draw(_ particles: EffectParticles, in context: inout GraphicsContext, size: CGSize, at time: Double,
                     dark: Bool) {
        let drop = dark ? Color(red: 0.62, green: 0.76, blue: 1).opacity(0.6) : Color(red: 0.2, green: 0.47, blue: 0.9).opacity(0.55)
        let flake = dark ? Color.white.opacity(0.92) : Color(red: 0.84, green: 0.9, blue: 0.97)
        let edge = dark ? Color.clear : Color(red: 0.42, green: 0.56, blue: 0.74).opacity(0.55)
        let symbols = particles.effect == .hearts ? hearts : particles.effect == .spaceInvaders ? invaders : []
        let emoji = symbols.map { context.resolve(Text($0).font(.system(size: emojiSize))) }
        for particle in particles.particles {
            guard let placed = particles.placement(of: particle, at: time, in: size) else { continue }
            let point = placed.point
            switch particles.effect {
            case .rainfall:
                var stroke = Path()
                stroke.move(to: point)
                stroke.addLine(to: CGPoint(x: point.x + EffectParticles.slant * particle.size, y: point.y - particle.size))
                context.stroke(stroke, with: .color(drop), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
            case .snowfall:
                let dot = Path(ellipseIn: CGRect(x: point.x - particle.size / 2, y: point.y - particle.size / 2,
                                                 width: particle.size, height: particle.size))
                context.fill(dot, with: .color(flake))
                context.stroke(dot, with: .color(edge), lineWidth: 0.75)
            case .confetti:
                var piece = context
                piece.translateBy(x: point.x, y: point.y)
                piece.rotate(by: .radians(placed.rotation))
                piece.scaleBy(x: 1, y: max(0.12, abs(placed.flip)))
                let strip = CGRect(x: -particle.size / 2, y: -particle.size * 0.22, width: particle.size, height: particle.size * 0.44)
                piece.fill(Path(roundedRect: strip, cornerRadius: 1), with: .color(colors[particle.look % colors.count]))
            case .fireworks:
                var spark = context
                spark.opacity = placed.opacity
                var streak = Path()
                streak.move(to: point)
                streak.addLine(to: CGPoint(x: point.x + placed.trail.width, y: point.y + placed.trail.height))
                spark.stroke(streak, with: .color(colors[particle.look % colors.count]),
                             style: StrokeStyle(lineWidth: particle.size * 0.75, lineCap: .round))
            case .hearts, .spaceInvaders:
                var piece = context
                piece.translateBy(x: point.x, y: point.y)
                piece.rotate(by: .radians(placed.rotation))
                piece.scaleBy(x: particle.size / emojiSize, y: particle.size / emojiSize)
                piece.draw(emoji[particle.look % emoji.count], at: .zero, anchor: .center)
            }
        }
    }
}
