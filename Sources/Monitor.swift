// Collects live measurements on background threads. The UI only ever sees copies of `LiveState`.

import Foundation

struct Event { let date: Date; let level: Level; let text: String
    var minor = false            // small and frequent; dropped first when the log is full
}
struct LinkSample { let date: Date; let link: LinkInfo? }

struct LiveState {
    var snapshot = Snapshot()
    var linkHistory: [LinkSample] = []
    var gatewayHistory: [PingSample] = []
    var internetHistory: [PingSample] = []
    var events: [Event] = []
    var logged = 0               // events ever logged, including dropped ones
    var checking = false
    var scanning = false
    var trace: Trace?
    var names: NameAccess?       // whether macOS lets us see network names
    var ownName: String?         // the network we are connected to
    var walk: Walk?
    var asking = false           // macOS's question is on the screen
}

enum Target: CaseIterable { case gateway, internet
    var name: String { self == .gateway ? "Router" : "Internet" }
}

/// Folds measurements into a LiveState and notes what changed. No I/O, so it can be tested.
struct Recorder {
    static let window: TimeInterval = 60, dropoutWindow: TimeInterval = 300, dhcpPatience: TimeInterval = 10, pause: TimeInterval = 15
    static let keepSamples = 700, keepEvents = 500
    private(set) var state = LiveState()
    private var statsSince = Date.distantPast      // samples from before a network change don't count
    private var steadySince = Date.distantPast
    private var connectedAt = Date.distantPast
    private var lastIP: IPInfo?                    // for the log; survives a reconnect
    private var lostBursts: [Target: Int] = [:]
    private var lostSince: [Target: Date] = [:]
    private var announcedDown: Set<Target> = []
    private var dropouts: [Target: [Date]] = [:]
    private var scanStarted = Date.distantPast, scanEnded = Date.distantPast

    mutating func log(_ level: Level, _ text: String, at date: Date, minor: Bool = false) {
        if state.events.count >= Self.keepEvents { state.events.remove(at: state.events.firstIndex(where: \.minor) ?? 0) }
        state.events.append(Event(date: date, level: level, text: text, minor: minor))
        state.logged += 1
    }

    /// Forget everything that describes the previous network or connection.
    private mutating func startOver(at date: Date) {
        statsSince = date
        scanEnded = .distantPast
        lostBursts = [:]; lostSince = [:]; announcedDown = []; dropouts = [:]
        state.snapshot.gatewayEverAnswered = false
        state.snapshot.internetEverAnswered = false
        state.snapshot.gatewayDropouts = 0
        state.snapshot.internetDropouts = 0
        state.snapshot.gateway = nil
        state.snapshot.internet = nil
        state.snapshot.dns = nil
        state.ownName = nil
        state.snapshot.ap = nil
        state.snapshot.http = nil
        state.snapshot.ipv6 = nil
        state.snapshot.mtu = nil
        state.snapshot.scan = nil
    }

    private mutating func startConnection(at date: Date) {
        startOver(at: date)
        connectedAt = date
        state.snapshot.ip = nil
        state.snapshot.awaitingAddress = true
    }

    /// Returns true when the IP, DNS and web checks should run again.
    @discardableResult
    mutating func record(link new: LinkState, at date: Date) -> Bool {
        let old = state.snapshot.link
        var recheck = old == nil
        if let last = state.linkHistory.last?.date, abs(date.timeIntervalSince(last)) > Self.pause {
            // Sleep, Ctrl-Z or a changed clock: what we knew is outdated.
            let gap = date.timeIntervalSince(last)
            if gap > 0 { log(.info, "Measuring resumes after a pause of \(gap < 120 ? "\(Int(gap)) s" : "\(Int(gap / 60)) min") (sleep?)", at: date) }
            else { state.linkHistory = []; state.gatewayHistory = []; state.internetHistory = [] }
            startConnection(at: date)
            steadySince = date
            recheck = true
        }
        state.snapshot.link = new
        state.linkHistory.append(LinkSample(date: date, link: new.info))
        if state.linkHistory.count > Self.keepSamples { state.linkHistory.removeFirst() }

        switch (old?.info, new.info) {
        case (nil, let n?):
            log(.ok, "Connected on channel \(n.channelText), \(n.rssi) dBm", at: date)
            steadySince = date
            if old != nil { startConnection(at: date); recheck = true }
        case (let o?, nil):
            if case .off = new { log(.bad, "Wi-Fi was turned off (last signal \(o.rssi) dBm)", at: date) }
            else { log(.bad, "Disconnected (last signal \(o.rssi) dBm)", at: date) }
            startOver(at: date)
            recheck = true
        case (let o?, let n?):
            if (o.band, o.channel) != (n.band, n.channel) {
                let bands = o.band == n.band ? n.band.name : "\(o.band.name) → \(n.band.name)"
                log(.warn, "Moved from channel \(o.channel) (\(o.rssi) dBm) to \(n.channel) (\(n.rssi) dBm), \(bands)", at: date)
                steadySince = date
                recheck = true
            }
        case (nil, nil):
            if old != new { log(.bad, { if case .off = new { return "Wi-Fi is off" } else { return "Not connected" } }(), at: date) }
        }
        updateSteady()
        return recheck
    }

