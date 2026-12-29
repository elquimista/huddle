import SwiftUI

/// Round avatar that falls back to an initial in the person's or room's colour (Decorative), as
/// Element has it. Spaces' are rounded squares, so they read apart from people and rooms at a
/// glance.
struct AvatarView: View {
    let media: MediaLoader
    let url: String?
    let name: String
    /// Stable identifier (user or room ID) that picks the fallback colour.
    let seed: String
    var size: CGFloat = 32
    /// A space's: a rounded square rather than a circle.
    var isSquare = false
    /// The size whose picture is drawn, scaled to `size`: another place's, where it's most likely
    /// loaded already. This one's own unless said.
    var loadedSize: Int?

    @State private var image: NSImage?
    /// In a room, a person's colour is the room's for them (NameColors). A room's own ID isn't
    /// among its people, so a room's avatar keeps its own colour.
    @Environment(\.nameColorRoom) private var room

    /// The picture, from the cache in the first frame this is drawn in, where it's there: left to
    /// `task`, it came a frame later, and every avatar in a list or conversation drawn anew
    /// (another space, another room) showed its letter for a moment first.
    private var shownImage: NSImage? {
        guard let url else { return nil }
        return media.cached(url: url, size: pictureSize) ?? image
    }

    private var pictureSize: Int { loadedSize ?? Int(size) }

    var body: some View {
        ZStack {
            if let image = shownImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                let index = room == nil ? Decorative.index(for: seed) : NameColors.shared.index(for: seed, inRoom: room)
                Decorative.avatarBackground[index]
                Text(initial)
                    .font(.system(size: size * 0.45, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(isSquare ? AnyShape(RoundedRectangle(cornerRadius: size * 0.27, style: .continuous))
                            : AnyShape(Circle()))
        .task(id: url) {
            guard let url else {
                image = nil
                return
            }
            image = media.cached(url: url, size: pictureSize)
            if image == nil {
                image = await media.thumbnail(url: url, size: pictureSize)
            }
        }
    }

    private var initial: String {
        let trimmed = name.drop { "@#!".contains($0) }
        return trimmed.first.map { String($0).uppercased() } ?? "?"
    }
}

/// A ring at a room's picture's edge, inside it: a shade of the text's colour, or white on the
/// accent colour. The presence dot's cutout cuts it too.
struct AvatarRing: View {
    let lineWidth: CGFloat
    var isOnAccent = false

    var body: some View {
        Circle()
            .strokeBorder(isOnAccent ? AnyShapeStyle(Color.white) : AnyShapeStyle(Color.primary.opacity(0.25)),
                          lineWidth: lineWidth)
            .accessibilityHidden(true)
    }
}
