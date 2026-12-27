import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Tile-local visibility with separate layers for water, glass and rain.
/// Allocate a separate optical depth plane only for a main view with lens
/// blur or nearby skin. Mirrors and ordinary frames remain tile-local.
public final class SoftwareRenderer: Sendable {
    public init() {}

    private let rays = SoftwareRays()
    let shadowPool = ShadowScratchPool()

    public func render(_ scene: RenderScene, settings: RenderSettings) -> HDRFrame {
        precondition(scene.camera.isValid)
        let width = settings.renderWidth, height = settings.renderHeight
        let aspect = Float(width) / Float(height)
        let shadows = SoftwareShadows(scene, width: width, height: height, pool: shadowPool)
        let localPlan = (!scene.areaLights.isEmpty || scene.hasLocalShadowCasters)
            ? LocalShadowAtlas.plan(scene, shadows: true) : nil
        let localShadows = localPlan.flatMap { SoftwareLocalShadowAtlas($0) }
        var reflection: HDRFrame?
        if let mirrored = scene.reflection() {
            let scale = min(0.5, 1024 / Float(max(width, height)))
            let w = max(1, Int((Float(width) * scale).rounded()))
            let h = max(1, Int((Float(height) * scale).rounded()))
            let mirror = Projection(mirrored, width: w, height: h, aspect: aspect)
            reflection = pass(mirrored, mirror, shadows: shadows, reflection: nil,
                              emitters: SoftwareEmitters(mirrored, aspect: aspect, rays: nil),
                              areaLights: SoftwareAreaLights(mirrored, plan: nil), localShadows: nil,
                              exposure: settings.exposure)
        }
        let view = Projection(scene, width: width, height: height, aspect: aspect)
        return pass(scene, view, shadows: shadows, reflection: reflection,
                    emitters: SoftwareEmitters(scene, aspect: aspect, rays: rays),
                    areaLights: SoftwareAreaLights(scene, plan: localPlan), localShadows: localShadows,
                    exposure: settings.exposure)
    }

    private func pass(_ scene: RenderScene, _ view: Projection, shadows: SoftwareShadows?,
                      reflection: HDRFrame?, emitters: SoftwareEmitters?,
                      areaLights: SoftwareAreaLights? = nil, localShadows: SoftwareLocalShadowAtlas? = nil,
                      exposure: Float) -> HDRFrame {
        let visible = scene.visibleDraws(aspect: view.aspect, height: view.height)
        let translucent = visible.filter { $0.material.isPrincipledTranslucent }
            .sorted { dot($0.offset, view.forward) > dot($1.offset, view.forward) }
        let baseVisible = translucent.isEmpty ? visible : visible.filter { !$0.material.isPrincipledTranslucent }
        let foam = Draw.whitewater(in: baseVisible, forward: view.forward)
        let draws = foam.isEmpty ? baseVisible : baseVisible.filter { $0.material.kind != .whitewater } + foam
        let coastal = scene.ocean.map { $0.hasCoastalSurface && scene.camera.position.y > $0.level } ?? false
        let wet = (scene.weather?.wetness ?? 0) > 0.001
        let batch = Batch(view, draws, softContact: !foam.isEmpty && coastal && draws.contains { $0.material.kind == .water },
                          wet: wet)
        let transBatch = translucent.isEmpty ? nil : Batch(view, translucent, softContact: false, wet: wet)
        let frost = SoftwareFrost(width: view.width, height: view.height, side: tileSide, draws: draws)
        let lighting = SoftwareLighting(scene, extent: view.extent, shadows: shadows, reflection: reflection,
                                        emitters: emitters, areaLights: areaLights, localShadows: localShadows)
        let filter = !scene.clipBelowWater && scene.camera.needsOpticalPass(draws, height: view.height)
        let ao = scene.clipBelowWater ? nil : scene.effects?.activeAmbientOcclusion
        let grade = scene.clipBelowWater ? nil : scene.effects?.cameraParameters(scene.camera, height: view.height)
        nonisolated(unsafe) let depth = (filter || grade != nil || ao != nil) ? UnsafeMutablePointer<Float>.allocate(capacity: view.width * view.height) : nil
        defer { depth?.deallocate() }
        let hasVolumes = !scene.volumes.isEmpty
        let hasParticles = !scene.particles.isEmpty
        nonisolated(unsafe) let opaqueZ = (transBatch != nil || hasVolumes || hasParticles) ? UnsafeMutablePointer<Float>.allocate(capacity: view.width * view.height) : nil
        defer { opaqueZ?.deallocate() }
        var views = SoftwareModeling(draws, exposure: exposure, right: view.right, up: view.up, forward: view.forward,
                                     rowStep: view.rowStep, width: view.width, height: view.height, orthographic: view.orthographic)
        let guide = views?.needsGuide == true ? UnsafeMutablePointer<V4>.allocate(capacity: view.width * view.height) : nil
        defer { guide?.deallocate() }
        guide?.initialize(repeating: .zero, count: view.width * view.height)
        views?.guide = guide
        let modeling = views
        if let modeling, guide != nil {
            // Cavity compares the facing of neighbouring pixels, so every tile's is laid down first.
            let guideTile: @Sendable (Int) -> Void = { batch.guide($0, draws: draws, modeling: modeling) }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: batch.bins.count, execute: guideTile)
            #else
            for tile in batch.bins.indices { guideTile(tile) }
            #endif
        }
        let pixels = [V3](unsafeUninitializedCapacity: view.width * view.height) { buffer, count in
            // concurrentPerform joins before the pointer leaves its lifetime.
            // Each tile initializes a distinct rectangle, including sky pixels.
            nonisolated(unsafe) let output = buffer.baseAddress!
            let renderTile: @Sendable (Int) -> Void = { tile in
                batch.render(tile, draws: draws, lighting: lighting, output: output,
                             opticalDepth: depth, opaqueDepth: opaqueZ, frost: frost, modeling: modeling)
            }
            #if canImport(Dispatch)
            DispatchQueue.concurrentPerform(iterations: batch.bins.count, execute: renderTile)
            #else
            for tile in batch.bins.indices { renderTile(tile) }
            #endif
            frost?.resolve(into: output)
            count = view.width * view.height
        }
        var composed = pixels
        if let transBatch, let rawOpaqueZ = opaqueZ {
            let backdrop = pixels
            nonisolated(unsafe) let zPtr = UnsafePointer(rawOpaqueZ)
            composed.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let output = buffer.baseAddress!
                let passTile: @Sendable (Int) -> Void = { tile in
                    transBatch.renderTranslucent(tile, draws: translucent, lighting: lighting,
                                                 backdrop: backdrop, opaqueDepth: zPtr, output: output)
                }
                #if canImport(Dispatch)
                DispatchQueue.concurrentPerform(iterations: transBatch.bins.count, execute: passTile)
                #else
                for tile in transBatch.bins.indices { passTile(tile) }
                #endif
            }
        }
        if hasVolumes, let rawOpaqueZ = opaqueZ {
            SoftwareVolumes(scene, lighting: lighting).composite(
                into: &composed, opaqueInvZ: rawOpaqueZ, width: view.width, height: view.height,
                forward: view.forward, right: view.right, up: view.up,
                extent: view.extent, near: view.near, far: view.far, orthographic: view.orthographic
            )
        }
        if hasParticles, let rawOpaqueZ = opaqueZ {
            SoftwareParticles.composite(
                scene: scene, into: &composed, opaqueInvZ: rawOpaqueZ,
                width: view.width, height: view.height,
                forward: view.forward, right: view.right, up: view.up,
                extent: view.extent, near: view.near, far: view.far
            )
        }
        var result: [V3]
        if let depth {
            let depths = UnsafeBufferPointer(start: depth, count: composed.count)
            let occluded = ao.map { SceneEffects.applyGTAO(composed, depth: depths, width: view.width, height: view.height, fovY: scene.camera.fovY, orthographicHeight: scene.camera.orthographicHeight, settings: $0) } ?? composed
            let graded = grade.map {
                SceneEffects.finish(occluded, depth: depths, width: view.width, height: view.height,
                                    params: $0, orthographic: view.orthographic)
            } ?? occluded
            result = filter ? LensFilter.apply(graded, depth: depths, width: view.width, height: view.height,
                                               optics: scene.camera.opticalParameters(height: view.height)) : graded
        } else {
            result = composed
        }
        if !scene.clipBelowWater && scene.bloomEnabled {
            SoftwareBloom.apply(&result, width: view.width, height: view.height)
        }
        return HDRFrame(width: view.width, height: view.height, pixels: result)
    }
}

