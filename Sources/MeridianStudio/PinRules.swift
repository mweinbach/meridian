#if os(macOS)
import Foundation
import Meridian

/// The rules behind pinning a cloth, rope or soft body in Studio, kept out of
/// the view so they can be tested. Studio picks particles; a pin names mesh
/// vertices, so each picked particle is named by its first vertex. A particle
/// is held by one pin at most: pinning a picked particle again moves it to
/// the new pin.
enum PinRules {
    enum Hold: Equatable { case pinned, attached }

    /// Which pin holds each particle, and how.
    static func holds(_ settings: Deformable, layout: DeformableLayout) -> [Int: Hold] {
        var result = [Int: Hold]()
        for pin in settings.pins ?? [] {
            let hold: Hold = pin.attach == true ? .attached : .pinned
            for vertex in pin.vertices where layout.particleOfVertex.indices.contains(vertex) {
                result[layout.particleOfVertex[vertex]] = hold
            }
        }
        return result
    }

    /// The first vertex of each particle, which is how a pin names it.
    static func vertexOfParticle(_ layout: DeformableLayout) -> [Int: Int] {
        var result = [Int: Int]()
        for (vertex, particle) in layout.particleOfVertex.enumerated() where result[particle] == nil {
            result[particle] = vertex
        }
        return result
    }

    /// Particles held by one pin.
    static func particles(of pin: DeformablePin, layout: DeformableLayout) -> Set<Int> {
        Set(pin.vertices.compactMap { layout.particleOfVertex.indices.contains($0) ? layout.particleOfVertex[$0] : nil })
    }

    /// The settings with the picked particles let go by every pin. A pin left
    /// holding nothing is removed; one that keeps some keeps their offsets.
    static func releasing(_ settings: Deformable, _ picked: Set<Int>, layout: DeformableLayout) -> Deformable {
        var next = settings
        var pins = [DeformablePin]()
        for pin in settings.pins ?? [] {
            var kept = pin
            let keep = pin.vertices.indices.filter { k in
                let v = pin.vertices[k]
                return !(layout.particleOfVertex.indices.contains(v) && picked.contains(layout.particleOfVertex[v]))
            }
            guard !keep.isEmpty else { continue }
            kept.vertices = keep.map { pin.vertices[$0] }
            kept.offsets = pin.offsets.map { offsets in keep.map { offsets[$0] } }
            pins.append(kept)
        }
        next.pins = pins.isEmpty ? nil : pins
        return next
    }

    /// The settings with one new pin holding the picked particles: in place
    /// when `to` is nil, following `to` (or its `joint`), or tied to it both
    /// ways with `attach`. The picked particles leave any pin they were in.
    static func pinning(_ settings: Deformable, _ picked: Set<Int>, layout: DeformableLayout,
                        to: String? = nil, joint: String? = nil, attach: Bool = false) -> Deformable {
        var next = releasing(settings, picked, layout: layout)
        let names = vertexOfParticle(layout)
        let vertices = picked.sorted().compactMap { names[$0] }
        guard !vertices.isEmpty else { return settings }
        let pin = DeformablePin(vertices: vertices, to: to, joint: to == nil || attach ? nil : joint,
                                attach: to != nil && attach ? true : nil)
        next.pins = (next.pins ?? []) + [pin]
        return next
    }

    static func removing(_ settings: Deformable, pin index: Int) -> Deformable {
        var next = settings
        guard var pins = settings.pins, pins.indices.contains(index) else { return settings }
        pins.remove(at: index)
        next.pins = pins.isEmpty ? nil : pins
        return next
    }

    /// What a pin holds on to, in words.
    static func target(_ pin: DeformablePin) -> String {
        guard let to = pin.to else { return "Held in place" }
        if pin.attach == true { return "Attached to \(to)" }
        if let joint = pin.joint { return "Follows \(to) · \(joint)" }
        return "Follows \(to)"
    }

    /// Objects a pin can follow: everything but the deformable itself and its own descendants.
    static func targets(for id: String, in game: Game) -> [String] {
        game.entities.keys.filter { key in
            var node: String? = key
            while let current = node {
                if current == id { return false }
                node = game.entities[current]?.parent
            }
            return true
        }.sorted()
    }

    /// Joints of a target that is a rigged model, for a pin that follows one.
    static func joints(of target: String?, in game: Game) -> [String] {
        guard let mesh = target.flatMap({ game.entities[$0]?.mesh }) else { return [] }
        return game.model(mesh)?.jointNames ?? []
    }

    /// The particle nearest the pointer on screen, within `reach` pixels.
    static func nearest(_ points: [D3], at p: V2, view: ViewRays, reach: Float) -> Int? {
        var best: (index: Int, distance: Float)?
        for (i, point) in points.enumerated() {
            guard let q = view.project(point) else { continue }
            let d = q - p, distance = (d.x * d.x + d.y * d.y).squareRoot()
            if distance <= reach, distance < best?.distance ?? .infinity { best = (i, distance) }
        }
        return best?.index
    }

    /// Particles whose screen position lies in the rectangle between two pixels.
    static func inside(_ points: [D3], from a: V2, to b: V2, view: ViewRays) -> Set<Int> {
        let low = pointwiseMin(a, b), high = pointwiseMax(a, b)
        var found = Set<Int>()
        for (i, point) in points.enumerated() {
            guard let q = view.project(point), q.x >= low.x, q.x <= high.x, q.y >= low.y, q.y <= high.y else { continue }
            found.insert(i)
        }
        return found
    }

    /// A click or box combined with what was picked: replace, add with Shift, toggle with Command.
    static func combine(_ current: Set<Int>, _ found: Set<Int>, mode: SelectMode) -> Set<Int> {
        switch mode {
        case .replace: found
        case .extend: current.union(found)
        case .toggle: current.symmetricDifference(found)
        }
    }
}
#endif
