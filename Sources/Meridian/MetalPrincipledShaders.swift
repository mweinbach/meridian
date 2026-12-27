#if canImport(MetalKit)
/// Shared principled PBR BSDF math, mirrored from `PrincipledBSDF.swift`.
/// Included in `meridianMetalHead` so both the standalone principled raster
/// pipeline and the Metal path tracer share the exact same formulas.
let meridianPrincipledMath = """

float pbrSchlick(float cosT, float f0, float f90 = 1.0f) {
    return f0 + (f90 - f0) * fifth(1.0f - saturate(cosT));
}
float3 pbrSchlick3(float cosT, float3 f0, float3 f90) {
    return f0 + (f90 - f0) * fifth(1.0f - saturate(cosT));
}
float pbrFresnelDielectric(float cosI, float eta) {
    float c = saturate(cosI);
    float sin2T = eta * eta * max(0.0f, 1.0f - c * c);
    if (sin2T >= 1.0f) return 1.0f;
    float cosT = sqrt(1.0f - sin2T);
    float rs = (eta * c - cosT) / max(1e-6f, eta * c + cosT);
    float rp = (c - eta * cosT) / max(1e-6f, c + eta * cosT);
    return 0.5f * (rs * rs + rp * rp);
}
float3 pbrDielectricF0(float ior, float specular, float3 tint, thread float3 &f90) {
    float r = (ior - 1.0f) / (ior + 1.0f);
    f90 = float3(min(1.0f, specular));
    return min(float3(1.0f), (r * r * specular) * tint);
}
float pbrGGXVis(float nv, float a2) {
    return 0.5f / (nv + sqrt(a2 + (1.0f - a2) * nv * nv));
}
float pbrGGXPDF(float nh, float a2, float vis) {
    float d = (1.0f - nh * nh) + a2 * nh * nh;
    return a2 * vis / (M_PI_F * d * d);
}
float pbrGGXG1(float nl, float a2) {
    return 2.0f * nl / (nl + sqrt(a2 + (1.0f - a2) * nl * nl));
}
float2 pbrAnisoRoughness(float alpha, float anisotropy) {
    float aspect = sqrt(max(0.01f, 1.0f - 0.9f * saturate(anisotropy)));
    return float2(max(0.002f, alpha / aspect), max(0.002f, alpha * aspect));
}
float3x3 pbrTangentFrame(float3 n, float3 tangent, float rotation) {
    float3 proj = tangent - n * dot(tangent, n);
    float len2 = dot(proj, proj);
    float3 t0;
    if (len2 > 1e-10f && isfinite(len2)) {
        t0 = proj * rsqrt(len2);
    } else {
        float3 ref = abs(n.y) > 0.95f ? float3(1.0f, 0.0f, 0.0f) : float3(0.0f, 1.0f, 0.0f);
        t0 = unit(cross(ref, n));
    }
    float3 b0 = cross(n, t0);
    if (rotation == 0.0f) return float3x3(t0, b0, n);
    float phi = rotation * (2.0f * M_PI_F);
    float c = cos(phi), s = sin(phi);
    return float3x3(t0 * c + b0 * s, b0 * c - t0 * s, n);
}
float pbrGGXAnisoLambdaScale(float3 w, float3x3 frame, float2 a) {
    float wx = a.x * dot(w, frame[0]);
    float wy = a.y * dot(w, frame[1]);
    float wz = dot(w, frame[2]);
    return sqrt(wx * wx + wy * wy + wz * wz);
}
float2 pbrGGXAnisoEval(float3x3 frame, float nv, float nl, float3 l, float3 h, float2 a, float av) {
    float hx = dot(h, frame[0]) / a.x;
    float hy = dot(h, frame[1]) / a.y;
    float hz = max(0.0f, dot(h, frame[2]));
    float denom = hx * hx + hy * hy + hz * hz;
    float d = 1.0f / max(1e-20f, M_PI_F * a.x * a.y * denom * denom);
    float al = pbrGGXAnisoLambdaScale(l, frame, a);
    float factor = d * 0.5f * nl / max(1e-12f, nl * av + nv * al);
    float pdf = d * 0.5f / max(1e-12f, nv + av);
    return float2(factor, pdf);
}
constant float pbrGGXEssTable[289] = {
    \(PrincipledMath.ggxEssTable.map { String(format: "%.6ff", $0) }.joined(separator: ", "))
};
float pbrCatmullRom(float p0, float p1, float p2, float p3, float t) {
    float t2 = t * t, t3 = t2 * t;
    return 0.5f * ((2.0f * p1) + (p2 - p0) * t
        + (2.0f * p0 - 5.0f * p1 + 4.0f * p2 - p3) * t2
        + (3.0f * p1 - p0 - 3.0f * p2 + p3) * t3);
}
float pbrGGXEssRow(int rj, int ix, float fx) {
    int base = rj * 17;
    float p1 = pbrGGXEssTable[base + ix], p2 = pbrGGXEssTable[base + ix + 1];
    float p0 = ix > 0 ? pbrGGXEssTable[base + ix - 1] : 2.0f * p1 - p2;
    float p3 = ix + 2 < 17 ? pbrGGXEssTable[base + ix + 2] : 2.0f * p2 - p1;
    return pbrCatmullRom(p0, p1, p2, p3, fx);
}
float pbrGGXDirectionalAlbedo(float mu, float alpha) {
    float r = sqrt(saturate(alpha));
    float u = sqrt(saturate(mu));
    float denom = u + r;
    float q = denom > 1e-6f ? saturate((u / denom) * (1.0f + r)) : 1.0f;
    float x = q * 16.0f, y = r * 16.0f;
    int ix = clamp(int(x), 0, 15);
    int iy = clamp(int(y), 0, 15);
    float fx = x - float(ix), fy = y - float(iy);
    float r1 = pbrGGXEssRow(iy, ix, fx), r2 = pbrGGXEssRow(iy + 1, ix, fx);
    float r0 = iy > 0 ? pbrGGXEssRow(iy - 1, ix, fx) : 2.0f * r1 - r2;
    float r3 = iy + 2 < 17 ? pbrGGXEssRow(iy + 2, ix, fx) : 2.0f * r2 - r1;
    return clamp(pbrCatmullRom(r0, r1, r2, r3, fy) * 1.0007f, 0.05f, 1.0f);
}
float3 pbrMSCompensation(float3 f0, float mu, float alpha) {
    float ess = pbrGGXDirectionalAlbedo(mu, alpha);
    return float3(1.0f) + f0 * ((1.0f / ess) - 1.0f);
}
float pbrSheenAlpha(float roughness) {
    return max(0.07f, roughness * roughness);
}
float pbrCharlieL(float x, float alpha) {
    float s = 1.0f - saturate(alpha);
    float r = 1.0f - s * s;
    float a = mix(25.3245f, 21.5473f, r);
    float b = mix(3.32435f, 3.82987f, r);
    float c = mix(0.16801f, 0.19823f, r);
    float d = mix(-1.27393f, -1.97760f, r);
    float e = mix(-4.85967f, -4.32054f, r);
    return a / (1.0f + b * powr(max(1e-5f, x), c)) + d * x + e;
}
float pbrCharlieLambda(float cosT, float alpha) {
    float c = saturate(cosT);
    if (c < 0.5f) return exp(pbrCharlieL(c, alpha));
    return exp(2.0f * pbrCharlieL(0.5f, alpha) - pbrCharlieL(1.0f - c, alpha));
}
float pbrCharlie(float rawNV, float rawNL, float nh, float alpha) {
    float nv = max(0.002f, rawNV), nl = max(0.002f, rawNL);
    float invR = 1.0f / alpha;
    float sin2H = max(1.0f - nh * nh, 0.0078125f);
    float dist = (2.0f + invR) * powr(sin2H, 0.5f * invR) / (2.0f * M_PI_F);
    float lv = pbrCharlieLambda(nv, alpha);
    float g = 1.0f - nl;
    float g2 = g * g, g4 = g2 * g2;
    float ll = powr(pbrCharlieLambda(nl, alpha), 1.0f + 2.0f * g4 * g4);
    return dist / max(1e-5f, (1.0f + lv + ll) * 4.0f * nv);
}
constant float pbrSheenAlphas[6] = {0.07f, 0.15f, 0.30f, 0.50f, 0.75f, 1.00f};
constant float pbrSheenTable[36] = {
    0.8349f, 0.6239f, 0.3197f, 0.1237f, 0.0347f, 0.0151f,
    0.7319f, 0.6113f, 0.3798f, 0.1992f, 0.0790f, 0.0201f,
    0.7295f, 0.6520f, 0.4525f, 0.2830f, 0.1468f, 0.0485f,
    0.7942f, 0.7296f, 0.5305f, 0.3587f, 0.2121f, 0.0944f,
    0.8627f, 0.7987f, 0.5924f, 0.4161f, 0.2641f, 0.1404f,
    0.8651f, 0.8044f, 0.6044f, 0.4349f, 0.2883f, 0.1695f
};
float pbrSheenAlbedo(float nv, float alpha) {
    float u = sqrt(saturate(nv)) * 5.0f;
    uint c0 = min(4u, uint(u));
    float fu = u - float(c0);
    uint r0 = 0;
    while (r0 < 4u && alpha > pbrSheenAlphas[r0 + 1u]) ++r0;
    float lo = pbrSheenAlphas[r0], hi = pbrSheenAlphas[r0 + 1u];
    float fv = saturate((alpha - lo) / (hi - lo));
    uint i0 = r0 * 6u + c0, i1 = i0 + 6u;
    float top = mix(pbrSheenTable[i0], pbrSheenTable[i0 + 1u], fu);
    float bot = mix(pbrSheenTable[i1], pbrSheenTable[i1 + 1u], fu);
    return min(1.0f, mix(top, bot, fv));
}
float3 pbrSubsurfaceAlbedo(float3 color) {
    float3 a = clamp(color, 0.0f, 0.999f);
    float3 a2 = a * a;
    return 1.0f - exp(-5.09406f * a + 2.61188f * a2 - 4.31805f * a2 * a);
}
float3 pbrExtinction(float3 attColor, float attDist, bool thinWalled) {
    if (thinWalled || attDist <= 0.0f) return float3(0.0f);
    return -log(max(float3(1e-4f), attColor)) / attDist;
}
float3 pbrShadowPass(Object o, float cosTheta, float opScale = 1.0f, float trScale = 1.0f) {
    float op = o.lights.w * opScale;
    float pass = max(0.0f, 1.0f - op);
    float kind = o.material.x;
    bool allow = kind != glassKind && kind != waterKind && kind != liquidKind;
    float tr = allow ? o.pbr3.x * trScale * (1.0f - o.color.w) : 0.0f;
    if (tr <= 0.0f) return float3(pass);
    float ior = o.pbr0.y;
    float f = pbrFresnelDielectric(abs(cosTheta), 1.0f / ior);
    bool thin = (uint(o.lights.z) & 64u) != 0u;
    float3 c = saturate(o.color.rgb);
    float3 tint = thin ? c : sqrt(c);
    if (!thin && o.pbr3.y > 0.0f) {
        float3 sigma = pbrExtinction(o.pbr4.xyz, o.pbr3.y, false);
        float avgScale = (abs(o.scale.x) + abs(o.scale.y) + abs(o.scale.z)) * (1.0f / 3.0f);
        float halfChord = clamp(0.5f * avgScale, 0.05f, 4.0f);
        tint *= exp(-sigma * halfChord);
    }
    return float3(pass) + tint * (op * tr * (1.0f - f));
}
"""

