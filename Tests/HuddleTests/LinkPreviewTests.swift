import XCTest
@testable import Huddle

/// Link previews (LinkPreviews.swift): what's read from the server's answer, which video plays
/// and how, which links are previewed, and the settings.
final class LinkPreviewTests: XCTestCase {
    private let youTube = URL(string: "https://www.youtube.com/watch?v=jNQXAC9IVRw")!

    /// Synapse's answer for a YouTube link, as the local server gave it (cut down).
    private var youTubeAnswer: [String: Any] {
        ["og:url": "https://www.youtube.com/watch?v=jNQXAC9IVRw", "og:title": "Me at the zoo",
         "og:site_name": "YouTube", "og:type": "video.other", "og:video:width": "960", "og:video:height": "720",
         "og:image": "mxc://localhost/abc", "og:image:width": 480, "og:image:height": 360,
         "og:description": "The first   video\non YouTube.",
         "og:video:url": "https://www.youtube.com/embed/jNQXAC9IVRw",
         "og:video:secure_url": "https://www.youtube.com/embed/jNQXAC9IVRw?start=5", "og:video:type": "text/html"]
    }

    func testReadsAYouTubeAnswer() throws {
        let preview = LinkPreview(link: youTube, openGraph: youTubeAnswer)
        XCTAssertEqual(preview.title, "Me at the zoo")
        XCTAssertEqual(preview.siteName, "YouTube")
        XCTAssertEqual(preview.summary, "The first video on YouTube.")
        XCTAssertEqual(preview.picture, LinkPreview.Picture(url: "mxc://localhost/abc", width: 480, height: 360))
        let video = try XCTUnwrap(preview.video)
        XCTAssertEqual(video.kind, .player)
        XCTAssertEqual(video.url.absoluteString, "https://www.youtube.com/embed/jNQXAC9IVRw?start=5")
        XCTAssertEqual(video.aspect, 960.0 / 720.0, accuracy: 0.001)
        XCTAssertFalse(preview.isEmpty)
    }

    /// A picture not taken in by the server would be fetched from this Mac: left out.
    func testLeavesOutAPictureTheServerDidntTakeIn() {
        var answer = youTubeAnswer
        answer["og:image"] = "https://i.ytimg.com/vi/jNQXAC9IVRw/hqdefault.jpg"
        XCTAssertNil(LinkPreview(link: youTube, openGraph: answer).picture)
    }

    func testASiteWithoutANameGoesByItsAddress() {
        let preview = LinkPreview(link: URL(string: "https://www.example.org/page")!, openGraph: ["og:title": "A page"])
        XCTAssertEqual(preview.siteName, "example.org")
        XCTAssertNil(preview.video)
    }

    func testNothingToShowIsEmpty() {
        XCTAssertTrue(LinkPreview(link: youTube, openGraph: ["og:description": "Words only"]).isEmpty)
    }

    /// A video file the page names plays in the system's player; a plain http one doesn't play.
    func testAVideoFileThePageNames() throws {
        let file = LinkPreview(link: youTube, openGraph: ["og:title": "Clip", "og:video": "https://cdn.example.org/clip.mp4",
                                                          "og:video:type": "video/mp4"])
        XCTAssertEqual(try XCTUnwrap(file.video).kind, .file)
        let plain = LinkPreview(link: youTube, openGraph: ["og:title": "Clip", "og:video": "http://cdn.example.org/clip.mp4"])
        XCTAssertNil(plain.video)
    }

    /// A link straight to a video file, which servers don't preview.
    func testALinkToAVideoFile() throws {
        let preview = try XCTUnwrap(LinkPreview.videoFile(URL(string: "https://example.org/films/Big%20Buck.mp4")!))
        XCTAssertEqual(preview.title, "Big Buck.mp4")
        XCTAssertEqual(preview.siteName, "example.org")
        XCTAssertEqual(preview.video?.kind, .file)
        XCTAssertNil(LinkPreview.videoFile(URL(string: "https://example.org/page.html")!))
        XCTAssertNil(LinkPreview.videoFile(URL(string: "http://example.org/clip.mp4")!))
    }

