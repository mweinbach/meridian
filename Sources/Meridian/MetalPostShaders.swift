#if canImport(MetalKit)
let meridianPostSource = """

constexpr sampler postLinear(coord::normalized, address::clamp_to_edge, filter::linear);

fragment float4 copyBackdrop(Screen in [[stage_in]], texture2d<float, access::read> image [[texture(0)]]) {
    return image.read(uint2(in.clip.xy));
}

fragment float copyContactDepth(Screen in [[stage_in]], depth2d<float> depth [[texture(0)]]) {
    return depth.read(uint2(in.clip.xy));
}

constant float2 lensDisk[20] = { \(meridianOpticalTaps) };

// The HDR alpha is half precision. At long focal lengths its quantization
// steps look like tiny ridges to an occlusion probe. Reconstruct both ends
// of the secant from the same full-precision reverse-Z surface.
struct CameraFinishUniforms { float4 params; float2 inverseDepth; };
float viewDepth(depth2d<float> depth, int2 p, float2 inverseDepth) {
    float value = fma(depth.read(uint2(p)),inverseDepth.x,inverseDepth.y);
    return inverseDepth.x < 0.0f ? value : 1.0f / value;
}
float3 viewDelta(depth2d<float> depth, int2 pixel, int2 d, int2 size, float z, float f, float2 inverseDepth) {
    int2 p = clamp(pixel + d, int2(0), size - 1);
    float w = viewDepth(depth,p,inverseDepth), diff = w-z;
    if (inverseDepth.x < 0.0f) return float3(float2(p - pixel) / f, diff);
    float2 xy = (float2(pixel) + 0.5f - float2(size) * 0.5f) * diff + float2(p - pixel) * w;
    return float3(xy / f, diff);
}
float3 viewTangent(float3 a, float3 b, float epsilon) {
    // Use a centered secant on the same sheet. At a silhouette only the
    // side nearer the center depth belongs to this surface.
    if (abs(a.z + b.z) < epsilon) return b - a;
    return abs(a.z) < abs(b.z) ? -a : b;
}
fragment float4 cameraFinish(Screen in [[stage_in]], texture2d<float, access::read> image [[texture(0)]],
                             depth2d<float> depth [[texture(1)]],
                             constant CameraFinishUniforms &camera [[buffer(0)]]) {
    int2 p = int2(in.clip.xy), size = int2(image.get_width(), image.get_height());
    float4 input = image.read(uint2(p));
    float4 params = camera.params;
    float2 projection = camera.inverseDepth;
    float3 color = input.rgb;
    if (params.y > 0 && abs(input.a) < 60.0f && abs(input.a) > 0.0001f) {
        float z = viewDepth(depth,p,projection);
        int span = clamp(int(round(params.x / 480.0f)),1,12);
        float3 l = viewDelta(depth,p,int2(-span,0),size,z,params.x,projection);
        float3 r = viewDelta(depth,p,int2(span,0),size,z,params.x,projection);
        float3 u = viewDelta(depth,p,int2(0,-span),size,z,params.x,projection);
        float3 d = viewDelta(depth,p,int2(0,span),size,z,params.x,projection);
        float band = 0.0022f * z;
        float3 n = unit(cross(viewTangent(u,d,band), viewTangent(l,r,band)));
        float radius = clamp(0.156f * params.x / (projection.x < 0.0f ? 1.0f : z), 3.0f, 144.0f);
        float occ = 0;
        for (uint i = 0; i < 20; ++i) {
            float2 point = lensDisk[i];
            int2 tap = int2(round(point * (2.8f + radius * dot(point,point))));
            float3 delta = viewDelta(depth,p,tap,size,z,params.x,projection);
            float d2 = dot(delta,delta);
            float facing = saturate(dot(n,delta) * rsqrt(max(d2, 1e-9f)) - 0.105f);
            occ += facing * saturate(1.0f - 34.0f*d2);
        }
        float weight = input.a < 0 ? 0.56f : 1.0f;
        float fade = 1 - smoothstep(22.0f, 60.0f, z);
        color *= exp2(-params.y * 0.161f * occ * weight * fade);
    }
    float2 ndc = in.uv * 2 - 1;
    float edge = max(0.0f, dot(ndc,ndc) - 0.085f);
    color *= exp2(-params.z * edge * edge);
    float luma = dot(color, float3(0.2126f,0.7152f,0.0722f));
    return float4(clamp(mix(float3(luma), color, params.w), 0.0f, 65504.0f), input.a);
}
#define LENS_READ(q) image.read(uint2(q))
fragment float4 gatherBackground(Screen in [[stage_in]], texture2d<float, access::read> image [[texture(0)]],
                                  constant float4 &optics [[buffer(0)]]) {
    int2 pixel = int2(in.clip.xy), dimensions = int2(image.get_width(), image.get_height());
    \(meridianOpticalBackground)
    return tile;
}
#define LENS_AREA(q) plate.sample(postLinear, (q) * plateScale, level(0))
fragment float4 opticalResolve(Screen in [[stage_in]], texture2d<float, access::read> image [[texture(0)]],
                               texture2d<float> plate [[texture(1)]],
                               constant float4 &optics [[buffer(0)]]) {
    int2 pixel = int2(in.clip.xy), dimensions = int2(image.get_width(), image.get_height());
    float2 plateScale = 0.25f / float2(plate.get_width(), plate.get_height());
    \(meridianOpticalFilter)
    // Four different aperture phases per quad. Share the distant gathers
    // only for similar blur circles, retaining sharp edges and skin detail.
    float4 sample = float4(result, blur);
    float3 gather = result;
    float weight = 1.0f;
    for (ushort i = 1; i <= 3; ++i) {
        float4 other = quad_shuffle_xor(sample, i);
        float match = 1.0f - smoothstep(0.6f, 2.7f, abs(blur - other.w));
        gather += other.xyz * match;
        weight += match;
    }
    if (blur > diffusion) result = mix(result, gather / weight, smoothstep(1.4f, 6.0f, blur));
    return float4(result, 1);
}
#undef LENS_AREA
#undef LENS_READ

// Extract before filtering so that even subpixel glints feed the halo. A soft
// knee leaves diffuse surfaces alone; compress only the light sent to bloom.
float3 bloomLight(float3 color) {
    float peak = max(color.r, max(color.g, color.b));
    float knee = clamp(peak - 1.0f, 0.0f, 1.4f);
    float light = max(knee * knee / 2.8f, peak - 1.7f);
    return color * (light / (max(peak, 1.0f) * (1 + light / 96.0f)));
}

fragment float4 highlights(Screen in [[stage_in]], texture2d<float> image [[texture(0)]],
                            constant float4 &params [[buffer(0)]]) {
    uint2 size(image.get_width(), image.get_height());
    float2 ratio = float2(size) / params.xy;
    float2 lo = (in.clip.xy - 0.5f) * ratio;
    float2 hi = lo + ratio;
    uint2 end = min(uint2(ceil(hi)), size);
    float3 sum = 0;
    for (uint y = uint(lo.y); y < end.y; ++y) {
        for (uint x = uint(lo.x); x < end.x; ++x) {
            float2 p(x, y);
            float2 weight = min(p + 1, hi) - max(p, lo);
            sum += bloomLight(image.read(uint2(x, y)).rgb) * (weight.x * weight.y);
        }
    }
    return float4(sum / (ratio.x * ratio.y), 1);
}

// Overlapping tents avoid block-shaped halos when the coarsest levels are
// magnified. Each level both widens the previous lobe and halves its resolution.
fragment float4 scatter(Screen in [[stage_in]], texture2d<float> image [[texture(0)]]) {
    float2 d = 1.35f / float2(image.get_width(), image.get_height());
    float2 x(d.x, 0), y(0, d.y);
    float3 center = image.sample(postLinear, in.uv).rgb;
    float3 sides = image.sample(postLinear, in.uv - x).rgb + image.sample(postLinear, in.uv + x).rgb
                 + image.sample(postLinear, in.uv - y).rgb + image.sample(postLinear, in.uv + y).rgb;
    float3 corners = image.sample(postLinear, in.uv - x - y).rgb + image.sample(postLinear, in.uv - x + y).rgb
                   + image.sample(postLinear, in.uv + x - y).rgb + image.sample(postLinear, in.uv + x + y).rgb;
    return float4((4 * center + 2 * sides + corners) * 0.0625f, 1);
}

// Only the edge detector works in perceptual space. All reconstruction samples
// use the original, scene-linear RGB, independent of exposure or EDR headroom.
float postLuma(float3 color) {
    float y = max(0.0f, dot(color, float3(0.213f, 0.715f, 0.072f)));
    return sqrt(y / (1 + y));
}
float edgeSample(texture2d<float> image, float2 uv) {
    return postLuma(image.sample(postLinear, uv, level(0)).rgb);
}

float3 antialias(texture2d<float> image, float2 uv) {
    float2 x(1.0f / image.get_width(), 0), y(0, 1.0f / image.get_height());
    float3 center = image.sample(postLinear, uv, level(0)).rgb;
    float m = postLuma(center);
    float n = edgeSample(image, uv - y), s = edgeSample(image, uv + y);
    float w = edgeSample(image, uv - x), e = edgeSample(image, uv + x);
    float high = max(m, max(max(n, s), max(w, e)));
    float low = min(m, min(min(n, s), min(w, e)));
    float contrast = high - low;
    if (contrast < max(0.032f, high * 0.125f)) return center;

    float nw = edgeSample(image, uv - x - y), ne = edgeSample(image, uv + x - y);
    float sw = edgeSample(image, uv - x + y), se = edgeSample(image, uv + x + y);
    float h = abs(nw + sw - 2 * w) + 2 * abs(n + s - 2 * m) + abs(ne + se - 2 * e);
    float v = abs(nw + ne - 2 * n) + 2 * abs(w + e - 2 * m) + abs(sw + se - 2 * s);
    bool horizontal = h >= v;
    float2 tangent = horizontal ? x : y;
    float2 normal = horizontal ? y : x;
    float a = horizontal ? n : w, b = horizontal ? s : e;
    if (abs(a - m) > abs(b - m)) {
        normal = -normal;
        b = a;
    }
    float2 origin = uv + 0.5f * normal;
    // The sampler interpolates linear RGB before postLuma. Averaging two
    // perceptual values instead reports false endpoints along bright edges.
    float boundary = edgeSample(image, origin);
    float threshold = 0.5f * min(abs(m - boundary), abs(b - boundary));

    // Walk along the stronger edge to its endpoints, not across it. Only
    // shift toward the opposite side if the nearer endpoint has its polarity.
    float left = 1, right = 1, dl = 0, dr = 0;
    for (int i = 0; i < 4; ++i) {
        if (abs(dl) < threshold) dl = edgeSample(image, origin - left * tangent) - boundary;
        if (abs(dr) < threshold) dr = edgeSample(image, origin + right * tangent) - boundary;
        if (abs(dl) >= threshold && abs(dr) >= threshold) break;
        float stepSize = i == 0 ? 1.5f : (i == 1 ? 2.0f : 4.0f);
        if (abs(dl) < threshold) left += stepSize;
        if (abs(dr) < threshold) right += stepSize;
    }
    float delta = left < right ? dl : dr;
    float shift = (delta * (m - boundary) < 0) ? 0.5f - min(left, right) / (left + right) : 0;
    float mean = (2 * (n + s + w + e) + nw + ne + sw + se) / 12.0f;
    float subpixel = smoothstep(0.32f, 1.0f, abs(mean - m) / contrast);
    shift = max(shift, 0.38f * subpixel * subpixel);
    return image.sample(postLinear, uv + normal * shift, level(0)).rgb;
}

fragment float4 composite(Screen in [[stage_in]], texture2d<float> image [[texture(0)]],
                          texture2d<float> nearGlow [[texture(1)]], texture2d<float> midGlow [[texture(2)]],
                          texture2d<float> farGlow [[texture(3)]], texture2d<float> veil [[texture(4)]],
                          constant float4 &params [[buffer(0)]]) {
    bool capture = params.w < 0;
    float2 size(image.get_width(), image.get_height());
    float2 uv = capture ? (in.clip.xy + float2(0, params.y)) / size : in.uv;
    // Supersampling already integrates the full pixel footprint.
    float3 color = !capture && any(params.xy > 1.0f) ? resolve(image, in, params.xy) : antialias(image, uv);
    float3 glow = nearGlow.sample(postLinear, uv).rgb * 0.027f + midGlow.sample(postLinear, uv).rgb * 0.023f
                + farGlow.sample(postLinear, uv).rgb * 0.018f + veil.sample(postLinear, uv).rgb * 0.012f;
    color = min(color + glow, float3(65504));
    return capture ? float4(color, 1) : displayTransform(color, params.z, params.w);
}

fragment float4 compositeTransformed(Screen in [[stage_in]], texture2d<float> image [[texture(0)]],
                                     texture2d<float> nearGlow [[texture(1)]], texture2d<float> midGlow [[texture(2)]],
                                     texture2d<float> farGlow [[texture(3)]], texture2d<float> veil [[texture(4)]],
                                     constant DisplayUniforms &u [[buffer(0)]]) {
    float4 params = u.params;
    float3 color = any(params.xy > 1.0f) ? resolve(image, in, params.xy) : antialias(image, in.uv);
    float3 glow = nearGlow.sample(postLinear, in.uv).rgb * 0.027f + midGlow.sample(postLinear, in.uv).rgb * 0.023f
                + farGlow.sample(postLinear, in.uv).rgb * 0.018f + veil.sample(postLinear, in.uv).rgb * 0.012f;
    color = min(color + glow, float3(65504));
    return displayTransformMode(color, params.z, params.w, u.mode);
}
"""
#endif
