import Foundation

/// The contact atlas is in texel space. Keep the actual wave/solid cuts
/// in quarter-metre bins, independent of the order of parallel mesh surveys.
struct ContactCuts {
    private static let bins = OceanContact.side/2
    private struct Link {
        let start, edge: V2
        let bias: Float
        let next: Int32
    }
    private static let empty = [Int32](repeating:-1,count:bins*bins)
    private var first = empty
    private var links = [Link]()

    @inline(__always) private func bin(_ coord: Float) -> Int {
        min(Self.bins-1,max(0,Int(coord*0.5)))
    }

    mutating func add(_ a: V2, _ b: V2) {
        let d = b-a
        let length = (d*d).sum().squareRoot()
        guard length > 0.0001 else { return }
        let x0 = bin(min(a.x,b.x)), x1 = bin(max(a.x,b.x))
        let y0 = bin(min(a.y,b.y)), y1 = bin(max(a.y,b.y))
        for j in y0...y1 {
            for i in x0...x1 {
                let k = j*Self.bins+i
                // Keep contacts on the emitting face. The bias is half
                // a millimetre, smaller than even a thin sheet of metal.
                let link = Link(start:a,edge:d,bias:0.004*length,next:first[k])
                first[k] = Int32(links.count)
                links.append(link)
            }
        }
    }

    @inline(__always) func blocks(_ p: V2, _ q: V2) -> Bool {
        openFraction(p,q,anyHit:true) == 0
    }

    /// Limit a moving foam footprint at the nearest crossed face. Pressure
    /// visibility only needs the first hit and may originate on that face.
    @inline(__always) func openFraction(_ p: V2, _ q: V2, anyHit: Bool = false) -> Float {
        let d = q-p
        var fraction: Float = 1
        let x0 = bin(min(p.x,q.x)), x1 = bin(max(p.x,q.x))
        let y0 = bin(min(p.y,q.y)), y1 = bin(max(p.y,q.y))
        for j in y0...y1 {
            for i in x0...x1 {
                var id = first[j*Self.bins+i]
                while id >= 0 {
                    let l = links[Int(id)], e = l.edge
                    id = l.next
                    let v = p-l.start
                    let a = v.x*e.y-v.y*e.x
                    let b = a + d.x*e.y-d.y*e.x
                    if a*b >= 0 || (anyHit && abs(a) <= l.bias) { continue }
                    let left = v.x*d.y-v.y*d.x
                    let right = left - e.x*d.y+e.y*d.x
                    if left*right <= 0 {
                        if anyHit { return 0 }
                        fraction = min(fraction,max(0,abs(a)-l.bias)/abs(a-b))
                    }
                }
            }
        }
        return fraction
    }

    /// Only cuts inside the sampling quad can separate a point from
    /// one of its four texel centres. Each quad lies in one spatial bin.
    func coverage(_ p: V2, x: Int, y: Int) -> V4 {
        var id = first[(y/2)*Self.bins+x/2]
        var allowed = V4(repeating:1)
        if id < 0 { return allowed }
        let dx = V4(0,1,0,1) + (Float(x)-p.x)
        let dy = V4(0,0,1,1) + (Float(y)-p.y)
        while id >= 0 {
            let l = links[Int(id)], e = l.edge
            id = l.next
            let v = p-l.start
            let a = v.x*e.y-v.y*e.x
            if abs(a) <= l.bias { continue }
            let b = a + dx*e.y-dy*e.x
            let left = v.x*dy-v.y*dx
            let right = left - e.x*dy+e.y*dx
            let crossed = (b*a .< 0) .& (left*right .<= 0)
            allowed.replace(with:V4.zero,where:crossed)
        }
        return allowed
    }

