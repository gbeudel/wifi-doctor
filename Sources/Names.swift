// Gets network names from network-names.app, the only part that macOS lets see them. See Helper/main.swift.

import Foundation

/// The folder of the git clone: where the program really is. install.sh only links to it.
func programFolder() -> String? {
    var path = [CChar](repeating: 0, count: Int(PATH_MAX)), size = UInt32(PATH_MAX)
    guard _NSGetExecutablePath(&path, &size) == 0, let real = realpath(path, nil) else { return nil }
    defer { free(real) }
    return URL(fileURLWithPath: String(cString: real)).deletingLastPathComponent().path
}

/// Has macOS start the helper and waits for its report. It can't without a desktop session, such as over ssh.
func askHelper(_ task: HelperTask, in folder: String? = programFolder()) -> Names {
    let app = (folder ?? "") + "/network-names.app"
    guard FileManager.default.fileExists(atPath: app) else { return Names(access: .unavailable) }
    let file = FileManager.default.temporaryDirectory.appendingPathComponent("wifi-doctor-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: file) }
    _ = run("/usr/bin/open", ["-n", "-W"] + (task == .ask ? [] : ["-g"]) + [app, "--stdout", file.path, "--args", task.rawValue], timeout: task == .ask ? 130 : 25)
    guard let data = try? Data(contentsOf: file), var names = try? JSONDecoder().decode(Names.self, from: data) else { return Names(access: .unavailable) }
    names.own = visibleName(names.own)
    return names
}

/// Has macOS ask for permission. After a refusal it won't ask again, so this opens System Settings instead.
func askForNames(_ access: NameAccess) {
    if access == .refused {
        _ = run("/usr/bin/open", ["x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"], timeout: 10)
    } else { _ = askHelper(.ask) }
}

/// A name fit for the screen, or nil if the network hides it.
func visibleName(_ ssid: String?) -> String? {
    ssid.map(clean).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
}
