#if os(macOS)
import Foundation
import Meridian

/// The rules behind the inspector's collider section, kept out of the view so
/// they can be tested: which settings a shape takes, what a change of shape
/// keeps, why the engine would refuse it, and what its report says.
enum ColliderRules {
    typealias Shape = Meridian.Body.Shape

    /// Menu titles, in the order the menu lists them.
    static func title(_ shape: Shape) -> String {
        switch shape {
        case .box: "Box"
        case .sphere: "Sphere"
        case .capsule: "Capsule"
        case .cylinder: "Cylinder"
        case .hull: "Hull of the mesh"
        case .decomposed: "Convex pieces of the mesh"
        case .concave: "Concave solid"
        case .mesh: "Triangle mesh"
        }
    }

    static func takesAxis(_ shape: Shape?) -> Bool { shape == .capsule || shape == .cylinder }
    static func takesCorners(_ shape: Shape?) -> Bool { shape == .hull || takesPieces(shape) }
    static func takesPieces(_ shape: Shape?) -> Bool { shape == .decomposed || shape == .concave }
    static func takesSides(_ shape: Shape?) -> Bool { shape == .mesh }

    /// The entity with a new collider. Settings the new shape does not take are
    /// dropped, as the engine requires, and an empty set is removed.
    static func changing(_ item: Entity, to shape: Shape) -> Entity {
        var next = item
        guard var body = next.body else { return next }
        body.shape = shape == .box && item.body?.shape == nil ? nil : shape
        var settings = body.collider ?? ColliderSettings()
        if !takesAxis(shape) { settings.axis = nil }
        if !takesCorners(shape) { settings.vertices = nil }
        if !takesPieces(shape) { settings.parts = nil }
        if !takesSides(shape) { settings.twoSided = nil }
        if shape != .concave { settings.quality = nil }
        body.collider = settings.isEmpty ? nil : settings
        next.body = body
        return next
    }

    /// The entity with one collider setting changed. A value equal to the
    /// engine's default is stored as absent, so the saved scene stays small.
    static func setting(_ item: Entity, _ change: (inout ColliderSettings) -> Void) -> Entity {
        var next = item
        guard var body = next.body else { return next }
        var settings = body.collider ?? ColliderSettings()
        change(&settings)
        if settings.axis == .y { settings.axis = nil }
        let solid = body.shape == .concave
        if settings.vertices == (solid ? ColliderSettings.solidVertices : ColliderSettings.defaultVertices) { settings.vertices = nil }
        if settings.parts == (solid ? ColliderSettings.solidParts : ColliderSettings.defaultParts) { settings.parts = nil }
        if settings.quality == .balanced { settings.quality = nil }
        if settings.twoSided == false { settings.twoSided = nil }
        body.collider = settings.isEmpty ? nil : settings
        next.body = body
        return next
    }

    /// Why the engine would not accept this collider, in plain words, or nil.
    static func refusal(_ item: Entity, in game: Game) -> String? {
        guard let body = item.body, let shape = body.shape else { return nil }
        if shape == .mesh && body.kind != .kinematic {
            return "A triangle mesh has no inside to push a body out of, so only a kinematic body can use it. "
                + "Use Concave solid for a closed moving mesh."
        }
        if let settings = body.collider, !settings.valid(for: shape) {
            return "Hull corners are 4 to 64 and convex pieces 1 to 32."
        }
        guard shape.needsMesh, let fault = game.colliderFault(for: item) else { return nil }
        switch fault {
        case .noVolume:
            return "This mesh encloses no volume, so it has no hull. Use a triangle mesh for a flat surface, or a box."
        case .noTriangles:
            return "This mesh has no triangle with any area to collide with."
        case .tooManyTriangles(let limit):
            return "Convex pieces are cut from at most \(limit.formatted()) triangles. Simplify the mesh, or use its hull."
        case .openSolid, .nonManifold, .degenerateSolid, .poorFit:
            return fault.message
        }
    }

    /// Readable facts about the collider: its volume and what the engine kept
    /// of the mesh. Lines, so a test can read them as the panel shows them.
    static func summary(_ item: Entity, in game: Game) -> [String] {
        guard let body = item.body else { return [] }
        let shape = body.shape ?? .box
        func metres3(_ v: Double) -> String { v < 0.001 ? String(format: "%.3g L", v * 1000) : String(format: "%.3g m³", v) }
        guard shape.needsMesh else {
            let scale = game.worldEntity(item.id)?.scale ?? item.scale
            return ["Volume \(metres3(body.volume(scale: scale)))"]
        }
        guard let report = game.colliderReport(item.id) else { return [] }
        var lines = [String]()
        switch shape {
        case .hull:
            let corners = report.parts?.first?.vertices ?? 0
            lines.append("Volume \(metres3(report.volume)) · \(corners) corners kept")
            if let error = report.error, error > 1e-6 {
                lines.append(String(format: "Some mesh points lie up to %.3g mm outside the hull. Allow more corners to fit closer.", error * 1000))
            }
        case .decomposed, .concave:
            let parts = report.parts ?? []
            let corners = parts.map(\.vertices)
            lines.append("Volume \(metres3(report.volume)) · \(parts.count) convex piece\(parts.count == 1 ? "" : "s")")
            if let low = corners.min(), let high = corners.max() {
                lines.append(low == high ? "\(low) corners each" : "\(low) to \(high) corners each")
            }
            if let fit = report.fit {
                lines.append(String(format: "Sampled fill depth %.3g / %.3g mm", fit.depth * 1000, fit.depthLimit * 1000))
                lines.append(String(format: "Vertex error %.3g / %.3g mm", (report.error ?? 0) * 1000, fit.errorLimit * 1000))
            }
        case .mesh:
            lines.append("\((report.triangles ?? 0).formatted()) triangles · \((report.activeEdges ?? 0).formatted()) edges a body can strike")
        default: break
        }
        if let fit = report.fit, let excess = report.excess {
            lines.append(String(format: "Collision volume %+.2f%% · limit ±%.0f%%", excess * 100, fit.quality.tolerance * 100))
        } else if let excess = report.excess, shape != .mesh {
            lines.append(excess >= 0.0005 ? String(format: "Fills %.1f%% more space than the mesh", excess * 100) : "Matches the mesh's volume")
        }
        return lines
    }
}

extension Editor {
    /// Change the selected body's collider as one undo step. Returns the
    /// reason, in plain words, when the engine would refuse it; nothing changes then.
    @discardableResult func setCollider(_ shape: Meridian.Body.Shape, settings: ColliderSettings? = nil) -> String? {
        guard let item = entity else { return nil }
        var next = ColliderRules.changing(item, to: shape)
        if let settings { next.body?.collider = settings }
        return applyCollider(next)
    }

    @discardableResult func setColliderSetting(_ change: (inout ColliderSettings) -> Void) -> String? {
        guard let item = entity else { return nil }
        return applyCollider(ColliderRules.setting(item, change))
    }

    private func applyCollider(_ next: Entity) -> String? {
        if let reason = ColliderRules.refusal(next, in: game) { return reason }
        modify { $0.body = next.body }
        return nil
    }
}
#endif
