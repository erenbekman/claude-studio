import Foundation

enum TmuxServer {

    static let label = "com.claudestudio.tmux"

    static var plistFile: URL { Paths.launchAgentsDir.appendingPathComponent("\(label).plist") }

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistFile.path) }

    static let wantedKey = "session.keepServer"

    static var isWanted: Bool { UserDefaults.standard.object(forKey: wantedKey) as? Bool ?? true }

    static func remove() {
        Shell.run("/bin/launchctl", ["bootout", "gui/\(getuid())/\(label)"])
        try? FileManager.default.removeItem(at: plistFile)
    }

    static func ensureRunning() {
        guard isWanted, let tmux = Tmux.path else { return }
        Paths.ensure(Paths.launchAgentsDir)
        let server = [tmux, "-D", "-S", Tmux.socketPath, "-f", Paths.tmuxConfig.path]
            .map(Shell.quoted).joined(separator: " ")
        let job: [String: Any] = [
            "Label": label,
            "ProgramArguments": ["/bin/zsh", "-l", "-i", "-c", "exec \(server)"],
            "EnvironmentVariables": [
                "PATH": Shell.userPath,
                "LANG": ProcessInfo.processInfo.environment["LANG"] ?? "en_US.UTF-8",
                "TERM_PROGRAM": "ClaudeStudio",
                "COLORTERM": "truecolor",
                "CLAUDE_CODE_NO_FLICKER": "0",
            ],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 10,
        ]
        guard let data = try? PropertyListSerialization.data(fromPropertyList: job,
                                                             format: .xml, options: 0) else { return }
        if (try? Data(contentsOf: plistFile)) != data {
            try? data.write(to: plistFile, options: .atomic)
        }
        let domain = "gui/\(getuid())"
        if Shell.run("/bin/launchctl", ["print", "\(domain)/\(label)"]).status != 0 {
            Shell.run("/bin/launchctl", ["bootstrap", domain, plistFile.path])
        }
    }

    static func waitPrefix(tmux: String) -> String {
        guard isInstalled else { return "" }
        let probe = "\(Shell.quoted(tmux)) -S \(Shell.quoted(Tmux.socketPath)) show-options -g >/dev/null 2>&1"
        return "i=0; until \(probe) || [ $i -ge 60 ]; do sleep 0.05; i=$((i+1)); done; "
    }
}
