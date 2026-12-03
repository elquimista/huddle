import Foundation

/// Element's chat effects: confetti and the like across the conversation, as a message brings
/// them. One is sent with its command ("/confetti Happy birthday!"), as a message of the effect's
/// own type, or, with nothing typed after it, as an action saying so with the effect's emoji
/// ("* Alice sends confetti 🎉"). Received, it plays for a message of its type, or any message
/// with one of its emoji in it, as in Element: only for one that arrives while the room is open
/// (in the room itself, not in a thread), and only while Element's "Show chat effects" is on
/// (ElementPreferences.swift) and Reduce Motion is off.
enum ChatEffect: String, CaseIterable, Identifiable {
    case confetti, fireworks, rainfall, snowfall, spaceInvaders = "spaceinvaders", hearts

    var id: String { rawValue }

    /// The type of message that brings it, as Element sends it.
    var messageType: String {
        switch self {
        case .confetti: "nic.custom.confetti"
        case .fireworks: "nic.custom.fireworks"
        case .rainfall: "io.element.effect.rainfall"
        case .snowfall: "io.element.effect.snowfall"
        case .spaceInvaders: "io.element.effects.space_invaders"
        case .hearts: "io.element.effect.hearts"
        }
    }

    /// The emoji that bring it in any message, as Element has them.
    var emoji: [String] {
        switch self {
        case .confetti: ["🎊", "🎉"]
        case .fireworks: ["🎆"]
        case .rainfall: ["🌧️", "⛈️", "🌦️"]
        case .snowfall: ["❄", "🌨"]
        case .spaceInvaders: ["👾", "🌌"]
        case .hearts: ["💝"]
        }
    }

    /// The action sent with nothing typed after its command, in Element's words.
    var fallback: String {
        switch self {
        case .confetti: "sends confetti 🎉"
        case .fireworks: "sends fireworks 🎆"
        case .rainfall: "sends rainfall 🌧️"
        case .snowfall: "sends snowfall ❄"
        case .spaceInvaders: "sends space invaders 👾"
        case .hearts: "sends hearts 💝"
        }
    }

    /// What its command does, for its suggestion.
    var summary: String {
        switch self {
        case .spaceInvaders: "Sends the message with a space-themed effect"
        default: "Sends the message with \(rawValue)"
        }
    }

    /// The effect a message brings, if any: by its type, or by an emoji in its text, matched as
    /// Element matches them (code unit by code unit: "❄️" has "❄" in it).
    static func brought(byType messageType: String, body: String) -> ChatEffect? {
        allCases.first { $0.messageType == messageType }
            ?? allCases.first { effect in
                effect.emoji.contains { (body as NSString).range(of: $0, options: .literal).location != NSNotFound }
            }
    }
}

/// One effect to play, told apart from the last of the same kind, and when it came: only one just
/// come plays (a room shown again doesn't play the last again).
struct PlayedEffect: Equatable {
    let effect: ChatEffect
    let id = UUID()
    let at = Date()
}

/// A message coloured as a rainbow (/rainbow, /rainbowme), as Element colours one: each character
/// its own colour, round the colour wheel once over the message, all equally light (CIELAB's
/// lightness 75), as `<font color>`. Spaces as they are.
enum Rainbow {
    static func html(for text: String) -> String {
        let characters = Array(text)
        guard !characters.isEmpty else { return "" }
        let step = 2 * Double.pi / Double(characters.count)
        return characters.enumerated().map { index, character -> String in
            if character == " " { return " " }
            if character == "\n" { return "<br>" }
            let hue = Double(index) * step
            let (red, green, blue) = rgb(lightness: 75, a: 127 * cos(hue), b: 127 * sin(hue))
            let escaped = String(character).replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
            return String(format: "<font color=\"#%02x%02x%02x\">", red, green, blue) + escaped + "</font>"
        }.joined()
    }

