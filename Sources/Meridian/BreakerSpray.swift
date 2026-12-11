import Foundation

/// A localised, aerated sheet thrown off a submerged obstacle. Each parcel
/// has a launch position, velocity and clock in the plane of the incoming
/// front. Camera movement changes only the translation of the finished draw.
enum BreakerSpray {
    private static let up = V3(0,1,0)

    private struct Pulse {
        let center, radius, lift, delay, carry, spread: Float
        let columns: Int
    }

    // The two shoulders of a strike outrun the water forced over its centre.
    // Later water overtakes the first lip, breaking through the right flank.
    private static let pulses = [
        Pulse(center: 0.358, radius: 0.199, lift: 0.58, delay: 0, carry: 0.18, spread: 0.084, columns: 32),
        Pulse(center: -0.424, radius: 0.178, lift: 0.598, delay: 0.024, carry: 0.25, spread: -0.064, columns: 38),
        Pulse(center: 0.087, radius: 0.212, lift: 0.786, delay: 0.091, carry: 0.21, spread: 0.032, columns: 54),
        Pulse(center: 0.183, radius: 0.19, lift: 0.702, delay: 0.303, carry: 0.37, spread: -0.044, columns: 40),
        Pulse(center: 0.348, radius: 0.194, lift: 0.783, delay: 0.632, carry: 0.336, spread: 0.032, columns: 42),
        Pulse(center: -0.352, radius: 0.179, lift: 0.565, delay: 0.291, carry: 0.327, spread: -0.092, columns: 26),
        Pulse(center: 0.322, radius: 0.154, lift: 0.729, delay: 0.770, carry: 0.456, spread: 0.091, columns: 30)
    ]

    static func draw(on bed: BreakerBed, age: Float, wind: V3, camera: Camera, spray: Float = 1) -> Draw? {
        guard let shore = bed.strike else { return nil }
        let source = bed.wave
        let back = source.travel * (0.33*source.height)
        let origin = bed.origin + D3(-Double(back.x),Double(0.15*source.height),-Double(back.y))
        return draw(impact:origin,travel:source.travel,span:shore.width,height:source.height,
                    age:age,wind:wind,seed:source.seed,camera:camera,shore:shore,spray:spray,
                    gravity:bed.gravity,waterDensity:bed.waterDensity,surfaceTension:bed.surfaceTension,
                    fade:1-softwareSmooth(source.duration+2.60,source.duration+3.56,age))
    }

    static func draw(impact: D3, travel: V2, span: Float, height: Float, age: Float, wind: V3,
                     seed: UInt32, camera: Camera, shore: BreakerStrike? = nil, spray: Float = 1,
                     gravity: Float = Float(WorldPhysics.standardGravity), waterDensity: Float = 1000,
                     surfaceTension: Double = WorldPhysics.standardTension, fade: Float = 1) -> Draw? {
        guard age > 0, span > 0, height > 0, gravity > 0, fade > 0 else { return nil }
        let scale = sqrtf(height/1.8)
        // Keep the physical size of the sheet. Its time aloft varies as
        // sqrt(h/g), including the instant when a drop leaves its parent.
        let duration = scale / sqrtf(gravity / Float(WorldPhysics.standardGravity))
        guard duration.isFinite, age < 1.68*duration else { return nil }
        let forward = normalized(V3(travel.x,0,travel.y))
        guard forward != .zero else { return nil }
        let side = cross(up,forward)
        let speed = sqrtf(2*gravity*height)
        let rising = age < 1.02 * duration
        var mesh = MeshBuilder(vertices: rising ? 36_000 : 12_000, triangles: rising ? 48_000 : 16_000)
        for (i,pulse) in pulses.enumerated() {
            let time = age-pulse.delay*duration
            guard time > 0, time < (1.45*pulse.lift+0.26)*duration else { continue }
            let sheet = Sheet(pulse: pulse, scale: scale, duration: duration, gravity: gravity,
                              waterDensity: waterDensity, speed: speed, span: span, time: time, surfaceTension: surfaceTension,
                              forward: forward, side: side, wind: wind,
                              seed: seed &+ UInt32(i) &* 0x91e10da5, shore: shore, spray: sqrtf(spray))
            sheet.emit(into: &mesh)
        }
        guard !mesh.indices.isEmpty else { return nil }
        // In low gravity the last droplets can still be aloft when the
        // local shore simulation fades into the next authored interval.
        if fade < 1 { for i in mesh.vertices.indices { mesh.vertices[i].uv.x *= fade } }
        let material = Material(color: V3(0.73,0.83,0.86),roughness: 0.24,kind: .whitewater)
        return Draw(mesh: mesh.build(), material: material, offset: V3(impact-camera.position))
    }

