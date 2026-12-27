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

let options = Set(CommandLine.arguments.dropFirst())
if !options.isDisjoint(with: ["-h", "--help"]) {
    print("""
    usage: wifi-doctor [option]
      (none)       live dashboard in the terminal
      --once       run every check once, print a report and exit
      --scan       like --once, and count nearby networks per channel
      --json       like --once, as JSON (add --scan to include the scan)
      --watch      print signal, rate and channel once a second
      --no-color   no colours (also when NO_COLOR is set)
      --update     get the latest version and rebuild
      --version    show which version this is

    dashboard keys: q quit · tab or 1-3 switch view · r recheck · s scan channels · ↑↓ scroll
    exit code for --once, --scan and --json: 2 if something is broken, otherwise 0
    """)
    exit(0)
}
if let bad = options.subtracting(["--once", "--scan", "--json", "--watch", "--no-color", "--update", "--version"]).sorted().first {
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
if options.isDisjoint(with: ["--once", "--scan", "--json"]) && onTerminal && isatty(STDIN_FILENO) != 0 {
    runDashboard(color: !noColor)
}
exit(reporter.report(scan: options.contains("--scan")))
