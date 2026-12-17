import Foundation

/// A launch agent that reopens BodyDouble within ~10 s if it stops without going through Meep
/// (Force Quit, kill, a crash). Quitting through Meep, logout and shutdown leave a marker file, so
/// the agent stays quiet until BodyDouble is opened again.
enum Watchdog {
    static var label: String { (Bundle.main.bundleIdentifier ?? "dev.bodydouble") + ".watchdog" }

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    static var markerURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/BodyDouble/quit-approved-\(Bundle.main.bundleIdentifier ?? "app")")
    }

    private static var domain: String { "gui/\(getuid())" }

    /// At launch: clear the marker and make sure the agent is installed and loaded for this app's path.
    static func install() {
        try? FileManager.default.removeItem(at: markerURL)
        let script = #"[ -e "$2" ] && exit 0; /usr/bin/pgrep -f "$1/Contents/MacOS/" >/dev/null || /usr/bin/open "$1""#
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/bin/sh", "-c", script, "bodydouble-watchdog", Bundle.main.bundlePath, markerURL.path],
            "StartInterval": 10,
            "RunAtLoad": false,
            "ProcessType": "Background"
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0) else { return }
        let unchanged = (try? Data(contentsOf: plistURL)) == data
        if unchanged && isLoaded { return }
        try? FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: plistURL, options: .atomic)) != nil else { return }
        if isLoaded { launchctl(["bootout", "\(domain)/\(label)"]) }
        launchctl(["bootstrap", domain, plistURL.path])
    }

    /// Turns the agent off and removes it.
    static func uninstall() {
        launchctl(["bootout", "\(domain)/\(label)"])
        try? FileManager.default.removeItem(at: plistURL)
    }

    /// Before an approved quit: the agent must not reopen the app.
    static func allowQuit() {
        try? FileManager.default.createDirectory(at: markerURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: markerURL.path, contents: Data())
    }

    static var isLoaded: Bool { launchctl(["print", "\(domain)/\(label)"]) == 0 }

    @discardableResult
    private static func launchctl(_ arguments: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return -1 }
        process.waitUntilExit()
        return process.terminationStatus
    }
}
