#if canImport(MetalKit)
/// Light from emitting surfaces, as `EmitterMath` and `SoftwareEmitters` give
/// it on the CPU: the form factor of a rectangle, sphere or tube for the
/// diffuse part, the point nearest the mirror direction for the glossy part.
/// The largest few emitting draws are occluded through one cube of depth
/// tiles each, filtered wider the further a blocker stands from what it shades.
let meridianEmitterShader = """
struct SurfaceLight {
    float4 center; // w = rectangle 0, sphere 1, tube 2, sheet 3
    float4 u, v; // axes and half sizes; a sphere's radius in u.w, a tube's in v.w
    float4 radiance; // w = shadow slot or -1
    float4 range; // one over the squared reach, the size shadows soften for, power, one with a radiance tile
};
struct Emitters {
    float4 header; // lights, shadow slots, the first layer of their radiance tiles
    float4 slots[4]; // where a draw's shadows are cast from, and how far
    uint tiles[144];
    SurfaceLight lights[32];
};
struct EmitterFace {
    float4 origin; // w = near plane
    float4 right, up, forward; // right.w = tangent of half the field of view
};
constant float emitterInset = \(EmitterMath.inset)f;
constant float emitterTile = \(MetalEmitters.tile).0f, emitterTangent = \(MetalEmitters.tangent)f, emitterNear = \(MetalEmitters.near)f;

vertex Screen emitterShadowVertex(VertexIn v [[stage_in]], constant EmitterFace &face [[buffer(1)]],
                                  constant Object &o [[buffer(2)]]) {
    float3 p = o.offset.xyz + yaw(v.position * o.scale.xyz, o.offset.w, o.scale.w) - face.origin.xyz;
    // Depth is the near plane over the distance along the face: far is zero.
    return {float4(dot(p, face.right.xyz) / face.right.w, dot(p, face.up.xyz) / face.right.w,
                   face.origin.w, dot(p, face.forward.xyz)), v.uv};
}

// Share of a light, seen from `slot`, that reaches a point. The blocker
// nearest the point sets how wide its shadow's edge is: a thick body is in
// the map only by the side that faces the light, and its outline is what
// the edge is cast by. A blocker close to the light and far from the point
// would spread its shadow wider than the filter reaches; that shadow is made
// as much fainter as it would be wider. The taps turn from pixel to pixel,
// which leaves fine grain where a fixed ring of them would leave bands.
//
// `n` is the surface's own face and `shading` the side it gathers light on.
// Light reaches a point only from above its plane, so only a blocker above
// that plane can hide any of it. When the place the map is cast from drops
// below the plane, as it does on a round body turning away from a large
// light, every blocker the map holds toward the point is below it: the body
// itself, seen from behind. The map then says nothing about the part of the
// light the point still sees, and the point is left to the form factor,
// which already cuts the light at its horizon as the software rasteriser's
// rays do. The shadow fades out over the last of the light's own width
// above the plane, so that what does stand above it still shades smoothly.
float emitterShadow(float3 p, float3 n, float3 shading, float4 slot, float spread, uint index,
                    depth2d<float> atlas, float2 clip) {
    constexpr sampler nearest(coord::normalized, address::clamp_to_edge, filter::nearest);
    constexpr sampler pcf(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::greater_equal);
    float3 d = p - slot.xyz;
    float range = length(d);
    if (range >= slot.w) return 1.0f;
    float3 lift = dot(n, shading) < 0 ? -n : n;
    float rise = -dot(lift, d) / max(range, 1e-6f);
    if (rise <= 0) return 1.0f;
    float step = 2.0f * emitterTangent / emitterTile;
    float3 q = d + lift * (1.5f * step * range + 0.004f);
    float3 size = abs(q);
    uint axis = size.x >= size.y && size.x >= size.z ? 0 : (size.y >= size.z ? 1 : 2);
    float side = q[axis] < 0 ? -1.0f : 1.0f, a = size[axis];
    if (a <= 2.0f * emitterNear) return 1.0f;
    float2 c = float2(q[(axis + 1) % 3], q[(axis + 2) % 3]) / a;
    float2 corner = float2(float(axis * 2 + (side < 0 ? 1 : 0)), float(index)) * emitterTile;
    float2 pixel = corner + (0.5f + float2(0.5f, -0.5f) * c / emitterTangent) * emitterTile;
    float2 low = corner + 0.5f, high = corner + emitterTile - 0.5f;
    float2 scale = 1.0f / float2(atlas.get_width(), atlas.get_height());
    // The receiver's own plane gives the depth to compare each tap with.
    float3 m = float3(lift[axis] * side, lift[(axis + 1) % 3], lift[(axis + 2) % 3]);
    float k = dot(lift, q), flat = m.x + dot(m.yz, c);
    float limit = 44.0f;
    float search = clamp(spread / (a * step), 2.0f, limit);
    float turn = 6.2831853f * fract(52.9829189f * fract(dot(floor(clip), float2(0.06711056f, 0.00583715f))));
    float2x2 spin = float2x2(cos(turn), sin(turn), -sin(turn), cos(turn));
    float furthest = 0.0f;
    for (uint i = 0; i < 20; ++i) {
        float2 delta = spin * shadowDisk[i] * search;
        float slope = m.x + dot(m.yz, c + delta * float2(step, -step));
        float own = slope * flat > 0.1f * flat * flat ? clamp(k / slope, 0.5f * a, 2.0f * a) : a;
        float stored = atlas.sample(nearest, clamp(pixel + delta, low, high) * scale, level(0));
        float blocker = emitterNear / max(stored, 1e-9f);
        if (blocker < own * 0.98f - 0.01f) furthest = max(furthest, blocker * a / own);
    }
    if (furthest == 0.0f) return 1.0f;
    float blocker = furthest;
    float ideal = spread * (a - blocker) / (max(blocker, emitterNear) * a * step);
    float radius = clamp(ideal, 1.0f, limit);
    float lit = 0.0f;
    for (uint i = 0; i < 20; ++i) {
        float2 delta = spin * shadowDisk[i] * radius;
        float slope = m.x + dot(m.yz, c + delta * float2(step, -step));
        float own = slope * flat > 0.1f * flat * flat ? clamp(k / slope, 0.5f * a, 2.0f * a) : a;
        lit += atlas.sample_compare(pcf, clamp(pixel + delta, low, high) * scale, emitterNear / own, level(0));
    }
    float wide = min(1.0f, limit / max(ideal, 1.0f));
    float dark = (1.0f - lit * 0.05f) * wide * wide * smoothstep(0.0f, clamp(spread / range, 0.02f, 0.5f), rise);
    return 1.0f - dark * (1.0f - smoothstep(0.8f, 1.0f, range / slot.w));
}

// Form factor of a sphere whose centre makes `cosine` with the normal and
// whose angular radius has the squared sine `sine2`, cut by the horizon.
float emitterSphere(float cosine, float sine2) {
    float s2 = min(0.9999f, sine2);
    if (cosine * cosine > s2) return cosine > 0 ? s2 * cosine : 0.0f;
    float sine = max(1e-6f, sqrt(1.0f - cosine * cosine));
    float x = sqrt(1.0f / s2 - 1.0f), y = clamp(-x * cosine / sine, -1.0f, 1.0f);
    float reach = sine * sqrt(1.0f - y * y);
    return max(0.0f, ((cosine * acos(y) - x * reach) * s2 + atan(reach / x)) / M_PI_F);
}
// One edge of a polygon's vector form factor, already over two pi. The
// angle over its sine is a rational fit, steady where the two nearly meet.
float3 emitterEdge(float3 a, float3 b) {
    float x = dot(a, b), y = abs(x);
    float fit = (0.8543985f + (0.4965155f + 0.0145206f * y) * y) / (3.4175940f + (4.1616724f + y) * y);
    return cross(a, b) * (x > 0 ? fit : 0.5f * rsqrt(max(1.0f - x * x, 1e-7f)) - fit);
}

// Where a mapped light is bright, as a share of its mean: its tile, read
// where light that travels along `d` leaves the light's plane, at the level
// whose texels are as wide as the part of the light that the point is lit by.
float3 emitterBright(texture2d_array<float> tiles, uint layer, float3 c, float3 d, float3 front,
                   float3 u, float3 w, float2 ext, float width) {
    constexpr sampler smooth(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    float slope = dot(d, front);
    float reach = slope < -1e-4f ? dot(c, front) / slope : max(0.0f, dot(c, d));
    float3 hit = d * reach - c;
    float2 at = float2(dot(hit, u), dot(hit, w));
    float2 uv = at / ext * 0.5f + 0.5f;
    // Beside the rectangle the light comes from its nearest part, as far away as that is.
    float3 held = c + u * clamp(at.x, -ext.x, ext.x) + w * clamp(at.y, -ext.y, ext.y);
    float texels = width * max(reach, length(held)) * \(EmitterTile.side).0f / max(ext.x, ext.y);
    return tiles.sample(smooth, uv, layer, level(log2(max(1.0f, texels)))).rgb;
}

float3 emitterLight(Finish s, float3 v, float3 p, float3 face, float2 clip, constant Frame &f,
                    constant Object &o, constant Emitters &e, depth2d<float> atlas,
                    texture2d_array<float> tiles) {
    uint2 tile = min(uint2(15, 8), uint2(clip * f.viewport.xy * float2(16.0f, 9.0f)));
    uint mask = e.tiles[tile.y * 16 + tile.x] & ~(uint(o.lights.x) | (uint(o.lights.y) << 16));
    if (mask == 0) return float3(0);
    float3 n = s.normal;
    float nv = max(0.001f, dot(n, v));
    float3 r = n * (2.0f * dot(n, v)) - v;
    float alpha = s.roughness * s.roughness, a2 = max(1e-5f, alpha * alpha);
    bool own = s.mask > 0 && (s.kind == skinKind || s.kind == hairKind || s.kind == fabricKind || s.kind == eyeKind);
    float4 shade = float4(-1);
    float3 lit = float3(0);
    while (mask != 0) {
        uint i = ctz(mask);
        mask &= mask - 1;
        float4 center = e.lights[i].center, radiance = e.lights[i].radiance, range = e.lights[i].range;
        float3 c = center.xyz - p;
        float d2 = dot(c, c), part = d2 * range.x, fade = 1.0f - part * part;
        if (fade <= 0 || d2 < 1e-12f) continue;
        float form, solid;
        float3 toward, mirror, spot = float3(1), glint = float3(1);
        if (center.w == 1.0f) {
            float radius = e.lights[i].u.w, d = sqrt(d2);
            if (d <= radius) continue;
            toward = c / d;
            float sine2 = radius * radius / d2;
            form = emitterSphere(dot(n, toward), sine2);
            solid = M_PI_F * sine2;
            float3 off = r * dot(c, r) - c;
            mirror = unit(c + off * min(1.0f, max(0.0f, radius - emitterInset * alpha * d) / max(1e-6f, length(off))));
        } else {
            float3 u = e.lights[i].u.xyz, w = e.lights[i].v.xyz;
            float2 ext = float2(e.lights[i].u.w, e.lights[i].v.w);
            if (center.w == 2.0f) {
                // A tube seen from a point is a strip as wide as itself, turned to face it.
                float3 away = -c - u * dot(-c, u);
                float reach = length(away);
                if (reach <= ext.y) continue;
                w = cross(away / reach, u);
            }
            float3 front = cross(u, w);
            float side = -dot(c, front);
            if (center.w == 0.0f) { if (side <= 0) continue; }
            else if (side < 0) front = -front;
            if (abs(side) <= 1e-6f) continue;
            float3 x = u * ext.x, y = w * ext.y;
            float3 q[4] = { c - x - y, c + x - y, c + x + y, c - x + y };
            float h[4] = { dot(n, q[0]), dot(n, q[1]), dot(n, q[2]), dot(n, q[3]) };
            if (max(max(h[0], h[1]), max(h[2], h[3])) <= 0) continue;
            float3 p0 = unit(q[0]), p1 = unit(q[1]), p2 = unit(q[2]), p3 = unit(q[3]);
            float3 total = emitterEdge(p0, p1) + emitterEdge(p1, p2) + emitterEdge(p2, p3) + emitterEdge(p3, p0);
            bool turned = dot(total, c) < 0;
            if (turned) total = -total;
            float size = length(total);
            if (size <= 1e-9f) continue;
            toward = total / size;
            if (min(min(h[0], h[1]), min(h[2], h[3])) > 0) {
                form = dot(n, total);
            } else {
                // The horizon cuts it: the edges that stay above, and the
                // stretch of horizon that closes them.
                float sum = 0.0f;
                float3 leave = float3(0), enter = float3(0);
                bool left = false, entered = false;
                for (uint k = 0; k < 4; ++k) {
                    uint j = (k + 1) & 3;
                    if (h[k] <= 0 && h[j] <= 0) continue;
                    float3 from = q[k], to = q[j];
                    float3 cut = q[k] + (q[j] - q[k]) * (h[k] / (h[k] - h[j]));
                    if (h[k] <= 0) { if (h[k] < 0) from = cut; enter = from; entered = true; }
                    if (h[j] <= 0) { if (h[j] < 0) to = cut; leave = to; left = true; }
                    sum += dot(n, emitterEdge(unit(from), unit(to)));
                }
                if (left && entered) sum += dot(n, emitterEdge(unit(leave), unit(enter)));
                form = turned ? -sum : sum;
            }
            solid = M_PI_F * size;
            // Where the mirror direction meets the light's plane, held within its edges.
            float slope = dot(r, front);
            float reach = slope < -1e-5f ? dot(c, front) / slope : max(0.0f, dot(c, r));
            float3 hit = r * reach - c;
            float2 at = float2(dot(hit, u), dot(hit, w));
            float3 near = c + u * clamp(at.x, -ext.x, ext.x) + w * clamp(at.y, -ext.y, ext.y);
            // Held in from the edge, where half of a reflection misses the light.
            float2 held = max(float2(0), ext - emitterInset * alpha * length(near));
            mirror = unit(c + u * clamp(at.x, -held.x, held.x) + w * clamp(at.y, -held.y, held.y));
            if (range.w > 0 && form > 0) {
                // A surface is lit most from between where it faces and where
                // the light lies, by a part of the light about as wide as it is far.
                uint layer = uint(e.header.z) + i;
                float3 lean = unit(toward + n);
                spot = emitterBright(tiles, layer, c, dot(lean, front) < -1e-4f ? lean : toward, front, u, w, ext, 1.0f);
                glint = emitterBright(tiles, layer, c, mirror, front, u, w, ext, 2.0f * alpha);
            }
        }
        if (form <= 0) continue;
        float reach = fade * fade;
        int slot = int(radiance.w);
        if (slot >= 0) {
            if (shade[slot] < 0) shade[slot] = emitterShadow(p, face, n, e.slots[slot], range.y, uint(slot), atlas, clip);
            reach *= shade[slot];
        }
        if (reach <= 0) continue;
        float3 glow = radiance.xyz * reach * spot;
        if (own) {
            lit += direct(s, v, toward, false) * glow * (M_PI_F * form / max(0.05f, dot(n, toward)));
            continue;
        }
        float3 mean = unit(v + toward);
        lit += (1.0f - s.f0) * (1.0f - fifth(1.0f - saturate(dot(v, mean)))) * s.base * glow * form;
        float nl = dot(n, mirror);
        if (nl <= 0) continue;
        float3 h = unit(v + mirror);
        float nh = saturate(dot(n, h));
        float d = 1.0f + (a2 - 1.0f) * nh * nh;
        float ggx = a2 / (M_PI_F * d * d);
        float g = nl * sqrt(a2 + (1.0f - a2) * nv * nv) + nv * sqrt(a2 + (1.0f - a2) * nl * nl);
        float3 fresnel = s.f0 + (1.0f - s.f0) * fifth(1.0f - saturate(dot(v, h)));
        float widened = a2 * nv / (a2 * nv + solid / (4.0f * M_PI_F));
        lit += fresnel * (radiance.xyz * reach * glint) * (0.5f * ggx / g * widened * nl * solid);
    }
    return lit;
}
"""
#endif
