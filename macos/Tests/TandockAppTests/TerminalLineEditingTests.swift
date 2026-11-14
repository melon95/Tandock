import AppKit
import SwiftTerm
import Testing
@testable import TandockApp

/// Pins the chord-to-byte translation for terminal line editing.
///
/// A terminal cannot delete text itself — the CLI in the PTY owns it — so ⌘⌫
/// must forward the editor's own "delete to line start" command. Ghostty's
/// macOS default (`super+backspace=text:\x15`) and the common iTerm2 setup both
/// send `Ctrl+U`, which is what this helper encodes.
@Suite("Terminal line editing")
@MainActor
struct TerminalLineEditingTests {
    private func event(_ characters: String, flags: NSEvent.ModifierFlags) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: flags,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: 51
        )!
    }

    @Test("⌘⌫ sends a bare Ctrl+U, matching Ghostty")
    func commandDeleteIsControlU() {
        let key = event("\u{7f}", flags: [.command])
        #expect(TandockTerminalLineEditing.bytes(for: key) == [0x15])
        #expect(TandockTerminalLineEditing.deleteToLineStart == [0x15])
    }

    @Test("⌘⌦ sends Ctrl+K")
    func commandForwardDeleteIsControlK() {
        let key = event("\u{f728}", flags: [.command])
        #expect(TandockTerminalLineEditing.bytes(for: key) == [0x0b])
    }

    @Test("other delete chords stay with SwiftTerm")
    func otherKeysPassThrough() {
        #expect(TandockTerminalLineEditing.bytes(for: event("\u{7f}", flags: [])) == nil)
        #expect(TandockTerminalLineEditing.bytes(for: event("\u{7f}", flags: [.command, .shift])) == nil)
        #expect(TandockTerminalLineEditing.bytes(for: event("\u{7f}", flags: [.command, .option])) == nil)
        #expect(TandockTerminalLineEditing.bytes(for: event("\u{7f}", flags: [.command, .control])) == nil)
        #expect(TandockTerminalLineEditing.bytes(for: event("a", flags: [.command])) == nil)
    }

    @Test("a PC-style backspace byte still counts as ⌘⌫")
    func backspaceByteVariant() {
        #expect(TandockTerminalLineEditing.bytes(for: event("\u{8}", flags: [.command])) == [0x15])
    }

    @Test("the terminal view forwards ⌘⌫ to the PTY")
    func viewForwardsCommandDelete() {
        let view = TandockHostedTerminalView(
            frame: CGRect(x: 0, y: 0, width: 640, height: 400),
            font: .monospacedSystemFont(ofSize: 12, weight: .regular),
            options: TerminalOptions(cols: 80, rows: 24, scrollback: 1_000)
        )
        let delegate = RecordingTerminalViewDelegate()
        view.terminalDelegate = delegate
        // Go through SwiftTerm's real entry point so the test also covers the
        // ⌘-chord branch that hands the event to `interpretKeyEvents`.
        view.keyDown(with: event("\u{7f}", flags: [.command]))
        #expect(delegate.sent == [0x15])
    }
}

/// Records what the view would write to the PTY.
private final class RecordingTerminalViewDelegate: TerminalViewDelegate {
    var sent: [UInt8] = []

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func send(source: TerminalView, data: ArraySlice<UInt8>) { sent.append(contentsOf: data) }
    func scrolled(source: TerminalView, position: Double) {}
    func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    func bell(source: TerminalView) {}
    func clipboardCopy(source: TerminalView, content: Data) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
}

