import Foundation
import Dispatch

struct TerrainPart {
    let mesh: Mesh
    let material: Material
    let center: D3
    var soil, paving: Mesh?
}

/// Nested, camera-following grids with a fixed working set. All absolute positions,
/// including the origins of the individual mesh instances, remain in Double.
public final class TerrainStream {
    private struct Sector: Equatable {
        let x: Double
        let z: Double

        static func containing(_ p: D3) -> Self {
            Sector(x: floor((p.x + 12) / 48), z: floor((p.z - 12) / 48))
        }

        var parent: Sector { Sector(x: (x / 2).rounded(.down), z: (z / 2).rounded(.down)) }
    }

    private struct Tile: Hashable {
        let x: Double
        let z: Double
        let level: Int
        let seams: Int
        let refined: Bool

        var side: Double { Double(24 << level) }
        var cx: Double { (x + 0.5) * side - 12 }
        var cz: Double { (z + 0.5) * side + 12 }
        var cells: Int { refined ? TerrainStream.cells * 2 : TerrainStream.cells }
        var step: Double { side / Double(cells) }

        func affected(by edit: TerrainEdit) -> Bool {
            edit.affectsGround(x: cx, z: cz, half: side / 2, step: step)
        }
    }

    private struct SceneryTile: Hashable {
        let x, z: Double
        let lod: Int

        func affected(by edit: TerrainEdit) -> Bool {
            // Include satellite trees and stones beyond the 24 m half-tile.
            // Island groves additionally follow a radial shoreline search.
            let island = abs(x - 45) < 64 && abs(z + 170) < 58
            return edit.intersects(x: x, z: z, half: island ? 54 : 36)
        }
    }

    private static let levels = 8
    private static let cells = 8
    private static let count = 36 + 27 * (levels - 1)
    private var field: TerrainField
    private(set) var edits = [TerrainEdit]()
    private var dirtyGround = Set<Tile>()
    private var dirtyScenery = Set<SceneryTile>()
    private var water = [TerrainPart?](repeating: nil, count: TerrainStream.levels)
    private var sector: Sector?
    private var resident = [Tile: TerrainPart]()
    private var shoreTiles = [Tile: TerrainShore]()
    private var scenery = [SceneryTile: [TerrainPart]]()
    private var centralScenery = 0..<0
    private var parts = [TerrainPart]()
    private var pending: Prefetch?
    private var lastEye: D3?
    public private(set) var sectorLoads = 0
    public private(set) var prefetchedLoads = 0

    // One background builder across streams. A ticket shares immutable
    // meshes by reference, and never mutates the live stream or GPU caches.
    private static let worker = DispatchQueue(label: "Meridian.terrain", qos: .utility)

    private struct Prepared: Sendable {
        let resident: [Tile: TerrainPart]
        let scenery: [SceneryTile: [TerrainPart]]
        let water: [TerrainPart?]
        let parts: [TerrainPart]
        let centralScenery: Range<Int>
    }

    private final class Prefetch: @unchecked Sendable {
        let destination: Sector
        private let lock = NSLock()
        private var result: Prepared?
        private let field: TerrainField
        private let resident: [Tile: TerrainPart]
        private let scenery: [SceneryTile: [TerrainPart]]

        init(_ sector: Sector, source: TerrainStream) {
            destination = sector
            field = source.field
            resident = source.resident
            scenery = source.scenery
        }

        func build() {
            let next = TerrainStream(seed: field.seed)
            next.field = field
            next.resident = resident
            next.scenery = scenery
            next.refresh(destination)
            let prepared = Prepared(resident: next.resident, scenery: next.scenery, water: next.water,
                                    parts: next.parts, centralScenery: next.centralScenery)
            lock.withLock { result = prepared }
        }

        func ready() -> Prepared? { lock.withLock { result } }
    }

    public init(seed: UInt64 = 1) {
        field = TerrainField(seed: seed)
    }

    /// Independent streaming state, sharing only immutable terrain assets and
    /// copy-on-write brush history. Pending worker tickets stay with the owner.
    func fork() -> sending TerrainStream {
        let result = TerrainStream(seed: field.seed)
        result.field = field
        result.edits = edits
        result.dirtyGround = dirtyGround
        result.dirtyScenery = dirtyScenery
        result.sector = sector
        result.resident = resident
        result.scenery = scenery
        result.centralScenery = centralScenery
        result.water = water
        result.parts = parts
        return result
    }

