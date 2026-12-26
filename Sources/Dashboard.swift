// Draws the dashboard. `render` is a pure function of the state, so Tests/ can check it at any size.

import Foundation

enum Tab: Int, CaseIterable { case overview, channels, log
    var title: String { ["Overview", "Channels", "Log"][rawValue] }
}

struct ViewState {
    var tab = Tab.overview
    var scroll = [Int](repeating: 0, count: Tab.allCases.count)
}

private let green: UInt8 = 32, yellow: UInt8 = 33, red: UInt8 = 31, cyan: UInt8 = 36, magenta: UInt8 = 35

private func tint(_ l: Level) -> UInt8 { switch l { case .ok: return green; case .info: return cyan; case .warn: return yellow; case .bad: return red } }
private func mark(_ l: Level) -> String { switch l { case .ok: return "✓"; case .info: return "·"; case .warn: return "!"; case .bad: return "✗" } }

private struct Rect { let x, y, w, h: Int
    var inner: Rect { Rect(x: x + 2, y: y + 1, w: w - 4, h: h - 2) }
}

func wrap(_ text: String, _ width: Int) -> [String] {
    guard width > 0 else { return [] }
    var lines: [String] = [], line = ""
    for word in text.split(separator: " ") {
        var word = String(word)
        if !line.isEmpty && line.count + 1 + word.count > width { lines.append(line); line = "" }
        while word.count > width { lines.append(String(word.prefix(width))); word = String(word.dropFirst(width)) }
        line += line.isEmpty ? word : " " + word
    }
    if !line.isEmpty { lines.append(line) }
    return lines
}

private func panel(_ c: inout Canvas, _ r: Rect, _ title: String, note: String = "") {
    guard r.w >= 4, r.h >= 2 else { return }
    let bar = String(repeating: "─", count: r.w - 2)
    c.put(r.x, r.y, "╭" + bar + "╮", .faint)
    for y in (r.y + 1)..<(r.y + r.h - 1) { c.put(r.x, y, "│", .faint); c.put(r.x + r.w - 1, y, "│", .faint) }
    c.put(r.x, r.y + r.h - 1, "╰" + bar + "╯", .faint)
    let end = c.put(r.x + 2, r.y, " \(title) ", .strong, width: r.w - 4)
    let room = r.x + r.w - 2 - end
    if !note.isEmpty && note.count + 2 <= room { c.put(r.x + r.w - 2 - note.count - 2, r.y, " \(note) ", .faint) }
}

// MARK: - Charts

private struct Point { let age: Int; let value: Double? }   // age in whole seconds; nil = lost

private struct Series {
    let points: [Point]
    let lost: (top: Bool, color: UInt8)      // where × marks go, so two series stay apart
    let color: (Double) -> UInt8
}

