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
let limited = PingStats([burst(0, Array(repeating: 4, count: 80) + Array(repeating: 30, count: 20), sent: 240)])
diagnosis("router limits ping", with { $0.gateway = limited; $0.gatewayDropouts = 6 }, [])
expect(gatewayHealth(with { $0.gateway = limited; $0.internet = shaky }) == .sluggish, "no packet is lost behind the router, so it isn't the Wi-Fi")
expect(gatewayHealth(with { $0.gateway = dead }) == .filtered && gatewayHealth(with { $0.gateway = limited; $0.internet = nil }) == .poor, "silent router with a clean internet, and nothing to compare with")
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

diagnosis("broken IPv6", with { $0.ipv6 = .broken }, [(.warn, "offers IPv6, but it doesn't work")])
diagnosis("working IPv6", with { $0.ipv6 = .works(12) }, [])
diagnosis("large packets vanish", with { $0.mtu = MTUInfo(interface: "en0", link: 1500, path: 1420, silent: true) }, [(.warn, "Packets over 1420 bytes vanish")])
diagnosis("large packets vanish in the VPN", with { $0.ip!.defaultInterface = "utun4"; $0.mtu = MTUInfo(interface: "utun4", link: 1420, path: 1280, silent: true) },
          [(.warn, "utun4"), (.warn, "MTU setting of the VPN")])
diagnosis("smaller packets, properly reported", with { $0.mtu = MTUInfo(interface: "en0", link: 1500, path: 1492, silent: false) }, [])
diagnosis("ISP down hides both", with { $0.internet = dead; $0.http = noWeb; $0.dns = noDNS; $0.ipv6 = .broken }, [(.bad, "problem is upstream")])

// MARK: Network names

let named = ChannelUse(band: .ghz5, channel: 44, networks: [.init(name: "Guest", rssi: -52), .init(name: nil, rssi: -60), .init(name: "Home", rssi: -48), .init(name: "Guest", rssi: -70)])
expect(named.nameList == "Home -48 · Guest -52 · 1 without a name", "names, strongest first and once each: \(named.nameList)")
expect(ScanInfo(channels: [named]).hasNames && !ScanInfo(channels: [ChannelUse(band: .ghz5, channel: 1, rssis: [-50])]).hasNames, "whether a scan has names")
expect(askHelper(.names, in: "/nowhere") == Names(access: .unavailable), "no helper, no names")
expect(visibleName("Home") == "Home" && visibleName("") == nil && visibleName("  ") == nil && visibleName(nil) == nil && visibleName("a\u{1B}[2Jb")?.contains("\u{1B}") == false, "names fit for the screen")
let grouped = byChannel([Heard(band: 2, channel: 44, rssi: -50, name: "A"), Heard(band: 1, channel: 6, rssi: -60, name: nil), Heard(band: 2, channel: 44, rssi: -70, name: "B"), Heard(band: 3, channel: 44, rssi: -80, name: nil)])
expect(grouped.map(\.channel) == [6, 44, 44] && grouped.map(\.band) == [.ghz2, .ghz5, .ghz6] && grouped[1].nameList == "A -50 · B -70", "a scan by channel")
let report = Names(access: .allowed, own: "Home", networks: [Heard(band: 2, channel: 44, rssi: -50, name: "Home")])
expect((try? JSONDecoder().decode(Names.self, from: JSONEncoder().encode(report))) == report, "the helper's report survives the trip")
do {
    var r = Recorder()
    r.record(names: Names(access: .notAsked), at: Date())
    expect(r.state.names == .notAsked && r.state.events.isEmpty, "looking at the permission isn't news")
    r.setAsking(); r.record(names: Names(access: .notAsked), at: Date())
    expect(r.state.asking, "a routine look doesn't end the question")
    r.record(names: Names(access: .refused), answered: true, at: Date())
    expect(!r.state.asking && r.state.events.last?.text == "Network names stay hidden", "a refusal")
    r.setAsking(); r.record(names: Names(access: .allowed, own: "Home"), answered: true, at: Date())
    expect(!r.state.asking && r.state.ownName == "Home" && r.state.events.last?.level == .ok, "permission given")
}
do {
    let lock = NSLock(); var answer = NameAccess.notAsked, questions = 0, scans: [Bool] = []
    func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    let m = Monitor(Probes(link: { .noInterface }, scan: { withNames in locked { scans.append(withNames) }; return ScanInfo(channels: withNames ? [named] : []) },
                           names: { locked { Names(access: answer) } }, ask: { _ in usleep(200_000); locked { questions += 1; answer = .allowed } }))
    m.askForNames()
    expect(locked { questions } == 0 && !m.state.0.asking, "nothing to ask before the permission is known")
    m.scan(); usleep(200_000)
    expect(locked { scans } == [false] && m.state.0.names == .notAsked, "a scan without permission finds out about it")
    m.askForNames(); m.askForNames(); usleep(600_000)
    expect(locked { questions } == 1 && locked { scans } == [false, true] && m.state.0.snapshot.scan?.hasNames == true, "one question, then a scan with names")
    m.askForNames(); usleep(300_000)
    expect(locked { questions } == 1, "no question when names are allowed")
    locked { answer = .refused }
    m.scan(); usleep(200_000)
    expect(locked { scans } == [false, true, true] && m.state.0.names == .allowed, "still allowed as long as names come in")
}

