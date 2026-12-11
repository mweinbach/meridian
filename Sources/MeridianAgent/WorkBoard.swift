import Foundation
import Meridian

/// The ledger is tiny compared with scene assets. Hold its directory lock
/// only while claiming, publishing or recording a finished draft. Mesh
/// generation, authoring, rendering and validation run outside that lock.
struct WorkItem: Codable, Sendable {
    enum Status: String, Codable, Sendable { case queued, claimed, submitted, merged, cancelled }
    let task, title, brief, scene: String
    let scopes, dependsOn: [String]
    let parent: String?
    var status = Status.queued
    var worker: String?
    var revision = 0
    var expiresAt: Int?
    var draft: UUID?
    var note: String?
    var changedPaths: [String] = []
    var files: [String] = []

    var expired: Bool { status == .claimed && (expiresAt ?? 0) <= WorkStore.now }
    var available: Bool { status == .queued || expired }
    var reserved: Bool { status == .submitted || (status == .claimed && !expired) }

    func checkRevision(_ expected: Int) throws {
        guard expected == revision else {
            throw Fault("Stale revision for \(task). Read the work board and use revision \(revision).", code: "staleRevision")
        }
    }

    func check(_ args: Arguments, workerRequired: Bool = true) throws {
        try checkRevision(args.integer("revision", default: -1))
        if workerRequired {
            guard status == .claimed, !expired, try args.string("worker") == worker else {
                throw Fault("The active claim for \(task) is missing, expired or owned by another worker.", code: "claimLost")
            }
        }
    }
}

struct WorkBoard: Codable {
    var tasks: [WorkItem] = []

    func index(_ id: String) throws -> Int {
        guard let i = tasks.firstIndex(where: { $0.task == id }) else { throw Fault("No task named \(id)", code: "notFound") }
        return i
    }

    func prerequisites(_ item: WorkItem) -> [String] {
        let children = tasks.filter { $0.parent == item.task && $0.status != .cancelled }.map(\.task)
        return Array(Set(children + item.dependsOn)).sorted()
    }

    func waiting(_ item: WorkItem) -> [String] {
        let done = Set(tasks.lazy.filter { $0.status == .merged }.map(\.task))
        return prerequisites(item).filter { !done.contains($0) }
    }

    func overlaps(_ item: WorkItem) -> [String] {
        tasks.filter { other in
            other.task != item.task && other.scene == item.scene && other.reserved &&
            ScenePatch.overlap(item.scopes, other.scopes)
        }.map(\.task)
    }

    func validateGraph(adding newTasks: Set<String>) throws {
        let ids = Set(tasks.map(\.task))
        guard ids.count == tasks.count else { throw Fault("Task IDs must be unique in the project") }
        let cancelled = Set(tasks.lazy.filter { $0.status == .cancelled }.map(\.task))
        var edges: [String: Set<String>] = [:]
        for task in tasks {
            if let parent = task.parent {
                let p = tasks[try index(parent)]
                guard p.scene == task.scene else { throw Fault("Parent and child must target the same level") }
                // Cancelling a parent leaves existing children with their
                // owners. Only newly delegated work needs an unfinished parent.
                if newTasks.contains(task.task) && (p.status == .merged || p.status == .cancelled) {
                    throw Fault("Cannot add child work to a finished parent")
                }
            }
            let required = Set(prerequisites(task))
            if let missing = required.subtracting(ids).sorted().first { throw Fault("Unknown dependency: \(missing)") }
            if task.status != .cancelled, let id = required.intersection(cancelled).sorted().first {
                throw Fault("Cannot depend on cancelled task \(id)")
            }
            // A claimed parent may delegate disjoint work. If a descendant
            // needs its reserved scope, neither can finish until it is released.
            edges[task.task] = task.available ? required.union(overlaps(task)) : required
        }
        while !edges.isEmpty {
            let ready = Set(edges.keys.filter { edges[$0]?.isEmpty == true })
            guard !ready.isEmpty else {
                throw Fault("Task dependencies, parent links or reserved scopes form a cycle. Release overlapping work before delegating.")
            }
            for key in ready { edges.removeValue(forKey: key) }
            for key in Array(edges.keys) { edges[key]?.subtract(ready) }
        }
    }

