import Foundation

/// A place where the solid, or the gap between two of its surfaces, is
/// thinner than the cells it was sampled with.
struct FormThinFinding: Sendable, Equatable {
    var position: V3
    /// Metres from one surface to the other.
    var thickness: Float
    /// True for a gap between two surfaces, false for a thin piece of solid.
    var gap: Bool
    /// True when it is thin both ways across, as a wire is, and so curves within a cell or two.
    var round = false
    /// True when its two sides open at more than a few degrees: the edge of a blade, not a sheet.
    var tapered = false
}

/// What a mesh did about thin features, for the report.
public struct FormThinReport: Codable, Sendable, Equatable {
    public struct Lost: Codable, Sendable, Equatable {
        /// Somewhere on the feature, and its thickness there in metres.
        public var at: V3
        public var thickness: Float
        /// `solid` for a thin plate, wall or wire; `gap` for a narrow slot between two surfaces.
        public var kind: String
    }
    /// How many times the cell was halved where the form is thinnest. 0 when nothing was thin.
    public var levels = 0
    /// The thinnest feature this mesh holds at its true thickness, in metres.
    public var limit: Float = 0
    /// Triangles in the finer parts of the mesh as first meshed, before tidying folds a few away.
    public var refinedTriangles = 0
    /// The thinnest place found on a plate, wall, wire or slot, in metres; 0
    /// when nothing was thin. Measured square across where it could be, on a slant otherwise.
    public var thinnest: Float = 0
    /// Cells of the grid holding a feature thinner than `limit`, and up to eight of them, thinnest first.
    public var lostPlaces = 0
    public var lost: [Lost] = []
}

/// The rules for thin features.
enum FormThin {
    /// A feature is meshed right when it spans this many cells; a round one, twice as many.
    static let span: Float = 2
    /// The most times a cell is halved for a flat feature, so that features
    /// down to a quarter of a cell are held. A round one gets one halving more.
    static let levels = 3
    /// A lattice point this many cells from the surface, with no deeper point
    /// beside it, is looked at closely.
    static let shallow: Float = 0.9
    /// Surfaces facing each other within about 26 degrees count as the two sides of one thin feature.
    static let facing: Float = 0.9
    /// Sides within about 6 degrees of parallel make a sheet or a slot. Sides
    /// that open wider make an edge: a solid one is still cut finer, so that
    /// a blade keeps its edge, but where it runs out to nothing is not a
    /// feature lost; and two surfaces closing on each other in a crevice are
    /// left to the cells as they are.
    static let parallel: Float = 0.9945
    /// A feature measuring this share of the span is taken to span it, so that
    /// one of exactly two cells is not cut finer over a rounding error.
    static let slack: Float = 0.95

    /// How many times a cell of size `cell` must be halved to hold a feature of this thickness.
    static func level(_ thickness: Float, cell: Float) -> Int {
        var level = 0, size = cell * span * slack
        while thickness < size, level < 12 { level += 1; size *= 0.5 }
        return level
    }

    /// How many halvings a finding gets when flat features may be cut
    /// `levels` times, and whether it is too thin to hold even so. A round
    /// one is given twice the cells across where there is room, so that a
    /// wire comes out round and not square, and one halving more to do it in.
    static func need(_ finding: FormThinFinding, cell: Float, levels: Int) -> (want: Int, lost: Bool) {
        let most = finding.round && levels > 0 ? levels + 1 : levels
        let asked = level(finding.thickness, cell: cell)
        return (min(most, finding.round ? level(finding.thickness * 0.5, cell: cell) : asked), asked > most && !finding.tapered)
    }
}

extension FormBlockMesher {
    /// The way out of the form at a point, and the point it was read at. Halfway between the two sides of a
    /// feature they pull equally and the slope cancels, and a lattice point can lie exactly there, with every
    /// other one along a plate or slot that runs square or at 45 degrees to the grid. The slope is then read
    /// a little to one side, along whichever axis leaves the middle. Close by the middle the slope is cut short
    /// and points askew, so anything short of a full slope is read again.
    private func outward(_ field: FormField, _ p: V3) -> (V3, V3)? {
        let step = grid.cell * 0.02
        /// The slope and not only its direction: 1 for a true distance, less where two sides meet.
        func slope(_ p: V3) -> V3 {
            let a = V3(1, -1, -1), b = V3(-1, -1, 1), c = V3(-1, 1, -1), d = V3(1, 1, 1)
            return (a * field.distance(p + a * step) + b * field.distance(p + b * step)
                + c * field.distance(p + c * step) + d * field.distance(p + d * step)) / (4 * step)
        }
        var best = slope(p), at = p
        if length(best) < 0.97 {
            for axis in 0..<3 {
                var q = p
                q[axis] += step * 4
                let there = slope(q)
                if length(there) > length(best) { (best, at) = (there, q) }
            }
        }
        let way = normalized(best)
        return way == .zero || !length(best).isFinite ? nil : (at, way)
    }

