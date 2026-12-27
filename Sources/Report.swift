// The non-interactive outputs: a one-shot report, JSON, and a scrolling link monitor.

import Foundation

struct Reporter {
    let color: Bool, json: Bool

    private func paint(_ s: String, _ code: String) -> String { color ? "\u{1B}[\(code)m\(s)\u{1B}[0m" : s }
    private func badge(_ l: Level) -> String {
        switch l {
        case .ok: return paint(" OK ", "32;1")
        case .info: return paint("INFO", "36;1")
        case .warn: return paint("WARN", "33;1")
        case .bad: return paint("FAIL", "31;1")
        }
    }
    private func header(_ s: String) { if !json { print("\n" + paint(s, "1;4")) } }
    private func line(_ l: Level, _ label: String, _ value: String) {
        if !json { print("  [\(badge(l))] \(label.count >= 18 ? label : label.padding(toLength: 18, withPad: " ", startingAt: 0)) \(value)") }
    }
    private static func time(_ format: String) -> DateFormatter {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = format; return f
    }

    /// Runs every check once. Returns the exit code: 2 if anything failed, otherwise 0.
    func report(scan: Bool) -> Int32 {
        var s = Snapshot()
        if !json { print(paint("wifi-doctor", "1") + " · " + Self.time("yyyy-MM-dd HH:mm:ss").string(from: Date())) }

        header("1. Wi-Fi link")
        let state = readLink()
        s.link = state
        let names = askHelper(.names)
        if let l = state.info {
            let signal = rssiLevel(l.rssi)
            line(.info, "Interface", l.interface)
            line(.info, "Network", l.ssid ?? names.own ?? "(name hidden by macOS location privacy)")
            if let b = names.ownBSSID {
                let ap = identify(b, among: readNeighbours(l.interface))
                s.ap = ap
                line(.info, "Access point", ap.bssid + (ap.ipText.map { ", \($0)" } ?? ", IP address unknown"))
            }
            line(signal.level, "Signal (RSSI)", "\(l.rssi) dBm, \(signal.word)")
            line(.info, "Noise", l.noise == 0 ? "not reported" : "\(l.noise) dBm")
            if let snr = l.snr { line(snrLevel(snr), "SNR", "\(snr) dB") }
            line(l.band == .ghz2 ? .warn : .ok, "Channel", l.channelText)
            line(.info, "PHY mode", phyName(l.phy))
            line(rateLevel(l.txRate), "Tx rate", l.txRate <= 0 ? "not reported" : "\(Int(l.txRate)) Mbps")
            line(securityLevel(l.security), "Security", securityName(l.security))
        } else {
            switch state {
            case .off: line(.bad, "Power", "Wi-Fi is turned off")
            case .disconnected: line(.bad, "Association", "not connected to a network")
            default: line(.bad, "Interface", "no Wi-Fi interface found")
            }
        }

        if let interface = state.interface {
            header("2. IP configuration")
            let ip = readIP(interface)
            s.ip = ip
            line(ip.ipv4.isEmpty || ip.selfAssigned ? .bad : .ok, "IPv4 address", ip.ipv4.isEmpty ? "none" : ip.ipv4 + (ip.selfAssigned ? " (self-assigned)" : ""))
            line(ip.router == nil ? .bad : .ok, "Router", ip.router ?? "none")
            line(ip.defaultInterface == nil ? .bad : (ip.defaultInterface == interface ? .ok : .warn), "Default route via",
                 ip.defaultInterface.map { $0 == interface ? $0 : "\($0) (not Wi-Fi)" } ?? "none")
            line(ip.dnsServers.isEmpty ? .bad : .info, "DNS servers", ip.dnsServers.isEmpty ? "none" : ip.dnsServers.joined(separator: ", "))

            header("3. Latency & packet loss (20 pings each, over Wi-Fi)")
            if state.info != nil, let router = ip.router {
                var gw: PingSample?, net: PingSample?
                let group = DispatchGroup(), lock = NSLock()
                DispatchQueue.global().async(group: group) { let r = ping(router, via: interface, count: 20); lock.lock(); gw = r; lock.unlock() }
                DispatchQueue.global().async(group: group) { let r = ping(internetHost, via: interface, count: 20); lock.lock(); net = r; lock.unlock() }
                group.wait()
                s.gateway = gw.map { PingStats([$0]) }
                s.internet = net.map { PingStats([$0]) }
                s.gatewayEverAnswered = s.gateway.map { $0.received > 0 } ?? false
                s.internetEverAnswered = s.internet.map { $0.received > 0 } ?? false
                // The verdict on a silent host depends on whether the web works, so check that first.
                s.http = checkHTTP()
                show("Router", s.gateway, gatewayHealth(s).level(poor: .bad))
                show("Internet \(internetHost)", s.internet, internetHealth(s).level(poor: .warn))
            } else { line(.info, "Skipped", "no Wi-Fi connection with a router") }

            header("4. DNS")
            let dns = checkDNS(ip.dnsServers)
            s.dns = dns
            line(dns.resolves ? (dns.uncachedMs > slowDNS ? .warn : .ok) : .bad, "System resolver",
                 dns.resolves ? String(format: "uncached lookup %.0f ms", dns.uncachedMs) : "cannot resolve www.apple.com")
            for d in dns.servers { line(d.ok ? .ok : .warn, "  " + d.server, d.ok ? String(format: "%.0f ms", d.ms) : "no valid answer") }

            header("5. HTTP & captive portal")
            let h = s.http ?? checkHTTP()
            s.http = h
            line(h.success ? .ok : .bad, "captive.apple.com", h.status.map { h.success ? String(format: "HTTP %d · %.0f ms", $0, h.ms) : "HTTP \($0), unexpected content" } ?? "no response")
        }

        if let ip = s.ip, state.info != nil, ip.router != nil, let interface = state.interface {
            header("6. IPv6 & packet size")
            let six = checkIPv6(interface)
            s.ipv6 = six
            switch six {
            case .works(let ms): line(.ok, "IPv6", String(format: "works, connected in %.0f ms", ms))
            case .broken: line(.warn, "IPv6", "offered, but broken")
            case .notOffered: line(.info, "IPv6", "not offered on this network")
            }
            s.mtu = checkMTU(ip.defaultInterface ?? interface)
            if let m = s.mtu {
                line(m.silent ? .warn : .ok, "Largest packet", "\(m.path) bytes on \(m.interface)" + (m.silent ? "; larger ones vanish without an error" : (m.path < m.link ? "; larger ones are reported properly" : "")))
            } else { line(.info, "Largest packet", "could not be measured") }
        }

        if scan {
            header("7. Nearby networks")
            let r = scanChannels(withNames: names.access == .allowed)
            s.scan = r
            s.scan?.link = state.info
            if let e = r.error { line(.warn, "Scan", "failed: \(e)") }
            else { line(.info, "Seen", "\(r.total) networks on \(r.channels.count) channels") }
            for a in r.accessPoints {
                line(.info, "  Access point", "\(a.rssi) dBm on \(a.band.name) ch \(a.channel), \(a.ap.bssid)" + (a.ap.ipText.map { ", \($0)" } ?? "") + (a.mine ? paint(" ← you", "35;1") : ""))
            }
            for c in r.channels {
                let mine = state.info.map { $0.band == c.band && $0.channel == c.channel } ?? false
                line(.info, "  \(c.band.name) ch \(c.channel)", "\(c.rssis.count) networks (\(c.strong) strong, best \(c.best) dBm)" + (mine ? paint(" ← you", "35;1") : ""))
                if r.hasNames { for t in wrap(c.nameList, 70) { print("       " + t) } }
            }
            if r.error == nil && !r.hasNames && [.notAsked, .refused].contains(names.access) { line(.info, "Names", "hidden by macOS. To allow them: wifi-doctor, 2 (Channels), p") }
        }

        let findings = diagnose(s)
        if json { print(encode(s, findings)) } else {
            header("Diagnosis")
            if !findings.contains(where: { $0.level == .bad || $0.level == .warn }) { print("  " + paint("✓ No problems found.", "32;1")) }
            for f in findings { print("  [\(badge(f.level))] \(f.text)") }
            print("")
        }
        return findings.contains { $0.level == .bad } ? 2 : 0
    }

