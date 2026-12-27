import Foundation

public enum SketchUnit: String, Codable, Sendable, CaseIterable {
    case mm, cm, m, inch = "in", ft

    public var meters: Double {
        switch self {
        case .mm: 0.001
        case .cm: 0.01
        case .m: 1
        case .inch: 0.0254
        case .ft: 0.3048
        }
    }

    /// A bare number uses the sketch's unit. Keep the entered text in the recipe.
    public func dimension(_ text: String) throws -> Double {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = input.reversed().prefix(while: { $0.isLetter }).reversed()
        let number = input.dropLast(suffix.count).trimmingCharacters(in: .whitespaces)
        let unit = suffix.isEmpty ? self : Self(rawValue: String(suffix))
        guard let unit, let value = Double(number), value.isFinite, abs(value * unit.meters) <= 1e6 else {
            throw ModelingError("Invalid dimension ‘\(text)’. Enter a number with mm, cm, m, in or ft.")
        }
        return value * unit.meters / meters
    }
}

public struct SketchConstraint: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case fixed, coincident, horizontal, vertical, parallel, perpendicular, length

        public var pointCount: Int {
            switch self {
            case .fixed: 1
            case .parallel, .perpendicular: 4
            default: 2
            }
        }
    }

    public var kind: Kind
    /// Point indices. For a pair of lines, [start1, end1, start2, end2].
    public var points: [Int]
    public var value: String?

    public init(_ kind: Kind, _ points: [Int], _ value: String? = nil) {
        self.kind = kind
        self.points = points
        self.value = value
    }
}

public struct SketchSolution: Encodable, Sendable, Equatable {
    /// Solved coordinates in the sketch's unit. The recipe retains the original seeds and lock positions.
    public let points: [V2]
    public let degreesOfFreedom, redundantEquations: Int

    public var status: String {
        var text = degreesOfFreedom == 0 ? "Fully constrained" : "Underconstrained · \(degreesOfFreedom) free coordinates"
        if redundantEquations > 0 { text += " · \(redundantEquations) redundant equations" }
        return text
    }
}

extension SolidSketch {
    /// Project the driving equations onto their independent rows. This also gives
    /// the local rank, without counting a shared endpoint twice or assuming every
    /// entered dimension removes another degree of freedom.
    public func solve() throws -> SketchSolution {
        // Drafts may be empty. The feature builder checks its required path length.
        guard points.count <= 64, constraints.count <= 128,
              points.allSatisfy({ abs(Double($0.x) * unit.meters) <= 1e6 && abs(Double($0.y) * unit.meters) <= 1e6 }) else {
            throw ModelingError("Use at most 64 finite sketch points within ±1000000 m and at most 128 constraints.")
        }
        let targets = try constraints.enumerated().map { i, rule -> Double in
            guard rule.points.count == rule.kind.pointCount, rule.points.allSatisfy(points.indices.contains) else {
                throw ModelingError("Constraint \(i) (\(rule.kind.rawValue)) needs \(rule.kind.pointCount) point indices in 0..<\(points.count).")
            }
            if rule.kind == .length {
                guard let text = rule.value else { throw ModelingError("Enter a dimension for length \(i).") }
                let value = try unit.dimension(text)
                guard value > 0 else {
                    throw ModelingError("Length \(i) needs a positive dimension.")
                }
                return value
            }
            guard rule.value == nil else { throw ModelingError("Only a length takes a value (constraint \(i)).") }
            return 0
        }
        let seeds = points.map { D2($0) }
        var p = seeds
        let width = p.count * 2
        let tolerance = 1e-10 / unit.meters
        var worst = 0
        for _ in 0..<24 {
            var basis: [[Double]] = [], step = Array(repeating: 0.0, count: width)
            var error = 0.0, count = 0
            // Modified Gram-Schmidt on the linearized constraints. The step
            // starts at zero, so unconstrained motion stays close to the seeds.
            func equation(_ index: Int, _ residual: Double, _ terms: [(Int, D2)]) {
                count += 1
                if abs(residual) > error { error = abs(residual); worst = index }
                var row = Array(repeating: 0.0, count: width)
                for (point, derivative) in terms {
                    row[point * 2] += derivative.x
                    row[point * 2 + 1] += derivative.y
                }
                var change = -residual
                for j in row.indices { change -= row[j] * step[j] }
                for direction in basis {
                    var weight = 0.0
                    for j in row.indices { weight += row[j] * direction[j] }
                    if weight != 0 { for j in row.indices { row[j] -= weight * direction[j] } }
                }
                let norm = row.reduce(0.0) { $0 + $1 * $1 }.squareRoot()
                guard norm > 1e-9 else { return }
                for j in row.indices {
                    row[j] /= norm
                    step[j] += row[j] * (change / norm)
                }
                basis.append(row)
            }
            let x = D2(1, 0), y = D2(0, 1)
            for (i, rule) in constraints.enumerated() {
                let ids = rule.points, a = ids[0]
                if rule.kind == .fixed {
                    let delta = p[a] - seeds[a]
                    equation(i, delta.x, [(a, x)])
                    equation(i, delta.y, [(a, y)])
                    continue
                }
                let b = ids[1], u = p[b] - p[a]
                switch rule.kind {
                case .fixed: break
                case .coincident, .horizontal, .vertical:
                    if rule.kind != .horizontal { equation(i, u.x, [(a, -x), (b, x)]) }
                    if rule.kind != .vertical { equation(i, u.y, [(a, -y), (b, y)]) }
                case .length:
                    let length = hypot(u.x, u.y)
                    guard length > tolerance else { throw ModelingError("Length \(i) has coincident endpoints. Separate them first.") }
                    let direction = u / length
                    equation(i, length - targets[i], [(a, -direction), (b, direction)])
                case .parallel, .perpendicular:
                    let c = ids[2], d = ids[3], v = p[d] - p[c]
                    let scale = max(hypot(u.x, u.y), hypot(v.x, v.y))
                    guard min(hypot(u.x, u.y), hypot(v.x, v.y)) > tolerance else {
                        throw ModelingError("Constraint \(i) needs two nonzero lines.")
                    }
                    let du = (rule.kind == .parallel ? D2(v.y, -v.x) : v) / scale
                    let dv = (rule.kind == .parallel ? D2(-u.y, u.x) : u) / scale
                    equation(i, (u * du).sum(), [(a, -du), (b, du), (c, -dv), (d, dv)])
                }
            }
            if error <= tolerance {
                return SketchSolution(points: p.map { V2($0) }, degreesOfFreedom: width - basis.count,
                                      redundantEquations: count - basis.count)
            }
            for i in p.indices {
                p[i] += D2(step[2 * i], step[2 * i + 1])
                guard abs(p[i].x * unit.meters) <= 1e6, abs(p[i].y * unit.meters) <= 1e6 else {
                    throw ModelingError("Constraint \(worst) drove the sketch out of range. Check dimensions and locks.")
                }
            }
        }
        throw ModelingError("Conflicting or overconstrained sketch near constraint \(worst) (\(constraints[worst].kind.rawValue)). Check dimensions and locks.")
    }
}
