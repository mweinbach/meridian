import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Thread-safe pool of reusable shadow depth buffers so repeated renders on the
/// same `SoftwareRenderer` reuse their 16–32 MiB depth arrays instead of
/// reallocating on every frame.
final class ShadowScratchPool: @unchecked Sendable {
    private static let maxCachedPerSize = 4
    private let lock = NSLock()
    private var buckets = [Int: [UnsafeMutablePointer<Float>]]()
    private var allocated = 0

    var allocationCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return allocated
    }

    func acquire(count: Int) -> UnsafeMutablePointer<Float> {
        lock.lock()
        if var list = buckets[count], let ptr = list.popLast() {
            buckets[count] = list
            lock.unlock()
            return ptr
        }
        allocated += 1
        lock.unlock()
        return UnsafeMutablePointer<Float>.allocate(capacity: count)
    }

    func release(_ ptr: UnsafeMutablePointer<Float>, count: Int) {
        lock.lock()
        var list = buckets[count] ?? []
        if list.count < Self.maxCachedPerSize {
            list.append(ptr)
            buckets[count] = list
            lock.unlock()
            return
        }
        lock.unlock()
        ptr.deallocate()
    }

    deinit {
        for list in buckets.values {
            for ptr in list { ptr.deallocate() }
        }
    }
}

private final class ShadowDepthBuffer: @unchecked Sendable {
    let pointer: UnsafeMutablePointer<Float>
    let count: Int
    private let pool: ShadowScratchPool?

    init(count: Int, pool: ShadowScratchPool?) {
        self.count = count
        self.pool = pool
        pointer = pool?.acquire(count: count) ?? UnsafeMutablePointer<Float>.allocate(capacity: count)
    }

    deinit {
        if let pool {
            pool.release(pointer, count: count)
        } else {
            pointer.deallocate()
        }
    }
}

/// Orthographic, world-anchored cascades. Depth increases toward the sun.
/// Both camera passes query the same maps, including off-screen casters.
struct SoftwareShadows: Sendable, CustomDebugStringConvertible {
    private static let nearResolution = 2048
    private static let autoFarResolution = 1024

    let origin: D3
    private let close: ShadowMap
    private let distant: ShadowMap?

    var debugDescription: String {
        "SoftwareShadows(close: \(close.size), distant: \(distant?.size ?? 0))"
    }

    init?(_ scene: RenderScene, width: Int, height: Int, pool: ShadowScratchPool? = nil) {
        guard scene.sunColor != .zero, scene.sunDirection != .zero, !scene.allDraws.isEmpty else { return nil }
        origin = scene.camera.position
        let aspect = Float(width) / Float(max(1, height))
        let layout = scene.shadowCascades(aspect: aspect)
        // Match Metal's fixed shadow map sizes (2048 near and explicit far, 1024 automatic far)
        // so small software renders keep the same shadow edges and bias footprint.
        let isExplicitFar = scene.effects?.farShadowRadius != nil
        close = ShadowMap(scene, layout.z, layout.x, layout.y, cascade: layout.near,
                          size: Self.nearResolution, minCasterRadiusFactor: 0,
                          isDistant: false, pool: pool)
        distant = layout.far.map {
            ShadowMap(scene, layout.z, layout.x, layout.y, cascade: $0,
                      size: isExplicitFar ? Self.nearResolution : Self.autoFarResolution,
                      minCasterRadiusFactor: isExplicitFar ? 0.5 : 1.0,
                      isDistant: true, pool: pool)
        }
    }

    init?(_ scene: RenderScene, resolution: Int, pool: ShadowScratchPool? = nil) {
        self.init(scene, width: resolution, height: resolution, pool: pool)
    }

    func visibility(_ p: V3, normal: V3) -> Float {
        let blend = close.coverage(p)
        if blend >= 1 { return close.visibility(p, normal) }
        guard let distant else {
            return blend == 0 ? 1 : 1 + (close.visibility(p, normal) - 1) * blend
        }
        let farWeight = distant.coverage(p)
        let far = farWeight > 0 ? 1 + (distant.visibility(p, normal) - 1) * farWeight : 1
        return blend == 0 ? far : far + (close.visibility(p, normal) - far) * blend
    }
}

