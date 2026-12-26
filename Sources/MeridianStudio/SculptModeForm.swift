#if os(macOS)
import AppKit
import Foundation
import Meridian
import SwiftUI

/// Built-in signed distance primitives the Form tool builds as a `FormNode`.
enum SculptFormPrimitive: String, CaseIterable, Equatable {
    case sphere, ellipsoid, box, capsule, cylinder, cone, torus

    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

/// The Form tool's current placement and combine settings, in the sculpt's object space.
struct SculptFormDraft: Equatable {
    var mode = SculptFormMode.add
    var primitive = SculptFormPrimitive.sphere
    /// When non-nil, combines this project asset (shape, sculpt, model or mesh) instead of `primitive`.
    var asset: String?
    /// Object-local children of a single placement, editable as sculptForm JSON.
    var tree: String?
    /// True once initialized to a position and scale relative to the sculpt.
    var placed = false
    var position = V3.zero
    /// Pitch about x, yaw about y, roll about z, in degrees (matches `SculptTransformDraft.turn`).
    var turn = V3.zero
    var scale = V3(repeating: 1)
    /// Box edge rounding, 0...0.5, before `scale`.
    var round: Float = 0
    /// Torus minor radius, 0.01...0.39, before `scale`.
    var tubeRadius: Float = 0.12
    /// Fillet radius along the join, in metres.
    var blend: Float = 0
    /// Face group for faces that come from the form; nil uses one above the highest in use.
    var group: Int32?
    /// Voxel edge in metres; nil uses `sculpt.steadyVoxelSize`.
    var size: Float?
    /// Rounds of volume-keeping smoothing, 0...100.
    var smooth = 0
    /// Optional mirror axis: "x", "y" or "z".
    var symmetry: String?
    /// Optional sharp edge threshold in degrees, 0...180.
    var sharpAngle: Float?

    /// The `FormNode` matching this primitive's geometry and pose.
    func node() -> FormNode { posed(primitiveNode()) }

    func sourceNode() throws -> FormNode {
        guard let tree else { return node() }
        let child = try JSONDecoder().decode(FormNode.self, from: Data(tree.utf8))
        var root = FormNode(kind: "union")
        root.children = [child]
        return posed(root)
    }

    func primitiveNode() -> FormNode {
        var node = FormNode(kind: primitive.rawValue)
        switch primitive {
        case .sphere: node.radius = 0.5
        case .ellipsoid: node.radii = [0.5, 0.35, 0.4]
        case .box:
            node.size = FormValues([1, 1, 1])
            if round > 0 { node.round = min(0.5, round) }
        case .capsule:
            node.from = V3(0, -0.25, 0)
            node.to = V3(0, 0.25, 0)
            node.radius = 0.25
        case .cylinder:
            node.radius = 0.5
            node.height = 1
        case .cone:
            node.radius = 0.5
            node.radius2 = 0
            node.height = 1
        case .torus:
            node.radius = 0.4
            node.tubeRadius = min(0.39, max(0.01, tubeRadius))
        }
        return node
    }

    private func posed(_ source: FormNode) -> FormNode {
        var node = source
        if position != .zero { node.position = position }
        let rad = Float.pi / 180
        if turn != .zero {
            node.pitch = turn.x * rad
            node.yaw = turn.y * rad
            node.roll = turn.z * rad
        }
        if scale != V3(repeating: 1) { node.scale = FormValues([scale.x, scale.y, scale.z]) }
        return node
    }
}

/// Stored description of a Form combine step in undo history.
struct SculptFormAction: Equatable {
    let mode: SculptFormMode
    let options: VoxelRemeshOptions
    let group: Int32?
    let blend: Float
    let recipe: FormRecipe?
    let asset: String?
    let position: V3
    let yaw, pitch, roll: Float
    let scale: V3
}

/// Cached local-space wireframe segments for drawing the Form tool's ghost.
struct SculptFormGhost {
    let key: String
    let edges: [(V3, V3)]
}

extension Editor {
    /// Clamped worker thread count for voxel remeshing and form combines.
    var sculptThreads: Int { min(64, max(1, ProcessInfo.processInfo.activeProcessorCount)) }

    /// Assets available to combine in the Form tool, excluding the sculpt itself and hair/grooms.
    var sculptFormAssets: [String] {
        guard let mode = sculptMode else { return [] }
        return game.meshNames.filter { key in
            guard key != mode.name, game.groom(key) == nil else { return false }
            if let shape = game.shapes[key], shape.kind == "hair" { return false }
            return true
        }
    }

