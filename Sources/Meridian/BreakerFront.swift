import Foundation

/// A curling, aerated lip on the approaching packet. Launch clocks belong
/// to lengths of crest. A camera cut or replay does not reset the drops.
enum BreakerFront {
    static let interval: Range<Float> = -0.68..<0.27

    static func draw(wave: Ocean.Breaker, age: Float, field: WaveField, bed: BreakerBed,
                     wind: V3, camera: Camera) -> Draw? {
        guard interval.contains(age), wave.height > 0, field.sea.foam > 0,
              let group = field.breakers.first(where: { $0.source == wave }) else { return nil }
        let travel = wave.travel, across = wave.transverse
        let forward = V3(travel.x,0,travel.y), up = V3(0,1,0)
        let width = 1.27*wave.width
        let n = min(340,max(48,Int(width/0.008)))
        let count = min(20,max(6,Int(width*2.5)))
        let pitch = width/Float(n)
        // Short waves spill even at modest height. Long, slow swells
        // can lift a boat without creating a sheet in front of it.
        let steep = wave.rise/group.span
        let breaking = softwareSmooth(0.064,0.206,steep) * softwareSmooth(0.045,0.24,wave.rise)
        let envelope = field.sea.foam*breaking*softwareSmooth(-0.68,-0.51,age)*(1-softwareSmooth(0.035,0.27,age))
        var mesh = MeshBuilder(vertices:n*10,triangles:n*18)

        // The shoulders sweep on the same curved phase as BreakerWave.
        func point(_ x: Float, _ time: Float) -> V2 {
            let u = x/(0.72*wave.width)
            let lag = (0.18*u*u+0.064*u)*wave.height
            return across*x+travel*(group.speed*time-lag)
        }
        func pressure(_ p: V2, _ history: Float) -> Float {
            let q = group.evaluate(p+group.center,history:history).flow
            return max(0,(V2(q.x,q.z)*travel).sum())
        }
        // An overhead deck can share the XZ footprint of open water.
        // Tall blocking walls are already rejected by the packet's shadow.
        func shelf(_ p: V2) -> Float {
            let h = bed.heights[bed.index(at:p)]
            return h <= wave.rise ? h : BreakerBed.void
        }
        func surface(_ p: V2) -> Float {
            max(field.height(p+group.center),shelf(p))
        }

        // A parcel of foam leaves the wave with the incident horizontal
        // momentum. The passing crest overtakes the falling sheet. Blend
        // neighbouring jets into one connected rim.
        var energy = [V2](repeating:.zero,count:n+1)
        let w = V2(wind.x,wind.z)
        for i in 0..<(count*2) {
            var rng = SceneryRandom(wave.seed ^ UInt32(i) &* 0x91e10da5)
            let x = width*((Float(i%count)+0.50+0.4*rng.signed())/Float(count)-0.5)
            let launch = (i < count ? -0.523 : -0.261) + 0.121*rng.signed() + 0.08*x
            let t = age-launch
            guard t > 0, t < 0.48 else { continue }
            let start = point(x,launch)
            let flow = pressure(start,t)
            let power = softwareSmooth(0.20,0.56,flow/group.speed)*(1-softwareSmooth(0.35,0.48,t))
            guard power > 0.03 else { continue }
            let lift = min(2.19*bed.waveRate,flow*(0.93+0.58*rng.unit()))
            let horizontal = travel*(0.35*group.speed+0.485*flow)+across*(0.18*rng.signed()*bed.waveRate)
            let dt = -expm1f(-0.38*t)/0.38
            let tip = start+horizontal*dt+w*(t-dt)
            let launchHeight = field.height(start+group.center,history:t)
            guard launchHeight > shelf(start) else { continue }
            let head = max(0,launchHeight+lift*t-0.5*group.gravity*t*t-surface(tip))
            let span = (0.24+0.30*rng.unit()) * min(1,wave.width*0.47)
            let peak = (tip*across).sum()
            let finger = 0.64*rng.signed()
            let vertical = 2.1+5.3*rng.unit()
            let smooth = 0.53+0.34*rng.unit()
            let a = max(0,Int((peak-span+width/2)/pitch))
            let b = min(n,Int((peak+span+width/2)/pitch)+1)
            if b >= a && head > 0 {
                for j in a...b {
                    let u = (Float(j)*pitch-width/2-peak)/span
                    let slope = max(0,1-u*u)
                    let d = (u-finger)*vertical
                    let mass = smooth + (1-smooth)/(1+d*d) + 0.061*cosf(14*u+11*finger)
                    let bulk = head * (0.48+0.74*mass) * power * slope*sqrtf(slope)
                    let twist = (u-finger)*15
                    let jet = head*(1.08-smooth)*power*slope/(1+twist*twist)
                    energy[j] += V2(bulk*bulk,jet*jet)
                }
            }
            if lift < 1.57 || (field.sea.spray ?? 0) <= 0 { continue }
            for _ in 0..<4 {
                let velocity = horizontal+travel*(0.21*rng.signed())+across*(0.29*rng.signed())
                let vy = lift*(1.06+0.25*rng.unit())
                let air = -expm1f(-0.93*t)/0.93
                let p = start+velocity*air+w*(t-air)
                let terminal = V3(wind.x,wind.y-group.gravity/0.93,wind.z)
                let y = launchHeight+vy*air+terminal.y*(t-air)
                let q = pressure(p,0)
                let fade = softwareSmooth(0.05,0.18,t)*softwareSmooth(0.16,0.46,q/group.speed)
                let floor = surface(p)
                let opacity = fade*power*envelope*softwareSmooth(0.065,0.133,y-floor)*sqrtf(field.sea.spray ?? 0)
                let r = 0.0045+0.0052*rng.unit()
                let v = mix(V3(velocity.x,vy,velocity.y),terminal,air*0.93)
                BreakerSpray.bead(V3(p.x,y,p.y),v,r,opacity,&mesh,above:floor)
            }
        }

        var previous: UInt32?
        for j in 0...n {
            guard energy[j].x > 0 else { previous=nil; continue }
            let x = Float(j)*pitch-width/2
            let phase = V2(x*5.52+0.26*age,age*2.2+Float(wave.seed & 1023))
            let fold = softwareNoise(phase,mask:65535)
            let grit = softwareNoise(phase*3.7,mask:65535)
            let tears = softwareNoise(phase*2.86 + V2(0.714,1.323),mask:65535)
            let p = point(x,age) - travel*(0.043+0.044*(fold-0.5)+0.015*(grit-0.5))
            let speed = pressure(p,0)
            guard speed > 0 else { previous=nil; continue }
            let strength = softwareSmooth(0.19,0.52,speed/group.speed)
            let downstream = pressure(p+travel*(0.178*group.speed),0)
            let loss = saturate((speed-downstream)/max(0.01,speed))
            let run = 0.69+1.09*loss
            let mass = energy[j].squareRoot()
            let head = 0.144*tanhf(5.65*run*mass.x)*strength
            let finger = 0.049*tanhf(14*run*mass.y)*strength
            let spur = softwareSmooth(0.59,0.89,tears)*softwareSmooth(0.023,0.088,head)
            let relief = min(1,wave.width*0.49)*(0.34+0.66*breaking)
            let lip = (head*(0.365+0.82*fold+0.147*grit)+finger+0.041*spur)*relief
            let h = field.height(p+group.center)
            let room = softwareSmooth(0.001,0.025+0.44*lip,h-shelf(p))
            let alpha = envelope*strength*room*softwareSmooth(0.006,0.039,lip)*(0.77+0.23*softwareSmooth(0.29,0.61,fold))
            guard alpha > 0.016 else { previous=nil; continue }
            let center = V3(p.x,h,p.y)
            let thickness = min(0.018,lip*0.21)*(0.69+0.89*grit)
            let lean = V3(across.x,0,across.y)*((fold-0.5)*0.36*lip+0.015*spur*(grit-0.5))
            let holes = softwareSmooth(0.34,0.67,0.65*fold+0.35*grit)
            let streak = softwareNoise(V2(x*8.62,3.16*age+Float(wave.seed%501)),mask:65535)
            let air = softwareSmooth(0.19,0.72,0.63*streak+0.37*grit)
            let reach = head*(0.11+0.52*fold)+0.017*spur
            let edge = center + up*lip + forward*reach + lean
            if let spray = field.sea.spray, spray > 0, spur > 0.35, j.isMultiple(of:4) {
                let bead = min(0.010,lip*0.115)*spur
                let loose = softwareSmooth(0.36,0.67,streak)
                let scatter = edge+up*(0.19*bead+0.4*lip*loose)+forward*(loose*0.014)
                BreakerSpray.bead(scatter,up*0.46+forward*speed*0.25,bead,alpha*spur*sqrtf(spray),&mesh,above:h)
            }
            let index = UInt32(mesh.vertices.count)
            // The back of the curl follows the moving sea. Leave an
            // open mouth below the rolled edge when the film thins.
            let tail = min(0.37,0.056+lip*(1.04+1.02*streak))
            func base(_ t: Float) -> V3 {
                let q = p-travel*(t*tail)
                return V3(q.x,field.height(q+group.center)+0.009,q.y)
            }
            let tangent = normalized(up-forward)
            func vertex(_ point: V3,_ normal: V3,_ amount: Float,_ air: Float) {
                mesh.vertices.append(Vertex(position:point,normal:normal,uv:V2(min(1,alpha*amount),air)))
            }
            vertex(base(1)-up*0.018,up,0,0.84)
            vertex(base(0.52),up,0.034+0.29*air,0.88)
            vertex(center+up*(0.09*lip),up,0.10+0.46*holes,0.94)
            vertex(center+up*(0.29*lip)+forward*(reach*0.01),tangent,0.067+0.52*air,0.95)
            let hull = center+up*(0.57*lip)+forward*(reach*0.17)+lean*0.26
            vertex(hull,tangent,0.01+0.51*(1-holes)*air,0.88)
            vertex(center+up*(0.84*lip)+forward*(reach*0.60)+lean*0.72,tangent,0.32+0.61*holes,0.91)
            vertex(edge-forward*thickness,up,0.92+0.33*grit,0.95)
            vertex(edge+forward*thickness-up*(0.41*thickness),forward,1.06+0.16*grit,0.96)
            vertex(edge+forward*(1.32*thickness)-up*(thickness*1.31),forward,0,0.94)
            if let prev=previous {
                for r: UInt32 in 0..<8 { mesh.quad(prev+r,index+r,index+r+1,prev+r+1) }
            }
            previous = index
        }
        guard !mesh.indices.isEmpty else { return nil }
        let foam = Material(color:V3(0.73,0.83,0.86),roughness:0.24,kind:.whitewater)
        return Draw(mesh:mesh.build(),material:foam,offset:V3(bed.origin-camera.position))
    }
}
