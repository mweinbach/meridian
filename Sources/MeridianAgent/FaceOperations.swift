import Foundation
import Meridian

extension Catalog {
    static let faceBinding = Operation("One expression or viseme driver. Choose shape, node + target, or joint.",
                                       required: ["control"], [
        "control": "case-sensitive input label", "shape": "shape key or named glTF morph, across meshes",
        "node": "glTF mesh node name", "target": "zero-based morph index on node",
        "joint": "joint name, e.g. Jaw", "axis": "yaw | pitch (default) | roll",
        "gain": "signed weight delta or radians, defaults to 1 for shapes and 0.35 for joints"
    ])
    static let faceDocument = Operation("One or both streams of source timestamps in seconds; settings use 60 Hz ticks.", [
        "cues": "ordered non-overlapping faceCue intervals", "samples": "ordered faceSample frames",
        "offset": "signed clip offset in ticks", "blend": "crossfade half-width in ticks, default 2",
        "smoothing": "box smoothing radius in ticks, default 0", "strength": "gain, default 1"
    ])
    static let faceCue = Operation("One speech interval.", required: ["start", "end", "control"], [
        "start": "first source second", "end": "end second, greater than start",
        "control": "viseme, phoneme or sil for silence", "strength": "activation 0...1, default 1"
    ])
    static let faceSample = Operation("One capture frame.", required: ["time", "weights"], [
        "time": "timestamp in seconds", "weights": "control name to -1...1 weight, e.g. blink or lookLeft"
    ])
}

private struct FaceMapInfo: Encodable {
    let bindings: [FaceBinding]
    let morphs: [FaceMorph]
    let joints: [String]
    let overrides: [String]
}

private struct FaceReceipt: Encodable {
    let name: String
    let from, through, outputs: Int
    let controls, unmapped: [String]
    let preview: PoseClip?
}

extension AgentSession {
    func faceOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        let id = try a.string("entity")
        guard let actor = game.entities[id] else { throw Fault("No entity \(id)", code: "notFound") }
        if op == "faceMap" {
            if a.fields["bindings"] != nil {
                let map: [FaceBinding] = try a.array("bindings").enumerated().map { i, binding in
                    try Catalog.decodePose(binding, "faceBinding", at: "bindings[\(i)]")
                }
                try game.setFaceMap(map.isEmpty ? nil : map, on: id)
                return changed(map)
            }
            return FaceMapInfo(bindings: actor.faceMap ?? [], morphs: game.model(actor.mesh)?.faceMorphs ?? [],
                               joints: try game.jointNames(model: actor.mesh), overrides: (actor.shapeKeys ?? [:]).keys.sorted())
        }

        let name = try a.string("clip")
        guard ["take", "path", "envelope"].filter({ a.fields[$0] != nil }).count == 1 else {
            throw Fault("Give exactly one of take, path or envelope")
        }
        var take: FaceTake
        if let key = try a.optionalString("envelope") {
            guard let sound = game.sound(key) else { throw Fault("No sound \(key)", code: "notFound") }
            take = .jawEnvelope(sound)
        } else {
            let value: JSON
            if let path = try a.optionalString("path") {
                let url = try file(path, suffix: ".json")
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                guard data.count <= 32 * 1024 * 1024 else { throw Fault("Face JSON must fit in 32 MiB") }
                value = try JSONDecoder().decode(JSON.self, from: data)
            } else if let inline = a.fields["take"] { value = inline }
            else { throw Fault("Expected a face take") }
            take = try Catalog.decodePose(value, "faceTake", at: "take")
        }
        if a.fields["offset"] != nil { take.offset = try a.integer("offset", default: 0) }
        if a.fields["blend"] != nil { take.blend = try a.integer("blend", default: 2) }
        if a.fields["smoothing"] != nil { take.smoothing = try a.integer("smoothing", default: 0) }
        if a.fields["strength"] != nil { take.strength = try a.double("strength", default: 1, in: 0...2) }
        let preview = try a.bool("preview", default: false)
        let result = try game.faceBake(take, for: id, clip: name)
        let report = FaceReceipt(name: name, from: result.from, through: result.through, outputs: result.outputs,
                                 controls: result.controls, unmapped: result.unmapped, preview: preview ? result.clip : nil)
        if preview { return report }
        try game.setPoseClip(result.clip, named: name)
        return changed(report)
    }
}