    private struct Parcel {
        let start, velocity: V3
        let t: Float
        // Closed solution for linear drag on water travelling through air.
        // Large sheets keep their momentum longer than the detached drops.
        func flight(wind: V3, drag: Float, gravity: Float) -> (point: V3, velocity: V3) {
            let interval = max(0,t)
            let loss = -expm1f(-drag*interval)
            let terminal = wind-up*(gravity/drag)
            return (start+velocity*(loss/drag)+terminal*(interval-loss/drag),
                    mix(velocity,terminal,loss))
        }
    }

    /// Strength of the narrowest upstream connection from the foot of
    /// the sheet. Flood each row from both sides so a pore can drain
    /// around its flanks. An isolated fragment has no planar support.
    static func necks(_ mask: [Float], pitch: Int) -> [Float] {
        var support = mask
        for start in stride(from:pitch,to:mask.count,by:pitch) {
            let end = start+pitch
            for k in start..<end { support[k] = min(mask[k],support[k-pitch]) }
            for k in (start+1)..<end { support[k] = max(support[k],min(mask[k],support[k-1])) }
            for k in stride(from:end-2,through:start,by:-1) {
                support[k] = max(support[k],min(mask[k],support[k+1]))
            }
        }
        return support
    }

    private struct Sheet {
        let pulse: Pulse
        let scale, duration, gravity, waterDensity, speed, span, time: Float
        let surfaceTension: Double
        let forward, side, wind: V3
        let seed: UInt32
        let shore: BreakerStrike?
        let spray: Float
        var pressure: Float { softwareSmooth(0.43,0.98,scale) }

        // The crest profile is fixed to material coordinates. No frame
        // advances a random stream left by a preceding render.
        func profile(_ u: Float, count: Int, salt: UInt32) -> Float {
            let x = (u+1)*Float(count)
            let i = floorf(x), f = x-i
            let key = seed &+ salt &+ UInt32(truncatingIfNeeded: Int(i)) &* 0x9e3779b9
            func value(_ key: UInt32) -> Float {
                var v = key ^ (key >> 16)
                v = (v &* 0x7feb352d) ^ ((v &* 0x7feb352d) >> 15)
                v = v &* 0x846ca68b
                return Float(v>>8)*0x1p-23-1
            }
            let a = value(key), b = value(key &+ 0x9e3779b9)
            return a+(b-a)*f*f*(3-2*f)
        }

        struct Column {
            let u, ridge, edge, tilt, spur: Float
            let face: V4
        }
        func column(_ u: Float) -> Column {
            Column(u: u, ridge: profile(u,count:3,salt:0x10f1), edge: profile(u,count:11,salt:0x7f4b),
                   tilt: profile(u,count:5,salt:0x990e), spur: max(0,profile(u,count:18,salt:0x745c)),
                   face:shore?.sample(span*(pulse.center+pulse.radius*u)) ?? V4(0,0,1,1))
        }

