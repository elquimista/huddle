import AppKit
import SwiftUI

/// Colours for a block of code whose sender named its language (```swift), as Xcode colours code:
/// keywords, strings, comments, numbers, type names and attributes; in a diff, the lines added and
/// removed. A small tokenizer for the languages people paste most, not a parser: it reads code the
/// way a glance does, and whatever it doesn't know stays as it was sent. A block with no language
/// isn't guessed at, as a log or a list could be taken for anything.
enum SyntaxHighlighter {
    enum Kind: Equatable {
        case keyword, string, comment, number, type, attribute
        /// A diff's lines, and its headers (or a TOML or INI file's sections).
        case added, removed, section
    }

    struct Token: Equatable {
        /// In characters, from the start of the code.
        let range: Range<Int>
        let kind: Kind
    }

    /// Longer blocks are left as they are: colouring them would cost more than it gives.
    static let longest = 50_000

    /// The tokens in `code`, in order and apart; nil for a language this doesn't know.
    static func tokens(in code: String, language: String) -> [Token]? {
        guard let grammar = Grammar.named(language) else { return nil }
        return tokens(in: code, grammar: grammar)
    }

    static func tokens(in code: String, grammar: Grammar) -> [Token] {
        let characters = Array(code)
        switch grammar.mode {
        case .code:
            var scanner = CodeScanner(characters, grammar)
            return scanner.scan()
        case .markup: return markupTokens(characters)
        case .diff: return diffTokens(characters)
        }
    }

    // MARK: Colours

    /// Xcode's own, in its default light and dark themes.
    static func color(_ kind: Kind) -> Color {
        switch kind {
        case .keyword: keyword
        case .string: string
        case .comment: comment
        case .number: number
        case .type: type
        case .attribute: attribute
        case .added: added
        case .removed: removed
        case .section: section
        }
    }

    private static let keyword = dynamic(light: 0x9B2393, dark: 0xFC5FA3)
    private static let string = dynamic(light: 0xC41A16, dark: 0xFC6A5D)
    private static let comment = dynamic(light: 0x5D6C79, dark: 0x7F8C98)
    private static let number = dynamic(light: 0x1C00CF, dark: 0xD0BF69)
    private static let type = dynamic(light: 0x0B4F79, dark: 0x5DD8FF)
    private static let attribute = dynamic(light: 0x815F03, dark: 0xFD8F3F)
    private static let added = dynamic(light: 0x1A7F37, dark: 0x56D364)
    private static let removed = dynamic(light: 0xCF222E, dark: 0xF85149)
    private static let section = dynamic(light: 0x8250DF, dark: 0xBC8CFF)

    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func color(_ rgb: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255,
                    blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
        }
        let (light, dark) = (color(light), color(dark))
        return Color(nsColor: NSColor(name: nil) { $0.isDark ? dark : light })
    }

    // MARK: Markup and diffs

    /// HTML, XML and the like: tag names, their attributes and values, and comments.
    private static func markupTokens(_ characters: [Character]) -> [Token] {
        var tokens: [Token] = []
        let count = characters.count
        var index = 0
        func isNameCharacter(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "-" || character == ":" || character == "_" || character == "."
        }
        while index < count {
            if characters.starts(with: "<!--", at: index) {
                let end = characters.end(of: "-->", from: index + 4) ?? count
                tokens.append(Token(range: index..<end, kind: .comment))
                index = end
            } else if characters[index] == "<", index + 1 < count,
                      characters[index + 1].isLetter || "/!?".contains(characters[index + 1]) {
                var cursor = index + 1
                if "/!?".contains(characters[cursor]) { cursor += 1 }
                let nameStart = cursor
                while cursor < count, isNameCharacter(characters[cursor]) { cursor += 1 }
                if cursor > nameStart { tokens.append(Token(range: nameStart..<cursor, kind: .keyword)) }
                // Its attributes, to the tag's end.
                while cursor < count, characters[cursor] != ">" {
                    let character = characters[cursor]
                    if character == "\"" || character == "'" {
                        let end = characters.firstIndex(of: character, from: cursor + 1).map { $0 + 1 } ?? count
                        tokens.append(Token(range: cursor..<end, kind: .string))
                        cursor = end
                    } else if character.isLetter {
                        let start = cursor
                        while cursor < count, isNameCharacter(characters[cursor]) { cursor += 1 }
                        tokens.append(Token(range: start..<cursor, kind: .attribute))
                    } else {
                        cursor += 1
                    }
                }
                index = cursor
            } else {
                index += 1
            }
        }
        return tokens
    }

    /// A diff, line by line: its file headers and hunks, and the lines added and removed.
    private static func diffTokens(_ characters: [Character]) -> [Token] {
        var tokens: [Token] = []
        var start = 0
        while start < characters.count {
            let end = characters.firstIndex(of: "\n", from: start) ?? characters.count
            let kind: Kind? = if characters.starts(with: "+++", at: start) || characters.starts(with: "---", at: start)
                || characters.starts(with: "@@", at: start) || characters.starts(with: "diff ", at: start) {
                .section
            } else if characters.starts(with: "+", at: start) {
                .added
            } else if characters.starts(with: "-", at: start) {
                .removed
            } else {
                nil
            }
            if let kind, end > start { tokens.append(Token(range: start..<end, kind: kind)) }
            start = end + 1
        }
        return tokens
    }
}

