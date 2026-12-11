import Foundation
import Meridian

// Native, deterministic finish for the authored charts in Mara's control GLB.
// UV coordinates stay fixed across the skin, oil, normal and expression maps.
typealias Pixel = SIMD3<Float>
let tau: Float = 2 * .pi

func unit(_ x: Float) -> Float { min(1, max(0, x)) }
func fade(_ a: Float, _ b: Float, _ x: Float) -> Float {
    let t = unit((x-a)/(b-a))
    return t*t*(3-2*t)
}
func byte(_ x: Float) -> UInt8 { UInt8((unit(x) * 255).rounded()) }
func hash(_ x: Int, _ y: Int, _ seed: UInt32) -> UInt32 {
    var n = UInt32(truncatingIfNeeded: x) &* 0x9e3779b1 ^ UInt32(truncatingIfNeeded: y) &* 0x27d4eb2d ^ seed
    n = (n ^ (n >> 16)) &* 0x7feb352d
    n = (n ^ (n >> 15)) &* 0x846ca68b
    return n ^ (n >> 16)
}
func field(_ u: Float, _ v: Float, _ columns: Int, _ rows: Int, _ seed: UInt32) -> Float {
    let x = (u-floorf(u))*Float(columns), y = (v-floorf(v))*Float(rows)
    let a = Int(x) % columns, b = Int(y) % rows, c = (a+1) % columns, d = (b+1) % rows
    let tx = fade(0,1,x-floorf(x)), ty = fade(0,1,y-floorf(y))
    func value(_ i: Int, _ j: Int) -> Float { Float(hash(i,j,seed) & 65535) / 32767.5 - 1 }
    let low = value(a,b)*(1-tx) + value(c,b)*tx
    let high = value(a,d)*(1-tx) + value(c,d)*tx
    return low + ty*(high-low)
}

struct Chart {
    let side: Int
    let samples: [SIMD4<Float>]
    init(_ file: GLBRefinement, _ i: Int) throws {
        let base = try Texture2D(data: file.image(at: i), sRGB: false).levels[0]
        precondition(base.width == base.height)
        side = base.width
        samples = base.pixels
    }
    func read(_ u: Float, _ v: Float) -> Pixel {
        let x = (1+u)*Float(side)-0.5, y = (1+v)*Float(side)-0.5
        let i = Int(x)%side, j = Int(y)%side
        let i1 = (i+1)%side, j1 = (j+1)%side
        let tx = x-floorf(x), ty = y-floorf(y)
        let a = samples[j*side+i]*(1-tx) + samples[j*side+i1]*tx
        let b = samples[j1*side+i]*(1-tx) + samples[j1*side+i1]*tx
        let p = a + (b-a)*ty
        return Pixel(p.x,p.y,p.z)
    }
}

struct Surface {
    var color: Pixel
    var normal: Pixel
    var orm: Pixel
    mutating func slope(_ x: Float, _ y: Float, gain: Float) {
        let q = (normal * 2 - 1) * Pixel(gain,gain,1) + Pixel(x,y,0)
        normal = q * (0.5 / sqrtf(max(1e-8,(q*q).sum()))) + 0.5
    }
}

struct Charts {
    let color, normal, orm: Chart
    init(_ file: GLBRefinement, _ i: Int) throws {
        color = try Chart(file,i)
        normal = try Chart(file,i+1)
        orm = try Chart(file,i+2)
    }
    func read(_ u: Float, _ v: Float) -> Surface {
        Surface(color: color.read(u,v), normal: normal.read(u,v), orm: orm.read(u,v))
    }
}

// One irregular follicle per selected cell. The radial derivative is
// evaluated analytically so the pigment, rim and depression coincide.
func follicle(_ u: Float, _ v: Float, _ cells: Int, _ salt: UInt32) -> Pixel {
    let x = u*Float(cells), y = v*Float(cells)
    let ix = Int(x), iy = Int(y), h = hash(ix,iy,salt)
    let dx = x - Float(ix) - 0.235 - 0.53 * Float(h & 255)/255
    let dy = y - Float(iy) - 0.235 - 0.53 * Float((h >> 8) & 255)/255
    let r = 0.115 + 0.117 * Float((h >> 16) & 255)/255
    let a = dx/r, b = 0.94*dy/r, d = a*a+b*b
    guard d < 1 else { return .zero }
    let strength = Float(h >> 24) / 255
    let value = (1-d)*(1-d)*strength
    return Pixel(a * value, b * value, value)
}

