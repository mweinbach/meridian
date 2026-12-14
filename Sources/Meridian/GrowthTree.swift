import Foundation

/// A generation of branches with every default filled in and checked.
struct GrowthGeneration: Sendable {
    var count, whorl: Int
    var start, end, length, falloff, radius, angle, chance: Float
    var arrangement: String
    var habit: GrowthHabit

    static let arrangements = ["spiral", "alternate", "opposite", "whorl"]

    init(_ level: GrowthLevel, name: String, root: Bool) throws {
        func value(_ v: Float?, _ fallback: Float, _ range: ClosedRange<Float>, _ field: String) throws -> Float {
            let x = v ?? fallback
            guard x.isFinite, range.contains(x) else { throw ModelingError("\(name).\(field) must be within \(range.lowerBound)...\(range.upperBound)") }
            return x
        }
        count = level.count ?? 5
        guard (0...64).contains(count) else { throw ModelingError("\(name).count must be within 0...64") }
        whorl = level.whorl ?? (root ? max(1, count) : 3)
        guard (1...16).contains(whorl) else { throw ModelingError("\(name).whorl must be within 1...16") }
        start = try value(level.start, root ? 0 : 0.3, 0...1, "start")
        end = try value(level.end, root ? 0.03 : 0.95, start...1, "end")
        length = try value(level.length, root ? 0.3 : 0.55, 0.01...4, "length")
        falloff = try value(level.falloff, root ? 0 : 0.3, 0...1, "falloff")
        radius = try value(level.radius, 0.55, 0.05...1, "radius")
        angle = try value(level.angle, root ? 1.9 : 0.85, 0...Float.pi, "angle")
        chance = try value(level.chance, 1, 0...1, "chance")
        arrangement = level.arrangement ?? (root ? "whorl" : "spiral")
        guard GrowthGeneration.arrangements.contains(arrangement) else {
            throw ModelingError("\(name).arrangement is one of: \(GrowthGeneration.arrangements.joined(separator: ", "))")
        }
        let segments = level.segments ?? 6
        guard (1...64).contains(segments) else { throw ModelingError("\(name).segments must be within 1...64") }
        habit = GrowthHabit(segments: segments, randomness: try value(level.randomness, 0.15, 0...2, "randomness"),
                            gravity: try value(level.gravity, root ? 0.6 : 0.1, 0...4, "gravity"),
                            phototropism: try value(level.phototropism, root ? 0 : 0.15, 0...4, "phototropism"),
                            taper: try value(level.taper, root ? 0.15 : 0.3, 0.01...1, "taper"))
    }

    /// Where the `j`th of `count` children sits: a fraction along the parent and a turn round it.
    func place(_ j: Int, of count: Int, phase: Float, random: inout GrowthRandom) -> (along: Float, turn: Float, slot: Float) {
        let per = arrangement == "whorl" ? whorl : arrangement == "opposite" ? 2 : 1
        let group = j / per, slot = j % per, groups = (count + per - 1) / per
        let jitter = random.signed() * habit.randomness * 0.3
        let u = max(0, min(1, groups > 1 ? (Float(group) + 0.5 + jitter) / Float(groups) : 0.5 + jitter * 0.5))
        var turn: Float
        switch arrangement {
        case "alternate": turn = Float(j) * .pi
        case "opposite": turn = Float(group) * .pi / 2 + Float(slot) * .pi
        case "whorl": turn = Float(group) * .pi / Float(whorl) + Float(slot) * 2 * .pi / Float(whorl)
        default: turn = Float(j) * 2.399_963
        }
        turn += phase + random.signed() * habit.randomness * 0.3
        return (start + (end - start) * u, turn, u)
    }
}