private let tileSide = 32
private let subpixel = 256

private struct Projection {
    let width, height, columns: Int
    let aspect, near, far: Float
    let forward, right, up: V3
    let extent: V2
    let orthographic: Bool
    let rayStep: V3
    let rowStep: Float
    let waterClip: Float?

    init(_ scene: RenderScene, width: Int, height: Int, aspect: Float) {
        let camera = scene.camera
        self.width = width
        self.height = height
        columns = (width + tileSide - 1) / tileSide
        self.aspect = aspect
        waterClip = scene.clipBelowWater ? scene.waterLevel.map { Float($0 - camera.position.y) } : nil
        near = camera.near
        far = camera.far
        forward = camera.forward
        right = camera.right
        up = camera.up
        orthographic = camera.isOrthographic
        let slope = camera.verticalExtent
        extent = V2(slope * aspect, slope)
        rowStep = 2 * slope / Float(height)
        rayStep = right * rowStep
    }

    func project(_ p: V3) -> V3 {
        V3(dot(p, right) / extent.x, dot(p, up) / extent.y, dot(p, forward))
    }

    func unproject(_ p: V3) -> V3 {
        right * (p.x * extent.x) + up * (p.y * extent.y) + forward * p.z
    }

    // The scanline step describes the imaging plane at z=1. For a parallel
    // view that offset translates the ray instead of changing its direction.
    func divisor(_ z: Float) -> Float { orthographic ? 1 : z }
    func position(_ ray: V3, _ z: Float) -> V3 {
        orthographic ? (ray - forward) + forward * z : ray * z
    }

    func outcode(_ p: V3) -> Int {
        var mask = 0
        if p.z < near { mask |= 1 }
        if p.z > far { mask |= 2 }
        let w = divisor(p.z)
        if p.x < -w { mask |= 4 }
        if p.x > w { mask |= 8 }
        if p.y < -w { mask |= 16 }
        if p.y > w { mask |= 32 }
        return mask
    }

    func distance(_ p: V3, from plane: Int) -> Float {
        switch plane {
        case 1: p.z - near
        case 2: far - p.z
        case 4: divisor(p.z) + p.x
        case 8: divisor(p.z) - p.x
        case 16: divisor(p.z) + p.y
        default: divisor(p.z) - p.y
        }
    }
}

private struct ClipVertex {
    var p, normal: V3
    var uv: V2
    var mask: Int

    // Intersect from the closer endpoint for accuracy. On a tie, start
    // outside so shared edges get exactly the same point in either order.
    func intersection(_ other: ClipVertex, _ d: Float, _ e: Float, plane: Int, view: Projection) -> ClipVertex {
        let first = abs(d) < abs(e) || (abs(d) == abs(e) && d < 0)
        let a = first ? self : other, b = first ? other : self
        let t = first ? d / (d - e) : e / (e - d)
        var p = mix(a.p, b.p, t)
        switch plane {
        case 1: p.z = view.near
        case 2: p.z = view.far
        case 4: p.x = -view.divisor(p.z)
        case 8: p.x = view.divisor(p.z)
        case 16: p.y = -view.divisor(p.z)
        default: p.y = view.divisor(p.z)
        }
        return ClipVertex(p: p, normal: mix(a.normal, b.normal, t), uv: a.uv + (b.uv - a.uv) * t, mask: 0)
    }
}

private struct Batch {
    let view: Projection
    var bins: [[Int]]
    let hasWater: Bool
    let hasRain: Bool
    let hasGlass: Bool
    let softContact: Bool
    var triangles: [Triangle] = []

