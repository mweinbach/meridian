import Foundation

/// Shallow, moving water on the rock. Each cell transports depth, two
/// components of horizontal momentum, and the depth of entrained foam.
/// Conservative remapping keeps a dry face dry until water reaches it.
struct BreakerFlow: Sendable {
    let bed: BreakerBed
    private(set) var tick = 0
    private(set) var water: [V4]
    private var next: [V4]
    private(set) var supplied: Double = 0
    private(set) var drained: Double = 0
    private(set) var falls = [Spill]()
    private(set) var wake: BreakerWake
    /// Last wet tick on the actual topmost triangle of each bed cell.
    private(set) var wet = [Int16]()
    private struct Lip: Sendable {
        var stored: Float = 0
        var pendant: Float = 0
        var pinning: Float = 1
        var foam: Float = 0
        var source: Int
        var landing: Int
        var peak: Float = 0
    }
    private var lips = [Int:Lip]()

    struct Impact: Sendable {
        let tick: Int
        let seed: UInt32
        let point, velocity: V3
        let radius: Float
        let surface: FootstepSurface
        var water: Bool { surface == .water }
        var speed: Float { -velocity.y }
    }
    private(set) var impacts = [Impact]()
    /// Actual transfers from the last completed tick. Unlike the spray
    /// particles these are never thinned for drawing.
    private(set) var shoreWork = [Int:OceanPressure]()
    private(set) var returnWork = OceanPressure()

    private struct Flux {
        var discharge = V4.zero
        var head: Float = 0
        var strongest: Float = 0
        var outlet = 0
        var moment = V2.zero
    }

    private var flux = [Flux]()
    private var outlets = [Int]()
    private var cycle = 0
    var airborne: Double { falls.reduce(0) { $0+Double($1.depth) } * Double(bed.cell*bed.cell) }

    struct Spill: Sendable {
        enum Form: Sendable { case sheet, trickle, drop }
        let tick, cell: Int
        var position, velocity: V3
        let depth, air: Float
        let form: Form
        func radius(cellWidth: Float) -> Float {
            cbrtf(3*depth*cellWidth*cellWidth/(4 * .pi))
        }

        /// Integrate drag before the ballistic sweep. The implicit weight
        /// keeps even a small spray parcel from overshooting the wind.
        mutating func applyDrag(wind: V3, density: Float, cellWidth dx: Float, now: Int,
                                airDensity: Float = Float(WorldPhysics().airDensity),
                                tension: Double = WorldPhysics.standardTension) {
            let relative = wind-velocity
            let drag: Float
            if form == .drop {
                drag = 0.00021*(1000/density)*length(relative)/max(0.0003,radius(cellWidth:dx))
            } else {
                guard wind != .zero else { return }
                // A continuous jet offers its flank to the crosswind.
                // Use A = Q/v and relax a stretched sheet toward a round
                // thread on the inertial-capillary time sqrt(ρ r³/σ).
                let speed = length(velocity)
                let axis = velocity/max(0.001,speed)
                let crossflow = wind-axis*dot(wind,axis)
                let area = max(0.0000005,depth*dx*dx*60/max(0.01,speed))
                let r = sqrtf(area/Float.pi), age = Float(now-tick)/60
                let capillary = age*sqrtf(Float(tension)/(density*r*r*r))
                let width = form == .sheet ? max(2*r,dx*(1-softwareSmooth(0.6,2.5,capillary))) : 2*r
                // One half of air density times the transverse drag coefficient.
                drag = 0.674*width*length(crossflow)/(density*area)
            }
            let dt = Float(Game.timeStep) * (airDensity / Float(WorldPhysics().airDensity))
            velocity += relative * (drag*dt/(1+drag*dt))
        }
    }

