import Foundation

/// Mutable working session for interactive weight painting on one binding.
///
/// Caches the cage's `SurfaceTree`, vertex adjacency (built lazily on the first
/// `smooth` edit), dense per-vertex weight table, and reusable scratch buffers
/// so every brush dab touches only vertices inside its radius without
/// rebuilding the bound `SkinnedSurface` or glTF model. Calling `commit(into:)`
/// at the end of a stroke produces the exact same binding bytes as applying the
/// same `WeightEdit`s through `Game.editWeights`.
public struct WeightPaintSession: Sendable {
    /// Result of applying one edit inside a session.
    public struct DabResult: Sendable, Equatable {
        /// Counts matching `WeightEdit.Report`.
        public var report: WeightEdit.Report
        /// Ascending unique cage vertex indices whose weights changed.
        public var touchedVertices: [Int]

        public init(report: WeightEdit.Report, touchedVertices: [Int]) {
            self.report = report
            self.touchedVertices = touchedVertices
        }
    }

    public let binding: String
    public let skeleton: Skeleton
    public let cage: PolyMesh
    public let tree: SurfaceTree
    public var jointNames: [String] { table.joints }
    public var vertexCount: Int { table.count }
    public var jointCount: Int { table.joints.count }

    private var table: WeightTable
    private let jointIndex: [String: Int]
    private let isolatedVertices: [Int]

    // CSR vertex adjacency matching `PolyMesh.neighbors(_:)` order, built lazily on first smooth.
    private var neighborOffsets: [Int] = []
    private var neighborIndices: [Int] = []
    private var hasNeighbors = false

    // Reusable buffers to keep per-dab allocations near zero.
    private var seenStamp: [UInt32]
    private var currentStamp: UInt32 = 0
    private var touchedSlot: [Int32]
    private var scratchBefore: [Float] = []
    private var scratchPass: [Float] = []

    // Monotonically incremented whenever a dab mutates any weight.
    public private(set) var revision: UInt64 = 0

    /// Create a session from a validated binding, skeleton and cage.
    public init(binding key: String, weights: [JointWeights], skeleton: Skeleton, cage: PolyMesh) {
        self.binding = key
        self.skeleton = skeleton
        self.cage = cage
        let surfaceTree = SurfaceTree(cage)
        self.tree = surfaceTree
        let count = cage.vertexCount
        self.table = WeightTable(weights, skeleton: skeleton, count: count)
        var lookup: [String: Int] = [:]
        lookup.reserveCapacity(skeleton.joints.count)
        for (i, joint) in skeleton.joints.enumerated() { lookup[joint.name] = i }
        self.jointIndex = lookup

        // Track vertices not referenced by any triangle so degenerate/isolated cages still match exactly.
        var used = [Bool](repeating: false, count: count)
        for tri in surfaceTree.triangles {
            used[Int(tri.x)] = true
            used[Int(tri.y)] = true
            used[Int(tri.z)] = true
        }
        var isolated: [Int] = []
        for v in 0..<count where !used[v] { isolated.append(v) }
        self.isolatedVertices = isolated
        self.seenStamp = [UInt32](repeating: 0, count: count)
        self.touchedSlot = [Int32](repeating: -1, count: count)
    }

    public func jointIndex(of name: String) -> Int? { jointIndex[name] }

    public func weight(of vertex: Int, joint: Int) -> Float {
        table[vertex, joint]
    }

    /// Top `limit` normalized influences for `vertex`, strongest first.
    public func influences(of vertex: Int, limit: Int = SkinBinding.maximumInfluences) -> [(joint: Int, weight: Float)] {
        table.influences(vertex, limit: limit)
    }

    /// Full per-vertex weight column for `joint`.
    public func jointWeights(for joint: String) throws -> [Float] {
        guard let j = jointIndex[joint] else { throw ModelingError("No joint named '\(joint)'") }
        var column = [Float](repeating: 0, count: table.count)
        for v in 0..<table.count { column[v] = table[v, j] }
        return column
    }

    /// Full per-vertex weight column for joint index `j`.
    public func jointWeights(forIndex j: Int) -> [Float] {
        var column = [Float](repeating: 0, count: table.count)
        for v in 0..<table.count { column[v] = table[v, j] }
        return column
    }

    /// Copy updated weights for `joint` into `buffer` only for the listed `vertices`.
    public func writeJointWeights(forIndex joint: Int, into buffer: inout [Float], vertices: [Int]) {
        for v in vertices where v < buffer.count {
            buffer[v] = table[v, joint]
        }
    }