/// Braille line chart, one dot column per second, newest on the right.
private func chart(_ c: inout Canvas, _ r: Rect, lo: Double, hi: Double, unit: String, _ series: [Series]) {
    let axis = 5, cols = r.w - axis, rows = r.h
    guard cols > 4, rows > 0, hi > lo else { return }
    c.put(r.x, r.y, String(format: "%4.0f", hi), .faint)
    if rows > 1 { c.put(r.x, r.y + rows - 1, String(format: "%4.0f", lo), .faint) }
    if rows > 2 { c.put(r.x, r.y + rows / 2, unit.count >= 4 ? unit : String(repeating: " ", count: 4 - unit.count) + unit, .faint) }
    let dotsW = cols * 2, dotsH = rows * 4
    let bits: [[UInt32]] = [[0x01, 0x02, 0x04, 0x40], [0x08, 0x10, 0x20, 0x80]]
    var masks = [UInt32](repeating: 0, count: cols * rows), colors = [UInt8](repeating: 0, count: cols * rows)
    var lost: [(x: Int, y: Int, color: UInt8)] = []
    func row(_ v: Double) -> Int { Swift.max(0, Swift.min(dotsH - 1, Int(((hi - v) / (hi - lo) * Double(dotsH - 1)).rounded()))) }

    for s in series {
        var previous: (x: Int, v: Double)?
        for p in s.points {
            let x = dotsW - 1 - p.age
            guard let v = p.value else {
                if (0..<dotsW).contains(x) { lost.append((x / 2, s.lost.top ? 0 : rows - 1, s.lost.color)) }
                previous = nil
                continue
            }
            // Join up with the previous sample unless there is a real gap between them.
            let from: (x: Int, v: Double) = previous.flatMap { x - $0.x <= 4 && x > $0.x ? $0 : nil } ?? (x: x, v: v)
            var y0 = row(from.v)
            for px in Swift.min(from.x + 1, x)...x {
                let t = x == from.x ? 1 : Double(px - from.x) / Double(x - from.x)
                let value = from.v + (v - from.v) * t, y1 = row(value)
                if (0..<dotsW).contains(px) {
                    for y in Swift.min(y0, y1)...Swift.max(y0, y1) {
                        let cell = (y / 4) * cols + px / 2
                        masks[cell] |= bits[px % 2][y % 4]
                        colors[cell] = s.color(value)
                    }
                }
                y0 = y1
            }
            previous = (x, v)
        }
    }
    for y in 0..<rows {
        for x in 0..<cols where masks[y * cols + x] != 0 {
            c.put(r.x + axis + x, r.y + y, String(UnicodeScalar(0x2800 + masks[y * cols + x])!), .color(colors[y * cols + x]))
        }
    }
    for l in lost { c.put(r.x + axis + l.x, r.y + l.y, "×", .color(l.color, bold: true)) }
}

private func second(_ d: Date) -> Int { Int(d.timeIntervalSinceReferenceDate.rounded(.down)) }

private func niceCeiling(_ v: Double) -> Double {
    for step in [10.0, 20, 50, 100, 200, 500, 1000] where v <= step { return step }
    return (v / 1000).rounded(.up) * 1000
}

// MARK: - Panels

private func field(_ c: inout Canvas, _ r: Rect, _ line: Int, _ label: String, _ value: String, _ level: Level? = nil) {
    guard line < r.h else { return }
    c.put(r.x, r.y + line, label, .faint)
    if let l = level { c.put(r.x + 10, r.y + line, mark(l), .color(tint(l), bold: true)) }
    c.put(r.x + 12, r.y + line, value, .plain, width: r.w - 12)
}

private func linkPanel(_ c: inout Canvas, _ r: Rect, _ s: LiveState) {
    panel(&c, r, "Wi-Fi link", note: s.snapshot.link?.interface ?? "")
    let i = r.inner
    guard let state = s.snapshot.link else { c.put(i.x, i.y, "Reading…", .faint); return }
    guard let l = state.info else {
        let text: String
        switch state { case .off: text = "Wi-Fi is off"; case .disconnected: text = "Not connected"; default: text = "No Wi-Fi interface" }
        c.put(i.x, i.y, "✗ " + text, .color(red, bold: true), width: i.w)
        return
    }
    let signal = rssiLevel(l.rssi)
    field(&c, i, 0, "Signal", "\(l.rssi) dBm \(signal.word)", signal.level)
    let barW = i.w - 12, filled = Swift.max(0, Swift.min(barW, Int((Double(l.rssi + 90) / 50 * Double(barW)).rounded())))
    c.put(i.x + 12, i.y + 1, String(repeating: "━", count: filled), .color(tint(signal.level), bold: true))
    c.put(i.x + 12 + filled, i.y + 1, String(repeating: "─", count: Swift.max(0, barW - filled)), .faint)
    field(&c, i, 2, "SNR", l.snr.map { "\($0) dB (noise \(l.noise))" } ?? "not reported", l.snr.map(snrLevel) ?? .info)
    field(&c, i, 3, "Channel", l.channelText, l.band == .ghz2 ? .warn : .ok)
    field(&c, i, 4, "Rate", l.txRate <= 0 ? "not reported" : "\(Int(l.txRate)) Mbps", rateLevel(l.txRate))
    field(&c, i, 5, "Mode", phyName(l.phy), .info)
    field(&c, i, 6, "Security", securityName(l.security), securityLevel(l.security))
    field(&c, i, 7, "Network", l.ssid ?? "name hidden by macOS", .info)
}

