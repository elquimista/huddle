import SwiftUI

/// A message's text as the timeline shows it: one Text, or, for a message holding a table, its
/// pieces in turn, each table drawn as a grid. `trailing` (" (edited)"), if any, follows the last
/// of them.
struct RichMessageText: View {
    let text: AttributedString
    let trailing: Text?

    var body: some View {
        let segments = MessageSegments.split(text)
        if segments.count == 1, case .text(let only)? = segments.first {
            trailing.map { Text(only) + $0 } ?? Text(only)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(segments.enumerated()), id: \.offset) { index, segment in
                    let isLast = index == segments.count - 1
                    switch segment {
                    case .text(let piece):
                        (isLast ? trailing.map { Text(piece) + $0 } ?? Text(piece) : Text(piece))
                            .fixedSize(horizontal: false, vertical: true)
                    case .table(let table):
                        MessageTableView(table: table)
                        if isLast, let trailing { trailing }
                    }
                }
            }
        }
    }
}

/// A message's text, cut where its tables begin and end (MessageFormatter marks their cells).
enum MessageSegments {
    enum Segment {
        case text(AttributedString)
        case table(Table)
    }

    struct Table {
        /// Each row's cells, in order; a row cut short has fewer.
        var rows: [[AttributedString]]
        var headerRows: Set<Int>
        var columns: Int
    }

    /// A table bigger than this reads as text, as it does in plain text: laid out, a message
    /// could otherwise be thousands of cells across or down.
    static let largestTable = (columns: 24, rows: 300)

    static func split(_ text: AttributedString) -> [Segment] {
        let marked = text.runs[TableCellAttribute.self]
        guard marked.contains(where: { $0.0 != nil }) else { return [.text(text)] }
        var segments: [Segment] = []
        var pending = AttributedString()
        var table: (number: Int, cells: [Int: [Int: AttributedString]], headerRows: Set<Int>, asText: AttributedString)?

        func endText() {
            let trimmed = trimmingNewlines(pending)
            if !trimmed.characters.isEmpty { segments.append(.text(trimmed)) }
            pending = AttributedString()
        }
        func endTable() {
            guard let found = table else { return }
            table = nil
            let columns = (found.cells.values.compactMap { $0.keys.max() }.max() ?? -1) + 1
            guard columns > 0, !found.cells.isEmpty else { return }
            guard columns <= largestTable.columns, found.cells.count <= largestTable.rows else {
                pending = found.asText
                endText()
                return
            }
            let rows = found.cells.keys.sorted().map { row in
                (0..<columns).map { trimmingWhitespace(found.cells[row]?[$0] ?? AttributedString()) }
            }
            segments.append(.table(Table(rows: rows, headerRows: found.headerRows, columns: columns)))
        }

        for (cell, range) in marked {
            if let cell {
                if table?.number != cell.table {
                    endTable()
                    endText()
                    table = (cell.table, [:], [], AttributedString())
                }
                table?.asText.append(text[range])
                // What stands between cells (column -1) is only for plain text.
                guard cell.column >= 0 else { continue }
                table?.cells[cell.row, default: [:]][cell.column, default: AttributedString()].append(text[range])
                if cell.isHeader { table?.headerRows.insert(cell.row) }
            } else {
                endTable()
                pending.append(text[range])
            }
        }
        endTable()
        endText()
        return segments
    }

    private static func trimmingNewlines(_ text: AttributedString) -> AttributedString {
        trimming(text) { $0.isNewline }
    }

    /// Spaces and line breaks, not the narrow ones padding a pill.
    private static func trimmingWhitespace(_ text: AttributedString) -> AttributedString {
        trimming(text) { $0 == " " || $0 == "\t" || $0.isNewline }
    }

    private static func trimming(_ text: AttributedString, where test: (Character) -> Bool) -> AttributedString {
        var text = text
        while let first = text.characters.first, test(first) {
            text.removeSubrange(text.startIndex..<text.characters.index(after: text.startIndex))
        }
        while let last = text.characters.last, test(last) {
            text.removeSubrange(text.characters.index(before: text.endIndex)..<text.endIndex)
        }
        return text
    }
}

/// A table in a message: its header over a line, and the rest of its rows each with a fainter
/// one between them, in a rounded frame.
struct MessageTableView: View {
    let table: MessageSegments.Table

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
            ForEach(table.rows.indices, id: \.self) { row in
                if row > 0 {
                    // As wide as the table, not as all the room there is.
                    Divider()
                        .opacity(table.headerRows.contains(row - 1) ? 1 : 0.5)
                        .gridCellUnsizedAxes(.horizontal)
                }
                GridRow {
                    ForEach(0..<table.columns, id: \.self) { column in
                        Text(table.rows[row][column])
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.separator)
        }
    }
}