    /// Sparse groups in joint-name order, identical to `WeightTable.groups`.
    public var groups: [JointWeights] { table.groups }

    /// Ensure CSR adjacency is populated in exact `PolyMesh.neighbors(_:)` order.
    public mutating func prepareAdjacency() {
        guard !hasNeighbors else { return }
        let count = cage.vertexCount
        neighborOffsets = [Int](repeating: 0, count: count + 1)
        var flat: [Int] = []
        flat.reserveCapacity(count * 6)
        for v in 0..<count {
            neighborOffsets[v] = flat.count
            flat.append(contentsOf: cage.neighbors(v))
        }
        neighborOffsets[count] = flat.count
        neighborIndices = flat
        hasNeighbors = true
    }

    private mutating func nextStamp() -> UInt32 {
        currentStamp &+= 1
        if currentStamp == 0 {
            for i in seenStamp.indices { seenStamp[i] = 0 }
            currentStamp = 1
        }
        return currentStamp
    }

    /// Apply one `WeightEdit` incrementally. Brush dabs (`point` + `radius`,
    /// without `select`, and not `mirror`) run on the `SurfaceTree` and reuse
    /// scratch buffers without copying the whole weight table.
    @discardableResult
    public mutating func apply(_ edit: WeightEdit) throws -> DabResult {
        try edit.validate()
        let j: Int?
        if let name = edit.joint {
            guard let found = jointIndex[name] else { throw ModelingError("No joint named '\(name)'") }
            j = found
        } else {
            j = nil
        }

        guard edit.kind != "mirror", edit.select == nil, let point = edit.point, let radius = edit.radius else {
            let before = table
            let report = try table.apply(edit, cage: cage, skeleton: skeleton)
            var changed: [Int] = []
            if report.changed > 0 {
                changed.reserveCapacity(report.changed)
                let jc = table.joints.count
                for v in 0..<table.count {
                    for c in 0..<jc where table[v, c] != before[v, c] {
                        changed.append(v)
                        break
                    }
                }
                revision &+= 1
            }
            return DabResult(report: report, touchedVertices: changed)
        }

        let stamp = nextStamp()
        let padRadius = radius * (1 + 1e-5)
        var limit: Float = padRadius < 1e18 ? padRadius * padRadius : .greatestFiniteMagnitude
        let positions = cage.positions
        let triangles = tree.triangles
        let falloff = edit.falloff
        var candidates: [Int] = []
        candidates.reserveCapacity(64)

        tree.tree.visit(near: point, limit: &limit) { t, _ in
            let tri = triangles[t]
            let v0 = Int(tri.x)
            if seenStamp[v0] != stamp {
                seenStamp[v0] = stamp
                if length(positions[v0] - point) < radius { candidates.append(v0) }
            }
            let v1 = Int(tri.y)
            if seenStamp[v1] != stamp {
                seenStamp[v1] = stamp
                if length(positions[v1] - point) < radius { candidates.append(v1) }
            }
            let v2 = Int(tri.z)
            if seenStamp[v2] != stamp {
                seenStamp[v2] = stamp
                if length(positions[v2] - point) < radius { candidates.append(v2) }
            }
        }
        if !isolatedVertices.isEmpty {
            for v in isolatedVertices {
                if seenStamp[v] != stamp {
                    seenStamp[v] = stamp
                    if length(positions[v] - point) < radius { candidates.append(v) }
                }
            }
        }

        if candidates.isEmpty {
            return DabResult(report: WeightEdit.Report(changed: 0, unmatched: 0), touchedVertices: [])
        }
        candidates.sort()

        let touchedStamp = nextStamp()
        var touched: [Int] = []
        var strengths: [Float] = []
        touched.reserveCapacity(candidates.count)
        strengths.reserveCapacity(candidates.count)
        for v in candidates {
            let s = WeightEdit.falloffFactor(distance: length(positions[v] - point), radius: radius, falloff: falloff)
            if s > 0 {
                seenStamp[v] = touchedStamp
                touchedSlot[v] = Int32(touched.count)
                touched.append(v)
                strengths.append(s)
            }
        }
        if touched.isEmpty {
            return DabResult(report: WeightEdit.Report(changed: 0, unmatched: 0), touchedVertices: [])
        }

        let jc = table.joints.count
        let needed = touched.count * jc
        if scratchBefore.count < needed { scratchBefore = [Float](repeating: 0, count: needed) }
        for (i, v) in touched.enumerated() {
            let base = i * jc
            for c in 0..<jc { scratchBefore[base + c] = table[v, c] }
        }

        switch edit.kind {
        case "set":
            let target = edit.amount!, col = j!
            for (i, v) in touched.enumerated() {
                table[v, col] += (target - table[v, col]) * strengths[i]
            }
        case "add":
            let amount = edit.amount!, col = j!
            for (i, v) in touched.enumerated() {
                table[v, col] = min(1, table[v, col] + amount * strengths[i])
            }
        case "subtract":
            let amount = edit.amount!, col = j!
            for (i, v) in touched.enumerated() {
                table[v, col] = max(0, table[v, col] - amount * strengths[i])
            }
        case "smooth":
            prepareAdjacency()
            let blend = edit.amount ?? 0.5
            let passes = edit.count ?? 1
            let columns = j.map { [$0] } ?? Array(0..<jc)
            let cc = columns.count
            let passSize = touched.count * cc
            if scratchPass.count < passSize { scratchPass = [Float](repeating: 0, count: passSize) }
            for _ in 0..<passes {
                for (i, v) in touched.enumerated() {
                    let base = i * cc
                    for k in 0..<cc { scratchPass[base + k] = table[v, columns[k]] }
                }
                for (i, v) in touched.enumerated() {
                    let start = neighborOffsets[v], end = neighborOffsets[v + 1]
                    let deg = end - start
                    guard deg > 0 else { continue }
                    let invDeg = Float(deg)
                    let strength = strengths[i]
                    let base = i * cc
                    for k in 0..<cc {
                        let c = columns[k]
                        var sum: Float = 0
                        for ni in start..<end {
                            let n = neighborIndices[ni]
                            if seenStamp[n] == touchedStamp {
                                sum += scratchPass[Int(touchedSlot[n]) * cc + k]
                            } else {
                                sum += table[n, c]
                            }
                        }
                        let mean = sum / invDeg
                        let oldVal = scratchPass[base + k]
                        table[v, c] += (mean - oldVal) * blend * strength
                    }
                }
            }
        case "prune":
            let threshold = edit.amount ?? 0.01
            let columns = j.map { [$0] } ?? Array(0..<jc)
            for v in touched {
                for c in columns where table[v, c] < threshold { table[v, c] = 0 }
            }
        case "limit":
            let cap = edit.count ?? SkinBinding.maximumInfluences
            for v in touched { table.limit(v, to: cap) }
        default:
            break
        }

        let kept = (edit.kind == "set" || edit.kind == "add" || edit.kind == "subtract" || edit.kind == "smooth") ? j : nil
        let shouldNormalize = edit.kind == "normalize" || edit.autoNormalize != false
        var changed: [Int] = []
        changed.reserveCapacity(touched.count)
        for (i, v) in touched.enumerated() {
            table.settle(v, keeping: kept, normalize: shouldNormalize)
            let base = i * jc
            for c in 0..<jc where table[v, c] != scratchBefore[base + c] {
                changed.append(v)
                break
            }
        }
        if !changed.isEmpty { revision &+= 1 }
        return DabResult(report: WeightEdit.Report(changed: changed.count, unmatched: 0), touchedVertices: changed)
    }