    init(_ view: Projection, _ draws: [Draw], softContact: Bool, wet: Bool = false) {
        self.softContact = softContact
        hasWater = draws.contains { $0.material.kind == .water || $0.material.kind == .liquid }
        hasRain = draws.contains { $0.material.isRainStreak }
        hasGlass = draws.contains { $0.material.kind == .glass }
        self.view = view
        let rows = (view.height + tileSide - 1) / tileSide
        bins = Array(repeating: [], count: view.columns * rows)
        // A dense floor may cover the screen while most of its millions
        // of triangles lie outside the lens. Grow only if more survive.
        let estimate = draws.reduce(0) { count, draw in
            let faces = draw.mesh.indexCount / 3
            return count + (draw.mesh.rasterPartition == nil ? faces : min(65_536, faces))
        }
        triangles.reserveCapacity(estimate)
        var spans = [RasterSpan]()
        var vertices = [ClipVertex](), polygon = [ClipVertex](), scratch = [ClipVertex]()
        for (id, draw) in draws.enumerated() {
            spans.removeAll(keepingCapacity: true)
            if let partition = draw.mesh.rasterPartition {
                let frustum = RasterFrustum(draw, right: view.right, up: view.up, forward: view.forward,
                                            slopes: view.extent, near: view.near, far: view.far, orthographic: view.orthographic)
                partition.select(draw.mesh, view: frustum, into: &spans)
            } else { spans.append(RasterSpan(draw.mesh)) }
            let water = draw.material.kind == .water
            let needsBasis = draw.material.kind == .hair || draw.material.corneaRadius > 0 ||
                (draw.material.normalMap != nil && !water && draw.material.kind != .terrain) ||
                (wet && (draw.material.kind == .skin || draw.material.kind == .fabric))
            let source = draw.mesh.vertices
            for span in spans {
                vertices.removeAll(keepingCapacity: true)
                vertices.reserveCapacity(span.vertices.count)
                for j in span.vertices {
                    let vertex = source[j]
                    let p = view.project(draw.transform(vertex.position))
                    // Water stores signed bed depth in normal.y, not a unit normal.
                    let normal = water ? vertex.normal : draw.transformNormal(vertex.normal)
                    vertices.append(ClipVertex(p: p, normal: normal, uv: vertex.uv, mask: view.outcode(p)))
                }
                let indices = draw.mesh.indices, base = span.vertices.lowerBound
                for i in stride(from: span.indices.lowerBound, to: span.indices.upperBound, by: 3) {
                    let a = vertices[Int(indices[i]) - base], b = vertices[Int(indices[i + 1]) - base]
                    let c = vertices[Int(indices[i + 2]) - base]
                    if a.mask & b.mask & c.mask != 0 { continue }
                    let mask = a.mask | b.mask | c.mask
                    let basis = needsBasis ? TangentFrame(a, b, c, view) : TangentFrame()
                    if mask == 0 {
                        append(a, b, c, id, i, basis)
                        continue
                    }
                    // Sutherland-Hodgman before division, including vertices behind the eye.
                    polygon.removeAll(keepingCapacity: true)
                    polygon.append(a)
                    polygon.append(b)
                    polygon.append(c)
                    for bit in 0..<6 where mask & (1 << bit) != 0 {
                        let plane = 1 << bit
                        guard var previous = polygon.last else { break }
                        var d = view.distance(previous.p, from: plane)
                        scratch.removeAll(keepingCapacity: true)
                        for current in polygon {
                            let e = view.distance(current.p, from: plane)
                            if (d < 0 && e > 0) || (e < 0 && d > 0) {
                                scratch.append(previous.intersection(current, d, e, plane: plane, view: view))
                            }
                            if e >= 0 { scratch.append(current) }
                            previous = current
                            d = e
                        }
                        swap(&polygon, &scratch)
                    }
                    for j in polygon.indices.dropFirst(2) {
                        append(polygon[0], polygon[j - 1], polygon[j], id, i, basis)
                    }
                }
            }
        }
    }

    private mutating func append(_ a: ClipVertex, _ b: ClipVertex, _ c: ClipVertex, _ id: Int, _ source: Int, _ basis: TangentFrame) {
        guard let triangle = Triangle(a, b, c, id, source, basis, view) else { return }
        let index = triangles.count
        triangles.append(triangle)
        for y in triangle.top / tileSide...triangle.bottom / tileSide {
            for x in triangle.left / tileSide...triangle.right / tileSide {
                bins[y * view.columns + x].append(index)
            }
        }
    }

    /// Lays down, for one tile, the facing of the nearest surface a cavity view shades.
    func guide(_ tile: Int, draws: [Draw], modeling: SoftwareModeling) {
        let left = (tile % view.columns) * tileSide, top = (tile / view.columns) * tileSide
        for id in bins[tile] {
            let triangle = triangles[id]
            guard modeling.usesCavity(triangle.draw), let source = modeling.sources[triangle.draw] else { continue }
            let facet = source.look.view.flat
                ? modeling.facet(draws[triangle.draw], source, triangle: triangle.source, toward: view.forward) : nil
            triangle.fragments(left, top, view) { pixel, depth, weights in
                let smooth = triangle.normal(weights)
                modeling.record(x: left + pixel % tileSide, y: top + pixel / tileSide, depth: depth,
                                normal: facet ?? (triangle.backFace != source.look.mirrored ? -smooth : smooth))
            }
        }
    }