        func parcel(_ column: Column, _ v: Float, at clock: Float? = nil) -> Parcel {
            let u = column.u, ridge = column.ridge, edge = column.edge, tilt = column.tilt
            let eddy = profile(0.91*u+v*0.91-0.42,count: 4,salt: 0x81eb)
            let fold = profile(0.81*u-v*0.57+0.48,count: 9,salt: 0x5567)
            let lift = (1-0.35*u*u)+0.061*ridge+0.036*v*edge+0.018*eddy+0.014*fold
            let spur = column.spur
            let finger = spur*spur*v*v*v*v*v*v*v*v
            let height = pulse.lift*lift*(0.19+0.81*v+0.042*finger)
            let delay = 0.042*u*u + 0.013*(1+ridge) + 0.173*(1-v)*pulse.lift
            let x = span*(pulse.center+pulse.radius*u)+(shore?.center ?? 0)
            let z = scale*(0.029*ridge+0.016*edge-0.182*u*u+0.024*eddy)
            let roll = (0.51+0.49*v)*pulse.carry+0.061*tilt+0.082*(1-u*u)+0.045*eddy+0.023*fold
            let fan = pulse.spread + u*(0.036+0.106*v)+0.010*ridge-0.019*eddy+0.006*fold
            let contact = column.face
            let velocity = up*(height*contact.z)+forward*roll+side*fan
            let base = contact.y*softwareSmooth(0.21,0.89,v)-0.53*scale*(1-v)*(1-v)
            let start = side*x + forward*(z+contact.x) + up*base
            return Parcel(start:start,velocity:velocity*speed,t:(clock ?? time)-delay*duration-0.108*contact.x)
        }

        /// Sample a tear on its moving rim at a fixed material time.
        /// A bead inherits the sheet's position and velocity, plus the
        /// recoil of the two free surfaces as the thin film retracts.
        func shed(_ u: Float, _ v: Float, base: Float, aspect: Float, seed: UInt32,
                  into mesh: inout MeshBuilder) {
            var rng = SceneryRandom(seed)
            for i in 0..<2 {
                let q = 0.11 + (Float(i)+rng.unit())*0.42
                let split = duration*(0.365*(1-v)*pulse.lift + 0.109 + 0.471*q)
                let age = time-split
                let angle = 2*Float.pi*rng.unit()
                let size = rng.unit(), scatter = rng.signed()
                guard age > 0, age < duration*0.76 else { continue }
                let width = base*(0.10 + 0.69*v + 1.04*q*q*(3-2*q) + 0.27*(1-pressure))
                let x = u+width*cosf(angle), y = v+width*aspect*sinf(angle)
                guard x > 0, x < 1, y > 0.2, y < 1 else { continue }
                let lane = column(2*x-1), root = parcel(lane,y*(1.44-0.44*y),at:split)
                guard root.t > 0, lane.face.w > 0.12 else { continue }
                let launch = root.flight(wind:wind,drag:0.17,gravity:gravity)
                let thickness = 0.00034+0.0016*(1-y)*lane.face.w
                let recoil = sqrtf(Float(2*surfaceTension)/(waterDensity*thickness))
                let direction = normalized(side*cosf(angle)+up*sinf(angle)+forward*(0.47*scatter))
                let drop = Parcel(start:launch.point,velocity:launch.velocity+direction*recoil,t:age)
                let state = drop.flight(wind:wind,drag:0.35+0.75*(1-size),gravity:gravity)
                let phase = age/duration
                let fade = softwareSmooth(0,0.057,phase)*(1-softwareSmooth(0.36,0.76,phase))
                let end = min(1.45*pulse.lift+0.26,1.68-pulse.delay)
                let visibility = 1-softwareSmooth(end-0.20,end,time/duration)
                let coverage = fade*visibility*(0.24+0.47*size)*lane.face.w*spray
                let radius = scale*(0.0027+0.0072*size*size)
                bead(state.point,state.velocity,radius,coverage,&mesh,airborne:true)
            }
        }

        /// Air pockets nucleate in the rising sheet. Grow and merge them
        /// in its rest coordinates so each hole stretches along with it.
        func puncture(_ mask: inout [Float], columns: Int, rows: Int, into mesh: inout MeshBuilder) {
            var rng = SceneryRandom(seed ^ 0xa0761d65)
            let strips = max(7,pulse.columns/3)
            for i in 0..<(strips*5) {
                let u = (Float(i%strips)+rng.unit())/Float(strips)
                let v = 0.346+0.153*Float(i/strips)+0.11*rng.signed()
                let progression = time/duration - 0.365*(1-v)*pulse.lift
                let spread = softwareSmooth(0.109,0.58,progression)
                let radius = 0.0085+0.023*rng.unit(), aspect = 1.26+1.19*rng.unit()
                if spray > 0 {
                    shed(u,v,base:radius,aspect:aspect,seed:seed ^ UInt32(i) &* 0x6b671389,into:&mesh)
                }
                guard !mask.isEmpty else { continue }
                let base = radius * (0.10+0.69*v+1.04*spread+0.27*(1-pressure))
                let x = u*Float(columns), y = v*Float(rows)
                let dx = max(0.35,base*Float(columns)), dy = max(0.35,base*aspect*Float(rows))
                let low = max(0,Int(y-dy)), high = min(rows,Int(y+dy)+1)
                if low > high { continue }
                for j in low...high {
                    let h = (Float(j)-y)/dy
                    let ripple = sinf(8*h)
                    for i in max(0,Int(x-dx))...min(columns,Int(x+dx)+1) {
                        let w = (Float(i)-x)/dx
                        let k = j*(columns+1)+i
                        let ellipse = h*h+w*w + 0.32*h*w
                        let cut = ellipse + 0.19*w*ripple
                        mask[k] = min(mask[k],cut-1)
                    }
                }
            }
        }

