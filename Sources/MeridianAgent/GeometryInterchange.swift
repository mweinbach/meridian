import Foundation
import Meridian

extension Catalog {
    static let geometryInterchange: [String: Operation] = [
        "importFBX": Operation("Read a binary or ASCII FBX into a portable model, place one entity and play the first or named take. Returns parts, materials, joint names, clips, durations and warnings.", required: ["source", "name"], [
            "source": "workspace-relative .fbx, or @folder/path inside the project",
            "name": "new entity and asset folder name",
            "parent": "optional entity to attach under, in parent-local space",
            "clip": "optional take to play in a loop, default first"
        ]),
        "exportFBX": Operation("Write an ASCII FBX snapshot or animated hierarchy with bind geometry, linear skins, morphs, sampled takes and embedded base color. Reports take names and losses.", required: ["path"], [
            "path": "project-relative .fbx, e.g. @builds/pose.fbx",
            "root": "optional entity whose subtree to export",
            "mode": "snapshot (default, current pose) or animated (all model takes unless clip, ticks or sequence supplied)",
            "clip": "one model take by name, mutually exclusive with ticks and sequence",
            "ticks": "bake a scene take for 0...216000 simulated ticks from the current state or sequence start",
            "stride": "ticks per sample, 1...600, default 1",
            "sequence": "sequence to play from tick zero, default full sequence"
        ]),
        "importAlembic": Operation("Read an Ogawa PolyMesh cache with animated UVs and changing topology. Hold the preceding mesh across topology cuts and the last pose at the end.", required: ["source", "name"], [
            "source": "workspace-relative .abc, or @folder/path inside the project",
            "name": "new entity and asset folder name",
            "parent": "optional entity to attach under, in parent-local space"
        ]),
        "exportAlembic": Operation("Bake visible mesh parts including changing topology and UVs to a Y-up metre Ogawa PolyMesh cache. Includes the final tick. The visible object set must be stable.", required: ["path"], [
            "path": "project-relative .abc, e.g. @builds/cloth.abc",
            "root": "optional entity whose subtree to export",
            "ticks": "simulated ticks after the starting pose, 0...216000, default still or sequence length",
            "stride": "ticks per sample, 1...600, default 1",
            "sequence": "optional sequence to play from tick zero"
        ])
    ]
}

extension AgentSession {
    func geometryInterchange(_ operation: String, _ a: Arguments) throws -> any Encodable {
        struct Output: Encodable {
            let path: String
            let samples, bytes: Int
            let objects: [String]?
            let seconds: Double
            let takes: [String]?
            let warnings: [String]
        }
        do {
            switch operation {
            case "importFBX", "importAlembic":
                let source = try a.string("source")
                let url = source.hasPrefix("@") ? try SceneAsset.resolve(expanded(source), root: root) : try workspaceURL(source)
                let folder = try expanded("@models")
                let models = folder.hasPrefix("@") ? "models" : folder
                let name = try a.string("name"), parent = try a.optionalString("parent")
                if operation == "importFBX" {
                    return changed(try game.importFBX(from: url, assetRoot: root, name: name, modelFolder: models,
                                                      parent: parent, clip: a.optionalString("clip")))
                }
                return changed(try game.importAlembic(from: url, assetRoot: root, name: name, modelFolder: models, parent: parent))
            case "exportFBX":
                let path = try a.string("path")
                let url = try file(path, suffix: ".fbx")
                let mode = try a.optionalString("mode") ?? "snapshot"
                if mode == "animated" {
                    let ticks: Int? = a.fields["ticks"] == nil ? nil : try a.integer("ticks", default: 0)
                    let bake = try game.exportAnimatedFBX(root: a.optionalString("root"), ticks: ticks,
                                                          stride: a.integer("stride", default: 1),
                                                          sequence: a.optionalString("sequence"), clip: a.optionalString("clip"))
                    try bake.data.write(to: url, options: .atomic)
                    return Output(path: path, samples: bake.samples, bytes: bake.data.count, objects: nil,
                                  seconds: bake.seconds, takes: bake.takes, warnings: bake.warnings)
                }
                guard mode == "snapshot", ["clip", "ticks", "stride", "sequence"].allSatisfy({ a.fields[$0] == nil }) else {
                    throw Fault("Use mode animated for FBX takes, ticks, stride or sequence. Snapshot writes only the current pose.")
                }
                let data = try game.exportFBX(root: a.optionalString("root"))
                try data.write(to: url, options: .atomic)
                return Output(path: path, samples: 1, bytes: data.count, objects: nil, seconds: 0, takes: [],
                              warnings: ["Snapshot flattens hierarchy, joints and morphs into the current pose. Motion and textures are omitted."])
            default:
                let path = try a.string("path")
                let url = try file(path, suffix: ".abc")
                let ticks: Int? = a.fields["ticks"] == nil ? nil : try a.integer("ticks", default: 0)
                let cache = try game.exportAlembic(root: a.optionalString("root"), ticks: ticks, stride: a.integer("stride", default: 1),
                                                    sequence: a.optionalString("sequence"))
                try cache.data.write(to: url, options: .atomic)
                return Output(path: path, samples: cache.samples, bytes: cache.data.count, objects: cache.objects,
                              seconds: cache.seconds, takes: nil, warnings: cache.warnings)
            }
        } catch let error as ModelingError {
            throw Fault("\(error)")
        } catch let error as SceneError {
            throw Fault("Scene rejected the interchange: \(error)")
        }
    }
}
