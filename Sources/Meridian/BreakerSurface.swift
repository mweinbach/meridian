import Foundation

extension BreakerFlow {
    private static let whitewater = Material(color: V3(0.82,0.90,0.93), roughness: 0.24, kind: .whitewater)

    /// Build the connected film and the detached streams independently.
    /// The rock depth test hides water on the far side of an overhang.
    func draws(camera: Camera) -> [Draw] {
        let origin = V3(bed.origin-camera.position)
        var result = [Draw]()
        if let m = film(eye:-origin) { result.append(Draw(mesh:m,material:Self.whitewater,offset:origin)) }
        if let m = cascades() { result.append(Draw(mesh:m,material:Self.whitewater,offset:origin)) }
        return result
    }

    private func film(eye: V3) -> Mesh? {
        let n = BreakerBed.side
        let dx = bed.cell
        var mesh = MeshBuilder(vertices:4096,triangles:7500)
        var lookup = [UInt32](repeating:UInt32.max,count:water.count)
        let travel = bed.forward, side = bed.across
        let time = Float(tick)/60, fading = fade
        for i in n..<(water.count-n) where bed.heights[i] != BreakerBed.void {
            let q = water[i], h = q.x
            if h < 0.00035 && max(water[i-1].x, water[i+1].x, water[i-n].x, water[i+n].x) < 0.0006 { continue }
            let base = bed.heights[i]
            func delta(_ k: Int) -> Float {
                if abs(bed.heights[k]-base) > 0.13 { return 0 }
                return max(-dx*2,min(dx*2,bed.heights[k]+water[k].x-base-h))
            }
            let gradient = (side*(delta(i-1)-delta(i+1))+travel*(delta(i-n)-delta(i+n)))*(0.5/dx)
            let normal = normalized(V3(gradient.x,1,gradient.y))
            let planar = bed.xz(i)
            let inv = 1/max(0.0002,h)
            let speed = sqrtf(q.y*q.y+q.z*q.z)*inv
            let drift = (side*q.y+travel*q.z)*min(0.085*inv,0.20/max(0.0001,h*speed))
            let coordinate = planar-travel*(time*0.64)-drift
            let swell = softwareNoise(coordinate*3.4,mask:4095)
            let stream = softwareNoise(coordinate*7.4+0.73*swell+time*V2(0.69,-0.57),mask:4095)
            let pores = softwareNoise(coordinate*17+stream,mask:4095)
            let mix = 0.41*swell+0.41*stream+0.18*pores
            let rim = 1-softwareSmooth(0.012,0.099,abs(mix-0.483))
            let depth = softwareSmooth(0.0004,0.017,h)
            let rush = softwareSmooth(0.21,2.62,speed)
            let air = min(1,q.w*inv)
            let bubbles = saturate(0.081+air*0.49+0.27*rush+0.45*rim)
            let shape = saturate(0.122*rush+0.82*rim+0.74*softwareSmooth(0.54,0.71,mix))
            let thin = 1-expf(-h*(12+15*bubbles))
            let hi = max(bed.heights[i-1],bed.heights[i+1],bed.heights[i-n],bed.heights[i+n],bed.heights[i+n-1],bed.heights[i-n+1])
            let lo = min(bed.heights[i-1],bed.heights[i+1],bed.heights[i-n],bed.heights[i+n],bed.heights[i+n-1],bed.heights[i-n+1])
            let edge = 1-softwareSmooth(dx*0.78,dx*2.21,max(hi-base,base-lo))
            let wet = thin*(0.082+0.442*shape)+0.192*depth*shape
            let cover = edge*fading*saturate(wet)*(0.72+0.26*air*rush)
            let height = min(0.119,h) + 0.0029 + min(0.016,h*0.19)*(shape-0.41)
            lookup[i] = UInt32(mesh.vertices.count)
            mesh.vertices.append(Vertex(position:V3(planar.x,base+height,planar.y),normal:normal,uv:V2(cover,bubbles)))
        }
        guard !mesh.vertices.isEmpty else { return nil }
        // A rolling film can fold over itself in projection. Its two
        // overlapping faces must not leave a hard, double-bright diagonal.
        // Share the fade at all incident faces, keeping the bed and volume
        // independent of the camera.
        var visibility = [Float](repeating:1,count:mesh.vertices.count)
        func triangle(_ a: Int, _ b: Int, _ c: Int) {
            let u = lookup[a], v = lookup[b], w = lookup[c]
            if u == .max || v == .max || w == .max { return }
            let lo = min(bed.heights[a],bed.heights[b],bed.heights[c])
            let hi = max(bed.heights[a],bed.heights[b],bed.heights[c])
            if hi-lo > 0.184 { return }
            let p = mesh.vertices[Int(u)].position
            let normal = cross(mesh.vertices[Int(v)].position-p,mesh.vertices[Int(w)].position-p)
            let toEye = eye-p
            let facing = dot(normal,toEye)/max(1e-12,(dot(normal,normal)*dot(toEye,toEye)).squareRoot())
            let weight = softwareSmooth(-0.105,0.074,facing)
            visibility[Int(u)] = min(visibility[Int(u)],weight)
            visibility[Int(v)] = min(visibility[Int(v)],weight)
            visibility[Int(w)] = min(visibility[Int(w)],weight)
            mesh.triangle(u,v,w)
        }
        for i in n..<(water.count-n-1) {
            if lookup[i] == .max && lookup[i+1] == .max { continue }
            triangle(i,i+n,i+1)
            triangle(i+1,i+n,i+n+1)
        }
        for i in mesh.vertices.indices { mesh.vertices[i].uv.x *= visibility[i] }
        traceRunoff(lookup:lookup,mesh:&mesh)
        return mesh.indices.isEmpty ? nil : mesh.build()
    }