private enum RawAlphaStorage {
    case linear(UnsafePointer<V4>)
    case rgba8(UnsafePointer<SIMD4<UInt8>>)
    case opaque
    case fallback(Unmanaged<Texture2D>, level: Int)
}

private struct RawAlphaLevel: @unchecked Sendable {
    let width, height: Int
    let storage: RawAlphaStorage

    @inline(__always)
    func alpha(at index: Int) -> Float {
        switch storage {
        case .linear(let ptr): ptr[index].w
        case .rgba8(let ptr): Float(ptr[index].w) / 255
        case .opaque: 1
        case .fallback(let tex, let level): tex.takeUnretainedValue().levels[level][index].w
        }
    }

    @inline(__always)
    func bilinear(_ wrapped: V2) -> Float {
        let p = wrapped * V2(Float(width), Float(height)) - V2(repeating: 0.5)
        let x = p.x.rounded(.down), y = p.y.rounded(.down)
        let tx = p.x - x, ty = p.y - y
        let left = x < 0 ? width - 1 : Int(x)
        let right = left + 1 == width ? 0 : left + 1
        let top = y < 0 ? height - 1 : Int(y)
        let bottom = top + 1 == height ? 0 : top + 1
        let i = top * width, j = bottom * width
        let a = alpha(at: i + left) * (1 - tx) + alpha(at: i + right) * tx
        let b = alpha(at: j + left) * (1 - tx) + alpha(at: j + right) * tx
        return a * (1 - ty) + b * ty
    }
}

private struct RawAlphaTexture: @unchecked Sendable {
    let levels: UnsafeBufferPointer<RawAlphaLevel>
    let baseSize: V2

    @inline(__always)
    func sampleAlpha(_ uv: V2, lod: Float) -> Float {
        guard uv.x.isFinite, uv.y.isFinite else { return 0 }
        let wrapped = uv - V2(uv.x.rounded(.down), uv.y.rounded(.down))
        let last = levels.count - 1
        if lod >= Float(last) {
            let level = levels[last]
            return level.width * level.height == 1 ? level.alpha(at: 0) : level.bilinear(wrapped)
        }
        if !(lod > 0) { return levels[0].bilinear(wrapped) }
        let i = Int(lod), t = lod - Float(i)
        let a = levels[i].bilinear(wrapped)
        if t == 0 { return a }
        return a * (1 - t) + levels[i + 1].bilinear(wrapped) * t
    }

    @inline(__always)
    func lod(_ dx: V2, _ dy: V2) -> Float {
        let x = dx * baseSize, y = dy * baseSize
        let squared = max((x * x).sum(), (y * y).sum())
        return squared > 1 ? 0.5 * log2f(squared) : 0
    }
}

