#if canImport(MetalKit)
/// Shared by the classic and direct Metal raster paths. The path tracer
/// also uses the same plate reflectance and angle-dependent tint.
let meridianGlassShader = """
// A parallel plate sends a ray back out in its original direction. Sum
// the internal reflection series of its two uncoated interfaces.
float plateReflectance(float nv) {
    float t = sqrt(1 - (1 - nv*nv) / (1.52f*1.52f));
    float rs = (nv - 1.52f*t) / (nv + 1.52f*t);
    float rp = (1.52f*nv - t) / (1.52f*nv + t);
    float f = 0.5f * (rs*rs + rp*rp);
    return 2 * f / (1 + f);
}
float3 plateTransmission(float3 color, float nv) {
    float inner = sqrt(1 - (1 - nv*nv) / (1.52f*1.52f));
    return pow(saturate(color), float3(1 / inner));
}

// Reject taps on the observer's side of the glass. In particular, a broad
// frosted footprint must not pull the dark paint of a mullion into the pane.
float3 paneSample(texture2d<float> backdrop, float2 pixel, float z, float2 at, float radius, float4 center) {
    float3 sum = center.rgb;
    float weight = 1;
    if (radius < 0.5f) return sum;
    uint taps = radius > 4 ? 19 : 8;
    float2 footprint = pixel * radius * (taps == 8 ? 1.55f : 1.0f);
    float2 size = float2(backdrop.get_width(), backdrop.get_height());
    for (uint i = 0; i < taps; ++i) {
        float2 q = at + shadowDisk[i] * footprint;
        if (any(q <= 0.0f) || any(q >= 1.0f)) continue;
        float4 sample = backdrop.read(uint2(q * size));
        if (abs(sample.a) <= z) continue;
        sum += sample.rgb;
        weight += 1;
    }
    return sum / weight;
}

float3 plateLight(thread Finish &s, Surface in, float3 v, constant Frame &f,
                  texture2d<float> backdrop, texture2d<float> panorama, thread float3 &transmitted) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 n = s.normal;
    float nv = saturate(dot(n, v)), reflectance = plateReflectance(nv);
    float3 reflected = reflect(-v, n);
    float3 outside = f.probeGain.w >= 0 ?
        probeSky(reflected, f, panorama, max(0.0f, f.probeGain.w + 2*log2(max(0.02f, s.roughness)) - 1.4f)) :
        skylight(reflected, saturate(dot(reflected, f.sun.xyz)), smoothstep(0.0f, 0.4f, f.sun.y));
    float2 uv = in.clip.xy * f.viewport.xy;
    float z = dot(in.relative, f.forward.xyz);
    float3 inside = refract(-v, n, 1 / 1.52f);
    // Project at the depth of the object behind the window. Parallel
    // transmission translates a ray without turning the distant horizon.
    float d = abs(backdrop.read(uint2(in.clip.xy)).a);
    float3 exitPoint = in.relative + inside * (0.006f / max(0.72f, -dot(n, inside)));
    float beyond = max(0.0f, d - dot(exitPoint, f.forward.xyz)) / max(0.001f, dot(-v, f.forward.xyz));
    float2 at = d < 65500 ? screenPoint(exitPoint - v * beyond, f) : uv;
    if (any(at <= 0.0f) || any(at >= 1.0f)) at = uv;
    float4 through = backdrop.sample(linear, at, level(0));
    uint2 pixel = uint2(at * float2(backdrop.get_width(), backdrop.get_height()));
    float4 nearest = backdrop.read(pixel);
    if (abs(nearest.w) <= z) {
        at = uv;
        through = backdrop.read(uint2(in.clip.xy));
    } else if (abs(abs(through.w) - abs(nearest.w)) > 0.002f * abs(nearest.w)) through = nearest;
    float focal = 0.5f / (f.viewport.y * f.up.w);
    float spread = 0.105f * s.roughness * s.roughness;
    float radius = min(11.0f, focal * spread * saturate(1 - z / max(z,abs(through.a))));
    float3 behind = paneSample(backdrop, f.viewport.xy, z, at, radius, through);
    // The material color describes transmission through a single 6 mm
    // pane at normal incidence. Only the reflection receives direct specular.
    float3 trans = plateTransmission(s.base, nv) * (1 - reflectance);
    transmitted = behind * trans;
    s.profile = trans;
    s.base = float3(0);
    s.f0 = float3(0.04258f);
    return outside * (reflectance * s.occlusion);
}
"""
#endif
