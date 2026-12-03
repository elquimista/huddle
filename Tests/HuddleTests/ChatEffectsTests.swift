import XCTest
@testable import Huddle

/// Element's chat effects and rainbow messages (ChatEffects.swift): the commands that send them,
/// and which messages bring an effect.
final class ChatEffectsTests: XCTestCase {
    private func action(_ typed: String) -> Result<SlashCommand.Action, SlashCommand.Problem>? {
        guard case .command(let command, let arguments) = SlashCommand.read(typed) else { return nil }
        return command.action(arguments: arguments, ownServer: "example.org")
    }

    func testAMessageBringsAnEffectByItsTypeOrAnEmoji() {
        XCTAssertEqual(ChatEffect.brought(byType: "nic.custom.confetti", body: "Happy birthday!"), .confetti)
        XCTAssertEqual(ChatEffect.brought(byType: "io.element.effects.space_invaders", body: "pew"), .spaceInvaders)
        XCTAssertEqual(ChatEffect.brought(byType: "m.text", body: "Congrats 🎉"), .confetti)
        XCTAssertEqual(ChatEffect.brought(byType: "m.emote", body: "sends fireworks 🎆"), .fireworks)
        // As Element matches: "❄️" (with its emoji form) has "❄" in it.
        XCTAssertEqual(ChatEffect.brought(byType: "m.text", body: "First snow ❄️"), .snowfall)
        XCTAssertNil(ChatEffect.brought(byType: "m.text", body: "Lunch at noon?"))
    }

    func testTheyAreSentAsElementSendsThem() {
        XCTAssertEqual(ChatEffect.allCases.map(\.messageType),
                       ["nic.custom.confetti", "nic.custom.fireworks", "io.element.effect.rainfall",
                        "io.element.effect.snowfall", "io.element.effects.space_invaders", "io.element.effect.hearts"])
        // With nothing typed: an action saying so, with an emoji that brings it for everyone.
        for effect in ChatEffect.allCases {
            XCTAssertEqual(ChatEffect.brought(byType: "m.emote", body: effect.fallback), effect, effect.fallback)
        }
    }

    func testTheCommands() {
        guard case .success(.effect(.confetti, nil))? = action("/confetti"),
              case .success(.effect(.hearts, "love you"))? = action("/hearts love you"),
              case .success(.effect(.spaceInvaders, nil))? = action("/spaceinvaders"),
              case .success(.rainbow("hello", false))? = action("/rainbow hello"),
              case .success(.rainbow("waves", true))? = action("/rainbowme waves"),
              case .failure? = action("/rainbow") else {
            return XCTFail("\(String(describing: action("/confetti")))")
        }
        // One Return runs an effect's command on its own, as it needs nothing after it.
        XCTAssertEqual(SlashCommand.typedInFull("/confetti"), .confetti)
        XCTAssertNil(SlashCommand.typedInFull("/rainbow"))
    }

    func testARainbowGoesRoundTheColourWheelOnce() {
        // As Element colours "rain": the same colours, at CIELAB lightness 75.
        XCTAssertEqual(Rainbow.html(for: "rain"),
                       "<font color=\"#ff00be\">r</font><font color=\"#e0b500\">a</font>"
                       + "<font color=\"#00e6b6\">i</font><font color=\"#00caff\">n</font>")
        // Spaces as they are; what HTML would read otherwise, escaped.
        let html = Rainbow.html(for: "a <b")
        XCTAssertTrue(html.contains("</font> <font"), html)
        XCTAssertTrue(html.contains("&lt;"), html)
        XCTAssertEqual(Rainbow.html(for: ""), "")
    }
}

/// Each effect's pieces (EffectParticles): falling or rising the whole height of the
/// conversation, from out of sight to out of sight, however tall it is, and across the whole width.
final class EffectParticlesTests: XCTestCase {
    /// The same particles each run.
    private struct Seeded: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    private func particles(_ effect: ChatEffect) -> EffectParticles {
        var generator = Seeded(state: 7)
        return EffectParticles(effect, using: &generator)
    }

    private let travelling: [ChatEffect] = [.rainfall, .snowfall, .confetti, .spaceInvaders, .hearts]

