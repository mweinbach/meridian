#if os(macOS)
import Foundation
import Meridian

/// What the texture layout panel shows, and a move, turn or scale in progress. It belongs
/// to the edit session and ends with it; the layout itself lives in the shape's stack.
struct UVEditorState {
    /// The window on texture space, top-left and bottom-right; v runs down.
    var low = V2(-0.05, -0.05), high = V2(1.05, 1.05)
    /// islands, stretch, angle or plain, as `uvLayout` draws them.
    var color = "islands"
    /// A checker on the model in the viewport while editing.
    var checker = true
    /// Texture drawn under the islands; nil draws a grey checker.
    var texture: String?
    /// Vertices unwrap and relax hold still.
    var pins: PolySelector?
    var drag: UVDrag?
    /// The box being dragged out, in texture space.
    var box: (V2, V2)?
}

/// G, R or S in the texture panel. Each pointer move or typed value previews one
/// `uvTransform` on the mesh it started from; confirming makes it one stack entry.
struct UVDrag {
    enum Kind: String { case move = "Move", rotate = "Rotate", scale = "Scale" }
    var kind: Kind
    let base: PolyMesh
    let before: PolySelection
    let select: PolySelector
    /// The selection's texture bounds center, which the core also turns and scales about.
    let pivot: V2
    let start: V2
    var pointer: V2
    /// 0 keeps u only, 1 keeps v only.
    var axis: Int?
    var typed = ""
    var edit: PolyEdit?

    /// The entry the pointer or the typed value asks for.
    var proposal: PolyEdit {
        var edit = PolyEdit(kind: "uvTransform", select: select)
        let number = Float(typed.replacingOccurrences(of: ",", with: "."))
        func keep(_ v: V2) -> V2 { axis == 0 ? V2(v.x, kind == .scale ? 1 : 0) : axis == 1 ? V2(kind == .scale ? 1 : 0, v.y) : v }
        switch kind {
        case .move:
            edit.uv.uvOffset = keep(number.map { axis == 1 ? V2(0, $0) : axis == 0 ? V2($0, 0) : V2($0, $0) } ?? pointer - start)
        case .rotate:
            let a = start - pivot, b = pointer - pivot
            let turned = atan2(a.x * b.y - a.y * b.x, a.x * b.x + a.y * b.y)
            edit.uv.uvRotation = number.map { $0 * .pi / 180 } ?? turned
        case .scale:
            let a = uvLength(start - pivot), b = uvLength(pointer - pivot)
            var factor = number ?? (a > 1e-9 ? b / a : 1)
            if abs(factor) < 1e-4 { factor = factor < 0 ? -1e-4 : 1e-4 }
            edit.uv.uvScale = keep(V2(repeating: factor))
        }
        return edit
    }

    var summary: String {
        let value: String
        switch kind {
        case .move: value = String(format: "%.4g, %.4g", proposal.uv.uvOffset?.x ?? 0, proposal.uv.uvOffset?.y ?? 0)
        case .rotate: value = String(format: "%.4g°", (proposal.uv.uvRotation ?? 0) * 180 / .pi)
        case .scale: value = String(format: "× %.4g, %.4g", proposal.uv.uvScale?.x ?? 1, proposal.uv.uvScale?.y ?? 1)
        }
        let along = axis.map { $0 == 0 ? "  ·  along u" : "  ·  along v" } ?? ""
        return "\(kind.rawValue)  ·  \(value)\(along)\(typed.isEmpty ? "" : "  ·  [\(typed)]")"
    }
}

func uvLength(_ v: V2) -> Float { (v * v).sum().squareRoot() }

extension MeshEdit {
    /// The texture coordinates of the corners the selection reaches, as the core moves them.
    func uvPoints(of selection: PolySelection) -> [V2] {
        var points: [V2] = []
        switch selection.element {
        case .face: for f in selection.indices { for h in mesh.face(f) { points.append(mesh.uvs[h]) } }
        case .vertex: for h in mesh.corners.indices where selection.mask[mesh.corners[h]] { points.append(mesh.uvs[h]) }
        case .edge:
            for e in selection.indices {
                for h in [mesh.edgeCorners[e], mesh.twins[mesh.edgeCorners[e]]] where h >= 0 { points += [mesh.uvs[h], mesh.uvs[mesh.next(h)]] }
            }
        }
        return points
    }