    /// Number of currently loaded ground tiles, independent of distance travelled.
    public var residentCount: Int { resident.count }

    /// Elevation of the underlying terrain, including the lake bed below sea level.
    public func height(x: Double, z: Double) -> Double { field.height(x, z) }
    public func normal(x: Double, z: Double) -> V3 { field.normal(x, z) }
    public func habitat(x: Double, z: Double) -> TerrainHabitat { field.habitat(x, z) }

    func grade(at index: Int) -> TerrainGrade? {
        guard edits.indices.contains(index), edits[index].mode.isRoute else { return nil }
        return field.sculpt.stamps.first(where: { $0.edit == edits[index] })?.grade
    }

    func hasRoom(at p: SIMD2<Double>, radius: Double) -> Bool {
        for stamp in field.sculpt.stamps where stamp.grade != nil || stamp.edit.mode == .exclude {
            let edit = stamp.edit
            guard edit.intersects(x: p.x, z: p.y, half: 0, padding: radius) else { continue }
            if let route = stamp.grade {
                if let hit = route.nearest(p.x, p.y, coarse: true), hit.distance < radius + edit.radius { return false }
            } else { return false }
        }
        return true
    }

    /// Gameplay visibility and sound use the physics height field. Sampling
    /// does not move the renderer's streaming window to a listener or target.
    func blocksSegment(from start: D3, to end: D3) -> Bool {
        let delta = end - start
        let count = min(192, max(2, Int(ceil(hypot(delta.x, delta.z) / 0.16))))
        for i in 1..<count {
            let p = start + delta * (Double(i) / Double(count))
            if p.y + 0.01 < height(x: p.x, z: p.z) { return true }
        }
        return false
    }

    func footing(at point: D3) -> FootstepSurface {
        if field.sculpt.pavement(point.x, point.z) { return .gravel }
        let slope = 1 - field.normal(point.x, point.z).y
        let h = Float(point.y)
        if h - 185 * slope >= 155 { return .snow }
        if slope > 0.2 || h > 110 { return .stone }
        if slope > 0.1 || h > 75 { return .gravel }
        if h < 4 { return .sand }
        return .grass
    }

    // Heights change immediately. Coalesce strokes until the next render or pick.
    @discardableResult func replaceEdits(_ edits: [TerrainEdit]) -> Bool {
        // A zero-strength stroke is still part of the authored history but
        // must not retessellate the base field or disturb an existing fit.
        func neutral(_ edit: TerrainEdit) -> Bool { edit.mode != .flatten && !edit.mode.isRoute && edit.value == 0 }
        let active = edits.contains(where: neutral) ? edits.filter { !neutral($0) } : edits
        let changed = field.replaceEdits(active)
        self.edits = edits
        guard !changed.isEmpty else { return false }
        pending = nil
        for tile in resident.keys where changed.contains(where: tile.affected) { dirtyGround.insert(tile) }
        for tile in scenery.keys where changed.contains(where: tile.affected) { dirtyScenery.insert(tile) }
        let reshaped = changed.contains { $0.mode.shapesGround }
        if reshaped {
            for tile in shoreTiles.keys where changed.contains(where: tile.affected) { shoreTiles[tile] = nil }
        }
        return reshaped
    }

    /// Sample the same fine ground before or after streaming. Never load a
    /// ring of scenery or synthesize the terrain textures for a physics probe.
    func shoreTile(x: Double, z: Double) -> TerrainShore {
        let tile = Tile(x:x,z:z,level:0,seams:0,refined:true)
        if let saved = shoreTiles[tile] { return saved }
        let existing = dirtyGround.contains(tile) ? nil : resident[tile]
        let part = existing ?? ground(tile,material:Material(kind:.terrain))
        let shore = TerrainShore(part,terrain:self)
        // The largest chart spans three tiles on each axis. Retain nearby
        // tiles while discarding distant work from editor probes and cuts.
        if shoreTiles.count >= 18 {
            shoreTiles = shoreTiles.filter { abs($0.key.x-x) <= 1 && abs($0.key.z-z) <= 1 }
        }
        shoreTiles[tile] = shore
        return shore
    }

