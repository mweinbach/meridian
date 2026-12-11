import Foundation

extension WaveField {
    /// At a fixed heading the phase offset within each ring never
    /// changes. Factor the translated origin and time out of sin(k·x + t)
    /// and update four neighbouring vertices with one SIMD operation.
    struct RingPlan: Sendable {
        private struct Band: Sendable {
            let index: Int
            let k: V2
            let amplitude, sharp, curl: Float
        }
        private struct Phase: Sendable {
            let s, c: V4
        }
        private let rows: [[Band]]
        private let phases: [Phase]
        let slices: Int

        init(_ field: WaveField, grid: [Vertex], slices: Int) {
            self.slices = slices
            var phase = [Phase](), rows = [[Band]]()
            phase.reserveCapacity(grid.count*2)
            for start in stride(from:1,to:grid.count,by:slices) {
                let width = grid[start].uv.x
                var bands = [Band]()
                for (i,w) in field.waves.enumerated() {
                    let a = w.amplitude*(1-softwareSmooth(0.13,0.43,width/w.wavelength))
                    if a > 0 { bands.append(Band(index:i,k:w.k,amplitude:a,sharp:w.sharpness,curl:a/w.wavelength)) }
                }
                rows.append(bands)
                for k in stride(from:start,to:start+slices,by:4) {
                    let a = grid[k].position, b = grid[k+1].position, c = grid[k+2].position, d = grid[k+3].position
                    let x = V4(a.x,b.x,c.x,d.x), z = V4(a.z,b.z,c.z,d.z)
                    for band in bands {
                        let p = x*band.k.x+z*band.k.y
                        phase.append(Phase(s:V4(sinf(p.x),sinf(p.y),sinf(p.z),sinf(p.w)),
                                           c:V4(cosf(p.x),cosf(p.y),cosf(p.z),cosf(p.w))))
                    }
                }
            }
            self.phases = phase
            self.rows = rows
        }

        func fill(_ field: WaveField, vertices: inout [Vertex]) {
            let offsets = field.waves.map { V2(sinf($0.phase),cosf($0.phase)) }
            let center = field.sample(.zero)
            vertices[0] = Vertex(position:V3(0,Float(center.elevation-field.sea.level),0),
                                 normal:center.normal,uv:V2(center.crest,0))
            var k = 1, index = 0
            for row in rows {
                let width = vertices[k].uv.x
                let end = k+slices
                while k < end {
                    var h = V4.zero, gx = V4.zero, gz = V4.zero, curl = V4.zero
                    for b in row {
                        let p = phases[index], shift = offsets[b.index]
                        index += 1
                        let s = p.s*shift.y + p.c*shift.x
                        let c = p.c*shift.y - p.s*shift.x
                        let shoulder = s*s*2-1
                        let slope = c*b.amplitude*(1+s*(4*b.sharp))
                        h += b.amplitude*(s + shoulder*b.sharp)
                        gx += slope*b.k.x
                        gz += slope*b.k.y
                        curl += (s+shoulder*(4*b.sharp))*b.curl
                    }
                    for lane in 0..<4 {
                        let base = vertices[k].position, p = V2(base.x,base.z)
                        let sample = field.resolve(p,footprint:width,history:0,height:h[lane],
                                                   gradient:V2(gx[lane],gz[lane]),velocity:.zero,curl:curl[lane])
                        let y = Float(sample.elevation - field.sea.level)
                        vertices[k] = Vertex(position:V3(p.x,y,p.y),normal:sample.normal,uv:V2(sample.crest,0))
                        k += 1
                    }
                }
            }
        }
    }
}