    private mutating func updateSteady() {
        let recent = state.linkHistory.suffix(10).filter { $0.date >= steadySince }.compactMap(\.link)
        guard let rssi = median(recent.map(\.rssi)), let rate = median(recent.map(\.txRate)) else { state.snapshot.steady = nil; return }
        let old = recent.count > 1 ? state.snapshot.steady : nil
        // Going down a class takes 2 dB more than coming back up, so a value on the edge doesn't flip.
        func settle(_ old: Int?, _ new: Int, _ grade: (Int) -> String) -> Int {
            guard let old = old, new < old, grade(new) != grade(old), grade(new + 2) == grade(old) else { return new }
            return old
        }
        state.snapshot.steady = Steady(rssi: settle(old?.rssi, rssi) { rssiLevel($0).word },
                                       snr: median(recent.compactMap(\.snr)).map { settle(old?.snr, $0) { snrLevel($0).rawValue } },
                                       rate: rate)
    }

    /// Returns false while a fresh connection is still waiting for its address; look again soon.
    @discardableResult
    mutating func record(ip new: IPInfo, at date: Date) -> Bool {
        let usable = !new.ipv4.isEmpty && !new.selfAssigned
        if state.snapshot.awaitingAddress {
            if !usable && state.snapshot.link?.info != nil && date.timeIntervalSince(connectedAt) < Self.dhcpPatience { return false }
            state.snapshot.awaitingAddress = false
        }
        let old = lastIP
        lastIP = new
        state.snapshot.ip = new
        guard let old = old, old != new else { return true }
        if old.ipv4 != new.ipv4 {
            log(usable ? .info : .bad, "IP address: \(old.ipv4.isEmpty ? "none" : old.ipv4) → \(new.ipv4.isEmpty ? "none" : new.ipv4)", at: date)
        }
        if old.router != new.router { log(new.router == nil ? .bad : .info, "Router: \(old.router ?? "none") → \(new.router ?? "none")", at: date) }
        if old.defaultInterface != new.defaultInterface {
            log(.info, "Default route: \(old.defaultInterface ?? "none") → \(new.defaultInterface ?? "none")", at: date)
        }
        if old.ipv4 != new.ipv4 || old.router != new.router { startOver(at: date) }
        return true
    }