private func connectionPanel(_ c: inout Canvas, _ r: Rect, _ s: LiveState) {
    panel(&c, r, "Connection", note: s.checking ? "checking…" : "")
    let i = r.inner, snap = s.snapshot
    guard let ip = snap.ip else {
        c.put(i.x, i.y, snap.link == .noInterface ? "No Wi-Fi interface" : (snap.awaitingAddress ? "Waiting for an address…" : "Checking…"), .faint, width: i.w)
        return
    }
    let wifi = snap.link?.interface
    field(&c, i, 0, "Address", ip.ipv4.isEmpty ? "none" : ip.ipv4 + (ip.selfAssigned ? " self-assigned" : ""), ip.ipv4.isEmpty || ip.selfAssigned ? .bad : .ok)
    field(&c, i, 1, "Router", ip.router ?? "none", ip.router == nil ? .bad : .ok)
    field(&c, i, 2, "Route", ip.defaultInterface.map { $0 == wifi ? "\($0) (Wi-Fi)" : "\($0), not Wi-Fi" } ?? "none", ip.defaultInterface == nil ? .bad : (ip.defaultInterface == wifi ? .ok : .warn))
    if let h = snap.http {
        field(&c, i, 3, "Web", h.success ? String(format: "OK, %.0f ms", h.ms) : (h.captive ? "login page (HTTP \(h.status ?? 0))" : "no response"), h.success ? .ok : .bad)
    } else { field(&c, i, 3, "Web", "checking…") }
    if let d = snap.dns {
        field(&c, i, 4, "DNS", d.resolves ? String(format: "OK, %.0f ms uncached", d.uncachedMs) : "not resolving", d.resolves ? (d.uncachedMs > slowDNS ? .warn : .ok) : .bad)
        for (n, server) in d.servers.enumerated() {
            field(&c, i, 5 + n, "", (server.ok ? String(format: "%.0f ms  ", server.ms) : "no answer  ") + clean(server.server), server.ok ? .ok : .warn)
        }
    } else { field(&c, i, 4, "DNS", "checking…") }
}

private func signalPanel(_ c: inout Canvas, _ r: Rect, _ s: LiveState, _ now: Date) {
    let i = r.inner
    panel(&c, r, "Signal", note: "last \(Swift.max(0, i.w - 5) * 2) s")
    let points = s.linkHistory.map { Point(age: second(now) - second($0.date), value: $0.link.map { Double($0.rssi) }) }
    chart(&c, i, lo: -90, hi: -30, unit: "dBm", [Series(points: points, lost: (false, red)) { tint(rssiLevel(Int($0.rounded())).level) }])
}

