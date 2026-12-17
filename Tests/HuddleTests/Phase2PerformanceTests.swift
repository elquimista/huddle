import AppKit
import CoreGraphics
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers
import XCTest
@testable import Huddle

final class Phase2PerformanceTests: XCTestCase {
    private static func makeCGImage(side: Int = 32, red: UInt8 = 120) -> CGImage {
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            pixels[index] = red
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }

    // MARK: Per-key @Observable isolation

    @MainActor
    func testPerKeyObservationIsolation() {
        // 1. LinkPreviews per-URL slot isolation
        let previews = LinkPreviews()
        let urlA = URL(string: "https://example.org/a")!
        let urlB = URL(string: "https://example.org/b")!
        let urlAFired = Locked(0)
        withObservationTracking {
            _ = previews.preview(of: urlA)
        } onChange: {
            urlAFired.value += 1
        }
        previews.keep(LinkPreview(link: urlB, title: "Page B"), for: urlB)
        XCTAssertEqual(urlAFired.value, 0, "Answering urlB must not invalidate views observing urlA")
        previews.keep(LinkPreview(link: urlA, title: "Page A"), for: urlA)
        XCTAssertEqual(urlAFired.value, 1, "Answering urlA must notify views observing urlA")

        // 2. CustomEmojiImages per-source slot isolation
        let emojis = CustomEmojiImages(observesOcclusion: false)
        let emojiAFired = Locked(0)
        withObservationTracking {
            _ = emojis.picture(for: "mxc://example.org/emojiA")
        } onChange: {
            emojiAFired.value += 1
        }
        emojis.store(EmojiPicture(frames: [Self.makeCGImage(side: 8)], ends: []), for: "mxc://example.org/emojiB")
        XCTAssertEqual(emojiAFired.value, 0, "Loading emojiB must not invalidate views observing emojiA")
        emojis.store(EmojiPicture(frames: [Self.makeCGImage(side: 8)], ends: []), for: "mxc://example.org/emojiA")
        XCTAssertEqual(emojiAFired.value, 1, "Loading emojiA must notify views observing emojiA")

        // 3. RoomCellState & PresenceSlot per-room / per-user isolation
        let cellA = RoomCellState(reactionPreview: nil, threadReplyDate: nil, draftPreview: nil, hasDueReminder: false)
        let cellB = RoomCellState(reactionPreview: nil, threadReplyDate: nil, draftPreview: nil, hasDueReminder: false)
        let cellAFired = Locked(0)
        withObservationTracking {
            _ = cellA.draftPreview
            _ = cellA.reactionPreview
            _ = cellA.hasDueReminder
        } onChange: {
            cellAFired.value += 1
        }
        cellB.draftPreview = DraftPreview(text: "Typing in room B", inThread: false)
        cellB.hasDueReminder = true
        XCTAssertEqual(cellAFired.value, 0, "Mutating room B cell state must not invalidate room A row")
        cellA.draftPreview = DraftPreview(text: "Typing in room A", inThread: false)
        XCTAssertEqual(cellAFired.value, 1)

        let presenceA = PresenceSlot(nil)
        let presenceB = PresenceSlot(nil)
        let presenceAFired = Locked(0)
        withObservationTracking {
            _ = presenceA.value
        } onChange: {
            presenceAFired.value += 1
        }
        presenceB.value = PresenceInfo(state: .online)
        XCTAssertEqual(presenceAFired.value, 0)
        presenceA.value = PresenceInfo(state: .online)
        XCTAssertEqual(presenceAFired.value, 1)
    }

    // MARK: CustomEmojiImages byte-bounded LRU eviction