    func render(_ tile: Int, draws: [Draw], lighting: SoftwareLighting, output: UnsafeMutablePointer<V3>,
                opticalDepth: UnsafeMutablePointer<Float>?, opaqueDepth: UnsafeMutablePointer<Float>? = nil,
                frost: SoftwareFrost?, modeling: SoftwareModeling? = nil) {
        let left = (tile % view.columns) * tileSide, top = (tile / view.columns) * tileSide
        let right = min(left + tileSide, view.width), bottom = min(top + tileSide, view.height)
        let layer = tileSide * tileSide
        let empty = bins[tile].isEmpty
        let water = hasWater && bins[tile].contains { id in
            let kind = draws[triangles[id].draw].material.kind
            return kind == .water || kind == .liquid
        }
        let rain = hasRain && bins[tile].contains { draws[triangles[$0].draw].material.isRainStreak }
        let glass = hasGlass && bins[tile].contains { draws[triangles[$0].draw].material.kind == .glass }
        let rainOffset = water ? layer * 2 : layer
        let glassOffset = rainOffset + (rain ? layer : 0)
        let capacity = empty ? 0 : glassOffset + (glass ? layer : 0)
        let hasLakeQuad = water && lighting.ocean == nil
        withUnsafeTemporaryAllocation(of: Hit.self, capacity: capacity) { hits in
            hits.initialize(repeating: Hit())
            defer { hits.deinitialize() }
            withUnsafeTemporaryAllocation(of: LakeQuad.self, capacity: hasLakeQuad ? layer : 0) { lakeQuads in
                if hasLakeQuad { lakeQuads.initialize(repeating: LakeQuad()) }
                defer { if hasLakeQuad { lakeQuads.deinitialize() } }
            var foam = [V4]()
            for id in bins[tile] {
                let triangle = triangles[id]
                let material = draws[triangle.draw].material
                if material.kind == .whitewater {
                    // These meshes are submitted last so opaque and water
                    // depths are final. Only occupied tiles need a buffer.
                    if foam.isEmpty { foam = [V4](repeating: .zero, count: glass ? 2*layer : layer) }
                    triangle.fragments(left, top, view) { pixel, depth, w in
                        let closest = max(hits[pixel].depth, water ? hits[pixel+layer].depth : 0)
                        guard depth > closest else { return }
                        let z = 1/depth
                        let px = Float(left + pixel%tileSide)+0.5
                        let py = Float(top + pixel/tileSide)+0.5
                        let ray = view.forward + view.up*(view.extent.y-py*view.rowStep)
                            + view.rayStep*(px-0.5*Float(view.width))
                        let direction = view.orthographic ? view.forward : normalized(ray)
                        let n = normalized(triangle.waterNormal(w,z))
                        var s = lighting.whitewater(material,at:view.position(ray,z),normal:n,view:-direction,
                                                    flow:triangle.uv(w,z).uv,pixel:view.rowStep*view.divisor(z))
                        if softContact, closest > 0 {
                            let width = min(0.032,0.008+2.5*view.rowStep*view.divisor(z))
                            let fade = softwareSmooth(0,width,1/closest-z)
                            s.w *= fade+(1-fade)*softwareSmooth(10,30,z)
                        }
                        let light = lighting.fog(V3(s.x,s.y,s.z),direction,(view.orthographic ? 1 : length(ray))*z)
                        let i = glass && depth > hits[pixel+glassOffset].depth ? pixel+layer : pixel
                        foam[i] = V4(light,1)*s.w + foam[i]*(1-s.w)
                    }
                    continue
                }
                let liquid = material.kind == .water || material.kind == .liquid
                let offset = material.kind == .glass ? glassOffset : material.isRainStreak ? rainOffset : liquid ? layer : 0
                triangle.rasterize(id, left, top, hits, offset, material, view)
            }
            if hasLakeQuad {
                // Precompute lake wave normals and reflection UVs across the tile so
                // 2x2 quads evaluate the same normal variance and 4-tap filter as Metal.
                let hasReflection = lighting.reflection != nil
                for y in top..<bottom {
                    let sy = (1 - (2 * Float(y) + 1) / Float(view.height)) * view.extent.y
                    let row = view.forward + view.up * sy
                    for x in left..<right {
                        let index = (y - top) * tileSide + x - left
                        let hit = hits[index]
                        let lake = hits[index + layer]
                        guard lake.depth > hit.depth else { continue }
                        let triangle = triangles[lake.index]
                        let material = draws[triangle.draw].material
                        guard material.kind == .water else { continue }
                        let ray = row + view.rayStep * (Float(x) + 0.5 - Float(view.width) * 0.5)
                        let z = 1 / lake.depth
                        let position = view.position(ray, z)
                        let dpdx = (view.rayStep - ray * (triangle.gradientX.z * z)) * view.divisor(z)
                        let dpdy = (view.up * -view.rowStep - ray * (triangle.gradientY.z * z)) * view.divisor(z)
                        let n = lighting.lakeNormal(p: lighting.originXZ + V2(position.x, position.z),
                                                    uv: triangle.uv(lake.weights, z),
                                                    dXZdx: V2(dpdx.x, dpdx.z), dXZdy: V2(dpdy.x, dpdy.z),
                                                    map: material.normalMap)
                        let uv = hasReflection
                            ? lighting.reflectionUV(view.orthographic ? view.forward : normalized(ray), normal: n,
                                                    depth: max(0, triangle.waterNormal(lake.weights, z).y))
                            : .zero
                        lakeQuads[index] = LakeQuad(normal: n, uv: uv, valid: true)
                    }
                }
            }
            for y in top..<bottom {
                let sy = (1 - (2 * Float(y) + 1) / Float(view.height)) * view.extent.y
                let row = view.forward + view.up * sy
                for x in left..<right {
                    let ray = row + view.rayStep * (Float(x) + 0.5 - Float(view.width) * 0.5)
                    let rayLength: Float = view.orthographic ? 1 : length(ray)
                    let direction = view.orthographic ? view.forward : ray / rayLength
                    let index = (y - top) * tileSide + x - left
                    let hit = empty ? Hit() : hits[index]
                    let pane = glass ? hits[index + glassOffset] : Hit()
                    var color: V3
                    var skin = false
                    // A modeling look is not scene light, so the air between adds nothing to it.
                    var painted = false
                    if water && hits[index + layer].depth > hit.depth {
                        let lake = hits[index + layer]
                        let triangle = triangles[lake.index]
                        let z = 1 / lake.depth
                        let waterNormal = triangle.waterNormal(lake.weights, z)
                        let depth = lighting.ocean == nil ? max(0, waterNormal.y) : 16
                        let path = hit.index < 0 ? Float.infinity : max(0, (1 / hit.depth - z) * rayLength)
                        var bed: V3?
                        let material = draws[triangle.draw].material
                        let readsBed = material.kind == .liquid || lighting.bedAbsorption != nil
                        if readsBed, path < (lighting.bedAbsorption != nil ? 2.6 : 14) {
                            let bottom = triangles[hit.index]
                            bed = bottom.shade(hit.weights, 1 / hit.depth, draws[bottom.draw],
                                               lighting, direction, ray, view).light
                        }
                        let surface: V3
                        var submerged: SubmergedGlass?
                        if pane.depth > hit.depth && lake.depth > pane.depth {
                            let window = triangles[pane.index]
                            let sheet = window.glass(pane, draws[window.draw], lighting, direction, ray, view)
                            submerged = SubmergedGlass(sheet: sheet, distance: max(0, (1 / pane.depth - z) * rayLength))
                        }
                        if material.kind == .liquid {
                            // Stop absorption where the ray leaves the nearest
                            // sheet, even when the opaque bed is much farther on.
                            let exit = lake.exitDepth
                            let hasExit = !material.liquidIsOpen && exit > hit.depth && exit < lake.depth
                            let chord = hasExit ? (1 / exit - z) * rayLength : Float.infinity
                            let finish = lighting.liquidFinish(draws[triangle.draw], triangle: triangle.source,
                                uv: triangle.uv(lake.weights, z), normal: normalized(waterNormal), view: -direction,
                                position: view.position(ray, z), footprint: view.rowStep * view.divisor(z), chord: chord, mappedNormal: triangle.basis.mapped)
                            surface = lighting.liquid(finish, position: view.position(ray, z), ray: direction, path: min(path, chord),
                                                      bed: bed, glass: submerged) + material.emission
                        } else {
                            let dpdx = (view.rayStep - ray * (triangle.gradientX.z * z)) * view.divisor(z)
                            let dpdy = (view.up * -view.rowStep - ray * (triangle.gradientY.z * z)) * view.divisor(z)
                            let dw = lighting.ocean == nil && depth < 1.5 ? triangle.waterDepthWidth(z, depth) : 0
                            var cachedNormal: V3?
                            var variance: Float = 0
                            var rDX = V2.zero, rDY = V2.zero
                            if hasLakeQuad && lakeQuads[index].valid {
                                let q = lakeQuads[index]
                                cachedNormal = q.normal
                                let nx = index ^ 1
                                if (x ^ 1) < right && lakeQuads[nx].valid {
                                    let qx = lakeQuads[nx]
                                    let dn = qx.normal - q.normal
                                    variance += dot(dn, dn)
                                    rDX = (qx.uv - q.uv) * 0.25
                                }
                                let ny = index ^ tileSide
                                if (y ^ 1) < bottom && lakeQuads[ny].valid {
                                    let qy = lakeQuads[ny]
                                    let dn = qy.normal - q.normal
                                    variance += dot(dn, dn)
                                    rDY = (qy.uv - q.uv) * 0.25
                                }
                            }
                            surface = lighting.water(material, uv: triangle.uv(lake.weights, z),
                                                     position: view.position(ray, z), ray: direction, depth: depth, path: path,
                                                     bed: bed, normal: waterNormal, pixelWidth: view.rowStep * view.divisor(z),
                                                     dXZdx: V2(dpdx.x, dpdx.z), dXZdy: V2(dpdy.x, dpdy.z),
                                                     depthWidth: dw, cachedNormal: cachedNormal,
                                                     normalVariance: variance, reflectionDX: rDX, reflectionDY: rDY,
                                                     glass: submerged)
                        }
                        color = lighting.fog(surface, direction, rayLength * z)
                    } else if hit.index < 0 {
                        color = lighting.sky(direction)
                    } else if let modeling, let source = modeling.sources[triangles[hit.index].draw] {
                        let triangle = triangles[hit.index], draw = draws[triangle.draw]
                        let distance = 1 / hit.depth
                        var lit: V3?
                        if source.look.overScene {
                            let facet = source.look.view.flat
                                ? modeling.facet(draw, source, triangle: triangle.source, toward: direction) : nil
                            let surface = triangle.shade(hit.weights, distance, draw, lighting, direction, ray, view, facet: facet)
                            skin = surface.skin
                            lit = lighting.fog(surface.light, direction, rayLength * distance)
                        } else { painted = true }
                        color = modeling.shade(source, draw, triangle: triangle.source, position: view.position(ray, distance),
                                               direction: direction, depth: distance, normal: triangle.normal(hit.weights),
                                               uv: triangle.uv(hit.weights, distance), lit: lit, x: x, y: y)
                    } else {
                        let triangle = triangles[hit.index]
                        let distance = 1 / hit.depth
                        let surface = triangle.shade(hit.weights, distance, draws[triangle.draw],
                                                     lighting, direction, ray, view)
                        skin = surface.skin
                        color = lighting.fog(surface.light, direction, rayLength * distance)
                    }
                    let pixel = y * view.width + x
                    let waterDepth = water ? hits[index + layer].depth : 0
                    let closest = max(waterDepth, hit.depth)
                    if lighting.scattering.active && !painted {
                        let distance = closest > 0 ? rayLength / closest : Float.infinity
                        color += lighting.scattering.radiance(direction, distance: distance)
                    }
                    if !foam.isEmpty {
                        let f = foam[index]
                        color = V3(f.x,f.y,f.z) + color*(1-f.w)
                    }
                    let drop = rain ? hits[index + rainOffset] : Hit()
                    if drop.depth > closest && drop.depth <= pane.depth {
                        let z = 1 / drop.depth
                        let uv = triangles[drop.index].uv(drop.weights, z).uv
                        color = lighting.precipitation(over: color, uv: uv, distance: rayLength * z)
                    }
                    if pane.depth > closest {
                        let window = triangles[pane.index]
                        let sheet = window.glass(pane, draws[window.draw], lighting, direction, ray, view)
                        let distance = rayLength / pane.depth
                        let scatter = lighting.scattering.active ? lighting.scattering.radiance(direction, distance: distance) : .zero
                        let air = lighting.fog(.zero, direction, distance) + scatter
                        let through = (color - air) * sheet.transmission
                        color = lighting.fog(sheet.front, direction, distance) + scatter + through
                        if let frost, drop.depth <= pane.depth, foam.isEmpty || foam[index+layer].w == 0 {
                            let radius = sheet.pane.spread * (1 - closest / pane.depth) / view.rowStep
                            let exit = sheet.pane.displacement
                            let delta = exit - (view.orthographic ? view.forward : ray) * dot(exit, view.forward)
                            let projected = V2(dot(delta, view.right), -dot(delta, view.up)) / view.rowStep
                            frost.store(V4(through, radius), transmission: sheet.transmission, x: x, y: y,
                                        projection: V4(projected.x, projected.y, closest, pane.depth))
                        }
                    }
                    if glass && !foam.isEmpty {
                        let f = foam[index+layer]
                        color = V3(f.x,f.y,f.z) + color*(1-f.w)
                    }
                    if drop.depth > max(closest, pane.depth) {
                        let z = 1 / drop.depth
                        let uv = triangles[drop.index].uv(drop.weights, z).uv
                        color = lighting.precipitation(over: color, uv: uv, distance: rayLength * z)
                    }
                    if let opaqueDepth {
                        opaqueDepth.advanced(by: pixel).initialize(to: max(closest, pane.depth))
                    }
                    if let opticalDepth {
                        let z = closest > 0 ? min(65504, 1 / closest) : 65504
                        opticalDepth.advanced(by: pixel).initialize(to: skin ? -z : z)
                    }
                    output.advanced(by: pixel).initialize(to: color)
                }
            }
            }
        }
    }

