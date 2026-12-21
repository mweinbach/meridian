import Foundation

/// The state between two ticks, built from both ticks' columns. Values that
/// line up are interpolated: Floats and Doubles linearly, rotations by slerp
/// on the short arc, angles named yaw, pitch and roll the short way round.
/// Everything discrete (integers, strings, flags, data) comes from the
/// nearer tick. Where the structure differs, so that values cannot be
/// paired, matching proceeds as far as it can: keyed containers key by key,
/// arrays of records by their `id`, and anything else is taken whole from
/// the nearer tick. A particle that jumps further in a tick than its speed
/// allows was reborn elsewhere; it follows its old velocity until the
/// midpoint and its new one after, instead of streaking across the domain.
///
/// In `velocity` mode a record with a `position` and a `velocity` moves on
/// the cubic through both ticks' positions and velocities, and its
/// `orientation` turns by its angular velocity from both ends, so a body
/// spinning more than half a turn per tick still turns the right way.
enum SimulationBlend {
    /// The presentation offset of a blend at `t` from the tick whose
    /// discrete state (counters, playback, contacts) the blend keeps.
    static func offset(_ t: Double) -> Double { t < 0.5 ? t : t - 1 }

    static func blend(_ a: SimulationColumns, _ b: SimulationColumns, _ t: Double,
                      velocity: Bool = false) throws -> SimulationColumns {
        if t <= 0 { return a }
        if t >= 1 { return b }
        let walk = try Walk(ColumnReader(a), ColumnReader(b), t)
        walk.velocity = velocity
        _ = try walk.value(0, 0)
        return walk.out
    }

    final class Walk {
        let a, b: ColumnReader
        let t: Double
        var out = SimulationColumns()
        var velocity = false
        var nearA: Bool { t < 0.5 }

        init(_ a: ColumnReader, _ b: ColumnReader, _ t: Double) {
            self.a = a
            self.b = b
            self.t = t
        }

        /// Copy the value at `i` of one side; returns the index after it.
        @discardableResult func copy(_ r: ColumnReader, _ i: Int) throws -> Int {
            let end = try r.skip(i)
            let c = r.columns
            for k in i..<end {
                let token = r.tokens[k], tag = r.tag(k)
                out.shape.append(token.tag)
                switch tag {
                case .string, .key:
                    SimulationColumns.appendVarint(Int(token.b), to: &out.shape)
                    out.shape.append(contentsOf: c.shape[Int(token.a)..<Int(token.a + token.b)])
                case .float: out.floats.append(c.floats[Int(token.a)])
                case .double: out.doubles.append(c.doubles[Int(token.a)])
                case .int, .uint: out.ints.append(c.ints[Int(token.a)])
                case .data:
                    SimulationColumns.appendVarint(Int(token.b), to: &out.shape)
                    out.bytes.append(contentsOf: c.bytes[Int(token.a)..<Int(token.a + token.b)])
                default: break
                }
            }
            return end
        }

        func near(_ i: Int, _ j: Int) throws { _ = try nearA ? copy(a, i) : copy(b, j) }

        func lerp(_ x: Double, _ y: Double) -> Double {
            guard x.isFinite, y.isFinite else { return nearA ? x : y }
            return x + (y - x) * t
        }

