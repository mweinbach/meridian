import Foundation
import Meridian

extension Catalog {
    /// What every kind of deformable takes. A number given replaces the
    /// setting, null returns it to its default, and one left out keeps it.
    private static let deformableMaterial = [
        "thickness": "meters a particle keeps from a collider, 0.0001...10, default 0.01",
        "stretchCompliance": "meters of stretch per newton along an edge, 0...1000; 0 does not stretch. Default 0, or 0.0001 for a soft body",
        "bendCompliance": "meters of give per newton across a fold, 0...1e6; larger folds more freely. Default 0.5 cloth, 0.02 rope, 0.001 soft",
        "damping": "fraction of speed lost to the air each second, 0...100, default 0.6 cloth, 0.3 otherwise",
        "friction": "against colliders and terrain, 0...4, default 0.5",
        "gravity": "multiple of world gravity, -10...10, default 1",
        "windResponse": "multiple of the local wind's force, 0...10, default 1; 0 also removes air drag",
        "substeps": "solver steps per 60 Hz tick, 1...64, default 8. More holds a stiff or fast body better and costs in proportion",
        "collisions": "boolean, default true; false ignores colliders, bodies and terrain",
        "selfCollision": "boolean, default false; keeps the body out of itself at a cost that grows with its size",
        "collideOthers": "boolean, default false; enables two-way collision and friction against other deformables that also set collideOthers",
        "pins": "array of deformablePin; replaces every pin",
        "remove": "true to make the entity an ordinary one again"
    ]

    static let deformablePin = Operation("Particles held in place. Without to they keep their places in the entity's own frame and follow it when it moves; with to they follow that entity from where they are now.", [
        "vertices": "indices into the entity's mesh vertices, or a rope's particles counted from its start",
        "box": "[[x,y,z],[x,y,z]] two opposite corners of a world box; pins every particle inside it now. Use instead of, or with, vertices",
        "to": "entity the particles follow", "joint": "joint of to's model to follow instead of the entity",
        "attach": "true ties the particles to a dynamic body both ways: it carries them and they pull on it. to must be a dynamic body or a collider fixed to one"
    ])

    static let deformableCommands: [String: Operation] = [
        "clothBody": Operation("Make an entity's mesh a cloth of any shape: a particle at each vertex, held together along the edges and resisting folds across them. It collides with every collider and with terrain, pushes dynamic bodies, and takes the wind. The entity needs a single mesh (cube, sphere, an OBJ or a shape) and no body. Fields given change an existing cloth; its particles stay where they are unless the mesh or the entity's place changes. Read deformableReport.", required: ["name"], deformableMaterial.merging([
            "particleBudget": "maximum particles including tears, 1...100000, default 20000",
            "name": "entity ID", "density": "kilograms per square meter, 0.0001...1e5, default 0.3",
            "plasticYield": "strain threshold |L - L0| / L0 above which permanent deformation begins, 0...2; null keeps the cloth purely elastic",
            "plasticRate": "fraction of excess strain absorbed into rest lengths each 60 Hz tick, 0...1, default 0.25 when plasticYield is set",
            "plasticLimit": "maximum cumulative plastic strain from the original rest length, 0...5, default 0.5 when plasticYield is set",
            "tearStrain": "tensile strain (L - L0) / L0 above which stretched edges tear by splitting vertices, 0.01...10; null is untearable"
        ]) { a, _ in a }),
        "rope": Operation("Add a rope or cable, or change one: a chain of particles drawn as a tube. points creates the entity if it does not exist. Its ends can be pinned in place, pinned to an entity, or attached to a dynamic body, which the rope then pulls on; a rope between two bodies pulls on both. Read deformableReport.", required: ["name"], deformableMaterial.merging([
            "name": "entity ID, created if missing", "points": "2...64 world [x,y,z] points the rope runs through at rest; the entity is placed at the first",
            "segments": "links in the chain, 1...2048, default 24", "length": "rest length in meters, from the path's own up to 8 times it; a longer rope hangs in a sag",
            "radius": "meters, 0.0001...10, default 0.02; replaces thickness", "sides": "sides of the tube it is drawn as, 3...32, default 8",
            "density": "kilograms per meter, 0.0001...1e5, default 0.1",
            "tearStrain": "tensile strain (L - L0) / L0 above which stretched links snap into separate segments, 0.01...10; null is untearable. Give nonzero stretchCompliance for a static hanging load to stretch past it",
            "pinStart": "true holds the first particle where it is", "startTo": "entity the first particle follows",
            "startAttach": "true ties the first particle to startTo, a dynamic body, both ways",
            "pinEnd": "true holds the last particle where it is", "endTo": "entity the last particle follows",
            "endAttach": "true ties the last particle to endTo, a dynamic body, both ways"
        ]) { a, _ in a }),
        "softBody": Operation("Make an entity's closed mesh a soft solid: a jelly that squashes, bulges and recovers. Its surface is held like a cloth, the volume it encloses is kept, and the whole is drawn back to its rest shape. The mesh must be closed, with every edge shared by two triangles. Read deformableReport.", required: ["name"], deformableMaterial.merging([
            "particleBudget": "maximum welded particles, 1...100000, default 20000",
            "name": "entity ID", "density": "kilograms per cubic meter, 0.0001...1e5, default 400",
            "stiffness": "how much of the way back to its rest shape it goes each tick, 0...1, default 0.25. Low wobbles, high is firm; ignored while shapeCompliance is set",
            "shapeCompliance": "XPBD shape-matching compliance in meters per newton, 0...1e6; when set, replaces stiffness with mass- and substep-independent shape matching",
            "wobbleDamping": "fraction of internal wobble lost each second, 0...100, default 4",
            "rollResistance": "rolling resistance as a multiple of weight where touching a collider, 0...2, default 0.05",
            "slideGrip": "sliding grip as a multiple of weight where touching a collider, 0...2, default 0.1",
            "pressure": "volume to hold as a multiple of the rest volume, 0...10, default 1; above 1 inflates",
            "volumeCompliance": "cubic meters of volume change per pascal, 0...1000, default 0: the volume is held",
            "plasticYield": "strain threshold above which permanent deformation begins, 0...2; null keeps the body purely elastic",
            "plasticRate": "fraction of excess strain absorbed into the rest shape each 60 Hz tick, 0...1, default 0.25 when plasticYield is set",
            "plasticLimit": "maximum cumulative plastic strain from the original rest shape, 0...5, default 0.5 when plasticYield is set"
        ]) { a, _ in a }),
        "deformablePins": Operation("Replace the pins of a cloth, rope or soft body without moving its particles: hold some in place, pin them to another entity or one of its joints, or attach them to a dynamic body. An empty array lets everything go.", required: ["name", "pins"], [
            "name": "entity ID", "pins": "array of deformablePin, up to 64"
        ]),
        "deformableReport": Operation("Read a cloth, rope or soft body: particle count, pinned and attached particles, mass, largest and mean strain of its edges, kinetic energy in joules, fastest particle, whether it is at rest (asleep), its centre and bounds, area, length or volume now and at rest, tornCount, and maxPlasticStrain and meanPlasticStrain.", required: ["name"], [
            "name": "entity ID", "points": "true to include every particle's world position"
        ])
    ]

