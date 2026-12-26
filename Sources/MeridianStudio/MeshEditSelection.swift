#if os(macOS)
import Foundation
import Meridian

extension MeshEdit {
    /// The selection after a click, box or lasso returned `indices`. A region adds with Shift
    /// and removes with Command; a single element follows the object selection's rules.
    func picking(_ indices: [Int], mode: SelectMode, region: Bool = false) -> (PolySelection, Int?) {
        let size = mesh.count(of: element)
        var mask = mode == .replace ? [Bool](repeating: false, count: size) : selection.mask
        var lead = mode == .replace ? nil : active
        for i in indices where i >= 0 && i < size {
            switch mode {
            case .replace:
                mask[i] = true
                lead = region ? nil : i
            case .extend:
                if region { mask[i] = true }
                else if !mask[i] { mask[i] = true; lead = i }
                else if lead == i { mask[i] = false; lead = nil }
                else { lead = i }
            case .toggle:
                mask[i] = region ? false : !mask[i]
                if !mask[i], lead == i { lead = nil }
            }
        }
        return (PolySelection(element, mask), lead)
    }

    /// The current selection as the core addresses it in this mesh.
    var current: PolySelector { PolySelector(kind: "index", element: element, indices: selection.indices) }

    /// Faces of the quad strip an edge's ring crosses: what a face loop means.
    func strip(through ring: PolySelection) -> PolySelection {
        PolySelection(.face, (0..<mesh.faceCount).map { f in
            mesh.face(f).reduce(0) { $0 + (ring.mask[mesh.edges[$1]] ? 1 : 0) } >= 2
        })
    }

    /// The edge of a face or vertex closest to a point in the mesh's space, for loops picked off them.
    func edge(of index: Int, near point: V3) -> Int? {
        let candidates: [Int] = switch element {
        case .edge: [index]
        case .face: mesh.face(index).map { mesh.edges[$0] }
        case .vertex: mesh.vertexEdges(index)
        }
        return candidates.min { mesh.distance(point, toEdge: $0) < mesh.distance(point, toEdge: $1) }
    }
}

extension Editor {
    /// 1, 2 and 3: change element kind, carrying the selection across as the core converts it.
    func setMeshElement(_ element: PolyElement) {
        guard let session = meshSession, session.operation == nil, session.element != element else { return }
        for target in session.targets {
            let converted = target.mesh.converting(target.selection, to: element)
            target.element = element
            target.select(converted, at: token)
        }
        meshChanged()
    }

    func meshSelect(_ indices: [Int], mode: SelectMode, region: Bool = false) {
        guard let session = meshSession, session.operation == nil else { return }
        let (next, lead) = session.picking(indices, mode: mode, region: region)
        if mode == .replace {
            for peer in session.peers { peer.select(PolySelection(peer.element, []), at: token) }
        }
        session.select(next, active: lead, at: token)
        meshChanged()
    }

    /// Resolve one of the core's selectors on the shown mesh and select what it finds.
    @discardableResult func meshSelect(_ selector: PolySelector, mode: SelectMode = .replace) -> Bool {
        guard let session = meshSession, session.operation == nil else { return false }
        do {
            let found = try session.mesh.select(PolySelector(kind: "union", element: session.element, of: [selector]))
            if mode == .replace {
                for peer in session.peers { peer.select(PolySelection(peer.element, []), at: token) }
            }
            meshCombine(found, mode: mode, in: session)
            return true
        } catch {
            report(error)
            return false
        }
    }

    private func meshCombine(_ found: PolySelection, mode: SelectMode, in session: MeshEdit) {
        var mask = found.mask
        if mode != .replace {
            for i in mask.indices { mask[i] = mode == .extend ? mask[i] || session.selection.mask[i] : session.selection.mask[i] && !mask[i] }
        }
        session.select(PolySelection(session.element, mask), active: mode == .replace ? nil : session.active, at: token)
        meshChanged()
    }

    func meshSelectAll() {
        guard let session = meshSession, session.operation == nil else { return }
        for target in session.targets {
            target.select(PolySelection(target.element, [Bool](repeating: true, count: target.mesh.count(of: target.element))), at: token)
        }
        meshChanged()
    }
    func meshSelectNone() { meshSelect([], mode: .replace) }
    func meshInvertSelection() {
        guard let session = meshSession, session.operation == nil else { return }
        for target in session.targets {
            let inverted = PolySelection(target.element, target.selection.mask.map { !$0 })
            target.select(inverted, at: token)
        }
        meshChanged()
    }
    func meshGrow() { if let session = meshSession { meshSelect(PolySelector(kind: "grow", of: [session.current])) } }
    func meshShrink() { if let session = meshSession { meshSelect(PolySelector(kind: "shrink", of: [session.current])) } }

    /// Everything connected to the selection, or to the element under the pointer when nothing is selected.
    func meshSelectLinked() {
        guard let session = meshSession else { return }
        let seed = session.selection.isEmpty ? session.hover.map { [$0] } ?? [] : session.selection.indices
        guard !seed.isEmpty else { return }
        meshSelect(PolySelector(kind: "linked", of: [PolySelector(kind: "index", element: session.element, indices: seed)]))
    }

    /// Edge loops or rings through the selection.
    func meshSelectLoops(ring: Bool = false) {
        guard let session = meshSession, !session.selection.isEmpty else { return }
        meshChain(from: session.current, ring: ring, mode: .replace, in: session)
    }

    /// Alt-click: the loop (or ring) through one edge. In face mode both give the strip of faces.
    func meshSelectLoop(through edge: Int, ring: Bool, mode: SelectMode) {
        guard let session = meshSession, session.operation == nil, edge < session.mesh.edgeCount else { return }
        meshChain(from: PolySelector(kind: "index", element: .edge, indices: [edge]), ring: ring, mode: mode, in: session)
    }

    private func meshChain(from seed: PolySelector, ring: Bool, mode: SelectMode, in session: MeshEdit) {
        do {
            let mesh = session.mesh
            if session.element == .face {
                let crossing = try mesh.select(PolySelector(kind: seed.element == .edge ? "ring" : "loop", element: .edge, of: [seed]))
                meshCombine(seed.element == .edge ? session.strip(through: crossing) : mesh.converting(crossing, to: .face), mode: mode, in: session)
            } else {
                let chain = try mesh.select(PolySelector(kind: ring ? "ring" : "loop", element: .edge, of: [seed]))
                meshCombine(mesh.converting(chain, to: session.element), mode: mode, in: session)
            }
        } catch { report(error) }
    }

    /// Faces in the active face's plane, part or direction; edges that are sharp or open.
    func meshSelectSimilar(_ kind: String) {
        guard let session = meshSession else { return }
        let mesh = session.mesh
        let face = session.element == .face ? session.active ?? session.selection.indices.first : nil
        switch kind {
        case "sharp", "boundary": meshSelect(PolySelector(kind: kind))
        case "coplanar" where !session.selection.isEmpty: meshSelect(PolySelector(kind: "coplanar", of: [session.current]))
        case "part": if let face { meshSelect(PolySelector(kind: "part", part: mesh.parts[face])) }
        case "normal": if let face { meshSelect(.faces(facing: mesh.faceNormal(face), within: 0.05)) }
        default: message = "Select a face first."
        }
    }
}
#endif