    struct View: Encodable {
        let activeScene: String
        let tasks: [WorkItem]
        let ready, expired: [String]
        let blockedBy: [String: [String]]
    }

    func view(scene: String, task: String? = nil) throws -> View {
        let rows = try task.map { [tasks[try index($0)]] } ?? tasks
        var ready: [String] = [], expired: [String] = [], blocked: [String: [String]] = [:]
        for item in rows {
            if item.expired { expired.append(item.task) }
            guard item.status != .merged && item.status != .cancelled else { continue }
            let blockers = Set(waiting(item) + (item.available ? overlaps(item) : [])).sorted()
            if !blockers.isEmpty { blocked[item.task] = blockers }
            else if item.available && item.scene == scene { ready.append(item.task) }
        }
        return View(activeScene: scene, tasks: rows, ready: ready, expired: expired, blockedBy: blocked)
    }
}

struct WorkStore {
    let project: GameProject
    let scene: String
    private let ledger = ".meridian/work.json"
    static var now: Int { Int(Date().timeIntervalSince1970) }

    func read() throws -> WorkBoard {
        let url = try project.resolve(ledger)
        guard FileManager.default.fileExists(atPath: url.path) else { return WorkBoard() }
        return try JSONDecoder().decode(WorkBoard.self, from: Data(contentsOf: url))
    }

    func update<Result>(_ body: (inout WorkBoard) throws -> Result) throws -> Result {
        try project.withExclusiveAccess {
            guard try GameProject(opening: project.root).manifest == project.manifest else {
                throw Fault("Project folders or settings changed. Relink before updating the board.", code: "projectConflict")
            }
            var board = try read()
            let result = try body(&board)
            let file = try project.resolve(ledger)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            try encoder.encode(board).write(to: file, options: .atomic)
            return result
        }
    }

    func item(_ args: Arguments) throws -> WorkItem {
        let board = try read()
        let item = try board.tasks[board.index(args.string("task"))]
        guard item.scene == scene else { throw Fault("Open \(item.scene) to work on \(item.task)") }
        return item
    }

    func path(_ id: UUID, _ file: String? = nil) throws -> URL {
        try project.resolve(".meridian/drafts/" + id.uuidString + (file.map { "/" + $0 } ?? ""))
    }

    func discard(_ id: UUID?) {
        guard let id, let dir = try? path(id) else { return }
        try? FileManager.default.removeItem(at: dir)
    }

