#if canImport(MetalKit)
// Compiled once per renderer. SwiftPM clients need neither a shader bundle nor a Metal compiler toolchain.
let meridianMetalSource = meridianMetalHead
    + meridianSurfaceShader(emitters: false) + meridianFinishShader(emitters: false)
    + meridianSurfaceShader(emitters: true) + meridianFinishShader(emitters: true)
    + meridianStrandFragment(emitters: false) + meridianStrandFragment(emitters: true) + meridianMetalTail
let meridianMetalHead = """
#include <metal_stdlib>
using namespace metal;
\(ShaderGraph.shaderSource(metal: true))

struct LocalLight {
    float4 position, power, cone;
};
float spotWeight(constant LocalLight &light, float3 toward) {
    if (light.power.w == 0.0f) return 1.0f;
    float t = saturate((-dot(toward, light.cone.xyz) - light.cone.w) * light.power.w);
    return t * t * (3.0f - 2.0f * t);
}
struct Frame {
    float4 right, up; // w = half window at unit depth
    float4 forward, sun, radiance; // w = near, far, fog density
    float4 origin; // wrapped camera XZ, world height, time
    float4 effects; // height over lake, clip below lake, reflection available, light count
    float4 viewport; // inverse render size, shadow texel in meters
    float4 shadowX, shadowY, shadowZ, farX, farY, farZ, climate, optics;
    float4 storm, sea, skin, shafts, probeGain, probeOptions, diffuse[9]; // diffuse[8].w = parallel projection
    LocalLight lights[32];
    uint tiles[144];
    float4 shelters[12];
};
struct Object {
    float4 offset, scale; // w = cos / sin of yaw
    float4 color, emission, inverseScale; // w = metallic, roughness, has normal map
    float4 material; // kind, alpha cutoff, has ORM map, indirect strength
    float4 chartOrigin, chartDensity, chartSize;
    float4 lights; // emitter lights (xy: bits 0-15, 16-31), principled flags (z), opacity (w)
    float4 pbr0, pbr1, pbr2, pbr3, pbr4; // unread when lights.z == 0
    packed_float2 pbr5;
    uint anisoPacked; // unorm2x16: anisotropy (low), anisotropyRotation (high)
    uint lightMask; // light-linking receiver mask (0xffffffff = all lights)
};
struct VertexIn {
    float3 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float2 uv [[attribute(2)]];
    float4 liquid [[attribute(3)]];
};
struct Surface {
    float4 clip [[position]];
    float3 relative;
    float3 normal;
    float2 uv;
    half4 liquid;
    float3 tint [[flat]];
};
struct Screen {
    float4 clip [[position]];
    float2 uv;
};

float3 unit(float3 v) {
    return v * rsqrt(max(dot(v, v), 1e-30f));
}
float3 yaw(float3 p, float c, float s) {
    return float3(c * p.x - s * p.z, p.y, s * p.x + c * p.z);
}
constexpr sampler tiled(coord::normalized, address::repeat, filter::linear, mip_filter::linear, max_anisotropy(4));
constant float terrainKind = 1, waterKind = 2, foliageKind = 3, skinKind = 4, hairKind = 5, fabricKind = 7, eyeKind = 8, liquidKind = 9, glassKind = 10, whitewaterKind = 11;
\(meridianCharacterShader)
\(meridianEyeShader)

float3 shadowProjection(float3 p, constant Frame &f) {
    float4 q = float4(p, 1);
    return float3(dot(f.shadowX, q), dot(f.shadowY, q), dot(f.shadowZ, q));
}
bool parallelView(constant Frame &f) { return f.diffuse[8].w > 0.0f; }
float cameraW(float z, constant Frame &f) { return parallelView(f) ? 1.0f : z; }
float3 viewDirection(float3 p, constant Frame &f) { return parallelView(f) ? f.forward.xyz : unit(p); }
float viewDistance(float3 p, constant Frame &f) { return parallelView(f) ? dot(p, f.forward.xyz) : length(p); }
float3 pixelOffset(float2 xy, constant Frame &f) {
    return xy.x * f.right.w * f.right.xyz + xy.y * f.up.w * f.up.xyz;
}
float3 rayOrigin(float3 p, constant Frame &f) {
    return parallelView(f) ? p - f.forward.xyz * dot(p, f.forward.xyz) : float3(0);
}
float4 cameraClip(float3 p, constant Frame &f) {
    float z = dot(p, f.forward.xyz);
    // Metal maps the finite far plane to 0 and the near plane to 1.
    float depth = cameraW(f.forward.w, f) * ((f.sun.w - z) / (f.sun.w - f.forward.w));
    return float4(dot(p, f.right.xyz) / f.right.w, dot(p, f.up.xyz) / f.up.w, depth, cameraW(z, f));
}
vertex Screen shadowVertex(VertexIn v [[stage_in]], constant Frame &f [[buffer(1)]],
                           constant Object *objects [[buffer(2)]], uint iid [[instance_id]]) {
    constant Object &o = objects[iid];
    float3 p = o.offset.xyz + yaw(v.position * o.scale.xyz, o.offset.w, o.scale.w);
    // Glass never casts a shadow. Its cutout depth pass uses the eye.
    if (o.material.x == glassKind) return {cameraClip(p,f),v.uv};
    return {float4(shadowProjection(p, f), 1), v.uv};
}
fragment void shadowFragment(Screen in [[stage_in]], constant Object &o [[buffer(2)]],
                             texture2d<float> albedo [[texture(0)]]) {
    if (o.material.y > 0 && albedo.sample(tiled, in.uv).a < o.material.y) discard_fragment();
}

// Contact-hardening shadows. Estimate the depth of nearby blockers before
// filtering and compensate each tap for the receiver's slope in light space.
constant float2 shadowDisk[20] = { \(meridianOpticalTaps) };
float softShadow(depth2d<float> map, float2 uv, float z, float2 slope, float depthStep, float spread) {
    constexpr sampler nearest(coord::normalized, address::clamp_to_edge, filter::nearest);
    constexpr sampler pcf(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::greater_equal);
    float pixel = 1.0f / float(map.get_width());
    float sum = 0.0f, count = 0.0f;
    float reach = min(30.0f, 1.4f + 126.0f * spread);
    for (uint i = 0; i < 12; ++i) {
        float2 delta = shadowDisk[i] * (reach * (float(i) / 8.0f));
        float q = map.sample(nearest, uv + delta * pixel);
        float gap = (q - z - dot(slope, delta)) / depthStep;
        if (gap > 0.2f && gap * spread + 1.15f > length(delta)) {
            sum += min(gap, 45.0f / spread);
            count += 1;
        }
    }
    float radius = clamp(spread * sum / max(count, 1.0f), 0.92f, 34.0f);
    float lit = 0;
    for (uint i = 0; i < 20; ++i) {
        float2 delta = radius * shadowDisk[i];
        lit += map.sample_compare(pcf, uv + delta * pixel, z + dot(slope, delta));
    }
    return lit * 0.05f;
}

// Bias the receiver along its geometric (not perturbed) normal. Four bilinear
// depth comparisons form a soft tent, fading out at the edge of the local map.
float distantSun(float3 p, float3 bias, constant Frame &f, depth2d<float> map) {
    if (dot(f.farX.xyz,f.farX.xyz) == 0) return 1;
    constexpr sampler pcf(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::greater_equal);
    float pixel = 1.0f / float(map.get_width());
    float4 position = float4(p + bias * (2.0f * pixel / length(f.farX.xyz)), 1);
    float3 q = float3(dot(position,f.farX), dot(position,f.farY), dot(position,f.farZ));
    float edge = max(max(abs(q.x), abs(q.y)), abs(2*q.z-1));
    if (edge >= 1) return 1;
    float2 uv = q.xy * float2(0.5f,-0.5f) + 0.5f;
    float2 d = float2(0.87f,0.38f) * pixel, e = float2(-d.y,d.x);
    float lit = map.sample_compare(pcf, uv+d,q.z) + map.sample_compare(pcf,uv-d,q.z)
              + map.sample_compare(pcf, uv+e,q.z) + map.sample_compare(pcf,uv-e,q.z);
    return mix(lit * 0.25f, 1.0f, smoothstep(0.84f,1.0f,edge));
}

float sunlight(float3 p, float3 normal, constant Frame &f, depth2d<float> map, depth2d<float> wide,
               float skin, bool eye) {
    constexpr sampler pcf(coord::normalized, address::clamp_to_edge, filter::linear, compare_func::greater_equal);
    float nl = dot(normal, f.sun.xyz);
    // Diffuse light wraps around skin and sclera. Flipping the bias where
    // N·L crosses zero would put a hard shadow seam across the eyeball.
    float side = eye ? 1.0f : mix(sign(nl), 1.0f, skin);
    float3 bias = normal * (side * 1.6f * sqrt(saturate(1 - nl * nl))) + f.sun.xyz * 0.45f;
    p += normal * (0.0024f * skin * (1 - smoothstep(0.0f, 0.44f, abs(nl))));
    float3 q = shadowProjection(p + bias * f.viewport.z, f);
    float edge = max(max(abs(q.x), abs(q.y)), abs(2 * q.z - 1));
    float farLit = edge > 0.82f ? distantSun(p, bias, f, wide) : 1.0f;
    if (edge >= 1) return farLit;
    float2 uv = q.xy * float2(0.5f, -0.5f) + 0.5f;
    float step = f.viewport.z * length(f.shadowZ.xyz);
    float2 grad = float2(-dot(normal, unit(f.shadowX.xyz)), dot(normal, unit(f.shadowY.xyz)));
    grad *= step * nl / max(0.24f * 0.24f, nl * nl);
    if (f.viewport.w > 0) {
        float soft = softShadow(map, uv, q.z, grad, step, f.viewport.w);
        return mix(soft, farLit, smoothstep(0.82f, 1.0f, edge));
    }
    float pixel = 1.0f / float(map.get_width());
    float2 t = float2(0.72f, 0.32f), u = float2(-t.y, t.x);
    float2 d = t * pixel, e = u * pixel;
    float lit = map.sample_compare(pcf, uv + d, q.z + max(0.0f, dot(grad, t)))
              + map.sample_compare(pcf, uv - d, q.z + max(0.0f, dot(grad, -t)))
              + map.sample_compare(pcf, uv + e, q.z + max(0.0f, dot(grad, u)))
              + map.sample_compare(pcf, uv - e, q.z + max(0.0f, dot(grad, -u)));
    return mix(0.25f * lit, farLit, smoothstep(0.82f, 1.0f, edge));
}

vertex Surface geometry(VertexIn v [[stage_in]], constant Frame &f [[buffer(1)]],
                        constant Object *objects [[buffer(2)]], uint iid [[instance_id]]) {
    constant Object &o = objects[iid];
    float3 p = o.offset.xyz + yaw(v.position * o.scale.xyz, o.offset.w, o.scale.w);
    // Lake vertices carry signed bathymetry in normal.y; preserve it through interpolation.
    float3 n = o.material.x == waterKind ? v.normal : yaw(unit(v.normal * o.inverseScale.xyz), o.offset.w, o.scale.w);
    return {cameraClip(p,f), p, n, v.uv, half4(v.liquid * float4(100,1,32,32)), o.color.xyz};
}
vertex Screen fullscreen(uint id [[vertex_id]]) {
    float2 p = float2(id == 1 ? 3 : -1, id == 2 ? 3 : -1);
    return {float4(p, 0, 1), p * float2(0.5f, -0.5f) + 0.5f};
}

float hashCorner(int2 cell) {
    uint2 ij = as_type<uint2>(cell);
    uint h = ij.x * 0x8da6b343u ^ ij.y * 0xd8163841u;
    h = (h ^ (h >> 16)) * 0x7feb352du;
    h = (h ^ (h >> 15)) * 0x846ca68bu;
    return float(h ^ (h >> 16)) * 2.3283064365386963e-10f;
}
float noise2(float2 p, int mask = -1) {
    int2 cell = int2(floor(p));
    float2 t = fract(p);
    t = t * t * (3 - 2 * t);
    return mix(mix(hashCorner(cell & mask), hashCorner((cell + int2(1, 0)) & mask), t.x),
               mix(hashCorner((cell + int2(0, 1)) & mask), hashCorner((cell + int2(1, 1)) & mask), t.x), t.y);
}
\(meridianScatteringShader)
float cloudField(float2 p, uint octaves) {
    float total = 0, weights = 0, weight = 1;
    for (uint i = 0; i < octaves; ++i) {
        total += weight * noise2(p);
        weights += weight;
        weight *= 0.52f;
        p = float2(1.62f * p.x + 1.23f * p.y, -1.23f * p.x + 1.62f * p.y) + float2(19.4f, 7.1f);
    }
    return total / weights;
}
// As the sun rises, the copper horizon contracts to a forward-scattering aureole.
float3 skylight(float3 ray, float mu, float day) {
    float mu4 = powr(mu, 4.0f);
    float3 dusk = mix(float3(0.68f, 0.79f, 0.92f), float3(1.26f, 0.85f, 0.51f), mu4);
    float3 blue = mix(float3(0.26f, 0.49f, 0.84f), float3(0.94f, 0.69f, 0.45f), powr(mu4, 4.0f));
    float3 zenith = mix(float3(0.047f, 0.16f, 0.39f), float3(0.015f, 0.085f, 0.32f), day);
    float t = sqrt(saturate(ray.y));
    return mix(mix(dusk, blue, day), zenith, t + day * 0.55f * t * (1 - t));
}
float3 probeLocal(float3 d, constant Frame &f) {
    return yaw(d, f.probeOptions.x, -f.probeOptions.y);
}
float3 probeRadiance(float3 ray, constant Frame &f, texture2d<float> panorama, float mip) {
    constexpr sampler sphere(coord::normalized, s_address::repeat, t_address::clamp_to_edge,
                             filter::linear, mip_filter::linear);
    float3 d = probeLocal(ray, f);
    float2 uv = float2(0.5f + 0.159154943f * atan2(d.x, -d.z), 0.5f - 0.318309886f * asin(clamp(d.y, -1.0f, 1.0f)));
    return panorama.sample(sphere, uv, level(max(0.0f, mip))).rgb * f.probeGain.rgb;
}
float3 probeSky(float3 ray, constant Frame &f, texture2d<float> panorama, float mip) {
    float horizon = f.diffuse[0].w;
    if (horizon <= 0) return probeRadiance(ray, f, panorama, mip);
    float elevation = horizon + asin(saturate(ray.y)) * (1 - 0.63661977f * horizon);
    float2 h = ray.xz * (cos(elevation) / max(1e-6f, length(ray.xz)));
    return probeRadiance(float3(h.x, sin(elevation), h.y), f, panorama, mip);
}
float3 probeDiffuse(float3 normal, constant Frame &f) {
    float3 n = probeLocal(normal, f);
    float3 sum = f.diffuse[0].xyz + f.diffuse[1].xyz*n.x + f.diffuse[2].xyz*n.y + f.diffuse[3].xyz*n.z;
    sum += f.diffuse[4].xyz*(n.x*n.x) + f.diffuse[5].xyz*(n.y*n.y) + f.diffuse[6].xyz*(n.x*n.y);
    sum += f.diffuse[7].xyz*(n.x*n.z) + f.diffuse[8].xyz*(n.y*n.z);
    return f.probeGain.xyz * max(float3(0), sum);
}
float3 atmosphere(float3 ray, constant Frame &f) {
    float mu = saturate(dot(ray, f.sun.xyz));
    float day = smoothstep(0.0f, 0.40f, f.sun.y);
    // The water BRDF already integrates the solar disk. Reflect only the halo.
    float disk = f.effects.y > 0 ? 0 : 15 * smoothstep(0.99994f, 0.99998f, mu);
    float halo = 0.14f * powr(mu, 32.0f + 60.0f * day);
    float3 clearSky = skylight(ray, mu, day) + f.radiance.xyz * (halo + disk);
    clearSky = mix(clearSky, float3(0.23f, 0.28f, 0.33f), 0.86f * f.climate.z);
    if (ray.y <= 0.025f) return clearSky;
    float2 p = ray.xz * (2.35f / (ray.y + 0.045f)) + f.climate.xy;
    float field = cloudField(p, 6);
    float cover = smoothstep(0.49f + 0.03f * day, 0.64f, field + 0.19f * f.climate.z + 0.22f * f.storm.x) * smoothstep(0.025f, 0.19f, ray.y);
    if (cover == 0) return clearSky;
    float towardSun = cloudField(p + f.sun.xz * 0.19f, 3);
    // Density along the light path carves out the cool underside. Thin edges
    // transmit more forward light than the optically thick core of the bank.
    float lit = saturate(0.5f + (3.2f + 2.0f * day) * (field - towardSun) + (1 + 2 * day) * (0.6f - field));
    float3 base = mix(float3(0.30f, 0.40f, 0.54f), float3(0.11f, 0.17f, 0.29f), day);
    float3 cloud = mix(base, float3(1.42f, 1.31f, 1.18f), lit);
    float rim = 1 - smoothstep(0.54f, 0.68f, towardSun);
    float glow = mix(0.10f + 0.25f * lit, 0.018f + rim * (0.12f + 0.32f * lit), day);
    cloud += f.radiance.xyz * (powr(mu, 8.0f + 12.0f * day) * glow);
    cloud = mix(cloud, cloud * float3(0.29f, 0.34f, 0.42f), f.climate.z);
    return mix(clearSky, cloud, 0.94f * cover);
}
float3 skyBackground(float3 ray, constant Frame &f, texture2d<float> panorama) {
    if (f.probeGain.w < 0) return atmosphere(ray, f);
    if (f.effects.y > 0) return probeSky(ray, f, panorama, 0);
    float3 sky = probeSky(ray, f, panorama, f.probeOptions.w);
    if (f.storm.x > 0 && ray.y > -0.07f) {
        float2 p = ray.xz * (1.8f / (max(0.0f, ray.y) + 0.195f)) + f.climate.xy;
        float billow = cloudField(p, 5);
        float bank = smoothstep(0.25f, 0.76f, billow + f.storm.x * 0.29f);
        float cloud = f.storm.x * bank * smoothstep(-0.07f, 0.15f, ray.y);
        float3 scatter = probeDiffuse(float3(0,1,0), f) * (0.28f + 0.55f * (1 - billow));
        sky = mix(sky, scatter * float3(0.72f,0.84f,1.06f), cloud);
    }
    return sky * f.probeOptions.z;
}
fragment float4 sky(Screen in [[stage_in]], constant Frame &f [[buffer(1)]],
                    texture2d<float> panorama [[texture(6)]]) {
    float2 xy = in.uv * float2(2, -2) + float2(-1, 1);
    float3 ray = f.forward.xyz + pixelOffset(xy,f);
    float3 direction = viewDirection(ray,f);
    float3 color = skyBackground(direction, f, panorama) + scatteredLight(rayOrigin(ray,f), direction, 1e20f, f);
    return float4(min(float3(65504.0f), color), 65504.0f);
}

// Reconstruct the tangent frame in camera-relative world space. Mirrored UV islands
// reverse the handedness. Constant or collapsed UVs leave the authored normal intact.
float3 mappedNormal(Surface in, float3 n, float3 map) {
    float3 dx = dfdx(in.relative), dy = dfdy(in.relative);
    float2 u = dfdx(in.uv), v = dfdy(in.uv);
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

float3 biomeTint(float height, float slope, float deposit) {
    float3 meadow = mix(float3(0.16f, 0.33f, 0.073f), float3(0.54f, 0.47f, 0.12f), deposit);
    float3 g = mix(meadow, float3(0.073f, 0.21f, 0.087f), smoothstep(12.0f, 60.0f, height));
    g = mix(float3(1.05f, 0.83f, 0.56f), g, smoothstep(1.8f, 6.0f, height));
    float3 rock = mix(float3(0.24f, 0.30f, 0.41f), float3(0.74f, 0.61f, 0.48f), deposit);
    float crag = smoothstep(0.06f, 0.25f, slope + 0.10f * (deposit - 0.5f));
    g = mix(g, rock, max(crag, smoothstep(65.0f, 132.0f, height)));
    // Wind-scoured faces stay bare; snow collects in broken pockets on ledges.
    float snow = smoothstep(150.0f, 178.0f, height - 180 * slope + 64 * (0.5f - deposit));
    g = mix(g, float3(1.99f, 2.19f, 2.50f), snow);
    return g * mix(0.35f, 1.0f, smoothstep(0.12f, 1.2f, height));
}

struct Finish {
    float3 base, normal, f0;
    float roughness, occlusion;
    float kind, mask;
    float3 profile; // strand direction, skin film, or weighted iris normal
};

bool hasSkinFilm(Finish s) { return s.kind == skinKind && s.profile.x > 0.0f; }
bool hasCornea(Finish s) { return s.kind == eyeKind && dot(s.profile, s.profile) > 0.0f; }

\(meridianOceanSplash)
\(meridianContactUV)
float2 basinCoat(float3 point, float3 normal, constant Frame &f, float3 response, texture2d<float> shoreline) {
    float4 params = float4(f.diffuse[4].w,f.diffuse[5].w,f.diffuse[6].w,f.diffuse[7].w);
    #define BASIN_FETCH(i,j) shoreline.read(uint2(i,j))
    \(meridianBasinFilm)
    #undef BASIN_FETCH
}
float4 shoreSample(float2 relative, constant Frame &f, texture2d<float> shoreline, bool combined = true) {
    if (shoreline.get_width() == 1) return float4(0);
    float2 uv = shorelineUV(relative, f.origin.xz);
    if (any(uv <= 0.0f) || any(uv >= 1.0f)) return float4(0);
    constexpr sampler waterline(coord::normalized,address::clamp_to_edge,filter::linear);
    int side = int(shoreline.get_width()), rows = int(shoreline.get_height());
    int original = combined && f.diffuse[5].w > 0 ? int(f.diffuse[4].w) : rows;
    if (original == 0) return float4(0);
    if (rows <= side+side/4 && original == rows) return shoreline.sample(waterline,uv,level(0));
    float yCoord = min(uv.y*float(side),float(side)-0.5f)/float(rows);
    float4 raw = shoreline.sample(waterline,float2(uv.x,yCoord),level(0));
    if (original <= side+side/4 || raw.x+raw.y+raw.w == 0.0f) return raw;
    #define SHORE_FETCH(a,b) shoreline.read(uint2(a,b))
    \(meridianContactFilter)
    #undef SHORE_FETCH
}
float4 washSample(float2 relative, constant Frame &f, texture2d<float> chart, thread float2 &current) {
    if (chart.get_height() != 2*chart.get_width()) return shoreSample(relative,f,chart,false);
    float2 uv = shorelineUV(relative,f.origin.xz);
    if (any(uv <= 0.0f) || any(uv >= 1.0f)) return float4(0);
    constexpr sampler waterline(coord::normalized,address::clamp_to_edge,filter::linear);
    uv.y *= 0.5f;
    float3 flow = chart.sample(waterline,uv+float2(0,0.5f),level(0)).xyz;
    current = flow.xy/max(0.32f,flow.z);
    return chart.sample(waterline,uv,level(0));
}
#define SHELTER_ROW(i) f.shelters[i]
float surfaceWetness(float3 point, constant Frame &f, float kind = -1.0f) {
    float wet = f.climate.w;
    if (f.sea.x > 0 && (kind == 0 || kind == terrainKind)) {
        wet = max(wet, splashWetness(point.xz + f.origin.xz, point.y + f.effects.x, f.sea.y));
    }
    \(meridianSurfaceWetness)
}
#undef SHELTER_ROW
void wetSurface(thread float3 &base, thread float &roughness, float metal, float up, float wetness, float kind) {
    float film = wetness * (0.18f + 0.82f * saturate(up));
    base *= 1 - 0.32f * film * (1 - metal);
    float floorRoughness = kind == fabricKind ? max(0.31f, roughness * 0.72f) : 0.17f;
    if (!(kind == foliageKind && roughness >= 0.99f)) roughness = mix(roughness, min(floorRoughness, roughness), film);
}

// Fixed in mesh UVs on the actor, world-space on hard horizontal surfaces.
// An expanding capillary wave disturbs the specular reflection only where
// water has collected. The source texture remains visible underneath.
void waterFilm(thread Finish &s, Surface in, float3 n, constant Frame &f, float wet) {
    if (wet <= 0.001f) return;
    if (s.kind == skinKind || s.kind == fabricKind) {
        float2 uv = in.uv * (s.kind == skinKind ? 89.0f : 34.0f);
        int2 cell = int2(floor(uv));
        float a = hashCorner(cell), b = hashCorner(cell + int2(113, 62));
        float2 center = 0.19f + 0.61f * float2(a, b);
        float2 xy = (fract(uv) - center) * float2(1, 0.68f + 0.24f * a);
        float radius = 0.047f + 0.096f * hashCorner(cell + int2(39, 69));
        float size = max(fwidth(uv.x), fwidth(uv.y));
        float bead = 1 - smoothstep(radius - 0.22f*size, radius + 0.65f*size, length(xy));
        float active = hashCorner(cell + int2(19, -12));
        float caught = (s.kind == skinKind ? 0.083f : 0.18f) + 0.43f * saturate(n.y + 0.21f);
        bead *= (active < caught * wet ? wet : 0) * (1 - smoothstep(0.14f, 0.41f, size));
        float3 lens = mappedNormal(in, n, float3(xy / radius, 0.82f));
        s.normal = unit(mix(s.normal, lens, bead));
        s.roughness = mix(s.roughness, s.kind == skinKind ? 0.217f : 0.165f, bead);
    } else if (n.y > 0.78f && (s.kind == 0.0f || s.kind == terrainKind)) {
        float2 p = in.relative.xz + f.origin.xz;
        float pool = 0.56f*noise2(p*0.67f) + 0.3f*noise2(p*2.1f) + 0.14f*noise2(p*7.0f);
        float cover = smoothstep(0.63f, 0.77f, pool + wet * 0.31f) * wet * smoothstep(0.78f, 0.995f, n.y);
        float2 q = p * 4.3f;
        int2 cell = int2(floor(q));
        float a = hashCorner(cell), b = hashCorner(cell + int2(113, 62));
        float2 xy = fract(q) - 0.35f - 0.3f*float2(a,b);
        float dist = length(xy), age = fract(f.origin.w * (1.04f + a) + b);
        float ring = dist - age * 0.43f;
        float wave = sin(105.0f * ring) * exp(-880.0f * ring * ring) * (1 - age);
        wave *= f.climate.z * (1 - smoothstep(0.015f, 0.14f, length(fwidth(q))));
        float2 ripple = xy * (wave * 0.135f / max(0.001f, dist));
        s.normal = unit(mix(s.normal, float3(ripple.x,1,ripple.y), cover * 0.93f));
        s.roughness = mix(s.roughness, 0.069f, cover);
    }
}

// Triplanar cliff faces share the ground's horizontal UV phase. Blend bump
// gradients rather than normal directions to avoid seams at projection changes.
// Macro, grain and broad bedding are also triplanar with power-of-two periods
// so no single projection axis grazes a steep cliff into parallel stripes and
// every layer preserves texture phase across the 256-UV ground origin wrap.
void ground(thread Finish &s, Surface in, float height, texture2d<float> albedo,
            texture2d<float> normals, constant Object &o) {
    float3 n = s.normal;
    float3 w = n * n;
    w *= w;
    w /= max(1e-6f, w.x + w.y + w.z);
    float2 x = float2(in.uv.y, height * 0.125f), z = float2(in.uv.x, height * 0.125f);
    float3 sides = albedo.sample(tiled, x).rgb * w.x + albedo.sample(tiled, z).rgb * w.z;
    // Periodic 128 m warp (16 cells across the 256-UV wrap) breaks up residual
    // directional grain on steep faces without creating tile-boundary seams.
    float2 wx = float2(noise2(x * 0.0625f, 15), noise2(x * 0.0625f + float2(5.0f, 9.0f), 15)) - 0.5f;
    float2 wz = float2(noise2(z * 0.0625f, 15), noise2(z * 0.0625f + float2(7.0f, 3.0f), 15)) - 0.5f;
    float2 xMacro = x * 0.125f + wx * 0.14f + float2(0.19f, 0.37f);
    float2 zMacro = float2(z.x, -z.y) * 0.125f + wz * 0.14f + float2(0.53f, 0.11f);
    float3 macroRaw = albedo.sample(tiled, in.uv * 0.125f).rgb * w.y
                    + albedo.sample(tiled, xMacro).rgb * w.x
                    + albedo.sample(tiled, zMacro).rgb * w.z;
    float3 neutral = float3(0.42f, 0.40f, 0.36f);
    float3 macro = macroRaw / neutral;
    float3 grain = mix(float3(1.0f), albedo.sample(tiled, in.uv * 4).rgb / neutral, w.y);
    float slope = 1 - n.y;
    float2 bedY = float2(in.uv.x + in.uv.y, in.uv.y - in.uv.x) / 128.0f;
    float2 bedX = x * 0.03125f + wx * 0.22f + float2(0.31f, 0.67f);
    float2 bedZ = float2(z.x, -z.y) * 0.03125f + wz * 0.22f + float2(0.73f, 0.23f);
    float3 layers = albedo.sample(tiled, bedY, bias(1.0f)).rgb * w.y
                  + albedo.sample(tiled, bedX, bias(1.0f)).rgb * w.x
                  + albedo.sample(tiled, bedZ, bias(1.0f)).rgb * w.z;
    float deposit = saturate(0.5f + (layers.r - 0.42f) * 3.6f + (macro.g - 1) * 0.44f);
    s.base = (s.base * w.y + sides * o.color.xyz) * biomeTint(height, slope, deposit);
    s.base *= clamp(0.15f + macro * 0.40f + grain * 0.20f + 0.6f * layers.g, 0.50f, 1.65f);
    s.occlusion *= mix(0.68f, 1.0f, smoothstep(0.22f, 0.44f, layers.g));
    float dry = smoothstep(0.08f, 1.5f, height);
    s.roughness *= mix(0.36f, 1.0f, dry) * clamp(0.8f + 0.2f * grain.g, 0.7f, 1.1f);
    if (o.inverseScale.w > 0) {
        float2 top = normals.sample(tiled, in.uv).xy * 2 - 1;
        top += (normals.sample(tiled, in.uv * 4).xy * 2 - 1) * 0.45f;
        float2 sideX = normals.sample(tiled, x).xy * 2 - 1;
        float2 sideZ = normals.sample(tiled, z).xy * 2 - 1;
        float3 bump = float3(top.x, 0, top.y) * w.y + float3(0, sideX.y, sideX.x) * w.x
                    + float3(sideZ, 0) * w.z;
        float2 sy = normals.sample(tiled, bedY, bias(1.0f)).xy * 2 - 1;
        float2 sx = normals.sample(tiled, bedX, bias(1.0f)).xy * 2 - 1;
        float2 sz = normals.sample(tiled, bedZ, bias(1.0f)).xy * 2 - 1;
        float3 relief = float3(sy.x - sy.y, 0, sy.x + sy.y) * (0.707f * w.y)
                      + float3(0, sx.y, sx.x) * w.x
                      + float3(sz.x, -sz.y, 0) * w.z;
        bump += relief * (0.08f + 0.35f * smoothstep(0.03f, 0.32f, slope));
        s.normal = unit(n + (bump - n * dot(n, bump)) * mix(0.72f, 1.3f, dry));
    }
}

float fifth(float x) {
    float x2 = x * x;
    return x2 * x2 * x;
}

// Integer cycles per 4096 m keep the phase continuous across camera rebases.
// Filter short swells by the projected footprint before adding the ripples.
float3 lakeNormal(float2 p, float2 uv, float time, texture2d<float> normals, bool mapped) {
    float4 kx = float4(419, 712, -1205, 3192), kz = float4(165, -514, 733, 1453);
    float4 phase = (p.x * kx + p.y * kz) * (2.0f * M_PI_F / 4096)
                 + float4(2.61f, 3.63f, -4.61f, 7.27f) * time;
    float4 cycles = max(abs(dfdx(phase)), abs(dfdy(phase))) / (2 * M_PI_F);
    float4 amplitude = float4(0.039f, 0.035f, 0.029f, 0.022f)
                     * (1 - smoothstep(float4(0.16f), float4(0.54f), cycles));
    float4 slope = cos(phase) * amplitude * rsqrt(kx * kx + kz * kz);
    float2 tilt = float2(dot(slope, kx), dot(slope, kz));
    if (mapped) {
        // Advect the shorter ripples over the swells. Rotate both the sample
        // coordinates and the resulting slopes, not just the texture itself.
        float2 drift = uv + time * float2(0.013f, 0.006f);
        float2 chop = uv + tilt * 0.054f;
        float2 crossWind = float2(3 * chop.x + 2 * chop.y, 3 * chop.y - 2 * chop.x);
        float2 a = normals.sample(tiled, drift).xy * 2 - 1;
        float2 b = normals.sample(tiled, crossWind + time * float2(0.021f, -0.029f)).xy * 2 - 1;
        float2 c = normals.sample(tiled, float2(-chop.y, chop.x) * 13 - time * float2(0.056f, 0.032f)).xy * 2 - 1;
        tilt += 0.48f * a + 0.075f * float2(3 * b.x - 2 * b.y, 2 * b.x + 3 * b.y) + 0.15f * float2(c.y, -c.x);
    }
    return unit(float3(tilt.x, 1, tilt.y));
}

float3 lakeReflection(float3 view, float3 n, float depth, constant Frame &f, texture2d<float> mirror,
                      texture2d<float> panorama) {
    float3 r = reflect(-view, n);
    float3 skyColor = skylight(r, saturate(dot(r, f.sun.xyz)), smoothstep(0.0f, 0.40f, f.sun.y));
    if (f.probeGain.w >= 0) skyColor = probeSky(r, f, panorama, 2.65f);
    if (f.effects.z <= 0) return skyColor;

    // Project into the mirrored camera. Reduce parallax at the waterline where
    // the reflected ray meets the bank almost immediately.
    float3 ray = mix(-view, float3(r.x, -r.y, r.z), 0.18f * smoothstep(0.0f, 0.8f, depth));
    float z = dot(ray, f.forward.xyz);
    float2 plane = float2(dot(ray, f.right.xyz) / f.right.w, dot(ray, f.up.xyz) / f.up.w);
    float2 uv = 0.5f + plane * (0.5f / max(0.001f, z));
    float2 edge = min(uv, 1 - uv);
    float weight = smoothstep(0.0f, 0.035f, min(edge.x, edge.y));

    // The half-resolution reflection target has no mip chain. Integrate over
    // the warped pixel footprint, bounding the filter at wave discontinuities.
    constexpr sampler linearEdge(coord::normalized, address::clamp_to_edge, filter::linear);
    float2 dx = clamp(0.25f * dfdx(uv), -0.009f, 0.009f);
    float2 dy = clamp(0.25f * dfdy(uv), -0.009f, 0.009f);
    float3 sum = mirror.sample(linearEdge, uv - dx - dy).rgb + mirror.sample(linearEdge, uv + dx - dy).rgb
               + mirror.sample(linearEdge, uv - dx + dy).rgb + mirror.sample(linearEdge, uv + dx + dy).rgb;
    return mix(skyColor, sum * 0.25f, weight);
}

// Frequencies are powers of two in world metres. Wrap the lattice, not the
// interpolant, and converge unresolved octaves to their mean rather than sparkle.
float shoreNoise(float2 p, float frequency, float footprint) {
    float fade = smoothstep(0.25f, 0.85f, footprint * frequency);
    return mix(noise2(p * frequency, int(4096 * frequency) - 1), 0.5f, fade);
}

float3 oceanLight(thread Finish &s, Surface in, float3 view, float sunVisibility, constant Frame &f,
                  texture2d<float> normals, texture2d<float> mirror, texture2d<float> panorama,
                  texture2d<float> foamField, bool mapped, texture2d<float> backdrop,
                  texture2d<float> shoreline, texture2d<float> washField, thread float3 &transmitted) {
    constexpr sampler nearestDepth(coord::normalized, address::clamp_to_edge, filter::nearest);
    #define OCEAN_Z(q) abs(mirror.sample(nearestDepth, q, level(0)).a)
    #define OCEAN_SLOPE(q) (mapped ? normals.sample(tiled, q).xy * 2.0f - 1.0f : float2(0))
    #define OCEAN_BAND(q, lod) normals.sample(tiled, q, level(lod))
    #define OCEAN_FOAM(q, lod) foamField.sample(tiled, q, level(lod))
    float pixelAngle = 2.0f*f.up.w*f.viewport.y;
    float t = f.diffuse[3].w, elapsed = f.origin.w, eyeHeight = f.effects.x;
    float3 relative = in.relative, geometric = unit(in.normal), forward = f.forward.xyz;
    float2 world = relative.xz + f.origin.xz;
    float dx = length(dfdx(relative.xz)), dy = length(dfdy(relative.xz));
    float footprint = max(dx, dy), grainWidth = sqrt(dx * dy);
    float2 drift = f.climate.xy, wind = f.storm.zw, wave = in.uv;
    float2 axis = float2(f.diffuse[1].w, f.diffuse[2].w);
    float4 sea = f.sea, right = f.right, up = f.up;
    bool hasMirror = f.effects.z > 0;
    float4 coast = shoreSample(relative.xz,f,shoreline);
    float2 current = float2(0);
    float4 pool = washSample(relative.xz,f,washField,current);
    \(meridianOceanDetail)
    float3 result;
    if (spectral) {
        constexpr sampler linearEdge(coord::normalized, address::clamp_to_edge, filter::linear);
        #define OCEAN_SKY(r) (f.probeGain.w >= 0 ? probeSky(r,f,panorama,2.45f)*f.probeOptions.z : skylight(r, saturate(dot(r,f.sun.xyz)),smoothstep(0.0f,0.4f,f.sun.y)))
        #define OCEAN_MIRROR(q) mirror.sample(linearEdge,q,level(0)).rgb
        float3 eyeRay = view;
        \(meridianOceanMirror)
        result = reflected;
        #undef OCEAN_SKY
        #undef OCEAN_MIRROR
    } else {
        result = lakeReflection(view, waterN, 8.0f, f, mirror, panorama);
    }
    #undef OCEAN_Z
    #undef OCEAN_SLOPE
    #undef OCEAN_BAND
    #undef OCEAN_FOAM
    s.normal = waterN;
    float3 sky = f.probeGain.w >= 0 ? probeDiffuse(float3(0,1,0), f) : float3(.32f,.42f,.63f);
    float3 key = f.radiance.xyz * sunVisibility;
    float back = saturate(dot(view, -f.sun.xyz));
    float scatter = 0.075f + 0.78f * crest + back * 0.72f + 0.095f * gust + 0.095f * length(tilt);
    float3 body = s.base * (sky * (0.38f + scatter) + key * (0.038f + 0.16f * scatter));
    body += sky * float3(0.54f,0.79f,0.88f) * columnAir;
    float nv = saturate(max(dot(view, s.normal), 0.29f * view.y));
    // At grazing angles the facets facing the eye hide those facing away.
    // Account for their projected area even after the slope mips go flat.
    nv = min(1.0f, sqrt(nv*nv + (1.0f-nv*nv)*facetBias));
    float fresnel = 0.0204f + 0.9796f * fifth(1 - nv);
    float2 bedCoord = in.clip.xy*f.viewport.xy;
    bedCoord.y = 1.0f - bedCoord.y;
    float3 bedTint = s.base;
    #define OCEAN_BED(q) backdrop.sample(nearestDepth, float2((q).x,1.0f-(q).y), level(0))
    \(meridianOceanTransmission)
    #undef OCEAN_BED
    s.profile = bedThrough;
    transmitted = bedThrough*bedBehind;
    s.f0 = float3(0.0204f);
    s.roughness = mix(0.13f + 0.16f * smoothstep(0.074f, 1.5f, footprint), 0.88f, foam);
    s.base = float3(0.72f,0.82f,0.84f) * foam;
    return mix(body, result, fresnel) * (1 - foam) + s.base * sky;
}

float3 lake(thread Finish &s, Surface in, float3 view, float sunVisibility, constant Frame &f,
            texture2d<float> normals, texture2d<float> mirror, texture2d<float> panorama,
            texture2d<float> foamField, bool mapped, texture2d<float> backdrop,
                  texture2d<float> shoreline, texture2d<float> washField, thread float3 &transmitted) {
    if (f.sea.x > 0) return oceanLight(s, in, view, sunVisibility, f, normals, mirror, panorama,
                                      foamField, mapped, backdrop, shoreline, washField, transmitted);
    float time = f.diffuse[3].w;
    float2 p = in.relative.xz + f.origin.xz;
    float depth = max(0.0f, in.normal.y);
    s.normal = lakeNormal(p, in.uv, time, normals, mapped);
    float3 reflected = lakeReflection(view, s.normal, depth, f, mirror, panorama);
    float footprint = max(length(dfdx(p)), length(dfdy(p)));
    float depthWidth = fwidth(in.normal.y);
    float sun = saturate(f.sun.y) * sunVisibility;
    float3 illumination = float3(0.28f, 0.43f, 0.59f) + 0.30f * f.radiance.xyz * sun;
    float shelf = exp(-0.29f * depth);
    float3 water = s.base * mix(float3(0.22f, 0.48f, 0.75f), float3(0.44f, 1.36f, 1.06f), shelf);
    float3 scatter = water * illumination;
    if (depth < 8) {
        // Snell's law keeps the submerged gravel visible even at grazing angles.
        float3 ray = refract(-view, s.normal, 0.75f);
        float path = depth / max(0.5f, -ray.y);
        float2 bed = p + ray.xz * path;
        float stone = shoreNoise(bed, 0.5f, footprint);
        float grain = shoreNoise(bed, 8, footprint);
        float3 bottom = mix(float3(0.12f, 0.14f, 0.13f), float3(0.58f, 0.47f, 0.29f), stone);
        bottom *= 0.60f + 0.80f * grain;
        // Narrow moving caustic folds fade with both optical depth and footprint.
        float focus = shoreNoise(bed + time * float2(0.14f, -0.09f) + s.normal.xz * 0.55f, 2, footprint);
        float caustic = 1 - smoothstep(0.0f, 0.085f, abs(focus - 0.38f - 0.22f * stone));
        caustic *= (1 - smoothstep(0.04f, 0.30f, footprint)) * smoothstep(0.0f, 0.55f, depth);
        bottom *= illumination + 0.40f * caustic * sun * f.radiance.xyz;
        float3 transmission = exp(-(path + 0.72f * depth) * float3(0.92f, 0.34f, 0.24f));
        scatter = mix(scatter, bottom, transmission * (1 - smoothstep(6.0f, 8.0f, depth)));
    }

    float foam = 0;
    if (depth < 1.5f) {
        float wash = shoreNoise(p + time * float2(0.32f, 0.17f), 1, footprint);
        float lace = shoreNoise(p + s.normal.xz * 0.3f - time * float2(0.07f, 0.13f), 4, footprint);
        float fizz = shoreNoise(p + time * float2(0.05f, -0.04f), 16, footprint);
        float surge = sin(1.85f * time + 5 * wash);
        float edge = depth + 0.24f * (wash - 0.5f) + 0.12f * (lace - 0.5f) + 0.09f * surge;
        float width = min(0.34f, 0.5f * depthWidth);
        float swash = 1 - smoothstep(0.025f - width, 0.32f + width, edge);
        float breaker = 1 - smoothstep(0.014f, 0.115f + width, abs(edge - 0.52f - 0.08f * surge));
        float bubbles = smoothstep(0.24f, 0.68f, 0.58f * lace + 0.42f * fizz);
        foam = saturate(swash * (0.26f + bubbles) + breaker * wash * bubbles * (0.09f / (0.09f + width)));
    }
    s.f0 = float3(0.0204f);
    // Transfer unresolved wave slopes to the specular lobe as the view recedes.
    float alpha = clamp(s.roughness * s.roughness, 0.012f, 0.23f) + 0.045f * smoothstep(0.10f, 1.8f, footprint);
    s.roughness = mix(sqrt(alpha), 0.84f, foam);
    float nv = saturate(max(dot(view, s.normal), 0.55f * view.y));
    float fresnel = 0.0204f + 0.9796f * fifth(1 - nv);
    s.base = float3(0.76f, 0.86f, 0.89f) * foam;
    return mix(scatter, reflected, fresnel) * (1 - foam) + s.base * float3(0.29f, 0.39f, 0.52f);
}

// GGX distribution with height-correlated Smith masking. s.base already has
// its metallic contribution removed; dielectrics retain only non-reflected light.
float3 standardDirect(Finish s, float3 v, float3 l, bool leaf) {
    // Keep matte crossed conifer crown cards upright without altering `facing`
    // (modifying `n` inside `facing` trips an AGXMetalG17X pipeline compiler crash).
    if (leaf && s.roughness >= 0.99f && s.normal.y < 0) s.normal = -s.normal;
    float nl = dot(s.normal, l);
    if (nl <= 0) {
        if (!leaf) return float3(0);
        float glow = 0.20f + 0.46f * powr(saturate(dot(-v, l)), 4.0f);
        return s.base * (-nl * glow / M_PI_F);
    }
    float3 h = unit(v + l);
    float nv = max(0.001f, dot(s.normal, v)), nh = saturate(dot(s.normal, h));
    float alpha = s.roughness * s.roughness, a2 = alpha * alpha;
    float d = 1 + (a2 - 1) * nh * nh;
    float ggx = a2 / (M_PI_F * d * d);
    float g = nl * sqrt(a2 + (1 - a2) * nv * nv) + nv * sqrt(a2 + (1 - a2) * nl * nl);
    float3 fresnel = (leaf && s.roughness >= 0.99f) ? float3(0) : s.f0 + (1 - s.f0) * fifth(1 - saturate(dot(v, h)));
    float3 diffuse = (1 - fresnel) * s.base / M_PI_F;
    return (diffuse + fresnel * (0.5f * ggx / g)) * nl;
}

float3 direct(Finish s, float3 v, float3 l, bool leaf) {
    bool custom = (hasSkinFilm(s) || s.kind == hairKind) && s.mask == 1.0f;
    float3 base = custom ? float3(0) : standardDirect(s, v, l, leaf);
    return characterResponse(base, s.base, s.normal, v, l, s.roughness, s.kind, s.mask, s.profile);
}

// Paired +/- projections in three columns (YZ, ZX, XY). Clamp to texel centers
// before filtering so light cannot bleed through the back of a thin surface.
float3 tracedAmbient(float3 ambient, float3 p, float3 n, constant Object &o, texture2d<float> atlas) {
    constexpr sampler linear(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 local = yaw(p - o.offset.xyz, o.offset.w, -o.scale.w);
    float3 d = yaw(n, o.offset.w, -o.scale.w), w = d * d;
    w *= w;
    float3 size = o.chartSize.xyz;
    float3 q = clamp((local - o.chartOrigin.xyz) * o.chartDensity.xyz, float3(0.5f), size - 0.5f);
    float2 texel = 1.0f / float2(atlas.get_width(), atlas.get_height());
    float3 row = select(float3(0), float3(0.5f), d < 0);
    float4 light = float4(0);
    if (w.x > 0.005f) light += w.x * atlas.sample(linear, q.yz * texel + float2(0, row.x), level(0));
    if (w.y > 0.005f) light += w.y * atlas.sample(linear, (q.zx + float2(size.y, 0)) * texel + float2(0, row.y), level(0));
    if (w.z > 0.005f) light += w.z * atlas.sample(linear, (q.xy + float2(size.y + size.z, 0)) * texel + float2(0, row.z), level(0));
    if (light.w <= 0.001f) return ambient;
    return mix(ambient, light.xyz * (max(1.0f, o.material.w) / light.w), saturate(o.material.w));
}

// The sky and the ground below it as a lobe of the given roughness gathers
// them. The sky is brightest right at the horizon and falls fast above it,
// so a rough lobe that read it along one ray would show a hard line where
// the reflected ray crosses the horizon. The lobe is averaged instead over
// five elevations, weighted so that their spread is the lobe's half width,
// about twice GGX alpha, which leaves a near mirror as sharp as before.
float3 reflectedSky(float3 r, float roughness, float3 sun, float day) {
    float spread = 4.0f * roughness * roughness;
    float across = length(r.xz);
    float2 heading = across > 1e-5f ? r.xz / across : float2(0, 1);
    const float offsets[5] = {-1.0f, -0.5f, 0.0f, 0.5f, 1.0f};
    const float weights[5] = {0.0625f, 0.25f, 0.375f, 0.25f, 0.0625f};
    float3 sum = float3(0);
    for (int k = 0; k < 5; k++) {
        float y = clamp(r.y + offsets[k] * spread, -1.0f, 1.0f);
        float2 xz = heading * sqrt(max(0.0f, 1 - y * y));
        float3 d = float3(xz.x, y, xz.y);
        float horizon = smoothstep(-0.12f - roughness * 0.4f, 0.04f + roughness * 0.4f, y);
        sum += weights[k] * mix(float3(0.105f, 0.078f, 0.052f), skylight(d, saturate(dot(d, sun)), day), horizon);
    }
    return sum;
}

float3 indirect(Finish s, float3 view, constant Frame &f, constant Object &o,
                float3 p, float3 geometric, texture2d<float> atlas, texture2d<float> panorama) {
    if (s.kind == foliageKind && s.roughness >= 0.99f && s.normal.y < 0) s.normal = -s.normal;
    float3 tissue = hasCornea(s) ? eyeDiffuseNormal(s.normal, s.profile, s.mask) : s.normal;
    float sky = saturate(0.5f + 0.5f * tissue.y);
    float3 ambient = mix(float3(0.103f, 0.075f, 0.051f), float3(0.276f, 0.335f, 0.54f), sky);
    float bounce = saturate(dot(s.normal.xz, f.sun.xz)) * (1 - sky);
    ambient += f.radiance.xyz * (0.023f * bounce * saturate(f.sun.y));
    if (f.probeGain.w >= 0) ambient = probeDiffuse(tissue, f);
    if (o.material.w > 0) ambient = tracedAmbient(ambient, p, geometric, o, atlas);
    float3 r = reflect(-view, s.normal);
    float day = smoothstep(0.0f, 0.40f, f.sun.y);
    float3 env = reflectedSky(r, s.roughness, f.sun.xyz, day);
    if (f.probeGain.w >= 0) {
        float lod = f.probeGain.w + 2.0f * log2(max(0.02f, s.roughness)) - 1.4f;
        env = probeRadiance(r, f, panorama, lod);
    }
    float3 filtered = mix(env, ambient, s.roughness * s.roughness);
    float grazing = fifth(1 - saturate(dot(s.normal, view)));
    float3 fresnel = (s.kind == foliageKind && s.roughness >= 0.99f) ? float3(0)
                   : mix(s.f0, max(float3(1 - s.roughness), s.f0), grazing);
    float3 lit = ambient * s.base + filtered * fresnel * (1 - 0.56f * s.roughness);
    if (hasCornea(s)) lit = mix(ambient * s.base, filtered, fresnel);
    if (hasSkinFilm(s)) {
        float coat = sqrt(skinAlpha(s.roughness * s.roughness, s.profile));
        float3 reflected = env;
        if (f.probeGain.w >= 0) {
            reflected = probeRadiance(r, f, panorama, f.probeGain.w + 2.0f * log2(coat) - 1.4f);
        }
        lit = mix(lit, skinIndirect(s.profile, s.base, ambient, env, reflected,
                                   dot(s.normal, view), s.roughness, coat), s.mask);
    }
    return lit * s.occlusion;
}

// Keep the closest exit surface per pixel. This distinguishes the small
// optical depth of flying drops from the depth of the open basin below.
fragment float liquidExit(Surface in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    if (dot(in.normal, viewDirection(in.relative, f)) <= 0.0f) discard_fragment();
    return dot(in.relative, f.forward.xyz);
}

// Finite volumes see the captured opaque scene. Trace in camera-relative
// space and use radiance from the light probe when a ray leaves the image.
float2 screenPoint(float3 p, constant Frame &f) {
    float z = dot(p, f.forward.xyz);
    return 0.5f + 0.5f * float2(dot(p, f.right.xyz) / f.right.w, -dot(p, f.up.xyz) / f.up.w) / cameraW(max(0.0001f, z),f);
}
\(meridianGlassShader)
\(meridianPrincipledMath)
\(meridianLiquidShader)
float3 liquidLight(thread Finish &s, Surface in, float3 v, constant Frame &f, constant Object &o, texture2d<float> exits,
                   texture2d<float> backdrop, texture2d<float> panorama) {
    constexpr sampler clampLinear(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 n = dot(s.normal,v) < 0 ? -s.normal : s.normal;
    float2 flow = o.chartOrigin.w > 0 ? float2(in.liquid.xy) : in.uv;
    float z = dot(in.relative, f.forward.xyz);
    float2 uv = in.clip.xy * f.viewport.xy;
    float4 same = backdrop.sample(clampLinear, uv, level(0));
    bool closed = o.chartOrigin.x == 0 && exits.get_width() > 1;
    float back = closed ? exits.read(uint2(in.clip.xy)).r : 65504.0f;
    float thin = thinLiquidExit(z,back,abs(same.a));
    float4 interface = liquidInterface(in.relative - o.offset.xyz, n, flow, o.chartDensity, f.origin.w, thin, o.chartSize);
    if (dot(interface.xyz,v) > 0 && dot(interface.xyz,n) > 0) n = interface.xyz;
    float foam = interface.w;
    float rough = max(0.065f, s.roughness);
    float3 dx = dfdx(n), dy = dfdy(n);
    float variance = min(0.012f, 0.10f * (dot(dx,dx) + dot(dy,dy)));
    rough = mix(sqrt(sqrt(rough*rough*rough*rough + variance)), 0.54f, foam);
    float3 r = reflect(-v, n);
    float3 sky = f.probeGain.w >= 0 ? probeRadiance(r, f, panorama, rough * 6.0f)
                                    : skylight(r, saturate(dot(r, f.sun.xyz)), smoothstep(0.0f, 0.4f, f.sun.y));
    float3 ambient = f.probeGain.w >= 0 ? probeDiffuse(n, f) : float3(0.23f,0.32f,0.46f);
    ambient *= s.occlusion;
    float3 background = s.base * ambient;
    if (backdrop.get_width() > 1) {
        float thickness = clamp(min(abs(same.a), back) - z, 0.003f, 1.32f);
        float3 transmitted = refract(-v, n, 0.75f);
        float travel = min(0.88f, thickness / max(0.32f, dot(transmitted,f.forward.xyz)));
        float3 exitPoint = in.relative + travel * transmitted;
        float2 q = screenPoint(exitPoint, f);
        float4 through = backdrop.sample(clampLinear, q, level(0));
        float2 entryUV = uv;
        float endZ = dot(exitPoint, f.forward.xyz);
        #define LIQUID_BED(point) backdrop.sample(clampLinear,point,level(0))
        \(meridianLiquidBed)
        #undef LIQUID_BED
        exitPoint = in.relative + travel * transmitted;
        float freePath = abs(through.a) - z - thickness;
        float stream = smoothstep(0.85f, 2.25f, flow.x) * thin;
        if (stream > 0.0f && freePath > 0.0f && z+thickness >= back-0.001f) {
            float3 outgoing = liquidOutgoing(transmitted, n);
            float beyond = min(0.62f, freePath / max(0.3f, dot(outgoing, f.forward.xyz)));
            float2 st = screenPoint(exitPoint + beyond * outgoing, f);
            float4 farSide = backdrop.sample(clampLinear, st, level(0));
            // A curved exit magnifies small slopes. Integrate an anisotropic
            // cone across the bend to avoid a razor-sharp, doubled backdrop.
            float2 bend = st - q;
            float aperture = (0.018f + 0.055f * flow.y + 0.52f * rough * rough) * beyond;
            float2 radius = (bend / max(0.016f,length(bend))) * aperture / (z + beyond);
            radius /= float2(f.right.w,f.up.w);
            float3 core = backdrop.sample(clampLinear,st + 0.48f * radius,level(0)).rgb
                        + backdrop.sample(clampLinear,st - 0.48f * radius,level(0)).rgb;
            float3 outer = backdrop.sample(clampLinear,st + radius,level(0)).rgb
                         + backdrop.sample(clampLinear,st - radius,level(0)).rgb;
            float3 filtered = farSide.rgb * 0.32f + core * 0.23f + outer * 0.11f;
            float2 edge = min(st, 1.0f - st);
            float valid = smoothstep(0.0f,0.045f,min(edge.x,edge.y)) * smoothstep(0.0f,0.06f,abs(farSide.a) - z - thickness);
            through.rgb = mix(through.rgb, filtered, 0.78f * valid * stream);
        }
        float3 absorption = liquidAbsorption(s.base);
        float3 transmission = exp(-absorption * travel);
        float3 scatter = s.base * (0.36f + 1.43f * ambient);
        background = through.rgb * transmission + (1.0f - transmission) * scatter;
        // Refine the crossing between samples instead of returning radiance
        // at a fixed ray step. Fade uncertain hits at depth discontinuities.
        float previous = 0.0f, lastGap = z - abs(same.a);
        for (uint i = 1; i <= 18; ++i) {
            float distance = 0.024f * float(i) * (1.0f + 0.23f * float(i));
            float3 p = in.relative + distance * r;
            float2 hit = screenPoint(p, f);
            if (any(hit <= 0.0f) || any(hit >= 1.0f) || dot(p,f.forward.xyz) <= 0) break;
            float4 reflected = backdrop.sample(clampLinear, hit, level(0));
            float gap = dot(p, f.forward.xyz) - abs(reflected.w);
            if (gap > 0 && lastGap < 0) {
                float along = mix(previous, distance, -lastGap / (gap - lastGap));
                float3 crossing = in.relative + along * r;
                hit = screenPoint(crossing, f);
                reflected = backdrop.sample(clampLinear, hit, level(0));
                float error = abs(dot(crossing, f.forward.xyz) - abs(reflected.w));
                float confidence = 1.0f - smoothstep(0.012f, 0.04f + 0.044f * along, error);
                float2 edge = min(hit, 1.0f-hit);
                sky = mix(sky, reflected.rgb, confidence * smoothstep(0.0f, 0.085f, min(edge.x,edge.y)));
                break;
            }
            previous = distance;
            lastGap = gap;
        }
    }
    s.f0 = float3(0.0204f);
    s.normal = n;
    s.roughness = rough;
    s.base = float3(0.61f,0.76f,0.81f) * foam;
    float fresnel = 0.0204f + 0.9796f * fifth(1.0f - saturate(dot(n, v)));
    return mix(background, sky * s.occlusion, fresnel) * (1.0f - foam) + s.base * ambient;
}

// A short shutter integrates each falling drop over a translucent taper.
// This pass leaves the depth and the optical surface ID beneath it intact.
\(meridianWhitewaterMetal)

fragment float4 rainStreak(Surface in [[stage_in]], constant Frame &f [[buffer(1)]]) {
    if (f.effects.y > 0 && in.relative.y + f.effects.x < 0) discard_fragment();
    float crossSection = saturate(1 - abs(2 * in.uv.x - 1) / max(0.0001f, in.uv.y));
    float coverage = crossSection * smoothstep(0.0f, 0.52f, in.uv.y) * (1 - smoothstep(0.82f, 1.0f, in.uv.y));
    float depth = viewDistance(in.relative, f);
    float3 color = float3(0.32f,0.41f,0.51f) + 0.118f * f.radiance.xyz + f.storm.y * float3(0.54f,0.69f,1);
    uint2 tile = min(uint2(15, 8), uint2(in.clip.xy * f.viewport.xy * float2(16, 9)));
    uint mask = f.tiles[tile.y * 16 + tile.x];
    while (mask != 0) {
        uint i = ctz(mask);
        mask &= mask - 1;
        float3 delta = f.lights[i].position.xyz - in.relative;
        float d2 = dot(delta, delta), fade = 1 - saturate(d2 * f.lights[i].position.w);
        color += f.lights[i].power.xyz * (0.128f * fade * fade * spotWeight(f.lights[i], unit(delta)) / max(0.2f, d2));
    }
    float alpha = 0.39f * coverage * smoothstep(0.46f, 1.6f, depth) * (1 - smoothstep(7.0f, 11.2f, depth));
    return float4(min(color, float3(8)), alpha);
}

\(meridianEmitterShader)
\(meridianStrandShader)
"""

