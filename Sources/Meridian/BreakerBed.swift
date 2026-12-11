import Foundation

typealias BreakerBeds = [Int:BreakerBed]

/// A short, shore-aligned height field for a single overtopping event.
/// Each sample is the upper envelope of the actual transformed triangles,
/// in metres above the ocean datum. Gaps drain back into the ocean.
struct BreakerBed: Sendable {
    static let side = 128
    static func cellSize(_ wave: Ocean.Breaker) -> Float { max(0.034, wave.width * 1.49 / Float(side)) }
    static let void: Float = -1000
    /// Maximum connected step and the larger drop needed for a drip edge.
    static let stepHeight: Float = 0.113
    static let rimDrop: Float = 0.13
    let wave: Ocean.Breaker
    let origin: D3
    let cell, gravity, waveRate, waterDensity, airDensity: Float
    let surfaceTension: Double
    let across, forward: V2
    let heights: [Float]
    let friction: [Float]
    let owner: [Int32]
    let drainage: [Int16]
    let surfaces: [(id: String, kind: FootstepSurface, isTerrain: Bool, response: ShoreResponse)]
    let shadow: BreakerShadow?
    private let crestLimit: [Float]
    let boundary: BreakerBoundary
    let deposits: [Deposit]
    let struckObjects: Set<String>
    // Only a nearby, audible wave needs the delayed splash sources.
    var acoustic: BreakerAcoustics?
    let crest: Float
    private(set) var strike: BreakerStrike?

    struct Deposit: Sendable {
        let index: Int
        let delay, rate, lateral, speed, foam: Float

        static func pulse(_ u: Float) -> Float {
            softwareSmooth(0,0.19,u)*(1-softwareSmooth(0.31,1,u))
        }
    }

