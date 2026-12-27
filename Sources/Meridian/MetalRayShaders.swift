#if os(macOS)
// Appended to meridianMetalSource: share the exact sky, sun disk, GGX evaluation,
// biome, light units, camera and display transform with the raster renderer.
let meridianRaySource = """

#include <metal_raytracing>
using namespace metal::raytracing;
\(meridianBoxShader)

struct PathVertex {
    float3 position, normal;
    float2 uv;
    short4 liquid;
};
struct PathObject {
    Object object;
    device const PathVertex *vertices;
    device const uint *indices;
    texture2d<float> albedo, normals, orm, emissive;
    texture2d<float> clearcoatMap, sheenMap, transmissionMap, opacityMap;
    device const float4 *sgCode;
    texture2d<float> sgImage0, sgImage1, sgImage2, sgImage3;
    uint triangleCount;
    // First density of this draw in the emitter list, negative when it emits
    // nothing, and how finely each of its triangles is divided.
    int lightFirst;
    uint lightDivisions;
    BoxMap box; // a width of zero: the maps are read at the charted coordinates
    uint forked; // nonzero: the vertices may carry a second set of coordinates
};
struct PathHit {
    float distance;
    uint instance, triangle;
    float2 bary;
};

uint pathHash(uint seed) {
    seed = (seed ^ (seed >> 16)) * 0x7feb352du;
    seed = (seed ^ (seed >> 15)) * 0x846ca68bu;
    return seed ^ (seed >> 16);
}
float variate(thread uint &state) {
    state += 0x9e3779b9u;
    return float(pathHash(state) >> 8) * (1.0f / 16777216.0f);
}
float2 pathDisk(thread uint &state) {
    float angle = 2 * M_PI_F * variate(state);
    return sqrt(variate(state)) * float2(cos(angle), sin(angle));
}
float3x3 pathBasis(float3 n) {
    float3 t = unit(cross(abs(n.y) < 0.99f ? float3(0, 1, 0) : float3(1, 0, 0), n));
    return float3x3(t, cross(n, t), n);
}
float offsetScale(float3 p) {
    float3 a = abs(p);
    return max(1.5e-5f, 7e-7f * max(a.x, max(a.y, a.z)));
}
bool passesCutout(device const PathObject &d, uint triangle, float2 b) {
    if (d.object.material.y <= 0) return true;
    device const uint *i = d.indices + 3 * triangle;
    float2 uv = d.vertices[i[0]].uv * (1 - b.x - b.y) + d.vertices[i[1]].uv * b.x + d.vertices[i[2]].uv * b.y;
    return d.albedo.sample(tiled, uv, level(0)).a >= d.object.material.y;
}

// Opaque triangles commit in hardware. Only masked instances enter the candidate
// loop. Rejecting a cutout resumes the same traversal, including coplanar layers.
PathHit pathQuery(ray r, instance_acceleration_structure world, device const PathObject *objects, bool shadow, uint mask = 3u) {
    intersection_params params;
    params.assume_geometry_type(geometry_type::triangle);
    params.accept_any_intersection(shadow);
    intersection_query<triangle_data, instancing> query;
    query.reset(r, world, shadow ? 2u : mask, params);
    while (query.next()) {
        if (passesCutout(objects[query.get_candidate_instance_id()], query.get_candidate_primitive_id(),
                         query.get_candidate_triangle_barycentric_coord())) query.commit_triangle_intersection();
    }
    if (query.get_committed_intersection_type() == intersection_type::none) return {-1, 0, 0, float2(0)};
    return {query.get_committed_distance(), query.get_committed_instance_id(), query.get_committed_primitive_id(),
            query.get_committed_triangle_barycentric_coord()};
}

float3 pathShadow(ray r, instance_acceleration_structure world, device const PathObject *objects) {
    intersection_params params;
    params.assume_geometry_type(geometry_type::triangle);
    params.accept_any_intersection(true);
    intersection_query<triangle_data, instancing> query;
    query.reset(r, world, 2u, params);
    float3 pass = float3(1.0f);
    while (query.next()) {
        uint inst = query.get_candidate_instance_id();
        uint tri = query.get_candidate_primitive_id();
        float2 b = query.get_candidate_triangle_barycentric_coord();
        device const PathObject &d = objects[inst];
        if (!passesCutout(d, tri, b)) continue;
        uint flags = uint(d.object.lights.z);
        if ((flags & 40u) != 0u) {
            device const uint *idx = d.indices + 3u * tri;
            float3 a = d.vertices[idx[0]].position, u = d.vertices[idx[1]].position, v = d.vertices[idx[2]].position;
            float c = d.object.offset.w, s = d.object.scale.w;
            float3 sc = d.object.scale.xyz;
            float3 e1 = yaw((u - a) * sc, c, s), e2 = yaw((v - a) * sc, c, s);
            float3 face = unit(cross(e1, e2));
            float opScale = 1.0f, trScale = 1.0f;
            if ((flags & 6144u) != 0u) {
                float2 uv = d.vertices[idx[0]].uv * (1.0f - b.x - b.y) + d.vertices[idx[1]].uv * b.x + d.vertices[idx[2]].uv * b.y;
                if ((flags & 4096u) != 0u) opScale = saturate(d.opacityMap.sample(tiled, uv, level(0)).r);
                if ((flags & 2048u) != 0u) trScale = saturate(d.transmissionMap.sample(tiled, uv, level(0)).r);
            }
            pass *= pbrShadowPass(d.object, dot(face, r.direction), opScale, trScale);
            if (max(pass.x, max(pass.y, pass.z)) < 0.001f) {
                query.commit_triangle_intersection();
                return float3(0.0f);
            }
            continue;
        }
        query.commit_triangle_intersection();
        return float3(0.0f);
    }
    if (query.get_committed_intersection_type() != intersection_type::none) return float3(0.0f);
    return pass;
}

struct PathTriangle {
    float3 start, edge1, edge2, normal;
    float2 uv, du, dv;
};
PathTriangle pathTriangle(device const PathObject &d, uint triangle, float2 b) {
    device const uint *i = d.indices + 3 * triangle;
    PathVertex a = d.vertices[i[0]], u = d.vertices[i[1]], v = d.vertices[i[2]];
    float c = d.object.offset.w, s = d.object.scale.w;
    float3 scale = d.object.scale.xyz;
    float2 du = u.uv - a.uv, dv = v.uv - a.uv;
    float3 n = a.normal * (1 - b.x - b.y) + u.normal * b.x + v.normal * b.y;
    return {yaw(a.position * scale, c, s) + d.object.offset.xyz,
            yaw((u.position - a.position) * scale, c, s), yaw((v.position - a.position) * scale, c, s),
            unit(yaw(n * d.object.inverseScale.xyz, c, s)), a.uv + du * b.x + dv * b.y, du, dv};
}
float4 pathTexel(texture2d<float> image, float2 uv, float2 footprint) {
    float2 texels = footprint * float2(image.get_width(), image.get_height());
    return image.sample(tiled, uv, level(log2(max(1.0f, max(texels.x, texels.y)))));
}
// A forked triangle's two sets of coordinates and the second's share; see
// `Vertex.Fork`. The difference is kept in 1/256 of a repeat, the weight in 1/32767.
struct PathSet { float2 uv, du, dv; };
struct PathFork { PathSet first, second; float weight; };
float4 pathForkSets(PathVertex x) {
    float2 difference = float2(x.liquid.xy) / 256.0f, first = x.uv - difference * saturate(float(x.liquid.z) / 32767.0f);
    return float4(first, first + difference);
}
PathFork pathFork(device const PathObject &d, uint triangle, float2 b) {
    device const uint *i = d.indices + 3 * triangle;
    PathVertex x = d.vertices[i[0]], y = d.vertices[i[1]], z = d.vertices[i[2]];
    float4 p = pathForkSets(x), du = pathForkSets(y) - p, dv = pathForkSets(z) - p, uv = p + du * b.x + dv * b.y;
    float3 w = saturate(float3(x.liquid.z, y.liquid.z, z.liquid.z) / 32767.0f);
    return {{uv.xy, du.xy, dv.xy}, {uv.zw, du.zw, dv.zw}, saturate(w.x * (1 - b.x - b.y) + w.y * b.x + w.z * b.y)};
}
// A set's footprint, as `pathMaterial` finds the charted one's.
float2 pathSetFootprint(PathTriangle t, PathSet s, float spread) {
    return float2(length(t.edge2 * s.du.x - t.edge1 * s.dv.x), length(t.edge2 * s.du.y - t.edge1 * s.dv.y)) * spread;
}
float4 pathForkTexel(texture2d<float> image, PathTriangle t, PathFork f, float spread) {
    float4 sum = 0;
    if (f.weight < 1) sum += (1 - f.weight) * pathTexel(image, f.first.uv, pathSetFootprint(t, f.first, spread));
    if (f.weight > 0) sum += f.weight * pathTexel(image, f.second.uv, pathSetFootprint(t, f.second, spread));
    return sum;
}
// A normal texel turned on to the surface in one set's frame.
float3 pathForkLean(PathTriangle t, PathSet s, float3 n, float3 map) {
    float det = s.du.x * s.dv.y - s.du.y * s.dv.x;
    if (abs(det) <= 1e-12f) return n;
    float3 dpdu = (t.edge1 * s.dv.y - t.edge2 * s.du.y) / det;
    float3 dpdv = (t.edge2 * s.du.x - t.edge1 * s.dv.x) / det;
    float3 tangent = unit(dpdu - n * dot(n, dpdu));
    float3 bitangent = cross(n, tangent);
    return unit(tangent * map.x + bitangent * (sign(dot(bitangent, dpdv)) * map.y) + n * map.z);
}
// The point of a triangle as the draw's blended box projection sees it.
BoxPoint pathBox(device const PathObject &d, PathTriangle t, float2 b) {
    return boxPoint(d.box, t.start + t.edge1 * b.x + t.edge2 * b.y, t.normal);
}
// `face` is the triangle's own normal and `reach` how far the ray's cone
// spreads along it, so each chart is read as finely as it is crossed.
float4 pathBoxRead(texture2d<float> image, BoxMap m, BoxPoint b, float3 face, float reach, uint axis) {
    float side = boxSide(b, axis);
    float3 n = face * b.axes;
    float2x3 grow(0);
    for (uint i = 0; i < 3; ++i) {
        float3 e = 0;
        e[i] = 1;
        float2 step = boxStep(m, e - n * n[i], axis, side);
        grow[0][i] = step.x;
        grow[1][i] = step.y;
    }
    return pathTexel(image, boxPlace(m, b, axis), float2(length(grow[0]), length(grow[1])) * reach);
}
float4 pathBoxTexel(texture2d<float> image, BoxMap m, BoxPoint b, float3 face, float reach) {
    float4 sum = 0;
    for (uint axis = 0; axis < 3; ++axis) {
        if (b.weights[axis] > 0) sum += b.weights[axis] * pathBoxRead(image, m, b, face, reach, axis);
    }
    return sum;
}
// The ocean uses albedo and ORM as world-space wash and foam charts.
// Use the same bands and coverage as raster, with a ray cone instead
// of screen derivatives and actual ray hits instead of a mirror buffer.
Finish pathOcean(device const PathObject &d, float2 wave, float3 relative, float3 n,
                 float3 face, float3 view, float coneWidth, constant Frame &f, texture2d<float> shoreline) {
    float3 geometric = n.y < 0 ? -n : n;
    float3 forward = f.forward.xyz;
    float pixel = max(0.0001f,coneWidth);
    float pixelAngle = pixel/max(0.0001f,abs(dot(relative,forward)));
    float footprint = pixel/max(0.025f,abs(dot(geometric,view)));
    float grainWidth = sqrt(pixel*footprint);
    float t = f.diffuse[3].w, elapsed = f.origin.w, eyeHeight = f.effects.x;
    float2 world = relative.xz+f.origin.xz, drift = f.climate.xy, wind = f.storm.zw;
    float2 axis = float2(f.diffuse[1].w,f.diffuse[2].w);
    float4 sea = f.sea, right = f.right, up = f.up;
    float4 coast = shoreSample(relative.xz,f,shoreline);
    float2 current = float2(0);
    float4 pool = washSample(relative.xz,f,d.albedo,current);
    bool hasMirror = false;
    #define OCEAN_Z(q) 65504.0f
    #define OCEAN_SLOPE(q) float2(0)
    #define OCEAN_BAND(q,lod) (d.object.inverseScale.w > 0 ? d.normals.sample(tiled,q,level(lod)) : float4(0.5f))
    #define OCEAN_FOAM(q,lod) (d.object.material.z > 0 ? d.orm.sample(tiled,q,level(lod)) : float4(0))
    \(meridianOceanDetail)
    #undef OCEAN_Z
    #undef OCEAN_SLOPE
    #undef OCEAN_BAND
    #undef OCEAN_FOAM
    if (n.y < 0) waterN = -waterN;
    if (dot(waterN,view) <= 0 || dot(waterN,face) <= 0) waterN = n;
    float rough = mix(0.13f+0.16f*smoothstep(0.074f,1.5f,footprint),0.88f,foam);
    float scatter = 0.075f+0.78f*crest+0.72f*saturate(dot(view,-f.sun.xyz))+0.095f*(gust+length(tilt));
    // Mask is the fraction scattered at the interface. Keep the medium
    // independent from its foam and mix it along the refracted segment.
    float3 profile = float3(scatter,columnAir,facetBias);
    return {foam*float3(0.72f,0.82f,0.84f),waterN,float3(0.0204f),rough,1,waterKind,foam,profile};
}
Finish pathMaterial(device const PathObject &d, PathTriangle t, PathHit hit, float3 p, float3 face, float3 v,
                    float coneWidth, constant Frame &f, texture2d<float> shoreline,
                    thread float4 &rawPBR, thread float &rawMetal) {
    rawPBR = float4(d.object.color.rgb, d.object.emission.w);
    rawMetal = d.object.color.w;
    float3 n = dot(t.normal, v) < 0 ? -t.normal : t.normal;
    if (dot(n, face) <= 0) n = face;
    if (d.object.material.x == waterKind && f.sea.x > 1) {
        return pathOcean(d,t.uv,p,n,face,v,coneWidth,f,shoreline);
    }
    float3 geometric = n;
    // Estimate texture footprint using the ray cone and the world-space gradients
    // of U and V. This remains well-defined on collapsed texture coordinates.
    float area = length(cross(t.edge1, t.edge2));
    float spread = coneWidth / max(1e-12f, area * sqrt(max(0.04f, dot(face, v))));
    float2 footprint = float2(length(t.edge2 * t.du.x - t.edge1 * t.dv.x),
                              length(t.edge2 * t.du.y - t.edge1 * t.dv.y)) * spread;
    bool mappedLiquid = d.object.material.x == liquidKind && d.object.chartOrigin.w > 0;
    float2 uv = t.uv, other = uv, flow = uv;
    float blend = 0;
    if (mappedLiquid) {
        device const uint *i = d.indices + 3 * hit.triangle;
        float2 b = hit.bary;
        float4 motion = float4(d.vertices[i[0]].liquid) * (1 - b.x - b.y)
                      + float4(d.vertices[i[1]].liquid) * b.x + float4(d.vertices[i[2]].liquid) * b.y;
        motion *= float4(100,1,32,32) / 32767.0f;
        float3 cycle = liquidCycle(f.origin.w);
        flow = motion.xy;
        uv -= motion.zw * cycle.x;
        other -= motion.zw * cycle.y;
        blend = cycle.z;
    }
    bool boxed = d.box.x.w > 0, forked = d.forked != 0 && !boxed;
    BoxPoint spot;
    PathFork fork;
    float reach = 0;
    float4 orm(1);
    float3 base;
    if (forked) {
        fork = pathFork(d, hit.triangle, hit.bary);
        if (d.object.material.z > 0) orm = pathForkTexel(d.orm, t, fork, spread);
        base = pathForkTexel(d.albedo, t, fork, spread).rgb;
    } else if (boxed) {
        spot = pathBox(d, t, hit.bary);
        reach = coneWidth / sqrt(max(0.04f, dot(face, v)));
        if (d.object.material.z > 0) orm = pathBoxTexel(d.orm, d.box, spot, face, reach);
        base = pathBoxTexel(d.albedo, d.box, spot, face, reach).rgb;
    } else {
        if (d.object.material.z > 0) orm = pathTexel(d.orm, uv, footprint);
        base = pathTexel(d.albedo, uv, footprint).rgb;
    }
    if (mappedLiquid) {
        if (d.object.material.z > 0) orm = mix(orm, pathTexel(d.orm,other,footprint), blend);
        base = mix(base, pathTexel(d.albedo,other,footprint).rgb, blend);
    }
    GraphSurface graph = evaluateGraph(d.sgCode, d.sgImage0, d.sgImage1, d.sgImage2, d.sgImage3, t.uv,
                                       dot(n, v), d.object.emission.w, d.object.color.w);
    float metalness = saturate(graph.metal * orm.b);
    base *= d.object.color.rgb * graph.tint;
    float roughness = graph.rough * orm.g;
    bool mapped = d.object.inverseScale.w > 0;
    if (d.object.material.x == waterKind) {
        if (f.sea.x > 0) base = d.object.color.rgb;
        float2 q = p.xz + f.origin.xz;
        float4 kx(419, 712, -1205, 3192), kz(165, -514, 733, 1453);
        float4 phase = (q.x * kx + q.y * kz) * (2 * M_PI_F / 4096) + float4(2.61f, 3.63f, -4.61f, 7.27f) * f.diffuse[3].w;
        float4 slope = cos(phase) * float4(0.039f, 0.035f, 0.029f, 0.022f) * rsqrt(kx * kx + kz * kz);
        float2 tilt = float2(dot(slope, kx), dot(slope, kz));
        float2 waterUV = f.sea.x > 0 ? q / 16.0f - f.climate.xy * 1.235f : t.uv;
        if (mapped) {
            tilt += 0.48f * (pathTexel(d.normals, waterUV + f.diffuse[3].w * float2(0.013f, 0.006f), footprint).xy * 2 - 1);
        }
        n = f.sea.x > 0 ? unit(n + float3(tilt.x,0,tilt.y)) : unit(float3(tilt.x, 1, tilt.y)) * sign(face.y);
        return {base, dot(n, v) > 0 ? n : face, float3(0.0204f), clamp(roughness, 0.11f, 0.48f), 1,
                waterKind, 0, float3(0)};
    }
    if (d.object.material.x == terrainKind) {
        float h = f.origin.y + p.y;
        float3 w = n * n;
        w *= w;
        w /= max(1e-6f, w.x + w.y + w.z);
        float2 x = float2(t.uv.y, h * 0.125f), z = float2(t.uv.x, h * 0.125f);
        float3 sides = pathTexel(d.albedo, x, footprint).rgb * w.x
                     + pathTexel(d.albedo, z, footprint).rgb * w.z;
        float2 wx = float2(noise2(x * 0.0625f, 15), noise2(x * 0.0625f + float2(5.0f, 9.0f), 15)) - 0.5f;
        float2 wz = float2(noise2(z * 0.0625f, 15), noise2(z * 0.0625f + float2(7.0f, 3.0f), 15)) - 0.5f;
        float2 bedY = float2(t.uv.x + t.uv.y, t.uv.y - t.uv.x) / 128.0f;
        float2 bedX = x * 0.03125f + wx * 0.22f + float2(0.31f, 0.67f);
        float2 bedZ = float2(z.x, -z.y) * 0.03125f + wz * 0.22f + float2(0.73f, 0.23f);
        float3 layers = pathTexel(d.albedo, bedY, footprint / 64).rgb * w.y
                      + pathTexel(d.albedo, bedX, footprint / 32).rgb * w.x
                      + pathTexel(d.albedo, bedZ, footprint / 32).rgb * w.z;
        float deposit = saturate(0.5f + (layers.r - 0.42f) * 3.6f);
        base = (base * w.y + sides * d.object.color.rgb) * biomeTint(h, 1 - n.y, deposit);
        roughness *= mix(0.36f, 1.0f, smoothstep(0.08f, 1.5f, h));
    }
    float3 profile = float3(0);
    float wetness = surfaceWetness(p, f, d.object.material.x);
    if (d.object.material.x == skinKind && f.skin.w > 0.0f && orm.a > 0) {
        profile = makeSkinFilm(float3(f.skin.xy, wetness), orm.b, clamp(roughness, 0.05f, 1.0f), n.y);
        metalness *= 1.0f - saturate(orm.a);
        wetness *= 1.0f - saturate(orm.a);
    }
    float det = t.du.x * t.dv.y - t.du.y * t.dv.x;
    bool cornea = d.object.material.x == eyeKind && d.object.chartOrigin.w > 0.0f && orm.a > 0.0f && abs(det) > 1e-12f;
    if (cornea) {
        float3 du = (t.edge1 * t.dv.y - t.edge2 * t.du.y) * sign(det);
        float3 dv = (t.edge2 * t.du.x - t.edge1 * t.dv.x) * sign(det);
        IrisProjection eye = projectIris(t.uv, d.object.chartOrigin.w, n, v, du, dv, roughness, dot(footprint, footprint));
        profile = eye.profile;
        cornea = dot(profile, profile) > 0.0f;
        if (cornea) {
            float3 pigment = pathTexel(d.albedo, eye.uv, footprint).rgb * d.object.color.rgb;
            base = mix(base, pigment * eye.transmission, saturate(orm.a));
            roughness = mix(roughness, eye.roughness, saturate(orm.a));
            wetness = 0.0f;
        }
    }
    if (mapped && forked) {
        float3 sum = 0;
        float span = 0;
        if (fork.weight < 1) {
            float3 map = pathTexel(d.normals, fork.first.uv, pathSetFootprint(t, fork.first, spread)).rgb * 2 - 1;
            sum += (1 - fork.weight) * pathForkLean(t, fork.first, n, map);
            span += (1 - fork.weight) * length(map);
        }
        if (fork.weight > 0) {
            float3 map = pathTexel(d.normals, fork.second.uv, pathSetFootprint(t, fork.second, spread)).rgb * 2 - 1;
            sum += fork.weight * pathForkLean(t, fork.second, n, map);
            span += fork.weight * length(map);
        }
        roughness = filteredRoughness(roughness, float3(0, 0, span));
        float3 perturbed = dot(sum, sum) == 0 ? n : unit(sum);
        if (dot(perturbed, v) > 0 && dot(perturbed, face) > 0) n = perturbed;
    } else if (mapped && boxed) {
        float3 around = n * spot.axes, sum = 0;
        float span = 0;
        for (uint axis = 0; axis < 3; ++axis) {
            if (spot.weights[axis] <= 0) continue;
            float3 map = pathBoxRead(d.normals, d.box, spot, face, reach, axis).rgb * 2 - 1;
            sum += spot.weights[axis] * boxLean(d.box, spot, around, axis, map);
            span += spot.weights[axis] * length(map);
        }
        roughness = filteredRoughness(roughness, float3(0, 0, span));
        float3 perturbed = unit(spot.axes * sum);
        if (dot(perturbed, v) > 0 && dot(perturbed, face) > 0) n = perturbed;
    } else if (mapped && abs(det) > 1e-12f) {
        float3 map = pathTexel(d.normals, uv, footprint).rgb;
        if (mappedLiquid) map = mix(map,pathTexel(d.normals,other,footprint).rgb,blend);
        map = map * 2 - 1;
        roughness = filteredRoughness(roughness, map);
        float3 dpdu = (t.edge1 * t.dv.y - t.edge2 * t.du.y) / det;
        float3 dpdv = (t.edge2 * t.du.x - t.edge1 * t.dv.x) / det;
        float3 tangent = unit(dpdu - n * dot(n, dpdu));
        float3 bitangent = cross(n, tangent);
        float3 perturbed = unit(tangent * map.x + bitangent * (sign(dot(bitangent, dpdv)) * map.y) + n * map.z);
        if (dot(perturbed, v) > 0 && dot(perturbed, face) > 0) n = perturbed;
    }
    if (d.object.material.x == liquidKind) {
        float3 local = p - d.object.offset.xyz;
        float4 phase = liquidPhase(local, d.object.chartDensity, f.origin.w);
        float thin = d.object.chartOrigin.x > 0 ? 0.0f : 1.0f;
        float4 ripple = liquidResponse(local, n, flow, phase, float4(37,86,176,355)*coneWidth, coneWidth, thin, d.object.chartSize);
        if (dot(ripple.xyz,v) > 0 && dot(ripple.xyz,face) > 0) n = ripple.xyz;
        roughness = mix(max(0.065f,roughness),0.54f,ripple.w);
        return {base, n, float3(0.0204f), roughness, saturate(orm.r), liquidKind, ripple.w, float3(0)};
    }
    if (d.object.material.x == glassKind) {
        return {saturate(base), n, float3(0.04258f), clamp(roughness, 0.057f, 1.0f), 1, glassKind, 0, float3(0)};
    }
    if (d.object.material.x == hairKind) {
        profile = fiberDirection((t.edge2 * t.du.x - t.edge1 * t.dv.x) * sign(det), n);
    }
    wetSurface(base, roughness, metalness, face.y, wetness, d.object.material.x);
    float elevation = p.y+f.effects.x;
    if (f.sea.x > 1 && (d.object.material.x == 0 || d.object.material.x == terrainKind) &&
        elevation < max(4.1f,1.36f*f.sea.y+0.52f)) {
        float4 coat = shoreSample(p.xz,f,shoreline);
        float film = shorelineFilm(coat,elevation);
        base *= 1-0.27f*film*(1-metalness);
        roughness = mix(roughness,min(0.145f,roughness),film);
        float2 xz = p.xz+f.origin.xz;
        float wash = shorelineWash(coat,float3(xz.x,elevation,xz.y),geometric,f.diffuse[3].w);
        base = mix(base,float3(0.65f,0.76f,0.78f),wash);
        roughness = mix(roughness,0.77f,wash);
        metalness *= 1-wash;
    }
    if (f.diffuse[5].w > 0 && (d.object.material.x == 0 || d.object.material.x == terrainKind)) {
        float3 coating = float3(d.object.chartOrigin.w,d.object.chartDensity.w,d.object.chartSize.w);
        float2 localFilm = basinCoat(p,geometric,f,coating,shoreline);
        base *= 1.0f-localFilm.x*(1.0f-0.54f*metalness);
        roughness = mix(roughness,min(roughness,0.13f),localFilm.y);
    }
    rawPBR = float4(base, saturate(graph.rough * orm.g));
    rawMetal = metalness;
    return {base * (1 - metalness), n, mix(float3(cornea ? 0.021f : 0.04f), base, metalness), clamp(roughness, 0.05f, 1.0f),
            saturate(orm.r), d.object.material.x, saturate(orm.a), profile};
}

// Mixture of cosine-weighted diffuse and Heitz GGX visible normals. Both
// strategies evaluate the full BRDF and share the same mixture PDF.
float specularChance(Finish s, float3 v) {
    if (all(s.base == 0)) return 1;
    float grazing = fifth(1 - saturate(dot(v, s.normal)));
    return clamp(mix(max(s.f0.x, max(s.f0.y, s.f0.z)), 1.0f, grazing), 0.12f, 0.93f);
}
float pathSpecularPDF(float alpha, float nv, float nh) {
    float a2 = alpha * alpha;
    float d = (1 - nh * nh) + a2 * nh * nh;
    return 0.5f * a2 / (M_PI_F * d * d * (nv + sqrt(a2 + (1 - a2) * nv * nv)));
}
float pathPDF(Finish s, float3 v, float3 l) {
    float nv = max(0.001f, dot(s.normal, v)), nl = dot(s.normal, l);
    if (nl <= 0) return 0;
    float nh = saturate(dot(s.normal, unit(v + l)));
    float alpha = s.roughness * s.roughness;
    float spec = pathSpecularPDF(alpha, nv, nh);
    if (hasSkinFilm(s)) {
        spec = mix(spec, pathSpecularPDF(skinAlpha(alpha, s.profile), nv, nh), s.profile.x * s.mask);
    }
    return mix(nl / M_PI_F, spec, specularChance(s, v));
}
float3 samplePath(Finish s, float3 v, thread uint &state, thread bool &blurry) {
    float3x3 basis = pathBasis(s.normal);
    float2 disk = pathDisk(state);
    float choice = variate(state), chance = specularChance(s, v);
    // Diffuse, or glossy and rougher than 0.2: what the clamp calls blurry.
    blurry = choice >= chance || s.roughness > 0.2f;
    if (choice >= chance) return basis * float3(disk, sqrt(saturate(1 - dot(disk, disk))));
    float alpha = s.roughness * s.roughness;
    if (hasSkinFilm(s) && choice < chance * s.profile.x * s.mask) alpha = skinAlpha(alpha, s.profile);
    float3 stretch(alpha, alpha, 1);
    float3 vh = unit((transpose(basis) * v) * stretch);
    float3 axis = vh.z < 0.999999f ? unit(float3(-vh.y, vh.x, 0)) : float3(1, 0, 0);
    disk.y = mix(sqrt(saturate(1 - disk.x * disk.x)), disk.y, 0.5f * (1 + vh.z));
    float3 h = disk.x * axis + disk.y * cross(vh, axis) + sqrt(saturate(1 - dot(disk, disk))) * vh;
    h.z = max(0.0f, h.z);
    return reflect(-v, basis * unit(h * stretch));
}

constant bool pathGuided [[function_constant(0)]];
constant bool pathHasVolumesRaw [[function_constant(1)]];
constant bool pathHasVolumes = is_function_constant_defined(pathHasVolumesRaw) ? pathHasVolumesRaw : false;
constant bool pathAdaptiveRaw [[function_constant(2)]];
constant bool pathAdaptive = is_function_constant_defined(pathAdaptiveRaw) ? pathAdaptiveRaw : false;
constant bool pathHasAOVsRaw [[function_constant(3)]];
constant bool pathHasAOVs = is_function_constant_defined(pathHasAOVsRaw) ? pathHasAOVsRaw : false;
constant bool pathHasPrincipledRaw [[function_constant(4)]];
constant bool pathHasPrincipled = is_function_constant_defined(pathHasPrincipledRaw) ? pathHasPrincipledRaw : true;
constant bool pathHasLightLinkingRaw [[function_constant(5)]];
constant bool pathHasLightLinking = is_function_constant_defined(pathHasLightLinkingRaw) ? pathHasLightLinkingRaw : false;

struct PathDirectAOV {
    float3 diffuse;
    float unlitLuma;
    float litLuma;
};
inline float aovLuma(float3 c) { return dot(c, float3(0.2126f, 0.7152f, 0.0722f)); }

float3 directDiffuse(Finish s, float3 v, float3 l, bool leaf, float3 total) {
    if (leaf && s.roughness >= 0.99f && s.normal.y < 0.0f) s.normal = -s.normal;
    float nl = dot(s.normal, l);
    if (nl <= 0.0f) return leaf ? max(float3(0.0f), total) : float3(0.0f);
    float3 h = unit(v + l);
    float3 fresnel = (leaf && s.roughness >= 0.99f) ? float3(0.0f)
        : s.f0 + (1.0f - s.f0) * fifth(1.0f - saturate(dot(v, h)));
    float3 lambert = (1.0f - fresnel) * s.base * (nl / M_PI_F);
    return min(max(float3(0.0f), total), max(float3(0.0f), lambert));
}

inline float3 pathShadowWithVolumes(ray r, instance_acceleration_structure world, device const PathObject *objects,
                                    constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures) {
    float3 pass = pathShadow(r, world, objects);
    if (pathHasVolumes && any(pass > 0.0f)) {
        pass *= volumeTransmittance(r.origin, r.direction, r.min_distance, r.max_distance, volumeBatch, volumeTextures);
    }
    return pass;
}

float3 pathLight(Finish s, float3 p, float3 face, float3 v, float3 l, float distance, bool leaf,
                 instance_acceleration_structure world, device const PathObject *objects,
                 constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures,
                 thread float *visible = nullptr, thread float3 *outPass = nullptr, thread float3 *outBrdf = nullptr) {
    float side = dot(face, l);
    if (!leaf && s.kind < skinKind && (side <= 0 || dot(s.normal, l) <= 0)) return 0;
    float bias = offsetScale(p);
    if (distance <= 2 * bias) return 0;
    float3 brdf = (pathHasAOVs && outBrdf != nullptr) ? direct(s, v, l, leaf) : float3(0.0f);
    if (pathHasAOVs && outBrdf != nullptr) *outBrdf = brdf;
    ray shadow(p + face * copysign(bias, side), l, 0, distance - 2 * bias);
    float3 pass = pathShadowWithVolumes(shadow, world, objects, volumeBatch, volumeTextures);
    if (pathHasAOVs && outPass != nullptr) *outPass = pass;
    if (max(pass.x, max(pass.y, pass.z)) <= 0.0f) return 0;
    if (visible) *visible = max(pass.x, max(pass.y, pass.z));
    return ((pathHasAOVs && outBrdf != nullptr) ? brdf : direct(s, v, l, leaf)) * pass;
}
\(meridianRayLightSource)

struct PathPrincipled {
    float3x3 basis;
    float3 view, face, base;
    bool frontFace, thinWalled, interiorExit;
    float ior, eta;
    float alphaB, aB2, visB;
    float2 anisoA;
    float avB;
    bool useAniso, useMS;
    float3 msScale;
    float alphaC, aC2, visC, coatWeight;
    float alphaS;
    float3 sheenColor;
    float3 specF0, specF90, diffWeight, sssWeight;
    float glassWeight;
    float pSheen, pCoat, pSpec, pGlass, pDiff, pSSS;
    float3 extinction, sssRadius;
    float sssScale;
};
struct PathPrincipledSample {
    uint kind; // 0 = none, 1 = reflect, 2 = transmit, 3 = subsurface
    float3 direction, weight;
    float pdf, alpha;
    bool blurry, entersMedium, exitsMedium;
};
float3 pathSpherical(float cosT, float phi) {
    float r = sqrt(max(0.0f, 1.0f - cosT * cosT));
    return float3(r * cos(phi), r * sin(phi), cosT);
}
float3 pathSampleVNDF(float3x3 basis, float3 v, float alpha, float u1, float u2) {
    float3 vh = unit(float3(alpha * dot(v, basis[0]), alpha * dot(v, basis[1]), max(1e-5f, dot(v, basis[2]))));
    float3 cap = pathSpherical(1.0f - u1 * (1.0f + vh.z), 2.0f * M_PI_F * u2);
    float3 m = cap + vh;
    return basis * unit(float3(alpha * m.x, alpha * m.y, max(0.0f, m.z)));
}
float3 pathSampleVNDFAniso(float3x3 basis, float3 v, float2 a, float u1, float u2) {
    float3 vh = unit(float3(a.x * dot(v, basis[0]), a.y * dot(v, basis[1]), max(1e-5f, dot(v, basis[2]))));
    float3 cap = pathSpherical(1.0f - u1 * (1.0f + vh.z), 2.0f * M_PI_F * u2);
    float3 m = cap + vh;
    return basis * unit(float3(a.x * m.x, a.y * m.y, max(0.0f, m.z)));
}
float pbrMax3(float3 v) { return max(v.x, max(v.y, v.z)); }

PathPrincipled makePathPrincipled(Object o, float3 rawBase, float metalness, float rawRough,
                                  float3 n, float3 face, float3 v, bool frontFace,
                                  float3 mapWeights = float3(1.0f), float3 tangent = float3(0.0f)) {
    PathPrincipled pr;
    uint pbrFlags = uint(o.lights.z);
    float2 anisoPair = unpack_unorm2x16_to_float(o.anisoPacked);
    float anisotropy = anisoPair.x, anisoRot = anisoPair.y;
    pr.useAniso = (pbrFlags & 128u) != 0u && anisotropy > 0.0f;
    pr.useMS = (pbrFlags & 256u) != 0u;
    pr.basis = pr.useAniso ? pbrTangentFrame(n, tangent, anisoRot) : pathBasis(n);
    pr.view = v;
    pr.face = face;
    pr.frontFace = frontFace;
    pr.base = saturate(rawBase);
    float specular = o.pbr0.x;
    pr.ior = o.pbr0.y;
    float coat = o.pbr0.z * mapWeights.x, coatRough = o.pbr0.w;
    float3 specTint = o.pbr1.xyz;
    float sheen = o.pbr1.w * mapWeights.y;
    float3 sheenTint = o.pbr2.xyz;
    float sheenRough = o.pbr2.w;
    float transmission = o.pbr3.x * mapWeights.z, attDist = o.pbr3.y, sss = o.pbr3.z;
    pr.sssScale = o.pbr3.w;
    pr.sssRadius = float3(o.pbr4.w, o.pbr5.x, o.pbr5.y);
    pr.thinWalled = (pbrFlags & 64u) != 0u;
    pr.extinction = pbrExtinction(o.pbr4.xyz, attDist, pr.thinWalled);

    float baseR = max(0.005f, rawRough);
    pr.alphaB = max(0.002f, baseR * baseR);
    pr.aB2 = pr.alphaB * pr.alphaB;
    float nv = max(1e-4f, dot(n, v));
    pr.visB = pbrGGXVis(nv, pr.aB2);
    pr.anisoA = pr.useAniso ? pbrAnisoRoughness(pr.alphaB, anisotropy) : float2(pr.alphaB);
    pr.avB = pr.useAniso ? pbrGGXAnisoLambdaScale(v, pr.basis, pr.anisoA) : sqrt(pr.aB2 + (1.0f - pr.aB2) * nv * nv);

    if (!frontFace && !pr.thinWalled && transmission > 0.0f) {
        pr.interiorExit = true;
        pr.eta = pr.ior;
        pr.msScale = float3(1.0f);
        pr.alphaC = 1.0f; pr.aC2 = 1.0f; pr.visC = 0.0f; pr.coatWeight = 0.0f;
        pr.alphaS = 0.25f; pr.sheenColor = float3(0.0f);
        pr.specF0 = float3(0.0f); pr.specF90 = float3(0.0f);
        pr.diffWeight = float3(0.0f); pr.sssWeight = float3(0.0f);
        pr.glassWeight = 1.0f;
        pr.pSheen = 0; pr.pCoat = 0; pr.pSpec = 0; pr.pGlass = 1; pr.pDiff = 0; pr.pSSS = 0;
        return pr;
    }
    pr.interiorExit = false;
    pr.eta = 1.0f / pr.ior;

    pr.alphaS = pbrSheenAlpha(sheenRough);
    pr.sheenColor = sheenTint * sheen;
    float eSheen = sheen > 0.0f ? pbrSheenAlbedo(nv, pr.alphaS) : 0.0f;
    float sheenAtten = max(0.0f, 1.0f - pbrMax3(pr.sheenColor) * eSheen);

    float coatR = max(0.005f, coatRough);
    pr.alphaC = max(0.002f, coatR * coatR);
    pr.aC2 = pr.alphaC * pr.alphaC;
    pr.visC = pbrGGXVis(nv, pr.aC2);
    pr.coatWeight = sheenAtten * coat;
    float coatFnv = coat > 0.0f ? pbrSchlick(nv, 0.04f) : 0.0f;
    float coatAtten = max(0.0f, 1.0f - coat * coatFnv);

    float belowCoat = sheenAtten * coatAtten;
    float metalW = belowCoat * metalness;
    float dielW = belowCoat * (1.0f - metalness);
    pr.glassWeight = dielW * transmission;
    float opaqueW = dielW * (1.0f - transmission);
    float3 f90D;
    float3 f0D = pbrDielectricF0(pr.ior, specular, specTint, f90D);
    pr.specF0 = pr.base * metalW + f0D * opaqueW;
    pr.specF90 = float3(metalW) + f90D * opaqueW;
    float specSumW = metalW + opaqueW;
    float3 f0Eff = specSumW > 1e-6f ? pr.specF0 / specSumW : float3(0.0f);
    pr.msScale = pr.useMS ? pbrMSCompensation(f0Eff, nv, pr.alphaB) : float3(1.0f);
    float3 fDielNV = pbrSchlick3(nv, f0D, f90D);
    float3 underSpec = (1.0f - fDielNV) * opaqueW;
    pr.sssWeight = underSpec * sss;
    pr.diffWeight = underSpec * (1.0f - sss) * pr.base;

    float eSh = sheen > 0.0f ? max(0.01f, pbrMax3(pr.sheenColor) * eSheen) : 0.0f;
    float eCo = coat > 0.0f ? max(0.01f, pr.coatWeight * coatFnv) : 0.0f;
    float eSp = pbrMax3(pbrSchlick3(nv, pr.specF0, pr.specF90) * pr.msScale);
    float eGl = pr.glassWeight;
    float eDi = pbrMax3(pr.diffWeight);
    float eSS = pbrMax3(pr.sssWeight * pr.base);
    float total = eSh + eCo + eSp + eGl + eDi + eSS;
    if (total > 1e-6f) {
        float inv = 1.0f / total;
        pr.pSheen = eSh * inv; pr.pCoat = eCo * inv; pr.pSpec = eSp * inv;
        pr.pGlass = eGl * inv; pr.pDiff = eDi * inv; pr.pSSS = eSS * inv;
    } else {
        pr.pSheen = 0; pr.pCoat = 0; pr.pSpec = 0; pr.pGlass = 0; pr.pDiff = 0; pr.pSSS = 0;
    }
    return pr;
}

float3 evalPathPrincipled(PathPrincipled pr, float3 l, thread float &pdf) {
    pdf = 0.0f;
    if (pr.interiorExit) return float3(0.0f);
    float nl = dot(pr.basis[2], l);
    if (nl <= 0.0f) {
        if ((pr.thinWalled || pr.sssScale <= 0.0f) && pr.pSSS > 0.0f && dot(pr.face, l) < 0.0f) {
            return pr.sssWeight * pr.base * (-0.5f * nl / M_PI_F);
        }
        return float3(0.0f);
    }
    if (dot(pr.face, l) <= 0.0f) return float3(0.0f);
    float nv = max(1e-4f, dot(pr.basis[2], pr.view));
    float3 sumVL = pr.view + l;
    float len2 = dot(sumVL, sumVL);
    if (len2 <= 1e-12f) return float3(0.0f);
    float3 h = sumVL * rsqrt(len2);
    float nh = saturate(dot(pr.basis[2], h));
    float vh = saturate(dot(pr.view, h));
    float3 factor = float3(0.0f);
    bool thinSSS = (pr.thinWalled || pr.sssScale <= 0.0f) && pr.pSSS > 0.0f;
    if (pr.pDiff > 0.0f || thinSSS) {
        float dPDF = nl / M_PI_F;
        factor += pr.diffWeight * dPDF;
        pdf += pr.pDiff * dPDF;
        if (thinSSS) {
            factor += pr.sssWeight * pr.base * (0.5f * dPDF);
            pdf += pr.pSSS * 0.5f * dPDF;
        }
    }
    if (pr.pSpec > 0.0f || pr.pGlass > 0.0f) {
        float sPDF, sFactor;
        if (pr.useAniso || pr.useMS) {
            float2 ev = pbrGGXAnisoEval(pr.basis, nv, nl, l, h, pr.anisoA, pr.avB);
            sFactor = ev.x;
            sPDF = ev.y;
        } else {
            sPDF = pbrGGXPDF(nh, pr.aB2, pr.visB);
            sFactor = sPDF * pbrGGXG1(nl, pr.aB2);
        }
        if (pr.pSpec > 0.0f) {
            factor += pbrSchlick3(vh, pr.specF0, pr.specF90) * pr.msScale * sFactor;
            pdf += pr.pSpec * sPDF;
        }
        if (pr.pGlass > 0.0f) {
            float fg = pbrFresnelDielectric(vh, pr.eta);
            factor += float3(pr.glassWeight * fg * sFactor);
            pdf += pr.pGlass * fg * sPDF;
        }
    }
    if (pr.pCoat > 0.0f) {
        float cPDF = pbrGGXPDF(nh, pr.aC2, pr.visC);
        float g1 = pbrGGXG1(nl, pr.aC2);
        factor += float3(pr.coatWeight * pbrSchlick(vh, 0.04f) * cPDF * g1);
        pdf += pr.pCoat * cPDF;
    }
    if (pr.pSheen > 0.0f) {
        factor += pr.sheenColor * pbrCharlie(nv, nl, nh, pr.alphaS);
        pdf += pr.pSheen * (0.5f / M_PI_F);
    }
    return factor;
}

PathPrincipledSample makeReflectPrincipled(PathPrincipled pr, float3 dir, bool blurry, float alpha) {
    float3 l = unit(dir);
    if (dot(l, pr.face) <= 0.0f || dot(l, pr.basis[2]) <= 0.0f) return {0u, 0, 0, 0, 0, false, false, false};
    float pdf = 0.0f;
    float3 factor = evalPathPrincipled(pr, l, pdf);
    if (pdf <= 1e-12f || !isfinite(pdf)) return {0u, 0, 0, 0, 0, false, false, false};
    float3 w = factor / pdf;
    if (!all(isfinite(w))) return {0u, 0, 0, 0, 0, false, false, false};
    return {1u, l, w, pdf, alpha, blurry, false, false};
}

PathPrincipledSample samplePathPrincipled(PathPrincipled pr, thread uint &state) {
    float choice = variate(state), u1 = variate(state), u2 = variate(state);
    if (pr.interiorExit) {
        float3 h = pr.useAniso
            ? pathSampleVNDFAniso(pr.basis, pr.view, pr.anisoA, u1, u2)
            : pathSampleVNDF(pr.basis, pr.view, pr.alphaB, u1, u2);
        float vh = saturate(dot(pr.view, h));
        float fg = pbrFresnelDielectric(vh, pr.eta);
        if (variate(state) < fg) {
            float3 l = h * (2.0f * dot(h, pr.view)) - pr.view;
            float nl = dot(pr.basis[2], l);
            if (nl <= 1e-5f || dot(pr.face, l) <= 0.0f) return {0u, 0, 0, 0, 0, false, false, false};
            return {1u, unit(l), float3(pbrGGXG1(nl, pr.aB2)), 0.0f, pr.alphaB, pr.alphaB > 0.04f, false, false};
        }
        float sin2T = pr.eta * pr.eta * max(0.0f, 1.0f - vh * vh);
        float cosT = sqrt(max(0.0f, 1.0f - sin2T));
        float3 l = h * (pr.eta * vh - cosT) - pr.view * pr.eta;
        float absNL = -dot(pr.basis[2], l);
        if (absNL <= 1e-5f || dot(pr.face, l) >= 0.0f) return {0u, 0, 0, 0, 0, false, false, false};
        return {2u, unit(l), float3(pbrGGXG1(absNL, pr.aB2)), 0.0f, pr.alphaB, pr.alphaB > 0.04f, false, true};
    }
    float cursor = pr.pSheen;
    if (choice < cursor) {
        return makeReflectPrincipled(pr, pr.basis * pathSpherical(u1, 2.0f * M_PI_F * u2), true, pr.alphaS);
    }
    cursor += pr.pCoat;
    if (choice < cursor) {
        float3 h = pathSampleVNDF(pr.basis, pr.view, pr.alphaC, u1, u2);
        return makeReflectPrincipled(pr, h * (2.0f * dot(h, pr.view)) - pr.view, pr.alphaC > 0.04f, pr.alphaC);
    }
    cursor += pr.pSpec;
    if (choice < cursor) {
        float3 h = pr.useAniso
            ? pathSampleVNDFAniso(pr.basis, pr.view, pr.anisoA, u1, u2)
            : pathSampleVNDF(pr.basis, pr.view, pr.alphaB, u1, u2);
        return makeReflectPrincipled(pr, h * (2.0f * dot(h, pr.view)) - pr.view, pr.alphaB > 0.04f, pr.alphaB);
    }
    cursor += pr.pGlass;
    if (choice < cursor) {
        float3 h = pr.useAniso
            ? pathSampleVNDFAniso(pr.basis, pr.view, pr.anisoA, u1, u2)
            : pathSampleVNDF(pr.basis, pr.view, pr.alphaB, u1, u2);
        float vh = saturate(dot(pr.view, h));
        float fg = pbrFresnelDielectric(vh, pr.eta);
        if (variate(state) < fg) {
            return makeReflectPrincipled(pr, h * (2.0f * dot(h, pr.view)) - pr.view, pr.alphaB > 0.04f, pr.alphaB);
        }
        if (pr.thinWalled) {
            float3 refl = h * (2.0f * vh) - pr.view;
            float3 l = refl - pr.basis[2] * (2.0f * dot(refl, pr.basis[2]));
            float absNL = -dot(pr.basis[2], l);
            if (absNL <= 1e-5f || dot(pr.face, l) >= 0.0f) return {0u, 0, 0, 0, 0, false, false, false};
            return {2u, unit(l), pr.base * (pr.glassWeight * pbrGGXG1(absNL, pr.aB2) / pr.pGlass),
                    0.0f, pr.alphaB, pr.alphaB > 0.04f, false, false};
        }
        float sin2T = pr.eta * pr.eta * max(0.0f, 1.0f - vh * vh);
        float cosT = sqrt(max(0.0f, 1.0f - sin2T));
        float3 l = h * (pr.eta * vh - cosT) - pr.view * pr.eta;
        float absNL = -dot(pr.basis[2], l);
        if (absNL <= 1e-5f || dot(pr.face, l) >= 0.0f) return {0u, 0, 0, 0, 0, false, false, false};
        return {2u, unit(l), pr.base * (pr.glassWeight * pbrGGXG1(absNL, pr.aB2) / pr.pGlass),
                0.0f, pr.alphaB, pr.alphaB > 0.04f, true, false};
    }
    cursor += pr.pDiff;
    if (choice < cursor) {
        return makeReflectPrincipled(pr, pr.basis * pathSpherical(sqrt(u1), 2.0f * M_PI_F * u2), true, 0.5f);
    }
    if (pr.pSSS > 0.0f) {
        if (pr.thinWalled || pr.sssScale <= 0.0f) {
            if (variate(state) < 0.5f) {
                return makeReflectPrincipled(pr, pr.basis * pathSpherical(sqrt(u1), 2.0f * M_PI_F * u2), true, 0.5f);
            }
            float3 l = pathBasis(-pr.basis[2]) * pathSpherical(sqrt(u1), 2.0f * M_PI_F * u2);
            if (dot(l, pr.face) >= 0.0f) return {0u, 0, 0, 0, 0, false, false, false};
            return {2u, unit(l), pr.sssWeight * pr.base / pr.pSSS, 0.0f, 0.5f, true, false, false};
        }
        float3 l = pathBasis(-pr.basis[2]) * pathSpherical(sqrt(u1), 2.0f * M_PI_F * u2);
        float3 dir = dot(l, -pr.face) > 0.01f ? unit(l) : -pr.face;
        return {3u, dir, pr.sssWeight / pr.pSSS, 0.0f, 0.5f, true, false, false};
    }
    return {0u, 0, 0, 0, 0, false, false, false};
}

float3 evalPathPrincipledDiffuse(PathPrincipled pr, float3 l, float3 total) {
    if (pr.interiorExit) return float3(0.0f);
    float nl = dot(pr.basis[2], l);
    bool thinSSS = (pr.thinWalled || pr.sssScale <= 0.0f) && pr.pSSS > 0.0f;
    if (nl <= 0.0f) {
        if (thinSSS && dot(pr.face, l) < 0.0f) {
            float3 sss = pr.sssWeight * pr.base * (-0.5f * nl / M_PI_F);
            return min(max(float3(0.0f), total), max(float3(0.0f), sss));
        }
        return float3(0.0f);
    }
    if (dot(pr.face, l) <= 0.0f) return float3(0.0f);
    float dPDF = nl / M_PI_F;
    float3 diff = pr.diffWeight * dPDF;
    if (thinSSS) diff += pr.sssWeight * pr.base * (0.5f * dPDF);
    if (pr.pSheen > 0.0f) {
        float3 sumVL = pr.view + l;
        float len2 = dot(sumVL, sumVL);
        if (len2 > 1e-12f) {
            float3 h = sumVL * rsqrt(len2);
            float nv = max(1e-4f, dot(pr.basis[2], pr.view));
            float nh = saturate(dot(pr.basis[2], h));
            diff += pr.sheenColor * pbrCharlie(nv, nl, nh, pr.alphaS);
        }
    }
    return min(max(float3(0.0f), total), max(float3(0.0f), diff));
}

float3 pathDirectPrincipled(PathPrincipled pr, float3 p, bool continuation, bool submerged,
                            constant Frame &f, instance_acceleration_structure world, device const PathObject *objects,
                            constant PathEmitters &lights, device const PathPatch *patches, device const float *densities,
                            texture2d<float> panorama, constant PathEnvironment &env,
                            device const float *envRows, device const float *envCols, device const float *envDensity,
                            constant AreaLights &areaLights,
                            constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures,
                            thread uint &state,
                            uint receiverMask = 0xffffffffu, thread PathDirectAOV *daov = nullptr) {
    float3 sum = float3(0.0f);
    if (pr.interiorExit) return sum;
    float bias = offsetScale(p);
    if (any(f.radiance.rgb > 0.0f)) {
        float3 l = unit(pathBasis(f.sun.xyz) * float3(pathDisk(state) * (f.viewport.w >= 0 ? f.viewport.w : 0.00465f), 1.0f));
        float pdf;
        float3 factor = evalPathPrincipled(pr, l, pdf);
        if (any(factor > 0.0f)) {
            float3 pass = pathShadowWithVolumes(ray(p + pr.face * copysign(bias, dot(pr.face, l)), l, 0.0f, f.sun.w), world, objects, volumeBatch, volumeTextures);
            float3 unlit = f.radiance.rgb * factor;
            float3 lit = unlit * pass;
            sum += lit;
            if (pathHasAOVs && daov != nullptr) {
                daov->unlitLuma += max(0.0f, aovLuma(unlit));
                daov->litLuma += max(0.0f, aovLuma(lit));
                daov->diffuse += f.radiance.rgb * evalPathPrincipledDiffuse(pr, l, factor) * pass;
            }
        }
    }
    for (uint i = 0; i < uint(f.effects.w); ++i) {
        if (pathHasLightLinking && !lightLinked(pointLinkBit(i, areaLights), receiverMask)) continue;
        float4 light = f.lights[i].position;
        float3 delta = light.xyz - p;
        float d2 = dot(delta, delta), fade = 1.0f - saturate(d2 * light.w);
        if (fade <= 0.0f || d2 < 1e-12f) continue;
        float3 l = delta * rsqrt(d2);
        float cone = spotWeight(f.lights[i], l);
        if (cone <= 0.0f) continue;
        float pdf;
        float3 factor = evalPathPrincipled(pr, l, pdf);
        float dist = sqrt(d2);
        if (any(factor > 0.0f) && dist > 2.0f * bias) {
            bool castShadow = (areaLights.counts.z & (1u << i)) != 0u;
            float3 pass = castShadow ? pathShadowWithVolumes(ray(p + pr.face * copysign(bias, dot(pr.face, l)), l, 0.0f, dist - 2.0f * bias), world, objects, volumeBatch, volumeTextures) : float3(1.0f);
            float3 incident = f.lights[i].power.rgb * (cone * fade * fade / max(0.01f, d2));
            float3 unlit = incident * factor;
            float3 lit = unlit * pass;
            sum += lit;
            if (pathHasAOVs && daov != nullptr) {
                daov->unlitLuma += max(0.0f, aovLuma(unlit));
                daov->litLuma += max(0.0f, aovLuma(lit));
                daov->diffuse += incident * evalPathPrincipledDiffuse(pr, l, factor) * pass;
            }
        }
    }
    uint areaCount = min(areaLights.counts.x, 16u);
    for (uint i = 0u; i < areaCount; ++i) {
        if (pathHasLightLinking && !lightLinked(areaLinkBit(i, areaLights), receiverMask)) continue;
        float u1 = variate(state);
        float u2 = variate(state);
        AreaSample sample = sampleAreaCandidate(areaLights.lights[i], p, u1, u2);
        if (!sample.valid) continue;
        float3 l = sample.direction;
        float bpdf = 0.0f;
        float3 factor = evalPathPrincipled(pr, l, bpdf);
        if (!any(factor > 0.0f)) continue;
        float3 pass = float3(1.0f);
        if (sample.castsShadow) {
            float trim = min(sample.distance * 0.1f, max(2.0f * bias, 1e-4f));
            float reach = sample.distance - trim;
            if (reach > bias) {
                pass = pathShadowWithVolumes(ray(p + pr.face * copysign(bias, dot(pr.face, l)), l, 0.0f, reach), world, objects, volumeBatch, volumeTextures);
            }
        }
        float w = (continuation && bpdf > 0.0f) ? powerWeight(sample.pdf, bpdf) : 1.0f;
        float3 incident = sample.emitted * (w / sample.pdf);
        float3 unlit = incident * factor;
        if (pathHasAOVs && daov != nullptr && all(isfinite(unlit))) {
            daov->unlitLuma += max(0.0f, aovLuma(unlit));
        }
        if (max(pass.x, max(pass.y, pass.z)) <= 0.0f) continue;
        float3 contrib = unlit * pass;
        if (all(isfinite(contrib))) {
            sum += contrib;
            if (pathHasAOVs && daov != nullptr) {
                daov->litLuma += max(0.0f, aovLuma(contrib));
                daov->diffuse += incident * evalPathPrincipledDiffuse(pr, l, factor) * pass;
            }
        }
    }
    if (lights.total > 0.0f) {
        float target = variate(state) * lights.total;
        uint lo = 0, hi = lights.count - 1;
        while (lo < hi) {
            uint mid = (lo + hi) >> 1;
            if (patches[mid].cumulative > target) hi = mid; else lo = mid + 1;
        }
        PathPatch patch = patches[lo];
        device const PathObject &d = objects[patch.draw];
        float u = sqrt(variate(state));
        float2 bary = float2(u * variate(state), 0.0f);
        bary.y = u - bary.x;
        uint n = d.lightDivisions;
        if (n > 1u) {
            uint sq = patch.cell >> 1;
            bary = (float2(sq % n, sq / n) + ((patch.cell & 1u) == 0u ? bary : 1.0f - bary)) / float(n);
        }
        if (passesCutout(d, patch.triangle, bary)) {
            PathTriangle t = pathTriangle(d, patch.triangle, bary);
            float3 emitted = pathEmission(d, t, bary);
            float3 delta = t.start + bary.x * t.edge1 + bary.y * t.edge2 - p;
            float d2 = dot(delta, delta);
            if (any(emitted > 0.0f) && d2 >= 1e-12f) {
                float3 l = delta * rsqrt(d2);
                float3 av = cross(t.edge1, t.edge2);
                float lpdf = emitterPDF(d, densities, lights.total, patch.triangle, bary, av, l, d2);
                float bpdf;
                float3 factor = evalPathPrincipled(pr, l, bpdf);
                float dist = sqrt(d2), cosine = abs(dot(av, l)) / max(1e-30f, length(av));
                float reach = dist - min(0.5f * dist, 4.0f * offsetScale(p + delta) / max(1e-4f, cosine));
                if (lpdf > 0.0f && any(factor > 0.0f) && reach > 2.0f * bias) {
                    float3 pass = pathShadowWithVolumes(ray(p + pr.face * copysign(bias, dot(pr.face, l)), l, 0.0f, reach - 2.0f * bias), world, objects, volumeBatch, volumeTextures);
                    float w = continuation && bpdf > 0.0f ? powerWeight(lpdf, bpdf) : 1.0f;
                    float3 incident = emitted * (w / lpdf);
                    float3 unlit = incident * factor;
                    float3 lit = unlit * pass;
                    sum += lit;
                    if (pathHasAOVs && daov != nullptr) {
                        daov->unlitLuma += max(0.0f, aovLuma(unlit));
                        daov->litLuma += max(0.0f, aovLuma(lit));
                        daov->diffuse += incident * evalPathPrincipledDiffuse(pr, l, factor) * pass;
                    }
                }
            }
        }
    }
    if (env.width > 0u && !submerged) {
        float lpdf = 0.0f;
        float3 l = sampleEnvironment(f, env, envRows, envCols, envDensity, state, lpdf);
        if (lpdf > 0.0f) {
            float bpdf;
            float3 factor = evalPathPrincipled(pr, l, bpdf);
            if (any(factor > 0.0f)) {
                float3 pass = pathShadowWithVolumes(ray(p + pr.face * copysign(bias, dot(pr.face, l)), l, 0.0f, f.sun.w), world, objects, volumeBatch, volumeTextures);
                float w = continuation && bpdf > 0.0f ? powerWeight(lpdf, bpdf) : 1.0f;
                float3 incident = probeRadiance(l, f, panorama, 0.0f) * (w / lpdf);
                float3 unlit = incident * factor;
                float3 lit = unlit * pass;
                sum += lit;
                if (pathHasAOVs && daov != nullptr) {
                    daov->unlitLuma += max(0.0f, aovLuma(unlit));
                    daov->litLuma += max(0.0f, aovLuma(lit));
                    daov->diffuse += incident * evalPathPrincipledDiffuse(pr, l, factor) * pass;
                }
            }
        }
    }
    return sum;
}

float3 pathDirectLambert(float3 p, float3 face, float3 n, bool submerged,
                         constant Frame &f, instance_acceleration_structure world, device const PathObject *objects,
                         constant PathEmitters &lights, device const PathPatch *patches, device const float *densities,
                         texture2d<float> panorama, constant PathEnvironment &env,
                         device const float *envRows, device const float *envCols, device const float *envDensity,
                         constant AreaLights &areaLights,
                         constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures,
                         thread uint &state, uint receiverMask = 0xffffffffu) {
    Object matte;
    matte.lights = float4(0, 0, 1, 1);
    matte.pbr0 = float4(0, 1.5f, 0, 0.03f);
    matte.pbr1 = float4(1, 1, 1, 0);
    matte.pbr2 = float4(1, 1, 1, 0.5f);
    matte.pbr3 = float4(0, 0, 0, 0);
    matte.pbr4 = float4(1, 1, 1, 1);
    matte.pbr5 = packed_float2(0.2f, 0.1f);
    matte.anisoPacked = 0u;
    matte.lightMask = receiverMask;
    PathPrincipled pr = makePathPrincipled(matte, float3(1.0f), 0.0f, 1.0f, n, face, n, true);
    return pathDirectPrincipled(pr, p, true, submerged, f, world, objects, lights, patches, densities,
                                panorama, env, envRows, envCols, envDensity, areaLights, volumeBatch, volumeTextures, state, receiverMask);
}

bool pathRandomWalk(uint inst, float3 start, float3 dir, float3 base, float3 radius, float scale,
                    instance_acceleration_structure world, device const PathObject *objects,
                    thread uint &state, thread float3 &exitPos, thread float3 &exitFace,
                    thread float3 &exitNormal, thread float3 &walkOut) {
    float3 mfp = max(float3(1e-4f), radius * scale);
    float3 sigmaT = 1.0f / mfp;
    float3 albedo = pbrSubsurfaceAlbedo(base);
    float3 pos = start;
    float3 walk = float3(1.0f);
    for (uint step = 0; step < 24u; ++step) {
        float sumW = walk.x + walk.y + walk.z;
        if (sumW <= 1e-6f || !isfinite(sumW)) return false;
        float3 chW = walk / sumW;
        float pick = variate(state);
        float sigma = pick < chW.x ? sigmaT.x : (pick < chW.x + chW.y ? sigmaT.y : sigmaT.z);
        float dist = -log(max(1e-6f, 1.0f - variate(state))) / sigma;
        PathHit hit = pathQuery(ray(pos, dir, 0.0f, dist), world, objects, false);
        if (hit.distance >= 0.0f) {
            if (hit.instance != inst) return false;
            float3 trans = exp(-sigmaT * hit.distance);
            float pdf = max(1e-12f, dot(chW, trans));
            walk *= trans / pdf;
            if (!all(isfinite(walk))) return false;
            exitPos = pos + dir * hit.distance;
            PathTriangle t = pathTriangle(objects[hit.instance], hit.triangle, hit.bary);
            float3 ef = unit(cross(t.edge1, t.edge2));
            if (dot(ef, dir) < 0.0f) ef = -ef;
            float3 en = dot(t.normal, dir) < 0.0f ? -t.normal : t.normal;
            if (dot(en, ef) <= 0.0f) en = ef;
            exitFace = ef;
            exitNormal = en;
            walkOut = walk;
            return true;
        }
        float3 trans = exp(-sigmaT * dist);
        float3 st = sigmaT * trans;
        float pdf = max(1e-12f, dot(chW, st));
        walk *= albedo * st / pdf;
        if (!all(isfinite(walk))) return false;
        pos += dir * dist;
        if (step >= 6u) {
            float survive = clamp(pbrMax3(walk), 0.05f, 0.95f);
            if (variate(state) >= survive) return false;
            walk /= survive;
        }
        dir = pathSpherical(1.0f - 2.0f * variate(state), 2.0f * M_PI_F * variate(state));
    }
    return false;
}
struct SeaMedium { float3 extinction, tint; };
struct PathFirstHit {
    uint2 geometry;
    float4 material;
};
struct PathAdaptiveParams {
    float threshold;
    uint minSamples;
    uint width;
    uint pad;
};
struct PathAdaptiveState {
    float mean;
    float m2;
    uint count;
    uint converged;
};
struct PathAOVParams {
    uint mask;
    uint width;
    uint stride;
    float aoRadius;
    int posOffset;
    int uvOffset;
    int aoOffset;
    int mistOffset;
    int shadowOffset;
    int diffOffset;
    int specOffset;
    int indOffset;
    int emitOffset;
    int pad0;
    int pad1;
    int pad2;
};
struct PathAOVSample {
    float3 position;
    float2 uv;
    float ao;
    float mist;
    float shadow;
    float3 diffuse;
    float3 specular;
    float3 indirect;
    float3 emission;
    bool hitPrimary;
};
inline bool adaptiveConverged(float mean, float m2, uint count, float threshold, uint minSamples) {
    uint floorCount = max(2u, minSamples);
    if (count < floorCount) return false;
    if (count != floorCount && (count & 3u) != 0u) return false;
    float variance = max(0.0f, m2) / float(count - 1u);
    float stdErr = sqrt(variance / float(count));
    float scale = max(mean, 0.01f);
    return (stdErr / scale) <= threshold;
}
inline float traceAOSample(float3 p, float3 face, float3 n, float radius, uint aoSeed,
                           instance_acceleration_structure world, device const PathObject *objects) {
    uint s = aoSeed;
    float u1 = variate(s);
    float u2 = variate(s);
    float3x3 basis = pathBasis(n);
    float3 dir = basis * pathSpherical(sqrt(u1), 2.0f * M_PI_F * u2);
    if (dot(dir, face) <= 0.0f) dir = face;
    float bias = max(1e-4f, offsetScale(p));
    return pathQuery(ray(p + face * bias, unit(dir), 0.0f, radius), world, objects, true).distance < 0.0f ? 1.0f : 0.0f;
}
inline void blendAOV1(device float *buf, uint base, int off, float value, uint prevCount, uint newCount) {
    if (off < 0) return;
    uint idx = base + uint(off);
    float total = prevCount > 0u ? (buf[idx] * float(prevCount) + value) : value;
    buf[idx] = total / float(newCount);
}
inline void blendAOV3(device float *buf, uint base, int off, float3 value, uint prevCount, uint newCount) {
    if (off < 0) return;
    uint idx = base + uint(off);
    float3 prev = prevCount > 0u ? float3(buf[idx], buf[idx + 1u], buf[idx + 2u]) * float(prevCount) : float3(0.0f);
    float3 avg = (prev + value) / float(newCount);
    buf[idx] = avg.x; buf[idx + 1u] = avg.y; buf[idx + 2u] = avg.z;
}

// Keep `tracePath` out-of-line so Apple GPU codegen on macOS 27 (AGXMetalG17X)
// isolates `pathIntegrate`'s running `sum` accumulator from the path tracer's
// register frame (inlining with principled direct-lighting shadow queries
// intermittently zeroed a single RGB channel across a 32-lane SIMDgroup).
__attribute__((noinline))
float3 tracePath(float3 origin, float3 direction, constant Frame &f, uint bounces, instance_acceleration_structure world,
                 device const PathObject *objects, uint count, thread uint &state,
                 bool firstSample, thread PathFirstHit &guide, texture2d<float> panorama,
                 texture2d<float> shoreline, constant SeaMedium &seaMedium,
                 constant PathEmitters &lights, device const PathPatch *patches, device const float *densities,
                 constant PathEnvironment &environment, device const float *environmentRows,
                 device const float *environmentColumns, device const float *environmentDensity,
                 constant AreaLights &areaLights, float cap,
                 constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures,
                 uint aovMask, float aoRadius, uint aoSeed, thread PathAOVSample &aov) {
    if (f.optics.z > 0) {
        float2 iris = pathDisk(state) * f.optics.z;
        origin = f.right.xyz * iris.x + f.up.xyz * iris.y;
        direction = unit(direction / dot(direction, f.forward.xyz) - origin / f.optics.y);
    }
    float cosView = dot(direction, f.forward.xyz);
    ray r(origin, direction, f.forward.w / cosView, f.sun.w / cosView);
    float3 result = 0, throughput = 1;
    // With a cap set, `sharp` is what the sample held once its first blurry
    // bounce had found a surface or the sky. Only what comes later is capped.
    float3 sharp = 0;
    bool pending = false, blurred = false;
    float total = lights.total;
    float cone = 2 * f.up.w * f.viewport.y, width = 0, previousPDF = 0;
    if (parallelView(f)) { width = cone; cone = 0; }
    bool submerged = f.effects.x < 0 && f.effects.z > 0;
    bool inSea = submerged && f.sea.x > 1;
    const float3 defaultMedium(0.015f,0.09f,0.11f);
    float3 medium = defaultMedium;
    float3 localExtinction = float3(0.92f,0.34f,0.24f);
    if (inSea) {
        float3 diffuseSky = f.probeGain.w >= 0 ? probeDiffuse(float3(0,1,0),f) : float3(0.32f,0.42f,0.63f);
        medium = seaMedium.tint * diffuseSky * 0.5f;
    }
    uint plates = 0, passthroughs = 0;
    uint lastReceiverMask = 0xffffffffu;
    bool inGlass = false;
    float3 glassSigma = float3(0.0f);
    float traveled = 0, foamBed = -1;
    for (uint bounce = 0; bounce <= bounces;) {
        PathHit hit = pathQuery(r, world, objects, false);
        float3 start = r.origin + traveled*r.direction;
        if (areaLights.counts.x > 0u) {
            float areaT = 0.0f;
            float3 areaEmit = float3(0.0f);
            float maxT = hit.distance < 0 ? r.max_distance : hit.distance;
            if (intersectAreaLights(r.origin, r.direction, r.min_distance, maxT, bounce == 0u, previousPDF,
                                    areaLights, areaT, areaEmit, lastReceiverMask)) {
                if (!inGlass && !submerged && f.radiance.w > 0.0f) {
                    float seg = areaT - traveled;
                    float3 ap = r.origin + areaT * r.direction;
                    float h = max(0.0f, f.origin.y + 0.5f * (start.y + ap.y));
                    float tr = exp(-f.radiance.w * seg * exp(-h * 0.0048f));
                    float mu = saturate(dot(r.direction, f.sun.xyz));
                    float3 haze = f.probeGain.w >= 0 ? probeSky(r.direction, f, panorama, 5.0f)
                                                     : skylight(r.direction, mu, smoothstep(0.0f, 0.40f, f.sun.y));
                    areaEmit = haze * (1.0f - tr) + areaEmit * tr;
                }
                if (pathHasVolumes && !inGlass && !submerged) {
                    float tMin = max(r.min_distance, traveled);
                    if (areaT > tMin) {
                        float4 vol = integrateVolumes(r.origin, r.direction, tMin, areaT, variate(state), f, volumeBatch, volumeTextures);
                        result += throughput * vol.rgb;
                        throughput *= vol.a;
                    }
                }
                float3 emitContrib = throughput * areaEmit;
                result += emitContrib;
                if (pathHasAOVs && bounce == 0u && plates == 0u && !aov.hitPrimary) {
                    aov.emission += emitContrib;
                    aov.hitPrimary = true;
                }
                if (pending) { sharp = result; blurred = true; }
                break;
            }
        }
        float segment = hit.distance-traveled;
        if (pathHasVolumes && !inGlass && !submerged) {
            float segEnd = hit.distance < 0 ? r.max_distance : hit.distance;
            float4 vol = integrateVolumes(r.origin, r.direction, max(r.min_distance, traveled), segEnd, variate(state), f, volumeBatch, volumeTextures);
            result += throughput * vol.rgb;
            throughput *= vol.a;
        }
        if (bounce == 0 && !submerged) {
            result += throughput * scatteredLight(start, r.direction, hit.distance < 0 ? 1e20f : segment, f);
        }
        if (hit.distance < 0) {
            float mu = saturate(dot(r.direction, f.sun.xyz));
            // The disk is sampled explicitly at each vertex. Only primary rays
            // see it in the background; secondary rays see the sky and halo.
            float3 skyColor = bounce > 0 && mu > 0.99994f ?
                skylight(r.direction, mu, smoothstep(0.0f, 0.40f, f.sun.y)) + 0.14f * f.radiance.rgb :
                atmosphere(r.direction, f);
            if (f.probeGain.w >= 0) skyColor = bounce == 0 ? skyBackground(r.direction, f, panorama)
                                                          : probeRadiance(r.direction, f, panorama, 0);
            // Explicit sampling at the previous vertex could have chosen this direction.
            if (environment.width > 0 && bounce > 0 && previousPDF > 0 && !submerged) {
                skyColor *= powerWeight(previousPDF, environmentPDF(r.direction, f, environment, environmentDensity));
            }
            result += throughput * (submerged ? medium : skyColor);
            if (pending) { sharp = result; blurred = true; }
            break;
        }
        float3 p = r.origin + hit.distance * r.direction, v = -r.direction;
        device const PathObject &d = objects[hit.instance];
        PathTriangle t = pathTriangle(d, hit.triangle, hit.bary);
        float3 areaVector = cross(t.edge1, t.edge2);
        float3 face = unit(areaVector);
        if (dot(face, v) < 0) face = -face;
        if (inGlass) {
            if (any(glassSigma > 0.0f)) throughput *= exp(-segment * glassSigma);
        } else if (submerged) {
            float3 extinction = inSea ? seaMedium.extinction : localExtinction;
            float3 transmission = exp(-segment * extinction);
            result += throughput * (1 - transmission) * medium;
            throughput *= transmission;
        } else if (f.radiance.w > 0) {
            float h = max(0.0f, f.origin.y + 0.5f * (start.y + p.y));
            float transmission = exp(-f.radiance.w * segment * exp(-h * 0.0048f));
            float mu = saturate(dot(r.direction, f.sun.xyz));
            float3 haze = f.probeGain.w >= 0 ? probeSky(r.direction, f, panorama, 5.0f)
                                              : skylight(r.direction, mu, smoothstep(0.0f, 0.40f, f.sun.y));
            if (f.diffuse[0].w > 0 && transmission < 0.92f) {
                haze = mix(haze, skyBackground(r.direction, f, panorama), smoothstep(0.08f, 0.86f, 1 - transmission));
            }
            result += throughput * (1 - transmission) * haze;
            throughput *= transmission;
        }
        uint pbrFlags = uint(d.object.lights.z);
        if ((pbrFlags & 32u) != 0u) {
            float op = d.object.lights.w;
            if ((pbrFlags & 4096u) != 0u) op *= saturate(d.opacityMap.sample(tiled, t.uv, level(0)).r);
            if (op < 1.0f && variate(state) >= op) {
                if (++passthroughs > 32u) break;
                width += cone * segment;
                traveled = hit.distance;
                r.min_distance = nextafter(max(hit.distance, r.min_distance), INFINITY);
                if (r.min_distance >= r.max_distance) break;
                continue;
            }
        }
        float weight = 1;
        float3 emitted = d.object.emission.rgb;
        if (any(emitted > 0)) {
            // A camera ray filters the map over its footprint; a scattered ray
            // reads it as explicit sampling does.
            float2 spread = float2(0);
            float reach = 0;
            if (bounce == 0 && previousPDF == 0) {
                reach = (width + cone * segment) / sqrt(max(0.04f, dot(face, v)));
                spread = float2(length(t.edge2 * t.du.x - t.edge1 * t.dv.x), length(t.edge2 * t.du.y - t.edge1 * t.dv.y))
                    * ((width + cone * segment) / max(1e-12f, length(areaVector) * sqrt(max(0.04f, dot(face, v)))));
            }
            emitted = pathEmission(d, t, hit.bary, spread, reach);
            if (previousPDF > 0 && total > 0) {
                float pdf = emitterPDF(d, densities, total, hit.triangle, hit.bary, areaVector, r.direction,
                                       hit.distance * hit.distance);
                weight = powerWeight(previousPDF, pdf);
            }
        }
        float3 emitContrib = throughput * (weight * emitted);
        result += emitContrib;
        if (pathHasAOVs && bounce == 0u && plates == 0u && !aov.hitPrimary) {
            aov.emission += emitContrib;
        }
        if (pending && d.object.material.x != whitewaterKind) { sharp = result; blurred = true; pending = false; }
        width += cone * segment;
        uint receiverMask = d.object.lightMask;
        if (d.object.material.x == whitewaterKind) {
            float3 N = dot(t.normal,v) >= 0 ? t.normal : -t.normal;
            float3 R = reflect(-v,N);
            float day = smoothstep(0.0f,0.40f,f.sun.y);
            float3 ambient = f.probeGain.w >= 0 ? probeDiffuse(unit(N+float3(0,1.35f,0)),f)
                                                : float3(0.32f,0.42f,0.63f)*(0.18f+0.82f*day);
            float3 env = f.probeGain.w >= 0 ? probeSky(R,f,panorama,2.6f) : skylight(R,saturate(dot(R,f.sun.xyz)),day);
            ray shadow(p,f.sun.xyz,offsetScale(p),f.sun.w);
            float3 key = pathQuery(shadow,world,objects,true).distance < 0 ? f.radiance.xyz : float3(0);
            float3 localLight = 0;
            for (uint i = 0; i < uint(f.effects.w); ++i) {
                if (pathHasLightLinking && !lightLinked(pointLinkBit(i, areaLights), receiverMask)) continue;
                float3 delta = f.lights[i].position.xyz-p;
                float d2 = dot(delta,delta), fade = 1-saturate(d2*f.lights[i].position.w);
                localLight += f.lights[i].power.xyz*(fade*fade*spotWeight(f.lights[i],unit(delta))/max(0.12f,d2));
            }
            float3 worldP = p + float3(f.origin.x,f.effects.x,f.origin.z);
            float4 layer = whitewaterResponse(worldP,N,t.uv,d.object.color.xyz,d.object.emission.w,v,f.sun.xyz,
                                              key,ambient,env,localLight,f.diffuse[3].w,width);
            if (bounce == 0 && f.sea.x > 1 && f.effects.x > 0) {
                // A single continuation finds the first solid or sea behind
                // all the foam, excluding other sheets and transparent panes.
                if (foamBed < 0) {
                    ray through = r;
                    through.min_distance = hit.distance;
                    float back = pathQuery(through,world,objects,false,4u).distance;
                    foamBed = back < 0 ? INFINITY : back;
                }
                float z = dot(p,f.forward.xyz);
                float behind = z + (foamBed-hit.distance)*dot(r.direction,f.forward.xyz);
                layer.a *= whitewaterContact(behind,z,2*f.up.w*f.viewport.y*cameraW(z,f));
            }
            result += throughput*layer.rgb*layer.a;
            throughput *= 1-layer.a;
            if (max(throughput.x,max(throughput.y,throughput.z)) < 0.0001f) break;
            // A straight-through ray must keep its original line. A
            // normal ray bias would jump over fine, closely spaced foam.
            traveled = hit.distance;
            r.min_distance = nextafter(max(hit.distance,r.min_distance), INFINITY);
            if (r.min_distance >= r.max_distance) break;
            continue;
        }
        traveled = 0;
        foamBed = -1;
        float4 rawPBR;
        float rawMetal;
        Finish s = pathMaterial(d, t, hit, p, face, v, width, f, shoreline, rawPBR, rawMetal);
        bool leaf = d.object.material.x == foliageKind;
        bool water = d.object.material.x == waterKind || d.object.material.x == liquidKind;
        bool pane = d.object.material.x == glassKind;
        bool usePrincipled = pathHasPrincipled && (pbrFlags & 415u) != 0u && !water && !pane;
        bool recordPrimary = pathHasAOVs && bounce == 0u && plates == 0u && !aov.hitPrimary;
        if (recordPrimary) {
            aov.hitPrimary = true;
            if (firstSample && (aovMask & 1u) != 0u) aov.position = p;
            if (firstSample && (aovMask & 2u) != 0u) aov.uv = t.uv;
            if ((aovMask & 4u) != 0u) aov.ao = traceAOSample(p, face, s.normal, aoRadius, aoSeed, world, objects);
            if ((aovMask & 8u) != 0u) {
                aov.mist = f.radiance.w > 0.0f
                    ? saturate(1.0f - exp(-f.radiance.w * hit.distance))
                    : saturate((dot(p, f.forward.xyz) - f.forward.w) / max(1e-4f, f.sun.w - f.forward.w));
            }
        }
        bool recDirect = recordPrimary && (aovMask & (16u | 32u | 64u | 128u)) != 0u;
        if (pathGuided && firstSample && bounce == 0 && plates == 0 && !any(d.object.emission.rgb > 0)) {
            // The center sample is identical across all batch sizes. Reserve
            // zero depth for the sky and self-lit surfaces; never diffuse those.
            float3 n = float3(dot(s.normal, f.right.xyz), dot(s.normal, f.up.xyz), dot(s.normal, f.forward.xyz));
            char4 packedNormal = char4(char3(round(n * 127)), char(0));
            guide.geometry = uint2(as_type<uint>(packedNormal), as_type<uint>(dot(p,f.forward.xyz)));
            float3 albedo = clamp(s.base + s.f0, 0.04f, 1.0f);
            float diffuse = max(s.base.x, max(s.base.y, s.base.z));
            float support = max(smoothstep(0.08f, 0.65f, s.roughness), smoothstep(0.02f, 0.20f, diffuse));
            guide.material = float4(albedo, water ? 0.25f : support);
        }
        float3 waterTint = s.base;
        bool coastal = s.kind == waterKind && f.sea.x > 1;
        bool volume = s.kind == liquidKind;
        float3 sky = float3(0);
        if (coastal) {
            sky = f.probeGain.w >= 0 ? probeDiffuse(float3(0,1,0), f) : float3(0.32f,0.42f,0.63f);
            result += throughput * s.base * sky;
        } else if (volume) {
            sky = f.probeGain.w >= 0 ? probeDiffuse(s.normal,f) : float3(0.23f,0.32f,0.46f);
            sky *= s.occlusion;
            s.base = float3(0.61f,0.76f,0.81f) * s.mask;
            result += throughput * s.base * sky;
        } else if (water || pane) s.base = 0;
        if (usePrincipled) {
            float det = d.object.scale.x * d.object.scale.y * d.object.scale.z;
            bool frontFace = (dot(areaVector, v) >= 0.0f) == (det >= 0.0f);
            float3 pbrMapWeights = float3(1.0f);
            if ((pbrFlags & 3584u) != 0u) {
                float triArea = length(areaVector);
                float sp = width / max(1e-12f, triArea * sqrt(max(0.04f, dot(face, v))));
                float2 fp = float2(length(t.edge2 * t.du.x - t.edge1 * t.dv.x),
                                   length(t.edge2 * t.du.y - t.edge1 * t.dv.y)) * sp;
                if ((pbrFlags & 512u) != 0u) pbrMapWeights.x = saturate(pathTexel(d.clearcoatMap, t.uv, fp).r);
                if ((pbrFlags & 1024u) != 0u) pbrMapWeights.y = saturate(pathTexel(d.sheenMap, t.uv, fp).r);
                if ((pbrFlags & 2048u) != 0u) pbrMapWeights.z = saturate(pathTexel(d.transmissionMap, t.uv, fp).r);
            }
            float3 pbrTangent = float3(0.0f);
            if ((pbrFlags & 128u) != 0u) {
                float uvDet = t.du.x * t.dv.y - t.du.y * t.dv.x;
                if (abs(uvDet) > 1e-12f) pbrTangent = (t.edge1 * t.dv.y - t.edge2 * t.du.y) / uvDet;
            }
            PathPrincipled pr = makePathPrincipled(d.object, rawPBR.rgb, rawMetal, rawPBR.a, s.normal, face, v, frontFace,
                                                   pbrMapWeights, pbrTangent);
            bool closes = bounce == bounces && (total > 0 || environment.width > 0 || areaLights.counts.x > 0u);
            PathDirectAOV daov = {float3(0.0f), 0.0f, 0.0f};
            float3 directCol = pathDirectPrincipled(pr, p, bounce < bounces || closes, submerged, f, world, objects,
                                                    lights, patches, densities, panorama, environment,
                                                    environmentRows, environmentColumns, environmentDensity, areaLights,
                                                    volumeBatch, volumeTextures, state,
                                                    receiverMask, recDirect ? &daov : nullptr);
            result += throughput * directCol;
            if (recDirect) {
                aov.diffuse += throughput * daov.diffuse;
                aov.specular += throughput * max(float3(0.0f), directCol - daov.diffuse);
                aov.shadow = daov.unlitLuma > 1e-6f ? saturate(daov.litLuma / daov.unlitLuma) : 1.0f;
            }
            if (closes) {
                PathPrincipledSample gs = samplePathPrincipled(pr, state);
                if (gs.kind == 1u && gs.pdf > 0.0f) {
                    result += throughput * gs.weight * s.occlusion
                        * gatherLight(p + face * offsetScale(p), gs.direction, gs.pdf, submerged, f, world, objects,
                                      lights, patches, densities, panorama, environment, environmentDensity, areaLights,
                                      volumeBatch, volumeTextures, receiverMask);
                }
            }
            if (bounce == bounces) break;
            PathPrincipledSample ev = samplePathPrincipled(pr, state);
            float3 nextOrigin = p;
            float3 nextDir = r.direction;
            if (ev.kind == 0u) {
                throughput = float3(0.0f);
            } else if (ev.kind == 1u) {
                nextDir = ev.direction;
                throughput *= ev.weight * (pr.interiorExit ? 1.0f : s.occlusion);
                previousPDF = ev.pdf;
                if (cap > 0.0f && !blurred && ev.blurry) pending = true;
                cone = max(cone, 0.08f * ev.alpha);
                nextOrigin = p + face * offsetScale(p);
            } else if (ev.kind == 2u) {
                nextDir = ev.direction;
                throughput *= ev.weight * (ev.exitsMedium ? 1.0f : s.occlusion);
                previousPDF = 0.0f;
                if (cap > 0.0f && !blurred && ev.blurry) pending = true;
                cone = max(cone, 0.08f * ev.alpha);
                if (ev.entersMedium) {
                    inGlass = true;
                    glassSigma = pr.extinction;
                } else if (ev.exitsMedium) {
                    inGlass = false;
                    glassSigma = float3(0.0f);
                }
                nextOrigin = p - face * offsetScale(p);
            } else {
                throughput *= ev.weight * s.occlusion;
                float3 exitPos, exitFace, exitNormal, walkW;
                if (pathRandomWalk(hit.instance, p - face * offsetScale(p), ev.direction, pr.base,
                                   pr.sssRadius, pr.sssScale, world, objects, state,
                                   exitPos, exitFace, exitNormal, walkW)) {
                    throughput *= walkW;
                    result += throughput * pathDirectLambert(exitPos, exitFace, exitNormal, submerged, f, world, objects,
                                                             lights, patches, densities, panorama, environment,
                                                             environmentRows, environmentColumns, environmentDensity, areaLights,
                                                             volumeBatch, volumeTextures, state,
                                                             receiverMask);
                    float u1 = variate(state), u2 = variate(state);
                    nextDir = pathBasis(exitNormal) * pathSpherical(sqrt(u1), 2.0f * M_PI_F * u2);
                    float nl = dot(exitNormal, nextDir);
                    if (nl <= 1e-5f || dot(exitFace, nextDir) <= 0.0f) {
                        throughput = float3(0.0f);
                    } else {
                        previousPDF = nl / M_PI_F;
                        if (cap > 0.0f && !blurred) pending = true;
                        cone = max(cone, 0.04f);
                        nextOrigin = exitPos + exitFace * offsetScale(exitPos);
                    }
                } else {
                    throughput = float3(0.0f);
                }
            }
            float peak = pbrMax3(throughput);
            if (peak <= 0.0f || !isfinite(peak)) break;
            if (bounce >= 2u) {
                float survival = clamp(peak, 0.05f, 0.95f);
                if (variate(state) >= survival) break;
                throughput /= survival;
            }
            r = ray(nextOrigin, unit(nextDir), 0.0f, f.sun.w);
            lastReceiverMask = receiverMask;
            ++bounce;
            continue;
        }
        float sunVisible = 0;
        PathDirectAOV daov = {float3(0.0f), 0.0f, 0.0f};
        float3 directCol = float3(0.0f);
        if (any(f.radiance.rgb > 0)) {
            float3 light = unit(pathBasis(f.sun.xyz) * float3(pathDisk(state) * (f.viewport.w >= 0 ? f.viewport.w : 0.00465f), 1));
            if (recDirect) {
                float3 pass = 0, brdf = 0;
                float3 resp = pathLight(s, p, face, v, light, f.sun.w, leaf, world, objects, volumeBatch, volumeTextures, &sunVisible, &pass, &brdf);
                float3 unlit = f.radiance.rgb * brdf;
                float3 lit = f.radiance.rgb * resp;
                directCol += lit;
                daov.unlitLuma += max(0.0f, aovLuma(unlit));
                daov.litLuma += max(0.0f, aovLuma(lit));
                daov.diffuse += f.radiance.rgb * directDiffuse(s, v, light, leaf, brdf) * pass;
            } else {
                directCol += f.radiance.rgb * pathLight(s, p, face, v, light, f.sun.w, leaf, world, objects, volumeBatch, volumeTextures, &sunVisible);
            }
        }
        for (uint i = 0; i < uint(f.effects.w); ++i) {
            if (pathHasLightLinking && !lightLinked(pointLinkBit(i, areaLights), receiverMask)) continue;
            float4 light = f.lights[i].position;
            float3 delta = light.xyz - p;
            float d2 = dot(delta, delta), fade = 1 - saturate(d2 * light.w);
            if (fade <= 0 || d2 < 1e-12f) continue;
            float3 ld = unit(delta);
            float cone = spotWeight(f.lights[i], ld);
            if (cone <= 0) continue;
            float3 incident = f.lights[i].power.rgb * (cone * fade * fade / max(0.01f, d2));
            bool castShadow = (areaLights.counts.z & (1u << i)) != 0u;
            if (castShadow) {
                if (recDirect) {
                    float3 pass = 0, brdf = 0;
                    float3 resp = pathLight(s, p, face, v, ld, sqrt(d2), leaf, world, objects, volumeBatch, volumeTextures, nullptr, &pass, &brdf);
                    float3 unlit = incident * brdf;
                    float3 lit = incident * resp;
                    directCol += lit;
                    daov.unlitLuma += max(0.0f, aovLuma(unlit));
                    daov.litLuma += max(0.0f, aovLuma(lit));
                    daov.diffuse += incident * directDiffuse(s, v, ld, leaf, brdf) * pass;
                } else {
                    directCol += incident * pathLight(s, p, face, v, ld, sqrt(d2), leaf, world, objects, volumeBatch, volumeTextures);
                }
            } else if (leaf || s.kind >= skinKind || (dot(face, ld) > 0 && dot(s.normal, ld) > 0)) {
                float3 brdf = direct(s, v, ld, leaf);
                float3 lit = incident * brdf;
                directCol += lit;
                if (recDirect) {
                    float lu = max(0.0f, aovLuma(lit));
                    daov.unlitLuma += lu;
                    daov.litLuma += lu;
                    daov.diffuse += incident * directDiffuse(s, v, ld, leaf, brdf);
                }
            }
        }
        // The last vertex still looks along one scattered ray for the lights
        // it sampled, so a direct sample never stands alone on a near-mirror.
        bool closes = bounce == bounces && !water && !pane && (total > 0 || environment.width > 0 || areaLights.counts.x > 0u);
        if (areaLights.counts.x > 0u && !water && !pane) {
            directCol += sampleAreaLightsStandard(s, p, face, v, leaf, bounce < bounces || closes, world,
                                                  objects, areaLights, volumeBatch, volumeTextures, state, receiverMask, recDirect ? &daov : nullptr);
        }
        if (total > 0 && !water && !pane) {
            directCol += sampleEmitter(s, p, face, v, leaf, bounce < bounces || closes, world, objects, lights,
                                       patches, densities, volumeBatch, volumeTextures, state, recDirect ? &daov : nullptr);
        }
        if (environment.width > 0 && !water && !pane && !submerged) {
            directCol += sampleImageLight(s, p, face, v, leaf, bounce < bounces || closes, world, objects, f,
                                          panorama, environment, environmentRows, environmentColumns,
                                          environmentDensity, volumeBatch, volumeTextures, state, recDirect ? &daov : nullptr);
        }
        result += throughput * directCol;
        if (recDirect) {
            aov.diffuse += throughput * daov.diffuse;
            aov.specular += throughput * max(float3(0.0f), directCol - daov.diffuse);
            aov.shadow = daov.unlitLuma > 1e-6f ? saturate(daov.litLuma / daov.unlitLuma) : 1.0f;
        }
        if (closes) {
            bool blurry;
            float3 g = samplePath(s, v, state, blurry);
            float pdf = dot(face, g) > 0 && dot(s.normal, g) > 0 ? pathPDF(s, v, g) : 0.0f;
            if (pdf > 0) {
                result += throughput * direct(s, v, g, false) * (s.occlusion / pdf)
                    * gatherLight(p + face * offsetScale(p), g, pdf, submerged, f, world, objects, lights,
                                  patches, densities, panorama, environment, environmentDensity, areaLights,
                                  volumeBatch, volumeTextures, receiverMask);
            }
        }
        if (bounce == bounces && !pane) break;
        float3 l;
        if (pane) {
            // A thin parallel plate cannot change which medium we're in.
            float nv = saturate(dot(v, s.normal));
            float reflectance = plateReflectance(nv);
            bool mirror = bounce < bounces && variate(state) < reflectance;
            float3 axis = mirror ? reflect(-v, s.normal) : -v;
            float width = (mirror ? 0.55f : 0.105f) * s.roughness * s.roughness;
            l = unit(pathBasis(axis) * float3(pathDisk(state) * width, 1));
            if (mirror && dot(l, face) <= 0) l = reflect(-v, face);
            if (!mirror) {
                if (++plates > 16) break;
                if (dot(l, face) >= 0) l = -v;
                throughput *= plateTransmission(waterTint, nv);
                if (bounce == bounces) throughput *= 1 - reflectance;
                float3 inner = refract(-v, s.normal, 1 / 1.52f);
                // Preserve the lateral shift of a six-millimetre plate but
                // restart just across the front plane. Otherwise embedded
                // fittings disappear and a pane extends the camera far clip.
                float3 delta = inner * (0.006f / max(0.72f, -dot(inner, s.normal)));
                float3 shift = delta - l * (dot(delta,face)/min(-0.001f,dot(l,face)));
                float3 next = p + shift - face * offsetScale(p);
                float limit = f.sun.w;
                if (bounce == 0) {
                    limit = (f.sun.w-dot(next,f.forward.xyz))/max(0.001f,dot(l,f.forward.xyz));
                }
                r = ray(next,l,0,max(0.0f,limit));
                previousPDF = 0;
                continue;
            }
            previousPDF = 0;
        } else if (water) {
            if (coastal || volume) throughput *= 1-s.mask;
            float3 transmitted = refract(-v, s.normal, submerged ? 1.3333f : 0.75f);
            float nv = saturate(dot(v,s.normal));
            if (coastal && !submerged) {
                nv = max(nv,0.29f*v.y);
                nv = min(1.0f,sqrt(nv*nv+(1.0f-nv*nv)*s.profile.z));
            }
            float chance = 0.0204f + 0.9796f * fifth(1 - nv);
            if (dot(transmitted, face) >= 0 || variate(state) < chance) {
                l = reflect(-v, s.normal);
                if (dot(l, face) <= 0) l = reflect(-v, face);
                if (volume) throughput *= s.occlusion;
            } else {
                l = transmitted;
                submerged = !submerged;
                inSea = submerged && coastal;
                if (inSea) {
                    float3 key = f.radiance.xyz*sunVisible;
                    medium = d.object.color.rgb*(sky*(0.38f+s.profile.x)+key*(0.038f+0.16f*s.profile.x));
                    medium += sky*float3(0.54f,0.79f,0.88f)*s.profile.y;
                } else if (volume && submerged) {
                    medium = waterTint * (0.32f + sky);
                    localExtinction = liquidAbsorption(waterTint);
                } else {
                    medium = defaultMedium;
                    localExtinction = float3(0.92f,0.34f,0.24f);
                }
                if (!coastal && !volume) throughput *= mix(float3(1), saturate(waterTint), 0.15f);
            }
            previousPDF = 0;
        } else {
            bool blurry;
            l = samplePath(s, v, state, blurry);
            if (dot(face, l) <= 0 || dot(s.normal, l) <= 0) break;
            previousPDF = pathPDF(s, v, l);
            if (previousPDF <= 0) break;
            if (cap > 0 && !blurred && blurry) pending = true;
            throughput *= direct(s, v, l, false) * (s.occlusion / previousPDF);
            cone = max(cone, 0.08f * s.roughness * s.roughness);
        }
        float peak = max(throughput.x, max(throughput.y, throughput.z));
        if (peak <= 0) break;
        if (bounce >= 2) {
            float survival = clamp(peak, 0.05f, 0.95f);
            if (variate(state) >= survival) break;
            throughput /= survival;
        }
        r = ray(p + face * copysign(offsetScale(p), dot(l, face)), unit(l), 0, f.sun.w);
        lastReceiverMask = receiverMask;
        ++bounce;
    }
    if (blurred) {
        float3 late = result - sharp;
        float level = dot(late, float3(0.2126f, 0.7152f, 0.0722f));
        if (level > cap) result = sharp + late * (cap / level);
    }
    float3 finalColor = max(float3(0), result);
    if (pathHasAOVs && (aovMask & 128u) != 0u) {
        aov.indirect = max(float3(0.0f), finalColor - aov.diffuse - aov.specular - aov.emission);
    }
    return finalColor;
}

// Pixel/ordinal seeds, not dispatch order, determine each path. Offline bands
// and progressive presentation therefore use exactly the same sample sequence.
// A sequence seed of zero keeps the still-capture streams unchanged.
float3 pathDirection(uint2 pixel, uint ordinal, uint seed, constant Frame &f, thread uint &state, thread float3 &origin) {
    state = pathHash(pixel.x | (pixel.y << 16)) ^ pathHash(ordinal + 1) ^ (seed == 0 ? 0u : pathHash(seed ^ 0x5bd1e995u));
    float2 jitter = float2(0.5f);
    if (ordinal != 0) {
        jitter.x = variate(state);
        jitter.y = variate(state);
    }
    float2 xy = (float2(pixel) + jitter) * f.viewport.xy * float2(2, -2) + float2(-1, 1);
    float3 offset = pixelOffset(xy,f);
    origin = parallelView(f) ? offset : float3(0);
    return parallelView(f) ? f.forward.xyz : unit(f.forward.xyz + offset);
}
void addPaths(texture2d<float, access::read_write> image, uint2 pixel, float4 sum, uint4 batch) {
    if (batch.x > 0) sum += image.read(pixel) * float(batch.x);
    image.write(sum / float(batch.x + batch.y), pixel);
}
kernel void pathSky(constant Frame &f [[buffer(0)]], constant uint4 &batch [[buffer(1)]],
                    constant uint &seed [[buffer(6)]], constant AreaLights &areaLights [[buffer(15)]],
                    constant VolumeBatch &volumeBatch [[buffer(16), function_constant(pathHasVolumes)]],
                    constant PathAdaptiveParams &adaptive [[buffer(17), function_constant(pathAdaptive)]],
                    device PathAdaptiveState *adaptiveState [[buffer(18), function_constant(pathAdaptive)]],
                    constant PathAOVParams &aovParams [[buffer(19), function_constant(pathHasAOVs)]],
                    device float *aovBuffer [[buffer(20), function_constant(pathHasAOVs)]],
                    texture2d<float> panorama [[texture(3)]],
                    array<texture3d<float>, 8> volumeTextures [[texture(5), function_constant(pathHasVolumes)]],
                    texture2d<float, access::read_write> image [[texture(0)]], uint2 pixel [[thread_position_in_grid]]) {
    pixel.y += batch.w;
    PathAdaptiveState st = {0.0f, 0.0f, batch.x, 0u};
    uint aIdx = 0u;
    if (pathAdaptive) {
        aIdx = pixel.y * adaptive.width + pixel.x;
        st = (batch.x == 0u) ? PathAdaptiveState{0.0f, 0.0f, 0u, 0u} : adaptiveState[aIdx];
        if (batch.x > 0u && st.converged != 0u) return;
    }
    uint prevCount = pathAdaptive ? st.count : batch.x;
    uint taken = 0u;
    float3 sum = 0;
    float3 emitSum = 0;
    float3 indSum = 0;
    for (uint i = 0; i < batch.y; ++i) {
        uint state;
        float3 origin;
        float3 rayDir = pathDirection(pixel, batch.x + i, seed, f, state, origin);
        float areaT = 0.0f;
        float3 areaEmit = float3(0.0f);
        bool hitArea = areaLights.counts.x > 0u &&
            intersectAreaLights(origin, rayDir, f.forward.w, f.sun.w, true, 0.0f, areaLights, areaT, areaEmit);
        float3 bg = hitArea ? areaEmit : (skyBackground(rayDir, f, panorama) + scatteredLight(origin, rayDir, 1e20f, f));
        if (pathHasVolumes) {
            float cosView = max(1e-5f, dot(rayDir, f.forward.xyz));
            float tMin = f.forward.w / cosView;
            float tMax = hitArea ? areaT : (f.sun.w / cosView);
            if (tMax > tMin) {
                float4 vol = integrateVolumes(origin, rayDir, tMin, tMax, variate(state), f, volumeBatch, volumeTextures);
                bg = bg * vol.a + vol.rgb;
            }
        }
        sum += bg;
        taken += 1u;
        if (pathHasAOVs) {
            float3 em = hitArea ? areaEmit : float3(0.0f);
            emitSum += em;
            indSum += max(float3(0.0f), bg - em);
        }
        if (pathAdaptive) {
            float luma = aovLuma(bg);
            st.count += 1u;
            float delta = luma - st.mean;
            st.mean += delta / float(st.count);
            st.m2 += delta * (luma - st.mean);
            if (adaptiveConverged(st.mean, st.m2, st.count, adaptive.threshold, adaptive.minSamples)) {
                st.converged = 1u;
                break;
            }
        }
    }
    uint newCount = pathAdaptive ? st.count : (batch.x + batch.y);
    if (pathAdaptive) adaptiveState[aIdx] = st;
    if (pathAdaptive) {
        if (taken > 0u) {
            float4 total = prevCount > 0u ? (image.read(pixel) * float(prevCount) + float4(sum, 0.0f)) : float4(sum, 0.0f);
            image.write(total / float(newCount), pixel);
        }
    } else {
        addPaths(image, pixel, float4(sum, 0), batch);
    }
    if (pathHasAOVs && taken > 0u) {
        uint base = (pixel.y * aovParams.width + pixel.x) * aovParams.stride;
        if (prevCount == 0u) {
            if (aovParams.posOffset >= 0) {
                uint o = base + uint(aovParams.posOffset);
                aovBuffer[o] = 0.0f; aovBuffer[o + 1u] = 0.0f; aovBuffer[o + 2u] = 0.0f;
            }
            if (aovParams.uvOffset >= 0) {
                uint o = base + uint(aovParams.uvOffset);
                aovBuffer[o] = 0.0f; aovBuffer[o + 1u] = 0.0f;
            }
        }
        blendAOV1(aovBuffer, base, aovParams.aoOffset, float(taken), prevCount, newCount);
        blendAOV1(aovBuffer, base, aovParams.mistOffset, float(taken), prevCount, newCount);
        blendAOV1(aovBuffer, base, aovParams.shadowOffset, float(taken), prevCount, newCount);
        blendAOV3(aovBuffer, base, aovParams.diffOffset, float3(0.0f), prevCount, newCount);
        blendAOV3(aovBuffer, base, aovParams.specOffset, float3(0.0f), prevCount, newCount);
        blendAOV3(aovBuffer, base, aovParams.indOffset, indSum, prevCount, newCount);
        blendAOV3(aovBuffer, base, aovParams.emitOffset, emitSum, prevCount, newCount);
    }
}
kernel void pathIntegrate(constant Frame &f [[buffer(0)]], constant uint4 &batch [[buffer(1)]],
                          instance_acceleration_structure world [[buffer(2)]], device const PathObject *objects [[buffer(3)]],
                          constant uint &count [[buffer(4)]], constant SeaMedium &seaMedium [[buffer(5)]],
                          constant uint &seed [[buffer(6)]], constant PathEmitters &lights [[buffer(7)]],
                          device const PathPatch *patches [[buffer(8)]], device const float *densities [[buffer(9)]],
                          constant PathEnvironment &environment [[buffer(10)]],
                          device const float *environmentRows [[buffer(11)]],
                          device const float *environmentColumns [[buffer(12)]],
                          device const float *environmentDensity [[buffer(13)]],
                          constant float &limit [[buffer(14)]],
                          constant AreaLights &areaLights [[buffer(15)]],
                          constant VolumeBatch &volumeBatch [[buffer(16), function_constant(pathHasVolumes)]],
                          constant PathAdaptiveParams &adaptive [[buffer(17), function_constant(pathAdaptive)]],
                          device PathAdaptiveState *adaptiveState [[buffer(18), function_constant(pathAdaptive)]],
                          constant PathAOVParams &aovParams [[buffer(19), function_constant(pathHasAOVs)]],
                          device float *aovBuffer [[buffer(20), function_constant(pathHasAOVs)]],
                          texture2d<float, access::read_write> image [[texture(0)]],
                          texture2d<uint, access::write> guideGeometry [[texture(1), function_constant(pathGuided)]],
                          texture2d<float, access::write> guideMaterial [[texture(2), function_constant(pathGuided)]],
                          texture2d<float> panorama [[texture(3)]], texture2d<float> shoreline [[texture(4)]],
                          array<texture3d<float>, 8> volumeTextures [[texture(5), function_constant(pathHasVolumes)]],
                          uint2 pixel [[thread_position_in_grid]]) {
    pixel.y += batch.w;
    PathAdaptiveState st = {0.0f, 0.0f, batch.x, 0u};
    uint aIdx = 0u;
    if (pathAdaptive) {
        aIdx = pixel.y * adaptive.width + pixel.x;
        st = (batch.x == 0u) ? PathAdaptiveState{0.0f, 0.0f, 0u, 0u} : adaptiveState[aIdx];
        if (batch.x > 0u && st.converged != 0u) return;
    }
    uint prevCount = pathAdaptive ? st.count : batch.x;
    uint taken = 0u;
    float4 sum = 0;
    PathFirstHit guide = {uint2(0), float4(0)};
    float3 pos0 = 0;
    float2 uv0 = 0;
    float aoSum = 0, mistSum = 0, shadowSum = 0;
    float3 diffSum = 0, specSum = 0, indSum = 0, emitSum = 0;
    uint aovMask = pathHasAOVs ? aovParams.mask : 0u;
    float aoRadius = pathHasAOVs ? aovParams.aoRadius : 1.0f;
    for (uint i = 0; i < batch.y; ++i) {
        uint ordinal = batch.x + i;
        uint state;
        float3 origin;
        float3 direction = pathDirection(pixel, ordinal, seed, f, state, origin);
        uint aoSeed = pathHasAOVs ? (pathHash(pixel.x | (pixel.y << 16)) ^ pathHash(ordinal + 1u) ^ pathHash(seed ^ 0x414f5f31u)) : 0u;
        PathAOVSample aov = {float3(0.0f), float2(0.0f), 1.0f, 1.0f, 1.0f,
                             float3(0.0f), float3(0.0f), float3(0.0f), float3(0.0f), false};
        float3 color = tracePath(origin, direction, f, batch.z, world, objects, count, state, ordinal == 0u, guide, panorama,
                                 shoreline, seaMedium, lights, patches, densities, environment, environmentRows,
                                 environmentColumns, environmentDensity, areaLights, limit, volumeBatch, volumeTextures,
                                 aovMask, aoRadius, aoSeed, aov);
        float y = (pathGuided || pathAdaptive) ? aovLuma(color) : 0.0f;
        sum += float4(color, pathGuided ? y * y : 0.0f);
        taken += 1u;
        if (pathHasAOVs) {
            if (ordinal == 0u) { pos0 = aov.position; uv0 = aov.uv; }
            aoSum += aov.ao;
            mistSum += aov.mist;
            shadowSum += aov.shadow;
            diffSum += aov.diffuse;
            specSum += aov.specular;
            indSum += aov.indirect;
            emitSum += aov.emission;
        }
        if (pathAdaptive) {
            st.count += 1u;
            float delta = y - st.mean;
            st.mean += delta / float(st.count);
            st.m2 += delta * (y - st.mean);
            if (adaptiveConverged(st.mean, st.m2, st.count, adaptive.threshold, adaptive.minSamples)) {
                st.converged = 1u;
                break;
            }
        }
    }
    if (pathGuided && batch.x == 0u) {
        guideGeometry.write(uint4(guide.geometry, 0, 0), pixel);
        guideMaterial.write(guide.material, pixel);
    }
    uint newCount = pathAdaptive ? st.count : (batch.x + batch.y);
    if (pathAdaptive) {
        adaptiveState[aIdx] = st;
        if (taken > 0u) {
            float4 total = prevCount > 0u ? (image.read(pixel) * float(prevCount) + sum) : sum;
            image.write(total / float(newCount), pixel);
        }
    } else {
        addPaths(image, pixel, sum, batch);
    }
    if (pathHasAOVs && taken > 0u) {
        uint base = (pixel.y * aovParams.width + pixel.x) * aovParams.stride;
        if (prevCount == 0u) {
            if (aovParams.posOffset >= 0) {
                uint o = base + uint(aovParams.posOffset);
                aovBuffer[o] = pos0.x; aovBuffer[o + 1u] = pos0.y; aovBuffer[o + 2u] = pos0.z;
            }
            if (aovParams.uvOffset >= 0) {
                uint o = base + uint(aovParams.uvOffset);
                aovBuffer[o] = uv0.x; aovBuffer[o + 1u] = uv0.y;
            }
        }
        blendAOV1(aovBuffer, base, aovParams.aoOffset, aoSum, prevCount, newCount);
        blendAOV1(aovBuffer, base, aovParams.mistOffset, mistSum, prevCount, newCount);
        blendAOV1(aovBuffer, base, aovParams.shadowOffset, shadowSum, prevCount, newCount);
        blendAOV3(aovBuffer, base, aovParams.diffOffset, diffSum, prevCount, newCount);
        blendAOV3(aovBuffer, base, aovParams.specOffset, specSum, prevCount, newCount);
        blendAOV3(aovBuffer, base, aovParams.indOffset, indSum, prevCount, newCount);
        blendAOV3(aovBuffer, base, aovParams.emitOffset, emitSum, prevCount, newCount);
    }
}
"""
#endif