    /// Returns true when the target just went down or came back, which is a good moment to recheck DNS and web.
    mutating func record(ping sample: PingSample, _ target: Target, at date: Date) -> Bool {
        guard sample.start >= statsSince else { return false }
        var sample = sample
        sample.duringScan = state.scanning || sample.start < scanEnded
        let path = target == .gateway ? \LiveState.gatewayHistory : \LiveState.internetHistory
        state[keyPath: path].append(sample)
        if state[keyPath: path].count > Self.keepSamples { state[keyPath: path].removeFirst() }

        let recent = state[keyPath: path].filter {
            !$0.duringScan && $0.start >= statsSince && $0.start > date.addingTimeInterval(-Self.window)
        }
        let stats = recent.isEmpty ? nil : PingStats(recent)
        let answeredBefore = target == .gateway ? state.snapshot.gatewayEverAnswered : state.snapshot.internetEverAnswered
        dropouts[target]?.removeAll { $0 < date.addingTimeInterval(-Self.dropoutWindow) }
        defer {
            let count = dropouts[target]?.count ?? 0
            if target == .gateway { state.snapshot.gatewayDropouts = count } else { state.snapshot.internetDropouts = count }
        }
        if target == .gateway {
            state.snapshot.gateway = stats
            if !sample.rtts.isEmpty { state.snapshot.gatewayEverAnswered = true }
        } else {
            state.snapshot.internet = stats
            if !sample.rtts.isEmpty { state.snapshot.internetEverAnswered = true }
        }

        if sample.duringScan { return false }
        if sample.rtts.isEmpty {
            let n = lostBursts[target, default: 0] + 1
            lostBursts[target] = n
            if n == 1 {
                lostSince[target] = sample.start
                if answeredBefore { dropouts[target, default: []].append(sample.start) }
            }
            if n == 2 && answeredBefore {
                announcedDown.insert(target)
                log(.bad, "\(target.name) stopped answering", at: date)
            }
            return n == 2
        }
        let outage = lostBursts[target, default: 0]
        lostBursts[target] = 0
        if announcedDown.remove(target) != nil, let since = lostSince[target] {
            log(.ok, String(format: "\(target.name) answers again after %.0f s", sample.start.timeIntervalSince(since)), at: date)
        } else if outage == 1 && answeredBefore {
            log(.warn, "\(target.name): short dropout, about 1 s", at: date, minor: true)
        }
        let lost = sample.sent - sample.rtts.count
        if lost > 0 { log(.warn, "\(target.name): lost \(lost) of \(sample.sent) packets", at: date, minor: true) }
        if let worst = sample.rtts.max(), worst > (target == .gateway ? 100 : 250) {
            log(.warn, String(format: "\(target.name): latency spike of %.0f ms", worst), at: date, minor: true)
        }
        return outage >= 2
    }

    mutating func record(dns: DNSInfo, http: HTTPInfo, startedAt: Date, at date: Date) {
        if let old = state.snapshot.dns, old.resolves != dns.resolves {
            log(dns.resolves ? .ok : .bad, dns.resolves ? "DNS works again" : "DNS stopped resolving", at: date)
        }
        if let old = state.snapshot.http, old.success != http.success {
            log(http.success ? .ok : .bad, http.success ? "Web access works again" : (http.captive ? "Captive portal detected" : "Web check failed"), at: date)
        }
        state.snapshot.dns = dns
        state.snapshot.http = http
        // Web traffic flowed after the pings stopped, so that host ignores ping now (a VPN can cause that).
        if webWorksOverWiFi(state.snapshot) {
            for target in Target.allCases where lostBursts[target, default: 0] >= 2 && lostSince[target, default: .distantFuture] < startedAt {
                if target == .gateway { state.snapshot.gatewayEverAnswered = false } else { state.snapshot.internetEverAnswered = false }
            }
        }
    }

    mutating func record(ipv6: IPv6State, mtu: MTUInfo?) { state.snapshot.ipv6 = ipv6; state.snapshot.mtu = mtu }

    mutating func record(trace: Trace, at date: Date) {
        let old = state.trace
        state.trace = trace
        if trace.status != .running && (old?.status == .running || old?.started != trace.started) {
            log(trace.status == .reached ? .info : .warn, "Route: " + trace.summary, at: date)
        }
    }

    mutating func setChecking(_ on: Bool) { state.checking = on }
    /// `answered` is set when this follows the question on the screen.
    mutating func record(names: Names, neighbours: [Neighbour] = [], answered: Bool = false, at date: Date) {
        if state.asking && !answered { return }
        if state.asking {
            state.asking = false
            if names.access == .allowed { log(.ok, "macOS now shows network names", at: date) }
            else if names.access != state.names { log(.info, "Network names stay hidden", at: date) }
        }
        state.names = names.access
        state.ownName = names.own
        let ap = names.ownBSSID.map { identify($0, among: neighbours) }
        if let old = state.snapshot.ap, let new = ap, old.bssid != new.bssid {
            log(.info, "Switched to another access point: \(new.ipText ?? new.bssid), was \(old.ipText ?? old.bssid)", at: date)
        }
        state.snapshot.ap = ap
    }
    mutating func setAsking() { state.asking = true }

    mutating func startWalk(at date: Date) { state.walk = Walk(started: date); log(.info, "Walk started", at: date) }
    mutating func endWalk(at date: Date) {
        guard state.walk?.active == true else { return }
        state.walk!.ended = date
        log(.info, "Walk: " + state.walk!.conclusion, at: date)
    }
    mutating func mark(_ place: String, at date: Date) {
        let name = clean(place).trimmingCharacters(in: .whitespaces)
        if state.walk?.active == true && !name.isEmpty { state.walk!.places.append(.init(name: String(name.prefix(24)), since: date)) }
    }

