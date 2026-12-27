#if os(macOS)
import Foundation
import Meridian

/// Which keys and pen end go with a pointer event in sculpt mode.
struct SculptKeys: OptionSet {
    let rawValue: Int
    static let shift = SculptKeys(rawValue: 1)
    static let command = SculptKeys(rawValue: 2)
    static let option = SculptKeys(rawValue: 4)
    static let control = SculptKeys(rawValue: 8)
    /// The pen is turned round: its eraser end is on the tablet.
    static let eraser = SculptKeys(rawValue: 16)
}

/// A stroke being drawn with the pointer. `session` holds the stroke the
/// engine has taken so far; the rest is how pointer positions become samples.
struct SculptPointerStroke {
    /// The stroke with no samples: brush, settings and symmetry as the press found them.
    let template: SculptStroke
    let method: SculptStrokeMethod
    /// Where the button went down, in pixels.
    let start: V2
    /// The first sample, on the surface under the press.
    let first: BrushSample
    /// A plane facing the eye through the first sample, in the object's space,
    /// for brushes that pull the surface off itself.
    let plane: (point: V3, normal: V3)
    /// Where the steady method's brush is, in pixels.
    var tip: V2
    /// The newest sample taken, for the line method's end and the brush ring.
    var last: BrushSample
    /// Pixels the steady brush trails by.
    let trail: Float
}

/// What the pointer is doing in sculpt mode besides a stroke.
enum SculptGesture {
    /// F held: the radius or the strength follows the pointer from where it was.
    case adjust(strength: Bool, from: V2, value: Float)
    case box(start: V2, end: V2, erase: Bool)
    case lasso([V2], erase: Bool)
    case gradientMask(start: V2, end: V2, startPoint: V3, erase: Bool)
    case trimBox(start: V2, end: V2, keep: Bool)
    case trimLasso([V2], keep: Bool)
    /// A drag on a transform handle: which one, where it started, and the transform it makes so far.
    case gizmo(SculptHandle, from: V2, transform: SculptTransform?)
    /// A drag on the Form tool's handle.
    case formGizmo(SculptHandle, from: V2, start: SculptFormDraft)
    /// Dragging a landmark along the surface.
    case landmark(name: String, original: SculptLandmark, current: SculptLandmark)
}

/// The transform handles: an arrow for each axis, the ring that turns about the view and the square that sizes.
enum SculptHandle: Equatable {
    case move(Int), turn, scale
}

/// What sculpt mode draws and works on between frames: the surface on show,
/// the live mesh made from it, the stroke under way and the pointer. It is
/// kept off the published state so that a dab does not redraw the panels.
@MainActor final class SculptBench {
    let entity: String
    let name: String
    /// The surface the live mesh shows: the scene's, or a stroke's or a preview's while one runs.
    private(set) var shown: Sculpt
    private(set) var live: LiveMesh
    /// Per-part live meshes when a sculpt carries multiple materials (each shares
    /// `live`'s vertex numbering with other parts' triangles collapsed).
    private(set) var partLives: [Int: LiveMesh] = [:]
    let splitParts: Bool
    /// Face groups that are neither drawn nor touched.
    private(set) var hidden: Set<Int32>
    private(set) var tints: (mask: Bool, groups: Bool)

    var session: SculptSession?
    var stroke: SculptPointerStroke?
    var gesture: SculptGesture?
    /// The surface a filter or transform preview started from, while one shows.
    var preview: Sculpt?
    var detailRecovery: MultiresRecovery?
    /// The pointer in pixels and the surface point under it, in the object's space.
    var cursor: V2?
    var hover: (point: V3, normal: V3)?
    /// Where the last stroke ended, in the object's space: the orbit turns about it.
    var lastPoint: V3?
    /// The pen's eraser end is toward the tablet.
    var eraser = false
    /// Face group numbers and the unmasked middle, kept until the surface changes.
    var keptGroups: (surface: String, numbers: [Int32])?
    var keptCenter: (surface: String, center: V3)?
    var formGhost: SculptFormGhost?
    var hoveredLandmark: String?
    var probe: SculptProbe?
    var measures: [SculptMeasurePoint] = []
    var comparison: SculptComparisonOverlay?