        func value(_ i: Int, _ j: Int, angle: Bool = false) throws {
            let ta = a.tag(i), tb = b.tag(j)
            guard ta == tb else { return try near(i, j) }
            switch ta {
            case .rotation:
                guard let p = rotation(a, i), let q = rotation(b, j) else { return try near(i, j) }
                let r = p.slerp(to: q, t).normalized ?? (nearA ? p : q)
                out.shape.append(contentsOf: [SimulationColumns.Tag.rotation.rawValue, SimulationColumns.Tag.unkeyed.rawValue])
                for v in [r.x, r.y, r.z, r.w] {
                    out.shape.append(SimulationColumns.Tag.double.rawValue)
                    out.doubles.append(v.bitPattern)
                }
                out.shape.append(SimulationColumns.Tag.unkeyedEnd.rawValue)
            case .float:
                let x = Double(try a.float(i)), y = Double(try b.float(j))
                var v = lerp(x, y)
                if angle, x.isFinite, y.isFinite { v = x + remainder(y - x, 2 * .pi) * t }
                out.shape.append(ta.rawValue)
                out.floats.append(Float(v).bitPattern)
            case .double:
                let x = try a.double(i), y = try b.double(j)
                var v = lerp(x, y)
                if angle, x.isFinite, y.isFinite { v = x + remainder(y - x, 2 * .pi) * t }
                out.shape.append(ta.rawValue)
                out.doubles.append(v.bitPattern)
            case .keyed: try keyed(i, j)
            case .unkeyed: try unkeyed(i, j)
            default: try near(i, j)
            }
        }

        func rotation(_ r: ColumnReader, _ i: Int) -> Quaternion? {
            let k = i + 1
            guard r.tag(k) == .unkeyed, Int(r.tokens[k].a) == k + 5, (1...4).allSatisfy({ r.tag(k + $0) == .double }) else { return nil }
            let d = (1...4).map { Double(bitPattern: r.columns.doubles[Int(r.tokens[k + $0].a)]) }
            return Quaternion(x: d[0], y: d[1], z: d[2], w: d[3])
        }

        func entries(_ r: ColumnReader, _ i: Int) throws -> [(key: String, value: Int)] {
            var list = [(key: String, value: Int)]()
            var k = i + 1
            while k < Int(r.tokens[i].a) {
                list.append((r.string(k), k + 1))
                k = try r.skip(k + 1)
            }
            return list
        }

        func keyed(_ i: Int, _ j: Int) throws {
            let ea = try entries(a, i), eb = try entries(b, j)
            let smokeMatch = try smokeGridMatch(ea, eb)
            if smokeMatch == false { return try near(i, j) }
            let blendSmoke = smokeMatch == true
            let (lead, other) = nearA ? (ea, eb) : (eb, ea)
            let lookup = Dictionary(other.map { ($0.key, $0.value) }, uniquingKeysWith: { x, _ in x })
            let particles = blendSmoke ? nil : try particleJumps(ea, eb)
            let motion = (!blendSmoke && velocity) ? try rigidMotion(ea, eb) : nil
            out.shape.append(SimulationColumns.Tag.keyed.rawValue)
            var turned = false
            for entry in lead {
                let bytes = Array(entry.key.utf8)
                out.shape.append(SimulationColumns.Tag.key.rawValue)
                SimulationColumns.appendVarint(bytes.count, to: &out.shape)
                out.shape.append(contentsOf: bytes)
                guard let match = lookup[entry.key] else {
                    if let motion, entry.key == "orientation", let p = try attitude(a, ea), let q = try attitude(b, eb) {
                        write(turn(p, motion.wa, q, motion.wb))
                        turned = true
                    } else { try copy(nearA ? a : b, entry.value) }
                    continue
                }
                let (x, y) = nearA ? (entry.value, match) : (match, entry.value)
                if blendSmoke, CachedSmokeGrid.fieldKeys.contains(entry.key) {
                    try blendSmokeData(x, y)
                } else if entry.key == "positions", let particles { try reborn(x, y, particles) }
                else if let motion, entry.key == "position", let pa = d3(a, x), let pb = d3(b, y) {
                    write(hermite(pa, motion.va, pb, motion.vb))
                } else if let motion, entry.key == "orientation", let p = try attitude(a, ea), let q = try attitude(b, eb) {
                    write(turn(p, motion.wa, q, motion.wb))
                    turned = true
                } else { try value(x, y, angle: ["yaw", "pitch", "roll"].contains(entry.key)) }
            }
            // A body that starts turning gains a stored orientation; keep the turn.
            if let motion, !turned, motion.wa != .zero || motion.wb != .zero,
               let p = try attitude(a, ea), let q = try attitude(b, eb) {
                let bytes = Array("orientation".utf8)
                out.shape.append(SimulationColumns.Tag.key.rawValue)
                SimulationColumns.appendVarint(bytes.count, to: &out.shape)
                out.shape.append(contentsOf: bytes)
                write(turn(p, motion.wa, q, motion.wb))
            }
            out.shape.append(SimulationColumns.Tag.keyedEnd.rawValue)
        }

