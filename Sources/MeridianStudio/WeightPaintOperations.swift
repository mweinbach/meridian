#if os(macOS)
import Foundation
import Meridian

/// Off-state workspace for interactive weight painting: holds the mutable
/// `WeightPaintSession`, the posed cage's `SurfaceTree` for fast raycasts,
/// and the `LiveMesh` whose vertex-tint heatmap streams only dirty 256-vertex
/// pages to the renderer on each dab.
@MainActor final class WeightPaintBench {
    let entity: String
    let binding: String
    var token: UUID
    var session: WeightPaintSession
    var activeJoint: String
    var activeJointIndex: Int
    var activeWeights: [Float]
    var posedPositions: [V3]
    var posedTree: SurfaceTree
    var live: LiveMesh
    var strokeActive = false
    var strokeDirty = false
    var hover: (point: V3, normal: V3, depth: Float)?
    var presentedIn: [ObjectIdentifier: WeakGame] = [:]

    final class WeakGame {
        weak var game: Game?
        init(_ game: Game) { self.game = game }
    }

    init(entity: String, binding: String, token: UUID, session: WeightPaintSession,
         joint: String, posedCage: PolyMesh) throws {
        self.entity = entity
        self.binding = binding
        self.token = token
        self.session = session
        let jIndex = session.jointIndex(of: joint) ?? 0
        self.activeJoint = session.jointNames.indices.contains(jIndex) ? session.jointNames[jIndex] : joint
        self.activeJointIndex = jIndex
        self.activeWeights = session.jointWeights(forIndex: jIndex)
        self.posedPositions = posedCage.positions
        let tree = SurfaceTree(posedCage)
        self.posedTree = tree
        let (vertices, indices) = Self.triangulatedVertices(positions: posedCage.positions, triangles: tree.triangles)
        var mesh = try LiveMesh(vertices: vertices, indices: indices)
        let tints = activeWeights.map { VertexTint.weight($0, strength: 0.85) }
        if !tints.isEmpty { try mesh.tint([0..<tints.count], with: tints) }
        self.live = mesh
    }

    private static func triangulatedVertices(positions: [V3], triangles: [SIMD3<Int32>]) -> ([Vertex], [UInt32]) {
        let count = positions.count
        var sums = [V3](repeating: .zero, count: count)
        var indices = [UInt32]()
        indices.reserveCapacity(triangles.count * 3)
        for tri in triangles {
            let a = Int(tri.x), b = Int(tri.y), c = Int(tri.z)
            indices.append(UInt32(a))
            indices.append(UInt32(b))
            indices.append(UInt32(c))
            let ab = positions[b] - positions[a]
            let ac = positions[c] - positions[a]
            let n = cross(ab, ac)
            sums[a] += n
            sums[b] += n
            sums[c] += n
        }
        var vertices = [Vertex]()
        vertices.reserveCapacity(count)
        for v in 0..<count {
            let n = sums[v]
            let len = length(n)
            let unit = len > 1e-12 ? n / len : V3(0, 1, 0)
            vertices.append(Vertex(position: positions[v], normal: unit, uv: .zero))
        }
        return (vertices, indices)
    }

    /// Coalesce ascending unique vertex indices into contiguous ranges for `LiveMesh.tint`.
    static func ranges(for sorted: [Int]) -> [Range<Int>] {
        guard var start = sorted.first else { return [] }
        var end = start + 1
        var out: [Range<Int>] = []
        for v in sorted.dropFirst() {
            if v == end {
                end += 1
            } else {
                out.append(start..<end)
                start = v
                end = v + 1
            }
        }
        out.append(start..<end)
        return out
    }

    /// Refresh the tinted heatmap only for `touched` (ascending unique cage vertices).
    func applyTouched(_ touched: [Int]) {
        guard !touched.isEmpty else { return }
        session.writeJointWeights(forIndex: activeJointIndex, into: &activeWeights, vertices: touched)
        let ranges = Self.ranges(for: touched)
        let tints = touched.map { VertexTint.weight(activeWeights[$0], strength: 0.85) }
        try? live.tint(ranges, with: tints)
    }

