import Foundation

let workerLimit = 3

var callerTab: String? { ProcessInfo.processInfo.environment["CS_TAB_ID"]?.nilIfEmpty }
var callerName: String { ProcessInfo.processInfo.environment["CS_TAB_NAME"] ?? "" }
var callerIsWorker: Bool { ProcessInfo.processInfo.environment["CS_WORKER"] == "1" }

extension ProjectReader {
    var workersFile: URL { url.appendingPathComponent(".cs/workers.json") }

    func workerEntries() -> [[String: Any]] {
        guard let data = try? Data(contentsOf: workersFile),
              let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
        else { return [] }
        return array
    }

    func writeWorkerEntries(_ all: [[String: Any]]) throws {
        let dir = url.appendingPathComponent(".cs", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let data = try? JSONSerialization.data(
            withJSONObject: all, options: [.prettyPrinted, .sortedKeys]) else {
            throw MCPServer.ToolError("Could not encode the worker list.")
        }
        let temp = workersFile.appendingPathExtension("tmp")
        try? data.write(to: temp)
        _ = try? FileManager.default.replaceItemAt(workersFile, withItemAt: temp)
    }

    func appendWorker(_ entry: [String: Any]) throws {
        var all = workerEntries()
        all.append(entry)
        try writeWorkerEntries(all)
    }

    func updateWorker(id: String, _ change: (inout [String: Any]) -> Void) throws {
        var all = workerEntries()
        guard let index = all.firstIndex(where: { $0.string("id") == id }) else { return }
        change(&all[index])
        try writeWorkerEntries(all)
    }

    func worker(id: String) -> [String: Any]? {
        workerEntries().first { $0.string("id") == id }
    }

    func myWorkers() -> [[String: Any]] {
        guard let tab = callerTab else { return [] }
        return workerEntries().filter {
            $0.string("action") == "start" && $0.string("parent") == tab
        }
    }
}

enum WorkerStatus {
    static let stateDir = URL(fileURLWithPath: NSHomeDirectory())
        .appendingPathComponent("Library/Application Support/Claude Studio/session-state",
                                isDirectory: true)

    static let settled: Set<String> = ["finished", "needs_input", "ended", "stopped", "failed"]

    static func liveSessions() -> Set<String> {
        Set(Tmux.run(["list-sessions", "-F", "#{session_name}"])
            .components(separatedBy: .newlines)
            .filter { !$0.isEmpty })
    }

    static func hookState(tmux: String) -> [String: Any]? {
        let file = stateDir.appendingPathComponent("session:\(tmux).json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func status(of entry: [String: Any], live: Set<String>) -> (String, String?) {
        switch entry.string("status") ?? "pending" {
        case "pending": return ("starting", nil)
        case "failed": return ("failed", entry.string("note"))
        case "stopped": return ("stopped", nil)
        case "ended": return ("ended", nil)
        default: break
        }
        guard let tmux = entry.string("tmux"), live.contains(tmux) else { return ("ended", nil) }
        guard let state = hookState(tmux: tmux) else { return ("working", nil) }
        let since = (entry["since"] as? Double) ?? 0
        let stamp = (state["ts"] as? Double) ?? Double(state.int("ts") ?? 0)
        guard stamp + 1 >= since.rounded(.down) else { return ("working", nil) }
        switch state.string("state") ?? "" {
        case "waiting":
            if state.string("kind") == "notify" {
                return ("needs_input", state.string("msg")?.nilIfEmpty)
            }
            return ("finished", nil)
        default:
            return ("working", nil)
        }
    }

    static func describe(_ entry: [String: Any], live: Set<String>,
                         screenLines: Int = 0) -> [String: Any] {
        let (status, detail) = status(of: entry, live: live)
        var out: [String: Any] = ["name": entry.string("name") ?? "",
                                  "status": status,
                                  "task": entry.string("task") ?? ""]
        if let detail { out["detail"] = detail }
        if let path = entry.string("worktreePath") { out["worktree"] = path }
        if let at = entry.string("requestedAt") { out["started_at"] = at }
        if screenLines > 0, let tmux = entry.string("tmux"), live.contains(tmux) {
            out["screen"] = screen(tmux: tmux, lines: screenLines)
        }
        return out
    }

    static func showsChoice(tmux: String) -> Bool {
        screen(tmux: tmux, lines: 30).components(separatedBy: .newlines).contains { line in
            var rest = Substring(line.replacingOccurrences(of: "│", with: " "))
                .drop { $0 == " " || $0 == "\t" }
            guard let caret = rest.first, "❯›‣>".contains(caret) else { return false }
            rest = rest.dropFirst().drop { $0 == " " }
            let digits = rest.prefix { $0.isNumber }
            guard !digits.isEmpty, digits.count <= 2 else { return false }
            let after = rest.dropFirst(digits.count)
            return after.hasPrefix(". ") || after.hasPrefix(") ")
        }
    }

    static func screen(tmux: String, lines: Int) -> String {
        var rows = Tmux.capture(tmux, lines: lines).components(separatedBy: .newlines)
        while let last = rows.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
            rows.removeLast()
        }
        return rows.joined(separator: "\n")
    }
}

func findWorker(_ name: String) throws -> [String: Any] {
    let mine = owner.myWorkers()
    if let hit = mine.last(where: { $0.string("name") == name })
        ?? mine.last(where: { ($0.string("name") ?? "").localizedCaseInsensitiveCompare(name) == .orderedSame }) {
        return hit
    }
    let known = mine.compactMap { $0.string("name") }
    throw MCPServer.ToolError(known.isEmpty
        ? "This session has started no workers."
        : "No worker \"\(name)\". Yours: \(known.joined(separator: ", "))")
}

enum WorktreeGit {
    static let git = ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }

