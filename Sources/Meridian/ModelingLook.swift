import Foundation

/// One draw's modeling display, placed where the renderers shade: relative
/// to the camera, in metres. The software renderer reads it as it is and
/// the Metal renderers pack it into the uniforms of a draw.
struct ModelingLook: Sendable {
    struct Ring: Sendable {
        var center, normal: V3
        var radius, inner: Float
        /// When true, `radius` and `inner` are measured after mapping the camera-relative
        /// offset through `ringBasis` into the entity's unscaled object space, and `normal`
        /// is already an object-space unit normal.
        var objectSpace: Bool
    }

    struct Plane: Sendable {
        var point, normal: V3
        /// Zero where the whole plane is drawn.
        var side: V3
        var color: V3
    }

    let view: ModelingView
    let rings: [Ring]
    /// Rows of the matrix mapping a camera-relative offset back to the entity's unscaled object space.
    let ringBasisX, ringBasisY, ringBasisZ: V3
    let planes: [Plane]
    /// Whether the mesh carries a tint for its vertices.
    var tinted: Bool
    /// Whether the scale turns the surface inside out.
    let mirrored: Bool

    /// The colours of the three axes a symmetry plane can cross.
    static let axes = [V3(0.95, 0.22, 0.18), V3(0.32, 0.82, 0.22), V3(0.22, 0.48, 1.0)]
    /// The outline of a brush.
    static let brush = V3(1.0, 0.94, 0.80)

    /// Nil for a draw that a modeling view leaves exactly as the scene draws it.
    init?(_ draw: Draw) {
        guard let display = draw.display, draw.mesh.topology.strandColumns == 0 else { return nil }
        let tinted = draw.mesh.live?.tints.isEmpty == false
        guard !display.view.isScene || tinted || !display.rings.isEmpty || !display.planes.isEmpty else { return nil }
        view = display.view
        self.tinted = tinted
        mirrored = draw.scale.x * draw.scale.y * draw.scale.z < 0
        if let basis = display.inverseBasis {
            ringBasisX = draw.rotate(basis.x)
            ringBasisY = draw.rotate(basis.y)
            ringBasisZ = draw.rotate(basis.z)
        } else {
            let inv = V3(draw.scale.x == 0 ? 1 : 1 / draw.scale.x, draw.scale.y == 0 ? 1 : 1 / draw.scale.y,
                         draw.scale.z == 0 ? 1 : 1 / draw.scale.z)
            ringBasisX = draw.rotate(V3(inv.x, 0, 0))
            ringBasisY = draw.rotate(V3(0, inv.y, 0))
            ringBasisZ = draw.rotate(V3(0, 0, inv.z))
        }
        rings = display.rings.prefix(ModelingDisplay.mostRings).map {
            Ring(center: draw.transform($0.point),
                 normal: $0.objectSpace ? normalized($0.normal) : draw.transformNormal($0.normal),
                 radius: max(0, $0.radius), inner: max(0, $0.innerRadius), objectSpace: $0.objectSpace)
        }
        planes = display.planes.prefix(ModelingDisplay.mostPlanes).map { plane in
            let n = normalized(plane.normal), share = n * n
            return Plane(point: draw.transform(plane.point), normal: draw.transformNormal(plane.normal),
                         side: plane.side == .zero ? .zero : normalized(draw.rotate(plane.side * draw.scale)),
                         color: Self.axes[0] * share.x + Self.axes[1] * share.y + Self.axes[2] * share.z)
        }
    }

    /// Whether the surface is shaded by the scene and the view only draws over it.
    var overScene: Bool { view.shading == .scene }

    /// Pixels a wireframe line is wide in a picture `height` pixels tall.
    static func lineWidth(height: Int) -> Float { max(1, Float(height) / 900) }

    /// The two distances, in pixels, at which cavity compares facings.
    static func cavityRadii(height: Int) -> (Int, Int) {
        let near = max(1, Int((Float(height) / 720).rounded()))
        return (near, 2 * near)
    }
}

extension Draw {
    /// Whether a modeling view keeps the scene's light on this draw and asks for facets.
    var sceneFaceted: Bool {
        guard let view = display?.view else { return false }
        return view.flat && view.shading == .scene && mesh.topology.strandColumns == 0
    }

    /// The draw as a renderer should take it. A modeling shading other
    /// than `scene` paints an opaque surface whatever the material is, so
    /// such a draw goes with the opaque surfaces.
    var modelingReady: Draw {
        guard let display, display.view.shading != .scene, mesh.topology.strandColumns == 0,
              material.kind != .standard || material.alphaCutoff > 0 else { return self }
        var plain = Draw(mesh: mesh, material: Material(color: material.color), offset: offset, scale: scale, yaw: yaw, lightMask: lightMask)
        plain.irradiance = irradiance
        plain.object = object
        plain.display = display
        plain.spans = spans
        return plain
    }
}
