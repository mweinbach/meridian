import Foundation

/// A circular brush in world X/Z metres. Brushes are evaluated in authoring order.
public struct TerrainEdit: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, CaseIterable, Sendable {
        /// Add a signed height in metres.
        case raise
        /// Blend toward an absolute elevation in metres.
        case flatten
        /// Blend toward the local mean slope of the surface before this stroke.
        case smooth
        /// Thin procedural vegetation without modifying elevations or rocks.
        case clear
    }

    public static let maximumCount = 4096
    public var center: SIMD2<Double>
    public var radius: Double
    public var mode: Mode
    public var value: Double
    /// Fraction of the radius used for the smooth outer transition. Zero is a hard edge.
    public var falloff: Double

    public init(center: SIMD2<Double>, radius: Double, mode: Mode, value: Double, falloff: Double = 0.5) {
        self.center = center
        self.radius = radius
        self.mode = mode
        self.value = value
        self.falloff = falloff
    }

    public var isValid: Bool {
        guard abs(center.x) <= 1e13, abs(center.y) <= 1e13,
              (0.5...256).contains(radius), (0...1).contains(falloff) else { return false }
        switch mode {
        case .raise: return abs(value) <= 100
        case .flatten: return abs(value) <= 1024
        case .smooth, .clear: return (0...1).contains(value)
        }
    }

    // Spend triangles on the feather, not the whole interior of a wide flat stamp.
    fileprivate var edge: Double { max(0.08, radius * (0.085 + 0.14 * falloff)) }

    func intersects(x: Double, z: Double, half: Double, padding: Double = 0) -> Bool {
        let dx = max(0, abs(center.x - x) - half), dz = max(0, abs(center.y - z) - half)
        let reach = radius + padding
        return dx * dx + dz * dz <= reach * reach
    }

    // The same cone is used for invalidation and tessellation. Include both the
    // normal stencil and the transition back to its unedited 1.5 m spacing.
    func affectsGround(x: Double, z: Double, half: Double, step: Double) -> Bool {
        mode != .clear && intersects(x: x, z: z, half: half, padding: max(1.5, (2 * step - edge) / 0.45))
    }
}

extension TerrainField {
    struct Stamp {
        let edit: TerrainEdit
        let plane: D3
        let core: Double
        let edge: Double

        init(_ edit: TerrainEdit, on field: TerrainField) {
            self.edit = edit
            core = edit.radius * (1 - edit.falloff)
            edge = edit.edge
            guard edit.mode == .smooth else {
                plane = .zero
                return
            }
            // Least-squares fit on two symmetric rings. The normal equations
            // are diagonal, so a constant incline is preserved. Bake the fit
            // once here; sampling a chain of smooths never recurses.
            var mean = 0.0, dx = 0.0, dz = 0.0, variance = 0.0
            func pair(_ x: Double, _ z: Double) {
                let a = field.height(edit.center.x + x, edit.center.y + z)
                let b = field.height(edit.center.x - x, edit.center.y - z)
                mean += a + b
                dx += (a - b) * x
                dz += (a - b) * z
                variance += 2 * x * x
            }
            for fraction in [0.375, 0.8125] {
                let r = fraction * edit.radius, diagonal = r * 0.5.squareRoot()
                pair(r, 0)
                pair(0, r)
                pair(diagonal, diagonal)
                pair(diagonal, -diagonal)
            }
            plane = D3(dx / variance, mean / 16, dz / variance)
        }

        func weight(dx: Double, dz: Double) -> Double {
            let d2 = dx * dx + dz * dz
            guard d2 < edit.radius * edit.radius else { return 0 }
            var weight = 1.0
            if d2 > core * core {
                let t = (edit.radius - d2.squareRoot()) / (edit.radius - core)
                weight = t * t * (3 - 2 * t)
            }
            return weight
        }

        func apply(x: Double, z: Double, to height: Double) -> Double {
            let dx = x - edit.center.x, dz = z - edit.center.y
            let weight = weight(dx: dx, dz: dz)
            guard weight > 0 else { return height }
            switch edit.mode {
            case .clear: return height
            case .raise: return height + edit.value * weight
            case .flatten: return height * (1 - weight) + edit.value * weight
            case .smooth:
                let target = plane.y + plane.x * dx + plane.z * dz
                return height + (target - height) * (edit.value * weight)
            }
        }
    }