    /// Position the Form draft beside the sculpt the first time the Form tool is opened.
    func prepareSculptForm() {
        guard let mode = sculptMode, !mode.form.placed, let bench = sculptBench else { return }
        let box = bench.shown.bounds, center = (box.low + box.high) * 0.5
        let extent = max(1e-3, (box.high - box.low).max())
        changeSculptMode(store: false) { m in
            m.form.position = center + V3(0, extent * 0.42, 0)
            m.form.scale = V3(repeating: max(1e-3, extent * 0.35))
            m.form.placed = true
        }
    }

    /// Build the `VoxelRemeshOptions` matching `sculptForm` in the agent.
    func sculptFormOptions(_ draft: SculptFormDraft, on sculpt: Sculpt) -> VoxelRemeshOptions {
        let size = draft.size ?? sculpt.steadyVoxelSize
        return VoxelRemeshOptions(
            size: size,
            sharpAngle: draft.sharpAngle.map { $0 * .pi / 180 },
            project: 1,
            smooth: draft.smooth,
            symmetry: draft.symmetry,
            threads: sculptThreads
        )
    }

    /// Build the meshes for a `SculptFormAction` using the exact same engine functions as `sculptForm`.
    func sculptFormMeshes(_ action: SculptFormAction) throws -> [Mesh] {
        if let recipe = action.recipe {
            return try recipe.build(texture: { [game] in game.texture($0) }).parts.map(\.mesh)
        }
        guard let key = action.asset else { throw StudioError.message("Choose a primitive or an asset") }
        let meshes: [Mesh]
        if let sculpt = game.sculpt(key) { meshes = [sculpt.mesh()] }
        else if game.shapes[key] != nil { meshes = [try game.shapePolygons(key).mesh()] }
        else if let model = game.model(key) { meshes = model.parts.map(\.mesh) }
        else if let mesh = game.mesh(key) { meshes = [mesh] }
        else { throw StudioError.message("No asset named \(key)") }
        return try Sculpt.transformFormMeshes(meshes, position: action.position, yaw: action.yaw,
                                              pitch: action.pitch, roll: action.roll, scale: action.scale)
    }

    /// Combine the current Form draft into the sculpt as one undo step.
    func applySculptForm(preview: Bool = false) {
        guard let mode = sculptMode, let sculpt = game.sculpt(mode.name) else { return }
        let draft = mode.form
        let options = sculptFormOptions(draft, on: sculpt)
        let rad = Float.pi / 180
        let label = draft.mode == .add ? "Add form" : draft.mode == .carve ? "Carve form" : "Intersect form"
        do {
            guard !playing else { throw StudioError.message("Stop the game to edit sculpt \(mode.name)") }
            guard sculptBench?.session == nil else { throw StudioError.message("Sculpt \(mode.name) is under a stroke") }
            endSculptPreview(apply: false)
            if preview, sculptBench == nil { return }
            if !preview, game.multires(mode.name) != nil { try checkSculptConversion(mode.name) }
            let recipe = draft.asset == nil ? try FormRecipe(form: draft.sourceNode(), detail: options.size) : nil
            let action = SculptFormAction(
                mode: draft.mode, options: options, group: draft.group, blend: draft.blend,
                recipe: recipe, asset: draft.asset, position: draft.position,
                yaw: draft.turn.y * rad, pitch: draft.turn.x * rad, roll: draft.turn.z * rad, scale: draft.scale
            )
            finishGesture()
            let meshes = try sculptFormMeshes(action)
            let before = sculpt, notesBefore = game.sculptNotes(mode.name), state = editorState
            let made = try sculpt.combined(with: meshes, action.mode, action.options, group: action.group, blend: action.blend)
            if preview {
                guard let bench = sculptBench else { return }
                bench.preview = sculpt
                try bench.show(made.sculpt)
                invalidate()
                return
            }
            if game.multires(mode.name) != nil {
                try commitSculptConversion(made.sculpt, name: mode.name, label: label, action: .form(action), before: state)
                return
            }
            try game.setSculpt(made.sculpt, named: mode.name)
            let notesAfter = game.sculptNotes(mode.name)
            let step = SculptStep(name: mode.name, edit: .swap(before: before, after: made.sculpt), action: .form(action),
                                  notesBefore: notesBefore == notesAfter ? nil : notesBefore,
                                  notesAfter: notesBefore == notesAfter ? nil : notesAfter)
            record(label, .sculpt(step), before: state)
            syncSculptBench()
        } catch {
            endSculptPreview(apply: false)
            report(error)
        }
    }