    private func load(around position: D3) {
        let current = Sector.containing(position)
        if current != sector || !dirtyGround.isEmpty || !dirtyScenery.isEmpty {
            if current != sector { sectorLoads += 1 }
            if pending?.destination == current, let next = pending?.ready() {
                resident = next.resident
                scenery = next.scenery
                water = next.water
                parts = next.parts
                centralScenery = next.centralScenery
                prefetchedLoads += 1
            } else { refresh(current) }
            pending = nil
            sector = current
            dirtyGround.removeAll(keepingCapacity: true)
            dirtyScenery.removeAll(keepingCapacity: true)
        }
    }

    /// A hint never changes visible content, picking or terrain physics. A
    /// teleport that beats the worker falls back to synchronous generation.
    public func prefetch(around position: D3) {
        guard position.inWorld, dirtyGround.isEmpty, dirtyScenery.isEmpty else { return }
        let target = Sector.containing(position)
        guard target != sector, target != pending?.destination else { return }
        let ticket = Prefetch(target, source: self)
        pending = ticket
        Self.worker.async { [weak ticket] in ticket?.build() }
    }

    var prefetchReady: Bool { pending?.ready() != nil }

    func anticipate(_ position: D3, destination: D3?) {
        defer { lastEye = position }
        if let destination { prefetch(around: destination); return }
        guard let lastEye else { return }
        let delta = position - lastEye
        let horizontal = hypot(delta.x, delta.z)
        guard horizontal > 1e-5 && horizontal < 8 else { return }
        prefetch(around: position + delta * min(48, 18 / horizontal))
    }

    public func draws(around position: D3) -> [Draw] {
        load(around: position)
        var result = [Draw]()
        result.reserveCapacity(parts.count)
        var roads = [Draw]()
        for part in parts {
            let offset = V3(part.center - position)
            if let mesh = part.paving {
                let gravel = Material(color: V3(0.41, 0.39, 0.36), roughness: 0.95, albedo: part.material.albedo)
                let road = Draw(mesh: mesh, material: gravel, offset: offset)
                guard let soil = part.soil else { result.append(road); continue }
                roads.append(road)
                result.append(Draw(mesh: soil, material: part.material, offset: offset))
            } else {
                result.append(Draw(mesh: part.mesh, material: part.material, offset: offset))
            }
        }
        result.append(contentsOf: roads)
        return result
    }

    /// The closest scenery cell subdivides needles and adds ground cover for
    /// the main camera. Keep its diffuse transport at the adjacent cells'
    /// detail so a sector crossing doesn't invalidate every nearby light path.
    /// Visible geometry, shadows, picking and full path tracing are unchanged.
    func stableLightingGeometry(_ draws: inout [Draw]) -> [(Int, Draw)] {
        guard let sector, !centralScenery.isEmpty else { return [] }
        let key = SceneryTile(x: sector.x * 48 + 12, z: sector.z * 48 + 36, lod: 1)
        if scenery[key] == nil {
            scenery[key] = field.sceneryTile(center: D3(key.x, 0, key.z), lod: key.lod)
        }
        guard let proxies = scenery[key] else { return [] }
        var originals = [(Int, Draw)]()
        for i in centralScenery {
            let original = draws[i]
            guard let proxy = proxies.first(where: {
                $0.material.kind == original.material.kind && $0.material.albedo === original.material.albedo
                    && $0.material.roughness == original.material.roughness
            }) else { continue }
            originals.append((i, original))
            draws[i] = Draw(mesh: proxy.mesh, material: proxy.material, offset: original.offset)
        }
        return originals
    }

    // Pick the same stitched triangles the viewport displays, including the
    // submerged bed. Casting against the procedural function instead misses
    // narrow features and can place strokes behind a visible coarse ridge.
    func surfacePoint(origin: D3, direction: D3, maximum: Double) -> D3? {
        let length = (direction.x * direction.x + direction.y * direction.y + direction.z * direction.z).squareRoot()
        guard length.isFinite, length > 0, maximum >= 0 else { return nil }
        load(around: origin)
        let ray = direction / length
        var nearest: Double?
        for part in parts.prefix(resident.count) {
            if let distance = part.intersection(origin: origin, ray: ray, maximum: nearest ?? maximum) {
                nearest = distance
            }
        }
        return nearest.map { origin + ray * $0 }
    }