    func syncJoint(_ joint: String) {
        guard joint != activeJoint, let jIndex = session.jointIndex(of: joint) else { return }
        activeJoint = joint
        activeJointIndex = jIndex
        activeWeights = session.jointWeights(forIndex: jIndex)
        if !activeWeights.isEmpty {
            let tints = activeWeights.map { VertexTint.weight($0, strength: 0.85) }
            try? live.tint([0..<tints.count], with: tints)
        }
    }

    func syncPose(posedCage: PolyMesh) {
        guard !strokeActive, posedCage.positions.count == posedPositions.count, posedCage.positions != posedPositions else { return }
        posedPositions = posedCage.positions
        let tree = SurfaceTree(posedCage)
        posedTree = tree
        let (vertices, _) = Self.triangulatedVertices(positions: posedPositions, triangles: tree.triangles)
        if vertices.count == live.vertexCount {
            try? live.update(0..<vertices.count, with: vertices)
        }
    }

    /// Cast a screen ray against the posed cage's `SurfaceTree` and map the hit
    /// back into the cage's rest space.
    func raycast(screen: V2, view: ViewRays, entityPose: Pose) -> (point: V3, posedPoint: V3, normal: V3, vertex: Int, depth: Float)? {
        let sx = abs(entityPose.scale.x) > 1e-12 ? entityPose.scale.x : 1
        let sy = abs(entityPose.scale.y) > 1e-12 ? entityPose.scale.y : 1
        let sz = abs(entityPose.scale.z) > 1e-12 ? entityPose.scale.z : 1
        let invScale = D3(1 / sx, 1 / sy, 1 / sz)
        let invRot = entityPose.rotation.transposed
        let worldDir = view.ray(screen)
        let localOriginD = invRot(view.camera.position - entityPose.position) * invScale
        let localDirD = invRot(worldDir) * invScale
        let localDirLen = (localDirD * localDirD).sum().squareRoot()
        guard localDirLen > 1e-12 else { return nil }
        let localOrigin = V3(localOriginD)
        let localDir = V3(localDirD / localDirLen)
        guard let hit = posedTree.raycast(from: localOrigin, direction: localDir) else { return nil }
        let tri = posedTree.triangles[hit.triangle]
        let i0 = Int(tri.x), i1 = Int(tri.y), i2 = Int(tri.z)
        let w = hit.weights
        let rest = session.cage.positions
        let p0 = rest[i0] * w.x
        let p1 = rest[i1] * w.y
        let p2 = rest[i2] * w.z
        let restPoint = p0 + p1 + p2
        let nearest = (w.x >= w.y && w.x >= w.z) ? i0 : (w.y >= w.z ? i1 : i2)
        let worldPos = entityPose.position + entityPose.rotation(D3(hit.position) * entityPose.scale)
        let depth = dot(V3(worldPos - view.camera.position), view.camera.forward)
        guard depth > 0 else { return nil }
        return (restPoint, hit.position, hit.normal, nearest, depth)
    }

    func present(in shown: Game, display: ModelingDisplay) {
        let id = ObjectIdentifier(shown)
        presentedIn[id] = WeakGame(shown)
        shown.present(live.mesh, for: entity)
        shown.display(display, for: entity)
    }

    func clearPresented() {
        for entry in presentedIn.values {
            guard let g = entry.game else { continue }
            g.present(nil, for: entity)
            g.display(nil, for: entity)
        }
        presentedIn.removeAll()
    }
}

/// Weight painting is a second client of the engine's `WeightEdit` and
/// `WeightPaintSession`: dabs mutate only the in-memory session and stream
/// tinted `LiveMesh` pages; finishing a stroke commits the binding once as one
/// undo step.
extension Editor {
    /// Weight paint, or nil once its object or binding is gone, another mode took over or Play began.
    var weightPainting: WeightPaint? {
        guard let mode = weightPaint, !playing, meshEdit == nil, poseMode == nil, boneEdit == nil,
              sculptMode == nil, paintMode == nil, groomMode == nil, curveEdit == nil,
              game.entities[mode.entity]?.mesh == mode.binding, game.bindings[mode.binding] != nil else { return nil }
        return mode
    }

    /// The binding the selected object draws.
    var selectedBinding: String? {
        entity.flatMap { game.bindings[$0.mesh] == nil ? nil : $0.mesh }
    }