    /// The scans of a walk stay out of the log.
    mutating func startScan(quiet: Bool = false, at date: Date) { state.scanning = true; scanStarted = date; if !quiet { log(.info, "Channel scan started (pings during a scan are not counted)", at: date) } }
    mutating func record(scan: ScanInfo, quiet: Bool = false, at date: Date) {
        state.scanning = false
        scanEnded = date
        var scan = scan
        scan.link = state.snapshot.link?.info
        state.snapshot.scan = scan
        if quiet && state.walk?.active == true { state.walk!.record(state.snapshot.scan!, startedAt: scanStarted, link: state.linkHistory) }
        if !quiet { log(scan.error == nil ? .info : .warn, scan.error.map { "Scan failed: \($0)" } ?? "Channel scan found \(scan.total) networks on \(scan.channels.count) channels", at: date) }
    }
}

/// The measurements a Monitor needs, replaceable so tests can play out a failing network.
struct Probes {
    var link: () -> LinkState = readLink
    var ip: (String) -> IPInfo = readIP
    var burst: (String, String) -> PingSample = { ping($0, via: $1, count: 4) }
    var dns: ([String]) -> DNSInfo = checkDNS
    var http: () -> HTTPInfo = { checkHTTP() }
    var ipv6: (String) -> IPv6State = checkIPv6
    var mtu: (String) -> MTUInfo? = checkMTU
    var scan: (Bool) -> ScanInfo = scanChannels        // whether to get the names too
    var names: () -> Names = { askHelper(.names) }
    var ask: (NameAccess) -> Void = askForNames
    var neighbours: (String) -> [Neighbour] = readNeighbours
    var walkPause = 10.5         // seconds between scans; macOS repeats old results within ten
}

final class Monitor: @unchecked Sendable {
    private let probes: Probes
    private let lock = NSLock()          // guards everything below
    private var recorder = Recorder()
    private var version = 0
    private var forceChecks = false
    private var checkID = 0, traceID = 0
    private let wake = DispatchSemaphore(value: 0)

    init(_ probes: Probes = Probes()) { self.probes = probes }

    var state: (LiveState, version: Int) { lock.lock(); defer { lock.unlock() }; return (recorder.state, version) }

    @discardableResult
    private func update<T>(_ body: (inout Recorder) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        version += 1
        return body(&recorder)
    }

    private func loop(every seconds: TimeInterval, _ body: @escaping () -> Void) {
        Thread.detachNewThread {
            while true {
                let t0 = Date()
                autoreleasepool { body() }
                let left = seconds - Date().timeIntervalSince(t0)
                if left > 0 { Thread.sleep(forTimeInterval: Swift.min(left, seconds)) }
            }
        }
    }

    func start() {
        loop(every: 1) { [self] in
            let link = probes.link()
            if update({ $0.record(link: link, at: Date()) }) { refresh() }
        }
        for target in Target.allCases {
            loop(every: 1) { [self] in
                let s = state.0.snapshot
                guard let link = s.link?.info, let router = s.ip?.router else { return }
                let sample = probes.burst(target == .gateway ? router : internetHost, link.interface)
                if update({ $0.record(ping: sample, target, at: Date()) }) { refresh() }
            }
        }
        Thread.detachNewThread { [self] in
            var lastFull = Date.distantPast
            while true {
                while wake.wait(timeout: .now()) == .success {}      // one pass answers all pending requests
                let pause = autoreleasepool { () -> Double in
                    lock.lock(); let forced = forceChecks; forceChecks = false; lock.unlock()
                    guard let interface = state.0.snapshot.link?.interface else { return 5 }
                    let ip = probes.ip(interface)
                    let (settled, changed, busy) = update { r -> (Bool, Bool, Bool) in
                        let before = r.state.snapshot.ip
                        let settled = r.record(ip: ip, at: Date())
                        return (settled, settled && before != ip, r.state.checking)
                    }
                    if !settled { return 1 }
                    if changed || !busy && (forced || abs(Date().timeIntervalSince(lastFull)) > 60) {
                        lastFull = Date()
                        startChecks(ip, wifi: interface, all: changed || forced)
                    } else if forced {
                        lock.lock(); forceChecks = true; lock.unlock()   // again once the running check is done
                    }
                    return 5
                }
                _ = wake.wait(timeout: .now() + pause)
            }
        }
    }

