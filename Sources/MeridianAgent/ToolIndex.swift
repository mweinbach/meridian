import Foundation
import Meridian

/// Which operations an MCP server lists as tools. The full list is about
/// 400 KB of schema, which an agent that loads every tool up front pays for
/// before its first message.
public enum ToolListing: String, CaseIterable, Sendable {
    case all, compact
}

/// The short tool list: the operations nearly every session uses, plus two
/// tools that search the catalog and run anything in it.
struct ToolIndex {
    static let find = "findTools"
    static let run = "runTool"
    static let common = [
        "projectOverview", "createProject", "linkProject", "projectFiles", "sceneGraph", "inspect", "world",
        "put", "remove", "editScene", "environment", "camera", "step", "render", "previewAsset", "importAsset",
        "assetInfo", "writeScript", "readScript", "runScript", "save", "load",
    ]
    static let defaultLimit = 12
    static let mostNames = 16
    /// What one `findTools` reply may hold. Agents cut or refuse longer ones.
    static let replyBytes = 24_000

    /// Operations that only read. Agents can run these without asking.
    static let readOnly: Set<String> = [
        "questStatus",
        "libraryEntities", "assetLinks",
        find, "schema", "projectOverview", "projectFiles", "sceneGraph", "inspect", "world", "presented", "assetInfo", "readScript",
        "workBoard", "animatable", "acousticPath", "acoustics", "basinReport", "basinSample", "bodyReport", "cacheSample", "cacheStatus",
        "cast", "castRay", "castShape", "clothReport", "fontInfo", "colliderReport", "deformableReport", "findPath", "fluidContact", "formNodes",
        "ground", "terrainHabitat", "inspectMesh", "jointPosition", "jointReport", "joints", "liquidReport", "oceanHit", "oceanSample", "oceanSurvey",
        "oceanVolumeReport", "oceanVolumeSample", "overlapShape", "physicsIslands", "pick", "ragdollPreset", "sampleEdit", "sampleTrack",
        "shapeDependencies", "shapeTopology", "geometryInfo", "shotReport", "surfaceHit", "terrainPoint", "vibrationReport", "weatherReport",
        "paintInfo", "retopologyInfo", "sculptProbe", "sampleForceField", "sampleMotionPath", "smokeReport", "smokeSample", "particleReport", "listAreaLights", "listDrivers", "evaluateDrivers", "listCollections", "gradeReport", "inspectLUT",
    ]
    /// Operations that change the open scene or add files. Nothing already
    /// on disk is replaced without asking for it.
    private static let additive: Set<String> = [
        "put", "remove", "editScene", "environment", "camera", "step", "previewAsset", "createProject", "linkProject", "writeScript",
        "importAsset", "movieReport", "uvLayout", "groomPreview", "setGrade", "clearGrade", "setCollection", "removeCollection",
    ]

    static func annotations(_ name: String) -> JSON {
        var hints: [String: JSON] = ["openWorldHint": .bool(false), "readOnlyHint": .bool(readOnly.contains(name))]
        if additive.contains(name) || Catalog.sculptCommands[name] != nil { hints["destructiveHint"] = .bool(false) }
        return .object(hints)
    }

    let operations: [String: Operation]

    var instructions: String {
        "Only common operations are listed as tools. \(Self.find) searches the other \(operations.count - Self.common.count) by keyword, "
            + "or returns the exact fields of the ones you name. \(Self.run) runs any of them."
    }

    /// A schema with its larger nested objects reduced to their descriptions.
    /// `findTools` returns them in full.
    static func shallow(_ schema: JSON) -> JSON {
        guard case .object(var root) = schema, case .object(let properties) = root["properties"] else { return schema }
        var trimmed = false
        root["properties"] = .object(properties.mapValues { property in
            guard case .object(let fields) = property, nested(property), size(property) > 300 else { return property }
            trimmed = true
            return .object(fields.filter { $0.key == "type" || $0.key == "description" })
        })
        // A condition can refer to a part that is no longer described.
        if trimmed { for key in ["if", "then", "allOf"] { root[key] = nil } }
        return .object(root)
    }