    private func show(_ label: String, _ p: PingStats?, _ level: Level) {
        guard let p = p else { return }
        line(level, label, p.received == 0 ? "no reply (100% loss)"
             : String(format: "median %.1f ms · min %.1f · max %.1f · jitter %.1f · loss %.0f%%", p.median, p.min, p.max, p.jitter, p.loss))
    }

    private func encode(_ s: Snapshot, _ findings: [Finding]) -> String {
        var o: [String: Any] = ["findings": findings.map { ["level": $0.level.rawValue, "text": $0.text] }]
        if let l = s.link?.info {
            o["link"] = ["interface": l.interface, "rssi": l.rssi, "noise": l.noise, "snr": l.snr as Any? ?? NSNull(), "tx_rate_mbps": l.txRate, "channel": l.channel,
                         "band": l.band.name, "width": l.width, "phy": phyName(l.phy), "security": securityName(l.security)]
        }
        if let i = s.ip { o["ip"] = ["ipv4": i.ipv4, "gateway": i.router ?? "", "default_interface": i.defaultInterface ?? "", "dns": i.dnsServers] }
        if let a = s.ap { o["access_point"] = ["bssid": a.bssid, "ip": a.ip as Any? ?? NSNull(), "ip_exact": a.exact] }
        for (key, p) in [("gateway_ping", s.gateway), ("internet_ping", s.internet)] {
            if let p = p { o[key] = ["avg_ms": p.avg, "median_ms": p.median, "max_ms": p.max, "jitter_ms": p.jitter, "loss_pct": p.loss] }
        }
        if let d = s.dns { o["dns"] = ["system_uncached_ms": d.uncachedMs, "resolves": d.resolves, "servers": d.servers.map { ["server": $0.server, "ok": $0.ok, "ms": $0.ms] }] }
        if let h = s.http { o["http"] = ["status": h.status as Any? ?? NSNull(), "ms": h.ms, "captive_portal": h.captive] }
        switch s.ipv6 {
        case .works(let ms): o["ipv6"] = ["offered": true, "works": true, "connect_ms": ms]
        case .broken: o["ipv6"] = ["offered": true, "works": false]
        case .notOffered: o["ipv6"] = ["offered": false]
        case nil: break
        }
        if let m = s.mtu { o["mtu"] = ["interface": m.interface, "link": m.link, "path": m.path, "larger_vanish": m.silent] }
        if let e = s.scan?.error { o["scan_error"] = e } else if let c = s.scan { o["scan"] = c.channels.map { ["band": $0.band.name, "channel": $0.channel, "count": $0.rssis.count, "strong": $0.strong, "best_rssi": $0.best,
            "networks": $0.networks.map { n -> [String: Any] in n.name.map { ["name": $0, "rssi": n.rssi] } ?? ["rssi": n.rssi] }] } }
        guard let data = try? JSONSerialization.data(withJSONObject: o, options: [.prettyPrinted, .sortedKeys]) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Prints the route as it is found, then the map. Returns 2 if the destination didn't answer.
    func trace(_ d: Destination) -> Int32 {
        print("Tracing the route to \(d.label == d.host ? d.host : "\(d.label), \(d.host)")…")
        let t = traceRoute(d) { _ in }
        for h in t.hops {
            let place = h.place?.text ?? (h.address.map(isPrivateAddress) == true ? "private network" : "")
            print(String(format: "%3d  ", h.n) + (h.ms.map { String(format: "%6.1f ms", $0) } ?? "        *") + "  " + place.padding(toLength: 22, withPad: " ", startingAt: 0) + (h.name ?? h.address ?? ""))
        }
        if t.stops.count > 1 {
            let w = Swift.max(60, Swift.min(160, onTerminalWidth())), h = w * 136 / 360 / 2 + 1
            var c = Canvas(w, h)
            drawMap(&c, x: 0, y: 0, w: w, h: h, stops: t.stops, zoom: false, progress: 1)
            print("")
            for y in 0..<h { print(color ? c.ansi(y, color: true) : c.text(y)) }
        }
        print("\n" + wrap(t.summary, 78).joined(separator: "\n"))
        return t.status == .reached ? 0 : 2
    }
    private func onTerminalWidth() -> Int { isatty(STDOUT_FILENO) != 0 ? Terminal.size().w : 100 }

    /// One line per second until interrupted; easy to redirect to a file.
    func watch() -> Never {
        setvbuf(stdout, nil, _IOLBF, 0)
        let f = Self.time("HH:mm:ss")
        print("time       RSSI  noise  SNR  rate(Mbps)  channel")
        var last: LinkInfo?
        while true {
            autoreleasepool {
                let ts = f.string(from: Date())
                if let l = readLink().info {
                    let moved = last.map { ($0.band, $0.channel) != (l.band, l.channel) } ?? false
                    print(ts + String(format: "  %5d  ", l.rssi) + (l.snr.map { String(format: "%5d  %3d", l.noise, $0) } ?? "    -    -") + String(format: "  %10d  ", Int(l.txRate)) + l.channelText + (moved ? paint("  ← channel change", "35") : ""))
                    last = l
                } else { print(ts + "  " + paint("not connected", "31;1")); last = nil }
            }
            Thread.sleep(forTimeInterval: 1)
        }
    }
}
