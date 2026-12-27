// Data types, thresholds and the diagnosis rules. Everything here is pure, so Tests/ can
// feed it made-up networks and check the conclusions.

import Foundation

enum Level: String { case ok = "OK", info = "INFO", warn = "WARN", bad = "FAIL" }

struct Finding: Equatable { let level: Level; let text: String }

// MARK: - Measurements

enum Band: Int { case unknown = 0, ghz2 = 1, ghz5 = 2, ghz6 = 3
    var name: String { ["?", "2.4 GHz", "5 GHz", "6 GHz"][rawValue] }
}

struct LinkInfo: Equatable {
    var interface = "en0"
    var ssid: String?
    var rssi = 0
    var noise = 0            // 0 means the driver did not report it
    var txRate = 0.0
    var channel = 0
    var band = Band.unknown
    var width = "?"
    var phy = 0
    var security = Int.max
    var snr: Int? { noise == 0 ? nil : rssi - noise }
    var channelText: String { channel == 0 ? "?" : "\(channel) · \(band.name) · \(width)" }
}

enum LinkState: Equatable {
    case noInterface
    case off(String)
    case disconnected(String)
    case up(LinkInfo)

    var interface: String? {
        switch self {
        case .noInterface: return nil
        case .off(let i), .disconnected(let i): return i
        case .up(let l): return l.interface
        }
    }
    var info: LinkInfo? { if case .up(let l) = self { return l } else { return nil } }
}

struct IPInfo: Equatable {
    var ipv4 = ""                 // address on the Wi-Fi interface
    var router: String?           // default gateway on the Wi-Fi interface
    var defaultInterface: String? // who actually holds the system default route
    var dnsServers: [String] = []
    var selfAssigned: Bool { ipv4.hasPrefix("169.254.") }
}

/// One burst of pings. A reply missing from `rtts` is a lost packet.
struct PingSample {
    let start: Date
    let sent: Int
    let rtts: [Double]
    var duringScan = false        // scanning takes the radio off-channel, so don't blame the network
    var average: Double? { rtts.isEmpty ? nil : rtts.reduce(0, +) / Double(rtts.count) }
}

/// Lower median, so the result is always a value that was really measured.
func median<T: Comparable>(_ v: [T]) -> T? { v.isEmpty ? nil : v.sorted()[(v.count - 1) / 2] }

struct PingStats: Equatable {
    var sent = 0, received = 0
    var min = 0.0, avg = 0.0, median = 0.0, max = 0.0
    /// How much slower the slowest tenth of the replies is than the median. A few stray late replies
    /// (another program scanning, power save) don't move it, unlike a standard deviation.
    var jitter = 0.0
    var trailingLost = 0          // packets lost in a row in the most recent bursts
    var loss: Double { sent == 0 ? 0 : 100 * Double(sent - received) / Double(sent) }
    var enough: Bool { sent >= 12 }
    var lossy: Bool { sent - received >= 2 && loss > 2 }   // one lost packet proves nothing
    var down: Bool { sent > 0 && (received == 0 || trailingLost >= 12) }

    init(_ samples: [PingSample]) {
        let rtts = samples.flatMap(\.rtts).sorted()
        sent = samples.reduce(0) { $0 + $1.sent }
        received = rtts.count
        for s in samples.reversed() { if s.rtts.isEmpty { trailingLost += s.sent } else { break } }
        guard let lo = rtts.first, let hi = rtts.last else { return }
        min = lo; max = hi
        avg = rtts.reduce(0, +) / Double(rtts.count)
        median = rtts[(rtts.count - 1) / 2]
        jitter = rtts[(rtts.count - 1) * 9 / 10] - median
    }
}

struct DNSServerResult: Equatable { let server: String; let ok: Bool; let ms: Double }
struct DNSInfo: Equatable { var resolves: Bool; var uncachedMs: Double; var servers: [DNSServerResult] }
struct HTTPInfo: Equatable {
    var status: Int?              // nil = no response at all
    var ms: Double
    var success: Bool
    var captive: Bool { status != nil && !success }
}

struct ChannelUse: Equatable {
    struct Network: Equatable { var name: String?; let rssi: Int }
    let band: Band
    let channel: Int
    let networks: [Network]
    var rssis: [Int] { networks.map(\.rssi) }
    var strong: Int { rssis.filter { $0 > -70 }.count }
    var best: Int { rssis.max() ?? -100 }