    /// The first field a shortened schema left out.
    static func trimmed(_ full: JSON, _ short: JSON) -> String {
        guard case .object(let a)? = try? full.at("/properties"), case .object(let b)? = try? short.at("/properties") else { return "" }
        return a.keys.sorted().first { a[$0] != b[$0] } ?? ""
    }

    static func size(_ schema: JSON) -> Int { (try? JSONEncoder().encode(schema).count) ?? 0 }

    private static func nested(_ schema: JSON) -> Bool {
        guard case .object(let fields) = schema else { return false }
        if fields["properties"] != nil { return true }
        return fields["items"].map(nested) ?? false
    }

    var tools: [JSON] {
        let names: JSON = .object(["type": .string("array"), "items": .object(["type": .string("string")]),
                                   "minItems": .integer(1), "maxItems": .integer(Self.mostNames),
                                   "description": .string("operations whose exact fields to return, such as rope, or one field of an operation, such as put.light")])
        return [
            .object([
                "name": .string(Self.find), "annotations": Self.annotations(Self.find),
                "description": .string("Search every Meridian operation by keyword, such as rope, walk cycle or HDR sky. Pass names instead to get the exact fields of operations before using them."),
                "inputSchema": .object([
                    "type": .string("object"), "additionalProperties": .bool(false),
                    "properties": .object([
                        "query": .object(["type": .string("string"), "description": .string("keywords matched against names, descriptions and fields")]),
                        "names": names,
                        "limit": .object(["type": .string("integer"), "minimum": .integer(1), "maximum": .integer(50),
                                          "description": .string("most matches to list, default \(Self.defaultLimit)")]),
                    ]),
                ]),
            ]),
            .object([
                "name": .string(Self.run), "annotations": Self.annotations(Self.run),
                "description": .string("Run any Meridian operation by name, including those not listed as tools."),
                "inputSchema": .object([
                    "type": .string("object"), "additionalProperties": .bool(false), "required": .array([.string("name")]),
                    "properties": .object([
                        "name": .object(["type": .string("string"), "description": .string("operation name from \(Self.find)")]),
                        "arguments": .object(["type": .string("object"), "description": .string("the operation's fields, without op")]),
                    ]),
                ]),
            ]),
        ]
    }

    /// Lowercase words, split at case changes so "ragdollPreset" matches "preset".
    private static func words(_ text: String) -> [String] {
        var result: [String] = [], word = ""
        var wasLower = false
        for c in text {
            let upper = c.isUppercase
            if !c.isLetter && !c.isNumber || upper && wasLower {
                if !word.isEmpty { result.append(word) }
                word = ""
            }
            if c.isLetter || c.isNumber { word += c.lowercased() }
            wasLower = c.isLowercase
        }
        return word.isEmpty ? result : result + [word]
    }

