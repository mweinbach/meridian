import Foundation

/// Energy left in the advancing crest after crossing solid geometry.
/// The deposited sheet and the transmitted wave occupy different layers.
/// Samples are ordered across the crest, then along its direction of travel.
struct BreakerShadow: Sendable {
    let cell: Float
    let transmission: [Float]

    init?(barriers: [Float], wave: Ocean.Breaker, cell: Float) {
        guard barriers.contains(where: { $0 > 0 }) else { return nil }
        let n = BreakerBed.side
        var values = [Float](repeating: 1, count: n*n)
        let scale = 1 / max(0.08, 0.38*wave.height)
        for j in 1..<n {
            for i in 1..<(n-1) {
                let k = j*n+i
                // Lateral spreading lets the two shoulders bend around
                // the sides of a post without passing through the post.
                let ahead = values[k-n]
                let incoming = ahead + 0.12*(values[k-n-1] + values[k-n+1] - 2*ahead)
                let height = barriers[k]
                if height >= wave.height {
                    values[k] = 0
                } else if height > 0 {
                    let loss = softwareSmooth(0, 1, height*scale)
                    values[k] = incoming * expf(-8.6*cell*loss)
                } else {
                    values[k] = incoming
                }
            }
        }
        // A finite crest cannot turn through a cell-sized right angle.
        // Smooth its shoulders over a physical length so changing the
        // chart resolution doesn't change the apparent width of the edge.
        let radius = max(1, Int((0.164/cell).rounded()))
        let total = Float((radius+1)*(radius+1))
        var softened = values
        for axis in [1,n] {
            for y in 1..<(n-1) {
                for x in 1..<(n-1) {
                    let i = y*n+x, q = axis == 1 ? x : y
                    var sum: Float = 0
                    for d in -radius...radius {
                        let step = min(n-1-q,max(-q,d))
                        sum += Float(1+radius-abs(d))*values[i+step*axis]
                    }
                    softened[i] = sum/total
                }
            }
            swap(&values,&softened)
        }
        self.cell = cell
        transmission = values
    }

    /// Bilinear value and analytic derivatives in the bed's local XZ frame.
    func sample(across: Float, along: Float) -> (gain: Float, slope: V2) {
        let n = BreakerBed.side
        let x = across/cell+64, y = along/cell+29
        guard x > 0, x < Float(n-1), y > 0 else { return (1, .zero) }
        let i = Int(x), j = min(n-2, Int(y)), k = j*n+i
        let u = x-Float(i), v = min(1, y-Float(j))
        let a = transmission[k], b = transmission[k+1], c = transmission[k+n], d = transmission[k+n+1]
        let near = a + u*(b-a), far = c + u*(d-c)
        let dx = b-a + v*(a-b-c+d)
        return (near + v*(far-near), V2(dx, v == 1 ? 0 : far-near)/cell)
    }
}