// MARK: Access points

let table = parseNeighbours("""
? (192.0.2.1) at 0:11:22:33:44:50 on en0 ifscope [ethernet]
? (192.0.2.7) at (incomplete) on en0 ifscope [ethernet]
router.example (192.0.2.9) at 0:11:22:33:45:10 on en0 ifscope [ethernet]
? (192.0.2.20) at a0:b1:c2:0:0:5 on en0 ifscope [ethernet]
? (224.0.0.251) at 1:0:5e:0:0:fb on en0 ifscope permanent [ethernet]
""")
expect(table.map(\.ip) == ["192.0.2.1", "192.0.2.9", "192.0.2.20"], "the neighbour table: \(table.map(\.ip))")
expect(parseMAC("0:11:22:33:44:5f") == [0, 0x11, 0x22, 0x33, 0x44, 0x5F] && parseMAC("0:11:22:33:44") == nil && parseMAC("0:11:22:33:44:zz") == nil && parseMAC("0:11:22:33:44:155") == nil, "hardware addresses")
func ip(_ bssid: String, _ n: [Neighbour] = table) -> String? { identify(bssid, among: n).ipText }
expect(ip("00:11:22:33:44:50") == "192.0.2.1" && ip("0:11:22:33:44:52") == "~192.0.2.1", "the same and a similar address")
expect(ip("02:11:22:33:44:51") == "~192.0.2.1" && ip("04:11:22:33:44:51") == nil, "an extra network on the same radio, and another maker")
expect(ip("00:11:22:33:45:0e") == "~192.0.2.9" && ip("00:11:22:33:46:50") == nil, "the nearest, and none that is close enough")
expect(ip("00:11:22:33:44:54", [Neighbour(ip: "192.0.2.2", mac: [0, 17, 34, 51, 68, 0x50]), Neighbour(ip: "192.0.2.3", mac: [0, 17, 34, 51, 68, 0x58])]) == nil, "no guess between two equally close ones")
expect(identify("0:11:22:33:44:52", among: []).bssid == "00:11:22:33:44:52" && identify("junk\u{1B}[2J", among: table).ip == nil && !identify("junk\u{1B}[2J", among: table).bssid.contains("\u{1B}"), "written the usual way, and safe for the screen")

func heardAP(_ band: Band, _ channel: Int, _ rssi: Int, _ last: String, mine: Bool = false) -> HeardAP { HeardAP(ap: identify("00:11:22:33:" + last, among: table), band: band, channel: channel, rssi: rssi, mine: mine) }
let far = heardAP(.ghz5, 36, -74, "44:51", mine: true), nearer5 = heardAP(.ghz5, 100, -50, "45:11"), nearer2 = heardAP(.ghz2, 6, -45, "45:12")
let seen = accessPoints(Names(access: .allowed, own: "Home", ownBSSID: "0:11:22:33:44:51", networks: [
    Heard(band: 2, channel: 36, rssi: -74, name: "Home", bssid: "00:11:22:33:44:51"), Heard(band: 2, channel: 100, rssi: -50, name: "Home", bssid: "0:11:22:33:45:11"),
    Heard(band: 2, channel: 100, rssi: -40, name: "Other", bssid: "0:11:22:33:45:13"), Heard(band: 1, channel: 1, rssi: -40, name: nil, bssid: nil)]), table)
