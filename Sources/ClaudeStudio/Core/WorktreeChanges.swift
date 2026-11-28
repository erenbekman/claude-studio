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