    func weightJoints(_ binding: String) -> [String] {
        game.bindings[binding].flatMap { game.skeletons[$0.skeleton] }?.joints.map(\.name) ?? []
    }

    /// Ensure `weightBench` matches the active weight-paint mode and scene token.
    @discardableResult
    func syncWeightBench(in shown: Game? = nil) -> WeightPaintBench? {
        guard let mode = weightPainting else {
            if let old = weightBench {
                old.clearPresented()
                weightBench = nil
            }
            return nil
        }
        let source = shown ?? presented.game
        if let bench = weightBench, bench.entity == mode.entity, bench.binding == mode.binding {
            if bench.strokeActive || bench.token == token {
                bench.syncJoint(mode.joint)
                if !bench.strokeActive, let posed = source.presentedCage(of: mode.entity) {
                    bench.syncPose(posedCage: posed)
                }
                return bench
            }
            bench.clearPresented()
            weightBench = nil
        } else if let old = weightBench {
            old.clearPresented()
            weightBench = nil
        }
        guard let session = try? game.weightPaintSession(for: mode.binding),
              let posed = source.presentedCage(of: mode.entity) ?? (try? game.bindingCage(mode.binding)),
              let bench = try? WeightPaintBench(entity: mode.entity, binding: mode.binding, token: token,
                                                session: session, joint: mode.joint, posedCage: posed) else { return nil }
        weightBench = bench
        return bench
    }

    /// Current live per-vertex weights for `joint` (defaults to the painted joint),
    /// reading uncommitted dabs during an active stroke and the committed binding otherwise.
    func activeWeightValues(for joint: String? = nil) -> [Float]? {
        guard let mode = weightPainting else { return nil }
        let name = joint ?? mode.joint
        if let bench = weightBench, bench.binding == mode.binding, (bench.strokeActive || bench.token == token) {
            return try? bench.session.jointWeights(for: name)
        }
        return try? game.jointWeights(of: mode.binding, joint: name)
    }

    func enterWeightPaint() {
        guard !playing, let item = entity, let binding = selectedBinding, let joint = weightJoints(binding).first else { return }
        focusViewport()
        finishGesture()
        leaveMeshEdit()
        if poseMode != nil { exitPoseMode() }
        if boneEdit != nil { leaveBoneEdit() }
        if sculptMode != nil { leaveSculptMode() }
        if paintMode != nil { leavePaintMode() }
        if groomMode != nil { leaveGroomMode() }
        if curveEdit != nil { leaveCurveEdit() }
        if tool == .sculpt { tool = .move }
        weightPaint = WeightPaint(entity: item.id, binding: binding, joint: joint)
        _ = syncWeightBench()
        invalidate()
    }

    func leaveWeightPaint() {
        endWeightStroke()
        weightPaint = nil
        weightBench?.clearPresented()
        weightBench = nil
        invalidate()
    }

    func toggleWeightPaint() { if weightPainting == nil { enterWeightPaint() } else { leaveWeightPaint() } }

    // MARK: Brush

    /// Start a stroke with a dab at a point in the shape's rest space. The
    /// whole stroke is one undo step and rebuilds the bound model once on end.
    func beginWeightStroke(at point: V3) {
        guard var mode = weightPainting, mode.mode != .select, pending == nil else { return }
        guard let bench = syncWeightBench() else { return }
        beginGesture()
        guard pending != nil else { return }
        bench.strokeActive = true
        bench.strokeDirty = false
        mode.last = nil
        weightPaint = mode
        weightDab([point])
    }

    /// Dab at every quarter radius along the path, so a stroke's result depends
    /// on where the brush went and not on how often the pointer reported.
    func continueWeightStroke(to point: V3) {
        guard let mode = weightPainting, var last = mode.last, pending != nil else { return }
        let spacing = max(mode.radius * 0.25, 1e-4)
        var dabs: [V3] = []
        while length(point - last) >= spacing {
            last += (point - last) / length(point - last) * spacing
            dabs.append(last)
        }
        if !dabs.isEmpty { weightDab(dabs) }
    }