    private static let frostTaps: [V2] = [
        V2(0.32, 0.14), V2(-0.18, 0.30), V2(-0.29, -0.19), V2(0.20, -0.28),
        V2(0.62, -0.12), V2(0.41, 0.49), V2(-0.10, 0.63), V2(-0.56, 0.31),
        V2(-0.60, -0.22), V2(-0.18, -0.61), V2(0.42, -0.48),
        V2(0.95, 0.18), V2(0.54, 0.80), V2(-0.24, 0.94), V2(-0.86, 0.45),
        V2(-0.92, -0.34), V2(-0.36, -0.90), V2(0.44, -0.86), V2(0.88, -0.42)
    ]

    /// Composite principled translucent (transmissive and/or partial-opacity) draws
    /// back-to-front over the already-shaded opaque backdrop, one nearest front face per draw.
    func renderTranslucent(_ tile: Int, draws: [Draw], lighting: SoftwareLighting, backdrop: [V3],
                           opaqueDepth: UnsafePointer<Float>, output: UnsafeMutablePointer<V3>) {
        let ids = bins[tile]
        guard !ids.isEmpty else { return }
        var drawIDs = [Int]()
        for id in ids {
            let d = triangles[id].draw
            if !drawIDs.contains(d) { drawIDs.append(d) }
        }
        drawIDs.sort()
        let left = (tile % view.columns) * tileSide, top = (tile / view.columns) * tileSide
        let right = min(left + tileSide, view.width), bottom = min(top + tileSide, view.height)
        let layer = tileSide * tileSide
        let w = view.width, h = view.height
        let wf = Float(w), hf = Float(h)
        withUnsafeTemporaryAllocation(of: Hit.self, capacity: layer) { hits in
            hits.initialize(repeating: Hit())
            defer { hits.deinitialize() }
            for (pass, drawID) in drawIDs.enumerated() {
                if pass > 0 { hits.update(repeating: Hit()) }
                let draw = draws[drawID]
                let material = draw.material
                for id in ids where triangles[id].draw == drawID {
                    triangles[id].rasterize(id, left, top, hits, 0, material, view)
                }
                let avgScale = (abs(draw.scale.x) + abs(draw.scale.y) + abs(draw.scale.z)) / 3
                for y in top..<bottom {
                    let sy = (1 - (2 * Float(y) + 1) / hf) * view.extent.y
                    let row = view.forward + view.up * sy
                    for x in left..<right {
                        let hit = hits[(y - top) * tileSide + x - left]
                        guard hit.index >= 0 else { continue }
                        let pixel = y * w + x
                        guard hit.depth > opaqueDepth[pixel] else { continue }
                        let ray = row + view.rayStep * (Float(x) + 0.5 - wf * 0.5)
                        let rayLength: Float = view.orthographic ? 1 : length(ray)
                        let direction = view.orthographic ? view.forward : ray / rayLength
                        let z = 1 / hit.depth
                        let triangle = triangles[hit.index]
                        let built = triangle.buildSurface(hit.weights, z, draw, lighting, direction, ray, view)
                        let position = view.position(ray, z)
                        let viewDir = -direction
                        var surface = built.surface
                        if dot(surface.normal, viewDir) < 0 { surface.normal = -surface.normal }
                        guard let p = surface.principled else { continue }
                        let shaded: V3
                        if p.transmission > 0 && surface.metallic < 1 {
                            let n = surface.normal
                            let nv = max(0.001, dot(n, viewDir))
                            var sx = Float(x), syPix = Float(y)
                            if !p.thinWalled {
                                let eta = 1 / p.ior
                                let sin2T = eta * eta * max(0, 1 - nv * nv)
                                let refr = sin2T < 1
                                    ? normalized(n * (eta * nv - sqrtf(1 - sin2T)) - viewDir * eta)
                                    : direction
                                let shiftDist = avgScale * 0.65 * nv
                                let proj = view.project(position + refr * shiftDist)
                                if proj.z > view.near {
                                    let qx = (0.5 + 0.5 * proj.x / view.divisor(proj.z)) * wf - 0.5
                                    let qy = (0.5 - 0.5 * proj.y / view.divisor(proj.z)) * hf - 0.5
                                    let ix = max(0, min(w - 1, Int(qx.rounded())))
                                    let iy = max(0, min(h - 1, Int(qy.rounded())))
                                    if opaqueDepth[iy * w + ix] < hit.depth {
                                        sx = qx; syPix = qy
                                    }
                                }
                            }
                            let cx = max(0, min(w - 1, Int(sx.rounded())))
                            let cy = max(0, min(h - 1, Int(syPix.rounded())))
                            var refrColor = backdrop[cy * w + cx]
                            let centerInvZ = opaqueDepth[cy * w + cx]
                            let behindZ: Float = centerInvZ > 0 ? 1 / centerInvZ : 65504
                            let focal = 0.5 * hf / view.extent.y
                            let spread = 0.105 * p.rawRoughness * p.rawRoughness
                            let blur = min(11, focal * spread * saturate(1 - z / max(z, behindZ)))
                            if blur >= 0.5 {
                                var sum = refrColor
                                var weight: Float = 1
                                for tap in Self.frostTaps {
                                    let tx = max(0, min(w - 1, Int((sx + tap.x * blur).rounded())))
                                    let ty = max(0, min(h - 1, Int((syPix + tap.y * blur).rounded())))
                                    if opaqueDepth[ty * w + tx] < hit.depth {
                                        sum += backdrop[ty * w + tx]
                                        weight += 1
                                    }
                                }
                                refrColor = sum / weight
                            }
                            let lit = lighting.principledSurface(surface, p, position: position, view: viewDir,
                                                                 draw: draw, emitted: built.emitted,
                                                                 refracted: refrColor, hasBackdrop: true)
                            let dist = rayLength * z
                            let fogged = lighting.fog(lit.front, direction, dist)
                            let air = lighting.fog(.zero, direction, dist)
                            shaded = fogged - air * lit.transWeight + lit.transmitted
                        } else {
                            let lit = lighting.surface(surface, position: position, view: viewDir,
                                                       draw: draw, emitted: built.emitted)
                            shaded = lighting.fog(lit, direction, rayLength * z)
                        }
                        if p.opacity < 0.999 {
                            output[pixel] = mix(output[pixel], shaded, p.opacity)
                        } else {
                            output[pixel] = shaded
                        }
                    }
                }
            }
        }
    }
}

