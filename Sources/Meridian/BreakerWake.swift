import Foundation

/// Depth of returning, aerated water and the short-lived disturbance when
/// it lands. This chart travels with the shore, independent of the camera.
struct BreakerWake: Sendable {
    static let side = 80
    static let density: Float = 7
    static let reach = Float(side)/(2*density)
    static let maximumRise: Float = 0.125+0.216
    private var fade: Float = 1
    // Return depth, recent impact, suspended bubbles and floating foam.
    // Air is a tracer. Surfacing bubbles must not displace the water twice.
    private var values = [V4](repeating:.zero,count:side*side)
    private var next = [V4](repeating:.zero,count:side*side)
    private var surface = [V2](repeating:.zero,count:side*side)
    private var elevation = [Float](repeating:0,count:side*side)
    // Retain the same half-second sampled by the spray launch and
    // wet-line queries. No history is allocated until water lands.
    private var history = [[Float]](repeating:[],count:31)
    private var cursor = 0
    private var future = [V2](repeating:.zero,count:side*side)
    private(set) var active = false
    private let boundary: BreakerBoundary
    private let waveRate: Float
    private var flux = [V4]()

    init(boundary: BreakerBoundary = BreakerBoundary(), waveRate: Float = 1) {
        self.boundary = boundary
        self.waveRate = waveRate
    }

    /// Deposit only on impact. A bilinear footprint keeps a moving
    /// contact from jumping between wake texels.
    mutating func land(_ p: V2, volume: Float, speed: Float, aeration: Float = 0) {
        let n = Self.side, scale = Self.density
        let q = p*scale + Float(n)*0.5
        guard q.min() >= 1, q.max() < Float(n-2) else { return }
        active = true
        let x = Int(q.x), y = Int(q.y)
        let a = q.x-Float(x), b = q.y-Float(y)
        let depth = volume*scale*scale
        let impulse = min(8,max(0,speed))
        let air = saturate(aeration)
        let plunge = softwareSmooth(0.6,4.4,impulse)
        let bubbles = air+(1-air)*plunge
        let submerged = bubbles*(0.38+0.54*plunge)
        let load = V4(1,min(1,0.15+0.26*impulse),submerged,bubbles-submerged)
        let taps = boundary.taps(y*n+x,V2(a,b))
        if taps.x == 0 { return }
        for j in 0...1 {
            for i in 0...1 {
                let k = taps[2*j+i]
                let amount = depth*(i == 0 ? 1-a : a)*(j == 0 ? 1-b : b)
                values[k] += load*amount
                surface[k].y -= min(0.31,amount*impulse*3.5)
            }
        }
    }

    /// The drift is steady in this breaker's local frame. Store one
    /// signed flux per face, equal and opposite in the adjacent cell.
    /// Divergence near the impact cannot create a second volume of water.
    private mutating func prepareFlux(_ wave: Ocean.Breaker) {
        let n = Self.side, scale = Self.density
        let current = wave.travel, front = current*(0.34*wave.width)
        flux = [V4](repeating:.zero,count:n*n)
        func speed(_ p: V2) -> V2 {
            let d = p/scale-front
            let dir = d/max(0.36,(d*d).sum().squareRoot())
            return (0.68*dir+0.18*current)*(scale/60*waveRate)
        }
        for y in 0..<(n-1) {
            for x in 0..<(n-1) {
                let k = y*n+x, links = boundary.neighbors(k)
                let p = V2(Float(x-n/2),Float(y-n/2))
                if links.y != k {
                    let u = speed(p+V2(0.5,0)).x
                    flux[k].y = -u
                    flux[k+1].x = u
                }
                if links.w != k {
                    let v = speed(p+V2(0,0.5)).y
                    flux[k].w = -v
                    flux[k+n].z = v
                }
            }
        }
    }

