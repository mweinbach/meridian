import Foundation
import XCTest
@testable import Meridian
@testable import MeridianAgent

final class SculptDynamicPolishTests: XCTestCase {
    private func run(_ session: AgentSession, _ op: [String: Any], file: StaticString = #filePath, line: UInt = #line) throws -> JSON {
        let data = try JSONSerialization.data(withJSONObject: op)
        let res = try session.execute(data)
        XCTAssertTrue(res.ok, String(decoding: res.response, as: UTF8.self), file: file, line: line)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: res.response).at("/result"), file: file, line: line)
    }

    private func assertClosedManifold(_ s: Sculpt, _ label: String, file: StaticString = #filePath, line: UInt = #line) throws {
        var edgeFaces: [SIMD2<Int>: Int] = [:], directed: [SIMD2<Int>: Int] = [:], fans: [Int: [Int]] = [:]
        var aliveFaces = 0
        for f in 0..<s.faceSlotCount where s.isFaceAlive(f) {
            aliveFaces += 1
            let c = s.corners(f)
            XCTAssertEqual(Set(c).count, c.count, "\(label): repeated corner in face \(f)", file: file, line: line)
            for k in 0..<c.count {
                let a = c[k], b = c[(k + 1) % c.count]
                edgeFaces[SIMD2(min(a, b), max(a, b)), default: 0] += 1
                directed[SIMD2(a, b), default: 0] += 1
                fans[a, default: []].append(f)
            }
        }
        XCTAssertEqual(aliveFaces, s.faceCount, "\(label): faceCount mismatch", file: file, line: line)
        XCTAssertEqual(edgeFaces.values.filter { $0 > 2 }.count, 0, "\(label): non-manifold edge", file: file, line: line)
        XCTAssertEqual(edgeFaces.values.filter { $0 == 1 }.count, 0, "\(label): open boundary edge", file: file, line: line)
        XCTAssertEqual(directed.values.filter { $0 > 1 }.count, 0, "\(label): misoriented duplicate edge", file: file, line: line)
        var aliveVerts = 0
        for v in 0..<s.vertexSlotCount where s.isVertexAlive(v) {
            aliveVerts += 1
            guard let fs = fans[v] else {
                XCTFail("\(label): orphan vertex \(v)", file: file, line: line)
                continue
            }
            var parent = Dictionary(uniqueKeysWithValues: fs.map { ($0, $0) })
            func find(_ x: Int) -> Int { var x = x; while parent[x]! != x { x = parent[x]! }; return x }
            var byOther: [Int: [Int]] = [:]
            for f in fs { for u in s.corners(f) where u != v { byOther[u, default: []].append(f) } }
            for (_, list) in byOther { for g in list.dropFirst() { parent[find(g)] = find(list[0]) } }
            XCTAssertEqual(Set(fs.map(find)).count, 1, "\(label): pinched vertex \(v)", file: file, line: line)
        }
        XCTAssertEqual(aliveVerts, s.vertexCount, "\(label): vertexCount mismatch", file: file, line: line)
        if let d = s.dynamic {
            for f in 0..<d.faceSlotCount {
                let t = d.faces[f]
                guard t.x >= 0 else { continue }
                let tw = d.twins[f]
                for k in 0..<3 {
                    let g = tw[k]
                    XCTAssertGreaterThanOrEqual(g, 0, "\(label): missing twin at \(f).\(k)", file: file, line: line)
                    guard g >= 0 else { continue }
                    let gf = SculptDynamic.faceOf(g), gk = SculptDynamic.localOf(g)
                    XCTAssertEqual(d.twins[gf][gk], Int32(3 * f + k), "\(label): asymmetric twin", file: file, line: line)
                    XCTAssertEqual(d.faces[gf][gk], t[k == 2 ? 0 : k + 1], "\(label): twin origin mismatch", file: file, line: line)
                }
            }
            for vp in 0..<d.vertexPageCount {
                let exp = d.vertexPageBox(vp, vertices: s.vertices)
                let stored = d.vertexBVH.nodes[Int(d.vertexBVH.leafOf[vp])]
                XCTAssertEqual(stored.low, exp.low, "\(label): vertexBVH low page \(vp)", file: file, line: line)
                XCTAssertEqual(stored.high, exp.high, "\(label): vertexBVH high page \(vp)", file: file, line: line)
            }
            for fp in 0..<d.facePageCount {
                let exp = d.facePageBox(fp, vertices: s.vertices)
                let stored = d.faceBVH.nodes[Int(d.faceBVH.leafOf[fp])]
                XCTAssertEqual(stored.low, exp.low, "\(label): faceBVH low page \(fp)", file: file, line: line)
                XCTAssertEqual(stored.high, exp.high, "\(label): faceBVH high page \(fp)", file: file, line: line)
            }
        }
        _ = try s.compacted()
    }

    // MARK: Part 1 — trim on clean sculpt with coincident symmetrized horn vertices

    func testTrimSymmetrizedHornedSculptKeepsLineageLandmarkAndUntouchedVertices() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trim-repro-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        func step(_ json: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let r = try session.execute(Data(json.utf8))
            XCTAssertTrue(r.ok, String(decoding: r.response, as: UTF8.self), file: file, line: line)
        }
        try step(#"{"op":"sculptCreate","name":"ball","form":{"kind":"sphere","radius":0.5},"resolution":32}"#)
        try step(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","direction":[0,1,0],"angle":0.6}}"#)
        try step(#"{"op":"sculptGroups","name":"ball","groups":{"kind":"mask","group":1}}"#)
        try step(#"{"op":"sculptMask","name":"ball","mask":{"kind":"clear"}}"#)
        try step(#"{"op":"sculptDynamicTopology","name":"ball","enabled":true,"symmetry":{"mirror":["x"]}}"#)
        try step(#"{"op":"sculptGroups","name":"ball","hide":[1]}"#)
        try step(#"{"op":"sculptStrokes","name":"ball","detail":{"size":0.012},"strokes":[{"brush":"draw","stroke":{"radius":0.15,"strength":1},"path":{"points":[[0,0.6,0],[0,0.45,0.3],[0,0.25,0.45]]}}]}"#)
        try step(#"{"op":"sculptGroups","name":"ball","showAll":true}"#)
        try step(#"{"op":"sculptStrokes","name":"ball","symmetry":{"mirror":["x"]},"detail":{"size":0.01},"strokes":[{"brush":"snakeHook","stroke":{"radius":0.08,"strength":1},"path":{"points":[[0.3,0.1,0.38],[0.45,0.2,0.55],[0.55,0.3,0.7]]}}]}"#)
        try step(#"{"op":"sculptSymmetrize","name":"ball","axis":"x","keep":"positive"}"#)
        try step(#"{"op":"sculptDetailFlood","name":"ball","size":0.03,"mode":"both","symmetry":{"mirror":["x"]}}"#)
        // Place nose landmark and verify mask/group/position preservation.
        try step(#"{"op":"sculptLandmarks","name":"ball","set":{"nose":[0,0,0.5]}}"#)
        try step(#"{"op":"sculptMask","name":"ball","mask":{"kind":"normal","direction":[0,1,0],"angle":0.4}}"#)

        let before = try XCTUnwrap(session.game.sculpt("ball"))
        let beforeKey = before.key
        let noseBefore = try XCTUnwrap(before.position(of: XCTUnwrap(session.game.sculptNotes("ball").landmarks["nose"])))
        var beforePositions: [(v: Int, p: V3, m: Float)] = []
        for v in 0..<before.vertexSlotCount where before.isVertexAlive(v) {
            beforePositions.append((v, before.position(v), before.mask(v)))
        }
        try assertClosedManifold(before, "repro before trim")

        if let picDir = ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_PICTURES"] {
            try FileManager.default.createDirectory(atPath: picDir, withIntermediateDirectories: true)
            _ = try run(session, ["op": "sculptInfo", "name": "ball", "preview": [
                "views": ["front", "right", "threeQuarter", "top"], "width": 960, "height": 960,
                "shading": "clay", "cavity": 0.85, "png": "repro-before.png",
            ]])
            let dst = URL(fileURLWithPath: picDir).appendingPathComponent("repro-before.png")
            try? FileManager.default.removeItem(at: dst)
            try FileManager.default.copyItem(at: root.appendingPathComponent("repro-before.png"), to: dst)
        }

        // 1. Exact reproduction box from the brief (misses the bottom below v=0.80; previously failed
        //    on the untouched symmetrized horn with bit-identical vertices).
        try step(#"{"op":"sculptTrim","name":"ball","box":[[0,0.85],[1,1]],"view":"front","orthographic":true}"#)
        let afterRepro = try XCTUnwrap(session.game.sculpt("ball"))
        XCTAssertTrue(afterRepro.sharesDynamicLineage(with: before))
        XCTAssertEqual(afterRepro.key, beforeKey, "box missing the sculpt should leave it byte-identical")
        try assertClosedManifold(afterRepro, "repro after miss-box trim")

        // 2. Active trim box slicing off the bottom of the exact same horned sculpt (while leaving the
        //    symmetrized horn with bit-identical vertices untouched).
        try step(#"{"op":"sculptTrim","name":"ball","box":[[0,0.70],[1,1]],"view":"front","orthographic":true}"#)
        let after = try XCTUnwrap(session.game.sculpt("ball"))
        let afterKey = after.key
        XCTAssertTrue(after.isDynamicTopology)
        XCTAssertTrue(after.sharesDynamicLineage(with: before), "trim should preserve dynamic lineage")
        XCTAssertLessThan(after.volume, before.volume)
        try assertClosedManifold(after, "repro after cut-box trim")

        // Nose landmark survives at the exact same spot.
        let noseLandmark = try XCTUnwrap(session.game.sculptNotes("ball").landmarks["nose"])
        let noseAfter = try XCTUnwrap(after.position(of: noseLandmark))
        XCTAssertLessThan(length(noseAfter - noseBefore), 1e-5, "nose landmark moved")

        // Every vertex farther than 2 detail sizes (0.06 m) above the cut plane keeps its exact slot, position and mask.
        let cutY = after.bounds.low.y
        let detail: Float = 0.03
        var checkedUntouched = 0
        for item in beforePositions where item.p.y > cutY + 2 * detail {
            XCTAssertTrue(after.isVertexAlive(item.v), "untouched vertex \(item.v) killed")
            XCTAssertEqual(after.position(item.v), item.p, "untouched vertex \(item.v) moved")
            XCTAssertEqual(after.mask(item.v), item.m, "untouched vertex \(item.v) mask changed")
            checkedUntouched += 1
        }
        XCTAssertGreaterThan(checkedUntouched, 5000)

        // Undo and redo give exact keys before and after.
        try step(#"{"op":"sculptUndo","name":"ball"}"#)
        XCTAssertEqual(session.game.sculpt("ball")?.key, beforeKey)
        try step(#"{"op":"sculptRedo","name":"ball"}"#)
        XCTAssertEqual(session.game.sculpt("ball")?.key, afterKey)

        if let picDir = ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_PICTURES"] {
            _ = try run(session, ["op": "sculptInfo", "name": "ball", "preview": [
                "views": ["front", "right", "threeQuarter", "top"], "width": 960, "height": 960,
                "shading": "clay", "cavity": 0.85, "png": "repro-after.png",
            ]])
            _ = try run(session, ["op": "sculptInfo", "name": "ball", "preview": [
                "yaw": 0.45, "pitch": 0.85, "zoom": 1.0, "width": 800, "height": 800,
                "shading": "clay", "cavity": 0.6, "wireframe": true, "png": "repro-after-base.png",
            ]])
            for name in ["repro-after.png", "repro-after-base.png"] {
                let dst = URL(fileURLWithPath: picDir).appendingPathComponent(name)
                try? FileManager.default.removeItem(at: dst)
                try FileManager.default.copyItem(at: root.appendingPathComponent(name), to: dst)
            }
        }
    }

    func testRandomSeededSculptsTrimCleanlyOrReportSelfCrossing() throws {
        struct RNG {
            var state: UInt64
            mutating func next() -> UInt64 {
                state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                return state
            }
            mutating func unit() -> Float { Float((next() >> 40)) / Float(1 << 24) }
            mutating func range(_ lo: Float, _ hi: Float) -> Float { lo + (hi - lo) * unit() }
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trim-rand-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        _ = try run(session, ["op": "sculptCreate", "name": "base", "form": ["kind": "sphere", "radius": 0.5], "resolution": 16])
        let baseSculpt = try XCTUnwrap(session.game.sculpt("base"))

        let sym = BrushSymmetry(mirror: ["x"])
        let views = [(Float(0), Float(0)), (Float.pi / 2, 0), (0.6, -0.3), (-0.8, 0.25), (0, Float.pi / 2 - 0.1)]
        var succeeded = 0, selfCrossed = 0, empty = 0

        for seed in 1...36 {
            var rng = RNG(state: UInt64(seed) &* 0x9E37_79B9_7F4A_7C15 ^ 0xA5A5_5A5A)
            var s = baseSculpt
            _ = try s.enableDynamicTopology(symmetry: sym)
            // Apply mirrored snakeHook, crease, and pinch strokes.
            let sx = rng.range(0.18, 0.36), sy = rng.range(-0.1, 0.32), sz = rng.range(0.15, 0.38)
            let p0 = normalized(V3(sx, sy, sz)) * 0.5
            let dir = normalized(V3(rng.range(0.2, 0.9), rng.range(-0.2, 0.8), rng.range(0.1, 0.8)))
            let p1 = p0 + dir * rng.range(0.12, 0.25)
            let p2 = p1 + dir * rng.range(0.1, 0.22)
            _ = try s.apply(SculptStroke(.snakeHook, BrushStroke(samples: [BrushSample(p0), BrushSample(p1), BrushSample(p2)],
                                                                 radius: rng.range(0.08, 0.14), strength: 0.9, spacing: 0.18, symmetry: sym),
                                         detail: SculptDetail(sizing: .constant, size: rng.range(0.028, 0.045), mode: .both)))

            let c0 = normalized(V3(rng.range(0.1, 0.4), rng.range(-0.3, 0.3), rng.range(0.2, 0.5))) * 0.5
            let c1 = normalized(V3(rng.range(0.15, 0.45), rng.range(-0.25, 0.35), rng.range(0.1, 0.45))) * 0.5
            _ = try s.apply(SculptStroke(.crease, BrushStroke(samples: [BrushSample(c0), BrushSample(c1)],
                                                              radius: rng.range(0.07, 0.13), strength: rng.range(0.5, 0.9), symmetry: sym),
                                         invert: seed % 2 == 0,
                                         detail: SculptDetail(sizing: .constant, size: rng.range(0.028, 0.045), mode: .both)))

            let q0 = normalized(V3(rng.range(0.05, 0.4), rng.range(-0.3, 0.3), rng.range(-0.4, 0.4))) * 0.5
            let q1 = normalized(V3(rng.range(0.05, 0.4), rng.range(-0.3, 0.3), rng.range(-0.4, 0.4))) * 0.5
            _ = try s.apply(SculptStroke(.pinch, BrushStroke(samples: [BrushSample(q0), BrushSample(q1)],
                                                             radius: rng.range(0.07, 0.12), strength: rng.range(0.4, 0.8), symmetry: sym),
                                         detail: SculptDetail(sizing: .constant, size: rng.range(0.03, 0.05), mode: .both)))
            if seed % 4 == 0 {
                _ = try s.apply(SculptSymmetrize(axis: "x", keep: .positive))
            }
            try assertClosedManifold(s, "seed \(seed) pre-trim")

            let (yaw, pitch) = views[seed % views.count]
            let view = InspectionView(framing: s.bounds.low, s.bounds.high, yaw: yaw, pitch: pitch, width: 512, height: 512)
            let ortho = seed % 3 != 0
            let mode: SculptTrim.Mode = seed % 5 == 0 ? .keep : .remove
            let trim: SculptTrim
            if seed % 2 == 0 {
                let cut = rng.range(0.62, 0.82)
                trim = mode == .remove
                    ? SculptTrim.box(from: V2(0, cut), to: V2(1, 1), view: view, mode: mode, orthographic: ortho, detail: 0.04)
                    : SculptTrim.box(from: V2(0.15, 0.15), to: V2(0.85, 0.85), view: view, mode: mode, orthographic: ortho, detail: 0.04)
            } else {
                let cy = mode == .remove ? rng.range(0.68, 0.82) : 0.5
                let r: Float = mode == .remove ? 0.45 : 0.36
                let poly = (0..<6).map { i -> V2 in
                    let a = Float(i) * Float.pi * 2 / 6
                    return V2(0.5 + cosf(a) * r, cy + sinf(a) * r)
                }
                trim = SculptTrim(outline: poly, view: view, mode: mode, orthographic: ortho, detail: 0.04)
            }
            let beforeKey = s.key
            var copy = s
            do {
                let ch = try copy.apply(trim)
                if ch.isEmpty { empty += 1 }
                else {
                    try assertClosedManifold(copy, "seed \(seed) post-trim")
                    let trimmedKey = copy.key
                    try copy.undo(ch)
                    XCTAssertEqual(copy.key, beforeKey, "seed \(seed) undo key")
                    try copy.redo(ch)
                    XCTAssertEqual(copy.key, trimmedKey, "seed \(seed) redo key")
                    succeeded += 1
                }
            } catch {
                let msg = "\(error)"
                XCTAssertEqual(copy.key, beforeKey, "seed \(seed) failed trim mutated sculpt")
                XCTAssertFalse(msg.contains("not a clean skin"), "seed \(seed) refused clean skin: \(msg)")
                XCTAssertFalse(msg.contains("Repair it first"), "seed \(seed) told user to repair clean skin: \(msg)")
                XCTAssertTrue(msg.contains("crosses itself") || msg.contains("remove the entire sculpt"),
                              "seed \(seed) unexpected trim error: \(msg)")
                if msg.contains("crosses itself") { selfCrossed += 1 }
            }
        }
        print("RANDOM_TRIM total=36 succeeded=\(succeeded) empty=\(empty) selfCrossed=\(selfCrossed)")
        XCTAssertGreaterThanOrEqual(succeeded, 28)
    }

    // MARK: Part 2 & Part 3 — stroke edge quality and even trim caps

    func testStrokeQualityAndEvenTrimCap() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("polish-q-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)

        // 1. Mirrored crease strokes (coarse and fine detail, all timings) produce zero flipped faces.
        let cheekStroke: [String: Any] = [
            "brush": "crease", "invert": true, "stroke": ["radius": 0.016, "strength": 0.7],
            "path": ["points": [[0.042, 0.005, 0.115], [0.072, -0.01, 0.085], [0.092, -0.015, 0.04]], "curved": true],
        ]
        for (name, detail) in [
            ("d-fine", ["sizing": "constant", "size": 0.0025, "mode": "both"] as [String: Any]),
            ("d-before", ["sizing": "constant", "size": 0.0045, "mode": "both", "timing": "before"]),
            ("d-both", ["sizing": "constant", "size": 0.0045, "mode": "both"]),
        ] {
            _ = try run(session, ["op": "sculptCreate", "name": name, "form": ["kind": "sphere", "radius": 0.12], "resolution": 32])
            _ = try run(session, ["op": "sculptDynamicTopology", "name": name, "enabled": true, "symmetry": ["mirror": ["x"]]])
            _ = try run(session, ["op": "sculptStrokes", "name": name, "symmetry": ["mirror": ["x"]], "detail": detail, "strokes": [cheekStroke]])
            let s = try XCTUnwrap(session.game.sculpt(name))
            try assertClosedManifold(s, name)
            var badFaces = 0
            for f in 0..<s.faceSlotCount where s.isFaceAlive(f) {
                let c = s.corners(f)
                let a = s.position(c[0]), b = s.position(c[1]), d = s.position(c[2])
                let fn = normalized(cross(b - a, d - a))
                if dot(fn, normalized((a + b + d) / 3)) < 0.2 { badFaces += 1 }
            }
            XCTAssertEqual(badFaces, 0, "\(name) produced inverted/flipped faces")
        }

        // 2. Full beast sculpt: measure cheek/brow/nose ridge angles and trimmed base cap evenness.
        _ = try run(session, ["op": "sculptCreate", "name": "beast", "form": ["kind": "sphere", "radius": 0.12], "resolution": 32])
        _ = try run(session, ["op": "sculptDynamicTopology", "name": "beast", "enabled": true, "symmetry": ["mirror": ["x"]]])
        _ = try run(session, [
            "op": "sculptStrokes", "name": "beast",
            "symmetry": ["mirror": ["x"]],
            "detail": ["sizing": "constant", "size": 0.0045, "mode": "both"],
            "strokes": [
                ["brush": "snakeHook", "stroke": ["radius": 0.044, "strength": 0.95, "spacing": 0.12], "pinch": 0.05,
                 "path": ["points": [[0.052, 0.095, 0.015], [0.088, 0.148, -0.012], [0.122, 0.198, -0.036], [0.136, 0.242, -0.022], [0.124, 0.275, 0.012]], "curved": true]],
                ["brush": "snakeHook", "stroke": ["radius": 0.052, "strength": 0.9, "spacing": 0.12], "pinch": 0.03,
                 "path": ["points": [[0, -0.005, 0.115], [0, -0.012, 0.165], [0, -0.018, 0.212]]]],
                ["brush": "draw", "stroke": ["radius": 0.018, "strength": 0.75],
                 "path": ["points": [[0.015, 0.055, 0.105], [0.048, 0.062, 0.088], [0.075, 0.048, 0.068]], "curved": true]],
                ["brush": "drawSharp", "stroke": ["radius": 0.014, "strength": 0.65],
                 "path": ["points": [[0, 0.05, 0.108], [0, 0.028, 0.145], [0, 0.012, 0.19]]]],
                ["brush": "crease", "invert": true, "stroke": ["radius": 0.016, "strength": 0.7],
                 "path": ["points": [[0.042, 0.005, 0.115], [0.072, -0.01, 0.085], [0.092, -0.015, 0.04]], "curved": true]],
            ],
        ])
        let beast = try XCTUnwrap(session.game.sculpt("beast"))
        try assertClosedManifold(beast, "beast pre-trim")
        func ang(_ u: D3, _ v: D3) -> Double {
            let lu = (u * u).sum().squareRoot(), lv = (v * v).sum().squareRoot()
            guard lu > 0, lv > 0 else { return 0 }
            return acos(max(-1, min(1, (u * v).sum() / (lu * lv)))) * 180 / .pi
        }
        func measure(_ label: String, pts: [V3], radius: Float) -> (total: Int, u20: Int, coreU20: Int, dihMean: Double, dihP90: Double) {
            var total = 0, under20 = 0, coreU20 = 0, under10 = 0, minA = 180.0
            var edges: [Double] = [], dihs: [Double] = []
            func fnorm(_ f: Int) -> D3 {
                let c = beast.corners(f)
                let a = D3(beast.position(c[0])), b = D3(beast.position(c[1])), d = D3(beast.position(c[2]))
                let u = b - a, v = d - a
                let n = D3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
                let l = (n * n).sum().squareRoot()
                return l > 0 ? n / l : .zero
            }
            for f in 0..<beast.faceSlotCount where beast.isFaceAlive(f) {
                let ps = beast.corners(f).map(beast.position)
                let mid = (ps[0] + ps[1] + ps[2]) / 3
                let dist = pts.map { length(mid - $0) }.min() ?? .infinity
                guard dist <= radius else { continue }
                total += 1
                let a = D3(ps[0]), b = D3(ps[1]), d = D3(ps[2])
                let ma = min(ang(b - a, d - a), ang(d - b, a - b), ang(a - d, b - d))
                minA = min(minA, ma)
                if ma < 20 {
                    under20 += 1
                    if dist <= radius * 0.7 { coreU20 += 1 }
                }
                if ma < 10 { under10 += 1 }
                for k in 0..<3 {
                    edges.append(Double(length(ps[(k + 1) % 3] - ps[k])))
                    if let dyn = beast.dynamic {
                        let g = dyn.across(f, k)
                        if g > f { dihs.append(acos(max(-1, min(1, (fnorm(f) * fnorm(g)).sum()))) * 180 / .pi) }
                    }
                }
            }
            edges.sort(); dihs.sort()
            let p5 = edges[Int(Double(edges.count - 1) * 0.05)], p95 = edges[Int(Double(edges.count - 1) * 0.95)]
            let dihMean = dihs.reduce(0, +) / Double(max(1, dihs.count))
            let dihP90 = dihs.isEmpty ? 0 : dihs[Int(Double(dihs.count - 1) * 0.9)]
            let dihP95 = dihs.isEmpty ? 0 : dihs[Int(Double(dihs.count - 1) * 0.95)]
            print(String(format: "AFTER_REGION %-6s tris=%d <20=%d (core=%d) <10=%d minA=%.1f edgeRatio=%.2f | dih mean=%.2f p90=%.2f p95=%.2f max=%.2f",
                         (label as NSString).utf8String!, total, under20, coreU20, under10, minA, p95 / max(1e-9, p5),
                         dihMean, dihP90, dihP95, dihs.last ?? 0))
            return (total, under20, coreU20, dihMean, dihP90)
        }
        let cheek = measure("cheek", pts: [V3(0.042, 0.005, 0.115), V3(0.057, -0.002, 0.10), V3(0.072, -0.01, 0.085), V3(0.082, -0.013, 0.062), V3(0.092, -0.015, 0.04)], radius: 0.022)
        let brow = measure("brow", pts: [V3(0.015, 0.055, 0.105), V3(0.048, 0.062, 0.088), V3(0.075, 0.048, 0.068)], radius: 0.024)
        let nose = measure("nose", pts: [V3(0, 0.05, 0.108), V3(0, 0.028, 0.145), V3(0, 0.012, 0.19)], radius: 0.020)
        XCTAssertLessThanOrEqual(cheek.u20, 5)
        XCTAssertLessThanOrEqual(brow.u20, 10)
        XCTAssertEqual(nose.u20, 0)

        // Trim flat base cap at detail 0.006 and verify evenness.
        let detail = 0.006
        _ = try run(session, ["op": "sculptTrim", "name": "beast", "box": [[0, 0.80], [1, 1]], "view": "front", "orthographic": true, "detail": detail])
        let trimmed = try XCTUnwrap(session.game.sculpt("beast"))
        try assertClosedManifold(trimmed, "beast post-trim")
        var capEdges: [Double] = [], capTris = 0, capU20 = 0
        var seen = Set<SIMD2<Int>>()
        var minY = Float.infinity, maxY = -Float.infinity
        for f in 0..<trimmed.faceSlotCount where trimmed.isFaceAlive(f) && trimmed.group(f) == 1 {
            capTris += 1
            let c = trimmed.corners(f), ps = c.map(trimmed.position)
            for p in ps { minY = min(minY, p.y); maxY = max(maxY, p.y) }
            let a = D3(ps[0]), b = D3(ps[1]), d = D3(ps[2])
            if min(ang(b - a, d - a), ang(d - b, a - b), ang(a - d, b - d)) < 20 { capU20 += 1 }
            for k in 0..<3 {
                let key = SIMD2(min(c[k], c[(k + 1) % 3]), max(c[k], c[(k + 1) % 3]))
                if seen.insert(key).inserted { capEdges.append(Double(length(ps[(k + 1) % 3] - ps[k]))) }
            }
        }
        capEdges.sort()
        let p5 = capEdges[Int(Double(capEdges.count - 1) * 0.05)]
        let p50 = capEdges[capEdges.count / 2]
        let p95 = capEdges[Int(Double(capEdges.count - 1) * 0.95)]
        let within2x = Double(capEdges.filter { $0 >= detail * 0.5 && $0 <= detail * 2.0 }.count) / Double(capEdges.count)
        print(String(format: "AFTER_CAP tris=%d edges=%d <20=%d flat=%.2e | p5=%.5f p50=%.5f p95=%.5f ratio=%.2f within2x=%.1f%%",
                     capTris, capEdges.count, capU20, maxY - minY, p5, p50, p95, p95 / max(1e-9, p5), within2x * 100))
        XCTAssertGreaterThanOrEqual(within2x, 0.95, "at least 95% of cap edges must lie within 2x of detail")
        XCTAssertLessThan(p95 / p5, 1.45, "cap edge length spread p95/p5 should be tight")
        XCTAssertLessThan(maxY - minY, 1e-4, "orthographic base cap must stay flat")
        XCTAssertLessThanOrEqual(capU20, 4, "cap should have almost no triangles under 20 degrees")

        // Verify concave L-shaped lasso trim on a sphere produces an even, manifold cap.
        _ = try run(session, ["op": "sculptCreate", "name": "lassoBall", "form": ["kind": "sphere", "radius": 0.5], "resolution": 20])
        _ = try run(session, ["op": "sculptDynamicTopology", "name": "lassoBall", "enabled": true])
        let lShape = [[0.45, 0.45], [0.95, 0.45], [0.95, 0.65], [0.65, 0.65], [0.65, 0.95], [0.45, 0.95]]
        _ = try run(session, ["op": "sculptTrim", "name": "lassoBall", "outline": lShape, "view": "front", "orthographic": true, "detail": 0.05])
        let lassoTrimmed = try XCTUnwrap(session.game.sculpt("lassoBall"))
        try assertClosedManifold(lassoTrimmed, "concave lasso trimmed ball")
        var lassoEdges: [Double] = [], lassoSeen = Set<SIMD2<Int>>()
        for f in 0..<lassoTrimmed.faceSlotCount where lassoTrimmed.isFaceAlive(f) && lassoTrimmed.group(f) == 1 {
            let c = lassoTrimmed.corners(f), ps = c.map(lassoTrimmed.position)
            for k in 0..<3 {
                let key = SIMD2(min(c[k], c[(k + 1) % 3]), max(c[k], c[(k + 1) % 3]))
                if lassoSeen.insert(key).inserted { lassoEdges.append(Double(length(ps[(k + 1) % 3] - ps[k]))) }
            }
        }
        let lassoWithin = Double(lassoEdges.filter { $0 >= 0.025 && $0 <= 0.1 }.count) / Double(max(1, lassoEdges.count))
        print(String(format: "LASSO_CAP edges=%d within2x=%.1f%%", lassoEdges.count, lassoWithin * 100))
        XCTAssertGreaterThanOrEqual(lassoWithin, 0.95)

        // Verify coarse cube trim subdivides long cap boundary edges evenly.
        _ = try run(session, ["op": "sculptCreate", "name": "box", "mesh": "cube"])
        _ = try run(session, ["op": "sculptTrim", "name": "box", "box": [[0, 0.6], [1, 1]], "view": "front", "orthographic": true, "detail": 0.1])
        let trimmedBox = try XCTUnwrap(session.game.sculpt("box"))
        try assertClosedManifold(trimmedBox, "trimmed coarse cube")
        var boxCapEdges: [Double] = []
        var boxSeen = Set<SIMD2<Int>>()
        for f in 0..<trimmedBox.faceSlotCount where trimmedBox.isFaceAlive(f) && trimmedBox.group(f) == 1 {
            let c = trimmedBox.corners(f), ps = c.map(trimmedBox.position)
            for k in 0..<c.count {
                let key = SIMD2(min(c[k], c[(k + 1) % c.count]), max(c[k], c[(k + 1) % c.count]))
                if boxSeen.insert(key).inserted { boxCapEdges.append(Double(length(ps[(k + 1) % c.count] - ps[k]))) }
            }
        }
        let boxWithin = Double(boxCapEdges.filter { $0 >= 0.05 && $0 <= 0.2 }.count) / Double(max(1, boxCapEdges.count))
        print(String(format: "CUBE_CAP edges=%d within2x=%.1f%%", boxCapEdges.count, boxWithin * 100))
        XCTAssertGreaterThanOrEqual(boxWithin, 0.95)
    }

    func testTrimRejectsTrueSelfCrossingAtCutWithLocation() throws {
        // Build a closed cube-like sphere whose bottom crosses through itself, and trim across the crossing.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("trim-cross-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try AgentSession(workspace: root)
        _ = try run(session, ["op": "sculptCreate", "name": "s", "form": ["kind": "sphere", "radius": 0.5], "resolution": 16])
        var s = try XCTUnwrap(session.game.sculpt("s"))
        _ = try s.enableDynamicTopology()
        // Push the top pole down past the bottom pole to create a deep fold crossing the equator.
        let moved = (0..<s.vertexCount).map { v -> V3 in
            var p = s.position(v)
            if p.y > 0.35 && (p.x * p.x + p.z * p.z).squareRoot() < 0.25 { p.y -= 1.1 }
            return p
        }
        _ = try s.move(to: moved)
        let beforeKey = s.key
        let view = InspectionView(framing: s.bounds.low, s.bounds.high, yaw: 0, pitch: 0, width: 512, height: 512)
        do {
            let ch = try s.apply(SculptTrim.box(from: V2(0, 0.55), to: V2(1, 1), view: view, orthographic: true))
            // If exact arithmetic succeeded in cutting it cleanly, ensure it is valid and closed.
            try assertClosedManifold(s, "self-crossing cut succeeded")
            try s.undo(ch)
            XCTAssertEqual(s.key, beforeKey)
        } catch {
            let msg = "\(error)"
            XCTAssertEqual(s.key, beforeKey)
            XCTAssertTrue(msg.contains("crosses itself"), "expected self-crossing message, got: \(msg)")
            XCTAssertTrue(msg.contains("(") && msg.contains(")"), "expected coordinates in message, got: \(msg)")
            XCTAssertFalse(msg.contains("not a clean skin"))
        }
    }
}
