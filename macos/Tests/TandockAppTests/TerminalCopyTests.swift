import AppKit
import SwiftTerm
import Testing
@testable import TandockApp

private final class SilentTerminalDelegate: TerminalDelegate {
    func showCursor(source: Terminal) {}
    func hideCursor(source: Terminal) {}
    func send(source: Terminal, data: ArraySlice<UInt8>) {}
}

@Suite("Terminal copy", .serialized)
@MainActor
struct TerminalCopyTests {
    private func makeTerminal(cols: Int = 20, rows: Int = 10) -> Terminal {
        Terminal(
            delegate: SilentTerminalDelegate(),
            options: TerminalOptions(cols: cols, rows: rows, scrollback: 1000)
        )
    }

    private func text(_ terminal: Terminal, _ sr: Int, _ sc: Int, _ er: Int, _ ec: Int) -> String {
        TandockTerminalCopy.text(
            in: terminal,
            from: Position(col: sc, row: sr),
            to: Position(col: ec, row: er)
        )
    }

    @Test("a selection keeps the character under the end column")
    func endColumnIsInclusive() {
        let terminal = makeTerminal()
        terminal.feed(text: "single\r\nnext\r\n")
        #expect(text(terminal, 0, 0, 0, 5) == "single")
    }

    @Test("a partial column selection keeps both of its ends")
    func partialColumns() {
        let terminal = makeTerminal()
        terminal.feed(text: "hello world\r\n")
        #expect(text(terminal, 0, 6, 0, 10) == "world")
    }

    @Test("a selection running past the end of a row stops at the text")
    func endColumnBeyondText() {
        let terminal = makeTerminal()
        terminal.feed(text: "hi\r\n")
        #expect(text(terminal, 0, 0, 0, 19) == "hi")
    }

    @Test("consecutive lines keep every hard line break")
    func consecutiveLines() {
        let terminal = makeTerminal()
        terminal.feed(text: "alpha\r\nbravo\r\ncharlie\r\n")
        #expect(text(terminal, 0, 0, 2, 7) == "alpha\nbravo\ncharlie")
    }

    @Test("a blank line inside the selection is preserved")
    func blankLineInMiddle() {
        let terminal = makeTerminal()
        terminal.feed(text: "one\r\n\r\ntwo\r\n")
        #expect(text(terminal, 0, 0, 2, 3) == "one\n\ntwo")
    }

    @Test("several consecutive blank lines are preserved")
    func multipleBlankLines() {
        let terminal = makeTerminal()
        terminal.feed(text: "top\r\n\r\n\r\nbottom\r\n")
        #expect(text(terminal, 0, 0, 3, 6) == "top\n\n\nbottom")
    }

    @Test("a selection ending on a blank row keeps the break that precedes it")
    func trailingBlankLine() {
        let terminal = makeTerminal()
        terminal.feed(text: "xyz\r\n\r\n\r\n")
        #expect(text(terminal, 0, 0, 1, 0) == "xyz\n")
    }

    @Test("a single line is copied without an added break")
    func singleLine() {
        let terminal = makeTerminal()
        terminal.feed(text: "single\r\nnext\r\n")
        #expect(text(terminal, 0, 0, 0, 5) == "single")
    }

    @Test("a soft-wrapped row joins without a break, hard rows still break")
    func softWrappedRow() {
        let terminal = makeTerminal(cols: 10)
        terminal.feed(text: "0123456789ABCDEF\r\nsecond\r\n")
        #expect(text(terminal, 0, 0, 2, 5) == "0123456789ABCDEF\nsecond")
    }

    @Test("rows survive being scrolled into the scrollback")
    func scrollbackRows() {
        let terminal = makeTerminal(cols: 20, rows: 5)
        terminal.feed(text: "A\r\nB\r\nC\r\nD\r\nE\r\nF\r\nG\r\n")
        #expect(text(terminal, 0, 0, 6, 1) == "A\nB\nC\nD\nE\nF\nG")
    }

    @Test("the selection is read in either drag direction")
    func selectionDirection() {
        let terminal = makeTerminal()
        terminal.feed(text: "alpha\r\nbravo\r\ncharlie\r\n")
        #expect(text(terminal, 0, 0, 2, 7) == text(terminal, 2, 7, 0, 0))
    }

    @Test("an out-of-buffer row copies nothing")
    func emptySelection() {
        let terminal = makeTerminal()
        terminal.feed(text: "alpha\r\n")
        #expect(text(terminal, 9, 0, 9, 0).isEmpty)
    }

    @Test("the fix keeps the final character that the upstream path truncates")
    func improvesOnUpstreamCopy() {
        let terminal = makeTerminal()
        terminal.feed(text: "single\r\nnext\r\n")

        let upstream = terminal.getText(
            start: Position(col: 0, row: 0),
            end: Position(col: 5, row: 0)
        )
        #expect(upstream == "singl")
        #expect(text(terminal, 0, 0, 0, 5) == "single")
    }
}