    /// Strong networks that are probably not our own access point. One AP often broadcasts several
    /// names from the same radio; those arrive equally loud and don't compete with each other.
    func rivals(ownRSSI: Int) -> Int {
        guard let own = rssis.min(by: { abs($0 - ownRSSI) < abs($1 - ownRSSI) }) else { return 0 }
        return rssis.filter { $0 > -70 && abs($0 - own) > 3 }.count
    }

    /// The names on this channel, strongest first, each with its best signal.
    var nameList: String {
        var seen: [String] = [], parts: [String] = []
        for n in networks.sorted(by: { $0.rssi > $1.rssi }) {
            guard let name = n.name, !seen.contains(name) else { continue }
            seen.append(name)
            parts.append("\(name) \(n.rssi)")
        }
        let nameless = networks.filter { $0.name == nil }.count
        if nameless > 0 { parts.append("\(nameless) without a name") }
        return parts.joined(separator: " · ")
    }
}
extension ChannelUse {
    init(band: Band, channel: Int, rssis: [Int]) { self.init(band: band, channel: channel, networks: rssis.map { Network(name: nil, rssi: $0) }) }
}
struct ScanInfo {
    var date = Date()
    var channels: [ChannelUse] = []
    var accessPoints: [HeardAP] = []     // of our own network
    var error: String?
    var link: LinkInfo?           // our own connection at the time of the scan
    var total: Int { channels.reduce(0) { $0 + $1.rssis.count } }
    var hasNames: Bool { channels.contains { $0.networks.contains { $0.name != nil } } }
}

/// Link values averaged over the last seconds, so a verdict near a threshold doesn't flicker.
struct Steady: Equatable { var rssi: Int; var snr: Int?; var rate: Double }

/// Everything known at one moment. nil means "not measured yet" and never produces a finding.
struct Snapshot {
    var link: LinkState?
    var ip: IPInfo?
    var gateway: PingStats?
    var internet: PingStats?
    var gatewayEverAnswered = false
    var internetEverAnswered = false
    var dns: DNSInfo?
    var http: HTTPInfo?
    var ipv6: IPv6State?
    var mtu: MTUInfo?
    var ap: AccessPoint?
    var scan: ScanInfo?
    var steady: Steady?           // nil: judge the link by its latest values
    var awaitingAddress = false   // just connected; DHCP gets a moment before we call it broken
    var gatewayDropouts = 0       // separate short interruptions in the last five minutes
    var internetDropouts = 0
}

let internetHost = "1.1.1.1"

// MARK: - Names

func phyName(_ raw: Int) -> String {
    let names = [1: "802.11a", 2: "802.11b", 3: "802.11g", 4: "802.11n (Wi-Fi 4)", 5: "802.11ac (Wi-Fi 5)",
                 6: "802.11ax (Wi-Fi 6/6E)", 7: "802.11be (Wi-Fi 7)"]
    return names[raw] ?? "unknown"
}
func securityName(_ raw: Int) -> String {
    let names = ["Open", "WEP", "WPA Personal", "WPA/WPA2 Personal", "WPA2 Personal", "Personal", "Dynamic WEP",
                 "WPA Enterprise", "WPA/WPA2 Enterprise", "WPA2 Enterprise", "Enterprise", "WPA3 Personal",
                 "WPA3 Enterprise", "WPA2/WPA3 Transition", "OWE", "OWE Transition"]
    return names.indices.contains(raw) ? names[raw] : "unknown"
}

// MARK: - Thresholds

func rssiLevel(_ r: Int) -> (level: Level, word: String) {
    switch r {
    case (-60)...: return (.ok, "excellent")
    case (-67)...: return (.ok, "good")
    case (-75)...: return (.warn, "fair")
    case (-82)...: return (.bad, "weak")
    default: return (.bad, "very weak")
    }
}
func snrLevel(_ s: Int) -> Level { s >= 25 ? .ok : (s >= 15 ? .warn : .bad) }
func securityLevel(_ raw: Int) -> Level { [0, 1, 2, 6].contains(raw) ? .warn : ((3...15).contains(raw) ? .ok : .info) }
func rateLevel(_ r: Double) -> Level { r <= 0 ? .info : (r < lowRate ? .warn : .ok) }
let lowRate = 50.0, slowDNS = 300.0