        /// A record's rotation: its stored quaternion, or the one its angles describe.
        func attitude(_ r: ColumnReader, _ e: [(key: String, value: Int)]) throws -> Quaternion? {
            if let q = e.first(where: { $0.key == "orientation" }) {
                return r.tag(q.value) == .rotation ? rotation(r, q.value) : nil
            }
            func angle(_ key: String) throws -> Double? {
                guard let v = e.first(where: { $0.key == key })?.value else { return 0 }
                switch r.tag(v) {
                case .float: return Double(try r.float(v))
                case .double: return try r.double(v)
                case .null: return 0
                default: return nil
                }
            }
            guard e.contains(where: { $0.key == "yaw" }), let yaw = try angle("yaw"), let pitch = try angle("pitch"),
                  let roll = try angle("roll") else { return nil }
            return Quaternion(pitch: pitch, yaw: yaw, roll: roll)
        }

        func d3(_ r: ColumnReader, _ i: Int) -> D3? {
            guard r.tag(i) == .unkeyed, Int(r.tokens[i].a) == i + 4, (1...3).allSatisfy({ r.tag(i + $0) == .double }) else { return nil }
            let d = (1...3).map { Double(bitPattern: r.columns.doubles[Int(r.tokens[i + $0].a)]) }
            return D3(d[0], d[1], d[2])
        }

        func v3(_ r: ColumnReader, _ i: Int) -> D3? {
            guard r.tag(i) == .unkeyed, Int(r.tokens[i].a) == i + 4, (1...3).allSatisfy({ r.tag(i + $0) == .float }) else { return nil }
            let d = (1...3).map { Double(Float(bitPattern: r.columns.floats[Int(r.tokens[i + $0].a)])) }
            return D3(d[0], d[1], d[2])
        }

        /// Linear and angular velocity at both ends of a rigid record.
        func rigidMotion(_ ea: [(key: String, value: Int)], _ eb: [(key: String, value: Int)]) throws
            -> (va: D3, vb: D3, wa: D3, wb: D3)? {
            func find(_ e: [(key: String, value: Int)], _ key: String) -> Int? { e.first { $0.key == key }?.value }
            guard find(ea, "position") != nil, let i = find(ea, "velocity"), let j = find(eb, "velocity"),
                  let va = d3(a, i), let vb = d3(b, j) else { return nil }
            func spin(_ r: ColumnReader, _ e: [(key: String, value: Int)]) throws -> D3 {
                guard let body = find(e, "body"), r.tag(body) == .keyed,
                      let w = try entries(r, body).first(where: { $0.key == "angularVelocity" }) else { return .zero }
                return v3(r, w.value) ?? .zero
            }
            return (va, vb, try spin(a, ea), try spin(b, eb))
        }

        func hermite(_ pa: D3, _ va: D3, _ pb: D3, _ vb: D3) -> D3 {
            let s = t, s2 = s * s, s3 = s2 * s, dt = Game.timeStep
            let h00 = 2 * s3 - 3 * s2 + 1, h10 = s3 - 2 * s2 + s, h01 = -2 * s3 + 3 * s2, h11 = s3 - s2
            let v = pa * h00 + va * (h10 * dt) + pb * h01 + vb * (h11 * dt)
            return all(v .== v) && v.x.isFinite && v.y.isFinite && v.z.isFinite ? v : (nearA ? pa : pb)
        }