    /// DNS and web can take many seconds to time out, so they get their own thread. If the network
    /// changes meanwhile, a newer check starts and the outcome of this one is dropped.
    private func startChecks(_ ip: IPInfo, wifi: String, all: Bool) {
        let started = Date()
        let id = update { r -> Int in r.setChecking(true); checkID += 1; return checkID }
        Thread.detachNewThread { [self] in
            autoreleasepool {
                let dns = probes.dns(ip.dnsServers), http = probes.http()
                let current = update { r -> Bool in
                    guard id == checkID else { return false }
                    r.record(dns: dns, http: http, startedAt: started, at: Date())
                    return true
                }
                // These hardly ever change on one network, so they are not repeated every minute.
                if current && (all || state.0.names == .allowed) { checkNames() }       // the access point can change any time
                if current && all {
                    let ipv6 = probes.ipv6(wifi), mtu = probes.mtu(ip.defaultInterface ?? wifi)
                    update { if id == checkID { $0.record(ipv6: ipv6, mtu: mtu) } }
                }
                update { if id == checkID { $0.setChecking(false) } }
            }
            wake.signal()
        }
    }

    /// Rerun the IP, DNS and web checks now.
    func refresh() { lock.lock(); forceChecks = true; lock.unlock(); wake.signal() }

    /// Follow the route to a destination. A trace that is still running is abandoned.
    func trace(_ destination: Destination) {
        let id = update { _ -> Int in traceID += 1; return traceID }
        Thread.detachNewThread { [self] in
            autoreleasepool {
                func outdated() -> Bool { lock.lock(); defer { lock.unlock() }; return id != traceID }
                traceRoute(destination, cancelled: outdated) { [self] t in update { if id == traceID { $0.record(trace: t, at: Date()) } } }
            }
        }
    }

    func scan() {
        let start = update { r -> Bool in
            if r.state.scanning { return false }
            r.startScan(at: Date())
            return true
        }
        guard start else { return }
        Thread.detachNewThread { [self] in
            autoreleasepool {
                if state.0.names != .allowed { checkNames() }          // it may have changed in System Settings
                let result = probes.scan(state.0.names == .allowed)
                update { $0.record(scan: result, at: Date()) }
                if state.0.names == .allowed && !result.hasNames { checkNames() }
            }
        }
    }

    /// Start a walk, or end the one that is going on.
    func toggleWalk() {
        let start = update { r -> Date? in
            if r.state.walk?.active == true { r.endWalk(at: Date()); return nil }
            guard r.state.names == .allowed else { return nil }
            r.startWalk(at: Date())
            return r.state.walk?.started
        }
        guard let started = start else { return }
        func going() -> Bool { let w = state.0.walk; return w?.active == true && w?.started == started }
        Thread.detachNewThread { [self] in
            while going() {
                autoreleasepool {
                    let free = update { r -> Bool in
                        if r.state.scanning { return false }
                        r.startScan(quiet: true, at: Date())
                        return true
                    }
                    if free { let result = probes.scan(true); update { $0.record(scan: result, quiet: true, at: Date()) } }
                }
                let end = Date().addingTimeInterval(probes.walkPause)
                while going(), Date() < end {
                    Thread.sleep(forTimeInterval: Swift.min(2, probes.walkPause))
                    checkNames()                // notices a switch to another access point
                }
            }
        }
    }

    func mark(_ place: String) { update { $0.mark(place, at: Date()) } }

    private func checkNames(answered: Bool = false) {
        autoreleasepool {
            let names = probes.names()
            let neighbours = names.ownBSSID == nil ? [] : probes.neighbours(state.0.snapshot.link?.interface ?? "en0")
            update { $0.record(names: names, neighbours: neighbours, answered: answered, at: Date()) }
        }
    }

    /// Have macOS ask for permission to see network names, and scan again once it is given.
    func askForNames() {
        let access = update { r -> NameAccess? in
            guard !r.state.asking, let n = r.state.names, n == .notAsked || n == .refused else { return nil }
            r.setAsking()
            return n
        }
        guard let before = access else { return }
        Thread.detachNewThread { [self] in
            probes.ask(before)
            checkNames(answered: true)
            if state.0.names == .allowed { scan() }
        }
    }
}
