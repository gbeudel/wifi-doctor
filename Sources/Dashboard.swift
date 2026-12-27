// Draws the dashboard. `render` is a pure function of the state, so Tests/ can check it at any size.

import Foundation

enum Tab: Int, CaseIterable { case overview, channels, log, map, walk
    var title: String { ["Overview", "Channels", "Log", "Map", "Walk"][rawValue] }
}

struct ViewState {
    var tab = Tab.overview
    var scroll = [Int](repeating: 0, count: Tab.allCases.count)
    var zoom: Bool?              // nil: zoom in when the route is short
    var following = false        // the hop list keeps up with a running trace
    var input: String?           // the host or the room being typed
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
    var join = 4                             // seconds between samples that still belong together
    let color: (Double) -> UInt8
}

/// Braille line chart, one dot column per second, newest on the right.
private func chart(_ c: inout Canvas, _ r: Rect, lo: Double, hi: Double, unit: String, _ series: [Series]) {
    let axis = 5, cols = r.w - axis, rows = r.h
    guard cols > 4, rows > 0, hi > lo else { return }
    c.put(r.x, r.y, String(format: "%4.0f", hi), .faint)
    if rows > 1 { c.put(r.x, r.y + rows - 1, String(format: "%4.0f", lo), .faint) }
    if rows > 2 { c.put(r.x, r.y + rows / 2, unit.count >= 4 ? unit : String(repeating: " ", count: 4 - unit.count) + unit, .faint) }
    var dots = Dots(cols, rows)
    var lost: [(x: Int, y: Int, color: UInt8)] = []
    func row(_ v: Double) -> Int { Swift.max(0, Swift.min(dots.height - 1, Int(((hi - v) / (hi - lo) * Double(dots.height - 1)).rounded()))) }

    for s in series {
        var previous: (x: Int, v: Double)?
        for p in s.points {
            let x = dots.width - 1 - p.age
            guard let v = p.value else {
                if (0..<dots.width).contains(x) { lost.append((x / 2, s.lost.top ? 0 : rows - 1, s.lost.color)) }
                previous = nil
                continue
            }
            // Join up with the previous sample unless there is a real gap between them.
            let from: (x: Int, v: Double) = previous.flatMap { x - $0.x <= s.join && x > $0.x ? $0 : nil } ?? (x: x, v: v)
            var y0 = row(from.v)
            for px in Swift.min(from.x + 1, x)...x {
                let t = x == from.x ? 1 : Double(px - from.x) / Double(x - from.x)
                let value = from.v + (v - from.v) * t, y1 = row(value)
                for y in Swift.min(y0, y1)...Swift.max(y0, y1) { dots.set(px, y, .color(s.color(value))) }
                y0 = y1
            }
            previous = (x, v)
        }
    }
    dots.draw(on: &c, r.x + axis, r.y)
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
    var rows: [(label: String, value: String, level: Level?)] = [
        ("SNR", l.snr.map { "\($0) dB (noise \(l.noise))" } ?? "not reported", l.snr.map(snrLevel) ?? .info),
        ("Channel", l.channelText, l.band == .ghz2 ? .warn : .ok),
        ("Rate", l.txRate <= 0 ? "not reported" : "\(Int(l.txRate)) Mbps", rateLevel(l.txRate)),
    ]
    let name = l.ssid ?? s.ownName
    if let ap = s.snapshot.ap { rows.append(("AP", ap.ipText.map { $0 + (ap.ip == s.snapshot.ip?.router ? " (router)" : "") } ?? ap.bssid, .info)) }
    if let n = name { rows.append(("Network", n, .info)) }
    rows += [("Mode", phyName(l.phy), .info), ("Security", securityName(l.security), securityLevel(l.security))]
    if name == nil { rows.append(("Network", "name hidden by macOS", .info)) }
    for (n, row) in fitting(rows, i.h - 2).enumerated() { field(&c, i, n + 2, row.label, row.value, row.level) }
}