    mutating func step(wave: Ocean.Breaker, fade: Float) {
        self.fade = fade
        let n = Self.side, scale = Self.density
        guard active else { return }
        swap(&elevation,&history[cursor])
        cursor = (cursor+1) % history.count
        if elevation.isEmpty { elevation = [Float](repeating:0,count:n*n) }
        if flux.isEmpty { prepareFlux(wave) }
        // Celerity squared is g times local depth. At the supported
        // maximum gravity of 100 m/s² the 2D Courant number is 0.624.
        let gravityScale = waveRate*waveRate
        for y in 1..<(n-1) {
            for x in 1..<(n-1) {
                let k = y*n+x
                // Linearized shallow-water response to falling momentum.
                // The second component is vertical velocity in metres/s.
                // Adjacent cells carry the rebound away from the strike.
                let center = surface[k]
                let p = boundary.neighbors(k)
                let laplace = (surface[p.x].x+surface[p.y].x+surface[p.z].x+surface[p.w].x-4*center.x)
                    * (scale*scale)
                let v = 0.945 * (center.y + (2.8*laplace - 21*center.x)*gravityScale/60)
                let speed = min(1.25,max(-1.25,v))
                future[k] = V2(min(0.125,max(-0.12,center.x+speed/60)), speed)
                let q = values[k]
                let l = values[p.x], r = values[p.y], u = values[p.z], d = values[p.w]
                // Entrained air expands the surface at the toe. The
                // displaced volume persists after the primary impact.
                let depth = 2.8*q.x + 7.8*q.y
                elevation[k] = (future[k].x + 0.216*depth/(0.48+depth))*fade
                let neighbors = (l+r)+(u+d)
                if q.x+q.w+neighbors.x+neighbors.w < 0.000001 {
                    next[k] = .zero
                    continue
                }
                // The bubble plume follows the same cut faces as the water.
                // Once afloat, patches spread less and outlive the splash.
                let f = flux[k]
                let horizontal = (f.x > 0 ? l : q)*f.x + (f.y > 0 ? r : q)*f.y
                let vertical = (f.z > 0 ? u : q)*f.z + (f.w > 0 ? d : q)*f.w
                let swept = q + horizontal + vertical
                let diffusion = (neighbors-4*q)*V4(0.072,0.072,0.072,0.032)
                var mixed = swept+diffusion
                // About 0.4 seconds to bring 63% of the air to the surface
                // at 60 Hz. The transfer conserves the two tracer channels.
                let surfaced = mixed.z*(0.041*waveRate)
                mixed.z -= surfaced
                mixed.w += surfaced
                next[k] = mixed * V4(0.991,0.90,1,0.996)
            }
        }
        swap(&values,&next)
        swap(&surface,&future)
    }

    func ripple(_ p: V2, history seconds: Float = 0) -> (height: Float, slope: V2) {
        let q = p*Self.density + Float(Self.side)*0.5
        let n = Self.side
        guard active, q.min() > 0, q.max() < Float(n-1) else { return (0,.zero) }
        let frames = min(history.count,Int((seconds*60).rounded()))
        let heights = frames > 0 ? history[(cursor+history.count-frames)%history.count] : elevation
        guard !heights.isEmpty else { return (0,.zero) }
        let x = Int(q.x), y = Int(q.y), i = y*n+x
        let u = q.x-Float(x), v = q.y-Float(y)
        let t = boundary.taps(i,V2(u,v))
        let a = heights[t.x], b = heights[t.y], c = heights[t.z], d = heights[t.w]
        let left = a+(c-a)*v, right = b+(d-b)*v
        return (left+u*(right-left),V2(right-left,c-a+u*(d-c-b+a))*Self.density)
    }

    /// The surface velocity comes from the same face fluxes that carry
    /// the bubbles. Never interpolate it through a closed face.
    private func sample(_ p: V2) -> (depth: V4, current: V2) {
        let q = p*Self.density + Float(Self.side)*0.5
        let n = Self.side
        guard active, q.min() > 0, q.max() < Float(n-1) else { return (.zero,.zero) }
        let x = Int(q.x), y = Int(q.y), i = y*n+x
        let a = q.x-Float(x), b = q.y-Float(y)
        let t = boundary.taps(i,V2(a,b))
        func interpolate(_ field: [V4]) -> V4 {
            let u = field[t.x] + a*(field[t.y]-field[t.x])
            let v = field[t.z] + a*(field[t.w]-field[t.z])
            return u+b*(v-u)
        }
        let q0 = interpolate(values)*fade
        guard q0.x+q0.w > 0, !flux.isEmpty else { return (q0,.zero) }
        let f = interpolate(flux)
        return (q0,V2(f.x-f.y,f.z-f.w)*(30/Self.density))
    }

    func at(_ p: V2) -> V2 {
        let q = sample(p).depth
        return V2(q.x,q.y)
    }

    func coverage(at p: V2) -> V2 {
        let result = wash(at:p)
        return V2(result.x,result.y)
    }

    func wash(at p: V2) -> V4 {
        let (q,current) = sample(p)
        return V4(1-expf(-13*q.x-30*q.w),1-expf(-29*q.y),current.x,current.y)
    }
}

extension BreakerPass {
    /// Carry the high-water line onto the exposed rock after the sheet
    /// recedes. The contact chart also feeds wetness in the mirrored view.
    func wetChart(over original: Texture2D?, eye: D3) -> Texture2D? {
        let scale = OceanContact.density, n = OceanContact.side
        let anchor = (SIMD2(eye.x,eye.z)*Double(scale)).rounded(.down)/Double(scale)
        var pixels = [V4]()
        for index in states.keys.sorted() {
            let flow = states[index]!, bed = flow.bed
            let base = V2(bed.wave.center-anchor)*scale + Float(n)/2
            let end = flow.fade
            if end <= 0 { continue }
            for i in flow.wet.indices where flow.wet[i] >= 0 {
                let p = base + bed.xz(i)*scale
                guard p.min() >= 1, p.max() < Float(n-1) else { continue }
                let h = bed.heights[i]
                let age = Float(flow.tick-Int(flow.wet[i]))/60
                let film = (0.22+0.21*bed.friction[i])*expf(-age*0.39)*end
                if film < 0.042 { continue }
                if pixels.isEmpty { pixels = original?.levels[0].pixels ?? [V4](repeating:.zero,count:n*n) }
                let k = Int(p.y)*n+Int(p.x)
                if pixels[k].w < film && pixels[k].y < 0.01 {
                    pixels[k].z = film*(h+0.038)
                    pixels[k].w = film
                }
            }
        }
        if pixels.isEmpty { return original }
        return Texture2D(singleLevel:.init(validatedWidth:n,height:n,pixels:pixels))
    }

