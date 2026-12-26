import Foundation

extension Camera {
    /// Finite positive span representable in scene and renderer data.
    public static let heightRange: ClosedRange<Float> = 0.00001...1e9
    public var isOrthographic: Bool { orthographicHeight != nil }

    /// Half the window height at unit depth. Also the slope for a perspective camera.
    public var verticalExtent: Float {
        if let orthographicHeight { return orthographicHeight * 0.5 }
        return tanf(fovY * 0.5)
    }

    /// Visible vertical span in metres at an axial depth, independent of aspect.
    public func frameHeight(at depth: Float) -> Float {
        orthographicHeight ?? (2 * verticalExtent * depth)
    }

    /// Top-left normalized coordinates. Leave points outside the window unclamped for overlays.
    public func project(_ point: D3, aspect: Float) -> (uv: V2, depth: Float)? {
        let p = V3(point - position), depth = dot(p, forward)
        guard depth >= near, depth <= far, aspect > 0, aspect.isFinite else { return nil }
        let height = frameHeight(at: depth)
        return (V2(0.5 + dot(p, right) / (height * aspect), 0.5 - dot(p, up) / height), depth)
    }

    /// Camera-relative origin and unit direction through a top-left normalized window coordinate.
    public func viewRay(through uv: V2, aspect: Float) -> (origin: V3, direction: V3) {
        let extent = verticalExtent
        let x = (2 * uv.x - 1) * extent * aspect
        let y = (1 - 2 * uv.y) * extent
        if isOrthographic { return (right * x + up * y, forward) }
        return (.zero, normalized(forward + right * x + up * y))
    }

    /// Direction only. Use viewRay for intersections, since parallel rays have distinct origins.
    public func ray(through uv: V2, aspect: Float) -> V3 {
        viewRay(through: uv, aspect: aspect).direction
    }

    /// World-space origin for picking. Keep the camera translation in double precision.
    public func rayOrigin(through uv: V2, aspect: Float) -> D3 {
        guard isOrthographic else { return position }
        return position + D3(viewRay(through: uv, aspect: aspect).origin)
    }

    func clippedRay(_ uv: V2, _ aspect: Float) -> (origin: V3, direction: V3, near: Float, far: Float)? {
        guard isValid, aspect.isFinite, aspect > 0, (0...1).contains(uv.x), (0...1).contains(uv.y) else { return nil }
        let ray = viewRay(through: uv, aspect: aspect)
        let depth = isOrthographic ? 1 : dot(ray.direction, forward)
        guard depth > 0, (far / depth).isFinite else { return nil }
        return (ray.origin, ray.direction, near / depth, far / depth)
    }
}