    func sculptFormHandles(view: ViewRays) -> (center: V2, axes: [V2])? {
        guard let mode = sculptMode, mode.tool == .form else { return nil }
        return sculptHandles(at: mode.form.position, view: view)
    }

    func dragSculptFormGizmo(_ handle: SculptHandle, from: V2, to p: V2, start: SculptFormDraft, view: ViewRays) {
        guard let pose = sculptPose, let handles = sculptHandles(at: start.position, view: view) else { return }
        var next = start
        switch handle {
        case .move(let i):
            let world = view.offset(from: from, to: p, pivot: sculptWorldPoint(start.position), constraint: .axis(i), frame: pose.rotation)
            next.position = start.position + V3(pose.rotation.transposed(world) / pose.scale)
        case .turn:
            let a = from - handles.center, b = p - handles.center
            let angle = atan2f(b.y, b.x) - atan2f(a.y, a.x)
            let axis = -sculptObjectDirection(D3(view.camera.forward))
            let rad = Float.pi / 180
            let base = Mat3(pitch: start.turn.x * rad, yaw: start.turn.y * rad, roll: start.turn.z * rad)
            let delta = Mat3(axis: D3(axis), angle: Double(-angle))
            let euler = (delta * base).euler
            next.turn = V3(euler.pitch, euler.yaw, euler.roll) * (180 / .pi)
        case .scale:
            let a = max(4, screenLength(from - handles.center)), b = max(1, screenLength(p - handles.center))
            let factor = max(0.001, min(1000, b / a))
            next.scale = pointwiseMin(V3(repeating: 1000), pointwiseMax(V3(repeating: 0.001), start.scale * factor))
        }
        next.placed = true
        changeSculptMode(store: false) { $0.form = next }
    }

    /// Cached local-space edges of the current form ghost.
    private func sculptFormGhostEdges(_ draft: SculptFormDraft, bench: SculptBench) -> [(V3, V3)] {
        // Show a tree using the exact combined preview, never a stand-in primitive.
        if draft.asset == nil, draft.tree != nil { return [] }
        let key: String
        if let asset = draft.asset { key = "asset:\(asset)" }
        else { key = "prim:\(draft.primitive.rawValue):\(draft.round.bitPattern):\(draft.tubeRadius.bitPattern)" }
        if let cached = bench.formGhost, cached.key == key { return cached.edges }
        let edges: [(V3, V3)]
        if let asset = draft.asset { edges = assetWireEdges(asset, budget: 1200) }
        else { edges = Self.primitiveWireEdges(draft.primitive, tubeRadius: draft.tubeRadius) }
        bench.formGhost = SculptFormGhost(key: key, edges: edges)
        return edges
    }

    private func assetWireEdges(_ key: String, budget: Int) -> [(V3, V3)] {
        let meshes: [Mesh]
        if let sculpt = game.sculpt(key) { meshes = [sculpt.mesh()] }
        else if let model = game.model(key) { meshes = model.parts.map(\.mesh) }
        else if let mesh = game.mesh(key) { meshes = [mesh] }
        else { return [] }
        let total = meshes.reduce(0) { $0 + $1.indices.count / 3 }
        guard total > 0 else { return [] }
        let strideStep = max(1, (total * 3) / max(1, budget))
        var seen = Set<UInt64>(), edges: [(V3, V3)] = []
        for mesh in meshes {
            let v = mesh.vertices, idx = mesh.indices
            for t in stride(from: 0, to: idx.count - 2, by: 3 * strideStep) {
                let tri = [Int(idx[t]), Int(idx[t + 1]), Int(idx[t + 2])]
                for k in 0..<3 {
                    let a = tri[k], b = tri[(k + 1) % 3]
                    let pair = UInt64(min(a, b)) << 32 | UInt64(max(a, b))
                    if seen.insert(pair).inserted { edges.append((v[a].position, v[b].position)) }
                    if edges.count >= budget { return edges }
                }
            }
        }
        return edges
    }