private func latencyPanel(_ c: inout Canvas, _ r: Rect, _ s: LiveState, _ now: Date) {
    let i = r.inner, seconds = Swift.max(0, i.w - 5) * 2
    panel(&c, r, "Latency", note: "× lost, last \(seconds) s")
    guard i.h > 2 else { return }
    func points(_ h: [PingSample]) -> [Point] {
        h.filter { !($0.duringScan && $0.rtts.isEmpty) }.map { Point(age: second(now) - second($0.start), value: $0.average) }
    }
    let gw = points(s.gatewayHistory), net = points(s.internetHistory)
    let top = niceCeiling((gw + net).filter { $0.age < seconds }.compactMap(\.value).max() ?? 0)
    let plot = Rect(x: i.x, y: i.y, w: i.w, h: i.h - 2)
    chart(&c, plot, lo: 0, hi: top, unit: "ms", [Series(points: net, lost: (true, magenta)) { _ in magenta }, Series(points: gw, lost: (false, cyan)) { _ in cyan }])

    func legend(_ y: Int, _ color: UInt8, _ name: String, _ p: PingStats?, _ health: PingHealth, _ level: Level) {
        c.put(i.x, y, "━ ", .color(color, bold: true))
        c.put(i.x + 2, y, name, .plain)
        c.put(i.x + 11, y, mark(level), .color(tint(level), bold: true))
        let text: String
        switch health {
        case .unknown:
            if s.snapshot.link != nil && s.snapshot.link?.info == nil { text = "no connection" }
            else if let ip = s.snapshot.ip, ip.router == nil { text = "no IPv4 router" }
            else { text = "measuring…" }
        case .filtered: text = "ignores ping"
        case .down: text = "no answer"
        default: text = p.map { String(format: "%.1f%% loss  %.0f ms ±%.0f", $0.loss, $0.median, $0.jitter) } ?? ""
        }
        c.put(i.x + 13, y, text, .plain, width: i.w - 13)
    }
    let g = gatewayHealth(s.snapshot), n = internetHealth(s.snapshot)
    legend(i.y + i.h - 2, cyan, "Router", s.snapshot.gateway, g, g.level(poor: .bad))
    legend(i.y + i.h - 1, magenta, "Internet", s.snapshot.internet, n, n.level(poor: .warn))
}

private typealias Line = [(text: String, style: Style)]

/// Shows `lines` from the scroll position, which is clamped so it can't run past the end.
private func scrolling(_ c: inout Canvas, _ i: Rect, _ lines: [Line], _ scroll: inout Int) {
    scroll = Swift.max(0, Swift.min(scroll, lines.count - i.h))
    for (n, line) in lines.dropFirst(scroll).prefix(Swift.max(0, i.h)).enumerated() {
        var x = i.x
        for part in line { x = c.put(x, i.y + n, part.text, part.style, width: i.x + i.w - x) }
    }
    if scroll > 0 { c.put(i.x + i.w + 1, i.y, "▲", .strong) }
    if scroll + i.h < lines.count { c.put(i.x + i.w + 1, i.y + i.h - 1, "▼", .strong) }
}

private func diagnosisLines(_ s: LiveState, _ findings: [Finding], _ width: Int) -> [Line] {
    var lines: [Line] = []
    if !findings.contains(where: { $0.level == .warn || $0.level == .bad }) {
        if fullyMeasured(s.snapshot) {
            lines += wrap("No problems found. If it still feels slow, walk around and watch the signal, or press s to look for crowded channels.", width - 2).enumerated().map {
                [($0.offset == 0 ? "✓ " : "  ", .color(green, bold: true)), ($0.element, .plain)]
            }
        } else { lines.append([("  Measuring…", .faint)]) }
    }
    for f in findings {
        for (n, text) in wrap(f.text, width - 2).enumerated() {
            lines.append([(n == 0 ? mark(f.level) + " " : "  ", .color(tint(f.level), bold: true)), (text, .plain)])
        }
    }
    return lines
}

// MARK: - Screen

let minWidth = 72, minHeight = 24

