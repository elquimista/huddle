import SwiftUI
import Perception

/// Light or dark: as the Mac is set, or one of them whatever it's set to.
enum AppAppearance: String, CaseIterable, Identifiable {
    case automatic, light, dark

    static let key = "appearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    var summary: String {
        switch self {
        case .automatic: "Matches your Mac"
        case .light: "Always light"
        case .dark: "Always dark"
        }
    }

    /// The one chosen in Settings.
    static var chosen: AppAppearance {
        UserDefaults.standard.string(forKey: key).flatMap(AppAppearance.init) ?? .automatic
    }

    /// Puts the chosen appearance on every window, sheet and menu of the app's (nil: the Mac's
    /// own). A Dev build started with HUDDLE_DEV_APPEARANCE keeps that one.
    @MainActor static func apply() {
        NSApp.appearance = switch chosen {
        case .automatic: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        DevHooks.applyAppearance()
    }
}

/// How messages are laid out in a room.
enum MessageLayout: String, CaseIterable, Identifiable {
    /// Avatar, then the sender's name above their messages.
    case modern
    /// Chat bubbles: yours on the right, others' on the left.
    case bubbles
    /// One line per message: time, sender, text. No avatars. Yours the other way round, at the right.
    case irc

    static let key = "messageLayout"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .modern: "Modern"
        case .bubbles: "Bubbles"
        case .irc: "IRC"
        }
    }

    var summary: String {
        switch self {
        case .modern: "Avatars and names above messages"
        case .bubbles: "Your messages on the right"
        case .irc: "One line per message, yours on the right"
        }
    }
}

/// How the room list's rows are drawn: two lines each, with the newest message, or one, as
/// Slack's sidebar has them, the pictures small. A room's name has its "#" either way
/// (RoomListView).
enum RoomListStyle: String, CaseIterable, Identifiable {
    case standard
    case compact

    static let key = "roomListStyle"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: "Standard"
        case .compact: "Compact"
        }
    }

    var summary: String {
        switch self {
        case .standard: "Two lines per room, with its newest message"
        case .compact: "One line per room, without its newest message"
        }
    }
}

/// How a message of nothing but a few emoji is drawn.
enum EmojiSize: String, CaseIterable, Identifiable {
    case normal
    case large
    case extraLarge

    static let key = "emojiOnlySize"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .normal: "Normal"
        case .large: "Large"
        case .extraLarge: "Extra Large"
        }
    }

    /// The emoji's point size; nil for the size of ordinary text.
    var pointSize: CGFloat? {
        switch self {
        case .normal: nil
        case .large: 30
        case .extraLarge: 44
        }
    }
}

extension EnvironmentValues {
    /// A layout that overrides the user's choice, for places that need one (threads, whose
    /// narrow panel suits only the modern layout).
    @Entry var forcedMessageLayout: MessageLayout? = nil
    /// The layout a timeline's messages are drawn in, read once by the timeline rather than by
    /// every message, each of which would otherwise keep its own watch on the setting.
    @Entry var messageLayout: MessageLayout = .modern
    /// How emoji-only messages are drawn; read once by the timeline, like the layout.
    @Entry var emojiSize: EmojiSize = .large
    /// How the room list's rows are drawn; read once by the list, not by every row.
    @Entry var roomListStyle: RoomListStyle = .standard
    /// How wide the IRC layout's column of names is; read once by the timeline, like the layout.
    @Entry var ircNameWidth: CGFloat = IRCNameColumn.defaultWidth
    /// And your own name's, at the other end of the row.
    @Entry var ircOwnNameWidth: CGFloat = IRCNameColumn.widths.lowerBound
    /// How wide a message's content (text, pictures, players) can be where it is shown.
    /// Pictures and players shrink to fit it instead of spilling out of a narrow column.
    @Entry var messageContentWidth: CGFloat = .infinity
    /// Where the timeline around a message is being read, for a picture that changes size above
    /// what shows to keep it there (`ReadingPlace.changeAbove`).
    @Entry var readingPlace: ReadingPlace? = nil
    /// The width a timeline has been given, set by whatever lays it out. Measuring the timeline
    /// itself won't do: its content sizes itself to the measurement, and a picture that is too
    /// wide keeps the timeline too wide.
    @Entry var timelineWidth: CGFloat = 0
    /// The account whose room is on screen, for what reaches beyond one timeline: forwarding a
    /// message to another of its rooms, or the room's pinned messages.
    @Entry var accountSession: AccountSession? = nil
}

/// The IRC layout's column of names: each room's as wide as it was last dragged to there, and as
/// its names need in a room where it never was (`NameColumnFit`).
enum IRCNameColumn {
    /// Before any name is known.
    static let defaultWidth: CGFloat = 88
    static let widths: ClosedRange<CGFloat> = 40...260
    /// Where the column starts: after the time.
    static let leading = IRCColumns.time + IRCColumns.afterTime

    static func clamped(_ width: CGFloat) -> CGFloat {
        min(max(width.rounded(), widths.lowerBound), widths.upperBound)
    }
}

/// The rooms' names column widths as dragged, by room ID, read from the defaults once and kept in memory:
/// looking one up as a conversation draws costs nothing, and a room open in two places (the
/// conversation and a thread beside it) follows a change made in either.
@MainActor @Perceptible
final class IRCNameWidths {
    static let shared = IRCNameWidths()
    private static let key = "ircNameColumnWidths"
    private static let longestNamesKey = "nameColumnNeeds"

    private var widths: [String: Double]
    /// The longest name in each room when it was last open, for its column to start at: what it
    /// needs, under whose it is.
    @PerceptionIgnored private var longestNames: [String: [String: Double]]

    private init() {
        let defaults = UserDefaults.standard
        widths = (defaults.dictionary(forKey: Self.key) ?? [:]).compactMapValues { ($0 as? NSNumber)?.doubleValue }
        longestNames = (defaults.dictionary(forKey: Self.longestNamesKey) ?? [:]).compactMapValues { $0 as? [String: Double] }
    }

    /// The width a room's was dragged to; nil where it goes by the names.
    func width(for roomID: String) -> CGFloat? {
        widths[roomID].map { IRCNameColumn.clamped(CGFloat($0)) }
    }

    /// Saved only when it changes; nil has it go by the names again.
    func setWidth(_ width: CGFloat?, for roomID: String) {
        let saved = width.map { Double(IRCNameColumn.clamped($0)) }
        guard widths[roomID] != saved else { return }
        widths[roomID] = saved
        UserDefaults.standard.set(widths, forKey: Self.key)
    }

