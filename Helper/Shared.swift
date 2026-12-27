// What the helper and wifi-doctor tell each other. Part of both programs.
//
// macOS ties the permission to see network names to the exact build of the helper, so any change in this
// folder means that it has to be given again.

import CoreWLAN

enum NameAccess: String, Codable { case allowed, notAsked, refused, unavailable }
enum HelperTask: String { case ask, names, scan }

/// One network as heard in a scan.
struct Heard: Codable, Equatable {
    var band: Int, channel: Int, rssi: Int
    var name: String?
    var bssid: String?            // the address of the access point's radio
}

/// The helper's report.
struct Names: Codable, Equatable {
    var access: NameAccess
    var own: String?              // the network we are connected to
    var ownBSSID: String?         // the address of the access point we are on
    var networks: [Heard]?        // only after a scan
}

func hearNetworks() throws -> [Heard] {
    guard let i = CWWiFiClient.shared().interface() else { return [] }
    return try i.scanForNetworks(withSSID: nil).compactMap { n in
        n.wlanChannel.map { Heard(band: $0.channelBand.rawValue, channel: $0.channelNumber, rssi: n.rssiValue, name: n.ssid, bssid: n.bssid) }
    }
}