    /// CIELAB (D65) to sRGB, each 0 to 255, as Element converts it.
    static func rgb(lightness: Double, a: Double, b: Double) -> (Int, Int, Int) {
        func fromLab(_ value: Double) -> Double { value > 0.2069 ? pow(value, 3) : 0.1284 * value - 0.01771 }
        func gamma(_ value: Double) -> Int {
            let shown = value <= 0.0031308 ? 255 * 12.92 * value : 255 * (1.055 * pow(value, 1 / 2.4) - 0.055)
            return Int(max(0, min(255, shown.rounded())))
        }
        let y0 = (lightness + 16) / 116
        let x = fromLab(y0 + a / 500) * 0.9505
        let z = fromLab(y0 - b / 200) * 1.089
        let y = fromLab(y0)
        return (gamma(3.24096994 * x - 1.53738318 * y - 0.49861076 * z),
                gamma(-0.96924364 * x + 1.8759675 * y + 0.04155506 * z),
                gamma(0.05563008 * x - 0.20397696 * y + 1.05697151 * z))
    }
}

/// An effect's pieces, drawn frame by frame over the conversation (ChatEffectsOverlay), each
/// timed by the conversation's height, so they go all the way whatever its size: rain, snow,
/// confetti and space invaders fall from out of sight above it to out of sight below; hearts rise
/// from below to above; fireworks burst left, middle and right in turn. Snow takes four to six
/// seconds to fall, swaying; rain under a second, slanting; confetti three or so, tumbling. Fewer
/// start towards the end, so an effect eases off rather than ending all at once.
struct EffectParticles {
    struct Particle {
        /// Seconds after the start.
        var born: Double
        /// Where it starts across, as a share of the width (for rain, of the width and how far a
        /// drop slants, so drops reach both bottom corners); for a firework, where it bursts.
        var x: Double
        /// For a firework, how far down it bursts, as a share of the height.
        var y = 0.0
        /// Shares of the height a second; for a firework's spark, how far it flies, as a share
        /// of the conversation's shorter side.
        var speed: Double
        /// Points: a drop's length, otherwise how wide it is.
        var size: Double
        /// Its sway, points either way, how long one sway takes, and where in it it starts.
        var sway = 0.0
        var swayPeriod = 1.0
        var phase = 0.0
        /// Confetti's tumbling, radians a second; a heart's or an invader's rocking, radians
        /// either way.
        var spin = 0.0
        /// A firework's spark: which way it flies, and for how long.
        var angle = 0.0
        var lifetime = 0.0
        /// Its colour or emoji, of the effect's (ChatEffectsOverlay).
        var look = 0
    }

    /// Where one is at a moment, and how.
    struct Placement {
        var point: CGPoint
        var rotation = 0.0
        /// Confetti turning over: 1 face on, 0 edge on.
        var flip = 1.0
        var opacity = 1.0
        /// A spark's streak, back the way it came: longer the faster it's going.
        var trail = CGSize.zero
    }

    let effect: ChatEffect
    let particles: [Particle]
    /// Above and below the conversation, as a share of its height: where each starts and ends,
    /// out of sight.
    static let margin = 0.08
    /// How far rain slants as it falls, as a share of the distance it falls.
    static let slant = 0.12

    init(_ effect: ChatEffect) {
        var generator = SystemRandomNumberGenerator()
        self.init(effect, using: &generator)
    }

