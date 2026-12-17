import Foundation

/// Double precision vector help for the quad remesher, under one name so it
/// cannot clash with the engine's `Float` functions.
enum QuadMath {
    @inline(__always) static func dot(_ a: D3, _ b: D3) -> Double { a.x * b.x + a.y * b.y + a.z * b.z }
    @inline(__always) static func cross(_ a: D3, _ b: D3) -> D3 {
        D3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
    }
    @inline(__always) static func length(_ a: D3) -> Double { dot(a, a).squareRoot() }
    @inline(__always) static func unit(_ a: D3) -> D3 {
        let size = length(a)
        return size > 0 ? a / size : .zero
    }
}

/// The triangle surface the remesher computes on: a manifold of plain
/// triangles whose half-edges know their neighbors and whether they are
/// feature lines. Half-edge `h` runs from `corner[h]` to the next corner of
/// triangle `h / 3`. Coordinates are relative to the model's size.
struct QuadSurface {
    var position: [D3]
    var corner: [Int32]
    /// Opposite half-edge, or -1 on an open border.
    var twin: [Int32]
    /// Lines the result must follow. Both halves of an edge agree.
    var feature: [Bool]
    /// A half-edge leaving each vertex; on a border, the open one, so that
    /// turning counterclockwise from it visits the whole fan. -1 when unused.
    var outgoing: [Int32]
    /// Wanted length of a quad edge at each vertex.
    var size: [Double]

    var vertexCount: Int { position.count }
    var triangleCount: Int { corner.count / 3 }

    @inline(__always) static func next(_ h: Int) -> Int { h % 3 == 2 ? h - 2 : h + 1 }
    @inline(__always) static func prev(_ h: Int) -> Int { h % 3 == 0 ? h + 2 : h - 1 }
    @inline(__always) func target(_ h: Int) -> Int { Int(corner[Self.next(h)]) }

    /// Link triangles that are already known to form an oriented manifold.
    init(position: [D3], corner: [Int32], size: [Double] = []) {
        self.position = position
        self.corner = corner
        self.size = size.isEmpty ? [Double](repeating: 1, count: position.count) : size
        twin = Self.twins(corner, vertices: position.count)
        feature = twin.map { $0 < 0 }
        outgoing = []
        refreshOutgoing()
    }

    /// Opposite half-edges, found by bucketing edges under their lower vertex.
    static func twins(_ corner: [Int32], vertices: Int) -> [Int32] {
        var start = [Int32](repeating: 0, count: vertices + 1), twin = [Int32](repeating: -1, count: corner.count)
        for h in corner.indices {
            let a = corner[h], b = corner[next(h)]
            start[Int(min(a, b)) + 1] += 1
        }
        for v in 0..<vertices { start[v + 1] += start[v] }
        var fill = start, slot = [Int32](repeating: 0, count: corner.count)
        for h in corner.indices {
            let v = Int(min(corner[h], corner[next(h)]))
            slot[Int(fill[v])] = Int32(h)
            fill[v] += 1
        }
        for v in 0..<vertices {
            let row = Int(start[v])..<Int(start[v + 1])
            for i in row where twin[Int(slot[i])] < 0 {
                let h = Int(slot[i]), a = corner[h], b = corner[next(h)]
                for j in (i + 1)..<max(i + 1, row.upperBound) {
                    let g = Int(slot[j])
                    if twin[g] < 0, corner[g] == b, corner[next(g)] == a {
                        twin[h] = Int32(g)
                        twin[g] = Int32(h)
                        break
                    }
                }
            }
        }
        return twin
    }

    mutating func refreshOutgoing() {
        outgoing = [Int32](repeating: -1, count: position.count)
        for h in corner.indices where corner[h] >= 0 {
            let v = Int(corner[h])
            if outgoing[v] < 0 || twin[h] < 0 { outgoing[v] = Int32(h) }
        }
    }

