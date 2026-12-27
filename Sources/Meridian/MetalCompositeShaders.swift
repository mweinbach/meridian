#if canImport(MetalKit)
import Foundation

/// Standalone MSL library for live GPU `CompositeStack` grading, masks, glare,
/// lens finishing, and depth linearization. Compiled lazily only when a frame
/// actually activates live grading.
let meridianCompositeSource = """
#include <metal_stdlib>
using namespace metal;

struct CompScreen {
    float4 clip [[position]];
    float2 uv;
};

struct CompUniforms {
    float4 u0, u1, u2, u3, u4, u5, u6, u7;
    uint4 i0, i1, i2, i3;
};

constexpr sampler compLinear(coord::normalized, address::clamp_to_edge, filter::linear);

vertex CompScreen compFullscreen(uint id [[vertex_id]]) {
    float2 p = float2(id == 1 ? 3 : -1, id == 2 ? 3 : -1);
    return {float4(p, 0, 1), p * float2(0.5f, -0.5f) + 0.5f};
}

// Handles inverted edges (edge0 > edge1), unlike MSL's smoothstep.
inline float compSmoothstep(float edge0, float edge1, float x) {
    float t = saturate((x - edge0) / (edge1 - edge0));
    return t * t * (3.0f - 2.0f * t);
}

inline float compOverlayChannel(float b, float e) {
    if (b < 0.5f) return 2.0f * b * e;
    float screened = 1.0f - 2.0f * (1.0f - min(b, 1.0f)) * (1.0f - min(e, 1.0f));
    return max(b, screened);
}

inline float3 compBlend(float3 base, float3 effect, uint mode) {
    if (mode == 0u) return effect;
    if (mode == 1u) return base + effect;
    if (mode == 2u) return base * effect;
    if (mode == 3u) return base + effect - min(base, float3(1.0f)) * min(effect, float3(1.0f));
    return float3(compOverlayChannel(base.x, effect.x),
                  compOverlayChannel(base.y, effect.y),
                  compOverlayChannel(base.z, effect.z));
}

inline float3 compMixMasked(float3 base, float3 effect, uint mode, float weight) {
    if (weight <= 0.0f) return base;
    float3 blended = compBlend(base, effect, mode);
    if (weight >= 1.0f) return blended;
    return base + (blended - base) * weight;
}

inline float compWeight(texture2d<float> mask, uint2 p, constant CompUniforms &u) {
    float opacity = u.u7.x;
    if (u.i3.y == 0u) return opacity;
    return opacity * mask.read(p).r;
}

// A socket carries linear RGB. Coverage is a separate grayscale socket, never
// the unused fourth lane of beauty, a pass upload, or a layer's scratch image.
fragment float4 compGraphBlend(CompScreen in [[stage_in]],
                               texture2d<float> base [[texture(0)]],
                               texture2d<float> foreground [[texture(1)]],
                               texture2d<float> factor [[texture(2)]],
                               constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float f = u.i0.y == 0u ? 1.0f : saturate(dot(factor.read(p).rgb, float3(0.2126f, 0.7152f, 0.0722f)));
    return float4(compMixMasked(base.read(p).rgb, foreground.read(p).rgb, u.i0.x, u.u0.x * f), 1.0f);
}

fragment float4 compGraphGray(CompScreen in [[stage_in]],
                              texture2d<float> src [[texture(0)]]) {
    uint2 size = uint2(src.get_width(), src.get_height());
    uint2 p = min(uint2(in.uv * float2(size)), size - 1u);
    return float4(float3(src.read(p).r), 1.0f);
}

inline float3 compGraphRead(texture2d<float> src, int2 p) {
    if (any(p < 0) || any(p >= int2(src.get_width(), src.get_height()))) return float3(0.0f);
    return src.read(uint2(p)).rgb;
}

fragment float4 compGraphTransform(CompScreen in [[stage_in]],
                                   texture2d<float> src [[texture(0)]],
                                   constant CompUniforms &u [[buffer(0)]]) {
    float2 center = (float2(src.get_width(), src.get_height()) - 1.0f) * 0.5f;
    float2 d = floor(in.clip.xy) - center - u.u0.xy;
    float2 uv = float2(u.u0.z * d.x + u.u0.w * d.y, -u.u0.w * d.x + u.u0.z * d.y) + center;
    int2 a = int2(floor(uv));
    float2 f = uv - float2(a);
    float3 top = mix(compGraphRead(src, a), compGraphRead(src, a + int2(1, 0)), f.x);
    float3 bottom = mix(compGraphRead(src, a + int2(0, 1)), compGraphRead(src, a + int2(1, 1)), f.x);
    return float4(mix(top, bottom, f.y), 1.0f);
}

inline uint2 compMappedCoord(uint2 p, uint2 dstSize, uint2 srcSize) {
    if (all(dstSize == srcSize)) return p;
    float2 uv = (float2(p) + 0.5f) / float2(max(dstSize, uint2(1u)));
    int2 q = int2(floor(uv * float2(srcSize)));
    return uint2(clamp(q, int2(0), int2(srcSize) - 1));
}

// MARK: - Depth & Mask

fragment float compLinearizeRasterDepth(CompScreen in [[stage_in]],
                                        depth2d<float> depth [[texture(0)]],
                                        constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float d = depth.read(p);
    if (d <= 0.0f) return 1e10f;
    float value = fma(d, u.u0.x, u.u0.y);
    return u.u0.x < 0.0f ? value : 1.0f / value;
}

fragment float compLinearizeRayGuideDepth(CompScreen in [[stage_in]],
                                          texture2d<uint> guide [[texture(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float z = as_type<float>(guide.read(p).y);
    return z <= 0.0f ? 1e10f : z;
}

inline bool compContainsSorted(device const uint *ids, uint start, uint count, uint target) {
    if (count == 0u) return false;
    uint lo = 0u;
    uint hi = count;
    while (lo < hi) {
        uint mid = (lo + hi) >> 1u;
        uint v = ids[start + mid];
        if (v == target) return true;
        if (v < target) lo = mid + 1u;
        else hi = mid;
    }
    return false;
}

fragment float compBuildMask(CompScreen in [[stage_in]],
                             texture2d<uint> objectID [[texture(0)]],
                             texture2d<float> linearDepth [[texture(1)]],
                             constant CompUniforms &u [[buffer(0)]],
                             device const uint *ids [[buffer(1)]]) {
    uint2 p = uint2(in.clip.xy);
    uint2 outSize = u.i1.xy;
    uint incCount = u.i0.x;
    uint excCount = u.i0.y;
    uint hasDepth = u.i0.z;
    uint invert = u.i0.w;

    float m = incCount > 0u ? 0.0f : 1.0f;
    if (incCount > 0u || excCount > 0u) {
        // Grid zero is the four ranked (ID, float coverage) pairs from PassSamples.
        // Native guides keep one ID per subpixel. Rank with the same ties as the EXR.
        uint grid = min(u.i1.z, 3u), stride = grid == 0u ? 2u : grid;
        uint2 size = uint2(objectID.get_width(), objectID.get_height());
        uint2 base = compMappedCoord(p, outSize, size / stride) * stride;
        uint keys[9], count[9];
        uint n = 0;
        for (uint y = 0; y < grid; ++y) {
            for (uint x = 0; x < grid; ++x) {
                uint oid = objectID.read(base + uint2(x, y)).x;
                uint j = 0;
                while (j < n && keys[j] != oid) ++j;
                if (j == n) { keys[n] = oid; count[n++] = 0; }
                ++count[j];
            }
        }
        float include = 0, exclude = 0;
        for (uint rank = 0; rank < 4u; ++rank) {
            uint oid;
            float share;
            if (grid == 0u) {
                uint x = base.x * 2u + rank;
                uint2 pair = objectID.read(uint2(x % size.x, base.y + x / size.x)).xy;
                oid = pair.x;
                share = as_type<float>(pair.y);
            } else {
                uint best = 0;
                for (uint j = 1; j < n; ++j) {
                    if (count[j] > count[best] || (count[j] == count[best] && keys[j] < keys[best])) best = j;
                }
                if (count[best] == 0) break;
                oid = keys[best];
                share = float(count[best]) / float(grid * grid);
                count[best] = 0;
            }
            if (oid != 0u && compContainsSorted(ids, 0u, incCount, oid)) include += share;
            if (oid != 0u && compContainsSorted(ids, incCount, excCount, oid)) exclude += share;
        }
        m = max(0.0f, (incCount > 0u ? min(1.0f, include) : 1.0f) - exclude);
    }
    if (hasDepth != 0u) {
        uint2 dSize = uint2(linearDepth.get_width(), linearDepth.get_height());
        float z = linearDepth.read(compMappedCoord(p, outSize, dSize)).r;
        float ramp = (isfinite(z) && z < 1e9f) ? compSmoothstep(u.u0.x, u.u0.y, z) : 1.0f;
        m *= ramp;
    }
    if (invert != 0u) m = 1.0f - m;
    return saturate(m);
}

fragment float compBlurMask(CompScreen in [[stage_in]],
                            texture2d<float> src [[texture(0)]],
                            constant CompUniforms &u [[buffer(0)]]) {
    int2 p = int2(in.clip.xy);
    int2 size = int2(src.get_width(), src.get_height());
    int halfR = int(u.i0.x);
    bool vertical = u.i0.y != 0u;
    float inv2s2 = u.u0.x;
    float sum = 0.0f;
    float wSum = 0.0f;
    for (int k = -halfR; k <= halfR; ++k) {
        float fk = float(k);
        float w = exp(fk * fk * inv2s2);
        int2 q = vertical ? int2(p.x, clamp(p.y + k, 0, size.y - 1))
                          : int2(clamp(p.x + k, 0, size.x - 1), p.y);
        sum += src.read(uint2(q)).r * w;
        wSum += w;
    }
    float outVal = wSum > 0.0f ? (sum / wSum) : 0.0f;
    return vertical ? saturate(outVal) : outVal;
}

fragment float4 compGamut(CompScreen in [[stage_in]],
                          texture2d<float> src [[texture(0)]],
                          constant CompUniforms &u [[buffer(0)]]) {
    float3 c = src.read(uint2(in.clip.xy)).rgb;
    return float4(dot(u.u0.rgb, c), dot(u.u1.rgb, c), dot(u.u2.rgb, c), 1.0f);
}

// MARK: - 1. Exposure

fragment float4 compExposure(CompScreen in [[stage_in]],
                             texture2d<float> src [[texture(0)]],
                             texture2d<float> mask [[texture(1)]],
                             constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 base = src.read(p).rgb;
    float w = compWeight(mask, p, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    float3 eff = base * u.u0.rgb;
    return float4(compMixMasked(base, eff, u.i3.x, w), 1.0f);
}

// MARK: - 2. ASC CDL 1.2

fragment float4 compCDL(CompScreen in [[stage_in]],
                        texture2d<float> src [[texture(0)]],
                        texture2d<float> mask [[texture(1)]],
                        constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 base = src.read(p).rgb;
    float w = compWeight(mask, p, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    float3 c = max(float3(0.0f), base * u.u0.rgb + u.u1.rgb);
    if (u.i0.x != 0u) {
        float3 pw = u.u2.rgb;
        c = select(float3(0.0f), powr(max(c, float3(0.0f)), pw), c > 0.0f);
    }
    if (u.i0.y != 0u) {
        float sat = u.u0.w;
        float lum = u.u6.x * c.x + u.u6.y * c.y + u.u6.z * c.z;
        c = max(float3(0.0f), lum + sat * (c - lum));
    }
    return float4(compMixMasked(base, c, u.i3.x, w), 1.0f);
}

// MARK: - 3. Contrast & tonal bands

fragment float4 compContrast(CompScreen in [[stage_in]],
                             texture2d<float> src [[texture(0)]],
                             texture2d<float> mask [[texture(1)]],
                             constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 base = src.read(p).rgb;
    float w = compWeight(mask, p, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    float3 c = select(float3(0.0f), base, base > 0.0f);
    float contrast = u.u0.x;
    float pivot = u.u0.y;
    float invPivot = u.u0.z;
    if (u.i0.x != 0u) {
        if (contrast == 0.0f) {
            c = float3(pivot);
        } else {
            float3 ratio = max(c * invPivot, float3(0.0f));
            c = select(float3(0.0f), min(float3(65504.0f), pivot * powr(ratio, float3(contrast))), c > 0.0f);
        }
    }
    if (u.i0.y != 0u) {
        float lum = u.u6.x * c.x + u.u6.y * c.y + u.u6.z * c.z;
        float t = lum > 0.0f ? saturate((log2(lum * invPivot) + 5.0f) * 0.1f) : 0.0f;
        float wBlack = compSmoothstep(0.35f, 0.0f, t);
        float wShadow = compSmoothstep(0.0f, 0.2f, t) * compSmoothstep(0.55f, 0.25f, t);
        float wHighlight = compSmoothstep(0.45f, 0.75f, t) * compSmoothstep(1.0f, 0.8f, t);
        float wWhite = compSmoothstep(0.65f, 1.0f, t);
        float delta = u.u1.w * 1.2f * wBlack + u.u1.y * 1.5f * wShadow
                    + u.u1.x * 1.5f * wHighlight + u.u1.z * 1.2f * wWhite;
        float mult = exp2(delta);
        float lift = u.u1.w * 0.02f * wBlack;
        c = clamp(c * mult + lift, float3(0.0f), float3(65504.0f));
    }
    return float4(compMixMasked(base, c, u.i3.x, w), 1.0f);
}

// MARK: - 4. Hue / Saturation / Value (HDR-safe)

fragment float4 compHueSat(CompScreen in [[stage_in]],
                           texture2d<float> src [[texture(0)]],
                           texture2d<float> mask [[texture(1)]],
                           constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 base = src.read(p).rgb;
    float w = compWeight(mask, p, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    float3 c = select(float3(0.0f), base, base > 0.0f);
    float hi = max(c.x, max(c.y, c.z));
    float lo = min(c.x, min(c.y, c.z));
    float delta = hi - lo;
    float h = 0.0f;
    if (delta > 0.0f) {
        if (hi == c.x) h = (c.y - c.z) / delta + (c.y < c.z ? 6.0f : 0.0f);
        else if (hi == c.y) h = (c.z - c.x) / delta + 2.0f;
        else h = (c.x - c.y) / delta + 4.0f;
        h /= 6.0f;
    }
    h += u.u0.x;
    h -= floor(h);
    float s = hi > 0.0f ? saturate((delta / hi) * u.u0.y) : 0.0f;
    float v = hi * u.u0.z;
    float3 eff;
    if (s <= 0.0f || v <= 0.0f) {
        eff = float3(v);
    } else {
        float sector = h * 6.0f;
        int idx = int(sector) % 6;
        if (idx < 0) idx += 6;
        float f = sector - floor(sector);
        float pv = v * (1.0f - s);
        float qv = v * (1.0f - s * f);
        float tv = v * (1.0f - s * (1.0f - f));
        if (idx == 0) eff = float3(v, tv, pv);
        else if (idx == 1) eff = float3(qv, v, pv);
        else if (idx == 2) eff = float3(pv, v, tv);
        else if (idx == 3) eff = float3(pv, qv, v);
        else if (idx == 4) eff = float3(tv, pv, v);
        else eff = float3(v, pv, qv);
    }
    return float4(compMixMasked(base, eff, u.i3.x, w), 1.0f);
}

// MARK: - 5. Curves (256-entry 1D r32Float LUT, offset-log2 domain)

inline float compLookup1D(texture1d<float, access::read> lut, float u) {
    float scaled = saturate(u) * 255.0f;
    uint i0 = min(254u, uint(scaled));
    float f = scaled - float(i0);
    return mix(lut.read(i0).r, lut.read(i0 + 1u).r, f);
}

inline float compMapCurve(float x, texture1d<float, access::read> master, bool hasM,
                          texture1d<float, access::read> chan, bool hasC, constant CompUniforms &u) {
    if (!hasM && !hasC) return x;
    float eps = u.u0.x, invEps = u.u0.y, span = u.u0.z, invSpan = u.u0.w, maxLin = u.u1.x;
    float clamped = x > 0.0f ? x : 0.0f;
    if (clamped > maxLin) {
        float t = 1.0f;
        if (hasM) t = compLookup1D(master, t);
        if (hasC) t = compLookup1D(chan, t);
        float mappedTop = eps * (exp2(t * span) - 1.0f);
        return clamped * (mappedTop / maxLin);
    }
    float t = clamped == 0.0f ? 0.0f : log2(1.0f + clamped * invEps) * invSpan;
    if (hasM) t = compLookup1D(master, t);
    if (hasC) t = compLookup1D(chan, t);
    return t <= 0.0f ? 0.0f : eps * (exp2(t * span) - 1.0f);
}

fragment float4 compCurves(CompScreen in [[stage_in]],
                           texture2d<float> src [[texture(0)]],
                           texture2d<float> mask [[texture(1)]],
                           texture1d<float, access::read> master [[texture(2)]],
                           texture1d<float, access::read> red [[texture(3)]],
                           texture1d<float, access::read> green [[texture(4)]],
                           texture1d<float, access::read> blue [[texture(5)]],
                           constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 base = src.read(p).rgb;
    float w = compWeight(mask, p, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    bool hasM = u.i0.x != 0u;
    float3 eff = float3(
        compMapCurve(base.x, master, hasM, red, u.i0.y != 0u, u),
        compMapCurve(base.y, master, hasM, green, u.i0.z != 0u, u),
        compMapCurve(base.z, master, hasM, blue, u.i0.w != 0u, u)
    );
    return float4(compMixMasked(base, eff, u.i3.x, w), 1.0f);
}

// MARK: - 6. 3D LUT (exact 6-tetrahedra interpolation)

fragment float4 compLUT3D(CompScreen in [[stage_in]],
                          texture2d<float> src [[texture(0)]],
                          texture2d<float> mask [[texture(1)]],
                          texture3d<float, access::read> lut [[texture(2)]],
                          constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 base = src.read(p).rgb;
    float w = compWeight(mask, p, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    float3 dMin = u.u0.rgb;
    float3 invSpan = u.u1.rgb;
    float intensity = u.u0.w;
    uint size = u.i0.x;
    float scale = float(size - 1u);
    float3 norm = float3(
        isfinite(base.x) ? saturate((base.x - dMin.x) * invSpan.x) : 0.0f,
        isfinite(base.y) ? saturate((base.y - dMin.y) * invSpan.y) : 0.0f,
        isfinite(base.z) ? saturate((base.z - dMin.z) * invSpan.z) : 0.0f
    );
    float3 pos = norm * scale;
    uint maxIdx = size - 2u;
    uint i0 = min(maxIdx, uint(pos.x));
    uint j0 = min(maxIdx, uint(pos.y));
    uint k0 = min(maxIdx, uint(pos.z));
    float fx = pos.x - float(i0);
    float fy = pos.y - float(j0);
    float fz = pos.z - float(k0);
    float3 c000 = lut.read(uint3(i0, j0, k0)).rgb;
    float3 c111 = lut.read(uint3(i0 + 1u, j0 + 1u, k0 + 1u)).rgb;
    float3 mapped;
    if (fx > fy) {
        if (fy > fz) {
            float3 c100 = lut.read(uint3(i0 + 1u, j0, k0)).rgb;
            float3 c110 = lut.read(uint3(i0 + 1u, j0 + 1u, k0)).rgb;
            mapped = c000 + (c100 - c000) * fx + (c110 - c100) * fy + (c111 - c110) * fz;
        } else if (fx > fz) {
            float3 c100 = lut.read(uint3(i0 + 1u, j0, k0)).rgb;
            float3 c101 = lut.read(uint3(i0 + 1u, j0, k0 + 1u)).rgb;
            mapped = c000 + (c100 - c000) * fx + (c111 - c101) * fy + (c101 - c100) * fz;
        } else {
            float3 c001 = lut.read(uint3(i0, j0, k0 + 1u)).rgb;
            float3 c101 = lut.read(uint3(i0 + 1u, j0, k0 + 1u)).rgb;
            mapped = c000 + (c101 - c001) * fx + (c111 - c101) * fy + (c001 - c000) * fz;
        }
    } else {
        if (fz > fy) {
            float3 c001 = lut.read(uint3(i0, j0, k0 + 1u)).rgb;
            float3 c011 = lut.read(uint3(i0, j0 + 1u, k0 + 1u)).rgb;
            mapped = c000 + (c111 - c011) * fx + (c011 - c001) * fy + (c001 - c000) * fz;
        } else if (fz > fx) {
            float3 c010 = lut.read(uint3(i0, j0 + 1u, k0)).rgb;
            float3 c011 = lut.read(uint3(i0, j0 + 1u, k0 + 1u)).rgb;
            mapped = c000 + (c111 - c011) * fx + (c010 - c000) * fy + (c011 - c010) * fz;
        } else {
            float3 c010 = lut.read(uint3(i0, j0 + 1u, k0)).rgb;
            float3 c110 = lut.read(uint3(i0 + 1u, j0 + 1u, k0)).rgb;
            mapped = c000 + (c110 - c010) * fx + (c010 - c000) * fy + (c111 - c110) * fz;
        }
    }
    float3 eff = intensity >= 1.0f ? mapped : (base + (mapped - base) * intensity);
    return float4(compMixMasked(base, eff, u.i3.x, w), 1.0f);
}

// MARK: - 7. Glare (bloom, fogGlow, streaks)

fragment float4 compGlareBright(CompScreen in [[stage_in]],
                                texture2d<float> src [[texture(0)]],
                                constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 c = select(float3(0.0f), src.read(p).rgb, src.read(p).rgb > 0.0f);
    float br = max(c.x, max(c.y, c.z));
    float threshold = u.u0.x;
    float knee = u.u0.y;
    if (br <= threshold - knee || br <= 0.0f) return float4(0.0f, 0.0f, 0.0f, 1.0f);
    float contrib;
    if (knee > 0.0f) {
        float soft = clamp(br - threshold + knee, 0.0f, 2.0f * knee);
        float quad = (soft * soft) / (4.0f * knee + 1e-6f);
        contrib = max(quad, br - threshold) / br;
    } else {
        contrib = (br - threshold) / br;
    }
    return contrib > 0.0f ? float4(c * contrib, 1.0f) : float4(0.0f, 0.0f, 0.0f, 1.0f);
}

fragment float4 compDownsample2x(CompScreen in [[stage_in]],
                                 texture2d<float> src [[texture(0)]]) {
    uint2 p = uint2(in.clip.xy);
    uint maxX = src.get_width() - 1u;
    uint maxY = src.get_height() - 1u;
    uint sx0 = min(maxX, p.x * 2u);
    uint sx1 = min(maxX, p.x * 2u + 1u);
    uint sy0 = min(maxY, p.y * 2u);
    uint sy1 = min(maxY, p.y * 2u + 1u);
    float3 sum = src.read(uint2(sx0, sy0)).rgb + src.read(uint2(sx1, sy0)).rgb
               + src.read(uint2(sx0, sy1)).rgb + src.read(uint2(sx1, sy1)).rgb;
    return float4(sum * 0.25f, 1.0f);
}

fragment float4 compBlurRGB(CompScreen in [[stage_in]],
                            texture2d<float> src [[texture(0)]],
                            constant CompUniforms &u [[buffer(0)]]) {
    int2 p = int2(in.clip.xy);
    int2 size = int2(src.get_width(), src.get_height());
    int halfR = int(u.i0.x);
    bool vertical = u.i0.y != 0u;
    float inv2s2 = u.u0.x;
    float3 sum = float3(0.0f);
    float wSum = 0.0f;
    for (int k = -halfR; k <= halfR; ++k) {
        float fk = float(k);
        float w = exp(fk * fk * inv2s2);
        int2 q = vertical ? int2(p.x, clamp(p.y + k, 0, size.y - 1))
                          : int2(clamp(p.x + k, 0, size.x - 1), p.y);
        sum += src.read(uint2(q)).rgb * w;
        wSum += w;
    }
    return float4(wSum > 0.0f ? (sum / wSum) : float3(0.0f), 1.0f);
}

fragment float4 compUpsample(CompScreen in [[stage_in]],
                             texture2d<float> src [[texture(0)]]) {
    return float4(src.sample(compLinear, in.uv).rgb, 1.0f);
}

fragment float4 compFogCombine(CompScreen in [[stage_in]],
                               texture2d<float> l0 [[texture(0)]],
                               texture2d<float> l1 [[texture(1)]],
                               texture2d<float> l2 [[texture(2)]],
                               texture2d<float> l3 [[texture(3)]],
                               constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 sum = l0.read(p).rgb * u.u0.x + l1.read(p).rgb * u.u0.y
               + l2.read(p).rgb * u.u0.z + l3.read(p).rgb * u.u0.w;
    return float4(sum, 1.0f);
}

fragment float4 compStreaks(CompScreen in [[stage_in]],
                            texture2d<float> bright [[texture(0)]],
                            constant CompUniforms &u [[buffer(0)]]) {
    uint steps = u.i0.x;
    uint streakCount = u.i0.y;
    float stridePx = u.u0.x;
    float fade = u.u0.y;
    float baseAngle = u.u0.z;
    float stepAngle = u.u0.w;
    float norm = u.u1.x;
    float2 size = float2(bright.get_width(), bright.get_height());
    float2 invSize = 1.0f / size;
    float2 p0 = floor(in.clip.xy);
    float2 limit = size - 1.0f;
    float3 sum = float3(0.0f);
    for (uint s = 0u; s < streakCount; ++s) {
        float theta = baseAngle + float(s) * stepAngle;
        float2 dir = float2(cos(theta), sin(theta)) * stridePx;
        float wCur = fade;
        for (uint k = 0u; k < steps; ++k) {
            float2 sp = p0 + dir * float(k + 1u);
            if (sp.x < 0.0f || sp.y < 0.0f || sp.x > limit.x || sp.y > limit.y) break;
            float taper = 1.0f - float(k + 1u) / float(steps + 1u);
            float2 uv = (sp + 0.5f) * invSize;
            sum += bright.sample(compLinear, uv).rgb * (wCur * taper);
            wCur *= fade;
        }
    }
    return float4(sum * norm, 1.0f);
}

fragment float4 compGlareCombine(CompScreen in [[stage_in]],
                                 texture2d<float> baseTex [[texture(0)]],
                                 texture2d<float> mask [[texture(1)]],
                                 texture2d<float> glowTex [[texture(2)]],
                                 constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 base = baseTex.read(p).rgb;
    float w = compWeight(mask, p, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    float3 glow = glowTex.sample(compLinear, in.uv).rgb;
    float3 eff = base + glow * u.u0.x;
    return float4(compMixMasked(base, eff, u.i3.x, w), 1.0f);
}

// MARK: - 8. Mist

fragment float4 compMist(CompScreen in [[stage_in]],
                         texture2d<float> src [[texture(0)]],
                         texture2d<float> mask [[texture(1)]],
                         texture2d<float> linearDepth [[texture(2)]],
                         constant CompUniforms &u [[buffer(0)]]) {
    uint2 p = uint2(in.clip.xy);
    float3 base = src.read(p).rgb;
    float w = compWeight(mask, p, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    uint2 srcSize = uint2(src.get_width(), src.get_height());
    uint2 dSize = uint2(linearDepth.get_width(), linearDepth.get_height());
    float z = linearDepth.read(compMappedCoord(p, srcSize, dSize)).r;
    float t = (isfinite(z) && z < 1e9f) ? saturate((z - u.u0.x) * u.u0.y) : 1.0f;
    uint falloff = u.i0.x;
    float f = falloff == 0u ? t : (falloff == 1u ? (t * t) : sqrt(t));
    float mw = f * u.u0.z;
    float3 eff = base * (1.0f - mw) + u.u1.rgb * mw;
    return float4(compMixMasked(base, eff, u.i3.x, w), 1.0f);
}

// MARK: - 9. Lens finishing

fragment float4 compLensCA(CompScreen in [[stage_in]],
                           texture2d<float> src [[texture(0)]],
                           constant CompUniforms &u [[buffer(0)]]) {
    float2 p = floor(in.clip.xy);
    uint2 pi = uint2(p);
    float dx = (p.x - u.u0.y) * u.u1.x;
    float dy = (p.y - u.u0.z) * u.u1.y;
    float r = sqrt(dx * dx + dy * dy);
    float scale = r * u.u0.x * 0.5f;
    float2 shift = float2(dx, dy) * scale;
    float2 invSize = u.u1.zw;
    float red = src.sample(compLinear, (p + shift + 0.5f) * invSize).r;
    float green = src.read(pi).g;
    float blue = src.sample(compLinear, (p - shift + 0.5f) * invSize).b;
    return float4(red, green, blue, 1.0f);
}

fragment float4 compLensSharpen(CompScreen in [[stage_in]],
                                texture2d<float> src [[texture(0)]],
                                constant CompUniforms &u [[buffer(0)]]) {
    int2 p = int2(in.clip.xy);
    int2 size = int2(src.get_width(), src.get_height());
    int xm = max(0, p.x - 1), xp = min(size.x - 1, p.x + 1);
    int ym = max(0, p.y - 1), yp = min(size.y - 1, p.y + 1);
    float3 corners = src.read(uint2(xm, ym)).rgb + src.read(uint2(xp, ym)).rgb
                   + src.read(uint2(xm, yp)).rgb + src.read(uint2(xp, yp)).rgb;
    float3 edges = (src.read(uint2(p.x, ym)).rgb + src.read(uint2(xm, p.y)).rgb
                  + src.read(uint2(xp, p.y)).rgb + src.read(uint2(p.x, yp)).rgb) * 2.0f;
    float3 center = src.read(uint2(p)).rgb;
    float3 blurred = (corners + edges + center * 4.0f) * (1.0f / 16.0f);
    return float4(max(float3(0.0f), center + (center - blurred) * u.u0.x), 1.0f);
}

inline ulong compMix64(ulong z0) {
    ulong z = z0 + 0x9E3779B97F4A7C15ul;
    z = (z ^ (z >> 30u)) * 0xBF58476D1CE4E5B9ul;
    z = (z ^ (z >> 27u)) * 0x94D049BB133111EBul;
    return z ^ (z >> 31u);
}

inline float compGrainNoise(long gx, long gy, ulong seed) {
    ulong h0 = compMix64(seed ^ (as_type<ulong>(gx) * 0x517CC1B727220A95ul)
                              ^ (as_type<ulong>(gy) * 0x2545F4914F6CDD1Dul));
    ulong h1 = compMix64(h0 ^ 0xA0761D6478BD642Ful);
    ulong h2 = compMix64(h1 ^ 0xE7037ED1A0B428DBul);
    const float scale = 2.0f / 16777215.0f;
    float u0 = float(h0 >> 40u) * scale - 1.0f;
    float u1 = float(h1 >> 40u) * scale - 1.0f;
    float u2 = float(h2 >> 40u) * scale - 1.0f;
    return (u0 + u1 + u2) * 0.57735027f;
}

fragment float4 compLensFinish(CompScreen in [[stage_in]],
                               texture2d<float> origBase [[texture(0)]],
                               texture2d<float> mask [[texture(1)]],
                               texture2d<float> working [[texture(2)]],
                               constant CompUniforms &u [[buffer(0)]]) {
    uint2 pi = uint2(in.clip.xy);
    float3 base = origBase.read(pi).rgb;
    float w = compWeight(mask, pi, u);
    if (w <= 0.0f) return float4(base, 1.0f);
    float3 c = working.read(pi).rgb;
    float2 p = floor(in.clip.xy);
    float vignette = u.u0.x;
    float grain = u.u0.w;
    if (vignette > 0.0f) {
        float ux = (p.x - u.u1.x) * u.u1.z;
        float uy = (p.y - u.u1.y) * u.u1.w;
        float r2 = (ux * ux) * u.u0.y + (uy * uy) * u.u0.z;
        float dist = sqrt(r2) * 0.70710678f;
        c *= 1.0f - vignette * compSmoothstep(0.35f, 1.0f, dist);
    }
    if (grain > 0.0f) {
        ulong seed = ulong(u.i0.x) | (ulong(u.i0.y) << 32u);
        float invSize = u.u2.x;
        float gxF = p.x * invSize;
        float gyF = p.y * invSize;
        float n;
        if (u.u2.y > 0.5f) {
            float fx = floor(gxF), fy = floor(gyF);
            float tx = gxF - fx, ty = gyF - fy;
            long ix = long(fx), iy = long(fy);
            float n00 = compGrainNoise(ix, iy, seed);
            float n10 = compGrainNoise(ix + 1, iy, seed);
            float n01 = compGrainNoise(ix, iy + 1, seed);
            float n11 = compGrainNoise(ix + 1, iy + 1, seed);
            n = mix(mix(n00, n10, tx), mix(n01, n11, tx), ty);
        } else {
            n = compGrainNoise(long(floor(gxF)), long(floor(gyF)), seed);
        }
        float lum = max(0.0f, u.u6.x * c.x + u.u6.y * c.y + u.u6.z * c.z);
        float delta = n * grain * (0.04f + 0.22f * sqrt(min(lum, 4.0f)));
        c = max(float3(0.0f), c + delta);
    }
    return float4(compMixMasked(base, c, u.i3.x, w), 1.0f);
}
"""