    func testEachGoesFromOutOfSightToOutOfSight() {
        for effect in travelling {
            let shown = particles(effect)
            for height in [300.0, 700, 1400] {
                let size = CGSize(width: 800, height: height)
                for particle in shown.particles {
                    let end = particle.born + shown.crossing(particle)
                    XCTAssertNil(shown.placement(of: particle, at: particle.born - 0.01, in: size))
                    XCTAssertNil(shown.placement(of: particle, at: end + 0.01, in: size))
                    let first = shown.placement(of: particle, at: particle.born, in: size)!.point.y
                    let last = shown.placement(of: particle, at: end - 0.001, in: size)!.point.y
                    // The whole of it: a drop's tail above it, the others about their middle.
                    let above = effect == .rainfall ? particle.size : particle.size / 2
                    let below = effect == .rainfall ? 0 : particle.size / 2
                    if effect == .hearts {
                        XCTAssertGreaterThan(first - particle.size / 2, height, "\(effect)")
                        XCTAssertLessThan(last + particle.size / 2, 0, "\(effect)")
                    } else {
                        XCTAssertLessThan(first + below, 0, "\(effect)")
                        XCTAssertGreaterThan(last - above, height, "\(effect)")
                    }
                }
            }
        }
    }

    func testEachSpreadsAcrossTheWidth() {
        for effect in travelling {
            let shown = particles(effect)
            let size = CGSize(width: 400, height: 900)
            // Where each is halfway: some in each quarter, the right as much as the left.
            let halfway = shown.particles.compactMap { particle in
                shown.placement(of: particle, at: particle.born + shown.crossing(particle) / 2, in: size)?.point.x
            }
            for quarter in 0..<4 {
                XCTAssertTrue(halfway.contains { Int($0 / 100) == quarter }, "\(effect), quarter \(quarter)")
            }
            let left = halfway.filter { $0 < 200 }.count, right = halfway.filter { $0 >= 200 }.count
            XCTAssertLessThan(abs(left - right), halfway.count / 4, "\(effect): \(left) left, \(right) right")
        }
    }

    func testRainReachesBothBottomCorners() {
        let rain = particles(.rainfall)
        let size = CGSize(width: 400, height: 900)
        let crossings = rain.particles.compactMap { drop -> Double? in
            let time = drop.born + (1 + EffectParticles.margin) / drop.speed
            return rain.placement(of: drop, at: time, in: size).map { Double($0.point.x) }
        }
        XCTAssertTrue(crossings.contains { $0 < 40 }, "bottom left")
        XCTAssertTrue(crossings.contains { $0 > 360 && $0 < 400 }, "bottom right")
    }

    func testFireworksBurstLeftMiddleAndRight() {
        let fireworks = particles(.fireworks)
        let bursts = Set(fireworks.particles.map(\.x))
        XCTAssertEqual(bursts.count, 6)
        XCTAssertEqual(bursts.filter { $0 < 0.35 }.count, 2)
        XCTAssertEqual(bursts.filter { $0 > 0.65 }.count, 2)
        // Each spark fades out as it goes.
        let spark = fireworks.particles[0]
        let size = CGSize(width: 800, height: 600)
        XCTAssertEqual(fireworks.placement(of: spark, at: spark.born, in: size)?.opacity, 1)
        XCTAssertLessThan(fireworks.placement(of: spark, at: spark.born + spark.lifetime * 0.95, in: size)!.opacity, 0.15)
    }

    func testHowLongEachTakes() {
        func crossings(_ effect: ChatEffect) -> ClosedRange<Double> {
            let shown = particles(effect)
            let times = shown.particles.map(shown.crossing)
            return times.min()!...times.max()!
        }
        XCTAssertTrue((4...6.2).contains(crossings(.snowfall).lowerBound) && crossings(.snowfall).upperBound <= 6.2)
        XCTAssertLessThan(crossings(.rainfall).upperBound, 1.1)
        XCTAssertTrue(crossings(.confetti).lowerBound >= 2.5 && crossings(.confetti).upperBound <= 4)
        XCTAssertTrue(crossings(.hearts).lowerBound >= 3.5 && crossings(.hearts).upperBound <= 5.1)
        XCTAssertTrue(crossings(.spaceInvaders).lowerBound >= 5 && crossings(.spaceInvaders).upperBound <= 7.8)
        for (effect, most) in [(ChatEffect.snowfall, 11.5), (.rainfall, 5), (.confetti, 7.5), (.hearts, 8.5),
                               (.spaceInvaders, 12), (.fireworks, 4.4)] {
            XCTAssertLessThan(particles(effect).duration, most, "\(effect)")
        }
    }
}