    init?(wave: Ocean.Breaker, level: Double, obstacles: [OceanObstacle],
          gravity: Float = Float(WorldPhysics.standardGravity), waterDensity: Float = 1000,
          airDensity: Float = Float(WorldPhysics().airDensity), surfaceTension: Double = WorldPhysics.standardTension) {
        self.gravity = gravity
        self.waterDensity = waterDensity
        self.airDensity = airDensity
        self.surfaceTension = surfaceTension
        waveRate = sqrtf(gravity / Float(WorldPhysics.standardGravity))
        guard waveRate > 0 else { return nil }
        let celerity = wave.speed * waveRate
        let n = Self.side
        let dx = Self.cellSize(wave)
        let axis = wave.travel, lateral = wave.transverse
        self.wave = wave
        origin = D3(wave.center.x,level,wave.center.y)
        cell = dx
        forward = axis
        across = lateral
        var bottom = [Float](repeating: Self.void,count:n*n)
        var drag = [Float](repeating:0,count:n*n)
        var owners = [Int32](repeating:-1,count:n*n)
        // Pair the top and bottom of each individual obstacle. A high
        // deck and an unrelated submerged rock must not form a solid wall.
        struct Section {
            var obstacle = -1
            var low: Float = .infinity
            var high: Float = -.infinity
        }
        var sections = [Section](repeating:Section(),count:n*n)
        var barriers = [Float](repeating:0,count:n*n)
        let crestHeight = wave.rise
        // The incoming shoulder reaches at most 1 + 0.061 times the
        // authored head. A dry overhead layer leaves the shelf beneath it.
        let highestHead = wave.height * 1.061
        func project(_ p: V3) -> V3 {
            let d = V2(p.x,p.z)
            return V3((d*lateral).sum()/dx + 64, (d*axis).sum()/dx + 29, p.y)
        }
        for (indexOfSolid,obstacle) in obstacles.enumerated() {
            let d = obstacle.draw
            let ground = d.material.kind == .terrain
            guard obstacle.velocity == .zero, obstacle.spin == .zero,
                  abs(d.offset.x) <= d.radius+Float(n)*dx, abs(d.offset.z) <= d.radius+Float(n)*dx else { continue }
            let b = d.mesh.bounds
            let center = project(d.transform((b.low+b.high)*0.5))
            let extent = length((b.high-b.low)*d.scale)*0.5/dx
            if min(center.x,center.y) > Float(n)+extent || max(center.x,center.y) < -extent { continue }
            // Preserve both the top and underside of each solid. A single
            // height cutoff would turn a high bridge into a blocking wall.
            obstacle.forEachShoreSpan(reach:Float(n)*dx,band:.infinity) { span in
                let base = span.vertices.lowerBound
                let points = d.mesh.vertices[span.vertices].map { project(d.transform($0.position)) }
                let index = d.mesh.indices
                let resistance = 0.21 + 0.73*obstacle.response.retention
                for k in stride(from:span.indices.lowerBound,to:span.indices.upperBound,by:3) {
                    let a = points[Int(index[k])-base], b = points[Int(index[k+1])-base], c = points[Int(index[k+2])-base]
                    if !a.min().isFinite || !a.max().isFinite || !b.min().isFinite || !b.max().isFinite ||
                       !c.min().isFinite || !c.max().isFinite { continue }
                    let lo = pointwiseMin(a,pointwiseMin(b,c)), hi = pointwiseMax(a,pointwiseMax(b,c))
                    // Keep both faces of this solid regardless of triangle order.
                    if hi.x < 1 || hi.y < 1 || lo.x > 126 || lo.y > 126 { continue }
                    let u = b-a, v = c-a
                    let area = u.x*v.y-u.y*v.x
                    if !area.isFinite || abs(area) < 1e-6 { continue }
                    let x0 = Int(ceilf(max(1,lo.x))), y0 = Int(ceilf(max(1,lo.y)))
                    let x1 = Int(floorf(min(Float(n-2),hi.x))), y1 = Int(floorf(min(Float(n-2),hi.y)))
                    if x1 < x0 || y1 < y0 { continue }
                    for j in y0...y1 {
                        let y = Float(j)-a.y
                        for i in x0...x1 {
                            let x = Float(i)-a.x
                            let s = (x*v.y-y*v.x)/area, t = (u.x*y-u.y*x)/area
                            if s < -1e-5 || t < -1e-5 || s+t > 1.00001 { continue }
                            let h = a.z + s*u.z + t*v.z, cell = j*n+i
                            if !h.isFinite { continue }
                            var section = sections[cell]
                            if section.obstacle != indexOfSolid { section = Section(obstacle:indexOfSolid) }
                            // Terrain is solid below its top, including high cliffs.
                            section.low = ground ? -.infinity : min(section.low,h)
                            section.high = max(section.high,h)
                            sections[cell] = section
                            if section.low <= crestHeight {
                                barriers[cell] = max(barriers[cell],section.high)
                            }
                            if section.low > highestHead || section.high < -0.48 || section.high <= bottom[cell] { continue }
                            bottom[cell] = section.high
                            drag[cell] = resistance
                            owners[cell] = Int32(indexOfSolid)
                        }
                    }
                }
            }
        }
        heights = bottom
        friction = drag
        owner = owners
        surfaces = obstacles.map { ($0.id,$0.surface,$0.draw.material.kind == .terrain,$0.response) }
        shadow = BreakerShadow(barriers:barriers,wave:wave,cell:dx)
        var incoming = [Deposit]()
        var high = Self.void
        // The incoming group is a finite volume. Admit only water that
        // can clear the local elevation with the available hydraulic head.
        let phase = Float(wave.seed & 65535) * (2 * .pi / 65536)
        let run = min(1.95, 0.44+0.76*wave.height)
        let incidence = Self.incidence(barriers,owners:owners,cell:dx)
        var limit = [Float](repeating:.infinity,count:n)
        for k in bottom.indices where bottom[k] != Self.void {
            let column = k % n
            if limit[column].isFinite { continue }
            let along = Float(k / n-29)*dx
            if barriers[k] >= wave.height { limit[column] = along; continue }
            let side = Float(column-64)*dx
            let b = bottom[k]
            let r = side/(0.57*wave.width)
            if abs(r) >= 1 || along < -0.77 || along > run { continue }
            let shoulder = 1-0.34*r*r + 0.061*sinf(side*6.6+phase)
            let facing = incidence[column]
            let head = wave.height*shoulder*(0.39+0.61*facing.squareRoot())-b
            if head <= 0 { continue }
            let shape = softwareSmooth(-0.79,-0.22,along) * (1-softwareSmooth(run*0.32,run,along))
            let lateral = 1-softwareSmooth(0.49,1,abs(r))
            let impact = softwareSmooth(0,0.30*wave.height,head)*shape*lateral
            if impact <= 0.001 { continue }
            high = max(high,b)
            let tongue = 0.84 + 0.11*cosf(side*13.3+phase) + 0.12*sinf(side*29.7+along*6.8)
            // Low ledges meet the advancing crest directly. Only the
            // higher shelves wait for water thrown up the face to fall.
            let airborne = softwareSmooth(0.26,0.79,b/crestHeight)
            let climb = (0.23+0.17*wave.height)*(0.47+0.53*airborne) / waveRate
            let delay = max(0,climb+max(0,along)/celerity+0.12*r+0.041*cosf(side*7+phase))
            let dose = impact * tongue * min(0.48,0.23*wave.height) * (0.15+0.85*facing) / wave.duration
            let speed = min(3.9*waveRate,(0.77+0.22*lateral)*sqrtf(gravity*min(1.68,head)))
            let sideways = celerity*(0.21*r+0.075*cosf(8*side+phase))
            incoming.append(Deposit(index:k,delay:delay,rate:dose,lateral:sideways,
                                    speed:speed,foam:min(1,0.62+0.35*impact)))
        }
        guard !incoming.isEmpty || shadow != nil else { return nil }
        crestLimit = limit
        boundary = BreakerBoundary(incoming.isEmpty ? [] : obstacles)
        drainage = Self.drainage(bottom,owners:owners,cell:dx)
        crest = high
        deposits = incoming
        struckObjects = Set(incoming.map { obstacles[Int(owners[$0.index])].id })
        strike = BreakerStrike(bed:self)
    }