/// With too little room, leaves out the last rows that are fine, never one with a problem.
private func fitting(_ rows: [(label: String, value: String, level: Level?)], _ room: Int) -> [(label: String, value: String, level: Level?)] {
    var rows = rows
    while rows.count > Swift.max(0, room) { rows.remove(at: rows.lastIndex { $0.level == .ok || $0.level == .info } ?? rows.count - 1) }
    return rows
}

private func connectionPanel(_ c: inout Canvas, _ r: Rect, _ s: LiveState) {
    panel(&c, r, "Connection", note: s.checking ? "checking…" : "")
    let i = r.inner, snap = s.snapshot
    guard let ip = snap.ip else {
        c.put(i.x, i.y, snap.link == .noInterface ? "No Wi-Fi interface" : (snap.awaitingAddress ? "Waiting for an address…" : "Checking…"), .faint, width: i.w)
        return
    }
    let wifi = snap.link?.interface
    var rows: [(label: String, value: String, level: Level?)] = [
        ("Address", ip.ipv4.isEmpty ? "none" : ip.ipv4 + (ip.selfAssigned ? " self-assigned" : ""), ip.ipv4.isEmpty || ip.selfAssigned ? .bad : .ok),
        ("Router", ip.router ?? "none", ip.router == nil ? .bad : .ok),
        ("Route", ip.defaultInterface.map { $0 == wifi ? "\($0) (Wi-Fi)" : "\($0), not Wi-Fi" } ?? "none", ip.defaultInterface == nil ? .bad : (ip.defaultInterface == wifi ? .ok : .warn)),
    ]
    if let h = snap.http {
        rows.append(("Web", h.success ? String(format: "OK, %.0f ms", h.ms) : (h.captive ? "login page (HTTP \(h.status ?? 0))" : "no response"), h.success ? .ok : .bad))
    } else { rows.append(("Web", "checking…", nil)) }
    if let d = snap.dns {
        rows.append(("DNS", d.resolves ? String(format: "OK, %.0f ms uncached", d.uncachedMs) : "not resolving", d.resolves ? (d.uncachedMs > slowDNS ? .warn : .ok) : .bad))
    } else { rows.append(("DNS", "checking…", nil)) }
    switch snap.ipv6 {
    case .works(let ms): rows.append(("IPv6", String(format: "works, %.0f ms", ms), .ok))
    case .broken: rows.append(("IPv6", "offered, but broken", .warn))
    case .notOffered: rows.append(("IPv6", "not offered here", .info))
    case nil: break
    }
    if let m = snap.mtu { rows.append(("MTU", m.silent ? "\(m.path), larger ones lost" : "\(m.path) bytes", m.silent ? .warn : .ok)) }
    for server in snap.dns?.servers ?? [] {
        rows.append(("", (server.ok ? String(format: "%.0f ms  ", server.ms) : "no answer  ") + clean(server.server), server.ok ? .ok : .warn))
    }
    for (n, row) in fitting(rows, i.h).enumerated() { field(&c, i, n, row.label, row.value, row.level) }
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

// MARK: - Channels

private func namesHint(_ s: LiveState) -> String? {
    if s.asking && s.names == .notAsked { return "macOS is asking in a separate window. Choose Allow to see the names." }
    switch s.names {
    case .notAsked: return "macOS hides the network names. Press p to ask for permission. It is called location permission, but your position is never read."
    case .refused: return "macOS hides the network names. Press p to open System Settings, turn on Location Services for wifi-doctor, then press s."
    case .allowed, .unavailable, nil: return nil
    }
}

// MARK: - Walk

private func walkTab(_ c: inout Canvas, _ body: Rect, _ s: LiveState, _ view: inout ViewState, _ now: Date) {
    guard let walk = s.walk else {
        panel(&c, body, "Walk around")
        var lines = wrap("Finds the places where your Mac holds on to a distant access point, and the places that no access point covers well.", body.w - 4).map { [($0, Style.plain)] as Line }
        lines.append([("", .plain)])
        for t in ["Press w to start, and walk through the building with the laptop open.", "In each room, press m, type its name and press enter. Stay there until the result appears, about 15 seconds.", "Press w again when you are done."] {
            lines += wrap(t, body.w - 6).enumerated().map { [($0.offset == 0 ? "· " : "  ", .faint), ($0.element, .plain)] }
        }
        if let hint = namesHint(s) { lines += [[("", .plain)]] + wrap(hint, body.w - 4).map { [($0, .color(yellow))] } }
        else if s.names == nil { lines += [[("", .plain)], [("Getting ready, one moment…", .faint)]] }
        else if s.names == .unavailable { lines += [[("", .plain)]] + wrap("This needs the helper app network-names.app, which is missing or can't start here.", body.w - 4).map { [($0, .color(yellow))] } }
        scrolling(&c, body.inner, lines, &view.scroll[Tab.walk.rawValue])
        return
    }
    let end = walk.ended ?? now, elapsed = Swift.max(0, Int(end.timeIntervalSince(walk.started)))
    let top = Rect(x: 0, y: body.y, w: body.w, h: Swift.max(7, body.h * 2 / 5)), low = Rect(x: 0, y: body.y + top.h, w: body.w, h: body.h - top.h)
    panel(&c, top, "Walk around", note: (walk.active ? "" : "ended after ") + String(format: "%d:%02d", elapsed / 60, elapsed % 60))

    // Our own signal by its quality, and the strongest others in a colour each.
    let mine = s.snapshot.ap?.bssid ?? walk.list.first(where: \.mine)?.ap.bssid
    // Between scans, keep our own access point and signal up to date.
    let list = !walk.active ? walk.list : walk.list.map { a -> HeardAP in
        var a = a
        a.mine = a.ap.bssid == mine
        if a.mine, let now = s.snapshot.link?.info?.rssi { a.rssi = now }
        return a
    }
    let others = list.filter { $0.ap.bssid != mine }.prefix(3), colors: [UInt8] = [cyan, magenta, 34]
    func age(_ d: Date) -> Int { second(end) - second(d) }
    var series = zip(others, colors).map { a, color in
        Series(points: (walk.heard[a.ap.bssid] ?? []).map { Point(age: age($0.date), value: Double($0.rssi)) }, lost: (false, color), join: 30) { _ in color }
    }
    series.append(Series(points: s.linkHistory.filter { $0.date >= walk.started && $0.date <= end }.map { Point(age: age($0.date), value: $0.link.map { Double($0.rssi) }) }, lost: (false, red)) { tint(rssiLevel(Int($0.rounded())).level) })
    let i = top.inner
    chart(&c, Rect(x: i.x, y: i.y, w: i.w, h: i.h - 1), lo: -90, hi: -30, unit: "dBm", series)
    for p in walk.places {
        let x = i.w - 5 - 1 - age(p.since) / 2
        if x >= 0 { c.put(i.x + 5 + x, i.y + i.h - 1, "↑" + p.name + " ", .faint, width: i.w - 5 - x) }
    }
    if let typed = view.input { c.put(2, top.y + top.h - 1, " Name of this room: \(typed)▏ ", .strong, width: top.w - 4) }

    var lines: [Line] = []
    if !walk.active { lines += wrap(walk.conclusion, low.w - 4).map { [($0, .strong)] } + [[("", .plain)]] }
    else if let (own, nearer) = nearerAP(list) {
        lines += wrap("Your Mac holds on: \(nearer.ap.label) is \(nearer.rssi - own.rssi) dB stronger. Turning Wi-Fi off and on makes it switch.", low.w - 4).map { [($0, .color(yellow))] }
    }
    for p in walk.places.reversed() {
        let name = p.name.padding(toLength: 25, withPad: " ", startingAt: 0)
        guard let r = p.result else {
            lines.append([("  " + name, .strong), (walk.active ? "measuring, stay here…" : "not measured", .faint)])
            continue
        }
        let v = Walk.verdict(r)
        lines.append([(mark(v.level) + " ", .color(tint(v.level), bold: true)), (name, .strong), (r.rssi.map { String(format: "%4d dBm  ", $0) } ?? "          ", .plain), (v.text, v.level == .ok ? .faint : .plain)])
    }
    if !walk.places.isEmpty { lines.append([("", .plain)]) }
    if list.isEmpty { lines.append([(walk.active ? "Listening for access points…" : "No access points were heard.", .faint)]) }
    for a in list {
        let own = a.ap.bssid == mine, color = others.firstIndex(where: { $0.ap.bssid == a.ap.bssid }).map { colors[others.distance(from: others.startIndex, to: $0)] }
        lines.append([(own || color != nil ? "━ " : "  ", own ? .color(tint(rssiLevel(a.rssi).level), bold: true) : .color(color ?? cyan, bold: true)),
                      (String(format: "%4d dBm  ", a.rssi) + "\(a.band.name) ch \(a.channel)".padding(toLength: 15, withPad: " ", startingAt: 0) + a.ap.label, own ? .strong : .plain), (own ? "  ← you" : "", .color(magenta, bold: true))])
    }
    panel(&c, low, "Rooms and access points", note: walk.active ? "press m in each room" : "press w for a new walk")
    scrolling(&c, low.inner, lines, &view.scroll[Tab.walk.rawValue])
}

// MARK: - Map

private let lap = 6.0, rest = 1.5        // seconds for the packet's journey and the pause after it

private func mapTab(_ c: inout Canvas, _ body: Rect, _ s: LiveState, _ view: inout ViewState, _ now: Date) {
    let trace = s.trace, stops = trace?.stops ?? homePlaceOnce.map { [$0] } ?? []
    let listH = Swift.max(8, body.h * 2 / 5), top = Rect(x: 0, y: body.y, w: body.w, h: body.h - listH)
    let list = Rect(x: 0, y: body.y + top.h, w: body.w, h: listH)
    let zoom = view.zoom ?? zoomsIn(stops)
    panel(&c, top, trace.map { "Route to \($0.destination.label)" } ?? "Map", note: zoom && MapView.fits(stops) ? "zoomed in" : "world")
    let t = now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: lap + rest)
    drawMap(&c, x: top.x + 1, y: top.y + 1, w: top.w - 2, h: top.h - 2, stops: stops, zoom: zoom, progress: Swift.min(1, t / lap))
    if let typed = view.input { c.put(2, top.y + top.h - 1, " Trace to: \(typed)▏ ", .strong, width: top.w - 4) }

    panel(&c, list, "Hops", note: trace.map { $0.status == .running ? "tracing…" : "" } ?? "")
    guard let trace = trace else { c.put(list.inner.x, list.inner.y, "Press n to trace a route.", .faint); return }
    var lines: [Line] = []
    if trace.status != .running { lines += wrap(trace.summary, list.inner.w).map { [($0, .plain)] } }
    for h in trace.hops {
        guard let address = h.address else { lines.append([(String(format: "%2d", h.n), .strong), ("       *   no answer", .faint)]); continue }
        let place = h.place?.text ?? (isPrivateAddress(address) ? "private network" : "")
        lines.append([(String(format: "%2d", h.n), .strong), (h.ms.map { String(format: "%6.0f ms  ", $0) } ?? "      ms  ", .plain),
                      ((place.count > 20 ? String(place.prefix(19)) + "…" : place).padding(toLength: 21, withPad: " ", startingAt: 0), .color(magenta)), (h.name ?? address, .faint)])
    }
    // While hops come in, keep the newest in view.
    if trace.status == .running { view.scroll[Tab.map.rawValue] = lines.count; view.following = true }
    else if view.following { view.scroll[Tab.map.rawValue] = 0; view.following = false }     // done: show the conclusion
    scrolling(&c, list.inner, lines, &view.scroll[Tab.map.rawValue])
}
private let homePlaceOnce = homePlace()
private func zoomsIn(_ stops: [Place]) -> Bool { stops.count > 1 && zip(stops, stops.dropFirst()).reduce(0) { $0 + kilometres($1.0, $1.1) } < 4000 }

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
    // In a narrow window the name goes first, then the clock.
    let tabsW = Tab.allCases.reduce(1) { $0 + $1.title.count + 5 }, rest = status.0.count + 2
    let named = tabsW + 13 + rest + clock.count + 1 <= w, timed = tabsW + rest + clock.count + 1 <= w
    var x = named ? c.put(1, 0, "wifi-doctor", .strong) + 2 : 1
    for t in Tab.allCases {
        x = c.put(x, 0, " \(t.rawValue + 1) \(t.title) ", Style(bold: t == view.tab, dim: t != view.tab, reverse: t == view.tab)) + 1
    }
    if timed { c.put(w - 1 - clock.count, 0, clock, .faint) }
    c.put(w - 1 - (timed ? clock.count + 2 : 0) - status.0.count, 0, status.0, .color(tint(status.1), bold: true))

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
        // Names in the scan are proof enough, whatever macOS says about the permission.
        if scan?.hasNames != true, let hint = namesHint(s) { lines += wrap(hint, w - 4).map { [($0, .color(yellow))] } + [[("", .plain)]] }
        if let e = scan?.error { lines.append([("Scan failed: \(e)", .color(red))]) }
        else if let scan = scan, !scan.channels.isEmpty {
            let mine = s.snapshot.link?.info
            if !scan.accessPoints.isEmpty {
                lines.append([("Access points of \(s.ownName ?? "your network")", .strong)])
                for a in scan.accessPoints {
                    let place = a.ap.ipText.map { $0 + (a.ap.ip == s.snapshot.ip?.router ? " (router)" : "") } ?? ""
                    lines.append([(String(format: "%4d dBm  ", a.rssi) + (a.band.name + " ch \(a.channel)").padding(toLength: 15, withPad: " ", startingAt: 0) + a.ap.bssid + "  ", a.mine ? .strong : .plain),
                                  (place, a.mine ? .strong : .plain), (a.mine ? "  ← you" : "", .color(magenta, bold: true))])
                }
                if scan.accessPoints.contains(where: { $0.ap.ip != nil && !$0.ap.exact }) { lines += wrap("~ is the device with nearly the same hardware address, most likely the access point.", w - 4).map { [($0, .faint)] } }
                lines.append([("", .plain)])
            }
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
                if scan.hasNames { lines += wrap(ch.nameList, w - 19).map { [("               " + $0, .faint)] } }
            }
            lines.append([("", .plain)])
            lines += wrap("Strong means above -70 dBm. One access point often counts several times, once for each network name it broadcasts; those don't compete with each other. Strong networks from other access points on your channel do.", w - 4).map { [($0, .faint)] }
        } else if scan != nil { lines.append([("No networks found.", .faint)]) }
        else { lines.append([(s.scanning ? "Scanning, this takes a few seconds…" : "Press s to scan.", .faint)]) }
        scrolling(&c, body.inner, lines, &view.scroll[1])

    case .map:
        mapTab(&c, body, s, &view, now)

    case .walk:
        walkTab(&c, body, s, &view, now)

    case .log:
        panel(&c, body, "Log", note: "newest first")
        let lines: [Line] = s.events.reversed().map { [(f.string(from: $0.date) + "  ", .faint), (mark($0.level) + " ", .color(tint($0.level), bold: true)), ($0.text, .plain)] }
        scrolling(&c, body.inner, lines.isEmpty ? [[("Nothing yet.", .faint)]] : lines, &view.scroll[2])
    }

    // Footer
    x = 1
    let keys: [(String, String)]
    switch view.tab {
    case _ where view.input != nil: keys = [("enter", view.tab == .walk ? "measure" : "trace"), ("esc", "cancel")]
    case .map: keys = [("q", "quit"), ("tab", "switch view"), ("n", "next place"), ("t", "type a host"), ("r", "again"), ("z", "zoom")]
    case .channels: keys = [("q", "quit"), ("tab", "switch view"), ("r", "recheck"), ("s", "scan channels"), ("↑↓", "scroll")]
    case .walk: keys = [("q", "quit"), ("tab", "switch view")] + (s.walk?.active == true ? [("m", "measure a room"), ("w", "stop")] : [("w", "start")])
    default: keys = [("q", "quit"), ("tab", "switch view"), ("r", "recheck"), ("s", "scan channels"), ("↑↓", "scroll")]
    }
    for (key, label) in keys {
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

    var chosen = 0
    func trace(_ d: Destination) { view.zoom = nil; view.scroll[Tab.map.rawValue] = 0; monitor.trace(d) }
    func select(_ t: Tab) {
        view.tab = t
        view.input = nil
        if t == .map && monitor.state.0.trace == nil { trace(destinations[chosen]) }
        if t == .channels && monitor.state.0.snapshot.scan == nil { monitor.scan() }
    }
    func step(_ by: Int) { let n = Tab.allCases.count; select(Tab(rawValue: (view.tab.rawValue + by + n) % n)!) }
    /// Keys while a host name is being typed. Returns false for keys that keep their usual meaning.
    func type(_ key: Key) -> Bool {
        guard let text = view.input else { return false }
        switch key {
        case .char(let ch): if text.count < 60 { view.input = text + String(ch) }
        case .backspace: view.input = String(text.dropLast())
        case .escape: view.input = nil
        case .enter:
            view.input = nil
            if view.tab == .walk { monitor.mark(text); view.scroll[Tab.walk.rawValue] = 0 }
            else if let host = validHost(text) { trace(Destination(host: host, label: host)) }
        default: return false
        }
        return true
    }
    func handle(_ key: Key) {
        if type(key) { return }
        switch key {
        case .char("q"), .interrupt: exit(0)
        case .suspend: Terminal.suspend(); resume()
        case .char("1"): select(.overview)
        case .char("2"): select(.channels)
        case .char("3"): select(.log)
        case .char("m") where view.tab == .walk: if monitor.state.0.walk?.active == true { view.input = "" }
        case .char("w") where view.tab == .walk: view.scroll[Tab.walk.rawValue] = 0; monitor.toggleWalk()
        case .char("4"), .char("m"): select(.map)
        case .char("5"), .char("w"): select(.walk)
        case .tab, .right: step(1)
        case .backTab, .left: step(-1)
        case .char("n") where view.tab == .map: chosen = (chosen + 1) % destinations.count; trace(destinations[chosen])
        case .char("t") where view.tab == .map: view.input = ""
        case .char("z") where view.tab == .map:
            let stops = monitor.state.0.trace?.stops ?? []
            view.zoom = !(view.zoom ?? zoomsIn(stops))
        case .char("r") where view.tab == .map: trace(monitor.state.0.trace?.destination ?? destinations[chosen])
        case .char("r"): monitor.refresh()
        case .char("s"): monitor.scan()
        case .char("p") where view.tab == .channels || view.tab == .walk: monitor.askForNames()
        case .up, .char("k"): view.scroll[view.tab.rawValue] -= 1
        case .down, .char("j"): view.scroll[view.tab.rawValue] += 1
        case .pageUp: view.scroll[view.tab.rawValue] -= 10
        case .pageDown: view.scroll[view.tab.rawValue] += 10
        default: break
        }
    }
    func resume() { shown = []; dirty = true }

    while true {
        autoreleasepool {
            for input in Terminal.wait(milliseconds: view.tab == .map ? 100 : 200) {
                switch input {
                case .timeout:
                    if buffer == [27] { handle(.escape); dirty = true }
                    buffer = []                                          // or an unfinished sequence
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
                    for key in parseKeys(&buffer) { handle(key) }
                }
            }

            let now = Date(), (state, version) = monitor.state
            guard dirty || view.tab == .map || version != drawn.version || second(now) != drawn.second else { return }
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