    /// Half-edges leaving a vertex, counterclockwise.
    @inline(__always) func forEachOutgoing(_ v: Int, _ body: (Int) -> Void) {
        let start = Int(outgoing[v])
        guard start >= 0 else { return }
        var h = start
        repeat {
            body(h)
            h = Int(twin[Self.prev(h)])
        } while h >= 0 && h != start
    }

    func outgoingList(_ v: Int) -> [Int] {
        var result: [Int] = []
        forEachOutgoing(v) { result.append($0) }
        return result
    }

    func isBorder(_ v: Int) -> Bool { outgoing[v] >= 0 && twin[Int(outgoing[v])] < 0 }

    /// Neighbors of a vertex, each once, border ends included.
    @inline(__always) func forEachNeighbor(_ v: Int, _ body: (Int, Bool) -> Void) {
        var last = -1
        forEachOutgoing(v) {
            body(target($0), feature[$0])
            last = Self.prev($0)
        }
        if last >= 0 && twin[last] < 0 { body(Int(corner[last]), feature[last]) }
    }

    /// Feature lines that meet at a vertex.
    func featureDegree(_ v: Int) -> Int {
        var count = 0
        forEachNeighbor(v) { _, isFeature in if isFeature { count += 1 } }
        return count
    }

    /// Twice the area, along the normal.
    @inline(__always) func doubledNormal(_ t: Int) -> D3 {
        let a = position[Int(corner[3 * t])], b = position[Int(corner[3 * t + 1])], c = position[Int(corner[3 * t + 2])]
        return QuadMath.cross(b - a, c - a)
    }

    func area(_ t: Int) -> Double { QuadMath.length(doubledNormal(t)) / 2 }

    /// Drop triangles whose first corner is -1 and vertices nothing uses.
    mutating func compact() {
        var map = [Int32](repeating: -1, count: position.count), slots = [Int32](repeating: -1, count: corner.count)
        var points: [D3] = [], sizes: [Double] = [], corners: [Int32] = [], flags: [Bool] = []
        corners.reserveCapacity(corner.count)
        for t in 0..<triangleCount where corner[3 * t] >= 0 {
            for i in 0..<3 {
                let v = Int(corner[3 * t + i])
                if map[v] < 0 {
                    map[v] = Int32(points.count)
                    points.append(position[v])
                    sizes.append(size[v])
                }
                slots[3 * t + i] = Int32(corners.count)
                corners.append(map[v])
                flags.append(feature[3 * t + i])
            }
        }
        var links = [Int32](repeating: -1, count: corners.count)
        for h in corner.indices where slots[h] >= 0 && twin[h] >= 0 { links[Int(slots[h])] = slots[Int(twin[h])] }
        (position, size, corner, feature, twin) = (points, sizes, corners, flags, links)
        refreshOutgoing()
    }

    /// Triangles of each connected piece, in order of each piece's first triangle.
    func shells() -> [[Int32]] {
        var seen = [Bool](repeating: false, count: triangleCount), result: [[Int32]] = []
        for seed in 0..<triangleCount where !seen[seed] {
            seen[seed] = true
            var list = [Int32(seed)], i = 0
            while i < list.count {
                let t = Int(list[i])
                i += 1
                for h in 3 * t..<3 * t + 3 where twin[h] >= 0 && !seen[Int(twin[h]) / 3] {
                    seen[Int(twin[h]) / 3] = true
                    list.append(twin[h] / 3)
                }
            }
            result.append(list)
        }
        return result
    }

    /// One piece as a surface of its own. `list` must be whole shells.
    func extracting(_ list: [Int32]) -> QuadSurface {
        var copy = self
        var keep = [Bool](repeating: false, count: triangleCount)
        for t in list { keep[Int(t)] = true }
        for t in 0..<triangleCount where !keep[t] { copy.corner[3 * t] = -1 }
        copy.compact()
        return copy
    }
}
