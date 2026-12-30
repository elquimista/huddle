import AppKit
import Perception
import SwiftUI

extension View {
    /// Asks for a line of text in an alert: a name for something, say. SwiftUI's own from macOS
    /// 13. An alert of SwiftUI's on macOS 12 shows its buttons and leaves a text field out, so
    /// there it's AppKit's, over the window this is in.
    ///
    /// - Parameters:
    ///   - text: what the field starts with, and what's typed, up to date when `perform` runs.
    ///   - needsText: whether the button waits for something to be typed.
    ///   - other: a second button, for something else to do (red, for something taken away).
    func textPrompt(_ title: String, isPresented: Binding<Bool>, text: Binding<String>, placeholder: String,
                    message: String? = nil, action: String, needsText: Bool = false,
                    other: TextPromptButton? = nil, perform: @escaping () -> Void) -> some View {
        modifier(TextPrompt(title: title, isPresented: isPresented, text: text, placeholder: placeholder,
                            message: message, action: action, needsText: needsText, other: other, perform: perform))
    }
}

struct TextPromptButton {
    let title: String
    let perform: () -> Void
}

private struct TextPrompt: ViewModifier {
    let title: String
    @Binding var isPresented: Bool
    @Binding var text: String
    let placeholder: String
    let message: String?
    let action: String
    let needsText: Bool
    let other: TextPromptButton?
    let perform: () -> Void

    @State private var alert = TextPromptAlert()

    func body(content: Content) -> some View {
        if #available(macOS 13.0, *) {
            content.alert(title, isPresented: $isPresented) { WithPerceptionTracking {
                TextField(placeholder, text: $text)
                Button(action, action: perform)
                    .disabled(needsText && text.isBlank)
                if let other {
                    Button(other.title, role: .destructive, action: other.perform)
                }
                Button("Cancel", role: .cancel) {}
            } } message: {
                if let message { Text(message) }
            }
        } else {
            content
                .background(WindowReader { alert.window = $0; if isPresented { show() } })
                .onChanged(of: isPresented) { if isPresented { show() } else { alert.dismiss() } }
        }
    }

    private func show() {
        alert.show(title: title, message: message, text: text, placeholder: placeholder, action: action,
                   needsText: needsText, other: other?.title) { choice, typed in
            text = typed
            switch choice {
            case .action: perform()
            case .other: other?.perform()
            case .cancel: break
            }
            isPresented = false
        }
    }
}

private extension String {
    var isBlank: Bool { trimmingCharacters(in: .whitespaces).isEmpty }
}

/// macOS 12's prompt: an AppKit alert with a field in it, as a sheet on its window.
@MainActor
final class TextPromptAlert: NSObject, NSTextFieldDelegate {
    enum Choice { case action, other, cancel }

    weak var window: NSWindow?
    private(set) var alert: NSAlert?
    private var needsText = false

    func show(title: String, message: String?, text: String, placeholder: String, action: String,
              needsText: Bool, other: String?, completion: @escaping (Choice, String) -> Void) {
        guard alert == nil, let window else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message ?? ""
        alert.addButton(withTitle: action)
        if let other { alert.addButton(withTitle: other).hasDestructiveAction = true }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 22))
        field.stringValue = text
        field.placeholderString = placeholder
        field.setAccessibilityLabel(placeholder)
        field.delegate = self
        // One line, that moves along as more's typed than it shows.
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        alert.accessoryView = field
        alert.layout()
        alert.window.initialFirstResponder = field

        self.alert = alert
        self.needsText = needsText
        updateButton(for: text)
        alert.beginSheetModal(for: window) { [weak self] response in
            let typed = field.stringValue
            self?.alert = nil
            let choice: Choice = switch response {
            case .alertFirstButtonReturn: .action
            case .alertSecondButtonReturn where other != nil: .other
            default: .cancel
            }
            // Once it has gone: what's done may put up a sheet, or another alert, of its own.
            DispatchQueue.main.async { completion(choice, typed) }
        }
    }

    /// Taken away without an answer.
    func dismiss() {
        guard let alert else { return }
        alert.window.sheetParent?.endSheet(alert.window, returnCode: .cancel)
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField else { return }
        updateButton(for: field.stringValue)
    }

    /// Return and Esc typed in the field are its alert's buttons. AppKit doesn't always pass them
    /// on from a field put in an alert.
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            alert?.buttons.first?.performClick(nil)
        case #selector(NSResponder.cancelOperation(_:)):
            alert?.buttons.last?.performClick(nil)
        default:
            return false
        }
        return true
    }

    private func updateButton(for text: String) {
        alert?.buttons.first?.isEnabled = !needsText || !text.isBlank
    }
}
