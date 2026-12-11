import Foundation

/// Arrival times and mechanical power of a sheet hitting the shore, then
/// spilling over a ledge. Use the fixed bed's admitted flux so offline
/// sound and a view that skips frames hear the same source. The estimate
/// follows the first downstream drop in each lane, not every flying bead.
struct BreakerAcoustics: Sendable {
    private struct Arrival: Sendable {
        let delay: Float
        let moment: V4
        let discharge: V3
    }
    private let arrivals: [Arrival]
    private let duration: Float
    let intercepted: Float

    init(_ bed: BreakerBed) {
        let wave = bed.wave, n = BreakerBed.side
        duration = wave.duration
        // Work back from the first downstream drop. A wall interrupts a
        // lane, so a jet cannot be heard falling from an unrelated shelf.
        var lip = [Int16](repeating: -1, count: n*n)
        for i in stride(from: n*(n-1)-1, through: n, by: -1) where bed.heights[i] > 0 {
            let drop = bed.heights[i] - bed.heights[i+n]
            if drop > BreakerBed.stepHeight { lip[i] = Int16(i) }
            else if drop >= -BreakerBed.stepHeight { lip[i] = lip[i+n] }
        }
        // Sum power and its first spatial moment in 60 Hz bins. Fractional
        // arrivals straddle two bins to preserve their mean travel time.
        var bins = [V4](repeating: .zero, count: Int((wave.duration + 3.58) * 60) + 2)
        var flux = [V3](repeating: .zero, count: bins.count)
        func add(_ power: Float, at p: V3, delay: Float, rate: Float, head: Float, returning: Bool = false) {
            let u = delay * 60
            guard power > 0, u >= 0, u < Float(bins.count-1) else { return }
            let i = Int(u), t = u - Float(i)
            let moment = V4(p, 1) * power
            bins[i] += moment * (1 - t)
            bins[i+1] += moment * t
            let discharge = V3(rate, power * head, returning ? power : 0)
            flux[i] += discharge * (1 - t)
            flux[i+1] += discharge * t
        }
        var discharge: Float = 0
        for d in bed.deposits {
            let q = bed.cell * bed.cell * d.rate
            discharge += q
            let massRate = bed.waterDensity * q
            let face = bed.surfaces[Int(bed.owner[d.index])].response
            let kinetic = 0.5 * massRate * (d.speed*d.speed + d.lateral*d.lateral)
            // Q = width * depth * speed. Sample pressure half way
            // through the incoming film, then again at the thinner lip.
            let head = 0.5 * q / (bed.cell * max(0.001, d.speed))
            add(kinetic * d.foam * face.breakage, at: bed.point(d.index), delay: d.delay, rate: q, head: head)

            let edge = Int(lip[d.index])
            guard edge >= 0, d.speed > 0 else { continue }
            let floor = max(0, bed.heights[edge+n])
            let height = bed.heights[edge] - floor
            let distance = (Float((edge-d.index)/n) + 0.5) * bed.cell
            let transit = distance / d.speed
            let down = 0.355 * bed.waveRate + bed.friction[edge] * 0.16 * d.speed
            let fall = 2 * height / (sqrtf(down*down + 2*bed.gravity*height) + down)
            let receiver = floor > 0 ? bed.surfaces[Int(bed.owner[edge+n])].response.breakage : 1
            let p = bed.xz(edge+n)
            add(massRate * bed.gravity * height * receiver, at: V3(p.x, floor, p.y),
                delay: d.delay + transit + fall, rate: q,
                head: 0.5 * q / (bed.cell * max(0.001, down + bed.gravity * fall)), returning: true)
        }
        arrivals = bins.indices.compactMap {
            bins[$0].w > 0 ? Arrival(delay: Float($0)/60, moment: bins[$0], discharge: flux[$0]) : nil
        }
        // Compare the overtopping volume to the head and width of the
        // incident packet. Open gaps let the original crest pass through.
        let run = min(1.95, 0.44 + 0.76*wave.height)
        let capacity = min(0.48, 0.23*wave.height) * wave.width * run
        intercepted = saturate(discharge * wave.duration / capacity)
    }

    /// Return watts and the energy-weighted location relative to the bed.
    func sample(age: Float) -> (power: Float, center: V3, volumeRate: Float, head: Float, returnFraction: Float)? {
        var total = V4.zero
        var flow = V3.zero
        for arrival in arrivals {
            let u = (age - arrival.delay) / duration
            if u <= 0 { break }
            if u < 1 {
                let pulse = BreakerBed.Deposit.pulse(u)
                total += arrival.moment * pulse
                flow += arrival.discharge * pulse
            }
        }
        guard total.w > 0 else { return nil }
        return (total.w, V3(total.x, total.y, total.z) / total.w, flow.x, flow.y / total.w,
                saturate(flow.z / total.w))
    }
}
