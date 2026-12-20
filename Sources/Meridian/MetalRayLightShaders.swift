#if os(macOS)
// Spliced into meridianRaySource: explicit sampling of emitting surfaces,
// analytic area lights, and bright image light, each weighed against the
// scattered ray that could have found the same light. The lists come from
// RayEmitters, RayEnvironment, and AreaLightUniforms, matching the CPU path tracer.
let meridianRayLightSource = meridianAreaLightTypes + """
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

struct AreaSample {
    float3 direction, emitted;
    float distance, pdf;
    bool valid, castsShadow;
};

bool intersectSingleArea(PackedAreaLight light, float3 origin, float3 dir, float tMin, float tMax,
                         thread float &outT, thread float &outPDF, thread float &outCosL) {
    float3 center = light.position.xyz;
    int shape = int(light.position.w + 0.5f);
    uint flags = uint(light.params.y);
    if (shape == 0 || shape == 1) {
        float3 nL = light.forward.xyz;
        float denom = dot(nL, dir);
        if (abs(denom) <= 1e-7f) return false;
        float t = dot(center - origin, nL) / denom;
        if (t <= tMin || t >= tMax || !isfinite(t)) return false;
        float rawCos = -denom;
        float cosL = (flags & 1u) != 0u ? abs(rawCos) : rawCos;
        if (cosL <= 1e-6f) return false;
        float3 rel = origin + dir * t - center;
        float lx = dot(rel, light.right.xyz);
        float ly = dot(rel, light.up.xyz);
        if (shape == 0) {
            if (abs(lx) > light.right.w || abs(ly) > light.up.w) return false;
        } else {
            float r = light.right.w;
            if (lx * lx + ly * ly > r * r) return false;
        }
        float pdf = (t * t) / (light.params.x * cosL);
        if (!isfinite(pdf)) return false;
        outT = t; outPDF = pdf; outCosL = cosL;
        return true;
    }
    if (shape == 2) {
        float r = light.right.w;
        float r2 = r * r;
        float3 oc = origin - center;
        float dc2 = dot(oc, oc);
        float c = dc2 - r2;
        if (c <= r2 * 0.0001f + 1e-8f) return false;
        float b = dot(oc, dir);
        float disc = b * b - c;
        if (disc <= 0.0f) return false;
        float t = -b - sqrt(disc);
        if (t <= tMin || t >= tMax || !isfinite(t)) return false;
        float sinMax2 = min(0.999999f, r2 / dc2);
        float cosMax = sqrt(max(0.0f, 1.0f - sinMax2));
        float oneMinus = max(1e-12f, sinMax2 / (1.0f + cosMax));
        float pdf = 1.0f / (2.0f * M_PI_F * oneMinus);
        if (!isfinite(pdf)) return false;
        outT = t; outPDF = pdf; outCosL = 1.0f;
        return true;
    }
    // Capsule aligned with local X: segment [-hl, +hl], radius r.
    float hl = light.right.w;
    float r = light.up.w;
    float r2 = r * r;
    float3 rel = origin - center;
    float3 u = light.right.xyz, axV = light.up.xyz, axW = light.forward.xyz;
    float3 o = float3(dot(rel, u), dot(rel, axV), dot(rel, axW));
    float3 d = float3(dot(dir, u), dot(dir, axV), dot(dir, axW));
    float px = clamp(o.x, -hl, hl);
    float3 id = float3(o.x - px, o.y, o.z);
    if (dot(id, id) <= r2 * 1.0001f + 1e-8f) return false;
    float bestT = tMax;
    float3 bestN = float3(0.0f);
    bool found = false;
    float a = d.y * d.y + d.z * d.z;
    if (a > 1e-10f) {
        float b = o.y * d.y + o.z * d.z;
        float c = o.y * o.y + o.z * o.z - r2;
        float disc = b * b - a * c;
        if (disc >= 0.0f) {
            float tc = (-b - sqrt(disc)) / a;
            if (tc > tMin && tc < bestT) {
                float hx = o.x + tc * d.x;
                if (abs(hx) <= hl) {
                    float2 nyz = float2(o.y + tc * d.y, o.z + tc * d.z);
                    float nLen = max(1e-7f, length(nyz));
                    bestT = tc;
                    bestN = float3(0.0f, nyz.x / nLen, nyz.y / nLen);
                    found = true;
                }
            }
        }
    }
    for (int cap = 0; cap < 2; ++cap) {
        float sx = cap == 0 ? -hl : hl;
        float3 oc = float3(o.x - sx, o.y, o.z);
        float b = dot(oc, d);
        float c = dot(oc, oc) - r2;
        float disc = b * b - c;
        if (disc >= 0.0f) {
            float ts = -b - sqrt(disc);
            if (ts > tMin && ts < bestT) {
                float3 nv = oc + ts * d;
                float nLen = max(1e-7f, length(nv));
                bestT = ts;
                bestN = nv / nLen;
                found = true;
            }
        }
    }
    if (!found) return false;
    float cosL = -dot(bestN, d);
    if (cosL <= 1e-6f) return false;
    float pdf = (bestT * bestT) / (light.params.x * cosL);
    if (!isfinite(pdf)) return false;
    outT = bestT; outPDF = pdf; outCosL = cosL;
    return true;
}

bool intersectAreaLights(float3 origin, float3 dir, float tMin, float tMax, bool primary, float previousPDF,
                         constant AreaLights &areaLights, thread float &outT, thread float3 &outRadiance,
                         uint receiverMask = 0xffffffffu) {
    uint count = min(areaLights.counts.x, 16u);
    if (count == 0u) return false;
    float bestT = tMax;
    float3 bestRad = float3(0.0f);
    bool hitAny = false;
    for (uint i = 0u; i < count; ++i) {
        if (pathHasLightLinking && !primary && !lightLinked(areaLinkBit(i, areaLights), receiverMask)) continue;
        PackedAreaLight light = areaLights.lights[i];
        uint flags = uint(light.params.y);
        if (primary && (flags & 2u) == 0u) continue;
        float t = 0.0f, pdf = 0.0f, cosL = 0.0f;
        if (!intersectSingleArea(light, origin, dir, tMin, bestT, t, pdf, cosL)) continue;
        float fade = areaRangeFade(t * t, light.radiance.w);
        if (fade <= 0.0f) continue;
        int shape = int(light.position.w + 0.5f);
        float spreadW = (shape == 0 || shape == 1) ? areaSpreadWeight(cosL, light.forward.w) : 1.0f;
        if (spreadW <= 0.0f) continue;
        float mis = (!primary && previousPDF > 0.0f && pdf > 0.0f) ? powerWeight(previousPDF, pdf) : 1.0f;
        float3 rad = light.radiance.xyz * (spreadW * fade * mis);
        if (all(isfinite(rad))) {
            bestT = t;
            bestRad = rad;
            hitAny = true;
        }
    }
    if (!hitAny) return false;
    outT = bestT;
    outRadiance = bestRad;
    return true;
}

AreaSample sampleAreaCandidate(PackedAreaLight light, float3 p, float u1, float u2) {
    AreaSample s;
    s.direction = float3(0.0f);
    s.emitted = float3(0.0f);
    s.distance = 0.0f;
    s.pdf = 0.0f;
    s.valid = false;
    uint flags = uint(light.params.y);
    s.castsShadow = (flags & 4u) != 0u;
    float3 center = light.position.xyz;
    int shape = int(light.position.w + 0.5f);
    if (shape == 0 || shape == 1) {
        float3 target;
        if (shape == 0) {
            float lx = (2.0f * u1 - 1.0f) * light.right.w;
            float ly = (2.0f * u2 - 1.0f) * light.up.w;
            target = center + light.right.xyz * lx + light.up.xyz * ly;
        } else {
            float sx = 2.0f * u1 - 1.0f;
            float sy = 2.0f * u2 - 1.0f;
            float r = light.right.w;
            float2 d = float2(0.0f);
            if (sx != 0.0f || sy != 0.0f) {
                float rad, theta;
                if (abs(sx) > abs(sy)) {
                    rad = sx * r;
                    theta = (M_PI_F * 0.25f) * (sy / sx);
                } else {
                    rad = sy * r;
                    theta = (M_PI_F * 0.5f) - (M_PI_F * 0.25f) * (sx / sy);
                }
                d = float2(rad * cos(theta), rad * sin(theta));
            }
            target = center + light.right.xyz * d.x + light.up.xyz * d.y;
        }
        float3 delta = target - p;
        float d2 = dot(delta, delta);
        if (d2 <= 1e-10f) return s;
        float dist = sqrt(d2);
        float3 l = delta / dist;
        float rawCos = -dot(light.forward.xyz, l);
        float cosL = (flags & 1u) != 0u ? abs(rawCos) : rawCos;
        if (cosL <= 1e-6f) return s;
        float spreadW = areaSpreadWeight(cosL, light.forward.w);
        if (spreadW <= 0.0f) return s;
        float fade = areaRangeFade(d2, light.radiance.w);
        if (fade <= 0.0f) return s;
        float pdf = d2 / (light.params.x * cosL);
        if (pdf <= 0.0f || !isfinite(pdf)) return s;
        s.direction = l;
        s.distance = dist;
        s.pdf = pdf;
        s.emitted = light.radiance.xyz * (spreadW * fade);
        s.valid = true;
        return s;
    }
    if (shape == 2) {
        float r = light.right.w;
        float r2 = r * r;
        float3 toCenter = center - p;
        float dc2 = dot(toCenter, toCenter);
        if (dc2 <= r2 * 1.0001f + 1e-8f) return s;
        float dc = sqrt(dc2);
        float3 wc = toCenter / dc;
        float sinMax2 = min(0.999999f, r2 / dc2);
        float cosMax = sqrt(max(0.0f, 1.0f - sinMax2));
        float oneMinus = max(1e-12f, sinMax2 / (1.0f + cosMax));
        float cosT = 1.0f - u1 * oneMinus;
        float sinT2 = max(0.0f, 1.0f - cosT * cosT);
        float sinT = sqrt(sinT2);
        float phi = 2.0f * M_PI_F * u2;
        float3x3 basis = pathBasis(wc);
        float3 l = unit(basis * float3(sinT * cos(phi), sinT * sin(phi), cosT));
        float ds = dc * cosT - sqrt(max(0.0f, r2 - dc2 * sinT2));
        float dist = max(1e-5f, ds);
        float fade = areaRangeFade(dist * dist, light.radiance.w);
        if (fade <= 0.0f) return s;
        float pdf = 1.0f / (2.0f * M_PI_F * oneMinus);
        if (pdf <= 0.0f || !isfinite(pdf)) return s;
        s.direction = l;
        s.distance = dist;
        s.pdf = pdf;
        s.emitted = light.radiance.xyz * fade;
        s.valid = true;
        return s;
    }
    // Capsule uniform surface-area sampling.
    float hl = light.right.w;
    float r = light.up.w;
    float3 u = light.right.xyz, axV = light.up.xyz, axW = light.forward.xyz;
    float3 rel = p - center;
    float3 o = float3(dot(rel, u), dot(rel, axV), dot(rel, axW));
    float px = clamp(o.x, -hl, hl);
    float3 id = float3(o.x - px, o.y, o.z);
    if (dot(id, id) <= r * r * 1.0001f + 1e-8f) return s;
    float pCyl = hl / max(1e-6f, hl + r);
    float phi = 2.0f * M_PI_F * u2;
    float3 radial = axV * cos(phi) + axW * sin(phi);
    float3 target, nSurf;
    if (u1 < pCyl) {
        float v1 = u1 / max(1e-6f, pCyl);
        float seg = (2.0f * v1 - 1.0f) * hl;
        nSurf = radial;
        target = center + u * seg + radial * r;
    } else {
        float v1 = (u1 - pCyl) / max(1e-6f, 1.0f - pCyl);
        float cosT = 1.0f - 2.0f * v1;
        float sinT = sqrt(max(0.0f, 1.0f - cosT * cosT));
        nSurf = u * cosT + radial * sinT;
        float3 cap = center + u * (cosT >= 0.0f ? hl : -hl);
        target = cap + nSurf * r;
    }
    float3 delta = target - p;
    float d2 = dot(delta, delta);
    if (d2 <= 1e-10f) return s;
    float dist = sqrt(d2);
    float3 l = delta / dist;
    float cosL = -dot(nSurf, l);
    if (cosL <= 1e-6f) return s;
    float fade = areaRangeFade(d2, light.radiance.w);
    if (fade <= 0.0f) return s;
    float pdf = d2 / (light.params.x * cosL);
    if (pdf <= 0.0f || !isfinite(pdf)) return s;
    s.direction = l;
    s.distance = dist;
    s.pdf = pdf;
    s.emitted = light.radiance.xyz * fade;
    s.valid = true;
    return s;
}

float3 sampleAreaLightsStandard(Finish s, float3 p, float3 face, float3 v, bool leaf, bool continuation,
                                instance_acceleration_structure world, device const PathObject *objects,
                                constant AreaLights &areaLights,
                                constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures,
                                thread uint &state,
                                uint receiverMask = 0xffffffffu, thread PathDirectAOV *daov = nullptr) {
    uint count = min(areaLights.counts.x, 16u);
    if (count == 0u) return float3(0.0f);
    float3 sum = float3(0.0f);
    float bias = offsetScale(p);
    for (uint i = 0u; i < count; ++i) {
        if (pathHasLightLinking && !lightLinked(areaLinkBit(i, areaLights), receiverMask)) continue;
        float u1 = variate(state);
        float u2 = variate(state);
        AreaSample sample = sampleAreaCandidate(areaLights.lights[i], p, u1, u2);
        if (!sample.valid) continue;
        float3 l = sample.direction;
        float side = dot(face, l);
        if (!leaf && s.kind < skinKind && (side <= 0.0f || dot(s.normal, l) <= 0.0f)) continue;
        float3 brdf = direct(s, v, l, leaf);
        if (!any(brdf > 0.0f)) continue;
        float3 pass = float3(1.0f);
        if (sample.castsShadow) {
            float trim = min(sample.distance * 0.1f, max(2.0f * bias, 1e-4f));
            float reach = sample.distance - trim;
            if (reach > bias) {
                pass = pathShadowWithVolumes(ray(p + face * copysign(bias, side), l, 0.0f, reach), world, objects, volumeBatch, volumeTextures);
            }
        }
        float bpdf = pathPDF(s, v, l);
        float w = (continuation && bpdf > 0.0f) ? powerWeight(sample.pdf, bpdf) : 1.0f;
        float scale = w / sample.pdf;
        float3 unlit = sample.emitted * brdf * scale;
        if (pathHasAOVs && daov != nullptr && all(isfinite(unlit))) {
            daov->unlitLuma += max(0.0f, aovLuma(unlit));
        }
        if (max(pass.x, max(pass.y, pass.z)) <= 0.0f) continue;
        float3 contrib = unlit * pass;
        if (all(isfinite(contrib))) {
            sum += contrib;
            if (pathHasAOVs && daov != nullptr) {
                float3 dBrdf = directDiffuse(s, v, l, leaf, brdf);
                daov->diffuse += sample.emitted * dBrdf * pass * scale;
                daov->litLuma += max(0.0f, aovLuma(contrib));
            }
        }
    }
    return sum;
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
                     constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures,
                     thread uint &state, thread PathDirectAOV *daov = nullptr) {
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
    float3 incident = emitted * (weight / pdf);
    if (pathHasAOVs && daov != nullptr) {
        float3 pass = 0, brdf = 0;
        float3 resp = pathLight(s, p, face, v, l, reach, leaf, world, objects, volumeBatch, volumeTextures, nullptr, &pass, &brdf);
        float3 unlit = brdf * incident;
        float3 lit = resp * incident;
        daov->unlitLuma += max(0.0f, aovLuma(unlit));
        daov->litLuma += max(0.0f, aovLuma(lit));
        daov->diffuse += directDiffuse(s, v, l, leaf, brdf) * incident * pass;
        return lit;
    }
    return incident * pathLight(s, p, face, v, l, reach, leaf, world, objects, volumeBatch, volumeTextures);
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
// Emitted, analytic area, or environment light along a ray the last vertex scattered with
// density `pdf`, weighted against the direct sample taken there. Like that
// sample, the ray passes through glass, foam and water.
float3 gatherLight(float3 origin, float3 l, float pdf, bool submerged, constant Frame &f,
                   instance_acceleration_structure world, device const PathObject *objects,
                   constant PathEmitters &lights, device const PathPatch *patches, device const float *densities,
                   texture2d<float> panorama, constant PathEnvironment &e, device const float *environmentDensity,
                   constant AreaLights &areaLights,
                   constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures,
                   uint receiverMask = 0xffffffffu) {
    PathHit seen = pathQuery(ray(origin, l, 0, f.sun.w), world, objects, false, 2u);
    if (areaLights.counts.x > 0u) {
        float areaT = 0.0f;
        float3 areaRad = float3(0.0f);
        float maxT = seen.distance < 0 ? f.sun.w : seen.distance;
        if (intersectAreaLights(origin, l, 0.0f, maxT, false, pdf, areaLights, areaT, areaRad, receiverMask)) {
            if (pathHasVolumes) areaRad *= volumeTransmittance(origin, l, 0.0f, areaT, volumeBatch, volumeTextures);
            return areaRad;
        }
    }
    if (seen.distance < 0) {
        if (e.width == 0 || submerged) return 0;
        float3 envRad = probeRadiance(l, f, panorama, 0) * powerWeight(pdf, environmentPDF(l, f, e, environmentDensity));
        if (pathHasVolumes) envRad *= volumeTransmittance(origin, l, 0.0f, f.sun.w, volumeBatch, volumeTextures);
        return envRad;
    }
    device const PathObject &d = objects[seen.instance];
    if (lights.total <= 0 || !any(d.object.emission.rgb > 0)) return 0;
    PathTriangle t = pathTriangle(d, seen.triangle, seen.bary);
    float density = emitterPDF(d, densities, lights.total, seen.triangle, seen.bary, cross(t.edge1, t.edge2), l,
                               seen.distance * seen.distance);
    float3 emitRad = pathEmission(d, t, seen.bary) * powerWeight(pdf, density);
    if (pathHasVolumes) emitRad *= volumeTransmittance(origin, l, 0.0f, seen.distance, volumeBatch, volumeTextures);
    return emitRad;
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
                        device const float *columns, device const float *density,
                        constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures,
                        thread uint &state,
                        thread PathDirectAOV *daov = nullptr) {
    float pdf = 0;
    float3 l = sampleEnvironment(f, e, rows, columns, density, state, pdf);
    if (pdf <= 0) return 0;
    if (pathHasAOVs && daov != nullptr) {
        float3 pass = 0, brdf = 0;
        float3 response = pathLight(s, p, face, v, l, f.sun.w, leaf, world, objects, volumeBatch, volumeTextures, nullptr, &pass, &brdf);
        float weight = continuation ? powerWeight(pdf, pathPDF(s, v, l)) : 1.0f;
        float3 incident = probeRadiance(l, f, panorama, 0) * (weight / pdf);
        float3 unlit = brdf * incident;
        float3 lit = response * incident;
        daov->unlitLuma += max(0.0f, aovLuma(unlit));
        daov->litLuma += max(0.0f, aovLuma(lit));
        daov->diffuse += directDiffuse(s, v, l, leaf, brdf) * incident * pass;
        return lit;
    }
    float3 response = pathLight(s, p, face, v, l, f.sun.w, leaf, world, objects, volumeBatch, volumeTextures);
    if (!any(response > 0)) return 0;
    float weight = continuation ? powerWeight(pdf, pathPDF(s, v, l)) : 1.0f;
    return response * probeRadiance(l, f, panorama, 0) * (weight / pdf);
}
"""
#endif
