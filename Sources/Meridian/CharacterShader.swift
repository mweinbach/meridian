// Shared by rasterization, hardware paths and the desktop GLSL backend.
// Input V runs from tip to root. The CPU counterpart is CharacterLighting.
@_spi(MeridianShaders) public let meridianCharacterShader = """
float3 fiberDirection(float3 dpdv, float3 n) {
    float3 axis = n * dot(n, dpdv) - dpdv;
    if (dot(axis, axis) < 1e-16f) {
        float3 ref = abs(n.y) > 0.95f ? float3(1, 0, 0) : float3(0, 1, 0);
        axis = cross(n, cross(ref, n));
    }
    return unit(axis);
}
// SkinFilm packs the area fraction, reduction in GGX alpha and interface F0.
// Carry the slope difference so later normal filtering broadens both lobes.
float3 makeSkinFilm(float3 controls, float potential, float roughness, float up) {
    float oil = saturate((controls.x + controls.y * potential) * (1.2f - 0.5f * roughness));
    float water = controls.z * (0.27f + 0.73f * saturate(up));
    float coat = max(0.17f, roughness * (0.79f - 0.18f * oil - 0.20f * water));
    return float3(mix(0.065f + 0.40f * oil, 0.82f, water),
                  max(0.0f, roughness * roughness - coat * coat), mix(0.035f, 0.0204f, water));
}
float skinAlpha(float broad, float3 film) {
    return max(0.17f * 0.17f, broad - film.y);
}
float skinGGX(float alpha, float nv, float nl, float nh) {
    float a2 = alpha * alpha, d = (1.0f - nh * nh) + a2 * nh * nh;
    float g = nl * sqrt(a2 + (1.0f - a2) * nv * nv) + nv * sqrt(a2 + (1.0f - a2) * nl * nl);
    return 0.5f * a2 * nl / (3.14159265f * d * d * max(0.000001f, g));
}
float3 skinIndirect(float3 film, float3 base, float3 ambient, float3 env, float3 reflected,
                    float nv, float roughness, float coat) {
    float edge = pow(1.0f - saturate(nv), 5.0f);
    float broad = (1.0f - film.x) * (0.028f + max(0.0f, 0.972f - roughness) * edge) * (1.0f - 0.56f * roughness);
    float narrow = film.x * (film.z + max(0.0f, 1.0f - coat - film.z) * edge) * (1.0f - 0.56f * coat);
    return ambient * base * (1.0f - broad - narrow)
        + mix(env, ambient, roughness * roughness) * broad + mix(reflected, ambient, coat * coat) * narrow;
}
float3 characterResponse(float3 standard, float3 base, float3 n, float3 v, float3 l,
                         float roughness, float kind, float mask, float3 profile) {
    if (kind < 4.0f || kind == 6.0f || kind > 8.0f || mask <= 0.0f) return standard;
    float nl = dot(n, l), front = saturate(nl), forwardLight = saturate(-dot(v, l));
    float back = saturate(-nl) * forwardLight * forwardLight;
    if (kind == 4.0f) {
        float3 wrap = float3(0.48f, 0.24f, 0.12f);
        float3 scatter = max(float3(0), wrap + nl) / ((1.0f + wrap) * (1.0f + wrap));
        float3 through = float3(0.42f, 0.085f, 0.035f) * back;
        if (profile.x > 0.0f) {
            float3 wrapped = scatter + through * saturate(1.0f - max(base.x, max(base.y, base.z)));
            float3 diffuse = base * (0.18f * front + 0.82f * wrapped);
            float nv = max(0.001f, dot(n, v));
            float escape = (0.972f - profile.x * (profile.z - 0.028f)) * (1.0f - pow(1.0f - saturate(nv), 5.0f));
            float3 lit = diffuse * (escape / 3.14159265f);
            if (front > 0.0f) {
                float3 h = unit(v + l);
                float grazing = pow(1.0f - saturate(dot(v, h)), 5.0f);
                float broad = (1.0f - profile.x) * (0.028f + 0.972f * grazing);
                float film = profile.x * mix(profile.z, 1.0f, grazing);
                float nh = saturate(dot(n, h)), a = roughness * roughness;
                lit += broad * skinGGX(a, nv, front, nh) + film * skinGGX(skinAlpha(a, profile), nv, front, nh);
            }
            return mix(standard, lit, mask);
        }
        float3 diffuse = scatter - front + through;
        return max(float3(0), standard + base * diffuse * (0.82f * mask / 3.14159265f));
    }
    float3 h = unit(v + l);
    if (kind == 8.0f) {
        bool cornea = dot(profile, profile) > 0.0f;
        float nv = max(0.001f, dot(n,v)), nh = saturate(dot(n,h));
        float a = max(cornea ? 0.015f : 0.025f, roughness * roughness), a2 = a * a;
        float d = 1.0f - nh * nh + a2 * nh * nh;
        float f0 = cornea ? 0.021f : 0.025f;
        float fresnel = f0 + (1.0f - f0) * pow(1.0f - saturate(dot(v,h)), 5.0f);
        float vSmith = front * sqrt(a2 + (1.0f-a2)*nv*nv) + nv * sqrt(a2 + (1.0f-a2)*front*front);
        float specular = min(32.0f, fresnel * front * a2 / (6.2831853f * d*d * max(0.001f,vSmith)));
        float cosine = saturate((nl + 0.14f) / 1.14f);
        if (cornea) {
            float eta = 1.0f / 1.336f;
            float inside = sqrt(1.0f - eta * eta * (1.0f - front * front));
            float3 innerLight = l * eta + n * (inside - eta * front);
            float3 iris = unit(profile);
            float focus = clamp(1.0f + 0.55f * (dot(iris, l) - nl), 0.72f, 1.30f);
            float incidence = saturate(dot(iris, innerLight)) * (front / inside) * focus;
            cosine = mix(cosine, incidence, saturate(length(profile) - 1.0f));
        }
        float3 diffuse = base * ((1.0f-fresnel) * cosine / 3.14159265f);
        return mix(standard, diffuse + specular, mask);
    }
    if (kind == 7.0f) {
        float nh = saturate(dot(n,h)), nv = saturate(dot(n,v));
        float power = 1.0f / max(0.08f, roughness);
        float distribution = (2.0f + power) * pow(1.0f - nh * nh, 0.5f * power) / 6.2831853f;
        float sheen = front * distribution / max(0.004f, 4.0f * (front + nv - front * nv));
        float3 tint = float3(0.18f) + base * 0.82f;
        return standard + mask * (tint * (0.42f * sheen) + base * (0.13f * back));
    }
    float3 strand = profile;
    float th = dot(strand, h), nh = dot(n, h);
    float primary = th + 0.075f * nh, secondary = th - 0.18f * nh;
    float sharpness = 14.0f + 122.0f * (1.0f - roughness) * (1.0f - roughness);
    float glint = exp2(-sharpness * primary * primary);
    float tint = exp2(-sharpness * 0.32f * secondary * secondary);
    float tl = dot(strand, l), crossLight = sqrt(saturate(1.0f - tl * tl));
    float3 sheen = (float3(0.008f) + base * 0.17f) * glint + base * (0.16f * tint);
    float3 fiber = base * ((0.68f * front + 0.32f * crossLight + 0.48f * back) / 3.14159265f);
    return mix(standard, fiber + sheen * (front * crossLight), mask);
}
float filteredRoughness(float roughness, float3 m) {
    float variance = min(0.18f, 0.45f * max(0.0f, 1.0f - length(m)));
    return sqrt(saturate(roughness * roughness + variance));
}
"""
