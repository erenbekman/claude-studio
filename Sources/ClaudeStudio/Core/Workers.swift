import Foundation

struct WorkerRequest: Identifiable, Hashable, Codable {
    enum Action: String, Codable {
        case start, stop
    }

    enum Status: String, Codable {
        case pending, running, ended, failed, stopped, done
    }

    var id: String
    var action: Action
    var name: String
    var task: String
    var worktree: Bool
    var parent: String
    var parentName: String
    var target: String?
    var tmux: String?
    var worktreePath: String?
    var requestedAt: Date
    var status: Status
    var note: String?
    var since: Double?

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? box.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        id           = value(.id, UUID().uuidString)
        action       = Action(rawValue: value(.action, "start")) ?? .start
        name         = value(.name, "worker")
        task         = value(.task, "")
        worktree     = value(.worktree, true)
        parent       = value(.parent, "")
        parentName   = value(.parentName, "")
        target       = value(.target, nil as String?)
        tmux         = value(.tmux, nil as String?)
        worktreePath = value(.worktreePath, nil as String?)
        requestedAt  = value(.requestedAt, Date())
        status       = Status(rawValue: value(.status, "pending")) ?? .pending
        note         = value(.note, nil as String?)
        since        = value(.since, nil as Double?)
    }
}

@MainActor
enum Workers {

    static func read(_ project: Project) -> [WorkerRequest] {
        guard let data = try? Data(contentsOf: Paths.workerRequests(project)) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([WorkerRequest].self, from: data)) ?? []
    }

    static func write(_ requests: [WorkerRequest], to project: Project) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(requests) else { return }
        Paths.writeAtomically(data, to: Paths.workerRequests(project))
    }

    static func update(_ id: String, in project: Project,
                       _ change: (inout WorkerRequest) -> Void) {
        var all = read(project)
        guard let index = all.firstIndex(where: { $0.id == id }) else { return }
        change(&all[index])
        let cutoff = Date().addingTimeInterval(-86_400)
        let kept = all.filter { request in
            request.status == .pending || request.status == .running || request.requestedAt > cutoff
        }
        write(kept, to: project)
    }

    static func slug(_ name: String) -> String {
        var out = ""
        for scalar in name.lowercased().unicodeScalars {
            let keep = scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)
            out.append(keep ? Character(scalar) : "-")
        }
        let joined = out.split(separator: "-").joined(separator: "-")
        let short = String(joined.prefix(24))
        return short.isEmpty ? "worker" : short
    }
}