// MARK: Languages

extension SyntaxHighlighter {
    /// What marks out a language's tokens.
    struct Grammar {
        enum Mode { case code, markup, diff }

        var mode = Mode.code
        var keywords: Set<String> = []
        /// SQL's, and a Dockerfile's, in any case.
        var keywordsIgnoreCase = false
        var lineComments: [String] = []
        var blockComments: [(open: String, close: String)] = []
        var quotes: Set<Character> = ["\"", "'"]
        /// Quotes whose strings may run over lines (JavaScript's `…`).
        var multilineQuotes: Set<Character> = []
        /// Strings in three quotes, running over lines: Python's and Swift's.
        var longQuotes: [String] = []
        /// A "#" begins a comment only at a line's start or after a space: not in $# or a URL.
        var hashNeedsSpace = false
        /// Words starting in capitals are types, by the language's habit (not ALL_CAPS ones).
        var capitalizedTypes = false
        /// @objc, @Published, decorators.
        var attributePrefix: Character?
        /// #include, #if: at a line's start.
        var preprocessor = false
        /// $name and ${name}.
        var dollarVariables = false
        /// JSON's keys: a string followed by a colon.
        var keysBeforeColon = false
        /// YAML's keys (key: value) and TOML's and INI's (key = value), at a line's start; and
        /// their [sections].
        var lineKeys: Character?

        func isKeyword(_ word: String) -> Bool {
            keywords.contains(keywordsIgnoreCase ? word.lowercased() : word)
        }