expect(seen == [nearer5, far], "only our own network, strongest first, and which one is ours")
expect(nearerAP([nearer2, nearer5, far])?.nearer == nearer5, "a nearer access point on the same band")
expect(nearerAP([nearer2, far]) == nil, "louder on 2.4 GHz only is no reason to move")
expect(nearerAP([nearer5, heardAP(.ghz5, 36, -60, "44:51", mine: true)]) == nil && nearerAP([heardAP(.ghz5, 100, -66, "45:11"), far]) == nil, "not when ours is fine, or the other hardly better")
expect(nearerAP([nearer5]) == nil && nearerAP([]) == nil, "not when we don't know which one is ours")
func distant(_ now: String?) -> Snapshot { with { $0.ap = now.map { identify($0, among: table) }; $0.scan = ScanInfo(channels: [], accessPoints: [nearer5, far], link: $0.link!.info) } }
diagnosis("a nearer access point", distant("0:11:22:33:44:51"), [(.warn, "while ~192.0.2.9 of the same network is much stronger (-50 dBm, channel 100)")])
diagnosis("already switched since the scan", distant("0:11:22:33:45:11"), [])
do {
    var r = Recorder()
    func at(_ bssid: String?) { r.record(names: Names(access: .allowed, own: "Home", ownBSSID: bssid), neighbours: table, at: Date()) }
    at("0:11:22:33:44:51"); at("0:11:22:33:44:51")
    expect(r.state.snapshot.ap?.ip == "192.0.2.1" && r.state.events.isEmpty, "the access point is known")
    at("0:11:22:33:45:11")
    expect(r.state.events.last?.text == "Switched to another access point: ~192.0.2.9, was ~192.0.2.1", "a switch is logged: \(r.state.events.last?.text ?? "nothing")")
    at(nil)
    expect(r.state.snapshot.ap == nil && r.state.events.count == 1, "nothing is left when it can't be read")
}

// MARK: Largest packet

func path(_ limit: Int, reports: Bool, hint: Bool = true) -> (Int) -> LargePing { { $0 <= limit ? .answered : (reports ? .tooBig(hint ? limit : nil) : .lost) } }
func mtu(_ link: Int, _ send: @escaping (Int) -> LargePing) -> String { findMTU(link: link, send: send).map { "\($0.path) \($0.silent)" } ?? "none" }
expect(mtu(1500, path(1500, reports: true)) == "1500 false", "nothing in the way")
expect(mtu(9000, path(1500, reports: false)) == "1500 false", "jumbo frames locally don't matter on the internet")
expect(mtu(1500, path(1492, reports: true)) == "1492 false" && mtu(1500, path(1492, reports: true, hint: false)) == "1492 false", "PPPoE, with and without the limit in the message")
expect(mtu(1500, path(1420, reports: false)) == "1420 true" && mtu(1500, path(1415, reports: false)) == "1400 true", "vanishing packets")
expect(mtu(1500, path(0, reports: false)) == "none", "no verdict without any reply")
expect(parseLargePing("1480 bytes from 1.1.1.1: icmp_seq=0 ttl=57 time=9.1 ms") == .answered && parseLargePing("556 bytes from 192.0.2.1: frag needed and DF set (MTU 1492)") == .tooBig(1492)
    && parseLargePing("ping: sendto: Message too long") == .tooBig(nil) && parseLargePing("Request timeout for icmp_seq 0") == .lost, "ping output for large packets")

// MARK: IPv6 connections, against this Mac itself

do {
    let server = socket(AF_INET6, SOCK_STREAM, 0)
    var sa = sockaddr_in6(), length = socklen_t(MemoryLayout<sockaddr_in6>.size)
    sa.sin6_len = UInt8(length); sa.sin6_family = sa_family_t(AF_INET6); inet_pton(AF_INET6, "::1", &sa.sin6_addr)
    let bound = withUnsafeMutablePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(server, $0, length) == 0 && listen(server, 1) == 0 && getsockname(server, $0, &length) == 0 } }
    let port = UInt16(bigEndian: sa.sin6_port)
    expect(bound && connectTime("::1", port: port, via: "lo0", timeout: 1000) != nil, "a working IPv6 connection")
    close(server)
    expect(connectTime("::1", port: port, via: "lo0", timeout: 1000) == nil, "a refused one")
    expect(connectTime("::1", port: port, via: "nope0", timeout: 1000) == nil && connectTime("nonsense", port: 1, via: "lo0", timeout: 100) == nil, "bad input")
}
expect(interfaceInfo("lo0").mtu != nil && !interfaceInfo("lo0").publicIPv6, "interface details")