func skin(_ map: Charts, u: Float, v: Float) -> Surface {
    var p = map.read(u,v)
    let x = abs(u-0.5)
    let center = (1-fade(0.18,0.254,x))*fade(0.19,0.31,v)*(1-fade(0.625,0.7,v))
    guard center > 0 else { return p }
    let dx = (x-0.09)/0.067, dy = (v-0.405)/0.034
    let lid = 1-fade(0.45,1.48,dx*dx+dy*dy)
    let lips = (1-fade(0.033,0.068,x))*(1-fade(0.016,0.049,abs(v-0.575)))
    let cheek = fade(0.412,0.46,v)*(1-fade(0.50,0.558,v))*(1-fade(0.135,0.214,x))
    let nose = (1-fade(0.021,0.067,x))*fade(0.347,0.438,v)*(1-fade(0.492,0.535,v))
    let tissue = center*(1-0.82*lid)*(1-0.93*lips)
    let broad = field(u,v,36,38,760)
    let patch = field(u+0.006*broad,v,103,113,263)
    let fine = field(u,v,532,398,844)
    let grain = field(u,v,2095,2011,521)
    let f = follicle(u,v,805,681) + 0.64*follicle(u,v,588,184)
    let t = tissue*(0.74+0.21*patch+0.30*cheek+0.28*nose)
    let pigment = center*(0.010*broad+0.007*patch+0.004*fine+0.005*grain)
    let flush = tissue*(0.34*cheek+0.21*nose+0.14)*max(0,0.38*broad+0.62*patch+0.18*fine)
    p.color += Pixel(repeating: pigment) + Pixel(0.018,-0.007,-0.004)*flush
    p.color -= t*f.z*Pixel(0.032,0.036,0.031)
    // A sparse, asymmetric band across the cheekbones and bridge.
    let zone = (0.33*center+0.67*cheek)*(1-lid)*(1-lips)
    let spots = follicle(u+0.003*patch,v,103,852).z + 0.72*follicle(u,v,182,913).z
    let flecks = fade(0.12,0.6,spots)*zone*(0.66 + 0.34*broad)
    p.color -= Pixel(0.085,0.102,0.086)*flecks
    let gloss = cheek*patch + 0.8*nose*broad
    p.orm.x -= 0.042*t*f.z
    p.orm.y += 0.057*t*f.z + tissue*(0.027*patch + 0.014*fine) - 0.021*gloss
    p.orm.z *= 1 + 0.085*tissue*fine - 0.18*f.z
    let micro = 0.40*t
    p.slope(-micro*f.x + 0.009*grain, micro*f.y + 0.007*fine, gain: 1-0.17*tissue)
    return p
}

func textile(_ map: Charts, u: Float, v: Float, knit: Bool) -> Surface {
    var p = map.read(u,v)
    let drift = field(u,v,12,14,71)
    let lint = field(u,v,1376,1582,82)
    let warp = field(u,v,880,42,120)
    let weft = field(u,v,45,872,322)
    if knit {
        // A wale is a pair of leaning legs. The two strands curve over
        // each other and tuck beneath the course above.
        let x = u*36 + 0.034*drift, y = v*48 + 0.048*field(u,v,10,9,720)
        let a = tau*x, side = sinf(a)
        let bend = sqrtf(0.04 + side*side)
        let phase = tau*(y - 0.37*bend)
        let leg = cosf(2*a - 0.92*sinf(phase))
        let strand = sinf(4*phase + 4*a + warp)
        let yarn = 0.58*leg + 0.29*cosf(phase) + 0.13*strand
        let fuzz = 0.011*lint + 0.009*warp + 0.006*weft
        p.color *= 1 + 0.122*yarn + 0.077*lint + 0.058*warp
        p.color += Pixel(1.22,0.76,0.61)*fuzz
        p.slope(0.088*sinf(2*a-0.92*sinf(phase))+0.041*strand+0.027*lint,
                -0.084*sinf(phase)-0.046*strand+0.022*weft, gain: 0.73)
        p.orm.x += 0.055*yarn
        p.orm.y += 0.038*lint + 0.018*warp - 0.02*leg
    } else {
        let x = u*204 + drift*0.062, y = v*216 + 0.064*field(u,v,7,9,746)
        let over = fade(-0.26,0.31,cosf(tau*(x-y)/3))
        let yarn = over*warp + (1-over)*weft
        let spun = over*sinf(tau*(3*x-y)) + (1-over)*sinf(tau*(x+3*y))
        let wax = field(u,v,51,48,253) + 0.47*field(u,v,173,177,493)
        p.color *= 1 + 0.026*spun + 0.031*yarn + 0.022*lint + 0.022*wax
        p.slope(over*0.043*spun + 0.027*warp, -(1-over)*0.043*spun + 0.027*weft, gain: 0.98)
        p.orm.y += 0.039*wax + 0.031*lint + 0.018*spun
    }
    return p
}