        /// The grammar for a language as a code block names it ("swift", "js", "c++").
        /// A language's name as it's written for people ("JavaScript" for "js"), for a block of
        /// code's corner: the one it was named by, where that's a name of its own ("Bash", "JSX").
        /// One this doesn't know, as its sender wrote it.
        static func displayName(of name: String) -> String {
            let names = [
                "swift": "Swift", "js": "JavaScript", "javascript": "JavaScript", "jsx": "JSX", "mjs": "JavaScript",
                "cjs": "JavaScript", "node": "JavaScript", "ts": "TypeScript", "typescript": "TypeScript",
                "tsx": "TSX", "py": "Python", "python": "Python", "python3": "Python", "py3": "Python",
                "rb": "Ruby", "ruby": "Ruby", "go": "Go", "golang": "Go", "rs": "Rust", "rust": "Rust",
                "java": "Java", "kt": "Kotlin", "kotlin": "Kotlin", "kts": "Kotlin", "c": "C", "h": "C",
                "cpp": "C++", "c++": "C++", "cc": "C++", "cxx": "C++", "hpp": "C++", "hh": "C++", "hxx": "C++",
                "cs": "C#", "csharp": "C#", "c#": "C#", "objc": "Objective-C", "objective-c": "Objective-C",
                "objectivec": "Objective-C", "m": "Objective-C", "mm": "Objective-C++",
                "objective-c++": "Objective-C++", "php": "PHP", "sh": "Shell", "shell": "Shell", "bash": "Bash",
                "zsh": "Zsh", "fish": "Fish", "ksh": "Ksh", "console": "Console", "shellsession": "Console",
                "sql": "SQL", "mysql": "MySQL", "postgres": "PostgreSQL", "postgresql": "PostgreSQL",
                "psql": "PostgreSQL", "sqlite": "SQLite", "plsql": "PL/SQL", "tsql": "T-SQL", "lua": "Lua",
                "dart": "Dart", "scala": "Scala", "json": "JSON", "jsonc": "JSON", "json5": "JSON5",
                "yaml": "YAML", "yml": "YAML", "toml": "TOML", "ini": "INI", "cfg": "Config", "conf": "Config",
                "properties": "Properties", "dockerfile": "Dockerfile", "docker": "Dockerfile", "css": "CSS",
                "scss": "SCSS", "sass": "Sass", "less": "Less", "html": "HTML", "htm": "HTML",
                "xhtml": "XHTML", "xml": "XML", "svg": "SVG", "plist": "Property List", "vue": "Vue",
                "xaml": "XAML", "diff": "Diff", "patch": "Diff",
            ]
            return names[name.lowercased()] ?? name
        }

        static func named(_ name: String) -> Grammar? {
            switch name.lowercased() {
            case "swift": swift
            case "js", "javascript", "jsx", "mjs", "cjs", "node": javascript
            case "ts", "typescript", "tsx": typescript
            case "py", "python", "python3", "py3": python
            case "rb", "ruby": ruby
            case "go", "golang": go
            case "rs", "rust": rust
            case "java": java
            case "kt", "kotlin", "kts": kotlin
            case "c", "h": c
            case "cpp", "c++", "cc", "cxx", "hpp", "hh", "hxx": cpp
            case "cs", "csharp", "c#": csharp
            case "objc", "objective-c", "objectivec", "m", "mm", "objective-c++": objectiveC
            case "php": php
            case "sh", "bash", "zsh", "shell", "console", "shellsession", "fish", "ksh": shell
            case "sql", "mysql", "postgres", "postgresql", "psql", "sqlite", "plsql", "tsql": sql
            case "lua": lua
            case "dart": dart
            case "scala": scala
            case "json", "jsonc", "json5": json
            case "yaml", "yml": yaml
            case "toml": toml
            case "ini", "cfg", "conf", "properties": ini
            case "dockerfile", "docker": dockerfile
            case "css", "scss", "sass", "less": css
            case "html", "htm", "xhtml", "xml", "svg", "plist", "vue", "xaml": Grammar(mode: .markup)
            case "diff", "patch": Grammar(mode: .diff)
            default: nil
            }
        }

        private static func words(_ list: String) -> Set<String> { Set(list.split(separator: " ").map(String.init)) }

        private static let cComments: [(open: String, close: String)] = [("/*", "*/")]

        static let swift = Grammar(
            keywords: words("""
            associatedtype class deinit enum extension fileprivate func import init inout internal let open operator \
            private precedencegroup protocol public rethrows static struct subscript typealias var break case catch \
            continue default defer do else fallthrough for guard if in repeat return throw switch where while as Any \
            await false is nil self Self super throws true try async actor some any lazy mutating nonmutating \
            override weak unowned convenience dynamic final required optional get set willSet didSet indirect \
            consume borrowing consuming macro package nonisolated isolated sending
            """),
            lineComments: ["//"], blockComments: cComments, quotes: ["\""], longQuotes: ["\"\"\""],
            capitalizedTypes: true, attributePrefix: "@", preprocessor: true)

