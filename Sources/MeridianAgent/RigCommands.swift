import Foundation
import Meridian

extension Catalog {
    static let maximumWeightEdits = 256

    static let skeletonValue = Operation("Named joints in a forest. Stored parents before children.", required: ["joints"], [
        "joints": "array of skeletonJoint, at most \(Skeleton.maximumJoints)"
    ])
    static let skeletonJoint = Operation("One joint. The rest transform is relative to its parent, or to model space for a root.",
                                         required: ["name"], [
        "name": "joint name, unique in the skeleton", "parent": "parent joint; omit for a root",
        "position": "[x,y,z] rest translation in meters, default zero", "rotation": "[x,y,z,w] rest rotation, default identity",
        "scale": "[x,y,z] rest scale, default one", "tail": "[x,y,z] display tip in the joint's axes; a leaf with a tail weights as a bone",
        "limit": "skeletonLimit applied whenever a constraint runs on the actor"
    ])
    static let skeletonLimit = Operation("Yaw, pitch and roll bounds from rest in radians.", required: ["min", "max"], [
        "min": "[yaw,pitch,roll] ≥ -2π", "max": "[yaw,pitch,roll] ≤ 2π"
    ])
    static let skinBinding = Operation("A shape skinned to a skeleton. Weights and keys index the cage: the shape after its stack, before trailing subdivide edits.",
                                       required: ["shape", "skeleton", "vertices", "weights"], [
        "shape": "shape recipe name", "skeleton": "skeleton name", "vertices": "cage vertex count the weights were authored for",
        "weights": "array of jointWeights, normalised per vertex and capped at \(SkinBinding.maximumInfluences) influences; a vertex without weight follows the first joint",
        "keys": "array of shapeKeyValue", "skinning": "linear (default) | dualQuaternion"
    ])
    static let jointWeights = Operation("One joint's influence on listed cage vertices.", required: ["joint", "vertices", "weights"], [
        "joint": "skeleton joint", "vertices": "ascending cage vertex indices", "weights": "one positive weight per vertex"
    ])
    static let shapeKeyValue = Operation("Offsets added to cage vertices before skinning, scaled by the key's value.", required: ["name", "vertices", "offsets"], [
        "name": "key name, unique in the binding", "vertices": "ascending cage vertex indices", "offsets": "one [x,y,z] meters per vertex, measured from the base cage",
        "value": "resting value, default 0", "relativeTo": "another key whose offsets are subtracted",
        "minimum": "slider low, default 0, ≥ -10", "maximum": "slider high, default 1, ≤ 10"
    ])
    static let weightEdit = Operation("One weight edit. Touched vertices end normalised with at most \(SkinBinding.maximumInfluences) influences.",
                                      required: ["kind"], [
        "kind": WeightEdit.kinds.joined(separator: " | "), "joint": "joint for set, add, subtract; optional for smooth and prune",
        "select": "PolySelector on the cage, default every vertex", "amount": "weight for set, add and subtract; blend 0...1 for smooth; threshold for prune",
        "count": "smooth passes 1...32, or influences kept by limit",
        "point": "[x,y,z] brush centre in the shape's space", "radius": "brush radius in meters; without point, falloff distance around the selection",
        "falloff": "smooth (default) | linear | sharp | root | constant", "axis": "mirror axis x (default) | y | z",
        "side": "mirror source side: positive (default) | negative",
        "autoNormalize": "rebalance other joints to sum to 1 on touched vertices, default true"
    ])