        /// Turn forward from one tick and back from the next, then meet between.
        func turn(_ p: Quaternion, _ wa: D3, _ q: Quaternion, _ wb: D3) -> Quaternion {
            let dt = Game.timeStep
            let forward = p.turned(by: wa * (t * dt)), back = q.turned(by: wb * (-(1 - t) * dt))
            return forward.slerp(to: back, t).normalized ?? (nearA ? p : q)
        }

        func write(_ v: D3) {
            out.shape.append(contentsOf: [SimulationColumns.Tag.unkeyed.rawValue, SimulationColumns.Tag.double.rawValue,
                                          SimulationColumns.Tag.double.rawValue, SimulationColumns.Tag.double.rawValue,
                                          SimulationColumns.Tag.unkeyedEnd.rawValue])
            out.doubles.append(contentsOf: [v.x.bitPattern, v.y.bitPattern, v.z.bitPattern])
        }

        func write(_ r: Quaternion) {
            out.shape.append(contentsOf: [SimulationColumns.Tag.rotation.rawValue, SimulationColumns.Tag.unkeyed.rawValue])
            for v in [r.x, r.y, r.z, r.w] {
                out.shape.append(SimulationColumns.Tag.double.rawValue)
                out.doubles.append(v.bitPattern)
            }
            out.shape.append(SimulationColumns.Tag.unkeyedEnd.rawValue)
        }

        func elements(_ r: ColumnReader, _ i: Int) throws -> [Int] {
            var list = [Int](), k = i + 1
            while k < Int(r.tokens[i].a) {
                list.append(k)
                k = try r.skip(k)
            }
            return list
        }

        func unkeyed(_ i: Int, _ j: Int) throws {
            let xa = try elements(a, i), xb = try elements(b, j)
            if xa.count != xb.count {
                // Records with ids, such as entities, pair by id across a change of count.
                let ids = (try xa.map { try id(a, $0) }, try xb.map { try id(b, $0) })
                guard !xa.isEmpty, !xb.isEmpty, !ids.0.contains(nil), !ids.1.contains(nil) else { return try near(i, j) }
                let (lead, leadIDs, otherIDs, other) = nearA ? (xa, ids.0, ids.1, xb) : (xb, ids.1, ids.0, xa)
                let lookup = Dictionary(zip(otherIDs.map { $0! }, other), uniquingKeysWith: { x, _ in x })
                out.shape.append(SimulationColumns.Tag.unkeyed.rawValue)
                for (k, element) in lead.enumerated() {
                    if let match = lookup[leadIDs[k]!] { try nearA ? value(element, match) : value(match, element) }
                    else { try copy(nearA ? a : b, element) }
                }
                out.shape.append(SimulationColumns.Tag.unkeyedEnd.rawValue)
                return
            }
            out.shape.append(SimulationColumns.Tag.unkeyed.rawValue)
            for (x, y) in zip(xa, xb) { try value(x, y) }
            out.shape.append(SimulationColumns.Tag.unkeyedEnd.rawValue)
        }

        func id(_ r: ColumnReader, _ i: Int) throws -> String? {
            guard r.tag(i) == .keyed else { return nil }
            for e in try entries(r, i) where e.key == "id" && r.tag(e.value) == .string { return r.string(e.value) }
            return nil
        }

        func vectors(_ r: ColumnReader, _ i: Int) throws -> [V3]? {
            guard r.tag(i) == .unkeyed else { return nil }
            var list = [V3]()
            for k in try elements(r, i) {
                guard r.tag(k) == .unkeyed, Int(r.tokens[k].a) == k + 4 else { return nil }
                list.append(V3(try r.float(k + 1), try r.float(k + 2), try r.float(k + 3)))
            }
            return list
        }