        func emit(into mesh: inout MeshBuilder) {
            let cols = pulse.columns*3/2, rows = pulse.columns*2/3+4, pitch = cols+1
            let phase = time/(duration*pulse.lift)
            if phase >= 0.916 && spray <= 0 { return }
            var mask = phase < 0.916 ? [Float](repeating:1,count:pitch*(rows+1)) : []
            puncture(&mask,columns:cols,rows:rows,into:&mesh)
            if spray > 0 && phase < 1.09 { cloud(into:&mesh) }
            if phase >= 0.916 {
                if spray > 0 { jets(mask:[],rows:0,cols:0,into:&mesh) }
                return
            }
            let energy = pressure
            let first = mesh.vertices.count
            let columns = (0...cols).map { column(2*Float($0)/Float(cols)-1) }
            for k in mask.indices { mask[k] = min(mask[k],columns[k%pitch].face.w*4-0.12) }
            let support = necks(mask,pitch:pitch)
            let envelope = 1-softwareSmooth(0.635,0.916,phase)
            let drainage = softwareSmooth(0.48,0.83,phase)
            for j in 0...rows {
                let linear = Float(j)/Float(rows)
                let v = linear*(1.44-0.44*linear)
                for i in 0...cols {
                    let k = j*pitch+i
                    let u = columns[i].u
                    let water = parcel(columns[i],v)
                    let p = water.flight(wind: wind,drag: 0.17,gravity: gravity).point
                    let life = softwareSmooth(0,0.052,water.t/duration)*envelope
                             * softwareSmooth(-0.28,0.23,p.y/scale)
                    let fringe = softwareSmooth(0.38,0.95,v)
                    let pockets = saturate(1 - abs(mask[k]-0.32))
                    let streak = profile(u*0.6+v*0.42,count: 15,salt: 0xff4)
                    let edge = (1-0.64*softwareSmooth(0.84,1,v))*(1-0.75*drainage*fringe)
                    let shape = (0.817-0.51*fringe+0.38*pockets+0.17*streak)*(1-u*u*u*u)
                    let ligament = softwareSmooth(0.26,0.85,abs(streak))
                    let thickness = shape*edge*(0.067+0.933*energy)*softwareSmooth(0.024,0.53,v)*(1-0.14*ligament*fringe)
                    mask[k] = min(mask[k],water.t*28,(p.y+0.48*scale)*18)
                    mask[k] = min(mask[k],support[k])
                    let edgeGain = softwareSmooth(0,0.25,support[k]) * (1-softwareSmooth(0.93,1,v))
                    let rim = softwareSmooth(0.36,0.76,v)*(1-softwareSmooth(0.19,0.81,mask[k]))
                    let opacity = saturate(1.44*thickness+0.55*rim*energy*(1-drainage))
                    let foam = V2(life*opacity*edgeGain*columns[i].face.w,0.93+0.061*v)
                    mesh.vertices.append(Vertex(position: p,normal: forward,uv: foam))
                }
            }
            for j in 0...rows {
                for i in 0...cols {
                    let k = first+j*pitch+i
                    let right = mesh.vertices[i<cols ? k+1 : k].position - mesh.vertices[i>0 ? k-1 : k].position
                    let upper = mesh.vertices[j<rows ? k+pitch : k].position - mesh.vertices[j>0 ? k-pitch : k].position
                    let n = normalized(cross(right,upper))
                    mesh.vertices[k].normal = n == .zero ? forward : n
                }
            }
            for j in 0..<rows {
                for i in 0..<cols {
                    let a = j*pitch+i, b = a+1, c = b+pitch, d = a+pitch
                    cut(a,b,c,first:first,mask:mask,mesh:&mesh)
                    cut(a,c,d,first:first,mask:mask,mesh:&mesh)
                }
            }
            jets(mask:mask,rows:rows,cols:cols,into:&mesh)
        }