func render(_ s: LiveState, _ view: inout ViewState, _ w: Int, _ h: Int, _ now: Date) -> Canvas {
    var c = Canvas(w, h)
    guard w >= minWidth, h >= minHeight else {
        c.put(0, 0, "wifi-doctor needs \(minWidth)×\(minHeight), this is \(w)×\(h).")
        c.put(0, 1, "Enlarge the window, or q to quit.")
        return c
    }
    let findings = diagnose(s.snapshot)

    // Title bar
    var x = c.put(1, 0, "wifi-doctor", .strong) + 2
    for t in Tab.allCases {
        x = c.put(x, 0, " \(t.rawValue + 1) \(t.title) ", Style(bold: t == view.tab, dim: t != view.tab, reverse: t == view.tab)) + 1
    }
    let problems = findings.filter { $0.level == .bad }.count, warnings = findings.filter { $0.level == .warn }.count
    let status: (String, Level)
    if problems > 0 { status = ("✗ \(problems) problem\(problems == 1 ? "" : "s")", .bad) }
    else if warnings > 0 { status = ("! \(warnings) warning\(warnings == 1 ? "" : "s")", .warn) }
    else if fullyMeasured(s.snapshot) { status = ("✓ healthy", .ok) }
    else { status = ("measuring…", .info) }
    let f = DateFormatter()
    f.locale = Locale(identifier: "en_US_POSIX")
    f.dateFormat = "HH:mm:ss"
    let clock = f.string(from: now)
    c.put(w - 1 - clock.count, 0, clock, .faint)
    c.put(w - 3 - clock.count - status.0.count, 0, status.0, .color(tint(status.1), bold: true))

    // Body
    let body = Rect(x: 0, y: 1, w: w, h: h - 2)
    switch view.tab {
    case .overview:
        let left = Swift.max(38, Swift.min(46, w / 2)), right = w - left
        let lines = diagnosisLines(s, findings, w - 4)
        // Rows go to the diagnosis first (up to a third of the screen), the charts share the rest.
        let spare = body.h - 17
        // and never so many that the five fixed connection rows get cut off.
        let diagH = Swift.max(5, Swift.min(lines.count + 2, Swift.max(5, body.h / 3), body.h - 16))
        let extra = Swift.max(0, spare - diagH)
        let h1 = 9 + (extra + 1) / 2, h2 = body.h - h1 - diagH
        linkPanel(&c, Rect(x: 0, y: 1, w: left, h: h1), s)
        signalPanel(&c, Rect(x: left, y: 1, w: right, h: h1), s, now)
        connectionPanel(&c, Rect(x: 0, y: 1 + h1, w: left, h: h2), s)
        latencyPanel(&c, Rect(x: left, y: 1 + h1, w: right, h: h2), s, now)
        let d = Rect(x: 0, y: 1 + h1 + h2, w: w, h: diagH)
        panel(&c, d, "Diagnosis")
        scrolling(&c, d.inner, lines, &view.scroll[0])

    case .channels:
        let scan = s.snapshot.scan
        panel(&c, body, "Nearby networks per channel", note: s.scanning ? "scanning…" : (scan.map { "scanned " + f.string(from: $0.date) } ?? ""))
        var lines: [Line] = []
        if let e = scan?.error { lines.append([("Scan failed: \(e)", .color(red))]) }
        else if let scan = scan, !scan.channels.isEmpty {
            let mine = s.snapshot.link?.info
            lines.append([("Band      Ch   Best      Strong  All", .faint)])
            for ch in scan.channels {
                let isMine = mine.map { $0.band == ch.band && $0.channel == ch.channel } ?? false
                func pad(_ t: String, _ n: Int) -> String { t.padding(toLength: n, withPad: " ", startingAt: 0) }
                let bar = Swift.min(ch.rssis.count, 24)
                lines.append([
                    (pad(ch.band.name, 9) + String(format: "%3d   ", ch.channel), isMine ? .strong : .plain),
                    (pad("\(ch.best) dBm", 10) + pad("\(ch.strong)", 8) + pad("\(ch.rssis.count)", 5), isMine ? .strong : .plain),
                    (String(repeating: "■", count: Swift.min(ch.strong, bar)), .color(cyan)),
                    (String(repeating: "■", count: bar - Swift.min(ch.strong, bar)), .faint),
                    (isMine ? "  ← you" : "", .color(magenta, bold: true)),
                ])
            }
            lines.append([("", .plain)])
            lines += wrap("Strong means above -70 dBm. One access point often counts several times, once for each network name it broadcasts; those don't compete with each other. Strong networks from other access points on your channel do.", w - 4).map { [($0, .faint)] }
        } else if scan != nil { lines.append([("No networks found.", .faint)]) }
        else { lines.append([(s.scanning ? "Scanning, this takes a few seconds…" : "Press s to scan.", .faint)]) }
        scrolling(&c, body.inner, lines, &view.scroll[1])

    case .log:
        panel(&c, body, "Log", note: "newest first")
        let lines: [Line] = s.events.reversed().map { [(f.string(from: $0.date) + "  ", .faint), (mark($0.level) + " ", .color(tint($0.level), bold: true)), ($0.text, .plain)] }
        scrolling(&c, body.inner, lines.isEmpty ? [[("Nothing yet.", .faint)]] : lines, &view.scroll[2])
    }

    // Footer
    x = 1
    for (key, label) in [("q", "quit"), ("tab", "switch view"), ("r", "recheck"), ("s", "scan channels"), ("↑↓", "scroll")] {
        x = c.put(x, h - 1, key, .strong)
        x = c.put(x + 1, h - 1, label, .faint) + 3
    }
    return c
}

