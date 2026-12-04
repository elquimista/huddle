// Makes Huddle's own sounds, synthesized here so they're Huddle's alone, as .caf files (16-bit PCM,
// as alerts need) into a folder.
//   swift Scripts/make-sounds.swift <out folder> [name…]     (all of them, without names)
// Resources/Sounds/Huddle.caf, the message sound, comes from this: run it with that folder and
// "Huddle" after changing it.
import AVFoundation

let rate = 44_100.0

/// A struck note: partials at multiples of its pitch, each fading at its own speed, as a mallet
/// on wood or metal sounds.
struct Note {
    var at: Double
    var pitch: Double
    var loudness: Double
    /// (multiple of the pitch, loudness, seconds to fade to about a third)
    var partials: [(Double, Double, Double)]
    /// The pitch rising from this multiple of it, over `glide` seconds: a drop of water's "bloop".
    var from = 1.0
    var glide = 0.0
}

/// A mallet on a wooden bar, as a marimba's: the pitch, its fourth harmonic (tuned to it), and a
/// knock that's gone at once.
func mallet(_ at: Double, _ pitch: Double, _ loudness: Double) -> Note {
    Note(at: at, pitch: pitch, loudness: loudness,
         partials: [(1, 1, 0.22), (3.98, 0.30, 0.055), (9.2, 0.07, 0.018)])
}

/// A small bell: the partials of struck metal, not quite multiples of each other.
func bell(_ at: Double, _ pitch: Double, _ loudness: Double) -> Note {
    Note(at: at, pitch: pitch, loudness: loudness,
         partials: [(1, 1, 0.38), (2.0, 0.42, 0.26), (2.76, 0.26, 0.16), (5.4, 0.12, 0.06)])
}

/// A drop: one tone rising quickly, like a bubble.
func drop(_ at: Double, _ pitch: Double, _ loudness: Double) -> Note {
    Note(at: at, pitch: pitch, loudness: loudness, partials: [(1, 1, 0.09), (2, 0.12, 0.05)], from: 0.55, glide: 0.045)
}

/// Huddle's sounds by name. "Huddle" is the message sound: two warm notes rising a fourth, G to C,
/// a knock that says someone's here.
let sounds: [String: [Note]] = [
    "Huddle": [mallet(0, 783.99, 0.8), mallet(0.115, 1046.5, 1)],
    "Huddle Bubble": [drop(0, 880, 0.85), drop(0.1, 1318.5, 1)],
    "Huddle Glint": [bell(0, 1318.5, 0.7), bell(0.055, 1661.2, 0.75), bell(0.11, 1975.5, 0.8)],
]

func render(_ notes: [Note]) -> [Float] {
    // Until the longest partial has faded by about 35 dB.
    let end = notes.map { $0.at + ($0.partials.map(\.2).max() ?? 0) * 4 }.max() ?? 0
    var samples = [Double](repeating: 0, count: Int(end * rate))
    for note in notes {
        let start = Int(note.at * rate)
        for (multiple, loudness, fade) in note.partials {
            var phase = 0.0
            for index in 0..<(samples.count - start) {
                let time = Double(index) / rate
                let rising = note.glide > 0 ? note.from + (1 - note.from) * min(1, time / note.glide) : 1
                phase += 2 * .pi * note.pitch * multiple * rising / rate
                // In over 4 ms, so it doesn't click; then fading.
                let attack = min(1, time / 0.004)
                samples[start + index] += note.loudness * loudness * attack * exp(-time / fade) * sin(phase)
            }
        }
    }
    // As loud as macOS's own alert tones: their first 0.3 s at about -21 dB RMS (Note's -23,
    // Rebound's -19.5), never over -3 dB at its peak; and silent at the end.
    let opening = samples.prefix(Int(0.3 * rate))
    let rms = (opening.map { $0 * $0 }.reduce(0, +) / Double(opening.count)).squareRoot()
    let peak = samples.map(abs).max() ?? 1
    let gain = min(pow(10, -21 / 20) / rms, 0.7 / peak)
    let tail = Int(0.03 * rate)
    return samples.enumerated().map { index, sample in
        let out = Float(sample * gain)
        let left = samples.count - index
        return left < tail ? out * Float(left) / Float(tail) : out
    }
}

let out = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
let names = CommandLine.arguments.count > 2 ? Array(CommandLine.arguments.dropFirst(2)) : sounds.keys.sorted()
let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false)!
for name in names {
    guard let notes = sounds[name] else { print("no sound called \(name)"); exit(1) }
    let samples = render(notes)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count))!
    buffer.frameLength = AVAudioFrameCount(samples.count)
    samples.withUnsafeBufferPointer { buffer.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
    let url = out.appendingPathComponent(name + ".caf")
    try? FileManager.default.removeItem(at: url)
    let file = try AVAudioFile(forWriting: url, settings: [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
        AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false,
    ], commonFormat: .pcmFormatFloat32, interleaved: false)
    try file.write(from: buffer)
    print("\(url.path) \(String(format: "%.2f", Double(samples.count) / rate)) s")
}