    /// The face whose texture outline holds the point, by the even-odd rule; the last face wins
    /// where outlines overlap, as the panel draws later faces on top.
    func uvFace(at point: V2) -> Int? {
        for f in stride(from: mesh.faceCount - 1, through: 0, by: -1) {
            var inside = false
            for h in mesh.face(f) {
                let a = mesh.uvs[h], b = mesh.uvs[mesh.next(h)]
                if (a.y > point.y) != (b.y > point.y), point.x < a.x + (point.y - a.y) / (b.y - a.y) * (b.x - a.x) { inside.toggle() }
            }
            if inside { return f }
        }
        return nil
    }

    /// The vertex or edge nearest the point in texture space, within `reach` texture units.
    func uvNearest(_ element: PolyElement, to point: V2, reach: Float) -> Int? {
        var best: (Float, Int)?
        switch element {
        case .vertex:
            for h in mesh.corners.indices {
                let d = uvLength(mesh.uvs[h] - point)
                if d <= reach, d < best?.0 ?? .infinity { best = (d, mesh.corners[h]) }
            }
        case .edge:
            for h in mesh.corners.indices {
                let a = mesh.uvs[h], b = mesh.uvs[mesh.next(h)], ab = b - a
                let t = max(0, min(1, ((point - a) * ab).sum() / max(1e-20, (ab * ab).sum())))
                let d = uvLength(a + ab * t - point)
                if d <= reach, d < best?.0 ?? .infinity { best = (d, mesh.edges[h]) }
            }
        case .face: return uvFace(at: point)
        }
        return best?.1
    }
}

extension Editor {
    /// Click in the texture panel: the element under the point, or its whole island.
    func uvPick(at point: V2, reach: Float, mode: SelectMode, island: Bool = false) {
        guard let session = meshSession, session.operation == nil, session.uv.drag == nil else { return }
        if island {
            guard let face = session.uvFace(at: point) ?? session.uvNearest(.edge, to: point, reach: reach).flatMap({ session.mesh.edgeFaces($0).first })
            else { if mode == .replace { meshSelectNone() }; return }
            meshSelect(PolySelector(kind: "island", of: [PolySelector(kind: "index", element: .face, indices: [face])]), mode: mode)
            return
        }
        guard let index = session.uvNearest(session.element, to: point, reach: reach) else {
            if mode == .replace { meshSelectNone() }
            return
        }
        meshSelect([index], mode: mode)
    }

    /// Drag a box in the texture panel: the core's `uvBox` selector, as an agent would write it.
    func uvBoxSelect(_ a: V2, _ b: V2, mode: SelectMode) {
        guard let session = meshSession, session.uv.drag == nil else { return }
        var box = PolySelector(kind: "uvBox", element: session.element)
        box.uvLow = pointwiseMin(a, b)
        box.uvHigh = pointwiseMax(a, b)
        meshSelect(box, mode: mode)
    }

    /// One texture layout entry on the selection, or on the whole mesh when `whole` and nothing is chosen.
    func runUVEdit(_ kind: String, whole: Bool = false, needs: String = "Select part of the layout first.",
                   _ configure: (inout PolyEdit, MeshEdit) -> Void = { _, _ in }) {
        guard let session = meshSession, session.operation == nil else { return }
        if session.uv.drag != nil { cancelUVDrag() }
        let select = session.selector
        if select == nil, !whole { message = needs; return }
        var edit = PolyEdit(kind: kind, select: select)
        configure(&edit, session)
        applyMeshEdit(edit)
    }

    func uvUnwrap(mode: String? = nil) {
        runUVEdit("uvUnwrap", whole: true) { edit, session in
            edit.mode = mode
            edit.uv.pins = session.uv.pins
        }
    }
    func uvRelax() { runUVEdit("uvRelax", whole: true) { edit, session in edit.uv.pins = session.uv.pins } }
    func uvPack() { runUVEdit("uvPack", whole: true) { edit, _ in edit.uv.rotate = "any" } }
    func uvStraighten() { runUVEdit("uvStraighten") }
    func uvAlign(_ line: String) { runUVEdit("uvAlign") { edit, _ in edit.mode = line } }
    func uvWeld() { runUVEdit("uvWeld") }
    func uvSplit() { runUVEdit("uvSplit", needs: "Select faces to split off.") }
    func uvStitch() {
        guard let session = meshSession else { return }
        guard session.element == .edge else { message = "Select seam edges to stitch."; return }
        runUVEdit("uvStitch")
    }
    func uvSeams(_ mode: String) {
        guard let session = meshSession else { return }
        if ["mark", "clear"].contains(mode), session.element != .edge { message = "Select edges to mark or clear as seams."; return }
        runUVEdit("seam", whole: mode == "islands" || mode == "sharp") { edit, _ in edit.mode = mode == "mark" ? nil : mode }
    }