    /// What people coming from other tools call things, in the catalog's words.
    private static let synonyms: [String: [String]] = [
        "armature": ["skeleton"], "bone": ["skeleton", "joint"], "bokeh": ["lens"], "dof": ["lens", "focus"],
        "agx": ["grade", "transform"], "bloom": ["grade", "glare"], "compositor": ["grade", "composite"], "grading": ["grade", "composite"], "lut": ["grade", "lut"],
        "extrude": ["edits", "polygon"], "fog": ["environment"], "fps": ["profile"], "hdri": ["hdr", "environment"],
        "hinge": ["axis", "joint", "bodies"], "hole": ["boolean", "difference"], "ik": ["constraints", "reach"],
        "keyframe": ["key", "track"], "light": ["environment", "lights"], "level": ["scene"], "mocap": ["retarget", "clip"],
        "movie": ["movie", "job"], "ffprobe": ["movie", "report"], "ffmpeg": ["movie", "job"], "ocean": ["environment", "ocean"], "particle": ["liquid"], "plant": ["growth"], "rig": ["skeleton", "bind"],
        "shatter": ["fracture", "cell"], "voronoi": ["fracture", "cell"], "wind": ["force", "field"], "vortex": ["force", "field"],
        "skinning": ["bind", "weights"], "sky": ["environment", "hdr"], "subdivide": ["modifiers", "edits"],
        "subdivision": ["modifiers", "edits"], "sun": ["environment"], "timeline": ["cutscene"], "tree": ["growth", "branching"],
        "video": ["movie"], "weather": ["environment"], "wheel": ["joint"],
    ]
    private static let phrases = ["depth of field": "lens focus", "stop motion": "track step", "motion blur": "shutter job",
                                  "walk cycle": "clip walk", "light probe": "environment indirect"]
    private static let ignored: Set<String> = ["a", "an", "and", "for", "in", "into", "my", "of", "on", "or", "the", "to", "with"]

    /// Operation names, best match first. A word in the name counts most,
    /// then the description, then field names and their text. Words few
    /// operations use count for more than words most of them use.
    func search(_ query: String) -> [String] {
        var query = query.lowercased() == query ? query : Self.words(query).joined(separator: " ")
        for (phrase, terms) in Self.phrases where query.contains(phrase) { query = query.replacingOccurrences(of: phrase, with: terms) }
        let terms = Set(Self.words(query)).subtracting(Self.ignored)
        guard !terms.isEmpty else { return [] }
        func same(_ term: String, _ word: String) -> Double {
            if term == word { return 1 }
            guard term.count > 2, word.count > 2 else { return 0 }
            if term == word + "s" || word == term + "s" { return 0.9 }
            // Other endings: "animate" and "animation", "simulating" and "simulation".
            let shared = zip(term, word).prefix { $0 == $1 }.count
            return shared >= 5 && shared >= max(term.count, word.count) - 4 ? 0.6 : 0
        }
        struct Entry { var name: String; var fields: [(Double, [String])] }
        let entries = operations.map { name, operation in
            Entry(name: name, fields: [
                (8, Self.words(name) + [name.lowercased()]), (3, Self.words(operation.description)),
                (2, operation.fields.keys.flatMap(Self.words)), (0.7, operation.fields.values.flatMap(Self.words)),
            ])
        }
        var scores = [String: Double](), found = [String: Int]()
        for term in terms {
            let stem = term.hasSuffix("s") ? String(term.dropLast()) : term
            let wanted = [(term, 1.0)] + (Self.synonyms[term] ?? Self.synonyms[stem] ?? []).map { ($0, 0.8) }
            let values = entries.map { entry in
                entry.fields.map { weight, words in
                    weight * wanted.map { word, share in share * (words.map { same(word, $0) }.max() ?? 0) }.max()!
                }.max()!
            }
            let rarity = log(1 + Double(entries.count) / Double(1 + values.filter { $0 > 0 }.count))
            for (entry, value) in zip(entries, values) where value > 0 {
                scores[entry.name, default: 0] += value * rarity
                found[entry.name, default: 0] += 1
            }
        }
        // Prefer operations that match every word over one strong word.
        let ranked = scores.map { ($0.key, $0.value * Double(found[$0.key]!) / Double(terms.count)) }
        return ranked.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }.map(\.0)
    }

    /// Names close to one that does not exist.
    func suggestions(_ name: String) -> [String] {
        Array(search(name).prefix(5))
    }

    func listing(query: String, limit: Int) -> JSON {
        let matches = search(query)
        var reply: [String: JSON] = [
            "matches": .integer(matches.count),
            "tools": .array(matches.prefix(limit).map { name in
                .object(["name": .string(name), "description": .string(operations[name]!.description)])
            }),
        ]
        if matches.isEmpty { reply["operations"] = .array(operations.keys.sorted().map(JSON.string)) }
        return .object(reply)
    }
}