    static func run(_ args: [String], env: [String: String] = [:]) -> (status: Int32, output: String) {
        guard let git else { return (-1, "git was not found.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: git)
        process.arguments = args
        var merged = ProcessInfo.processInfo.environment
        for (key, value) in env { merged[key] = value }
        process.environment = merged
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do { try process.run() } catch { return (-1, "\(error)") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus,
                (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func apply(from worktree: String, into checkout: String) throws -> Int {
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cs-apply-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let patch = temp.appendingPathComponent("changes.patch").path
        let env = ["GIT_INDEX_FILE": temp.appendingPathComponent("index").path,
                   "GIT_OPTIONAL_LOCKS": "0"]

        for args in [["read-tree", "HEAD"], ["add", "-A"]] {
            let step = run(["-C", worktree] + args, env: env)
            guard step.status == 0 else { throw MCPServer.ToolError("Reading the worktree failed: \(step.output)") }
        }
        let names = run(["-C", worktree, "diff", "--cached", "--name-only", "HEAD"], env: env)
        guard names.status == 0 else { throw MCPServer.ToolError("Reading the worktree failed: \(names.output)") }
        let files = names.output.split(separator: "\n").count
        guard files > 0 else { return 0 }
        let diff = run(["-C", worktree, "diff", "--cached", "--binary", "--output=\(patch)", "HEAD"], env: env)
        guard diff.status == 0 else { throw MCPServer.ToolError("Building the patch failed: \(diff.output)") }

        let top = run(["-C", checkout, "rev-parse", "--show-toplevel"])
        guard top.status == 0 else { throw MCPServer.ToolError("\(checkout) is not a git checkout.") }
        let check = run(["-C", top.output, "apply", "--check", patch])
        guard check.status == 0 else {
            if run(["-C", top.output, "apply", "--check", "--reverse", patch]).status == 0 {
                throw MCPServer.ToolError("These changes are already in the checkout; nothing was changed.")
            }
            throw MCPServer.ToolError("The worker's changes do not apply cleanly to the checkout, so "
                + "nothing was changed. Read them with `git -C \(worktree) diff` and carry them over "
                + "by hand:\n\(check.output)")
        }
        let applied = run(["-C", top.output, "apply", patch])
        guard applied.status == 0 else { throw MCPServer.ToolError("git apply failed: \(applied.output)") }
        return files
    }

    static func remove(_ worktree: String, in checkout: String) -> String {
        let branch = run(["-C", worktree, "rev-parse", "--abbrev-ref", "HEAD"]).output
        let removed = run(["-C", checkout, "worktree", "remove", "--force", "--force", worktree])
        guard removed.status == 0 else { return "Removing the worktree failed: \(removed.output)" }
        guard branch.hasPrefix("worktree-") else { return "Worktree removed." }
        return run(["-C", checkout, "branch", "-d", branch]).status == 0
            ? "Worktree and branch \(branch) removed."
            : "Worktree removed. Branch \(branch) was kept: it has commits that are not merged."
    }
}

func requireOrchestrator() throws -> String {
    guard let tab = callerTab else {
        throw MCPServer.ToolError("Workers can only be managed from a session Claude Studio started.")
    }
    return tab
}

func orchestrationBriefing() -> String {
    if callerIsWorker {
        return """
        WORKER. You were started by another session as a worker. Do the task you were \
        given, then finish with a short summary of what you changed and where. You \
        cannot start workers of your own.
        """
    }
    return """
    WORKERS. You can split a large task across parallel Claude sessions in this \
    project. `start_worker` opens one with a task (in its own git worktree by \
    default, so workers never edit the same checkout); `wait_for_workers` blocks until \
    they finish or ask something; `read_worker` shows a worker's screen; \
    `send_to_worker` answers a question or gives a follow-up; `stop_worker` ends one. \
    A worker in a worktree edits only that worktree: once you have reviewed its work, \
    `apply_worker_changes` copies the changes into this checkout as uncommitted edits \
    (never commit them yourself unless the user asks) and can delete the worktree. \
    At most \(workerLimit) run at once. Use \
    workers only for genuinely independent pieces of work — each one costs a full \
    session of usage. Give each a self-contained task: it does not see this \
    conversation.
    """
}

func workerTools() -> [MCPServer.Tool] {
    [
        MCPServer.Tool(
            name: "start_worker",
            title: "Start a worker session",
            description: "Starts a new Claude session in this project that works on `task` "
                + "in parallel with you. By default it runs in its own git worktree. The "
                + "task must be self-contained: the worker does not see this conversation. "
                + "Follow up with "
                + "wait_for_workers.",
            inputSchema: ["type": "object",
                          "properties": [
                              "name": ["type": "string",
                                       "description": "Short name for the worker, shown as its tab title."],
                              "task": ["type": "string",
                                       "description": "The complete instructions for the worker."],
                              "worktree": ["type": "boolean",
                                           "description": "Run in a separate git worktree (default true)."],
                          ] as [String: Any],
                          "required": ["name", "task"],
                          "additionalProperties": false]
        ) { arguments in
            let parent = try requireOrchestrator()
            guard !callerIsWorker else {
                throw MCPServer.ToolError("A worker cannot start workers of its own.")
            }
            guard let name = arguments.string("name")?.nilIfEmpty else {
                throw MCPServer.ToolError("Give the worker a name.")
            }
            guard let task = arguments.string("task")?.nilIfEmpty else {
                throw MCPServer.ToolError("Give the worker a task.")
            }

            let live = WorkerStatus.liveSessions()
            let gone: Set<String> = ["ended", "stopped", "failed"]
            let active = owner.myWorkers().filter {
                !gone.contains(WorkerStatus.status(of: $0, live: live).0)
            }
            if active.contains(where: { $0.string("name") == name }) {
                throw MCPServer.ToolError("A worker named \"\(name)\" is already running.")
            }
            if active.count >= workerLimit {
                throw MCPServer.ToolError("\(active.count) workers are already open (limit "
                    + "\(workerLimit)): "
                    + active.compactMap { $0.string("name") }.joined(separator: ", ")
                    + ". Stop one with stop_worker first.")
            }

            let id = UUID().uuidString
            try owner.appendWorker([
                "id": id,
                "action": "start",
                "name": name,
                "task": task,
                "worktree": arguments["worktree"] as? Bool ?? true,
                "parent": parent,
                "parentName": callerName,
                "requestedAt": ISO8601DateFormatter().string(from: Date()),
                "status": "pending",
            ])

            let deadline = Date().addingTimeInterval(15)
            var entry = owner.worker(id: id)
            while Date() < deadline, entry?.string("status") == "pending" {
                Thread.sleep(forTimeInterval: 1.5)
                entry = owner.worker(id: id)
            }
            guard let entry else { throw MCPServer.ToolError("The request disappeared.") }

            switch entry.string("status") {
            case "running":
                var out = WorkerStatus.describe(entry, live: WorkerStatus.liveSessions())
                out["next"] = "Call wait_for_workers to wait for it."
                return jsonText(out)
            case "failed":
                throw MCPServer.ToolError(entry.string("note") ?? "The worker could not be started.")
            default:
                return "Asked Claude Studio to start \(name), but \(owner.name)'s window is "
                    + "not open, so nothing has started it yet. Check with list_workers."
            }
        },

        MCPServer.Tool(
            name: "list_workers",
            title: "List this session's workers",
            description: "Every worker this session started, with its status: "
                + "starting, working, finished (its turn ended), needs_input "
                + "(asking something), ended, stopped or failed.",
            inputSchema: ["type": "object", "properties": [String: Any](),
                          "additionalProperties": false]
        ) { _ in
            _ = try requireOrchestrator()
            let live = WorkerStatus.liveSessions()
            let all = owner.myWorkers().map { WorkerStatus.describe($0, live: live) }
            return all.isEmpty
                ? "This session has started no workers."
                : jsonText(["workers": all, "limit": workerLimit])
        },

        MCPServer.Tool(
            name: "read_worker",
            title: "Read a worker's screen",
            description: "A worker's status and the last lines of its terminal: what it "
                + "is doing, what it answered, or the question it is asking.",
            inputSchema: ["type": "object",
                          "properties": [
                              "name": ["type": "string", "description": "Worker name."],
                              "lines": ["type": "integer",
                                        "description": "How many lines of its screen (default 80, max 400)."],
                          ] as [String: Any],
                          "required": ["name"],
                          "additionalProperties": false]
        ) { arguments in
            _ = try requireOrchestrator()
            guard let name = arguments.string("name")?.nilIfEmpty else {
                throw MCPServer.ToolError("Which worker?")
            }
            let entry = try findWorker(name)
            let lines = min(max(arguments.int("lines") ?? 80, 10), 400)
            return jsonText(WorkerStatus.describe(entry, live: WorkerStatus.liveSessions(),
                                                  screenLines: lines))
        },

        MCPServer.Tool(
            name: "send_to_worker",
            title: "Send a message to a worker",
            description: "Types a message into a worker and submits it: an answer to its "
                + "question or a follow-up task. While a numbered prompt "
                + "is on screen, a single digit is pressed as a key to pick that option.",
            inputSchema: ["type": "object",
                          "properties": [
                              "name": ["type": "string", "description": "Worker name."],
                              "text": ["type": "string", "description": "What to send."],
                          ] as [String: Any],
                          "required": ["name", "text"],
                          "additionalProperties": false]
        ) { arguments in
            _ = try requireOrchestrator()
            guard let name = arguments.string("name")?.nilIfEmpty,
                  let text = arguments.string("text")?.nilIfEmpty else {
                throw MCPServer.ToolError("Give a worker name and the text to send.")
            }
            let entry = try findWorker(name)
            guard let id = entry.string("id"), let tmux = entry.string("tmux"),
                  WorkerStatus.liveSessions().contains(tmux) else {
                throw MCPServer.ToolError("\(name) is not running.")
            }

            if text.count == 1, text.first?.isNumber == true, WorkerStatus.showsChoice(tmux: tmux) {
                _ = Tmux.run(["send-keys", "-t", tmux, text])
            } else {
                let buffer = "cs-worker-\(id.prefix(8))"
                _ = Tmux.run(["set-buffer", "-b", buffer, "--", text])
                _ = Tmux.run(["paste-buffer", "-p", "-d", "-b", buffer, "-t", tmux])
                Thread.sleep(forTimeInterval: 0.3)
                _ = Tmux.run(["send-keys", "-t", tmux, "Enter"])
            }
            try owner.updateWorker(id: id) { $0["since"] = Date().timeIntervalSince1970 }
            return "Sent to \(name). Call wait_for_workers to wait for its answer."
        },

        MCPServer.Tool(
            name: "wait_for_workers",
            title: "Wait for workers",
            description: "Waits until workers finish their turn, ask something, or end. "
                + "`mode` \"all\" (default) waits for every one named, \"any\" returns at "
                + "the first. Returns early on timeout without failing; call again to keep "
                + "waiting. Finished workers come back with the end of their screen.",
            inputSchema: ["type": "object",
                          "properties": [
                              "names": ["type": "array", "items": ["type": "string"],
                                        "description": "Workers to wait for. Omit for all of yours that are working."],
                              "mode": ["type": "string", "enum": ["all", "any"],
                                       "description": "Default \"all\"."],
                              "timeout_sec": ["type": "integer",
                                              "description": "How long to wait (default 300, max 600)."],
                          ] as [String: Any],
                          "additionalProperties": false]
        ) { arguments in
            _ = try requireOrchestrator()
            let names = (arguments["names"] as? [String])?.compactMap(\.nilIfEmpty) ?? []
            let any = arguments.string("mode") == "any"
            let limit = min(max(arguments.int("timeout_sec") ?? 300, 5), 600)
            let deadline = Date().addingTimeInterval(TimeInterval(limit))

            func targets(_ live: Set<String>) throws -> [[String: Any]] {
                if !names.isEmpty { return try names.map(findWorker) }
                return owner.myWorkers().filter {
                    !WorkerStatus.settled.contains(WorkerStatus.status(of: $0, live: live).0)
                }
            }

            let initial = try targets(WorkerStatus.liveSessions())
            guard !initial.isEmpty else {
                return "No worker is working. list_workers shows them all."
            }
            let ids = initial.compactMap { $0.string("id") }

            var timedOut = false
            while true {
                let live = WorkerStatus.liveSessions()
                let current = ids.compactMap { owner.worker(id: $0) }
                let done = current.filter {
                    WorkerStatus.settled.contains(WorkerStatus.status(of: $0, live: live).0)
                }
                if any ? !done.isEmpty : done.count == current.count { break }
                if Date() >= deadline { timedOut = true; break }
                Thread.sleep(forTimeInterval: 3)
            }

            let live = WorkerStatus.liveSessions()
            let report = ids.compactMap { owner.worker(id: $0) }.map { entry in
                let status = WorkerStatus.status(of: entry, live: live).0
                let lines = status == "finished" || status == "needs_input" ? 40 : 0
                return WorkerStatus.describe(entry, live: live, screenLines: lines)
            }
            var out: [String: Any] = ["workers": report]
            if timedOut { out["note"] = "Timed out; some are still working. Call again to keep waiting." }
            return jsonText(out)
        },

        MCPServer.Tool(
            name: "stop_worker",
            title: "Stop a worker",
            description: "Ends a worker's session and closes its tab. Its worktree and "
                + "commits stay on disk.",
            inputSchema: ["type": "object",
                          "properties": [
                              "name": ["type": "string", "description": "Worker name."],
                          ] as [String: Any],
                          "required": ["name"],
                          "additionalProperties": false]
        ) { arguments in
            _ = try requireOrchestrator()
            guard let name = arguments.string("name")?.nilIfEmpty else {
                throw MCPServer.ToolError("Which worker?")
            }
            let entry = try findWorker(name)
            guard let tmux = entry.string("tmux"), entry.string("status") == "running" else {
                throw MCPServer.ToolError("\(name) is not running.")
            }
            let id = UUID().uuidString
            try owner.appendWorker([
                "id": id,
                "action": "stop",
                "name": name,
                "task": "",
                "worktree": false,
                "parent": entry.string("parent") ?? "",
                "parentName": callerName,
                "target": tmux,
                "requestedAt": ISO8601DateFormatter().string(from: Date()),
                "status": "pending",
            ])
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline, owner.worker(id: id)?.string("status") == "pending" {
                Thread.sleep(forTimeInterval: 1.5)
            }
            return owner.worker(id: id)?.string("status") == "pending"
                ? "Asked Claude Studio to stop \(name); \(owner.name)'s window is not open, so nothing acted yet."
                : "Stopped \(name)."
        },

        MCPServer.Tool(
            name: "apply_worker_changes",
            title: "Apply a worker's changes",
            description: "Copies the uncommitted changes in a worker's worktree into this "
                + "project's checkout, as uncommitted changes — nothing is committed. Nothing is "
                + "touched when they do not apply cleanly. Review them first (read_worker, or "
                + "git diff in the worktree). remove_worktree deletes the worktree and its branch "
                + "afterwards; the worker must have ended or been stopped.",
            inputSchema: ["type": "object",
                          "properties": [
                              "name": ["type": "string", "description": "Worker name."],
                              "remove_worktree": ["type": "boolean",
                                                  "description": "Delete the worktree after applying. Default false."],
                          ] as [String: Any],
                          "required": ["name"],
                          "additionalProperties": false]
        ) { arguments in
            _ = try requireOrchestrator()
            guard let name = arguments.string("name")?.nilIfEmpty else {
                throw MCPServer.ToolError("Which worker?")
            }
            let entry = try findWorker(name)
            guard let worktree = entry.string("worktreePath"),
                  FileManager.default.fileExists(atPath: worktree) else {
                throw MCPServer.ToolError("\(name) has no worktree: it worked in the checkout itself, "
                    + "so its changes are already there.")
            }
            let remove = arguments["remove_worktree"] as? Bool ?? false
            if remove, let tmux = entry.string("tmux"), WorkerStatus.liveSessions().contains(tmux) {
                throw MCPServer.ToolError("\(name) is still open. Stop it with stop_worker first, "
                    + "then call this again.")
            }
            let files = try WorktreeGit.apply(from: worktree, into: owner.url.path)
            var out: [String: Any] = [
                "applied_files": files,
                "result": files == 0
                    ? "\(name)'s worktree has no changes."
                    : "Applied \(files) changed file(s) to the checkout, uncommitted.",
            ]
            if remove { out["worktree"] = WorktreeGit.remove(worktree, in: owner.url.path) }
            return jsonText(out)
        },
    ]
}
