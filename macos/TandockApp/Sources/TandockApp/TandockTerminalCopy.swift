import Foundation
import SwiftTerm

enum TandockTerminalCopy {
    @MainActor
    static func selectedText(in view: TerminalView) -> String {
        guard let terminal = view.terminal, let selection = view.selection,
              selection.active else { return "" }

        let (start, end) = ordered(selection.start, selection.end)
        return text(in: terminal, from: start, to: end)
    }

    static func ordered(_ a: Position, _ b: Position) -> (start: Position, end: Position) {
        if Position.compare(a, b) == .after {
            return (b, a)
        }
        return (a, b)
    }

    static func text(in terminal: Terminal, from start: Position, to end: Position) -> String {
        let (first, last) = ordered(start, end)
        guard first.row >= 0, last.row >= first.row else { return "" }

        var result = ""
        var row = first.row
        while row <= last.row {
            guard let line = terminal.getScrollInvariantLine(row: row) else {
                break
            }

            let isFirstRow = row == first.row
            let isLastRow = row == last.row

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