    @MainActor
    func testCustomEmojiLRUEvictionProtectsActiveEntries() {
        let emojis = CustomEmojiImages(observesOcclusion: false)
        // Each 32x32 frame costs 32 * 32 * 4 = 4096 bytes.
        let frame = Self.makeCGImage(side: 32)
        let pic = EmojiPicture(frames: [frame], ends: [])

        emojis.play(["mxc://example.org/active"])
        emojis.store(pic, for: "mxc://example.org/active")
        emojis.store(pic, for: "mxc://example.org/old")
        emojis.store(pic, for: "mxc://example.org/new")
        XCTAssertEqual(emojis.totalBytes, 4096 * 3)

        // Limit to 2 pictures (8192 bytes): `active` is oldest, but pinned via `play`, so `old` is evicted.
        emojis.trimCacheIfNeeded(keeping: "mxc://example.org/new", limit: 4096 * 2)
        XCTAssertEqual(emojis.totalBytes, 4096 * 2)
        XCTAssertNotNil(emojis.picture(for: "mxc://example.org/active"))
        XCTAssertNil(emojis.picture(for: "mxc://example.org/old"))
        XCTAssertNotNil(emojis.picture(for: "mxc://example.org/new"))

        // Once `active` leaves the screen (`pause`), it becomes eligible for eviction.
        emojis.pause(["mxc://example.org/active"])
        emojis.trimCacheIfNeeded(keeping: "mxc://example.org/new", limit: 4096)
        XCTAssertEqual(emojis.totalBytes, 4096)
        XCTAssertNil(emojis.picture(for: "mxc://example.org/active"))
        XCTAssertNotNil(emojis.picture(for: "mxc://example.org/new"))
    }

    // MARK: Single-frame WebP fast rejection & multi-frame GIF decode

