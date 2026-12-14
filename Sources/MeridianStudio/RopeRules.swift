#if os(macOS)
import Foundation
import Meridian

/// The rules behind making and shaping a rope in Studio. A rope's path is
/// stored in its entity's own axes; the panel and the viewport show and move
/// its points in the world.
enum RopeRules {
    static let defaultSegments = 24, pointLimit = 64, segmentLimit = 2048
    /// A new rope is this much longer than the gap between its ends, so it hangs.
    static let slack = 1.25

    /// A rope between two points in front of the camera, two metres apart,
    /// held in place at both ends and hanging between them.
    static func make(_ id: String, camera: Camera) -> Entity {
        let center = millimetres(camera.position + D3(camera.forward) * 5)
        let across = D3(camera.right)
        let a = center - across, b = center + across
        var entity = Entity(id: id, position: a, color: V3(0.85, 0.75, 0.5))
        let path = DeformableRope(points: [.zero, b - a], segments: defaultSegments, length: 2 * slack)
        entity.deformable = Deformable(kind: .rope, pins: [DeformablePin(vertices: [0]),
                                                            DeformablePin(vertices: [defaultSegments])], rope: path)
        return entity
    }

    /// A point rounded to the millimetre, so the panel's fields stay readable.
    static func millimetres(_ p: D3) -> D3 { (p * 1000).rounded(.toNearestOrEven) / 1000 }

    /// The length of the path through its points, in the entity's axes.
    static func length(of path: DeformableRope) -> Double {
        zip(path.points, path.points.dropFirst()).reduce(0) { total, pair in
            let d = pair.1 - pair.0
            return total + (d * d).sum().squareRoot()
        }
    }

    /// The path's points in the world, where the entity stands now.
    static func points(_ world: Entity) -> [D3] {
        guard let path = world.deformable?.rope else { return [] }
        let size = D3(world.scale)
        return path.points.map { world.position + world.rotation.rotate($0 * size) }
    }

    /// A world point in the entity's own axes.
    static func local(_ point: D3, in world: Entity) -> D3 {
        world.rotation.conjugate.rotate(point - world.position) / D3(world.scale)
    }

    /// The rope with its path changed. A set length shorter than the new path
    /// grows to the path, so the rope stays valid and taut.
    static func reshaping(_ item: Entity, _ change: (inout [D3]) -> Void) -> Entity {
        var next = item
        guard var path = item.deformable?.rope else { return item }
        change(&path.points)
        if let length = path.length, length < RopeRules.length(of: path) { path.length = RopeRules.length(of: path) }
        next.deformable?.rope = path
        return next
    }

    static func moving(_ item: Entity, world: Entity, point index: Int, to target: D3) -> Entity {
        reshaping(item) { points in
            guard points.indices.contains(index) else { return }
            points[index] = local(target, in: world)
        }
    }

    /// A point added after `index`: halfway to the next, or beyond the end.
    static func inserting(_ item: Entity, after index: Int) -> Entity {
        reshaping(item) { points in
            guard points.indices.contains(index), points.count < pointLimit else { return }
            let next = index + 1 < points.count ? (points[index] + points[index + 1]) / 2
                : 2 * points[index] - points[index - 1]
            points.insert(next, at: index + 1)
        }
    }

    static func removing(_ item: Entity, point index: Int) -> Entity {
        reshaping(item) { points in
            guard points.indices.contains(index), points.count > 2 else { return }
            points.remove(at: index)
        }
    }

    /// The rope cut into another number of segments. Pins keep their place
    /// along it: the ends stay ends, and the rest move to the nearest particle.
    static func resegmenting(_ item: Entity, to count: Int) -> Entity {
        var next = item
        guard var settings = item.deformable, var path = settings.rope, count != path.segments else { return item }
        let old = path.segments
        path.segments = count
        settings.rope = path
        settings.pins = settings.pins?.map { pin in
            var moved = pin, seen = Set<Int>(), keep = [Int]()
            for (k, vertex) in pin.vertices.enumerated() {
                let placed = vertex >= old ? count : Int((Double(vertex) * Double(count) / Double(old)).rounded())
                if seen.insert(placed).inserted { keep.append(k) }
                moved.vertices[k] = placed
            }
            moved.vertices = keep.map { moved.vertices[$0] }
            moved.offsets = pin.offsets.map { offsets in keep.map { offsets[$0] } }
            return moved
        }
        next.deformable = settings
        return next
    }

    static func length(_ item: Entity, _ value: Double?) -> Entity {
        var next = item
        next.deformable?.rope?.length = value
        return next
    }

    static func sides(_ item: Entity, _ value: Int?) -> Entity {
        var next = item
        next.deformable?.rope?.sides = value == 8 ? nil : value
        return next
    }

    /// Why the engine would refuse this path, in plain words, or nil.
    static func refusal(_ item: Entity) -> String? {
        guard let path = item.deformable?.rope, !path.isValid else { return nil }
        if !(1...segmentLimit).contains(path.segments) { return "A rope has 1 to \(segmentLimit.formatted()) segments." }
        if let sides = path.sides, !(3...32).contains(sides) { return "A rope is drawn with 3 to 32 sides." }
        if let length = path.length, length > RopeRules.length(of: path) * 8 { return "A rope can be at most 8 times as long as its path." }
        return "Two of the rope's points are in the same place. Move one of them apart."
    }

    /// The particle at each end, as a pin names it.
    static func ends(_ item: Entity) -> (start: Int, end: Int)? {
        item.deformable?.rope.map { (0, $0.segments) }
    }
}
#endif