    /// The loose crest wash can travel over a low ledge. Stop it at the
    /// same first impassable face that terminates the deposited sheet.
    func washGain(across: Float, along: Float) -> Float {
        let x = across/cell+64
        guard x >= 0, x < Float(Self.side-1) else { return 1 }
        let i = Int(x)
        let a = softwareSmooth(0,0.085,crestLimit[i]-along)
        let b = softwareSmooth(0,0.085,crestLimit[i+1]-along)
        return a+(b-a)*(x-Float(i))
    }

    /// Measure the first shore contour in the direction of travel. Only
    /// the normal component of a glancing wave drives water over the edge.
    private static func incidence(_ barriers: [Float], owners: [Int32], cell: Float) -> [Float] {
        let n = side, radius = max(1,Int((0.16/cell).rounded()))
        var edge = [Int](repeating:-1,count:n)
        for i in barriers.indices where barriers[i] > 0.016 && edge[i%n] < 0 { edge[i%n] = i }
        var result = [Float](repeating:1,count:n)
        for i in 1..<(n-1) where edge[i] >= 0 {
            let owner = owners[edge[i]]
            var left = i, right = i
            while left > 1 && i-left < radius && edge[left-1] >= 0 && owners[edge[left-1]] == owner { left -= 1 }
            while right < n-2 && right-i < radius && edge[right+1] >= 0 && owners[edge[right+1]] == owner { right += 1 }
            guard right > left else { continue }
            let slope = Float(edge[right]/n-edge[left]/n)/Float(right-left)
            result[i] = 1/(1+slope*slope)
        }
        return result
    }

    /// Find short, connected stretches of the same lip. Water can gather
    /// along those edges, but never across open air or between materials.
    private static func drainage(_ ground: [Float], owners: [Int32], cell: Float) -> [Int16] {
        let n = side
        let neighbors = [-n-1,-n,-n+1,-1,1,n-1,n,n+1]
        var zones = [Int16](repeating:-1,count:ground.count)
        var rim = [Int]()
        // A trough can expose a ledge below the mean level. Connectivity
        // is static, but the clearance for an actual drop changes each tick.
        for i in ground.indices where ground[i] != Self.void {
            if neighbors.contains(where: { ground[i]-ground[i+$0] > rimDrop }) {
                rim.append(i)
                zones[i] = -2
            }
        }
        let limit = max(1,Int((0.135/cell).rounded()))
        rim.sort { ground[$0] == ground[$1] ? $0 < $1 : ground[$0] < ground[$1] }
        var queue = [Int]()
        for start in rim where zones[start] == -2 {
            queue.removeAll(keepingCapacity:true)
            queue.append(start)
            zones[start] = Int16(start)
            var cursor = 0
            while cursor < queue.count {
                let i = queue[cursor]
                cursor += 1
                for step in neighbors {
                    let j = i+step
                    guard zones[j] == -2, owners[j] == owners[start],
                          abs(ground[i]-ground[j]) <= 0.052 else { continue }
                    // Two rims that touch at a point may belong to one mesh
                    // but cannot feed a common drip across a gap or a step.
                    let side = j%n-i%n
                    if side != 0 && abs(step) > 1 {
                        func bridge(_ k: Int) -> Bool {
                            owners[k] == owners[i] && abs(ground[k]-ground[i]) <= rimDrop &&
                                abs(ground[k]-ground[j]) <= rimDrop
                        }
                        if !bridge(i+side) && !bridge(j-side) { continue }
                    }
                    let dx = j%n-start%n, dy = j/n-start/n
                    guard dx*dx+dy*dy <= limit*limit else { continue }
                    zones[j] = Int16(start)
                    queue.append(j)
                }
            }
        }
        return zones
    }

    func xz(_ i: Int) -> V2 {
        across * (Float(i % Self.side-64)*cell) + forward * (Float(i / Self.side-29)*cell)
    }

    /// Keep fractional coordinates relative to the wave. Rounding after
    /// adding the chart origin can move an edge hit into the next cell.
    func grid(_ p: V2) -> V2 {
        V2((p*across).sum(),(p*forward).sum())/cell
    }

    /// The outer row and column are reserved for open water.
    func index(_ x: Int, _ y: Int) -> Int {
        let u = x+64, v = y+29
        return u > 0 && u < Self.side-1 && v > 0 && v < Self.side-1 ? v*Self.side+u : 0
    }

    func index(at p: V2) -> Int {
        let q = grid(p).rounded(.toNearestOrAwayFromZero)
        guard q.min() >= -64, q.max() < Float(Self.side) else { return 0 }
        return index(Int(q.x),Int(q.y))
    }

    func point(_ i: Int, above: Float = 0) -> V3 {
        let p = xz(i)
        return V3(p.x, heights[i]+above,p.y)
    }
}