    func testSingleFrameWebPFastRejectAndAnimatedGIFDecode() {
        // Synthetic RIFF/WEBP headers:
        // 1. Plain VP8 chunk -> always single-frame
        var vp8 = Data("RIFF\0\0\0\0WEBP".utf8)
        vp8.append(contentsOf: "VP8 ".utf8)
        vp8.append(contentsOf: [UInt8](repeating: 0, count: 12))
        XCTAssertTrue(EmojiPicture.isKnownSingleFrameWebP(vp8))

        // 2. VP8X chunk without animation flag (byte 20 bit 0x02 == 0) -> single-frame
        var vp8xStatic = Data("RIFF\0\0\0\0WEBPVP8X".utf8)
        vp8xStatic.append(contentsOf: [10, 0, 0, 0, 0x00, 0, 0, 0])
        XCTAssertTrue(EmojiPicture.isKnownSingleFrameWebP(vp8xStatic))

        // 3. VP8X chunk WITH animation flag (byte 20 bit 0x02 == 1) -> animated!
        var vp8xAnimated = Data("RIFF\0\0\0\0WEBPVP8X".utf8)
        vp8xAnimated.append(contentsOf: [10, 0, 0, 0, 0x02, 0, 0, 0])
        XCTAssertFalse(EmojiPicture.isKnownSingleFrameWebP(vp8xAnimated))

        // Real 1-frame PNG vs 2-frame animated GIF through ImageIO:
        let frame1 = Self.makeCGImage(side: 16, red: 40)
        let frame2 = Self.makeCGImage(side: 16, red: 200)

        let pngData = NSMutableData()
        let pngDest = CGImageDestinationCreateWithData(pngData, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(pngDest, frame1, nil)
        XCTAssertTrue(CGImageDestinationFinalize(pngDest))

        XCTAssertNil(EmojiPicture(pngData as Data, pixels: 16, onlyIfMoving: true))
        XCTAssertEqual(EmojiPicture(pngData as Data, pixels: 16, onlyIfMoving: false)?.isMoving, false)

        let gifData = NSMutableData()
        let gifDest = CGImageDestinationCreateWithData(gifData, UTType.gif.identifier as CFString, 2, nil)!
        let frameProps = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
        CGImageDestinationAddImage(gifDest, frame1, frameProps)
        CGImageDestinationAddImage(gifDest, frame2, frameProps)
        XCTAssertTrue(CGImageDestinationFinalize(gifDest))

        let animated = EmojiPicture(gifData as Data, pixels: 16, onlyIfMoving: true)
        XCTAssertEqual(animated?.isMoving, true)
        XCTAssertEqual(animated?.frames.count, 2)
    }

    // MARK: In-flight async task coalescing

    func testInFlightTasksCoalescesConcurrentRequests() async throws {
        actor Counter {
            var count = 0
            func bump() -> Int {
                count += 1
                return count
            }
        }

        let inFlight = InFlightTasks<String, Int>()
        let counter = Counter()

        let results = await withTaskGroup(of: Int.self, returning: [Int].self) { group in
            for _ in 0..<24 {
                group.addTask {
                    await inFlight.run(key: "mxc://example.org/shared") {
                        try? await Task.sleep(for: .milliseconds(40))
                        return await counter.bump()
                    }
                }
            }
            var out: [Int] = []
            for await value in group { out.append(value) }
            return out
        }

        XCTAssertEqual(Set(results), [1], "All 24 concurrent callers should share the single in-flight execution")
        let next = await inFlight.run(key: "mxc://example.org/shared") {
            await counter.bump()
        }
        XCTAssertEqual(next, 2, "After completion, a subsequent request runs fresh")
    }

    // MARK: Composite RenderedMessage caching & ConversationTable lazy items

    func testRenderedMessageCachesSlicesAndCapsLinkActions() {
        let linksHTML = (1...25).map { #"<a href="https://example.org/\#($0)">Link \#($0)</a>"# }.joined(separator: " ")
        let html = #"<a href="https://matrix.to/#/@alice:example.org">Alice</a> <img data-mx-emoticon src="mxc://example.org/party" alt=":party:"> <pre><code>let x = 1</code></pre> "# + linksHTML

        let rendered = MessageFormatter.renderMessageCached(
            text: "fallback", html: html, mentionsRoom: false, ownUserID: "@me:example.org",
            names: 1, name: { $0 == "@alice:example.org" ? "Alice" : nil }
        )

        XCTAssertEqual(rendered.allEmojiSources, ["mxc://example.org/party"])
        XCTAssertEqual(rendered.previewableLink, URL(string: "https://example.org/1"))
        XCTAssertEqual(rendered.links.count, MessageLinks.most)
        XCTAssertFalse(rendered.isOnlyEmoji)
        XCTAssertTrue(rendered.segments.contains {
            if case .code = $0 { return true }
            return false
        })

        let emojiOnlyHTML = #"<img data-mx-emoticon src="mxc://example.org/wave" alt=":wave:">"#
        let emojiOnly = MessageFormatter.renderMessageCached(
            text: ":wave:", html: emojiOnlyHTML, mentionsRoom: false, ownUserID: "@me:example.org",
            names: 1, name: { _ in nil }
        )
        XCTAssertTrue(emojiOnly.isOnlyEmoji)
        XCTAssertEqual(emojiOnly.allEmojiSources, ["mxc://example.org/wave"])
    }

    @MainActor
    func testConversationTableLazyItemsSkipsRebuildWhenRevisionUnchanged() {
        let controller = ConversationTableController()
        var env = EnvironmentValues()
        env.isShown = true
        var buildCount = 0

        let buildItems: () -> [ConversationItem] = {
            buildCount += 1
            return [.historyEdge]
        }

        controller.update(makeItems: buildItems, itemsRevision: 1, width: 700,
                          insets: NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 0),
                          configuration: "cfg", environment: env) { _ in
            AnyView(Color.clear.frame(height: 24))
        }
        XCTAssertEqual(buildCount, 1)

        // Window width & composer bottom inset change, but itemsRevision stays 1: `buildItems` is not called.
        controller.update(makeItems: buildItems, itemsRevision: 1, width: 640,
                          insets: NSEdgeInsets(top: 0, left: 0, bottom: 56, right: 0),
                          configuration: "cfg", environment: env) { _ in
            AnyView(Color.clear.frame(height: 24))
        }
        XCTAssertEqual(buildCount, 1)

        // When itemsRevision advances, `buildItems` runs again.
        controller.update(makeItems: buildItems, itemsRevision: 2, width: 640,
                          insets: NSEdgeInsets(top: 0, left: 0, bottom: 56, right: 0),
                          configuration: "cfg", environment: env) { _ in
            AnyView(Color.clear.frame(height: 24))
        }
        XCTAssertEqual(buildCount, 2)
    }
}