private struct LakeQuad {
    var normal: V3 = .zero
    var uv: V2 = .zero
    var valid = false
}

private struct Hit {
    var index = -1
    var depth: Float = 0
    var exitDepth: Float = 0
    var weights: V3 = .zero
}

// Shift by half a pixel here so integer pixel indices address sample centers.
private struct Point {
    let x, y: Int

    init(_ p: V3, _ q: Float, _ view: Projection) {
        x = Int(((1 + p.x * q) * Float(view.width * subpixel / 2)).rounded()) - subpixel / 2
        y = Int(((1 - p.y * q) * Float(view.height * subpixel / 2)).rounded()) - subpixel / 2
    }
}

private struct Edge {
    let dx, dy, constant, threshold: Int

    init(_ a: Point, _ b: Point, _ sign: Int) {
        dx = sign * (a.y - b.y) * subpixel
        dy = sign * (b.x - a.x) * subpixel
        constant = sign * (a.x * b.y - a.y * b.x)
        // Top-left fill convention for either winding, screen Y pointing down.
        threshold = dx > 0 || (dx == 0 && dy > 0) ? 0 : 1
    }

    func at(_ x: Int, _ y: Int) -> Int { constant + x * dx + y * dy }
}

private struct Triangle {
    let left, right, top, bottom, draw, source: Int
    let ab, bc, ca: Edge
    let reciprocal: V3
    let n0, n1, n2: V3
    let uv0, uv1, uv2: V2
    let backFace: Bool
    let basis: TangentFrame
    let gradientX, gradientY: V3
    let axialDepth: V3?