    private static func primitiveWireEdges(_ primitive: SculptFormPrimitive, tubeRadius: Float) -> [(V3, V3)] {
        var edges: [(V3, V3)] = []
        let steps = 32
        func ring(axis: Int, rx: Float, ry: Float, at offset: Float = 0, segs: Int = steps) {
            for i in 0..<segs {
                let t0 = Float(i) * 2 * .pi / Float(segs), t1 = Float(i + 1) * 2 * .pi / Float(segs)
                func pt(_ t: Float) -> V3 {
                    var p = V3.zero
                    p[axis] = offset
                    p[(axis + 1) % 3] = cosf(t) * rx
                    p[(axis + 2) % 3] = sinf(t) * ry
                    return p
                }
                edges.append((pt(t0), pt(t1)))
            }
        }
        switch primitive {
        case .sphere:
            for a in 0..<3 { ring(axis: a, rx: 0.5, ry: 0.5) }
            ring(axis: 1, rx: 0.5 * cosf(.pi / 4), ry: 0.5 * cosf(.pi / 4), at: 0.5 * sinf(.pi / 4))
            ring(axis: 1, rx: 0.5 * cosf(.pi / 4), ry: 0.5 * cosf(.pi / 4), at: -0.5 * sinf(.pi / 4))
        case .ellipsoid:
            let r = V3(0.5, 0.35, 0.4)
            ring(axis: 0, rx: r.y, ry: r.z)
            ring(axis: 1, rx: r.z, ry: r.x)
            ring(axis: 2, rx: r.x, ry: r.y)
        case .box:
            for a in 0..<3 {
                for (u, v): (Float, Float) in [(-0.5, -0.5), (-0.5, 0.5), (0.5, -0.5), (0.5, 0.5)] {
                    var p = V3.zero
                    p[(a + 1) % 3] = u
                    p[(a + 2) % 3] = v
                    var q = p
                    p[a] = -0.5
                    q[a] = 0.5
                    edges.append((p, q))
                }
            }
        case .cylinder:
            ring(axis: 1, rx: 0.5, ry: 0.5, at: 0.5)
            ring(axis: 1, rx: 0.5, ry: 0.5, at: -0.5)
            for k in 0..<8 {
                let t = Float(k) * .pi / 4, x = cosf(t) * 0.5, z = sinf(t) * 0.5
                edges.append((V3(x, -0.5, z), V3(x, 0.5, z)))
            }
        case .cone:
            ring(axis: 1, rx: 0.5, ry: 0.5, at: -0.5)
            ring(axis: 1, rx: 0.25, ry: 0.25, at: 0)
            for k in 0..<8 {
                let t = Float(k) * .pi / 4
                edges.append((V3(cosf(t) * 0.5, -0.5, sinf(t) * 0.5), V3(0, 0.5, 0)))
            }
        case .capsule:
            ring(axis: 1, rx: 0.25, ry: 0.25, at: 0.25)
            ring(axis: 1, rx: 0.25, ry: 0.25, at: -0.25)
            for k in 0..<4 {
                let t = Float(k) * .pi / 2, x = cosf(t) * 0.25, z = sinf(t) * 0.25
                edges.append((V3(x, -0.25, z), V3(x, 0.25, z)))
            }
            for end: Float in [1, -1] {
                for plane in 0..<2 {
                    for i in 0..<(steps / 2) {
                        let t0 = Float(i) * .pi / Float(steps / 2), t1 = Float(i + 1) * .pi / Float(steps / 2)
                        func cap(_ t: Float) -> V3 {
                            let r = 0.25 * cosf(t), y = end * (0.25 + 0.25 * sinf(t))
                            return plane == 0 ? V3(r, y, 0) : V3(0, y, r)
                        }
                        edges.append((cap(t0), cap(t1)))
                    }
                }
            }
        case .torus:
            let major: Float = 0.4, minor = min(0.39, max(0.01, tubeRadius))
            ring(axis: 1, rx: major + minor, ry: major + minor)
            ring(axis: 1, rx: max(0.005, major - minor), ry: max(0.005, major - minor))
            ring(axis: 1, rx: major, ry: major, at: minor)
            ring(axis: 1, rx: major, ry: major, at: -minor)
            for k in 0..<8 {
                let phi = Float(k) * .pi / 4, cp = cosf(phi), sp = sinf(phi)
                let minorSteps = 16
                for i in 0..<minorSteps {
                    let t0 = Float(i) * 2 * .pi / Float(minorSteps), t1 = Float(i + 1) * 2 * .pi / Float(minorSteps)
                    func pt(_ t: Float) -> V3 {
                        let r = major + minor * cosf(t)
                        return V3(r * cp, minor * sinf(t), r * sp)
                    }
                    edges.append((pt(t0), pt(t1)))
                }
            }
        }
        return edges
    }

