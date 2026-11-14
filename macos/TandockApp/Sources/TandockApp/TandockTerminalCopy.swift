import Foundation
import SwiftTerm

/// Rebuilds the text for a terminal selection so that copying keeps the
/// characters and line structure the user actually selected.
///
/// SwiftTerm represents a selection as an inclusive start/end pair — that is
/// what `selectAll` (`end.col == cols - 1`) and the mouse drag store — but it
/// renders that range through `Terminal.getText(start:end:)`, whose
/// `_getSelectedLines` helper treats `end.col` as exclusive. Two problems
/// follow, both fixed here:
///
///   * the character under the end column is dropped, so dragging across a word
///     to its last letter copies everything but that letter;
///   * a selection ending on a row whose text is shorter than the end column
///     produces no terminator, so the break between the last two lines is lost.
///
/// This helper walks the selected rows directly: columns are read inclusively,
/// and the separator is decided from the row's own `isWrapped` flag. A
/// soft-wrapped row continues the previous logical line and joins with nothing;
/// every other row ends a logical line and therefore contributes one `"\n"`.
enum TandockTerminalCopy {
    /// The text for the current selection, or `""` when nothing is selected.
    @MainActor
    static func selectedText(in view: TerminalView) -> String {
        guard let terminal = view.terminal, let selection = view.selection,
              selection.active else { return "" }

        let (start, end) = ordered(selection.start, selection.end)
        return text(in: terminal, from: start, to: end)
    }

    /// Orders two positions so the earlier one comes first.
    static func ordered(_ a: Position, _ b: Position) -> (start: Position, end: Position) {
        if Position.compare(a, b) == .after {
            return (b, a)
        }
        return (a, b)
    }

    /// Extracts the selected text from `start` through `end`, inclusive.
    static func text(in terminal: Terminal, from start: Position, to end: Position) -> String {
        let (first, last) = ordered(start, end)
        guard first.row >= 0, last.row >= first.row else { return "" }

        var result = ""
        var row = first.row
        while row <= last.row {
            guard let line = terminal.getScrollInvariantLine(row: row) else {
                // Past the end of the buffer: nothing further can be selected.
                break
            }

            let isFirstRow = row == first.row
            let isLastRow = row == last.row

            // Columns are inclusive for the first and last rows of the
            // selection, and cover the whole row for the rows in between.
            let startCol = isFirstRow ? max(0, first.col) : 0
            let endCol: Int
            if isLastRow {
                endCol = min(last.col + 1, line.count)
            } else {
                endCol = line.count
            }

            let segment: String
            if endCol > startCol {
                segment = line.translateToString(
                    trimRight: true,
                    startCol: min(startCol, line.count),
                    endCol: endCol,
                    skipNullCellsFollowingWide: true,
                    characterProvider: { terminal.getCharacter(for: $0) }
                )
            } else {
                segment = ""
            }

            // A soft-wrapped row is a continuation, so it adds no separator.
            // Every other row closes a logical line and contributes one.
            let continuesPreviousLine = line.isWrapped && row != first.row
            if continuesPreviousLine {
                result += segment
            } else {
                if !isFirstRow {
                    result += "\n"
                }
                result += segment
            }

            row += 1
        }
        return result
    }
}