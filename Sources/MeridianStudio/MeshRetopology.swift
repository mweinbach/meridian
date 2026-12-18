#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Words, icons and fields of the kinds that draw a cage over a retopology target.
extension PolyEdit {
    static let retopologyTitles: [String: String] = [
        "drawFace": "Draw face", "drawStrip": "Draw strip", "extendLoop": "Extend loop", "fillPatch": "Fill patch",
        "relaxOnSurface": "Relax on surface",
    ]

    static let retopologySymbols: [String: String] = [
        "drawFace": "pencil.and.outline", "drawStrip": "scribble.variable", "extendLoop": "arrow.up.and.down.square",
        "fillPatch": "square.grid.2x2.fill", "relaxOnSurface": "wind",
    ]

    private static func join(_ label: String) -> Field {
        Field(id: label, control: .number({ Double($0.modifier.limit ?? 0) }, { edit, v in
            edit.modifier.limit = v > 0 ? Float(min(1e6, v)) : nil
        }))
    }

    private static func line(_ label: String, _ range: ClosedRange<Int>) -> Field {
        Field(id: label, control: .points(range, { $0.modifier.points ?? [] }, { edit, points in
            let kept = points.map { V3(min(1e6, max(-1e6, $0.x)), min(1e6, max(-1e6, $0.y)), min(1e6, max(-1e6, $0.z))) }
            edit.modifier.points = Array(kept.prefix(range.upperBound))
        }))
    }

    var retopologyFields: [PolyEditField] {
        switch kind {
        case "drawFace":
            let hasPicture = modifier.pixels != nil || modifier.uv != nil || modifier.imagePixels != nil
            return (!hasPicture ? [Self.line("Corners · m", 3...4)] : []) + [Self.join("Join within · m (0 = auto)")]
        case "drawStrip":
            let hasPicture = modifier.pixels != nil || modifier.uv != nil || modifier.imagePixels != nil
            var all = !hasPicture ? [Self.line("Line · m", 2...4096)] : []
            all.append(Field(id: "Width · m", control: .number({ Double($0.amount ?? 0.1) }, { edit, v in
                if v > 0 { edit.amount = Float(min(1e6, v)) }
            })))
            all.append(Field(id: "Quads (0 = by length)", control: .integer(0...4096, { $0.count ?? 0 }, { edit, n in
                edit.count = n > 0 ? min(4096, n) : nil
                if n > 0 { edit.modifier.size = nil }
            })))
            if count == nil {
                all.append(Field(id: "Quad length · m (0 = width)", control: .number({ Double($0.modifier.size ?? 0) }, { edit, v in
                    edit.modifier.size = v > 0 ? Float(min(1e6, v)) : nil
                })))
            }
            return all + [Self.join("Join within · m (0 = auto)")]
        case "extendLoop":
            return [Field(id: "Distance · m", control: .number({ Double($0.amount ?? 0.1) }, { edit, v in
                        if v > 0 { edit.amount = Float(min(1e6, v)) }
                    })),
                    Self.whole("Rows", \.count, 1...64, default: 1), Self.join("Join within · m (0 = auto)")]
        case "fillPatch":
            return [Field(id: "Sides", control: .choice(["auto", "2", "3", "4", "5"], { $0.count.map(String.init) ?? "auto" }, { edit, next in
                edit.count = Int(next)
                if edit.count != nil, edit.modifier.points?.count != edit.count { edit.modifier.points = nil }
            }))]
        case "relaxOnSurface":
            return [Self.whole("Rounds", \.count, 1...1000, default: 10), Self.number("Strength", \.amount, default: 0.5, in: 0...1)]
        default: return []
        }
    }

    var retopologyValues: [String] {
        switch kind {
        case "drawFace": return ["\(modifier.points?.count ?? modifier.uv?.count ?? modifier.imagePixels?.count ?? modifier.pixels?.count ?? 0) corners"]
        case "drawStrip":
            let quads = count.map { "\($0) quads" } ?? "quads of \(Self.metres(modifier.size ?? amount ?? 0))"
            return ["\(Self.metres(amount ?? 0)) wide", quads]
        case "extendLoop": return ["\(count ?? 1) row\(count ?? 1 == 1 ? "" : "s") of \(Self.metres(amount ?? 0))"]
        case "fillPatch": return [count.map { "\($0) sides" } ?? "sides from the corners"]
        case "relaxOnSurface": return [String(format: "%d rounds × %.2g", count ?? 10, amount ?? 0.5)]
        default: return []
        }
    }
}

