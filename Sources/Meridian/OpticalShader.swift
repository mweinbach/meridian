// Identical sample positions and filter on Metal and OpenGL. Only texture
// access and the fragment entry point differ. RGB remains scene-linear.
@_spi(MeridianShaders) public let meridianOpticalTaps = LensFilter.disk.map { "float2(\($0.x), \($0.y))" }.joined(separator: ", ")

@_spi(MeridianShaders) public let meridianOpticalFilter = """
float4 center = LENS_READ(pixel);
float z = max(0.0001f, abs(center.a));
float blur = min(22.0f, optics.x * abs(1.0f - optics.y / z));
float diffusion = center.a < 0.0f ? min(12.0f, optics.w < 0 ? -optics.w : optics.w / z) : 0.0f;
float radius = max(blur, diffusion);
float3 result = center.rgb;
if (radius >= 0.65f) {
    bool skin = diffusion > blur;
    // Interleave aperture angles across pixels so a thin distant light
    // becomes a continuous circle of confusion instead of repeated contours.
    float angle = skin ? 0.0f : 6.2831853f * fract(52.9829189f * fract(dot(float2(pixel), float2(0.06711056f, 0.00583715f))));
    float2 phase = float2(cos(angle), sin(angle));
    // The far plane is an area average of scene-linear radiance, with
    // focused and near objects masked out before interpolation.
    float wide = !skin && z > optics.y ? smoothstep(6.0f, 10.0f, radius) : 0.0f;
    float4 area = float4(0.0f);
    // Match the disk's second moment after the tent and bilinear filter.
    // Each axis already has 2.75 + 16/6 pixels squared of variance.
    float extent = sqrt(max(0.0f, radius * radius - 21.67f));
    float centerWeight = skin ? 1.0f : clamp(3.6f / radius, 0.17f, 1.0f);
    float3 sum = center.rgb * centerWeight;
    float3 weight = float3(centerWeight);
    for (int i = 0; i < 20; ++i) {
        float2 p = lensDisk[i];
        float2 tap = float2(p.x * phase.x - p.y * phase.y, p.y * phase.x + p.x * phase.y);
        if (wide > 0.0f) area += LENS_AREA(float2(pixel) + 0.5f + tap * extent);
        if (wide >= 1.0f) continue;
        int2 q = clamp(pixel + int2(round(tap * radius)), int2(0), dimensions - int2(1));
        float4 neighbor = LENS_READ(q);
        float3 w = float3(1.0f);
        if (skin) {
            if (neighbor.a >= 0.0f || abs(neighbor.a - center.a) >= 0.012f) continue;
            w = exp2(float3(-3.0f, -10.0f, -24.0f) * dot(tap, tap));
        } else {
            float depth = max(0.0001f, abs(neighbor.a));
            float disc = optics.x * abs(1.0f - optics.y / depth);
            if (depth < z && disc + 0.5f < radius * length(tap)) continue;
        }
        sum += neighbor.rgb * w;
        weight += w;
    }
    float3 amount = skin ? float3(0.58f, 0.42f, 0.27f) : float3(clamp(radius - 0.65f, 0.0f, 1.0f));
    result = mix(center.rgb, sum / weight, amount);
    if (wide > 0.0f && area.a > 1e-4f) result = mix(result, area.rgb / area.a, wide);
}
"""

// One texel per 4 x 4 pixels. The overlapping tent moves a subpixel light
// continuously between cells. Weight radiance and coverage together so a
// focused foreground never enters a far sample, even under interpolation.
@_spi(MeridianShaders) public let meridianOpticalBackground = """
float4 tile = float4(0.0f);
for (int v = -2; v < 6; ++v) {
    for (int u = -2; u < 6; ++u) {
        int2 q = clamp(4 * pixel + int2(u, v), int2(0), dimensions - int2(1));
        float4 tap = LENS_READ(q);
        float coc = optics.x * (1.0f - optics.y / max(0.0001f, abs(tap.w)));
        float w = smoothstep(2.8f, 6.0f, coc);
        float2 d = abs(float2(u, v) - 1.5f);
        tile += float4(tap.rgb, 1.0f) * (w * (4.0f - d.x) * (4.0f - d.y));
    }
}
tile *= 1.0f / 256.0f;
"""
