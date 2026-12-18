import Foundation

/// Events emitted by a dynamic topology remesh pass so callers (such as `SculptSession`'s
/// per-stroke depth accumulator) stay aligned with newly created, reused and removed vertices.
struct SculptTopologyEvents {
    enum Op {
        case split(vertex: Int32, a: Int32, b: Int32)
        case collapse(kept: Int32, dropped: Int32, weight: Float)
    }
    var ops: [Op] = []
    var update = SculptUpdate()
    var anyTopologyChange = false
}

/// Scratch workspace reused across dabs of a dynamic topology stroke to avoid heap churn.
/// Backed by `SculptArray` so `SculptDynamicRemesher` can hold raw pointers without dynamic exclusivity checks.
final class SculptDynamicScratch {
    var faceTick = SculptArray<UInt32>(count: 1, 0)
    var facePageTick = SculptArray<UInt32>(count: 1, 0)
    var splitFaceTick = SculptArray<UInt32>(count: 1, 0)
    var flipFaceTick = SculptArray<UInt32>(count: 1, 0)
    var vertexTick = SculptArray<UInt32>(count: 1, 0)
    var touchedVertexTick = SculptArray<UInt32>(count: 1, 0)
    var dirtyVertexTick = SculptArray<UInt32>(count: 1, 0)
    var dirtyFaceTick = SculptArray<UInt32>(count: 1, 0)
    var ownedVTick = SculptArray<UInt32>(count: 1, 0)
    var ownedFTick = SculptArray<UInt32>(count: 1, 0)
    var tick: UInt32 = 1

    /// Open-addressed hash table for building local mirror-partner lookups.
    var hashKeys: [SIMD3<Int64>] = []
    var hashHead: [Int32] = []
    var hashNext: [Int32] = []
    var hashVert: [Int32] = []

    /// Active append page per symmetry copy so new geometry stays spatially grouped.
    var activeVPage: [Int] = []
    var activeFPage: [Int] = []

    func clearTicks() {
        faceTick.base.update(repeating: 0, count: faceTick.count)
        facePageTick.base.update(repeating: 0, count: facePageTick.count)
        splitFaceTick.base.update(repeating: 0, count: splitFaceTick.count)
        flipFaceTick.base.update(repeating: 0, count: flipFaceTick.count)
        vertexTick.base.update(repeating: 0, count: vertexTick.count)
        touchedVertexTick.base.update(repeating: 0, count: touchedVertexTick.count)
        dirtyVertexTick.base.update(repeating: 0, count: dirtyVertexTick.count)
        dirtyFaceTick.base.update(repeating: 0, count: dirtyFaceTick.count)
        ownedVTick.base.update(repeating: 0, count: ownedVTick.count)
        ownedFTick.base.update(repeating: 0, count: ownedFTick.count)
        tick = 1
    }

    private static func grow(_ arr: inout SculptArray<UInt32>, to needed: Int) {
        let cap = max(needed, arr.count * 2)
        let next = SculptArray<UInt32>(count: cap, 0)
        next.base.update(from: arr.base, count: arr.count)
        arr = next
    }

    func ensure(vertices n: Int, faces m: Int) {
        let vn = max(1, n), fm = max(1, m)
        let vp = max(1, (vn + 255) >> 8), fp = max(1, (fm + 255) >> 8)
        if vertexTick.count < vn {
            Self.grow(&vertexTick, to: vn)
            Self.grow(&touchedVertexTick, to: vn)
        }
        if faceTick.count < fm {
            Self.grow(&faceTick, to: fm)
            Self.grow(&splitFaceTick, to: fm)
            Self.grow(&flipFaceTick, to: fm)
        }
        if dirtyVertexTick.count < vp {
            Self.grow(&dirtyVertexTick, to: vp)
            Self.grow(&ownedVTick, to: vp)
        }
        if dirtyFaceTick.count < fp {
            Self.grow(&dirtyFaceTick, to: fp)
            Self.grow(&ownedFTick, to: fp)
            Self.grow(&facePageTick, to: fp)
        }
    }
}

/// Sphere region (or capsule end pair for dragging brushes) in object space, plus constraints.
struct SculptRemeshRegion {
    var spheres: [(center: V3, radius: Float, normal: V3)]
    /// Target edge length in metres (edges longer than this are split).
    var detailSize: Float
    /// Edges shorter than this are collapsed.
    var collapseSize: Float
    var mode: SculptDetail.Mode
    var symmetry: BrushSymmetry
    var openGroups: [Bool]?
    var homeGroups: [Int32]?
    var holdBorders: Bool
    var frontOnly: Bool
    var maxRounds: Int
    /// Maximum edge-flip passes run after splits and collapses.
    var flipPasses: Int = 2
    /// Whether to track per-vertex split/collapse events (only needed when accumulating depth).
    var recordEvents: Bool
    /// When set, only edges touching a face whose group is in this set are modified (used by trim cap refinement).
    var onlyGroup: Int32?
}

/// Performs deterministic, manifold-preserving edge splits, collapses and flips directly on a
/// `SculptDynamic` surface, touching and COW-copying only affected pages.
struct SculptDynamicRemesher {
    private var d: SculptDynamic
    private var vertices: SculptPages<V4>
    private var normals: SculptPages<V3>
    private var groups: SculptPages<Int32>
    private var base: SculptPages<V4>
    private let hasParts: Bool
    private let hasBase: Bool
    private let scratch: SculptDynamicScratch
    private var facePtr: UnsafeMutablePointer<UInt32>
    private var facePagePtr: UnsafeMutablePointer<UInt32>
    private var splitFPtr: UnsafeMutablePointer<UInt32>
    private var flipFPtr: UnsafeMutablePointer<UInt32>
    private var vertPtr: UnsafeMutablePointer<UInt32>
    private var touchedVPtr: UnsafeMutablePointer<UInt32>
    private var dirtyVPtr: UnsafeMutablePointer<UInt32>
    private var dirtyFPtr: UnsafeMutablePointer<UInt32>
    private var ownedVPtr: UnsafeMutablePointer<UInt32>
    private var ownedFPtr: UnsafeMutablePointer<UInt32>
    private var vertCap: Int
    private var faceCap: Int
    private var activeVPage: [Int]
    private var activeFPage: [Int]
    private var tick: UInt32
    private let region: SculptRemeshRegion
    private let mirrorAxes: [Int]
    private let copies: [BrushSymmetry.Copy]
    private let pivot: V3
    private let useMirrorOrbits: Bool

    private var ownTag: UInt32
    private var dirtyVTag: UInt32
    private var dirtyFTag: UInt32
    private var dirtyVPages: [Int] = []
    private var dirtyFPages: [Int] = []
    private var newVPages: [Int] = []
    private var newFPages: [Int] = []
    private var touchedVertices: [Int32] = []
    private var touchedVTag: UInt32
    private var modFaces: [Int] = []
    private var modFaceTag: UInt32 = 0
    private var dirtyFlipFaces: [Int] = []
    private var dirtyFlipTag: UInt32
    private var hasDeadVerts: Bool
    private var hasDeadFaces: Bool
    private let hasGroupFilter: Bool
    private let detailSq: Double
    private let detailSqF: Float
    private let collapseSq: Double
    private let collapseSqF: Float
    private var events = SculptTopologyEvents()
    private var anyTopologyChange = false
    private let areaEps: Double

    /// Local symmetry partner map: for vertices in the region, `localSlot[v]` gives row `r`
    /// (0-based, `-1` if absent), and `partners[r * K + c]` is the partner vertex under copy `c` (`-1` if none).
    private var localSlot: [Int32: Int] = [:]
    private var partners: [Int32] = []

    /// Mini undo log used only for atomic rollback of rare shared-vertex mirror collapse orbits.
    private enum UndoOp {
        case face(Int, SculptTri)
        case twin(Int, SculptTri)
        case corner(Int, Int32)
        case vertex(Int, V4)
        case base(Int, V4)
        case vLive(Int, UInt16)
        case fLive(Int, UInt16)
        case counts(Int, Int)
    }
    private var recording = false
    private var undoLog: [UndoOp] = []

    static func remesh(_ sculpt: inout Sculpt, region: SculptRemeshRegion, scratch: SculptDynamicScratch) throws -> SculptTopologyEvents {
        guard let dyn = sculpt.dynamic else { return SculptTopologyEvents() }
        // Take temporary unique ownership of storage out of `sculpt` while editing so COW stays at refcount 1
        // on pages that were already exclusively owned by `sculpt`.
        let empty = SculptDynamic.emptyPlaceholder()
        let v = sculpt.vertices, n = sculpt.normals, g = sculpt.groups, b = sculpt.base
        let hasBase = sculpt.storesBase
        sculpt.dynamic = empty
        sculpt.vertices = SculptPages(count: 0, repeating: .zero)
        sculpt.normals = SculptPages(count: 0, repeating: .zero)
        sculpt.groups = SculptPages(count: 0, repeating: 0)
        sculpt.base = SculptPages(count: 0, repeating: .zero)
        var editor = SculptDynamicRemesher(d: dyn, vertices: v, normals: n, groups: g, base: b,
                                           hasBase: hasBase, scratch: scratch, region: region)
        do {
            try editor.run()
            editor.finalize(&sculpt)
            return editor.events
        } catch {
            // Restore the untouched/current state cleanly; caller keeps its pre-edit snapshot on throw.
            scratch.tick = editor.tick
            sculpt.dynamic = editor.d
            sculpt.vertices = editor.vertices
            sculpt.normals = editor.normals
            sculpt.groups = editor.groups
            sculpt.base = editor.base
            throw error
        }
    }

    private init(d: SculptDynamic, vertices: SculptPages<V4>, normals: SculptPages<V3>,
                 groups: SculptPages<Int32>, base: SculptPages<V4>, hasBase: Bool,
                 scratch: SculptDynamicScratch, region: SculptRemeshRegion) {
        self.d = d
        self.vertices = vertices
        self.normals = normals
        self.groups = groups
        self.base = hasBase ? base : SculptPages(count: 0, repeating: .zero)
        self.hasParts = d.parts.count > 0
        self.hasBase = hasBase
        self.scratch = scratch
        self.region = region
        self.mirrorAxes = ["x", "y", "z"].enumerated().filter { region.symmetry.mirror.contains($0.element) }.map(\.offset)
        self.copies = region.symmetry.copies
        self.pivot = region.symmetry.pivot
        self.useMirrorOrbits = !mirrorAxes.isEmpty && region.symmetry.radial == 1
        scratch.ensure(vertices: d.vertexSlotCount + 256, faces: d.faceSlotCount + 512)
        if scratch.tick > UInt32.max - 1_000_000 { scratch.clearTicks() }
        self.facePtr = scratch.faceTick.base
        self.facePagePtr = scratch.facePageTick.base
        self.splitFPtr = scratch.splitFaceTick.base
        self.flipFPtr = scratch.flipFaceTick.base
        self.vertPtr = scratch.vertexTick.base
        self.touchedVPtr = scratch.touchedVertexTick.base
        self.dirtyVPtr = scratch.dirtyVertexTick.base
        self.dirtyFPtr = scratch.dirtyFaceTick.base
        self.ownedVPtr = scratch.ownedVTick.base
        self.ownedFPtr = scratch.ownedFTick.base
        self.vertCap = scratch.vertexTick.count
        self.faceCap = scratch.faceTick.count
        if scratch.activeVPage.count != copies.count { scratch.activeVPage = [Int](repeating: -1, count: copies.count) }
        if scratch.activeFPage.count != copies.count { scratch.activeFPage = [Int](repeating: -1, count: copies.count) }
        self.activeVPage = scratch.activeVPage
        self.activeFPage = scratch.activeFPage
        var t = scratch.tick
        t &+= 1; self.ownTag = t
        t &+= 1; self.dirtyVTag = t
        t &+= 1; self.dirtyFTag = t
        t &+= 1; self.touchedVTag = t
        t &+= 1; self.dirtyFlipTag = t
        self.tick = t
        self.hasDeadVerts = d.liveVertexCount < d.vertexSlotCount
        self.hasDeadFaces = d.liveFaceCount < d.faceSlotCount
        self.hasGroupFilter = region.openGroups != nil || region.homeGroups != nil || region.onlyGroup != nil
        self.detailSq = Double(region.detailSize) * Double(region.detailSize)
        self.detailSqF = region.detailSize * region.detailSize
        self.collapseSq = Double(region.collapseSize) * Double(region.collapseSize)
        self.collapseSqF = region.collapseSize * region.collapseSize
        let ref = max(Double(region.detailSize), Double(d.edgeLength), 1e-6)
        self.areaEps = max(1e-24, ref * ref * ref * ref * 1e-16)
    }

    @inline(__always) private mutating func nextTick() -> UInt32 {
        tick &+= 1
        if tick == 0 { tick = wrapTick() }
        return tick
    }

    @inline(never) private mutating func wrapTick() -> UInt32 {
        scratch.clearTicks()
        return scratch.tick
    }

    @inline(never) private mutating func growScratch(vertices n: Int, faces m: Int) {
        scratch.ensure(vertices: n, faces: m)
        facePtr = scratch.faceTick.base
        facePagePtr = scratch.facePageTick.base
        splitFPtr = scratch.splitFaceTick.base
        flipFPtr = scratch.flipFaceTick.base
        vertPtr = scratch.vertexTick.base
        touchedVPtr = scratch.touchedVertexTick.base
        dirtyVPtr = scratch.dirtyVertexTick.base
        dirtyFPtr = scratch.dirtyFaceTick.base
        ownedVPtr = scratch.ownedVTick.base
        ownedFPtr = scratch.ownedFTick.base
        vertCap = scratch.vertexTick.count
        faceCap = scratch.faceTick.count
    }

    // MARK: Page ownership & dirty tracking

    @inline(__always) private mutating func ownV(_ p: Int) {
        if ownedVPtr[p] != ownTag { ownVSlow(p) }
    }

    @inline(never) private mutating func ownVSlow(_ p: Int) {
        ownedVPtr[p] = ownTag
        vertices.own(p)
        normals.own(p)
        d.vertexCorner.own(p)
        if hasBase { base.own(p) }
        d.vertexLive.own(p >> 8)
        markDirtyV(p)
    }

    @inline(__always) private mutating func ownF(_ p: Int) {
        if ownedFPtr[p] != ownTag { ownFSlow(p) }
    }

    @inline(never) private mutating func ownFSlow(_ p: Int) {
        ownedFPtr[p] = ownTag
        d.faces.own(p)
        d.twins.own(p)
        groups.own(p)
        if hasParts { d.parts.own(p) }
        d.triangleLive.own(p >> 8)
        markDirtyF(p)
    }

    @inline(__always) private mutating func markDirtyV(_ p: Int) {
        if dirtyVPtr[p] != dirtyVTag {
            dirtyVPtr[p] = dirtyVTag
            dirtyVPages.append(p)
        }
    }

    @inline(__always) private mutating func markDirtyF(_ p: Int) {
        if dirtyFPtr[p] != dirtyFTag {
            dirtyFPtr[p] = dirtyFTag
            dirtyFPages.append(p)
        }
    }

    @inline(__always) private mutating func markTouched(_ v: Int32) {
        let i = Int(v)
        if i < vertCap, touchedVPtr[i] != touchedVTag {
            touchedVPtr[i] = touchedVTag
            touchedVertices.append(v)
        }
    }

    @inline(__always) private mutating func markModFace(_ f: Int) {
        if modFaceTag != 0, f < faceCap, splitFPtr[f] != modFaceTag {
            splitFPtr[f] = modFaceTag
            modFaces.append(f)
        }
    }

    @inline(__always) private mutating func markFlipFace(_ f: Int) {
        if f < faceCap, flipFPtr[f] != dirtyFlipTag {
            flipFPtr[f] = dirtyFlipTag
            dirtyFlipFaces.append(f)
        }
    }

    // Raw fast accessors (callers must call ownV/ownF before writing).
    @inline(__always) private func pos(_ v: Int32) -> V3 { vertices.table[Int(v) >> 8][Int(v) & 255].xyz }
    @inline(__always) private func vert(_ v: Int32) -> V4 { vertices.table[Int(v) >> 8][Int(v) & 255] }
    @inline(__always) private func corner(_ v: Int32) -> Int32 { d.vertexCorner.table[Int(v) >> 8][Int(v) & 255] }
    @inline(__always) private func tri(_ f: Int) -> SculptTri { d.faces.table[f >> 8][f & 255] }
    @inline(__always) private func twinTri(_ f: Int) -> SculptTri { d.twins.table[f >> 8][f & 255] }
    @inline(__always) private func twin(_ h: Int32) -> Int32 {
        let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
        return d.twins.table[f >> 8][f & 255][k]
    }
    @inline(__always) private func origin(_ h: Int32) -> Int32 {
        let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
        return d.faces.table[f >> 8][f & 255][k]
    }
    @inline(__always) private func target(_ h: Int32) -> Int32 { origin(SculptDynamic.next(h)) }
    @inline(__always) private func opposite(_ h: Int32) -> Int32 { origin(SculptDynamic.prev(h)) }
    @inline(__always) private func group(_ f: Int) -> Int32 { groups.table[f >> 8][f & 255] }
    @inline(__always) private func part(_ f: Int) -> UInt16 { hasParts ? d.parts.table[f >> 8][f & 255] : 0 }
    @inline(__always) private func isBorder(_ v: Int32) -> Bool {
        let c = corner(v)
        return c >= 0 && twin(c) < 0
    }