        private static let javascriptWords = """
            break case catch class const continue debugger default delete do else export extends finally for \
            function if import in instanceof new return super switch this throw try typeof var void while with \
            yield let static enum await async implements interface package private protected public null true false \
            undefined of as from get set
            """

        static let javascript = Grammar(
            keywords: words(javascriptWords), lineComments: ["//"], blockComments: cComments,
            quotes: ["\"", "'", "`"], multilineQuotes: ["`"], capitalizedTypes: true, attributePrefix: "@")

        static let typescript = Grammar(
            keywords: words(javascriptWords + """
             type namespace declare abstract readonly keyof infer is unknown never any number string boolean symbol \
            bigint object satisfies override
            """),
            lineComments: ["//"], blockComments: cComments, quotes: ["\"", "'", "`"], multilineQuotes: ["`"],
            capitalizedTypes: true, attributePrefix: "@")

        static let python = Grammar(
            keywords: words("""
            False None True and as assert async await break class continue def del elif else except finally for from \
            global if import in is lambda nonlocal not or pass raise return try while with yield match case self cls \
            print
            """),
            lineComments: ["#"], longQuotes: ["\"\"\"", "'''"], capitalizedTypes: true, attributePrefix: "@")

        static let ruby = Grammar(
            keywords: words("""
            BEGIN END alias and begin break case class def do else elsif end ensure false for if in module next nil \
            not or redo rescue retry return self super then true undef unless until when while yield require \
            require_relative attr_accessor attr_reader attr_writer private protected public lambda proc puts include \
            extend raise
            """),
            lineComments: ["#"], blockComments: [("=begin", "=end")], hashNeedsSpace: true, capitalizedTypes: true)

        static let go = Grammar(
            keywords: words("""
            break case chan const continue default defer else fallthrough for func go goto if import interface map \
            package range return select struct switch type var true false nil iota append len make new cap panic \
            recover string int int8 int16 int32 int64 uint uint8 uint16 uint32 uint64 uintptr float32 float64 bool \
            byte rune error any
            """),
            lineComments: ["//"], blockComments: cComments, quotes: ["\"", "'", "`"], multilineQuotes: ["`"])

        static let rust = Grammar(
            keywords: words("""
            as async await break const continue crate dyn else enum extern false fn for if impl in let loop match mod \
            move mut pub ref return self Self static struct super trait true type unsafe use where while i8 i16 i32 \
            i64 i128 isize u8 u16 u32 u64 u128 usize f32 f64 bool char str
            """),
            lineComments: ["//"], blockComments: cComments, capitalizedTypes: true, attributePrefix: "#")

        static let java = Grammar(
            keywords: words("""
            abstract assert boolean break byte case catch char class const continue default do double else enum \
            extends final finally float for goto if implements import instanceof int interface long native new \
            package private protected public return short static strictfp super switch synchronized this throw \
            throws transient try void volatile while true false null var record sealed permits yield
            """),
            lineComments: ["//"], blockComments: cComments, capitalizedTypes: true, attributePrefix: "@")

        static let kotlin = Grammar(
            keywords: words("""
            as break class continue do else false for fun if in interface is null object package return super this \
            throw true try typealias typeof val var when while by catch constructor finally get import init set \
            where abstract annotation companion const crossinline data enum external final infix inline inner \
            internal lateinit noinline open operator out override private protected public reified sealed suspend \
            tailrec vararg
            """),
            lineComments: ["//"], blockComments: cComments, longQuotes: ["\"\"\""], capitalizedTypes: true,
            attributePrefix: "@")

        private static let cWords = """
            auto break case char const continue default do double else enum extern float for goto if inline int \
            long register restrict return short signed sizeof static struct switch typedef union unsigned void \
            volatile while bool true false NULL
            """

        static let c = Grammar(keywords: words(cWords), lineComments: ["//"], blockComments: cComments,
                               preprocessor: true)

        static let cpp = Grammar(
            keywords: words(cWords + """
             nullptr class namespace template typename public private protected virtual override new delete this \
            using try catch throw const_cast static_cast dynamic_cast reinterpret_cast constexpr consteval noexcept \
            operator friend explicit mutable decltype final concept requires co_await co_return co_yield std
            """),
            lineComments: ["//"], blockComments: cComments, preprocessor: true)

