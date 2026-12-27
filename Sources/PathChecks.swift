// Two faults that ping, DNS and a small web page don't show: IPv6 that is offered but broken,
// and large packets that vanish on the way.

import Foundation

enum IPv6State: Equatable { case notOffered, works(Double), broken }

struct MTUInfo: Equatable {
    var interface: String
    var link: Int                 // largest packet the interface sends
    var path: Int                 // largest packet that gets through
    var silent: Bool              // larger ones vanish without the "too big" message senders rely on
}

enum LargePing: Equatable { case answered, tooBig(Int?), lost }

/// Finds the largest packet that gets through. `send` tries one size; returns nil if even small packets fail.
func findMTU(link: Int, send: (Int) -> LargePing) -> (path: Int, silent: Bool)? {
    let full = Swift.min(link, 1500)
    guard send(576) == .answered else { return nil }
    var silent = false
    switch send(full) {
    case .answered: return (full, false)
    case .tooBig(let limit?) where limit >= 576 && limit < full && send(limit) == .answered: return (limit, false)
    case .tooBig: break
    case .lost: silent = true
    }
    // Sizes used by common links and tunnels, largest first.
    let sizes = [1492, 1480, 1472, 1460, 1450, 1440, 1420, 1400, 1380, 1360, 1340, 1300, 1280, 1200, 1000, 576].filter { $0 < full }
    var low = 0, high = sizes.count - 1
    while low < high {
        let middle = (low + high) / 2
        if send(sizes[middle]) == .answered { high = middle } else { low = middle + 1 }
    }
    return (sizes[low], silent)
}

func parseLargePing(_ out: String) -> LargePing {
    if out.contains("time=") { return .answered }
    if let r = out.range(of: "(MTU ") { return .tooBig(Int(out[r.upperBound...].prefix { $0.isNumber })) }
    return out.contains("frag needed") || out.contains("too long") ? .tooBig(nil) : .lost
}

/// Checks the interface that carries the traffic, so a VPN's tunnel is tested when there is one.
func checkMTU(_ interface: String) -> MTUInfo? {
    guard let link = interfaceInfo(interface).mtu else { return nil }
    func result(_ host: String) -> (path: Int, silent: Bool)? {
        findMTU(link: link) { size in
            // -D forbids splitting the packet; 28 bytes are headers.
            parseLargePing(run("/sbin/ping", ["-n", "-D", "-b", interface, "-s", "\(size - 28)", "-c", "3", "-i", "0.2", "-W", "1000", host], timeout: 5, errors: true).out)
        }
    }
    guard var r = result(internetHost) else { return nil }
    // Some hosts just don't answer large pings, so ask another one before calling it a fault.
    if r.silent, let second = result("9.9.9.9"), !second.silent || second.path > r.path { r = second }
    return MTUInfo(interface: interface, link: link, path: r.path, silent: r.silent)
}

// MARK: - IPv6

/// The MTU of an interface, and whether it has a public IPv6 address.
func interfaceInfo(_ name: String) -> (mtu: Int?, publicIPv6: Bool) {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return (nil, false) }
    defer { freeifaddrs(list) }
    var mtu: Int?, v6 = false
    for i in sequence(first: list, next: { $0?.pointee.ifa_next }) {
        guard let a = i?.pointee, String(cString: a.ifa_name) == name, let address = a.ifa_addr else { continue }
        if Int32(address.pointee.sa_family) == AF_LINK, let d = a.ifa_data { mtu = Int(d.assumingMemoryBound(to: if_data.self).pointee.ifi_mtu) }
        if Int32(address.pointee.sa_family) == AF_INET6 {
            let first = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr.__u6_addr.__u6_addr8.0 }
            if first & 0xE0 == 0x20 { v6 = true }        // 2000::/3
        }
    }
    return (mtu, v6)
}

/// Opens a TCP connection and returns how long that took, or nil if it failed.
func connectTime(_ address: String, port: UInt16, via interface: String, timeout: Int32) -> Double? {
    var sa = sockaddr_in6()
    sa.sin6_len = UInt8(MemoryLayout<sockaddr_in6>.size); sa.sin6_family = sa_family_t(AF_INET6); sa.sin6_port = port.bigEndian
    guard inet_pton(AF_INET6, address, &sa.sin6_addr) == 1 else { return nil }
    let fd = socket(AF_INET6, SOCK_STREAM, 0)
    guard fd >= 0 else { return nil }
    defer { close(fd) }
    var index = if_nametoindex(interface)
    guard index != 0, setsockopt(fd, IPPROTO_IPV6, IPV6_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size)) == 0 else { return nil }
    _ = fcntl(fd, F_SETFL, O_NONBLOCK)
    let t0 = Date()
    let size = socklen_t(sa.sin6_len)
    let rc = withUnsafePointer(to: &sa) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) } }
    if rc != 0 {
        guard errno == EINPROGRESS else { return nil }
        var p = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0), problem: Int32 = 0, length = socklen_t(MemoryLayout<Int32>.size)
        guard poll(&p, 1, timeout) == 1, getsockopt(fd, SOL_SOCKET, SO_ERROR, &problem, &length) == 0, problem == 0 else { return nil }
    }
    return Date().timeIntervalSince(t0) * 1000
}

func checkIPv6(_ interface: String) -> IPv6State {
    // Without a public address and a default route, programs don't try IPv6, so its absence does no harm.
    guard interfaceInfo(interface).publicIPv6,
          run("/sbin/route", ["-n", "get", "-inet6", "-ifscope", interface, "default"], timeout: 5).out.contains("gateway:") else { return .notOffered }
    for host in ["2606:4700:4700::1111", "2001:4860:4860::8888"] {
        if let ms = connectTime(host, port: 443, via: interface, timeout: 3000) { return .works(ms) }
    }
    return .broken
}