func meridianPrincipledRaster(area: Bool = false, volumes: Bool = false) -> String {
    """

float3 pbrEnv(float3 r, float roughness, constant Frame &f, texture2d<float> panorama) {
    if (f.probeGain.w >= 0.0f) {
        float lod = f.probeGain.w + 2.0f * log2(max(0.02f, roughness)) - 1.4f;
        return probeRadiance(r, f, panorama, lod);
    }
    return reflectedSky(r, roughness, f.sun.xyz, smoothstep(0.0f, 0.40f, f.sun.y));
}
float3 pbrAmbient(float3 dir, constant Frame &f) {
    if (f.probeGain.w >= 0.0f) return probeDiffuse(dir, f);
    float sky = saturate(0.5f + 0.5f * dir.y);
    float3 a = mix(float3(0.103f, 0.075f, 0.051f), float3(0.276f, 0.335f, 0.54f), sky);
    float bounce = saturate(dot(dir.xz, f.sun.xz)) * (1.0f - sky);
    return a + f.radiance.xyz * (0.023f * bounce * saturate(f.sun.y));
}

float3 pbrRasterBRDF(float3 n, float3 v, float3 l, float nv, float visible,
                     float3 diffuseKD, float3 f0Base, float3 f90Base,
                     float aB2, float visB, float3x3 anisoFrame, float2 anisoA, float avB,
                     bool useAnisoOrMS, float3 msScale, float tr, float eta,
                     float coat, float aC2, float visC,
                     float3 sheenColor, float alphaS, float belowCoat, float sheenAtten,
                     bool hasSSS, float sss, float3 wrap, float3 wrapDenom, float3 sssThrough, bool thinWalled) {
    float nl = dot(n, l);
    float3 baseOut = float3(0.0f);
    if (hasSSS) {
        float3 scatter = max(float3(0.0f), wrap + nl) / wrapDenom;
        float front = max(0.0f, nl);
        float tBack = smoothstep(-0.25f, 0.25f, nl);
        float wrapVis = 0.35f * (1.0f - tBack) + visible * (0.65f + 0.35f * tBack);
        float3 diffLobe = mix(float3(front * visible), scatter * wrapVis, sss);
        float fwd = saturate(-dot(v, l));
        float backTerm = saturate(-nl + 0.35f) * (0.25f + 0.75f * fwd * fwd * fwd);
        float litVis = mix(1.0f, visible, 0.35f);
        float backVis = mix(0.65f, litVis, tBack);
        float3 backLobe = sssThrough * (backTerm * (thinWalled ? 0.65f : 0.45f) * sss * backVis);
        baseOut += diffuseKD * ((diffLobe + backLobe) / M_PI_F);
    } else if (nl > 0.0f) {
        baseOut += diffuseKD * (nl * visible / M_PI_F);
    }
    float3 coatOut = float3(0.0f);
    float3 sheenOut = float3(0.0f);
    if (nl > 0.0f && visible > 0.0f) {
        float3 h = unit(v + l);
        float nh = saturate(dot(n, h));
        float vh = saturate(dot(v, h));
        float sFactor;
        if (useAnisoOrMS) {
            sFactor = pbrGGXAnisoEval(anisoFrame, nv, nl, l, h, anisoA, avB).x;
        } else {
            sFactor = pbrGGXPDF(nh, aB2, visB) * pbrGGXG1(nl, aB2);
        }
        float3 fB = pbrSchlick3(vh, f0Base, f90Base);
        baseOut += fB * msScale * (sFactor * visible);
        if (tr > 0.0f) {
            float fg = pbrFresnelDielectric(vh, eta);
            baseOut += float3(tr * fg * sFactor * visible);
        }
        if (coat > 0.0f) {
            float cPDF = pbrGGXPDF(nh, aC2, visC);
            float g1C = pbrGGXG1(nl, aC2);
            float fc = pbrSchlick(vh, 0.04f);
            coatOut = float3(coat * fc * cPDF * g1C * visible);
        }
        if (any(sheenColor > 0.0f)) {
            sheenOut = sheenColor * (pbrCharlie(nv, nl, nh, alphaS) * visible);
        }
    }
    return baseOut * belowCoat + coatOut * sheenAtten + sheenOut;
}

float4 pbrRasterSurface(Surface in, float3 rawBase, float metalness, float rawRough, float3 n, float3 geom,
                        float occlusion, float3 v, float visibility, constant Frame &f, constant Object &o,
                        texture2d<float> atlas, texture2d<float> panorama, texture2d<float> backdrop,
                        float3 glow, float3 extraEmit, float4 pbrMap\(area ? ", constant AreaLights &areaLights, depth2d<float> localShadows" : "")\(volumes ? ", constant VolumeBatch &volumeBatch, array<texture3d<float>, 8> volumeTextures" : "")) {
    if (dot(n, v) < 0.0f) n = -n;
    if (dot(geom, v) < 0.0f) geom = -geom;
    float nv = max(0.001f, dot(n, v));
    uint pbrFlags = uint(o.lights.z);
    float specular = o.pbr0.x, ior = o.pbr0.y, coat = o.pbr0.z * pbrMap.x, coatRough = o.pbr0.w;
    float3 specTint = o.pbr1.xyz;
    float sheen = o.pbr1.w * pbrMap.y;
    float3 sheenTint = o.pbr2.xyz;
    float sheenRough = o.pbr2.w;
    float transmission = o.pbr3.x * pbrMap.z, attDist = o.pbr3.y, sss = o.pbr3.z, sssScale = o.pbr3.w;
    float3 attColor = o.pbr4.xyz;
    float3 sssRadius = float3(o.pbr4.w, o.pbr5.x, o.pbr5.y);
    float2 anisoPair = unpack_unorm2x16_to_float(o.anisoPacked);
    float anisotropy = anisoPair.x, anisoRot = anisoPair.y;
    bool thinWalled = (pbrFlags & 64u) != 0u;
    bool useAniso = (pbrFlags & 128u) != 0u && anisotropy > 0.0f;
    bool useMS = (pbrFlags & 256u) != 0u;
    float opacity = o.lights.w * pbrMap.w;

    float3 f90D;
    float3 f0D = pbrDielectricF0(ior, specular, specTint, f90D);
    float diel = 1.0f - metalness;
    float tr = diel * transmission;
    float opDiel = diel * (1.0f - transmission);
    float3 f0Base = rawBase * metalness + f0D * opDiel;
    float3 f90Base = float3(metalness) + f90D * opDiel;
    float3 fDielNV = pbrSchlick3(nv, f0D, f90D);
    float3 diffuseKD = rawBase * opDiel * (1.0f - fDielNV);
    float baseR = max(0.02f, rawRough);
    float alphaB = max(0.002f, baseR * baseR), aB2 = alphaB * alphaB;
    float visB = pbrGGXVis(nv, aB2);
    float3 meshTangent = float3(0.0f);
    if (useAniso) {
        float3 dpx = dfdx(in.relative), dpy = dfdy(in.relative);
        float2 du = dfdx(in.uv), dv = dfdy(in.uv);
        float det = du.x * dv.y - du.y * dv.x;
        if (abs(det) > 1e-12f) meshTangent = (dpx * dv.y - dpy * du.y) / det;
    }
    float3x3 anisoFrame = useAniso ? pbrTangentFrame(n, meshTangent, anisoRot) : pbrTangentFrame(n, float3(0.0f), 0.0f);
    float2 anisoA = useAniso ? pbrAnisoRoughness(alphaB, anisotropy) : float2(alphaB);
    float avB = useAniso ? pbrGGXAnisoLambdaScale(v, anisoFrame, anisoA) : sqrt(aB2 + (1.0f - aB2) * nv * nv);
    float specSumW = metalness + opDiel;
    float3 f0Eff = specSumW > 1e-6f ? f0Base / specSumW : float3(0.0f);
    float3 msScale = useMS ? pbrMSCompensation(f0Eff, nv, alphaB) : float3(1.0f);
    bool useAnisoOrMS = useAniso || useMS;
    float eta = 1.0f / ior;

    float coatR = max(0.02f, coatRough);
    float alphaC = max(0.002f, coatR * coatR), aC2 = alphaC * alphaC;
    float visC = pbrGGXVis(nv, aC2);
    float coatFnv = coat > 0.0f ? pbrSchlick(nv, 0.04f) : 0.0f;
    float coatAtten = max(0.0f, 1.0f - coat * coatFnv);

    float alphaS = pbrSheenAlpha(sheenRough);
    float3 sheenColor = sheenTint * sheen;
    float eSheen = sheen > 0.0f ? pbrSheenAlbedo(nv, alphaS) : 0.0f;
    float sheenPeak = max(sheenColor.x, max(sheenColor.y, sheenColor.z));
    float sheenAtten = max(0.0f, 1.0f - sheenPeak * eSheen);
    float belowCoat = sheenAtten * coatAtten;

    bool hasSSS = sss > 0.0f && opDiel > 0.0f;
    float3 mfp = max(float3(1e-4f), sssRadius * sssScale);
    float3 wrap = sssScale > 0.0f ? clamp(mfp * 4.5f, 0.05f, 0.85f) : float3(0.0f);
    float3 wrapDenom = (1.0f + wrap) * (1.0f + wrap);
    float3 sssThrough = mfp / (mfp + 0.06f);

    float3 ambient = pbrAmbient(n, f);
    if (hasSSS) ambient = mix(ambient, 0.5f * (ambient + pbrAmbient(-n, f)), sss * 0.55f);
    if (o.material.w > 0.0f) ambient = tracedAmbient(ambient, in.relative, geom, o, atlas);

    float3 refl = reflect(-v, n);
    float3 envBase = pbrEnv(refl, baseR, f, panorama);
    float3 filteredBase = mix(envBase, ambient, baseR * baseR);
    float g = fifth(1.0f - saturate(nv));
    float3 envFBase = mix(f0Base, max(f90Base * (1.0f - baseR), f0Base), g);
    float3 envSpec = filteredBase * envFBase * (1.0f - 0.56f * baseR) * msScale;
    float3 indirectBase = ambient * diffuseKD + envSpec;
    if (tr > 0.0f) {
        float fgNV = pbrFresnelDielectric(nv, eta);
        indirectBase += envBase * (tr * fgNV * (1.0f - 0.35f * baseR));
    }
    float3 lit = indirectBase * belowCoat;
    if (coat > 0.0f) {
        float3 envCoat = pbrEnv(refl, coatR, f, panorama);
        float3 filtCoat = mix(envCoat, ambient, coatR * coatR);
        float cF = 0.04f + max(0.0f, 0.96f - coatR) * g;
        lit += filtCoat * (sheenAtten * coat * cF * (1.0f - 0.56f * coatR));
    }
    if (sheen > 0.0f) {
        float3 envSheen = mix(pbrEnv(refl, max(0.35f, sheenRough), f, panorama), ambient, 0.45f);
        lit += sheenColor * envSheen * eSheen;
    }
    lit *= occlusion;

    lit += pbrRasterBRDF(n, v, f.sun.xyz, nv, visibility, diffuseKD, f0Base, f90Base, aB2, visB,
                         anisoFrame, anisoA, avB, useAnisoOrMS, msScale, tr, eta,
                         coat, aC2, visC, sheenColor, alphaS, belowCoat, sheenAtten,
                         hasSSS, sss, wrap, wrapDenom, sssThrough, thinWalled) * f.radiance.xyz;
    uint2 tile = min(uint2(15, 8), uint2(in.clip.xy * f.viewport.xy * float2(16.0f, 9.0f)));
    uint mask = f.tiles[tile.y * 16 + tile.x];
\(area ? "    LocalShadowVis localVis = evalLocalShadows(in.relative, geom, areaLights, localShadows);\n" : "")    while (mask != 0) {
        uint i = ctz(mask);
        mask &= mask - 1;
\(area ? "        if (areaLights.counts.w != 0u && !lightLinked(pointLinkBit(i, areaLights), o.lightMask)) continue;\n" : "")        float4 light = f.lights[i].position;
        float3 delta = light.xyz - in.relative;
        float d2 = dot(delta, delta), fade = 1.0f - saturate(d2 * light.w);
        if (fade <= 0.0f || d2 < 1e-12f) continue;
        float3 l = unit(delta);
        float cone = spotWeight(f.lights[i], l);
        if (cone > 0.0f) {
            lit += pbrRasterBRDF(n, v, l, nv, \(area ? "pointLocalShadow(i, areaLights, localVis)" : "1.0f")\(volumes ? " * volumeTransmittance(in.relative, l, 0.0f, sqrt(d2), volumeBatch, volumeTextures)" : ""), diffuseKD, f0Base, f90Base, aB2, visB,
                                 anisoFrame, anisoA, avB, useAnisoOrMS, msScale, tr, eta,
                                 coat, aC2, visC, sheenColor, alphaS, belowCoat, sheenAtten,
                                 hasSSS, sss, wrap, wrapDenom, sssThrough, thinWalled)
                * f.lights[i].power.xyz * (cone * fade * fade / max(0.01f, d2));
        }
    }
\(area ? """
    if (areaLights.counts.x > 0u) {
        lit += areaLightPrincipled(n, v, in.relative, nv, diffuseKD, f0Base, f90Base, alphaB, aB2, visB,
                                   tr, eta, coat, alphaC, aC2, visC, sheenColor, alphaS, belowCoat, sheenAtten,
                                   areaLights, localVis, o.lightMask);
    }
""" : "")
    lit += extraEmit * belowCoat + o.emission.xyz * glow;

    float z = clamp(dot(in.relative, f.forward.xyz), 0.0001f, 65504.0f);
    float3 transmitted = float3(0.0f);
    float transWeight = 0.0f;
    bool hasBack = backdrop.get_width() > 1u;
    if (tr > 0.0f) {
        float fgNV = pbrFresnelDielectric(nv, eta);
        transWeight = tr * (1.0f - fgNV) * belowCoat;
        float3 tint = saturate(rawBase);
        float avgScale = (abs(o.scale.x) + abs(o.scale.y) + abs(o.scale.z)) * (1.0f / 3.0f);
        if (!thinWalled && attDist > 0.0f) {
            float chord = avgScale * max(0.35f, nv) * 1.4f;
            tint *= exp(-pbrExtinction(attColor, attDist, false) * chord);
        }
        float3 behind;
        if (hasBack) {
            constexpr sampler clampLin(coord::normalized, address::clamp_to_edge, filter::linear);
            float2 uv = in.clip.xy * f.viewport.xy;
            float2 at = uv;
            if (!thinWalled) {
                float3 refr = refract(-v, n, eta);
                if (dot(refr, refr) < 1e-6f) refr = -v;
                float2 q = screenPoint(in.relative + refr * (avgScale * 0.65f * nv), f);
                if (all(q > 0.0f) && all(q < 1.0f)) {
                    uint2 px = uint2(q * float2(backdrop.get_width(), backdrop.get_height()));
                    if (abs(backdrop.read(px).w) > z) at = q;
                }
            }
            float4 center = backdrop.sample(clampLin, at, level(0));
            float focal = 0.5f / (f.viewport.y * f.up.w);
            float spread = 0.105f * rawRough * rawRough;
            float radius = min(11.0f, focal * spread * saturate(1.0f - z / max(z, abs(center.w))));
            behind = paneSample(backdrop, f.viewport.xy, z, at, radius, center);
            transmitted = behind * (tint * transWeight);
        } else {
            float3 refr = thinWalled ? -v : refract(-v, n, eta);
            if (dot(refr, refr) < 1e-6f) refr = -v;
            lit += pbrEnv(refr, baseR, f, panorama) * (tint * transWeight);
            transWeight = 0.0f;
        }
    }

    float height = max(0.0f, f.origin.y + 0.5f * in.relative.y);
    float density = max(0.0f, f.radiance.w) * exp(-height * 0.0048f);
    float cameraDistance = viewDistance(in.relative,f);
    float opticalDepth = density * cameraDistance;
    float airTrans = exp(-opticalDepth);
    float mu = saturate(dot(-v, f.sun.xyz));
    float3 haze = skylight(-v, mu, smoothstep(0.0f, 0.40f, f.sun.y));
    haze += f.radiance.xyz * (0.045f * powr(mu, 64.0f));
    haze *= mix(float3(0.47f, 0.59f, 0.76f), float3(1.0f), smoothstep(0.0f, 1.8f, opticalDepth));
    if (f.probeGain.w >= 0.0f) {
        haze = probeSky(-v, f, panorama, 5.0f);
        if (f.diffuse[0].w > 0.0f && airTrans < 0.92f) {
            haze = mix(haze, skyBackground(-v, f, panorama), smoothstep(0.08f, 0.86f, 1.0f - airTrans));
        }
    }
    float3 fog = (haze * (1.0f - airTrans) + scatteredLight(float3(0.0f), -v, cameraDistance, f)) * (1.0f - transWeight);
    float3 color = lit * airTrans + fog + transmitted;
    if (opacity < 0.999f && hasBack) {
        float3 same = backdrop.read(uint2(in.clip.xy)).rgb;
        color = mix(same, color, opacity);
    }
    return float4(min(color, float3(65504.0f)), z);
}
"""
}