/// The draw tool's state: points placed but not yet a face, the strip line, and a press in progress.
struct RetopologyDraw {
    enum Mode: String { case draw = "Draw", strip = "Draw strip", relax = "Relax brush" }
    struct Press {
        let start: V2
        /// The open edge under the press, which a drag extends and a click fills.
        let edge: Int?
        var now: V2
        var touched: Set<Int> = []
    }
    var mode: Mode
    /// Object-space points on the target, in the order they were placed.
    var points: [V3] = []
    /// True when the first two points were carried forward from the previous quad's last edge.
    var continued = false
    var press: Press?
    var hover: V2?
    /// Screen distance within which a click lands on an open vertex of the cage.
    static let snap: Float = 12
    /// Screen radius of the relax brush.
    static let brush: Float = 36
}

extension Editor {
    /// The draw tools need the shape's target; without one they say where to set it.
    func beginRetopologyDraw(_ mode: RetopologyDraw.Mode) {
        guard let session = meshSession, session.operation == nil else { return }
        guard session.recipe.retopology != nil else {
            message = "Choose a retopology target first, under Retopology in this panel."
            return
        }
        session.retopology = RetopologyDraw(mode: mode)
        focusViewport()
        meshChanged()
    }

    func endRetopologyDraw() {
        guard let session = meshEdit, session.retopology != nil else { return }
        session.retopology = nil
        meshChanged()
    }

    /// Set, change or clear the target of the shape in edit mode, as one undo step.
    func setMeshRetopology(_ change: (inout RetopologyTarget?) -> Void) {
        guard let session = meshSession, session.operation == nil else { return }
        var next = session.recipe.retopology
        change(&next)
        guard next != session.recipe.retopology else { return }
        let label = next == nil ? "Clear retopology target" : session.recipe.retopology == nil ? "Draw on \(next!.target)" : "Change retopology target"
        message = nil
        if var recipe = game.shapes[session.key], recipe.kind != "hair" {
            do {
                try next?.validate()
                recipe.retopology = next
                editShape(session.key, to: recipe, label: label)
            } catch { report(error) }
        } else {
            edit(label) { try $0.setRetopologyTarget(next, of: session.key) }
        }
        if next == nil { session.retopology = nil }
        _ = meshSession
        meshChanged()
    }

    /// Targets the shape in edit mode may draw on: what a boolean may read, but never itself.
    func retopologyTargets() -> [String] {
        guard let session = meshShown else { return [] }
        return meshOperands(for: session.key).filter { $0 != "cube" && $0 != "sphere" || game.shapes[$0] != nil }
    }

    /// The checks on the cage on show, against its target.
    func retopologyReport(_ session: MeshEdit) -> RetopologyReport? {
        guard session.recipe.retopology != nil, let surface = try? game.retopologySurface(of: session.key) else { return nil }
        return session.mesh.retopologyReport(on: surface)
    }

    /// The scene as edit mode shows it with a target: the object being edited draws its target
    /// in clay instead of the cage, so the cage's edges, drawn over everything, sit on the target.
    func retopologyStage() -> Game? {
        guard let session = meshShown, let target = game.shapes[session.key]?.retopology,
              var stand = game.entities[session.entity] else { retopologyShown = nil; return nil }
        let key = RetopologyStageKey(token: token, entity: session.entity, target: target.target)
        if let shown = retopologyShown, shown.key == key, shown.source === game { return shown.game }
        guard let copy = try? game.fork(suspendingGameplay: true) else { retopologyShown = nil; return nil }
        stand.mesh = target.target
        guard (try? copy.upsert(stand)) != nil else { retopologyShown = nil; return nil }
        copy.display(ModelingDisplay(ModelingView(shading: .clay, cavity: 0.6)), for: session.entity)
        retopologyShown = RetopologyStage(key: key, source: game, game: copy)
        return copy
    }
}