    @inline(__always) private mutating func setTri(_ f: Int, _ t: SculptTri) {
        let p = f >> 8
        ownF(p)
        if recording { undoLog.append(.face(f, d.faces.table[p][f & 255])) }
        d.faces.table[p][f & 255] = t
    }

    @inline(__always) private mutating func setTwinTri(_ f: Int, _ t: SculptTri) {
        let p = f >> 8
        ownF(p)
        if recording { undoLog.append(.twin(f, d.twins.table[p][f & 255])) }
        d.twins.table[p][f & 255] = t
    }

    @inline(__always) private mutating func setTwin(_ h: Int32, _ value: Int32) {
        guard h >= 0 else { return }
        let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3), p = f >> 8
        ownF(p)
        if recording { undoLog.append(.twin(f, d.twins.table[p][f & 255])) }
        d.twins.table[p][f & 255][k] = value
    }

    @inline(__always) private mutating func setCorner(_ v: Int32, _ h: Int32) {
        let i = Int(v), p = i >> 8
        ownV(p)
        if recording { undoLog.append(.corner(i, d.vertexCorner.table[p][i & 255])) }
        d.vertexCorner.table[p][i & 255] = h
    }

    @inline(__always) private mutating func setVert(_ v: Int32, _ val: V4) {
        let i = Int(v), p = i >> 8
        ownV(p)
        if recording { undoLog.append(.vertex(i, vertices.table[p][i & 255])) }
        vertices.table[p][i & 255] = val
    }

    @inline(__always) private mutating func setBase(_ v: Int32, _ val: V4) {
        guard hasBase else { return }
        let i = Int(v), p = i >> 8
        ownV(p)
        if recording { undoLog.append(.base(i, base.table[p][i & 255])) }
        base.table[p][i & 255] = val
    }

    private mutating func rollback(to mark: Int) {
        recording = false
        while undoLog.count > mark {
            switch undoLog.removeLast() {
            case .face(let f, let t): d.faces.table[f >> 8][f & 255] = t
            case .twin(let f, let t): d.twins.table[f >> 8][f & 255] = t
            case .corner(let i, let h): d.vertexCorner.table[i >> 8][i & 255] = h
            case .vertex(let i, let v): vertices.table[i >> 8][i & 255] = v
            case .base(let i, let b): if hasBase { base.table[i >> 8][i & 255] = b }
            case .vLive(let p, let c): d.vertexLive.table[p >> 8][p & 255] = c
            case .fLive(let p, let c): d.triangleLive.table[p >> 8][p & 255] = c
            case .counts(let lv, let lf): d.liveVertexCount = lv; d.liveFaceCount = lf
            }
        }
    }

    // MARK: Spatially local slot allocation

    private mutating func allocVertex(near preferredPage: Int, copy copyIndex: Int, value: V4, baseValue: V4) throws -> Int32 {
        func takeFrom(_ p: Int) -> Int32 {
            let live = d.vertexLive.table[p >> 8][p & 255]
            let r = d.vertexCorner.range(p)
            guard Int(live) < r.count else { return -1 }
            let ct = d.vertexCorner.table[p]
            for i in 0..<r.count where ct[i] < 0 {
                let v = (p << 8) + i
                ownV(p)
                vertices.table[p][i] = value
                normals.table[p][i] = V3(0, 1, 0)
                if hasBase { base.table[p][i] = baseValue }
                d.vertexLive.table[p >> 8][p & 255] = live + 1
                d.liveVertexCount += 1
                if d.liveVertexCount == d.vertexSlotCount { hasDeadVerts = false }
                return Int32(v)
            }
            return -1
        }
        let ci = min(copyIndex, activeVPage.count - 1)
        if hasDeadVerts {
            let reused = takeFrom(preferredPage)
            if reused >= 0 { unlinkPartner(reused); return reused }
            let active = ci >= 0 ? activeVPage[ci] : -1
            if active >= 0, active < d.vertexPageCount, active != preferredPage {
                let fromActive = takeFrom(active)
                if fromActive >= 0 { unlinkPartner(fromActive); return fromActive }
            }
        }
        let oldCount = d.vertexSlotCount
        guard oldCount < Sculpt.maximumVertices else {
            throw ModelingError("Dynamic topology reached the limit of \(Sculpt.maximumVertices) vertices; use a larger detail size")
        }
        let newPage = oldCount >> 8
        let nextCount = oldCount + 1
        let isNewPage = (oldCount & 255) == 0
        if !isNewPage { ownV(newPage) }
        _ = vertices.appendOwned(value, padding: .zero)
        _ = normals.appendOwned(V3(0, 1, 0), padding: V3(0, 1, 0))
        _ = d.vertexCorner.appendOwned(-1, padding: -1)
        if hasBase { _ = base.appendOwned(baseValue, padding: .zero) }
        if isNewPage {
            d.vertexLive.resize(to: newPage + 1, repeating: 0)
            d.vertexLive.own(newPage >> 8)
            newVPages.append(newPage)
            if nextCount + 255 > vertCap { growScratch(vertices: nextCount + 256, faces: d.faceSlotCount) }
            ownedVPtr[newPage] = ownTag
            markDirtyV(newPage)
            if ci >= 0 { activeVPage[ci] = newPage }
        }
        d.vertexLive.table[newPage >> 8][newPage & 255] += 1
        d.liveVertexCount += 1
        return Int32(oldCount)
    }

    private mutating func allocFace(near preferredPage: Int, copy copyIndex: Int, group g: Int32, part pt: UInt16) throws -> Int {
        func takeFrom(_ p: Int) -> Int {
            let live = d.triangleLive.table[p >> 8][p & 255]
            let r = d.faces.range(p)
            guard Int(live) < r.count else { return -1 }
            let ft = d.faces.table[p]
            for i in 0..<r.count where ft[i].x < 0 {
                let f = (p << 8) + i
                ownF(p)
                groups.table[p][i] = g
                if hasParts { d.parts.table[p][i] = pt }
                d.triangleLive.table[p >> 8][p & 255] = live + 1
                d.liveFaceCount += 1
                if d.liveFaceCount == d.faceSlotCount { hasDeadFaces = false }
                return f
            }
            return -1
        }
        let ci = min(copyIndex, activeFPage.count - 1)
        if hasDeadFaces {
            let reused = takeFrom(preferredPage)
            if reused >= 0 { return reused }
            let active = ci >= 0 ? activeFPage[ci] : -1
            if active >= 0, active < d.facePageCount, active != preferredPage {
                let fromActive = takeFrom(active)
                if fromActive >= 0 { return fromActive }
            }
        }
        let oldCount = d.faceSlotCount
        guard oldCount < 2 * Sculpt.maximumVertices else {
            throw ModelingError("Dynamic topology reached the limit of \(2 * Sculpt.maximumVertices) triangles; use a larger detail size")
        }
        let newPage = oldCount >> 8
        let nextCount = oldCount + 1
        let isNewPage = (oldCount & 255) == 0
        if !isNewPage { ownF(newPage) }
        _ = d.faces.appendOwned(.dead, padding: .dead)
        _ = d.twins.appendOwned(.dead, padding: .dead)
        _ = groups.appendOwned(g, padding: 0)
        if hasParts { _ = d.parts.appendOwned(pt, padding: 0) }
        if isNewPage {
            d.triangleLive.resize(to: newPage + 1, repeating: 0)
            d.triangleLive.own(newPage >> 8)
            newFPages.append(newPage)
            if nextCount + 255 > faceCap { growScratch(vertices: d.vertexSlotCount, faces: nextCount + 256) }
            ownedFPtr[newPage] = ownTag
            markDirtyF(newPage)
            if ci >= 0 { activeFPage[ci] = newPage }
        }
        d.triangleLive.table[newPage >> 8][newPage & 255] += 1
        d.liveFaceCount += 1
        return oldCount
    }

    private mutating func fixCorner(_ v: Int32, hint: Int32) {
        guard hint >= 0 else { setCorner(v, -1); return }
        var cur = hint, steps = 0
        while steps < 4096 {
            let tw = twin(cur)
            if tw < 0 { setCorner(v, cur); return }
            cur = SculptDynamic.next(tw)
            if cur == hint { setCorner(v, hint); return }
            steps += 1
        }
        setCorner(v, hint)
    }

    /// Find the directed half-edge `u -> v`, or -1 if no such edge exists.
    private func findHalfEdge(_ u: Int32, _ v: Int32) -> Int32 {
        let start = corner(u)
        guard start >= 0 else { return -1 }
        var h = start
        while true {
            let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
            let t = tri(f)
            let nxt = t[k == 2 ? 0 : k + 1]
            if nxt == v { return h }
            let prevK = k == 0 ? 2 : k - 1
            let n = twinTri(f)[prevK]
            if n < 0 || n == start { return -1 }
            h = n
        }
    }

    /// Find a live half-edge between `u` and `v` in either direction, or -1.
    private func findEdge(_ u: Int32, _ v: Int32) -> Int32 {
        let h = findHalfEdge(u, v)
        return h >= 0 ? h : findHalfEdge(v, u)
    }

    // MARK: Symmetry helpers

    @inline(__always) private func canonicalZero(_ x: Float) -> Float { x == 0 ? 0 : x }

    /// Reflect `p` across the mirror axes selected by bitmask `mask` of `mirrorAxes`.
    @inline(__always) private func reflect(_ p: V3, mask: Int) -> V3 {
        var q = p
        for (bit, axis) in mirrorAxes.enumerated() where mask & (1 << bit) != 0 {
            let piv = pivot[axis]
            q[axis] = canonicalZero(piv == 0 ? -p[axis] : 2 * piv - p[axis])
        }
        return q
    }

    @inline(__always) private func snapPlane(_ p: V3, planeMask: Int) -> V3 {
        var q = p
        for (bit, axis) in mirrorAxes.enumerated() where planeMask & (1 << bit) != 0 {
            q[axis] = canonicalZero(pivot[axis])
        }
        return q
    }

    @inline(__always) private func partnerOf(_ v: Int32, mask: Int) -> Int32 {
        if mask == 0 { return v }
        guard let row = localSlot[v] else { return -1 }
        let u = partners[row * copies.count + mask]
        guard u >= 0, corner(u) >= 0 else { return -1 }
        return u
    }

    private mutating func unlinkPartner(_ v: Int32) {
        guard useMirrorOrbits, let row = localSlot.removeValue(forKey: v) else { return }
        let k = copies.count
        for mask in 1..<k {
            let u = partners[row * k + mask]
            if u >= 0, u != v, let ur = localSlot[u], partners[ur * k + mask] == v {
                partners[ur * k + mask] = -1
            }
            partners[row * k + mask] = -1
        }
        partners[row * k] = -1
    }

    private mutating func ensurePartnerRow(_ v: Int32) -> Int {
        if let row = localSlot[v] { return row }
        let k = copies.count, row = partners.count / k
        localSlot[v] = row
        partners.append(contentsOf: repeatElement(-1, count: k))
        partners[row * k] = v
        return row
    }

    /// Build exact (with tiny rounding fallback) mirror-partner lookup for vertices near the brush.
    private mutating func buildPartners(facePages: [Int]) {
        localSlot.removeAll(keepingCapacity: true)
        partners.removeAll(keepingCapacity: true)
        let k = copies.count
        guard useMirrorOrbits, k > 1 else { return }
        let seenTag = nextTick()
        var verts: [Int32] = []
        verts.reserveCapacity(facePages.count * 128)
        for fp in facePages {
            for f in d.faces.range(fp) {
                let t = tri(f)
                guard t.x >= 0 else { continue }
                for c in 0..<3 {
                    let v = t[c]
                    if vertPtr[Int(v)] != seenTag {
                        vertPtr[Int(v)] = seenTag
                        verts.append(v)
                    }
                }
            }
        }
        // Include 1-ring of collected vertices so collapses and flips touching the rim know all partners.
        let initial = verts.count
        for i in 0..<initial {
            d.forEachNeighbor(Int(verts[i])) { u, _ in
                if vertPtr[Int(u)] != seenTag {
                    vertPtr[Int(u)] = seenTag
                    verts.append(u)
                }
            }
        }
        verts.sort()
        for (row, v) in verts.enumerated() { localSlot[v] = row }
        partners = [Int32](repeating: -1, count: verts.count * k)
        // First pass: exact bit-pattern match.
        func bitKey(_ p: V3) -> SIMD3<UInt32> {
            SIMD3(canonicalZero(p.x).bitPattern, canonicalZero(p.y).bitPattern, canonicalZero(p.z).bitPattern)
        }
        var byBits: [SIMD3<UInt32>: Int32] = [:]
        byBits.reserveCapacity(verts.count * 2)
        for v in verts { byBits[bitKey(pos(v))] = v }
        var missing = false
        for (row, v) in verts.enumerated() {
            let p = pos(v)
            partners[row * k] = v
            for mask in 1..<k {
                if let match = byBits[bitKey(reflect(p, mask: mask))] {
                    partners[row * k + mask] = match
                } else {
                    missing = true
                }
            }
        }
        // Fallback: tiny spatial tolerance for subdivided/non-zero-pivot meshes.
        guard missing else { return }
        let tol = max(1e-6, min(region.detailSize, max(d.edgeLength, 1e-4)) * 1e-4)
        let cell = Double(tol) * 4, tol2 = tol * tol
        var cap = 16
        while cap < 2 * verts.count { cap *= 2 }
        if scratch.hashHead.count < cap {
            scratch.hashHead = [Int32](repeating: -1, count: cap)
            scratch.hashKeys = [SIMD3<Int64>](repeating: .zero, count: cap)
        } else {
            for i in 0..<cap { scratch.hashHead[i] = -1 }
        }
        scratch.hashNext.removeAll(keepingCapacity: true)
        scratch.hashVert.removeAll(keepingCapacity: true)
        func slot(_ key: SIMD3<Int64>) -> Int {
            var h = UInt64(bitPattern: key.x &* 0x9E37_79B9_7F4A_7C1 &+ key.y &* 0x1F12_3BB5_159A_55E5 &+ key.z &* 0x5851_F42D_4C95_7F2D)
            h ^= h >> 31
            var s = Int(truncatingIfNeeded: h) & (cap - 1)
            while scratch.hashHead[s] >= 0, scratch.hashKeys[s] != key { s = (s + 1) & (cap - 1) }
            return s
        }
        for v in verts {
            let q = D3(pos(v)) / cell
            let key = SIMD3(Int64(q.x.rounded(.down)), Int64(q.y.rounded(.down)), Int64(q.z.rounded(.down)))
            let s = slot(key)
            scratch.hashNext.append(scratch.hashHead[s])
            scratch.hashVert.append(v)
            scratch.hashHead[s] = Int32(scratch.hashVert.count - 1)
            scratch.hashKeys[s] = key
        }
        for (row, v) in verts.enumerated() {
            let p = pos(v)
            for mask in 1..<k where partners[row * k + mask] < 0 {
                let target = reflect(p, mask: mask), q = D3(target) / cell
                let home = SIMD3(Int64(q.x.rounded(.down)), Int64(q.y.rounded(.down)), Int64(q.z.rounded(.down)))
                var best: Int32 = -1, bestD2 = tol2
                for dx in Int64(-1)...1 {
                    for dy in Int64(-1)...1 {
                        for dz in Int64(-1)...1 {
                            var idx = scratch.hashHead[slot(home &+ SIMD3(dx, dy, dz))]
                            while idx >= 0 {
                                let u = scratch.hashVert[Int(idx)]
                                let diff = pos(u) - target, d2 = dot(diff, diff)
                                if d2 <= bestD2, best < 0 || d2 < bestD2 || u < best { (best, bestD2) = (u, d2) }
                                idx = scratch.hashNext[Int(idx)]
                            }
                        }
                    }
                }
                if best >= 0 { partners[row * k + mask] = best }
            }
        }
        // Symmetrize: keep partner links strictly mutual.
        for (row, v) in verts.enumerated() {
            for mask in 1..<k {
                let u = partners[row * k + mask]
                guard u >= 0, let ur = localSlot[u], partners[ur * k + mask] == v else {
                    partners[row * k + mask] = -1
                    continue
                }
            }
        }
    }

    // MARK: Predicates & constraints

    /// Returns the matching sphere's normal if `p` lies inside any active sphere, else nil.
    @inline(__always) private func insideBrushNormal(_ p: V3) -> V3? {
        for s in region.spheres {
            let d = p - s.center
            if dot(d, d) <= s.radius * s.radius { return s.normal }
        }
        return nil
    }

    @inline(__always) private func insideBrush(_ p: V3) -> Bool { insideBrushNormal(p) != nil }

    @inline(__always) private func faceAllowed(_ f: Int) -> Bool {
        let g = group(f)
        if let only = region.onlyGroup, g != only { return false }
        if let open = region.openGroups {
            let i = Int(g)
            if i < 0 || i >= open.count || !open[i] { return false }
        }
        if let homes = region.homeGroups, !homes.contains(g) { return false }
        return true
    }

    /// True if every face incident to `v` is allowed (not hidden / not excluded).
    private func vertexAllowed(_ v: Int32) -> Bool {
        if region.openGroups == nil && region.homeGroups == nil { return true }
        let start = corner(v)
        guard start >= 0 else { return false }
        var h = start
        while true {
            let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
            if !faceAllowed(f) { return false }
            let n = twinTri(f)[k == 0 ? 2 : k - 1]
            if n < 0 || n == start { return true }
            h = n
        }
    }

    /// True if `v` sits on a face-group or material-part boundary.
    private func distinctAttributes(around v: Int32) -> Int {
        let start = corner(v)
        guard start >= 0 else { return 0 }
        var h = start, firstG: Int32 = -1, secondG: Int32 = -1
        var firstP: UInt16 = 0, secondP: UInt16 = 0, count = 0
        while true {
            let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
            let g = group(f), pt = part(f)
            if count == 0 {
                firstG = g; firstP = pt; count = 1
            } else if g != firstG || pt != firstP {
                if count == 1 { secondG = g; secondP = pt; count = 2 }
                else if g != secondG || pt != secondP { return 3 }
            }
            let n = twinTri(f)[k == 0 ? 2 : k - 1]
            if n < 0 || n == start { break }
            h = n
        }
        return count
    }

    /// True if `v` lies on a sharp open-border corner (turning more than ~45 degrees).
    private func isSharpBorderCorner(_ v: Int32) -> Bool {
        let start = corner(v)
        guard start >= 0, twin(start) < 0 else { return false }
        let p = pos(v), out = normalized(pos(target(start)) - p)
        var h = start
        while true {
            let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
            let prevK = k == 0 ? 2 : k - 1
            let n = twinTri(f)[prevK]
            if n < 0 {
                let inc = normalized(p - pos(tri(f)[prevK]))
                return dot(out, inc) < 0.7
            }
            if n == start { return false }
            h = n
        }
    }

    /// Constraint rank of vertex `v` for collapse placement: 3 pinned, 2 border, 1 seam, 0 interior.
    private func constraintRank(_ v: Int32) -> Int {
        if vert(v).w >= 1 { return 3 }
        if !vertexAllowed(v) { return 3 }
        let border = isBorder(v)
        if border {
            if region.holdBorders || isSharpBorderCorner(v) { return 3 }
            if distinctAttributes(around: v) >= 2 { return 3 }
            return 2
        }
        let attrs = distinctAttributes(around: v)
        if attrs >= 3 { return 3 }
        if attrs == 2 { return 1 }
        return 0
    }

    /// Bitmask of mirror planes that vertex `v` lies on (when `useMirrorOrbits`).
    private func mirrorPlaneMask(_ v: Int32) -> Int {
        guard useMirrorOrbits else { return 0 }
        var mask = 0
        for bit in 0..<mirrorAxes.count where partnerOf(v, mask: 1 << bit) == v { mask |= 1 << bit }
        return mask
    }

    @inline(__always) private func edgeLengthSq(_ a: Int32, _ b: Int32) -> Double {
        let pa = pos(a), pb = pos(b)
        let dx = abs(Double(pb.x) - Double(pa.x)), dy = abs(Double(pb.y) - Double(pa.y)), dz = abs(Double(pb.z) - Double(pa.z))
        return dx * dx + dy * dy + dz * dz
    }

    /// Reflection-invariant geometric key for deterministic tie-breaking of an edge.
    private func edgeOrderKey(_ a: Int32, _ b: Int32) -> SIMD3<Double> {
        let pa = D3(pos(a)) - D3(pivot), pb = D3(pos(b)) - D3(pivot)
        let mid = (pa + pb) * 0.5
        return SIMD3(mirrorAxes.contains(0) ? abs(mid.x) : mid.x,
                     mirrorAxes.contains(1) ? abs(mid.y) : mid.y,
                     mirrorAxes.contains(2) ? abs(mid.z) : mid.z)
    }

    /// Fast single-precision `minSin2` for pre-filtering flips and splits before exact `Double` checks.
    @inline(__always) private func minSin2F(_ pa: V3, _ pb: V3, _ pc: V3) -> Float {
        let ab = pb - pa, bc = pc - pb, ca = pa - pc
        let l0 = dot(ab, ab), l1 = dot(bc, bc), l2 = dot(ca, ca)
        let cr = cross(ab, -ca)
        let cross2 = dot(cr, cr)
        guard cross2 > 0 else { return 0 }
        let denom = max(l0 * l1, max(l1 * l2, l2 * l0))
        return denom > 0 ? cross2 / denom : 0
    }

    /// Minimum `sin^2(angle)` of triangle `(pa, pb, pc)`, in `0...0.75`.
    @inline(__always) private func minSin2(_ pa: V3, _ pb: V3, _ pc: V3) -> Double {
        let ab = D3(pb) - D3(pa), bc = D3(pc) - D3(pb), ca = D3(pa) - D3(pc)
        let l0 = (ab * ab).sum(), l1 = (bc * bc).sum(), l2 = (ca * ca).sum()
        let cx = ab.y * (-ca.z) - ab.z * (-ca.y)
        let cy = ab.z * (-ca.x) - ab.x * (-ca.z)
        let cz = ab.x * (-ca.y) - ab.y * (-ca.x)
        let cross2 = cx * cx + cy * cy + cz * cz
        guard cross2 > 0 else { return 0 }
        let denom = max(l0 * l1, l1 * l2, l2 * l0)
        return denom > 0 ? cross2 / denom : 0
    }

    /// True if half-edge `3 * f + k` may be split (not bordering a hidden/excluded group and not fully masked).
    @inline(__always) private func edgeSplittable(_ f: Int, _ k: Int) -> Bool {
        if hasGroupFilter {
            let fOk = faceAllowed(f)
            let tw = twinTri(f)[k]
            if region.onlyGroup != nil {
                if !fOk && (tw < 0 || !faceAllowed(SculptDynamic.faceOf(tw))) { return false }
            } else {
                if !fOk || (tw >= 0 && !faceAllowed(SculptDynamic.faceOf(tw))) { return false }
            }
        }
        let t = tri(f)
        return !(vert(t[k]).w >= 1 && vert(t[k == 2 ? 0 : k + 1]).w >= 1)
    }

    /// Refuse splitting a shorter edge of a triangle whose longer edge is locked (prevents infinite zig-zag
    /// collapse toward a frozen hidden-group or masked edge), or splitting into a zero-area/sub-sliver face.
    private func splitAllowed(_ h0: Int32, midPos: V3, len2: Double) -> Bool {
        let dm = D3(midPos)
        func checkFace(_ h: Int32) -> Bool {
            let f = SculptDynamic.faceOf(h), k = Int(UInt32(bitPattern: h) % 3)
            let t = tri(f)
            let kn = k == 2 ? 0 : k + 1, kp = k == 0 ? 2 : k - 1
            let a = t[k], b = t[kn], c = t[kp]
            let va = vert(a), vb = vert(b), vc = vert(c)
            if hasGroupFilter || va.w >= 1 || vb.w >= 1 || vc.w >= 1 {
                if edgeLengthSq(b, c) > len2 * 1.05, !edgeSplittable(f, kn) { return false }
                if edgeLengthSq(c, a) > len2 * 1.05, !edgeSplittable(f, kp) { return false }
            }
            let pa = va.xyz, pb = vb.xyz, pc = vc.xyz
            let da = D3(pa), db = D3(pb), dc = D3(pc)
            let n0 = crossD(dm - da, dc - da), n1 = crossD(db - dm, dc - dm)
            guard (n0 * n0).sum() > areaEps, (n1 * n1).sum() > areaEps else { return false }
            if region.onlyGroup == nil {
                if min(minSin2F(pa, midPos, pc), minSin2F(midPos, pb, pc)) < 0.005 {
                    let newQ = min(minSin2(pa, midPos, pc), minSin2(midPos, pb, pc))
                    if newQ < 0.002, newQ < minSin2(pa, pb, pc) { return false }
                }
            }
            return true
        }
        guard checkFace(h0) else { return false }
        let h1 = twin(h0)
        if h1 >= 0, !checkFace(h1) { return false }
        return true
    }

    @inline(__always) private func resolveEdge(_ u: Int32, _ v: Int32, hint: Int32) -> Int32 {
        if hint >= 0 {
            let tf = SculptDynamic.faceOf(hint)
            if tf < d.faceSlotCount {
                let t = tri(tf)
                if t.x >= 0 {
                    let k = Int(UInt32(bitPattern: hint) % 3)
                    let a = t[k], b = t[k == 2 ? 0 : k + 1]
                    if (a == u && b == v) || (a == v && b == u) { return hint }
                }
            }
        }
        return findEdge(u, v)
    }

    @inline(__always) private func crossD(_ a: D3, _ b: D3) -> D3 {
        D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }

    // MARK: Core topological primitives

    /// Curvature-preserving cubic-Hermite midpoint for splitting `h` (`u -> v`), falling back to the
    /// linear midpoint on open borders, attribute seams, masked edges, flat cap refinement, or sharp creases.
    @inline(__always) private func splitMidpoint(_ h: Int32, _ u: Int32, _ v: Int32, vu: V4, vv: V4) -> V3 {
        let linear = (vu.xyz + vv.xyz) * 0.5
        guard region.onlyGroup == nil else { return linear }
        let tw = twin(h)
        guard tw >= 0 else { return linear }
        let f0 = SculptDynamic.faceOf(h), f1 = SculptDynamic.faceOf(tw)
        guard group(f0) == group(f1), part(f0) == part(f1) else { return linear }
        let nu = normals.table[Int(u) >> 8][Int(u) & 255]
        let nv = normals.table[Int(v) >> 8][Int(v) & 255]
        guard dot(nu, nv) > 0.35 else { return linear }
        let d = vv.xyz - vu.xyz
        let d2 = dot(d, d)
        guard d2 > 0 else { return linear }
        let free = 1 - max(vu.w, vv.w)
        guard free > 0 else { return linear }
        let raw = (nv * dot(d, nv) - nu * dot(d, nu)) * (0.125 * free)
        let r2 = dot(raw, raw), maxR2 = d2 * 0.0225
        return linear + (r2 > maxR2 ? raw * (maxR2 / r2).squareRoot() : raw)
    }

    private mutating func splitHalfEdge(_ h0: Int32, copy copyIndex: Int, newPos: V4, newBase: V4) throws -> Int32 {
        let t0 = SculptDynamic.faceOf(h0)
        let h0n = SculptDynamic.next(h0), h0p = SculptDynamic.prev(h0)
        let a = origin(h0), b = origin(h0n), c = origin(h0p)
        let twBC = twin(h0n), twCA = twin(h0p)
        let h1 = twin(h0)
        let g0 = group(t0), p0 = part(t0)

        let na = normals.table[Int(a) >> 8][Int(a) & 255]
        let nb = normals.table[Int(b) >> 8][Int(b) & 255]
        let nm = normalized(na + nb)
        let m = try allocVertex(near: Int(a) >> 8, copy: copyIndex, value: newPos, baseValue: newBase)
        normals.table[Int(m) >> 8][Int(m) & 255] = nm == .zero ? na : nm
        let t2 = try allocFace(near: t0 >> 8, copy: copyIndex, group: g0, part: p0)
        let e0_0 = Int32(3 * t0), e0_1 = e0_0 + 1, e0_2 = e0_0 + 2
        let e2_0 = Int32(3 * t2), e2_1 = e2_0 + 1, e2_2 = e2_0 + 2

        setTri(t0, SculptTri(a, m, c))
        setTri(t2, SculptTri(m, b, c))
        if h1 >= 0 {
            let t1 = SculptDynamic.faceOf(h1)
            let h1n = SculptDynamic.next(h1), h1p = SculptDynamic.prev(h1)
            let dVert = origin(h1p)
            let twAD = twin(h1n), twDB = twin(h1p)
            let g1 = group(t1), p1 = part(t1)
            let t3 = try allocFace(near: t1 >> 8, copy: copyIndex, group: g1, part: p1)
            let e1_0 = Int32(3 * t1), e1_1 = e1_0 + 1, e1_2 = e1_0 + 2
            let e3_0 = Int32(3 * t3), e3_1 = e3_0 + 1, e3_2 = e3_0 + 2

            setTri(t1, SculptTri(b, m, dVert))
            setTri(t3, SculptTri(m, a, dVert))

            setTwinTri(t0, SculptTri(e3_0, e2_2, twCA))
            setTwinTri(t2, SculptTri(e1_0, twBC, e0_1))
            setTwinTri(t1, SculptTri(e2_0, e3_2, twDB))
            setTwinTri(t3, SculptTri(e0_0, twAD, e1_1))

            setTwin(twCA, e0_2)
            setTwin(twBC, e2_1)
            setTwin(twDB, e1_2)
            setTwin(twAD, e3_1)

            // O(1) corner updates: only touch corners whose stored outgoing half-edge was renumbered,
            // preserving outgoing border half-edges (`twin == -1`) without walking 1-rings.
            let ca = corner(a)
            if ca == h1n { setCorner(a, e3_1) } else if ca == h0 { setCorner(a, e0_0) }
            let cb = corner(b)
            if cb == h0n { setCorner(b, e2_1) } else if cb == h1 { setCorner(b, e1_0) }
            if corner(c) == h0p { setCorner(c, e0_2) }
            if corner(dVert) == h1p { setCorner(dVert, e1_2) }
            setCorner(m, e2_0)
            markTouched(dVert)
            markModFace(t1); markModFace(t3)
            markFlipFace(t1); markFlipFace(t3)
        } else {
            setTwinTri(t0, SculptTri(-1, e2_2, twCA))
            setTwinTri(t2, SculptTri(-1, twBC, e0_1))
            setTwin(twCA, e0_2)
            setTwin(twBC, e2_1)

            if corner(a) == h0 { setCorner(a, e0_0) }
            if corner(b) == h0n { setCorner(b, e2_1) }
            if corner(c) == h0p { setCorner(c, e0_2) }
            setCorner(m, e2_0)
        }
        markTouched(a); markTouched(b); markTouched(c); markTouched(m)
        markModFace(t0); markModFace(t2)
        markFlipFace(t0); markFlipFace(t2)
        if region.recordEvents { events.ops.append(.split(vertex: m, a: a, b: b)) }
        anyTopologyChange = true
        return m
    }

    /// Check manifoldness (link condition + border-bridge + fan survival) and geometry (no zero-area or fold)
    /// for collapsing edge `h0` (`a -> b`) to `candidatePos`.
    private mutating func canCollapse(_ h0: Int32, to candidatePos: V3) -> Bool {
        let t0 = SculptDynamic.faceOf(h0)
        guard tri(t0).x >= 0 else { return false }
        let h0n = SculptDynamic.next(h0), h0p = SculptDynamic.prev(h0)
        let a = origin(h0), b = origin(h0n), c = origin(h0p)
        guard a != b, c != a, c != b else { return false }
        let twBC = twin(h0n), twCA = twin(h0p)
        let h1 = twin(h0)
        if d.liveFaceCount <= (h1 >= 0 ? 4 : 2) { return false }
        // Opposite vertex `c` must keep at least one face, and not glue a face to itself.
        guard twBC >= 0 || twCA >= 0 else { return false }
        if twBC >= 0, twCA >= 0, SculptDynamic.faceOf(twBC) == SculptDynamic.faceOf(twCA) { return false }

        var dVert: Int32 = -1, t1 = -1, twAD: Int32 = -1, twDB: Int32 = -1
        if h1 >= 0 {
            t1 = SculptDynamic.faceOf(h1)
            let h1n = SculptDynamic.next(h1), h1p = SculptDynamic.prev(h1)
            dVert = origin(h1p)
            guard dVert != a, dVert != b, dVert != c else { return false }
            twAD = twin(h1n); twDB = twin(h1p)
            guard twAD >= 0 || twDB >= 0 else { return false }
            if twAD >= 0, twDB >= 0, SculptDynamic.faceOf(twAD) == SculptDynamic.faceOf(twDB) { return false }
            // Never pinch two separate border edges together across an interior edge.
            if isBorder(a) && isBorder(b) { return false }
        } else {
            // Never pinch a border edge onto an unrelated border vertex `c`.
            if isBorder(c), twBC >= 0, twCA >= 0 { return false }
        }

        // Link condition: |N(a) ∩ N(b)| == (h1 >= 0 ? 2 : 1).
        let tag = nextTick()
        let ca = corner(a), cb = corner(b)
        guard ca >= 0, cb >= 0 else { return false }
        var aStart = ca
        while true {
            let f = Int(UInt32(bitPattern: aStart) / 3), k = Int(UInt32(bitPattern: aStart) % 3)
            let t = tri(f)
            let u = t[k == 2 ? 0 : k + 1]
            vertPtr[Int(u)] = tag
            let prevK = k == 0 ? 2 : k - 1
            let n = twinTri(f)[prevK]
            if n < 0 { vertPtr[Int(t[prevK])] = tag; break }
            if n == ca { break }
            aStart = n
        }
        var shared = 0
        var bStart = cb
        while true {
            let f = Int(UInt32(bitPattern: bStart) / 3), k = Int(UInt32(bitPattern: bStart) % 3)
            let t = tri(f)
            let u = t[k == 2 ? 0 : k + 1]
            if vertPtr[Int(u)] == tag {
                if u != c && u != dVert { return false }
                shared += 1
            }
            let prevK = k == 0 ? 2 : k - 1
            let n = twinTri(f)[prevK]
            if n < 0 {
                let last = t[prevK]
                if vertPtr[Int(last)] == tag {
                    if last != c && last != dVert { return false }
                    shared += 1
                }
                break
            }
            if n == cb { break }
            bStart = n
        }
        guard shared == (h1 >= 0 ? 2 : 1) else { return false }

        // Geometric check: no zero-area triangle or flipped normal around `a` and `b`.
        let pNew = D3(candidatePos)
        let maxLenSq = Double(region.detailSize) * Double(region.detailSize) * 1.44
        func checkStar(_ v: Int32) -> Bool {
            let start = corner(v)
            var h = start
            while true {
                let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                if f != t0 && f != t1 {
                    let t = tri(f)
                    let u = t[k == 2 ? 0 : k + 1], w = t[k == 0 ? 2 : k - 1]
                    let pv = D3(pos(v)), pu = D3(pos(u)), pw = D3(pos(w))
                    let eNewU = pu - pNew, eNewW = pw - pNew
                    // Avoid creating a super-long edge during collapse when refine is also active.
                    if region.mode == .both, (eNewU * eNewU).sum() > maxLenSq || (eNewW * eNewW).sum() > maxLenSq { return false }
                    let nOld = crossD(pu - pv, pw - pv)
                    let nNew = crossD(eNewU, eNewW)
                    let newA2 = (nNew * nNew).sum()
                    guard newA2 > areaEps else { return false }
                    let oldA2 = (nOld * nOld).sum()
                    if oldA2 > areaEps {
                        let d = (nOld * nNew).sum()
                        // Refuse turning a face normal more than ~45 degrees.
                        if d <= 0 || d * d < 0.5 * oldA2 * newA2 { return false }
                    }
                    // Reject introducing a sliver if it degrades a healthier triangle.
                    let oldS2 = minSin2(pos(v), pos(u), pos(w))
                    let newS2 = minSin2(candidatePos, pos(u), pos(w))
                    if newS2 < 0.08 && newS2 < oldS2 * 0.8 { return false }
                }
                let n = twinTri(f)[k == 0 ? 2 : k - 1]
                if n < 0 || n == start { return true }
                h = n
            }
        }
        guard checkStar(a), checkStar(b) else { return false }
        // Refuse folding the two newly glued faces across the collapsed edge back onto each other.
        func faceNormal(_ h: Int32, replace v: Int32) -> D3 {
            let t = tri(SculptDynamic.faceOf(h))
            let p0 = t.x == v ? pNew : D3(pos(t.x))
            let p1 = t.y == v ? pNew : D3(pos(t.y))
            let p2 = t.z == v ? pNew : D3(pos(t.z))
            return crossD(p1 - p0, p2 - p0)
        }
        if twBC >= 0, twCA >= 0 {
            let n1 = faceNormal(twBC, replace: b), n2 = faceNormal(twCA, replace: a)
            let d = (n1 * n2).sum(), l1 = (n1 * n1).sum(), l2 = (n2 * n2).sum()
            if d < 0, d * d > 0.64 * l1 * l2 { return false }
        }
        if twAD >= 0, twDB >= 0 {
            let n1 = faceNormal(twAD, replace: a), n2 = faceNormal(twDB, replace: b)
            let d = (n1 * n2).sum(), l1 = (n1 * n1).sum(), l2 = (n2 * n2).sum()
            if d < 0, d * d > 0.64 * l1 * l2 { return false }
        }
        return true
    }

    private mutating func collapseHalfEdge(_ h0: Int32, newPos: V4, newBase: V4, weight: Float) {
        let t0 = SculptDynamic.faceOf(h0)
        let h0n = SculptDynamic.next(h0), h0p = SculptDynamic.prev(h0)
        let a = origin(h0), b = origin(h0n), c = origin(h0p)
        let twBC = twin(h0n), twCA = twin(h0p)
        let h1 = twin(h0)
        let t1 = h1 >= 0 ? SculptDynamic.faceOf(h1) : -1
        let dVert = h1 >= 0 ? origin(SculptDynamic.prev(h1)) : -1
        let twAD = h1 >= 0 ? twin(SculptDynamic.next(h1)) : -1
        let twDB = h1 >= 0 ? twin(SculptDynamic.prev(h1)) : -1

        if recording { undoLog.append(.counts(d.liveVertexCount, d.liveFaceCount)) }

        // Gather all faces around `b` before mutating topology.
        var bFaces: [(f: Int, k: Int)] = []
        let bStart = corner(b)
        var h = bStart
        while true {
            let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
            if f != t0 && f != t1 { bFaces.append((f, k)) }
            let n = twinTri(f)[k == 0 ? 2 : k - 1]
            if n < 0 || n == bStart { break }
            h = n
        }
        // Mark neighbors of `a` and `b` for normal recomputation.
        for item in bFaces {
            var t = tri(item.f)
            t[item.k] = a
            setTri(item.f, t)
            markTouched(t.x); markTouched(t.y); markTouched(t.z)
        }
        // Sew outer edges across removed triangles.
        setTwin(twBC, twCA)
        setTwin(twCA, twBC)
        if h1 >= 0 {
            setTwin(twAD, twDB)
            setTwin(twDB, twAD)
        }
        // Kill `t0` (and `t1`).
        setTri(t0, .dead); setTwinTri(t0, .dead)
        let fp0 = t0 >> 8
        if recording { undoLog.append(.fLive(fp0, d.triangleLive.table[fp0 >> 8][fp0 & 255])) }
        d.triangleLive.table[fp0 >> 8][fp0 & 255] -= 1
        d.liveFaceCount -= 1
        if t1 >= 0 {
            setTri(t1, .dead); setTwinTri(t1, .dead)
            let fp1 = t1 >> 8
            if recording { undoLog.append(.fLive(fp1, d.triangleLive.table[fp1 >> 8][fp1 & 255])) }
            d.triangleLive.table[fp1 >> 8][fp1 & 255] -= 1
            d.liveFaceCount -= 1
        }
        // Kill `b` and keep its position near `a` so its LiveMesh vertex page bounds stay tight.
        setCorner(b, -1)
        setVert(b, V4(newPos.xyz, 0))
        let bp = Int(b) >> 8
        if recording { undoLog.append(.vLive(bp, d.vertexLive.table[bp >> 8][bp & 255])) }
        d.vertexLive.table[bp >> 8][bp & 255] -= 1
        d.liveVertexCount -= 1

        let na = normals.table[Int(a) >> 8][Int(a) & 255]
        let nb = normals.table[Int(b) >> 8][Int(b) & 255]
        setVert(a, newPos)
        setBase(a, newBase)
        if !recording {
            let nm = normalized(na * (1 - weight) + nb * weight)
            if nm != .zero { normals.table[Int(a) >> 8][Int(a) & 255] = nm }
        }

        let aHint: Int32
        if twCA >= 0 { aHint = twCA }
        else if twDB >= 0 { aHint = twDB }
        else if twBC >= 0 { aHint = SculptDynamic.next(twBC) }
        else if twAD >= 0 { aHint = SculptDynamic.next(twAD) }
        else { aHint = Int32(3 * bFaces[0].f + bFaces[0].k) }
        fixCorner(a, hint: aHint)
        fixCorner(c, hint: twBC >= 0 ? twBC : SculptDynamic.next(twCA))
        if dVert >= 0 { fixCorner(dVert, hint: twAD >= 0 ? twAD : SculptDynamic.next(twDB)) }
        markTouched(a); markTouched(c)
        if dVert >= 0 { markTouched(dVert) }
        hasDeadVerts = true
        hasDeadFaces = true
        if !recording {
            let start = corner(a)
            if start >= 0 {
                var ha = start
                while true {
                    let f = Int(UInt32(bitPattern: ha) / 3), k = Int(UInt32(bitPattern: ha) % 3)
                    markModFace(f); markFlipFace(f)
                    let n = twinTri(f)[k == 0 ? 2 : k - 1]
                    if n < 0 || n == start { break }
                    ha = n
                }
            }
        }
        if region.recordEvents { events.ops.append(.collapse(kept: a, dropped: b, weight: weight)) }
        anyTopologyChange = true
    }

    private func canFlip(_ h0: Int32, improvement: inout Double) -> Bool {
        let t0 = SculptDynamic.faceOf(h0)
        guard tri(t0).x >= 0 else { return false }
        let h1 = twin(h0)
        guard h1 >= 0 else { return false }
        let t1 = SculptDynamic.faceOf(h1)
        guard tri(t1).x >= 0, t0 != t1 else { return false }
        // Preserve face group, material part, and hidden-group boundaries.
        guard group(t0) == group(t1), part(t0) == part(t1), faceAllowed(t0), faceAllowed(t1) else { return false }
        let a = origin(h0), b = target(h0), c = opposite(h0), dVert = opposite(h1)
        guard a != b, c != dVert, c != a, c != b, dVert != a, dVert != b else { return false }
        if vert(a).w >= 1 && vert(b).w >= 1 { return false }

        let pa = pos(a), pb = pos(b), pc = pos(c), pd = pos(dVert)
        let oldQF = min(minSin2F(pa, pb, pc), minSin2F(pb, pa, pd))
        let newQF = min(minSin2F(pc, pd, pb), minSin2F(pd, pc, pa))
        let maybeQuality = newQF > oldQF * 1.11 + 1e-6
        var maybeRidge = false
        if !maybeQuality && region.onlyGroup == nil && oldQF >= 0.115 && newQF >= 0.115 {
            let fn0 = cross(pb - pa, pc - pa), fn1 = cross(pa - pb, pd - pb)
            let fa0 = dot(fn0, fn0), fa1 = dot(fn1, fn1)
            if fa0 > 0 && fa1 > 0 {
                let fd = dot(fn0, fn1)
                maybeRidge = fd > 0 && fd * fd < 0.985 * fa0 * fa1
            }
        }
        guard maybeQuality || maybeRidge else { return false }
        let oldQ = min(minSin2(pa, pb, pc), minSin2(pb, pa, pd))
        let newQ = min(minSin2(pc, pd, pb), minSin2(pd, pc, pa))
        let isQualityFlip = maybeQuality && newQ > oldQ * 1.12 + 1e-5
        let isRidgeCandidate = !isQualityFlip && region.onlyGroup == nil && oldQ >= 0.12 && newQ >= 0.12
        guard isQualityFlip || isRidgeCandidate else { return false }
        if region.mode == .refine || region.mode == .both {
            let newLen2 = edgeLengthSq(c, dVert)
            if newLen2 > detailSq && newLen2 > edgeLengthSq(a, b) { return false }
        }
        let da = D3(pa), db = D3(pb), dc = D3(pc), dd = D3(pd)
        let n0 = crossD(db - da, dc - da), n1 = crossD(da - db, dd - db)
        let a0 = (n0 * n0).sum(), a1 = (n1 * n1).sum()
        // Never flip across a sharp crease (dihedral > ~60 deg).
        var curved = false
        if a0 > areaEps, a1 > areaEps {
            let dotOld = (n0 * n1).sum()
            if dotOld <= 0 || dotOld * dotOld < 0.25 * a0 * a1 { return false }
            curved = dotOld * dotOld < 0.98 * a0 * a1
        }
        if isRidgeCandidate && !curved { return false }
        let m0 = crossD(dd - dc, db - dc), m1 = crossD(dc - dd, da - dd)
        let b0 = (m0 * m0).sum(), b1 = (m1 * m1).sum()
        guard b0 > areaEps, b1 > areaEps else { return false }
        let dotNew = (m0 * m1).sum()
        if dotNew <= 0 || dotNew * dotNew < 0.25 * b0 * b1 { return false }
        let avg = n0 + n1
        guard (m0 * avg).sum() > 0, (m1 * avg).sum() > 0 else { return false }
        var fitGain = 0.0
        if curved && region.onlyGroup == nil && (isRidgeCandidate || oldQ >= 0.12) {
            let nt = normals.table
            let vna = D3(nt[Int(a) >> 8][Int(a) & 255])
            let vnb = D3(nt[Int(b) >> 8][Int(b) & 255])
            let vnc = D3(nt[Int(c) >> 8][Int(c) & 255])
            let vnd = D3(nt[Int(dVert) >> 8][Int(dVert) & 255])
            let un0 = n0 / a0.squareRoot(), un1 = n1 / a1.squareRoot()
            let um0 = m0 / b0.squareRoot(), um1 = m1 / b1.squareRoot()
            let oldFit = (un0 * (vna + vnb + vnc)).sum() + (un1 * (vnb + vna + vnd)).sum()
            let newFit = (um0 * (vnc + vnd + vnb)).sum() + (um1 * (vnd + vnc + vna)).sum()
            fitGain = newFit - oldFit
            if isRidgeCandidate {
                guard fitGain > 0.15 else { return false }
            } else if fitGain < -0.15 {
                return false
            }
        }
        // Never create a duplicate edge.
        guard findEdge(c, dVert) < 0 else { return false }
        // Keep interior valence >= 3 after flip (so >= 4 before), border >= 2 faces (>= 3 before).
        func hasSpareValence(_ v: Int32) -> Bool {
            let start = corner(v)
            guard start >= 0 else { return false }
            var h = start, faces = 0
            while true {
                faces += 1
                if faces >= 4 { return true }
                let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                let n = twinTri(f)[k == 0 ? 2 : k - 1]
                if n < 0 { return faces >= 3 }
                if n == start { return faces >= 4 }
                h = n
            }
        }
        guard hasSpareValence(a), hasSpareValence(b) else { return false }
        improvement = isQualityFlip ? (newQ - oldQ) : fitGain * 0.1
        return true
    }

    private mutating func flipHalfEdge(_ h0: Int32) {
        let t0 = SculptDynamic.faceOf(h0), h0n = SculptDynamic.next(h0), h0p = SculptDynamic.prev(h0)
        let h1 = twin(h0), t1 = SculptDynamic.faceOf(h1), h1n = SculptDynamic.next(h1), h1p = SculptDynamic.prev(h1)
        let a = origin(h0), b = origin(h0n), c = origin(h0p), dVert = origin(h1p)
        let twBC = twin(h0n), twCA = twin(h0p), twAD = twin(h1n), twDB = twin(h1p)

        let e0_0 = Int32(3 * t0), e0_1 = e0_0 + 1, e0_2 = e0_0 + 2
        let e1_0 = Int32(3 * t1), e1_1 = e1_0 + 1, e1_2 = e1_0 + 2
        setTri(t0, SculptTri(c, dVert, b))
        setTri(t1, SculptTri(dVert, c, a))
        setTwinTri(t0, SculptTri(e1_0, twDB, twBC))
        setTwinTri(t1, SculptTri(e0_0, twCA, twAD))
        setTwin(twDB, e0_1); setTwin(twBC, e0_2); setTwin(twCA, e1_1); setTwin(twAD, e1_2)
        let ca = corner(a)
        if ca == h1n || ca == h0 { setCorner(a, e1_2) }
        let cb = corner(b)
        if cb == h0n || cb == h1 { setCorner(b, e0_2) }
        if corner(c) == h0p { setCorner(c, e1_1) }
        if corner(dVert) == h1p { setCorner(dVert, e0_1) }
        markTouched(a); markTouched(b); markTouched(c); markTouched(dVert)
        markFlipFace(t0); markFlipFace(t1)
        if twBC >= 0 { markFlipFace(SculptDynamic.faceOf(twBC)) }
        if twCA >= 0 { markFlipFace(SculptDynamic.faceOf(twCA)) }
        if twAD >= 0 { markFlipFace(SculptDynamic.faceOf(twAD)) }
        if twDB >= 0 { markFlipFace(SculptDynamic.faceOf(twDB)) }
        anyTopologyChange = true
    }

    // MARK: Remesh loop (deterministic, symmetry-orbit preserving)

    private struct Candidate {
        var u, v, h: Int32
        var metric: Float
    }

    @inline(never) private func compareSplitTie(_ a: Candidate, _ b: Candidate) -> Bool {
        let la = edgeLengthSq(a.u, a.v), lb = edgeLengthSq(b.u, b.v)
        if la != lb { return la > lb }
        return beforeKey(edgeOrderKey(a.u, a.v), edgeOrderKey(b.u, b.v))
    }

    @inline(never) private func compareCollapseTie(_ a: Candidate, _ b: Candidate) -> Bool {
        let la = edgeLengthSq(a.u, a.v), lb = edgeLengthSq(b.u, b.v)
        if la != lb { return la < lb }
        return beforeKey(edgeOrderKey(a.u, a.v), edgeOrderKey(b.u, b.v))
    }

    @inline(never) private func compareFlipTie(_ a: Candidate, _ b: Candidate) -> Bool {
        beforeKey(edgeOrderKey(a.u, a.v), edgeOrderKey(b.u, b.v))
    }

    private func beforeKey(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool {
        if a.x != b.x { return a.x < b.x }
        if a.y != b.y { return a.y < b.y }
        return a.z < b.z
    }

    private func gatherFacePages(pad: Float) -> [Int] {
        var pages: [Int] = []
        for s in region.spheres {
            pages.append(contentsOf: d.faceBVH.pages(within: s.radius + pad, of: s.center))
        }
        pages.sort()
        return pages.uniqued()
    }

    private mutating func run() throws {
        guard !region.spheres.isEmpty, region.maxRounds > 0 else { return }
        let doSplit = region.mode == .refine || region.mode == .both
        let doCollapse = region.mode == .coarsen || region.mode == .both
        let facePages = gatherFacePages(pad: region.detailSize * 2)
        guard !facePages.isEmpty else { return }
        if useMirrorOrbits { buildPartners(facePages: facePages) }

        var candidates: [Candidate] = []
        var orbit: [(u: Int32, v: Int32, mask: Int)] = []
        var activeSplitFaces: [Int] = []
        var activeCollapseFaces: [Int] = []
        var totalEdits = 0
        let singleSphere = region.spheres.count == 1 ? region.spheres[0] : nil
        let singleR2 = singleSphere.map { $0.radius * $0.radius } ?? 0

        for round in 0..<region.maxRounds {
            var roundEdits = 0
            // 1. Split edges longer than detailSize (longest first).
            // Round 0 scans the brush's face pages once; later rounds scan only faces touched in the previous round.
            if doSplit && (round == 0 || !activeSplitFaces.isEmpty) {
                candidates.removeAll(keepingCapacity: true)
                let fTable = d.faces.table, twTable = d.twins.table, vTable = vertices.table
                let nTable = normals.table
                let fpPtr = facePagePtr, fPtr = facePtr
                @inline(__always) func scanSplitFace(_ f: Int, _ setTag: UInt32, byPage: Bool) {
                    let t = fTable[f >> 8][f & 255]
                    guard t.x >= 0 else { return }
                    let fOk = !hasGroupFilter || faceAllowed(f)
                    if region.frontOnly, !fOk { return }
                    let tw = twTable[f >> 8][f & 255]
                    let h0 = Int32(3 * f)
                    for k in 0..<3 {
                        let g = tw[k]
                        let h = h0 + Int32(k)
                        if g >= 0 && g < h {
                            let tf = SculptDynamic.faceOf(g)
                            if byPage {
                                if fpPtr[tf >> 8] == setTag { continue }
                            } else if fPtr[tf] == setTag {
                                continue
                            }
                        }
                        let a = t[k], b = t[k == 2 ? 0 : k + 1]
                        let va = vTable[Int(a) >> 8][Int(a) & 255]
                        let vb = vTable[Int(b) >> 8][Int(b) & 255]
                        let pa = va.xyz, pb = vb.xyz
                        let dx = abs(pb.x - pa.x), dy = abs(pb.y - pa.y), dz = abs(pb.z - pa.z)
                        let len2F = dx * dx + dy * dy + dz * dz
                        guard len2F > detailSqF * 0.9999 else { continue }
                        let hitNormal: V3
                        if let sp = singleSphere {
                            let mid = (pa + pb) * 0.5
                            let dm = mid - sp.center
                            if dot(dm, dm) <= singleR2 { hitNormal = sp.normal }
                            else {
                                let da = pa - sp.center
                                if dot(da, da) <= singleR2 { hitNormal = sp.normal }
                                else {
                                    let db = pb - sp.center
                                    guard dot(db, db) <= singleR2 else { continue }
                                    hitNormal = sp.normal
                                }
                            }
                        } else if let hn = insideBrushNormal((pa + pb) * 0.5) ?? insideBrushNormal(pa) ?? insideBrushNormal(pb) {
                            hitNormal = hn
                        } else { continue }
                        if va.w >= 1 && vb.w >= 1 { continue }
                        if hasGroupFilter {
                            if region.onlyGroup != nil {
                                if !fOk && (g < 0 || !faceAllowed(SculptDynamic.faceOf(g))) { continue }
                            } else if !fOk || (g >= 0 && !faceAllowed(SculptDynamic.faceOf(g))) {
                                continue
                            }
                        }
                        if region.frontOnly {
                            let n = nTable[Int(a) >> 8][Int(a) & 255] + nTable[Int(b) >> 8][Int(b) & 255]
                            if dot(n, hitNormal) < 0 { continue }
                        }
                        let len2 = edgeLengthSq(a, b)
                        guard len2 > detailSq else { continue }
                        candidates.append(Candidate(u: a, v: b, h: h, metric: len2F))
                    }
                }
                if round == 0 {
                    let pageTag = nextTick()
                    for fp in facePages { facePagePtr[fp] = pageTag }
                    for fp in facePages {
                        for f in d.faces.range(fp) { scanSplitFace(f, pageTag, byPage: true) }
                    }
                } else {
                    let setTag = nextTick()
                    for f in activeSplitFaces { facePtr[f] = setTag }
                    for f in activeSplitFaces { scanSplitFace(f, setTag, byPage: false) }
                }
                activeSplitFaces.removeAll(keepingCapacity: true)
                if !candidates.isEmpty {
                    candidates.sort { $0.metric != $1.metric ? $0.metric > $1.metric : compareSplitTie($0, $1) }
                    modFaces.removeAll(keepingCapacity: true)
                    modFaceTag = nextTick()
                    for cand in candidates {
                        let edits = try executeSplit(cand.u, cand.v, hint: cand.h, orbit: &orbit)
                        roundEdits += edits
                        totalEdits += edits
                    }
                    modFaceTag = 0
                    if !modFaces.isEmpty {
                        activeSplitFaces.append(contentsOf: modFaces)
                        if doCollapse { activeCollapseFaces.append(contentsOf: modFaces) }
                    }
                }
            }

            // 2. Collapse edges shorter than collapseSize (shortest first).
            if doCollapse && (round == 0 || !activeCollapseFaces.isEmpty) {
                candidates.removeAll(keepingCapacity: true)
                let fTable = d.faces.table, twTable = d.twins.table, vTable = vertices.table
                let nTable = normals.table
                let fpPtr = facePagePtr, fPtr = facePtr
                @inline(__always) func scanCollapseFace(_ f: Int, _ setTag: UInt32, byPage: Bool) {
                    let t = fTable[f >> 8][f & 255]
                    guard t.x >= 0 else { return }
                    let tw = twTable[f >> 8][f & 255]
                    let h0 = Int32(3 * f)
                    for k in 0..<3 {
                        let g = tw[k]
                        let h = h0 + Int32(k)
                        if g >= 0 && g < h {
                            let tf = SculptDynamic.faceOf(g)
                            if byPage {
                                if fpPtr[tf >> 8] == setTag { continue }
                            } else if fPtr[tf] == setTag {
                                continue
                            }
                        }
                        let a = t[k], b = t[k == 2 ? 0 : k + 1]
                        let pa = vTable[Int(a) >> 8][Int(a) & 255].xyz
                        let pb = vTable[Int(b) >> 8][Int(b) & 255].xyz
                        let dx = abs(pb.x - pa.x), dy = abs(pb.y - pa.y), dz = abs(pb.z - pa.z)
                        let len2F = dx * dx + dy * dy + dz * dz
                        guard len2F < collapseSqF * 1.0001 else { continue }
                        guard let hitNormal = insideBrushNormal((pa + pb) * 0.5) else { continue }
                        if region.frontOnly {
                            let n = nTable[Int(a) >> 8][Int(a) & 255] + nTable[Int(b) >> 8][Int(b) & 255]
                            if dot(n, hitNormal) < 0 { continue }
                        }
                        let len2 = edgeLengthSq(a, b)
                        guard len2 < collapseSq else { continue }
                        candidates.append(Candidate(u: a, v: b, h: h, metric: len2F))
                    }
                }
                if round == 0 {
                    let pageTag = nextTick()
                    for fp in facePages { facePagePtr[fp] = pageTag }
                    for fp in newFPages { facePagePtr[fp] = pageTag }
                    for fp in facePages {
                        for f in d.faces.range(fp) { scanCollapseFace(f, pageTag, byPage: true) }
                    }
                    for fp in newFPages {
                        for f in d.faces.range(fp) { scanCollapseFace(f, pageTag, byPage: true) }
                    }
                } else {
                    let setTag = nextTick()
                    var dedup: [Int] = []
                    dedup.reserveCapacity(activeCollapseFaces.count)
                    for f in activeCollapseFaces where facePtr[f] != setTag {
                        facePtr[f] = setTag
                        dedup.append(f)
                    }
                    for f in dedup { scanCollapseFace(f, setTag, byPage: false) }
                }
                activeCollapseFaces.removeAll(keepingCapacity: true)
                if !candidates.isEmpty {
                    candidates.sort { $0.metric != $1.metric ? $0.metric < $1.metric : compareCollapseTie($0, $1) }
                    modFaces.removeAll(keepingCapacity: true)
                    modFaceTag = nextTick()
                    for cand in candidates {
                        guard corner(cand.u) >= 0, corner(cand.v) >= 0 else { continue }
                        let edits = executeCollapse(cand.u, cand.v, hint: cand.h, orbit: &orbit)
                        roundEdits += edits
                        totalEdits += edits
                    }
                    modFaceTag = 0
                    if !modFaces.isEmpty { activeCollapseFaces.append(contentsOf: modFaces) }
                }
            }

            if roundEdits == 0 { break }
        }

        // 3. Flip passes over faces touched by splits/collapses/prior flips (largest angle gain first).
        if !dirtyFlipFaces.isEmpty, region.flipPasses > 0 {
            var batch: [Int] = []
            for pass in 0..<region.flipPasses {
                swap(&batch, &dirtyFlipFaces)
                dirtyFlipFaces.removeAll(keepingCapacity: true)
                dirtyFlipTag = nextTick()
                candidates.removeAll(keepingCapacity: true)
                candidates.reserveCapacity(batch.count)
                let setTag = nextTick()
                let fPtr = facePtr
                for f in batch { fPtr[f] = setTag }
                let fTable = d.faces.table, twTable = d.twins.table, vTable = vertices.table
                for f in batch {
                    let t = fTable[f >> 8][f & 255]
                    guard t.x >= 0 else { continue }
                    let tw = twTable[f >> 8][f & 255]
                    let h0 = Int32(3 * f)
                    for k in 0..<3 {
                        let g = tw[k]
                        let h = h0 + Int32(k)
                        guard g >= 0 else { continue }
                        if g < h, fPtr[SculptDynamic.faceOf(g)] == setTag { continue }
                        let a = t[k], b = t[k == 2 ? 0 : k + 1]
                        let pa = vTable[Int(a) >> 8][Int(a) & 255].xyz
                        let pb = vTable[Int(b) >> 8][Int(b) & 255].xyz
                        guard insideBrush((pa + pb) * 0.5) || insideBrush(pa) || insideBrush(pb) else { continue }
                        var imp = 0.0
                        guard canFlip(h, improvement: &imp) else { continue }
                        candidates.append(Candidate(u: a, v: b, h: h, metric: Float(imp)))
                    }
                }
                guard !candidates.isEmpty else { break }
                candidates.sort { $0.metric != $1.metric ? $0.metric > $1.metric : compareFlipTie($0, $1) }
                var flips = 0
                for cand in candidates {
                    flips += executeFlip(cand.u, cand.v, hint: cand.h, orbit: &orbit)
                }
                totalEdits += flips
                if flips == 0 || dirtyFlipFaces.isEmpty || pass + 1 >= region.flipPasses { break }
            }
        }

        // 4. Gentle tangential relaxation on touched interior vertices when topology changed,
        // keeping surface shape, sharp creases, borders, masks, groups, parts and mirror symmetry exact.
        if totalEdits > 0 {
            tangentialRelax()
        }
    }

    /// Build the unique mirror orbit of undirected edge `(u, v)`. Falls back to singleton if partners are missing.
    private func buildOrbit(_ u: Int32, _ v: Int32, into orbit: inout [(u: Int32, v: Int32, mask: Int)]) -> Bool {
        orbit.removeAll(keepingCapacity: true)
        if !useMirrorOrbits {
            orbit.append((u, v, 0))
            return false
        }
        let k = copies.count
        var full = true
        for mask in 0..<k {
            let pu = partnerOf(u, mask: mask), pv = partnerOf(v, mask: mask)
            if pu < 0 || pv < 0 || pu == pv { full = false; break }
            let lo = min(pu, pv), hi = max(pu, pv)
            if !orbit.contains(where: { min($0.u, $0.v) == lo && max($0.u, $0.v) == hi }) {
                orbit.append((pu, pv, mask))
            }
        }
        if !full {
            orbit.removeAll(keepingCapacity: true)
            orbit.append((u, v, 0))
            return false
        }
        // Pick the canonical representative with highest positive coordinates for exact mirror placement.
        var bestIdx = 0, bestMid = (D3(pos(orbit[0].u)) + D3(pos(orbit[0].v))) * 0.5
        for i in 1..<orbit.count {
            let mid = (D3(pos(orbit[i].u)) + D3(pos(orbit[i].v))) * 0.5
            if beforeKey(bestMid, mid) { (bestIdx, bestMid) = (i, mid) }
        }
        if bestIdx != 0 {
            let rep = orbit[bestIdx]
            let repMask = rep.mask
            orbit.removeAll(keepingCapacity: true)
            for mask in 0..<k {
                let pu = partnerOf(rep.u, mask: mask), pv = partnerOf(rep.v, mask: mask)
                let lo = min(pu, pv), hi = max(pu, pv)
                if !orbit.contains(where: { min($0.u, $0.v) == lo && max($0.u, $0.v) == hi }) {
                    orbit.append((pu, pv, mask))
                }
            }
            _ = repMask
        }
        return true
    }

    private mutating func executeSplit(_ u: Int32, _ v: Int32, hint: Int32 = -1, orbit: inout [(u: Int32, v: Int32, mask: Int)]) throws -> Int {
        if !useMirrorOrbits {
            let h = resolveEdge(u, v, hint: hint)
            guard h >= 0 else { return 0 }
            let vu = vert(u), vv = vert(v)
            let midPos = splitMidpoint(h, u, v, vu: vu, vv: vv)
            let len2 = edgeLengthSq(u, v)
            guard len2 > detailSq, splitAllowed(h, midPos: midPos, len2: len2) else { return 0 }
            let midMask = saturate((vu.w + vv.w) * 0.5)
            let midBase: V4
            if hasBase {
                let bu = base.table[Int(u) >> 8][Int(u) & 255]
                let bv = base.table[Int(v) >> 8][Int(v) & 255]
                midBase = V4((bu.xyz + bv.xyz) * 0.5, saturate((bu.w + bv.w) * 0.5))
            } else {
                midBase = V4(midPos, midMask)
            }
            _ = try splitHalfEdge(h, copy: 0, newPos: V4(midPos, midMask), newBase: midBase)
            return 1
        }
        let symmetric = buildOrbit(u, v, into: &orbit)
        // If two edges of a symmetric orbit share a triangle (straddling a mirror plane),
        // split the third (crossing) edge first so the orbit edges move into separate mirrored triangles.
        if symmetric, orbit.count > 1 {
            var baseToSplit: [(Int32, Int32)] = []
            for i in 0..<orbit.count {
                let hi = findEdge(orbit[i].u, orbit[i].v)
                guard hi >= 0 else { return 0 }
                let fi0 = SculptDynamic.faceOf(hi)
                let tw = twin(hi)
                let fi1 = tw >= 0 ? SculptDynamic.faceOf(tw) : -1
                for j in (i + 1)..<orbit.count {
                    let hj = findEdge(orbit[j].u, orbit[j].v)
                    guard hj >= 0 else { return 0 }
                    let fj0 = SculptDynamic.faceOf(hj)
                    let twj = twin(hj)
                    let fj1 = twj >= 0 ? SculptDynamic.faceOf(twj) : -1
                    let sharedFace = (fi0 == fj0 || fi0 == fj1) ? fi0 : ((fi1 >= 0 && (fi1 == fj0 || fi1 == fj1)) ? fi1 : -1)
                    if sharedFace >= 0 {
                        let t = tri(sharedFace)
                        let e0 = (orbit[i].u, orbit[i].v), e1 = (orbit[j].u, orbit[j].v)
                        for c in 0..<3 {
                            let a = t[c], b = t[c == 2 ? 0 : c + 1]
                            let isE0 = (a == e0.0 && b == e0.1) || (a == e0.1 && b == e0.0)
                            let isE1 = (a == e1.0 && b == e1.1) || (a == e1.1 && b == e1.0)
                            if !isE0 && !isE1 {
                                let lo = min(a, b), hi = max(a, b)
                                if !baseToSplit.contains(where: { $0.0 == lo && $0.1 == hi }) {
                                    baseToSplit.append((lo, hi))
                                }
                            }
                        }
                    }
                }
            }
            if !baseToSplit.isEmpty {
                var subOrbit: [(u: Int32, v: Int32, mask: Int)] = []
                var added = 0
                for (a, b) in baseToSplit where findEdge(a, b) >= 0 {
                    added += try executeSplit(a, b, orbit: &subOrbit)
                }
                if findEdge(u, v) >= 0 { added += try executeSplit(u, v, orbit: &orbit) }
                return added
            }
        }
        // Verify every edge in the orbit is live.
        for item in orbit where findEdge(item.u, item.v) < 0 { return 0 }

        let rep = orbit[0]
        let vu = vert(rep.u), vv = vert(rep.v)
        var planeMask = 0
        if symmetric {
            for bit in 0..<mirrorAxes.count {
                let m = 1 << bit
                let pu = partnerOf(rep.u, mask: m), pv = partnerOf(rep.v, mask: m)
                if (pu == rep.u && pv == rep.v) || (pu == rep.v && pv == rep.u) { planeMask |= m }
            }
        }
        let repH = findEdge(rep.u, rep.v)
        guard repH >= 0 else { return 0 }
        let midPos = snapPlane(splitMidpoint(repH, rep.u, rep.v, vu: vu, vv: vv), planeMask: planeMask)
        let len2 = edgeLengthSq(rep.u, rep.v)
        for item in orbit {
            let h = findEdge(item.u, item.v)
            guard h >= 0 else { return 0 }
            let p = item.mask == 0 ? midPos : reflect(midPos, mask: item.mask)
            guard splitAllowed(h, midPos: p, len2: len2) else { return 0 }
        }
        let midMask = saturate((vu.w + vv.w) * 0.5)
        let midBase: V4
        if hasBase {
            let bu = base.table[Int(rep.u) >> 8][Int(rep.u) & 255]
            let bv = base.table[Int(rep.v) >> 8][Int(rep.v) & 255]
            midBase = V4(snapPlane((bu.xyz + bv.xyz) * 0.5, planeMask: planeMask), saturate((bu.w + bv.w) * 0.5))
        } else {
            midBase = V4(midPos, midMask)
        }

        var created: [(v: Int32, mask: Int)] = []
        created.reserveCapacity(orbit.count)
        for item in orbit {
            let h = findEdge(item.u, item.v)
            guard h >= 0 else { continue }
            let p = item.mask == 0 ? midPos : reflect(midPos, mask: item.mask)
            let bp = item.mask == 0 ? midBase.xyz : reflect(midBase.xyz, mask: item.mask)
            let m = try splitHalfEdge(h, copy: item.mask, newPos: V4(p, midMask), newBase: V4(bp, midBase.w))
            created.append((m, item.mask))
        }
        // Register exact mirror partners among the newly created vertices.
        if symmetric, !created.isEmpty {
            let k = copies.count
            var maskToV = [Int32](repeating: -1, count: k)
            for item in created {
                for m in 0..<k where (m & ~planeMask) == (item.mask & ~planeMask) { maskToV[m] = item.v }
            }
            for item in created {
                let row = ensurePartnerRow(item.v)
                for rel in 0..<k {
                    partners[row * k + rel] = maskToV[item.mask ^ rel]
                }
            }
        }
        return created.count
    }

    private mutating func executeCollapse(_ u: Int32, _ v: Int32, hint: Int32 = -1, orbit: inout [(u: Int32, v: Int32, mask: Int)]) -> Int {
        if !useMirrorOrbits {
            let h = resolveEdge(u, v, hint: hint)
            guard h >= 0 else { return 0 }
            let ru = constraintRank(u), rv = constraintRank(v)
            if ru == 3 && rv == 3 { return 0 }
            let tw = twin(h)
            if ru == 2 && rv == 2 && tw >= 0 { return 0 }
            if (ru >= 1 && rv == 2) || (rv >= 1 && ru == 2) { return 0 }
            if ru == 1 && rv == 1 {
                guard tw >= 0 else { return 0 }
                let t0 = SculptDynamic.faceOf(h), t1 = SculptDynamic.faceOf(tw)
                if group(t0) == group(t1) && part(t0) == part(t1) { return 0 }
            }
            let tWeight: Float = ru > rv ? 0 : (rv > ru ? 1 : 0.5)
            let vu = vert(u), vv = vert(v)
            let newPos = tWeight == 0 ? vu.xyz : (tWeight == 1 ? vv.xyz : (vu.xyz + vv.xyz) * 0.5)
            guard canCollapse(h, to: newPos) else { return 0 }
            let newMask = tWeight == 0 ? vu.w : (tWeight == 1 ? vv.w : saturate((vu.w + vv.w) * 0.5))
            let newBase: V4
            if hasBase {
                let bu = base.table[Int(u) >> 8][Int(u) & 255]
                let bv = base.table[Int(v) >> 8][Int(v) & 255]
                let rb = tWeight == 0 ? bu.xyz : (tWeight == 1 ? bv.xyz : (bu.xyz + bv.xyz) * 0.5)
                newBase = V4(rb, tWeight == 0 ? bu.w : (tWeight == 1 ? bv.w : saturate((bu.w + bv.w) * 0.5)))
            } else {
                newBase = V4(newPos, newMask)
            }
            let keepA = origin(h) == u ? (1 - tWeight) : tWeight
            collapseHalfEdge(h, newPos: V4(newPos, newMask), newBase: newBase, weight: 1 - keepA)
            return 1
        }
        let symmetric = buildOrbit(u, v, into: &orbit)
        let rep = orbit[0]
        let hRep = findEdge(rep.u, rep.v)
        guard hRep >= 0 else { return 0 }
        let ru = constraintRank(rep.u), rv = constraintRank(rep.v)
        let isAttrSeam: Bool = {
            let t0 = SculptDynamic.faceOf(hRep), tw = twin(hRep)
            guard tw >= 0 else { return false }
            let t1 = SculptDynamic.faceOf(tw)
            return group(t0) != group(t1) || part(t0) != part(t1)
        }()
        if ru == 3 && rv == 3 { return 0 }
        if ru == 2 && rv == 2 && twin(hRep) >= 0 { return 0 }
        if ru == 1 && rv == 1 && !isAttrSeam { return 0 }
        if (ru >= 1 && rv == 2) || (rv >= 1 && ru == 2) { return 0 }

        var tWeight: Float = 0.5
        if ru > rv { tWeight = 0 }
        else if rv > ru { tWeight = 1 }
        else if symmetric {
            let mu = mirrorPlaneMask(rep.u), mv = mirrorPlaneMask(rep.v)
            if mu != mv {
                if (mu & mv) == mv { tWeight = 0 }
                else if (mu & mv) == mu { tWeight = 1 }
                else { return 0 }
            }
        }

        // Check whether distinct edges in the orbit share any vertex (e.g. both touch a seam vertex on x = 0).
        var sharedVertex = false
        if symmetric, orbit.count > 1 {
            for i in 0..<orbit.count {
                for j in (i + 1)..<orbit.count {
                    if orbit[i].u == orbit[j].u || orbit[i].u == orbit[j].v ||
                       orbit[i].v == orbit[j].u || orbit[i].v == orbit[j].v {
                        sharedVertex = true
                        // Only allow shared-vertex collapse when the kept position snaps strictly to the shared vertex.
                        let sharedIsU = (orbit[i].u == orbit[j].u || orbit[i].u == orbit[j].v)
                        let sharedIsV = (orbit[i].v == orbit[j].u || orbit[i].v == orbit[j].v)
                        if sharedIsU && sharedIsV { return 0 }
                        if sharedIsU && tWeight != 0 { return 0 }
                        if sharedIsV && tWeight != 1 { return 0 }
                    }
                }
            }
        }

        var planeMask = 0
        if symmetric {
            let mu = mirrorPlaneMask(rep.u), mv = mirrorPlaneMask(rep.v)
            if tWeight == 0 { planeMask = mu }
            else if tWeight == 1 { planeMask = mv }
            else {
                for bit in 0..<mirrorAxes.count {
                    let m = 1 << bit
                    let pu = partnerOf(rep.u, mask: m), pv = partnerOf(rep.v, mask: m)
                    if (pu == rep.u && pv == rep.v) || (pu == rep.v && pv == rep.u) { planeMask |= m }
                }
            }
        }
        let vu = vert(rep.u), vv = vert(rep.v)
        let rawPos = tWeight == 0 ? vu.xyz : (tWeight == 1 ? vv.xyz : (vu.xyz + vv.xyz) * 0.5)
        let newPos = snapPlane(rawPos, planeMask: planeMask)
        let newMask = tWeight == 0 ? vu.w : (tWeight == 1 ? vv.w : saturate((vu.w + vv.w) * 0.5))
        let newBase: V4
        if hasBase {
            let bu = base.table[Int(rep.u) >> 8][Int(rep.u) & 255]
            let bv = base.table[Int(rep.v) >> 8][Int(rep.v) & 255]
            let rb = tWeight == 0 ? bu.xyz : (tWeight == 1 ? bv.xyz : (bu.xyz + bv.xyz) * 0.5)
            newBase = V4(snapPlane(rb, planeMask: planeMask), tWeight == 0 ? bu.w : (tWeight == 1 ? bv.w : saturate((bu.w + bv.w) * 0.5)))
        } else {
            newBase = V4(newPos, newMask)
        }

        // Fast path: disjoint edges (verify all before mutating any).
        if !sharedVertex {
            var halfEdges: [Int32] = []
            halfEdges.reserveCapacity(orbit.count)
            for item in orbit {
                let h = findEdge(item.u, item.v)
                guard h >= 0 else { return 0 }
                // Also reject disjoint edges that share a triangle (collapsing one deletes the other).
                let f0 = SculptDynamic.faceOf(h), tw = twin(h), f1 = tw >= 0 ? SculptDynamic.faceOf(tw) : -1
                for prevH in halfEdges {
                    let pf0 = SculptDynamic.faceOf(prevH), ptw = twin(prevH), pf1 = ptw >= 0 ? SculptDynamic.faceOf(ptw) : -1
                    if f0 == pf0 || f0 == pf1 || (f1 >= 0 && (f1 == pf0 || f1 == pf1)) { return 0 }
                }
                let p = item.mask == 0 ? newPos : reflect(newPos, mask: item.mask)
                guard canCollapse(h, to: p) else { return 0 }
                halfEdges.append(h)
            }
            var kept: [(v: Int32, mask: Int, moved: Bool)] = []
            var dropped: [Int32] = []
            dropped.reserveCapacity(orbit.count)
            for (i, item) in orbit.enumerated() {
                let h = halfEdges[i]
                let p = item.mask == 0 ? newPos : reflect(newPos, mask: item.mask)
                let bp = item.mask == 0 ? newBase.xyz : reflect(newBase.xyz, mask: item.mask)
                let keepA = origin(h) == item.u ? (1 - tWeight) : tWeight
                let a = origin(h), b = target(h), moved = pos(a) != p
                collapseHalfEdge(h, newPos: V4(p, newMask), newBase: V4(bp, newBase.w), weight: 1 - keepA)
                kept.append((a, item.mask, moved))
                dropped.append(b)
            }
            for b in dropped { unlinkPartner(b) }
            if symmetric {
                for item in kept { unlinkPartner(item.v) }
                let k = copies.count
                var maskToV = [Int32](repeating: -1, count: k)
                for item in kept {
                    for m in 0..<k where (m & ~planeMask) == (item.mask & ~planeMask) { maskToV[m] = item.v }
                }
                for item in kept {
                    let row = ensurePartnerRow(item.v)
                    for rel in 0..<k { partners[row * k + rel] = maskToV[item.mask ^ rel] }
                }
            } else {
                for item in kept where item.moved { unlinkPartner(item.v) }
            }
            return kept.count
        }

        // Rare shared-vertex orbit (e.g. two mirrored edges meeting on the mirror plane): atomic with rollback.
        let mark = undoLog.count
        let eventMark = events.ops.count
        let hadTopo = anyTopologyChange
        recording = true
        var sharedDropped: [Int32] = []
        sharedDropped.reserveCapacity(orbit.count)
        for item in orbit {
            let shared = tWeight == 0 ? item.u : item.v
            let outer = tWeight == 0 ? item.v : item.u
            let h = findHalfEdge(shared, outer)
            guard h >= 0 else {
                rollback(to: mark)
                events.ops.removeLast(events.ops.count - eventMark)
                anyTopologyChange = hadTopo
                return 0
            }
            let p = item.mask == 0 ? newPos : reflect(newPos, mask: item.mask)
            guard canCollapse(h, to: p) else {
                rollback(to: mark)
                events.ops.removeLast(events.ops.count - eventMark)
                anyTopologyChange = hadTopo
                return 0
            }
            let bp = item.mask == 0 ? newBase.xyz : reflect(newBase.xyz, mask: item.mask)
            collapseHalfEdge(h, newPos: V4(p, newMask), newBase: V4(bp, newBase.w), weight: 0)
            sharedDropped.append(outer)
        }
        recording = false
        undoLog.removeLast(undoLog.count - mark)
        for v in sharedDropped { unlinkPartner(v) }
        let sharedRep = tWeight == 0 ? rep.u : rep.v
        let sharedStart = corner(sharedRep)
        if sharedStart >= 0 {
            var hs = sharedStart
            while true {
                let f = Int(UInt32(bitPattern: hs) / 3), k = Int(UInt32(bitPattern: hs) % 3)
                markModFace(f); markFlipFace(f)
                let n = twinTri(f)[k == 0 ? 2 : k - 1]
                if n < 0 || n == sharedStart { break }
                hs = n
            }
        }
        return orbit.count
    }

    private mutating func executeFlip(_ u: Int32, _ v: Int32, hint: Int32 = -1, orbit: inout [(u: Int32, v: Int32, mask: Int)]) -> Int {
        if !useMirrorOrbits {
            let h = resolveEdge(u, v, hint: hint)
            guard h >= 0 else { return 0 }
            var imp = 0.0
            guard canFlip(h, improvement: &imp) else { return 0 }
            flipHalfEdge(h)
            return 1
        }
        let symmetric = buildOrbit(u, v, into: &orbit)
        if symmetric {
            let rep = orbit[0]
            // Never flip an edge that lies inside a mirror plane (would break the symmetry seam).
            let mu = mirrorPlaneMask(rep.u), mv = mirrorPlaneMask(rep.v)
            if (mu & mv) != 0 { return 0 }
        }
        var halfEdges: [Int32] = []
        halfEdges.reserveCapacity(orbit.count)
        for item in orbit {
            let h = findEdge(item.u, item.v)
            guard h >= 0 else { return 0 }
            let f0 = SculptDynamic.faceOf(h), tw = twin(h)
            guard tw >= 0 else { return 0 }
            let f1 = SculptDynamic.faceOf(tw)
            for prevH in halfEdges {
                let pf0 = SculptDynamic.faceOf(prevH), pf1 = SculptDynamic.faceOf(twin(prevH))
                if f0 == pf0 || f0 == pf1 || f1 == pf0 || f1 == pf1 { return 0 }
            }
            var imp = 0.0
            guard canFlip(h, improvement: &imp) else { return 0 }
            halfEdges.append(h)
        }
        for h in halfEdges { flipHalfEdge(h) }
        return halfEdges.count
    }

    /// Subtle tangential smoothing on touched interior vertices to lift minimum angles without shrinking.
    private mutating func tangentialRelax() {
        var uniqueVerts: [Int32] = []
        uniqueVerts.reserveCapacity(touchedVertices.count)
        let slotCount = d.vertexSlotCount
        let corners = d.vertexCorner
        for v in touchedVertices {
            let i = Int(v)
            if i < slotCount, corners[i] >= 0 { uniqueVerts.append(v) }
        }
        guard !uniqueVerts.isEmpty else { return }
        if useMirrorOrbits { uniqueVerts.sort() }
        let verts = vertices, faces = d.faces, twins = d.twins, grps = groups, parts = d.parts
        let hasParts = self.hasParts, hasGroupFilter = self.hasGroupFilter
        let openGroups = region.openGroups, homeGroups = region.homeGroups, onlyGroup = region.onlyGroup
        let spheres = region.spheres, posSnap = d.positionSnap, areaSnap = d.areaSnap, areaEps = self.areaEps
        let mirrorCheck = useMirrorOrbits
        let alpha: Float = 0.35
        @Sendable func relaxOne(_ v: Int32) -> (v: Int32, p: V3)? {
            let vv = verts[Int(v)]
            guard vv.w < 1 else { return nil }
            let start = corners[Int(v)]
            guard start >= 0 else { return nil }
            let p = vv.xyz
            var inside = false
            for s in spheres {
                let d = p - s.center
                if dot(d, d) <= s.radius * s.radius { inside = true; break }
            }
            guard inside else { return nil }
            var sum = SculptSum(snap: posSnap), count = 0
            var nSum = SculptSum(snap: areaSnap)
            var h = start, prevN = D3.zero, firstN = D3.zero
            var minCos2 = 1.0
            var firstG: Int32 = 0, firstP: UInt16 = 0
            while true {
                let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                let g = grps[f], pt = hasParts ? parts[f] : 0
                if hasGroupFilter {
                    if let only = onlyGroup, g != only { return nil }
                    if let open = openGroups {
                        let gi = Int(g)
                        if gi < 0 || gi >= open.count || !open[gi] { return nil }
                    }
                    if let homes = homeGroups, !homes.contains(g) { return nil }
                }
                if count == 0 {
                    firstG = g; firstP = pt
                } else if g != firstG || pt != firstP {
                    return nil
                }
                let t = faces[f]
                let u = t[k == 2 ? 0 : k + 1], w = t[k == 0 ? 2 : k - 1]
                let pu = verts[Int(u)].xyz, pw = verts[Int(w)].xyz
                sum.add(pu)
                count += 1
                let fn = cross(pu - p, pw - p)
                nSum.add(fn)
                let fnd = D3(fn), fn2 = (fnd * fnd).sum()
                if fn2 > areaEps {
                    let prev2 = (prevN * prevN).sum()
                    if prev2 > areaEps {
                        let dp = (prevN * fnd).sum()
                        if dp <= 0 { return nil }
                        let c2 = (dp * dp) / (prev2 * fn2)
                        if c2 < 0.49 { return nil }
                        if c2 < minCos2 { minCos2 = c2 }
                    } else {
                        firstN = fnd
                    }
                    prevN = fnd
                }
                let n = twins[f][k == 0 ? 2 : k - 1]
                if n < 0 { return nil }
                if n == start { break }
                h = n
            }
            let first2 = (firstN * firstN).sum(), last2 = (prevN * prevN).sum()
            if count > 1, first2 > areaEps, last2 > areaEps {
                let dp = (prevN * firstN).sum()
                if dp <= 0 { return nil }
                let c2 = (dp * dp) / (last2 * first2)
                if c2 < 0.49 { return nil }
                if c2 < minCos2 { minCos2 = c2 }
            }
            guard count > 0 else { return nil }
            let nt = nSum.total, n2 = (nt * nt).sum()
            guard n2 > 0 else { return nil }
            let normal = V3(nt / n2.squareRoot())
            let avg = V3(sum.total / Double(count))
            let pull = avg - p
            let tangent = pull - normal * dot(pull, normal)
            let step = (minCos2 < 0.92 ? alpha * Float((minCos2 - 0.49) / 0.43) : alpha) * (1 - vv.w)
            let next = p + tangent * step
            guard next != p else { return nil }
            let pn = D3(next), pd = D3(p)
            @inline(__always) func x3(_ a: D3, _ b: D3) -> D3 {
                D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
            }
            h = start
            while true {
                let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                let t = faces[f]
                let pu = D3(verts[Int(t[k == 2 ? 0 : k + 1])].xyz)
                let pw = D3(verts[Int(t[k == 0 ? 2 : k - 1])].xyz)
                let nOld = x3(pu - pd, pw - pd), nNew = x3(pu - pn, pw - pn)
                let aOld = (nOld * nOld).sum(), aNew = (nNew * nNew).sum()
                guard aNew > areaEps * 4, aNew >= aOld * 0.25, (nOld * nNew).sum() > 0 else { return nil }
                let n = twins[f][k == 0 ? 2 : k - 1]
                if n < 0 || n == start { break }
                h = n
            }
            return (v, next)
        }
        var moves: [(v: Int32, p: V3)] = []
        let chunk = 256
        if uniqueVerts.count > 1024 {
            let list = uniqueVerts
            let blocks = (list.count + chunk - 1) / chunk
            let perBlock = formParallelMap(blocks, threads: sculptWorkers(blocks)) { b -> [(v: Int32, p: V3)] in
                let lo = b * chunk, hi = min(list.count, lo + chunk)
                var local: [(v: Int32, p: V3)] = []
                for i in lo..<hi {
                    if let m = relaxOne(list[i]) { local.append(m) }
                }
                return local
            }
            for local in perBlock { moves.append(contentsOf: local) }
        } else {
            moves.reserveCapacity(uniqueVerts.count)
            for v in uniqueVerts {
                if let m = relaxOne(v) { moves.append(m) }
            }
        }
        if mirrorCheck {
            let k = copies.count
            let moveTag = nextTick(), doneTag = nextTick()
            for m in moves { vertPtr[Int(m.v)] = moveTag }
            let symTol = max(1e-5, min(region.detailSize, max(d.edgeLength, 1e-4)) * 1e-2)
            let symTol2 = symTol * symTol
            for m in moves {
                guard vertPtr[Int(m.v)] == moveTag, mirrorPlaneMask(m.v) == 0 else { continue }
                let pm = pos(m.v)
                var canonical = true, valid = true, paired = 0
                for mask in 1..<k {
                    let u = partnerOf(m.v, mask: mask)
                    if u < 0 { continue }
                    paired += 1
                    guard u != m.v, partnerOf(u, mask: mask) == m.v, vertPtr[Int(u)] == moveTag else {
                        valid = false; break
                    }
                    let pu = pos(u), diff = reflect(pm, mask: mask) - pu
                    guard dot(diff, diff) <= symTol2 else { valid = false; break }
                    if beforeKey(D3(pm), D3(pu)) { canonical = false; break }
                }
                guard valid, canonical else { continue }
                if paired == 0 {
                    setVert(m.v, V4(m.p, vert(m.v).w))
                    vertPtr[Int(m.v)] = doneTag
                    continue
                }
                guard paired == k - 1 else { continue }
                setVert(m.v, V4(m.p, vert(m.v).w))
                vertPtr[Int(m.v)] = doneTag
                for mask in 1..<k {
                    let u = partnerOf(m.v, mask: mask)
                    setVert(u, V4(reflect(m.p, mask: mask), vert(u).w))
                    vertPtr[Int(u)] = doneTag
                }
            }
        } else {
            for m in moves {
                setVert(m.v, V4(m.p, vert(m.v).w))
            }
        }
    }

    // MARK: Finalize normals, BVHs and update record

    private mutating func finalize(_ sculpt: inout Sculpt) {
        scratch.tick = tick
        scratch.activeVPage = activeVPage
        scratch.activeFPage = activeFPage
        guard !dirtyVPages.isEmpty || !dirtyFPages.isEmpty else {
            sculpt.dynamic = d
            sculpt.vertices = vertices
            sculpt.normals = normals
            sculpt.groups = groups
            sculpt.base = hasBase ? base : vertices
            return
        }
        if anyTopologyChange { d.topologyVersion &+= 1 }
        // Expand touched vertices by 1-ring for normal recomputation and collect affected face pages.
        let nTag = nextTick()
        scratch.tick = tick
        var normalVerts: [Int32] = []
        normalVerts.reserveCapacity(touchedVertices.count * 6)
        let vPtr = vertPtr
        for v in touchedVertices {
            guard Int(v) < d.vertexSlotCount, corner(v) >= 0 else { continue }
            if vPtr[Int(v)] != nTag {
                vPtr[Int(v)] = nTag
                normalVerts.append(v)
            }
            let start = corner(v)
            var h = start
            while true {
                let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                markDirtyF(f >> 8)
                let t = tri(f)
                let u = t[k == 2 ? 0 : k + 1]
                if vPtr[Int(u)] != nTag {
                    vPtr[Int(u)] = nTag
                    normalVerts.append(u)
                }
                let prevK = k == 0 ? 2 : k - 1
                let n = twinTri(f)[prevK]
                if n < 0 {
                    let last = t[prevK]
                    if vPtr[Int(last)] != nTag {
                        vPtr[Int(last)] = nTag
                        normalVerts.append(last)
                    }
                    break
                }
                if n == start { break }
                h = n
            }
        }
        for v in normalVerts { markDirtyV(Int(v) >> 8) }
        // Own normal pages for all vertices whose normal will be recomputed.
        for vp in dirtyVPages { ownV(vp) }
        let areaSnap = d.areaSnap
        if normalVerts.count > 1024 {
            let verts = vertices, faces = d.faces, twins = d.twins, corners = d.vertexCorner
            nonisolated(unsafe) let normTable = normals.table
            let list = normalVerts, chunk = 256, blocks = (list.count + chunk - 1) / chunk
            _ = formParallelMap(blocks, threads: sculptWorkers(blocks)) { b -> Int in
                let lo = b * chunk, hi = min(list.count, lo + chunk)
                for i in lo..<hi {
                    let v = Int(list[i])
                    let p = verts[v].xyz, start = corners[v]
                    var sum = SculptSum(snap: areaSnap), h = start
                    while true {
                        let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                        let t = faces[f]
                        let a = verts[Int(t[k == 2 ? 0 : k + 1])].xyz - p
                        let c = verts[Int(t[k == 0 ? 2 : k - 1])].xyz - p
                        sum.add(cross(a, c))
                        let n = twins[f][k == 0 ? 2 : k - 1]
                        if n < 0 || n == start { break }
                        h = n
                    }
                    let total = sum.total, size = (total * total).sum()
                    if size > 0 { normTable[v >> 8][v & 255] = V3(total / size.squareRoot()) }
                }
                return 0
            }
        } else {
            for v in normalVerts {
                let p = pos(v), start = corner(v)
                var sum = SculptSum(snap: areaSnap), h = start
                while true {
                    let f = Int(UInt32(bitPattern: h) / 3), k = Int(UInt32(bitPattern: h) % 3)
                    let t = tri(f)
                    let a = pos(t[k == 2 ? 0 : k + 1]) - p, b = pos(t[k == 0 ? 2 : k - 1]) - p
                    sum.add(cross(a, b))
                    let n = twinTri(f)[k == 0 ? 2 : k - 1]
                    if n < 0 || n == start { break }
                    h = n
                }
                let total = sum.total, size = (total * total).sum()
                if size > 0 { normals.table[Int(v) >> 8][Int(v) & 255] = V3(total / size.squareRoot()) }
            }
        }
        // Incrementally update vertex and face BVHs for dirty & newly added pages only.
        for p in newVPages { markDirtyV(p) }
        for p in newFPages { markDirtyF(p) }
        dirtyVPages.sort()
        dirtyFPages.sort()
        var box = RayBounds()
        let vList = dirtyVPages, fList = dirtyFPages, verts = vertices
        let (vBoxes, fBoxes): ([RayBounds], [RayBounds]) = {
            let snap = d
            let vb = vList.count > 32
                ? formParallelMap(vList.count, threads: sculptWorkers(vList.count)) { snap.vertexPageBox(vList[$0], vertices: verts) }
                : vList.map { snap.vertexPageBox($0, vertices: verts) }
            let fb = fList.count > 32
                ? formParallelMap(fList.count, threads: sculptWorkers(fList.count)) { snap.facePageBox(fList[$0], vertices: verts) }
                : fList.map { snap.facePageBox($0, vertices: verts) }
            return (vb, fb)
        }()
        for i in vList.indices {
            box.include(vBoxes[i])
            d.vertexBVH.set(page: vList[i], box: vBoxes[i])
        }
        for i in fList.indices {
            box.include(fBoxes[i])
            d.faceBVH.set(page: fList[i], box: fBoxes[i])
        }
        var update = SculptUpdate()
        update.vertexPages = dirtyVPages
        update.facePages = dirtyFPages
        update.trianglePages = dirtyFPages
        update.topologyChanged = anyTopologyChange
        update.moved = anyTopologyChange || !dirtyVPages.isEmpty
        if box.low.x <= box.high.x { update.bounds = (box.low, box.high) }
        events.update = update
        events.anyTopologyChange = anyTopologyChange

        sculpt.dynamic = d
        sculpt.vertices = vertices
        sculpt.normals = normals
        sculpt.groups = groups
        sculpt.base = hasBase ? base : vertices
        sculpt.digests.markDynamic(vertices: dirtyVPages, faces: dirtyFPages, groups: dirtyFPages)
    }
}

