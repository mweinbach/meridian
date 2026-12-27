import Foundation
import Meridian

/// Record-level changes, keyed by ID instead of saved array position. Each
/// environment setting can be owned independently. Two edits to a single
/// entity are deliberately reviewed together, including removals.
struct ScenePatch {
    struct Change: Encodable {
        let path: String
        let before, current, after: JSON?
        var action: String { before == nil ? "add" : after == nil ? "remove" : "update" }
    }
    private static let groups: Set<String> = [
        "entities", "environment", "meridianAssets", "shapes", "cutscenes", "joints", "bodyJoints", "couplings", "ragdolls",
        "routes", "triggers", "logic", "slides", "footstepSounds", "clothMotion", "groomMotion", "liquidStates",
        "garmentMotion", "basinStates", "environmentPresets", "physics", "physicalMaterials", "visualMaterials"
    ]
    let changes: [Change]
    let conflicts: [String]
    private let result: [String: JSON]

    // Text reviews and stages of canonical snapshots need just the diff.
    // Defer encoding until a caller needs the combined scene.
    var merged: Data {
        get throws {
            guard case .object(let table) = result["entities"] else { throw Fault("Missing entity table") }
            var document = result
            document["entities"] = .array(table.keys.sorted().compactMap { table[$0] })
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return try encoder.encode(document)
        }
    }

    private static func pointer(_ group: String, _ name: String) -> String {
        let key = name.replacingOccurrences(of: "~", with: "~0").replacingOccurrences(of: "/", with: "~1")
        return "/" + (group == "meridianAssets" ? "assets" : group) + "/" + key
    }

    private static func document(_ data: Data) throws -> [String: JSON] {
        var root = try JSONDecoder().decode([String: JSON].self, from: data)
        guard case .array(let entities) = root["entities"] else { throw Fault("Missing entity list in project scene") }
        var table = [String: JSON]()
        for item in entities {
            guard case .object(let fields) = item, case .string(let name) = fields["id"], table[name] == nil else {
                throw Fault("Invalid or duplicate entity in project scene")
            }
            table[name] = item
        }
        root["entities"] = .object(table)
        return root
    }

    /// A worker editing the density does not own every placed instance.
    /// Ignore only fields which the loader recomputes from a material.
    /// Position, scale, manual mass, the binding and any other body settings
    /// still participate in normal entity conflicts.
    private static func authored(_ item: JSON?, in scene: [String: JSON]) -> JSON? {
        guard case .object(var e) = item, case .object(var body) = e["body"] else { return item }
        if e["physicalMaterial"] == nil {
            guard case .string(let key) = e["texture"], case .object(let files) = scene["meridianAssets"],
                  case .object(let texture) = files[key], texture["physicalMaterial"] != nil else { return item }
        }
        body["friction"] = nil
        body["restitution"] = nil
        if body["solidFraction"] != nil { body["mass"] = nil }
        e["body"] = .object(body)
        return .object(e)
    }

    init(base: Data, proposal: Data, current: Data) throws {
        let original = try Self.document(base), proposed = try Self.document(proposal)
        var result = try current == base ? original : Self.document(current)
        var changes = [Change](), conflicts = [String]()
        func record(_ path: String, _ a: JSON?, _ b: JSON?, _ now: JSON?) {
            changes.append(Change(path: path, before: a, current: now, after: b))
            if now != a && now != b { conflicts.append(path) }
        }
        for key in Set(original.keys).union(proposed.keys).sorted() where original[key] != proposed[key] {
            guard Self.groups.contains(key) else {
                record("/" + key, original[key], proposed[key], result[key])
                result[key] = proposed[key]
                continue
            }
            func fields(_ doc: [String: JSON]) throws -> [String: JSON] {
                guard let field = doc[key], field != .null else {
                    // Older levels can omit the environment. Game.load uses
                    // the standard lighting, including its required fields.
                    if key == "environment" {
                        return try JSONDecoder().decode([String: JSON].self, from: JSONEncoder().encode(SceneEnvironment()))
                    }
                    if key == "physics" {
                        return try JSONDecoder().decode([String: JSON].self, from: JSONEncoder().encode(WorldPhysics()))
                    }
                    return [:]
                }
                guard case .object(let value) = field else { throw Fault("Invalid \(key) in scene") }
                return value
            }
            let a = try fields(original), b = try fields(proposed)
            var live = try fields(result)
            for name in Set(a.keys).union(b.keys).sorted() where a[name] != b[name] {
                let path = Self.pointer(key, name)
                if key == "entities" {
                    let left = Self.authored(a[name], in: original)
                    let right = Self.authored(b[name], in: proposed)
                    guard left != right else { continue }
                    let now = Self.authored(live[name], in: result)
                    changes.append(Change(path: path, before: a[name], current: live[name], after: b[name]))
                    if now != left && now != right { conflicts.append(path) }
                } else {
                    record(path, a[name], b[name], live[name])
                }
                live[name] = b[name]
            }
            result[key] = live.isEmpty && proposed[key] == nil ? nil : .object(live)
        }
        // A worker can add a child while another removes its parent. These
        // writes have different paths, but the combination cannot be loaded.
        if case .object(let table) = result["entities"] {
            for case .object(let entity) in table.values {
                if case .string(let parent) = entity["parent"], table[parent] == nil {
                    conflicts.append(Self.pointer("entities", parent))
                }
            }
        }
        if case .object(let shapes) = result["shapes"], case .object(let assets) = result["meridianAssets"] {
            for key in shapes.keys where assets[key] != nil {
                conflicts.append(Self.pointer("shapes", key))
                conflicts.append(Self.pointer("meridianAssets", key))
            }
        }
        self.result = result
        self.changes = changes.sorted { $0.path < $1.path }
        self.conflicts = Set(conflicts).sorted()
    }

    func checkScopes(_ scopes: [String]) throws {
        let outside = changes.map(\.path).filter { path in
            !scopes.contains { scope in Self.matches(scope, path) }
        }
        if !outside.isEmpty {
            throw Fault("Outside assigned scope: " + outside.prefix(12).joined(separator: ", "), code: "outsideScope")
        }
    }

    static func matches(_ scope: String, _ path: String) -> Bool {
        scope.hasSuffix("*") ? path.hasPrefix(scope.dropLast()) : scope == path
    }

    static func overlap(_ a: [String], _ b: [String]) -> Bool {
        a.contains { lhs in b.contains { rhs in matches(lhs, rhs) || matches(rhs, lhs) } }
    }
}