    init(entity: String, name: String, sculpt: Sculpt, hidden: Set<Int32> = [], mask: Bool = true, groups: Bool = false,
         splitParts: Bool = false) throws {
        self.entity = entity
        self.name = name
        self.splitParts = splitParts
        shown = sculpt
        live = try LiveMesh(sculpt.mesh())
        self.hidden = []
        tints = (false, false)
        try rebuildPartLives()
        try setTints(mask: mask, groups: groups)
        try hide(hidden)
    }

    private func rebuildPartLives() throws {
        guard splitParts else { partLives = [:]; return }
        let parts = shown.partIndices
        guard parts.count > 1 else { partLives = [:]; return }
        let base = shown.mesh()
        var next: [Int: LiveMesh] = [:]
        for p in parts {
            var mesh = try LiveMesh(base)
            let all = 0..<mesh.triangleCount
            let tris = shown.meshTriangles(all, hiding: hidden, onlyPart: p)
            try mesh.updateTriangles([all], with: tris.indices, polygonEdges: tris.polygonEdges)
            next[p] = mesh
        }
        partLives = next
    }

    /// Bring the live mesh to `next`: only the pages that differ when it has
    /// the same vertices and faces as the surface on show, else all of it.
    func show(_ next: Sculpt) throws {
        if let update = next.update(since: shown) {
            guard !update.isEmpty else { shown = next; return }
            try refresh(update, in: next)
            return
        }
        live = try LiveMesh(next.mesh())
        shown = next
        let paint = tints
        tints = (false, false)
        let hiding = hidden
        hidden = []
        try rebuildPartLives()
        try setTints(mask: paint.mask, groups: paint.groups)
        try hide(hiding)
    }

    /// Bring the live mesh up to date with what one engine call changed.
    func refresh(_ update: SculptUpdate, in next: Sculpt) throws {
        if !shown.sharesDynamicLineage(with: next) {
            try show(next)
            return
        }
        shown = next
        let nextV = next.isDynamicTopology ? next.vertexSlotCount : live.vertexCount
        let nextT = next.isDynamicTopology ? next.faceSlotCount : live.triangleCount
        let grew = nextV > live.vertexCount || nextT > live.triangleCount
        let shrunk = nextV < live.vertexCount || nextT < live.triangleCount
        if next.isDynamicTopology && grew {
            try live.resize(vertices: max(live.vertexCount, nextV), triangles: max(live.triangleCount, nextT))
            for p in partLives.keys.sorted() {
                if var pm = partLives[p] {
                    try pm.resize(vertices: max(pm.vertexCount, nextV), triangles: max(pm.triangleCount, nextT))
                    partLives[p] = pm
                }
            }
        }
        if !update.vertexPages.isEmpty {
            let ranges = update.meshRanges(in: next)
            var vertices: [Vertex] = []
            vertices.reserveCapacity(ranges.reduce(0) { $0 + $1.count })
            for range in ranges { vertices += next.meshVertices(range) }
            try live.update(ranges, with: vertices)
            for p in partLives.keys.sorted() { try partLives[p]?.update(ranges, with: vertices) }
        }
        if tints.mask || tints.groups {
            let ranges = update.paintRanges(in: next)
            let colors = paint(ranges)
            try live.tint(ranges, with: colors)
            for p in partLives.keys.sorted() { try partLives[p]?.tint(ranges, with: colors) }
        }
        let needsTriangles = (update.topologyChanged && !update.trianglePages.isEmpty)
            || (!hidden.isEmpty && (!update.facePages.isEmpty || !update.trianglePages.isEmpty))
        if needsTriangles {
            let ranges = update.triangleRanges(in: next)
            var indices: [UInt32] = [], edges: [UInt8] = []
            for range in ranges {
                let part = next.meshTriangles(range, hiding: hidden)
                indices += part.indices
                edges += part.polygonEdges
            }
            try live.updateTriangles(ranges, with: indices, polygonEdges: edges)
            for p in partLives.keys.sorted() {
                var pIndices: [UInt32] = [], pEdges: [UInt8] = []
                for range in ranges {
                    let part = next.meshTriangles(range, hiding: hidden, onlyPart: p)
                    pIndices += part.indices
                    pEdges += part.polygonEdges
                }
                try partLives[p]?.updateTriangles(ranges, with: pIndices, polygonEdges: pEdges)
            }
        }
        if next.isDynamicTopology && shrunk {
            try live.resize(vertices: nextV, triangles: nextT)
            for p in partLives.keys.sorted() { try partLives[p]?.resize(vertices: nextV, triangles: nextT) }
        }
    }

