import CoreGraphics
import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

final class Phase1PerformanceTests: XCTestCase {
    // MARK: BlurHash

    func testBlurHashRoundTripAndSpeed() {
        let width = 16, height = 16
        var pixels = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let offset = (y * width + x) * 4
                pixels[offset] = UInt8(x * 16)
                pixels[offset + 1] = UInt8(y * 16)
                pixels[offset + 2] = 140
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let source = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                             bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                             provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!

        let encoded = BlurHash.hash(for: source)
        XCTAssertEqual(encoded?.count, 28)
        let decoded = encoded.flatMap { BlurHash.image(from: $0, width: 32, height: 32) }
        XCTAssertEqual(decoded?.width, 32)
        XCTAssertEqual(decoded?.height, 32)
        XCTAssertNil(BlurHash.image(from: "invalid"))
        XCTAssertNil(BlurCache.image(for: "invalid"))

        let started = CACurrentMediaTime()
        for index in 0..<200 {
            _ = BlurHash.image(from: index.isMultiple(of: 2)
                ? "LEHV6nWB2yk8pyo0adR*.7kCMdnj"
                : "LGF5]+Yk^6#M@-5c,1J5@[or[Q6.")
        }
        XCTAssertLessThan(CACurrentMediaTime() - started, 0.25)
    }

    // MARK: MediaRef

    func testMediaRefCachesURLAndEncryption() throws {
        let first = MediaRef(source: try MediaSource.fromUrl(url: "mxc://example.org/one"))
        let same = MediaRef(source: try MediaSource.fromUrl(url: "mxc://example.org/one"))
        let other = MediaRef(source: try MediaSource.fromUrl(url: "mxc://example.org/two"))
        XCTAssertEqual(first.url, "mxc://example.org/one")
        XCTAssertFalse(first.isEncrypted)
        XCTAssertEqual(first, same)
        XCTAssertNotEqual(first, other)
    }

    // MARK: Composer fast-path

    @MainActor
    func testDoubleSpacePeriodInCodeFastPath() {
        XCTAssertEqual(ComposerFormat.doubleSpacePeriodInCode(from: "`let x ", to: "`let x. "),
                       NSRange(location: 6, length: 2))
        XCTAssertEqual(ComposerFormat.doubleSpacePeriodInCode(from: "`a . ", to: "`a .. "),
                       NSRange(location: 4, length: 2))
        XCTAssertEqual(ComposerFormat.doubleSpacePeriodInCode(from: "```\nfoo \n```", to: "```\nfoo. \n```"),
                       NSRange(location: 7, length: 2))
        XCTAssertNil(ComposerFormat.doubleSpacePeriodInCode(from: "Hello ", to: "Hello. "))
        XCTAssertNil(ComposerFormat.doubleSpacePeriodInCode(from: "`let x", to: "`let xy"))

        let longPrefix = "`" + String(repeating: "a", count: 20_000)
        let started = CACurrentMediaTime()
        for _ in 0..<1_000 {
            XCTAssertNil(ComposerFormat.doubleSpacePeriodInCode(from: longPrefix, to: longPrefix + "b"))
        }
        XCTAssertLessThan(CACurrentMediaTime() - started, 0.1)
    }

    // MARK: Room-link detection

    func testRoomsLinkedSkipsUserMentionsAndFindsRooms() {
        let mention = #"<a href="https://matrix.to/#/@alice:example.org">Alice</a> <a href="matrix:u/bob:example.org">Bob</a>"#
        XCTAssertEqual(MessageFormatter.roomsLinked(in: mention), [])

        let rooms = #"<a href="https://matrix.to/#/%23general:example.org">General</a> <a href="https://matrix.to/#/%21abc:example.org?via=example.org">Room</a> <a href="matrix:r/dev:example.org">Dev</a>"#
        XCTAssertEqual(MessageFormatter.roomsLinked(in: rooms),
                       ["#general:example.org", "!abc:example.org", "#dev:example.org"])
    }

    // MARK: ConversationTable hidden resize deferral & link video owner

