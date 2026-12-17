import AVFoundation
import Observation
import XCTest
@testable import Huddle

final class Phase3PerformanceTests: XCTestCase {
    // MARK: P1.1 — Large-room @ mention autocomplete

    func testMentionCandidateMatchLargeRoomAndRanking() {
        var members: [MentionCandidate] = [
            MentionCandidate(id: "@bob:example.org", name: "Bob", avatarURL: nil),
            MentionCandidate(id: "@malice:example.org", name: "Malice", avatarURL: nil),
            MentionCandidate(id: "@alice:example.org", name: "Alice", avatarURL: nil),
            MentionCandidate(id: "@carol:example.org", name: "Carol", avatarURL: nil),
        ]
        for i in 0..<10_000 {
            members.append(MentionCandidate(id: "@user\(i):example.org", name: "Member \(i)", avatarURL: nil))
        }

        // Empty query returns O(1) prefix without scanning 10k entries.
        let emptyStarted = CACurrentMediaTime()
        for _ in 0..<1_000 {
            let result = MentionCandidate.match(query: "", members: members) { _ in nil }
            XCTAssertEqual(result.count, 6)
            XCTAssertEqual(result.first?.id, "@bob:example.org")
        }
        XCTAssertLessThan(CACurrentMediaTime() - emptyStarted, 0.1)

        // Prefix matches beat substring matches; contact names also match.
        let ali = MentionCandidate.match(query: "ali", members: members) { id in
            id == "@carol:example.org" ? "Alina" : nil
        }
        XCTAssertEqual(ali.map(\.id), ["@alice:example.org", "@carol:example.org", "@malice:example.org"])

        // `@room` is matched without copying the whole `members` array.
        let room = MentionCandidate.match(query: "roo", members: members) { _ in nil }
        XCTAssertEqual(room.map(\.id), ["@room"])
    }

    // MARK: P1.2 — Solo-filed m.direct cache & single-pass SpaceRail badges

    func testDirectChatsSoloFiledRooms() {
        let direct: [String: [String]] = [
            "@alice:example.org": ["!soloAlice:ex", "!groupDM:ex", "!soloAlice:ex"],
            "@bob:example.org": ["!groupDM:ex", "!soloBob:ex"],
        ]
        let solo = DirectChats.soloFiledRooms(from: direct)
        XCTAssertEqual(solo, [
            "!soloAlice:ex": "@alice:example.org",
            "!soloBob:ex": "@bob:example.org",
        ])
    }

    @MainActor
    func testComputeSpaceBadgesAndPerSpaceSlotIsolation() {
        var homeUnread = RoomSummary(id: "!home:ex", name: "Home DM")
        homeUnread.isDirect = true
        homeUnread.notifications = 2
        homeUnread.hasUnread = true

        var spaceAMention = RoomSummary(id: "!a1:ex", name: "Eng")
        spaceAMention.mentions = 1
        spaceAMention.notifications = 1
        spaceAMention.hasUnread = true

        var spaceBLowPri = RoomSummary(id: "!b1:ex", name: "Archive")
        spaceBLowPri.isLowPriority = true
        spaceBLowPri.hasUnread = true
        spaceBLowPri.hasNewMessages = true

        let badges = AccountSession.computeSpaceBadges(
            allRooms: [homeUnread, spaceAMention, spaceBLowPri],
            spaceRoomIDs: ["!spaceA:ex": ["!a1:ex"], "!spaceB:ex": ["!b1:ex"]],
            inSpaces: ["!a1:ex", "!b1:ex"],
            dueReminderRoomIDs: ["!b1:ex"]
        )

        XCTAssertEqual(badges[""], SpaceBadge(count: 1, urgent: 1, hasUnread: true, reminders: 0, hasUnreadRooms: true))
        XCTAssertEqual(badges["!spaceA:ex"], SpaceBadge(count: 1, urgent: 1, hasUnread: true, reminders: 0, hasUnreadRooms: true))
        // Low-priority unread doesn't light the dot (`hasUnread`), but still marks `hasUnreadRooms` and counts the due reminder.
        XCTAssertEqual(badges["!spaceB:ex"], SpaceBadge(count: 1, urgent: 1, hasUnread: false, reminders: 1, hasUnreadRooms: true))

        // Per-space @Observable slot isolation: mutating spaceB does not notify observers of spaceA.
        let slotA = SpaceBadgeSlot(badges["!spaceA:ex"]!)
        let slotB = SpaceBadgeSlot(badges["!spaceB:ex"]!)
        let aFired = Locked(0)
        withObservationTracking {
            _ = slotA.value
        } onChange: {
            aFired.value += 1
        }
        slotB.value = SpaceBadge()
        XCTAssertEqual(aFired.value, 0)
        slotA.value = SpaceBadge()
        XCTAssertEqual(aFired.value, 1)
    }

    // MARK: P2.5 — OggOpusDecoder zero-copy slicing & reusable buffers

    func testOggOpusZeroCopyDecodeRoundTrip() throws {
        let encoder = try OggOpusEncoder()
        let format = OggOpusEncoder.inputFormat
        let frames = 48_000
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        for i in 0..<frames { samples[i] = 0.25 * sin(Float(i) * 2 * .pi * 440 / 48_000) }
        encoder.append(buffer)
        let ogg = encoder.finish()

        let stream = try OggOpusDecoder.Stream(data: ogg)
        XCTAssertGreaterThan(stream.packetRefs.count, 40)
        // Ordinary voice packets stay zero-copy slices into the original Ogg Data.
        let sliceCount = stream.packetRefs.reduce(0) { count, ref in
            if case .slice = ref { return count + 1 }
            return count
        }
        XCTAssertEqual(sliceCount, stream.packetRefs.count)

        let wav = try OggOpusDecoder.wav(from: ogg)
        XCTAssertEqual(String(decoding: wav[0..<4], as: UTF8.self), "RIFF")
        XCTAssertEqual(Double(wav.count - 44) / 2 / 48_000, 1.0, accuracy: 0.03)
    }

    // MARK: P2.3 & P1.3 — SyntaxHighlighter & SearchSnippet caches

    func testSyntaxHighlighterAndSearchSnippetCaches() {
        XCTAssertEqual(SyntaxHighlighter.Grammar.displayName(of: "swift"), "Swift")
        XCTAssertEqual(SyntaxHighlighter.Grammar.displayName(of: "JS"), "JavaScript")
        XCTAssertEqual(SyntaxHighlighter.Grammar.displayName(of: "rs"), "Rust")
        XCTAssertEqual(SyntaxHighlighter.Grammar.displayName(of: "brainfuck"), "brainfuck")

        let yaml = "server-name: example.org\nmax.retries: 3\n"
        let tokens = SyntaxHighlighter.tokens(in: yaml, language: "yaml")
        XCTAssertEqual(tokens?.contains { $0.kind == .type }, true)

        let longText = String(repeating: "alpha beta gamma ", count: 8) + "performance optimization"
        let started = CACurrentMediaTime()
        var snippet = AttributedString()
        for _ in 0..<250 {
            snippet = SearchSnippet.make(longText, matching: "optimizing")
        }
        XCTAssertTrue(String(snippet.characters).hasPrefix("…"))
        XCTAssertLessThan(CACurrentMediaTime() - started, 0.25)
    }
}