    /// Follow the discharge upstream over the actual wet triangles. A
    /// thin streak of entrained foam connects an outlet to its source.
    private func traceRunoff(lookup: [UInt32], mesh: inout MeshBuilder) {
        let n = BreakerBed.side, clock = Float(tick)/60
        let small = 1-softwareSmooth(0.38,1.20,bed.wave.height)
        let visibility = fade
        for spill in falls.reversed() {
            guard spill.tick == tick else { break }
            let i = spill.cell
            let source = lookup[i]
            guard source != .max, spill.depth > 0.00065, spill.form != .drop else { continue }
            let p = mesh.vertices[Int(source)]
            var seed = UInt32(i) &* 0x9e3779b9
            seed = (seed ^ (seed >> 16)) &* 0x45d9f3b
            var rng = SceneryRandom(seed)
            let full = softwareSmooth(0.004,0.025,spill.depth)
            guard rng.unit() <= (spill.form == .trickle ? 0.69 : 0.29) + 0.47*small+0.57*full else { continue }
            let amount = (0.42+0.37*small+0.18*full)*softwareSmooth(0.0006,0.0078,spill.depth)
            let width = min(0.052,0.0064+0.093*spill.depth.squareRoot())*(0.74+0.93*rng.unit())
            let origin = bed.xz(i)
            let e = V2(spill.position.x,spill.position.z)-origin
            let local = V2((e*bed.across).sum(),(e*bed.forward).sum())
            var flow = local/max(0.0001,(local*local).sum().squareRoot())
            let incoming = V2(water[i].y,water[i].z)
            let magnitude = (incoming*incoming).sum().squareRoot()
            if magnitude > 0.0001 && (incoming*flow).sum() > 0 {
                let axis = incoming/magnitude+0.4*flow
                flow = axis/(axis*axis).sum().squareRoot()
            }
            let phase = rng.unit()*32
            var uv = V2(Float(i%n),Float(i/n))
            let steps = 7 + Int(9*rng.unit())
            var prior: UInt32?
            var delay: Float = 0
            for k in 0...steps {
                var normal = p.normal, center = p.position
                var speed: Float = 1
                if k != 0 {
                    uv -= flow*0.63
                    guard uv.min() >= 1, uv.max() < Float(n-2) else { break }
                    let x = Int(uv.x), y = Int(uv.y), a = y*n+x
                    let u = uv.x-Float(x), v = uv.y-Float(y)
                    let b = a+1, c = a+n, d = c+1
                    guard max(lookup[a],lookup[b],lookup[c],lookup[d]) != UInt32.max else { break }
                    let q0 = water[a]+(water[b]-water[a])*u
                    let q1 = water[c]+(water[d]-water[c])*u
                    let q = q0+(q1-q0)*v
                    guard q.x > 0.00046 else { break }
                    let velocity = V2(q.y,q.z)/q.x
                    speed = (velocity*velocity).sum().squareRoot()
                    guard speed > 0.058, (flow*velocity).sum() > -0.015 else { break }
                    let next = flow*0.34+velocity*(0.66/speed)
                    flow = next/(next*next).sum().squareRoot()
                    let ax = mesh.vertices[Int(lookup[a])], bx = mesh.vertices[Int(lookup[b])]
                    let cx = mesh.vertices[Int(lookup[c])], dx = mesh.vertices[Int(lookup[d])]
                    center = mix(mix(ax.position,bx.position,u),mix(cx.position,dx.position,u),v)
                    normal = normalized(mix(mix(ax.normal,bx.normal,u),mix(cx.normal,dx.normal,u),v))
                    if let prior, abs(mesh.vertices[Int(prior)].position.y-center.y) > 0.102 { break }
                    delay += 0.63*bed.cell/max(0.12,speed)
                }
                let move = bed.across*flow.x+bed.forward*flow.y
                let axis = normalized(cross(normal,V3(move.x,0,move.y)))
                let drop = 1-softwareSmooth(0.12,1,Float(k)/Float(steps))
                let pulse = softwareNoise(V2(phase,4.71*(clock+delay)),mask:4095)
                let strength = saturate(0.17+0.25*speed+1.26*(1-normal.y))
                let ribbon = width*drop*(0.47+1.14*pulse)
                let alpha = (0.38+0.60*pulse)*strength*amount*drop*visibility
                let first = UInt32(mesh.vertices.count)
                let eddy = softwareNoise(V2(phase+48,11.86*(clock+delay)),mask:4095)-0.5
                center += normal*0.0037+axis*(ribbon*eddy*0.74)
                mesh.vertices.append(Vertex(position:center,normal:normal,uv:V2(alpha,0.94)))
                mesh.vertices.append(Vertex(position:center+axis*ribbon,normal:normal,uv:V2(0,0.89)))
                mesh.vertices.append(Vertex(position:center-axis*ribbon,normal:normal,uv:V2(0,0.89)))
                if let last = prior {
                    mesh.quad(last,last+1,first+1,first)
                    mesh.quad(last,last+2,first+2,first)
                }
                if k == 0 {
                    let direction = normalized(spill.velocity)
                    let tip = spill.position+direction*min(0.08,width+0.02)
                    mesh.vertices.append(Vertex(position:tip,normal:normal,uv:V2(0,0.95)))
                    mesh.triangle(first,first+1,first+3)
                    mesh.triangle(first,first+2,first+3)
                }
                prior = first
            }
            if let prior { mesh.vertices[Int(prior)].uv.x = 0 }
        }
    }