    private func refresh(_ current: Sector) {
        let moved = current != sector
        let center = D3(current.x * 48 + 12, 0, current.z * 48 + 36)
        var next = [Tile: TerrainPart](minimumCapacity: moved ? Self.count : 0)
        parts.removeAll(keepingCapacity: true)
        parts.reserveCapacity(Self.count + Self.levels + scenery.count)
        var grid = current
        var inner: Sector?
        for level in 0..<Self.levels {
            let start = parts.count
            var rebuildLake = moved
            // Each 6x6 square is aligned to its parent's lattice. The finer
            // square replaces an exact 3x3 hole, always one tile inside the rim.
            for j in 0..<6 {
                let z = grid.z * 2 + Double(j - 2)
                for i in 0..<6 {
                    let x = grid.x * 2 + Double(i - 2)
                    if let inner, abs(x - inner.x) <= 1, abs(z - inner.z) <= 1 { continue }
                    // Double the resolution in a 96 m square around the player.
                    // One full ring of unrefined tiles separates the two seams.
                    let refined = level == 0 && (1...4).contains(i) && (1...4).contains(j)
                    let inset = refined ? 1 : 0
                    var seams = 0
                    if level < Self.levels - 1 {
                        if i == inset { seams |= 1 }
                        if i == 5 - inset { seams |= 2 }
                        if j == inset { seams |= 4 }
                        if j == 5 - inset { seams |= 8 }
                    }
                    let tile = Tile(x: x, z: z, level: level, seams: seams, refined: refined)
                    let part: TerrainPart
                    if let cached = resident[tile], !dirtyGround.contains(tile) {
                        part = cached
                    } else {
                        part = ground(tile)
                        if !moved {
                            rebuildLake = rebuildLake || part.submerged || resident[tile]!.submerged
                            resident[tile] = part
                        }
                    }
                    if moved { next[tile] = part }
                    parts.append(part)
                }
            }
            inner = grid
            // Project only the affected ring; preserve acceleration structures
            // and GPU buffers for the unchanged reaches of the lake.
            if rebuildLake { water[level] = lake(around: center, parts: parts[start...]) }
            grid = grid.parent
        }
        if moved { resident = next }
        for case let lake? in water { parts.append(lake) }
        var surroundings = [SceneryTile: [TerrainPart]](minimumCapacity: moved ? 19 * 19 : 0)
        for row in -9...9 {
            for column in -9...9 {
                let radius = max(abs(row), abs(column))
                let lod = radius < 2 ? radius : (radius <= 3 ? 2 : 3)
                let x = center.x + Double(column * 48), z = center.z + Double(row * 48)
                let key = SceneryTile(x: x, z: z, lod: lod)
                let batch: [TerrainPart]
                if let cached = scenery[key], !dirtyScenery.contains(key) {
                    batch = cached
                } else {
                    batch = field.sceneryTile(center: D3(x, 0, z), lod: lod)
                    if !moved { scenery[key] = batch }
                }
                if moved { surroundings[key] = batch }
                if radius == 0 {
                    centralScenery = parts.count..<(parts.count + batch.count)
                    let proxy = SceneryTile(x: x, z: z, lod: 1)
                    if dirtyScenery.contains(proxy) { scenery[proxy] = nil }
                    if moved { surroundings[proxy] = scenery[proxy] }
                }
                parts.append(contentsOf: batch)
            }
        }
        if moved { scenery = surroundings }
        field.appendObservatory(around: center, to: &parts)
    }

    // A fan in each 2x2 block lets us remove alternate boundary vertices on
    // either or both axes. Coarse and fine tiles then share entire edges, not
    // T-junctions. Share all seam variants across levels and world seeds.
    private static let topology = (0..<16).map { indices(cells: cells, seams: $0) }
    private static let detailed = (0..<16).map { indices(cells: cells * 2, seams: $0) }