// MARK: Where routers are

let amsterdam = Place(city: "Amsterdam", country: "NL", lat: 52.37, lon: 4.90)
let london = Place(city: "London", country: "GB", lat: 51.51, lon: -0.13), munich = Place(city: "Munich", country: "DE", lat: 48.14, lon: 11.58)
for (name, city) in [("ae-7.r22.nwrknj03.us.bb.gin.ntt.net", "Newark"), ("ae-1.r26.sttlwa01.us.bb.gin.ntt.net", "Seattle"), ("ae-1.a00.saplbr02.br.bb.gin.ntt.net", "Sao Paulo"),
                     ("lag-21-0.ear7.ams1.neo.colt.net", "Amsterdam"), ("ae1.3505.edge9.sanjose1.net.lumen.tech", "San Jose"), ("et-1-1-0-0-cpt1-ir1.net.tenet.ac.za", "Cape Town"),
                     ("adm-bb3-link.ip.twelve99.net", "Amsterdam"), ("be2434.ccr41.par01.atlas.cogentco.com", "Paris")] {
    expect(cityInName(name)?.city == city, "\(name) is in \(city), got \(cityInName(name)?.city ?? "nothing")")
}
for name in ["www.paris.com", "192-0-2-55.fixed.example.net", "ae0.core1.example.com", "localhost", "", "...", "ftp.jaist.ac.jp"] { expect(cityInName(name) == nil, "\(name) says nothing about a city") }
expect(countryOfName("a.b.co.uk") == "GB" && countryOfName("x.registro.br") == "BR" && countryOfName("a.example.net") == nil, "country from a name")
expect(choosePlace(name: "ae-7.r22.nwrknj03.us.bb.gin.ntt.net", ripe: (munich, 60), ms: 194, home: amsterdam)?.city == "Newark", "the name beats RIPE")
expect(choosePlace(name: "syd1.example.net", ripe: (london, 60), ms: 12, home: amsterdam)?.city == "London", "Sydney can't answer in 12 ms")
expect(choosePlace(name: nil, ripe: (munich, 20), ms: 200, home: amsterdam) == nil, "a weak guess is dropped")
expect(choosePlace(name: "x.core1.registro.br", ripe: (munich, 32), ms: 203, home: amsterdam).map { $0.city == "Sao Paulo" && $0.approximate } == true, "the country decides when RIPE contradicts it")
let london80 = Data(#"{"location":{"cityNameAscii":"London","countryCodeAlpha2":"GB","latitude":51.5,"longitude":-0.12,"score":80.5}}"#.utf8)
expect(parseIPmap(london80)?.place.city == "London" && parseIPmap(london80)?.score == 80.5 && parseIPmap(Data("{}".utf8)) == nil && parseIPmap(Data("<html>".utf8)) == nil, "RIPE's answer")
expect(abs(kilometres(amsterdam, london) - 358) < 5, "distance")
expect(parseZonePosition("+5222+00454").map { abs($0.lat - 52.367) < 0.01 && abs($0.lon - 4.9) < 0.01 } == true && parseZonePosition("-3352+15113").map { $0.lat < -33.8 && $0.lon > 151 } == true
    && parseZonePosition("+404251-0740023").map { abs($0.lon + 74.006) < 0.01 } == true && parseZonePosition("x") == nil, "time zone positions")
expect(homePlace("Europe/Amsterdam")?.country == "NL" && homePlace("Nowhere/At_All") == nil, "home from the time zone")
expect(["10.0.0.1", "100.64.0.1", "172.20.1.1", "192.168.1.1", "169.254.1.1", "junk"].allSatisfy(isPrivateAddress) && !["100.128.0.1", "172.32.0.1", "8.8.8.8"].contains(where: isPrivateAddress), "private addresses")

// MARK: Traces

expect(parseHop(" 7  198.51.100.1  81.2 ms  80.9 ms") == Hop(n: 7, address: "198.51.100.1", ms: 80.9) && parseHop(" 3  * *") == Hop(n: 3) && parseHop(" 4  * 198.51.100.2  9.5 ms")?.ms == 9.5, "traceroute lines")
expect(parseHop("    198.51.100.9  81.2 ms") == nil && parseHop("traceroute to x (198.51.100.1), 30 hops max") == nil && parseHop("") == nil, "other lines are skipped")
expect(validHost(" WWW.Example.com ") == "www.example.com" && ["", "-I", "a b", "x;ls", "a/b", String(repeating: "a", count: 300)].allSatisfy { validHost($0) == nil }, "host names")

let tokyo = Place(city: "Tokyo", country: "JP", lat: 35.68, lon: 139.69), newark = Place(city: "Newark", country: "US", lat: 40.74, lon: -74.17), seattle = Place(city: "Seattle", country: "US", lat: 47.61, lon: -122.33)
func route(_ hops: [(Double?, Place?)], _ status: Trace.Status = .reached) -> Trace {
    Trace(destination: destinations[0], home: amsterdam, hops: hops.enumerated().map { Hop(n: $0.offset + 1, address: $0.element.0 == nil ? nil : "198.51.100.\($0.offset)", ms: $0.element.0, place: $0.element.1) }, status: status)
}
let toJapan = route([(3, nil), (10, amsterdam), (14, london), (198, newark), (151, seattle), (nil, nil), (244, tokyo), (256, tokyo)])
expect(toJapan.floors == [3, 10, 14, 151, 151, nil, 244, 256], "a slow router doesn't count against the route: \(toJapan.floors)")
expect(toJapan.stops.map(\.city) == ["Amsterdam", "London", "Newark", "Seattle", "Tokyo"], "stops: \(toJapan.stops.map(\.city))")
expect(toJapan.summary.contains("+137 ms, from hop 3 to hop 5 (London to Seattle") && toJapan.summary.contains("fits the distance"), "a tunnel is judged as a whole: \(toJapan.summary)")
expect(route([(3, nil), (12, amsterdam), (150, london), (151, london)]).summary.contains("more than the distance explains"), "a delay without distance")
expect(!route([(3, nil), (5, amsterdam)]).summary.contains("biggest"), "a short route has no biggest step")
expect(route([(3, nil), (12, amsterdam)], .stopped).summary.hasPrefix("Nothing answers after hop 2"), "an unfinished route")
expect(route([(nil, nil)], .stopped).summary.hasPrefix("No router answered"), "a dead network")
var guess = tokyo; guess.approximate = true
expect(route([(244, tokyo), (246, guess)]).stops.count == 2 && route([(244, guess)]).stops.last?.approximate == true, "a country-only guess is used only when there is nothing better")
expect(abs(greatCircle(seattle, tokyo).map(\.lat).max()! - 54) < 4 && greatCircle(tokyo, tokyo).count == 2, "routes curve over the globe")
expect(destinations.allSatisfy { validHost($0.host) == $0.host && $0.place != nil }, "built-in destinations")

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
expect(keys("q\t\u{3}\u{1A}\r\u{7F}") == [.char("q"), .tab, .interrupt, .suspend, .enter, .backspace], "plain keys")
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
                  http: { online() ? healthy().http! : noWeb }, ipv6: { _ in .notOffered }, mtu: { _ in nil }, scan: { _ in ScanInfo() }, names: { Names(access: .unavailable) })
}
expect(reconnect.last?.title == "healthy" && reconnect.allSatisfy { ["healthy", "measuring"].contains($0.title) || $0.title.hasPrefix("Wi-Fi is off") }, "a normal reconnect raises no false alarm: \(reconnect)")