    init(_ effect: ChatEffect, using generator: inout some RandomNumberGenerator) {
        self.effect = effect
        func random(_ range: ClosedRange<Double>) -> Double { .random(in: range, using: &generator) }
        func either() -> Double { Bool.random(using: &generator) ? 1 : -1 }
        // Most at first, then fewer and fewer.
        func born(within seconds: Double) -> Double { seconds * (1 - (1 - random(0...1)).squareRoot()) }
        func drifting(_ count: Int, within seconds: Double, speed: ClosedRange<Double>, size: ClosedRange<Double>,
                      sway: ClosedRange<Double>, swayPeriod: ClosedRange<Double>, spin: ClosedRange<Double>) -> [Particle] {
            (0..<count).map { _ in
                Particle(born: born(within: seconds), x: random(0...1), speed: random(speed), size: random(size),
                         sway: random(sway), swayPeriod: random(swayPeriod), phase: random(0...(2 * .pi)),
                         spin: random(spin) * either(), look: Int(random(0...999)))
            }
        }
        switch effect {
        case .rainfall:
            particles = (0..<300).map { _ in
                Particle(born: born(within: 3.5), x: random(0...1), speed: random(1.1...1.6), size: random(14...22))
            }
        case .snowfall:
            particles = drifting(100, within: 5, speed: 0.19...0.28, size: 4...9, sway: 6...18, swayPeriod: 2...4, spin: 0...0)
        case .confetti:
            particles = drifting(220, within: 3, speed: 0.3...0.44, size: 7...12, sway: 6...20, swayPeriod: 1.2...2.4,
                                 spin: 3...7)
        case .spaceInvaders:
            particles = drifting(45, within: 4, speed: 0.15...0.21, size: 22...34, sway: 8...24, swayPeriod: 3...5,
                                 spin: 0.1...0.3)
        case .hearts:
            particles = drifting(60, within: 3, speed: 0.23...0.32, size: 18...34, sway: 10...25, swayPeriod: 2...3.5,
                                 spin: 0.1...0.3)
        case .fireworks:
            // Six bursts, left, middle and right in turn, each in its own colour.
            var places: [Double] = []
            for _ in 0..<2 { places += [0.22, 0.5, 0.78].shuffled(using: &generator) }
            particles = places.enumerated().flatMap { index, place in
                let at = Double(index) * 0.45 + random(0...0.1)
                let x = place + random(-0.06...0.06), y = random(0.2...0.5)
                return (0..<80).map { _ in
                    Particle(born: at, x: x, y: y, speed: 0.24 * random(0.2...1).squareRoot(), size: random(2.5...4.5),
                             angle: random(0...(2 * .pi)), lifetime: random(1.2...1.8), look: index)
                }
            }
        }
    }

    /// How long one shows: from just beyond one edge to just beyond the other, or a spark's life.
    func crossing(_ particle: Particle) -> Double {
        effect == .fireworks ? particle.lifetime : (1 + 2 * Self.margin) / particle.speed
    }

    /// When the last has gone.
    var duration: Double { particles.map { $0.born + crossing($0) }.max() ?? 0 }

    /// Where one is at a time, in points from the top left, and how: nil before it starts, or
    /// once it's gone.
    func placement(of particle: Particle, at time: Double, in size: CGSize) -> Placement? {
        let age = time - particle.born
        guard age >= 0, age <= crossing(particle) else { return nil }
        let swing = sin(2 * .pi * age / particle.swayPeriod + particle.phase)
        let across = particle.x * size.width + particle.sway * swing
        // How far along from one edge to the other, out of sight at both ends.
        let along = (age * particle.speed - Self.margin) * size.height
        switch effect {
        case .rainfall:
            let slanting = Self.slant * (1 + 2 * Self.margin) * size.height
            return Placement(point: CGPoint(x: particle.x * (size.width + slanting) - Self.slant * age * particle.speed * size.height,
                                            y: along))
        case .snowfall:
            return Placement(point: CGPoint(x: across, y: along))
        case .confetti:
            return Placement(point: CGPoint(x: across, y: along), rotation: particle.spin * age + particle.phase,
                             flip: cos(1.7 * particle.spin * age + particle.phase))
        case .spaceInvaders:
            return Placement(point: CGPoint(x: across, y: along), rotation: particle.spin * swing)
        case .hearts:
            return Placement(point: CGPoint(x: across, y: size.height - along), rotation: particle.spin * swing)
        case .fireworks:
            // Out fast, slowing, then falling a little as it fades.
            let reach = particle.speed * min(size.width, size.height)
            let out = reach * (1 - exp(-3.5 * age))
            // Its streak: as far as it goes in a moment, but no further back than where it burst.
            let streak = min(reach * 3.5 * exp(-3.5 * age) * 0.06, out)
            return Placement(point: CGPoint(x: particle.x * size.width + cos(particle.angle) * out,
                                            y: particle.y * size.height + sin(particle.angle) * out + 0.05 * size.height * age * age),
                             opacity: max(0, 1 - pow(age / particle.lifetime, 2)),
                             trail: CGSize(width: -cos(particle.angle) * streak, height: -sin(particle.angle) * streak))
        }
    }
}