    static let rigCommands: [String: Operation] = [
        "skeleton": Operation("List skeletons, or get, set, build from a skinned model's joints, or remove (skeleton: null) one.", [
            "name": "skeleton name; omit to list", "skeleton": "skeletonValue or null", "fromModel": "skinned model asset key to copy joints from",
            "fromShape": "skin shape to build joints from: one per graph point, named by the graph's names"
        ]),
        "editSkeleton": Operation("Edit one joint of a skeleton (or symmetrize sided chains). Bound shapes are rebuilt and keep their weights.",
                                  required: ["skeleton", "action"], [
            "skeleton": "skeleton name", "action": "add | insert | remove | rename | reparent | move | mirror | roll | subdivide | symmetrize",
            "joint": "joint to edit (required except for symmetrize); the new joint for add and insert; the chain root for mirror",
            "parent": "add, reparent: parent joint, null for a root", "above": "insert: the child the new joint goes above",
            "head": "add, insert, move: [x,y,z] position in model space", "position": "add, move: [x,y,z] local rest translation",
            "rotation": "add, move: [x,y,z,w] local rest rotation", "turn": "add, move: [yaw,pitch,roll] radians instead of rotation",
            "scale": "add, move: [x,y,z] local rest scale", "tail": "add, move: [x,y,z] tip in the joint's axes, null to clear",
            "limit": "add, move: skeletonLimit, null to clear", "to": "rename: new name; subdivide: optional new midpoint joint name",
            "rewriteReferences": "rename: rewrite pose stacks, reach tracks, entity joint attachments and ragdolls referencing the joint, default true",
            "childrenFollow": "move, roll: carry the subtree along instead of leaving children in place, default false",
            "angle": "roll: rotation angle in radians about the joint's local +Y bone axis",
            "axis": "mirror, symmetrize: x (default) | y | z",
            "side": "symmetrize: source side positive (default) | negative"
        ]),
        "bind": Operation("List bindings, get one, bind a shape to a skeleton with automatic weights, store explicit weights (binding), or unbind (binding: null). A binding is a model asset: put an entity with mesh set to its name.", [
            "name": "binding and model asset key; omit to list", "shape": "shape recipe to skin", "skeleton": "skeleton name",
            "weights": "heat (default) | distance", "smoothing": "smoothing passes 0...32, default 2",
            "joints": "joints allowed to carry weight, default all", "skinning": "linear (default) | dualQuaternion",
            "binding": "skinBinding or null"
        ]),
        "weights": Operation("Read a binding's cage vertex weights and per-joint totals, and where an entity's pose puts each vertex.",
                             required: ["binding"], [
            "binding": "binding name", "select": "PolySelector on the rest cage, default every vertex", "limit": "vertices listed, 0...4096, default 64",
            "entity": "an entity drawing the binding: each vertex also reports posed, its world position as presented",
            "sequence": "sequence the pose is read on, with entity", "tick": "sequence or world tick, default now",
            "expect": "[x,y,z] where the one selected vertex must be posed, or the operation fails with assertionFailed",
            "tolerance": "meters allowed from expect, default 0.001"
        ]),
        "editWeights": Operation("Apply weight edits in order as one change.", required: ["binding", "edits"], [
            "binding": "binding name", "edits": "array of weightEdit, at most \(maximumWeightEdits)"
        ]),
        "shapeKey": Operation("List, create or change shape keys of a binding. Animate one with a track on path shapeKey.<name>.",
                              required: ["binding"], [
            "binding": "binding name", "action": "list (default) | set | duplicate | remove | rename | move | mirror | value",
            "name": "key name", "edits": "set: PolyEdits applied to the cage that move vertices without changing topology",
            "from": "set: shape whose cage has the same topology", "vertices": "set: cage vertex indices", "offsets": "set: one [x,y,z] per vertex",
            "value": "set, value: resting value, or the entity's value; null with entity returns it to the resting value",
            "relativeTo": "set: key to measure from, null for the base", "minimum": "set: slider low, default 0",
            "maximum": "set: slider high, default 1", "to": "rename: new name", "index": "move: new position in the list",
            "as": "mirror, duplicate: name of the resulting key, default the left/right swapped name (mirror) or a unique copy name (duplicate)",
            "axis": "mirror: x (default) | y | z", "entity": "value: entity drawing the binding"
        ])
    ]

    /// Nested object schemas, for MCP and for checking unknown fields.
    static let rigSchemas: [String: Operation] = [
        "skeletonValue": skeletonValue, "skeletonJoint": skeletonJoint, "skeletonLimit": skeletonLimit,
        "skinBinding": skinBinding, "jointWeights": jointWeights, "shapeKeyValue": shapeKeyValue, "weightEdit": weightEdit
    ]

    /// Reject misspelled fields at any depth before decoding.
    static func checkRig(_ value: JSON, _ schema: String, at path: String) throws {
        try rigSchemas[schema]!.decode(value, at: path) { args in
            for name in args.fields.keys.sorted() {
                let nested = path + "." + name
                func each(_ child: String) throws {
                    for (i, entry) in try args.array(name).enumerated() { try checkRig(entry, child, at: "\(nested)[\(i)]") }
                }
                switch (schema, name) {
                case ("skeletonValue", "joints"): try each("skeletonJoint")
                case ("skeletonJoint", "limit"): try checkRig(args.fields[name]!, "skeletonLimit", at: nested)
                case ("skinBinding", "weights"): try each("jointWeights")
                case ("skinBinding", "keys"): try each("shapeKeyValue")
                default: break
                }
            }
        }
    }

    static func decodeRig<T: Decodable>(_ value: JSON, _ schema: String, at path: String) throws -> T {
        try checkRig(value, schema, at: path)
        do { return try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value)) }
        catch { throw Fault("Invalid \(path): \(error)") }
    }
}
