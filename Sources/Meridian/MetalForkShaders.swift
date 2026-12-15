#if canImport(MetalKit)
// The arithmetic of `Vertex.Fork` and `ForkTaps` for the raster shader: a
// vertex function that unpacks both sets, and reads of the maps at each.
private let meridianForkSurfaceShader = """

// What the vertex function hands on: `uv` is the first set, `own` the
// second, and `weight` the second's share.
struct ForkSurface {
    float4 clip [[position]];
    float3 relative;
    float3 normal;
    float2 uv;
    half4 liquid;
    float2 own;
    float weight;
};
vertex ForkSurface geometryForked(VertexIn v [[stage_in]], constant Frame &f [[buffer(1)]], constant Object &o [[buffer(2)]]) {
    float3 p = o.offset.xyz + yaw(v.position * o.scale.xyz, o.offset.w, o.scale.w);
    float3 n = yaw(unit(v.normal * o.inverseScale.xyz), o.offset.w, o.scale.w);
    // The difference is kept in 1/256 of a repeat, the weight in 1/32767.
    float2 difference = v.liquid.xy * (32767.0f / 256.0f);
    float weight = saturate(v.liquid.z);
    float2 first = v.uv - difference * weight;
    return {cameraClip(p, f), p, n, first, half4(0), first + difference, weight};
}

// Each set's steps across a pixel, and the surface's, taken before any branch.
struct ForkSteps { float2 ax, ay, bx, by; float3 px, py; };
ForkSteps forkSteps(ForkSurface s) {
    return {dfdx(s.uv), dfdy(s.uv), dfdx(s.own), dfdy(s.own), dfdx(s.relative), dfdy(s.relative)};
}
float4 forkTexel(texture2d<float> image, ForkSurface s, ForkSteps d) {
    float w = saturate(s.weight);
    float4 sum = 0;
    if (w < 1) sum += (1 - w) * image.sample(tiled, s.uv, gradient2d(d.ax, d.ay));
    if (w > 0) sum += w * image.sample(tiled, s.own, gradient2d(d.bx, d.by));
    return sum;
}
// `mappedNormal` with the set's own steps.
float3 forkLean(float3 dx, float3 dy, float2 u, float2 v, float3 n, float3 map) {
    float det = u.x * v.y - u.y * v.x;
    if (det == 0) return n;
    float3 dpdu = (dx * v.y - dy * u.y) / det;
    float3 dpdv = (dy * u.x - dx * v.x) / det;
    float3 t = unit(dpdu - n * dot(n, dpdu));
    float3 b = cross(n, t);
    float handedness = sign(dot(b, dpdv));
    if (handedness == 0 || dot(map, map) == 0) return n;
    return unit(t * map.x + b * (handedness * map.y) + n * map.z);
}
// The normal, turned on to the surface in each set's frame and only then
// mixed, and the mean length of the texels behind it for the roughness.
float4 forkNormal(texture2d<float> image, ForkSurface s, ForkSteps d, float3 n) {
    float w = saturate(s.weight);
    float4 sum = 0;
    if (w < 1) {
        float3 map = image.sample(tiled, s.uv, gradient2d(d.ax, d.ay)).rgb * 2 - 1;
        sum += (1 - w) * float4(forkLean(d.px, d.py, d.ax, d.ay, n, map), length(map));
    }
    if (w > 0) {
        float3 map = image.sample(tiled, s.own, gradient2d(d.bx, d.by)).rgb * 2 - 1;
        sum += w * float4(forkLean(d.px, d.py, d.bx, d.by, n, map), length(map));
    }
    return float4(dot(sum.xyz, sum.xyz) == 0 ? n : unit(sum.xyz), sum.w);
}
"""

/// What shades forked draws: `surface` and `surfaceLit` once more, reading
/// each map at both sets near a fork. Only a renderer that meets such a draw
/// compiles it, and every other draw keeps the shader it had.
let meridianForkedSource = meridianMetalHead + meridianForkSurfaceShader
    + meridianSurfaceShader(emitters: false, forked: true) + meridianFinishShader(emitters: false)
    + meridianSurfaceShader(emitters: true, forked: true) + meridianFinishShader(emitters: true)
#endif