        static let csharp = Grammar(
            keywords: words("""
            abstract as base bool break byte case catch char checked class const continue decimal default delegate do \
            double else enum event explicit extern false finally fixed float for foreach goto if implicit in int \
            interface internal is lock long namespace new null object operator out override params private protected \
            public readonly ref return sbyte sealed short sizeof stackalloc static string struct switch this throw \
            true try typeof uint ulong unchecked unsafe ushort using virtual void volatile while var async await get \
            set value yield record init required
            """),
            lineComments: ["//"], blockComments: cComments, capitalizedTypes: true, preprocessor: true)

        static let objectiveC = Grammar(
            keywords: words(cWords + " id self super nil Nil YES NO BOOL instancetype SEL Class IBOutlet IBAction"),
            lineComments: ["//"], blockComments: cComments, capitalizedTypes: true, attributePrefix: "@",
            preprocessor: true)

        static let php = Grammar(
            keywords: words("""
            abstract and array as break callable case catch class clone const continue declare default do echo else \
            elseif empty enddeclare endfor endforeach endif endswitch endwhile extends final finally fn for foreach \
            function global goto if implements include include_once instanceof insteadof interface isset list match \
            namespace new or print private protected public readonly require require_once return static switch throw \
            trait try unset use var while xor yield true false null self parent
            """),
            lineComments: ["//", "#"], blockComments: cComments, capitalizedTypes: true, dollarVariables: true)

        static let shell = Grammar(
            keywords: words("""
            if then else elif fi case esac for select while until do done in function time return exit export local \
            readonly declare unset shift source alias echo cd set trap break continue sudo
            """),
            lineComments: ["#"], hashNeedsSpace: true, dollarVariables: true)

        static let sql = Grammar(
            keywords: words("""
            select from where insert into values update set delete create table drop alter add column primary key \
            foreign references index view join inner left right outer full cross on as and or not null is in like \
            ilike between group by order having limit offset distinct union all case when then else end exists \
            default unique constraint begin commit rollback transaction count sum avg min max cascade if returning \
            with asc desc true false integer int text varchar char boolean date timestamp serial bigint real numeric
            """),
            keywordsIgnoreCase: true, lineComments: ["--"], blockComments: cComments)

        static let lua = Grammar(
            keywords: words("""
            and break do else elseif end false for function goto if in local nil not or repeat return then true \
            until while self require
            """),
            lineComments: ["--"], blockComments: [("--[[", "]]")])

        static let dart = Grammar(
            keywords: words("""
            abstract as assert async await break case catch class const continue covariant default deferred do \
            dynamic else enum export extends extension external factory false final finally for Function get hide if \
            implements import in interface is late library mixin new null on operator part required rethrow return \
            set show static super switch sync this throw true try typedef var void while with yield
            """),
            lineComments: ["//"], blockComments: cComments, longQuotes: ["\"\"\"", "'''"], capitalizedTypes: true,
            attributePrefix: "@")

        static let scala = Grammar(
            keywords: words("""
            abstract case catch class def do else extends false final finally for forSome if implicit import lazy \
            match new null object override package private protected return sealed super this throw trait try true \
            type val var while with yield given using enum then export
            """),
            lineComments: ["//"], blockComments: cComments, longQuotes: ["\"\"\""], capitalizedTypes: true,
            attributePrefix: "@")

        static let json = Grammar(keywords: words("true false null"), lineComments: ["//"],
                                  blockComments: cComments, quotes: ["\""], keysBeforeColon: true)

        static let yaml = Grammar(keywords: words("true false null yes no on off True False Null"),
                                  lineComments: ["#"], hashNeedsSpace: true, lineKeys: ":")

        static let toml = Grammar(keywords: words("true false"), lineComments: ["#"], longQuotes: ["\"\"\"", "'''"],
                                  lineKeys: "=")

