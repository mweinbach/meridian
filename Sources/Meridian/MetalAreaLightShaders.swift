#if canImport(MetalKit)
/// Shared MSL struct definitions and analytic beam/range helpers matching `AreaLight.swift`.
/// Spliced into both the raster area-light libraries and the Metal path tracer.
let meridianAreaLightTypes = """
struct PackedAreaLight {
    float4 position; // xyz = camera-relative center, w = shape (0 rect, 1 disk, 2 sphere, 3 tube)
    float4 right;    // xyz = unit +X, w = half-width (rect/tube) or radius (disk/sphere)
    float4 up;       // xyz = unit +Y, w = half-height (rect) or radius (disk/sphere/tube)
    float4 forward;  // xyz = unit -Z emission axis, w = cos(spread * 0.5) (< -1 = full hemisphere)
    float4 radiance; // xyz = effective linear RGB radiance, w = 1 / range^2 (0 = unclipped in PT)
    float4 params;   // x = surface area, y = flags bitmask, z = shadow slot (-1..3), w = shadow bias
};
struct LocalShadowSlot {
    float4 origin;  // xyz = camera-relative light origin, w = near
    float4 right;   // xyz = unit right, w = tanHalfFovX
    float4 up;      // xyz = unit up, w = tanHalfFovY
    float4 forward; // xyz = unit forward, w = far
    float4 params;  // x, y = tile UV origin, z = bias, w = 1 / (far - near)
};
struct OmniShadowSlot {
    float4 origin;  // xyz = camera-relative light origin, w = near
    float4 params;  // x = far, y = bias, z = 1 / (far - near), w = tanHalfFov
};
struct AreaLights {
    uint4 counts;               // x = area count, y = spotCount | (omniCount << 4), z = PT point shadow bitmask, w = hasLinks
    int4 pointSlots[8];         // 32 raster local shadow slot indices for Frame.lights (-1 none, 0..3 spot, 4..7 omni)
    LocalShadowSlot shadows[4]; // up to 4 perspective shadow atlas tiles
    PackedAreaLight lights[16]; // up to 16 analytic area lights
    uint4 pointLinkMasks[8];    // 32 point-light link bits (0 = unlinked, 1 << bit = linked)
    uint4 areaLinkMasks[4];     // 16 area-light link bits (0 = unlinked, 1 << bit = linked)
    OmniShadowSlot omnis[4];    // up to 4 omnidirectional 6-face cube shadow descriptors
};

inline uint pointLinkBit(uint i, constant AreaLights &a) {
    uint4 row = a.pointLinkMasks[i >> 2];
    uint lane = i & 3u;
    return lane == 0u ? row.x : (lane == 1u ? row.y : (lane == 2u ? row.z : row.w));
}
inline uint areaLinkBit(uint i, constant AreaLights &a) {
    uint4 row = a.areaLinkMasks[i >> 2];
    uint lane = i & 3u;
    return lane == 0u ? row.x : (lane == 1u ? row.y : (lane == 2u ? row.z : row.w));
}
inline bool lightLinked(uint bit, uint receiverMask) {
    return bit == 0u || (receiverMask & bit) != 0u;
}

float areaSpreadWeight(float cosTheta, float cosHalfSpread) {
    if (cosHalfSpread < -1.0f) return cosTheta > 0.0f ? 1.0f : 0.0f;
    if (cosTheta <= cosHalfSpread) return 0.0f;
    float t = (cosTheta - cosHalfSpread) / max(1e-6f, 1.0f - cosHalfSpread);
    return t * t * (3.0f - 2.0f * t);
}
float areaRangeFade(float d2, float invRangeSq) {
    if (invRangeSq <= 0.0f) return 1.0f;
    float part = d2 * invRangeSq;
    if (part >= 1.0f) return 0.0f;
    float fade = 1.0f - part * part;
    return fade * fade;
}
"""

