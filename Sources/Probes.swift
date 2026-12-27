// Everything that touches the system: CoreWLAN, ping, route, DNS and HTTP. No sudo needed.

import CoreWLAN
import Foundation

func run(_ path: String, _ arguments: [String], timeout: TimeInterval, errors: Bool = false) -> (out: String, code: Int32) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = arguments
    let pipe = Pipe()
    p.standardInput = FileHandle.nullDevice   // never let a child read the terminal
    p.standardOutput = pipe
    p.standardError = errors ? pipe : FileHandle.nullDevice
    do { try p.run() } catch { return ("", -1) }
    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    killer.cancel()
    return (String(decoding: data, as: UTF8.self), p.terminationStatus)
}

// MARK: - Wi-Fi

func readLink() -> LinkState {
    guard let i = CWWiFiClient.shared().interface() else { return .noInterface }
    let name = i.interfaceName ?? "en0"
    guard i.powerOn() else { return .off(name) }
    let rssi = i.rssiValue()
    guard rssi != 0 else { return .disconnected(name) }
    var l = LinkInfo(interface: name, ssid: i.ssid().map(clean), rssi: rssi, noise: i.noiseMeasurement(), txRate: i.transmitRate())
    if let ch = i.wlanChannel() {
        l.channel = ch.channelNumber
        l.band = Band(rawValue: ch.channelBand.rawValue) ?? .unknown
        l.width = [1: "20 MHz", 2: "40 MHz", 3: "80 MHz", 4: "160 MHz"][ch.channelWidth.rawValue] ?? "?"
    }
    l.phy = i.activePHYMode().rawValue
    l.security = i.security().rawValue
    return .up(l)
}

func byChannel(_ networks: [Heard]) -> [ChannelUse] {
    struct Key: Hashable { let band: Int, channel: Int }       // channel numbers repeat between 2.4 and 6 GHz
    return Dictionary(grouping: networks) { Key(band: $0.band, channel: $0.channel) }
        .map { ChannelUse(band: Band(rawValue: $0.key.band) ?? .unknown, channel: $0.key.channel, networks: $0.value.map { .init(name: visibleName($0.name), rssi: $0.rssi) }) }
        .sorted { ($0.band.rawValue, $0.channel) < ($1.band.rawValue, $1.channel) }
}

func scanChannels(withNames: Bool) -> ScanInfo {
    guard let i = CWWiFiClient.shared().interface() else { return ScanInfo(error: "no Wi-Fi interface") }
    if withNames {
        let names = askHelper(.scan)
        if let networks = names.networks, !networks.isEmpty {
            return ScanInfo(channels: byChannel(networks), accessPoints: accessPoints(names, readNeighbours(i.interfaceName ?? "en0")))
        }
    }
    do { return ScanInfo(channels: byChannel(try hearNetworks())) } catch {
        let e = error as NSError      // code first: it is the useful part when the line gets cut off
        return ScanInfo(error: clean("\(e.domain) \(e.code): \(e.localizedDescription)".replacingOccurrences(of: "\u{2019}", with: "'")))
    }
}

// MARK: - IP

func readIP(_ interface: String) -> IPInfo {
    func field(_ out: String, _ key: String) -> String? {
        for l in out.split(separator: "\n") {
            let kv = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 && kv[0] == key { return kv[1] }
        }
        return nil
    }
    var ip = IPInfo()
    ip.ipv4 = run("/usr/sbin/ipconfig", ["getifaddr", interface], timeout: 5).out.trimmingCharacters(in: .whitespacesAndNewlines)
    // Scoped to the Wi-Fi interface, so this is right even when a VPN or Ethernet holds the default route.
    ip.router = field(run("/sbin/route", ["-n", "get", "-ifscope", interface, "default"], timeout: 5).out, "gateway")
    if ip.router?.hasPrefix("link#") == true { ip.router = nil }
    ip.defaultInterface = field(run("/sbin/route", ["-n", "get", "default"], timeout: 5).out, "interface")
    ip.dnsServers = parseDNSServers(run("/usr/sbin/scutil", ["--dns"], timeout: 5).out)
    return ip
}

