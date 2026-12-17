#if os(macOS)
// Spliced into meridianRaySource: explicit sampling of emitting surfaces and
// of bright image light, each weighed against the scattered ray that could
// have found the same light. The lists come from RayEmitters and
// RayEnvironment, the ones the CPU path tracer samples.
let meridianRayLightSource = """
struct PathPatch {
    uint draw, triangle, cell;
    float area, cumulative;
};
struct PathEmitters {
    uint count;
    float total;
};
// Width is zero when the image light is spread out and left to scattered rays.
struct PathEnvironment {
    uint width, height;
};

// Multiple importance sampling: combine explicit lighting and accidental
// hits on continuation rays, without counting their energy twice.
float powerWeight(float a, float b) {
    float r = b / max(a, 1e-20f);
    return 1 / (1 + r * r);
}
// Cells are (row * n + column) * 2, plus one for the upper half of a square.
uint emitterCell(float2 bary, uint n) {
    if (n == 1) return 0;
    float2 scaled = bary * float(n);
    uint column = min(n - 1, uint(max(0.0f, scaled.x)));
    uint row = min(n - 1 - column, uint(max(0.0f, scaled.y)));
    bool upper = (scaled.x - float(column)) + (scaled.y - float(row)) > 1 && row + column + 2 <= n;
    return (row * n + column) * 2 + (upper ? 1 : 0);
}
float emitterPDF(device const PathObject &d, device const float *densities, float total, uint triangle, float2 bary,
                 float3 areaVector, float3 l, float d2) {
    if (d.lightFirst < 0) return 0;
    uint n = d.lightDivisions, cells = n == 1 ? 1 : 2 * n * n;
    float density = densities[uint(d.lightFirst) + triangle * cells + emitterCell(bary, n)];
    float cosine = abs(dot(areaVector, l)) / max(1e-30f, length(areaVector));
    return (density / total) * d2 / max(1e-20f, cosine);
}
// The factor times the emission map. Unmapped draws bind a white texel. A
// camera ray gives its footprint, in coordinates and in meters.
float3 pathEmission(device const PathObject &d, PathTriangle t, float2 bary, float2 footprint = float2(0), float reach = 0) {
    float3 e = d.object.emission.rgb;
    if (!any(e > 0)) return e;
    if (d.box.x.w > 0) {
        float3 face = unit(cross(t.edge1, t.edge2));
        return e * max(float3(0), pathBoxTexel(d.emissive, d.box, pathBox(d, t, bary), face, reach).rgb);
    }
    return e * max(float3(0), pathTexel(d.emissive, t.uv, footprint).rgb);
}
float3 sampleEmitter(Finish s, float3 p, float3 face, float3 v, bool leaf, bool continuation,
                     instance_acceleration_structure world, device const PathObject *objects,
                     constant PathEmitters &lights, device const PathPatch *patches, device const float *densities,
                     thread uint &state) {
    float target = variate(state) * lights.total;
    uint lo = 0, hi = lights.count - 1;
    while (lo < hi) {
        uint mid = (lo + hi) >> 1;
        if (patches[mid].cumulative > target) hi = mid;
        else lo = mid + 1;
    }
    PathPatch patch = patches[lo];
    device const PathObject &d = objects[patch.draw];
    float u = sqrt(variate(state));
    float2 bary = float2(u * variate(state), 0);
    bary.y = u - bary.x;
    uint n = d.lightDivisions;
    if (n > 1) {
        uint square = patch.cell >> 1;
        float2 base = float2(square % n, square / n);
        bary = (base + ((patch.cell & 1) == 0 ? bary : 1 - bary)) / float(n);
    }
    if (!passesCutout(d, patch.triangle, bary)) return 0;
    PathTriangle t = pathTriangle(d, patch.triangle, bary);
    float3 emitted = pathEmission(d, t, bary);
    if (!any(emitted > 0)) return 0;
    float3 delta = t.start + bary.x * t.edge1 + bary.y * t.edge2 - p;
    float d2 = dot(delta, delta);
    if (d2 < 1e-12f) return 0;
    float3 l = delta * rsqrt(d2);
    float3 areaVector = cross(t.edge1, t.edge2);
    float pdf = emitterPDF(d, densities, lights.total, patch.triangle, bary, areaVector, l, d2);
    if (pdf <= 0) return 0;
    float weight = continuation ? powerWeight(pdf, pathPDF(s, v, l)) : 1.0f;
    // Stop the shadow ray a hair above the emitter's own plane. Along a
    // grazing ray that hair is long, and without it the emitter shadows itself.
    float distance = sqrt(d2), cosine = abs(dot(areaVector, l)) / max(1e-30f, length(areaVector));
    float reach = distance - min(0.5f * distance, 4 * offsetScale(p + delta) / max(1e-4f, cosine));
    return emitted * (weight / pdf) * pathLight(s, p, face, v, l, reach, leaf, world, objects);
}

// Probability per steradian that sampleEnvironment returns this direction.
float environmentPDF(float3 direction, constant Frame &f, constant PathEnvironment &e, device const float *density) {
    float3 d = probeLocal(direction, f);
    float u = 0.5f + 0.159154943f * atan2(d.x, -d.z);
    float y = clamp(d.y, -1.0f, 1.0f);
    float v = 0.5f - 0.318309886f * asin(y);
    uint i = min(e.width - 1, uint(max(0.0f, u * float(e.width))));
    uint j = min(e.height - 1, uint(max(0.0f, v * float(e.height))));
    return density[j * e.width + i] / (2 * M_PI_F * M_PI_F * max(1e-6f, sqrt(1 - y * y)));
}
// Emitted or environment light along a ray the last vertex scattered with
// density `pdf`, weighted against the direct sample taken there. Like that
// sample, the ray passes through glass, foam and water.
float3 gatherLight(float3 origin, float3 l, float pdf, bool submerged, constant Frame &f,
                   instance_acceleration_structure world, device const PathObject *objects,
                   constant PathEmitters &lights, device const float *densities, texture2d<float> panorama,
                   constant PathEnvironment &e, device const float *environmentDensity) {
    PathHit seen = pathQuery(ray(origin, l, 0, f.sun.w), world, objects, false, 2u);
    if (seen.distance < 0) {
        if (e.width == 0 || submerged) return 0;
        return probeRadiance(l, f, panorama, 0) * powerWeight(pdf, environmentPDF(l, f, e, environmentDensity));
    }
    device const PathObject &d = objects[seen.instance];
    if (lights.total <= 0 || !any(d.object.emission.rgb > 0)) return 0;
    PathTriangle t = pathTriangle(d, seen.triangle, seen.bary);
    float density = emitterPDF(d, densities, lights.total, seen.triangle, seen.bary, cross(t.edge1, t.edge2), l,
                               seen.distance * seen.distance);
    return pathEmission(d, t, seen.bary) * powerWeight(pdf, density);
}
uint environmentSearch(device const float *cdf, uint start, uint count, float key) {
    uint lo = start, hi = start + count - 1;
    while (lo < hi) {
        uint mid = (lo + hi) >> 1;
        if (key < cdf[mid]) hi = mid;
        else lo = mid + 1;
    }
    return lo - start;
}
// A world direction drawn in proportion to the image's luminance: a row from
// the marginal distribution, then a column within that row.
float3 sampleEnvironment(constant Frame &f, constant PathEnvironment &e, device const float *rows,
                         device const float *columns, device const float *density, thread uint &state,
                         thread float &pdf) {
    float a = variate(state), b = variate(state);
    uint j = environmentSearch(rows, 0, e.height, a);
    float rowLow = j == 0 ? 0.0f : rows[j - 1], rowHigh = rows[j];
    uint i = environmentSearch(columns, j * e.width, e.width, b);
    float columnLow = i == 0 ? 0.0f : columns[j * e.width + i - 1], columnHigh = columns[j * e.width + i];
    float fu = (b - columnLow) / max(1e-12f, columnHigh - columnLow);
    float fv = (a - rowLow) / max(1e-12f, rowHigh - rowLow);
    float u = (float(i) + saturate(fu)) / float(e.width), v = (float(j) + saturate(fv)) / float(e.height);
    float phi = (u - 0.5f) * 2 * M_PI_F, elevation = (0.5f - v) * M_PI_F;
    float c = cos(elevation);
    float3 local = float3(sin(phi) * c, sin(elevation), -cos(phi) * c);
    pdf = density[j * e.width + i] / (2 * M_PI_F * M_PI_F * max(1e-6f, c));
    return yaw(local, f.probeOptions.x, f.probeOptions.y);
}
float3 sampleImageLight(Finish s, float3 p, float3 face, float3 v, bool leaf, bool continuation,
                        instance_acceleration_structure world, device const PathObject *objects, constant Frame &f,
                        texture2d<float> panorama, constant PathEnvironment &e, device const float *rows,
                        device const float *columns, device const float *density, thread uint &state) {
    float pdf = 0;
    float3 l = sampleEnvironment(f, e, rows, columns, density, state, pdf);
    if (pdf <= 0) return 0;
    float3 response = pathLight(s, p, face, v, l, f.sun.w, leaf, world, objects);
    if (!any(response > 0)) return 0;
    float weight = continuation ? powerWeight(pdf, pathPDF(s, v, l)) : 1.0f;
    return response * probeRadiance(l, f, panorama, 0) * (weight / pdf);
}
"""
#endif
