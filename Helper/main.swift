// network-names.app: tells wifi-doctor the names and addresses of the networks around. macOS hides those from programs
// without location permission, because they give away where you are. Only an app that macOS itself started can
// get that permission, so a program in a terminal can't. The position itself is never read.
//
// usage: network-names ask|names|scan   Prints one report as JSON and quits.

import AppKit
import CoreLocation
import CoreWLAN

final class Helper: NSObject, CLLocationManagerDelegate {
    let task: HelperTask, manager = CLLocationManager()
    init(_ task: HelperTask) { self.task = task }

    /// Called once at the start, and again when the question is answered.
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .notDetermined:
            if !CLLocationManager.locationServicesEnabled() { finish(.refused) }
            if task != .ask { finish(.notAsked) }
        case .restricted, .denied: finish(.refused)
        default: finish(.allowed)
        }
    }

    func finish(_ access: NameAccess) -> Never {
        var names = Names(access: access)
        if access == .allowed {
            let i = CWWiFiClient.shared().interface()
            names.own = i?.ssid()
            names.ownBSSID = i?.bssid()
            if task == .scan { names.networks = try? hearNetworks() }
        }
        if let data = try? JSONEncoder().encode(names) { FileHandle.standardOutput.write(data) }
        exit(0)
    }
}

guard let task = CommandLine.arguments.last.flatMap(HelperTask.init) else { exit(64) }
let app = NSApplication.shared, helper = Helper(task)
app.setActivationPolicy(.accessory)
helper.manager.delegate = helper
if task == .ask {
    DispatchQueue.main.async { app.activate(ignoringOtherApps: true); helper.manager.requestWhenInUseAuthorization() }
}
DispatchQueue.main.asyncAfter(deadline: .now() + (task == .ask ? 120 : 20)) { exit(1) }
app.run()