struct RetopologyStageKey: Equatable {
    let token: UUID
    let entity: String
    let target: String
}

/// The copy of the scene that shows a cage's target in its place.
final class RetopologyStage {
    let key: RetopologyStageKey
    unowned let source: Game
    let game: Game

    init(key: RetopologyStageKey, source: Game, game: Game) {
        self.key = key
        self.source = source
        self.game = game
    }
}

/// The length of a vector on screen.
private func span(_ v: V2) -> Float { (v * v).sum().squareRoot() }

extension MeshEditInput {
    /// An object-space ray through a point of the view, for the edited object.
    private func objectRay(_ p: V2, view: ViewRays) -> (origin: V3, direction: V3)? {
        guard let pose = editor.meshPose else { return nil }
        let inverse = pose.rotation.transposed
        let origin = V3(inverse(view.camera.position - pose.position) / pose.scale)
        let direction = V3(inverse(view.ray(p)) / pose.scale)
        guard length(direction) > 0 else { return nil }
        return (origin, normalized(direction))
    }

    private func screen(_ p: V3, view: ViewRays) -> V2? {
        guard let pose = editor.meshPose else { return nil }
        return view.project(pose.position + pose.rotation(D3(p) * pose.scale))
    }

    /// The open vertex of the cage within snapping distance of a point on screen, nearest first.
    private func snapped(_ p: V2, in session: MeshEdit, view: ViewRays, within limit: Float = RetopologyDraw.snap) -> V3? {
        let mesh = session.mesh
        var best: (V3, Float)?
        for v in mesh.openVertices() {
            guard let q = screen(mesh.positions[v], view: view) else { continue }
            let d = span(q - p)
            if d <= limit, best.map({ d < $0.1 }) != false { best = (mesh.positions[v], d) }
        }
        return best?.0
    }

    /// Where a click lands: an open vertex of the cage within snapping distance, else the target under it.
    private func landing(_ p: V2, in session: MeshEdit, view: ViewRays) -> V3? {
        if let vertex = snapped(p, in: session, view: view) { return vertex }
        guard let ray = objectRay(p, view: view), let surface = try? editor.game.retopologySurface(of: session.key) else { return nil }
        return surface.seen(from: ray.origin, direction: ray.direction)?.position
    }

    /// The open edge of the cage nearest a point on screen, within a few points.
    private func openEdge(_ p: V2, in session: MeshEdit, view: ViewRays) -> Int? {
        let mesh = session.mesh
        var best: (Int, Float)?
        for e in 0..<mesh.edgeCount where mesh.isBoundary(edge: e) {
            let (a, b) = mesh.edgeVertices(e)
            guard let qa = screen(mesh.positions[a], view: view), let qb = screen(mesh.positions[b], view: view) else { continue }
            let ab: V2 = qb - qa, ap: V2 = p - qa
            let t = max(0, min(1, (ap * ab).sum() / max(1e-6, (ab * ab).sum())))
            let d = span(qa + ab * t - p)
            if d <= 8, best.map({ d < $0.1 }) != false { best = (e, d) }
        }
        return best?.0
    }

    private func touch(_ p: V2, in session: MeshEdit, view: ViewRays, into set: inout Set<Int>) {
        for v in 0..<session.mesh.vertexCount {
            if let q = screen(session.mesh.positions[v], view: view), span(q - p) <= RetopologyDraw.brush { set.insert(v) }
        }
    }

    func retopologyMouseDown(_ event: NSEvent, at p: V2, view: ViewRays) -> Bool {
        guard let session = editor.meshSession, var draw = session.retopology else { return false }
        // A press on an open edge grows or fills; right at a corner it places a point there.
        let corner = snapped(p, in: session, view: view, within: RetopologyDraw.snap / 2)
        let edge = draw.mode == .draw && draw.points.isEmpty && corner == nil ? openEdge(p, in: session, view: view) : nil
        draw.press = RetopologyDraw.Press(start: p, edge: edge, now: p)
        if draw.mode == .relax { touch(p, in: session, view: view, into: &draw.press!.touched) }
        session.retopology = draw
        editor.viewport?.refreshGuides()
        return true
    }

