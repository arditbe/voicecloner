import Darwin
import Foundation

/// Raw-mode terminal: alternate screen, hidden cursor, no line wrap, bracketed paste.
final class Terminal: @unchecked Sendable {
    static let shared = Terminal()
    private var original = termios()
    private(set) var active = false

    func size() -> (w: Int, h: Int) {
        var ws = winsize()
        if ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 {
            return (Int(ws.ws_col), Int(ws.ws_row))
        }
        return (100, 32)
    }

    func enter() {
        guard !active else { return }
        tcgetattr(STDIN_FILENO, &original)
        var raw = original
        raw.c_iflag &= ~tcflag_t(BRKINT | ICRNL | INPCK | ISTRIP | IXON)
        raw.c_oflag &= ~tcflag_t(OPOST)
        raw.c_cflag |= tcflag_t(CS8)
        raw.c_lflag &= ~tcflag_t(ECHO | ICANON | IEXTEN | ISIG)
        withUnsafeMutableBytes(of: &raw.c_cc) { cc in
            cc[Int(VMIN)] = 1
            cc[Int(VTIME)] = 0
        }
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        active = true
        write("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?2004h\u{1B}[?7l\u{1B}[2J")
    }

    func restore() {
        guard active else { return }
        active = false
        write("\u{1B}[0m\u{1B}[?2004l\u{1B}[?7h\u{1B}[?25h\u{1B}[?1049l")
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &original)
    }

    func write(_ s: String) { write(Array(s.utf8)) }

    func write(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        bytes.withUnsafeBufferPointer { buf in
            var offset = 0
            while offset < buf.count {
                let n = Darwin.write(STDOUT_FILENO, buf.baseAddress! + offset, buf.count - offset)
                if n < 0 {
                    if errno == EINTR || errno == EAGAIN { continue }
                    return
                }
                offset += n
            }
        }
    }
}

// MARK: - Keys

enum Key: Equatable {
    case char(Character)
    case enter, newline, backspace, delete, tab, backtab, esc
    case up, down, left, right
    case shiftLeft, shiftRight
    case home, end, pageUp, pageDown
    case ctrl(Character)
    case paste(String)

    /// Letters compared case-insensitively ("R" works like "r").
    var lowered: Key {
        if case .char(let c) = self, let l = c.lowercased().first { return .char(l) }
        return self
    }
}

/// Turns raw stdin bytes into keys: UTF-8 text, arrows, control keys and bracketed paste.
struct KeyParser {
    private var pasting = false
    private var pasteBuffer: [UInt8] = []
    private var pending: [UInt8] = []
    private static let pasteEnd: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]   // ESC [ 2 0 1 ~

    mutating func feed(_ input: [UInt8]) -> [Key] {
        var keys: [Key] = []
        let b = pending + input
        pending = []
        var i = 0
        while i < b.count {
            if pasting {
                pasteBuffer.append(b[i])
                i += 1
                if pasteBuffer.count >= 6, Array(pasteBuffer.suffix(6)) == Self.pasteEnd {
                    pasteBuffer.removeLast(6)
                    keys.append(.paste(String(decoding: pasteBuffer, as: UTF8.self)))
                    pasteBuffer = []
                    pasting = false
                }
                continue
            }
            let c = b[i]
            switch c {
            case 0x1B:
                guard i + 1 < b.count else { keys.append(.esc); i += 1; continue }
                let next = b[i + 1]
                if next == 0x5B {                              // CSI
                    var j = i + 2
                    var params: [UInt8] = []
                    while j < b.count, !(0x40...0x7E).contains(b[j]) { params.append(b[j]); j += 1 }
                    guard j < b.count else { i = b.count; continue }
                    let p = String(decoding: params, as: UTF8.self)
                    switch b[j] {
                    case 0x41: keys.append(.up)
                    case 0x42: keys.append(.down)
                    case 0x43: keys.append(p == "1;2" ? .shiftRight : .right)
                    case 0x44: keys.append(p == "1;2" ? .shiftLeft : .left)
                    case 0x5A: keys.append(.backtab)
                    case 0x48: keys.append(.home)
                    case 0x46: keys.append(.end)
                    case 0x7E:
                        switch p {
                        case "200": pasting = true
                        case "3": keys.append(.delete)
                        case "1", "7": keys.append(.home)
                        case "4", "8": keys.append(.end)
                        case "5": keys.append(.pageUp)
                        case "6": keys.append(.pageDown)
                        default: break
                        }
                    default: break
                    }
                    i = j + 1
                } else if next == 0x4F, i + 2 < b.count {      // SS3 arrows
                    switch b[i + 2] {
                    case 0x41: keys.append(.up)
                    case 0x42: keys.append(.down)
                    case 0x43: keys.append(.right)
                    case 0x44: keys.append(.left)
                    case 0x48: keys.append(.home)
                    case 0x46: keys.append(.end)
                    default: break
                    }
                    i += 3
                } else if next == 0x0D || next == 0x0A {       // Alt+Enter
                    keys.append(.newline)
                    i += 2
                } else {
                    keys.append(.esc)
                    i += 1
                }
            case 0x0D: keys.append(.enter); i += 1
            case 0x0A: keys.append(.newline); i += 1
            case 0x09: keys.append(.tab); i += 1
            case 0x7F, 0x08: keys.append(.backspace); i += 1
            case 0x01...0x1A: keys.append(.ctrl(Character(UnicodeScalar(c + 0x60)))); i += 1
            case 0x00..<0x20: i += 1
            default:
                let length = c < 0x80 ? 1 : c < 0xE0 ? 2 : c < 0xF0 ? 3 : 4
                if i + length > b.count { pending = Array(b[i...]); i = b.count; continue }
                for ch in String(decoding: b[i..<(i + length)], as: UTF8.self) { keys.append(.char(ch)) }
                i += length
            }
        }
        return keys
    }
}