// MARK: - Main loop

func runDashboard(color: Bool) -> Never {
    let monitor = Monitor()
    var view = ViewState(), buffer: [UInt8] = [], shown: [String] = [], size = (w: 0, h: 0), drawn = (version: -1, second: 0), logged = 0
    var dirty = true
    Terminal.installSignalHandlers()
    Terminal.enter()
    monitor.start()

    func select(_ t: Tab) {
        view.tab = t
        if t == .channels && monitor.state.0.snapshot.scan == nil { monitor.scan() }
    }
    func step(_ by: Int) { let n = Tab.allCases.count; select(Tab(rawValue: (view.tab.rawValue + by + n) % n)!) }
    func resume() { shown = []; dirty = true }

    while true {
        autoreleasepool {
            for input in Terminal.wait(milliseconds: 200) {
                switch input {
                case .timeout: buffer = []     // a lone Esc key or an unfinished sequence
                case .closed: exit(0)
                case .signals(let list):
                    for sig in list {
                        switch sig {
                        case SIGWINCH: resume()
                        case SIGTSTP: Terminal.suspend(); resume()
                        case SIGCONT: Terminal.enter(); resume()
                        default: exit(128 + sig)
                        }
                    }
                case .keys(let bytes):
                    buffer += bytes
                    dirty = true
                    for key in parseKeys(&buffer) {
                        switch key {
                        case .char("q"), .interrupt: exit(0)
                        case .suspend: Terminal.suspend(); resume()
                        case .char("1"): select(.overview)
                        case .char("2"): select(.channels)
                        case .char("3"): select(.log)
                        case .tab, .right: step(1)
                        case .backTab, .left: step(-1)
                        case .char("r"): monitor.refresh()
                        case .char("s"): monitor.scan()
                        case .up, .char("k"): view.scroll[view.tab.rawValue] -= 1
                        case .down, .char("j"): view.scroll[view.tab.rawValue] += 1
                        case .pageUp: view.scroll[view.tab.rawValue] -= 10
                        case .pageDown: view.scroll[view.tab.rawValue] += 10
                        default: break
                        }
                    }
                }
            }

            let now = Date(), (state, version) = monitor.state
            guard dirty || version != drawn.version || second(now) != drawn.second else { return }
            dirty = false
            drawn = (version, second(now))
            // Keep the log still while someone is reading further down.
            if view.scroll[Tab.log.rawValue] > 0 { view.scroll[Tab.log.rawValue] += state.logged - logged }
            logged = state.logged
            let current = Terminal.size()
            if current != size { size = current; shown = [] }
            let canvas = render(state, &view, size.w, size.h, now)
            var out = "\u{1B}[?2026h"                                // draw the frame in one go where supported
            if shown.isEmpty { out += "\u{1B}[2J"; shown = Array(repeating: "", count: size.h) }
            for y in 0..<size.h {
                let line = canvas.ansi(y, color: color)
                if line != shown[y] { out += "\u{1B}[\(y + 1);1H" + line; shown[y] = line }
            }
            Terminal.output(Array((out + "\u{1B}[?2026l").utf8))
        }
    }
}