    init?(_ a: ClipVertex, _ b: ClipVertex, _ c: ClipVertex, _ id: Int, _ source: Int,
          _ basis: TangentFrame, _ view: Projection) {
        let depths = V3(a.p.z, b.p.z, c.p.z)
        axialDepth = view.orthographic ? depths : nil
        let q = view.orthographic ? V3(repeating: 1) : V3(repeating: 1) / depths
        let i = Point(a.p, q.x, view), j = Point(b.p, q.y, view), k = Point(c.p, q.z, view)
        left = max(0, (min(i.x, j.x, k.x) + subpixel - 1) / subpixel)
        right = min(view.width - 1, max(i.x, j.x, k.x) >> 8)
        top = max(0, (min(i.y, j.y, k.y) + subpixel - 1) / subpixel)
        bottom = min(view.height - 1, max(i.y, j.y, k.y) >> 8)
        guard left <= right, top <= bottom else { return nil }
        let area = (j.x - i.x) * (k.y - i.y) - (j.y - i.y) * (k.x - i.x)
        guard area != 0 else { return nil }
        backFace = area > 0 // screen Y points down
        let sign = area > 0 ? 1 : -1
        ab = Edge(i, j, sign)
        bc = Edge(j, k, sign)
        ca = Edge(k, i, sign)
        reciprocal = q / Float(abs(area))
        draw = id
        self.source = source
        self.basis = basis
        n0 = a.normal; n1 = b.normal; n2 = c.normal
        uv0 = a.uv; uv1 = b.uv; uv2 = c.uv
        let u = V3(a.uv.x, b.uv.x, c.uv.x), v = V3(a.uv.y, b.uv.y, c.uv.y)
        let dx = V3(Float(bc.dx), Float(ca.dx), Float(ab.dx)) * reciprocal
        let dy = V3(Float(bc.dy), Float(ca.dy), Float(ab.dy)) * reciprocal
        gradientX = V3(dot(dx, u), dot(dx, v), view.orthographic ? 0 : dx.sum())
        gradientY = V3(dot(dy, u), dot(dy, v), view.orthographic ? 0 : dy.sum())
    }

    func rasterize(_ id: Int, _ x: Int, _ y: Int, _ hits: UnsafeMutableBufferPointer<Hit>,
                   _ layer: Int, _ material: Material, _ view: Projection) {
        let cutout = material.alphaCutoff > 0 ? material.albedo : nil
        fragments(x,y,view) { pixel, depth, weights in
            let index = pixel+layer
            if material.kind == .liquid && backFace && !material.liquidIsOpen {
                hits[index].exitDepth = max(hits[index].exitDepth, depth)
            }
            if depth > hits[index].depth,
               cutout.map({ uv(weights, 1 / depth).sample($0).w >= material.alphaCutoff }) ?? true {
                hits[index].index = id
                hits[index].depth = depth
                hits[index].weights = weights
            }
        }
    }

    @inline(__always)
    func fragments(_ x: Int, _ y: Int, _ view: Projection, _ emit: (Int, Float, V3) -> Void) {
        let x0 = max(x, left), x1 = min(x + tileSide - 1, right)
        let y0 = max(y, top), y1 = min(y + tileSide - 1, bottom)
        for row in y0...y1 {
            var a = bc.at(x0, row), b = ca.at(x0, row), c = ab.at(x0, row)
            let start = (row - y) * tileSide + x0 - x
            let vertical = view.forward.y + view.up.y * (view.extent.y - (Float(row) + 0.5) * view.rowStep)
            for pixel in start...(start + (x1 - x0)) {
                if a >= bc.threshold && b >= ca.threshold && c >= ab.threshold {
                    let weights = V3(Float(a), Float(b), Float(c)) * reciprocal
                    if let axialDepth {
                        // Linear barycentrics for depth and attributes. Keep the
                        // reciprocal-depth buffer convention used by all layers.
                        let z = dot(weights, axialDepth)
                        if let clip = view.waterClip {
                            let sx = Float(x + pixel % tileSide) + 0.5 - Float(view.width) * 0.5
                            guard vertical + view.rayStep.y * sx + view.forward.y * (z - 1) >= clip else {
                                a += bc.dx; b += ca.dx; c += ab.dx
                                continue
                            }
                        }
                        let depth = 1 / z
                        emit(pixel, depth, weights * depth)
                    } else {
                        let depth = weights.sum()
                        if view.waterClip.map({ vertical >= $0 * depth }) ?? true { emit(pixel,depth,weights) }
                    }
                }
                a += bc.dx
                b += ca.dx
                c += ab.dx
            }
        }
    }
}

private struct TangentFrame {
    var tangent: V3 = .zero
    var bitangent: V3 = .zero

    init() {}

    init(_ a: ClipVertex, _ b: ClipVertex, _ c: ClipVertex, _ view: Projection) {
        let s = b.uv - a.uv, t = c.uv - a.uv
        let det = s.x * t.y - s.y * t.x
        guard det != 0 else { return }
        let ab = view.unproject(b.p - a.p), ac = view.unproject(c.p - a.p)
        let sign: Float = det > 0 ? 1 : -1
        tangent = normalized(ab * t.y - ac * s.y) * sign
        bitangent = normalized(ac * s.x - ab * t.x) * sign
    }

    func sampled(_ map: Texture2D, _ uv: SoftwareUV, around normal: V3) -> (normal: V3, encoded: V3) {
        let encoded = uv.detail(map)
        return (mapped(normal, encoded), encoded)
    }

    func mapped(_ normal: V3, _ encoded: V3) -> V3 {
        mappedSigned(normal, encoded * 2 - V3(repeating: 1))
    }

    func mappedSigned(_ normal: V3, _ m: V3) -> V3 {
        let t = normalized(tangent - normal * dot(normal, tangent))
        let b = cross(normal, t)
        let handedness = dot(b, bitangent)
        guard handedness != 0 else { return normal }
        let n = t * m.x + b * (handedness > 0 ? m.y : -m.y) + normal * m.z
        return n == .zero ? normal : normalized(n)
    }
}

private extension Triangle {
    func glass(_ hit: Hit, _ draw: Draw, _ lighting: SoftwareLighting,
               _ direction: V3, _ ray: V3, _ view: Projection) -> SoftwareGlass {
        let material = draw.material
        let z = 1 / hit.depth, w = hit.weights
        let coords = uv(w, z)
        var n = normalized(n0 * w.x + n1 * w.y + n2 * w.z)
        let box = taps(draw, n, z, ray, view)
        if dot(n, direction) > 0 { n = -n }
        var surface = SoftwareSurface(material, n, coords, factors: box.flatMap { box in material.orm.map(box.sample) })
        if let map = material.albedo { surface.base *= box?.rgb(map) ?? coords.rgb(map) }
        if let map = material.normalMap {
            let (mapped, sample) = box?.mapped(map, around: n) ?? basis.sampled(map, coords, around: n)
            if ThinGlass.validNormal(mapped, geometric: n, view: -direction) { surface.normal = mapped }
            surface.filterNormal(sample)
        }
        var emitted = material.emission
        if let map = material.emissionMap, emitted != .zero {
            let texel = box?.rgb(map) ?? coords.rgb(map)
            emitted *= V3(max(0, texel.x), max(0, texel.y), max(0, texel.z))
        }
        return SoftwareGlass(surface, emission: emitted, lighting: lighting,
                             position: view.position(ray, z), view: -direction)
    }

