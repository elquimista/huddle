import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import Huddle

/// Custom emoji that move (EmojiPicture.swift): their frames, decoded small, and when each shows.
final class EmojiPictureTests: XCTestCase {
    /// A GIF of `delays.count` frames, `side` pixels square, each showing for its delay.
    private func gif(side: Int = 16, delays: [Double]) throws -> Data {
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.gif.identifier as CFString, delays.count, nil))
        for (index, delay) in delays.enumerated() {
            let context = try XCTUnwrap(CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(red: CGFloat(index % 2), green: 0.5, blue: 0, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()),
                                       [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: delay,
                                                                        kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    func testFramesAndWhenTheyShow() throws {
        let picture = try XCTUnwrap(EmojiPicture(try gif(side: 64, delays: [0.1, 0.25, 0, 0.15]), pixels: 32))
        XCTAssertTrue(picture.isMoving)
        XCTAssertEqual(picture.frames.count, 4)
        XCTAssertEqual(picture.frames.first?.width, 32)
        // A frame said to show for no time shows for a tenth of a second, as in browsers.
        XCTAssertEqual(picture.ends.map { ($0 * 100).rounded() / 100 }, [0.1, 0.35, 0.45, 0.6])

        XCTAssertEqual(picture.frame(at: 0).index, 0)
        XCTAssertEqual(picture.frame(at: 0.05).next, 0.1, accuracy: 0.0001)
        XCTAssertEqual(picture.frame(at: 0.2).index, 1)
        XCTAssertEqual(picture.frame(at: 0.4).index, 2)
        // Round again, on any clock.
        XCTAssertEqual(picture.frame(at: 6.2).index, 1)
        XCTAssertEqual(picture.frame(at: 6.2).next, 6.35, accuracy: 0.0001)
    }

    /// A long animation keeps every so many frames, each as long as those it stands for.
    func testALongOneKeepsWithinItsMemory() throws {
        let delays = Array(repeating: 0.05, count: 130)
        let picture = try XCTUnwrap(EmojiPicture(try gif(delays: delays), pixels: 112))
        let allowed = EmojiPicture.memoryBudget / (112 * 112 * 4)
        XCTAssertLessThanOrEqual(picture.frames.count, allowed)
        XCTAssertGreaterThan(picture.frames.count, allowed / 2)
        XCTAssertEqual(picture.duration, 6.5, accuracy: 0.001)
    }

    func testAStillPicture() throws {
        let one = try XCTUnwrap(EmojiPicture(try gif(delays: [0.1]), pixels: 32))
        XCTAssertFalse(one.isMoving)
        XCTAssertEqual(one.frames.count, 1)
        XCTAssertEqual(one.frame(at: 3).index, 0)
        XCTAssertNil(EmojiPicture(Data("not a picture".utf8), pixels: 32))
    }
}
