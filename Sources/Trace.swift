// Traceroute: follows the route to a destination hop by hop and finds out where each router is.

import Foundation

struct Destination: Equatable { let host: String; var label: String; var place: Place? }

/// Servers that really are where they say, unlike big sites, which answer from a data centre nearby.
let destinations = [
    Destination(host: "ftp.jaist.ac.jp", label: "Japan", place: Place(city: "Nomi", country: "JP", lat: 36.44, lon: 136.59)),
    Destination(host: "mirror.aarnet.edu.au", label: "Australia", place: Place(city: "Sydney", country: "AU", lat: -33.87, lon: 151.21)),
    Destination(host: "mirror.ac.za", label: "South Africa", place: Place(city: "Cape Town", country: "ZA", lat: -33.92, lon: 18.42)),
    Destination(host: "registro.br", label: "Brazil", place: Place(city: "Sao Paulo", country: "BR", lat: -23.55, lon: -46.63)),
    Destination(host: "mirrors.ocf.berkeley.edu", label: "California", place: Place(city: "Berkeley", country: "US", lat: 37.87, lon: -122.27)),
    Destination(host: "mirror.fsmg.org.nz", label: "New Zealand", place: Place(city: "Auckland", country: "NZ", lat: -36.85, lon: 174.76)),
]

struct Hop: Equatable { let n: Int; var address: String?; var ms: Double?; var name: String?; var place: Place? }

struct Trace {
    enum Status: Equatable { case running, reached, stopped, failed(String) }
    var destination: Destination
    var started = Date()
    var home: Place?
    var hops: [Hop] = []
    var status = Status.running

    /// Lowest latency seen at each hop or beyond. Routers are often slow to answer for themselves, but
    /// traffic can't reach a later hop faster than an earlier one.
    var floors: [Double?] {
        var best = Double.infinity
        return hops.reversed().map { h -> Double? in
            if let ms = h.ms { best = Swift.min(best, ms) }
            return h.ms == nil ? nil : best
        }.reversed()
    }

    /// The places along the way, starting at home, without repeats.
    var stops: [Place] {
        var known = hops.compactMap(\.place)
        if let h = home { known.insert(h, at: 0) }
        var result: [Place] = []
        for (i, p) in known.enumerated() {
            // A country-only guess adds nothing next to a real position in the same country.
            if p.approximate && [i - 1, i + 1].contains(where: { known.indices.contains($0) && known[$0].country == p.country }) { continue }
            if let last = result.last, kilometres(last, p) < 40 { if !p.approximate { result[result.count - 1] = p }; continue }
            result.append(p)
        }
        return result
    }

    /// Where most latency is added. Inside a carrier's tunnel every router reports the delay of the tunnel's
    /// end, so the step runs on to the last hop with about the same latency.
    var biggestStep: (from: Int, to: Int, ms: Double, path: [Place])? {
        let answered = zip(hops, floors).compactMap { h, f in f.map { (hop: h, ms: $0) } }
        var best: (index: Int, ms: Double)?, previous = 0.0
        for (i, a) in answered.enumerated() {
            if a.ms - previous > best?.ms ?? 0 { best = (i, a.ms - previous) }
            previous = a.ms
        }
        guard let b = best else { return nil }
        var end = b.index
        while end + 1 < answered.count, answered[end + 1].ms <= answered[b.index].ms + 3 { end += 1 }
        let start = b.index == 0 ? home : answered[b.index - 1].hop.place
        let path = ([start] + answered[b.index...end].map(\.hop.place)).compactMap { $0 }.filter { !$0.approximate }
        return (b.index == 0 ? 0 : answered[b.index - 1].hop.n, answered[end].hop.n, b.ms, start == nil || start!.approximate ? [] : path)
    }

    var summary: String {
        let name = destination.label == destination.host ? destination.host : "\(destination.label) (\(destination.host))"
        switch status {
        case .failed(let why): return why
        case .running: return "Tracing the route to \(name)…"
        case .stopped:
            guard let last = hops.last(where: { $0.ms != nil }) else { return "No router answered at all. Either the connection is down or this network blocks traceroute." }
            return "Nothing answers after hop \(last.n) (\(last.name ?? last.address ?? "?")). The path breaks there, or the routers beyond it ignore traceroute."
        case .reached:
            let total = hops.last?.ms ?? 0
            var text = String(format: "\(name): \(hops.count) hops, %.0f ms.", total)
            if let w = biggestStep, w.ms >= 10 {
                text += String(format: " The biggest step is +%.0f ms, ", w.ms) + (w.from == 0 ? "up to" : "from hop \(w.from) to") + " hop \(w.to)"
                if w.path.count > 1 {
                    let km = zip(w.path, w.path.dropFirst()).reduce(0) { $0 + kilometres($1.0, $1.1) }
                    text += " (\(w.path.first!.city) to \(w.path.last!.city), \(Int((km / 100).rounded()) * 100) km)"
                    text += w.ms <= km / 100 * 2 + 10 ? ", which fits the distance." : ". That is more than the distance explains, so probably a detour or a busy link."
                } else { text += "." }
            }
            return text
        }
    }
}

/// A host name or address as typed by the user; nil if it can't be one (which also keeps options out of the command line).
func validHost(_ s: String) -> String? {
    let t = s.trimmingCharacters(in: .whitespaces).lowercased()
    guard !t.isEmpty, t.count <= 253, !t.hasPrefix("-"), t.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "-") }) else { return nil }
    return t
}