    /// Draw the Form tool's translucent ghost wireframe and placement gizmo.
    func drawSculptFormGhost(_ mode: SculptMode, view: ViewRays) {
        guard mode.tool == .form, let bench = sculptBench, !playing else { return }
        let draft = mode.form
        let color: NSColor
        switch draft.mode {
        case .add: color = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        case .carve: color = NSColor(srgbRed: 1, green: 0.45, blue: 0.4, alpha: 1)
        case .intersect: color = NSColor(srgbRed: 1, green: 0.78, blue: 0.34, alpha: 1)
        }
        let rad = Float.pi / 180
        let turn = Mat3(pitch: draft.turn.x * rad, yaw: draft.turn.y * rad, roll: draft.turn.z * rad)
        let centerWorld = sculptWorldPoint(draft.position)
        let centerDepth = dot(V3(centerWorld - view.camera.position), view.camera.forward)
        func toWorld(_ local: V3) -> D3 {
            sculptWorldPoint(draft.position + V3(turn(D3(local * draft.scale))))
        }
        let front = NSBezierPath(), back = NSBezierPath()
        for (a, b) in sculptFormGhostEdges(draft, bench: bench) {
            let wa = toWorld(a), wb = toWorld(b)
            guard let pa = view.project(wa), let pb = view.project(wb) else { continue }
            let depth = dot(V3((wa + wb) * 0.5 - view.camera.position), view.camera.forward)
            let target = depth <= centerDepth ? front : back
            target.move(to: CGPoint(x: CGFloat(pa.x), y: CGFloat(pa.y)))
            target.line(to: CGPoint(x: CGFloat(pb.x), y: CGFloat(pb.y)))
        }
        sculptStrokePath(back, color.withAlphaComponent(0.45), 1, dashed: true)
        sculptStrokePath(front, color.withAlphaComponent(0.95), 1.4)
        if let handles = sculptFormHandles(view: view) {
            sculptDrawGizmo(handles)
            let tag = draft.mode.rawValue.uppercased() + (draft.asset.map { " · \($0)" } ?? " · \(draft.primitive.title)")
            sculptDrawBadge(tag, at: CGPoint(x: CGFloat(handles.center.x) + 12, y: CGFloat(handles.center.y) - 118), color: color)
        }
    }
}

/// Panel controls for `sculptForm`: primitive/asset picker, mode, pose, blend, remesh options and Apply.
struct SculptFormSection: View {
    @ObservedObject var editor: Editor
    let mode: SculptMode