    /// Apply a sequence of edits atomically (rolling back the table if any fails).
    @discardableResult
    public mutating func apply(_ edits: [WeightEdit]) throws -> [DabResult] {
        let saved = table
        let savedRevision = revision
        var results: [DabResult] = []
        results.reserveCapacity(edits.count)
        do {
            for (i, edit) in edits.enumerated() {
                do { results.append(try apply(edit)) }
                catch { throw ModelingError("Weight edit \(i) (\(edit.kind)): \(error)") }
            }
        } catch {
            table = saved
            revision = savedRevision
            throw error
        }
        return results
    }

    /// Commit the session's weights into `game`, rebuilding the bound model once.
    /// Produces the exact same binding and model bytes as `Game.editWeights`.
    public func commit(into game: Game) throws {
        guard var current = game.assets.rigging.bindings[binding] else {
            throw ModelingError("No binding named \(binding)")
        }
        current.weights = table.groups
        try game.setBinding(current, named: binding)
    }
}

extension Game {
    /// Open an incremental weight-paint session for binding `key`.
    public func weightPaintSession(for key: String) throws -> WeightPaintSession {
        guard let binding = assets.rigging.bindings[key], let built = assets.rigging.built[key] else {
            throw ModelingError("No binding named \(key)")
        }
        return WeightPaintSession(binding: key, weights: binding.weights, skeleton: built.skeleton, cage: built.cage)
    }
}
