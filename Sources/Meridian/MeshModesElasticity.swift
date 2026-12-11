import Foundation

extension RitzGeometry {
    /// Cartesian Rayleigh–Ritz basis for the traction-free elastic body.
    /// Each vector trial function is a scalar monomial times a unit axis.
    /// Put translations and infinitesimal rotations FIRST. Orthogonalizing
    /// the other fields against them removes the exact nullspace without
    /// dropping a legitimate soft mode by a frequency threshold.
    func fields(_ moments: [Double], order: Int, material: PhysicalMaterial, mass: Double,
                count: Int) throws -> (modes: [MeshModes.Mode], refinement: MeshModes.Refinement?) {
        let terms = RitzPower.through(order)
        let n = 3 * terms.count
        typealias Entry = (index: Int, weight: Double)
        var basis: [[Entry]] = [[(0,1)], [(1,1)], [(2,1)]]
        var rigid = Set([0,1,2])
        for i in 0..<3 {
            for j in (i+1)..<3 {
                // Rotation: x_i e_j - x_j e_i in normalized coordinates.
                // Replace the larger arm to keep the complement well scaled.
                let p = 3*(1+i) + j, q = 3*(1+j) + i
                let radius = max(halfSize[i], halfSize[j])
                basis.append([(p, halfSize[i] / radius), (q, -halfSize[j] / radius)])
                rigid.insert(halfSize[i] >= halfSize[j] ? p : q)
            }
        }
        for i in 3..<n where !rigid.contains(i) { basis.append([(i,1)]) }

        // Average mass with the scalar density and volume factored out.
        var gram = RitzMatrix(n)
        for i in 0..<n {
            for j in 0...i {
                var value = 0.0
                for a in basis[i] {
                    for b in basis[j] where a.index % 3 == b.index % 3 {
                        let key = terms[a.index/3].key + terms[b.index/3].key
                        value += a.weight * b.weight * moments[key]
                    }
                }
                gram[i,j] = value
            }
        }
        // Remove the six rigid motions in the mass inner product. Each
        // pivot stores the removed component for back-substitution.
        for k in 0..<6 {
            let pivot = gram[k,k]
            guard pivot > 0 else { throw ModelingError("The mesh has singular rigid inertia.") }
            for i in (k+1)..<n {
                let value = gram[i,k]
                gram[i,k] /= pivot
                for j in (k+1)...i { gram[i,j] -= value * gram[j,k] }
            }
        }
        for i in 6..<n {
            for j in 6..<i { gram[j,i] = gram[i,j] }
        }
        // Isotropic elasticity divided by Young's modulus. A strictly
        // incompressible material needs a mixed pressure formulation, so
        // cap only the nearly singular bulk response for this approximation.
        let poisson = min(0.4999, material.poissonRatio)
        let lambda = poisson / ((1 + poisson) * (1 - 2 * poisson))
        let mu = 0.5 / (1 + poisson)
        func gradient(_ a: RitzPower, _ b: RitzPower, _ i: Int, _ j: Int) -> Double {
            let degree = a.degrees[i] * b.degrees[j]
            if degree == 0 { return 0 }
            let key = a.key + b.key - RitzPower.steps[i] - RitzPower.steps[j]
            return Double(degree) * moments[key] / (halfSize[i] * halfSize[j])
        }
        let m = n - 6
        var stiffness = RitzMatrix(m)
        for i in 0..<m {
            let p = basis[i+6][0].index, a = terms[p/3], u = p % 3
            for j in 0...i {
                let q = basis[j+6][0].index, b = terms[q/3], v = q % 3
                var value = lambda * gradient(a,b,u,v) + mu * gradient(a,b,v,u)
                if u == v {
                    for axis in 0..<3 { value += mu * gradient(a,b,axis,axis) }
                }
                stiffness[i,j] = value
            }
        }
        // With K = LLᵀ and W = L⁻¹, the eigenvalues of W M Wᵀ
        // are reciprocal squared frequencies in reference units. The
        // flexible modes are the largest roots, preserving the soft
        // response even when a thin part has very stiff higher modes.
        let w = try stiffness.whiten()
        var temp = RitzMatrix(m), problem = RitzMatrix(m)
        for i in 0..<m {
            if i.isMultiple(of: 16) { try Task.checkCancellation() }
            for k in 0...i {
                let weight = w[i,k]
                if weight == 0 { continue }
                for j in 0..<m { temp[i,j] += weight * gram[k+6,j+6] }
            }
            for j in 0...i {
                var sum = 0.0
                for k in 0...j { sum += temp[i,k] * w[j,k] }
                problem[i,j] = sum
                problem[j,i] = sum
            }
        }
        // Trial fields are ordered by total degree. Lower Cholesky
        // elimination preserves that nesting, so the leading block is
        // the exact coarser problem. Step down by two to catch modes
        // with parity that ignores every other polynomial degree.
        var coarse = [Double]()
        if order >= 4 {
            let size = 3 * RitzPower.through(order-2).count - 6
            var prior = RitzMatrix(size)
            for i in 0..<size {
                for j in 0...i { prior[i,j] = problem[i,j] }
            }
            coarse = try prior.eigenvectors(count: count, largest: true).map(\.value)
        }
        let spectrum = try problem.eigenvectors(count: count, largest: true)
        let units = material.waveSpeed / (2 * .pi)
        let modes = try spectrum.map { root in
            guard root.value > 0 else { throw ModelingError("The modal stiffness lost precision. Try a lower order.") }
            var weights = [Double](repeating: 0, count: n)
            for i in 0..<m {
                for j in 0...i { weights[j+6] += root.vector[i] * w[i,j] }
            }
            for k in stride(from: 5, through: 0, by: -1) {
                for i in (k+1)..<n { weights[k] -= weights[i] * gram[i,k] }
            }
            var coefficients = [D3](repeating: .zero, count: terms.count)
            let norm = sqrt(mass * root.value)
            for j in 0..<n {
                for term in basis[j] {
                    let value = term.weight * weights[j] / norm
                    coefficients[term.index/3] += axes[term.index % 3] * value
                }
            }
            return MeshModes.Mode(frequencyHz: units / sqrt(root.value), coefficients: coefficients)
        }
        guard !coarse.isEmpty else { return (modes, nil) }
        let changes = zip(spectrum, coarse).map { sqrt($1 / $0.value) - 1 }
        return (modes, MeshModes.Refinement(referenceOrder: order-2, relativeFrequencyChanges: changes))
    }
}
