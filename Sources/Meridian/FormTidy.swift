import Foundation

/// Removes the needle-thin triangles dual contouring leaves where a crease
/// runs across the cells at a slant or wanders, so a form can be displaced,
/// refined and simplified like any other mesh.
///
/// Each poor triangle is mended by the one local change that leaves its
/// neighbourhood best shaped: folding one of its short edges to a point, or
/// turning its long edge round to the other diagonal of the pair it sits in,
/// or sliding one of its points along smooth surface toward the middle of its
/// neighbours and back onto the true surface.
/// A change is kept only if it raises the worst triangle it touches, keeps
/// the surface closed and manifold (the link condition is checked before
/// every fold), turns no face over, and keeps every crease and corner where
/// the mesher found it. Triangles are visited in order on one thread, so the
/// result is the same on every run.
enum FormTidy {
    /// Shape of a triangle: 4√3 times its area over the sum of its squared
    /// sides. 1 for an equilateral triangle, 0.87 for half a square, 0 for a needle.
    @inline(__always) static func quality(_ a: V3, _ b: V3, _ c: V3) -> Float {
        let sides = dot(b - a, b - a) + dot(c - b, c - b) + dot(a - c, a - c)
        guard sides > 0 else { return 0 }
        return 3.4641016 * length(cross(b - a, c - a)) / sides
    }

    /// Triangles worse than this are mended.
    static let target: Float = 0.25
    /// A face at least this well shaped has a direction worth trusting.
    static let trusted: Float = 0.25
    /// Faces further apart than about 30 degrees belong to different sides of a crease.
    static let crease: Float = 0.866
    /// How far, in cells, a folded-away point may end up from the surface.
    /// Every point the mesher placed lies on the true surface, so this is
    /// the most a fold can move it; turns are held to the same.
    static let reach: Float = 0.15
    private static let sweeps = 12

    struct Report: Sendable, Equatable {
        var folded = 0, turned = 0, slid = 0
        /// Quality of the worst triangle left.
        var worst: Float = 1
    }

    /// Mend `surface` in place. `cell` is the mesher's cell size: it bounds
    /// how far a change may move the surface.
    @discardableResult
    static func tidy(_ surface: inout FormSurface, field: FormField, cell: Float, threads: Int) -> Report {
        var mesh = FormTidyMesh(surface)
        var report = Report()
        var work = poor(mesh, threads: threads)
        for _ in 0..<sweeps where !work.isEmpty {
            var touched: [UInt32] = []
            for t in work where mesh.alive[Int(t)] && mesh.quality(t) < target {
                // Where the surface was meshed finer, every limit is measured in the finer cells.
                let cell = surface.sizes.isEmpty ? cell : mesh.corners(t).reduce(cell) { min($0, surface.sizes[Int($1)]) }
                guard let change = best(mesh, t, field: field, cell: cell) else { continue }
                var points: [UInt32]
                switch change {
                case .fold(let from, let to):
                    points = mesh.fold(from, onto: to).flatMap { mesh.corners($0) }
                    report.folded += 1
                case .turn(let first, let second):
                    mesh.turn(first, second)
                    points = mesh.corners(first) + mesh.corners(second)
                    report.turned += 1
                case .slide(let v, let place, let normal):
                    mesh.slide(v, to: place, normal: normal)
                    points = [v] + mesh.neighbours(v)
                    report.slid += 1
                }
                // A change can make a neighbour mendable that was not before, so look again at all of them.
                for p in Set(points).sorted() { touched += mesh.fan(p) }
            }
            work = Array(Set(touched.filter { mesh.alive[Int($0)] && mesh.quality($0) < target })).sorted()
        }
        surface = mesh.compacted(surface)
        report.worst = worst(surface, threads: threads)
        return report
    }

    /// Quality of the worst triangle of a surface.
    static func worst(_ surface: FormSurface, threads: Int) -> Float {
        let count = surface.indices.count / 3, portion = 65536
        let p = surface.positions, i = surface.indices
        return formParallelMap((count + portion - 1) / portion, threads: threads) { job -> Float in
            var low: Float = 1
            for t in job * portion..<min(count, (job + 1) * portion) {
                low = min(low, quality(p[Int(i[3 * t])], p[Int(i[3 * t + 1])], p[Int(i[3 * t + 2])]))
            }
            return low
        }.min() ?? 1
    }

    /// Every triangle below the target, in order.
    private static func poor(_ mesh: FormTidyMesh, threads: Int) -> [UInt32] {
        let count = mesh.indices.count / 3, portion = 65536
        return formParallelMap((count + portion - 1) / portion, threads: threads) { job -> [UInt32] in
            (job * portion..<min(count, (job + 1) * portion)).compactMap { mesh.quality(UInt32($0)) < target ? UInt32($0) : nil }
        }.flatMap { $0 }
    }

    enum Change: Equatable {
        case fold(UInt32, UInt32)
        case turn(UInt32, UInt32)
        case slide(UInt32, V3, V3)
    }

    /// The change to a poor triangle that leaves the best worst triangle, or nil when none is sound.
    static func best(_ mesh: FormTidyMesh, _ t: UInt32, field: FormField, cell: Float) -> Change? {
        let corners = mesh.corners(t)
        var pick: Change?, score: Float = -1
        for k in 0..<3 {
            let a = corners[k], b = corners[(k + 1) % 3]
            for (from, to) in [(a, b), (b, a)] {
                if let s = mesh.foldScore(from, onto: to, cell: cell), s > score { (pick, score) = (.fold(from, to), s) }
            }
            if let other = mesh.across(t, a, b), let s = mesh.turnScore(t, other, cell: cell), s > score {
                (pick, score) = (.turn(t, other), s)
            }
            if let s = mesh.slideScore(a, field: field, cell: cell), s.score > score { (pick, score) = (.slide(a, s.place, s.normal), s.score) }
        }
        return pick
    }
}
