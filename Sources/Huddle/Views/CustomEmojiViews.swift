import Perception
import SwiftUI

/// The pictures of custom emoji in messages, loaded once each, by their address on the server.
/// Read where a message is drawn, so a picture that arrives draws its emoji.
@MainActor @Perceptible
final class CustomEmojiImages {
    static let shared = CustomEmojiImages()

    private(set) var images: [String: CGImage] = [:]
    @PerceptionIgnored private var loading: Set<String> = []
    /// Not to be asked for again this run: no picture there, or none that decodes.
    @PerceptionIgnored private var failed: Set<String> = []

    /// Pixels on a side asked for: as sharp as the largest it's drawn (a message of nothing but
    /// emoji, extra large), on a Retina screen.
    private static let side = 56

    func load(_ sources: [String], with media: MediaLoader) async {
        for source in sources where images[source] == nil && !failed.contains(source) && !loading.contains(source) {
            loading.insert(source)
            let image = await media.thumbnail(url: source, size: Self.side)
            loading.remove(source)
            if let picture = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                images[source] = picture
            } else {
                failed.insert(source)
            }
        }
    }

    /// The emoji's picture, `height` points tall, if it's loaded.
    func image(for emoji: CustomEmoji, height: CGFloat) -> Image? {
        guard let picture = images[emoji.source], picture.height > 0 else { return nil }
        return Image(picture, scale: CGFloat(picture.height) / height, label: Text(emoji.label))
    }
}

/// Message text as a Text: each custom emoji in it its picture, once loaded (its name until then,
/// or if it won't load), as tall as a line and centred on it as emoji are.
@MainActor
enum MessageText {
    /// A custom emoji's height in a line of ordinary text: as big as an emoji beside it. A line
    /// with a picture taller than its letters grows by as much (and by as much again as the
    /// picture is lowered), as a line with an emoji does: this one, a couple of points.
    nonisolated static let emojiHeight: CGFloat = 14

    static func text(_ text: AttributedString, emojiHeight: CGFloat = emojiHeight) -> Text {
        let runs = text.runs[CustomEmojiAttribute.self]
        guard runs.contains(where: { $0.0 != nil }) else { return Text(text) }
        var result: Text?
        for (emoji, range) in runs {
            let piece: Text
            if let emoji, let image = CustomEmojiImages.shared.image(for: emoji, height: emojiHeight) {
                // Its middle on the text's, as an emoji's is, rather than standing on the baseline.
                piece = Text(image).baselineOffset(-emojiHeight * 0.1)
            } else {
                piece = Text(AttributedString(text[range]))
            }
            result = result.map { $0 + piece } ?? piece
        }
        return result ?? Text(text)
    }

    /// The pictures of the custom emoji in `text`, each once.
    static func emojiSources(in text: AttributedString) -> [String] {
        var sources: [String] = []
        for (emoji, _) in text.runs[CustomEmojiAttribute.self] {
            if let source = emoji?.source, !sources.contains(source) { sources.append(source) }
        }
        return sources
    }

    /// Whether `text` is nothing but a few emoji, custom ones among them: drawn large, as a
    /// message of a few emoji is.
    static func isOnlyEmoji(_ text: AttributedString) -> Bool {
        var count = 0
        var custom = 0
        for (emoji, range) in text.runs[CustomEmojiAttribute.self] {
            if emoji != nil {
                custom += 1
                count += 1
            } else {
                for character in String(text[range].characters) where !character.isWhitespace {
                    guard character.isEmojiGlyph else { return false }
                    count += 1
                }
            }
            if count > Emoji.largeLimit { return false }
        }
        return custom > 0
    }
}

extension EnvironmentValues {
    /// What loads custom emoji's pictures in messages: the account's.
    @Entry var mediaLoader: MediaLoader? = nil
}

extension View {
    /// Loads the pictures of the custom emoji in `text`, for MessageText to draw.
    func loadsCustomEmoji(in text: AttributedString) -> some View {
        modifier(CustomEmojiLoader(sources: MessageText.emojiSources(in: text)))
    }
}

private struct CustomEmojiLoader: ViewModifier {
    let sources: [String]
    @Environment(\.mediaLoader) private var media

    func body(content: Content) -> some View {
        content.task(id: sources) {
            guard !sources.isEmpty, let media else { return }
            await CustomEmojiImages.shared.load(sources, with: media)
        }
    }
}

/// A custom emoji's picture, fitted in a square `size` points on a side, loaded if need be: a
/// faint square until it's in.
struct EmoticonImage: View {
    let url: String
    let size: CGFloat
    /// What loads it, if not the one the view is given.
    var media: MediaLoader?
    @Environment(\.mediaLoader) private var environmentMedia

    var body: some View { WithPerceptionTracking {
        Group {
            if let picture = CustomEmojiImages.shared.images[url] {
                Image(decorative: picture, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: size / 6, style: .continuous)
                    .fill(.quaternary)
                    .padding(size / 8)
            }
        }
        .frame(width: size, height: size)
        .task(id: url) {
            guard let media = media ?? environmentMedia else { return }
            await CustomEmojiImages.shared.load([url], with: media)
        }
    } }
}
