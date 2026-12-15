#if canImport(MetalKit)
/// A blended box projection as the shaders read it, or all zero for none.
struct BoxUniforms {
    /// The object's axes as it stands in the world. The spare lanes hold the
    /// width of the blend and the origin of the coordinates.
    private let x, y, z: V4
    /// Columns of the turn and scale of the coordinates.
    private let uv: V4
    /// Where the object stands. The fragment shader must take it from here:
    /// reading `Object.offset` there stops the pipeline compiler on Apple GPUs.
    /// The spare lane says which of the colour (1) and emission (2) maps the
    /// draw has: one it lacks is bound white, so its reads can be skipped.
    private let offset: V4

    init(_ draw: Draw) {
        guard let box = draw.material.boxBlend else {
            (x, y, z, uv, offset) = (.zero, .zero, .zero, .zero, .zero)
            return
        }
        x = V4(draw.rotate(box.x), box.width)
        y = V4(draw.rotate(box.y), box.origin.x)
        z = V4(draw.rotate(box.z), box.origin.y)
        uv = V4(box.u.x, box.u.y, box.v.x, box.v.y)
        let maps = (draw.material.albedo == nil ? 0 : 1) + (draw.material.emissionMap == nil ? 0 : 2)
        offset = V4(draw.offset, Float(maps))
    }
}

// The arithmetic of BoxBlend and BoxTaps, shared by the raster shader for
// draws that have a blend and by the path tracer.
let meridianBoxShader = """

struct BoxMap {
    float4 x, y, z; // w = width of the blend, then the origin
    float4 uv, offset;
};
struct BoxPoint {
    float3x3 axes; // the object's, in the world
    float3 position, normal, weights;
};
BoxPoint boxPoint(BoxMap m, float3 p, float3 n) {
    float3x3 axes(m.x.xyz, m.y.xyz, m.z.xyz);
    float3 local = n * axes, a = abs(local);
    float3 w = max(0.0f, a - (max(a.x, max(a.y, a.z)) - m.x.w));
    w *= w;
    return {axes, (p - m.offset.xyz) * axes, local, w / (w.x + w.y + w.z)};
}
float boxSide(BoxPoint b, uint axis) { return b.normal[axis] < 0 ? -1.0f : 1.0f; }
// A step across the object as a step across the chart facing `axis`.
float2 boxStep(BoxMap m, float3 p, uint axis, float side) {
    float2 c = axis == 0 ? float2(-p.z * side, -p.y) : axis == 1 ? float2(p.x, p.z * side) : float2(p.x * side, -p.y);
    return m.uv.xy * c.x + m.uv.zw * c.y;
}
float2 boxPlace(BoxMap m, BoxPoint b, uint axis) {
    return boxStep(m, b.position, axis, boxSide(b, axis)) + float2(m.y.w, m.z.w);
}
// A normal texel turned on to the surface in the frame of its own chart. Each
// chart's frame is slid along its axis on to the surface, and the results are
// mixed only then: the same texel leans a different way in each.
float3 boxLean(BoxMap m, BoxPoint b, float3 around, uint axis, float3 map) {
    float det = m.uv.x * m.uv.w - m.uv.y * m.uv.z, side = boxSide(b, axis);
    float2 c = float2(m.uv.w, -m.uv.y) * (det < 0 ? -1.0f : 1.0f);
    float3 t = axis == 0 ? float3(0, -c.y, -c.x * side) : axis == 1 ? float3(c.x, 0, c.y * side) : float3(c.x * side, -c.y, 0);
    t[axis] -= dot(t, b.normal) / b.normal[axis];
    t = unit(t - around * dot(t, around));
    float hand = (det > 0) == (dot(around, b.normal) < 0) ? 1.0f : -1.0f;
    float3 n = t * map.x + cross(around, t) * (hand * map.y) + around * map.z;
    return dot(n, n) == 0 ? around : unit(n);
}
"""

private let meridianBoxSurfaceShader = """

struct BoxSteps { float3 across, down; };
// Every map a blended draw reads, read together: each projection's place and
// footprint are worked out once and serve all four maps, and the surface shader
// is done with the box before its lighting begins.
struct BoxMaps { float4 albedo, factors, normal, glow; };
BoxMaps boxMaps(BoxMap m, BoxPoint b, BoxSteps d, float3 n, bool hasOrm, bool hasNormals,
                texture2d<float> albedo, texture2d<float> normals, texture2d<float> orm, texture2d<float> emissive) {
    uint maps = uint(m.offset.w);
    bool colored = (maps & 1) != 0, glowing = (maps & 2) != 0;
    float3 around = n * b.axes;
    float4 color = colored ? 0 : 1, factors = hasOrm ? 0 : 1, glow = glowing ? 0 : 1, lean = 0;
    for (uint axis = 0; axis < 3; ++axis) {
        float w = b.weights[axis];
        if (w <= 0) continue;
        float side = boxSide(b, axis);
        float2 at = boxStep(m, b.position, axis, side) + float2(m.y.w, m.z.w);
        gradient2d footprint(boxStep(m, d.across, axis, side), boxStep(m, d.down, axis, side));
        if (colored) color += w * albedo.sample(tiled, at, footprint);
        if (hasOrm) factors += w * orm.sample(tiled, at, footprint);
        if (glowing) glow += w * emissive.sample(tiled, at, footprint);
        if (hasNormals) {
            float3 map = normals.sample(tiled, at, footprint).rgb * 2 - 1;
            lean += w * float4(boxLean(m, b, around, axis, map), length(map));
        }
    }
    // The normal, and the mean length of the texels behind it for the roughness.
    float4 normal = float4(dot(lean.xyz, lean.xyz) == 0 ? n : unit(b.axes * lean.xyz), lean.w);
    return {color, factors, normal, glow};
}
"""

/// What shades draws with a blended box projection: `surface` and `surfaceLit`
/// once more, reading each map up to three times. Only a renderer that meets
/// such a draw compiles it, and every other draw keeps the shader it had.
let meridianBoxedSource = meridianMetalHead + meridianBoxShader + meridianBoxSurfaceShader
    + meridianSurfaceShader(emitters: false, boxed: true) + meridianFinishShader(emitters: false)
    + meridianSurfaceShader(emitters: true, boxed: true) + meridianFinishShader(emitters: true)
#endif