        /// Cut actual openings. Thickness tapers to zero on their contour
        /// so holes do not leave floating, hard-edged panels.
        func cut(_ a: Int, _ b: Int, _ c: Int, first: Int, mask: [Float], mesh: inout MeshBuilder) {
            let x = mask[a]>0, y = mask[b]>0, z = mask[c]>0
            if x == y && y == z {
                if x { mesh.triangle(UInt32(first+a),UInt32(first+b),UInt32(first+c)) }
                return
            }
            let (p,q,r) = y == z ? (a,b,c) : (x == z ? (b,c,a) : (c,a,b))
            let start = mesh.vertices[first+p]
            func crossing(_ i: Int, other: Vertex) -> Vertex {
                let f = mask[p]/(mask[p]-mask[i])
                let n = normalized(mix(start.normal,other.normal,f))
                return Vertex(position:mix(start.position,other.position,f),normal:n == .zero ? forward : n,
                              uv:V2(0,0.98))
            }
            let u = crossing(q,other: mesh.vertices[first+q]), v = crossing(r,other: mesh.vertices[first+r])
            let base = UInt32(mesh.vertices.count)
            mesh.vertices.append(u)
            mesh.vertices.append(v)
            if mask[p]>0 { mesh.triangle(UInt32(first+p),base,base+1) }
            else { mesh.quad(base,UInt32(first+q),UInt32(first+r),base+1) }
        }

        // A breaker has substantial depth behind the stretched lip. Move
        // aerated parcels through the crest at neighbouring launch angles;
        // blend the volume through several low-opacity closed surfaces.
        func cloud(into mesh: inout MeshBuilder) {
            var random = SceneryRandom(seed ^ 0xea767d59)
            let energy = pressure
            for _ in 0..<(pulse.columns * (1+Int(3*energy))) {
                let u = random.signed()
                let v = 0.29+0.54*sqrtf(random.unit())
                let lane = column(u)
                let source = parcel(lane,v)
                let age = source.t-duration*0.13*random.unit()
                let lateral = side*(0.091*random.signed() - 0.068*u - pulse.spread*0.41)
                let rise = up*(0.069*random.signed()+0.011)
                let throwBias = forward*(0.098*random.signed())
                let velocity = source.velocity + speed*(lateral+rise+throwBias)
                let diameter = random.unit()
                let flight = Parcel(start: source.start,velocity:velocity,t:age).flight(wind:wind,drag:0.31,gravity:gravity)
                let local = age/duration
                let life = softwareSmooth(0.023,0.136,local)*(1-softwareSmooth(0.52,0.91,local/pulse.lift))
                let opacity = life * (1-0.65*u*u) * (0.189-0.068*diameter)
                let radius = scale*(0.0085+0.038*diameter)*(1+0.028*local)
                let body = opacity*(0.24+0.76*energy)*lane.face.w*spray
                guard body > 0.01 && flight.point.y > 0 else { continue }
                bead(flight.point,flight.velocity,radius,body,&mesh,airborne:true)
            }
        }

