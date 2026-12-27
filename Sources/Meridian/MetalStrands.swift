#if canImport(MetalKit)
let meridianStrandShader = """
// Read the two edges of a posed row from the same Vertex buffer used by
// the opaque pipeline. No camera-dependent geometry is uploaded.
struct StrandVertex {
    float3 position, normal;
    float2 uv;
    short4 surfaceData;
};
struct StrandSample {
    float4 clip [[position]];
    float3 point, normal, tangent;
    float2 uv;
    float2 strip [[center_no_perspective]];
    float vPerPixel;
};

vertex StrandSample strandVertex(uint id [[vertex_id]], device const StrandVertex *vertices [[buffer(0)]],
                                 constant Frame &f [[buffer(1)]], constant Object &o [[buffer(2)]]) {
    uint columns = uint(o.chartOrigin.w);
    uint column = id % columns, left = id - column;
    StrandVertex a = vertices[left], b = vertices[left + columns - 1];
    float3 center = (a.position + b.position) * 0.5f;
    float3 p = o.offset.xyz + yaw(center * o.scale.xyz, o.offset.w, o.scale.w);
    float3 width = yaw((b.position - a.position) * o.scale.xyz, o.offset.w, o.scale.w);
    float3 n = unit(yaw((a.normal + b.normal) * o.inverseScale.xyz, o.offset.w, o.scale.w));
    float3 tangent = unit(cross(n, width));
    float z = dot(p, f.forward.xyz), distance = cameraW(max(z, f.forward.w),f);
    float2 xy = float2(dot(p, f.right.xyz), dot(p, f.up.xyz));
    float2 axis = float2(dot(tangent, f.right.xyz), dot(tangent, f.up.xyz))
                - xy * (parallelView(f) ? 0.0f : dot(tangent, f.forward.xyz) / distance);
    float2 side = float2(-axis.y, axis.x) * rsqrt(max(dot(axis, axis), 1e-16f));
    // Hair has one texture coordinate along the fiber. Derive its sampling
    // footprint from projected arc length. Screen derivatives across a
    // subpixel strip can land on a completely different strand.
    float stretch = 1.0f / max(length(yaw(tangent, o.offset.w, -o.scale.w) * o.inverseScale.xyz), 1e-8f);
    float meters = float(a.surfaceData.x) * (stretch / 8192.0f);
    float vPerPixel = meters > 0 ? (2.0f * distance * f.up.w * f.viewport.y) /
                                  max(meters * length(axis), 1e-8f) : 0.0f;
    float radius = 0.25f * length(width) / (distance * f.up.w * f.viewport.y);
    // Match the variance of a projected circular aperture plus a one-pixel
    // tent. A hair in focus stays sharp against a defocused background.
    float coc = f.effects.y > 0 ? 0.0f : min(22.0f, f.optics.x * abs(1.0f - f.optics.y / distance));
    float support = sqrt(1.0f + 1.5f * coc * coc);
    float offset = (2.0f * float(column) / float(columns - 1) - 1.0f) * (radius + support);
    float2 projected = xy / float2(f.right.w, f.up.w) + side * (2.0f * offset * distance) * f.viewport.xy;
    float depth = cameraW(f.forward.w,f) * ((f.sun.w - z) / (f.sun.w - f.forward.w));
    return {float4(projected, depth, cameraW(z,f)), p, n, tangent, (a.uv + b.uv) * 0.5f,
            float2(offset, radius) / support, vPerPixel};
}

// Integrate a unit-area tent over the actual strand width. Widening its
// raster footprint changes the filter support without adding pigment.
float strandCDF(float x) {
    float t = saturate(1.0f - abs(x));
    return x < 0.0f ? 0.5f * t * t : 1.0f - 0.5f * t * t;
}

"""

/// `strandFragment`, and `strandFragmentLit` with the light of emitting
/// surfaces, as `meridianSurfaceShader` writes `surface` twice.
func meridianStrandFragment(emitters: Bool) -> String {
    """
fragment float4 \(emitters ? "strandFragmentLit" : "strandFragment")(StrandSample fiber [[stage_in]], constant Frame &f [[buffer(1)]],
                               constant Object &o [[buffer(2)]], texture2d<float> albedo [[texture(0)]],
                               texture2d<float> orm [[texture(2)]], depth2d<float> shadowMap [[texture(3)]],
                               texture2d<float> atlas [[texture(5)]], texture2d<float> panorama [[texture(6)]],
                               depth2d<float> wideShadow [[texture(9)]]\(emitters ? """
, constant Emitters &e [[buffer(3)]],
                               depth2d<float> emitterShadows [[texture(12)]],
                               texture2d_array<float> emitterTiles [[texture(13)]]
""" : "")) {
    if (f.effects.y > 0 && fiber.point.y + f.effects.x < 0) discard_fragment();
    float2 s = fiber.strip;
    float coverage = strandCDF(s.x + s.y) - strandCDF(s.x - s.y);
    float3 v = -viewDirection(fiber.point,f), n = unit(fiber.normal);
    if (dot(n, v) < 0) n = -n;
    float4 factors = o.material.z > 0 ? (fiber.vPerPixel > 0
        ? orm.sample(tiled, fiber.uv, gradient2d(float2(0, fiber.vPerPixel), float2(0)))
        : orm.sample(tiled, fiber.uv)) : float4(1);
    float3 pigment = o.color.xyz * (fiber.vPerPixel > 0
        ? albedo.sample(tiled, fiber.uv, gradient2d(float2(0, fiber.vPerPixel), float2(0))).rgb
        : albedo.sample(tiled, fiber.uv).rgb);
    Finish strand = {pigment, n, float3(0.04f), o.emission.w * factors.g, saturate(factors.r),
                     hairKind, saturate(factors.a), unit(fiber.tangent)};
    wetSurface(strand.base, strand.roughness, 0.0f, n.y, surfaceWetness(fiber.point, f), hairKind);
    strand.roughness = clamp(strand.roughness, 0.05f, 1.0f);
    float3 lit = indirect(strand, v, f, o, fiber.point, n, atlas, panorama);
    float visibility = sunlight(fiber.point, n, f, shadowMap, wideShadow, 0.0f, false);
    Surface sample = {fiber.clip, fiber.point, n, fiber.uv, half4(0), o.color.xyz};
    float3 color = finishLighting(sample, strand, lit, v, false, visibility, f, o, panorama, float3(1)\(emitters ? ", e, emitterShadows, emitterTiles" : "")).rgb;
    float2 ndc = fiber.clip.xy * f.viewport.xy * 2.0f - 1.0f;
    color *= exp2(-o.chartDensity.w * max(0.0f, dot(ndc, ndc) - 0.085f));
    float luma = dot(color, float3(0.2126f, 0.7152f, 0.0722f));
    return float4(clamp(mix(float3(luma), color, o.chartSize.w), 0.0f, 65504.0f), coverage);
}

"""
}
#endif
