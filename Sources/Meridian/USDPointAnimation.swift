import Foundation

/// A point keeps its identity when arrays reorder. A different prototype
/// needs a different editable subtree, with a held visibility switch.
enum USDPointAnimation {
    private struct Occurrence: Hashable {
        let id: Int64
        let prototype: Int
    }

    private struct Pose {
        var translate = USDAttribute(type: "point3f")
        var orient = USDAttribute(type: "quatf")
        var scale = USDAttribute(type: "float3")

        // A shorter array has no transform to blend with the old one.
        // Hold the last pose until removal so a later birth of the same ID
        // cannot pull the earlier, visible pose towards its new location.
        mutating func hold(until time: Double) {
            func extend(_ channel: inout USDAttribute) {
                guard let last = channel.samples.last, last.time < time else { return }
                channel.samples.append((time, last.value))
            }
            extend(&translate)
            extend(&orient)
            extend(&scale)
        }

        func attributes(at opening: Double) -> [String: USDAttribute] {
            var attributes: [String: USDAttribute] = [:], order: [USDValue] = []
            func op(_ name: String, _ samples: USDAttribute) {
                guard !samples.samples.isEmpty else { return }
                var a = samples
                a.value = a.interpolated(at: opening)
                if a.samples.allSatisfy({ $0.value == a.value }) { a.samples = [] }
                attributes[name] = a
                order.append(.token(name))
            }
            op("xformOp:translate", translate)
            op("xformOp:orient", orient)
            op("xformOp:scale", scale)
            attributes["xformOpOrder"] = USDAttribute(value: .list(order))
            return attributes
        }
    }