/// Raster object-ID fragment shader compiled lazily alongside `meridianMetalHead`.
let meridianCompositeObjectIDSource = meridianMetalHead + """
struct CompObjectSurface {
    float4 clip [[position]];
    float2 uv;
    float altitude;
};

vertex CompObjectSurface compObjectIDVertex(VertexIn v [[stage_in]],
                                            constant Frame &f [[buffer(1)]],
                                            constant Object &o [[buffer(2)]]) {
    float3 p = o.offset.xyz + yaw(v.position * o.scale.xyz, o.offset.w, o.scale.w);
    return {cameraClip(p, f), v.uv, f.effects.y > 0 ? p.y + f.effects.x : 1.0f};
}

fragment uint compObjectID(CompObjectSurface in [[stage_in]],
                           constant Object &o [[buffer(2)]],
                           constant uint &objectID [[buffer(3)]],
                           texture2d<float> albedo [[texture(0)]]) {
    if (in.altitude < 0.0f) discard_fragment();
    if (o.material.y > 0.0f && albedo.sample(tiled, in.uv, level(0)).a < o.material.y) discard_fragment();
    return objectID;
}
"""

#if os(macOS)
/// Compiled in the path library to share pathQuery and the material argument buffer.
let meridianRayPrimaryGuidesSource = """

kernel void compRayPrimaryGuides(constant Frame &f [[buffer(0)]],
                                 device const uint *objectIDs [[buffer(1)]],
                                 instance_acceleration_structure world [[buffer(2)]],
                                 device const PathObject *objects [[buffer(3)]],
                                 texture2d<uint, access::write> outObjectID [[texture(0)]],
                                 texture2d<float, access::write> outDepth [[texture(1)]],
                                 uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= outObjectID.get_width() || pixel.y >= outObjectID.get_height()) return;
    uint grid = outObjectID.get_width() / outDepth.get_width();
    float2 xy = ((float2(pixel) + 0.5f) / float(grid)) * f.viewport.xy * float2(2.0f, -2.0f) + float2(-1.0f, 1.0f);
    float3 offset = pixelOffset(xy, f);
    float3 origin = parallelView(f) ? offset : float3(0.0f);
    float3 direction = viewDirection(f.forward.xyz + offset, f);
    float cosView = dot(direction, f.forward.xyz);
    float lo = f.forward.w / cosView, hi = f.sun.w / cosView;
    if (f.effects.y > 0.0f) {
        if (direction.y > 0.0f) lo = max(lo, -(f.effects.x + origin.y) / direction.y);
        else if (direction.y < 0.0f) hi = min(hi, -(f.effects.x + origin.y) / direction.y);
        else if (f.effects.x + origin.y < 0.0f) hi = 0.0f;
    }
    uint oid = 0u;
    float z = 1e10f;
    if (lo < hi) {
        PathHit hit = pathQuery(ray(origin, direction, lo, hi), world, objects, false);
        if (hit.distance >= 0.0f) {
            oid = objectIDs[hit.instance];
            z = hit.distance * cosView;
        }
    }
    outObjectID.write(uint4(oid), pixel);
    if (all(pixel % grid == grid / 2u)) outDepth.write(float4(z), pixel / grid);
}

kernel void compRayClearGuides(texture2d<uint, access::write> outObjectID [[texture(0)]],
                               texture2d<float, access::write> outDepth [[texture(1)]],
                               uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= outObjectID.get_width() || pixel.y >= outObjectID.get_height()) return;
    outObjectID.write(uint4(0u), pixel);
    uint grid = outObjectID.get_width() / outDepth.get_width();
    if (all(pixel % grid == grid / 2u)) outDepth.write(float4(1e10f), pixel / grid);
}
"""
#endif
#endif