/// The servers used for ordinary lookups. Supplemental ones only serve a VPN's internal names and scoped
/// ones a single interface, so asking those for a public name would report faults that aren't there.
func parseDNSServers(_ out: String) -> [String] {
    var servers: [String] = []
    for block in out.components(separatedBy: "\n\n") {
        let lines = block.split(separator: "\n")
        if lines.contains(where: { $0.contains("flags") && ($0.contains("Supplemental") || $0.contains("Scoped")) }) { continue }
        for l in lines where l.contains("nameserver[") {
            guard let s = l.split(separator: ":", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces) else { continue }
            if !servers.contains(s) { servers.append(s) }
        }
    }
    return servers
}

// MARK: - Ping

func parsePing(_ out: String) -> [Double] {
    out.split(separator: "\n").compactMap { l in
        guard !l.contains("DUP!"), let r = l.range(of: "time=") else { return nil }
        return Double(l[r.upperBound...].prefix { $0.isNumber || $0 == "." })
    }
}

/// Pings from the Wi-Fi interface specifically, whatever the default route is.
func ping(_ host: String, via interface: String, count: Int) -> PingSample {
    let start = Date()
    let out = run("/sbin/ping", ["-n", "-b", interface, "-c", "\(count)", "-i", "0.2", "-W", "1000", host],
                  timeout: Double(count) * 0.2 + 5).out
    return PingSample(start: start, sent: count, rtts: Array(parsePing(out).prefix(count)))
}

// MARK: - DNS and HTTP

/// getaddrinfo can block for 30 s or more on a dead network, so give up on it after `limit`.
private func resolve(_ host: String, limit: TimeInterval = 5) -> (ms: Double, ok: Bool) {
    final class Box: @unchecked Sendable { var ok = false }
    let box = Box(), done = DispatchSemaphore(value: 0), t0 = Date()
    DispatchQueue.global().async {
        var res: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, nil, nil, &res)
        if res != nil { freeaddrinfo(res) }
        box.ok = rc == 0
        done.signal()
    }
    let finished = done.wait(timeout: .now() + limit) == .success
    return (Date().timeIntervalSince(t0) * 1000, finished && box.ok)
}

func parseDig(_ out: String) -> (ok: Bool, ms: Double) {
    let ms = out.components(separatedBy: "Query time: ").dropFirst().first
        .flatMap { $0.split(separator: " ").first }.flatMap { Double($0) } ?? 0
    return (out.contains("status: NOERROR"), ms)
}

func checkDNS(_ servers: [String]) -> DNSInfo {
    // A random name can't be cached. NXDOMAIN is expected; only the round trip matters.
    let uncached = resolve("wd-\(UInt32.random(in: 0 ... .max)).example.com")
    let known = resolve("www.apple.com")
    let list = Array(servers.prefix(4))
    var results = [DNSServerResult?](repeating: nil, count: list.count)
    let lock = NSLock()
    DispatchQueue.concurrentPerform(iterations: list.count) { n in
        // dig reports its own query time, which leaves out process start-up.
        let r = parseDig(run("/usr/bin/dig", ["@\(list[n])", "+time=2", "+tries=1", "www.apple.com"], timeout: 4).out)
        lock.lock(); results[n] = DNSServerResult(server: list[n], ok: r.ok, ms: r.ms); lock.unlock()
    }
    return DNSInfo(resolves: known.ok, uncachedMs: uncached.ms, servers: results.compactMap { $0 })
}

/// A redirect here means a login page. Following it could fail on that page's certificate and hide the cause.
private final class NoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
let webSession = URLSession(configuration: .ephemeral)   // leaves no cache files behind

func checkHTTP(_ address: String = "http://captive.apple.com/hotspot-detect.html") -> HTTPInfo {
    final class Box: @unchecked Sendable { var info: HTTPInfo? }
    let box = Box(), done = DispatchSemaphore(value: 0), t0 = Date()
    var req = URLRequest(url: URL(string: address)!,
                         cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 6)
    req.setValue("CaptiveNetworkSupport wifi-doctor", forHTTPHeaderField: "User-Agent")
    let task = webSession.dataTask(with: req) { data, resp, _ in
        if let h = resp as? HTTPURLResponse {
            let body = String(decoding: data ?? Data(), as: UTF8.self)
            box.info = HTTPInfo(status: h.statusCode, ms: Date().timeIntervalSince(t0) * 1000,
                                success: h.statusCode == 200 && body.contains("Success"))
        }
        done.signal()
    }
    task.delegate = NoRedirect()
    task.resume()
    let failed = HTTPInfo(status: nil, ms: 0, success: false)
    if done.wait(timeout: .now() + 10) == .timedOut { task.cancel(); return failed }
    return box.info ?? failed
}
