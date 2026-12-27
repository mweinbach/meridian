import Foundation
import Dispatch

/// A page is a set of render-ready static batches, relative to one Double
/// origin. Only the owner installs completed tickets, never the geometry worker.
struct WorldPage: Sendable {
    enum Level: Sendable { case detail, proxy }
    static let box = Mesh.cube()
    let batches: [Draw]

    private struct Surface: Hashable {
        let color: V3
        let metallic, roughness: Float
        let albedo, normal, orm: ObjectIdentifier?
        let forked: Bool

        init(_ material: Material) {
            color = material.color
            metallic = material.metallic
            roughness = material.roughness
            albedo = material.albedo.map(ObjectIdentifier.init)
            normal = material.normalMap.map(ObjectIdentifier.init)
            orm = material.orm.map(ObjectIdentifier.init)
            forked = material.forked
        }
    }

    private struct Batch {
        let material: Material
        var vertices = [Vertex]()
        var indices = [UInt32]()

        mutating func append(_ prop: WorldProp, origin: D3, level: Level) {
            let mesh = prop.geometry(level)
            let box = level == .proxy && mesh === WorldPage.box
            let base = UInt32(vertices.count)
            // Subtract the page origin before reducing precision. Bake normals
            // with the inverse transpose, including nonuniform object scale.
            let displacement = prop.position - origin
            let center = prop.bounds.center - origin
            let span = pointwiseMax(prop.bounds.high - prop.bounds.low, D3(repeating: 0.001))
            for var v in mesh.vertices {
                if box {
                    v.position = V3(center + D3(v.position) * span)
                } else {
                    v.position = V3(displacement + prop.basis.rotate(D3(v.position) * prop.scale))
                    v.normal = normalized(V3(prop.basis.rotate(D3(v.normal) / prop.scale)))
                }
                vertices.append(v)
            }
            for index in mesh.indices { indices.append(base + index) }
        }
    }

    init(_ cell: WorldCell, level: Level) {
        var slots = [Surface: Int]()
        var groups = [Batch]()
        for prop in cell.props {
            let material = level == .detail ? prop.material : prop.proxyMaterial
            let key = Surface(material)
            let index = slots[key] ?? groups.count
            if index == groups.count {
                slots[key] = index
                groups.append(Batch(material: material))
            }
            groups[index].append(prop, origin: cell.bounds.center, level: level)
        }
        batches = groups.map {
            Draw(mesh: Mesh(vertices: $0.vertices, indices: $0.indices), material: $0.material, offset: .zero)
        }
    }
}

extension WorldProp {
    func geometry(_ level: WorldPage.Level) -> Mesh {
        if level == .detail { return source }
        return source.detailLevels.last?.mesh ?? WorldPage.box
    }
}

/// Jobs never hold a Game, a solver or a callback into a cache. Replacing a
/// level simply releases its tickets. A queued ticket that lost its last
/// owner need not even start. Publication and polling share only this slot.
final class WorldTicket: @unchecked Sendable {
    static let worker = DispatchQueue(label: "Meridian.world.cells", qos: .utility)
    private let lock = NSLock()
    private let input: WorldCell
    private var result: WorldPage?

    init(_ cell: WorldCell, level: WorldPage.Level) {
        input = cell
        Self.worker.async { [weak self] in
            guard let cell = self?.input else { return }
            let page = WorldPage(cell, level: level)
            self?.publish(page)
        }
    }

    private func publish(_ page: WorldPage) { lock.withLock { result = page } }
    func poll() -> WorldPage? { lock.withLock { result } }
}