    /// Pin the spreading foot of each plume to the displaced ocean. A
    /// second impact on a shelf instead starts at the actual wet triangle.
    func impactDraw(on ocean: OceanSurface, camera: Camera) -> Draw? {
        guard !impacts.isEmpty else { return nil }
        let offset = V2(bed.wave.center-SIMD2(ocean.origin.x,ocean.origin.z))
        var mesh = MeshBuilder(vertices:impacts.count*18,triangles:impacts.count*16)
        let gain = fade
        for hit in impacts {
            var rng = SceneryRandom(hit.seed &* 0x578987cb)
            let age = Float(tick-hit.tick)/60
            let visibility = gain*(1-softwareSmooth(0.067,0.209,age))
            let angle = rng.unit()*2*Float.pi
            let heading = V3(sinf(angle),0,cosf(angle))
            let response = hit.surface.waterResponse
            let energy: Float = hit.water ? 1 : response.breakage
            let width: Float = hit.water ? 1 : response.spread
            let lift = hit.speed*energy*(0.105+0.295*rng.unit())
            let spread = hit.speed*width*(0.09+0.43*rng.unit())
            let carry = V3(hit.velocity.x,0,hit.velocity.z)*0.38
            let velocity = carry+heading*spread
            func drift(from start: V3, by d: V3) -> V3 {
                guard hit.water, let contact = ocean.contact else { return d }
                return d*contact.openFraction(from:offset+V2(start.x,start.z),motion:V2(d.x,d.z))
            }
            var p = hit.point+drift(from:hit.point,by:velocity*age)
            if hit.water {
                guard let y = ocean.renderedHeight(at:V2(p.x,p.z)+offset) else { continue }
                p.y = y
            }
            let base = p.y
            let rise = age*(lift-0.5*bed.gravity*age)
            p.y += max(-0.028,rise)
            let size = hit.radius*(0.49+0.92*rng.unit())
            let flying = velocity+V3(0,lift-bed.gravity*age,0)
            if hit.water {
                let side = V3(heading.z,0,-heading.x)
                let up = V3(0,1,0)
                let span = size*(2.36+1.14*rng.unit())
                let height = size*(1.04+1.27*rng.unit())
                let crown = visibility*min(0.46,hit.radius*hit.speed*2.1)
                // Both sections reach below the surface as the air rolls
                // outwards. Only the fine spray detaches from the wave.
                let center = p+up*(0.19*height)
                for axis in [side,heading] {
                    let left = drift(from:center,by:-axis*span)
                    let right = drift(from:center,by:axis*span)
                    let lean: Float = axis == heading ? 0.32*height/span : 0
                    let k = UInt32(mesh.vertices.count)
                    mesh.vertices.append(Vertex(position:center,normal:up,uv:V2(crown,0.89)))
                    for j:UInt32 in 0..<8 {
                        let a = 0.78539816*Float(j)
                        let y = sinf(a), x = cosf(a)+lean*y
                        let radius = y < 0 ? height+max(0,rise) : height
                        let wing = center+(x < 0 ? left : right)*min(1,abs(x))+up*(radius*y)
                        mesh.vertices.append(Vertex(position:wing,normal:up,uv:V2(0,0.89)))
                        mesh.triangle(k,k+1+j,k+1+(j+1)%8)
                    }
                }
            } else {
                let foam = visibility*energy*(0.07+0.16*rng.unit())*min(1,hit.speed*0.37)
                BreakerSpray.bead(p,flying,size*0.57,foam,&mesh,above:base-size)
            }
            if let spray = ocean.settings.spray, spray > 0, rng.unit() < 0.38 {
                var tip = p+drift(from:p,by:heading*age*(0.36*hit.speed*width))
                tip.y += lift*0.38*age
                let amount = 0.47*visibility*energy*sqrtf(spray)
                BreakerSpray.bead(tip,flying,0.003+0.005*rng.unit(),amount,&mesh,above:base)
            }
        }
        guard !mesh.indices.isEmpty else { return nil }
        return Draw(mesh:mesh.build(),material:Self.whitewater,offset:V3(bed.origin-camera.position))
    }