extension SculptDynamic {
    static func emptyPlaceholder() -> SculptDynamic {
        SculptDynamic(
            faces: SculptPages(count: 0, repeating: .dead),
            twins: SculptPages(count: 0, repeating: .dead),
            vertexCorner: SculptPages(count: 0, repeating: -1),
            parts: SculptPages(count: 0, repeating: 0),
            vertexLive: SculptPages(count: 0, repeating: 0),
            triangleLive: SculptPages(count: 0, repeating: 0),
            liveVertexCount: 0, liveFaceCount: 0,
            faceBVH: SculptDynamicBVH(), vertexBVH: SculptDynamicBVH(),
            positionSnap: 0, areaSnap: 0, edgeLength: 1
        )
    }
}

// MARK: Parallel detailFlood

extension Sculpt {
    /// Bring the whole surface (or unmasked / selected groups) to one target detail size.
    /// Uses parallel red-green (1-to-2 / 1-to-3 / 1-to-4) subdivision for splitting so
    /// million-triangle surfaces refine in well under a second.
    @discardableResult
    public mutating func apply(_ flood: SculptDetailFlood) throws -> SculptChange {
        try flood.validate()
        let before = self
        var work = self
        if work.dynamic == nil {
            _ = try work.enableDynamicTopology(symmetry: flood.symmetry)
        }
        let open: [Bool]? = flood.groups.map { list in
            var flags = [Bool](repeating: false, count: Int(list.max() ?? 0) + 1)
            for g in list { flags[Int(g)] = true }
            return flags
        }
        let threads = min(64, max(1, SculptThreads.limit ?? ProcessInfo.processInfo.activeProcessorCount))
        let doSplit = flood.mode == .refine || flood.mode == .both
        let doCoarsen = flood.mode == .coarsen || flood.mode == .both
        let detailSq = Double(flood.size) * Double(flood.size)
        let collapseSize = flood.size * flood.collapseRatio

        // Fast parallel subdivision passes while edges exceed `flood.size`.
        if doSplit {
            for _ in 0..<flood.passes {
                let changed = try work.parallelSplitPass(detailSq: detailSq, symmetry: flood.symmetry, open: open, threads: threads)
                if !changed { break }
            }
        }
        // Coarsen / flip passes (skipping expensive full-mesh remesh when nothing needs coarsening on huge surfaces).
        if doCoarsen || (doSplit && flood.passes > 1 && work.faceCount <= 250_000) {
            var needsRemesh = true
            if doSplit && work.faceCount > 250_000, let d = work.dynamic {
                let collapseSq = Double(collapseSize) * Double(collapseSize)
                let faces = d.faces, twins = d.twins, verts = work.vertices
                let shorts = formParallelMap(d.facePageCount, threads: threads) { fp -> Bool in
                    for f in faces.range(fp) {
                        let t = faces[f]
                        guard t.x >= 0 else { continue }
                        let tw = twins[f], h0 = Int32(3 * f)
                        for k in 0..<3 where tw[k] < 0 || h0 + Int32(k) < tw[k] {
                            let a = verts[Int(t[k])], b = verts[Int(t[k == 2 ? 0 : k + 1])]
                            let dx = Double(b.x) - Double(a.x), dy = Double(b.y) - Double(a.y), dz = Double(b.z) - Double(a.z)
                            if dx * dx + dy * dy + dz * dz < collapseSq { return true }
                        }
                    }
                    return false
                }
                needsRemesh = shorts.contains(true)
            }
            if needsRemesh {
                let b = work.bounds
                let center = (b.low + b.high) * 0.5
                let radius = length(b.high - center) + flood.size * 4
                let mode: SculptDetail.Mode = doCoarsen ? (doSplit ? .both : .coarsen) : .refine
                let passes = doCoarsen ? min(flood.passes, 6) : 1
                let region = SculptRemeshRegion(
                    spheres: [(center, radius, .zero)],
                    detailSize: flood.size,
                    collapseSize: collapseSize,
                    mode: mode,
                    symmetry: flood.symmetry,
                    openGroups: open,
                    homeGroups: nil,
                    holdBorders: flood.holdBorders,
                    frontOnly: false,
                    maxRounds: passes,
                    flipPasses: 2,
                    recordEvents: false,
                    onlyGroup: nil
                )
                let scratch = SculptDynamicScratch()
                _ = try SculptDynamicRemesher.remesh(&work, region: region, scratch: scratch)
            }
        }
        let change = SculptChange(from: before, to: &work)
        self = work
        return change
    }