    /// YouTube's player at its privacy-enhanced address, starting at once, saying where it's
    /// embedded, so it plays; its start time kept.
    func testYouTubesPlayerRequest() throws {
        let video = LinkPreview.Video(url: URL(string: "https://www.youtube.com/embed/jNQXAC9IVRw?start=5")!, kind: .player)
        let request = video.playerRequest
        let components = try XCTUnwrap(URLComponents(url: try XCTUnwrap(request.url), resolvingAgainstBaseURL: false))
        XCTAssertEqual(components.host, "www.youtube-nocookie.com")
        XCTAssertEqual(components.path, "/embed/jNQXAC9IVRw")
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        XCTAssertEqual(items, ["start": "5", "autoplay": "1", "playsinline": "1", "rel": "0"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "Referer"), "https://huddle4matrix.com/")
    }

    func testOtherPlayersAsTheyAre() {
        let vimeo = LinkPreview.Video(url: URL(string: "https://player.vimeo.com/video/76979871?h=8272103f6e")!, kind: .player)
        XCTAssertEqual(vimeo.playerRequest.url?.absoluteString, "https://player.vimeo.com/video/76979871?h=8272103f6e&autoplay=1")
        let other = LinkPreview.Video(url: URL(string: "https://videos.example.org/embed/1")!, kind: .player)
        XCTAssertEqual(other.playerRequest.url?.absoluteString, "https://videos.example.org/embed/1")
    }

    func testWhichLinksArePreviewed() {
        XCTAssertTrue(LinkPreviews.isPreviewable(youTube))
        XCTAssertTrue(LinkPreviews.isPreviewable(URL(string: "http://example.org")!))
        XCTAssertFalse(LinkPreviews.isPreviewable(URL(string: "https://matrix.to/#/@alice:example.org")!))
        XCTAssertFalse(LinkPreviews.isPreviewable(URL(string: "mailto:alice@example.org")!))
        XCTAssertFalse(LinkPreviews.isPreviewable(URL(string: "x-huddle-check:?to=https://evil.example")!))
    }

    /// On unless turned off; in encrypted rooms only if turned on too, as Element has it.
    func testSettings() {
        let defaults = UserDefaults(suiteName: "LinkPreviewTests")!
        defaults.removePersistentDomain(forName: "LinkPreviewTests")
        XCTAssertTrue(LinkPreviewSettings.shows(inEncryptedRoom: false, defaults: defaults))
        XCTAssertFalse(LinkPreviewSettings.shows(inEncryptedRoom: true, defaults: defaults))
        defaults.set(true, forKey: LinkPreviewSettings.encryptedKey)
        XCTAssertTrue(LinkPreviewSettings.shows(inEncryptedRoom: true, defaults: defaults))
        defaults.set(false, forKey: LinkPreviewSettings.enabledKey)
        XCTAssertFalse(LinkPreviewSettings.shows(inEncryptedRoom: false, defaults: defaults))
        XCTAssertFalse(LinkPreviewSettings.shows(inEncryptedRoom: true, defaults: defaults))
        defaults.removePersistentDomain(forName: "LinkPreviewTests")
    }

    // MARK: YouTube

    /// However a link to a video is written, the video's ID, and where it starts.
    func testRecognisesYouTubeLinks() throws {
        let cases: [(String, String, Int?, Bool)] = [
            ("https://youtu.be/BlIV0k3j2uc", "BlIV0k3j2uc", nil, false),
            ("https://youtu.be/qJDJp1l_AJg?si=6B22AQvzIKkH0DwU", "qJDJp1l_AJg", nil, false),
            ("https://www.youtube.com/watch?v=jNQXAC9IVRw&t=1m30s", "jNQXAC9IVRw", 90, false),
            ("https://m.youtube.com/watch?v=jNQXAC9IVRw&t=42", "jNQXAC9IVRw", 42, false),
            ("https://music.youtube.com/watch?v=jNQXAC9IVRw", "jNQXAC9IVRw", nil, false),
            ("https://www.youtube.com/shorts/aqz-KE-bpKQ", "aqz-KE-bpKQ", nil, true),
            ("https://www.youtube.com/live/jfKfPfyJRdk?si=x", "jfKfPfyJRdk", nil, false),
            ("https://www.youtube-nocookie.com/embed/jNQXAC9IVRw?start=5", "jNQXAC9IVRw", 5, false),
        ]
        for (link, id, start, short) in cases {
            let video = try XCTUnwrap(YouTubeVideo(URL(string: link)!), link)
            XCTAssertEqual(video.id, id, link)
            XCTAssertEqual(video.start, start, link)
            XCTAssertEqual(video.isShort, short, link)
        }
        for other in ["https://www.youtube.com/", "https://www.youtube.com/@channel", "https://youtu.be/",
                      "https://www.youtube.com/watch?v=short", "https://vimeo.com/76979871", "https://notyoutube.com/watch?v=jNQXAC9IVRw"] {
            XCTAssertNil(YouTubeVideo(URL(string: other)!), other)
        }
    }

