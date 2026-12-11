import Foundation

/// The original ocean square and its cut table keep their offsets. The
/// appended rows hold a domain directory, moving marks and raw grid data.
/// One texture binding serves reflected views, forward shading and rays.
struct BasinFilm: Sendable {
    let texture: Texture2D
    let header: V3
    let eyeY: Double
    static let side = OceanContact.side
    static let maximumBasins = 8
    static let maximumHulls = side/3
}

struct BasinFilmSource {
    private struct Grid {
        let position: V3
        let yaw: Float
        let settings: BasinSettings
        let state: BasinState
    }
    private let grids: [Grid]
    private let eye: D3
    private let capillary: Float
    private var lookup = [String:Int]()
    private var bodies = [V4]()

    init?(_ game: Game, eye: D3) {
        let domains = game.orderedBasins.compactMap { id -> (Entity,Double)? in
            guard let tank = game.entities[id], let pool = tank.basin, tank.hidden != true else { return nil }
            let relative = eye-tank.position
            guard relative.absolute.max() < 60_000 else { return nil }
            let p = tank.basinPoint(SIMD2(eye.x,eye.z))
            let d = pointwiseMax(.zero,pointwiseMax(p,-p)-pool.size*0.5)
            return (tank,Double((d*d).sum())+relative.y*relative.y)
        }.sorted { $0.1 == $1.1 ? $0.0.id < $1.0.id : $0.1 < $1.1 }
        guard !domains.isEmpty else { return nil }
        self.eye = eye
        let physics = game.physics
        capillary = physics.gravity > 0
            ? min(0.012,Float(sqrt(physics.interfaceTension/(physics.waterDensity*physics.gravity)))) : 0
        grids = domains.prefix(BasinFilm.maximumBasins).compactMap { tank,_ in
            guard let settings = tank.basin, let state = game.basinState(tank.id) else { return nil }
            return Grid(position:V3(tank.position-eye),yaw:tank.yaw,settings:settings,state:state)
        }
        for grid in grids {
            guard let marks = grid.state.hullMarks else { continue }
            for key in marks.keys.sorted() where lookup[key] == nil {
                guard lookup.count < BasinFilm.maximumHulls else { break }
                guard let body = game.presentedEntity(key), body.hidden != true,
                      (body.position-eye).absolute.max() < 60_000 else { continue }
                let mark = marks[key]!
                lookup[key] = lookup.count+1
                let up = V3(Basis(body).rotate(D3(mark.up)))
                bodies.append(V4(V3(body.position-eye),mark.age))
                bodies.append(V4(up,max(-65_504,min(65_504,mark.lower))))
                bodies.append(V4(0,0,0,max(-65_504,min(65_504,mark.upper))))
            }
        }
    }

    func bind(_ material: inout Material, entity: Entity, game: Game) {
        guard material.kind == .standard || material.kind == .terrain else { return }
        var root = entity
        while let parent = root.parent, let ancestor = game.entities[parent] { root = ancestor }
        let carrier = lookup[root.id] ?? (game.carriesBasinFilm(root) ? -1 : 0)
        let tag = game.surfaceMaterial(of:entity,part:material)
        let physical = game.physicalMaterialName(of:entity) == nil
            ? PhysicalMaterial.preset(tag) : game.physicalMaterial(of:entity)
        material.basinResponse = V3(tag.waterResponse.retention,Float(physical.porosity),Float(carrier))
    }