    /// Every chosen island, or all, at the layout's mean texel density, so a texture reads the same size everywhere.
    func uvEvenDensity() {
        guard let session = meshSession else { return }
        let faces = session.selection.isEmpty ? nil : session.mesh.converting(session.selection, to: .face).mask
        guard let mean = try? session.mesh.uvLayout(faces: faces).texelsPerMeter, mean.isFinite, mean > 0 else {
            message = "The layout has no area to measure."
            return
        }
        runUVEdit("uvDensity", whole: true) { edit, _ in edit.amount = Float(mean) }
    }

    /// Planar projection looking the way the viewport camera looks, with its up running up the picture.
    func uvProjectFromView() {
        guard let pose = meshPose else { return }
        func local(_ world: V3) -> V3 {
            let d = pose.rotation.transposed(D3(world)) / pose.scale
            return V3(d / max(1e-12, (d * d).sum().squareRoot()))
        }
        let camera = game.camera
        runUVEdit("uvProject", whole: true) { edit, _ in
            edit.mode = "planar"
            edit.normal = -local(camera.forward)
            edit.uv.up = local(camera.up)
        }
    }

    /// The selected vertices become the pins unwrap and relax hold; with none selected, pins clear.
    func uvSetPins() {
        guard let session = meshSession else { return }
        let vertices = session.mesh.converting(session.selection, to: .vertex)
        session.uv.pins = vertices.isEmpty ? nil : session.mesh.selector(for: vertices)
        meshChanged()
    }

    /// The pinned vertices on the mesh on show; pins that no longer resolve are dropped.
    func uvPinned(_ session: MeshEdit) -> [Bool] {
        guard let pins = session.uv.pins, let found = try? session.mesh.select(pins) else { return [] }
        return session.mesh.converting(found, to: .vertex).mask
    }

    // MARK: Move, turn and scale

    /// G, R or S over the panel: start from the pointer at `point` in texture space.
    @discardableResult func beginUVDrag(_ kind: UVDrag.Kind, at point: V2) -> Bool {
        guard let session = meshSession, session.operation == nil else { return false }
        if session.uv.drag != nil { cancelUVDrag() }
        guard let select = session.selector else { message = "Select part of the layout to \(kind.rawValue.lowercased())."; return false }
        let points = session.uvPoints(of: session.selection)
        guard !points.isEmpty else { return false }
        var low = points[0], high = points[0]
        for p in points { low = pointwiseMin(low, p); high = pointwiseMax(high, p) }
        session.uv.drag = UVDrag(kind: kind, base: session.mesh, before: session.selection, select: select,
                                 pivot: (low + high) / 2, start: point, pointer: point)
        meshChanged()
        return true
    }

    /// Follow the pointer, unless a typed value holds.
    func driveUVDrag(to point: V2) {
        guard let session = meshEdit, var drag = session.uv.drag else { return }
        drag.pointer = point
        session.uv.drag = drag
        if drag.typed.isEmpty { previewUVDrag(session) }
    }

    private func previewUVDrag(_ session: MeshEdit) {
        guard var drag = session.uv.drag else { return }
        let edit = drag.proposal
        if let result = try? drag.base.applying(edit) {
            drag.edit = edit
            session.preview(result, keep: drag.before)
        }
        session.uv.drag = drag
        meshChanged()
    }