    func testTimesInLinks() {
        XCTAssertEqual(YouTubeVideo.seconds("90"), 90)
        XCTAssertEqual(YouTubeVideo.seconds("90s"), 90)
        XCTAssertEqual(YouTubeVideo.seconds("1h2m3s"), 3723)
        XCTAssertNil(YouTubeVideo.seconds("soon"))
        XCTAssertNil(YouTubeVideo.seconds(""))
    }

    /// The server is asked about the plain address, without the share's "si" that names who
    /// shared it.
    func testAsksAboutThePlainAddress() throws {
        let video = try XCTUnwrap(YouTubeVideo(URL(string: "https://youtu.be/qJDJp1l_AJg?si=6B22AQvzIKkH0DwU&t=5")!))
        XCTAssertEqual(video.watchURL.absoluteString, "https://www.youtube.com/watch?v=qJDJp1l_AJg&t=5s")
        XCTAssertEqual(video.pictureURL.absoluteString, "https://i.ytimg.com/vi/qJDJp1l_AJg/hqdefault.jpg")
        XCTAssertEqual(video.player.url.absoluteString, "https://www.youtube.com/embed/qJDJp1l_AJg?start=5")
    }

    /// What a server can get from YouTube: its page about itself, no video in it. The card plays
    /// the video all the same, under YouTube's name, with no title that isn't the video's.
    func testFinishesYouTubesPageAboutItself() throws {
        let link = URL(string: "https://youtu.be/BlIV0k3j2uc")!
        let page = LinkPreview(link: link, openGraph: [
            "og:title": "- YouTube",
            "og:description": "Enjoy the videos and music you love, upload original content, and share it all with friends, family, and the world on YouTube."])
        let finished = try XCTUnwrap(YouTubeVideo(link)).finishing(page, link: link)
        XCTAssertEqual(finished.siteName, "YouTube")
        XCTAssertNil(finished.title)
        XCTAssertNil(finished.summary)
        XCTAssertEqual(finished.video?.url.absoluteString, "https://www.youtube.com/embed/BlIV0k3j2uc")
        XCTAssertEqual(finished.video?.kind, .player)
        XCTAssertFalse(finished.isEmpty)
        XCTAssertEqual(finished.link, link)
    }

    /// No answer at all from the server: the video plays all the same.
    func testFinishesNoAnswer() throws {
        let link = URL(string: "https://www.youtube.com/shorts/aqz-KE-bpKQ")!
        let finished = try XCTUnwrap(YouTubeVideo(link)).finishing(nil, link: link)
        XCTAssertEqual(finished.video?.url.absoluteString, "https://www.youtube.com/embed/aqz-KE-bpKQ")
        XCTAssertEqual(try XCTUnwrap(finished.video).aspect, 9.0 / 16.0, accuracy: 0.001)
    }

    /// A proper answer keeps its title and player, the title without " - YouTube".
    func testKeepsAProperAnswer() throws {
        var answer = youTubeAnswer
        answer["og:title"] = "Me at the zoo - YouTube"
        let finished = try XCTUnwrap(YouTubeVideo(youTube)).finishing(LinkPreview(link: youTube, openGraph: answer), link: youTube)
        XCTAssertEqual(finished.title, "Me at the zoo")
        XCTAssertEqual(finished.video?.url.absoluteString, "https://www.youtube.com/embed/jNQXAC9IVRw?start=5")
        XCTAssertEqual(finished.picture?.url, "mxc://localhost/abc")
    }
}
