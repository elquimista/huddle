import MatrixRustSDK
import SwiftUI
import XCTest
@testable import Huddle

/// Colouring code by its language (SyntaxHighlighter.swift), and where messages show it
/// (MessageFormatter.swift).
final class SyntaxHighlighterTests: XCTestCase {
    typealias Kind = SyntaxHighlighter.Kind

    /// Each token's text and kind, in order.
    private func tokens(_ code: String, _ language: String) -> [String]? {
        let characters = Array(code)
        return SyntaxHighlighter.tokens(in: code, language: language)?.map { token in
            "\(token.kind): " + String(characters[token.range])
        }
    }

    func testSwift() {
        XCTAssertEqual(tokens("let name = \"Huddle\" // the app\n@MainActor struct App { var count = 42 }", "swift"), [
            "keyword: let", "string: \"Huddle\"", "comment: // the app", "attribute: @MainActor",
            "keyword: struct", "type: App", "keyword: var", "number: 42",
        ])
        // A Swift string in three quotes runs over lines; an apostrophe in a comment is no string.
        XCTAssertEqual(tokens("let s = \"\"\"\n  it's\n  \"\"\"", "Swift"), ["keyword: let", "string: \"\"\"\n  it's\n  \"\"\""])
        // ALL_CAPS isn't a type.
        XCTAssertEqual(tokens("MAX_SIZE + Size", "swift"), ["type: Size"])
    }

    func testPythonAndShell() {
        XCTAssertEqual(tokens("def greet(name):\n    \"\"\"Says hello.\"\"\"\n    return f\"hi {name}\"  # done", "py"), [
            "keyword: def", "string: \"\"\"Says hello.\"\"\"", "keyword: return", "string: \"hi {name}\"", "comment: # done",
        ])
        XCTAssertEqual(tokens("echo \"$HOME\" # where\nexport PATH=$PATH:/bin\necho don't", "bash"), [
            "keyword: echo", "string: \"$HOME\"", "comment: # where", "keyword: export", "attribute: $PATH",
            "keyword: echo",
        ])
        // In a shell, a "#" in a word is no comment.
        XCTAssertEqual(tokens("echo a#b", "sh"), ["keyword: echo"])
    }

    func testDataFormats() {
        XCTAssertEqual(tokens("{\"name\": \"Huddle\", \"count\": 3, \"ok\": true}", "json"), [
            "type: \"name\"", "string: \"Huddle\"", "type: \"count\"", "number: 3", "type: \"ok\"", "keyword: true",
        ])
        XCTAssertEqual(tokens("name: Huddle\n- version: 1.5 # current\nurl: http://a.b", "yaml"), [
            "type: name", "type: version", "number: 1.5", "comment: # current", "type: url",
        ])
        XCTAssertEqual(tokens("[server]\nport = 8008\nname = \"dev\"", "toml"), [
            "section: [server]", "type: port", "number: 8008", "type: name", "string: \"dev\"",
        ])
        XCTAssertEqual(tokens("SELECT name FROM users WHERE id = 7 -- all", "sql"), [
            "keyword: SELECT", "keyword: FROM", "keyword: WHERE", "number: 7", "comment: -- all",
        ])
    }

    func testOtherLanguages() {
        XCTAssertEqual(tokens("#[derive(Debug)]\nfn main() { let c: u8 = b'a'; }", "rust"), [
            "attribute: #[derive(Debug)]", "keyword: fn", "keyword: let", "keyword: u8", "string: 'a'",
        ])
        XCTAssertEqual(tokens("#include <stdio.h>\nint main(void) { return 0; } /* done */", "c"), [
            "attribute: #include", "keyword: int", "keyword: void", "keyword: return", "number: 0",
            "comment: /* done */",
        ])
        XCTAssertEqual(tokens("const t = `a\nb`; // x", "js"), ["keyword: const", "string: `a\nb`", "comment: // x"])
    }

    func testMarkupAndDiffs() {
        XCTAssertEqual(tokens("<a href=\"https://x\" hidden>link</a><!-- note -->", "html"), [
            "keyword: a", "attribute: href", "string: \"https://x\"", "attribute: hidden", "keyword: a",
            "comment: <!-- note -->",
        ])
        XCTAssertEqual(tokens("--- a/x\n+++ b/x\n@@ -1 +1 @@\n-old\n+new\n same", "diff"), [
            "section: --- a/x", "section: +++ b/x", "section: @@ -1 +1 @@", "removed: -old", "added: +new",
        ])
    }

    /// The longest block coloured takes moments, whatever is in it.
    func testALongBlockIsQuick() {
        let lines = ["let value = \"text\" // note", "    /* a comment */", "name: key", "SELECT 1 -- x", "<a b=\"c\">", "#if X"]
        var code = ""
        let chunk = lines.joined(separator: "\n") + "\n"
        while code.count + chunk.count <= SyntaxHighlighter.longest { code += chunk }
        for language in ["swift", "yaml", "sql", "html", "c", "diff"] {
            let started = Date()
            _ = SyntaxHighlighter.tokens(in: code, language: language)
            XCTAssertLessThan(Date().timeIntervalSince(started), 1, language)
        }
        // And in a message, every token coloured.
        let escaped = code.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
        let started = Date()
        let shown = MessageFormatter.render(text: "", html: "<pre><code class=\"language-swift\">\(escaped)</code></pre>",
                                            mentionsRoom: false, ownUserID: "@me:example.org") { _ in nil }
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "in a message")
        let colored = shown.runs.filter { $0[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] != nil }
        XCTAssertGreaterThan(colored.count, 1000)
    }

    func testUnknownLanguages() {
        XCTAssertNil(tokens("anything", "brainfork"))
        XCTAssertNotNil(tokens("x", "C++"))
        XCTAssertNotNil(tokens("x", "objective-c"))
    }

    // MARK: In messages

    private func colored(_ html: String, keepsLinkText: Bool = false) -> [String] {
        let text = MessageFormatter.render(text: "", html: html, mentionsRoom: false, ownUserID: "@me:example.org",
                                           keepsLinkText: keepsLinkText) { _ in nil }
        return text.runs.compactMap { run in
            run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] == nil ? nil : String(text[run.range].characters)
        }
    }

    /// A block whose language is named is coloured; one with none isn't guessed at, nor plain text.
    func testCodeBlocksAreColoredByTheirLanguage() {
        XCTAssertEqual(colored("<pre><code class=\"language-swift\">let x = \"a\" // b\n</code></pre>"), ["let", "\"a\"", "// b"])
        XCTAssertEqual(colored("<p>Run:</p><pre><code class=\"lang language-sh\">echo $HOME\n</code></pre>"), ["echo", "$HOME"])
        XCTAssertEqual(colored("<pre><code>let x = \"a\"\n</code></pre>"), [])
        XCTAssertEqual(colored("<pre><code class=\"language-swift\">let x = 1\n</code></pre>", keepsLinkText: true), [])
        // Inline code stays as it is.
        XCTAssertEqual(colored("<code class=\"language-swift\">let x</code>"), [])
    }
}