        static let ini = Grammar(keywords: words("true false yes no on off"), lineComments: [";", "#"],
                                 lineKeys: "=")

        static let dockerfile = Grammar(
            keywords: words("""
            from run cmd label expose env add copy entrypoint volume user workdir arg onbuild stopsignal healthcheck \
            shell as maintainer
            """),
            keywordsIgnoreCase: true, lineComments: ["#"], hashNeedsSpace: true, dollarVariables: true)

        static let css = Grammar(
            keywords: words("important inherit initial unset none auto"),
            blockComments: cComments, attributePrefix: "@")
    }
}

/// Reads a language's code a character at a time: comments, strings, numbers, words.
private struct CodeScanner {
    typealias Token = SyntaxHighlighter.Token
    let characters: [Character]
    let grammar: SyntaxHighlighter.Grammar
    private var tokens: [Token] = []

    init(_ characters: [Character], _ grammar: SyntaxHighlighter.Grammar) {
        self.characters = characters
        self.grammar = grammar
    }

    mutating func scan() -> [Token] {
        let count = characters.count
        var index = 0
        while index < count {
            let character = characters[index]
            if character.isWhitespace {
                index += 1
            } else if let comment = grammar.blockComments.first(where: { characters.starts(with: $0.open, at: index) }) {
                let end = characters.end(of: comment.close, from: index + comment.open.count) ?? count
                add(index, end, .comment)
                index = end
            } else if let open = grammar.lineComments.first(where: { characters.starts(with: $0, at: index) }),
                      !(open == "#" && grammar.hashNeedsSpace && index > 0 && !characters[index - 1].isWhitespace) {
                let end = characters.firstIndex(of: "\n", from: index) ?? count
                add(index, end, .comment)
                index = end
            } else if grammar.preprocessor, character == "#", isLineStart(index),
                      index + 1 < count, characters[index + 1].isLetter {
                index = word(from: index + 1, as: .attribute, startingAt: index)
            } else if let quote = grammar.longQuotes.first(where: { characters.starts(with: $0, at: index) }) {
                let end = characters.end(of: quote, from: index + quote.count) ?? count
                add(index, end, .string)
                index = end
            } else if grammar.quotes.contains(character) {
                guard let end = closingQuote(character, from: index + 1) else {
                    // Nothing closes it on its line: an apostrophe, or a lifetime ('a), not a string.
                    index += 1
                    continue
                }
                add(index, end, grammar.keysBeforeColon && isFollowedByColon(end) ? .type : .string)
                index = end
            } else if character.isASCII, character.isNumber, index == 0 || !isWordCharacter(characters[index - 1]) {
                var end = index + 1
                while end < count, characters[end].isASCII,
                      isWordCharacter(characters[end]) || characters[end] == "." && end + 1 < count && characters[end + 1].isNumber {
                    end += 1
                }
                add(index, end, .number)
                index = end
            } else if let prefix = grammar.attributePrefix, character == prefix, index + 1 < count,
                      isWordStart(characters[index + 1]) || prefix == "#" && characters[index + 1] == "[" {
                if characters[index + 1] == "[" {
                    // Rust's #[derive(…)].
                    let end = characters.firstIndex(of: "]", from: index).map { $0 + 1 } ?? count
                    add(index, end, .attribute)
                    index = end
                } else {
                    index = word(from: index + 1, as: .attribute, startingAt: index)
                }
            } else if grammar.dollarVariables, character == "$", index + 1 < count,
                      isWordStart(characters[index + 1]) || characters[index + 1] == "{" {
                var end = index + 1
                if characters[end] == "{" {
                    end = characters.firstIndex(of: "}", from: end).map { $0 + 1 } ?? count
                } else {
                    while end < count, isWordCharacter(characters[end]) { end += 1 }
                }
                add(index, end, .attribute)
                index = end
            } else if let separator = grammar.lineKeys, character == "[", isLineStart(index) {
                // A TOML or INI [section].
                let end = characters.firstIndex(of: "\n", from: index) ?? count
                if separator == "=" { add(index, end, .section) }
                index = separator == "=" ? end : index + 1
            } else if isWordStart(character) {
                index = word(from: index, as: nil, startingAt: index)
            } else {
                index += 1
            }
        }
        return tokens
    }