    func longestName(in roomID: String) -> NameColumnFit.Longest? {
        longestNames[roomID]?.first.map { NameColumnFit.Longest(person: $0.key, width: CGFloat($0.value)) }
    }

    func setLongestName(_ name: NameColumnFit.Longest, in roomID: String) {
        guard longestName(in: roomID) != name else { return }
        longestNames[roomID] = [name.person: Double(name.width)]
        UserDefaults.standard.set(longestNames, forKey: Self.longestNamesKey)
    }
}

/// The Settings window: a tab for each kind of setting, as Mac apps have them. Each tab is as
/// tall as what it holds, and the window takes the height of the tab showing.
struct SettingsView: View {
    enum Tab: String {
        case notifications, appearance, composing, audio, privacy, ignored, accounts, updates
    }

    /// The tab showing, kept across launches; set it to open Settings at a tab.
    static let tabKey = "settingsTab"

    @AppSetting(Self.tabKey) private var storedTab = Tab.notifications
    /// The tab view's selection, kept in step with the stored tab both ways. On macOS 13 a tab
    /// view bound straight to the stored tab changes tabs once and then no more.
    @State private var tab = UserDefaults.standard.string(forKey: SettingsView.tabKey).flatMap(Tab.init) ?? .notifications
    /// The height the tabs are given, which the window follows: the tab's own, reached in
    /// steps when it changes (WindowHeightAnimation).
    @State private var shownHeight: CGFloat?
    @State private var resize = WindowHeightAnimation()
    /// Whether the window can be any height (macOS 12, from the first change of tab on), for
    /// `resize` to move: the tab is laid out once and drawn from the top, whatever shows of it.
    @State private var isWindowFree = false

    var body: some View { WithPerceptionTracking {
        TabView(selection: $tab) {
            NotificationSettingsTab()
                .tabItem { Label("Notifications", systemImage: "bell.badge") }
                .tag(Tab.notifications)
            AppearanceSettingsTab()
                .tabItem { Label("Appearance", systemImage: "paintbrush") }
                .tag(Tab.appearance)
            ComposingSettingsTab()
                .tabItem { Label("Composing", systemImage: "square.and.pencil") }
                .tag(Tab.composing)
            AudioSettingsTab()
                .tabItem { Label("Audio", systemImage: "speaker.wave.2") }
                .tag(Tab.audio)
            PrivacySettingsTab()
                .tabItem { Label("Privacy", systemImage: "hand.raised") }
                .tag(Tab.privacy)
            IgnoredSettingsTab()
                .tabItem { Label("Ignored", systemImage: Symbols.ignored) }
                .tag(Tab.ignored)
            AccountsSettingsTab()
                .tabItem { Label("Accounts", systemImage: "at") }
                .tag(Tab.accounts)
            UpdateSettingsTab()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
                .tag(Tab.updates)
        }
        .environment(\.settingsFormHeight) { height in
            // The first height at once; a new tab's, or a tab growing, in steps.
            guard let from = shownHeight else { shownHeight = height; return }
            if WindowHeightAnimation.movesWindow {
                shownHeight = height
                // Until it's on screen, SwiftUI sizes it.
                guard isWindowFree || resize.window?.isVisible == true else { return }
                isWindowFree = true
                resize.moveWindow(to: height)
            } else {
                resize.run(from: from, to: height) { shownHeight = $0 }
            }
        }
        .frame(height: shownHeight, alignment: .top)
        .frame(minHeight: isWindowFree ? 0 : nil, maxHeight: isWindowFree ? .infinity : nil, alignment: .top)
        .background { WindowReader { resize.window = $0 } }
        // Set while the window was closed (by the emoji picker's link to Appearance, say).
        .onAppear { if tab != storedTab { tab = storedTab } }
        .onChanged(of: tab) { if storedTab != tab { storedTab = tab } }
        .onChanged(of: storedTab) { if tab != storedTab { tab = storedTab } }
    } }
}

extension EnvironmentValues {
    /// Told a settings tab's height as it's laid out.
    @Entry var settingsFormHeight: (CGFloat) -> Void = { _ in }
}

/// Moves the Settings window from one height to another as Mac preference windows do, eased
/// in and out over a quarter of a second. SwiftUI sizes the window to its content at once, and
/// a SwiftUI animation only moves what's drawn inside it: so the height is stepped, about once
/// a screen refresh, each step a size the window takes.
///
/// On macOS 12 the steps move the window itself. There a step through SwiftUI measures every row
/// of the tab again, which the Macs that stop at macOS 12 are too slow to do in time.
@MainActor
final class WindowHeightAnimation {
    static let movesWindow: Bool = {
        if #available(macOS 13, *) { return false }
        return true
    }()
    private static let duration: TimeInterval = 0.25
    /// The most a step moves the clock: a tab can take longer to build than the whole animation,
    /// which would then be over before anything of it was drawn.
    private static let longestStep: TimeInterval = 1 / 30

    weak var window: NSWindow?
    private var task: Task<Void, Never>?
    private var target: CGFloat?

    func run(from start: CGFloat, to end: CGFloat, isSeen: Bool = true, step: @escaping (CGFloat) -> Void) {
        guard end != target else { return }
        target = end
        task?.cancel()
        // With Reduce Motion, straight there.
        guard isSeen, !Motion.isReduced, abs(end - start) > 1 else {
            step(end)
            return
        }
        task = Task { @MainActor in
            var (elapsed, last) = (TimeInterval(0), Date())
            while !Task.isCancelled {
                let now = Date()
                elapsed += min(now.timeIntervalSince(last), Self.longestStep)
                last = now
                step((start + (end - start) * Self.eased(min(1, elapsed / Self.duration))).rounded())
                if elapsed >= Self.duration { break }
                try? await Task.sleep(milliseconds: 8)
            }
        }
    }

    /// Has the window's content `height` tall, its top edge staying where it is.
    func moveWindow(to height: CGFloat) {
        guard let window else { return }
        run(from: window.contentLayoutRect.height, to: height, isSeen: window.isVisible) { [weak window] height in
            guard let window else { return }
            var frame = window.frame
            let taller = height - window.contentLayoutRect.height
            frame.origin.y -= taller
            frame.size.height += taller
            window.setFrame(frame, display: true)
        }
    }

    /// Slow to start, quick through the middle, settling at the end.
    static func eased(_ t: Double) -> Double {
        t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }
}

/// One tab's form: grouped, as wide as every other tab, and as tall as what it holds.
private struct SettingsForm<Content: View>: View {
    /// Every tab's width: as wide as the tabs' row of buttons needs, all eight in sight.
    static var width: CGFloat { 560 }

