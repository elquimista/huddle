import AppKit
import Perception
import SwiftUI
import UniformTypeIdentifiers

/// One set of custom emoji and stickers being changed, and what's being done to it: the set as
/// the server has it, changed here and kept after each change.
@MainActor @Perceptible
final class EmojiSetEditorModel {
    let account: AccountSession
    let place: EmojiSetPlace
    /// The set, once read; nil until then.
    private(set) var content: EmojiSetContent?
    var selection: Set<String> = []
    /// Pictures being brought in: how many are in so far, of how many.
    private(set) var progress: (done: Int, total: Int)?
    /// What went wrong last, said under the pictures.
    var failure: String?
    @PerceptionIgnored private var saving: Task<Void, Never>?
    /// The set's name as last kept, to keep one typed and left without Return.
    @PerceptionIgnored private var keptName: String?
    @PerceptionIgnored private let scratch = FileManager.default.temporaryDirectory
        .appending(path: "Huddle Emoji \(UUID().uuidString)", directoryHint: .isDirectory)

    /// The name given a set as it was started (New Set…), its own until it's renamed.
    @PerceptionIgnored private let newName: String?

    init(account: AccountSession, place: EmojiSetPlace, newName: String? = nil) {
        self.account = account
        self.place = place
        self.newName = newName
    }

    var pictures: [EmojiSetContent.Picture] { content?.pictures ?? [] }

    func load() async {
        do {
            var found = try await account.emojiSetContent(place)
            keptName = found.name
            if let newName, found.name == nil, found.pictures.isEmpty { found.name = newName }
            content = found
        } catch {
            content = EmojiSetContent()
            failure = "Couldn’t read the set: \(error.actionMessage)"
        }
    }

    var name: String {
        get { content?.name ?? "" }
        set { content?.name = newValue }
    }

    /// Keeps the set as it is now. Each change waits for the one before, so they reach the server
    /// in order, the last the set as it ends up.
    func save() {
        guard let content else { return }
        keptName = content.name
        let previous = saving
        saving = Task { [account, place] in
            await previous?.value
            do {
                try await account.save(content, to: place)
            } catch {
                self.failure = "Couldn’t save the set: \(error.actionMessage)"
            }
        }
    }

    /// Keeps a name typed for the set, if it's changed since last kept: as the editor closes. Not
    /// for a set with nothing in it, which no picker shows: a new one is kept once it has a picture.
    func saveName() {
        guard let content, content.name != keptName, !content.pictures.isEmpty else { return }
        save()
    }

    func remove(_ shortcodes: Set<String>) {
        guard !shortcodes.isEmpty else { return }
        content?.remove(shortcodes)
        selection.subtract(shortcodes)
        save()
    }

    /// False if another picture has the name, or it can't be typed.
    func rename(_ shortcode: String, to new: String) -> Bool {
        let new = new.trimmingCharacters(in: CharacterSet(charactersIn: ": ").union(.whitespacesAndNewlines))
        guard content?.rename(shortcode, to: new) == true else { return false }
        if selection.remove(shortcode) != nil { selection.insert(new) }
        save()
        return true
    }

    func setUsage(_ usage: EmojiSetContent.Usage, for shortcodes: Set<String>) {
        content?.setUsage(usage, for: shortcodes)
        save()
    }

