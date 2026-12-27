// Which access point the Mac is on, and whether a nearer one of the same network is available.

import Foundation

struct AccessPoint: Equatable {
    var bssid: String             // the address of its radio
    var ip: String?
    var exact = false             // the IP belongs to this very address, not just to a similar one
    var ipText: String? { ip.map { exact ? $0 : "~" + $0 } }
}

/// An access point of our own network, as heard in a scan.
struct HeardAP: Equatable { var ap: AccessPoint, band: Band, channel: Int, rssi: Int, mine: Bool }

struct Neighbour: Equatable { let ip: String, mac: [Int] }

func parseMAC(_ s: String) -> [Int]? {
    let parts = s.split(separator: ":").compactMap { Int($0, radix: 16) }
    return parts.count == 6 && parts.allSatisfy { (0...255).contains($0) } ? parts : nil
}

/// Lines of arp look like: ? (192.0.2.4) at 0:11:22:33:44:55 on en0 ifscope [ethernet]
func parseNeighbours(_ out: String) -> [Neighbour] {
    out.split(separator: "\n").compactMap { line in
        let words = line.split(separator: " ")
        guard words.count > 3, words[1].hasPrefix("("), words[2] == "at", let mac = parseMAC(String(words[3])), mac[0] & 1 == 0 else { return nil }
        return Neighbour(ip: String(words[1].dropFirst().dropLast()), mac: mac)
    }
}

/// The devices this Mac has recently spoken to. Nothing is sent out for this.
func readNeighbours(_ interface: String) -> [Neighbour] { parseNeighbours(run("/usr/sbin/arp", ["-an", "-i", interface], timeout: 5).out) }

/// Wi-Fi tells a client the address of the radio, not the access point's IP. But an access point numbers its
/// radios close to its network port, so the neighbour with nearly the same address is most likely the same device.
func identify(_ bssid: String, among neighbours: [Neighbour]) -> AccessPoint {
    guard let b = parseMAC(bssid) else { return AccessPoint(bssid: clean(bssid)) }
    var ap = AccessPoint(bssid: b.map { String(format: "%02x", $0) }.joined(separator: ":"))
    func low(_ m: [Int]) -> Int { m[3] << 16 | m[4] << 8 | m[5] }
    let near = neighbours.compactMap { n -> (ip: String, distance: Int)? in
        // Extra networks on one radio often differ in the first byte, marked with the "locally administered" bit.
        guard n.mac[1] == b[1], n.mac[2] == b[2], n.mac[0] == b[0] || b[0] & 2 != 0 else { return nil }
        // Ubiquiti counts its radios in the fourth byte and keeps the last two; most others count in the last one.
        let distance = n.mac[4] == b[4] && n.mac[5] == b[5] ? abs(n.mac[3] - b[3]) : abs(low(n.mac) - low(b))
        return distance <= 16 ? (n.ip, distance + (n.mac[0] == b[0] ? 0 : 1)) : nil
    }
    guard let best = near.map(\.distance).min() else { return ap }
    let candidates = near.filter { $0.distance == best }
    if candidates.count == 1 { ap.ip = candidates[0].ip; ap.exact = best == 0 }
    return ap
}

/// The access points of the network we are on, strongest first.
func accessPoints(_ names: Names, _ neighbours: [Neighbour]) -> [HeardAP] {
    guard let own = names.own, let mine = names.ownBSSID.flatMap(parseMAC) else { return [] }
    return (names.networks ?? []).filter { visibleName($0.name) == own }.compactMap { n in
        n.bssid.map { HeardAP(ap: identify($0, among: neighbours), band: Band(rawValue: n.band) ?? .unknown, channel: n.channel, rssi: n.rssi, mine: parseMAC($0) == mine) }
    }.sorted { $0.rssi > $1.rssi }
}

/// The access point the Mac should be on instead. 2.4 GHz carries further than 5 and 6 GHz, so a louder radio on
/// a lower band doesn't mean that it is nearer, and moving there would be slower.
func nearerAP(_ list: [HeardAP]) -> (mine: HeardAP, nearer: HeardAP)? {
    guard let mine = list.first(where: \.mine), rssiLevel(mine.rssi).level != .ok,
          let best = list.first(where: { !$0.mine && $0.band.rawValue >= mine.band.rawValue && $0.rssi >= mine.rssi + 12 }) else { return nil }
    return (mine, best)
}