    /// A sample represents a short length of a stream. Its visible width
    /// derives from mass flux and speed. Join consecutive samples from the
    /// same wet edge only while their separation supports a continuous jet.
    private func cascades() -> Mesh? {
        guard !falls.isEmpty else { return nil }
        let n = water.count
        var last = [Int32](repeating:-1,count:2*n)
        var ring = [UInt32](repeating:0,count:falls.count)
        var mesh = MeshBuilder(vertices:falls.count*3,triangles:falls.count*4)
        let dx = bed.cell
        let sheet = bed.membranes(falls,into:&mesh)
        for (j,f) in falls.enumerated() {
            let p = f.position
            if f.form == .drop {
                let radius = min(0.009,0.64*f.radius(cellWidth:dx))
                BreakerSpray.bead(p,f.velocity,radius,0.12+0.26*f.air,&mesh,above:BreakerBed.void)
                continue
            }
            if f.depth < 0.0007 { continue }
            let source = bed.xz(f.cell)
            let t = Float(f.tick)/60
            let age = Float(tick-f.tick)/60
            let turbulence = softwareNoise(source*6.37+V2(-0.76,0.39)*t,mask:4095)
            let eddy = softwareNoise(source*14.6+V2(-0.41,-2.62)*t,mask:4095)
            let fine = softwareNoise(source*23.1+V2(1.67,-6.24)*t,mask:4095)
            var rng = SceneryRandom(UInt32(f.cell) &* 0xc5e78293)
            let weight = 0.32*turbulence+0.20*eddy+0.19*fine+0.29*rng.unit()
            let trickle = f.form == .trickle
            let factor = trickle ? 1.0 : 0.103+1.16*softwareSmooth(0.393,0.644,weight)
            let discharge = (f.depth-sheet[j])*factor
            if discharge < 0.0008 { continue }
            let key = f.cell+(trickle ? n : 0)
            let prior = Int(last[key])
            let axis = normalized(f.velocity)
            let speed = length(f.velocity)
            let area = discharge*dx*dx*60/max(0.68,speed)
            let pulse = softwareNoise(source*17.1 + V2(-11.3,16.7)*t,mask:4095)
            let stretch = softwareSmooth(0.07,0.31,age)
            // Variations in the release rate travel with the stream and
            // neck down as gravity stretches it between adjacent parcels.
            let cap = softwareNoise(source*10.6 + V2(9.4,-14.6)*t,mask:4095)
            let fold = cap*0.61+pulse*0.39
            let corrugation = softwareSmooth(0.237,0.777,fold)
            let neck = 1+(0.36+0.64*stretch)*(corrugation-0.5)*1.30
            let radius = min(0.057,0.0018+sqrtf(area/Float.pi))*neck*(trickle ? 1.13 : 0.34+0.71*fine+0.64*pulse)
            let foam = min(0.95,0.37+f.air*0.42+0.34*age+0.21*fine)
            let opacity: Float
            if trickle {
                // Resolve the optical path through the thin stream in metres.
                // The same flow rate can occupy very different bed-cell areas.
                let thickness = 1-expf(-radius*(42+31*f.air))
                let flow = softwareSmooth(0.00012,0.00086,discharge*dx*dx*60)
                opacity = thickness*(0.23+0.72*flow)*(0.39+1.12*pulse)
            } else {
                let density = softwareSmooth(0.001,0.021,discharge)
                opacity = (0.09+0.70*weight)*density*min(1,0.29+factor)*(0.55+1.12*corrugation)
            }
            guard opacity > 0.014 else { continue }
            let connect = prior >= 0 && f.follows(falls[prior])
            var tangent = normalized(cross(axis,abs(axis.z)>0.95 ? V3(1,0,0) : V3(0,0,1)))
            // Transport the radial axes along the stream to avoid twisting
            // the translucent edges when the release direction changes.
            if connect {
                let old = mesh.vertices[Int(ring[prior])+1].normal
                let projected = old-axis*dot(axis,old)
                if dot(projected,projected) > 0.0001 { tangent = normalized(projected) }
            }
            let normal = cross(axis,tangent)
            let k = UInt32(mesh.vertices.count)
            ring[j] = k
            last[key] = Int32(j)
            let direction = normalized(tangent*0.54 + normal*0.88 - axis*0.16)
            mesh.vertices.append(Vertex(position:p,normal:direction,uv:V2(opacity*(0.79+0.21*softwareSmooth(0,0.036,age)),foam)))
            let rim = V2(0,foam)
            for i:UInt32 in 0..<4 {
                let norm = i == 0 ? tangent : i == 1 ? normal : i == 2 ? -tangent : -normal
                mesh.vertices.append(Vertex(position:p+norm*radius,normal:norm,uv:rim))
                if connect {
                    let r = ring[prior]
                    mesh.quad(k,k+1+i,r+1+i,r)
                }
            }
            if tick == f.tick {
                let up = V3(0,1,0)
                let lip = bed.point(f.cell,above:min(0.114,water[f.cell].x)+0.008)
                let along = normalized(V3(p.x-lip.x,0,p.z-lip.z))
                // Curl each radial section back over the lip. Keep the
                // centreline inside the silhouette even on a steep outlet.
                let shoulder = mix(lip,p,0.44)+up*min(0.024,0.004+0.32*radius)
                let end = lip-along*max(0.92*bed.cell,radius*1.26)
                let bend = UInt32(mesh.vertices.count)
                mesh.vertices.append(Vertex(position:shoulder,normal:up,uv:V2(0.60*opacity,foam)))
                mesh.vertices.append(Vertex(position:end,normal:up,uv:rim))
                for j:UInt32 in 0..<4 {
                    let r = k+1+j
                    let line = mesh.vertices[Int(r)].normal
                    let d = line - (along+axis)*(dot(line,along)/max(0.4,1+dot(axis,along)))
                    let offset = d*radius*0.66
                    let h = UInt32(mesh.vertices.count)
                    mesh.vertices.append(Vertex(position:shoulder+offset,normal:line,uv:rim))
                    mesh.quad(k,r,h,bend)
                    mesh.triangle(bend,h,bend+1)
                }
            }
            if !connect {
                if prior >= 0 { mesh.vertices[Int(ring[prior])].uv.x = 0 }
                let end = p+axis*min(0.087,0.012+0.37*radius+0.74*speed/60)
                mesh.vertices.append(Vertex(position:end,normal:axis,uv:rim))
                for i:UInt32 in 0..<4 { mesh.triangle(k,k+i+1,UInt32(mesh.vertices.count)-1) }
            }
        }
        for end in last where end >= 0 && falls[Int(end)].tick < tick {
            mesh.vertices[Int(ring[Int(end)])].uv.x = 0
        }
        let gain = fade
        if gain < 1 { for i in mesh.vertices.indices { mesh.vertices[i].uv.x *= gain } }
        return mesh.indices.isEmpty ? nil : mesh.build()
    }
}