    /// Finish (or cancel) the active weight-paint stroke, committing the session
    /// into `game` once when `cancel` is false.
    func endWeightStroke(cancel: Bool = false) {
        guard var mode = weightPaint else {
            weightBench?.strokeActive = false
            return
        }
        let hadStroke = mode.last != nil || weightBench?.strokeActive == true
        guard hadStroke else { return }
        mode.last = nil
        weightPaint = mode
        let bench = weightBench
        let shouldCommit = !cancel && (bench?.strokeDirty == true)
        bench?.strokeActive = false
        if shouldCommit, let bench {
            edit { try bench.session.commit(into: $0) }
            finishGesture(label: "Paint weights")
            bench.token = token
            bench.strokeDirty = false
            if let posed = presented.game.presentedCage(of: mode.entity) {
                bench.syncPose(posedCage: posed)
            }
        } else {
            finishGesture(cancel: cancel)
            weightBench?.clearPresented()
            weightBench = nil
        }
        invalidate()
    }

    private func weightDab(_ points: [V3]) {
        guard var mode = weightPaint, let last = points.last, let bench = weightBench, bench.strokeActive else { return }
        let joints = bench.session.jointNames
        let edits = points.flatMap { mode.dab(at: $0, joints: joints) }
        guard !edits.isEmpty else { return }
        do {
            let results = try bench.session.apply(edits)
            var merged = Set<Int>()
            for result in results where !result.touchedVertices.isEmpty {
                merged.formUnion(result.touchedVertices)
            }
            if !merged.isEmpty {
                bench.strokeDirty = true
                bench.applyTouched(merged.sorted())
            }
            mode.last = last
            weightPaint = mode
            invalidate()
        } catch {
            endWeightStroke(cancel: true)
            report(error)
        }
    }

    // MARK: Whole edits

    /// Apply edits as one undo step: to the picked vertices when there are any, else to every vertex.
    func applyWeightEdits(_ edits: [WeightEdit], label: String) {
        guard let mode = weightPainting else { return }
        let picked = mode.selected.isEmpty ? nil : PolySelector(kind: "index", element: .vertex, indices: mode.selected)
        let scoped = edits.map { edit -> WeightEdit in
            var copy = edit
            if copy.select == nil, copy.kind != "mirror" { copy.select = picked }
            if copy.autoNormalize == nil, !mode.autoNormalize, copy.kind != "normalize" { copy.autoNormalize = false }
            return copy
        }
        edit(label) { try $0.editWeights(mode.binding, scoped) }
        _ = syncWeightBench()
        invalidate()
    }

    /// Numeric entry: give the picked vertices one weight for a joint.
    func setPickedWeight(_ value: Float, joint: String) {
        guard let mode = weightPainting, !mode.selected.isEmpty else { return }
        applyWeightEdits([WeightEdit(kind: "set", joint: joint, amount: min(max(value, 0), 1))], label: "Set \(joint) weight")
    }

    /// Mean weight per joint over the picked vertices, strongest first.
    var pickedWeights: [(joint: String, weight: Float)] {
        guard let mode = weightPainting, !mode.selected.isEmpty,
              let rows = try? game.weights(of: mode.binding, select: PolySelector(kind: "index", element: .vertex, indices: mode.selected)) else { return [] }
        var sums: [String: Float] = [:]
        for row in rows { for (joint, weight) in zip(row.joints, row.weights) { sums[joint, default: 0] += weight } }
        return sums.map { (joint: $0.key, weight: $0.value / Float(rows.count)) }
            .sorted { $0.weight > $1.weight || ($0.weight == $1.weight && $0.joint < $1.joint) }
    }

    /// Replace the binding's weights with automatic ones.
    func autoWeights(_ method: AutoWeights.Method, binding: String) {
        guard let current = game.bindings[binding] else { return }
        edit("Automatic weights") { try $0.bind(shape: current.shape, to: current.skeleton, as: binding, weights: AutoWeights(method: method)) }
    }

    func pickWeightVertex(_ vertex: Int, extend: Bool) {
        guard var mode = weightPainting else { return }
        var picked = Set(extend ? mode.selected : [])
        if extend, picked.contains(vertex) { picked.remove(vertex) } else { picked.insert(vertex) }
        mode.selected = picked.sorted()
        weightPaint = mode
    }
}
#endif