    func pack(over ocean: Texture2D?) -> BasinFilm {
        let side = BasinFilm.side, rows = ocean?.levels[0].height ?? 0
        var pixels = ocean?.levels[0].pixels ?? []
        let start = pixels.count
        let extra = grids.reduce(2) { $0+($1.state.cells.count+side-1)/side }
        pixels.reserveCapacity(start+side*extra)
        pixels.append(contentsOf:repeatElement(V4.zero,count:side*2))
        for (i,v) in bodies.enumerated() { pixels[start+side+i] = v }
        for (i,grid) in grids.enumerated() {
            let s = grid.settings, state = grid.state, p = grid.position
            // Split the camera-relative translation so an RGBA16F upload
            // retains sub-cell detail even on a distant, floating origin.
            var high = (p/32).rounded(.toNearestOrAwayFromZero)*32
            high.replace(with:p.rounded(.toNearestOrAwayFromZero),where:pointwiseMax(p,-p) .<= 2048)
            let offset = (pixels.count-start)/side
            pixels[start+i*3] = V4(high,s.cellSize)
            pixels[start+i*3+1] = V4(p-high,Float(offset))
            pixels[start+i*3+2] = V4(cosf(grid.yaw),sinf(grid.yaw),Float(s.columns),Float(s.rows))
            for j in state.cells.indices {
                let mark = state.watermarks?[j] ?? .zero
                let depth = state.cells[j].x
                pixels.append(V4(state.bed[j],depth > BasinState.dryDepth ? min(depth,65_504) : 0,
                                 min(mark.x,65_504),mark.y))
            }
            let padding = (side-pixels.count%side)%side
            pixels.append(contentsOf:repeatElement(V4.zero,count:padding))
        }
        let texture = Texture2D(singleLevel:.init(validatedWidth:side,height:rows+extra,pixels:pixels))
        return BasinFilm(texture:texture,header:V3(Float(rows),Float(grids.count),capillary),eyeY:eye.y)
    }
}

extension BasinFilm {
    /// Still-frame ray accumulation may request a fresh snapshot of the
    /// same tick. A drain or pre-roll can also change a film at that tick.
    static func matches(_ a: Self?, _ b: Self?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.header == b.header && a.eyeY == b.eyeY &&
            (a.texture === b.texture || a.texture.levels[0].pixels.elementsEqual(b.texture.levels[0].pixels))
    }

    /// Match the shared shader below. A lateral face probes just outside
    /// the solid. A floor reads its own column. Neither can borrow a high
    /// surface through a dry bank or a roof below a suspended pool.
    func sample(at point: V3, normal: V3, response: V3, eyeShift: Float = 0) -> V2 {
        let side = Self.side, row = Int(header.x), start = row*side
        let pixels = texture.levels[0].pixels
        let p = point+V3(0,eyeShift,0)
        let carrier = Int(response.z)
        let absorb = saturate(0.3*response.x+0.85*sqrtf(response.y))
        let wick = 0.003+header.z*(1+18*absorb)
        var wet: Float = 0, retained: Float = 0
        func stain(_ dy: Float, age: Float) -> Float {
            let fade = exp2f(-age/(0.45+3.5*absorb))*(1-softwareSmooth(13,16,age))
            return fade*(1-softwareSmooth(0,1.6*wick,dy))
        }
        for i in 0..<Int(header.y) {
            let index = start+3*i
            let a = pixels[index], b = pixels[index+1], t = pixels[index+2]
            let local = p-V3(a.x,a.y,a.z)-V3(b.x,b.y,b.z)
            let u = local.x/a.w+0.68*normal.x, v = local.z/a.w+0.68*normal.z
            let x = u*t.x+v*t.y+0.5*t.z, z = v*t.x-u*t.y+0.5*t.w
            guard x >= 0, x < t.z, z >= 0, z < t.w else { continue }
            let slot = Int(z)*Int(t.z)+Int(x)
            let cell = pixels[start+Int(b.w)*side+slot]
            let h = local.y-cell.x
            guard h >= -min(0.018,a.w*0.25) else { continue }
            if cell.y > 0 { wet = max(wet,1-softwareSmooth(0,wick,h-cell.y)) }
            if carrier == 0 && cell.z > 0 { retained = max(retained,stain(h-cell.z,age:cell.w)) }
        }
        if carrier > 0 {
            let index = start+side+3*(carrier-1)
            let body = pixels[index], plane = pixels[index+1]
            let s = dot(p-V3(body.x,body.y,body.z),V3(plane.x,plane.y,plane.z))
            if s >= plane.w { retained = max(retained,stain(s-pixels[index+2].w,age:body.w)) }
        }
        return V2(max(wet,retained*0.94)*(0.33+0.25*absorb),max(wet,0.68*retained))
    }
}

extension SoftwareSurface {
    mutating func applyBasinFilm(_ lighting: SoftwareLighting, material: Material, at p: V3) {
        guard let film = lighting.basinFilm, material.kind == .standard || material.kind == .terrain else { return }
        let coverage = film.sample(at:p,normal:geometric,response:material.basinResponse,eyeShift:lighting.basinEyeShift)
        base *= 1-coverage.x*(1-0.54*metallic)
        roughness += (min(roughness,0.13)-roughness)*coverage.y
    }
}