    @MainActor
    func testConversationTableDefersHiddenResizeUntilShown() {
        let controller = ConversationTableController()
        var shownEnv = EnvironmentValues()
        shownEnv.isShown = true
        controller.update(items: [.historyEdge], width: 800,
                          insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                          configuration: "cfg", environment: shownEnv) { _ in
            AnyView(Color.clear.frame(height: 30))
        }
        XCTAssertEqual(controller.width, 800)

        var hiddenEnv = EnvironmentValues()
        hiddenEnv.isShown = false
        controller.update(items: [.historyEdge], width: 520,
                          insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                          configuration: "cfg", environment: hiddenEnv) { _ in
            AnyView(Color.clear.frame(height: 30))
        }
        // Hidden kept rooms defer width relayout while out of sight.
        XCTAssertEqual(controller.width, 800)

        controller.update(items: [.historyEdge], width: 520,
                          insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                          configuration: "cfg", environment: shownEnv) { _ in
            AnyView(Color.clear.frame(height: 30))
        }
        // Coming back into sight applies the latest width immediately.
        XCTAssertEqual(controller.width, 520)
    }

    @MainActor
    func testPlayingLinkVideoOwnerScopedStop() {
        let roomA = NSObject()
        let roomB = NSObject()
        PlayingLinkVideo.shared.play("video-1", owner: roomA)
        XCTAssertEqual(PlayingLinkVideo.shared.key, "video-1")
        PlayingLinkVideo.shared.stop(owner: roomB)
        XCTAssertEqual(PlayingLinkVideo.shared.key, "video-1")
        PlayingLinkVideo.shared.stop(owner: roomA)
        XCTAssertNil(PlayingLinkVideo.shared.key)
    }

    // MARK: AvatarImage pixel-bomb guard

    func testAvatarImageRejectsDecompressionBombAndLoadsValidImage() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let smallURL = folder.appendingPathComponent("small.png")
        try makeOneBitPNG(width: 64, height: 64).write(to: smallURL)
        let avatar = try await AvatarImage.load(contentsOf: smallURL)
        XCTAssertEqual(avatar.info.width, 64)
        XCTAssertEqual(avatar.info.height, 64)

        let bombURL = folder.appendingPathComponent("bomb.png")
        try makeOneBitPNG(width: 20_000, height: 20_000).write(to: bombURL)
        do {
            _ = try await AvatarImage.load(contentsOf: bombURL)
            XCTFail("Expected AvatarImageError.tooLarge")
        } catch AvatarImageError.tooLarge {
            // Expected
        }
    }

    private func makeOneBitPNG(width: UInt32, height: UInt32) -> Data {
        func crc32(_ data: Data) -> UInt32 {
            var crc: UInt32 = 0xFFFF_FFFF
            for byte in data {
                crc ^= UInt32(byte)
                for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1 }
            }
            return ~crc
        }
        func chunk(_ kind: String, _ body: Data) -> Data {
            var data = Data()
            withUnsafeBytes(of: UInt32(body.count).bigEndian) { data.append(contentsOf: $0) }
            let typed = Data(kind.utf8) + body
            data.append(typed)
            withUnsafeBytes(of: crc32(typed).bigEndian) { data.append(contentsOf: $0) }
            return data
        }
        var ihdr = Data()
        withUnsafeBytes(of: width.bigEndian) { ihdr.append(contentsOf: $0) }
        withUnsafeBytes(of: height.bigEndian) { ihdr.append(contentsOf: $0) }
        ihdr.append(contentsOf: [1, 0, 0, 0, 0])
        let raw = Data(count: (Int(width) + 7) / 8 * Int(height) + Int(height))
        let deflated = (try? (raw as NSData).compressed(using: .zlib)) as Data? ?? Data()
        var zlib = Data([0x78, 0x01]) + deflated
        let adler = UInt32(raw.count % 65_521) << 16 | 1
        withUnsafeBytes(of: adler.bigEndian) { zlib.append(contentsOf: $0) }
        return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
            + chunk("IHDR", ihdr) + chunk("IDAT", zlib) + chunk("IEND", Data())
    }
}