    static func deformableParameter(_ name: String, _ description: String, operation: String) -> JSON? {
        guard deformableCommands[operation] != nil || operation == "deformablePin" else { return nil }
        var shape: [String: JSON]
        func number(_ low: Double, _ high: Double) -> [String: JSON] {
            ["type": .array([.string("number"), .string("null")]), "minimum": .real(low), "maximum": .real(high)]
        }
        func integer(_ low: Int, _ high: Int) -> [String: JSON] {
            ["type": .array([.string("integer"), .string("null")]), "minimum": .integer(low), "maximum": .integer(high)]
        }
        let point: JSON = .object(["type": .string("array"), "items": .object(["type": .string("number")]),
                                   "minItems": .integer(3), "maxItems": .integer(3)])
        switch name {
        case "density": shape = number(1e-4, 1e5)
        case "thickness", "radius": shape = number(1e-4, 10)
        case "stretchCompliance", "volumeCompliance": shape = number(0, 1e3)
        case "bendCompliance", "shapeCompliance": shape = number(0, 1e6)
        case "damping", "wobbleDamping": shape = number(0, 100)
        case "rollResistance", "slideGrip", "plasticYield": shape = number(0, 2)
        case "friction": shape = number(0, 4)
        case "plasticLimit": shape = number(0, 5)
        case "gravity": shape = number(-10, 10)
        case "windResponse", "pressure": shape = number(0, 10)
        case "tearStrain": shape = number(0.01, 10)
        case "stiffness", "plasticRate": shape = number(0, 1)
        case "length": shape = number(1e-6, 8e5)
        case "particleBudget": shape = integer(1, Deformable.maximumParticles)
        case "substeps": shape = integer(Deformable.substepRange.lowerBound, Deformable.substepRange.upperBound)
        case "segments": shape = ["type": .string("integer"), "minimum": .integer(1), "maximum": .integer(2048)]
        case "sides": shape = integer(3, 32)
        case "collisions", "selfCollision", "collideOthers":
            shape = ["type": .array([.string("boolean"), .string("null")])]
        case "remove", "attach", "pinStart", "pinEnd", "startAttach", "endAttach", "points" where operation == "deformableReport":
            shape = ["type": .string("boolean")]
        case "points": shape = ["type": .string("array"), "items": point, "minItems": .integer(2), "maxItems": .integer(64)]
        case "box": shape = ["type": .string("array"), "items": point, "minItems": .integer(2), "maxItems": .integer(2)]
        case "vertices":
            shape = ["type": .string("array"), "items": .object(["type": .string("integer"), "minimum": .integer(0)])]
        case "pins":
            var properties = [String: JSON]()
            for (field, text) in deformablePin.fields {
                properties[field] = deformableParameter(field, text, operation: "deformablePin")
            }
            shape = ["type": .string("array"), "maxItems": .integer(Deformable.maximumPins), "items": .object([
                "type": .string("object"), "properties": .object(properties), "additionalProperties": .bool(false)])]
        default: shape = ["type": .string("string")]
        }
        shape["description"] = .string(description)
        return .object(shape)
    }
}
