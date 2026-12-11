import Foundation

/// First reachable, exposed surface in each lane of an incoming wave.
/// Pressure is continuous over a few cells and zero in an open gap.
struct BreakerStrike: Sendable {
    let center, width, cell: Float
    // Forward and vertical launch offsets, remaining speed and aeration.
    private let entries: [V4]

    init?(bed: BreakerBed) {
        let n = BreakerBed.side, dx = bed.cell
        let wave = bed.wave
        var columns = [V4](repeating:.zero,count:n)
        var first = n, last = -1
        let approach = max(1,Int((0.18/dx).rounded()))*n
        for entry in bed.deposits where entry.rate > 0.006 {
            let k = entry.index, i = k % n
            let h = bed.heights[k]
            if columns[i].w > 0 || h < -0.04 { continue }
            // Runoff travelling down the back of a rock is already on
            // the shelf. Only an opposing rise can throw it into the air.
            let before = k >= approach ? bed.heights[k-approach] : BreakerBed.void
            let uphill = softwareSmooth(0.002,0.054,h-before)
            guard uphill > 0 else { continue }
            let material = bed.surfaces[Int(bed.owner[k])].response
            let near = Float(k / n-29)*dx
            let elevation = min(0.90*wave.rise,0.45*wave.rise+0.37*max(0,h))
            let above = max(0,elevation-0.15*wave.height)
            let advance = near+0.33*wave.height
            let offset = min(0.43,max(-0.31,advance*0.62))
            let speed = sqrtf(max(0.28,1-0.84*above/wave.height))
            columns[i] = V4(offset,above,speed,material.breakage*uphill)
            first = min(first,i)
            last = max(last,i)
        }
        guard first <= last else { return nil }
        cell = dx
        let left = Float(first-64)*dx-0.065
        let right = Float(last-64)*dx+0.065
        center = (left+right)*0.5
        width = min(wave.width,max(2*dx,right-left))
        // Smooth in the plane of the wave to keep the crest from copying
        // each individual triangle edge into the air.
        var smooth = [V4](repeating:.zero,count:n)
        for i in 1..<(n-1) {
            var sum = V4.zero
            var weight:Float = 0
            for j in max(0,i-4)...min(n-1,i+4) {
                let w = Float(5-abs(j-i))
                if columns[j].w > 0 {
                    sum += columns[j]*w
                    weight += w
                }
            }
            if weight > 0 {
                smooth[i] = sum/weight
                smooth[i].w *= min(1,weight/16)
            }
        }
        entries = smooth
    }

    func sample(_ x: Float) -> V4 {
        let u = (x+center)/cell+64
        guard u > 0, u < Float(entries.count-1) else { return .zero }
        let i = Int(u)
        let a = entries[i], b = entries[i+1], t = u-Float(i)
        // Fade the intensity over a gap without bending the last
        // connected filament back to the centre of the impact.
        var result = a.w == 0 ? b : b.w == 0 ? a : a+(b-a)*t
        result.w = a.w+(b.w-a.w)*t
        return result
    }
}