    /// From a point on the surface, how far the solid (`gap` false) or the
    /// air (`gap` true) reaches along `way` before the next surface, when
    /// that surface faces this one and lies within `reach`; and whether the
    /// two open away from each other, as the sides of a wedge do.
    func extent(_ field: FormField, from q: V3, along way: V3, gap: Bool, reach: Float) -> (across: Float, tapered: Bool)? {
        let h = grid.cell, least = h / 64, sign: Float = gap ? -1 : 1
        // Step in until the line is inside what is being measured.
        var t = least, w = sign * field.distance(q + way * t), tries = 0
        while w >= 0 {
            tries += 1
            guard tries < 4 else { return nil }
            t *= 2
            w = sign * field.distance(q + way * t)
        }
        let entry = t - least
        while t - entry < reach {
            let step = min(max(-w, least), h * 0.5)
            var next = t + step, value = sign * field.distance(q + way * next)
            if value < 0, value > w {
                // Past the middle and rising: jump to where the rise would reach zero.
                let jump = (-value) * step / (value - w)
                (t, w) = (next, value)
                next = t + min(jump * 1.05 + least * 0.5, h * 0.5)
                value = sign * field.distance(q + way * next)
            }
            if value >= 0 {
                // The far side lies between the two. Near a rim the field between them does not run
                // straight, the nearest surface being the rim's own, so close in before reading it off.
                var a = t, wa = w, b = next, wb = value
                for _ in 0..<6 {
                    let m = (a + b) * 0.5, wm = sign * field.distance(q + way * m)
                    if wm >= 0 { (b, wb) = (m, wm) } else { (a, wa) = (m, wm) }
                }
                let exit = wb > wa ? a + (b - a) * (-wa) / (wb - wa) : b
                let facing = formGradient(field, q + way * next, h * 0.02)
                let turn = sign * dot(facing, way)
                guard turn > FormThin.facing else { return nil }
                return (exit - entry, turn < FormThin.parallel)
            }
            (t, w) = (next, value)
        }
        return nil
    }

    /// Look for features too thin for this block's cells, in the lattice last
    /// sampled. A lattice point close to the surface is looked at closely
    /// when no point of the other sign lies beside it, which a wall at least
    /// a cell away on every side would have put there, or when no point
    /// beside it lies deep on its own side, which a thick solid or a wide gap
    /// would have. Each such point is then measured across.
    func thin(_ result: inout FormBlock, _ field: FormField, _ origin: SIMD3<Int32>) {
        let n = FormGrid.block, h = grid.cell, near = FormThin.shallow * h, reach = h * FormThin.span * FormThin.slack
        for k in 0..<n { for j in 0..<n { for i in 0..<n {
            let v = scratch.lattice[slot(i, j, k)]
            guard !v.isNaN, v != 0, Swift.abs(v) < near else { continue }
            var alone = true, shallow = true
            // Lattice points already sampled first; those outside the block cost a sample each.
            for pass in 0..<2 where alone || shallow {
                for c in 0..<27 where c != 13 && (alone || shallow) {
                    let a = i + c % 3 - 1, b = j + c / 3 % 3 - 1, d = k + c / 9 - 1
                    let inBlock = a >= 0 && b >= 0 && d >= 0 && a <= n && b <= n && d <= n
                    if inBlock != (pass == 0) { continue }
                    let other = inBlock ? scratch.lattice[slot(a, b, d)] : value(field, origin.x + Int32(a), origin.y + Int32(b), origin.z + Int32(d))
                    // A point never sampled lies where the surface cannot be: on this point's side, and deep.
                    if other.isNaN { shallow = false; continue }
                    if (other < 0) != (v < 0) { alone = false } else if Swift.abs(other) >= near { shallow = false }
                }
            }
            guard alone || shallow else { continue }
            guard let (p, out) = outward(field, grid.point(origin.x + Int32(i), origin.y + Int32(j), origin.z + Int32(k))) else { continue }
            var q = p - out * field.distance(p), left = field.distance(q)
            if Swift.abs(left) > h * 0.02 { q -= out * left; left = field.distance(q) }
            guard Swift.abs(left) < h * 0.05 else { continue }
            // Outside and alone: a wall the lattice missed. Inside and shallow: a wall it caught in places.
            if (v > 0 && alone) || (v < 0 && shallow) { measure(&result, field, q + out * (h / 64), -out, gap: false, reach: reach) }
            // Inside and alone: a gap it missed. Outside and shallow: a gap it caught in places.
            if (v < 0 && alone) || (v > 0 && shallow) { measure(&result, field, q - out * (h / 64), out, gap: true, reach: reach) }
        } } }
    }

    /// Measure across a thin place and note it.
    private func measure(_ result: inout FormBlock, _ field: FormField, _ q: V3, _ way: V3, gap: Bool, reach: Float) {
        guard let found = extent(field, from: q, along: way, gap: gap, reach: reach), found.across < reach, !(gap && found.tapered) else { return }
        let t = found.across
        let middle = q + way * (grid.cell / 64 + t * 0.5), sign: Float = gap ? -1 : 1
        // Thin both ways across, as a wire or a bored hole is: of four lines through the middle and square to
        // the first, three or more leave it at both ends. Two do at the corner of a plate, one along a wire.
        let side = normalized(cross(way, Swift.abs(way.x) < 0.6 ? V3(1, 0, 0) : V3(0, 1, 0))), other = cross(way, side)
        var leaving = 0
        for across in [side, other, (side + other) * 0.70710678, (side - other) * 0.70710678] {
            if sign * field.distance(middle + across * (t * 1.5)) > 0, sign * field.distance(middle - across * (t * 1.5)) > 0 { leaving += 1 }
        }
        let round = leaving >= 3
        result.findings.append(FormThinFinding(position: middle, thickness: t, gap: gap, round: round, tapered: found.tapered))
    }
}