    /// A word from `start`: a keyword, a type, a key, or (with `kind`) whatever that is.
    private mutating func word(from start: Int, as kind: SyntaxHighlighter.Kind?, startingAt tokenStart: Int) -> Int {
        let count = characters.count
        var end = start
        let keyCharacters: Set<Character> = ["-", "."]
        let readsKey = grammar.lineKeys != nil && isLineStart(tokenStart, allowingListMarker: true)
        while end < count, isWordCharacter(characters[end]) || readsKey && keyCharacters.contains(characters[end]) {
            end += 1
        }
        if let kind {
            add(tokenStart, end, kind)
            return end
        }
        let word = String(characters[start..<end])
        if readsKey, let separator = grammar.lineKeys, isFollowedBy(separator, end) {
            add(tokenStart, end, .type)
        } else if grammar.isKeyword(word) {
            add(tokenStart, end, .keyword)
        } else if grammar.capitalizedTypes, characters[start].isUppercase, word.contains(where: \.isLowercase) {
            add(tokenStart, end, .type)
        }
        return end
    }

    private mutating func add(_ start: Int, _ end: Int, _ kind: SyntaxHighlighter.Kind) {
        if end > start { tokens.append(Token(range: start..<end, kind: kind)) }
    }

    /// Just past the quote closing a string, skipping escaped ones; nil if the line ends first
    /// (unless strings in this quote run over lines).
    private func closingQuote(_ quote: Character, from start: Int) -> Int? {
        var index = start
        while index < characters.count {
            let character = characters[index]
            if character == "\\" {
                index += 2
                continue
            }
            if character == quote { return index + 1 }
            if character == "\n", !grammar.multilineQuotes.contains(quote) { return nil }
            index += 1
        }
        return grammar.multilineQuotes.contains(quote) ? characters.count : nil
    }

    /// Whether only spaces (and, for a YAML list's item, a "- ") come before `index` on its line.
    private func isLineStart(_ index: Int, allowingListMarker: Bool = false) -> Bool {
        var cursor = index - 1
        while cursor >= 0, characters[cursor] != "\n" {
            let character = characters[cursor]
            guard character == " " || character == "\t" || allowingListMarker && character == "-" else { return false }
            cursor -= 1
        }
        return true
    }

    private func isFollowedByColon(_ index: Int) -> Bool { isFollowedBy(":", index) }

    /// Whether `separator` comes next after spaces, and (for ":") a space or the line's end after it.
    private func isFollowedBy(_ separator: Character, _ index: Int) -> Bool {
        var cursor = index
        while cursor < characters.count, characters[cursor] == " " || characters[cursor] == "\t" { cursor += 1 }
        guard cursor < characters.count, characters[cursor] == separator else { return false }
        guard separator == ":" else { return true }
        return cursor + 1 == characters.count || characters[cursor + 1].isWhitespace
    }

    private func isWordStart(_ character: Character) -> Bool { character.isLetter || character == "_" }

    private func isWordCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber || character == "_"
    }
}

private extension Array where Element == Character {
    func starts(with prefix: String, at index: Int) -> Bool {
        var cursor = index
        for character in prefix {
            guard cursor < count, self[cursor] == character else { return false }
            cursor += 1
        }
        return true
    }

    /// Just past the first `marker` from `start`, if there is one.
    func end(of marker: String, from start: Int) -> Int? {
        guard !marker.isEmpty, start <= count else { return nil }
        var index = start
        while index < count {
            if starts(with: marker, at: index) { return index + marker.count }
            index += 1
        }
        return nil
    }

    func firstIndex(of character: Character, from start: Int) -> Int? {
        var index = start
        while index < count {
            if self[index] == character { return index }
            index += 1
        }
        return nil
    }
}