/// What shades a surface, written out twice: `surface`, and `surfaceLit` with
/// the light of emitting surfaces. A view with no such light draws with the
/// first, which is the shader as it was before there was any, so a scene
/// without emitters pays nothing for them. One function with the light
/// behind a function constant would say the same in fewer lines, but
/// specialising it stops the pipeline compiler on Apple GPUs.
///
/// `boxed` writes them out again for draws whose box projection is blended
/// (`BoxBlend`), and `forked` for draws that read a second set of
/// coordinates near forks (`Vertex.Fork`), for the same reason.
/// `faceted` shades each triangle by its own plane, turned to the viewer, in place of its smoothed normals.
func meridianSurfaceShader(emitters: Bool, boxed: Bool = false, forked: Bool = false, faceted: Bool = false, area: Bool = false, volumes: Bool = false) -> String {
    let passed = (emitters ? ", e, emitterShadows, emitterTiles" : "")
        + (area ? ", areaLights, localShadows" : "")
        + (volumes ? ", volumeBatch, volumeTextures" : "")
    func read(_ map: String, _ uv: String, gathered: String) -> String {
        boxed ? "maps.\(gathered)" : forked ? "forkTexel(\(map), fork, steps)" : "\(map).sample(tiled, \(uv))"
    }
    // A blended draw reads its maps before the colour is known, so it needs
    // the facing first.
    let facing = (faceted ? """
    float3 facet = unit(cross(dfdx(in.relative), dfdy(in.relative)));
    if (dot(facet, viewDirection(in.relative, f)) > 0) facet = -facet;

""" : "") + """
    bool water = o.material.x == waterKind, leaf = o.material.x == foliageKind;
    float3 v = -viewDirection(in.relative, f);
    float3 n = water ? float3(0, 1, 0) : \(faceted ? "facet" : "unit(in.normal)");
    if ((leaf || o.material.x == hairKind || o.material.x == fabricKind || o.material.x == glassKind) && dot(n, v) < 0) n = -n;

"""
    let variant = (boxed ? "Boxed" : forked ? "Forked" : faceted ? "Faceted" : "") + (area ? "Area" : "")
    let hasFluids = !(emitters && area)
    let leaned = boxed ? "maps.normal" : "forkNormal(normals, fork, steps, n)"
    return """
// Keep the lighting path separate from the material interpreter on Apple GPUs.
__attribute__((noinline))
float4 finishLighting(Surface in, Finish s, float3 lit, float3 v, bool leaf, float visibility,
                      constant Frame &f, constant Object &o, texture2d<float> panorama, float3 glow\(emitters ? """
,
                      constant Emitters &e, depth2d<float> emitterShadows, texture2d_array<float> emitterTiles
""" : "")\(area ? """
,
                      constant AreaLights &areaLights, depth2d<float> localShadows
""" : "")\(volumes ? """
,
                      constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures
""" : ""));

fragment float4 \(emitters ? "surfaceLit" : "surface")\(variant)(\(forked ? "ForkSurface fork" : "Surface in") [[stage_in]], constant Frame &f [[buffer(1)]], constant Object &o [[buffer(2)]],
                        \(ShaderGraph.fragmentBindings),
                        \(emitters ? """
constant Emitters &e [[buffer(3)]], depth2d<float> emitterShadows [[texture(12)]],
                        texture2d_array<float> emitterTiles [[texture(13)]],
""" : "")\(boxed ? "constant BoxMap &box [[buffer(4)]]," : "")\(area ? """
constant AreaLights &areaLights [[buffer(5)]], depth2d<float> localShadows [[texture(14)]],
""" : "")\(volumes ? """
constant VolumeBatch &volumeBatch [[buffer(6)]], array<texture3d<float>, 8> volumeTextures [[texture(19)]],
""" : "")
                        texture2d<float> albedo [[texture(0)]], texture2d<float> normals [[texture(1)]],
                        texture2d<float> orm [[texture(2)]], depth2d<float> shadowMap [[texture(3)]],
                        texture2d<float> mirror [[texture(4)]], texture2d<float> atlas [[texture(5)]],
                        texture2d<float> panorama [[texture(6)]], texture2d<float> backdrop [[texture(7)]],
                        texture2d<float> exits [[texture(8)]], depth2d<float> wideShadow [[texture(9)]],
                        texture2d<float> shoreline [[texture(10)]], texture2d<float> emissive [[texture(11)]]) {
\(boxed ? """
    BoxPoint spot = boxPoint(box, in.relative, unit(in.normal));
    BoxSteps steps = {dfdx(in.relative) * spot.axes, dfdy(in.relative) * spot.axes};

""" : forked ? """
    Surface in = {fork.clip, fork.relative, fork.normal, fork.uv, fork.liquid, o.color.xyz};
    ForkSteps steps = forkSteps(fork);

""" : "")    if (f.effects.y > 0 && in.relative.y + f.effects.x < 0) discard_fragment();
    float2 uv = in.uv;
    if (o.material.x == waterKind) uv += f.diffuse[3].w * float2(0.013f, 0.006f);
    bool mappedLiquid = o.material.x == liquidKind && o.chartOrigin.w > 0;
    float3 cycle = mappedLiquid ? liquidCycle(f.origin.w) : float3(0);
    float2 other = in.uv;
    if (mappedLiquid) {
        uv -= float2(in.liquid.zw) * cycle.x;
        other -= float2(in.liquid.zw) * cycle.y;
    }
\(boxed ? facing + """
    BoxMaps maps = boxMaps(box, spot, steps, n, o.material.z > 0, o.inverseScale.w > 0,
                           albedo, normals, orm, emissive);

""" : "")    float4 texel = o.material.x == waterKind && f.sea.x > 1 ? float4(1) : \(read("albedo", "uv", gathered: "albedo"));
    if (texel.a < o.material.y) discard_fragment();
\(boxed ? "" : facing)    float4 factors = o.material.z > 0 && !(water && f.sea.x > 1) ? \(read("orm", "mappedLiquid ? uv : in.uv", gathered: "factors")) : float4(1);
    if (mappedLiquid) {
        texel = mix(texel, albedo.sample(tiled, other), cycle.z);
        if (o.material.z > 0) factors = mix(factors, orm.sample(tiled, other), cycle.z);
    }
    GraphSurface graph = evaluateGraph(sgCode, sgImage0, sgImage1, sgImage2, sgImage3, in.uv, dot(n,v), o.emission.w, o.color.w);
    float metalness = saturate(graph.metal * factors.b);
    Finish s = {in.tint * graph.tint * texel.rgb, n, float3(0.04f), graph.rough * factors.g, saturate(factors.r),
                o.material.x, saturate(factors.a), float3(0)};
    float visibility = sunlight(in.relative, n, f, shadowMap, wideShadow,
                                s.kind == skinKind ? s.mask : 0.0f, s.kind == eyeKind);
    float3 lit;
    float3 transmitted = 0;
    if (\(hasFluids ? "s.kind == glassKind" : "false")) {
        if (o.inverseScale.w > 0) {
\(boxed || forked ? """
            float4 leaned = \(leaned);
            float3 mapped = leaned.xyz, sample = float3(0, 0, leaned.w);
""" : """
            float3 sample = normals.sample(tiled, in.uv).rgb * 2 - 1;
            float3 mapped = mappedNormal(in, n, sample);
""")
            s.normal = dot(mapped, v) > 0 ? mapped : n;
            s.roughness = filteredRoughness(s.roughness, sample);
        }
        s.roughness = clamp(s.roughness, 0.057f, 1.0f);
        lit = plateLight(s, in, v, f, backdrop, panorama, transmitted);
    } else if (\(hasFluids ? "s.kind == liquidKind" : "false")) {
        if (o.inverseScale.w > 0) {
            float3 map = mix(normals.sample(tiled,uv).rgb, normals.sample(tiled,other).rgb, cycle.z) * 2 - 1;
            float3 geometric = dot(n,v) >= 0 ? n : -n;
            float3 bent = mappedNormal(in, geometric, map);
            if (dot(bent,v) > 0 && dot(bent,geometric) > 0) s.normal = bent;
            s.roughness = filteredRoughness(s.roughness,map);
        }
        lit = liquidLight(s, in, v, f, o, exits, backdrop, panorama);
    } else if (\(hasFluids ? "water" : "false")) {
        lit = lake(s, in, v, visibility, f, normals, mirror, panorama, orm, o.inverseScale.w > 0, backdrop, shoreline, albedo, transmitted);
    } else {
        if (o.material.x == terrainKind) {
            ground(s, in, in.relative.y + f.origin.y, albedo, normals, o);
        } else if (o.inverseScale.w > 0) {
\(boxed || forked ? """
            float4 leaned = \(leaned);
            float3 sample = float3(0, 0, leaned.w);
            s.normal = leaned.xyz;
""" : """
            float3 sample = normals.sample(tiled, in.uv).rgb * 2 - 1;
            s.normal = mappedNormal(in, n, sample);
""")
            s.roughness = filteredRoughness(s.roughness, sample);
        }
        if (s.kind == hairKind) {
            float2 a = dfdx(in.uv), b = dfdy(in.uv);
            float3 dpdv = (dfdy(in.relative) * a.x - dfdx(in.relative) * b.x) * sign(a.x * b.y - a.y * b.x);
            s.profile = fiberDirection(dpdv, s.normal);
        }
        float wet = surfaceWetness(in.relative, f, s.kind);
        float wetness = wet * (s.kind == skinKind ? 0.44f : 1.0f);
        if (s.kind == eyeKind && o.chartOrigin.w > 0.0f && s.mask > 0.0f) {
            float2 a = dfdx(in.uv), b = dfdy(in.uv);
            float3 dx = dfdx(in.relative), dy = dfdy(in.relative);
            float handed = sign(a.x * b.y - a.y * b.x);
            IrisProjection eye = projectIris(in.uv, o.chartOrigin.w, n, v, (dx * b.y - dy * a.y) * handed,
                                            (dy * a.x - dx * b.x) * handed, s.roughness, dot(a, a) + dot(b, b));
            s.profile = eye.profile;
            if (hasCornea(s)) {
                float3 pigment = albedo.sample(tiled, eye.uv, gradient2d(a, b)).rgb * o.color.rgb;
                s.base = mix(s.base, pigment * eye.transmission, s.mask);
                s.roughness = mix(s.roughness, eye.roughness, s.mask);
                s.f0 = float3(0.021f);
                wetness = 0.0f;
            }
        }
        if (s.kind == skinKind && f.skin.w > 0.0f) {
            float raw = clamp(o.emission.w * factors.g, 0.05f, 1.0f);
            if (s.mask > 0) s.profile = makeSkinFilm(float3(f.skin.xy, wet), factors.b, raw, n.y);
            metalness *= 1.0f - s.mask;
            wetness = wet * (1.0f - s.mask);
        }
        wetSurface(s.base, s.roughness, metalness, n.y, wetness, s.kind);
        float elevation = in.relative.y + f.effects.x;
        if (f.sea.x > 1 && (s.kind == 0 || s.kind == terrainKind) && elevation < max(4.1f,1.36f*f.sea.y+0.52f)) {
            float4 coat = shoreSample(in.relative.xz,f,shoreline);
            float film = shorelineFilm(coat,elevation);
            s.base *= 1.0f-0.27f*film*(1.0f-metalness);
            s.roughness = mix(s.roughness,min(0.145f,s.roughness),film);
            float2 p = in.relative.xz+f.origin.xz;
            float wash = shorelineWash(coat,float3(p.x,elevation,p.y),n,f.diffuse[3].w);
            s.base = mix(s.base,float3(0.65f,0.76f,0.78f),wash);
            s.roughness = mix(s.roughness,0.77f,wash);
            metalness *= 1.0f-wash;
        }
        if (f.diffuse[5].w > 0 && (s.kind == 0 || s.kind == terrainKind)) {
            float3 coating = float3(o.chartOrigin.w,o.chartDensity.w,o.chartSize.w);
            float2 localFilm = basinCoat(in.relative,unit(in.normal),f,coating,shoreline);
            s.base *= 1.0f-localFilm.x*(1.0f-0.54f*metalness);
            s.roughness = mix(s.roughness,min(s.roughness,0.13f),localFilm.y);
        }
        waterFilm(s, in, n, f, wet);
        s.f0 = mix(s.f0, s.base, metalness);
        s.base *= 1 - metalness;
        s.roughness = clamp(s.roughness, 0.05f, 1.0f);
        lit = indirect(s, v, f, o, in.relative, n, atlas, panorama);
    }
    // Broaden sub-pixel highlights instead of aliasing the fine normal layers.
    float3 dx = dfdx(s.normal), dy = dfdy(s.normal);
    float variance = dot(dx, dx) + dot(dy, dy);
    float alpha = s.roughness * s.roughness;
    // For lake glints integrate normal variance in squared GGX slope space.
    alpha = water ? sqrt(alpha * alpha + min(0.009f, 0.12f * variance)) : alpha + min(0.09f, 0.16f * variance);
    s.roughness = sqrt(saturate(alpha));
    // The emission map scales what the surface gives off; unmapped draws bind
    // white. Fetched on every fragment: a fetch inside a branch on the
    // emission colour crashes the pipeline compiler on Apple GPUs.
    float3 glow = max(float3(0), \(read("emissive", "in.uv", gathered: "glow")).rgb);
    float4 result = finishLighting(in, s, lit, v, leaf, visibility, f, o, panorama, glow\(passed));
    result.rgb = min(float3(65504), result.rgb + transmitted);
    return result;
}

"""
}