    /// Record the two substeps and all outgoing faces as one volume
    /// crossing a wet edge. Momentum and foam travel with that volume.
    private mutating func release(_ i: Int, to j: Int, depth supplied: Float, parcel: V4, head: Float,
                                  retainFilm: Bool) {
        var depth = supplied
        if retainFilm {
            let key = Int(bed.drainage[i])
            let caught = depth*(0.027+0.046*bed.friction[i])
            var lip = lips[key] ?? Lip(source:i,landing:j)
            if caught > lip.peak {
                lip.source = i
                lip.landing = j
                lip.peak = caught
            }
            lip.stored += caught
            lip.foam += caught*parcel.w
            lips[key] = lip
            depth -= caught
        }
        if flux[i].discharge.x == 0 { outlets.append(i) }
        flux[i].discharge += parcel*depth
        flux[i].head += head*depth
        flux[i].moment += (bed.xz(j)-bed.xz(i))*depth
        if depth > flux[i].strongest {
            flux[i].strongest = depth
            flux[i].outlet = j
        }
    }

    /// Direct each jet through a real opening. Averaging several exit
    /// coordinates can send a stream straight into an intervening wall.
    private mutating func shedFilm() {
        for i in outlets {
            let flow = flux[i]
            let packet = flow.discharge
            let depth = packet.x
            let n = bed.xz(flow.outlet)-bed.xz(i)
            let distance = (n*n).sum().squareRoot()
            let dir = n/distance
            let q = bed.point(i,above:min(0.094,0.36*flow.head/depth))
            let motion = (bed.across*packet.y+bed.forward*packet.z)/depth
            let relative = (motion*motion).sum().squareRoot()
            let rough = bed.friction[i]
            let p = V2(q.x,q.z)
            let t = Float(tick)/60
            let phase = softwareNoise(p*14+V2(-2.31,3.55)*t,mask:4095)
            let drift = softwareNoise(p*7.24+V2(1.49,0.57)*t,mask:4095)
            let eddy = softwareNoise(p*27.57+V2(0.96,-2.2)*t,mask:4095)
            let turn = V2(-dir.y,dir.x)
            // The biggest transfer selects the open face. Its release
            // point moves along that face with the outgoing flux centroid
            // and shear, staying inside the chosen cell even on a diagonal.
            let projected = (turn*flow.moment).sum()/depth
            let lateral = (turn*motion).sum()/max(0.4,(dir*motion).sum())
            let limit = distance > 1.1*bed.cell ? 0.145*bed.cell : 0.47*bed.cell
            let bias = max(-limit,min(limit,0.62*(0.5*projected+0.5*bed.cell*lateral)))
            let edge = n*0.62+turn*bias
            let start = q+V3(edge.x,0,edge.y)
            let push = (0.57*bed.waveRate+0.14*relative)*(1.12*phase+0.49*drift+0.64*eddy-1.125)
            let throwOff = softwareNoise(p*16.7+V2(-4.87,10.6)*t,mask:4095)-0.5
            let original = motion*(0.38-0.27*rough) + dir*((0.086+0.31*drift+0.38*eddy)*bed.waveRate)
                    + turn*(push+0.58*bed.waveRate*throwOff)
            // Turning the jet along the opening preserves its speed.
            let slope = bias/(0.62*distance)
            let jet = (original+V2(-original.y,original.x)*slope)/sqrtf(1+slope*slope)
            let down = 0.115*bed.waveRate+rough*0.16*relative+0.48*bed.waveRate*phase
            launch(i,from:start,speed:V3(jet.x,-down,jet.y),depth:depth,air:packet.w/depth,form:.sheet)
            flux[i] = Flux()
        }
        outlets.removeAll(keepingCapacity:true)
    }

    private mutating func launch(_ i: Int, from: V3, speed: V3, depth: Float, air: Float, form: Spill.Form) {
        falls.append(Spill(tick:tick,cell:i,position:from,velocity:speed,depth:depth,air:air,form:form))
    }