    /// The first square is the ordinary contact image. One record per
    /// 2×2 bin follows it, then the short list of segments in each bin.
    /// Bin-relative coordinates retain sub-millimetre precision in RGBA16F.
    func packed(over texture: Texture2D) -> Texture2D {
        guard !links.isEmpty else { return texture }
        let side = OceanContact.side
        let table = side*side
        var pixels = texture.levels[0].pixels
        pixels.reserveCapacity(table+first.count+links.count+side)
        pixels.append(contentsOf:repeatElement(.zero,count:first.count))
        for bin in first.indices where first[bin] >= 0 {
            let origin = V2(Float(bin%Self.bins)*2,Float(bin/Self.bins)*2)
            let start = pixels.count
            var id = first[bin]
            // Bound work per fragment, even on overlapping meshes.
            // An incomplete bin cannot prove even the nearest texel
            // is on this side of a face. Suppress that bin's contact.
            while id >= 0 && pixels.count-start < 64 && pixels.count < side*2048 {
                let link = links[Int(id)]
                let point = link.start-origin
                pixels.append(V4(point.x,point.y,link.edge.x,link.edge.y))
                id = link.next
            }
            pixels[table+bin] = V4(Float(start%side),Float(start/side),Float(pixels.count-start),id < 0 ? 0 : 1)
        }
        let rows = (pixels.count+side-1)/side
        pixels.append(contentsOf:repeatElement(.zero,count:rows*side-pixels.count))
        return Texture2D(singleLevel:.init(validatedWidth:side,height:rows,pixels:pixels))
    }
}

/// Keep the original chart for inspection and CPU sampling. Metal and
/// GL can read the geometry from the same binding as the contact image.
struct ShoreChart: Sendable {
    let data, atlas: Texture2D
    let cuts: ContactCuts?

    init(_ data: Texture2D, cuts: ContactCuts? = nil) {
        self.data = data
        self.cuts = cuts
        atlas = cuts?.packed(over:data) ?? data
    }
}

// The four bilinear taps can straddle a thin face. Keep ordinary
// filtering in open water and test only the segments in the local 2×2
// bin at a crossing. This mirrors ContactCuts.coverage.
@_spi(MeridianShaders) public let meridianContactFilter = """
float2 texel = uv*float(side)-0.5f;
if (texel.x < 0.0f || texel.y < 0.0f || texel.x >= float(side-1) || texel.y >= float(side-1)) return raw;
int x = int(texel.x), y = int(texel.y);
int slot = (y/2)*(side/2)+x/2;
float4 span = SHORE_FETCH(slot%side,side+slot/side);
if (span.w > 0.0f) return float4(0);
if (span.z == 0.0f) return raw;
float2 fxy = fract(texel);
float4 dx = float4(0,1,0,1)-fxy.x, dy = float4(0,0,1,1)-fxy.y;
float2 inBin = texel-float2(float(2*(x/2)),float(2*(y/2)));
float4 allowed = float4(1);
int start = int(span.x)+side*int(span.y);
for (int i = 0; i < int(span.z); ++i) {
    int id = start+i;
    float4 line = SHORE_FETCH(id%side,id/side);
    float2 e = line.zw, v = inBin-line.xy;
    float a = v.x*e.y-v.y*e.x;
    if (abs(a) <= 0.004f*length(e)) continue;
    float4 b = a+dx*e.y-dy*e.x;
    float4 left = v.x*dy-v.y*dx, right = left-e.x*dy+e.y*dx;
    allowed *= max(step(float4(0),b*a),float4(1)-step(left*right,float4(0)));
}
if (dot(allowed,float4(1)) == 4.0f) return raw;
float4 weights = (float4(1)-abs(dx))*(float4(1)-abs(dy))*allowed;
float total = dot(weights,float4(1));
if (total < 1e-6f) return float4(0);
return (SHORE_FETCH(x,y)*weights.x+SHORE_FETCH(x+1,y)*weights.y+
        SHORE_FETCH(x,y+1)*weights.z+SHORE_FETCH(x+1,y+1)*weights.w)/total;
"""