        func jets(mask: [Float],rows: Int,cols: Int,into mesh: inout MeshBuilder) {
            // Anchor each neck just inside the thinning rim. The lookup
            // and launch use the same material coordinate as the sheet.
            let row = Int((0.88*Float(rows)).rounded())
            let linear = Float(row)/Float(max(1,rows)), root = linear*(1.44-0.44*linear)
            var rng = SceneryRandom(seed ^ 0xd830af31)
            for i in 0..<(pulse.columns/2) {
                let u = 4*(Float(i)+rng.unit())/Float(pulse.columns)-1
                let lane = column(u)
                let base = parcel(lane,1)
                let lift = 0.012+0.043*rng.unit()
                let sideways = side*(0.047*rng.signed()+0.013*u) + forward*(0.055*rng.signed())
                let velocity = base.velocity + (up*lift+sideways)*speed
                let tip = Parcel(start:base.start,velocity:velocity,t:base.t).flight(wind:wind,drag:0.23,gravity:gravity)
                let t = base.t/duration
                let neck = softwareSmooth(0.182,0.457,t+0.079*rng.signed())
                let ageFade = (1-softwareSmooth(0.96,1.43,t/pulse.lift))*(1-softwareSmooth(1.49,1.68,time/duration+pulse.delay))
                let radius = (0.005+0.008*rng.unit())*scale
                let opacity = softwareSmooth(0.06,0.15,t)*ageFade*lane.face.w*(0.48+0.52*pressure)
                let edge = mask.isEmpty ? 0 : softwareSmooth(0,0.46,mask[row*(cols+1)+Int(((u+1)*0.5*Float(cols)).rounded())])
                let connected = edge*(1-softwareSmooth(0.37,0.58,time/(duration*pulse.lift)))
                if neck < 0.92 && opacity > 0 && connected > 0 {
                    let start = parcel(lane,root).flight(wind:wind,drag:0.17,gravity:gravity).point
                    let bend = up*(0.033*scale) + side*(0.037*scale*u)
                    let stretch = length(tip.point-start)/scale
                    let attachment = connected*(1-softwareSmooth(0.105,0.225,stretch))
                    let width = radius*sqrtf(1-neck)*attachment*0.75
                    var last = start, r = 1.65*width
                    for section in 1...3 {
                        let u = Float(section)/3
                        let p = mix(start,tip.point,u)+bend*(4*u*(1-u)*min(1,3*t))
                        let next = width*(0.38+1.22*(1-u)*(1-u))
                        strut(last,p,r,next,opacity*0.29*attachment,&mesh)
                        last=p
                        r=next
                    }
                }
                if opacity > 0 { bead(tip.point,tip.velocity,radius*0.82,0.62*opacity*spray,&mesh,airborne:true) }
                // Water separating from the lip inherits both its position
                // and its momentum. Later parcels break off deeper in the
                // curling sheet, where the foam is already descending.
                let count = pressure > 0.5 ? 11 : 5
                for j in 0..<count {
                    let stage = (Float(j)+rng.unit())/Float(count)
                    let split = duration*(0.067+0.502*stage)
                    let depth = 1 - (0.08+0.21*stage)*rng.unit()
                    let parent = parcel(lane,depth)
                    let dt = parent.t-split
                    let size = rng.unit()
                    // The primary impact supplies the strongest ejection.
                    // The trailing shoulder releases smaller falling beads.
                    let kick = 0.78+0.79*(1-softwareSmooth(0.08,0.65,pulse.delay))
                    let impulse = up*((0.121+0.164*stage+0.194*rng.signed())*kick)
                        + side*(0.21*rng.signed()+0.072*u)
                        + forward*(0.236*rng.signed()+0.113)
                    guard dt > 0, spray > 0 else { continue }
                    let liftOff = Parcel(start:parent.start,velocity:parent.velocity,t:split)
                        .flight(wind:wind,drag:0.17,gravity:gravity)
                    let drop = Parcel(start:liftOff.point,velocity:liftOff.velocity+speed*impulse,t:dt)
                    let v = drop.flight(wind:wind,drag:0.32+0.61*(1-size),gravity:gravity)
                    let age = dt/duration
                    let fade = softwareSmooth(0.01,0.069,age)*(1-softwareSmooth(0.52,0.86,age))
                    let settle = 1-softwareSmooth(1.45,1.68,time/duration+pulse.delay)
                    let visible = softwareSmooth(0.047,0.21,v.point.y/scale)
                    let opacity = fade*settle*visible*(0.18+0.46*size)*lane.face.w*(0.25+0.75*pressure)*spray
                    let radius = scale*(0.0027+0.0075*size*size)
                    bead(v.point,v.velocity,radius,opacity,&mesh,airborne:true)
                }
            }
        }
    }