    @ViewBuilder let content: Content

    @Environment(\.settingsFormHeight) private var reportHeight

    var body: some View { WithPerceptionTracking {
        GroupedForm { content }
            .frame(width: Self.width)
            .fixedSize(horizontal: false, vertical: true)
            .compatOnGeometryChange(for: CGFloat.self, of: \.size.height) { reportHeight($0) }
    } }
}

/// A note under a section, sized and coloured like the rows' own descriptions and lined up with
/// their text.
private struct SectionNote: View {
    let text: String

    var body: some View { WithPerceptionTracking {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 10)
    } }
}

/// A row with its name and a line about it on the left and its control on the right, like a
/// toggle's row. Laid out by hand for controls the form would otherwise put under their label.
private struct SettingRow<Control: View>: View {
    let title: String
    var detail: String? = nil
    /// Lines the detail always takes, for one that changes, so the row (and the window) keeps
    /// its height as it does.
    var detailLines: Int? = nil
    @ViewBuilder let control: Control

    var body: some View { WithPerceptionTracking {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail)
                        .compatLineLimit(detailLines ?? .max, reservesSpace: detailLines != nil)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            control
        }
    } }
}

// MARK: - Notifications

private struct NotificationSettingsTab: View {
    @AppSetting(NotificationSettings.enabledKey) private var notificationsEnabled = NotificationSettings.enabledByDefault
    /// The sound's id (AlertSound), "" until one's chosen: the default, or None if Play sound was off.
    @AppSetting(AlertSound.key) private var soundChoice = ""
    @AppSetting(NotificationSettings.showsTextKey) private var showsText = true

    var body: some View { WithPerceptionTracking {
        SettingsForm {
            GroupedSection {
                Toggle(isOn: $notificationsEnabled) {
                    Text("Show notifications")
                    Text("New messages, mentions and invitations.")
                }
                // Huddle's own sounds, then macOS's tones, as Messages offers them; each heard as
                // it's chosen, through the device alerts play through.
                GroupedPicker(selection: Binding(get: { AlertSound.chosen.id }, set: { soundChoice = $0 })) {
                    Text(AlertSound.none.title).tag(AlertSound.none.id)
                    Section("Huddle") {
                        ForEach(AlertSound.huddle) { Text($0.title).tag($0.id) }
                    }
                    if !AlertSound.tones.isEmpty {
                        Section("Alert Tones") {
                            ForEach(AlertSound.tones) { Text($0.title).tag($0.id) }
                        }
                    }
                    if !AlertSound.classicTones.isEmpty {
                        Section("Classic") {
                            ForEach(AlertSound.classicTones) { Text($0.title).tag($0.id) }
                        }
                    }
                } label: {
                    // A disabled control dims by itself; its label has to be told.
                    Text("Sound")
                        .foregroundStyle(notificationsEnabled ? .primary : .tertiary)
                    Text("For direct messages, mentions and invitations.")
                        .foregroundStyle(notificationsEnabled ? .secondary : .tertiary)
                }
                .disabled(!notificationsEnabled)
                .onChanged(of: soundChoice) {
                    AlertSound.prepare()
                    AlertSound.chosen.preview()
                }
                .onChanged(of: notificationsEnabled) { AlertSound.prepare() }
                Toggle(isOn: $showsText) {
                    Text("Show message previews")
                        .foregroundStyle(notificationsEnabled ? .primary : .tertiary)
                    Text("When off, notifications show only who sent a message and where.")
                        .foregroundStyle(notificationsEnabled ? .secondary : .tertiary)
                }
                .disabled(!notificationsEnabled)
            } footer: {
                SectionNote(text: "To choose which rooms notify you, Control-click a room and choose Notifications.")
            }
            // Element's own, kept with each account (ElementPreferences.swift).
            AccountSettingsSection { account in
                ElementSettingRow(account: account, title: "Show chat effects",
                                  detail: "Confetti, fireworks and the like across the conversation, as messages bring them (🎉).",
                                  isOn: { $0.showsChatEffects }, save: { try await $0.setElementPreference(.chatEffects, $1) })
            } footer: { several in
                SectionNote(text: "Not while Reduce Motion is on (Accessibility ▸ Display)."
                            + (several ? " Each account has its own, as Element keeps it." : ""))
            }
        }
    } }
}

// MARK: - Appearance

private struct AppearanceSettingsTab: View {
    @AppSetting(AppAppearance.key) private var appearance = AppAppearance.automatic
    @AppSetting(MessageLayout.key) private var layout = MessageLayout.modern
    @AppSetting(EmojiSize.key) private var emojiSize = EmojiSize.large
    @AppSetting(RoomListStyle.key) private var roomListStyle = RoomListStyle.standard
    @AppSetting(RoomListSort.key) private var roomListSort = RoomListSort.activity

