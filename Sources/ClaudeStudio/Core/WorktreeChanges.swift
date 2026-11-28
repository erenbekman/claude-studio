import Foundation

enum WorktreeChanges {

    enum Outcome: Equatable {
        case applied(files: Int)
        case nothing
        case alreadyApplied
        case failed(String)

        var message: String {
            switch self {
            case .applied(let files):
                return "Applied \(files) \(files == 1 ? "file" : "files") to the checkout, uncommitted."
            case .nothing:
                return "The worktree has no changes to apply."
            case .alreadyApplied:
                return "These changes are already in the checkout; nothing was changed."
            case .failed(let reason):
                return reason
            }
        }
    }

    static func apply(from worktree: String, into checkout: String) -> Outcome {
        guard let git = GitChanges.git else { return .failed("git was not found.") }
        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("cs-apply-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let index = temp.appendingPathComponent("index").path
        let patch = temp.appendingPathComponent("changes.patch").path
        let env = ["GIT_INDEX_FILE": index, "GIT_OPTIONAL_LOCKS": "0"]

        for args in [["read-tree", "HEAD"], ["add", "-A"]] {
            let step = Shell.run(git, ["-C", worktree] + args, env: env)
            guard step.status == 0 else { return .failed("Reading the worktree failed: \(step.output)") }
        }
        let names = Shell.run(git, ["-C", worktree, "diff", "--cached", "--name-only", "HEAD"], env: env)
        let files = names.output.split(separator: "\n").count
        guard names.status == 0 else { return .failed("Reading the worktree failed: \(names.output)") }
        guard files > 0 else { return .nothing }
        let diff = Shell.run(git, ["-C", worktree, "diff", "--cached", "--binary",
                                   "--output=\(patch)", "HEAD"], env: env)
        guard diff.status == 0 else { return .failed("Building the patch failed: \(diff.output)") }

        let top = Shell.run(git, ["-C", checkout, "rev-parse", "--show-toplevel"])
        guard top.status == 0 else { return .failed("\(checkout) is not a git checkout.") }
        let root = top.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let check = Shell.run(git, ["-C", root, "apply", "--check", patch])
        guard check.status == 0 else {
            if Shell.run(git, ["-C", root, "apply", "--check", "--reverse", patch]).status == 0 {
                return .alreadyApplied
            }
            return .failed("The changes do not apply cleanly to the checkout, so nothing was "
                           + "changed:\n" + check.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let applied = Shell.run(git, ["-C", root, "apply", patch])
        guard applied.status == 0 else { return .failed("git apply failed: \(applied.output)") }
        return .applied(files: files)
    }

    struct PullRequest {
        var url: URL?
        var message: String
    }

    static func openPullRequest(from worktree: String, into checkout: String,
                                title: String, body: String) -> PullRequest {
        guard let git = GitChanges.git else { return PullRequest(message: "git was not found.") }
        guard let gh = PullRequests.gh else {
            return PullRequest(message: "GitHub CLI (gh) was not found. Install it with: brew install gh")
        }
        let env = ["PATH": Shell.userPath, "GH_PROMPT_DISABLED": "1", "GIT_TERMINAL_PROMPT": "0",
                   "NO_COLOR": "1"]
        func step(_ dir: String, _ args: [String]) -> (status: Int32, output: String) {
            let r = Shell.run(git, ["-C", dir] + args, env: env)
            return (r.status, r.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        func failed(_ step: String, _ output: String) -> PullRequest {
            PullRequest(message: "\(step) failed:\n\(output)")
        }

        let branch = step(worktree, ["rev-parse", "--abbrev-ref", "HEAD"]).output
        let base = step(checkout, ["rev-parse", "--abbrev-ref", "HEAD"]).output
        guard !branch.isEmpty, branch != "HEAD" else { return PullRequest(message: "The worktree is not on a branch.") }
        guard !base.isEmpty, base != "HEAD", base != branch else {
            return PullRequest(message: "The checkout is not on a branch to open the pull request against.")
        }
        guard step(checkout, ["fetch", "origin", base]).status == 0 else {
            return PullRequest(message: "\(base) is not on origin yet. Push it first; the pull request is opened against it.")
        }

        if !step(worktree, ["status", "--porcelain"]).output.isEmpty {
            let added = step(worktree, ["add", "-A"])
            guard added.status == 0 else { return failed("git add", added.output) }
            let committed = step(worktree, ["commit", "-m", title])
            guard committed.status == 0 else { return failed("git commit", committed.output) }
        }
        let ahead = Int(step(worktree, ["rev-list", "--count", "origin/\(base)..HEAD"]).output) ?? 0
        guard ahead > 0 else { return PullRequest(message: "The worktree has nothing that \(base) does not already have.") }

        let pushed = step(worktree, ["push", "-u", "origin", branch])
        guard pushed.status == 0 else { return failed("git push", pushed.output) }

        let existing = Shell.run(gh, ["pr", "view", branch, "--json", "url", "-q", ".url"], cwd: worktree, env: env)
        if existing.status == 0, let url = URL(string: existing.output.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return PullRequest(url: url, message: "Pushed to the existing pull request: \(url.absoluteString)")
        }
        let created = Shell.run(gh, ["pr", "create", "--base", base, "--head", branch,
                                     "--title", title, "--body", body],
                                cwd: worktree, env: env)
        let output = created.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard created.status == 0 else { return failed("gh pr create", output) }
        let link = output.split(whereSeparator: \.isNewline).last.flatMap { URL(string: String($0)) }
        return PullRequest(url: link, message: "Opened a pull request against \(base): \(link?.absoluteString ?? output)")
    }

    static func create(_ name: String, in checkout: String) -> String? {
        guard let git = GitChanges.git else { return "git was not found." }
        let path = checkout + "/.claude/worktrees/" + name
        guard !FileManager.default.fileExists(atPath: path) else { return nil }
        let added = Shell.run(git, ["-C", checkout, "worktree", "add", "-b", "worktree-\(name)", path, "HEAD"])
        return added.status == 0 ? nil : "Creating the worktree failed: \(added.output)"
    }

    static func remove(_ worktree: String, in checkout: String) -> String {
        guard let git = GitChanges.git else { return "git was not found." }
        let branch = Shell.run(git, ["-C", worktree, "rev-parse", "--abbrev-ref", "HEAD"])
            .output.trimmingCharacters(in: .whitespacesAndNewlines)
        let removed = Shell.run(git, ["-C", checkout, "worktree", "remove", "--force", "--force", worktree])
        guard removed.status == 0 else { return "Removing the worktree failed: \(removed.output)" }
        guard branch.hasPrefix("worktree-") else { return "Worktree removed." }
        let deleted = Shell.run(git, ["-C", checkout, "branch", "-d", branch])
        return deleted.status == 0
            ? "Worktree and branch \(branch) removed."
            : "Worktree removed. Branch \(branch) was kept: it has commits that are not merged."
    }
}
