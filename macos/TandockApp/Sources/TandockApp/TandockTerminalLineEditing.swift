import AppKit

enum TandockTerminalLineEditing {
    static let deleteToLineStart: [UInt8] = [0x15]

    static let deleteToLineEnd: [UInt8] = [0x0b]

    static func bytes(for event: NSEvent) -> [UInt8]? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard flags.contains(.command),
              !flags.contains(.control),
              !flags.contains(.option),
              !flags.contains(.shift) else { return nil }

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