    func retopologyMouseDragged(_ event: NSEvent, at p: V2, view: ViewRays) -> Bool {
        guard let session = editor.meshSession, var draw = session.retopology, draw.press != nil else { return false }
        draw.press!.now = p
        if draw.mode == .relax { touch(p, in: session, view: view, into: &draw.press!.touched) }
        session.retopology = draw
        editor.viewport?.refreshGuides()
        return true
    }

    func retopologyMouseUp(_ event: NSEvent, at p: V2, view: ViewRays) -> Bool {
        guard let session = editor.meshSession, var draw = session.retopology, let press = draw.press else { return false }
        draw.press = nil
        session.retopology = draw
        let gap = p - press.start, still = abs(gap.x) < 4 && abs(gap.y) < 4
        switch draw.mode {
        case .relax:
            guard !press.touched.isEmpty else { break }
            var edit = PolyEdit(kind: "relaxOnSurface", select: PolySelector(kind: "index", element: .vertex, indices: press.touched.sorted()))
            edit.count = 10
            editor.applyMeshEdit(edit)
        case .draw where press.edge != nil && !still:
            // Dragging an open edge grows a row from it as far as the pointer reaches on the target.
            let mesh = session.mesh, (a, b) = mesh.edgeVertices(press.edge!)
            guard let reach = landing(p, in: session, view: view) else { break }
            let middle = (mesh.positions[a] + mesh.positions[b]) * 0.5
            let selected = session.element == .edge && session.selection.mask.indices.contains(press.edge!) && session.selection.mask[press.edge!]
            let edit = PolyEdit(kind: "extendLoop", select: selected ? session.selector : PolySelector(kind: "index", element: .edge, indices: [press.edge!]),
                                amount: max(1e-4, length(reach - middle)))
            editor.applyMeshEdit(edit)
        case .draw where press.edge != nil:
            // A click on an open edge fills the loop it belongs to.
            editor.applyMeshEdit(PolyEdit(kind: "fillPatch", select: PolySelector(kind: "index", element: .edge, indices: [press.edge!])))
        case .draw, .strip:
            guard still, let point = landing(p, in: session, view: view) else { break }
            draw.points.append(point)
            session.retopology = draw
            if draw.mode == .draw, draw.points.count == 4 { commitRetopology(session) }
        }
        editor.meshChanged()
        return true
    }

    func retopologyMouseMoved(at p: V2) {
        guard let session = editor.meshEdit, session.retopology != nil else { return }
        session.retopology?.hover = p
        editor.viewport?.refreshGuides()
    }

    /// Return closes what is drawn; Delete takes the last point back; Escape drops the points, then leaves the tool.
    func retopologyKey(_ key: UInt16) -> Bool {
        guard let session = editor.meshSession, let draw = session.retopology else { return false }
        switch key {
        case 36, 76: commitRetopology(session, closing: true)
        case 51:
            if !draw.points.isEmpty {
                session.retopology?.points.removeLast()
                if (session.retopology?.points.count ?? 0) < 2 { session.retopology?.continued = false }
            }
        case 53, 48:
            if draw.points.isEmpty || key == 48 { editor.endRetopologyDraw() }
            else { session.retopology?.points = []; session.retopology?.continued = false }
        default: return false
        }
        editor.meshChanged()
        return true
    }

    /// Four points make a quad and the strip goes on from its last edge; Return makes a triangle
    /// of three points, or a strip of the line drawn so far.
    private func commitRetopology(_ session: MeshEdit, closing: Bool = false) {
        guard let draw = session.retopology else { return }
        let points = draw.points
        switch draw.mode {
        case .draw:
            guard points.count == 4 || closing && points.count == 3 else { return }
            var ordered = points
            // When continuing from the previous quad's last edge, accept either order of the two new clicks
            // so the quad stays untwisted instead of forming a bowtie.
            if ordered.count == 4 && draw.continued && dot(ordered[1] - ordered[0], ordered[3] - ordered[2]) > 0 {
                ordered.swapAt(2, 3)
            }
            var edit = PolyEdit(kind: "drawFace")
            edit.modifier.points = ordered
            let done = editor.applyMeshEdit(edit)
            if done && ordered.count == 4 {
                session.retopology?.points = [ordered[3], ordered[2]]
                session.retopology?.continued = true
            } else if done {
                session.retopology?.points = []
                session.retopology?.continued = false
            }
        case .strip:
            guard closing, points.count >= 2 else { return }
            var edit = PolyEdit(kind: "drawStrip", amount: stripWidth(session, points))
            edit.modifier.points = points
            if editor.applyMeshEdit(edit) { session.retopology?.points = [] }
        case .relax: break
        }
    }