    private static func indices(cells: Int, seams: Int) -> [UInt32] {
        var indices = [UInt32]()
        indices.reserveCapacity(cells * cells * 6)
        let rim = [(0, -1), (-1, -1), (-1, 0), (-1, 1), (0, 1), (1, 1), (1, 0), (1, -1)]
        for z in stride(from: 1, to: cells, by: 2) {
            for x in stride(from: 1, to: cells, by: 2) {
                let center = UInt32(z * (cells + 1) + x)
                var previous = center - UInt32(cells)
                var corner = true
                for (dx, dz) in rim {
                    if dz == 0 {
                        if x + dx == 0 && seams & 1 != 0 { continue }
                        if x + dx == cells && seams & 2 != 0 { continue }
                    }
                    if dx == 0 {
                        if z + dz == 0 && seams & 4 != 0 { continue }
                        if z + dz == cells && seams & 8 != 0 { continue }
                    }
                    let current = UInt32((z + dz) * (cells + 1) + x + dx)
                    // Put the hypotenuse first, including across a skipped
                    // midpoint. All three rotations preserve the winding.
                    let nextCorner = dx != 0 && dz != 0
                    if corner && nextCorner {
                        indices.append(previous)
                        indices.append(current)
                        indices.append(center)
                    } else if nextCorner {
                        indices.append(current)
                        indices.append(center)
                        indices.append(previous)
                    } else {
                        indices.append(center)
                        indices.append(previous)
                        indices.append(current)
                    }
                    corner = nextCorner
                    previous = current
                }
            }
        }
        return indices
    }

    // World-space edge budgets preserve the shoreline and the distant skyline
    // without multiplying the resolution of entire rings (including open water).
    private static func edgeLimit(_ x: Double, _ z: Double) -> Double {
        let island = max(0, abs(x - 45) - 41, abs(z + 170) - 34)
        let strand = max(0, abs(x) - 112, abs(z + 75) - 22)
        let ranges = max(0, abs(x) - 1_040, abs(z + 810) - 645)
        let alpine = 7 + 0.018 * max(abs(x), abs(z)) + 0.42 * ranges
        return min(2.2 + 0.45 * island, 3.2 + 0.45 * strand, alpine)
    }

    private func ground(_ tile: Tile, material: Material = TerrainMaterials.ground) -> TerrainPart {
        let cells = tile.cells, side = tile.side, step = tile.step
        let cx = tile.cx, cz = tile.cz
        let cy = field.height(cx, cz).rounded()
        // Wrap the origin, never an individual vertex. Even the largest
        // triangles interpolate continuous UVs, with phase for macro sampling.
        let u = cx.remainder(dividingBy: 2048), v = cz.remainder(dividingBy: 2048)
        func sample(_ dx: Double, _ dz: Double) -> Vertex {
            let x = cx + dx, z = cz + dz
            let y = field.height(x, z)
            let uv = V2(Float(u + dx), Float(v + dz)) / 8
            let local = V3(Float(dx), Float(y - cy), Float(dz))
            return Vertex(position: local, normal: field.normal(x, z), uv: uv)
        }

        var vertices = [Vertex]()
        vertices.reserveCapacity((cells + 1) * (cells + 1))
        for row in 0...cells {
            let dz = Double(row - cells / 2) * step
            for column in 0...cells {
                vertices.append(sample(Double(column - cells / 2) * step, dz))
            }
        }
        let base = tile.refined ? Self.detailed[tile.seams] : Self.topology[tile.seams]
        // The limit changes by at most 0.45 m per metre on either axis. Skip
        // the entire tile when even the longest stitched edge fits the budget.
        let stamps = field.sculpt.stamps
        let candidates = stamps.indices.filter { tile.affected(by: stamps[$0].edit) }
        if candidates.isEmpty && Self.edgeLimit(cx, cz) - 0.45 * side / 2 >= 2 * step {
            let mesh = Mesh(vertices: vertices, indices: base)
            return TerrainPart(mesh: mesh, material: material, center: D3(cx, cy, cz))
        }

        // Bisect right isosceles triangles along their hypotenuse. A leg's
        // midpoint is only sqrt(2)/4 edge lengths from the parent's midpoint,
        // so a leg that needs splitting always forces the parent to split too.
        // Neighbours therefore agree even across tile and clipmap boundaries.
        var midpoints = [V2: UInt32]()
        var indices = [UInt32]()
        indices.reserveCapacity(base.count)
        func triangle(_ a: UInt32, _ b: UInt32, _ c: UInt32) {
            let p = vertices[Int(a)].position, q = vertices[Int(b)].position
            let mid = V2(p.x + q.x, p.z + q.z) * 0.5
            let dx = Double(mid.x), dz = Double(mid.y)
            var limit = Self.edgeLimit(cx + dx, cz + dz)
            let x = p.x - q.x, z = p.z - q.z
            let length2 = Double(x * x + z * z)
            if !candidates.isEmpty && length2 <= limit * limit {
                limit = field.sculpt.limit(cx + dx, cz + dz, candidates: length2 <= 3.6 * 3.6 ? nil : candidates)
            }
            if length2 <= limit * limit {
                indices.append(a)
                indices.append(b)
                indices.append(c)
                return
            }
            let m: UInt32
            if let shared = midpoints[mid] {
                m = shared
            } else {
                m = UInt32(vertices.count)
                midpoints[mid] = m
                vertices.append(sample(dx, dz))
            }
            triangle(c, a, m)
            triangle(b, c, m)
        }
        for i in stride(from: 0, to: base.count, by: 3) {
            triangle(base[i], base[i + 1], base[i + 2])
        }
        if candidates.contains(where: { stamps[$0].edit.mode == .road }) {
            return field.sculpt.pavedPart(vertices: vertices, indices: indices, material: material, center: D3(cx, cy, cz))
        }
        let mesh = Mesh(vertices: vertices, indices: indices)
        return TerrainPart(mesh: mesh, material: material, center: D3(cx, cy, cz))
    }