/// " 7  129.250.2.1  81.2 ms  80.9 ms" → hop 7. Extra lines for a second router at the same distance are skipped.
func parseHop(_ line: String) -> Hop? {
    let words = line.split(separator: " ")
    guard words.count >= 2, let n = Int(words[0]) else { return nil }
    let times = zip(words, words.dropFirst()).filter { $1 == "ms" }.compactMap { Double($0.0) }
    return Hop(n: n, address: words.dropFirst().first { $0.split(separator: ".").count == 4 }.map(String.init), ms: times.min())
}

private final class Shared<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    @discardableResult func with<R>(_ body: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return body(&value) }
}

private func withTimeout<T>(_ seconds: TimeInterval, _ work: @escaping () -> T?) -> T? {
    let box = Shared<T?>(nil), done = DispatchSemaphore(value: 0)
    DispatchQueue.global().async { let r = work(); box.with { $0 = r }; done.signal() }
    _ = done.wait(timeout: .now() + seconds)
    return box.with { $0 }
}

private func addressOf(_ host: String) -> String? {
    var hints = addrinfo(); hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
    var res: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &res) == 0, let r = res else { return nil }
    defer { freeaddrinfo(res) }
    var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    return getnameinfo(r.pointee.ai_addr, r.pointee.ai_addrlen, &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 ? String(cString: text) : nil
}

private func nameOf(_ address: String) -> String? {
    var sa = sockaddr_in(); sa.sin_family = sa_family_t(AF_INET); sa.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    guard inet_pton(AF_INET, address, &sa.sin_addr) == 1 else { return nil }
    var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
    let size = socklen_t(sa.sin_len)
    let rc = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getnameinfo($0, size, &text, socklen_t(text.count), nil, 0, NI_NAMEREQD) } }
    return rc == 0 ? clean(String(cString: text)) : nil
}

/// RIPE's estimate of where a router is. Only the router's public address is sent.
private func askRIPE(_ address: String) -> (place: Place, score: Double)? {
    let box = Shared<Data?>(nil), done = DispatchSemaphore(value: 0)
    let request = URLRequest(url: URL(string: "https://ipmap-api.ripe.net/v1/locate/\(address)/best")!, timeoutInterval: 6)
    let task = webSession.dataTask(with: request) { data, response, _ in
        if (response as? HTTPURLResponse)?.statusCode == 200 { box.with { $0 = data } }
        done.signal()
    }
    task.resume()
    if done.wait(timeout: .now() + 7) == .timedOut { task.cancel() }
    return box.with { $0 }.flatMap(parseIPmap)
}

/// Blocks until the trace is complete. `publish` gets every intermediate state, from several threads but never two at once.
@discardableResult
func traceRoute(_ destination: Destination, cancelled: @escaping () -> Bool = { false }, publish: @escaping (Trace) -> Void) -> Trace {
    let trace = Shared(Trace(destination: destination, home: homePlace()))
    func change(_ body: (inout Trace) -> Void) { trace.with { body(&$0); publish($0) } }
    change { _ in }
    guard let target = withTimeout(6, { addressOf(destination.host) }) else {
        change { $0.status = .failed("\(destination.host) has no IPv4 address, or DNS doesn't answer.") }
        return trace.with { $0 }
    }

    let lookups = DispatchGroup()
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/usr/sbin/traceroute")
    p.arguments = ["-I", "-n", "-q", "2", "-w", "1", "-m", "30", target]
    p.standardInput = FileHandle.nullDevice; p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    do { try p.run() } catch {
        change { $0.status = .failed("traceroute could not be started.") }
        return trace.with { $0 }
    }
    var buffer = Data(), silent = 0, reached = false
    reading: while true {
        let chunk = pipe.fileHandleForReading.availableData
        if chunk.isEmpty { break }
        buffer += chunk
        while let end = buffer.firstIndex(of: 10) {
            let line = String(decoding: buffer[buffer.startIndex..<end], as: UTF8.self)
            buffer = Data(buffer[buffer.index(after: end)...])
            if cancelled() { break reading }
            guard var hop = parseHop(line) else { continue }
            if hop.address == target { reached = true; hop.place = destination.place }
            change { $0.hops.append(hop) }
            silent = hop.address == nil ? silent + 1 : 0
            if silent >= 6 { break reading }
            guard let address = hop.address, !isPrivateAddress(address) else { continue }
            let known = hop.place, ms = hop.ms, n = hop.n
            DispatchQueue.global().async(group: lookups) {
                let name = withTimeout(5) { nameOf(address) }, home = trace.with { $0.home }
                // Ask RIPE only when the name doesn't already tell.
                var place = known ?? name.flatMap(cityInName).flatMap { reachable($0, from: home, in: ms) ? $0 : nil }
                if place == nil && !cancelled() { place = choosePlace(name: name, ripe: askRIPE(address), ms: ms, home: home) }
                if !cancelled() { change { t in if let i = t.hops.firstIndex(where: { $0.n == n }) { t.hops[i].name = name; t.hops[i].place = place } } }
            }
        }
    }
    if p.isRunning { p.terminate() }
    p.waitUntilExit()
    if cancelled() { return trace.with { $0 } }
    _ = lookups.wait(timeout: .now() + 13)
    change { t in
        while let last = t.hops.last, last.address == nil { t.hops.removeLast() }
        t.status = reached ? .reached : .stopped
    }
    return trace.with { $0 }
}
