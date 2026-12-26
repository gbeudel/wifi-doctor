// Plain assertions, because XCTest does not ship with the command line tools. Run with ./test.sh
// ./test.sh --show also prints the dashboard for a few broken networks.

import Foundation

var failures = 0, checks = 0
func expect(_ ok: Bool, _ what: String, line: Int = #line) { checks += 1; if !ok { failures += 1; print("FAILED (line \(line)): \(what)") } }

let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
func burst(_ at: Double, _ rtts: [Double], sent: Int = 4) -> PingSample { PingSample(start: t0 + at, sent: sent, rtts: rtts) }
func stats(_ ms: Double, lost: Int = 0) -> PingStats {
    PingStats((0..<10).map { burst(Double($0), Array(repeating: ms, count: $0 < lost ? 3 : 4)) })
}
let dead = PingStats((0..<10).map { burst(Double($0), []) })

func healthy() -> Snapshot {
    var s = Snapshot()
    s.link = .up(LinkInfo(interface: "en0", rssi: -50, noise: -90, txRate: 800, channel: 44, band: .ghz5, width: "80 MHz", phy: 6, security: 11))
    s.ip = IPInfo(ipv4: "192.0.2.10", router: "192.0.2.1", defaultInterface: "en0", dnsServers: ["192.0.2.1"])
    s.gateway = stats(4); s.internet = stats(12)
    s.gatewayEverAnswered = true; s.internetEverAnswered = true
    s.dns = DNSInfo(resolves: true, uncachedMs: 30, servers: [DNSServerResult(server: "192.0.2.1", ok: true, ms: 5)])
    s.http = HTTPInfo(status: 200, ms: 60, success: true)
    return s
}
func with(_ change: (inout Snapshot) -> Void) -> Snapshot { var s = healthy(); change(&s); return s }
func link(_ s: inout Snapshot, _ change: (inout LinkInfo) -> Void) { var l = s.link!.info!; change(&l); s.link = .up(l) }
let noWeb = HTTPInfo(status: nil, ms: 0, success: false)
let noDNS = DNSInfo(resolves: false, uncachedMs: 5000, servers: [DNSServerResult(server: "192.0.2.1", ok: false, ms: 0)])

/// Checks the exact set of problems and warnings, so an extra (knock-on) finding also fails.
func diagnosis(_ name: String, _ s: Snapshot, _ expected: [(Level, String)], line: Int = #line) {
    let got = diagnose(s).filter { $0.level != .info }
    let ok = got.count == expected.count && zip(got, expected).allSatisfy { $0.level == $1.0 && $0.text.contains($1.1) }
    expect(ok, "\(name): got \(got.map { "\($0.level.rawValue): \($0.text)" })", line: line)
}

// MARK: Diagnosis: one cause gives one finding

diagnosis("healthy", healthy(), [])
expect(fullyMeasured(healthy()), "healthy snapshot is complete")
expect(diagnose(Snapshot()).isEmpty && !fullyMeasured(Snapshot()), "nothing measured gives no findings")
diagnosis("Wi-Fi off", with { $0.link = .off("en0"); $0.http = noWeb; $0.dns = noDNS; $0.gateway = dead }, [(.bad, "Wi-Fi is off")])
diagnosis("not connected", with { $0.link = .disconnected("en0") }, [(.bad, "Not connected")])
diagnosis("no interface", with { $0.link = .noInterface }, [(.bad, "no Wi-Fi interface")])
diagnosis("weak signal", with { link(&$0) { $0.rssi = -80; $0.noise = -98 } }, [(.bad, "Signal is weak"), (.warn, "Mediocre SNR")])
diagnosis("fair signal", with { link(&$0) { $0.rssi = -70; $0.noise = -98 } }, [(.warn, "only fair")])
diagnosis("noisy", with { link(&$0) { $0.rssi = -60; $0.noise = -70 } }, [(.bad, "Very low SNR")])
diagnosis("noise not reported", with { link(&$0) { $0.noise = 0 } }, [])
diagnosis("2.4 GHz", with { link(&$0) { $0.band = .ghz2; $0.channel = 6 } }, [(.warn, "2.4 GHz")])
diagnosis("open network", with { link(&$0) { $0.security = 0 } }, [(.warn, "encryption (Open)")])
diagnosis("no DHCP", with { $0.ip = IPInfo(); $0.http = noWeb; $0.dns = noDNS; $0.gateway = nil; $0.internet = nil }, [(.bad, "DHCP is failing")])
diagnosis("self-assigned", with { $0.ip!.ipv4 = "169.254.7.7"; $0.http = noWeb; $0.dns = noDNS; $0.internet = dead }, [(.bad, "Self-assigned")])
diagnosis("IPv6 only", with { $0.ip!.ipv4 = "" }, [(.warn, "No usable IPv4")])
diagnosis("no router", with { $0.ip!.router = nil; $0.gateway = nil; $0.internet = nil; $0.http = noWeb; $0.dns = nil }, [(.bad, "no default gateway")])
diagnosis("VPN", with { $0.ip!.defaultInterface = "utun4" }, [(.warn, "utun4")])
diagnosis("captive portal", with { $0.http = HTTPInfo(status: 302, ms: 9, success: false); $0.internet = dead; $0.internetEverAnswered = false }, [(.bad, "Captive portal")])
diagnosis("router dies", with { $0.gateway = dead; $0.internet = dead; $0.http = noWeb; $0.dns = noDNS }, [(.bad, "is not answering")])
diagnosis("router dies, web result still old", with { $0.gateway = dead; $0.internet = dead }, [(.bad, "is not answering")])
diagnosis("bad Wi-Fi", with { $0.gateway = stats(4, lost: 6); $0.internet = stats(12, lost: 6) }, [(.bad, "Unstable link to the router")])
diagnosis("two lost packets in 40", with { $0.gateway = stats(4, lost: 2); $0.internet = stats(12, lost: 2) }, [(.bad, "Unstable link to the router")])
diagnosis("one lost packet in 40", with { $0.gateway = stats(4, lost: 1) }, [])
diagnosis("ISP down", with { $0.internet = dead; $0.http = noWeb; $0.dns = noDNS }, [(.bad, "problem is upstream")])
diagnosis("ISP slow", with { $0.internet = stats(150) }, [(.warn, "WAN uplink or ISP")])
diagnosis("router ignores ping", with { $0.gateway = dead; $0.gatewayEverAnswered = false }, [])
diagnosis("network blocks ping", with { $0.gateway = dead; $0.internet = dead; $0.gatewayEverAnswered = false; $0.internetEverAnswered = false }, [])
diagnosis("DNS down", with { $0.dns = noDNS; $0.http = noWeb }, [(.bad, "Names don't resolve")])
diagnosis("slow DNS", with { $0.dns!.uncachedMs = 900 }, [(.warn, "Slow DNS")])
diagnosis("one DNS server down", with { $0.dns!.servers.append(DNSServerResult(server: "192.0.2.9", ok: false, ms: 0)) }, [(.warn, "192.0.2.9")])
diagnosis("web blocked", with { $0.http = noWeb }, [(.bad, "firewall or proxy")])
func scanned(_ rssis: [Int], _ band: Band = .ghz5) -> Snapshot {
    with { $0.scan = ScanInfo(channels: [ChannelUse(band: band, channel: 44, rssis: rssis)], link: $0.link!.info) }
}
diagnosis("crowded channel", scanned([-40, -50, -60, -65, -80]), [(.warn, "3 other strong networks")])
diagnosis("same number, other band", scanned([-40, -50, -60, -65], .ghz6), [])
diagnosis("one AP with four names", scanned([-48, -49, -48, -50]), [])

// Cases from the review: these used to blame the wrong thing.
let late = PingStats([burst(0, Array(repeating: 4, count: 225) + Array(repeating: 170, count: 15), sent: 240)])
diagnosis("a few late replies", with { $0.gateway = late; $0.internet = late }, [])
diagnosis("one late reply in --once", with { $0.gateway = PingStats([burst(0, Array(repeating: 4, count: 19) + [160], sent: 20)]) }, [])
let shaky = PingStats([burst(0, Array(repeating: 4, count: 160) + Array(repeating: 60, count: 80), sent: 240)])
diagnosis("real jitter", with { $0.gateway = shaky; $0.internet = shaky }, [(.bad, "Unstable link to the router")])
diagnosis("router slow to answer ping", with { $0.gateway = stats(45) }, [])
expect(gatewayHealth(with { $0.gateway = stats(45) }) == .sluggish, "slow router with a clean internet is not a fault")
diagnosis("bad Wi-Fi and a far worse uplink", with { $0.gateway = shaky; $0.internet = stats(900, lost: 5) }, [(.bad, "Unstable link"), (.warn, "clearly worse than the router")])
diagnosis("dead Wi-Fi hidden by Ethernet", with { $0.ip!.defaultInterface = "en7"; $0.gateway = dead; $0.internet = dead; $0.gatewayEverAnswered = false; $0.internetEverAnswered = false },
          [(.bad, "is not answering"), (.warn, "en7")])
diagnosis("no lease hidden by Ethernet", with { $0.ip!.defaultInterface = "en7"; $0.ip!.ipv4 = "169.254.7.7"; $0.gateway = nil; $0.internet = nil }, [(.bad, "no DHCP server answered")])
diagnosis("silent router, then ISP down", with { $0.gateway = dead; $0.gatewayEverAnswered = false; $0.internet = dead; $0.http = noWeb; $0.dns = noDNS }, [(.bad, "never answers ping")])
diagnosis("no router, DNS fails too", with { $0.ip!.router = nil; $0.gateway = nil; $0.internet = nil; $0.http = noWeb; $0.dns = noDNS }, [(.bad, "no default gateway")])
diagnosis("heavy loss breaks DNS", with { $0.gateway = PingStats([burst(0, Array(repeating: 4, count: 90), sent: 240)]); $0.internet = $0.gateway; $0.http = noWeb; $0.dns = noDNS }, [(.bad, "Unstable link")])
diagnosis("dead VPN tunnel", with { $0.ip!.defaultInterface = "utun4"; $0.http = noWeb; $0.dns = noDNS }, [(.bad, "DNS fails via utun4, while Wi-Fi itself works"), (.warn, "utun4")])
diagnosis("IPv6 only with a dead DNS server", with { $0.ip!.ipv4 = ""; $0.ip!.router = nil; $0.gateway = nil; $0.internet = nil; $0.dns!.servers = [DNSServerResult(server: "2001:db8::53", ok: false, ms: 0)] },
          [(.warn, "No usable IPv4"), (.warn, "2001:db8::53")])
diagnosis("still waiting for DHCP", with { $0.ip = IPInfo(); $0.awaitingAddress = true; $0.http = nil; $0.dns = nil }, [])
diagnosis("drops out every minute", with { $0.gatewayDropouts = 5; $0.internetDropouts = 5 }, [(.warn, "router stopped answering for a moment 5 times")])
diagnosis("uplink drops out", with { $0.internetDropouts = 3 }, [(.warn, "internet dropped out for a moment 3 times")])
diagnosis("unreported values", with { link(&$0) { $0.noise = 0; $0.txRate = 0; $0.security = .max } }, [])

// MARK: Statistics and parsing

let mixed = PingStats([burst(0, [10, 20], sent: 4), burst(1, []), burst(2, [])])
expect(mixed.sent == 12 && mixed.received == 2 && mixed.trailingLost == 8 && !mixed.down, "stats of mixed bursts")
expect(mixed.avg == 15 && mixed.min == 10 && mixed.max == 20 && mixed.median == 10, "avg, min, max, median")
let ramp = PingStats([burst(0, (1...100).map(Double.init), sent: 100)])
expect(ramp.median == 50 && ramp.jitter == 40, "jitter is the slowest tenth against the median, got \(ramp.jitter)")
expect(PingStats([burst(0, [4, 4, 4, 4]), burst(1, []), burst(2, []), burst(3, [])]).down, "three dead bursts in a row means down")
expect(!PingStats([]).down && PingStats([]).loss == 0, "empty stats")
expect(parsePing("64 bytes from 1.1.1.1: icmp_seq=0 ttl=64 time=3.404 ms\nRequest timeout for icmp_seq 1\n64 bytes: icmp_seq=2 ttl=64 time=12 ms\n64 bytes: icmp_seq=2 ttl=64 time=13 ms (DUP!)\n") == [3.404, 12], "ping output")
expect(parseDig(";; ->>HEADER<<- opcode: QUERY, status: NOERROR, id: 1\n;; Query time: 14 msec\n") == (true, 14), "dig output")
expect(parseDig(";; connection timed out; no servers could be reached") == (false, 0), "dig timeout")
expect(parseDNSServers("""
DNS configuration

resolver #1
  search domain[0] : corp.example
  nameserver[0] : 10.8.0.1
  flags    : Supplemental, Request A records

resolver #2
  nameserver[0] : 192.0.2.1
  nameserver[1] : fe80::1%en0
  flags    : Request A records

DNS configuration (for scoped queries)

resolver #1
  nameserver[0] : 198.51.100.1
  flags    : Scoped, Request A records
""") == ["192.0.2.1", "fe80::1%en0"], "a VPN's internal DNS server is left out")
expect(rssiLevel(-67).word == "good" && rssiLevel(-68).word == "fair" && rssiLevel(-75).word == "fair" && rssiLevel(-76).word == "weak" && rssiLevel(-83).word == "very weak", "signal boundaries")
expect(clean("caf\u{65}\u{301}\u{1B}[31m\u{200B}😀") == "cafe\u{301}?[31m???".precomposedStringWithCanonicalMapping || clean("a\u{1B}[31m😀") == "a?[31m?", "hostile network names are defused")
expect(!clean("x\u{1B}]0;evil\u{07}").unicodeScalars.contains { $0.value < 0x20 }, "no control characters survive")

// MARK: Keys

func keys(_ s: String) -> [Key] { var b = Array(s.utf8); return parseKeys(&b) }
expect(keys("q\t\u{3}\u{1A}") == [.char("q"), .tab, .interrupt, .suspend], "plain keys")
expect(keys("\u{1B}[A\u{1B}OB\u{1B}[5~\u{1B}[6~\u{1B}[Z") == [.up, .down, .pageUp, .pageDown, .backTab], "escape sequences")
expect(keys("\u{1B}[3~é") == [], "unknown keys are ignored")
var partial = Array("\u{1B}[".utf8)
expect(parseKeys(&partial).isEmpty && partial.count == 2, "a split sequence is kept")
partial += Array("A".utf8)
expect(parseKeys(&partial) == [.up] && partial.isEmpty, "and finished later")

// MARK: Recorder: a day in the life of a connection

let up = healthy().link!, upInfo = up.info!
var r = Recorder()
r.record(link: up, at: t0)
r.record(ip: healthy().ip!, at: t0)
for i in 0..<20 { _ = r.record(ping: burst(Double(i), [4, 4, 4, 4]), .gateway, at: t0 + Double(i) + 0.7) }
for i in stride(from: 10, through: 130, by: 10) { r.record(link: up, at: t0 + Double(i)) }
expect(r.state.snapshot.gateway?.sent == 80 && gatewayHealth(r.state.snapshot) == .good, "20 clean bursts")
var transitions: [Int] = []
for i in 20..<30 { if r.record(ping: burst(Double(i), []), .gateway, at: t0 + Double(i) + 1.8) { transitions.append(i) } }
expect(transitions == [21], "going down asks for one recheck, got \(transitions)")
expect(gatewayHealth(r.state.snapshot) == .down, "outage is seen while old replies are still in the window")
expect(r.record(ping: burst(30, [5, 5, 5, 5]), .gateway, at: t0 + 30.7), "coming back asks for a recheck")
expect(r.state.events.map(\.text).contains("Router answers again after 10 s"), "outage length is logged: \(r.state.events.map(\.text))")
for i in 31..<120 { _ = r.record(ping: burst(Double(i), [4, 4, 4, 4]), .gateway, at: t0 + Double(i) + 0.7) }
expect(r.state.snapshot.gateway?.loss == 0, "an old outage leaves the 60 s window")

r.startScan(at: t0 + 120)
_ = r.record(ping: burst(120, []), .gateway, at: t0 + 121.8)
r.record(scan: ScanInfo(channels: [ChannelUse(band: .ghz5, channel: 44, rssis: [-50])]), at: t0 + 123)
expect(r.state.snapshot.scan?.link == upInfo, "a scan remembers the connection it was made on")
_ = r.record(ping: burst(122.5, [900, 900]), .gateway, at: t0 + 124)
expect(r.state.snapshot.gateway?.loss == 0 && r.state.snapshot.gateway!.max < 10, "pings during a scan don't count")

var roamed = upInfo; roamed.channel = 100
r.record(link: .up(roamed), at: t0 + 130)
expect(r.state.events.last!.text.hasPrefix("Moved from channel 44"), "channel change is logged")
expect(r.state.events.last!.text.count <= 65, "and fits in 80 columns: \(r.state.events.last!.text)")
r.record(link: .disconnected("en0"), at: t0 + 131)
expect(r.state.snapshot.scan == nil && r.state.snapshot.http == nil, "nothing of the old network is kept")
r.record(link: .disconnected("en0"), at: t0 + 132)
expect(r.state.snapshot.gateway == nil, "no stale latency after a disconnect")
expect(r.state.events.last!.text.hasPrefix("Disconnected") && r.state.events.filter { $0.text.hasPrefix("Disconnected") }.count == 1, "disconnect is logged once")
var otherIP = healthy().ip!; otherIP.ipv4 = "198.51.100.7"; otherIP.router = "198.51.100.1"
r.record(link: up, at: t0 + 133)
expect(!r.record(ip: IPInfo(), at: t0 + 133.1) && diagnose(r.state.snapshot).isEmpty, "no DHCP verdict right after connecting")
r.record(ip: otherIP, at: t0 + 140)
expect(!r.state.snapshot.awaitingAddress && r.state.snapshot.ip == otherIP, "the address arrives")
expect(r.state.snapshot.gateway == nil && !r.state.snapshot.gatewayEverAnswered, "a new network starts with fresh statistics")
expect(!r.record(ping: burst(139, []), .gateway, at: t0 + 141) && r.state.snapshot.gateway == nil, "a late burst from the old network is dropped")
for i in 0..<2000 { r.record(link: i % 2 == 0 ? up : .off("en0"), at: t0 + 200 + Double(i)) }
expect(r.state.events.count == Recorder.keepEvents && r.state.linkHistory.count == Recorder.keepSamples, "history is bounded")

// A connection that never gets a lease is still reported, after a short wait.
var slow = Recorder()
slow.record(link: .off("en0"), at: t0); slow.record(ip: IPInfo(), at: t0)
expect(slow.record(link: up, at: t0 + 1), "connecting asks for a check")
for i in 2..<11 { slow.record(link: up, at: t0 + Double(i)); expect(!slow.record(ip: IPInfo(), at: t0 + Double(i)) && diagnose(slow.state.snapshot).isEmpty, "waiting \(i) s") }
expect(slow.record(ip: IPInfo(), at: t0 + 12) && diagnose(slow.state.snapshot).first?.text.contains("DHCP is failing") == true, "no lease after 10 s")

// A signal on the edge of a class keeps one verdict; a real change gets through.
var edge = Recorder(), verdicts: [String] = []
for i in 0..<240 { var l = upInfo; l.rssi = -67 + [0, -1, 1, -2, 2, 0, -1, 1, -1, 0, 1][i % 11] - (i / 40) % 2; edge.record(link: .up(l), at: t0 + Double(i)); verdicts.append(rssiLevel(edge.state.snapshot.steady!.rssi).word) }
expect(zip(verdicts, verdicts.dropFirst()).filter { $0 != $1 }.count <= 3, "verdict on the edge is stable")
for i in 240..<250 { var l = upInfo; l.rssi = -80; edge.record(link: .up(l), at: t0 + Double(i)) }
expect(rssiLevel(edge.state.snapshot.steady!.rssi).word == "weak", "a real drop shows within 10 s")

// One second without replies every minute.
var hiccup = Recorder()
hiccup.record(link: up, at: t0); hiccup.record(ip: healthy().ip!, at: t0)
for i in 0..<400 { for t in Target.allCases { _ = hiccup.record(ping: burst(Double(i), i % 60 == 59 ? [] : [4, 4, 4, 4]), t, at: t0 + Double(i) + 0.7) } }
expect(hiccup.state.snapshot.gatewayDropouts == 5 && diagnose(hiccup.state.snapshot).contains { $0.text.contains("for a moment 5 times") }, "regular dropouts are noticed: \(hiccup.state.snapshot.gatewayDropouts)")
for i in 400..<800 { _ = hiccup.record(ping: burst(Double(i), []), .gateway, at: t0 + Double(i) + 1.8) }
expect(hiccup.state.snapshot.gatewayDropouts <= 1, "a long outage is one dropout")

// A VPN starts blocking pings, and the web still works: not an outage.
var vpn = Recorder()
vpn.record(link: up, at: t0); vpn.record(ip: healthy().ip!, at: t0)
for i in 0..<30 { for t in Target.allCases { _ = vpn.record(ping: burst(Double(i), i < 20 ? [4, 4, 4, 4] : []), t, at: t0 + Double(i) + 1) } }
expect(gatewayHealth(vpn.state.snapshot) == .down, "pings stop")
vpn.record(dns: healthy().dns!, http: healthy().http!, startedAt: t0 + 19, at: t0 + 30)
expect(gatewayHealth(vpn.state.snapshot) == .down, "a web check from before the outage proves nothing")
vpn.record(dns: healthy().dns!, http: healthy().http!, startedAt: t0 + 25, at: t0 + 31)
expect(gatewayHealth(vpn.state.snapshot) == .filtered && diagnose(vpn.state.snapshot).allSatisfy { $0.level == .info }, "a later one does")
_ = vpn.record(ping: burst(40, [4, 4, 4, 4]), .gateway, at: t0 + 41)
expect(vpn.state.events.last!.text.hasPrefix("Router answers again"), "and the return is still logged")

// Sleep: old results are dropped and the time asleep is not called an outage.
var nap = Recorder()
nap.record(link: up, at: t0); nap.record(ip: healthy().ip!, at: t0)
for i in 0..<5 { _ = nap.record(ping: burst(Double(i), i < 3 ? [4] : [], sent: 1), .gateway, at: t0 + Double(i) + 1) }
expect(nap.record(link: up, at: t0 + 30_000) && nap.state.snapshot.gateway == nil, "waking up starts afresh")
_ = nap.record(ping: burst(30_001, [4, 4, 4, 4]), .gateway, at: t0 + 30_002)
expect(!nap.state.events.contains { $0.text.contains("answers again") }, "no 8-hour outage in the log")
expect(nap.record(link: up, at: t0 - 3600) && nap.state.linkHistory.count == 1, "a clock set back starts afresh")

// Frequent small events don't push out the rare important ones.
var busy = Recorder()
busy.log(.bad, "Disconnected", at: t0)
for i in 0..<2000 { busy.log(.warn, "lost 1 of 4", at: t0 + Double(i), minor: true) }
expect(busy.state.events.first!.text == "Disconnected" && busy.state.events.count == Recorder.keepEvents && busy.state.logged == 2001, "the log keeps what matters")

// MARK: The real Monitor on a fake network

final class FakeNetwork: @unchecked Sendable {
    private let lock = NSLock(), start = Date()
    private var _seen: [(at: Double, title: String)] = []
    var now: Double { Date().timeIntervalSince(start) }
    var seen: [(at: Double, title: String)] { lock.lock(); defer { lock.unlock() }; return _seen }
    func note(_ t: String) { lock.lock(); if _seen.last?.title != t { _seen.append((now, t)) }; lock.unlock() }
}
/// Plays a scenario and returns every problem or warning that was on screen, in order.
func play(_ seconds: Double, _ probes: (FakeNetwork) -> Probes) -> [(at: Double, title: String)] {
    let net = FakeNetwork(), monitor = Monitor(probes(net))
    monitor.start()
    while net.now < seconds {
        let s = monitor.state.0.snapshot, f = diagnose(s).filter { $0.level != .info }.map(\.text)
        net.note(f.isEmpty ? (fullyMeasured(s) ? "healthy" : "measuring") : f.joined(separator: " | "))
        usleep(50_000)
    }
    return net.seen
}
func quickBurst(_ ok: Bool) -> PingSample { let t = Date(); usleep(ok ? 600_000 : 900_000); return PingSample(start: t, sent: 4, rtts: ok ? [4, 4, 5, 4] : []) }

let reconnect = play(16) { net in
    // Wi-Fi off from 4 to 7 s, address 2 s after that, and lookups that hang while there is no network.
    let online = { net.now < 4 || net.now > 9 }
    return Probes(link: { (4..<7).contains(net.now) ? .off("en0") : up }, ip: { _ in online() ? healthy().ip! : IPInfo() },
                  burst: { _, _ in quickBurst(online()) }, dns: { _ in if !online() { sleep(3); return noDNS }; return healthy().dns! },
                  http: { online() ? healthy().http! : noWeb }, scan: { ScanInfo() })
}
expect(reconnect.last?.title == "healthy" && reconnect.allSatisfy { ["healthy", "measuring"].contains($0.title) || $0.title.hasPrefix("Wi-Fi is off") }, "a normal reconnect raises no false alarm: \(reconnect)")

let moved = play(16) { net in
    // At 4 s the Mac lands on another network without a visible disconnect, and that one is dead.
    let ok = { net.now < 4 }
    return Probes(link: { up }, ip: { _ in ok() ? healthy().ip! : otherIP }, burst: { _, _ in quickBurst(ok()) },
                  dns: { _ in if !ok() { sleep(4); return noDNS }; return healthy().dns! }, http: { ok() ? healthy().http! : noWeb }, scan: { ScanInfo() })
}
expect(moved.last?.title.contains("(198.51.100.1) is not answering") == true && !moved.contains { $0.at > 8 && $0.title == "healthy" }, "a dead new network is never called healthy: \(moved)")

// MARK: Drawing

func live(_ s: Snapshot, seconds: Int = 90) -> LiveState {
    var l = LiveState(); l.snapshot = s
    for i in 0..<seconds {
        l.linkHistory.append(LinkSample(date: t0 + Double(i), link: s.link?.info.map { var x = $0; x.rssi += (i / 7) % 6; return x }))
        l.gatewayHistory.append(burst(Double(i), s.gateway?.received == 0 ? [] : [s.gateway?.avg ?? 4]))
        l.internetHistory.append(burst(Double(i), i % 30 == 0 || s.internet?.received == 0 ? [] : [(s.internet?.avg ?? 9) + Double(i % 5)]))
        l.events.append(Event(date: t0 + Double(i), level: .warn, text: "Event \(i) " + String(repeating: "long ", count: 40)))
    }
    return l
}
func screen(_ l: LiveState, _ w: Int, _ h: Int, _ tab: Tab = .overview, scroll: Int = 0) -> (String, ViewState) {
    var v = ViewState(); v.tab = tab; v.scroll[tab.rawValue] = scroll
    let c = render(l, &v, w, h, t0 + 90)
    return ((0..<h).map { c.text($0) }.joined(separator: "\n"), v)
}
let everythingWrong = with {
    link(&$0) { $0.rssi = -78; $0.noise = -90; $0.band = .ghz2; $0.channel = 6; $0.security = 0; $0.txRate = 6; $0.ssid = String(repeating: "W", count: 32) }
    $0.ip!.defaultInterface = "utun4"; $0.ip!.dnsServers = ["2001:db8:1234:5678:9abc:def0:1234:5678"]
    $0.gateway = stats(80, lost: 9); $0.internet = stats(12_345, lost: 9)
    $0.dns = DNSInfo(resolves: true, uncachedMs: 4000, servers: ["2001:db8:1234:5678:9abc:def0:1234:5678", "192.0.2.9", "192.0.2.8", "192.0.2.7"].map { DNSServerResult(server: $0, ok: false, ms: 0) })
    $0.scan = ScanInfo(channels: (1...60).map { ChannelUse(band: $0 < 14 ? .ghz2 : .ghz5, channel: $0, rssis: Array(repeating: -50, count: $0)) })
}
let scenes: [(String, Snapshot)] = [
    ("nothing yet", Snapshot()), ("healthy", healthy()), ("everything wrong", everythingWrong),
    ("Wi-Fi off", with { $0.link = .off("en0") }), ("no interface", with { $0.link = .noInterface; $0.ip = nil }),
    ("router dies", with { $0.gateway = dead; $0.internet = dead; $0.http = noWeb; $0.dns = noDNS }),
    ("ISP down", with { $0.internet = dead; $0.http = noWeb; $0.dns = noDNS }),
]
for (name, s) in scenes {
    for tab in Tab.allCases {
        for (w, h) in [(1, 1), (20, 5), (71, 24), (72, 24), (80, 24), (81, 25), (100, 30), (132, 43), (300, 90)] {
            for scroll in [0, 3, 9999, -5] {
                let (text, v) = screen(live(s), w, h, tab, scroll: scroll)
                let lines = text.components(separatedBy: "\n")
                expect(lines.count == h && lines.allSatisfy { $0.count == w }, "\(name) \(tab) \(w)x\(h) has the right size")
                if w >= minWidth && h >= minHeight {
                    expect(v.scroll[tab.rawValue] >= 0 && v.scroll[tab.rawValue] < 9999, "\(name) \(tab) \(w)x\(h) clamps scrolling")
                    expect(lines[1].hasPrefix("╭") && lines[1].hasSuffix("╮") && lines[h - 2].hasPrefix("╰") && lines[h - 2].hasSuffix("╯"), "\(name) \(tab) \(w)x\(h) keeps its frame")
                }
            }
        }
    }
}
expect(screen(live(healthy()), 80, 24).0.contains("✓ healthy"), "healthy title")
expect(screen(live(Snapshot()), 80, 24).0.contains("measuring…"), "not called healthy before it is measured")
expect(screen(live(scenes[6].1), 80, 24).0.contains("✗ 1 problem "), "problem count")
let small = screen(live(everythingWrong), 80, 24).0
expect(small.contains("DNS  "), "the DNS row fits at 80x24")
expect(screen(live(with { $0.dns!.servers = [DNSServerResult(server: "2001:4860:4860:0:0:0:0:8888", ok: true, ms: 112)] }), 80, 34).0.contains("✓ 112 ms  2001:4860"), "a long DNS address doesn't hide the result")
expect(screen(live(with { $0.gateway = stats(12, lost: 5); $0.internet = stats(12, lost: 5) }), 72, 24).0.contains("12.5% loss"), "loss is readable at the minimum width")
expect(screen(live(with { $0.ip!.router = nil; $0.gateway = nil; $0.internet = nil }), 80, 24).0.contains("no IPv4 router"), "no endless measuring without a router")
let ispDown = screen(live(with { $0.gateway = stats(1); $0.internet = dead }), 80, 24).0.components(separatedBy: "\n")
let plot = ispDown.firstIndex { $0.contains("Latency") }!
expect(ispDown[plot + 1].contains("×××") && !ispDown[plot + 4].contains("×") && ispDown[plot + 4].contains("⠤⠤⠤"), "internet loss doesn't hide the router's line: \(ispDown[(plot + 1)...(plot + 4)])")
do {
    var v = ViewState(); let c = render(live(healthy()), &v, 80, 24, t0 + 90)
    let row = (0..<24).first { c.text($0).contains("━ Internet") }!
    expect(c.ansi(row, color: false).contains("\u{1B}[0;2m━") && !c.ansi(row, color: false).contains("35"), "the internet line differs from the router's without colour")
}
expect(wrap("aa bb cc", 5) == ["aa bb", "cc"] && wrap("abcdefgh", 3) == ["abc", "def", "gh"] && wrap("", 5).isEmpty, "word wrap")

if CommandLine.arguments.contains("--show") {
    for (name, s) in scenes where name != "no interface" { print("\n### \(name)\n" + screen(live(s), 90, 30).0) }
}
print(failures == 0 ? "all \(checks) checks passed" : "\(failures) of \(checks) checks failed")
exit(failures == 0 ? 0 : 1)