    // Project wet triangles onto the lake plane. The geometric normal is
    // always up, so the water shader can use normal.y for signed bed depth.
    // Retain negative depths on land: interpolation crosses zero exactly at
    // the rendered shore, including on the coarse side of an LOD transition.
    private func lake(around center: D3, parts: ArraySlice<TerrainPart>) -> TerrainPart? {
        let phase = V2(Float(center.x.remainder(dividingBy: 48 * 256)),
                       Float(center.z.remainder(dividingBy: 48 * 256)))
        var vertices = [Vertex](), indices = [UInt32]()
        for part in parts {
            let bed = part.mesh.vertices
            let faces = part.mesh.indices
            guard part.submerged else { continue }
            let level = -Float(part.center.y)
            let base = UInt32(vertices.count)
            let start = indices.count
            for i in stride(from: 0, to: faces.count, by: 3) {
                let a = faces[i], b = faces[i + 1], c = faces[i + 2]
                if bed[Int(a)].position.y < level || bed[Int(b)].position.y < level || bed[Int(c)].position.y < level {
                    indices.append(base + a)
                    indices.append(base + b)
                    indices.append(base + c)
                }
            }
            guard start != indices.count else { continue }
            let offset = V3(part.center - center)
            for vertex in bed {
                let p = vertex.position + offset
                let uv = (phase + V2(p.x, p.z)) / 48
                vertices.append(Vertex(position: V3(p.x, 0, p.z), normal: V3(0, -p.y, 0), uv: uv))
            }
        }
        guard !indices.isEmpty else { return nil }
        let mesh = Mesh(vertices: vertices, indices: indices)
        return TerrainPart(mesh: mesh, material: TerrainMaterials.lake, center: center)
    }
}

private extension TerrainPart {
    var submerged: Bool {
        let level = -Float(center.y)
        return mesh.vertices.contains { $0.position.y < level }
    }

    // Intersect in tile-local coordinates. Only at the final hit do we add
    // the world origin, which may be trillions of metres from the basin.
    func intersection(origin: D3, ray: D3, maximum: Double) -> Double? {
        func dot(_ a: D3, _ b: D3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
        func cross(_ a: D3, _ b: D3) -> D3 {
            D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
        }
        let local = origin - center
        let closest = local + ray * min(maximum, max(0, -dot(local, ray)))
        let radius = Double(mesh.radius) * 1.000001
        guard dot(closest, closest) <= radius * radius else { return nil }

        let indices = mesh.indices, vertices = mesh.vertices
        var nearest: Double?
        for i in stride(from: 0, to: indices.count, by: 3) {
            let a = D3(vertices[Int(indices[i])].position)
            let ab = D3(vertices[Int(indices[i + 1])].position) - a
            let ac = D3(vertices[Int(indices[i + 2])].position) - a
            let p = cross(ray, ac)
            let determinant = dot(ab, p)
            if determinant == 0 { continue }
            let delta = local - a
            let u = dot(delta, p) / determinant
            guard u >= -1e-12, u <= 1 + 1e-12 else { continue }
            let q = cross(delta, ab)
            let v = dot(ray, q) / determinant
            guard v >= -1e-12, u + v <= 1 + 1e-12 else { continue }
            let distance = dot(ac, q) / determinant
            if distance >= 0, distance <= (nearest ?? maximum) { nearest = distance }
        }
        return nearest
    }
}