// The corneal shader expects a frontal 30 mm disk. Keep the live lens
// responsible for refraction and glints; pigment carries no painted light.
func iris(_ source: Chart, u: Float, v: Float) -> Pixel {
    let x = (u-0.5)*30, y = (v-0.5)*30, r = hypotf(x,y)
    let angle = atan2f(y,x)/tau + 0.5
    let outer = source.read(u,v)
    let cloud = field(u,v,17,19,33)
    let threads = field(u,v,196,188,623)
    let flush = fade(6.2,12.8,r)
    let vessel = angle*73 + 0.125*cloud + 0.32*field(u,v,9,10,235)
    let line = powf(max(0,cosf(vessel*tau)),48)*fade(-0.1,0.65,field(u,v,24,24,410))
    var white = outer * Pixel(1.04,1.036,1.041)
    white += Pixel(0.007,0.003,0.005)*threads + Pixel(0.015,0.004,0.002)*cloud
    white -= Pixel(0.006,0.063,0.054)*(line*flush)
    guard r < 6.8 else { return white }
    let d = r/6.15
    let spiral = field(angle,d,54,5,797)
    let vesselAngle = angle + 0.0023*spiral + 0.0021*sinf(11*d)
    let crypt = field(vesselAngle,d,82,7,531)
    let streak = field(vesselAngle+0.0009*crypt,d,255,7,502)
    let strand = field(vesselAngle+0.00045*streak,d,667,13,101)
    let furrow = sinf(d*138 + 2.3*spiral + 0.84*streak)
    let amber = 1 - fade(0.385,0.65,d+crypt*0.081+streak*0.055+spiral*0.069)
    let pit = fade(0.18,0.83,crypt+spiral*0.4-0.2*streak)*fade(0.31,0.45,d)*(1-fade(0.68,0.89,d))
    let ring = fade(0.818,0.988,d+0.022*crypt)
    let flecks = fade(0.36,0.78,field(angle,d,134,16,197))*(1-ring)*(1-amber)
    let fibers = 1+0.255*streak+0.168*strand+0.147*crypt+0.135*spiral
    var body = Pixel(0.25,0.316,0.299)*(1-amber) + Pixel(0.367,0.294,0.213)*amber
    body *= fibers - 0.34*pit - 0.077*furrow*fade(0.57,0.78,d)
    body += Pixel(0.119,0.069,0.019)*flecks
    body = body*(1-ring) + Pixel(0.109,0.132,0.133)*(ring*(1+0.09*strand))
    let pupil = fade(0.37,0.40,d + 0.0055*strand + 0.009*spiral)
    body = Pixel(0.031,0.038,0.042)*(1-pupil) + body*pupil
    let lid = 1 - 0.245*fade(0.32,5.53,-y+0.022*x*x)
    let rim = fade(5.9,6.56,r+0.055*spiral)
    return body*lid*(1-rim) + white*rim
}

// Fine leather grain. Adjacent cells meet at a shallow groove. Its
// derivative supplies the slope, so the recessed line also catches light.
func hide(_ map: Charts, u: Float, v: Float) -> Surface {
    var p = map.read(u,v)
    let x = 181*u + 0.31*field(u,v,61,48,610)
    let y = 236*v + 0.29*field(u,v,43,77,631)
    let ix = Int(floorf(x)), iy = Int(floorf(y))
    var a = V2.zero, b = V2.zero
    var near: Float = 4, next: Float = 4
    for j in iy-1...iy+1 {
        for i in ix-1...ix+1 {
            let h = hash((i+181)%181,(j+236)%236,247)
            let dx = x - Float(i) - (0.12 + 0.76*Float(h&255)/255)
            let dy = y - Float(j) - (0.12 + 0.76*Float(h>>8&255)/255)
            let q = dx*dx + dy*dy
            if q < near {
                next = near; b = a
                near = q; a = V2(dx,dy)
            } else if q < next {
                next = q; b = V2(dx,dy)
            }
        }
    }
    let gap = min(1,(next-near)/0.24)
    let groove = 1-gap*gap*(3-2*gap)
    let slope = (a-b)*(0.37*gap*(1-gap))
    let pore = follicle(u,v,474,973)
    let wear = field(u,v,87,99,529)
    let polish = field(u,v,221,170,129)
    p.color *= 1 + 0.032*wear + 0.024*polish - 0.079*groove - 0.14*pore.z
    p.slope(slope.x-0.27*pore.x, -slope.y+0.27*pore.y, gain:0.80)
    p.orm.x -= 0.064*groove + 0.073*pore.z
    p.orm.y += 0.057*groove - 0.035*wear + 0.03*polish + 0.048*pore.z
    return p
}

