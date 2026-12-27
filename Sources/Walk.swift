// Walk-around mode: which access point the Mac is on in each room, and which one it should be on.
//
// The signal of our own connection is read every second. The other access points take a scan, and macOS gives fresh
// results only ten seconds after the previous scan; sooner, it repeats the old ones. So a room takes a short stay.

import Foundation

struct Walk {
    struct Result: Equatable { var rssi: Int?; var list: [HeardAP] }       // rssi is nil without a connection
    struct Place: Equatable { let name: String, since: Date; var result: Result? }
    struct Heard: Equatable { let date: Date, rssi: Int }

    let started: Date
    var ended: Date?
    var places: [Place] = []
    var list: [HeardAP] = []              // from the latest scan
    var heard: [String: [Heard]] = [:]    // every scan so far, by radio address
    var active: Bool { ended == nil }

    init(started: Date) { self.started = started }

    /// Adds a scan. It completes the places that were marked before it began.
    mutating func record(_ scan: ScanInfo, startedAt start: Date, link: [LinkSample]) {
        let connected = link.last?.link != nil
        if connected && scan.accessPoints.isEmpty { return }        // the scan failed: wait for the next one
        list = scan.accessPoints
        for a in list { heard[a.ap.bssid, default: []].append(Heard(date: scan.date, rssi: a.rssi)) }
        for i in places.indices where places[i].result == nil && places[i].since <= start {
            let since = places[i].since
            places[i].result = Result(rssi: connected ? median(link.filter { $0.date >= since }.compactMap { $0.link?.rssi }) : nil, list: list)
        }
    }

    /// What is wrong in this place, if anything.
    static func verdict(_ r: Result) -> (level: Level, text: String) {
        guard let rssi = r.rssi else { return (.bad, "no connection") }
        let signal = rssiLevel(rssi)
        if let (_, nearer) = nearerAP(r.list) { return (.warn, "should be on \(nearer.ap.label) (\(nearer.rssi) dBm)") }
        if signal.level != .ok, (r.list.map(\.rssi).max() ?? -100) < -67 { return (signal.level, "no access point is close enough") }
        return (signal.level, signal.word)
    }

    var conclusion: String {
        let done = places.compactMap { p in p.result.map { (name: p.name, result: $0) } }
        guard !done.isEmpty else { return "No places were measured. In each room, press m, type its name and stay there for about 15 seconds." }
        func names(_ bad: (Result) -> Bool) -> String { done.filter { bad($0.result) }.map(\.name).joined(separator: ", ") }
        let sticky = names { nearerAP($0.list) != nil }, lost = names { $0.rssi == nil }
        let uncovered = names { r in r.rssi != nil && nearerAP(r.list) == nil && Walk.verdict(r).text.hasPrefix("no access point") }
        var text = "\(done.count) place\(done.count == 1 ? "" : "s") measured."
        if !lost.isEmpty { text += " No connection in: \(lost)." }
        if !uncovered.isEmpty { text += " No access point is close enough in: \(uncovered). An extra one there, or moving one, would help." }
        if !sticky.isEmpty { text += " Your Mac held on to a distant access point in: \(sticky). Lower the transmit power of the access points, or turn on roaming assistance (802.11k/v)." }
        return lost.isEmpty && uncovered.isEmpty && sticky.isEmpty ? text + " The signal is fine everywhere you measured." : text
    }
}

extension AccessPoint {
    /// The shortest useful way to tell access points apart.
    var label: String { ipText ?? bssid }
}
