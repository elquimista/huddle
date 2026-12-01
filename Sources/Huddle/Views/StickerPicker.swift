import SwiftUI

/// In the message field, at its end: emoji to put in the message, and stickers to send, from a
/// popover with a tab for each.
struct ComposerEmojiButton: View {
    let emoticons: Emoticons
    let media: MediaLoader
    /// Whether stickers can be sent from here: not while a message is being edited.
    let allowsStickers: Bool
    /// Given an emoji, or a custom one's picture's address, to put in the message.
    let insert: (String) -> Void
    let sendSticker: (Emoticon) -> Void
    /// Your own set, to add stickers to.
    let addStickers: () -> Void
    /// Your own sets read again, as the popover opens.
    var refresh: () -> Void = {}
    @State private var isShown = false
    @State private var isHovering = false

    var body: some View {
        Button {
            isShown = true
        } label: {
            Image(systemName: "face.smiling")
                .font(.system(size: 14))
                .foregroundStyle(isHovering || isShown ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHoverInFrontWindow { isHovering = $0 }
        .help(allowsStickers ? "Emoji and Stickers" : "Emoji")
        .accessibilityLabel(allowsStickers ? "Emoji and Stickers" : "Emoji")
        .popover(isPresented: $isShown, arrowEdge: .top) {
            ComposerEmojiPicker(emoticons: emoticons, media: media, allowsStickers: allowsStickers,
                                insert: { key in
                                    isShown = false
                                    insert(key)
                                },
                                sendSticker: { sticker in
                                    isShown = false
                                    sendSticker(sticker)
                                },
                                addStickers: {
                                    isShown = false
                                    addStickers()
                                })
                .onAppear(perform: refresh)
        }
        .onAppear { if DevHooks.opensComposerPicker { isShown = true } }
    }
}

/// The popover: Emoji, the picker reactions have, or Stickers, the sets' stickers. The tab chosen
/// last is the one it opens at.
private struct ComposerEmojiPicker: View {
    let emoticons: Emoticons
    let media: MediaLoader
    let allowsStickers: Bool
    let insert: (String) -> Void
    let sendSticker: (Emoticon) -> Void
    let addStickers: () -> Void
    @AppStorage("composerPickerTab") private var tab = Tab.emoji

    enum Tab: String { case emoji, stickers }

    var body: some View {
        VStack(spacing: 0) {
            if allowsStickers {
                Picker("Show", selection: $tab) {
                    Text("Emoji").tag(Tab.emoji)
                    Text("Stickers").tag(Tab.stickers)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .padding(.top, 8)
                .padding(.bottom, 6)
                Divider()
            }
            if allowsStickers, tab == .stickers {
                StickerGrid(emoticons: emoticons, media: media, onPick: sendSticker, addStickers: addStickers)
            } else {
                EmojiPicker(custom: emoticons, media: media, onPick: insert)
            }
        }
    }
}

/// The stickers of the sets in reach, in a section for each set (and each pack brought into
/// one), searchable by name; a click sends one.
struct StickerGrid: View {
    let emoticons: Emoticons
    let media: MediaLoader
    let onPick: (Emoticon) -> Void
    let addStickers: () -> Void
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private static let columns = Array(repeating: GridItem(.fixed(66), spacing: 4), count: 4)

    private var sections: [EmojiPack.Section] {
        let all = emoticons.packs.flatMap { $0.sections(of: $0.stickers) }
        let typed = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !typed.isEmpty else { return all }
        return all.compactMap { section in
            let found = section.pictures.filter {
                $0.shortcode.lowercased().contains(typed) || ($0.body?.lowercased().contains(typed) ?? false)
                    || section.title.lowercased().contains(typed)
            }
            return found.isEmpty ? nil : EmojiPack.Section(id: section.id, title: section.title, pictures: found)
        }
    }

    var body: some View {
        let sections = sections
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Search stickers", text: $query)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onSubmit { if let first = sections.first?.pictures.first { onPick(first) } }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            Divider()
            if emoticons.packs.allSatisfy(\.stickers.isEmpty) {
                VStack(spacing: 10) {
                    Text("No Stickers")
                        .font(.headline)
                    Text("Add pictures or a Telegram sticker pack to your custom emoji, or to a room’s.")
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Button("Add Stickers…", action: addStickers)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 4) {
                        ForEach(sections) { section in
                            Section {
                                ForEach(section.pictures) { sticker in
                                    StickerCell(sticker: sticker, media: media) { onPick(sticker) }
                                }
                            } header: {
                                Text(section.title)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 6)
                                    .padding(.leading, 4)
                            }
                        }
                    }
                    .padding(8)
                    if sections.isEmpty {
                        Text("No stickers found")
                            .foregroundStyle(.secondary)
                            .padding(.top, 30)
                    }
                }
            }
        }
        .frame(width: 296, height: 320)
        .onAppear { searchFocused = true }
    }
}

private struct StickerCell: View {
    let sticker: Emoticon
    let media: MediaLoader
    let action: () -> Void
    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            EmoticonImage(url: sticker.url, size: 56, media: media)
                .frame(width: 66, height: 66)
                .background(isHovering ? Color.primary.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(sticker.body.map { "\($0) \(sticker.code)" } ?? sticker.code)
        .accessibilityLabel("Sticker \(sticker.body ?? sticker.shortcode)")
    }
}
