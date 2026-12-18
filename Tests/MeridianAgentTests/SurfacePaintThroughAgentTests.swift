import Foundation
import XCTest
@testable import Meridian
@testable import MeridianAgent

final class SurfacePaintThroughAgentTests: XCTestCase {
    private static let repoRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()

    private func runLine(_ session: AgentSession, _ line: String, label: String = "",
                         file: StaticString = #filePath, number: UInt = #line) throws -> JSON {
        let response = try session.execute(Data(line.utf8))
        let text = String(decoding: response.response, as: UTF8.self)
        XCTAssertTrue(response.ok, "\(label): \(text)", file: file, line: number)
        return try XCTUnwrap(JSONDecoder().decode(JSON.self, from: response.response).at("/result"), file: file, line: number)
    }

    private func loadFenlingSession(cacheDir: URL?) throws -> (root: URL, session: AgentSession, temporary: Bool) {
        if let cacheDir {
            let saved = cacheDir.appendingPathComponent("Fenling", isDirectory: true)
            if FileManager.default.fileExists(atPath: saved.appendingPathComponent("Meridian.project.json").path) {
                return (cacheDir, try AgentSession(workspace: cacheDir, project: "Fenling"), false)
            }
            try FileManager.default.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        }
        let root = cacheDir ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let session = try AgentSession(workspace: root)
        _ = try runLine(session, #"{"op":"createProject","path":"Fenling"}"#, label: "createProject")
        let raw = try String(contentsOf: Self.repoRoot.appendingPathComponent("Examples/Models/SculptedCreature.jsonl"), encoding: .utf8)
        for (idx, line) in raw.components(separatedBy: "\n").enumerated() {
            let n = idx + 1
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if n >= 50 { break }
            if trimmed.contains(#""op":"previewAsset""#) { continue }
            _ = try runLine(session, trimmed, label: "line \(n)")
        }
        if cacheDir != nil { _ = try runLine(session, #"{"op":"save"}"#, label: "save") }
        return (root, session, cacheDir == nil)
    }

    func testFenlingHornStrokesStayOffHeadAndPlateOnBlock() throws {
        let diag = ProcessInfo.processInfo.environment["MERIDIAN_PAINT_DIAG"] == "1"
        let outDir = ProcessInfo.processInfo.environment["MERIDIAN_PAINT_OUT"]
        let outURL = outDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        if let outURL { try FileManager.default.createDirectory(at: outURL, withIntermediateDirectories: true) }
        let tag = ProcessInfo.processInfo.environment["MERIDIAN_PAINT_TAG"] ?? "after"

        let (root, session, temporary) = try loadFenlingSession(cacheDir: outURL?.appendingPathComponent("fenling-base", isDirectory: true))
        defer { if temporary { try? FileManager.default.removeItem(at: root) } }

        let mesh = try XCTUnwrap(session.game.mesh("fenlingCage"))
        let surface = try PaintSurface(parts: [(0, mesh)])
        let doc = SurfacePaint(name: "hornOnly", source: "fenlingCage", width: 1024, height: 1024,
                               base: PaintValues(color: V3(0, 1, 0)),
                               layers: [PaintLayer(name: "details", kind: .paint)])

        // The two mirrored curved horn strokes from Examples/Models/SculptedCreature.jsonl line 52.
        let hornPath1 = BrushPath(points: [V3(0.06, 0.635, 0.025), V3(0.088, 0.675, 0.002), V3(0.118, 0.718, -0.042), V3(0.132, 0.746, -0.086)], curved: true)
        let hornPath2 = BrushPath(points: [V3(0.08, 0.638, 0.006), V3(0.108, 0.676, -0.018), V3(0.132, 0.718, -0.058), V3(0.138, 0.746, -0.096)], curved: true)
        let tree = surface.tree()
        func makeStrokes(_ path: BrushPath) throws -> [PaintStroke] {
            try path.samples(on: tree, step: 0.024 * 0.25).map {
                PaintStroke(brush: BrushStroke(samples: $0, radius: 0.024, strength: 1, hardness: 0.6,
                                               symmetry: BrushSymmetry(mirror: ["x"])),
                            values: PaintValues(color: PaintValues.hex("#c4aa82")!, roughness: 0.44),
                            paintThrough: true, depth: 0.055)
            }
        }
        let s1 = try makeStrokes(hornPath1)
        let s2 = try makeStrokes(hornPath2)

        let canvas = try SurfacePaintCanvas(document: doc, surface: surface, textures: { _ in nil })
        try canvas.paint(s1 + s2, layer: "details")

        // Horn centerline capsules (from SculptedCreature.jsonl line 11).
        let segs: [(a: V3, b: V3, r1: Float, r2: Float)] = [
            (V3(0.048, 0.618, 0.012), V3(0.086, 0.672, -0.016), 0.024, 0.019),
            (V3(0.086, 0.672, -0.016), V3(0.118, 0.718, -0.058), 0.019, 0.013),
            (V3(0.118, 0.718, -0.058), V3(0.132, 0.742, -0.095), 0.013, 0.008),
        ]
        func hornRatio(_ p: V3) -> Float {
            let mp = V3(abs(p.x), p.y, p.z)
            var best = Float.infinity
            for seg in segs {
                let ab = seg.b - seg.a
                let t = max(0, min(1, dot(mp - seg.a, ab) / dot(ab, ab)))
                let r = seg.r1 + (seg.r2 - seg.r1) * t
                best = min(best, length(mp - (seg.a + ab * t)) / r)
            }
            return best
        }

        var totalPainted = 0, outside15 = 0, hornBackPainted = 0, hornBackTotal = 0
        var hornMidPainted = 0, hornMidTotal = 0
        var maxRatio: Float = 0, worstP = V3.zero
        var outSamples: [String] = [], missSamples: [String] = []
        let atlas = canvas.atlas
        for i in 0..<(atlas.tileCount << 12) where atlas.triangle[i] >= 0 {
            let tx = atlas.texel(i)
            let ratio = hornRatio(tx.position)
            let lanes = canvas.evaluate(i)
            let changed = abs(lanes[0]) > 1e-4 || abs(lanes[1] - 1) > 1e-4 || abs(lanes[2]) > 1e-4
            if ratio <= 1.2 && tx.position.y > 0.65 && tx.normal.z < -0.3 {
                hornBackTotal += 1
                if changed { hornBackPainted += 1 }
            }
            if ratio <= 1.15 && tx.position.y > 0.65 && tx.position.y < 0.72 {
                hornMidTotal += 1
                if changed {
                    hornMidPainted += 1
                } else if missSamples.count < 8 && tx.position.x > 0 {
                    missSamples.append(String(format: "p=(%.4f,%.4f,%.4f) n=(%.2f,%.2f,%.2f) r=%.2f",
                                              tx.position.x, tx.position.y, tx.position.z, tx.normal.x, tx.normal.y, tx.normal.z, ratio))
                }
            }
            if changed {
                totalPainted += 1
                if ratio > 1.5 {
                    outside15 += 1
                    if outSamples.count < 8 && tx.position.x > 0 {
                        outSamples.append(String(format: "p=(%.4f,%.4f,%.4f) n=(%.2f,%.2f,%.2f) r=%.2f g=%.3f",
                                                 tx.position.x, tx.position.y, tx.position.z, tx.normal.x, tx.normal.y, tx.normal.z, ratio, lanes[1]))
                    }
                }
                if ratio > maxRatio { maxRatio = ratio; worstP = tx.position }
            }
        }

        if diag {
            var bestS1 = Double.infinity, bestBoth = Double.infinity
            for _ in 0..<5 {
                let c1 = try SurfacePaintCanvas(document: doc, surface: surface, textures: { _ in nil })
                let t0 = Date()
                try c1.paint(s1, layer: "details")
                bestS1 = min(bestS1, Date().timeIntervalSince(t0) * 1000)
                let c2 = try SurfacePaintCanvas(document: doc, surface: surface, textures: { _ in nil })
                let t1 = Date()
                try c2.paint(s1 + s2, layer: "details")
                bestBoth = min(bestBoth, Date().timeIntervalSince(t1) * 1000)
            }
            let hornStrokeJSON = ##"{"path":{"points":[[0.06,0.635,0.025],[0.088,0.675,0.002],[0.118,0.718,-0.042],[0.132,0.746,-0.086]],"curved":true},"brush":{"radius":0.024,"strength":1,"hardness":0.6,"symmetry":{"mirror":["x"]}},"values":{"color":"#c4aa82","roughness":0.44},"paintThrough":true,"depth":0.055}"##
            var bestAgent = Double.infinity, bestAgentWarm = Double.infinity
            for k in 0..<3 {
                let d = "HornBench_\(tag)_\(k)"
                _ = try runLine(session, #"{"op":"paintSurface","name":"\#(d)","source":"fenlingCage","width":1024,"base":{"color":[0,1,0]},"layers":[{"name":"details","kind":"paint"}]}"#)
                let t0 = Date()
                _ = try runLine(session, #"{"op":"paintStrokes","name":"\#(d)","layer":"details","strokes":[\#(hornStrokeJSON)]}"#)
                bestAgent = min(bestAgent, Date().timeIntervalSince(t0) * 1000)
                let t1 = Date()
                _ = try runLine(session, #"{"op":"paintStrokes","name":"\#(d)","layer":"details","strokes":[\#(hornStrokeJSON)]}"#)
                bestAgentWarm = min(bestAgentWarm, Date().timeIntervalSince(t1) * 1000)
            }
            print(String(format: "PAINT_DIAG tag=%@ s1=%.2fms both=%.2fms agent=%.2fms agentWarm=%.2fms total=%d out1.5r=%d hornBack=%d/%d hornMid=%d/%d maxRatio=%.2f worstP=%@",
                         tag, bestS1, bestBoth, bestAgent, bestAgentWarm, totalPainted, outside15, hornBackPainted, hornBackTotal, hornMidPainted, hornMidTotal, maxRatio, "\(worstP)"))
            for line in outSamples { print("  OUT:", line) }
            for line in missSamples { print("  MISS:", line) }
        }

        if let outURL {
            let paintRaw = try String(contentsOf: Self.repoRoot.appendingPathComponent("Examples/Models/SculptedCreature.jsonl"), encoding: .utf8)
            let lines = paintRaw.components(separatedBy: "\n")
            let docName = "FenlingDiag_\(tag)"
            for n in [50, 51, 52, 53, 55] {
                var l = lines[n - 1].trimmingCharacters(in: .whitespacesAndNewlines)
                l = l.replacingOccurrences(of: "FenlingPaint", with: docName)
                l = l.replacingOccurrences(of: "@renders/07b-paint-head.png", with: "@renders/07b-paint-head-\(tag).png")
                _ = try runLine(session, l, label: "paint line \(n)")
            }
            _ = try runLine(session, #"{"op":"previewAsset","name":"fenlingCage","material":"\#(docName)","views":["front","back","top","right"],"width":800,"height":800,"target":[0,0.62,0.0],"zoom":3.2,"png":"@renders/horn-closeup-\#(tag).png"}"#)
            for file in ["07b-paint-head-\(tag).png", "horn-closeup-\(tag).png"] {
                let src = root.appendingPathComponent("Fenling/Renders/\(file)")
                let dst = outURL.appendingPathComponent(file)
                if FileManager.default.fileExists(atPath: dst.path) { try FileManager.default.removeItem(at: dst) }
                try FileManager.default.copyItem(at: src, to: dst)
            }

            // Render both sides and top of the plate-on-block fixture.
            let pRoot = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: pRoot, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: pRoot) }
            let ps = try AgentSession(workspace: pRoot)
            _ = try runLine(ps, #"{"op":"createProject","path":"Plate"}"#)
            _ = try runLine(ps, #"{"op":"shape","name":"fin","kind":"box","radius":0.004,"height":0.092,"edits":[{"kind":"transform","scale":[1,1,15]}]}"#)
            _ = try runLine(ps, #"{"op":"shape","name":"stand","kind":"box","radius":0.12,"height":0.10,"edits":[{"kind":"transform","offset":[0,-0.05,0]},{"kind":"boolean","mode":"union","operand":"fin","offset":[0,0.044,0]},{"kind":"uvUnwrap"}]}"#)
            _ = try runLine(ps, ##"{"op":"paintSurface","name":"StandPaint","source":"stand","width":512,"base":{"color":"#3a7a42","roughness":0.7},"layers":[{"name":"L","kind":"paint"}]}"##)
            _ = try runLine(ps, ##"{"op":"paintStrokes","name":"StandPaint","layer":"L","strokes":[{"path":{"points":[[0.004,0.015,0],[0.004,0.055,0]]},"brush":{"radius":0.025,"strength":1,"hardness":0.7},"values":{"color":"#e03020","roughness":0.35},"paintThrough":true,"depth":0.08}]}"##)
            _ = try runLine(ps, #"{"op":"flattenPaint","name":"StandPaint"}"#)
            _ = try runLine(ps, #"{"op":"previewAsset","name":"stand","material":"StandPaint","views":["right","left","top","threeQuarter"],"width":800,"height":800,"png":"@renders/plate-on-block-\#(tag).png"}"#)
            let srcPlate = pRoot.appendingPathComponent("Plate/Renders/plate-on-block-\(tag).png")
            let dstPlate = outURL.appendingPathComponent("plate-on-block-\(tag).png")
            if FileManager.default.fileExists(atPath: dstPlate.path) { try FileManager.default.removeItem(at: dstPlate) }
            try FileManager.default.copyItem(at: srcPlate, to: dstPlate)
        }

        XCTAssertEqual(outside15, 0, "head texels beyond 1.5 horn radii changed by horn strokes")
        XCTAssertGreaterThan(Double(hornBackPainted) / Double(max(1, hornBackTotal)), 0.9, "horn back side must stay painted")
        XCTAssertGreaterThan(Double(hornMidPainted) / Double(max(1, hornMidTotal)), 0.98, "horn circumference must stay painted")
    }
}