enum PingHealth {
    case unknown, good, poor, down
    case filtered                 // ignores ping, which is not a fault
    case sluggish                 // answers ping badly but forwards traffic well: ping has low priority there
    func level(poor poorLevel: Level) -> Level {
        switch self { case .good: return .ok; case .unknown, .filtered, .sluggish: return .info; case .poor: return poorLevel; case .down: return .bad }
    }
}

/// A working web check only says something about Wi-Fi if it went over Wi-Fi, directly or through a VPN.
func webWorksOverWiFi(_ s: Snapshot) -> Bool {
    guard s.http?.success == true else { return false }
    guard let d = s.ip?.defaultInterface else { return true }
    return d == s.link?.interface || d.hasPrefix("utun")
}
func internetHealth(_ s: Snapshot) -> PingHealth {
    guard let p = s.internet, p.enough else { return .unknown }
    if p.down { return !s.internetEverAnswered && webWorksOverWiFi(s) ? .filtered : .down }
    return p.lossy || p.median > 80 || p.jitter > 20 ? .poor : .good
}
func gatewayHealth(_ s: Snapshot) -> PingHealth {
    guard let p = s.gateway, p.enough else { return .unknown }
    let net = internetHealth(s)
    // Internet pings cross the same radio and the same router. If none of those get lost, the router limits ping.
    if let i = s.internet, i.enough, !i.down, !i.lossy, p.lossy || p.down { return p.received == 0 ? .filtered : .sluggish }
    if p.down { return !s.gatewayEverAnswered && (s.internetEverAnswered || net == .filtered) ? .filtered : .down }
    guard p.lossy || p.median > 20 || p.jitter > 10 else { return .good }
    // The same goes for slow replies: if the internet pings are clean, neither is at fault.
    if net == .good, let i = s.internet, i.jitter <= 10 { return .sluggish }
    return .poor
}

// MARK: - Diagnosis

