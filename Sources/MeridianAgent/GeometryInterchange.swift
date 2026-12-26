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
        "exportFBX": Operation("Write a posed, static FBX 7.4 ASCII snapshot of the visible mesh parts with UVs, normals and material factors. Rig and animation are baked at the current tick.", required: ["path"], [
            "path": "project-relative .fbx, e.g. @builds/pose.fbx",
            "root": "optional entity whose subtree to export"
        ]),
        "importAlembic": Operation("Read a fixed-topology Ogawa .abc PolyMesh cache as one model and start its Alembic clip, holding the last pose. Use clips or sequence clips to change timing.", required: ["source", "name"], [
            "source": "workspace-relative .abc, or @folder/path inside the project",
            "name": "new entity and asset folder name",
            "parent": "optional entity to attach under, in parent-local space"
        ]),
        "exportAlembic": Operation("Bake visible mesh parts to a Y-up metre Ogawa PolyMesh cache. Samples a private scene copy including the final tick. Changing topology, UVs and visibility are rejected.", required: ["path"], [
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
                let data = try game.exportFBX(root: a.optionalString("root"))
                try data.write(to: url, options: .atomic)
                return Output(path: path, samples: 1, bytes: data.count, objects: nil, seconds: 0)
            default:
                let path = try a.string("path")
                let url = try file(path, suffix: ".abc")
                let ticks: Int? = a.fields["ticks"] == nil ? nil : try a.integer("ticks", default: 0)
                let cache = try game.exportAlembic(root: a.optionalString("root"), ticks: ticks, stride: a.integer("stride", default: 1),
                                                    sequence: a.optionalString("sequence"))
                try cache.data.write(to: url, options: .atomic)
                return Output(path: path, samples: cache.samples, bytes: cache.data.count, objects: cache.objects, seconds: cache.seconds)
            }
        } catch let error as ModelingError {
            throw Fault("\(error)")
        } catch let error as SceneError {
            throw Fault("Scene rejected the interchange: \(error)")
        }
    }
}