let moved = play(16) { net in
    // At 4 s the Mac lands on another network without a visible disconnect, and that one is dead.
    let ok = { net.now < 4 }
    return Probes(link: { up }, ip: { _ in ok() ? healthy().ip! : otherIP }, burst: { _, _ in quickBurst(ok()) },
                  dns: { _ in if !ok() { sleep(4); return noDNS }; return healthy().dns! }, http: { ok() ? healthy().http! : noWeb }, ipv6: { _ in .notOffered }, mtu: { _ in nil }, scan: { _ in ScanInfo() }, names: { Names(access: .unavailable) })
}
expect(moved.last?.title.contains("(198.51.100.1) is not answering") == true && !moved.contains { $0.at > 8 && $0.title == "healthy" }, "a dead new network is never called healthy: \(moved)")

// MARK: Walk

let ours = heardAP(.ghz5, 36, -52, "44:51", mine: true), faint = heardAP(.ghz5, 36, -82, "44:51", mine: true)
expect(identify("02:22:44:10:20:30", among: [Neighbour(ip: "192.0.2.4", mac: [0, 0x22, 0x44, 0x0f, 0x20, 0x30])]).ipText == "~192.0.2.4", "radios counted in the fourth byte")
expect(identify("02:22:44:40:20:30", among: [Neighbour(ip: "192.0.2.4", mac: [0, 0x22, 0x44, 0x0f, 0x20, 0x30])]).ip == nil, "but not another device of the same maker")
expect(Walk.verdict(.init(rssi: -52, list: [ours])).level == .ok && Walk.verdict(.init(rssi: nil, list: [])).text == "no connection", "a good room, and no connection")
expect(Walk.verdict(.init(rssi: -74, list: [nearer5, far])).text == "should be on ~192.0.2.9 (-50 dBm)", "holding on to a distant access point")
expect(Walk.verdict(.init(rssi: -82, list: [faint])) == (.bad, "no access point is close enough"), "a room without coverage")
do {
    var r = Recorder()
    let weak = with { link(&$0) { $0.rssi = -74 } }.link!
    func scan(_ start: Double, _ list: [HeardAP]) {
        r.startScan(quiet: true, at: t0 + start)
        r.record(scan: ScanInfo(date: t0 + start + 2, accessPoints: list), quiet: true, at: t0 + start + 2)
    }
    r.mark("nowhere", at: t0)
    expect(r.state.walk == nil, "no room without a walk")
    r.startWalk(at: t0)
    for i in 0..<60 { r.record(link: i < 30 ? up : weak, at: t0 + Double(i)) }
    r.mark("  Kitchen\u{1B}[2J ", at: t0 + 1); r.mark("   ", at: t0 + 1)
    scan(0.5, [ours])
    expect(r.state.walk!.places.count == 1 && r.state.walk!.places[0].result == nil && !r.state.walk!.places[0].name.contains("\u{1B}"), "a scan that began before the room was marked doesn't count")
    scan(13, [ours])
    expect(r.state.walk!.places[0].result?.list == [ours], "the next one does")
    r.mark("Attic", at: t0 + 32)
    scan(33, [])
    expect(r.state.walk!.places[1].result == nil && r.state.walk!.list == [ours], "a failed scan is skipped")
    scan(46, [nearer5, far])
    expect(r.state.walk!.places[1].result?.rssi == -74, "the signal while standing there: \(String(describing: r.state.walk!.places[1].result?.rssi))")
    r.mark("Garden", at: t0 + 59)
    r.endWalk(at: t0 + 60); r.endWalk(at: t0 + 61)
    let c = r.state.walk!.conclusion
    expect(c.hasPrefix("2 places measured.") && c.contains("held on to a distant access point in: Attic.") && !c.contains("Garden"), "conclusion: \(c)")
    expect(r.state.events.filter { $0.text.contains("scan") }.isEmpty && r.state.events.filter { $0.text.hasPrefix("Walk: ") }.count == 1, "a walk logs its result, not its scans")
    scan(70, [ours])
    expect(r.state.walk!.list == [nearer5, far], "a scan after the walk doesn't change it")
    var none = Walk(started: t0); none.ended = t0
    expect(none.conclusion.hasPrefix("No places were measured"), "nothing measured")
}
do {
    let lock = NSLock(); var scans = 0
    func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }
    var answer = NameAccess.refused
    var probes = Probes(link: { up }, scan: { _ in locked { scans += 1 }; return ScanInfo(channels: [ChannelUse(band: .ghz5, channel: 36, rssis: [-52])], accessPoints: [ours]) },
                        names: { locked { Names(access: answer) } })
    probes.neighbours = { _ in [] }; probes.walkPause = 0.05
    let m = Monitor(probes)
    m.scan(); usleep(200_000); m.toggleWalk()
    expect(m.state.0.walk == nil, "a walk needs the permission")
    locked { answer = .allowed }
    m.scan(); usleep(200_000)
    let before = locked { scans }
    m.toggleWalk(); usleep(100_000); m.mark("Hall"); usleep(400_000)
    expect(locked { scans } > before + 2 && m.state.0.walk?.places.first?.result != nil, "a walk keeps scanning")
    m.toggleWalk(); usleep(200_000)
    let after = locked { scans }
    usleep(300_000)
    expect(locked { scans } == after && m.state.0.walk?.active == false, "and stops")
}