    var body: some View {
        let draft = mode.form
        let sculpt = editor.game.sculpt(mode.name)
        let steady = sculpt?.steadyVoxelSize ?? 0.01
        let voxel = draft.size ?? steady
        Picker("Mode", selection: Binding(get: { draft.mode }, set: { v in editor.changeSculptMode(store: false) { $0.form.mode = v } })) {
            Text("Add").tag(SculptFormMode.add)
            Text("Carve").tag(SculptFormMode.carve)
            Text("Intersect").tag(SculptFormMode.intersect)
        }.pickerStyle(.segmented).controlSize(.small)
        Picker("Source", selection: Binding(get: { draft.asset == nil }, set: { isPrim in
            editor.endSculptPreview(apply: false)
            editor.changeSculptMode(store: false) { $0.form.asset = isPrim ? nil : editor.sculptFormAssets.first }
        })) {
            Text("Primitive").tag(true)
            Text("Asset").tag(false)
        }.pickerStyle(.segmented).controlSize(.small)
        if draft.asset == nil {
            Toggle("Solid tree", isOn: Binding(get: { draft.tree != nil }, set: { on in
                editor.endSculptPreview(apply: false)
                editor.changeSculptMode(store: false) { $0.form.tree = on ? SculptRecipes.union : nil }
            })).toggleStyle(.checkbox).controlSize(.small)
            if let tree = draft.tree {
                SculptFormTreeSection(editor: editor, draft: draft, tree: tree)
            }
            Picker("Shape", selection: Binding(get: { draft.primitive }, set: { v in
                editor.changeSculptMode(store: false) { $0.form.primitive = v }
            })) {
                ForEach(SculptFormPrimitive.allCases, id: \.self) { Text($0.title).tag($0) }
            }.controlSize(.small)
            if draft.primitive == .box {
                sculptSlider("Round", draft.round, 0...0.5) { v in editor.changeSculptMode(store: false) { $0.form.round = v } }
            }
            if draft.primitive == .torus {
                sculptSlider("Tube", draft.tubeRadius, 0.01...0.39) { v in editor.changeSculptMode(store: false) { $0.form.tubeRadius = v } }
            }
        } else {
            choice("Asset", value: draft.asset, options: editor.sculptFormAssets, optional: false, fallback: "None") { key in
                editor.changeSculptMode(store: false) { $0.form.asset = key }
            }
        }
        vector("Position · m", D3(draft.position)) { i, v in
            editor.changeSculptMode(store: false) { $0.form.position[i] = Float(v); $0.form.placed = true }
        }
        vector("Turn · °", D3(draft.turn)) { i, v in
            editor.changeSculptMode(store: false) { $0.form.turn[i] = Float(v); $0.form.placed = true }
        }
        vector("Scale", D3(draft.scale)) { i, v in
            editor.changeSculptMode(store: false) { $0.form.scale[i] = Float(max(0.001, min(1000, v))); $0.form.placed = true }
        }
        sculptSlider("Blend · m", draft.blend, 0...max(0.02, editor.proposedVoxelSize * 40)) { v in
            editor.changeSculptMode(store: false) { $0.form.blend = v }
        }.help("Round the seam where the form meets the sculpt")
        sculptSlider("Voxel · m", voxel, max(1e-5, steady / 10)...max(steady * 10, 1e-3)) { v in
            editor.changeSculptMode(store: false) { $0.form.size = v }
        }.help("Voxel edge of the combined skin; leave at steady to keep edge length")
        Stepper("Smooth \(draft.smooth)", value: Binding(get: { draft.smooth }, set: { n in
            editor.changeSculptMode(store: false) { $0.form.smooth = n }
        }), in: 0...100).controlSize(.small)
        Picker("Symmetry", selection: Binding(get: { draft.symmetry ?? "" }, set: { v in
            editor.changeSculptMode(store: false) { $0.form.symmetry = v.isEmpty ? nil : v }
        })) {
            Text("Off").tag("")
            Text("X").tag("x")
            Text("Y").tag("y")
            Text("Z").tag("z")
        }.pickerStyle(.segmented).controlSize(.small)
        sculptToggle("Keep sharp edges", draft.sharpAngle != nil, hint: "Preserve creases bent more than the angle") { on in
            editor.changeSculptMode(store: false) { $0.form.sharpAngle = on ? 40 : nil }
        }
        if let angle = draft.sharpAngle {
            sculptSlider("Sharp · °", angle, 0...180) { v in editor.changeSculptMode(store: false) { $0.form.sharpAngle = v } }
        }
        HStack(spacing: 6) {
            Text("Group").foregroundStyle(Ink.muted).frame(width: 66, alignment: .leading)
            Menu(draft.group.map { "Group \($0)" } ?? "Next unused") {
                Button("Next unused") { editor.changeSculptMode(store: false) { $0.form.group = nil } }
                ForEach(editor.sculptGroupNumbers, id: \.self) { g in
                    Button("Group \(g)") { editor.changeSculptMode(store: false) { $0.form.group = g } }
                }
            }.menuStyle(.borderlessButton).fixedSize()
        }
        HStack {
            Button(draft.mode == .add ? "Add" : draft.mode == .carve ? "Carve" : "Intersect") {
                editor.applySculptForm()
            }.disabled(draft.asset != nil && editor.sculptFormAssets.isEmpty)
            if mode.tool != .form {
                Button("Show gizmo") { editor.selectSculptTool(.form) }
            }
        }.controlSize(.small)
        if draft.asset == nil, draft.tree != nil {
            HStack {
                Button("Preview tree") { editor.applySculptForm(preview: true) }
                Button("Cancel") { editor.endSculptPreview(apply: false) }
            }.controlSize(.small)
        }
        sculptNote("O shows the form ghost and gizmo. Drag an arrow to move, the ring to turn and the square to size. Calls Sculpt.combined.")
    }
}
#endif