    private static func strut(_ a: V3, _ b: V3, _ ra: Float, _ rb: Float, _ coverage: Float,
                              _ mesh: inout MeshBuilder) {
        let axis = normalized(b-a)
        guard axis != .zero, ra > 0.0005, coverage > 0.005 else { return }
        let right = normalized(cross(axis,abs(axis.y) > 0.90 ? V3(1,0,0) : up))
        let tangent = cross(axis,right)
        let first = UInt32(mesh.vertices.count)
        for i: UInt32 in 0..<4 {
            let n = i == 0 ? right : i == 1 ? tangent : i == 2 ? -right : -tangent
            let uv = V2(coverage,0.97)
            mesh.vertices.append(Vertex(position:a+n*ra,normal:n,uv:uv))
            mesh.vertices.append(Vertex(position:b+n*rb,normal:n,uv:uv))
            let k = first+2*i, j = first+2*((i+1)%4)
            mesh.quad(k,j,j+1,k+1)
        }
    }

    // Use a closed, uniformly subdivided profile for streams and smaller
    // icosahedra for the numerous airborne droplets.
    private static let coarse = dropTemplate(refine:false)
    private static let smooth = dropTemplate(refine:true)
    static var beadVertexCount: Int { smooth.points.count }

    private static func dropTemplate(refine:Bool) -> (points:[V3], indices:[UInt32]) {
        var points = [V3(0,0,-1), V3(0,0,1)]
        var indices = [UInt32]()
        let count = refine ? 4 : 10
        for i in 0..<count {
            let a = Float(i)*(2*Float.pi/Float(count))
            let z: Float = refine ? 0 : (i.isMultiple(of:2) ? -0.5 : 0.5)
            points.append(normalized(V3(cosf(a),sinf(a),z)))
        }
        var edges = [UInt32:UInt32]()
        func mid(_ i:UInt32, _ j:UInt32) -> UInt32 {
            let key = min(i,j)*16+max(i,j)
            if let k=edges[key] { return k }
            let k=UInt32(points.count)
            points.append(normalized(points[Int(i)]+points[Int(j)]))
            edges[key]=k
            return k
        }
        func face(_ a:UInt32, _ b:UInt32, _ c:UInt32) {
            if !refine { indices += [a,b,c]; return }
            let ab=mid(a,b),bc=mid(b,c),ca=mid(c,a)
            indices += [a,ab,ca,ab,b,bc,bc,c,ca,ab,bc,ca]
        }
        if refine {
            for i: UInt32 in 0..<4 {
                let a = 2+i, b = 2+(i+1)%4
                face(0,b,a)
                face(1,a,b)
            }
        } else {
            for i:UInt32 in 0..<5 {
                let a=2+2*i, b=2+2*((i+1)%5)
                face(0,b,a); face(a,b,a+1); face(b,b+1,a+1); face(1,a+1,b+1)
            }
        }
        return (points,indices)
    }

    static func bead(_ p: V3, _ velocity: V3, _ radius: Float, _ coverage: Float,
                     _ mesh: inout MeshBuilder, above floor: Float = 0, airborne: Bool = false, air: Float = 0.97) {
        guard p.y > floor, coverage > 0.005, radius > 0 else { return }
        let axis = velocity == .zero ? up : normalized(velocity)
        // Smoothly transport the basis from +Z as a drop accelerates.
        // At the antipode a cross product avoids division by zero.
        let d = 1+axis.z
        let right = d < 1e-5 ? normalized(cross(axis,up)) :
            normalized(V3(1-axis.x*axis.x/d,-axis.x*axis.y/d,-axis.x))
        let tangent = cross(axis,right)
        let speed = length(velocity)
        let axial = radius + (airborne ? min(radius*1.78,0.0058*speed) : min(radius*1.47,0.0042*speed))
        let profile = airborne ? coarse : smooth
        let first = UInt32(mesh.vertices.count)
        for u in profile.points {
            let radial = right*u.x + tangent*u.y
            let point = p + radial*radius + axis*(axial*u.z)
            let normal = normalized(radial + axis*(u.z*radius/axial))
            let opacity = coverage * (1 - u.z*u.z*(u.z < 0 ? 0.70 : 0.57))
            mesh.vertices.append(Vertex(position:point,normal:normal,uv:V2(opacity,air)))
        }
        for index in profile.indices { mesh.indices.append(first+index) }
    }
}
