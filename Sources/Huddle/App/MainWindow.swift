import AppKit
import SwiftUI
import Perception

/// Huddle's one window: kept under a fixed name, opened again if it doesn't come back at launch,
/// and brought back from Window ▸ Huddle after it has been closed.
///
/// macOS reopens an app's windows as they were left, finding each by the name it was saved
/// under. Without a fixed one, SwiftUI names the window after the type of the view the scene
/// shows, so a change to that view in an update renames it: the saved window then matches
/// nothing, and SwiftUI, taking the windows as restored, opens none at all. The fixed name
/// prevents that from now on; the check at launch covers the update that brings it in, and
/// any other time no window comes back.
@MainActor
enum MainWindow {
    static let id = "main"

    /// Closure that opens the main window (using `openWindow` on macOS 13+, or AppKit on macOS 12).
    fileprivate static var open: (() -> Void)?

    /// Last adopted main window, kept weakly so macOS 12 can bring it back after hide/close.
    private static weak var primaryWindow: NSWindow?

    /// Brings the window forward, or opens it if it is closed.
    static func show() {
        if let window = NSApp.windows.first(where: isShowing) {
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        } else if let window = primaryWindow {
            window.makeKeyAndOrderFront(nil)
        } else if let open {
            open()
        } else {
            NSApp.sendAction(#selector(NSWindow.newWindowForTab(_:)), to: nil, from: nil)
        }
    }

    /// Where the window was, kept in the app's defaults as it's moved and resized: for the window
    /// opened after it's closed (⌘W, then the Dock or Window ▸ Huddle), which SwiftUI would
    /// otherwise open at its default size and place. (AppKit's own frame autosave keeps nothing
    /// for a SwiftUI window.) Not while it's full screen, a size it can't be opened at.
    private static let frameKey = "MainWindowFrame"
    private static let adopted = NSHashTable<NSWindow>.weakObjects()

    /// A window as it shows Huddle: put where the last one was, and its place kept from now on.
    static func adopt(_ window: NSWindow) {
        if window.identifier?.rawValue.hasPrefix(id) != true {
            window.identifier = NSUserInterfaceItemIdentifier(id)
        }
        primaryWindow = window
        guard !adopted.contains(window) else { return }
        adopted.add(window)
        if let saved = UserDefaults.standard.string(forKey: frameKey) {
            window.setFrame(from: saved)
        }
        if #unavailable(macOS 13.0) {
            window.isReleasedWhenClosed = false
        }
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification, NSWindow.willCloseNotification] {
            NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                MainActor.assumeIsolated {
                    guard let window, !window.styleMask.contains(.fullScreen), !window.isMiniaturized else { return }
                    UserDefaults.standard.set(window.frameDescriptor, forKey: frameKey)
                }
            }
        }
    }

    /// Whether it's Huddle's window, not Settings or a panel. macOS 12 gives it a name of its own again
    /// once it has shown it, so there it goes by the window.
    static func isMain(_ window: NSWindow) -> Bool {
        window === primaryWindow || window.identifier?.rawValue.hasPrefix(id) == true
    }

    /// Whether this is Huddle's window, open (in view or in the Dock).
    static func isShowing(_ window: NSWindow) -> Bool {
        isMain(window) && (window.isVisible || window.isMiniaturized)
    }

    /// Huddle's window, open and not in the Dock.
    static var window: NSWindow? {
        NSApp.windows.first { isMain($0) && $0.isVisible && !$0.isMiniaturized }
    }

    /// Whether some of Huddle's window can be seen: not closed, in the Dock, on another desktop
    /// or wholly covered by other windows.
    static var isOnScreen: Bool {
        NSApp.windows.contains { window in
            isMain(window) && window.occlusionState.contains(.visible)
        }
    }
}

/// Gives the window it's in to `MainWindow.adopt`, as it shows Huddle.
struct MainWindowFrame: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { WindowWatcher() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class WindowWatcher: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { MainWindow.adopt(window) }
        }
    }
}

/// Window ▸ Huddle (⌘0), as Messages has it. Made with the menus at launch, before there may be
/// any window, it also gives `MainWindow` the action that opens one.
struct MainWindowCommand: View {
    var body: some View { WithPerceptionTracking {
        Button(Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Huddle") {
            MainWindow.show()
        }
        .keyboardShortcut("0", modifiers: .command)
    } }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Quitting during a call leaves it first, given a moment, so the room doesn't go on showing
    /// this device in it.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            let center = CallCenter.shared
            guard !center.calls.isEmpty else { return .terminateNow }
            center.hangUpAll()
            Task { @MainActor in
                for _ in 0..<20 where !center.calls.isEmpty {
                    try? await Task.sleep(milliseconds: 100)
                }
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Files decrypted to be opened or played don't outlast Huddle.
        MediaLoader.clearOpenedFiles(.quit)
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // One window, without tabs: a second, from a tab bar's "+", would show the same account.
        NSWindow.allowsAutomaticWindowTabbing = false
        Notifier.shared.attach()
        PerceptionCheck.start()
        // Before any window is drawn, so none shows in the Mac's appearance first.
        AppAppearance.apply()
        RoomListFilter.adoptOldSetting()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MainActor.assumeIsolated {
            PasteAndMatchStyle.shared.install()
            MenuKeys.start()
            CopiedSelection.shared.install()
            MessageTextMenu.shared.install()
            LinkCursor.shared.install()
            LinkClicks.shared.install()
            TooltipRepair.shared.install()
        }
        // By now macOS has put back what windows it could. If Huddle's isn't among them, it
        // never will be, and the app would sit there with only its menu bar: open it. Not while
        // Huddle is hidden, whose window doesn't show though it's there (a second one would
        // open); unhidden, from the Dock, it opens one if there's none.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            MainActor.assumeIsolated {
                if !NSApp.isHidden, !NSApp.windows.contains(where: MainWindow.isShowing) { MainWindow.show() }
            }
        }
    }
}