    static func frames(_ prim: USDPrim, models: [USDPrim?], opening: Double?, animated: Bool, maxSamples: Int,
                       maxPrims: Int, budget: inout Int, warnings: inout [String]) throws -> [USDPointFrame] {
        let attrs = prim.attributes
        let orientation = attrs["orientationsf"] == nil ? "orientations" : "orientationsf"
        let channels = ["positions", "scales", orientation, "ids", "protoIndices", "invisibleIds"]
        let times = Set(channels.flatMap { attrs[$0]?.sampleTimes ?? [] })
        let idKeys = Set(attrs["ids"]?.sampleTimes ?? [])
        func keys(_ name: String) -> Set<Double> {
            let keys = Set(attrs[name]?.sampleTimes ?? [])
            return keys.isEmpty ? idKeys : keys
        }
        let positionKeys = keys("positions"), scaleKeys = keys("scales"), rotationKeys = keys(orientation)
        let start = opening ?? times.min() ?? 0
        var codes = [start]
        if animated {
            guard times.count <= maxSamples else {
                throw USDError("\(prim.path): \(times.count) point array times exceed maxSamples \(maxSamples)")
            }
            if times.contains(where: { $0 < start }) { warnings.append("\(prim.path): samples before startTimeCode set the opening pose") }
            codes += times.filter { $0 > start }.sorted()
        } else if times.count > 1 {
            warnings.append("\(prim.path): point arrays sampled at \(start) without a sequence")
        }
        for channel in ["velocities", "accelerations", "angularVelocities"] where attrs[channel] != nil {
            warnings.append("\(prim.path): \(channel) ignored, using authored poses")
        }
        let inactive = Set(prim.metadata["inactiveIds"]?.items.compactMap(\.pointID) ?? [])
        var poses: [Int64: Pose] = [:]
        var alive = Set<Int64>()
        var order: [Occurrence] = [], masks: [Occurrence: USDAttribute] = [:], previous = Set<Occurrence>()
        var issues = Set<String>()
        func warn(_ key: String, _ message: String) {
            if issues.insert(key).inserted { warnings.append("\(prim.path): \(message)") }
        }
        for time in codes {
            let indices = attrs["protoIndices"]?.held(at: time)?.items ?? []
            let ids = attrs["ids"]?.held(at: time)?.items ?? []
            let invisible = attrs["invisibleIds"]?.held(at: time)?.items ?? []
            let cost = max(1, indices.count) + invisible.count
            guard cost <= budget else {
                throw USDError("\(prim.path): PointInstancer exceeds one million point and mask samples")
            }
            budget -= cost
            let positions = attrs["positions"]?.interpolated(at: time)?.items ?? []
            let scales = attrs["scales"]?.interpolated(at: time)?.items ?? []
            let rotations = attrs[orientation]?.interpolated(at: time)?.items ?? []
            let hidden = Set(invisible.compactMap(\.pointID))
            if invisible.contains(where: { $0.pointID == nil }) {
                warn("mask", "invalid invisibleIds at \(time), ignoring invalid IDs")
            }
            var visible = Set<Occurrence>(), seen = Set<Int64>()
            if models.isEmpty || attrs["positions"] == nil || attrs["protoIndices"] == nil || positions.count != indices.count ||
                [scales, ids, rotations].contains(where: { !$0.isEmpty && $0.count != indices.count }) {
                warn("size", "PointInstancer needs prototypes and matching per-point arrays at \(time), sample skipped")
            } else {
                for i in indices.indices {
                    guard let id = ids.isEmpty ? Int64(i) : ids[i].pointID, seen.insert(id).inserted else {
                        warn("id", "duplicate or invalid point ID at index \(i), time \(time), skipped")
                        continue
                    }
                    guard !inactive.contains(id) else { continue }
                    guard let number = indices[i].number, let n = Int(exactly: number), models.indices.contains(n),
                          let model = models[n], model.specifier == "def" else {
                        let number = indices[i].number ?? -1
                        warn("prototype-\(number)", "point \(id) at \(time) has missing or invalid prototype \(number)")
                        continue
                    }
                    guard valid(positions[i], count: 3), scales.isEmpty || valid(scales[i], count: 3) && !scales[i].numbers.contains(0),
                          rotations.isEmpty || valid(rotations[i], count: 4) && rotations[i].numbers.contains(where: { $0 != 0 }) else {
                        warn("pose", "invalid transform for point \(id) at \(time), skipped")
                        continue
                    }
                    if !animated && hidden.contains(id) { continue }
                    // Mask-only samples must not interpolate by array slot
                    // across an ID reorder. Interpolate on the ID's own ops.
                    let born = !alive.contains(id)
                    if born || positionKeys.contains(time) {
                        poses[id, default: Pose()].translate.samples.append((time, positions[i]))
                    }
                    if !scales.isEmpty, born || scaleKeys.contains(time) {
                        poses[id, default: Pose()].scale.samples.append((time, scales[i]))
                    }
                    if !rotations.isEmpty, born || rotationKeys.contains(time) {
                        poses[id, default: Pose()].orient.samples.append((time, rotations[i]))
                    }
                    guard !hidden.contains(id) else { continue }
                    let key = Occurrence(id: id, prototype: n)
                    visible.insert(key)
                    if masks[key] == nil {
                        // Each live site needs at least a frame and a prototype root.
                        guard order.count < maxPrims / 2 else {
                            throw USDError("\(prim.path): PointInstancer expansion exceeds \(maxPrims) prims")
                        }
                        order.append(key)
                        masks[key] = USDAttribute(type: "token", value: .token(time == start ? "inherited" : "invisible"))
                        if time > start { masks[key]?.samples.append((start, .token("invisible"))) }
                    }
                    if !previous.contains(key) { masks[key]?.samples.append((time, .token("inherited"))) }
                }
            }
            for id in alive.subtracting(seen) { poses[id]?.hold(until: time) }
            alive = seen
            for key in previous.subtracting(visible) { masks[key]?.samples.append((time, .token("invisible"))) }
            previous = visible
        }
        var frames: [USDPointFrame] = []
        for key in order {
            guard let model = models[key.prototype], let pose = poses[key.id], let mask = masks[key] else { continue }
            var attributes = pose.attributes(at: start)
            if mask.samples.count > 1 { attributes["visibility"] = mask }
            frames.append(USDPointFrame(model: model, attributes: attributes))
        }
        return frames
    }

    private static func valid(_ value: USDValue, count: Int) -> Bool {
        let components = value.numbers
        return components.count == count && components.allSatisfy(\.isFinite)
    }
}