        /// For a record with `positions` and `velocities` of equal length on
        /// both sides, which particles moved further than they could have.
        func particleJumps(_ ea: [(key: String, value: Int)], _ eb: [(key: String, value: Int)]) throws
            -> (pa: [V3], pb: [V3], va: [V3], vb: [V3], jumped: [Bool])? {
            func find(_ e: [(key: String, value: Int)], _ key: String) -> Int? { e.first { $0.key == key }?.value }
            guard let p0 = find(ea, "positions"), let p1 = find(eb, "positions"),
                  let v0 = find(ea, "velocities"), let v1 = find(eb, "velocities"),
                  let pa = try vectors(a, p0), let pb = try vectors(b, p1),
                  let va = try vectors(a, v0), let vb = try vectors(b, v1),
                  pa.count == pb.count, va.count == pa.count, vb.count == pa.count else { return nil }
            let dt = Float(Game.timeStep)
            let jumped = pa.indices.map { k in
                length(pb[k] - pa[k]) > (length(va[k]) + length(vb[k])) * dt * 2 + 0.05
            }
            return jumped.contains(true) ? (pa, pb, va, vb, jumped) : nil
        }

        func reborn(_ i: Int, _ j: Int, _ p: (pa: [V3], pb: [V3], va: [V3], vb: [V3], jumped: [Bool])) throws {
            let t = Float(self.t), dt = Float(Game.timeStep)
            out.shape.append(SimulationColumns.Tag.unkeyed.rawValue)
            for k in p.pa.indices {
                let v: V3
                if p.jumped[k] { v = t < 0.5 ? p.pa[k] + p.va[k] * (t * dt) : p.pb[k] - p.vb[k] * ((1 - t) * dt) }
                else { v = p.pa[k] + (p.pb[k] - p.pa[k]) * t }
                out.shape.append(contentsOf: [SimulationColumns.Tag.unkeyed.rawValue, SimulationColumns.Tag.float.rawValue,
                                              SimulationColumns.Tag.float.rawValue, SimulationColumns.Tag.float.rawValue,
                                              SimulationColumns.Tag.unkeyedEnd.rawValue])
                out.floats.append(contentsOf: [v.x.bitPattern, v.y.bitPattern, v.z.bitPattern])
            }
            out.shape.append(SimulationColumns.Tag.unkeyedEnd.rawValue)
            _ = (i, j)
        }

        /// Returns `nil` when neither container is a `CachedSmokeGrid`, `true` when both match in
        /// `(nx, ny, nz)` and can be linearly blended, and `false` when dimensions differ.
        func smokeGridMatch(_ ea: [(key: String, value: Int)], _ eb: [(key: String, value: Int)]) throws -> Bool? {
            func dims(_ r: ColumnReader, _ e: [(key: String, value: Int)]) throws -> (Int, Int, Int)? {
                guard e.contains(where: { $0.key == "smokeDensity" }),
                      let ix = e.first(where: { $0.key == "nx" })?.value,
                      let iy = e.first(where: { $0.key == "ny" })?.value,
                      let iz = e.first(where: { $0.key == "nz" })?.value else { return nil }
                return (try r.integer(ix, as: Int.self), try r.integer(iy, as: Int.self), try r.integer(iz, as: Int.self))
            }
            guard let da = try dims(a, ea), let db = try dims(b, eb) else { return nil }
            return da == db
        }

        func blendSmokeData(_ i: Int, _ j: Int) throws {
            guard a.tag(i) == .data, b.tag(j) == .data else { return try near(i, j) }
            let ta = a.tokens[i], tb = b.tokens[j]
            let len = Int(ta.b)
            guard len == Int(tb.b), len >= 0, (len & 1) == 0 else { return try near(i, j) }
            out.shape.append(SimulationColumns.Tag.data.rawValue)
            SimulationColumns.appendVarint(len, to: &out.shape)
            CachedSmokeGrid.blendHalfPlanes(
                a.columns.bytes, offsetA: Int(ta.a),
                b.columns.bytes, offsetB: Int(tb.a),
                count: len / 2, t: Float(t), nearA: nearA,
                into: &out.bytes
            )
        }
    }
}
