import AppKit

/// The control bytes macOS line-editing chords should send to the program
/// running inside the terminal.
///
/// A terminal does not own the text the user types — the CLI in the PTY draws
/// and edits it — so "delete to line start" can only be implemented by sending
/// the sequence that the program's line editor already understands. Terminal
/// emulators do the same thing for ⌘⌫: Ghostty's macOS default is
/// `super+backspace=text:\x15`, and the common iTerm2 setup maps ⌘⌫ to hex
/// `0x15`. That byte is `Ctrl+U`, readline's `unix-line-discard`.
///
/// Agent CLIs build on the same editing model. Claude Code treats `Ctrl+U` as
/// clearing the prompt (recent versions clear the whole multi-line buffer, older
/// ones delete from the cursor to the line start), so matching the terminal
/// convention also gives ⌘⌫ the "clear everything" behaviour users expect from
/// a chat-like input box.
///
/// SwiftTerm forwards ⌘-chords to AppKit's text system, which resolves ⌘⌫ to
/// `deleteToBeginningOfLine:`; SwiftTerm has no handler for that selector, so
/// the chord used to be dropped. The terminal view intercepts the key event
/// first and hands the byte to the PTY instead.
enum TandockTerminalLineEditing {
    /// `Ctrl+U`: delete from the cursor to the start of the line.
    static let deleteToLineStart: [UInt8] = [0x15]

    /// `Ctrl+K`: delete from the cursor to the end of the line.
    static let deleteToLineEnd: [UInt8] = [0x0b]

    /// The bytes for a line-editing chord, or `nil` for every other key.
    ///
    /// The chord is Command plus a bare Delete key, matching the terminal
    /// convention. Shift, Option, and Control are left alone: they belong to
    /// the editing model inside the PTY (`⇧⌘⌫`, for example, is not a terminal
    /// shortcut anywhere).
    static func bytes(for event: NSEvent) -> [UInt8]? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command),
              !flags.contains(.control),
              !flags.contains(.option),
              !flags.contains(.shift) else { return nil }

        // AppKit reports Backspace as DEL and Fn+Delete as NSDeleteFunctionKey.
        // Some PC-style keyboards report backspace as BS; both mean the same key.
        switch event.charactersIgnoringModifiers {
        case "\u{7f}", "\u{8}":
            return deleteToLineStart
        case "\u{f728}":
            return deleteToLineEnd
        default:
            return nil
        }
    }
}