/// Works outwards from the radio. When a layer is broken, the failures it causes further out
/// are left out, so the first finding is the thing to fix.
func diagnose(_ s: Snapshot) -> [Finding] {
    var f: [Finding] = []
    func add(_ l: Level, _ t: String) { f.append(Finding(level: l, text: t)) }
    func sorted() -> [Finding] { [Level.bad, .warn, .info].flatMap { l in f.filter { $0.level == l } } }

    // 1. Radio link
    guard let state = s.link else { return [] }
    guard let link = state.info else {
        switch state {
        case .off: add(.bad, "Wi-Fi is off. Turn it on in Control Center.")
        case .disconnected: add(.bad, "Not connected to any network. Pick a network, or check for a wrong password or MAC filtering.")
        default: add(.bad, "This Mac has no Wi-Fi interface.")
        }
        if let d = s.ip?.defaultInterface, d != state.interface { add(.info, "Traffic currently goes via \(d) instead of Wi-Fi.") }
        return sorted()
    }
    let steady = s.steady ?? Steady(rssi: link.rssi, snr: link.snr, rate: link.txRate)
    let signal = rssiLevel(steady.rssi)
    if signal.level == .bad { add(.bad, "Signal is \(signal.word) (\(steady.rssi) dBm). Move closer to the AP, remove obstacles, or add an AP or mesh node.") }
    if signal.level == .warn { add(.warn, "Signal is only fair (\(steady.rssi) dBm). That's fine for browsing, but video calls may stutter.") }
    if let snr = steady.snr {
        if snrLevel(snr) == .bad { add(.bad, "Very low SNR (\(snr) dB): the signal barely rises above the noise. Move closer, or try another channel or band.") }
        if snrLevel(snr) == .warn { add(.warn, "Mediocre SNR (\(snr) dB). A stronger signal or a quieter channel would help.") }
    }
    if link.band == .ghz2 { add(.warn, "Connected on 2.4 GHz (channel \(link.channel)), which is slower and more crowded. If the AP supports 5/6 GHz, move closer or check band steering.") }
    if rateLevel(steady.rate) == .warn { add(.warn, "Low link rate (\(Int(steady.rate)) Mbps), probably from a weak signal or an old Wi-Fi mode.") }
    if securityLevel(link.security) == .warn { add(.warn, "Weak or no encryption (\(securityName(link.security))).") }
    if link.band == .ghz5 && (52...144).contains(link.channel) {
        add(.info, "Channel \(link.channel) is a DFS channel. Brief drops can happen when the AP detects radar and has to switch channel.")
    }
    if let own = s.scan?.link, (own.band, own.channel) == (link.band, link.channel),
       let mine = s.scan?.channels.first(where: { $0.band == link.band && $0.channel == link.channel }) {
        let rivals = mine.rivals(ownRSSI: own.rssi)
        if rivals >= 3 { add(.warn, "\(rivals) other strong networks share your channel (\(link.channel)), so congestion is likely. A quieter channel may help.") }
    }

    // The scan is about where the Mac was then, so it says nothing once it has switched.
    if let (mine, nearer) = s.scan.flatMap({ nearerAP($0.accessPoints) }), s.ap == nil || s.ap?.bssid == mine.ap.bssid {
        let place = nearer.ap.ipText ?? nearer.ap.bssid
        add(.warn, "Your Mac holds on to a distant access point (\(mine.rssi) dBm), while \(place) of the same network is much stronger (\(nearer.rssi) dBm, channel \(nearer.channel)). Turn Wi-Fi off and on to switch. If it keeps happening, lower the transmit power of the access points or turn on roaming assistance (802.11k/v).")
    } else if s.ap != nil && s.scan == nil && signal.level != .ok {
        add(.info, "If this network has more access points, a channel scan shows whether a nearer one is available.")
    }

    // 2. IP
    guard let ip = s.ip else { return sorted() }
    if ip.ipv4.isEmpty || ip.selfAssigned {
        if webWorksOverWiFi(s) {
            add(.warn, "No usable IPv4 address on Wi-Fi, but the web works, so traffic uses IPv6. If this network should have IPv4, check its DHCP server.")
        } else {
            if s.awaitingAddress { return sorted() }
            add(.bad, ip.selfAssigned
                ? "Self-assigned address (\(ip.ipv4)): no DHCP server answered. It may be down, out of addresses, or on a different VLAN."
                : "Connected, but no IPv4 address: DHCP is failing. Renew the lease (System Settings → Network → Wi-Fi → Details → TCP/IP) or check the DHCP server and its pool.")
            return sorted()
        }
    } else if ip.router == nil {
        add(.bad, "Wi-Fi has an address (\(ip.ipv4)) but no default gateway. Check the DHCP router option or the manual IP settings.")
        if s.http?.success != true { return sorted() }
    }
    let other = ip.defaultInterface.flatMap { $0 == link.interface ? nil : $0 }
    if let d = other {
        add(.warn, "The default route goes via \(d), not Wi-Fi (a VPN, Ethernet or USB adapter has priority). The pings here still use Wi-Fi; DNS and web checks use \(d).")
    }

    // 3. A login page blocks everything behind it, so it explains the rest.
    if s.http?.captive == true {
        add(.bad, "Captive portal or HTTP interception detected. Open a browser and log in to the network.")
        return sorted()
    }

    // 4. Latency and loss: router vs internet
    let gw = gatewayHealth(s), net = internetHealth(s)
    func numbers(_ p: PingStats) -> String { String(format: "%.0f ms, jitter %.0f ms, loss %.1f%%", p.median, p.jitter, p.loss) }
    if let p = s.gateway {
        switch gw {
        case .down: add(.bad, "The router (\(ip.router ?? "?")) is not answering. The problem is on the local network: the Wi-Fi link, the AP, or the router itself.")
        case .poor: add(.bad, "Unstable link to the router (\(numbers(p))), so the local Wi-Fi is the problem: interference, congestion, weak signal or a busy AP.")
        case .sluggish where net == .good: add(.info, "The router answers ping slowly or irregularly, but traffic through it is fine. Many routers give ping low priority.")
        case .filtered where net != .down: add(.info, "The router ignores ping but traffic passes through it. Many routers are set up that way.")
        default: break
        }
    }
    if let p = s.internet {
        switch (net, gw) {
        case (.down, .down): break
        case (.down, .good): add(.bad, "The router answers but the internet is unreachable, so the problem is upstream: router WAN, modem or ISP.")
        case (.down, .filtered): add(.bad, "The internet is unreachable. This router never answers ping, so the fault can be the router itself or anything behind it.")
        case (.down, _): add(.bad, "The internet is unreachable (no reply from \(internetHost)).")
        case (.poor, .good): add(.warn, "The internet connection is poor (\(numbers(p))) while the router responds cleanly. Look at the WAN uplink or ISP, not the Wi-Fi.")
        case (.poor, .poor):
            if let g = s.gateway, p.loss > g.loss + 5 || p.median > g.median + 80 {
                add(.warn, "The internet is clearly worse than the router (\(numbers(p))), so the uplink seems to have a problem of its own.")
            }
        case (.poor, _): add(.warn, "The internet connection is poor (\(numbers(p))).")
        case (.filtered, _): add(.info, "\(internetHost) does not answer ping but the web works, so ping is probably blocked on this network.")
        default: break
        }
    }
    if gw == .down || net == .down { return sorted() }
    // An interruption of the Wi-Fi hits the internet pings too. If only the router misses some, it limits ping.
    let routerDropouts = (s.internet?.received ?? 0) > 0 ? min(s.gatewayDropouts, s.internetDropouts) : s.gatewayDropouts
    if gw != .poor && routerDropouts >= 3 {
        add(.warn, "The router stopped answering for a moment \(routerDropouts) times in the last 5 minutes, enough to interrupt calls. The Log shows when.")
    } else if gw != .poor && net != .poor && s.internetDropouts >= 3 {
        add(.warn, "The internet dropped out for a moment \(s.internetDropouts) times in the last 5 minutes, enough to interrupt calls. The Log shows when.")
    }

    // 5. DNS and web. With heavy loss these fail as a consequence.
    let loss = net == .unknown || net == .filtered ? (gw == .filtered ? 0 : s.gateway?.loss ?? 0) : s.internet?.loss ?? 0
    if loss > 20 { return sorted() }
    let resolves = s.dns?.resolves
    if ip.dnsServers.isEmpty && resolves != true { add(.bad, "No DNS servers configured."); return sorted() }
    if resolves == false {
        add(.bad, other.map { "DNS fails via \($0)\(net == .good ? ", while Wi-Fi itself works" : ""). Check the VPN or that connection first." }
            ?? "Names don't resolve. Try another DNS server (e.g. 1.1.1.1) to confirm that DNS is the problem.")
        return sorted()
    }
    if let dns = s.dns {
        if dns.uncachedMs > slowDNS { add(.warn, String(format: "Slow DNS (%.0f ms for an uncached lookup), so pages are slow to start loading.", dns.uncachedMs)) }
        for d in dns.servers where !d.ok { add(.warn, "DNS server \(clean(d.server)) gave no valid answer. Lookups that use it will be slow or fail.") }
        if let h = s.http, h.status == nil {
            add(.bad, "DNS works but the web check got no response" + (other.map { " via \($0). Check the VPN or that connection first." } ?? ": a firewall or proxy may be blocking it."))
        }
    }

    // 6. What small, IPv4-only checks miss
    if s.ipv6 == .broken {
        add(.warn, "This network offers IPv6, but it doesn't work. Apps try it first, so sites can open slowly or time out. Restart the router, or fix or turn off IPv6 there.")
    }
    if let m = s.mtu, m.silent, m.path < Swift.min(m.link, 1500) {
        add(.warn, "Packets over \(m.path) bytes vanish without an error\(m.interface == link.interface ? "" : " on \(m.interface)"), so some sites, uploads or VPNs can hang while everything else works. Check the MTU setting of the \(m.interface.hasPrefix("utun") ? "VPN" : "router").")
    }
    return sorted()
}

/// True once there is enough data to call the network healthy.
func fullyMeasured(_ s: Snapshot) -> Bool {
    guard s.link != nil, let ip = s.ip, !s.awaitingAddress, s.dns != nil, s.http != nil else { return false }
    return ip.router == nil || (s.gateway?.enough ?? false) && (s.internet?.enough ?? false)
}

/// Network names come from whoever runs the AP: drop control characters and anything that isn't one column wide.
func clean(_ s: String) -> String {
    String(s.precomposedStringWithCanonicalMapping.map { c -> Character in
        guard c.unicodeScalars.count == 1, let v = c.unicodeScalars.first?.value else { return "?" }
        return (0x20...0x7E).contains(v) || (0xA1...0x24F).contains(v) && v != 0xAD ? c : "?"
    })
}