extension GrowthRecipe {
    /// Grow every branch: the trunks, then each level along the one before,
    /// then the roots. Branches are listed parents first.
    func skeleton() throws -> [GrowthBranch] {
        var random = GrowthRandom(seed ?? 0)
        let t = trunk ?? GrowthTrunk()
        func value(_ v: Float?, _ fallback: Float, _ range: ClosedRange<Float>, _ field: String) throws -> Float {
            let x = v ?? fallback
            guard x.isFinite, range.contains(x) else { throw ModelingError("trunk.\(field) must be within \(range.lowerBound)...\(range.upperBound)") }
            return x
        }
        let tall = try value(t.length, 3, 0.001...1000, "length"), radius = try value(t.radius, 0.15, 0.0005...100, "radius")
        let segments = t.segments ?? 10, stems = t.count ?? 1
        guard (1...256).contains(segments) else { throw ModelingError("trunk.segments must be within 1...256") }
        guard (1...16).contains(stems) else { throw ModelingError("trunk.count must be within 1...16") }
        let habit = GrowthHabit(segments: segments, randomness: try value(t.randomness, 0.05, 0...2, "randomness"),
                                gravity: try value(t.gravity, 0, 0...4, "gravity"), phototropism: try value(t.phototropism, 0, 0...4, "phototropism"),
                                taper: try value(t.taper, 0.3, 0.01...1, "taper"), flare: try value(t.flare, 0, 0...4, "flare"))
        let spread = try value(t.spread, 0.3, 0...Float.pi / 2, "spread"), up = t.direction ?? V3(0, 1, 0)
        guard length(up) > 1e-6 else { throw ModelingError("trunk.direction must not be zero") }
        let shape = try envelope.map(GrowthRecipe.shape)
        var branches: [GrowthBranch] = []
        if let path = t.points {
            guard (2...FormNode.maximumPoints).contains(path.count), stems == 1 else {
                throw ModelingError("trunk.points takes 2...\(FormNode.maximumPoints) positions, with one stem")
            }
            let trunk = GrowthBranch(level: 0, parent: -1, points: path, radii: [Float](repeating: radius, count: path.count))
            guard trunk.length > 0 else { throw ModelingError("trunk.points must not all be the same point") }
            let radii = trunk.along.map { radius * (1 - (1 - habit.taper) * $0 / trunk.length) }
            branches.append(GrowthBranch(level: 0, parent: -1, points: path, radii: radii))
        } else {
            let phase = random.unit() * 2 * .pi
            let side = normalized(abs(normalized(up).y) < 0.9 ? cross(up, V3(0, 1, 0)) : cross(up, V3(1, 0, 0)))
            for k in 0..<stems {
                var direction = normalized(up)
                if stems > 1 {
                    let turn = phase + Float(k) * 2 * .pi / Float(stems)
                    let away = side * cosf(turn) + cross(normalized(up), side) * sinf(turn)
                    direction = normalized(direction * cosf(spread) + away * sinf(spread))
                }
                if let stem = GrowthBranch.grow(level: 0, parent: -1, base: .zero, direction: direction, length: tall, radius: radius,
                                                habit: habit, envelope: shape, random: &random) {
                    branches.append(stem)
                }
            }
        }
        guard !branches.isEmpty else { throw ModelingError("No trunk fits in the envelope. Move or enlarge it to hold the foot of the trunk") }
        let trunks = Array(branches.indices)
        var parents = trunks
        guard (levels?.count ?? 0) <= GrowthRecipe.maximumLevels else { throw ModelingError("A growth has at most \(GrowthRecipe.maximumLevels) levels") }
        for (i, level) in (levels ?? []).enumerated() {
            let generation = try GrowthGeneration(level, name: "levels[\(i)]", root: false)
            parents = try sprout(parents, generation, level: i + 1, envelope: shape, into: &branches, random: &random)
        }
        if let roots {
            _ = try sprout(trunks, try GrowthGeneration(roots, name: "roots", root: true), level: -1, envelope: nil, into: &branches, random: &random)
        }
        return branches
    }

    /// Grow one generation of children along every parent, and return their indices.
    private func sprout(_ parents: [Int], _ generation: GrowthGeneration, level: Int, envelope: GrowthShape?,
                        into branches: inout [GrowthBranch], random: inout GrowthRandom) throws -> [Int] {
        var made: [Int] = []
        for p in parents {
            let parent = branches[p], phase = random.unit() * 2 * .pi
            var count = generation.count
            if generation.habit.randomness > 0 {
                count = max(0, Int((Float(count) * (1 + generation.habit.randomness * 0.3 * random.signed())).rounded()))
            }
            for j in 0..<count {
                let grows = random.unit() < generation.chance
                let spot = generation.place(j, of: count, phase: phase, random: &random)
                let frame = parent.at(spot.along)
                let tilt = generation.angle * (1 + generation.habit.randomness * 0.25 * random.signed())
                let side = frame.normal * cosf(spot.turn) + cross(frame.tangent, frame.normal) * sinf(spot.turn)
                let direction = frame.tangent * cosf(tilt) + side * sinf(tilt)
                let size = generation.length * parent.length * (1 - generation.falloff * spot.slot)
                    * (1 + generation.habit.randomness * 0.3 * random.signed())
                guard grows, size > 0 else { continue }
                if let envelope, !envelope.contains(frame.point) { continue }
                let radius = min(generation.radius, 0.9) * frame.radius
                guard let child = GrowthBranch.grow(level: level, parent: p, base: frame.point, direction: direction, length: size,
                                                    radius: radius, habit: generation.habit, envelope: envelope, random: &random) else { continue }
                guard branches.count < GrowthRecipe.maximumBranches else {
                    throw ModelingError("The growth has more than \(GrowthRecipe.maximumBranches) branches. Use fewer levels or a smaller count")
                }
                made.append(branches.count)
                branches.append(child)
            }
        }
        return made
    }

    static func shape(_ e: GrowthEnvelope) throws -> GrowthShape {
        guard let kind = GrowthShape.Kind(rawValue: e.kind ?? "ellipsoid") else {
            throw ModelingError("envelope.kind is one of: \(GrowthShape.Kind.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        guard let size = e.size, (0..<3).allSatisfy({ size[$0] > 0 && size[$0] <= 100_000 }) else {
            throw ModelingError("envelope.size is the full [width, height, depth], each above zero")
        }
        return GrowthShape(kind: kind, center: e.center ?? V3(0, size.y * 0.5, 0), half: size * 0.5)
    }
}