/// Raster-only local shadow atlas rendering/sampling and analytic area-light shading,
/// mirrored from `LocalShadowAtlas.swift` and `SoftwareAreaLights.swift`.
///
/// Shadow tiles are sampled once per fragment in uniform control flow via `evalLocalShadows`
/// and passed into the per-light loops as a `float4` to keep the shader compact and avoid
/// dynamic constant-buffer indexing with `sample_compare` on Apple GPUs.
let meridianAreaLightMath = meridianAreaLightTypes + """
constant float areaInset = 1.29f;
constant float localShadowTile = \(LocalShadowAtlas.tile).0f;
constant float localShadowOmniTile = \(LocalShadowAtlas.omniTile).0f;
constant float localShadowInvAtlas = \(1.0 / Float(LocalShadowAtlas.size))f;
constant float2 localShadowOmniInvAtlas = float2(\(1.0 / Float(LocalShadowAtlas.omniAtlasWidth))f, \(1.0 / Float(LocalShadowAtlas.omniAtlasHeight))f);

struct LocalShadowVis {
    float4 spot;
    float4 omni;
};

vertex Screen localShadowVertex(VertexIn v [[stage_in]], constant LocalShadowSlot &slot [[buffer(1)]],
                                constant Object &o [[buffer(2)]]) {
    float3 p = o.offset.xyz + yaw(v.position * o.scale.xyz, o.offset.w, o.scale.w) - slot.origin.xyz;
    float z = dot(p, slot.forward.xyz);
    float depth = slot.origin.w * (slot.forward.w - z) * slot.params.w;
    return {float4(dot(p, slot.right.xyz) / slot.right.w, dot(p, slot.up.xyz) / slot.up.w, depth, z), v.uv};
}

float sampleLocalShadow(float3 p, float3 geom, LocalShadowSlot slot, depth2d<float> atlas,
                        float tilePx, float2 tileScale, float2 invAtlas) {
    constexpr sampler pcf(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::greater_equal);
    float near = slot.origin.w;
    float far = slot.forward.w;
    float3 toLight = slot.origin.xyz - p;
    float dist2 = dot(toLight, toLight);
    if (dist2 <= near * near || dist2 >= far * far) return 1.0f;
    float3 lDir = toLight * rsqrt(dist2);
    float nl = dot(geom, lDir);
    if (nl <= 0.0f) return 1.0f;
    float rawZ = dot(p - slot.origin.xyz, slot.forward.xyz);
    float texelWorld = 2.0f * max(slot.right.w, slot.up.w) * max(near, rawZ) / tilePx;
    float bias = slot.params.z;
    float sinTheta = sqrt(saturate(1.0f - nl * nl));
    float normalOffset = max(bias, 1.8f * texelWorld) * sinTheta + bias * 0.5f;
    float3 q = (p + geom * normalOffset + lDir * (bias * 0.5f)) - slot.origin.xyz;
    float qz = dot(q, slot.forward.xyz);
    if (qz <= near || qz >= far) return 1.0f;
    float2 ndc = float2(dot(q, slot.right.xyz) / (slot.right.w * qz),
                        dot(q, slot.up.xyz) / (slot.up.w * qz));
    float edge = max(abs(ndc.x), abs(ndc.y));
    if (edge >= 1.0f) return 1.0f;
    float2 uv = ndc * float2(0.5f, -0.5f) + 0.5f;
    float refZ = near * (far - qz) * slot.params.w / qz;
    float2 tileMin = slot.params.xy + 0.5f * invAtlas;
    float2 tileMax = slot.params.xy + tileScale - 0.5f * invAtlas;
    float2 baseUV = slot.params.xy + uv * tileScale;
    float2 d = float2(0.72f, 0.32f) * invAtlas;
    float2 e = float2(-0.32f, 0.72f) * invAtlas;
    float lit = atlas.sample_compare(pcf, clamp(baseUV + d, tileMin, tileMax), refZ, level(0))
              + atlas.sample_compare(pcf, clamp(baseUV - d, tileMin, tileMax), refZ, level(0))
              + atlas.sample_compare(pcf, clamp(baseUV + e, tileMin, tileMax), refZ, level(0))
              + atlas.sample_compare(pcf, clamp(baseUV - e, tileMin, tileMax), refZ, level(0));
    return mix(0.25f * lit, 1.0f, smoothstep(0.90f, 1.0f, edge));
}

float sampleOmniShadow(float3 p, float3 geom, OmniShadowSlot omni, uint omniIndex, depth2d<float> atlas) {
    constexpr sampler pcf(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::greater_equal);
    float near = omni.origin.w;
    float far = omni.params.x;
    float3 toLight = omni.origin.xyz - p;
    float dist2 = dot(toLight, toLight);
    if (dist2 <= near * near || dist2 >= far * far) return 1.0f;
    float3 lDir = toLight * rsqrt(dist2);
    float nl = dot(geom, lDir);
    if (nl <= 0.0f) return 1.0f;
    float3 raw = abs(p - omni.origin.xyz);
    float rawZ = max(raw.x, max(raw.y, raw.z));
    float tanFov = omni.params.w;
    float texelWorld = 2.0f * tanFov * max(near, rawZ) / localShadowOmniTile;
    float bias = omni.params.y;
    float sinTheta = sqrt(saturate(1.0f - nl * nl));
    float normalOffset = max(bias, 1.8f * texelWorld) * sinTheta + bias * 0.5f;
    float3 q = (p + geom * normalOffset + lDir * (bias * 0.5f)) - omni.origin.xyz;
    float3 aq = abs(q);
    uint face;
    float qz, rx, ry;
    if (aq.x >= aq.y && aq.x >= aq.z) {
        if (q.x >= 0.0f) { face = 0u; qz = q.x; rx = q.z; ry = q.y; }
        else { face = 1u; qz = -q.x; rx = -q.z; ry = q.y; }
    } else if (aq.y >= aq.z) {
        if (q.y >= 0.0f) { face = 2u; qz = q.y; rx = q.x; ry = q.z; }
        else { face = 3u; qz = -q.y; rx = q.x; ry = -q.z; }
    } else {
        if (q.z >= 0.0f) { face = 4u; qz = q.z; rx = -q.x; ry = q.y; }
        else { face = 5u; qz = -q.z; rx = q.x; ry = q.y; }
    }
    if (qz <= near || qz >= far) return 1.0f;
    float invDen = 1.0f / (tanFov * qz);
    float2 uv = float2(rx * invDen, -ry * invDen) * 0.5f + 0.5f;
    float refZ = near * (far - qz) * omni.params.z / qz;
    uint col = (omniIndex & 1u) * 3u + (face >= 3u ? face - 3u : face);
    uint row = (omniIndex >> 1) * 2u + (face >= 3u ? 1u : 0u);
    float2 tileOrigin = float2(float(col) * 0.125f, float(row) * 0.25f);
    float2 tileScale = float2(0.125f, 0.25f);
    float2 tileMin = tileOrigin + 0.5f * localShadowOmniInvAtlas;
    float2 tileMax = tileOrigin + tileScale - 0.5f * localShadowOmniInvAtlas;
    float2 baseUV = tileOrigin + uv * tileScale;
    float2 d = float2(0.72f, 0.32f) * localShadowOmniInvAtlas;
    float2 e = float2(-0.32f, 0.72f) * localShadowOmniInvAtlas;
    float lit = atlas.sample_compare(pcf, clamp(baseUV + d, tileMin, tileMax), refZ, level(0))
              + atlas.sample_compare(pcf, clamp(baseUV - d, tileMin, tileMax), refZ, level(0))
              + atlas.sample_compare(pcf, clamp(baseUV + e, tileMin, tileMax), refZ, level(0))
              + atlas.sample_compare(pcf, clamp(baseUV - e, tileMin, tileMax), refZ, level(0));
    return 0.25f * lit;
}

LocalShadowVis evalLocalShadows(float3 p, float3 geom, constant AreaLights &a, depth2d<float> atlas) {
    LocalShadowVis vis;
    vis.spot = float4(1.0f);
    vis.omni = float4(1.0f);
    uint spotCount = min(a.counts.y & 0xfu, 4u);
    uint omniCount = min((a.counts.y >> 4) & 0xfu, 4u);
    if (spotCount > 0u) {
        float tilePx = (omniCount == 0u || spotCount <= 2u) ? localShadowTile : localShadowOmniTile;
        float2 invAtlas = omniCount == 0u ? float2(localShadowInvAtlas) : localShadowOmniInvAtlas;
        float2 tileScale = omniCount == 0u ? float2(0.5f)
            : (spotCount <= 2u ? float2(0.25f, 0.5f) : float2(0.125f, 0.25f));
        for (uint s = 0u; s < spotCount; ++s) {
            LocalShadowSlot slot = s == 0u ? a.shadows[0]
                : (s == 1u ? a.shadows[1] : (s == 2u ? a.shadows[2] : a.shadows[3]));
            float v = sampleLocalShadow(p, geom, slot, atlas, tilePx, tileScale, invAtlas);
            if (s == 0u) vis.spot.x = v;
            else if (s == 1u) vis.spot.y = v;
            else if (s == 2u) vis.spot.z = v;
            else vis.spot.w = v;
        }
    }
    if (omniCount > 0u) {
        for (uint k = 0u; k < omniCount; ++k) {
            OmniShadowSlot omni = k == 0u ? a.omnis[0]
                : (k == 1u ? a.omnis[1] : (k == 2u ? a.omnis[2] : a.omnis[3]));
            float v = sampleOmniShadow(p, geom, omni, k, atlas);
            if (k == 0u) vis.omni.x = v;
            else if (k == 1u) vis.omni.y = v;
            else if (k == 2u) vis.omni.z = v;
            else vis.omni.w = v;
        }
    }
    return vis;
}

float pickLocalSlot(LocalShadowVis vis, int slot) {
    if (slot == 0) return vis.spot.x;
    if (slot == 1) return vis.spot.y;
    if (slot == 2) return vis.spot.z;
    if (slot == 3) return vis.spot.w;
    if (slot == 4) return vis.omni.x;
    if (slot == 5) return vis.omni.y;
    if (slot == 6) return vis.omni.z;
    if (slot == 7) return vis.omni.w;
    return 1.0f;
}

float pointLocalShadow(uint i, constant AreaLights &a, LocalShadowVis vis) {
    if (a.counts.y == 0u) return 1.0f;
    uint word = i >> 2;
    int4 row = a.pointSlots[word];
    uint lane = i & 3u;
    int slot = lane == 0u ? row.x : (lane == 1u ? row.y : (lane == 2u ? row.z : row.w));
    return pickLocalSlot(vis, slot);
}

struct AreaGather {
    float form, solid, weight;
    float3 toward, front;
    bool valid;
};

AreaGather areaGather(PackedAreaLight light, float3 c, float3 n) {
    AreaGather g;
    g.form = 0.0f; g.solid = 0.0f; g.weight = 0.0f;
    g.toward = float3(0.0f); g.front = float3(0.0f); g.valid = false;
    float d2 = dot(c, c);
    float fade = areaRangeFade(d2, light.radiance.w);
    if (fade <= 0.0f || d2 <= 1e-12f) return g;
    int shape = int(light.position.w + 0.5f);
    uint flags = uint(light.params.y);
    bool twoSided = (flags & 1u) != 0u;
    if (shape == 1) {
        float3 front = light.forward.xyz;
        float side = -dot(c, front);
        if (!twoSided) { if (side <= 1e-6f) return g; }
        else { if (abs(side) <= 1e-6f) return g; if (side < 0.0f) front = -front; }
        float3 toward = c * rsqrt(d2);
        float cosL = max(0.0f, -dot(front, toward));
        float spreadW = areaSpreadWeight(cosL, light.forward.w);
        if (spreadW <= 0.0f) return g;
        float r2 = light.right.w * light.right.w;
        float sin2 = r2 / (d2 + r2);
        float form = emitterSphere(dot(n, toward), sin2) * cosL;
        if (form <= 0.0f) return g;
        g.form = form; g.solid = M_PI_F * sin2 * cosL; g.toward = toward; g.front = front; g.weight = fade * spreadW; g.valid = true;
        return g;
    }
    if (shape == 2) {
        float r = light.right.w;
        if (d2 <= r * r) return g;
        float3 toward = c * rsqrt(d2);
        float sin2 = (r * r) / d2;
        float form = emitterSphere(dot(n, toward), sin2);
        if (form <= 0.0f) return g;
        g.form = form; g.solid = M_PI_F * min(1.0f, sin2); g.toward = toward; g.front = -toward; g.weight = fade; g.valid = true;
        return g;
    }
    // Single shared horizon-clipped quad evaluation for rectangle (0) and tube strip (3).
    float3 u = light.right.xyz;
    float3 w = light.up.xyz;
    float hx = light.right.w;
    float hy = light.up.w;
    float3 front = light.forward.xyz;
    float quadScale = 1.0f;
    float capForm = 0.0f, capSolid = 0.0f;
    float3 fallbackToward = float3(0.0f);
    if (shape == 0) {
        float side = -dot(c, front);
        if (!twoSided) { if (side <= 1e-6f) return g; }
        else { if (abs(side) <= 1e-6f) return g; if (side < 0.0f) front = -front; }
    } else {
        float r2 = hy * hy;
        float proj = dot(-c, u);
        float px = clamp(proj, -hx, hx);
        float3 closest = c + u * px;
        if (dot(closest, closest) <= r2) return g;
        fallbackToward = unit(closest);
        front = -fallbackToward;
        float3 away = -c - u * proj;
        float reach = length(away);
        if (reach > 1e-4f) {
            w = cross(away / reach, u);
            quadScale = smoothstep(0.0f, hy, reach);
        } else {
            quadScale = 0.0f;
        }
        float3 c0 = c - u * hx, c1 = c + u * hx;
        float d02 = max(r2 * 1.0001f, dot(c0, c0));
        float d12 = max(r2 * 1.0001f, dot(c1, c1));
        float s0 = emitterSphere(dot(n, c0 * rsqrt(d02)), r2 / d02);
        float s1 = emitterSphere(dot(n, c1 * rsqrt(d12)), r2 / d12);
        float cosA = dot(-c * rsqrt(d2), u);
        float w0 = 0.5f * (1.0f - cosA), w1 = 0.5f * (1.0f + cosA);
        capForm = w0 * s0 + w1 * s1;
        capSolid = M_PI_F * (w0 * min(1.0f, r2 / d02) + w1 * min(1.0f, r2 / d12));
    }
    float qForm = 0.0f, qSolid = 0.0f;
    float3 toward = fallbackToward;
    if (quadScale > 0.0f) {
        float3 x = u * hx, y = w * hy;
        float3 q0 = c - x - y, q1 = c + x - y, q2 = c + x + y, q3 = c - x + y;
        float h0 = dot(n, q0), h1 = dot(n, q1), h2 = dot(n, q2), h3 = dot(n, q3);
        if (max(max(h0, h1), max(h2, h3)) > 0.0f) {
            float3 total = emitterEdge(unit(q0), unit(q1)) + emitterEdge(unit(q1), unit(q2))
                         + emitterEdge(unit(q2), unit(q3)) + emitterEdge(unit(q3), unit(q0));
            bool turned = dot(total, c) < 0.0f;
            if (turned) total = -total;
            float size = length(total);
            if (size > 1e-9f) {
                toward = total / size;
                float rawForm;
                if (min(min(h0, h1), min(h2, h3)) > 0.0f) {
                    rawForm = dot(n, total);
                } else {
                    float3 qs[4] = { q0, q1, q2, q3 };
                    float hs[4] = { h0, h1, h2, h3 };
                    float sum = 0.0f;
                    float3 leave = float3(0.0f), enter = float3(0.0f);
                    bool left = false, entered = false;
                    for (uint k = 0u; k < 4u; ++k) {
                        uint j = (k + 1u) & 3u;
                        float ha = hs[k], hb = hs[j];
                        if (ha <= 0.0f && hb <= 0.0f) continue;
                        float3 from = qs[k], to = qs[j];
                        float3 cut = from + (to - from) * (ha / (ha - hb));
                        if (ha <= 0.0f) { if (ha < 0.0f) from = cut; enter = from; entered = true; }
                        if (hb <= 0.0f) { if (hb < 0.0f) to = cut; leave = to; left = true; }
                        sum += dot(n, emitterEdge(unit(from), unit(to)));
                    }
                    if (left && entered) sum += dot(n, emitterEdge(unit(leave), unit(enter)));
                    rawForm = turned ? -sum : sum;
                }
                if (rawForm > 0.0f) {
                    qForm = rawForm * quadScale;
                    qSolid = M_PI_F * size * quadScale;
                }
            }
        }
    }
    float totalForm = qForm + capForm;
    if (totalForm <= 0.0f) return g;
    float spreadW = 1.0f;
    if (shape == 0) {
        if (qForm <= 0.0f) return g;
        spreadW = areaSpreadWeight(max(0.0f, -dot(front, toward)), light.forward.w);
        if (spreadW <= 0.0f) return g;
    } else {
        front = -toward;
    }
    g.form = totalForm; g.solid = qSolid + capSolid; g.toward = toward; g.front = front; g.weight = fade * spreadW; g.valid = true;
    return g;
}

float3 areaMirrorDir(PackedAreaLight light, float3 c, float3 front, float3 r, float alpha) {
    int shape = int(light.position.w + 0.5f);
    if (shape == 0 || shape == 1) {
        float3 u = light.right.xyz, w = light.up.xyz;
        float slope = dot(r, front);
        float reach = slope < -1e-5f ? dot(c, front) / slope : max(0.0f, dot(c, r));
        float3 hit = r * reach - c;
        float2 at = float2(dot(hit, u), dot(hit, w));
        if (shape == 0) {
            float2 ext = float2(light.right.w, light.up.w);
            float3 near = c + u * clamp(at.x, -ext.x, ext.x) + w * clamp(at.y, -ext.y, ext.y);
            float2 held = max(float2(0.0f), ext - areaInset * alpha * length(near));
            return unit(c + u * clamp(at.x, -held.x, held.x) + w * clamp(at.y, -held.y, held.y));
        }
        float rad = light.right.w;
        float len = length(at);
        float3 near = c + (u * at.x + w * at.y) * (len > rad ? rad / len : 1.0f);
        float held = max(0.0f, rad - areaInset * alpha * length(near));
        return unit(c + (u * at.x + w * at.y) * (len > held ? held / max(1e-6f, len) : 1.0f));
    }
    float3 anchor = c;
    float rad = light.right.w;
    if (shape == 3) {
        float3 u = light.right.xyz;
        float hl = light.right.w;
        rad = light.up.w;
        float3 l0 = c - u * hl;
        float3 ld = u * (2.0f * hl);
        float rl0 = dot(r, l0), rld = dot(r, ld), l0ld = dot(l0, ld);
        float ld2 = max(1e-8f, dot(ld, ld));
        anchor = l0 + ld * saturate((rl0 * rld - l0ld) / max(1e-8f, ld2 - rld * rld));
    }
    float3 off = r * max(0.0f, dot(anchor, r)) - anchor;
    float held = max(0.0f, rad - areaInset * alpha * length(anchor));
    return unit(anchor + off * min(1.0f, held / max(1e-6f, length(off))));
}

float3 areaLightStandard(Finish s, float3 v, float3 p, constant AreaLights &a, LocalShadowVis localVis, uint linkMask = 0xffffffffu) {
    uint count = min(a.counts.x, 16u);
    if (count == 0u) return float3(0.0f);
    float3 n = s.normal;
    float nv = max(0.001f, dot(n, v));
    float3 refl = n * (2.0f * dot(n, v)) - v;
    float alpha = s.roughness * s.roughness;
    float a2 = max(1e-5f, alpha * alpha);
    bool own = s.mask > 0.0f && (s.kind == skinKind || s.kind == hairKind || s.kind == fabricKind || s.kind == eyeKind);
    float3 lit = float3(0.0f);
    for (uint i = 0u; i < count; ++i) {
        if (a.counts.w != 0u && !lightLinked(areaLinkBit(i, a), linkMask)) continue;
        PackedAreaLight light = a.lights[i];
        float3 c = light.position.xyz - p;
        AreaGather g = areaGather(light, c, n);
        if (!g.valid) continue;
        float reach = g.weight * pickLocalSlot(localVis, int(light.params.z));
        if (reach <= 0.0f) continue;
        float3 glow = light.radiance.xyz * reach;
        if (own) {
            lit += direct(s, v, g.toward, false) * glow * (M_PI_F * g.form / max(0.05f, dot(n, g.toward)));
            continue;
        }
        float3 mean = unit(v + g.toward);
        lit += (1.0f - s.f0) * (1.0f - fifth(1.0f - saturate(dot(v, mean)))) * s.base * glow * g.form;
        float3 mirror = areaMirrorDir(light, c, g.front, refl, alpha);
        float nl = dot(n, mirror);
        if (nl <= 0.0f) continue;
        float3 h = unit(v + mirror);
        float nh = saturate(dot(n, h));
        float d = 1.0f + (a2 - 1.0f) * nh * nh;
        float ggx = a2 / (M_PI_F * d * d);
        float mask = 0.5f / (nl * sqrt(a2 + (1.0f - a2) * nv * nv) + nv * sqrt(a2 + (1.0f - a2) * nl * nl));
        float3 fresnel = s.f0 + (1.0f - s.f0) * fifth(1.0f - saturate(dot(v, h)));
        float widened = a2 * nv / (a2 * nv + g.solid / (4.0f * M_PI_F));
        lit += fresnel * glow * (ggx * mask * widened * nl * g.solid);
    }
    return lit;
}

float3 areaLightPrincipled(float3 n, float3 v, float3 p, float nv,
                           float3 diffuseKD, float3 f0Base, float3 f90Base,
                           float alphaB, float aB2, float visB, float tr, float eta,
                           float coat, float alphaC, float aC2, float visC,
                           float3 sheenColor, float alphaS, float belowCoat, float sheenAtten,
                           constant AreaLights &a, LocalShadowVis localVis, uint linkMask = 0xffffffffu) {
    uint count = min(a.counts.x, 16u);
    if (count == 0u) return float3(0.0f);
    float3 refl = n * (2.0f * dot(n, v)) - v;
    bool hasSheen = any(sheenColor > 0.0f);
    float3 lit = float3(0.0f);
    for (uint i = 0u; i < count; ++i) {
        if (a.counts.w != 0u && !lightLinked(areaLinkBit(i, a), linkMask)) continue;
        PackedAreaLight light = a.lights[i];
        float3 c = light.position.xyz - p;
        AreaGather g = areaGather(light, c, n);
        if (!g.valid) continue;
        float reach = g.weight * pickLocalSlot(localVis, int(light.params.z));
        if (reach <= 0.0f) continue;
        float3 glow = light.radiance.xyz * reach;
        float3 baseOut = diffuseKD * g.form;
        float3 mBase = areaMirrorDir(light, c, g.front, refl, alphaB);
        float nlB = dot(n, mBase);
        if (nlB > 0.0f) {
            float3 h = unit(v + mBase);
            float nh = saturate(dot(n, h));
            float vh = saturate(dot(v, h));
            float sPDF = pbrGGXPDF(nh, aB2, visB);
            float g1B = pbrGGXG1(nlB, aB2);
            float widenedB = aB2 * nv / (aB2 * nv + g.solid / (4.0f * M_PI_F));
            baseOut += pbrSchlick3(vh, f0Base, f90Base) * (sPDF * g1B * widenedB * g.solid);
            if (tr > 0.0f) {
                float fg = pbrFresnelDielectric(vh, eta);
                baseOut += float3(tr * fg * sPDF * g1B * widenedB * g.solid);
            }
        }
        float3 coatOut = float3(0.0f);
        if (coat > 0.0f) {
            float3 mCoat = areaMirrorDir(light, c, g.front, refl, alphaC);
            float nlC = dot(n, mCoat);
            if (nlC > 0.0f) {
                float3 h = unit(v + mCoat);
                float nh = saturate(dot(n, h));
                float vh = saturate(dot(v, h));
                float cPDF = pbrGGXPDF(nh, aC2, visC);
                float g1C = pbrGGXG1(nlC, aC2);
                float widenedC = aC2 * nv / (aC2 * nv + g.solid / (4.0f * M_PI_F));
                float fc = pbrSchlick(vh, 0.04f);
                coatOut = float3(coat * fc * cPDF * g1C * widenedC * g.solid);
            }
        }
        float3 sheenOut = float3(0.0f);
        if (hasSheen) {
            float nlS = dot(n, g.toward);
            if (nlS > 0.0f) {
                float3 h = unit(v + g.toward);
                float nh = saturate(dot(n, h));
                sheenOut = sheenColor * (pbrCharlie(nv, nlS, nh, alphaS) * g.solid);
            }
        }
        lit += (baseOut * belowCoat + coatOut * sheenAtten + sheenOut) * glow;
    }
    return lit;
}
"""

/// Lazily compiled standard Metal library for scenes with area lights or local shadow casters.
/// Keeps `meridianMetalSource` and `meridianPrincipledSource` byte-for-byte unchanged.
let meridianAreaLightSource = meridianMetalHead + meridianAreaLightMath
    + meridianSurfaceShader(emitters: false, area: true) + meridianFinishShader(emitters: false, area: true)
    + meridianSurfaceShader(emitters: true, area: true) + meridianFinishShader(emitters: true, area: true)

/// Lazily compiled principled PBR Metal library for scenes with area lights or local shadow casters.
let meridianPrincipledAreaSource = meridianMetalHead + meridianAreaLightMath
    + meridianPrincipledRaster(area: true)
    + meridianPrincipledFragment(emitters: false, area: true)
    + meridianPrincipledFragment(emitters: true, area: true)
#endif