    /// One parallel red-green subdivision pass splitting every canonical undirected edge longer
    /// than `sqrt(detailSq)`. Returns true if at least one edge was split.
    private mutating func parallelSplitPass(detailSq: Double, symmetry: BrushSymmetry, open: [Bool]?, threads: Int) throws -> Bool {
        guard let d = dynamic else { return false }
        let m = d.faceSlotCount, n = d.vertexSlotCount, fpCount = d.facePageCount
        let hasParts = d.parts.count > 0, hasBase = storesBase
        let mirrorAxes = ["x", "y", "z"].enumerated().filter { symmetry.mirror.contains($0.element) }.map(\.offset)
        let pivot = symmetry.pivot
        let faces = d.faces, twins = d.twins, verts = vertices, grps = groups, basePages = base

        // 1. Mark half-edges whose undirected edge needs splitting (in parallel by triangle page).
        let marks = SculptArray<UInt8>(count: m, 0)
        let pageSplits = formParallelMap(fpCount, threads: threads) { fp -> Int in
            var count = 0
            for f in faces.range(fp) {
                let t = faces[f]
                guard t.x >= 0 else { continue }
                let g0 = grps[f]
                let fOk = open.map { Int(g0) < $0.count && $0[Int(g0)] } ?? true
                guard fOk else { continue }
                let tw = twins[f]
                var bits: UInt8 = 0
                for k in 0..<3 {
                    let h = Int32(3 * f + k)
                    let g = tw[k]
                    if g >= 0 {
                        if g < h { continue }
                        let og = grps[SculptDynamic.faceOf(g)]
                        if let open, !(Int(og) < open.count && open[Int(og)]) { continue }
                    }
                    let a = verts[Int(t[k])], b = verts[Int(t[k == 2 ? 0 : k + 1])]
                    if a.w >= 1 && b.w >= 1 { continue }
                    let dx = abs(Double(b.x) - Double(a.x)), dy = abs(Double(b.y) - Double(a.y)), dz = abs(Double(b.z) - Double(a.z))
                    if dx * dx + dy * dy + dz * dz > detailSq {
                        bits |= 1 << UInt8(k)
                        count += 1
                    }
                }
                marks.base[f] = bits
            }
            return count
        }
        var totalSplits = 0
        var pageOffset = [Int](repeating: 0, count: fpCount + 1)
        for p in 0..<fpCount {
            pageOffset[p] = totalSplits
            totalSplits += pageSplits[p]
        }
        pageOffset[fpCount] = totalSplits
        guard totalSplits > 0 else { return false }

        // 2. If mirror symmetry is active, check for triangles with 2 split edges that straddle a mirror plane
        // symmetrically, and also split their 3rd edge so they subdivide 1-to-4 symmetrically.
        var extraSplits: [Int32] = []
        if !mirrorAxes.isEmpty {
            let newMid: (Int) -> Int = { f in
                let tw = twins[f]
                var mask: UInt8 = marks[f]
                for k in 0..<3 where tw[k] >= 0 && (marks[SculptDynamic.faceOf(tw[k])] & (1 << UInt8(SculptDynamic.localOf(tw[k])))) != 0 {
                    mask |= 1 << UInt8(k)
                }
                return Int(mask)
            }
            for f in 0..<m where faces[f].x >= 0 {
                let mask = newMid(f)
                guard mask.nonzeroBitCount == 2 else { continue }
                let unsplit = mask == 3 ? 2 : (mask == 5 ? 1 : 0)
                let t = faces[f]
                let a = verts[Int(t[unsplit])].xyz, b = verts[Int(t[unsplit == 2 ? 0 : unsplit + 1])].xyz
                let c = verts[Int(t[unsplit == 0 ? 2 : unsplit - 1])].xyz
                var symmetric = false
                for axis in mirrorAxes {
                    let piv = pivot[axis]
                    let ca = abs(c[axis] - piv), ab = abs((a[axis] - piv) + (b[axis] - piv))
                    if ca <= 1e-6 && ab <= 1e-6 && abs(a[axis] - b[axis]) > 1e-6 { symmetric = true; break }
                }
                guard symmetric else { continue }
                let h = Int32(3 * f + unsplit), g = twins[f][unsplit]
                let canon = (g >= 0 && g < h) ? g : h
                if (marks[SculptDynamic.faceOf(canon)] & (1 << UInt8(SculptDynamic.localOf(canon)))) == 0 {
                    marks.base[SculptDynamic.faceOf(canon)] |= 1 << UInt8(SculptDynamic.localOf(canon))
                    extraSplits.append(canon)
                }
            }
            if !extraSplits.isEmpty {
                totalSplits = 0
                for p in 0..<fpCount {
                    pageOffset[p] = totalSplits
                    var c = 0
                    for f in faces.range(p) { c += Int(marks[f].nonzeroBitCount) }
                    totalSplits += c
                }
                pageOffset[fpCount] = totalSplits
            }
        }

        let newVCount = n + totalSplits
        guard newVCount <= Self.maximumVertices else {
            throw ModelingError("detailFlood would produce \(newVCount) vertices; a sculpt holds at most \(Self.maximumVertices)")
        }

        // 3. Assign midpoint vertex indices and compute midpoint positions/masks/base in parallel.
        let edgeVert = SculptArray<Int32>(count: 3 * m, -1)
        var nextVerts = verts
        nextVerts.resize(to: newVCount, repeating: .zero)
        var nextBase = hasBase ? basePages : nextVerts
        if hasBase { nextBase.resize(to: newVCount, repeating: .zero) }
        // Own all newly added pages before writing in parallel.
        let firstNewVP = n >> 8
        for p in firstNewVP..<nextVerts.pages.count {
            nextVerts.own(p)
            if hasBase { nextBase.own(p) }
        }
        nonisolated(unsafe) let vOut = nextVerts.table
        nonisolated(unsafe) let bOut = nextBase.table
        let offsets = pageOffset
        sculptParallel(fpCount, grain: 8) { fp in
            var cur = n + offsets[fp]
            for f in faces.range(fp) {
                let bits = marks[f]
                guard bits != 0 else { continue }
                let t = faces[f]
                for k in 0..<3 where (bits & (1 << UInt8(k))) != 0 {
                    let a = verts[Int(t[k])], b = verts[Int(t[k == 2 ? 0 : k + 1])]
                    var mid = (a.xyz + b.xyz) * 0.5
                    for axis in mirrorAxes {
                        let piv = pivot[axis]
                        if abs((a[axis] - piv) + (b[axis] - piv)) <= 1e-6 * max(1, abs(a[axis]) + abs(b[axis])) {
                            mid[axis] = piv == 0 ? 0 : piv
                        }
                    }
                    let mask = saturate((a.w + b.w) * 0.5)
                    vOut[cur >> 8][cur & 255] = V4(mid, mask)
                    if hasBase {
                        let ba = basePages[Int(t[k])], bb = basePages[Int(t[k == 2 ? 0 : k + 1])]
                        bOut[cur >> 8][cur & 255] = V4((ba.xyz + bb.xyz) * 0.5, saturate((ba.w + bb.w) * 0.5))
                    }
                    edgeVert.base[3 * f + k] = Int32(cur)
                    cur += 1
                }
            }
        }
        if !hasBase { nextBase = nextVerts }

        // 4. Mirror midpoint vertex IDs across twins and count output triangles per page.
        let pageTriCounts = formParallelMap(fpCount, threads: threads) { fp -> Int in
            var count = 0
            for f in faces.range(fp) {
                guard faces[f].x >= 0 else { continue }
                let tw = twins[f]
                var c = 1
                for k in 0..<3 {
                    var mv = edgeVert[3 * f + k]
                    if mv < 0, tw[k] >= 0 {
                        mv = edgeVert[Int(tw[k])]
                        if mv >= 0 { edgeVert.base[3 * f + k] = mv }
                    }
                    if mv >= 0 { c += 1 }
                }
                count += c
            }
            return count
        }
        var totalTris = 0
        var triOffset = [Int](repeating: 0, count: fpCount + 1)
        for p in 0..<fpCount {
            triOffset[p] = totalTris
            totalTris += pageTriCounts[p]
        }
        triOffset[fpCount] = totalTris
        guard totalTris <= 2 * Self.maximumVertices else {
            throw ModelingError("detailFlood would produce \(totalTris) triangles; a sculpt holds at most \(2 * Self.maximumVertices)")
        }

        // 5. Emit subdivided triangles, groups, parts and internal twins in parallel.
        let nextFaces = SculptPages<SculptTri>(count: totalTris, repeating: .dead)
        let nextTwins = SculptPages<SculptTri>(count: totalTris, repeating: .dead)
        let nextGroups = SculptPages<Int32>(count: totalTris, repeating: 0)
        let nextParts = SculptPages<UInt16>(count: hasParts ? totalTris : 0, repeating: 0)
        let child0 = SculptArray<Int32>(count: 3 * m, -1)
        let child1 = SculptArray<Int32>(count: 3 * m, -1)
        nonisolated(unsafe) let fOut = nextFaces.table
        nonisolated(unsafe) let tOut = nextTwins.table
        nonisolated(unsafe) let gOut = nextGroups.table
        nonisolated(unsafe) let pOut = nextParts.table
        let oldParts = d.parts
        let tOffsets = triOffset
        let finalVerts = nextVerts

        sculptParallel(fpCount, grain: 8) { fp in
            var out = tOffsets[fp]
            @inline(__always) func put(_ idx: Int, _ tri: SculptTri, _ g: Int32, _ pt: UInt16) {
                fOut[idx >> 8][idx & 255] = tri
                gOut[idx >> 8][idx & 255] = g
                if hasParts { pOut[idx >> 8][idx & 255] = pt }
            }
            @inline(__always) func link(_ a: Int32, _ b: Int32) {
                tOut[SculptDynamic.faceOf(a) >> 8][SculptDynamic.faceOf(a) & 255][SculptDynamic.localOf(a)] = b
                tOut[SculptDynamic.faceOf(b) >> 8][SculptDynamic.faceOf(b) & 255][SculptDynamic.localOf(b)] = a
            }
            for f in faces.range(fp) {
                let t = faces[f]
                guard t.x >= 0 else { continue }
                let g = grps[f], pt: UInt16 = hasParts ? oldParts[f] : 0
                let m0 = edgeVert[3 * f], m1 = edgeVert[3 * f + 1], m2 = edgeVert[3 * f + 2]
                let mask = (m0 >= 0 ? 1 : 0) | (m1 >= 0 ? 2 : 0) | (m2 >= 0 ? 4 : 0)
                let cnt = mask.nonzeroBitCount
                if cnt == 0 {
                    put(out, t, g, pt)
                    let e = Int32(3 * out)
                    child0.base[3 * f] = e; child0.base[3 * f + 1] = e + 1; child0.base[3 * f + 2] = e + 2
                    out += 1
                } else if cnt == 1 {
                    let s = mask == 1 ? 0 : (mask == 2 ? 1 : 2)
                    let s1 = (s + 1) % 3, s2 = (s + 2) % 3
                    let v0 = t[s], v1 = t[s1], v2 = t[s2], mv = edgeVert[3 * f + s]
                    let i0 = out, i1 = out + 1
                    put(i0, SculptTri(v0, mv, v2), g, pt)
                    put(i1, SculptTri(mv, v1, v2), g, pt)
                    let e0 = Int32(3 * i0), e1 = Int32(3 * i1)
                    link(e0 + 1, e1 + 2)
                    child0.base[3 * f + s] = e0; child1.base[3 * f + s] = e1
                    child0.base[3 * f + s1] = e1 + 1
                    child0.base[3 * f + s2] = e0 + 2
                    out += 2
                } else if cnt == 2 {
                    let u = mask == 3 ? 2 : (mask == 5 ? 1 : 0)
                    let s0 = (u + 1) % 3, s1 = (u + 2) % 3
                    let v0 = t[s0], v1 = t[s1], v2 = t[u]
                    let mv0 = edgeVert[3 * f + s0], mv1 = edgeVert[3 * f + s1]
                    let choice = SculptDynamic.quadSplitChoice(finalVerts[Int(v0)].xyz, finalVerts[Int(mv0)].xyz,
                                                               finalVerts[Int(mv1)].xyz, finalVerts[Int(v2)].xyz,
                                                               symmetry: symmetry)
                    let i0 = out, i1 = out + 1, i2 = out + 2
                    put(i0, SculptTri(mv0, v1, mv1), g, pt)
                    let e0 = Int32(3 * i0), e1 = Int32(3 * i1), e2 = Int32(3 * i2)
                    if choice == 0 {
                        put(i1, SculptTri(v0, mv0, mv1), g, pt)
                        put(i2, SculptTri(v0, mv1, v2), g, pt)
                        link(e0 + 2, e1 + 1); link(e1 + 2, e2)
                        child0.base[3 * f + s0] = e1; child1.base[3 * f + s0] = e0
                        child0.base[3 * f + s1] = e0 + 1; child1.base[3 * f + s1] = e2 + 1
                        child0.base[3 * f + u] = e2 + 2
                    } else {
                        put(i1, SculptTri(v0, mv0, v2), g, pt)
                        put(i2, SculptTri(mv0, mv1, v2), g, pt)
                        link(e0 + 2, e2); link(e1 + 1, e2 + 2)
                        child0.base[3 * f + s0] = e1; child1.base[3 * f + s0] = e0
                        child0.base[3 * f + s1] = e0 + 1; child1.base[3 * f + s1] = e2 + 1
                        child0.base[3 * f + u] = e1 + 2
                    }
                    out += 3
                } else {
                    let i0 = out, i1 = out + 1, i2 = out + 2, i3 = out + 3
                    put(i0, SculptTri(t.x, m0, m2), g, pt)
                    put(i1, SculptTri(m0, t.y, m1), g, pt)
                    put(i2, SculptTri(m2, m1, t.z), g, pt)
                    put(i3, SculptTri(m0, m1, m2), g, pt)
                    let e0 = Int32(3 * i0), e1 = Int32(3 * i1), e2 = Int32(3 * i2), e3 = Int32(3 * i3)
                    link(e0 + 1, e3 + 2); link(e1 + 2, e3); link(e2, e3 + 1)
                    child0.base[3 * f] = e0; child1.base[3 * f] = e1
                    child0.base[3 * f + 1] = e1 + 1; child1.base[3 * f + 1] = e2 + 1
                    child0.base[3 * f + 2] = e2 + 2; child1.base[3 * f + 2] = e0 + 2
                    out += 4
                }
            }
        }

        // 6. Stitch external twins in parallel using direct Int32 stores so sibling fields never race.
        nonisolated(unsafe) let tInt32 = nextTwins.table.map { UnsafeMutableRawPointer($0).assumingMemoryBound(to: Int32.self) }
        sculptParallel(fpCount, grain: 16) { fp in
            @inline(__always) func set(_ h: Int32, _ v: Int32) {
                let f = SculptDynamic.faceOf(h), k = SculptDynamic.localOf(h)
                tInt32[f >> 8][(f & 255) * 3 + k] = v
            }
            for f in faces.range(fp) where faces[f].x >= 0 {
                let tw = twins[f]
                for k in 0..<3 {
                    let g = tw[k]
                    guard g >= 0 else { continue }
                    let h = 3 * f + k
                    let c0 = child0[h], c1 = child1[h]
                    let g0 = child0[Int(g)], g1 = child1[Int(g)]
                    if c1 < 0 { set(c0, g0) }
                    else { set(c0, g1); set(c1, g0) }
                }
            }
        }

        // 7. Assign canonical outgoing corner per vertex (single linear pass, border corners win).
        let nextCorners = SculptPages<Int32>(count: newVCount, repeating: -1)
        let cTable = nextCorners.table, ft = nextFaces.table, tt = nextTwins.table
        for f in 0..<totalTris {
            let t = ft[f >> 8][f & 255], tw = tt[f >> 8][f & 255]
            let h0 = Int32(3 * f)
            for k in 0..<3 {
                let v = Int(t[k]), h = h0 + Int32(k)
                if tw[k] < 0 || cTable[v >> 8][v & 255] < 0 { cTable[v >> 8][v & 255] = h }
            }
        }
        // 8. Live counts, BVHs and normals in parallel.
        let newVP = nextVerts.pages.count, newFP = nextFaces.pages.count
        let vLive = SculptPages<UInt16>(count: newVP, repeating: 0)
        let fLive = SculptPages<UInt16>(count: newFP, repeating: 0)
        let vStats = formParallelMap(newVP, threads: threads) { p -> (UInt16, RayBounds) in
            var cnt: UInt16 = 0, b = RayBounds()
            for v in finalVerts.range(p) where nextCorners[v] >= 0 {
                cnt += 1
                b.include(finalVerts[v].xyz)
            }
            return (cnt, b)
        }
        for p in 0..<newVP { vLive.table[p >> 8][p & 255] = vStats[p].0 }
        let fStats = formParallelMap(newFP, threads: threads) { p -> (UInt16, RayBounds, Double, Int) in
            var cnt: UInt16 = 0, b = RayBounds(), eSum = 0.0, eCnt = 0
            for f in nextFaces.range(p) {
                let t = nextFaces[f]
                guard t.x >= 0 else { continue }
                cnt += 1
                let pa = finalVerts[Int(t.x)].xyz, pb = finalVerts[Int(t.y)].xyz, pc = finalVerts[Int(t.z)].xyz
                b.include(pa); b.include(pb); b.include(pc)
                let tw = nextTwins[f], h0 = Int32(3 * f)
                if tw.x < 0 || h0 < tw.x { let dd = D3(pb) - D3(pa); eSum += (dd * dd).sum().squareRoot(); eCnt += 1 }
                if tw.y < 0 || h0 + 1 < tw.y { let dd = D3(pc) - D3(pb); eSum += (dd * dd).sum().squareRoot(); eCnt += 1 }
                if tw.z < 0 || h0 + 2 < tw.z { let dd = D3(pa) - D3(pc); eSum += (dd * dd).sum().squareRoot(); eCnt += 1 }
            }
            return (cnt, b, eSum, eCnt)
        }
        for p in 0..<newFP { fLive.table[p >> 8][p & 255] = fStats[p].0 }
        let liveV = vStats.reduce(0) { $0 + Int($1.0) }
        let eSum = fStats.reduce(0.0) { $0 + $1.2 }, eCnt = fStats.reduce(0) { $0 + $1.3 }
        let meanEdge = eCnt > 0 ? Float(eSum / Double(eCnt)) : d.edgeLength

        let nextDyn = SculptDynamic(
            faces: nextFaces, twins: nextTwins, vertexCorner: nextCorners, parts: nextParts,
            vertexLive: vLive, triangleLive: fLive,
            liveVertexCount: liveV, liveFaceCount: totalTris,
            faceBVH: SculptDynamicBVH(boxes: fStats.map(\.1)),
            vertexBVH: SculptDynamicBVH(boxes: vStats.map(\.1)),
            positionSnap: d.positionSnap, areaSnap: d.areaSnap, edgeLength: meanEdge
        )
        self = Sculpt(dynamic: nextDyn, vertices: finalVerts, groups: nextGroups, base: nextBase)
        return true
    }
}
