import Foundation

/// The remesher proper, on plain arrays.
struct QuadRemesher {
    static func run(positions: [D3], triangles: [SIMD3<Int32>], sharpAngle: Double?, target: Int, threads: Int,
                    log: (String) -> Void = { _ in }) throws -> (QuadCage, QuadSurface, QuadField) {
        var clock = Date()
        func lap(_ s: String) { log(s + String(format: " %.3f s", -clock.timeIntervalSinceNow)); clock = Date() }
        var mesh = QuadSurface(position: positions, corner: triangles.flatMap { [$0.x, $0.y, $0.z] })
        if let sharpAngle {
            let limit = cos(sharpAngle)
            for h in mesh.corner.indices where mesh.twin[h] >= 0 {
                let a = QuadMath.unit(mesh.doubledNormal(h / 3)), b = QuadMath.unit(mesh.doubledNormal(Int(mesh.twin[h]) / 3))
                if QuadMath.dot(a, b) < limit { mesh.feature[h] = true }
            }
        }
        let area = (0..<mesh.triangleCount).reduce(0) { $0 + mesh.area($1) }
        let h = (area / Double(target)).squareRoot()
        mesh.size = [Double](repeating: h, count: mesh.vertexCount)
        lap("input \(mesh.triangleCount) tris h \(h)")
        let tree = SurfaceTree(positions: positions.map { V3($0) }, triangles: triangles)
        lap("tree")
        var mesher = QuadWorkingMesher(mesh, ratio: 0.5, threads: threads)
        mesher.coarsen()
        lap("coarsen \(mesher.mesh.triangleCount)")
        mesher.refine(5) { points, normals in
            let block = 512
            return formParallelMap((points.count + block - 1) / block, threads: threads) { job -> [D3] in
                (job * block..<min(points.count, (job + 1) * block)).map { i in
                    guard normals[i] != .zero, let hit = tree.closest(to: V3(points[i])) else { return points[i] }
                    return QuadMath.dot(D3(hit.normal), normals[i]) > 0 ? D3(hit.position) : points[i]
                }
            }.flatMap { $0 }
        }
        let work = mesher.mesh
        lap("working \(work.triangleCount)")
        let frames = QuadFrames(work)
        var pulls = QuadField.bending(work, frames, rounds: 4)
        for t in pulls.indices { pulls[t].weight = min(1, pulls[t].weight * h) }
        let field = QuadField(work, frames, pulls: pulls, threads: threads)
        lap("field, singular \(field.index.filter { $0 != 0 }.count) sum \(field.index.reduce(0) { $0 + Int($1) })")
        let chart = try QuadChart(work, frames, field)
        lap("chart real \(chart.realCount) raw \(chart.unknowns)")
        let solve = QuadSolve(chart, threads: threads)
        lap("solve free \(solve.free.count)")
        var scale = 1.0, grid: QuadGrid?
        for _ in 0..<4 {
            let values = solve.rounded(scale: scale)
            let (_, real) = solve.coordinates(values.map(Double.init), scale: scale)
            grid = try QuadGrid(chart, raw: solve.raw(values), real: real)
            lap("round scale \(scale) quads \(grid!.quads) flipped \(grid!.flipped.count)")
            let ratio = Double(target) / max(grid!.quads, 1)
            if abs(ratio - 1) < 0.04 { break }
            scale *= ratio.squareRoot()
        }
        let cage = grid!.cage(pinned: [Bool](repeating: false, count: work.vertexCount))
        lap("cage \(cage.quads.count) broken \(cage.broken)")
        return (cage, work, field)
    }
}