/// Pin each unique cutout texture's mip buffers once before parallel rasterization
/// so worker threads sample alpha without contending on array reference counts.
private func withRawAlphaTextures(
    _ textures: [Texture2D], _ body: (UnsafeBufferPointer<RawAlphaTexture>) -> Void
) {
    guard !textures.isEmpty else {
        body(UnsafeBufferPointer(start: nil, count: 0))
        return
    }
    var allLevels = [RawAlphaLevel]()
    var ranges = [(start: Int, count: Int)]()
    ranges.reserveCapacity(textures.count)

    func pin(_ texIndex: Int, _ levelIndex: Int, _ depth: Int) {
        if texIndex == textures.count {
            allLevels.withUnsafeBufferPointer { buf in
                let base = buf.baseAddress!
                let raw = ranges.enumerated().map { idx, range in
                    let slice = UnsafeBufferPointer(start: base + range.start, count: range.count)
                    let first = textures[idx].levels[0]
                    return RawAlphaTexture(levels: slice, baseSize: V2(Float(first.width), Float(first.height)))
                }
                raw.withUnsafeBufferPointer(body)
            }
            return
        }
        let texture = textures[texIndex]
        if levelIndex == 0 {
            ranges.append((start: allLevels.count, count: texture.levels.count))
        }
        if levelIndex == texture.levels.count {
            pin(texIndex + 1, 0, depth)
            return
        }
        let level = texture.levels[levelIndex]
        let nextLevel = levelIndex + 1
        func proceed(_ storage: RawAlphaStorage) {
            allLevels.append(RawAlphaLevel(width: level.width, height: level.height, storage: storage))
            pin(texIndex, nextLevel, depth + 1)
        }
        if depth >= 256 {
            proceed(.fallback(Unmanaged.passUnretained(texture), level: levelIndex))
            return
        }
        switch level.storage {
        case .linear(let values):
            values.withUnsafeBufferPointer { ptr in
                proceed(ptr.baseAddress.map(RawAlphaStorage.linear) ?? .opaque)
            }
        case .rgba8(let values, _):
            values.withUnsafeBufferPointer { ptr in
                proceed(ptr.baseAddress.map(RawAlphaStorage.rgba8) ?? .opaque)
            }
        case .gray16:
            proceed(.opaque)
        case .tiled:
            proceed(.fallback(Unmanaged.passUnretained(texture), level: levelIndex))
        }
    }

    withExtendedLifetime(textures) {
        pin(0, 0, 0)
    }
}

private struct ProjectedCaster: Sendable {
    let vertices: [Vertex]
    let indices: [UInt32]
    let points: [V3]
    let largePoints: [D3]
    let cutoutIndex: Int
    let cutoff: Float
    let minRow: Int
    let maxRow: Int
    let isLarge: Bool

    static let empty = ProjectedCaster(vertices: [], indices: [], points: [], largePoints: [],
                                       cutoutIndex: -1, cutoff: 0, minRow: 1, maxRow: 0, isLarge: false)
}

private let shadowBandHeight = 32

private struct ShadowMap: Sendable {
    let sun, right, up: V3
    let size: Int
    let texel, centerZ, halfDepth: Float
    let offset: V2
    let depth: ShadowDepthBuffer?
    let spread: Float
    let isDistant: Bool