    /// Show or stop showing the mask and the face groups as colour over the surface.
    func setTints(mask: Bool, groups: Bool) throws {
        guard tints != (mask, groups) else { return }
        tints = (mask, groups)
        guard mask || groups else {
            live.clearTints()
            for p in partLives.keys.sorted() { partLives[p]?.clearTints() }
            return
        }
        let all = 0..<live.vertexCount
        let colors = paint([all])
        try live.tint([all], with: colors)
        for p in partLives.keys.sorted() { try partLives[p]?.tint([all], with: colors) }
    }

    /// Hide exactly the faces of `groups`.
    func hide(_ groups: Set<Int32>) throws {
        guard groups != hidden else { return }
        hidden = groups
        let all = 0..<live.triangleCount
        let triangles = shown.meshTriangles(all, hiding: groups)
        try live.updateTriangles([all], with: triangles.indices, polygonEdges: triangles.polygonEdges)
        for p in partLives.keys.sorted() {
            let pTris = shown.meshTriangles(all, hiding: groups, onlyPart: p)
            try partLives[p]?.updateTriangles([all], with: pTris.indices, polygonEdges: pTris.polygonEdges)
        }
    }

    /// A stroke has ended: slow work catches up with the surface.
    func settle() {
        live.settle()
        for p in partLives.keys.sorted() { partLives[p]?.settle() }
    }

    /// The tint of each vertex of `ranges`: its face group's colour, darkened where it is masked.
    private func paint(_ ranges: [Range<Int>]) -> [VertexTint] {
        var result: [VertexTint] = []
        result.reserveCapacity(ranges.reduce(0) { $0 + $1.count })
        let showMask = tints.mask, showGroups = tints.groups
        for range in ranges {
            let paint = shown.meshPaint(range)
            for i in 0..<range.count {
                let mask = showMask ? paint.masks[i] : 0, group = showGroups ? paint.groups[i] : 0
                result.append(Self.tint(mask: mask, group: group))
            }
        }
        return result
    }

    /// A group's colour under a mask's shade, as one tint: the mask darkens
    /// what the group colour leaves of the surface and the colour itself.
    static func tint(mask: Float, group: Int32) -> VertexTint {
        let shade = VertexTint.mask(mask)
        guard group > 0 else { return shade }
        let colour = VertexTint.group(Int(group))
        let s = Float(colour.strength) / 255, m = Float(shade.strength) / 255
        let strength = s + (1 - s) * m
        guard strength > 0 else { return .none }
        let keep = s * (1 - m) / strength
        let rgb = V3(Float(colour.red), Float(colour.green), Float(colour.blue)) / 255 * keep
        return VertexTint(color: rgb, strength: strength)
    }

    /// The first face along a ray that is not hidden, in the object's space.
    func hit(from origin: V3, direction: V3, frontOnly: Bool = false) -> Sculpt.Hit? {
        shown.raycast(from: origin, direction: direction, frontOnly: frontOnly, hiding: hidden)
    }
}
#endif