    /// The first square carries entrained foam, shelter, fresh arrivals
    /// and crest wash. Only active flows need the second square, which
    /// accumulates their coverage-weighted XZ velocities in metres/s.
    func washMap(ocean: Ocean, camera: Camera, tick: Int, beds: BreakerBeds = [:]) -> Texture2D? {
        guard let groups = ocean.drivenBreakers, !groups.isEmpty else { return nil }
        let anchor = SIMD2(camera.position.x,camera.position.z)
        let scale = OceanContact.density
        let offset = anchor*Double(scale)
        let snapped = offset.rounded(.down)/Double(scale)
        // Wetness and foam must move by whole texels on the same
        // world-space lattice when the camera crosses a snap point.
        let n = OceanContact.side
        let half = Float(n)/2
        let moving = !states.isEmpty || groups.enumerated().contains { i,wave in
            (wave.shelter > 0 || beds[i] != nil) && wave.hasCrestWash(at:tick)
        }
        var pixels = [V4]()
        for (index,source) in groups.enumerated() {
            let center = V2(source.center-snapped), dir = source.travel, side = source.transverse
            let radius = max(6,2.35*source.width)
            if max(abs(center.x),abs(center.y)) > radius+OceanContact.reach { continue }
            let entry = states[index]
            let bed = beds[index] ?? entry?.bed
            let lee = BreakerShelter(source,anchor:snapped)
            if lee == nil && entry == nil && (bed == nil || !source.hasCrestWash(at:tick)) { continue }
            if pixels.isEmpty { pixels = [V4](repeating:.zero,count:moving ? 2*n*n : n*n) }
            let age = source.age(at:tick)
            let strength = softwareSmooth(0,0.35,age)*(1-softwareSmooth(source.duration,source.duration+2.35,age))
            // Air from the lip races ahead of the slow returning water.
            // Use the same finite head and travel speed as the incident wave.
            let speed = 0.54*source.speed*ocean.waveRate
            let returnSpeed = 0.8*ocean.waveRate
            let run = max(0.54,0.68*source.duration*speed)
            let rushGain = softwareSmooth(0.16,0.79,age/source.duration)*(1-softwareSmooth(0.89*source.duration,source.duration+0.76,age))
                         * (0.32+0.64*softwareSmooth(0.38,1.8,source.height))
            let xy = center * scale + half
            let r = radius*scale
            let x0 = max(0,Int(floorf(xy.x-r))), x1 = min(n-1,Int(ceilf(xy.x+r)))
            let y0 = max(0,Int(floorf(xy.y-r))), y1 = min(n-1,Int(ceilf(xy.y+r)))
            guard x0 <= x1, y0 <= y1 else { continue }
            for j in y0...y1 {
                for i in x0...x1 {
                    let p = (V2(Float(i),Float(j))+(0.5-half))/scale
                    let d = p-center
                    let impact = entry?.wake.wash(at:d) ?? .zero
                    let shelter = lee?.at(p).amount ?? 0
                    let along = (d*dir).sum(), transverse = (d*side).sum()
                    let returning = strength*(1-softwareSmooth(0.1,1.55,abs(along-returnSpeed*age)))
                    let rush = rushGain*(1-softwareSmooth(0.20*run,run,abs(along-speed*age)))
                    let span = 1-softwareSmooth(0.42,0.86,abs(transverse)/source.width)
                    var stirred = max(returning,rush)*span
                    if stirred > 0, let bed { stirred *= bed.washGain(across:transverse,along:along) }
                    let edge = Float(min(i,j,n-1-i,n-1-j))
                    let fade = softwareSmooth(0,10,edge)
                    let energy = V4(impact.x,shelter,impact.y,stirred)
                    let k = j*n+i
                    pixels[k] = pointwiseMax(pixels[k],energy*fade)
                    if moving && impact.x+stirred > 0 {
                        let drift = returnSpeed+(speed-returnSpeed)*rush/max(0.001,rush+returning)
                        let current = V2(impact.z,impact.w)*impact.x + dir*(drift*stirred)
                        pixels[n*n+k] += V4(current.x,current.y,impact.x+stirred,0)*fade
                    }
                }
            }
        }
        guard !pixels.isEmpty else { return nil }
        return Texture2D(singleLevel:.init(validatedWidth:n,height:pixels.count/n,pixels:pixels))
    }
}