    /// Visit the actual cell faces in order. A sideways sheet can cut
    /// across a corner even if it moves less than one cell in a tick.
    func sweptCell(from start: V3, to f: inout Spill) -> Int {
        let a = bed.grid(V2(start.x,start.z))
        let b = bed.grid(V2(f.position.x,f.position.z))
        let first = a.rounded(.toNearestOrAwayFromZero), last = b.rounded(.toNearestOrAwayFromZero)
        var x = Int(first.x), y = Int(first.y)
        let initial = bed.index(x,y)
        if first == last { return initial }
        var k = initial
        let destX = Int(last.x), destY = Int(last.y)
        let sx = x < destX ? 1 : -1, sy = y < destY ? 1 : -1
        let delta = b-a
        var tx = x == destX ? Float.infinity : (first.x+Float(sx)*0.5-a.x)/delta.x
        var ty = y == destY ? Float.infinity : (first.y+Float(sy)*0.5-a.y)/delta.y
        let stepX = abs(1/delta.x), stepY = abs(1/delta.y)
        let g = 0.5*bed.gravity/3600
        let drop = start.y-f.position.y-g
        var entered: Float = 0
        while x != destX || y != destY {
            let horizontal = x != destX && (y == destY || tx <= ty)
            let t = min(1,horizontal ? tx : ty)
            let height = start.y-t*(drop+g*t)
            // A parcel descending through this top belongs to this shelf,
            // even when its proposed endpoint is already past the lip.
            let surface = bed.heights[k]+min(0.086,water[k].x)
            if surface >= height && t > entered {
                let d = max(0,start.y-surface)
                let hit = max(entered,min(t,2*d/(drop+sqrtf(drop*drop+4*g*d))))
                f.position.x = start.x+(f.position.x-start.x)*hit
                f.position.z = start.z+(f.position.z-start.z)*hit
                f.position.y = min(start.y,surface)
                f.velocity.y += (bed.gravity/60)*(1-hit)
                return k
            }
            if horizontal { x += sx; tx += stepX }
            else { y += sy; ty += stepY }
            let next = bed.index(x,y)
            if bed.heights[next] > height {
                // A riser arrests the jet instead of promoting it onto
                // a dry top or allowing it to escape on the far side.
                f.position.x = start.x
                f.position.z = start.z
                f.velocity.x = 0
                f.velocity.z = 0
                return initial
            }
            k = next
            entered = t
        }
        return k
    }

    /// Keep the same parcel until its first contact. When a stream hits
    /// another shelf, return its volume to that shelf for another run.
    private mutating func fly(_ field: WaveField) {
        let dx = bed.cell, dt: Float = 1/60
        let n = BreakerBed.side
        let high = field.reach(at:.zero,radius:Float(n)*dx)+BreakerWake.maximumRise
        let direction = field.sea.direction
        let flow = direction * (0.56*(field.sea.windSpeed ?? 0)/(direction*direction).sum().squareRoot())
        let wind = V3(flow.x,0,flow.y)
        var kept = 0
        for index in falls.indices {
            var f = falls[index]
            let previous = f.position
            f.applyDrag(wind:wind,density:bed.waterDensity,cellWidth:dx,now:tick,
                        airDensity:bed.airDensity,tension:bed.surfaceTension)
            f.position += f.velocity*dt
            f.position.y -= 0.5*bed.gravity*dt*dt
            f.velocity.y -= bed.gravity*dt
            let k = sweptCell(from:previous,to:&f)
            let p = V2(f.position.x,f.position.z)
            let ground = bed.heights[k]
            let sea = f.position.y <= high ? field.height(p)+wake.ripple(p).height : BreakerBed.void
            let surface = max(ground+min(0.086,water[k].x),sea)
            if f.position.y <= surface {
                let receiver = sea >= ground ? FootstepSurface.water : bed.surfaces[Int(bed.owner[k])].kind
                if f.depth > 0.0055 && f.velocity.y < -1.45 && (tick+f.cell)%(sea>=ground ? 2 : 3) == 0 {
                    let seed = UInt32(f.cell) &* 0xa3bc2013 ^ UInt32(f.tick) &* 0x5a5a3487
                    let at = V3(p.x,min(surface,previous.y),p.y)
                    let r = cbrtf(f.depth*dx*dx)
                    impacts.append(Impact(tick:tick,seed:seed,point:at,velocity:f.velocity,radius:r,surface:receiver))
                }
                if sea >= ground {
                    let amount = f.depth*dx*dx
                    let relative = field.sample(p).velocity.y - f.velocity.y
                    returnWork.add(point: V3(p.x,sea,p.y), normal: V3(0,1,0), volume: Double(amount),
                                   speed: Double(relative), density: Double(bed.waterDensity),
                                   depth: Double(min(dx,f.depth))*0.5, exposure: 1)
                    wake.land(p,volume:amount,speed:-f.velocity.y,aeration:f.air)
                    drained += Double(amount)
                } else {
                    // Only vertical motion stops here. Horizontal momentum
                    // is retained in the shallower sheet below.
                    let owner = Int(bed.owner[k])
                    shoreWork[owner, default: OceanPressure()].add(
                        point: V3(p.x,ground,p.y), normal: V3(0,1,0),
                        volume: Double(f.depth*dx*dx), speed: Double(-f.velocity.y),
                        density: Double(bed.waterDensity), depth: Double(water[k].x), exposure: 1)
                    let slope = V2(f.velocity.x,f.velocity.z)
                    let h = f.depth
                    let along = (slope*bed.across).sum()
                    let forward = (slope*bed.forward).sum()
                    let air = min(1,f.air+0.17*abs(f.velocity.y)*bed.surfaces[owner].response.breakage)
                    water[k] += V4(1,along,forward,air)*h
                    wet[k] = Int16(clamping:tick)
                }
            } else {
                falls[kept] = f
                kept += 1
            }
        }
        falls.removeLast(falls.count-kept)
    }