    func checkpoint(_ id: UUID, base: Data) throws {
        let files = try path(id, "files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        try base.write(to: path(id, "base.scene.json"), options: .withoutOverwriting)
    }

    private func carryRecipe(from id: UUID?, to next: UUID) throws {
        guard let id else { return }
        let source = try path(id, "commands.jsonl")
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        try FileManager.default.createDirectory(at: path(next), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: source, to: path(next, "commands.jsonl"))
    }

    func plan(_ a: Arguments) throws -> WorkBoard.View {
        let jobs = try Catalog.workSpec.decode(a.array("tasks"), at: "tasks") { entry in
            let id = try entry.string("task"), title = try entry.string("title")
            let scopes = try entry.strings("scopes")
            guard !id.isEmpty, !title.isEmpty, !scopes.isEmpty, scopes.allSatisfy({
                $0.hasPrefix("/") && $0.count > 1 && !$0.dropLast().contains("*")
            }) else { throw Fault("Provide a task, title and logical scopes such as /entities/Pier*") }
            return try WorkItem(task: id, title: title, brief: entry.string("brief", default: ""),
                                scene: scene, scopes: scopes, dependsOn: entry.fields["dependsOn"] == nil ? [] : entry.strings("dependsOn"),
                                parent: entry.optionalString("parent"))
        }
        guard !jobs.isEmpty else { throw Fault("Add at least one task") }
        return try update { board in
            board.tasks.append(contentsOf: jobs)
            try board.validateGraph(adding: Set(jobs.map(\.task)))
            return try board.view(scene: scene)
        }
    }

    func claim(_ a: Arguments) throws -> WorkItem {
        let worker = try a.string("worker"), id = try a.optionalString("task")
        let duration = try a.integer("leaseSeconds", default: 3600)
        guard !worker.isEmpty, (30...86400).contains(duration) else { throw Fault("Use a worker name and 30...86400 lease seconds") }
        guard id != nil || a.fields["revision"] == nil else { throw Fault("Specify the task to renew its lease") }
        var previous: UUID?, created: UUID?
        do {
            let item = try update { board -> WorkItem in
                let index: Int
                if let id { index = try board.index(id) }
                else if let next = try board.view(scene: scene).ready.first { index = try board.index(next) }
                else { throw Fault("No unblocked work is available for \(scene)", code: "noReadyWork") }
                var item = board.tasks[index]
                guard item.scene == scene else { throw Fault("Open \(item.scene) to claim this task") }
                if a.fields["revision"] != nil {
                    try item.check(a)
                } else {
                    let blockers = board.waiting(item) + board.overlaps(item)
                    guard item.available, blockers.isEmpty else {
                        let detail = blockers.isEmpty ? item.status.rawValue : "blocked by " + blockers.joined(separator: ", ")
                        throw Fault("\(item.task) is \(detail)", code: "workBusy")
                    }
                    let checkout = UUID()
                    created = checkout
                    try checkpoint(checkout, base: Data(contentsOf: project.resolve(scene)))
                    previous = item.draft
                    try carryRecipe(from: previous, to: checkout)
                    item.draft = checkout
                    item.status = .claimed
                    item.worker = worker
                    item.changedPaths = []
                    item.files = []
                }
                item.expiresAt = Self.now + duration
                item.revision += 1
                board.tasks[index] = item
                return item
            }
            discard(previous)
            return item
        } catch {
            discard(created)
            throw error
        }
    }

    func release(_ a: Arguments) throws -> WorkItem {
        let id = try a.string("task"), cancel = try a.bool("cancel", default: false)
        var previous: UUID?, pending: UUID?
        defer { discard(pending) }
        let next = try update { board -> WorkItem in
            let i = try board.index(id)
            var item = board.tasks[i]
            guard item.scene == scene && item.status != .merged && item.status != .cancelled else {
                throw Fault("Only unfinished work in the active level can be released")
            }
            try item.check(a, workerRequired: item.status == .claimed && !item.expired)
            if cancel {
                guard !board.tasks.contains(where: { $0.dependsOn.contains(id) && $0.status != .cancelled && $0.status != .merged }) else {
                    throw Fault("Resolve dependent tasks before cancelling \(id)")
                }
            }
            previous = item.draft
            if !cancel, let old = item.draft, FileManager.default.fileExists(atPath: try path(old, "commands.jsonl").path) {
                let next = UUID()
                pending = next
                try carryRecipe(from: old, to: next)
            }
            item.draft = pending
            item.status = cancel ? .cancelled : .queued
            item.revision += 1
            item.worker = nil
            item.expiresAt = nil
            item.changedPaths = []
            item.files = []
            item.note = try a.optionalString("note")
            board.tasks[i] = item
            return item
        }
        pending = nil
        discard(previous)
        return next
    }
}

extension Arguments {
    func strings(_ key: String) throws -> [String] {
        try array(key).map { entry in
            guard case .string(let string) = entry else { throw Fault("\(key) must contain strings") }
            return string
        }
    }
}
