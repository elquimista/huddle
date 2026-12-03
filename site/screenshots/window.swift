// Huddle Dev's window, for the website's screenshots (capture.sh).
//
//   swift site/screenshots/window.swift place <width> <height>
//       Before Dev opens: where its window will open (its MainWindowFrame default), at that size and
//       clear of the pointer, wherever you left it. Whatever a window opens under the pointer shows
//       as hovered (a message's actions, a row's highlight) until the pointer moves, so it goes beside
//       the pointer, partly off the screen if need be: macOS still draws all of it, and
//       screencapture -l takes all of it.
//
//   swift site/screenshots/window.swift <pid>
//       Once it's open: closes the room list's "No recovery key yet" (the made-up accounts have none),
//       through Accessibility so Dev isn't brought forward, and prints the window's number for
//       screencapture -l.
import AppKit
import ApplicationServices

func fail(_ message: String) -> Never {
    FileHandle.standardError.write((message + "\n").data(using: .utf8)!)
    exit(1)
}

let arguments = CommandLine.arguments

if arguments.count == 4, arguments[1] == "place", let width = Double(arguments[2]), let height = Double(arguments[3]) {
    guard let screen = NSScreen.screens.first?.frame, let defaults = UserDefaults(suiteName: "app.huddle.Huddle.dev")
    else { fail("no screen") }
    let pointer = NSEvent.mouseLocation
    var frame = NSRect(x: 60, y: screen.maxY - 40 - height, width: width, height: height)
    if frame.insetBy(dx: -40, dy: -40).contains(pointer) {
        frame.origin.x = pointer.x > screen.midX ? pointer.x - 40 - width : pointer.x + 40
    }
    // As AppKit writes a frame: the window's, then the screen's.
    let saved = defaults.string(forKey: "MainWindowFrame")?.split(separator: " ") ?? []
    let screenPart = saved.count == 8 ? saved[4...].joined(separator: " ")
        : "0 0 \(Int(screen.width)) \(Int(screen.height))"
    defaults.set("\(Int(frame.minX)) \(Int(frame.minY)) \(Int(width)) \(Int(height)) \(screenPart) ", forKey: "MainWindowFrame")
    exit(0)
}

guard arguments.count == 2, let pid = pid_t(arguments[1]) else {
    fail("usage: window.swift place <width> <height> | window.swift <pid>")
}

func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
    return value as? T
}

/// Presses every button in the window whose tooltip is `help`.
func press(help: String, in element: AXUIElement) {
    if (attribute(element, kAXRoleAttribute) as String?) == kAXButtonRole,
       (attribute(element, kAXHelpAttribute) as String?) == help {
        AXUIElementPerformAction(element, kAXPressAction as CFString)
    }
    for child in (attribute(element, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
        press(help: help, in: child)
    }
}

let app = AXUIElementCreateApplication(pid)
let windows: [AXUIElement] = attribute(app, kAXWindowsAttribute) ?? []
let standard = windows.filter { (attribute($0, kAXSubroleAttribute) as String?) == kAXStandardWindowSubrole }
guard let window = standard.first else { fail("no window") }
press(help: "Don’t suggest this again", in: window)

// The window server's number for the same window: the app's window at that position.
var position = CGPoint.zero
var size = CGSize.zero
if let value: AXValue = attribute(window, kAXPositionAttribute) { AXValueGetValue(value, .cgPoint, &position) }
if let value: AXValue = attribute(window, kAXSizeAttribute) { AXValueGetValue(value, .cgSize, &size) }

// Not while the pointer is over the window (you working there, say): what it's over shows as hovered.
// Once it has left, the hover goes with it. Up to a minute.
let screenTop = NSScreen.screens.first?.frame.maxY ?? 0
for _ in 0..<120 {
    let mouse = NSEvent.mouseLocation
    let pointer = CGPoint(x: mouse.x, y: screenTop - mouse.y)
    guard CGRect(origin: position, size: size).insetBy(dx: -8, dy: -8).contains(pointer) else { break }
    Thread.sleep(forTimeInterval: 0.5)
}
// A hover the pointer left behind (passing over the window while it was in view) goes when the window
// is hidden and shown again, without Dev coming forward.
if let running = NSRunningApplication(processIdentifier: pid) {
    running.hide()
    Thread.sleep(forTimeInterval: 0.6)
    running.unhide()
}
Thread.sleep(forTimeInterval: 1.0)
let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
let match = list.first { info in
    guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
          (info[kCGWindowLayer as String] as? Int) == 0,
          let bounds = info[kCGWindowBounds as String] as? [String: Double] else { return false }
    return abs((bounds["X"] ?? -1) - position.x) < 2 && abs((bounds["Y"] ?? -1) - position.y) < 2
}
guard let number = match?[kCGWindowNumber as String] as? Int else { fail("window not found") }
print(number)