    init(bed: BreakerBed) {
        self.bed = bed
        wake = BreakerWake(boundary:bed.boundary,waveRate:bed.waveRate)
        water = [V4](repeating:.zero,count:bed.heights.count)
        next = water
        flux = [Flux](repeating:Flux(),count:water.count)
        wet = [Int16](repeating:-1,count:water.count)
    }

    /// The local tick indexes the bed solver. Absolute time fixes the
    /// moving waterline, which need not repeat with the breaking wave.
    mutating func advance(to target: Int, ocean: Ocean, strike: Int, beds: BreakerBeds = [:]) {
        if target < tick || strike != cycle {
            self = BreakerFlow(bed: bed)
            cycle = strike
        }
        while tick < target {
            tick += 1
            shoreWork.removeAll(keepingCapacity: true)
            returnWork = OceanPressure()
            let time = Float(tick)/60
            for d in bed.deposits {
                let u = (time-d.delay) / bed.wave.duration
                if u <= 0 || u >= 1 { continue }
                let dx = bed.cell
                let pulse = BreakerBed.Deposit.pulse(u)
                let amount = (d.rate/60)*pulse
                water[d.index] += V4(1,d.lateral,d.speed,d.foam)*amount
                supplied += Double(amount*dx*dx)
            }
            impacts.removeAll { tick-$0.tick >= 13 }
            let field = WaveField(ocean,anchor:bed.wave.center,seconds:Double(strike+tick)/60,beds:beds)
            if !falls.isEmpty { fly(field) }
            substep(field,record:false)
            substep(field,record:true)
            shedFilm()
            drainLips(field)
            wake.step(wave:bed.wave,fade:fade)
        }
    }

    /// Settle the residual wash before the finite event is retired.
    var fade: Float { 1-softwareSmooth(bed.wave.duration+2.60,bed.wave.duration+3.56,Float(tick)/60) }

    var volume: Double {
        let retained = lips.values.reduce(0.0) { $0+Double($1.stored+$1.pendant) }
        return airborne + Double(bed.cell*bed.cell) * (water.reduce(0) { $0+Double($1.x) }+retained)
    }

    /// Clearance above the actual receiving water, including prior impacts.
    /// Heights here and on the bed are measured from the same datum.
    private func clearance(_ i: Int, in field: WaveField) -> Float {
        let p = bed.xz(i)
        return bed.heights[i]-field.height(p)-wake.ripple(p).height
    }