    // Index in chronological order. Eight metres also covers the full cone
    // for the fine stencil and for edges up to 3.6 m (8 * 0.45).
    struct Sculpt {
        private(set) var stamps = [Stamp]()
        private var cells = [SIMD2<Double>: [Int]]()
        private var clearings = 0

        private func cell(_ x: Double, _ z: Double) -> SIMD2<Double> {
            SIMD2((x / 32).rounded(.down), (z / 32).rounded(.down))
        }

        private static func visit(_ edit: TerrainEdit, _ action: (SIMD2<Double>) -> Void) {
            let r = edit.radius + 8
            let x0 = Int(floor((edit.center.x - r) / 32)), x1 = Int(floor((edit.center.x + r) / 32))
            let z0 = Int(floor((edit.center.y - r) / 32)), z1 = Int(floor((edit.center.y + r) / 32))
            for z in z0...z1 {
                for x in x0...x1 { action(SIMD2(Double(x), Double(z))) }
            }
        }

        mutating func append(_ stamp: Stamp) {
            let index = stamps.count
            if stamp.edit.mode == .clear { clearings += 1 }
            stamps.append(stamp)
            Self.visit(stamp.edit) { cells[$0, default: []].append(index) }
        }

        mutating func removeLast() {
            let stamp = stamps.removeLast()
            if stamp.edit.mode == .clear { clearings -= 1 }
            Self.visit(stamp.edit) { key in
                if cells[key]!.count == 1 { cells[key] = nil }
                else { cells[key]!.removeLast() }
            }
        }

        // Use the strongest stamp. Overlapping samples in one stroke must not
        // amplify thinning with pointer speed. Lookup is stable across LODs.
        func thinning(_ x: Double, _ z: Double) -> Double {
            guard clearings > 0, let local = cells[cell(x, z)] else { return 0 }
            var coverage = 0.0
            for i in local where stamps[i].edit.mode == .clear {
                let stamp = stamps[i], e = stamp.edit
                coverage = max(coverage, e.value * stamp.weight(dx: x - e.center.x, dz: z - e.center.y))
                if coverage == 1 { break }
            }
            return coverage
        }

        func height(_ x: Double, _ z: Double, base: Double) -> Double {
            guard stamps.count != clearings, let local = cells[cell(x, z)] else { return base }
            var y = base
            for index in local { y = stamps[index].apply(x: x, z: z, to: y) }
            return y
        }

        // A 0.45-Lipschitz edge budget, shared across every LOD and tile.
        // Large triangles can split even beyond the immediate spatial bucket.
        func limit(_ x: Double, _ z: Double, candidates: [Int]? = nil) -> Double {
            guard stamps.count != clearings, let local = candidates ?? cells[cell(x, z)] else { return .infinity }
            var result = Double.infinity
            for index in local {
                let stamp = stamps[index]
                if stamp.edit.mode == .clear { continue }
                let dx = stamp.edit.center.x - x, dz = stamp.edit.center.y - z
                let d = (dx * dx + dz * dz).squareRoot()
                let outside = max(0, d - stamp.edit.radius, stamp.core - d)
                result = min(result, stamp.edge + 0.45 * outside)
            }
            return result
        }
    }

    /// Preserve the compiled prefix on append and undo. A changed earlier
    /// brush can alter the target of a later smooth even outside its own disk.
    mutating func replaceEdits(_ edits: [TerrainEdit]) -> [TerrainEdit] {
        let oldCount = sculpt.stamps.count
        var prefix = 0
        while prefix < min(oldCount, edits.count), sculpt.stamps[prefix].edit == edits[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < min(oldCount, edits.count) - prefix,
              sculpt.stamps[oldCount - 1 - suffix].edit == edits[edits.count - 1 - suffix] { suffix += 1 }
        var changed = [TerrainEdit]()
        var fits = [D3]()
        for i in (prefix..<oldCount).reversed() {
            let stamp = sculpt.stamps[i]
            if i < oldCount - suffix { changed.append(stamp.edit) }
            else if stamp.edit.mode == .smooth { fits.append(stamp.plane) }
            sculpt.removeLast()
        }
        for i in prefix..<edits.count {
            let stamp = Stamp(edits[i], on: self)
            if i < edits.count - suffix || (edits[i].mode == .smooth && fits.removeLast() != stamp.plane) {
                changed.append(edits[i])
            }
            sculpt.append(stamp)
        }
        return changed
    }
}
