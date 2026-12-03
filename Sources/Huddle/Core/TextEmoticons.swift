import Foundation

/// Emoticons typed as text (":)", "<3") and the emoji each becomes, for Element's "Automatically
/// replace plain text emoji" (ElementPreferences.swift): the pairs Element replaces, which are
/// emojibase's. One is replaced as a space or a new line is typed after it, or at the end of a
/// message as it's sent, as in Element: on its own, at the start or after a space; ":-)" as ":)";
/// and in lowercase if not as typed (":P" or ":p", but "xD" isn't "XD"'s).
enum TextEmoticons {
    static let table: [String: String] = [
        ":D": "😄", "xD": "😆", "XD": "😆", ":'D": "🤣", ":')": "😂", ":)": "🙂", ";)": "😉", ":>": "😊",
        "o:)": "😇", "O:)": "😇", ":x": "😘", ":X": "😘", ":*": "😚", ":p": "😛", ":P": "😛", ";p": "😜",
        ";P": "😜", "xp": "😝", "xP": "😝", "XP": "😝", ":l": "🤔", ":L": "🤔", ":z": "🤐", ":Z": "🤐",
        ":|": "😐️", ":#": "😶", ":j": "😏", ":?": "😒", "8D": "😬", "%(": "🤢", ":&": "🥴", "xo": "😵",
        "XO": "😵", "8)": "😎", ":B": "🤓", ":/": "😕", ":(": "☹️", ":o": "😲", ":O": "😲", ":$": "😳",
        ":s": "😧", ":S": "😧", ":'(": "😢", ":'o": "😭", "Dx": "😱", "x(": "😖", "X(": "😖", ":<": "😓",
        "D:": "😩", ":c": "😫", ":C": "😫", ">:/": "😡", ":@": "🤬", ">:)": "😈", ">:(": "👿", ">0)": "👹",
        ":3": "😽", "</3": "💔", "<3": "❤️", "\\m/": "🤘", "\\M/": "🤘", ":{>": "🧙‍♂️", ":E": "🧛", "8#": "🧟",
    ]

    /// The emoji for an emoticon as typed, if it is one.
    static func emoji(for typed: String) -> String? {
        guard !typed.isEmpty, typed.count <= 4 else { return nil }
        let query = typed.replacingOccurrences(of: "-", with: "", options: [], range: typed.range(of: "-"))
        return table[query] ?? table[query.lowercased()]
    }

    /// The emoticon that ends just before a place in the text, standing on its own (at the
    /// start, or after a space or new line), and the emoji for it.
    static func match(endingAt end: String.Index, in text: String) -> (range: Range<String.Index>, emoji: String)? {
        let before = text[..<end]
        let start = before.lastIndex(where: \.isWhitespace).map { before.index(after: $0) } ?? before.startIndex
        let range = start..<end
        guard let emoji = emoji(for: String(text[range])) else { return nil }
        return (range, emoji)
    }

    /// A message with the emoticon it ends with, if any, made its emoji, as it's sent.
    static func replacingLast(in text: String, isInCode: (Int) -> Bool = { _ in false }) -> String {
        guard let found = match(endingAt: text.endIndex, in: text),
              !isInCode(NSRange(found.range, in: text).location) else { return text }
        return text.replacingCharacters(in: found.range, with: found.emoji)
    }
}
