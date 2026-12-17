import XCTest
@testable import Meridian

/// Surfaces and strokes the sculpting tests share.
enum SculptFixtures {
    /// A ball of quads, `n` to each side of the cube it is blown up from.
    /// Its vertices are exact mirror images across all three axis planes.
    static func ball(_ n: Int, radius: Float = 1, center: V3 = .zero) throws -> PolyMesh {
        var index: [SIMD3<Int>: Int] = [:], positions: [V3] = [], faces: [[Int]] = []
        func vertex(_ c: SIMD3<Int>) -> Int {
            if let i = index[c] { return i }
            let p = V3(Float(2 * c.x - n), Float(2 * c.y - n), Float(2 * c.z - n)) / Float(n)
            index[c] = positions.count
            positions.append(center + normalized(p) * radius)
            return positions.count - 1
        }
        for axis in 0..<3 {
            let u = (axis + 1) % 3, v = (axis + 2) % 3
            for side in [0, n] {
                for a in 0..<n {
                    for b in 0..<n {
                        func corner(_ da: Int, _ db: Int) -> Int {
                            var c = SIMD3<Int>.zero
                            c[axis] = side
                            c[u] = a + da
                            c[v] = b + db
                            return vertex(c)
                        }
                        let quad = [corner(0, 0), corner(1, 0), corner(1, 1), corner(0, 1)]
                        faces.append(side == n ? quad : quad.reversed())
                    }
                }
            }
        }
        return try PolyMesh(positions: positions, faces: faces)
    }

    /// A flat square sheet in the XZ plane facing +Y, `n` quads to a side, with an open border.
    static func sheet(_ n: Int, size: Float = 2) throws -> PolyMesh {
        var positions: [V3] = [], faces: [[Int]] = []
        for j in 0...n { for i in 0...n { positions.append(V3(Float(2 * i - n) / Float(n), 0, Float(2 * j - n) / Float(n)) * (size / 2)) } }
        for j in 0..<n {
            for i in 0..<n {
                let a = j * (n + 1) + i
                faces.append([a, a + n + 1, a + n + 2, a + 1])
            }
        }
        return try PolyMesh(positions: positions, faces: faces)
    }

    /// Samples along a great circle of a ball about the origin: from angle `from` to `to`
    /// in the plane spanned by `a` and `b`, with the outward normal.
    static func arc(_ a: V3, _ b: V3, from: Float, to: Float, radius: Float = 1, count: Int = 9, pressure: Float = 1) -> [BrushSample] {
        (0..<count).map { i in
            let t = from + (to - from) * Float(i) / Float(max(1, count - 1))
            let n = normalized(a * cosf(t) + b * sinf(t))
            return BrushSample(n * radius, normal: n, pressure: pressure)
        }
    }

    /// For each vertex, the one at its mirror image across the plane x = 0.
    static func mirrorPairs(_ sculpt: Sculpt) -> [Int] {
        var at: [SIMD3<UInt32>: Int] = [:]
        func key(_ p: V3) -> SIMD3<UInt32> { SIMD3((p.x == 0 ? 0 : p.x).bitPattern, p.y.bitPattern, p.z.bitPattern) }
        let positions = sculpt.positions
        for (i, p) in positions.enumerated() { at[key(p)] = i }
        return positions.map { at[key(V3(-$0.x, $0.y, $0.z))] ?? -1 }
    }

    /// The largest distance any vertex moved between two states of one sculpt.
    static func largestMove(_ a: Sculpt, _ b: Sculpt) -> Float {
        zip(a.positions, b.positions).map { length($0 - $1) }.max() ?? 0
    }

    /// Fails unless every position, normal and mask is a number, normals are unit and the tree holds the surface.
    static func assertSound(_ s: Sculpt, _ what: String = "", file: StaticString = #filePath, line: UInt = #line) {
        var bad = 0
        for v in 0..<s.vertexCount {
            let p = s.position(v), n = s.normal(v), m = s.mask(v)
            if !(p.x.isFinite && p.y.isFinite && p.z.isFinite && abs(length(n) - 1) < 1e-3 && m >= 0 && m <= 1) { bad += 1 }
        }
        XCTAssertEqual(bad, 0, "\(what): vertices with a broken position, normal or mask", file: file, line: line)
        let view = s.view
        var stale = 0
        for p in 0..<s.pageCount {
            let box = view.box(p), kept = s.boxes[s.leafBase + p]
            if box.low != kept.low || box.high != kept.high { stale += 1 }
        }
        XCTAssertEqual(stale, 0, "\(what): pages whose box is out of date", file: file, line: line)
        var fresh = s
        fresh.refit(Array(0..<s.pageCount))
        XCTAssertTrue(fresh.boxes[1].low == s.boxes[1].low && fresh.boxes[1].high == s.boxes[1].high, "\(what): the tree is out of date", file: file, line: line)
        var normals = s
        normals.updateNormals(Array(0..<s.pageCount))
        XCTAssertEqual((0..<s.vertexCount).filter { normals.normal($0) != s.normal($0) }.count, 0, "\(what): normals out of date", file: file, line: line)
    }
}