    init(_ scene: RenderScene, _ sun: V3, _ right: V3, _ up: V3,
         cascade: ShadowCascade, size: Int, minCasterRadiusFactor: Float,
         isDistant: Bool, pool: ShadowScratchPool?) {
        self.sun = sun
        self.right = right
        self.up = up
        self.size = size
        self.isDistant = isDistant
        spread = tanf(scene.effects?.sunAngle ?? 0)
        let radius = cascade.halfWidth
        let spacing = 2 * radius / Float(size)
        texel = spacing
        // Keep the grid stationary as the eye translates. Only the fractional
        // residual enters float math, even thousands of km from the origin.
        let eye = scene.camera.position
        let ahead = cascade.focus(camera: scene.camera, explicitRadius: scene.shadowRadius)
        centerZ = dot(ahead, sun)
        halfDepth = cascade.halfDepth
        func snapped(_ axis: V3) -> Float {
            let target = Double(dot(ahead, axis)) / Double(spacing)
            let center = (eye * D3(axis)).sum() / Double(spacing) + target
            return Float(size - 1) * 0.5 + Float(center - center.rounded() - target)
        }
        let bias = V2(snapped(right), snapped(up))
        offset = bias
        let xAxis = right / spacing, yAxis = up / spacing
        let minRadius = minCasterRadiusFactor * spacing
        // Casters completely behind the cascade depth cap (away from the sun) cannot
        // shadow any point inside `coverage`. Leave 4 texels of slack for normal bias.
        let minZ = centerZ - halfDepth - 4 * spacing
        var candidates = [(draw: Draw, cutoutIndex: Int, isLarge: Bool)]()
        var cutoutTextures = [Texture2D]()
        var cutoutMap = [ObjectIdentifier: Int]()
        for source in scene.allDraws where source.material.castsShadow && source.mesh.indexCount > 0 {
            if minRadius > 0 && source.radius < minRadius { continue }
            if dot(source.offset, sun) + source.radius < minZ { continue }
            let r = source.radius / spacing
            let x = dot(source.offset, xAxis) + bias.x, y = dot(source.offset, yAxis) + bias.y
            if x < -r || y < -r || x > Float(size) + r || y > Float(size) + r { continue }
            let draw = scene.shadowCaster(source, texel: spacing)
            let cutoutIndex: Int
            if draw.material.alphaCutoff > 0, let albedo = draw.material.albedo {
                let id = ObjectIdentifier(albedo)
                if let existing = cutoutMap[id] {
                    cutoutIndex = existing
                } else {
                    cutoutIndex = cutoutTextures.count
                    cutoutMap[id] = cutoutIndex
                    cutoutTextures.append(albedo)
                }
            } else {
                cutoutIndex = -1
            }
            candidates.append((draw, cutoutIndex, r > Float(size * 2)))
        }
        guard !candidates.isEmpty else {
            depth = nil
            return
        }

        let casters = candidates
        let limit = Float(size - 1)
        let dLimit = Double(size - 1)
        let dSpacing = Double(spacing)
        let projected = [ProjectedCaster](unsafeUninitializedCapacity: casters.count) { storage, count in
            nonisolated(unsafe) let slots = storage.baseAddress!
            let projectCaster: @Sendable (Int) -> Void = { index in
                let (draw, cutoutIndex, isLarge) = casters[index]
                let vertices = draw.mesh.vertices
                let indices = draw.mesh.indices
                let cutoff = draw.material.alphaCutoff
                let result: ProjectedCaster
                if isLarge {
                    let dxAxis = D3(right), dyAxis = D3(up), dSun = D3(sun)
                    let dBiasX = Double(bias.x), dBiasY = Double(bias.y)
                    let dOffset = D3(draw.offset), dScale = D3(draw.scale)
                    let cosY = Double(draw.cosine), sinY = Double(draw.sine)
                    var points = [D3]()
                    points.reserveCapacity(vertices.count)
                    var minX = Double.infinity, maxX = -Double.infinity
                    var minY = Double.infinity, maxY = -Double.infinity
                    for vertex in vertices {
                        let s = D3(vertex.position) * dScale
                        let p = D3(s.x * cosY - s.z * sinY, s.y, s.x * sinY + s.z * cosY) + dOffset
                        let px = (p * dxAxis).sum() / dSpacing + dBiasX
                        let py = (p * dyAxis).sum() / dSpacing + dBiasY
                        points.append(D3(px, py, (p * dSun).sum()))
                        if px < minX { minX = px }; if px > maxX { maxX = px }
                        if py < minY { minY = py }; if py > maxY { maxY = py }
                    }
                    if !minX.isFinite || !maxX.isFinite || !minY.isFinite || !maxY.isFinite {
                        result = .empty
                    } else {
                        let top = minY <= 0 ? 0 : (minY > dLimit ? size : Int(minY.rounded(.up)))
                        let bottom = maxY >= dLimit ? size - 1 : (maxY < 0 ? -1 : Int(maxY.rounded(.down)))
                        result = (top <= bottom && maxX >= 0 && minX <= dLimit)
                            ? ProjectedCaster(vertices: vertices, indices: indices, points: [], largePoints: points,
                                              cutoutIndex: cutoutIndex, cutoff: cutoff,
                                              minRow: top, maxRow: bottom, isLarge: true)
                            : .empty
                    }
                } else {
                    var points = [V3]()
                    points.reserveCapacity(vertices.count)
                    var minX = Float.infinity, maxX = -Float.infinity
                    var minY = Float.infinity, maxY = -Float.infinity
                    for vertex in vertices {
                        let p = draw.transform(vertex.position)
                        let px = dot(p, xAxis) + bias.x
                        let py = dot(p, yAxis) + bias.y
                        points.append(V3(px, py, dot(p, sun)))
                        if px < minX { minX = px }; if px > maxX { maxX = px }
                        if py < minY { minY = py }; if py > maxY { maxY = py }
                    }
                    if !minX.isFinite || !maxX.isFinite || !minY.isFinite || !maxY.isFinite {
                        result = .empty
                    } else {
                        let top = minY <= 0 ? 0 : (minY > limit ? size : Int(minY.rounded(.up)))
                        let bottom = maxY >= limit ? size - 1 : (maxY < 0 ? -1 : Int(maxY.rounded(.down)))
                        result = (top <= bottom && maxX >= 0 && minX <= limit)
                            ? ProjectedCaster(vertices: vertices, indices: indices, points: points, largePoints: [],
                                              cutoutIndex: cutoutIndex, cutoff: cutoff,
                                              minRow: top, maxRow: bottom, isLarge: false)
                            : .empty
                    }
                }
                slots.advanced(by: index).initialize(to: result)
            }
            #if canImport(Dispatch)
            if casters.count > 1 {
                DispatchQueue.concurrentPerform(iterations: casters.count, execute: projectCaster)
            } else {
                projectCaster(0)
            }
            #else
            for i in casters.indices { projectCaster(i) }
            #endif
            count = casters.count
        }

        let active = projected.filter { $0.minRow <= $0.maxRow }
        guard !active.isEmpty else {
            depth = nil
            return
        }

        // Fixed horizontal row bands partition the buffer without sharing pixels,
        // so parallel rasterization produces the exact same depth bits as serial order.
        let bandCount = (size + shadowBandHeight - 1) / shadowBandHeight
        let total = size * size
        let buffer = ShadowDepthBuffer(count: total, pool: pool)
        nonisolated(unsafe) let pixels = buffer.pointer
        withRawAlphaTextures(cutoutTextures) { rawTextures in
            nonisolated(unsafe) let textures = rawTextures
            active.withUnsafeBufferPointer { activeBuf in
                nonisolated(unsafe) let activePtr = activeBuf
                let rasterBand: @Sendable (Int) -> Void = { band in
                    let bandTop = band * shadowBandHeight
                    let bandBottom = min(size - 1, bandTop + shadowBandHeight - 1)
                    let slice = UnsafeMutableBufferPointer(start: pixels, count: total)
                    let rowCount = bandBottom - bandTop + 1
                    pixels.advanced(by: bandTop * size).initialize(repeating: -.infinity, count: rowCount * size)
                    let base = activePtr.baseAddress!
                    for idx in 0..<activePtr.count {
                        let c = base + idx
                        if c.pointee.maxRow < bandTop || c.pointee.minRow > bandBottom { continue }
                        let cutout = c.pointee.cutoutIndex >= 0 ? textures[c.pointee.cutoutIndex] : nil
                        let cutoff = c.pointee.cutoff
                        if c.pointee.isLarge {
                            rasterizeLargeShadowBand(vertices: c.pointee.vertices, indices: c.pointee.indices,
                                                     points: c.pointee.largePoints, cutout: cutout, cutoff: cutoff,
                                                     into: slice, size: size, bandTop: bandTop, bandBottom: bandBottom)
                        } else {
                            rasterizeShadowBand(vertices: c.pointee.vertices, indices: c.pointee.indices,
                                                points: c.pointee.points, cutout: cutout, cutoff: cutoff,
                                                into: slice, size: size, bandTop: bandTop, bandBottom: bandBottom)
                        }
                    }
                }
                #if canImport(Dispatch)
                DispatchQueue.concurrentPerform(iterations: bandCount, execute: rasterBand)
                #else
                for band in 0..<bandCount { rasterBand(band) }
                #endif
            }
        }
        depth = buffer
    }