// MARK: Drawing

func live(_ s: Snapshot, seconds: Int = 90) -> LiveState {
    var l = LiveState(); l.snapshot = s; l.trace = toJapan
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
func walking(_ list: [HeardAP], ended: Bool = false) -> LiveState {
    var weak = distant("0:11:22:33:44:51"); link(&weak) { $0.rssi = -74 }
    var l = live(weak); l.names = .allowed
    var w = Walk(started: t0 + 10); w.list = list
    for a in list { w.heard[a.ap.bssid] = [0, 13, 26].map { .init(date: t0 + 20 + $0, rssi: a.rssi) } }
    w.places = [.init(name: "Kitchen", since: t0 + 12, result: .init(rssi: -52, list: [ours])), .init(name: "Attic", since: t0 + 60, result: nil)]
    if ended { w.ended = t0 + 85 }
    l.walk = w; return l
}
for (w, h) in [(1, 1), (72, 24), (80, 24), (100, 30), (300, 90)] { for list in [[], [nearer5, far]] { for ended in [false, true] { for typed in [nil, "", String(repeating: "x", count: 80)] {
    var v = ViewState(); v.tab = .walk; v.input = typed
    let c = render(walking(list, ended: ended), &v, w, h, t0 + 90), lines = (0..<h).map { c.text($0) }
    expect(lines.count == h && lines.allSatisfy { $0.count == w }, "walk \(w)x\(h) has the right size")
    if w > 1 { expect(lines[1].hasPrefix("╭") && lines[h - 2].hasSuffix("╯"), "walk \(w)x\(h) keeps its frame") }
} } } }
do {
    let on = screen(walking([nearer5, far]), 100, 30, .walk).0
    expect(on.contains("Your Mac holds on: ~192.0.2.9 is") && on.contains("measuring, stay here") && on.contains("✓ Kitchen") && on.contains("← you") && on.contains("m measure a room"), "during a walk")
    let off = screen(walking([nearer5, far], ended: true), 100, 30, .walk).0
    expect(off.contains("1 place measured. The signal is fine") && off.contains("not measured") && off.contains("w start"), "after it")
    var l = walking([nearer5, far]); l.snapshot.ap = nearer5.ap
    expect(!screen(l, 100, 30, .walk).0.contains("holds on"), "a switch shows before the next scan")
    l = live(healthy()); l.names = .notAsked
    expect(screen(l, 80, 24, .walk).0.contains("Press p to ask"), "a walk needs the permission too")
    for w in [72, 80, 100] {
        let title = screen(live(everythingWrong), w, 24, .walk).0.components(separatedBy: "\n")[0]
        expect(title.contains(" 5 Walk ") && title.contains("problems") && title.contains("wifi-doctor") == (w == 100), "the title bar fits at \(w): \(title)")
    }
}
expect(screen(live(healthy()), 80, 24).0.contains("✓ healthy"), "healthy title")
expect(screen(live(Snapshot()), 80, 24).0.contains("measuring…"), "not called healthy before it is measured")
expect(screen(live(scenes[6].1), 80, 24).0.contains("✗ 1 problem "), "problem count")
let small = screen(live(everythingWrong), 80, 24).0
func mapScreen(_ t: Trace?, zoom: Bool? = nil, input: String? = nil, _ w: Int = 80, _ h: Int = 24) -> String {
    var l = live(healthy()); l.trace = t
    var v = ViewState(); v.tab = .map; v.zoom = zoom; v.input = input
    let c = render(l, &v, w, h, t0 + 90)
    return (0..<h).map { c.text($0) }.joined(separator: "\n")
}
expect(["London", "Seattle", "Tokyo", "world", "fits the distance"].allSatisfy { mapScreen(toJapan).contains($0) }, "the map shows the route and its conclusion")
let nearby = route([(3, amsterdam), (12, london)])
expect(mapScreen(nearby).contains("zoomed in") && mapScreen(nearby, zoom: false).contains("world"), "short routes are zoomed in")
let rotterdam = Place(city: "Rotterdam", country: "NL", lat: 51.92, lon: 4.48)
var twice = Canvas(100, 30)
drawMap(&twice, x: 0, y: 0, w: 100, h: 30, stops: [amsterdam, rotterdam, amsterdam, newark], zoom: false, progress: 0)
let labels = (0..<30).map { twice.text($0) }.joined(separator: "\n")
expect(labels.components(separatedBy: "Amsterdam").count == 2 && labels.contains("Rotterdam") && labels.contains("Newark"), "a city passed twice gets one label")
let around = route([(100, newark), (250, tokyo), (300, Place(city: "Mumbai", country: "IN", lat: 19, lon: 73))])
expect(mapScreen(around, zoom: true).contains("world"), "a route around the globe can't be zoomed")
expect(mapScreen(route([(3, amsterdam)])).components(separatedBy: "Amsterdam").count == 3, "one place gets one label (and one row)")
expect(mapScreen(nil, input: "example.com").contains("Trace to: example.com") && mapScreen(nil, input: "x").contains("enter trace"), "typing a host")
for places in [[], [amsterdam], [tokyo, newark], [Place(city: "Pole", country: "", lat: 90, lon: 180), Place(city: "Other", country: "", lat: -90, lon: -180)]] {
    for (w, h) in [(0, 0), (5, 3), (40, 10), (300, 90)] { for zoom in [true, false] { for p in [0, 0.5, 1] {
        var c = Canvas(Swift.max(1, w), Swift.max(1, h)); drawMap(&c, x: 0, y: 0, w: w, h: h, stops: places, zoom: zoom, progress: p); checks += 1
    } } }
}
func channels(_ scan: ScanInfo?, _ names: NameAccess?, asking: Bool = false, _ w: Int = 80) -> String {
    var l = live(with { $0.scan = scan }); l.names = names; l.asking = asking
    var v = ViewState(); v.tab = .channels
    let c = render(l, &v, w, 30, t0 + 90)
    return (0..<30).map { c.text($0) }.joined(separator: "\n")
}
let bare = ScanInfo(channels: [ChannelUse(band: .ghz5, channel: 44, rssis: [-50])])
expect(channels(ScanInfo(channels: [named]), .notAsked).contains("Home -48 · Guest -52") && !channels(ScanInfo(channels: [named]), .notAsked).contains("Press p"), "names are shown, without a hint")
expect(channels(bare, .notAsked).contains("Press p to ask") && channels(nil, .notAsked).contains("Press p to ask"), "how to get names")
expect(channels(bare, .notAsked, asking: true).contains("Choose Allow") && channels(bare, .refused).contains("System Settings"), "while asking, and after a refusal")
expect(!channels(bare, .allowed).contains("hides") && !channels(bare, .unavailable).contains("hides") && !channels(bare, nil).contains("hides"), "no hint when it wouldn't help")
do {
    var l = live(distant("0:11:22:33:44:51")); l.ownName = "Home"
    let overview = screen(l, 80, 24).0
    expect(overview.contains("~192.0.2.1") && overview.contains("Home"), "the overview names the network and the access point at 80x24")
    l.snapshot.scan!.channels = [ChannelUse(band: .ghz5, channel: 36, rssis: [-74])]
    var v = ViewState(); v.tab = .channels
    let c = render(l, &v, 80, 24, t0 + 90), text = (0..<24).map { c.text($0) }.joined(separator: "\n")
    expect(text.contains("Access points of Home") && text.contains("-50 dBm  5 GHz ch 100   00:11:22:33:45:11  ~192.0.2.9") && text.contains("← you"), "the list of access points")
    l.snapshot.ap = nil
    expect(!screen(l, 80, 24).0.contains("AP  "), "no row without an access point")
}
let cramped = screen(live(with { $0.ipv6 = .broken; $0.mtu = MTUInfo(interface: "en0", link: 1500, path: 1420, silent: true) }), 80, 24).0
expect(cramped.contains("offered, but broken") && cramped.contains("1420, larger ones lost"), "problems stay visible when there is little room")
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