/// What both kinds of surface add after their textures are read: the sun, the
/// local lights, the glow and the air in front of them.
func meridianFinishShader(emitters: Bool, area: Bool = false, volumes: Bool = false) -> String {
    """
__attribute__((noinline))
float4 finishLighting(Surface in, Finish s, float3 lit, float3 v, bool leaf, float visibility,
                      constant Frame &f, constant Object &o, texture2d<float> panorama, float3 glow\(emitters ? """
,
                      constant Emitters &e, depth2d<float> emitterShadows, texture2d_array<float> emitterTiles
""" : "")\(area ? """
,
                      constant AreaLights &areaLights, depth2d<float> localShadows
""" : "")\(volumes ? """
,
                      constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures
""" : "")) {
    float roughness = s.roughness;
    if (hasCornea(s) && f.viewport.w > 0) s.roughness = eyeSunRoughness(roughness, f.viewport.w);\(volumes ? "\n    // Sample volume shadows after surface dfdx/dfdy gradients so Apple GPU pipeline compilation stays stable.\n    if (visibility > 0.0f) visibility *= volumeTransmittance(in.relative + s.normal * 0.001f, f.sun.xyz, 0.0f, 1e20f, volumeBatch, volumeTextures);" : "")
    lit += direct(s, v, f.sun.xyz, leaf) * f.radiance.xyz * visibility;
    s.roughness = roughness;
    uint2 tile = min(uint2(15, 8), uint2(in.clip.xy * f.viewport.xy * float2(16.0f, 9.0f)));
    uint mask = f.tiles[tile.y * 16 + tile.x];
\(area ? "    LocalShadowVis localVis = evalLocalShadows(in.relative, unit(in.normal), areaLights, localShadows);\n" : "")    while (mask != 0) {
        uint i = ctz(mask);
        mask &= mask - 1;
\(area ? "        if (areaLights.counts.w != 0u && !lightLinked(pointLinkBit(i, areaLights), o.lightMask)) continue;\n" : "")        float4 light = f.lights[i].position;
        float3 delta = light.xyz - in.relative;
        float d2 = dot(delta, delta), fade = 1 - saturate(d2 * light.w);
        if (fade <= 0 || d2 < 1e-12f) continue;
        float3 l = unit(delta);
        float cone = spotWeight(f.lights[i], l);
        if (cone > 0) lit += direct(s, v, l, leaf) * f.lights[i].power.xyz * (\(area ? "pointLocalShadow(i, areaLights, localVis) * " : "")\(volumes ? "volumeTransmittance(in.relative, l, 0.0f, sqrt(d2), volumeBatch, volumeTextures) * " : "")cone * fade * fade / max(0.01f, d2));
    }
\(area ? """
    if (areaLights.counts.x > 0u && s.kind != waterKind && s.kind != liquidKind && s.kind != glassKind) {
        lit += areaLightStandard(s, v, in.relative, areaLights, localVis, o.lightMask);
    }
""" : "")
\(emitters ? """
    // Emitting surfaces light what stands near them. Water, liquid and glass take none.
    if (e.header.x > 0 && s.kind != waterKind && s.kind != liquidKind && s.kind != glassKind) {
        lit += emitterLight(s, v, in.relative, unit(in.normal), in.clip.xy, f, o, e, emitterShadows, emitterTiles);
    }
""" : "")
    lit += o.emission.xyz * glow;
    float height = max(0.0f, f.origin.y + 0.5f * in.relative.y);
    float density = max(0.0f, f.radiance.w) * exp(-height * 0.0048f);
    float cameraDistance = viewDistance(in.relative, f);
    float opticalDepth = density * cameraDistance;
    float transmission = exp(-opticalDepth);
    float mu = saturate(dot(-v, f.sun.xyz));
    // Keep intermediate ridges blue in shadow before they dissolve into the sky.
    float3 haze = skylight(-v, mu, smoothstep(0.0f, 0.40f, f.sun.y));
    haze += f.radiance.xyz * (0.045f * powr(mu, 64.0f));
    haze *= mix(float3(0.47f, 0.59f, 0.76f), float3(1), smoothstep(0.0f, 1.8f, opticalDepth));
    if (f.probeGain.w >= 0) {
        haze = probeSky(-v, f, panorama, 5.0f);
        if (f.diffuse[0].w > 0 && transmission < 0.92f) {
            // Match the distant water and land to the displayed sky, including
            // its gain and drifting cloud bank, instead of the raw HDR probe.
            haze = mix(haze, skyBackground(-v, f, panorama), smoothstep(0.08f, 0.86f, 1 - transmission));
        }
    }
    // HDR alpha carries signed camera depth for the optional optical pass.
    float z = clamp(dot(in.relative, f.forward.xyz), 0.0001f, 65504.0f);
    // The transmitted backdrop already contains air scattering to the eye.
    float3 fog = haze * (1 - transmission) + scatteredLight(rayOrigin(in.relative,f), -v, cameraDistance, f);
    if (s.kind == glassKind || s.kind == waterKind) fog *= 1 - s.profile;
    float3 color = lit * transmission + fog;
    return float4(min(color, float3(65504)), s.kind == skinKind && s.mask > 0 ? -z : z);
}

"""
}