    /// A strip as wide as a tenth of its line, or as the last strip drawn.
    private func stripWidth(_ session: MeshEdit, _ points: [V3]) -> Float {
        if let last = session.edits.last(where: { $0.kind == "drawStrip" })?.amount { return last }
        let line = zip(points, points.dropFirst()).reduce(Float(0)) { $0 + length($1.1 - $1.0) }
        return max(1e-3, line / 10)
    }

    /// The points placed so far, the rubber band to the pointer, the brush and the edge under a press.
    func drawRetopology(_ session: MeshEdit, view: ViewRays) {
        guard let draw = session.retopology else { return }
        let gold = NSColor(srgbRed: 1, green: 0.74, blue: 0.36, alpha: 1), mint = NSColor(srgbRed: 0.35, green: 0.91, blue: 0.78, alpha: 1)
        func cg(_ p: V2) -> CGPoint { CGPoint(x: CGFloat(p.x), y: CGFloat(p.y)) }
        let placed = draw.points.compactMap { screen($0, view: view) }
        if !placed.isEmpty {
            let path = NSBezierPath()
            path.move(to: cg(placed[0]))
            for q in placed.dropFirst() { path.line(to: cg(q)) }
            if let hover = draw.hover, draw.mode != .relax { path.line(to: cg(hover)) }
            if draw.mode == .draw, placed.count == 3 { path.line(to: cg(placed[0])) }
            path.lineWidth = 2
            gold.setStroke()
            path.stroke()
        }
        for q in placed {
            let dot = NSBezierPath(ovalIn: CGRect(x: CGFloat(q.x) - 4, y: CGFloat(q.y) - 4, width: 8, height: 8))
            gold.setFill()
            dot.fill()
        }
        if let press = draw.press, let edge = press.edge {
            let (a, b) = session.mesh.edgeVertices(edge)
            if let qa = screen(session.mesh.positions[a], view: view), let qb = screen(session.mesh.positions[b], view: view) {
                let path = NSBezierPath()
                path.move(to: cg(qa))
                path.line(to: cg(qb))
                if press.now != press.start {
                    let shift = press.now - press.start
                    path.line(to: cg(qb + shift))
                    path.line(to: cg(qa + shift))
                    path.close()
                }
                path.lineWidth = 2.4
                mint.setStroke()
                path.stroke()
            }
        }
        if draw.mode == .relax, let at = draw.press?.now ?? draw.hover {
            let r = CGFloat(RetopologyDraw.brush)
            let ring = NSBezierPath(ovalIn: CGRect(x: CGFloat(at.x) - r, y: CGFloat(at.y) - r, width: 2 * r, height: 2 * r))
            ring.lineWidth = 1.4
            mint.setStroke()
            ring.stroke()
        }
    }
}

extension MeshTool {
    /// Drawing a cage over the shape's retopology target. Every action is one stack entry.
    static let retopology: [MeshTool] = [
        MeshTool("drawFace", "Draw", symbol: PolyEdit.symbols["drawFace"], in: .retopology) { $0.beginRetopologyDraw(.draw) },
        MeshTool("drawStrip", PolyEdit.titles["drawStrip"]!, symbol: PolyEdit.symbols["drawStrip"], in: .retopology) {
            $0.beginRetopologyDraw(.strip)
        },
        .edit("extendLoop", in: .retopology) { edit, session in
            // A row as deep as the selected open edges are long.
            let mesh = session.mesh, edges = mesh.converting(session.selection, to: .edge).indices
            let lengths = edges.map { e -> Float in let (a, b) = mesh.edgeVertices(e); return length(mesh.positions[a] - mesh.positions[b]) }
            edit.amount = max(1e-4, lengths.reduce(0, +) / Float(max(1, lengths.count)))
        },
        .edit("fillPatch", in: .retopology),
        .edit("relaxOnSurface", in: .retopology, whole: true) { edit, _ in edit.count = 10 },
        MeshTool("relaxBrush", RetopologyDraw.Mode.relax.rawValue, symbol: "paintbrush.pointed", in: .retopology) {
            $0.beginRetopologyDraw(.relax)
        },
    ]
}

