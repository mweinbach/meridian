// Shared by Metal raster and ray tracing, desktop GL and OpenGL ES.
// The software reference and derivation live in LightScattering.swift.
@_spi(MeridianShaders) public let meridianShaftIntegral = """
float shaftIntegral(float3 ray, float start, float end, float3 p, float invRange2,
                    float4 cone, float edge, float height, float density, float3 mist) {
    float t = dot(p, ray);
    float3 offset = ray * t - p;
    float rho2 = dot(offset, offset), range2 = 1.0f / invRange2;
    if (rho2 >= range2) return 0.0f;
    float a = dot(offset, cone.xyz), slope = dot(ray, cone.xyz), b = abs(slope);
    float outer = max(0.0f, cone.w), k = outer * outer - b * b;
    float disc = a * a - k * rho2;
    if (k >= 0.0f && (a <= 0.0f || disc <= 0.0f)) return 0.0f;
    float halfLength = sqrt(range2 - rho2);
    float lo = max(-halfLength, slope < 0.0f ? t - end : start - t);
    float hi = min(halfLength, slope < 0.0f ? t - start : end - t);
    if (hi <= lo) return 0.0f;
    float root = outer * sqrt(disc);
    if (a > 0.0f) {
        float q = a * b + root;
        if (q > 0.0f) lo = max(lo, (outer * outer * rho2 - a * a) / q);
        if (k > 0.0f) hi = min(hi, q / k);
    } else {
        lo = max(lo, (a * b - root) / k);
    }
    if (hi <= lo) return 0.0f;

    float q = sqrt(rho2 + clamp(0.000016f * range2, 0.0004f, 4.0f));
    float first = lo / (q + abs(lo)), span = hi / (q + abs(hi)) - first;
    float contrast = 1.1f * mist.z / (1.0f + 0.008f * (hi - lo) * (hi - lo));
    float4 nodes = float4(0.06943184f, 0.33000948f, 0.66999052f, 0.93056816f);
    float4 weights = float4(0.17392742f, 0.32607258f, 0.32607258f, 0.17392742f);
    float sum = 0.0f;
    for (int i = 0; i < 4; ++i) {
        float u = first + span * nodes[i], v = 1.0f - abs(u);
        float x = q * u / v, r2 = rho2 + x * x;
        float r = sqrt(max(1e-12f, r2));
        float angular = saturate(((a + b * x) / r - outer) * edge);
        float fade = saturate(1.0f - r2 * invRange2);
        float coverage = angular * angular * (3.0f - 2.0f * angular) * fade * fade;
        float delta = slope < 0.0f ? -x : x, depth = t + delta;
        float y = height + ray.y * depth;
        float fog = density * exp(-0.0048f * max(0.0f, y));
        float phase = 1.1764f + 0.84f * delta / r;
        float scatter = fog * exp(-fog * (depth + r)) / (phase * sqrt(phase));
        if (contrast > 0.0f) {
            float2 cell = mist.xy + ray.xz * (0.5f * depth) + float2(0.34f, -0.47f) * y;
            scatter *= 1.0f + contrast * (noise2(cell, 2047) - 0.5f);
        }
        sum += weights[i] * coverage * scatter / (u * u + v * v);
    }
    return 0.06030f * sum * span / q;
}
"""

#if canImport(MetalKit)
let meridianScatteringShader = """
\(meridianShaftIntegral)
float3 scatteredLight(float3 origin, float3 ray, float distance, constant Frame &f) {
    if (f.shafts.x == 0.0f) return float3(0);
    float cosine = max(1e-6f, dot(ray, f.forward.xyz));
    float start = f.forward.w / cosine, end = min(distance, f.sun.w / cosine);
    if (f.effects.y > 0.0f) {
        if (ray.y <= 0.0f) return float3(0);
        start = max(start, (-f.effects.x - origin.y) / ray.y);
    }
    if (start >= end) return float3(0);
    float3 mist = float3(0.5f * (f.origin.xz + origin.xz) - 35.0f * f.climate.xy, saturate(2.0f * f.climate.z));
    float3 result = float3(0);
    for (uint i = 0; i < 4; ++i) {
        uint word = uint(f.shafts[i]);
        if (word == 0) break;
        constant LocalLight &light = f.lights[word & 31u];
        float amount = shaftIntegral(ray, start, end, light.position.xyz - origin, light.position.w,
                                     light.cone, light.power.w, f.origin.y + origin.y, f.radiance.w, mist);
        result += light.power.xyz * (float(word >> 5u) * (1.0f / 4096.0f) * amount);
    }
    return result;
}
"""
#endif
