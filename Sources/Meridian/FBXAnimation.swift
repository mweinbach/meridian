@preconcurrency import CUFBX
import Foundation

func fbxName(_ name: String) -> String {
    String(name.map { $0 == "\"" || $0.isNewline || $0.asciiValue == 0 ? "_" : $0 })
}

struct FBXFrame {
    var translation = D3.zero, rotation = D3.zero, scale = D3(repeating: 1)
    var weights: [Float] = []

    init() {}

    init(_ matrix: GLTFAffine) {
        let local = matrix.decomposed
        translation = D3(local.translation)
        rotation = Self.angles(TrackRotation(local.rotation))
        scale = D3(local.scale)
    }

    init(_ pose: GLTFPose) {
        if let matrix = pose.matrix {
            self = FBXFrame(matrix)
        } else {
            translation = D3(pose.translation)
            rotation = Self.angles(TrackRotation(pose.rotation))
            scale = D3(pose.scale)
        }
        weights = pose.weights
    }

    init(_ world: Entity, parent: Entity?) {
        var local = world
        local.scale = world.visualScale
        if var parent {
            parent.scale = parent.visualScale
            local = local.relative(to: parent)
        }
        translation = local.position
        let basis = Basis(local)
        rotation = Self.angles(TrackRotation(columns: basis.x, basis.y, basis.z))
        scale = D3(local.scale)
    }

    private static func angles(_ r: TrackRotation) -> D3 {
        var q = ufbx_quat()
        q.x = r.x
        q.y = r.y
        q.z = r.z
        q.w = r.w
        let e = ufbx_quat_to_euler(q, UFBX_ROTATION_ORDER_XYZ)
        return D3(e.x, e.y, e.z)
    }
}

struct FBXTrack {
    let model: Int
    let rest: FBXFrame
    var keys: [FBXFrame] = []

    mutating func append(_ frame: FBXFrame) throws {
        var sample = frame
        // Both XYZ branches represent the same orientation. Near a pole the
        // alternate solution can avoid two simultaneous half-turns.
        if let prior = keys.last {
            func near(_ value: D3) -> D3 {
                var result = value
                for axis in 0..<3 {
                    let turn = (prior.rotation[axis] - value[axis]) / 360
                    result[axis] += turn.rounded() * 360
                }
                return result
            }
            let angle = frame.rotation
            let a = near(angle), b = near(D3(angle.x + 180, 180 - angle.y, angle.z + 180))
            let da = a - prior.rotation, db = b - prior.rotation
            sample.rotation = (da * da).sum() <= (db * db).sum() ? a : b
        }
        guard (0..<3).allSatisfy({ sample.translation[$0].isFinite && sample.rotation[$0].isFinite && sample.scale[$0].isFinite }),
              sample.weights.allSatisfy(\.isFinite) else { throw ModelingError("Non-finite FBX animation key") }
        keys.append(sample)
    }
}

extension FBXWriter {
    func node(_ name: String, kind: String, parent: Int, local: FBXFrame = FBXFrame()) -> Int {
        let id = allocate("Model")
        let t = local.translation, r = local.rotation, s = local.scale
        let title = fbxName(name)
        objects += """
            Model: \(id), "Model::\(title)", "\(kind)" {
                Version: 232
                Properties70: {
                    P: "InheritType", "enum", "", "",1
                    P: "RotationOrder", "enum", "", "",0
                    P: "Lcl Translation", "Lcl Translation", "", "A",\(t.x),\(t.y),\(t.z)
                    P: "Lcl Rotation", "Lcl Rotation", "", "A",\(r.x),\(r.y),\(r.z)
                    P: "Lcl Scaling", "Lcl Scaling", "", "A",\(s.x),\(s.y),\(s.z)
                }
                Shading: T
                Culling: "CullingOff"
            }

        """
        connect(id, parent)
        if kind == "LimbNode" {
            let attribute = allocate("NodeAttribute")
            objects += "    NodeAttribute: \(attribute), \"NodeAttribute::\(title)\", \"LimbNode\" { TypeFlags: \"Skeleton\" }\n"
            connect(attribute, id)
        }
        return id
    }

    func take(_ name: String, seconds: [Double], tracks: [FBXTrack], shapes: [FBXShape]) throws {
        let times = seconds.map { Int64(($0 * 46_186_158_000).rounded()) }
        let stack = allocate("AnimationStack"), layer = allocate("AnimationLayer")
        objects += """
            AnimationStack: \(stack), "AnimStack::\(fbxName(name))", "" {
                Properties70: {
                    P: "LocalStart", "KTime", "Time", "",0
                    P: "LocalStop", "KTime", "Time", "",\(times.last!)
                    P: "ReferenceStart", "KTime", "Time", "",0
                    P: "ReferenceStop", "KTime", "Time", "",\(times.last!)
                }
            }
            AnimationLayer: \(layer), "AnimLayer::BaseLayer", "" {
                Version: 100
            }

        """
        connect(layer, stack)
        // A constant take still needs a curve to establish its playback span.
        let components: [(KeyPath<FBXFrame, D3>, String, String)] = [
            (\.translation, "Lcl Translation", "T"), (\.rotation, "Lcl Rotation", "R"), (\.scale, "Lcl Scaling", "S")
        ]
        for (i, track) in tracks.enumerated() {
            try Task.checkCancellation()
            for (key, path, label) in components {
                let base = track.rest[keyPath: key]
                guard (i == 0 && path == "Lcl Translation") || track.keys.contains(where: { $0[keyPath: key] != base }) else { continue }
                let values = track.keys.map { $0[keyPath: key] }
                curveNode(track.model, layer: layer, path: path, label: label, times: times,
                          components: ["X", "Y", "Z"].enumerated().map { axis, name in (name, values.map { $0[axis] }) })
            }
        }
        for shape in shapes {
            let track = tracks[shape.node]
            let values = track.keys.map { Double($0.weights[shape.index]) * 100 }
            guard values.contains(where: { $0 != Double(track.rest.weights[shape.index]) * 100 }) else { continue }
            curveNode(shape.channel, layer: layer, path: "DeformPercent", label: "DeformPercent", times: times,
                      components: [("DeformPercent", values)])
        }
    }

    private func curveNode(_ target: Int, layer: Int, path: String, label: String, times: [Int64],
                           components: [(String, [Double])]) {
        let group = allocate("AnimationCurveNode")
        objects += "    AnimationCurveNode: \(group), \"AnimCurveNode::\(label)\", \"\" {\n        Properties70: {\n"
        for (axis, keys) in components {
            objects += "            P: \"d|\(axis)\", \"Number\", \"\", \"A\",\(keys[0])\n"
        }
        objects += "        }\n    }\n"
        connect(group, layer)
        connect(group, target, path)
        for (axis, keys) in components {
            let id = allocate("AnimationCurve")
            objects += """
                AnimationCurve: \(id), "AnimCurve::\(label)_\(axis)", "" {
                    Default: \(keys[0])
                    KeyVer: 4008
                    KeyTime: \(array(times))
                    KeyValueFloat: \(array(keys))
                    KeyAttrFlags: *1 { a: 4 }
                    KeyAttrDataFloat: *4 { a: 0,0,0,0 }
                    KeyAttrRefCount: *1 { a: \(times.count) }
                }

            """
            connect(id, group, "d|" + axis)
        }
    }
}