/// The target a shape's cage is drawn on, its settings, the draw tool's state and the checks.
struct MeshRetopologyPanel: View {
    @ObservedObject var editor: Editor
    let session: MeshEdit

    var body: some View {
        let target = session.recipe.retopology
        GroupPanel("Retopology", "square.grid.3x3.topleft.filled", expanded: target != nil) {
            Picker("Target", selection: Binding(get: { target?.target ?? "" }, set: { name in
                editor.setMeshRetopology { $0 = name.isEmpty ? nil : RetopologyTarget(target: name, offset: $0?.offset, symmetry: $0?.symmetry) }
            })) {
                Text("None").tag("")
                ForEach(editor.retopologyTargets(), id: \.self) { Text($0).tag($0) }
            }.controlSize(.small)
            if let target {
                number("Offset · m", Double(target.offset ?? 0)) { v in
                    editor.setMeshRetopology { $0?.offset = v == 0 ? nil : Float(min(1e6, max(-1e6, v))) }
                }
                Picker("Symmetry", selection: Binding(get: { target.symmetry ?? "" }, set: { axis in
                    editor.setMeshRetopology { $0?.symmetry = axis.isEmpty ? nil : axis }
                })) {
                    Text("None").tag("")
                    ForEach(["x", "y", "z"], id: \.self) { Text($0.uppercased()).tag($0) }
                }.pickerStyle(.segmented).controlSize(.small)
                if let draw = session.retopology {
                    Text(hint(draw)).font(.system(size: 10)).foregroundStyle(Ink.gold).fixedSize(horizontal: false, vertical: true)
                    Button("Stop \(draw.mode.rawValue.lowercased())") { editor.endRetopologyDraw() }.controlSize(.small)
                } else {
                    Text("Every vertex an edit adds or moves lands on \(target.target). Draw places corners with clicks.")
                        .font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                }
                if let report = editor.retopologyReport(session) { checks(report) }
            } else {
                Text("Pick the surface to draw a cage on: a sculpt, mesh, model or other shape.")
                    .font(.system(size: 10)).foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
            }
        }.disabled(session.operation != nil)
    }

    private func hint(_ draw: RetopologyDraw) -> String {
        switch draw.mode {
        case .draw:
            return "\(draw.points.count) of 4 corners. Click the target or an open vertex; the fourth click makes a quad and the next two go on from its last edge. "
                + "Drag an open edge to grow a row, click one to fill its loop. Return makes a triangle, Delete takes a point back, Escape stops."
        case .strip: return "\(draw.points.count) points. Click along the line, then Return makes the strip. Escape stops."
        case .relax: return "Drag over the cage to even out its vertices on the surface. Open edges stay. Escape stops."
        }
    }

    @ViewBuilder private func checks(_ report: RetopologyReport) -> some View {
        let poles = report.poleCounts.map { "\($0.count) × \($0.valence)" }.joined(separator: ", ")
        VStack(alignment: .leading, spacing: 3) {
            Label(report.allQuads ? "All \(report.quads) faces are quads" : "\(report.faces - report.quads) of \(report.faces) faces are not quads",
                  systemImage: report.allQuads ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(report.allQuads ? Ink.mint : Ink.gold)
            Text(poles.isEmpty ? "No poles" : "Poles (count × edges): \(poles)").foregroundStyle(Ink.muted)
            if let distance = report.distance {
                Text(String(format: "Farthest from the target %.3g m", distance)).foregroundStyle(Ink.muted)
            }
            if let flipped = report.flippedCount, flipped > 0 {
                Label("\(flipped) faces point into the target", systemImage: "exclamationmark.triangle").foregroundStyle(Ink.gold)
            }
            if report.symmetric == false { Label("The two halves differ", systemImage: "exclamationmark.triangle").foregroundStyle(Ink.gold) }
        }.font(.system(size: 10))
    }
}
#endif