    /// Rough ledges hold part of the film. A starved outlet sheds air
    /// and collects a drop at the edge until it can detach.
    private mutating func drainLips(_ field: WaveField) {
        for key in lips.keys.sorted() {
            var lip = lips[key]!
            let k = lip.source
            if clearance(k,in:field) <= 0 {
                drained += Double((lip.stored+lip.pendant)*bed.cell*bed.cell)
                lips[key] = nil
                continue
            }
            let retained = bed.friction[k]
            let rate = 1-expf(-0.01155*bed.waveRate/(0.24+0.38*retained))
            let t = Float(tick)/60
            let q = softwareNoise(bed.xz(k)*18.7+V2(2.11,-3.13)*t,mask:4095)
            let release = 0.25+1.64*softwareSmooth(0.16,0.83,q)
            let outflow = min(lip.stored,lip.stored*rate*release+0.000001)
            let total = lip.stored+lip.pendant
            let air = min(1,lip.foam/max(total,1e-9))*0.975
            lip.stored -= outflow
            lip.pendant += outflow
            // Resolve millilitre-scale bunches of drops in metres of
            // water per bed cell so small and large beds agree.
            // With the same wet perimeter, a drop unpins when its weight
            // overcomes the material's capillary force.
            let weightScale = (bed.waterDensity/1000)*(bed.gravity/Float(WorldPhysics.standardGravity))
            let threshold = (0.0000028+0.000002*retained)/(bed.cell*bed.cell*weightScale)
            let beading = outflow < threshold*0.50
            let hold = beading && lip.pendant < threshold*lip.pinning && lip.stored > 0
            let released = hold ? 0 : lip.pendant
            lip.pendant -= released
            lip.foam = (lip.stored+lip.pendant)*air
            var rng = SceneryRandom(UInt32(k) &* 0x8237af93 ^ UInt32(tick) &* 0x16bc8253)
            if beading && !hold { lip.pinning = 0.61+1.47*rng.unit() }
            if lip.stored > 0 { lips[key] = lip }
            else { lips[key] = nil }
            if released <= 0 { continue }
            let edge = bed.xz(lip.landing)-bed.xz(k)
            let direction = edge/(edge*edge).sum().squareRoot()
            let phase = bed.xz(k)*17.1+V2(1.6,-6.3)*t
            let curl = softwareNoise(phase,mask:4095)-0.5
            let tangent = V2(direction.y,-direction.x)
            var speed = direction * min(0.72,0.14+2.5*sqrtf(released)+0.14*curl)+tangent*(0.41*curl)
            if beading { speed += tangent*(0.16*rng.signed()) }
            let position = bed.point(k,above:0.002)+0.61*V3(edge.x,0,edge.y)
            launch(k,from:position,speed:V3(speed.x,-0.13,speed.y)*bed.waveRate,depth:released,air:air,
                   form:beading ? .drop : .trickle)
        }
    }