    /// Brings in pictures: files, folders and .zip files of them, each uploaded (made smaller
    /// first if it's large and doesn't move) and named from its file. Kept every few, so a long
    /// import that stops part way keeps what it got.
    func add(_ urls: [URL]) {
        guard progress == nil else { return }
        failure = nil
        let scratch = scratch
        Task {
            let files: [EmojiImport.File]
            do {
                files = try await Task.detached { try EmojiImport.files(at: urls, scratch: scratch) }.value
            } catch {
                failure = error.localizedDescription
                return
            }
            guard !files.isEmpty else {
                failure = "There are no pictures there."
                return
            }
            progress = (0, files.count)
            var skipped: [String] = []
            var added: Set<String> = []
            for (index, file) in files.enumerated() {
                do {
                    let prepared = try await Task.detached { try EmojiImport.prepare(file.url, largest: 512) }.value
                    let url = try await account.uploadEmojiPicture(prepared)
                    if let shortcode = content?.add(EmojiSetContent.Picture(shortcode: file.name, url: url,
                                                                           info: prepared.info, group: file.group)) {
                        added.insert(shortcode)
                    }
                } catch {
                    skipped.append(file.url.lastPathComponent)
                }
                progress = (index + 1, files.count)
                if (index + 1) % 10 == 0 { save() }
            }
            save()
            progress = nil
            selection = added
            try? FileManager.default.removeItem(at: scratch)
            if !skipped.isEmpty {
                failure = skipped.count == 1 ? "“\(skipped[0])” couldn’t be added."
                                             : "\(skipped.count) pictures couldn’t be added, “\(skipped[0])” among them."
            }
        }
    }

    /// Brings in Telegram sticker packs, their stickers referred to where they are: nothing is
    /// uploaded again.
    func add(_ packs: [EmojiImport.StickerPack]) {
        var added: Set<String> = []
        // A pack added again adds only what the set hasn't yet.
        var there = Set(pictures.map(\.url))
        for pack in packs {
            for sticker in pack.stickers where there.insert(sticker.url).inserted {
                if let shortcode = content?.add(sticker) { added.insert(shortcode) }
            }
        }
        selection = added
        save()
    }

    /// How many of its pictures are emoji, and how many stickers: most are both.
    var counts: (emoji: Int, stickers: Int) {
        pictures.reduce((0, 0)) { counts, picture in
            (counts.0 + (picture.usage == .sticker ? 0 : 1), counts.1 + (picture.usage == .emoji ? 0 : 1))
        }
    }
}

/// A set of custom emoji and stickers to change: yours (in your account's data, for every
/// room), or one of a room's. Its pictures in a grid, each with the name it's typed by, to add
/// to (pictures, a folder or .zip of them, a Telegram sticker pack), rename, use for emoji or
/// stickers or both, and take out. Each change is kept as it's made, as Finder keeps a rename.
struct EmojiSetEditor: View {
    @State private var model: EmojiSetEditorModel
    private var place: EmojiSetPlace { model.place }
    let title: String
    let detail: String
    @State private var renaming: EmojiSetContent.Picture?
    @State private var newName = ""
    @State private var renameFailed = false
    @State private var asksForStickerPack = false
    @State private var isDropTargeted = false
    /// The pictures have the keys (Select All, Delete, Escape), once one's clicked: not the name.
    @FocusState private var picturesFocused: Bool
    @Environment(\.dismiss) private var dismiss

    /// - Parameters:
    ///   - title: what it's called above its pictures; a room's set is called by its own name,
    ///     once it has one, this until then.
    ///   - newName: the name a set was just started with (New Set…).
    init(account: AccountSession, place: EmojiSetPlace, title: String, detail: String, newName: String? = nil) {
        _model = State(initialValue: EmojiSetEditorModel(account: account, place: place, newName: newName))
        self.title = title
        self.detail = detail
    }

    private static let columns = [GridItem(.adaptive(minimum: 84, maximum: 100), spacing: 6)]

