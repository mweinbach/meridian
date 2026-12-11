import Foundation

/// Grounded agents use the traveler's standing cylinder, step height and grade
/// limit. The search lattice is local to the start, including in remote sectors.
public struct NavigationPath: Codable, Equatable, Sendable {
    public let points: [D3]
    public let distance: Double
    public let expanded: Int
}

public enum NavigationError: Error, Equatable { case invalidQuery, noSupport, unreachable, searchLimit }

struct WalkSurface {
    let point: D3
    let support: String?
}

extension Game {
    /// Test headroom and supporting surface together. A bridge and the ground
    /// beneath it are distinct nodes, even at the same horizontal coordinates.
    func walkSurface(_ p: D3, horizontal: Double) -> WalkSurface? {
        guard p.inWorld else { return nil }
        let grade = horizontal * 1.12 + 0.003
        let ground = groundHeight(x: p.x, z: p.z) ?? -.infinity
        if ground > p.y + (horizontal == 0 ? 0.32 : grade) { return nil }
        var floor = ground, ceiling = Double.infinity, support: String?
        let rise = max(0.32, grade), drop = max(0.48, grade)
        let height = CharacterController.height
        collisionIndex.visit(self, low: p - D3(0.31, drop, 0.31), high: p + D3(0.31, height + rise, 0.31)) { entity in
            guard entity.body?.kind != .trigger, entity.fragment == nil || entity.scale.max() >= 0.42,
                  let span = CharacterObstacle(entity).span(p, 0.31) else { return }
            if span.top <= p.y + rise {
                if span.top > floor || (span.top == floor && entity.id < (support ?? entity.id)) {
                    floor = span.top
                    support = entity.id
                }
            } else { ceiling = min(ceiling, span.clearance) }
        }
        guard floor >= p.y - drop, floor <= ceiling + 1e-6, !terrainEnabled || floor >= -0.48 else { return nil }
        return WalkSurface(point: D3(p.x, floor, p.z), support: support)
    }

    /// Subdivide below the controller radius even on a smoothed segment, so
    /// diagonal shortcuts cannot tunnel through a thin or rotated obstacle.
    func walkSegment(from start: D3, toward end: D3) -> WalkSurface? {
        let delta = end - start, distance = hypot(delta.x, delta.z)
        let count = max(1, Int(ceil(distance / 0.15)))
        var foot = WalkSurface(point: start, support: nil)
        for i in 1...count {
            let t = Double(i) / Double(count)
            let p = D3(start.x + delta.x * t, foot.point.y, start.z + delta.z * t)
            guard let next = walkSurface(p, horizontal: distance / Double(count)) else { return nil }
            foot = next
        }
        return foot
    }

    /// A* over connected support layers, followed by collision-checked
    /// line-of-sight simplification. No navigation bake or render pass required.
    public func findPath(from start: D3, to destination: D3, cellSize: Double = 0.55,
                         maxExpanded: Int = 4096) throws -> NavigationPath {
        guard start.inWorld, destination.inWorld, (0.2...1.5).contains(cellSize), (1...32768).contains(maxExpanded),
              (destination - start).norm <= 512 else { throw NavigationError.invalidQuery }
        guard let origin = walkSurface(start, horizontal: 0)?.point,
              let goal = walkSurface(destination, horizontal: 0)?.point else { throw NavigationError.noSupport }
        func visible(_ a: D3, _ b: D3) -> Bool {
            guard let hit = walkSegment(from: a, toward: b) else { return false }
            return abs(hit.point.y - b.y) < 0.004
        }
        if visible(origin, goal) {
            return NavigationPath(points: [origin, goal], distance: (goal - origin).norm, expanded: 0)
        }
        var open = RouteHeap()
        var nodes = [RouteNode(point: origin, x: 0, z: 0, cost: 0, parent: -1)]
        var best = [nodes[0].cell: 0]
        open.push(index: 0, score: (goal - origin).norm)
        var expanded = 0
        let neighbors = [(0, -1), (1, 0), (0, 1), (-1, 0), (1, -1), (1, 1), (-1, 1), (-1, -1)]
        while let index = open.pop() {
            let node = nodes[index]
            guard best[node.cell] == index else { continue }
            guard expanded < maxExpanded else { throw NavigationError.searchLimit }
            expanded += 1
            let gap = goal - node.point
            if hypot(gap.x, gap.z) <= cellSize * 1.5 && visible(node.point, goal) {
                var reverse = [goal], cursor = index
                while cursor != -1 {
                    reverse.append(nodes[cursor].point)
                    cursor = nodes[cursor].parent
                }
                var points = [origin], current = reverse.count - 1, distance = 0.0
                while current > 0 {
                    var next = max(0, current - 16)
                    while next + 1 < current && !visible(reverse[current], reverse[next]) { next += 1 }
                    distance += (reverse[next] - reverse[current]).norm
                    points.append(reverse[next])
                    current = next
                }
                return NavigationPath(points: points, distance: distance, expanded: expanded)
            }
            for (dx, dz) in neighbors {
                let x = node.x + dx, z = node.z + dz
                let candidate = origin + D3(Double(x) * cellSize, 0, Double(z) * cellSize)
                guard let endpoint = walkSegment(from: node.point, toward: candidate)?.point else { continue }
                let cost = node.cost + (endpoint - node.point).norm
                let next = RouteNode(point: endpoint, x: x, z: z, cost: cost, parent: index)
                if let old = best[next.cell], nodes[old].cost <= cost + 1e-8 { continue }
                best[next.cell] = nodes.count
                open.push(index: nodes.count, score: cost + (goal - endpoint).norm)
                nodes.append(next)
            }
        }
        throw NavigationError.unreachable
    }
}

private struct RouteNode {
    let point: D3
    let x, z: Int
    let cost: Double
    let parent: Int
    var cell: SIMD3<Int> { SIMD3(x, Int((point.y * 1000).rounded()), z) }
}

/// Insertion order resolves equal costs, including symmetric detours.
private struct RouteHeap {
    private var items = [(Double, Int)]()

    mutating func push(index: Int, score: Double) {
        var i = items.count
        items.append((score, index))
        while i > 0 {
            let parent = (i - 1) / 2
            if items[parent] <= items[i] { break }
            items.swapAt(parent, i)
            i = parent
        }
    }

    mutating func pop() -> Int? {
        guard let result = items.first?.1 else { return nil }
        let tail = items.removeLast()
        if items.isEmpty { return result }
        items[0] = tail
        var i = 0
        while i * 2 + 1 < items.count {
            var child = i * 2 + 1
            if child + 1 < items.count && items[child + 1] < items[child] { child += 1 }
            if items[i] <= items[child] { break }
            items.swapAt(i, child)
            i = child
        }
        return result
    }
}