func brass(_ map: Charts, u: Float, v: Float) -> Surface {
    var p = map.read(u,v)
    let brushed = field(u,v,19,739,318)
    let scratch = field(u,v+0.003*field(u,v,13,28,37),8,492,985)
    let tarnish = fade(0.31,0.86,field(u,v,39,43,7)+0.32*field(u,v,156,171,955))
    p.color *= 1 + 0.04*brushed + 0.022*scratch
    p.color -= Pixel(0.12,0.061,0.027)*tarnish
    p.slope(0.012*field(u,v,112,59,31),0.037*brushed + 0.026*scratch,gain:0.91)
    p.orm.y += 0.04*brushed + 0.09*tarnish
    p.orm.z -= 0.28*tarnish
    return p
}

func bake(size: Int, channels: Int, sample: (Float,Float) -> Surface) -> [Data] {
    var buffers = Array(repeating: [UInt8](), count: channels)
    for i in buffers.indices { buffers[i].reserveCapacity(size*size*3) }
    func put(_ i: Int, _ c: Pixel) {
        buffers[i].append(byte(c.x))
        buffers[i].append(byte(c.y))
        buffers[i].append(byte(c.z))
    }
    for y in 0..<size {
        let v = (Float(y)+0.5)/Float(size)
        for x in 0..<size {
            let p = sample((Float(x)+0.5)/Float(size),v)
            put(0,p.color)
            if channels == 3 { put(1,p.normal); put(2,p.orm) }
        }
    }
    return buffers.map { HDRFrame.png(width:size,height:size,rgb:$0,compress:true) }
}

@main enum Finish {
    static func main() throws {
        let args = CommandLine.arguments
        let mapsOnly = args.count == 4 && args[2] == "--maps"
        guard mapsOnly || args.count == 3 else {
            print("usage: finish-mara source.glb output.glb | finish-mara source.glb --maps new-folder")
            exit(2)
        }
        let src = URL(fileURLWithPath: args[1])
        let output = URL(fileURLWithPath: args.last!)
        guard !FileManager.default.fileExists(atPath: output.path) else {
            print("Choose a new output path")
            exit(2)
        }
        let surface = try GLBRefinement(data: Data(contentsOf: src, options: .mappedIfSafe))
        let parts: Set<Int> = [0,2,3,4,5,20,21,24,25,26,35,39]
        let plan = try surface.estimate(parts: parts, triangleBudget: 1_100_000)
        guard plan.originalTriangles == 410628 && plan.morphTargets == 14 else {
            print("Expected the unrefined Mara control asset")
            exit(2)
        }
        var images = [Int:Data]()
        for i in [0,4,7,10,13] {
            let map = try Charts(surface,i)
            let pixels = i == 0 ? 4096 : (i == 10 ? 1024 : 2048)
            let result = bake(size: pixels, channels: 3) { u,v in
                switch i {
                case 0: skin(map, u:u, v:v)
                case 10: brass(map, u:u, v:v)
                case 13: hide(map, u:u, v:v)
                default: textile(map, u:u, v:v, knit:i == 7)
                }
            }
            for k in result.indices { images[i+k] = result[k] }
            print("Baked image set \(i) at \(pixels) × \(pixels)")
        }
        let eye = try Chart(surface,3)
        images[3] = bake(size: 2048, channels: 1) { u,v in
            Surface(color: iris(eye,u:u,v:v), normal: .zero, orm: .zero)
        }[0]
        if mapsOnly {
            try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
            for i in images.keys.sorted() {
                try images[i]!.write(to: output.appendingPathComponent("\(i).png"), options: .withoutOverwriting)
            }
            print("Wrote \(images.count) PNGs named by GLB image index")
            return
        }
        let data = try surface.generate(parts: parts, triangleBudget: 1_100_000, images: images)
        try data.write(to: output, options: .withoutOverwriting)
        print("\(plan.triangles) triangles, \(data.count) bytes")
    }
}