    private mutating func substep(_ field: WaveField, record: Bool) {
        let n = BreakerBed.side
        let levels = bed.heights
        let dx = bed.cell, dt: Float = 1/120, ratio = dt/dx
        var escaped: Double = 0
        next.withUnsafeMutableBufferPointer { $0.update(repeating:.zero) }
        for i in n..<(water.count-n) {
            let state = water[i], h = state.x
            if h <= 0 { continue }
            // Less than a fifth of a millimetre clings to the surface.
            if h < 0.00018 { escaped += Double(h); continue }
            if record && h >= 0.002 { wet[i] = Int16(clamping:tick) }
            let ground = levels[i]
            let surface = ground+h
            func column(_ j: Int) -> Float {
                min(surface+h,max(surface-0.085,levels[j]+water[j].x))
            }
            let gx = column(i-1)-column(i+1)
            let gy = column(i-n)-column(i+n)
            let slope = V2(gx,gy)*(0.5/dx)
            let acceleration = slope * (bed.gravity / max(1,(slope*slope).sum().squareRoot()))
            var speed = V2(state.y,state.z)/h + acceleration*dt
            let loss = bed.friction[i]*(0.52+0.023/max(0.003,h))
            let before = speed
            speed /= 1+loss*dt
            let magnitude = (speed*speed).sum().squareRoot()
            if magnitude > 0, bed.owner[i] >= 0 {
                // Integrate only the physical drag step, before the CFL
                // limiter. The equivalent parcel conserves both m Δv and
                // ½ m Δ(v²). Its direction drives tangential vibration.
                let flow = (bed.across*speed.x + bed.forward*speed.y) / magnitude
                let initial = (before*before).sum().squareRoot()
                let fraction = (initial-magnitude)/(initial+magnitude)
                shoreWork[Int(bed.owner[i]), default: OceanPressure()].add(
                    point: bed.point(i), normal: V3(-flow.x,0,-flow.y),
                    volume: Double(h*dx*dx*fraction), speed: Double(initial+magnitude),
                    density: Double(bed.waterDensity), depth: Double(h)*0.5,
                    exposure: Double(min(1,state.w/h)))
            }
            speed *= min(1,(dx*0.93/dt)/max(0.0001,magnitude))
            let ax = i + (speed.x < 0 ? -1 : 1)
            let az = i + (speed.y < 0 ? -n : n)
            // A crest can climb a small step by trading kinetic head for
            // height. A larger step stops the normal component of motion.
            func climb(_ v: Float, _ destination: Int) -> Float {
                let rise = levels[destination]-surface
                if rise <= 0 { return v }
                let remaining = max(0,v*v-2*bed.gravity*rise)
                return v < 0 ? -remaining.squareRoot() : remaining.squareRoot()
            }
            speed.x = climb(speed.x,ax)
            speed.y = climb(speed.y,az)
            let x = abs(speed.x)*ratio, z = abs(speed.y)*ratio
            let air = min(1,state.w/h)*0.991
            let parcel = V4(1,speed.x,speed.y,air)
            // A shallow-water wave spreads a column under pressure, even
            // when the horizontally averaged momentum nearly vanishes.
            var mobile = h
            if h > 0.006 {
                let pressure = min(0.222,0.66*sqrtf(bed.gravity*h)*ratio)
                for axis in 0..<4 {
                    let j = i + (axis == 0 ? -1 : axis == 1 ? 1 : axis == 2 ? -n : n)
                    let level = levels[j]
                    if abs(ground-level) > BreakerBed.stepHeight { continue }
                    let diff = min(h,max(0,surface-level-water[j].x))
                    let amount = diff*pressure
                    next[j] += parcel*amount
                    mobile -= amount
                }
            }
            next[i] += parcel * (mobile*(1-x)*(1-z))
            let corner = ax + (az-i)
            var freeboard: Float?
            for direction in 0..<3 {
                let fraction = direction == 0 ? x*(1-z) : direction == 1 ? z*(1-x) : x*z
                let mass = mobile*fraction
                if mass == 0 { continue }
                var j = direction == 0 ? ax : direction == 1 ? az : corner
                if direction == 2 && levels[j]-surface > (speed*speed).sum()/(2*bed.gravity) {
                    next[i] += parcel*mass
                    continue
                }
                // Corner-only contact cannot carry a sheet over two free edges.
                // Send this fraction through the stronger real outlet instead.
                if direction == 2 && ground-levels[corner] <= BreakerBed.stepHeight &&
                    ground-max(levels[ax],levels[az]) > BreakerBed.stepHeight { j = x > z ? ax : az }
                let level = levels[j]
                let drop = ground-level
                if drop > BreakerBed.stepHeight {
                    // Incoming faces can be underwater one moment and
                    // overhang an air gap the next. Sample only outlets.
                    let gap = freeboard ?? clearance(i,in:field)
                    freeboard = gap
                    if gap+min(0.094,0.36*h) > 0.018 {
                        release(i,to:j,depth:mass,parcel:parcel,head:h,retainFilm:drop > BreakerBed.rimDrop && gap > 0.055)
                        continue
                    }
                    // Without an air gap the film can still flow down a
                    // submerged step. Only an open boundary removes it.
                    if level == BreakerBed.void { escaped += Double(mass); continue }
                }
                var transfer = parcel
                if drop > 0.025 {
                    transfer.w = min(1,air+min(0.54,drop*1.7))
                    if drop > 0.11 { transfer.y *= 0.76; transfer.z *= 0.76 }
                }
                next[j] += transfer*mass
            }
        }
        swap(&water,&next)
        drained += escaped*Double(dx*dx)
    }
}