private let meridianMetalTail = """

// Resample in linear light. A single bilinear read cannot cover a supersampled pixel's footprint.
float3 resolve(texture2d<float> image, Screen in, float2 ratio) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    if (all(ratio <= 1.0f)) return image.sample(linearSampler, in.uv).rgb;
    float2 lo = (in.clip.xy - 0.5f) * ratio;
    float2 hi = lo + ratio;
    uint2 end = min(uint2(ceil(hi)), uint2(image.get_width(), image.get_height()));
    float3 sum = 0;
    for (uint y = uint(lo.y); y < end.y; y++) {
        for (uint x = uint(lo.x); x < end.x; x++) {
            float2 q = float2(x, y);
            float2 weight = min(q + 1, hi) - max(q, lo);
            sum += image.read(uint2(x, y)).rgb * (weight.x * weight.y);
        }
    }
    return sum / (ratio.x * ratio.y);
}
float4 displayTransform(float3 color, float exposure, float headroom) {
    float3 x = max(float3(0), color * exposure);
    if (headroom > 0) {
        // Preserve diffuse whites and roll highlights into the display's current EDR headroom.
        float span = headroom - 0.75f;
        float3 excess = max(x - 0.75f, float3(0));
        return float4(min(x, float3(0.75f)) + span * (1 - exp(-excess / span)), 1);
    }
    x = min(x, float3(8));
    // The sRGB attachment performs the transfer function after this filmic curve.
    return float4(saturate(x * (2.51f * x + 0.03f) / (x * (2.43f * x + 0.59f) + 0.14f)), 1);
}
fragment float4 display(Screen in [[stage_in]], texture2d<float> image [[texture(0)]], constant float4 &params [[buffer(0)]]) {
    return displayTransform(resolve(image, in, params.xy), params.z, params.w);
}

struct DisplayUniforms {
    float4 params;
    float2 inverseDepth;
    uint mode;
    uint pad;
};

float3 displaySRGBToLinear(float3 y) {
    float3 c = saturate(y);
    float3 lo = c / 12.92f;
    float3 hi = powr((c + 0.055f) / 1.055f, float3(2.4f));
    return select(hi, lo, c <= 0.04045f);
}

float3 displayAgXSigmoid(float3 x) {
    float3 x2 = x * x;
    float3 x4 = x2 * x2;
    float3 t6 = 15.5f * x4 * x2;
    float3 t5 = -40.14f * x4 * x;
    float3 t4 = 31.96f * x4;
    float3 t3 = -6.868f * x2 * x;
    float3 t2 = 0.4298f * x2;
    float3 t1 = 0.1191f * x - 0.00232f;
    return saturate(t6 + t5 + t4 + t3 + t2 + t1);
}

float3 displayRec2020(float3 c) {
    return float3(0.627404f * c.x + 0.329283f * c.y + 0.043313f * c.z,
                  0.069097f * c.x + 0.919540f * c.y + 0.011362f * c.z,
                  0.016391f * c.x + 0.088013f * c.y + 0.895595f * c.z);
}

float3 displayShoulder(float3 x, float knee, float limit) {
    float range = limit - knee;
    float3 pos = select(float3(0.0f), x, x > 0.0f);
    float3 rolled = knee + range * (1.0f - exp(-(pos - knee) / range));
    return select(pos, rolled, pos > knee);
}

float3 displayPQ(float3 y) {
    const float m1 = 2610.0f / 16384.0f;
    const float m2 = 2523.0f / 4096.0f * 128.0f;
    const float c1 = 3424.0f / 4096.0f;
    const float c2 = 2413.0f / 4096.0f * 32.0f;
    const float c3 = 2392.0f / 4096.0f * 32.0f;
    float3 pos = select(float3(0.0f), y, y > 0.0f);
    float3 p = select(float3(0.0f), powr(pos, float3(m1)), pos > 0.0f);
    float3 ratio = (c1 + c2 * p) / (1.0f + c3 * p);
    return select(float3(0.0f), powr(ratio, float3(m2)), ratio > 0.0f);
}

float3 displayHLG(float3 e) {
    const float a = 0.17883277f;
    const float b = 0.28466892f;
    const float c = 0.55991073f;
    float3 pos = select(float3(0.0f), e, e > 0.0f);
    float3 lo = sqrt(3.0f * pos);
    float3 hi = a * log(max(12.0f * pos - b, float3(1e-20f))) + c;
    return select(hi, lo, pos <= (1.0f / 12.0f));
}

// Converts scene-linear Rec.709 color to linear sRGB attachment values (the sRGB
// drawable performs the sRGB transfer automatically; EDR layers expect linear).
float4 displayTransformMode(float3 color, float exposure, float headroom, uint mode) {
    if (mode == 0u) return displayTransform(color, exposure, headroom);
    if (mode == 6u) return float4(color, 1.0f);
    float3 scaled = color * exposure;
    float3 x = select(float3(0.0f), scaled, scaled > 0.0f);
    if (mode == 2u || mode == 3u) {
        const float minEV = -12.47393f;
        const float maxEV = 4.026069f;
        const float invSpan = 1.0f / (maxEV - minEV);
        float3 inset = float3(
            0.84236416f * x.x + 0.07842290f * x.y + 0.07921294f * x.z,
            0.04232981f * x.x + 0.87850114f * x.y + 0.07916906f * x.z,
            0.04237768f * x.x + 0.07843735f * x.y + 0.87918497f * x.z
        );
        float3 logged = saturate((log2(max(float3(1e-10f), inset)) - minEV) * invSpan);
        float3 s = displayAgXSigmoid(logged);
        if (mode == 3u) {
            float3 p = select(float3(0.0f), powr(s, float3(1.35f)), s > 0.0f);
            float luma = 0.2126f * p.x + 0.7152f * p.y + 0.0722f * p.z;
            s = luma + 1.4f * (p - luma);
        }
        float3 outset = saturate(float3(
            1.19704227f * s.x - 0.09801725f * s.y - 0.09902501f * s.z,
            -0.05290407f * s.x + 1.15186052f * s.y - 0.09895645f * s.z,
            -0.05297886f * s.x - 0.09803982f * s.y + 1.15101868f * s.z
        ));
        float3 linearOut = select(float3(0.0f), powr(outset, float3(2.2f)), outset > 0.0f);
        if (headroom > 1.0f) {
            float span = headroom - 1.0f;
            float peak = max(x.x, max(x.y, x.z));
            float excess = max(peak - 1.0f, 0.0f);
            linearOut *= 1.0f + span * (1.0f - exp(-excess / span));
        }
        return float4(linearOut, 1.0f);
    }
    if (mode == 1u) {
        if (headroom > 0.0f) return float4(displayShoulder(x, 0.75f, max(headroom, 0.76f)), 1.0f);
        float3 c = saturate(x * (2.51f * x + 0.03f) / (x * (2.43f * x + 0.59f) + 0.14f));
        float3 sig = select(float3(0.0f), powr(c, float3(1.0f / 2.4f)), c > 0.0f);
        return float4(displaySRGBToLinear(sig), 1.0f);
    }
    if (mode == 4u) {
        if (headroom > 0.0f) return float4(displayShoulder(x, 0.75f, max(headroom, 0.76f)), 1.0f);
        // Convert before clipping. A valid Rec.2020 patch may be negative in Rec.709.
        float3 nits = displayRec2020(scaled) * 203.0f;
        float3 sig = displayPQ(displayShoulder(nits, 600.0f, 1000.0f) / 10000.0f);
        return float4(displaySRGBToLinear(sig), 1.0f);
    }
    if (mode == 5u) {
        if (headroom > 0.0f) return float4(displayShoulder(x, 0.75f, max(headroom, 0.76f)), 1.0f);
        float3 e = displayRec2020(scaled) * 0.26496f;
        float3 sig = displayHLG(displayShoulder(e, 0.6f, 1.0f));
        return float4(displaySRGBToLinear(sig), 1.0f);
    }
    return displayTransform(color, exposure, headroom);
}

fragment float4 displayTransformed(Screen in [[stage_in]], texture2d<float> image [[texture(0)]],
                                   constant DisplayUniforms &u [[buffer(0)]]) {
    return displayTransformMode(resolve(image, in, u.params.xy), u.params.z, u.params.w, u.mode);
}
"""
#endif
