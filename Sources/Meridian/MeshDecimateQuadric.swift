import Foundation

/// Sum of weighted squared distances to planes, as the symmetric form
/// xᵀAx + 2bᵀx + c, with the weights it has absorbed.
struct MeshDecimateQuadric {
    var xx = 0.0, xy = 0.0, xz = 0.0, yy = 0.0, yz = 0.0, zz = 0.0
    var b = D3.zero
    var c = 0.0, weight = 0.0

    init() {}

    /// The plane through `point` with unit `normal`.
    init(normal n: D3, point: D3, weight w: Double) {
        let d = -(n * point).sum()
        xx = w * n.x * n.x; xy = w * n.x * n.y; xz = w * n.x * n.z
        yy = w * n.y * n.y; yz = w * n.y * n.z; zz = w * n.z * n.z
        b = n * (w * d)
        c = w * d * d
        weight = w
    }

    static func + (l: Self, r: Self) -> Self {
        var q = l
        q.xx += r.xx; q.xy += r.xy; q.xz += r.xz; q.yy += r.yy; q.yz += r.yz; q.zz += r.zz
        q.b += r.b
        q.c += r.c
        q.weight += r.weight
        return q
    }

    func error(at p: D3) -> Double {
        let ax = xx * p.x + xy * p.y + xz * p.z, ay = xy * p.x + yy * p.y + yz * p.z, az = xz * p.x + yz * p.y + zz * p.z
        return max(0, p.x * ax + p.y * ay + p.z * az + 2 * (b * p).sum() + c)
    }

    /// The point of least error solved relative to `anchor`, when the planes
    /// pin one down. A flat or straight neighborhood leaves a plane or line of
    /// minima and has none.
    func minimum(near anchor: D3) -> D3? {
        let c0 = yy * zz - yz * yz, c1 = xz * yz - xy * zz, c2 = xy * yz - xz * yy
        let determinant = xx * c0 + xy * c1 + xz * c2, scale = (xx + yy + zz) / 3
        guard scale > 0, abs(determinant) > 1e-9 * scale * scale * scale else { return nil }
        let r = D3(
            -(xx * anchor.x + xy * anchor.y + xz * anchor.z + b.x),
            -(xy * anchor.x + yy * anchor.y + yz * anchor.z + b.y),
            -(xz * anchor.x + yz * anchor.y + zz * anchor.z + b.z)
        )
        let dx = (r.x * c0 + r.y * c1 + r.z * c2) / determinant
        let dy = (r.x * c1 + r.y * (xx * zz - xz * xz) + r.z * (xy * xz - xx * yz)) / determinant
        let dz = (r.x * c2 + r.y * (xy * xz - xx * yz) + r.z * (xx * yy - xy * xy)) / determinant
        let result = anchor + D3(dx, dy, dz)
        return result.x.isFinite && result.y.isFinite && result.z.isFinite ? result : nil
    }
}

/// Binary min-heap of candidate collapses. Order is total, so the sequence
/// of collapses never depends on insertion history beyond the entries.
struct MeshDecimateQueue {
    struct Entry {
        var cost: Double
        /// The point removed and the point kept.
        var from, to: Int32
        var stampFrom, stampTo: UInt32
        var position: D3
        /// Where the kept position lies between the two, for attributes. Negative keeps `to` as it is.
        var blend: Double

        @inline(__always) func precedes(_ other: Entry) -> Bool {
            cost != other.cost ? cost < other.cost : from != other.from ? from < other.from : to < other.to
        }

        @inline(__always) func precedesByIndex(_ other: Entry) -> Bool {
            from != other.from ? from < other.from : to < other.to
        }
    }

    private var entries: [Entry] = []
    var isEmpty: Bool { entries.isEmpty }
    var peek: Entry? { entries.first }

    mutating func push(_ entry: Entry) {
        entries.append(entry)
        var i = entries.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard entries[i].precedes(entries[parent]) else { break }
            entries.swapAt(i, parent)
            i = parent
        }
    }

    mutating func pop() -> Entry? {
        guard let first = entries.first else { return nil }
        let last = entries.removeLast()
        if !entries.isEmpty {
            entries[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var least = i
                if l < entries.count && entries[l].precedes(entries[least]) { least = l }
                if r < entries.count && entries[r].precedes(entries[least]) { least = r }
                guard least != i else { break }
                entries.swapAt(i, least)
                i = least
            }
        }
        return first
    }
}

/// Binary min-heap ordering near-tied candidates strictly by endpoint indices,
/// so floating-point cost rounding across scales cannot change collapse order.
struct MeshDecimateBatch {
    private var entries: [MeshDecimateQueue.Entry] = []
    var isEmpty: Bool { entries.isEmpty }

    mutating func push(_ entry: MeshDecimateQueue.Entry) {
        entries.append(entry)
        var i = entries.count - 1
        while i > 0 {
            let parent = (i - 1) / 2
            guard entries[i].precedesByIndex(entries[parent]) else { break }
            entries.swapAt(i, parent)
            i = parent
        }
    }

    mutating func pop() -> MeshDecimateQueue.Entry? {
        guard let first = entries.first else { return nil }
        let last = entries.removeLast()
        if !entries.isEmpty {
            entries[0] = last
            var i = 0
            while true {
                let l = 2 * i + 1, r = l + 1
                var least = i
                if l < entries.count && entries[l].precedesByIndex(entries[least]) { least = l }
                if r < entries.count && entries[r].precedesByIndex(entries[least]) { least = r }
                guard least != i else { break }
                entries.swapAt(i, least)
                i = least
            }
        }
        return first
    }
}