    private func project(_ p: V3) -> V2 {
        V2(dot(p, right), dot(p, up)) / texel + offset
    }

    func coverage(_ p: V3) -> Float {
        let q = project(p)
        let edge = min(q.x, q.y, Float(size - 1) - max(q.x, q.y))
        let xy = saturate((edge - 1) * (12 / Float(size)))
        let z = saturate((1 - abs(dot(p, sun) - centerZ) / halfDepth) / 0.18)
        return min(xy, z)
    }

    func visibility(_ point: V3, _ normal: V3) -> Float {
        guard let buffer = depth else { return 1 }
        let pixels = buffer.pointer
        let cosine = dot(normal, sun)
        // Look up a little off the surface, as the Metal raster does, the
        // more so the further it turns from the sun. A smooth normal over a
        // faceted caster otherwise shades whole patches where the two part.
        let p = point + normal * (texel * (cosine < 0 ? -1.6 : 1.6) * max(0, 1 - cosine * cosine).squareRoot())
        let projected = project(p)
        // The step off the surface can carry a point that `coverage` let in
        // onto the last row or past it. Keep the four texels read below
        // inside the map; within the map this changes nothing.
        let limit = Float(size - 1)
        let maxCell = size - 2
        let qx = max(0, min(limit, projected.x))
        let qy = max(0, min(limit, projected.y))
        let x = min(maxCell, Int(qx)), y = min(maxCell, Int(qy))
        let fx = qx - Float(x), fy = qy - Float(y)
        // Receiver-plane depth at each PCF tap, not just the fragment at
        // the kernel center. This avoids striping on steeply sloped ground.
        let slope = -texel * cosine / max(0.2 * 0.2, cosine * cosine)
        let dx = dot(normal, right) * slope, dy = dot(normal, up) * slope
        let bias = texel * (0.10 + 0.45 * (1 - abs(cosine)))
        let base = dot(p, sun) + bias
        let z = base - fx * dx - fy * dy
        if spread > 0 {
            let reach = min(30, 1.4 + 126 * spread)
            var sum: Float = 0, count: Float = 0
            for i in 0..<12 {
                let d = LensFilter.disk[i] * (reach * Float(i) / 8)
                let u = max(0, min(size - 1, Int((qx + d.x).rounded())))
                let v = max(0, min(size - 1, Int((qy + d.y).rounded())))
                let plane = z + Float(u - x) * dx + Float(v - y) * dy
                let gap = (pixels[v * size + u] - plane) / texel
                if gap > 0.2 && gap * spread + 1.15 > (d * d).sum().squareRoot() {
                    sum += min(gap, 45 / spread)
                    count += 1
                }
            }
            let radius = min(34, spread * sum / max(count, 1))
            if radius > 1 {
                var lit: Float = 0
                for tap in LensFilter.disk {
                    let u = min(size - 1, max(0, Int((qx + tap.x * radius).rounded())))
                    let v = min(size - 1, max(0, Int((qy + tap.y * radius).rounded())))
                    let plane = z + Float(u - x) * dx + Float(v - y) * dy
                    if plane >= pixels[v * size + u] { lit += 1 }
                }
                return lit / Float(LensFilter.disk.count)
            }
        }
        // Four rotated bilinear PCF taps matching Metal's `sunlight` (0.72, 0.32) and
        // `distantSun` (0.87, 0.38), with Y flipped because Metal maps +v to -up while
        // Software maps +y to +up. Only lift each texel toward the sun along the
        // receiver plane so concave inner corners do not extrapolate behind a wall.
        @inline(__always) func bilinear(_ sx: Float, _ sy: Float) -> Float {
            let cx = max(0, min(limit, sx))
            let cy = max(0, min(limit, sy))
            let ix = min(maxCell, Int(cx))
            let iy = min(maxCell, Int(cy))
            let tx = cx - Float(ix)
            let ty = cy - Float(iy)
            let ox0 = Float(ix) - qx
            let ox1 = ox0 + 1
            let oy0 = Float(iy) - qy
            let oy1 = oy0 + 1
            let row0 = iy * size + ix
            let row1 = row0 + size
            let a: Float = base + max(0, ox0 * dx + oy0 * dy) >= pixels[row0] ? 1 : 0
            let b: Float = base + max(0, ox1 * dx + oy0 * dy) >= pixels[row0 + 1] ? 1 : 0
            let c: Float = base + max(0, ox0 * dx + oy1 * dy) >= pixels[row1] ? 1 : 0
            let d: Float = base + max(0, ox1 * dx + oy1 * dy) >= pixels[row1 + 1] ? 1 : 0
            let top = a + (b - a) * tx
            let bot = c + (d - c) * tx
            return top + (bot - top) * ty
        }
        let tx: Float = isDistant ? 0.87 : 0.72
        let ty: Float = isDistant ? -0.38 : -0.32
        let ux: Float = -ty
        let uy: Float = tx
        let s0 = bilinear(qx + tx, qy + ty)
        let s1 = bilinear(qx - tx, qy - ty)
        let s2 = bilinear(qx + ux, qy + uy)
        let s3 = bilinear(qx - ux, qy - uy)
        return 0.25 * (s0 + s1 + s2 + s3)
    }
}

