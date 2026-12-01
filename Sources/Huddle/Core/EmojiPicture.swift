import CoreGraphics
import Foundation
import ImageIO

/// A custom emoji's picture, decoded small: its one frame, or each frame of one that moves (a
/// GIF, an animated WebP or PNG) with when it ends.
struct EmojiPicture: @unchecked Sendable {
    let frames: [CGImage]
    /// When each frame ends, in seconds from the start of the animation: empty for a still one.
    let ends: [Double]

    var isMoving: Bool { frames.count > 1 }
    var duration: Double { ends.last ?? 0 }

    /// The types of file a moving picture comes as, worth downloading whole where the server's
    /// thumbnail stands still. Not plain PNG: an animated one is rare among emoji, and every still
    /// one would be downloaded to find out.
    static let movingTypes: Set<String> = ["image/gif", "image/webp", "image/apng"]

    /// What one picture's frames may take decoded. A longer animation keeps every second frame
    /// (or third…), each shown as long as those it stands for.
    static let memoryBudget = 3 * 1024 * 1024

    /// The picture in `data`, no more than `pixels` on a side; nil if it doesn't decode.
    init?(_ data: Data, pixels: Int) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixels, 1),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        let count = CGImageSourceGetCount(source)
        // Each frame is decoded whole before it's made small: not one of more pixels than a
        // picture in a message is decoded unasked.
        guard count > 1, MediaLoader.excessPixels(in: data) == nil else {
            guard let still = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
            self.init(frames: [still], ends: [])
            return
        }
        let delays = (0..<count).map { Self.delay(of: source, at: $0) }
        let allowed = max(Self.memoryBudget / max(pixels * pixels * 4, 1), 2)
        let step = (count + allowed - 1) / allowed
        var frames: [CGImage] = []
        var ends: [Double] = []
        var time = 0.0
        for start in stride(from: 0, to: count, by: step) {
            time += delays[start..<min(start + step, count)].reduce(0, +)
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, start, options as CFDictionary) else { continue }
            frames.append(frame)
            ends.append(time)
        }
        guard let first = frames.first else { return nil }
        self.init(frames: frames.count > 1 ? frames : [first], ends: frames.count > 1 ? ends : [])
    }

    init(frames: [CGImage], ends: [Double]) {
        self.frames = frames
        self.ends = ends
    }

    /// The frame shown at `time` (seconds, on any clock: every copy of an emoji shows the same
    /// frame), and when the next one is due on that clock.
    func frame(at time: Double) -> (index: Int, next: Double) {
        let duration = duration
        guard isMoving, duration > 0 else { return (0, .infinity) }
        let into = time.truncatingRemainder(dividingBy: duration)
        let index = ends.firstIndex { into < $0 } ?? 0
        return (index, time - into + ends[index])
    }

    /// How long a frame shows, as browsers take it: one said to show for almost no time (an old
    /// trick for "as fast as possible") shows for a tenth of a second.
    private static func delay(of source: CGImageSource, at index: Int) -> Double {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else { return 0.1 }
        let kinds: [(CFString, CFString, CFString)] = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime, kCGImagePropertyGIFDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime, kCGImagePropertyWebPDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime, kCGImagePropertyAPNGDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime, kCGImagePropertyHEICSDelayTime),
        ]
        for (kind, unclamped, clamped) in kinds {
            guard let frame = properties[kind] as? [CFString: Any],
                  let delay = (frame[unclamped] as? Double) ?? (frame[clamped] as? Double) else { continue }
            return delay < 0.011 ? 0.1 : delay
        }
        return 0.1
    }
}
