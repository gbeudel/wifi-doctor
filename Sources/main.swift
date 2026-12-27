// wifi-doctor: finds out where a Wi-Fi problem is. Build with ./build.sh, then run ./wifi-doctor.

import Foundation

/// Hands over to update.sh, which lives next to the real program (install.sh only links to it).
func update() -> Never {
    var path = [CChar](repeating: 0, count: Int(PATH_MAX)), size = UInt32(PATH_MAX)
    if _NSGetExecutablePath(&path, &size) == 0, let real = realpath(path, nil) {
        let script = URL(fileURLWithPath: String(cString: real)).deletingLastPathComponent().appendingPathComponent("update.sh").path
        if access(script, R_OK) == 0 {
            var arguments = ["/bin/sh", script, buildCommit].map { strdup($0) } + [nil]
            execv("/bin/sh", &arguments)
        }
    }
    FileHandle.standardError.write(Data("wifi-doctor: update.sh is missing next to the program. Run it from its git clone.\n".utf8))
    exit(1)
}

var words = Array(CommandLine.arguments.dropFirst())
var traceTo: Destination?
if let i = words.firstIndex(of: "--trace") {
    traceTo = destinations[0]
    if i + 1 < words.count, !words[i + 1].hasPrefix("--") {
        let word = words.remove(at: i + 1)
        if let known = destinations.first(where: { $0.label.lowercased() == word.lowercased() }) { traceTo = known }
        else if let host = validHost(word) { traceTo = Destination(host: host, label: host) }
        else { FileHandle.standardError.write(Data("wifi-doctor: that is not a valid host name\n".utf8)); exit(64) }
    }
}
let options = Set(words)
if traceTo != nil && !options.isSubset(of: ["--trace", "--no-color"]) { FileHandle.standardError.write(Data("wifi-doctor: --trace can only be combined with --no-color\n".utf8)); exit(64) }
if !options.isDisjoint(with: ["-h", "--help"]) {
    print("""
    usage: wifi-doctor [option]
      (none)       live dashboard in the terminal
      --once       run every check once, print a report and exit
      --scan       like --once, and count nearby networks per channel
      --json       like --once, as JSON (add --scan to include the scan)
      --watch      print signal, rate and channel once a second
      --trace [X]  follow the route to host X and show it on a world map; X can also be
                   \(destinations.map { $0.label.contains(" ") ? "\"\($0.label)\"" : $0.label }.joined(separator: ", "))
      --no-color   no colours (also when NO_COLOR is set)
      --update     get the latest version and rebuild
      --version    show which version this is

    dashboard keys: q quit · tab or 1-4 switch view · r recheck · s scan channels · ↑↓ scroll
    on the map: n next place · t type a host · r again · z zoom
    exit code for --once, --scan and --json: 2 if something is broken, otherwise 0
    """)
    exit(0)
}
if let bad = options.subtracting(["--once", "--scan", "--json", "--watch", "--no-color", "--update", "--version", "--trace"]).sorted().first {
    FileHandle.standardError.write(Data("wifi-doctor: unknown option \(bad) (see --help)\n".utf8))
    exit(64)
}
if options.contains("--version") {
    print("wifi-doctor \(buildCommit)" + (buildDate.isEmpty ? "" : " (\(buildDate))"))
    exit(0)
}
if options.contains("--update") { update() }
let environment = ProcessInfo.processInfo.environment
let dumb = environment["TERM"].map { $0.isEmpty || $0 == "dumb" } ?? true
let noColor = options.contains("--no-color") || !(environment["NO_COLOR"] ?? "").isEmpty
let onTerminal = isatty(STDOUT_FILENO) != 0 && !dumb
let json = options.contains("--json")
let reporter = Reporter(color: onTerminal && !noColor && !json, json: json)

if options.contains("--watch") { reporter.watch() }
if let d = traceTo { exit(reporter.trace(d)) }
if options.isDisjoint(with: ["--once", "--scan", "--json"]) && onTerminal && isatty(STDIN_FILENO) != 0 {
    runDashboard(color: !noColor)
}
exit(reporter.report(scan: options.contains("--scan")))