private func rasterizeShadowBand(
    vertices: borrowing [Vertex], indices: borrowing [UInt32], points: borrowing [V3],
    cutout: RawAlphaTexture?, cutoff: Float,
    into pixels: UnsafeMutableBufferPointer<Float>, size: Int,
    bandTop: Int, bandBottom: Int
) {
    let limit = Float(size - 1)
    let fTop = Float(bandTop), fBottom = Float(bandBottom)
    let out = pixels.baseAddress!
    points.withUnsafeBufferPointer { ptsBuf in
        indices.withUnsafeBufferPointer { idxBuf in
            vertices.withUnsafeBufferPointer { vtxBuf in
                guard let pts = ptsBuf.baseAddress, let idx = idxBuf.baseAddress else { return }
                let idxCount = idxBuf.count
                for i in stride(from: 0, to: idxCount, by: 3) {
                    let ia = Int(idx[i]), ib = Int(idx[i + 1]), ic = Int(idx[i + 2])
                    let a = pts[ia], b = pts[ib], c = pts[ic]
                    let minY = min(a.y, b.y, c.y), maxY = max(a.y, b.y, c.y)
                    if maxY < fTop || minY > fBottom { continue }
                    let top = max(fTop, minY.rounded(.up))
                    let bottom = min(fBottom, maxY.rounded(.down))
                    guard top <= bottom else { continue }
                    let left = max(0, min(a.x, b.x, c.x).rounded(.up))
                    let rightEdge = min(limit, max(a.x, b.x, c.x).rounded(.down))
                    guard left <= rightEdge else { continue }
                    let u = b - a, v = c - a
                    let det = u.x * v.y - u.y * v.x
                    guard abs(det) > 0.000001 else { continue }
                    let dx = V2(v.y, -u.y) / det, dy = V2(-v.x, u.x) / det
                    let start = dx * (left - a.x)
                    let colStart = Int(left), colEnd = Int(rightEdge)
                    if let texture = cutout, let vtx = vtxBuf.baseAddress {
                        let uv = vtx[ia].uv
                        let du = vtx[ib].uv - uv
                        let dv = vtx[ic].uv - uv
                        let lod = texture.lod(du * dx.x + dv * dx.y, du * dy.x + dv * dy.y)
                        for row in Int(top)...Int(bottom) {
                            var w = start + dy * (Float(row) - a.y)
                            let rowPtr = out + row * size
                            for col in colStart...colEnd {
                                if w.x >= 0 && w.y >= 0 && w.x + w.y <= 1 {
                                    let z = a.z + u.z * w.x + v.z * w.y
                                    if z > rowPtr[col], texture.sampleAlpha(uv + du * w.x + dv * w.y, lod: lod) >= cutoff {
                                        rowPtr[col] = z
                                    }
                                }
                                w += dx
                            }
                        }
                    } else {
                        for row in Int(top)...Int(bottom) {
                            var w = start + dy * (Float(row) - a.y)
                            let rowPtr = out + row * size
                            for col in colStart...colEnd {
                                if w.x >= 0 && w.y >= 0 && w.x + w.y <= 1 {
                                    let z = a.z + u.z * w.x + v.z * w.y
                                    if z > rowPtr[col] { rowPtr[col] = z }
                                }
                                w += dx
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Rasterize a caster whose radius spans more than twice the shadow map width
/// using Double projection and plane interpolation, so huge surfaces (such as
/// a 400 m slab beneath a 1 cm ring) do not lose depth accuracy across texels.
private func rasterizeLargeShadowBand(
    vertices: borrowing [Vertex], indices: borrowing [UInt32], points: borrowing [D3],
    cutout: RawAlphaTexture?, cutoff: Float,
    into pixels: UnsafeMutableBufferPointer<Float>, size: Int,
    bandTop: Int, bandBottom: Int
) {
    let limit = Double(size - 1)
    let dTop = Double(bandTop), dBottom = Double(bandBottom)
    let out = pixels.baseAddress!
    points.withUnsafeBufferPointer { ptsBuf in
        indices.withUnsafeBufferPointer { idxBuf in
            vertices.withUnsafeBufferPointer { vtxBuf in
                guard let pts = ptsBuf.baseAddress, let idx = idxBuf.baseAddress else { return }
                let idxCount = idxBuf.count
                for i in stride(from: 0, to: idxCount, by: 3) {
                    let ia = Int(idx[i]), ib = Int(idx[i + 1]), ic = Int(idx[i + 2])
                    let a = pts[ia], b = pts[ib], c = pts[ic]
                    let minY = min(a.y, b.y, c.y), maxY = max(a.y, b.y, c.y)
                    if maxY < dTop || minY > dBottom { continue }
                    let top = max(dTop, minY.rounded(.up))
                    let bottom = min(dBottom, maxY.rounded(.down))
                    guard top <= bottom else { continue }
                    let left = max(0, min(a.x, b.x, c.x).rounded(.up))
                    let rightEdge = min(limit, max(a.x, b.x, c.x).rounded(.down))
                    guard left <= rightEdge else { continue }
                    let u = b - a, v = c - a
                    let det = u.x * v.y - u.y * v.x
                    guard abs(det) > 0.000001 else { continue }
                    let dxX = v.y / det, dxY = -u.y / det
                    let dyX = -v.x / det, dyY = u.x / det
                    let startX = dxX * (left - a.x), startY = dxY * (left - a.x)
                    let colStart = Int(left), colEnd = Int(rightEdge)
                    if let texture = cutout, let vtx = vtxBuf.baseAddress {
                        let uv = vtx[ia].uv
                        let du = vtx[ib].uv - uv
                        let dv = vtx[ic].uv - uv
                        let dxf = V2(Float(dxX), Float(dxY)), dyf = V2(Float(dyX), Float(dyY))
                        let lod = texture.lod(du * dxf.x + dv * dxf.y, du * dyf.x + dv * dyf.y)
                        for row in Int(top)...Int(bottom) {
                            let fy = Double(row) - a.y
                            var wx = startX + dyX * fy
                            var wy = startY + dyY * fy
                            let rowPtr = out + row * size
                            for col in colStart...colEnd {
                                if wx >= 0 && wy >= 0 && wx + wy <= 1 {
                                    let z = Float(a.z + u.z * wx + v.z * wy)
                                    if z > rowPtr[col],
                                       texture.sampleAlpha(uv + du * Float(wx) + dv * Float(wy), lod: lod) >= cutoff {
                                        rowPtr[col] = z
                                    }
                                }
                                wx += dxX
                                wy += dyY
                            }
                        }
                    } else {
                        for row in Int(top)...Int(bottom) {
                            let fy = Double(row) - a.y
                            var wx = startX + dyX * fy
                            var wy = startY + dyY * fy
                            let rowPtr = out + row * size
                            for col in colStart...colEnd {
                                if wx >= 0 && wy >= 0 && wx + wy <= 1 {
                                    let z = Float(a.z + u.z * wx + v.z * wy)
                                    if z > rowPtr[col] { rowPtr[col] = z }
                                }
                                wx += dxX
                                wy += dyY
                            }
                        }
                    }
                }
            }
        }
    }
}