    /// Keys during a drag: X or U and Y or V keep one direction, digits type the value, Return confirms, Esc cancels.
    @discardableResult func uvDragKey(_ text: String) -> ModalOutcome {
        guard let session = meshEdit, var drag = session.uv.drag else { return .ignored }
        switch text.lowercased() {
        case "\u{1b}": cancelUVDrag(); return .cancel
        case "\r", "\u{3}", " ": confirmUVDrag(); return .confirm
        case "x", "u": drag.axis = drag.axis == 0 ? nil : 0
        case "y", "v": drag.axis = drag.axis == 1 ? nil : 1
        case "g": drag.kind = .move
        case "r": drag.kind = .rotate
        case "s": drag.kind = .scale
        case "\u{7f}", "\u{8}":
            guard !drag.typed.isEmpty else { return .ignored }
            drag.typed.removeLast()
        case "-": drag.typed = drag.typed.hasPrefix("-") ? String(drag.typed.dropFirst()) : "-" + drag.typed
        case let digit where digit.count == 1 && ((digit.first!.isASCII && digit.first!.isNumber) || digit == "."):
            guard !(digit == "." && drag.typed.contains(".")) else { return .handled }
            drag.typed += digit
        default: return .ignored
        }
        session.uv.drag = drag
        previewUVDrag(session)
        return .handled
    }

    /// One `uvTransform` entry from where the drag started, as one undo step.
    func confirmUVDrag() {
        guard let session = meshEdit, let drag = session.uv.drag else { return }
        session.uv.drag = nil
        session.preview(drag.base, keep: drag.before)
        guard let edit = drag.edit else { meshChanged(); return }
        applyMeshEdit(edit)
    }

    func cancelUVDrag() {
        guard let session = meshEdit, let drag = session.uv.drag else { return }
        session.uv.drag = nil
        session.preview(drag.base, keep: drag.before)
        meshChanged()
    }

    // MARK: Checker on the model

    /// A checker with a red rise along u and green along v, so stretch and turns read at a glance.
    static let uvCheckerTexture: Texture2D = {
        let size = 256, squares = 8
        var pixels = [V4](repeating: .zero, count: size * size)
        for y in 0..<size {
            for x in 0..<size {
                let dark = (x * squares / size + y * squares / size) % 2 == 1
                let base: Float = dark ? 0.12 : 0.62, u = Float(x) / Float(size - 1), v = Float(y) / Float(size - 1)
                pixels[y * size + x] = V4(base + 0.25 * u, base + 0.25 * v, base, 1)
            }
        }
        return try! Texture2D(width: size, height: size, pixels: pixels)
    }()

    static let uvCheckerKey = "uv checker (Studio)"

    /// The scene the viewport draws while the texture panel's checker is on: a copy in which
    /// the edited object wears the checker and shows the drag in progress. The scene is never changed.
    func uvCheckerGame() -> Game? {
        guard UVEditorPanel.shown, let session = meshShown, session.uv.checker, !playing, game.entities[session.entity] != nil else {
            uvCheckerCopy = nil
            return nil
        }
        let preview = session.uv.drag?.edit
        if let copy = uvCheckerCopy, copy.token == token, copy.entity == session.entity, copy.source === game {
            if copy.preview != preview, session.mesh.faceCount <= MeshEdit.liveFaces {
                var recipe = session.recipe
                if let preview { recipe = meshRecipe(session, placing: preview, at: session.shown) }
                try? copy.game.modelShape(recipe, as: session.key)
                copy.preview = preview
            }
            return copy.game
        }
        guard let copy = try? game.fork(), var item = copy.entities[session.entity] else { uvCheckerCopy = nil; return nil }
        copy.register(texture: Self.uvCheckerTexture, as: Self.uvCheckerKey)
        item.texture = Self.uvCheckerKey
        item.color = V3(repeating: 1)
        guard (try? copy.upsert(item)) != nil else { uvCheckerCopy = nil; return nil }
        uvCheckerCopy = UVCheckerCopy(game: copy, source: game, token: token, entity: session.entity)
        return copy
    }
}

/// The copy `uvCheckerGame` draws, kept until the scene changes.
@MainActor final class UVCheckerCopy {
    let game: Game
    weak var source: Game?
    let token: UUID
    let entity: String
    var preview: PolyEdit?

    init(game: Game, source: Game, token: UUID, entity: String) {
        self.game = game
        self.source = source
        self.token = token
        self.entity = entity
    }
}

@MainActor private var checkerCopy: UVCheckerCopy?

extension Editor {
    fileprivate var uvCheckerCopy: UVCheckerCopy? {
        get { checkerCopy }
        set { checkerCopy = newValue }
    }
}
#endif
