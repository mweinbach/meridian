import Foundation

/// Dense only in the polynomial order, never in the number of triangles.
struct RitzMatrix {
    let n: Int
    var data: [Double]

    init(_ n: Int) {
        self.n = n
        data = Array(repeating: 0, count: n * n)
    }

    subscript(_ i: Int, _ j: Int) -> Double {
        get { data[i * n + j] }
        set { data[i * n + j] = newValue }
    }

    /// Inverse of the lower Cholesky factor, giving an orthonormal basis.
    mutating func whiten() throws -> Self {
        var inverse = RitzMatrix(n)
        for i in 0..<n {
            if i.isMultiple(of: 16) { try Task.checkCancellation() }
            for j in 0...i {
                var h = self[i,j]
                for k in 0..<j { h -= self[i,k] * self[j,k] }
                if i == j {
                    guard h > 1e-13 * self[i,i], h.isFinite else {
                        throw ModelingError("The modal basis is singular. Use a lower order or inspect the wall thickness.")
                    }
                    self[i,j] = sqrt(h)
                } else { self[i,j] = h / self[j,j] }
            }
            for j in 0...i {
                var h = i == j ? 1.0 : 0.0
                for k in j..<i { h -= self[i,k] * inverse[k,j] }
                inverse[i,j] = h / self[i,i]
            }
        }
        return inverse
    }

    /// Reduce A to a symmetric tridiagonal T. The retired rows hold
    /// Householder vectors of squared length two, so H = I - vvᵀ.
    /// Recover only requested vectors of A, including any equal roots.
    private mutating func tridiagonal() throws -> (d: [Double], e: [Double]) {
        var off = Array(repeating: 0.0, count: n), work = off
        for k in 0..<(n-1) {
            if k.isMultiple(of: 16) { try Task.checkCancellation() }
            let first = k+1, span = first..<n
            var tail = 0.0
            for i in (first+1)..<n { tail += self[i,k] * self[i,k] }
            let a = self[first,k]
            if tail == 0 {
                off[k] = a
                self[k,first] = 0
                continue
            }
            let size = hypot(a, sqrt(tail))
            let shift = a < 0 ? -size : size
            off[k] = -shift
            let factor = 1 / sqrt(shift * (a+shift))
            self[k,first] = (a+shift) * factor
            for i in (first+1)..<n { self[k,i] = self[i,k] * factor }
            // HAH = A - vqᵀ - qvᵀ, q = Av - v(vᵀAv)/2.
            var dot = 0.0
            for i in span {
                let u = self[k,i]
                var sum = self[i,i] * u
                for j in first..<i {
                    let x = self[i,j]
                    sum += x * self[k,j]
                    work[j] += x * u
                }
                work[i] = sum
            }
            for i in span { dot += work[i] * self[k,i] }
            for i in span { work[i] -= 0.5 * dot * self[k,i] }
            for i in span {
                let u = self[k,i], w = work[i]
                for j in first...i { self[i,j] -= u * work[j] + w * self[k,j] }
            }
        }
        return ((0..<n).map { self[$0,$0] }, off)
    }

    /// Implicitly shifted QL, chasing the bulge from the bottom of
    /// each unreduced block. Store eigenvectors by row for contiguous
    /// rotations. Tiny off-diagonals deflate independently of scale.
    private func diagonalize(_ d: inout [Double], _ e: inout [Double]) throws -> Self {
        var v = RitzMatrix(n)
        for i in 0..<n { v[i,i] = 1 }
        for start in 0..<n {
            if start.isMultiple(of: 16) { try Task.checkCancellation() }
            var iterations = 0
            while true {
                var end = start
                while end+1 < n && abs(e[end]) > Double.ulpOfOne * (abs(d[end]) + abs(d[end+1])) {
                    end += 1
                }
                if end == start { break }
                iterations += 1
                guard iterations <= 64 else { throw ModelingError("Modal eigensolve did not converge") }
                let gap = (d[start+1] - d[start]) * 0.5
                let length = hypot(gap, e[start])
                let shift = e[start] / (gap < 0 ? gap - length : gap + length)
                var g = d[end] - d[start] + shift * e[start]
                var c = 1.0, s = 1.0, step = 0.0
                for j in stride(from: end-1, through: start, by: -1) {
                    let f = s * e[j], b = c * e[j]
                    let r = hypot(g, f)
                    e[j+1] = r
                    if r == 0 {
                        d[j+1] -= step
                        step = 0
                        g = e[start]
                        break
                    }
                    c = g / r
                    s = f / r
                    let next = d[j+1] - step
                    let turn = (d[j] - next) * s + 2 * c * b
                    step = s * turn
                    d[j+1] = next + step
                    g = c * turn - b
                    for i in 0..<n {
                        let x = v[j,i], y = v[j+1,i]
                        v[j,i] = c*x - s*y
                        v[j+1,i] = s*x + c*y
                    }
                }
                d[start] -= step
                e[start] = g
                e[end] = 0
            }
        }
        return v
    }

    mutating func eigenvectors(count: Int? = nil, largest: Bool = false) throws -> [(value: Double, vector: [Double])] {
        var (d, e) = try tridiagonal()
        var v = try diagonalize(&d, &e)
        let indices = (0..<n).sorted { largest ? d[$0] > d[$1] : d[$0] < d[$1] }
        let wanted = min(count ?? n, n)
        var result: [(Double, [Double])] = []
        // Resolve entire repeated eigenspaces, even at the truncation
        // boundary. Project the same axes to choose orientation and sign.
        let tolerance = 16 * Double(Float.ulpOfOne)
        var start = 0
        while start < wanted {
            let lambda = d[indices[start]]
            var end = start + 1
            while end < n && abs(d[indices[end]] - lambda) <= tolerance * abs(lambda) {
                end += 1
            }
            let group = indices[start..<end]
            let mean = group.reduce(0.0) { $0 + d[$1] } / Double(group.count)
            var leverage = Array(repeating: 0.0, count: n)
            for j in group {
                for k in stride(from: n-2, through: 0, by: -1) where self[k,k+1] != 0 {
                    var dot = 0.0
                    for i in (k+1)..<n { dot += self[k,i] * v[j,i] }
                    for i in (k+1)..<n { v[j,i] -= dot * self[k,i] }
                }
                for i in 0..<n { leverage[i] += v[j,i] * v[j,i] }
            }
            while result.count < min(wanted, end) {
                var pivot = 0
                for i in 1..<n where leverage[i] > leverage[pivot] + tolerance { pivot = i }
                var vector = Array(repeating: 0.0, count: n)
                for j in group {
                    let w = v[j,pivot]
                    for i in 0..<n { vector[i] += w * v[j,i] }
                }
                for j in start..<result.count {
                    let prior = result[j].1
                    for i in 0..<n { vector[i] -= prior[pivot] * prior[i] }
                }
                let length = sqrt(vector.reduce(0) { $0 + $1 * $1 })
                guard length > 1e-9 else { throw ModelingError("Invalid eigenvector basis") }
                for i in 0..<n {
                    vector[i] /= length
                    leverage[i] -= vector[i] * vector[i]
                }
                result.append((mean, vector))
            }
            start = end
        }
        return result
    }
}
