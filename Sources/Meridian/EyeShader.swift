// Shared by rasterization, ray hits and desktop GL. The mesh normal belongs
// to the outside of the eye and remains the normal for glossy reflection.
@_spi(MeridianShaders) public let meridianEyeShader = """
struct IrisProjection {
    float2 uv;
    float3 profile;
    float transmission, roughness;
};
IrisProjection projectIris(float2 uv, float radius, float3 n, float3 v, float3 du, float3 dv,
                           float roughness, float footprint2) {
    IrisProjection eye;
    eye.uv = uv;
    eye.profile = float3(0);
    eye.transmission = 1.0f;
    eye.roughness = roughness;
    float3 u = unit(du - n * dot(n, du)), across = cross(n, u);
    float orientation = sign(dot(across, dv));
    if (orientation == 0.0f) return eye;
    float3 b = across * orientation;
    float2 q = (uv - 0.5f) / radius;
    float r = length(q);
    float2 axis = r > 0.0f ? q / r : float2(1, 0);
    float3 radial = u * axis.x + b * axis.y, side = b * axis.x - u * axis.y;
    float sine = min(r, 1.0f) * 0.65f, cosine = sqrt(1.0f - sine * sine);
    float3 gaze = n * cosine - radial * sine, plane = radial * cosine + n * sine;
    float3 right = plane * axis.x - side * axis.y, down = plane * axis.y + side * axis.x;
    float3 transmitted = refract(-v, n, 1.0f / 1.336f);
    float depth = 0.36f * max(0.0f, 1.0f - r * r);
    float path = min(0.46f, depth / max(0.25f, -dot(transmitted, gaze)));
    float2 shift = float2(dot(transmitted, right), dot(transmitted, down)) * path;
    eye.uv = uv + shift * radius;
    float2 hit = q + shift;
    float iris = 1.0f - smoothstep(0.88f, 1.04f, length(hit));
    float rim = smoothstep(0.80f, 0.98f, r) * (1.0f - smoothstep(1.0f, 1.15f, r));
    float white = smoothstep(1.0f, 1.26f, r);
    float3 inner = unit(gaze - (right * hit.x + down * hit.y) * 0.36f);
    eye.profile = inner * (1.0f + iris);
    eye.transmission = 1.0f + 0.15f * iris - 0.12f * rim - 0.14f * white;
    float film = roughness * (1.0f + 0.47f * white - 0.19f * rim);
    float alpha = film * film;
    float variance = min(0.0036f, 0.035f * footprint2 / (radius * radius));
    eye.roughness = sqrt(sqrt(alpha * alpha + variance));
    return eye;
}

float3 eyeDiffuseNormal(float3 n, float3 profile, float mask) {
    return unit(mix(n, unit(profile), saturate(length(profile) - 1.0f) * mask));
}
// A circular light of angular radius R has per-axis variance R²/16
// in half-vector space. Ray tracing samples the light disk directly.
float eyeSunRoughness(float roughness, float spread) {
    float a = roughness * roughness;
    return sqrt(sqrt(a * a + 0.0625f * spread * spread));
}
"""
