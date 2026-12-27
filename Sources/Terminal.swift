// Minimal terminal layer: a cell canvas, raw mode with guaranteed restore, and key parsing.

import Foundation

// MARK: - Canvas

struct Style: Equatable {
    var fg: UInt8 = 0            // SGR foreground code, 0 = terminal default
    var bold = false, dim = false, reverse = false
    static let plain = Style(), strong = Style(bold: true), faint = Style(dim: true)
    static func color(_ c: UInt8, bold: Bool = false) -> Style { Style(fg: c, bold: bold) }
}

struct Canvas {
    let w: Int, h: Int
    private var cells: [(ch: Character, style: Style)]

    init(_ w: Int, _ h: Int) {
        self.w = w; self.h = h
        cells = Array(repeating: (" ", .plain), count: w * h)
    }

    /// Writes one-column-wide text, cut off at `width` (with an ellipsis) and at the canvas edge. Returns the next x.
    @discardableResult
    mutating func put(_ x: Int, _ y: Int, _ text: String, _ style: Style = .plain, width: Int = .max) -> Int {
        guard y >= 0, y < h, width > 0 else { return x }
        let limit = width == .max ? w : Swift.min(w, x + width)
        var cx = x
        var rest = Substring(text)
        while let ch = rest.popFirst() {
            if cx >= limit { return cx }
            if cx >= 0 { cells[y * w + cx] = (cx == limit - 1 && !rest.isEmpty ? "…" : ch, style) }
            cx += 1
        }
        return cx
    }

    func text(_ y: Int) -> String { String(cells[y * w ..< (y + 1) * w].map(\.ch)) }

    func ansi(_ y: Int, color: Bool) -> String {
        // Without colour the magenta (internet) line is dimmed, to tell it from the router's.
        func codes(_ s: Style) -> String {
            let faint = s.dim || !color && s.fg == 35
            return "\u{1B}[0" + (s.bold && !faint ? ";1" : "") + (faint ? ";2" : "") + (s.reverse ? ";7" : "") + (color && s.fg != 0 ? ";\(s.fg)" : "") + "m"
        }
        var out = "", current = Style.plain
        for c in cells[y * w ..< (y + 1) * w] {
            if c.style != current {
                current = c.style
                out += codes(current)
            }
            out.append(c.ch)
        }
        return current == .plain ? out : out + "\u{1B}[0m"
    }
}

// MARK: - Keys

enum Key: Equatable { case char(Character), up, down, left, right, pageUp, pageDown, tab, backTab, interrupt, suspend, enter, backspace, escape }

/// Consumes complete keys from `buffer`; an unfinished escape sequence stays there for the next read.
func parseKeys(_ buffer: inout [UInt8]) -> [Key] {
    var keys: [Key] = [], i = 0
    scan: while i < buffer.count {
        switch buffer[i] {
        case 3: keys.append(.interrupt); i += 1
        case 26: keys.append(.suspend); i += 1
        case 9: keys.append(.tab); i += 1
        case 10, 13: keys.append(.enter); i += 1
        case 8, 127: keys.append(.backspace); i += 1
        case 27:
            guard i + 1 < buffer.count else { break scan }
            guard buffer[i + 1] == UInt8(ascii: "[") || buffer[i + 1] == UInt8(ascii: "O") else { i += 1; continue }
            var end = i + 2
            while end < buffer.count, !(0x40...0x7E).contains(buffer[end]) { end += 1 }
            guard end < buffer.count else { break scan }
            switch (buffer[end], buffer[(i + 2)..<end].first) {
            case (UInt8(ascii: "A"), _): keys.append(.up)
            case (UInt8(ascii: "B"), _): keys.append(.down)
            case (UInt8(ascii: "C"), _): keys.append(.right)
            case (UInt8(ascii: "D"), _): keys.append(.left)
            case (UInt8(ascii: "Z"), _): keys.append(.backTab)
            case (UInt8(ascii: "~"), UInt8(ascii: "5")): keys.append(.pageUp)
            case (UInt8(ascii: "~"), UInt8(ascii: "6")): keys.append(.pageDown)
            default: break
            }
            i = end + 1
        case 0x20...0x7E: keys.append(.char(Character(UnicodeScalar(buffer[i])))); i += 1
        default: i += 1
        }
    }
    buffer.removeFirst(i)
    return keys
}

// MARK: - Terminal