    var body: some View { WithPerceptionTracking {
        SettingsForm {
            GroupedSection {
                SettingRow(title: "Appearance", detail: appearance.summary) {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(AppAppearance.allCases) { option in WithPerceptionTracking {
                            Text(option.title).tag(option)
                        } }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            }
            .onChanged(of: appearance) { AppAppearance.apply() }
            GroupedSection {
                SettingRow(title: "Layout", detail: roomListStyle.summary) {
                    Picker("Room list layout", selection: $roomListStyle) {
                        ForEach(RoomListStyle.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                SettingRow(title: "Sort by", detail: roomListSort.summary) {
                    Picker("Sort rooms by", selection: $roomListSort) {
                        ForEach(RoomListSort.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
            } header: {
                Text("Room List")
            }
            GroupedSection {
                SettingRow(title: "Layout", detail: layout.summary) {
                    Picker("Layout", selection: $layout) {
                        ForEach(MessageLayout.allCases) { option in WithPerceptionTracking {
                            Text(option.title).tag(option)
                        } }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                SettingRow(title: "Emoji-only messages") {
                    Picker("Emoji-only messages", selection: $emojiSize) {
                        ForEach(EmojiSize.allCases) { size in WithPerceptionTracking {
                            Text(size.title).tag(size)
                        } }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                    .fixedSize()
                }
                // What the two choices above look like, in the box with them.
                ConversationPreview(layout: layout, emojiSize: emojiSize)
            } header: {
                Text("Messages")
            }
            QuickReactionsSection(layout: layout)
        }
    } }
}

/// The six quick reactions, each a button that opens the emoji picker to put another in its
/// place, and how many of them a message's bar shows. Where that's three, a line sets them apart.
private struct QuickReactionsSection: View {
    let layout: MessageLayout
    @State private var editing: Int?

    private var reactions: QuickReactions { .shared }

    var body: some View { WithPerceptionTracking {
        GroupedSection {
            SettingRow(title: "Quick reactions", detail: "Click one to change it.") {
                HStack(spacing: 3) {
                    ForEach(Array(reactions.emoji.enumerated()), id: \.offset) { index, emoji in WithPerceptionTracking {
                        if index == reactions.onBarCount {
                            Divider().frame(height: 18).padding(.horizontal, 3)
                        }
                        slot(emoji, at: index)
                    } }
                }
            }
            SettingRow(title: "On a message’s bar", detail: barDetail, detailLines: 1) {
                // Read here, where it's tracked: the picker reads its binding later, outside.
                Picker("On a message’s bar", selection: Binding(
                    get: { [onBarCount = reactions.onBarCount] in onBarCount },
                    set: { count in withAnimation(.snappy(duration: 0.2)) { reactions.setOnBarCount(count) } }
                )) {
                    Text("Three").tag(3)
                    Text("Six").tag(6)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }
        } header: {
            Text("Reactions")
        } footer: {
            HStack {
                Spacer()
                Button("Restore Defaults") {
                    withAnimation(.snappy(duration: 0.2)) { reactions.restoreDefaults() }
                }
                .disabled(reactions.areDefaults)
            }
        }
    } }

    /// Bubbles have no bar of their own; a thread's messages, always in the modern layout, do.
    /// (Where six won't fit, as in a thread beside the conversation, the bar shows three.)
    private var barDetail: String {
        layout == .bubbles
            ? "Only in threads, since bubbles have no bar."
            : "Shown when the pointer is over a message."
    }

    private func slot(_ emoji: String, at index: Int) -> some View {
        QuickReactionSlot(emoji: emoji, index: index, isEditing: editing == index) { editing = index }
            .popover(isPresented: Binding(get: { editing == index }, set: { if !$0 { editing = nil } }),
                     arrowEdge: .bottom) { WithPerceptionTracking {
                EmojiPicker(recordsUse: false) { picked in
                    editing = nil
                    withAnimation(.snappy(duration: 0.2)) { reactions.set(picked, at: index) }
                }
            } }
    }
}

/// One quick reaction in Settings: a small well that lights up under the pointer, and outlined
/// in the accent colour while its picker is open.
private struct QuickReactionSlot: View {
    let emoji: String
    let index: Int
    let isEditing: Bool
    let action: () -> Void
    @State private var isHovering = false

    var body: some View { WithPerceptionTracking {
        Button(action: action) {
            Text(emoji)
                .font(.system(size: 17))
                .frame(width: 30, height: 28)
                .background(Color.primary.opacity(isHovering || isEditing ? 0.1 : 0.05),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(isEditing ? AnyShapeStyle(.tint) : AnyShapeStyle(.separator),
                                      lineWidth: isEditing ? 1.5 : 0.5)
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help("Choose another emoji")
        .accessibilityLabel("Quick reaction \(index + 1)")
        .accessibilityValue(emoji)
        .accessibilityHint("Chooses another emoji")
    } }
}

/// Two messages as a room would show them with the choices above: the layout, and an
/// emoji-only reply at its size. As tall as they are, with nothing kept free for a taller
/// choice: the window follows as the choices change (`WindowHeightAnimation`).
private struct ConversationPreview: View {
    let layout: MessageLayout
    let emojiSize: EmojiSize

    private struct Line: Identifiable {
        let id: Int
        let sender: String
        /// Their colour (Decorative), as a person's name and avatar have it.
        let color: Int
        let time: String
        let text: String
        var isEmoji = false
    }

    /// Two people, so each layout shows how it tells them apart.
    private let lines = [
        Line(id: 0, sender: "Bob", color: 5, time: "9:41 AM", text: "Shall we ship the build today?"),
        Line(id: 1, sender: "Alice", color: 3, time: "9:42 AM", text: "🎉🙌", isEmoji: true),
    ]

    var body: some View { WithPerceptionTracking {
        messages(in: layout, emojiSize: emojiSize)
        // A row of the Messages box, which frames it: a card of its own would be a box in a box.
        .padding(.bottom, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy(duration: 0.25), value: layout)
        .animation(.snappy(duration: 0.25), value: emojiSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of messages in the \(layout.title) layout, with emoji \(emojiSize.title.lowercased())")
    } }

    private func messages(in layout: MessageLayout, emojiSize: EmojiSize) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if layout == .irc {
                ircRow(lines[0], answer: lines[1], emojiSize: emojiSize)
            } else {
                ForEach(lines) { line in
                    if layout == .modern { modernRow(line, emojiSize: emojiSize) } else { bubbleRow(line, emojiSize: emojiSize) }
                }
            }
        }
    }

    private func text(_ line: Line, emojiSize: EmojiSize) -> some View {
        Text(line.text)
            .font(line.isEmoji ? emojiSize.pointSize.map { .system(size: $0) } ?? .body : .body)
    }

    private func modernRow(_ line: Line, emojiSize: EmojiSize) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Circle()
                .fill(Decorative.avatarBackground[line.color])
                .frame(width: 28, height: 28)
                .overlay {
                    Text(String(line.sender.prefix(1)))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)
                }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .level, spacing: 6) {
                    Text(line.sender)
                        .fontWeight(.semibold)
                        .foregroundStyle(Decorative.text[line.color])
                        .level()
                    Text(line.time)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .level(.caption1)
                }
                text(line, emojiSize: emojiSize)
            }
        }
        .padding(.top, 9)
    }

    /// Alice's message stands for yours, on the right.
    private func bubbleRow(_ line: Line, emojiSize: EmojiSize) -> some View {
        let isOwn = line.sender == "Alice"
        return HStack {
            if isOwn { Spacer(minLength: 40) }
            Group {
                if line.isEmoji {
                    text(line, emojiSize: emojiSize).padding(isOwn ? .trailing : .leading, Bubble.tailWidth)
                } else {
                    text(line, emojiSize: emojiSize)
                        .padding(Bubble.textInset)
                        .padding(isOwn ? .trailing : .leading, Bubble.tailWidth)
                        .background {
                            BubbleShape(isOwn: isOwn, joinsAbove: false, joinsBelow: false)
                                .fill(isOwn ? Bubble.own : Bubble.others)
                        }
                }
            }
            if !isOwn { Spacer(minLength: 40) }
        }
        .padding(.top, 8)
    }

    /// Alice's message stands for yours, beside Bob's, the other way round.
    private func ircRow(_ line: Line, answer: Line, emojiSize: EmojiSize) -> some View {
        HStack(alignment: .level, spacing: IRCColumns.gap) {
            HStack(alignment: .level, spacing: IRCColumns.afterTime) {
                ircTime(line)
                ircName(line)
            }
            text(line, emojiSize: emojiSize)
            Spacer(minLength: 8)
            text(answer, emojiSize: emojiSize)
            HStack(alignment: .level, spacing: IRCColumns.afterTime) {
                ircName(answer)
                ircTime(answer)
            }
        }
        .padding(.top, MessageRowSpace.top(.irc, startsRun: true))
        .padding(.bottom, MessageRowSpace.bottom(.irc))
    }

    private func ircTime(_ line: Line) -> some View {
        Text(line.time)
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.tertiary)
            .fixedSize()
            .level(.caption1)
    }

    private func ircName(_ line: Line) -> some View {
        Text(line.sender)
            .fontWeight(.medium)
            .foregroundStyle(Decorative.text[line.color])
            .fixedSize()
            .level()
    }
}

// MARK: - Composing

/// Writing messages, as Mail's Composing settings are: Element's own settings for it, which it
/// keeps with each account (ElementPreferences.swift). With several accounts, one at a time, chosen
/// above them (the one showing in the window, to begin with): a switch for each account under
/// each of three would make the tab taller than the screen.
private struct ComposingSettingsTab: View {
    var body: some View {
        SettingsForm {
            AccountSettingsSection { account in
                ElementSettingRow(account: account, title: "Write in Markdown",
                                  detail: "**Bold**, _italics_, `code`, lists and links. Off, messages go as typed.",
                                  isOn: { $0.usesMarkdown }, save: { try await $0.setElementPreference(.markdown, $1) })
                ElementSettingRow(account: account, title: "Send with ⌘-Return",
                                  detail: "Return starts a new line, as in Mail.",
                                  isOn: { $0.sendsWithCommandReturn },
                                  save: { try await $0.setElementPreference(.commandReturn, $1) })
                ElementSettingRow(account: account, title: "Add a dash after a starting mention",
                                  detail: "“Bob - see you at 3”, where Element puts a colon, which reads as if Bob said it.",
                                  isOn: { $0.addsDashAfterLeadingMention },
                                  save: { try await $0.setElementPreference(.leadingMention, $1) })
                ElementSettingRow(account: account, title: "Suggest emoji as you type",
                                  detail: ":thu offers 👍. Off, a name typed in full still becomes its emoji.",
                                  isOn: { $0.suggestsEmoji }, save: { try await $0.setElementPreference(.emojiSuggestions, $1) })
                ElementSettingRow(account: account, title: "Replace emoticons with emoji",
                                  detail: ":) becomes 🙂 and <3 becomes ❤️ as you type.",
                                  isOn: { $0.replacesEmoticons }, save: { try await $0.setElementPreference(.emoticons, $1) })
                ElementSettingRow(account: account, title: "Show stickers",
                                  detail: "Beside emoji, under the smiley in the message field.",
                                  isOn: { $0.showsStickers }, save: { try await $0.setElementPreference(.stickers, $1) })
            } footer: { several in
                SectionNote(text: several ? "Each account has its own, as Element keeps them. /plain sends one message as typed."
                                          : "/plain sends one message as typed, Markdown on or off.")
            } more: { account in
                GroupedSection {
                    ElementSettingRow(account: account, title: "Show line numbers",
                                      detail: "Down the side of each block of code in messages.",
                                      isOn: { $0.codeBlockPreferences.numbersLines },
                                      save: { try await $0.setElementPreference(.codeLineNumbers, $1) })
                    ElementSettingRow(account: account, title: "Show long code in full",
                                      detail: "Off, a block over \(MessageCodeView.longest) lines shows its first \(MessageCodeView.shownShort), "
                                          + "with a button for the rest.",
                                      isOn: { $0.codeBlockPreferences.showsInFull },
                                      save: { try await $0.setElementPreference(.expandedCode, $1) })
                } header: {
                    Text("Code Blocks")
                }
            }
        }
    }
}

// MARK: - Audio

/// The microphone and speaker Huddle uses (AudioDevices): macOS's, or one chosen. The same
/// choice as a call's menu has.
private struct AudioSettingsTab: View {
    var body: some View { WithPerceptionTracking {
        SettingsForm {
            GroupedSection {
                AudioDevicePicker(kind: .microphone) {
                    Text("Microphone")
                    Text("For calls and voice messages.")
                }
                AudioDevicePicker(kind: .speaker) {
                    Text("Speaker")
                    Text("For calls and their ringing.")
                }
            } footer: {
                SectionNote(text: "“Same as System” follows Sound settings. A device that isn’t connected is used again when it is.")
            }
        }
    } }
}

// MARK: - Privacy

private struct PrivacySettingsTab: View {
    @Environment(AccountStore.self) private var store
    @AppSetting(OwnPresence.sharingKey) private var sharesPresence = true
    @AppSetting(HistoryIndexer.defaultsKey) private var indexesFullHistory = true
    @AppSetting(EncryptionPreferences.excludesInsecureDevicesKey) private var excludesInsecureDevices = false
    @AppSetting(LegacyCall.matrixOrgFallbackKey) private var usesMatrixOrgFallback = true
    @AppSetting(LinkPreviewSettings.enabledKey) private var previewsLinks = true
    @AppSetting(LinkPreviewSettings.encryptedKey) private var previewsLinksWhenEncrypted = false

    /// Every account's full-history pass, taken together.
    private var progress: (done: Int, total: Int)? {
        let running = store.accounts.map(\.historyIndexer).filter(\.isRunning)
        guard !running.isEmpty else { return nil }
        return (running.reduce(0) { $0 + $1.roomsDone }, running.reduce(0) { $0 + $1.roomsTotal })
    }

    var body: some View { WithPerceptionTracking {
        SettingsForm {
            GroupedSection {
                Toggle(isOn: $sharesPresence) {
                    Text("Show when I’m online")
                    Text("Lets people in your rooms see when you’re online.")
                }
            } footer: {
                SectionNote(text: "Turning it off also hides when others are online. Some servers don’t share it.")
            }
            AccountSettingsSection { account in
                ElementSettingRow(account: account, title: "Show when I’m typing",
                                  detail: "Lets people see when you’re typing.",
                                  isOn: { $0.sharesTyping }, save: { try await $0.setSharesTyping($1) })
            } footer: { several in
                SectionNote(text: "Turning it off also hides when others are typing."
                            + (several ? " Each account has its own, as Element keeps it." : ""))
            }
            GroupedSection {
                Toggle(isOn: $previewsLinks) {
                    Text("Show link previews")
                    Text("Shows a card under a message with a link: the page’s title and picture, and its video to play.")
                }
                Toggle(isOn: $previewsLinksWhenEncrypted) {
                    Text("Show link previews in encrypted rooms")
                    Text("Your server sees the links it previews, which encryption otherwise keeps from it.")
                }
                .disabled(!previewsLinks)
            } footer: {
                SectionNote(text: "Your server fetches each page to preview it. Some servers don’t make previews.")
            }
            GroupedSection {
                Toggle(isOn: $indexesFullHistory) {
                    Text("Search all history in encrypted rooms")
                    Text("Downloads each room’s history once to index it.")
                }
                if indexesFullHistory, let progress {
                    SettingRow(title: "Indexing messages",
                               detail: "\(progress.done) of \(progress.total) rooms") {
                        ProgressView(value: Double(progress.done), total: Double(max(progress.total, 1)))
                            .frame(width: 120)
                    }
                }
            } footer: {
                SectionNote(text: "The index is encrypted and stays on this Mac.")
            }
            GroupedSection {
                Toggle(isOn: $excludesInsecureDevices) {
                    Text("Exclude unverified devices")
                    Text("Messages to and from unverified devices are blocked.")
                }
                // The accounts' clients took the setting when Huddle opened.
                if excludesInsecureDevices != EncryptionPreferences.excludedInsecureDevicesAtLaunch {
                    SettingRow(title: "Restart Huddle to apply this change") {
                        Button("Restart Now") { AppRelauncher.relaunch() }
                    }
                }
            } footer: {
                SectionNote(text: "When on, this Mac must be verified to send encrypted messages.")
            }
            GroupedSection {
                Toggle(isOn: $usesMatrixOrgFallback) {
                    Text("Use matrix.org to help calls connect")
                    Text("Used when your server can’t relay a call. matrix.org sees your IP address.")
                }
            } footer: {
                SectionNote(text: "When off, these calls connect only if both Macs can reach each other directly.")
            }
        }
        .onChanged(of: indexesFullHistory) { _, on in
            for account in store.accounts {
                if on { account.historyIndexer.start(for: account) } else { account.historyIndexer.stop() }
            }
        }
    } }
}

/// Everyone the accounts ignore, in a pane of their own: a list that can grow long. A few show at
/// their own height, as other panes do; more scroll, in a pane that grows no taller.
private struct IgnoredSettingsTab: View {
    @Environment(AccountStore.self) private var store
    @Environment(\.settingsFormHeight) private var reportHeight

    /// As many as show at their own height (shorter than the pane's height for more).
    private static let mostUnscrolled = 6
    private static let scrollingHeight: CGFloat = 470

    var body: some View { WithPerceptionTracking {
        let count = store.accounts.reduce(0) { $0 + $1.ignoredUserIDs.count }
        if count <= Self.mostUnscrolled {
            SettingsForm { IgnoredPeopleSection(accounts: store.accounts) }
        } else {
            GroupedForm(scrolls: true) { IgnoredPeopleSection(accounts: store.accounts) }
                .frame(width: SettingsForm<EmptyView>.width, height: Self.scrollingHeight)
                .compatOnGeometryChange(for: CGFloat.self, of: \.size.height) { reportHeight($0) }
        }
    } }
}

/// Everyone each account ignores, with a button to stop: the one place they're all listed, their
/// messages being gone from the rooms. The lists are kept with the accounts on the server, so
/// they're the ones Element shows too.
private struct IgnoredPeopleSection: View {
    let accounts: [AccountSession]

    private struct Entry: Identifiable {
        let account: AccountSession
        let userID: String
        var id: String { account.userID + " " + userID }
    }

    private var entries: [Entry] {
        accounts.flatMap { account in account.ignoredUserIDs.map { Entry(account: account, userID: $0) } }
    }

    var body: some View { WithPerceptionTracking {
        GroupedSection {
            if entries.isEmpty {
                Text("You’re not ignoring anyone.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(entries) { entry in
                    IgnoredPersonRow(account: entry.account, userID: entry.userID, showsAccount: accounts.count > 1)
                }
            }
        } header: {
            Text("Ignored People")
        } footer: {
            SectionNote(text: "You don’t see their messages or invitations, in any room. To ignore someone, choose "
                        + "Ignore in the menu of one of their messages, or type /ignore and their name.")
        }
    } }
}

/// Someone ignored: their picture, name and Matrix ID, read from their profile (or the user's own
/// name for them), and Stop Ignoring.
private struct IgnoredPersonRow: View {
    let account: AccountSession
    let userID: String
    /// With more than one account, which of them ignores this person.
    let showsAccount: Bool
    @State private var profileName: String?
    @State private var avatarURL: String?
    @State private var isStopping = false

    private var name: String { account.contactNames[userID] ?? profileName ?? userID.matrixLocalpart }

    var body: some View { WithPerceptionTracking {
        HStack(spacing: 10) {
            AvatarView(media: account.media, url: avatarURL, name: name, seed: userID, size: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .lineLimit(1)
                Text(showsAccount ? "\(userID) · ignored by \(account.displayName ?? account.userID)" : userID)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button("Stop Ignoring") {
                isStopping = true
                let account = account
                let userID = userID
                FailureAlert.run("Couldn’t stop ignoring \(name).") {
                    defer { Task { @MainActor in isStopping = false } }
                    try await account.unignore(userID)
                }
            }
            .disabled(isStopping)
        }
        .accessibilityElement(children: .combine)
        .task(id: userID) {
            guard let profile = try? await account.profile(of: userID) else { return }
            profileName = profile.displayName.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
            avatarURL = profile.avatarUrl
        }
    } }
}

/// One of Element's own settings, kept with each account on the server: its switch, saying it
/// applies in Element too. The same row whichever account it's for, so choosing another account
/// only turns its switch, rather than drawing the row anew (which nudged the switches).
private struct ElementSettingRow: View {
    let account: AccountSession
    let title: String
    let detail: String
    let isOn: (AccountSession) -> Bool
    let save: (AccountSession, Bool) async throws -> Void

    var body: some View {
        ElementSettingToggle(account: account, isOn: isOn, save: save) {
            Text(title)
            Text("\(detail) Also applies in Element.")
        }
    }
}

/// Settings kept with each account, one account at a time, as Settings ▸ Composing and Privacy
/// have them: with several, a menu of the accounts above them, which starts on the one showing
/// in the window whenever the tab is shown, or that account changes. (A switch for each account
/// under each setting made the tabs taller than the screen.)
private struct AccountSettingsSection<Rows: View, Footer: View, More: View>: View {
    @Environment(AccountStore.self) private var store
    @ViewBuilder let rows: (AccountSession) -> Rows
    /// Given whether there are several accounts.
    @ViewBuilder let footer: (Bool) -> Footer
    /// Sections after it, for the same account.
    @ViewBuilder var more: (AccountSession) -> More
    @State private var chosenID: String?

    private var account: AccountSession? {
        store.accounts.first { $0.id == chosenID } ?? store.selected ?? store.accounts.first
    }

    var body: some View { WithPerceptionTracking {
        if let account {
            Group {
                GroupedSection {
                    if store.accounts.count > 1 {
                        AccountPicker(accounts: store.accounts,
                                      selection: Binding(get: { account.id }, set: { chosenID = $0 }))
                    }
                    rows(account)
                } footer: {
                    footer(store.accounts.count > 1)
                }
                more(account)
            }
            .onAppear { chosenID = nil }
            .onChanged(of: store.selected?.id) { chosenID = nil }
        }
    } }
}

extension AccountSettingsSection where More == EmptyView {
    init(@ViewBuilder rows: @escaping (AccountSession) -> Rows, @ViewBuilder footer: @escaping (Bool) -> Footer) {
        self.init(rows: rows, footer: footer, more: { _ in EmptyView() })
    }
}

/// A menu of the accounts, each with its picture, as the title bar shows it (its initial, in its
/// colour, until the picture is in), and its name and Matrix ID. An AppKit pop-up button: a
/// SwiftUI picker shows a picture on the button but not in the menu that opens from it.
private struct AccountPicker: View {
    let accounts: [AccountSession]
    @Binding var selection: String
    /// Goes up as the pictures come in, for the menu to show them.
    @State private var picturesLoaded = 0

    private static let size = 16

    var body: some View { WithPerceptionTracking {
        let _ = picturesLoaded
        CompatLabeledContent("Account") {
            AccountPopUp(items: accounts.map { account in
                AccountPopUp.Item(id: account.id,
                                  title: "\(account.displayName ?? account.userID.matrixLocalpart) (\(account.userID))",
                                  picture: Self.picture(of: account))
            }, selection: $selection)
            .fixedSize()
        }
        .task(id: accounts.map { "\($0.id)|\($0.avatarURL ?? "")" }) {
            for account in accounts {
                guard let url = account.avatarURL, account.media.cached(url: url, size: Self.size) == nil else { continue }
                _ = await account.media.thumbnail(url: url, size: Self.size)
            }
            picturesLoaded += 1
        }
    } }

    @MainActor private static func picture(of account: AccountSession) -> NSImage {
        let avatar = AvatarView(media: account.media, url: account.avatarURL, name: account.displayName ?? account.userID,
                                seed: account.userID, size: CGFloat(size))
        return CompatImageRenderer.render(avatar, size: size)
    }
}

/// The pop-up button itself: its menu's items with their pictures, as Mac menus have them.
private struct AccountPopUp: NSViewRepresentable {
    struct Item {
        let id: String
        let title: String
        let picture: NSImage
    }

    let items: [Item]
    @Binding var selection: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: false)
        // As a picker in a settings form is drawn: its value and the arrows, without a bezel.
        button.isBordered = false
        button.target = context.coordinator
        button.action = #selector(Coordinator.chose(_:))
        return button
    }

    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.choose = { selection = $0 }
        let menu = NSMenu()
        for item in items {
            let menuItem = NSMenuItem(title: item.title, action: nil, keyEquivalent: "")
            menuItem.image = item.picture
            menuItem.representedObject = item.id
            menu.addItem(menuItem)
        }
        button.menu = menu
        if let index = items.firstIndex(where: { $0.id == selection }) { button.selectItem(at: index) }
    }

    final class Coordinator: NSObject {
        var choose: (String) -> Void = { _ in }

        @objc func chose(_ sender: NSPopUpButton) {
            guard let id = sender.selectedItem?.representedObject as? String else { return }
            choose(id)
        }
    }
}

private struct ElementSettingToggle<Label: View>: View {
    let account: AccountSession
    let isOn: (AccountSession) -> Bool
    let save: (AccountSession, Bool) async throws -> Void
    @ViewBuilder let label: Label
    @State private var failure: String?

    var body: some View { WithPerceptionTracking {
        Toggle(isOn: Binding(get: { isOn(account) }, set: change)) {
            label
            if let failure {
                Text(failure).foregroundStyle(.red)
            }
        }
        // One account's failure to save isn't another's.
        .onChanged(of: account.id) { failure = nil }
    } }

    private func change(_ on: Bool) {
        failure = nil
        Task {
            do {
                try await save(account, on)
            } catch {
                failure = "Couldn’t save: \(error.actionMessage)"
            }
        }
    }
}

// MARK: - Accounts

private struct AccountsSettingsTab: View {
    @Environment(AccountStore.self) private var store
    @State private var accountToSignOut: AccountSession?
    @State private var accountToVerify: AccountSession?
    @State private var accountForRecoveryKey: AccountSession?
    @State private var accountToEdit: AccountSession?
    @State private var accountToChangePassword: AccountSession?
    @State private var accountForDevices: AccountSession?

    var body: some View { WithPerceptionTracking {
        SettingsForm {
            GroupedSection {
                ForEach(store.accounts) { account in WithPerceptionTracking {
                    AccountSettingsRow(account: account,
                                       editProfile: { accountToEdit = account },
                                       customEmoji: { showCustomEmoji(of: account) },
                                       changePassword: { accountToChangePassword = account },
                                       devices: { accountForDevices = account },
                                       verify: { accountToVerify = account },
                                       recoveryKey: { accountForRecoveryKey = account },
                                       signOut: { accountToSignOut = account })
                } }
            } footer: {
                HStack {
                    Spacer()
                    Button("Add Account…", action: addAccount)
                }
            }
        }
        .sheet(item: $accountToVerify) { account in WithPerceptionTracking {
            VerificationSheet(account: account)
        } }
        .sheet(item: $accountForRecoveryKey) { account in WithPerceptionTracking {
            RecoveryKeySheet(account: account)
        } }
        .sheet(item: $accountToEdit) { account in WithPerceptionTracking {
            ProfileSheet(account: account)
        } }
        .sheet(item: $accountToChangePassword) { account in WithPerceptionTracking {
            ChangePasswordSheet(account: account)
        } }
        .sheet(item: $accountForDevices) { account in WithPerceptionTracking {
            DevicesSheet(account: account)
        } }
        .confirmationDialog("Sign out of \(accountToSignOut?.userID ?? "")?",
                            isPresented: Binding(get: { accountToSignOut != nil },
                                                 set: { if !$0 { accountToSignOut = nil } })) { WithPerceptionTracking {
            Button("Sign Out", role: .destructive) {
                if let account = accountToSignOut {
                    Task { await store.signOut(account) }
                }
            }
        } } message: {
            Text("This account’s messages and encryption keys will be removed from this Mac.")
        }
    } }
}

extension AccountsSettingsTab {
    /// Signing in happens in the main window, as for the first account: a sheet that tall would
    /// hang off the foot of this window, which is only as tall as its list of accounts.
    private func addAccount() {
        let settings = NSApp.keyWindow
        store.isAddingAccount = true
        NSApp.windows.first { $0 !== settings && $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        settings?.close()
    }

    /// The account's custom emoji, in the main window, as for adding an account: the grid of
    /// them is taller than this window.
    private func showCustomEmoji(of account: AccountSession) {
        let settings = NSApp.keyWindow
        store.selectedID = account.id
        account.sheet = .emojiSet
        NSApp.windows.first { $0 !== settings && $0.isVisible && $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        settings?.close()
    }
}

/// An account: who it is, whether this Mac is a trusted session of it, and in its menu,
/// editing its profile and password, and signing out.
private struct AccountSettingsRow: View {
    let account: AccountSession
    let editProfile: () -> Void
    let customEmoji: () -> Void
    let changePassword: () -> Void
    let devices: () -> Void
    let verify: () -> Void
    let recoveryKey: () -> Void
    let signOut: () -> Void
    @State private var accountToLabel: AccountSession?

    var body: some View { WithPerceptionTracking {
        HStack(alignment: .center, spacing: 12) {
            AvatarView(media: account.media,
                       url: account.avatarURL,
                       name: account.displayName ?? account.userID,
                       seed: account.userID,
                       size: 36)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.displayName ?? account.userID.matrixLocalpart)
                        .fontWeight(.medium)
                    if let label = account.label {
                        // The user's own name for the account, set apart from its profile name.
                        Text(label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                            .accessibilityLabel("Labelled \(label)")
                    }
                }
                Text(account.userID)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                verificationLine
            }
            Spacer(minLength: 8)
            // Signing out is rare and can't be undone: in a menu, not a button on every row. The
            // account's own items, as the title bar's menu has them (AccountMenu).
            Menu { WithPerceptionTracking {
                AccountMenuContent(sections: { menuSections })
            } } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More for this account")
            .accessibilityLabel("More for \(account.displayName ?? account.userID)")
        }
        .padding(.vertical, 2)
        .onAppear {
            if DevHooks.labelPrompt == account.userID.matrixLocalpart { accountToLabel = account }
            if DevHooks.logsMenus {
                print("DEV_SETTINGS_MENU \(account.userID.matrixLocalpart): " + menuSections.map { $0.map(\.title).joined(separator: " | ") }.joined(separator: " | — | "))
                fflush(stdout)
            }
        }
        .accountLabelPrompt(for: $accountToLabel)
    } }

    /// The account's menu, its sheets opening here in Settings.
    private var menuSections: [[AccountMenuItem]] {
        AccountMenu.sections(for: account, actions: AccountMenu.Actions(
            label: { accountToLabel = account },
            editProfile: editProfile,
            customEmoji: customEmoji,
            changePassword: changePassword,
            devices: devices,
            verify: verify,
            recoveryKey: recoveryKey,
            signOut: signOut))
    }

    @ViewBuilder private var verificationLine: some View {
        switch account.verification {
        case .verified:
            Label("This Mac is verified", systemImage: "checkmark.seal.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .labelStyle(TintedIconLabel(tint: .green))
            if account.suggestsRecoveryKey {
                HStack(spacing: 6) {
                    Label("No recovery key", systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .labelStyle(TintedIconLabel(tint: .orange))
                    Button("Set Up…", action: recoveryKey)
                        .buttonStyle(.link)
                        .font(.subheadline)
                }
            }
        case .unverified:
            HStack(spacing: 6) {
                Label("This Mac isn’t verified", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .labelStyle(TintedIconLabel(tint: .orange))
                Button("Verify…", action: verify)
                    .buttonStyle(.link)
                    .font(.subheadline)
            }
        default:
            EmptyView()
        }
    }
}

/// A label whose icon has its own colour, its text the surrounding one.
private struct TintedIconLabel: LabelStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.foregroundStyle(tint)
            configuration.title
        }
    }
}

// MARK: - Updates

private struct UpdateSettingsTab: View {
    @Perception.Bindable private var updater = AppUpdater.shared

    var body: some View { WithPerceptionTracking {
        SettingsForm {
            GroupedSection {
                SettingRow(title: "Huddle \(AppUpdater.version)", detail: lastChecked) {
                    Button("Check Now") { updater.checkForUpdates() }
                        .disabled(!updater.canCheck)
                }
            } footer: {
                if !updater.isAvailable {
                    SectionNote(text: "The Dev build doesn’t update itself.")
                }
            }
            GroupedSection {
                Toggle(isOn: $updater.checksAutomatically) {
                    Text("Check for updates automatically")
                    Text("Checks once a day.")
                }
                Toggle(isOn: $updater.installsAutomatically) {
                    // A disabled switch dims by itself; its label has to be told.
                    Text("Download and install automatically")
                        .foregroundStyle(updater.checksAutomatically ? .primary : .tertiary)
                    Text("Updates are installed when you quit Huddle.")
                        .foregroundStyle(updater.checksAutomatically ? .secondary : .tertiary)
                }
                .disabled(!updater.checksAutomatically)
                Toggle(isOn: $updater.includesBetas) {
                    Text("Include beta versions")
                    Text("Try new features before they’re finished.")
                }
            }
            .disabled(!updater.isAvailable)
        }
    } }

    private var lastChecked: String {
        guard let date = updater.lastChecked else { return "Never checked" }
        if date.timeIntervalSinceNow > -60 { return "Last checked just now" }
        return "Last checked \(date.formatted(.relative(presentation: .named)))"
    }
}