    var body: some View { WithPerceptionTracking {
        VStack(spacing: 0) {
            header
            Divider()
            grid
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .dropDestination(for: URL.self) { urls, _ in
                    model.add(urls)
                    return true
                } isTargeted: { isDropTargeted = $0 }
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 2)
                            .padding(4)
                    }
                }
            Divider()
            footer
        }
        .frame(width: 560, height: 520)
        // A name typed and left for the pictures is kept, as Return keeps it.
        .onChanged(of: picturesFocused) { if picturesFocused { model.saveName() } }
        .onDisappear { model.saveName() }
        .task {
            await model.load()
            if let paths = DevHooks.emojiSetImport {
                model.add(paths.split(separator: ",").map { URL(fileURLWithPath: String($0)) })
            }
        }
        .alert("Rename \(renaming?.code ?? "")", isPresented: Binding(get: { renaming != nil },
                                                                     set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let renaming, !model.rename(renaming.shortcode, to: newName) { renameFailed = true }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("It’s typed between colons in a message.")
        }
        .alert("Couldn’t Rename It", isPresented: $renameFailed) {
            Button("OK") {}
        } message: {
            Text("Another picture in the set has that name, or it has spaces or colons in it.")
        }
        .sheet(isPresented: $asksForStickerPack) {
            StickerPackSheet { model.add($0) }
        }
    } }

    // MARK: Parts

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(place == .own || model.name.isEmpty ? title : model.name)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if model.content != nil {
                HStack(spacing: 8) {
                    Text("Name")
                    TextField("Shown above its pictures in the pickers", text: $model.name)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.save() }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.top, 20)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var grid: some View {
        if model.content == nil {
            ProgressView()
                .controlSize(.small)
        } else if model.pictures.isEmpty, model.progress == nil {
            EmptyState {
                Label("No Custom Emoji", systemImage: "face.smiling")
            } description: {
                Text("Add pictures, a folder or .zip of them, or a Telegram sticker pack, or drop pictures here.")
            } actions: {
                Button("Add Pictures…", action: choosePictures)
                Button("Add Telegram Sticker Pack…") { asksForStickerPack = true }
            }
        } else {
            ScrollView {
                LazyVGrid(columns: Self.columns, spacing: 6) {
                    ForEach(model.pictures) { picture in WithPerceptionTracking {
                        PictureCell(picture: picture, media: model.account.media,
                                    isSelected: model.selection.contains(picture.shortcode))
                            .onTapGesture { select(picture) }
                            // A tap's gesture isn't one VoiceOver can press.
                            .accessibilityAction { select(picture) }
                            .contextMenu { WithPerceptionTracking { menu(for: picture) } }
                    } }
                }
                .padding(12)
            }
            .focusable()
            .noFocusEffect()
            .focused($picturesFocused)
            .onCommand(#selector(NSText.selectAll(_:))) { model.selection = Set(model.pictures.map(\.shortcode)) }
            .onDeleteCommand { model.remove(model.selection) }
            .onKeyDown(.escape, focused: picturesFocused) { _ in
                guard !model.selection.isEmpty else { return .ignored }
                model.selection = []
                return .handled
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Add Pictures…", action: choosePictures)
                Button("Add Telegram Sticker Pack…") { asksForStickerPack = true }
            } label: {
                Image(systemName: "plus")
            }
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Add pictures, a folder or .zip of them, or a Telegram sticker pack")
            .disabled(model.content == nil || model.progress != nil)
            Button {
                model.remove(model.selection)
            } label: {
                Image(systemName: "minus")
            }
            .help("Remove the pictures selected")
            .disabled(model.selection.isEmpty || model.progress != nil)
            status
            Spacer(minLength: 8)
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(14)
    }

    @ViewBuilder private var status: some View {
        if let progress = model.progress {
            HStack(spacing: 8) {
                ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                    .frame(width: 80)
                Text("Adding \(min(progress.done + 1, progress.total)) of \(progress.total)…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } else if let failure = model.failure {
            Text(failure)
                .font(.callout)
                .foregroundStyle(.red)
                .lineLimit(2)
        } else if !model.pictures.isEmpty {
            let counts = model.counts
            Text("\(counts.emoji) emoji, \(counts.stickers) sticker\(counts.stickers == 1 ? "" : "s")")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func menu(for picture: EmojiSetContent.Picture) -> some View {
        let chosen = model.selection.contains(picture.shortcode) ? model.selection : [picture.shortcode]
        if chosen.count == 1 {
            Button("Rename…") {
                newName = picture.shortcode
                renaming = picture
            }
        }
        Menu("Use As") {
            ForEach(EmojiSetContent.Usage.allCases) { usage in
                Button {
                    model.setUsage(usage, for: chosen)
                } label: {
                    let all = model.pictures.filter { chosen.contains($0.shortcode) }.allSatisfy { $0.usage == usage }
                    if all { Label(usage.title, systemImage: "checkmark") } else { Text(usage.title) }
                }
            }
        }
        Divider()
        Button(chosen.count == 1 ? "Remove" : "Remove \(chosen.count) Pictures") { model.remove(chosen) }
    }

    // MARK: Doing

    /// A click selects one; ⌘-click adds or takes out one; ⇧-click selects from the last to it.
    /// The pictures then have the keys, as Finder's do once one's clicked: Select All selects
    /// them, not the name's text.
    private func select(_ picture: EmojiSetContent.Picture) {
        picturesFocused = true
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if model.selection.remove(picture.shortcode) == nil { model.selection.insert(picture.shortcode) }
        } else if flags.contains(.shift), let anchor = model.pictures.firstIndex(where: { model.selection.contains($0.shortcode) }),
                  let target = model.pictures.firstIndex(of: picture) {
            let range = min(anchor, target)...max(anchor, target)
            model.selection.formUnion(model.pictures[range].map(\.shortcode))
        } else {
            model.selection = [picture.shortcode]
        }
    }

    private func choosePictures() {
        if let paths = DevHooks.pickedFile {
            model.add(paths.split(separator: ",").map { URL(fileURLWithPath: String($0)) })
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .zip, .folder]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.message = "Choose pictures, folders of them, or .zip files. Each is named from its file."
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        model.add(panel.urls)
    }
}

/// A picture in the grid: as it looks, and the name it's typed by; what it's for, if not both.
private struct PictureCell: View {
    let picture: EmojiSetContent.Picture
    let media: MediaLoader
    let isSelected: Bool

    var body: some View {
        VStack(spacing: 4) {
            EmoticonImage(url: picture.url, size: 44, media: media)
                .frame(width: 56, height: 52)
            Text(picture.shortcode)
                .font(.caption)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(isSelected ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
                .padding(.horizontal, 4)
                .background(isSelected ? Color.accentColor : .clear, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
            if picture.usage != .both {
                Text(picture.usage == .sticker ? "Sticker" : "Emoji")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(isSelected ? Color.primary.opacity(0.08) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .contentShape(Rectangle())
        .help(picture.body.map { "\(picture.code) — \($0)" } ?? picture.code)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(picture.code + (picture.usage == .both ? "" : ", \(picture.usage == .sticker ? "sticker" : "emoji") only"))
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
    }
}

/// Asks where a Telegram sticker pack is (one made with maunium's stickerpicker: its pack's
/// file, its list of packs, or its page), finds the packs there, and adds those chosen.
private struct StickerPackSheet: View {
    let add: ([EmojiImport.StickerPack]) -> Void
    @State private var address = DevHooks.stickerPackAddress ?? ""
    @State private var packs: [EmojiImport.StickerPack] = []
    @State private var chosen: Set<String> = []
    @State private var isLooking = false
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add a Telegram Sticker Pack")
                    .font(.headline)
                Text("The address of a pack brought into Matrix with maunium’s stickerpicker: its pack file, or the stickerpicker’s own page. Its stickers are added as they are, nothing uploaded again.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                TextField("https://", text: $address)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(look)
                Button("Find Packs", action: look)
                    .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isLooking)
            }
            if isLooking {
                ProgressView().controlSize(.small)
            } else if let failure {
                Text(failure)
                    .foregroundStyle(.red)
            } else if !packs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(packs, id: \.title) { pack in
                        Toggle(isOn: Binding(get: { chosen.contains(pack.title) },
                                             set: { if $0 { chosen.insert(pack.title) } else { chosen.remove(pack.title) } })) {
                            Text("\(pack.title)  ").fontWeight(.medium)
                                + Text("\(pack.stickers.count) sticker\(pack.stickers.count == 1 ? "" : "s")").foregroundColor(.secondary)
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(chosen.count > 1 ? "Add \(chosen.count) Packs" : "Add Pack") {
                    add(packs.filter { chosen.contains($0.title) })
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .task { if !address.isEmpty { look() } }
    }

    private func look() {
        let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: typed.contains("://") ? typed : "https://" + typed), !isLooking else { return }
        isLooking = true
        failure = nil
        Task {
            do {
                packs = try await EmojiImport.stickerPacks(at: url)
                chosen = Set(packs.map(\.title))
            } catch {
                packs = []
                failure = (error as? LocalizedError)?.errorDescription ?? error.actionMessage
            }
            isLooking = false
        }
    }
}

// MARK: - A room's sets

/// A room's sets of custom emoji and stickers: whether you have each in every room, and, for
/// those who may change the room, each to change, and a new one to start.
struct RoomEmojiSetsSheet: View {
    let account: AccountSession
    let roomID: String
    @State private var canChange = false
    @State private var editing: EmojiSetPlace?
    @State private var asksForName = false
    @State private var newName = ""
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss

    private var roomName: String { account.rooms.first { $0.id == roomID }?.name ?? "this room" }
    private var packs: [EmojiPack] { account.roomEmojiPacks[roomID] ?? [] }

    var body: some View { WithPerceptionTracking {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Custom Emoji in \(roomName)")
                    .font(.headline)
                Text("Everyone in the room can use them here. Use a set in every room to have it everywhere else too.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(20)
            Divider()
            Group {
                if packs.isEmpty {
                    EmptyState {
                        Label("No Custom Emoji", systemImage: "face.smiling")
                    } description: {
                        Text(canChange ? "Start a set for the room, and add pictures to it."
                                       : "People who can change the room’s settings can add them.")
                    }
                } else {
                    List {
                        ForEach(packs) { pack in WithPerceptionTracking { row(pack) } }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                if canChange {
                    Button("New Set…") {
                        newName = ""
                        asksForName = true
                    }
                }
                if let failure {
                    Text(failure).font(.callout).foregroundStyle(.red).lineLimit(2)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(14)
        }
        .frame(width: 460, height: 380)
        .task {
            canChange = await account.canChangeEmojiSets(in: roomID)
            account.refreshOwnEmojiPacks()
        }
        .sheet(item: $editing) { place in WithPerceptionTracking {
            let existing = packs.first { $0.id == place.id }
            EmojiSetEditor(account: account, place: place, title: existing?.name ?? "New Set",
                           detail: "In \(roomName), for everyone in it.",
                           newName: existing == nil ? newName.trimmingCharacters(in: .whitespaces) : nil)
        } }
        .alert("New Set", isPresented: $asksForName) {
            TextField("Name", text: $newName)
            Button("Create") {
                let key = account.newEmojiSetKey(named: newName, in: roomID)
                editing = .room(roomID: roomID, stateKey: key)
            }
            .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A name for the set, shown above its pictures.")
        }
    } }

    private func row(_ pack: EmojiPack) -> some View {
        let stateKey = String(pack.id.dropFirst(roomID.count + 1))
        let first = (pack.emoticons + pack.stickers).first
        return HStack(spacing: 10) {
            if let first {
                EmoticonImage(url: first.url, size: 28, media: account.media)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(pack.name).fontWeight(.medium)
                Text("\(pack.emoticons.count) emoji, \(pack.stickers.count) sticker\(pack.stickers.count == 1 ? "" : "s")")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Toggle("Use in Every Room", isOn: Binding(
                get: { account.isEverywhere(roomID: roomID, stateKey: stateKey) },
                set: { everywhere in
                    Task {
                        do {
                            try await account.setEverywhere(everywhere, roomID: roomID, stateKey: stateKey)
                            failure = nil
                        } catch {
                            failure = "Couldn’t change it: \(error.actionMessage)"
                        }
                    }
                }))
                .toggleStyle(.checkbox)
            if canChange {
                Button("Edit…") { editing = .room(roomID: roomID, stateKey: stateKey) }
            }
        }
        .padding(.vertical, 4)
    }
}