private var savedMode = termios()
private var active = false
private var pipeRead: Int32 = -1, pipeWrite: Int32 = -1
private let enterCodes = Array("\u{1B}[?1049h\u{1B}[?25l\u{1B}[?7l\u{1B}[2J".utf8)
private let leaveCodes = Array("\u{1B}[0m\u{1B}[?7h\u{1B}[?25h\u{1B}[?1049l".utf8)

/// Only async-signal-safe calls in here: it also runs from the crash handler.
private func restoreTerminal() {
    guard active else { return }
    active = false
    _ = leaveCodes.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress, $0.count) }
    tcsetattr(STDIN_FILENO, TCSANOW, &savedMode)
}

enum Terminal {
    static func enter() {
        waitForForeground()
        if !active { tcgetattr(STDIN_FILENO, &savedMode) }
        var raw = savedMode
        cfmakeraw(&raw)
        tcsetattr(STDIN_FILENO, TCSAFLUSH, &raw)
        active = true
        output(enterCodes)
    }

    static func leave() { restoreTerminal() }

    /// Routes signals through a pipe so the main loop handles them outside signal context.
    static func installSignalHandlers() {
        var fds: [Int32] = [0, 0]
        guard pipe(&fds) == 0 else { return }
        (pipeRead, pipeWrite) = (fds[0], fds[1])
        for fd in fds { _ = fcntl(fd, F_SETFL, O_NONBLOCK); _ = fcntl(fd, F_SETFD, FD_CLOEXEC) }
        for sig in [SIGWINCH, SIGINT, SIGTERM, SIGHUP, SIGQUIT, SIGTSTP, SIGCONT] { forward(sig) }
        for sig in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] {
            signal(sig) { s in restoreTerminal(); signal(s, SIG_DFL); raise(s) }
        }
        signal(SIGPIPE, SIG_IGN)
        atexit { restoreTerminal() }
    }

    private static func forward(_ sig: Int32) {
        signal(sig) { s in
            let saved = errno
            var b = UInt8(s)
            write(pipeWrite, &b, 1)
            errno = saved
        }
    }

    private static let ending = [SIGINT, SIGTERM, SIGHUP, SIGQUIT]

    static func suspend() {
        leave()
        for sig in ending + [SIGTSTP] { signal(sig, SIG_DFL) }   // the main loop can't act on them while stopped
        kill(0, SIGTSTP)          // the whole job, so a wrapping script stops too; returns after `fg`
        waitForForeground()
        for sig in ending + [SIGTSTP] { forward(sig) }
        enter()
    }

    /// Stays stopped while another job has the terminal (`bg`, or started with `&`), but lets `kill` end us.
    private static func waitForForeground() {
        func inBackground() -> Bool { let fg = tcgetpgrp(STDIN_FILENO); return fg > 0 && fg != getpgrp() }
        guard inBackground() else { return }
        for sig in ending { signal(sig, SIG_DFL) }
        while inBackground() { kill(0, SIGTTOU); usleep(100_000) }
        for sig in ending { forward(sig) }
    }

    static func size() -> (w: Int, h: Int) {
        var ws = winsize()
        guard ioctl(STDOUT_FILENO, TIOCGWINSZ, &ws) == 0, ws.ws_col > 0, ws.ws_row > 0 else { return (80, 24) }
        return (Int(ws.ws_col), Int(ws.ws_row))
    }

    static func output(_ bytes: [UInt8]) {
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBytes { write(STDOUT_FILENO, $0.baseAddress! + sent, bytes.count - sent) }
            if n > 0 { sent += n; continue }
            if errno == EINTR { continue }
            if errno == EAGAIN { usleep(2000); continue }
            exit(1)               // the terminal is gone
        }
    }

    enum Input { case keys([UInt8]), signals([Int32]), closed, timeout }

    static func wait(milliseconds: Int32) -> [Input] {
        var fds = [pollfd(fd: STDIN_FILENO, events: Int16(POLLIN), revents: 0), pollfd(fd: pipeRead, events: Int16(POLLIN), revents: 0)]
        guard poll(&fds, 2, milliseconds) > 0 else { return [.timeout] }
        var result: [Input] = []
        var buf = [UInt8](repeating: 0, count: 256)
        if fds[1].revents != 0 {
            let n = read(pipeRead, &buf, buf.count)
            if n > 0 { result.append(.signals(buf[0..<n].map(Int32.init))) }
        }
        if fds[0].revents != 0 {
            let n = read(STDIN_FILENO, &buf, buf.count)
            if n > 0 { result.append(.keys(Array(buf[0..<n]))) }
            else if n == 0 || (errno != EINTR && errno != EAGAIN) { result.append(.closed) }
        }
        return result
    }
}
