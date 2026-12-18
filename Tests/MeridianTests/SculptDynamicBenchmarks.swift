import Foundation
import XCTest
@testable import Meridian

/// Benchmarks for dynamic topology. Off unless `MERIDIAN_SCULPT_BENCHMARKS=1`:
///     MERIDIAN_SCULPT_BENCHMARKS=1 swift test -c release --filter 'MeridianTests.SculptDynamicBenchmarks'
final class SculptDynamicBenchmarks: XCTestCase {
    private func seconds(_ body: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock(), start = clock.now
        try body()
        let d = clock.now - start
        return Double(d.components.seconds) + Double(d.components.attoseconds) * 1e-18
    }

    private func estimatedBytes(_ s: Sculpt) -> Int {
        if let d = s.dynamic {
            let vPages = s.vertices.pages.count, fPages = d.faces.pages.count
            let bvhNodes = (d.faceBVH.nodes.pages.count + d.vertexBVH.nodes.pages.count) * 256 * MemoryLayout<SculptBVHNode>.stride
            let bvhLeaves = (d.faceBVH.leafOf.pages.count + d.vertexBVH.leafOf.pages.count) * 256 * 4
            let parts = d.parts.pages.count * 256 * 2
            let base = s.storesBase ? vPages * 256 * 16 : 0
            return vPages * 256 * (16 + 16 + 4) + fPages * 256 * (12 + 12 + 4) + parts + base + bvhNodes + bvhLeaves
        }
        let t = s.topology
        let vPages = s.vertices.pages.count, gPages = s.groups.pages.count
        let base = s.storesBase ? vPages * 256 * 16 : 0
        return vPages * 256 * (16 + 16) + gPages * 256 * 4 + base
            + t.faces.count * 16 + t.parts.count * 2 + t.uvs.count * 8
            + (t.ringStart.count + t.ring.count + t.spokes.count + t.pageFaces.count + t.foreign.count + t.adjacent.count) * 4
            + s.boxes.pages.count * 256 * MemoryLayout<RayBounds>.stride
    }

    func testDynamicTopologyPerformance() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MERIDIAN_SCULPT_BENCHMARKS"] == "1",
                          "Set MERIDIAN_SCULPT_BENCHMARKS=1 to measure")
        // 1. A dab over ~20,000 triangles with refinement (on a ~200k-triangle sphere).
        let medium = try SculptFixtures.ball(128, radius: 1) // 98,304 quads -> 196,608 triangles
        var dyn = try Sculpt(medium)
        let enterTime = try seconds { _ = try dyn.enableDynamicTopology() }
        // Radius 0.72 covers ~20,500 triangles around the top pole of the cube-sphere.
        let radius: Float = 0.72
        var coveredFaces = 0
        var localEdges: [Float] = []
        for fp in dyn.dynamic!.faceBVH.pages(within: radius, of: V3(0, 1, 0)) {
            for f in dyn.dynamic!.faces.range(fp) {
                let t = dyn.dynamic!.faces[f]
                guard t.x >= 0 else { continue }
                let pa = dyn.position(Int(t.x)), pb = dyn.position(Int(t.y)), pc = dyn.position(Int(t.z))
                let mid = (pa + pb + pc) / 3
                if length(mid - V3(0, 1, 0)) <= radius {
                    coveredFaces += 1
                    localEdges.append(length(pb - pa))
                    localEdges.append(length(pc - pb))
                    localEdges.append(length(pa - pc))
                }
            }
        }
        localEdges.sort()
        let localEdge = localEdges[localEdges.count / 2]
        var bestDab = Double.infinity, afterFaces = 0
        for _ in 0..<5 {
            let detail = SculptDetail(sizing: .constant, size: localEdge * 1.18, mode: .refine, timing: .after)
            let session = try SculptSession(dyn, stroke: SculptStroke(.draw, BrushStroke(radius: radius, strength: 0.6), detail: detail))
            let t = try seconds { _ = try session.add(BrushSample(V3(0, 1, 0), normal: V3(0, 1, 0))) }
            bestDab = min(bestDab, t)
            afterFaces = session.sculpt.faceCount
        }
        var bestBoth = Double.infinity, afterBoth = 0
        for _ in 0..<5 {
            let detail = SculptDetail(sizing: .constant, size: localEdge * 1.18, mode: .both, timing: .both)
            let session = try SculptSession(dyn, stroke: SculptStroke(.draw, BrushStroke(radius: radius, strength: 0.6), detail: detail))
            let t = try seconds { _ = try session.add(BrushSample(V3(0, 1, 0), normal: V3(0, 1, 0))) }
            bestBoth = min(bestBoth, t)
            afterBoth = session.sculpt.faceCount
        }
        var bestRefineAll = Double.infinity, afterAll = 0
        for _ in 0..<5 {
            let detail = SculptDetail(sizing: .constant, size: localEdge * 0.90, mode: .refine, timing: .before)
            let session = try SculptSession(dyn, stroke: SculptStroke(.draw, BrushStroke(radius: radius, strength: 0.6), detail: detail))
            let t = try seconds { _ = try session.add(BrushSample(V3(0, 1, 0), normal: V3(0, 1, 0))) }
            bestRefineAll = min(bestRefineAll, t)
            afterAll = session.sculpt.faceCount
        }
        print(String(format: "DYNTOPO enter 196k tris: %.2f ms", enterTime * 1000))
        print(String(format: "DYNTOPO dab (%d tris in reach, localEdge %.4f, refine -> +%d tris): %.2f ms",
                     coveredFaces, localEdge, afterFaces - dyn.faceCount, bestDab * 1000))
        print(String(format: "DYNTOPO dab (%d tris in reach, both/both -> +%d tris): %.2f ms",
                     coveredFaces, afterBoth - dyn.faceCount, bestBoth * 1000))
        print(String(format: "DYNTOPO dab (%d tris in reach, heavy refine -> +%d tris): %.2f ms",
                     coveredFaces, afterAll - dyn.faceCount, bestRefineAll * 1000))

        // 2. detailFlood of ~1,000,000 triangles to >= 2x density.
        let big = try SculptFixtures.ball(289, radius: 1) // 501,126 quads -> 1,002,252 triangles
        var plainBig = try Sculpt(big)
        var dynBig = plainBig
        _ = try dynBig.enableDynamicTopology()
        let bigEdge = dynBig.edgeLength
        // Compare memory at ~1M triangles (compact dynBig to plain all-tri Sculpt).
        plainBig = try dynBig.compacted()
        let plainBytes = estimatedBytes(plainBig)
        let dynBytes = estimatedBytes(dynBig)
        print(String(format: "DYNTOPO memory @ %d tris: plain %.1f MiB, dynamic %.1f MiB (ratio %.2fx)",
                     dynBig.triangleCount, Double(plainBytes) / 1_048_576, Double(dynBytes) / 1_048_576,
                     Double(dynBytes) / Double(plainBytes)))

        // Splitting at bigEdge * 0.92 hits ~half-to-all long edges (~2x triangle density).
        var bestFlood = Double.infinity
        var floodedTris = 0
        for _ in 0..<3 {
            var copy = dynBig
            let t = try seconds {
                _ = try copy.apply(SculptDetailFlood(size: bigEdge * 0.92, mode: .both, passes: 1))
            }
            bestFlood = min(bestFlood, t)
            floodedTris = copy.triangleCount
        }
        print(String(format: "DYNTOPO detailFlood %d -> %d tris: %.2f ms",
                     dynBig.triangleCount, floodedTris, bestFlood * 1000))
    }
}