func meridianPrincipledFragment(emitters: Bool, area: Bool = false, volumes: Bool = false) -> String {
    let emitterArgs = emitters ? """
constant Emitters &e [[buffer(3)]], depth2d<float> emitterShadows [[texture(12)]],
                        texture2d_array<float> emitterTiles [[texture(13)]],
""" : ""
    let emitterEval = emitters ? """
    if (e.header.x > 0) {
        Finish s = {rawBase * (1.0f - metalness), n, mix(float3(0.04f), rawBase, metalness),
                    clamp(rawRough, 0.05f, 1.0f), occlusion, o.material.x, 1.0f, float3(0)};
        extraEmit = emitterLight(s, v, in.relative, geom, in.clip.xy, f, o, e, emitterShadows, emitterTiles);
    }
""" : ""
    return """

fragment float4 \(emitters ? "surfaceLitPrincipled" : "surfacePrincipled")\(area ? "Area" : "")(Surface in [[stage_in]],
                        \(ShaderGraph.fragmentBindings),
                        constant Frame &f [[buffer(1)]], constant Object &o [[buffer(2)]],
                        \(emitterArgs)\(area ? """
constant AreaLights &areaLights [[buffer(5)]], depth2d<float> localShadows [[texture(14)]],
                        
""" : "")
                        texture2d<float> albedo [[texture(0)]], texture2d<float> normals [[texture(1)]],
                        texture2d<float> orm [[texture(2)]], depth2d<float> shadowMap [[texture(3)]],
                        texture2d<float> mirror [[texture(4)]], texture2d<float> atlas [[texture(5)]],
                        texture2d<float> panorama [[texture(6)]], texture2d<float> backdrop [[texture(7)]],
                        texture2d<float> exits [[texture(8)]], depth2d<float> wideShadow [[texture(9)]],
                        texture2d<float> shoreline [[texture(10)]], texture2d<float> emissive [[texture(11)]],
                        texture2d<float> clearcoatMap [[texture(15)]], texture2d<float> sheenMap [[texture(16)]],
                        texture2d<float> transmissionMap [[texture(17)]], texture2d<float> opacityMap [[texture(18)]]\(volumes ? ",\n                        constant VolumeBatch &volumeBatch [[buffer(6)]], array<texture3d<float>, 8> volumeTextures [[texture(19)]]" : "")) {
    if (f.effects.y > 0 && in.relative.y + f.effects.x < 0) discard_fragment();
    float4 texel = albedo.sample(tiled, in.uv);
    if (texel.a < o.material.y) discard_fragment();
    float4 factors = o.material.z > 0 ? orm.sample(tiled, in.uv) : float4(1);
    float3 glow = max(float3(0), emissive.sample(tiled, in.uv).rgb);
    float3 v = -viewDirection(in.relative,f);
    float3 geom = unit(in.normal);
    float3 n = geom;
    GraphSurface graph = evaluateGraph(sgCode, sgImage0, sgImage1, sgImage2, sgImage3, in.uv, dot(geom,v), o.emission.w, o.color.w);
    float rawRough = saturate(graph.rough * factors.g);
    if (o.inverseScale.w > 0) {
        float3 sample = normals.sample(tiled, in.uv).rgb * 2.0f - 1.0f;
        n = mappedNormal(in, geom, sample);
        rawRough = filteredRoughness(rawRough, sample);
    }
    float3 rawBase = o.color.xyz * graph.tint * texel.rgb;
    float metalness = saturate(graph.metal * factors.b);
    float occlusion = saturate(factors.r);
    float visibility = sunlight(in.relative, n, f, shadowMap, wideShadow, 0.0f, false);\(volumes ? "\n    if (visibility > 0.0f) visibility *= volumeTransmittance(in.relative + geom * 0.001f, f.sun.xyz, 0.0f, 1e20f, volumeBatch, volumeTextures);" : "")
    uint pbrFlags = uint(o.lights.z);
    float4 pbrMap = float4(1.0f);
    if ((pbrFlags & 512u) != 0u) pbrMap.x = saturate(clearcoatMap.sample(tiled, in.uv).r);
    if ((pbrFlags & 1024u) != 0u) pbrMap.y = saturate(sheenMap.sample(tiled, in.uv).r);
    if ((pbrFlags & 2048u) != 0u) pbrMap.z = saturate(transmissionMap.sample(tiled, in.uv).r);
    if ((pbrFlags & 4096u) != 0u) pbrMap.w = saturate(opacityMap.sample(tiled, in.uv).r);
    float3 extraEmit = float3(0.0f);
\(emitterEval)    return pbrRasterSurface(in, rawBase, metalness, rawRough, n, geom, occlusion, v,
                            visibility, f, o, atlas, panorama, backdrop, glow, extraEmit, pbrMap\(area ? ", areaLights, localShadows" : "")\(volumes ? ", volumeBatch, volumeTextures" : ""));
}
"""
}

/// Standalone pipeline source for draws with active principled PBR material layers.
/// Compiled lazily so the legacy `surface` pipeline stays untouched and compact.
let meridianPrincipledSource = meridianMetalHead + meridianPrincipledRaster(area: false)
    + meridianPrincipledFragment(emitters: false)
    + meridianPrincipledFragment(emitters: true)
#endif