    /// The blended box projection here, for draws that have one. The steps
    /// across a pixel follow from the plane of the triangle.
    @inline(__always)
    private func taps(_ draw: Draw, _ normal: V3, _ z: Float, _ ray: V3, _ view: Projection) -> BoxTaps? {
        guard let blend = draw.material.boxBlend else { return nil }
        return BoxTaps(blend, draw: draw, position: view.position(ray, z), normal: normal,
                       dx: (view.rayStep - ray * (gradientX.z * z)) * view.divisor(z),
                       dy: (view.up * -view.rowStep - ray * (gradientY.z * z)) * view.divisor(z))
    }

    /// Both sets of a forked draw's coordinates here, for triangles that
    /// carry a second. The point's shares are taken from the whole mesh
    /// triangle, so a triangle cut at the screen's edge reads the same.
    @inline(__always)
    private func forked(_ draw: Draw, _ z: Float, _ ray: V3, _ view: Projection) -> ForkTaps? {
        guard draw.material.forked else { return nil }
        return ForkTaps(draw, triangle: source, at: ForkTaps.weights(of: view.position(ray, z), draw, triangle: source),
                        dx: (view.rayStep - ray * (gradientX.z * z)) * view.divisor(z),
                        dy: (view.up * -view.rowStep - ray * (gradientY.z * z)) * view.divisor(z))
    }

    /// The smoothed normal. Normalization cancels the common denominator of the weights.
    func normal(_ weights: V3) -> V3 {
        normalized(n0 * weights.x + n1 * weights.y + n2 * weights.z)
    }

    func waterNormal(_ weights: V3, _ z: Float) -> V3 {
        (n0 * weights.x + n1 * weights.y + n2 * weights.z) * z
    }

    func waterDepthWidth(_ z: Float, _ depth: Float) -> Float {
        let ny = V3(n0.y, n1.y, n2.y)
        let dWx = V3(Float(bc.dx), Float(ca.dx), Float(ab.dx)) * reciprocal
        let dWy = V3(Float(bc.dy), Float(ca.dy), Float(ab.dy)) * reciprocal
        let footprint = axialDepth == nil ? z : 1
        let dx = (dot(dWx, ny) - depth * gradientX.z) * footprint
        let dy = (dot(dWy, ny) - depth * gradientY.z) * footprint
        return abs(dx) + abs(dy)
    }

    func uv(_ weights: V3, _ z: Float) -> SoftwareUV {
        let uv = (uv0 * weights.x + uv1 * weights.y + uv2 * weights.z) * z
        // Quotient rule on (u/z, v/z) / (1/z). Use the local footprint,
        // not a single mip for the whole (possibly receding) triangle.
        let footprint = axialDepth == nil ? z : 1
        let dx = (V2(gradientX.x, gradientX.y) - uv * gradientX.z) * footprint
        let dy = (V2(gradientY.x, gradientY.y) - uv * gradientY.z) * footprint
        return SoftwareUV(uv: uv, dx: dx, dy: dy)
    }

    /// `facet` is the plane of the triangle for a modeling view that shades flat.
    func shade(_ weights: V3, _ z: Float, _ draw: Draw, _ lighting: SoftwareLighting,
               _ direction: V3, _ ray: V3, _ view: Projection, facet: V3? = nil) -> (light: V3, skin: Bool) {
        let built = buildSurface(weights, z, draw, lighting, direction, ray, view, facet: facet)
        return (lighting.surface(built.surface, position: view.position(ray, z), view: -direction, draw: draw, emitted: built.emitted),
                draw.material.kind == .skin && built.surface.character.mask > 0)
    }

    func buildSurface(_ weights: V3, _ z: Float, _ draw: Draw, _ lighting: SoftwareLighting,
                      _ direction: V3, _ ray: V3, _ view: Projection, facet: V3? = nil) -> (surface: SoftwareSurface, emitted: V3?) {
        let material = draw.material
        // Normalization cancels the common denominator for the normal.
        var n = facet ?? normalized(n0 * weights.x + n1 * weights.y + n2 * weights.z)
        let box = taps(draw, n, z, ray, view), fork = forked(draw, z, ray, view)
        let crown = material.kind == .foliage && material.orm == nil && material.roughness >= 0.99
        if ((material.kind == .foliage && !crown) || material.kind == .hair || material.kind == .fabric) && dot(n, direction) > 0 { n = -n }
        let position = view.position(ray, z)
        let coords = uv(weights, z)
        let weather = lighting.surfaceWeather(at: position, kind: material.kind)
        var surface = SoftwareSurface(material, n, coords, facing: dot(n, direction), skin: weather.skin,
                                      factors: box.flatMap { box in material.orm.map(box.sample) }
                                        ?? fork.flatMap { fork in material.orm.map(fork.sample) })
        if material.kind == .terrain {
            let dy = V2(0, -view.up.y * view.rowStep) - V2(gradientX.z, gradientY.z) * position.y
            surface.terrain(material, coords, height: lighting.height + position.y, heightGradient: dy * (z / 8))
        } else {
            if let map = material.albedo {
                if material.corneaRadius > 0 && surface.character.mask > 0 {
                    surface.eyeColor(map, radius: material.corneaRadius, uv: coords, view: -direction,
                                     tangent: basis.tangent, bitangent: basis.bitangent)
                } else { surface.base *= box?.rgb(map) ?? fork?.rgb(map) ?? coords.rgb(map) }
            }
            if let map = material.normalMap {
                let (mapped, sample) = box?.mapped(map, around: n) ?? fork?.mapped(map, around: n)
                    ?? basis.sampled(map, coords, around: n)
                surface.normal = mapped
                surface.filterNormal(sample)
            }
            if material.kind == .hair { surface.character.orient(basis.bitangent, normal: surface.normal) }
            if (material.anisotropy ?? 0) > 0 { surface.tangent = basis.tangent }
        }
        surface.applyWeather(weather.wetness)
        if crown { surface.roughness = 1 }
        surface.applyBasinFilm(lighting, material: material, at: position)
        surface.applyWaterFilm(lighting, kind: material.kind, wetness: weather.wetness, at: position, uv: coords, dXZ: {
            let dpdx = (view.rayStep - ray * (gradientX.z * z)) * view.divisor(z)
            let dpdy = (view.up * -view.rowStep - ray * (gradientY.z * z)) * view.divisor(z)
            return (V2(dpdx.x, dpdx.z), V2(dpdy.x, dpdy.z))
        }, mappedNormal: basis.mappedSigned)
        var emitted: V3?
        if let map = material.emissionMap, material.emission != .zero {
            let texel = box?.rgb(map) ?? fork?.rgb(map) ?? coords.rgb(map)
            emitted = material.emission * V3(max(0, texel.x), max(0, texel.y), max(0, texel.z))
        }
        return (surface, emitted)
    }
}
