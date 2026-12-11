// Shared by Metal and GLSL. Coordinates are metres relative to the tank.
// Untextured draws carry speed and air in UV. Mapped draws carry them in
// their own attribute alongside the local velocity in texture repeats/s.
@_spi(MeridianShaders) public let meridianLiquidShader = """
// Backtrace two short intervals and reset each one at zero weight. The
// flow field is instantaneous, so shear can never stretch a map forever.
float3 liquidCycle(float seconds) {
    float phase = fract(seconds * 2.0f);
    float other = phase < 0.5f ? phase : phase - 1.0f;
    return float3((phase-0.5f)*0.5f, other*0.5f, smoothstep(0.0f,1.0f,abs(2.0f*phase-1.0f)));
}
float3 liquidAbsorption(float3 base) {
    return 0.12f - 0.47f * log(clamp(base, 0.007f, 1.0f));
}
float4 liquidPhase(float3 p, float4 rates, float t) {
    // Decorrelate the directions over the surface. Straight wave trains
    // otherwise cross into a visible lattice, especially in whitewater.
    float2 q = p.xz + float2(-0.57f, 0.8f)*p.y;
    float a = noise2(q*4.65f,-1) - 0.5f;
    float b = noise2(float2(q.x*0.83f+q.y*0.56f,q.y*0.83f-q.x*0.56f)*9.1f,-1) - 0.5f;
    float4 shift = float4(5.2f*a+1.3f*b, 3.5f*a-6.7f*b, -9.1f*a+4.2f*b, 7.4f*b+10.2f*a);
    return float4(dot(p,float3(31.0f,12.0f,17.0f)), dot(p,float3(-34.0f,29.0f,74.0f)),
                  dot(p,float3(153.0f,-68.0f,-53.0f)), dot(p,float3(85.0f,149.0f,311.0f))) - t*rates + shift;
}
// A second bend needs a real exit before the opaque bed. Reject coincident
// samples within the error of the half-float depth buffer.
float thinLiquidExit(float z, float back, float bed) {
    float gap = back-z;
    if (gap <= 0.0f || back + max(0.001f,back*0.001f) >= bed) return 0.0f;
    return 1.0f - smoothstep(0.14f,0.32f,gap);
}
float4 liquidResponse(float3 p, float3 n, float2 flow, float4 phase, float4 phaseWidth, float pixel, float thin, float4 strength) {
    float motion = max(flow.x,0.0f) / (0.28f + max(flow.x,0.0f));
    float jet = thin * smoothstep(0.9f, 2.6f, flow.x);
    // Limit diffusion of the coarse impact field back up the falling jet.
    float air = saturate(flow.y) * (1.0f - 0.96f * thin * smoothstep(1.25f,2.8f,flow.x));
    // Gravity-capillary dispersion at four wavelengths. A common spatial
    // phase across triangle boundaries keeps highlights attached to the flow.
    float4 band = 1.0f - smoothstep(float4(0.65f), float4(2.8f), phaseWidth);
    float4 wave = cos(phase + 0.65f * sin(phase.yzwx)) * band * strength;
    float3 slope = float3(0.77f,0.30f,0.42f) * wave.x + float3(-0.31f,0.27f,0.68f) * wave.y
                 + float3(0.49f,-0.22f,-0.17f) * wave.z + float3(0.09f,0.16f,0.32f) * wave.w;
    float amplitude = 0.051f * motion + 0.12f * jet + 0.092f * air;
    n = unit(n + (slope - n * dot(slope,n)) * amplitude);

    // Resolve millimetre bubble caps only inside measured breaking flow.
    // Fade into mean coverage once a cap falls below a pixel.
    float footprint = pixel * 116.0f;
    float coverage = 0.0f;
    if (air > 0.001f) {
        float2 chart = float2(p.x-0.57f*p.y,p.z+0.8f*p.y) + 0.003f*slope.xz;
        float2 warp = float2(noise2(chart*7.91f,-1),noise2(chart.yx*9.7f+8.46f,-1)) - 0.5f;
        float foamStrand = noise2(chart*22.4f+warp*1.63f,-1);
        float detail = noise2(chart*54.2f+warp*3.6f,-1);
        float3 q = p * 116.0f + 0.48f * slope + float3(warp.x, foamStrand, warp.y)*3.7f;
        float3 h = fract(floor(q) * float3(0.1031f,0.1030f,0.0973f));
        h += dot(h, h.yxz + 33.33f);
        h = fract((h.xxy + h.yxx) * h.zyx);
        float edge = length(fract(q) - 0.5f - 0.64f * (h - 0.5f)) - (0.1f + 0.28f * h.z);
        float cap = 1.0f - smoothstep(-0.045f - footprint,0.045f + footprint,edge);
        float resolved = 1.0f - smoothstep(0.18f,0.65f,footprint);
        float foam = 0.69f + (0.86f*(foamStrand-0.5f)+0.55f*(detail-0.5f))*(1.0f-smoothstep(0.6f,2.7f,footprint))
                   + 0.09f*wave.x*wave.y + 0.056f*wave.w;
        // The solver supplies coverage. Recover optical depth before
        // modulating bubble packing, so thick froth can become opaque.
        float opticalDepth = -log(max(0.0001f,1.0f-air));
        coverage = 1.0f - exp(-opticalDepth * max(0.0f, foam + resolved * (1.55f * cap - 0.22f)) * 1.36f);
    }
    float mist = 0.32f * jet * saturate(flow.y) * (0.64f + 0.36f * wave.y * wave.z);
    return float4(n, mix(coverage,1.0f,mist));
}
float4 liquidInterface(float3 p, float3 n, float2 flow, float4 rates, float t, float thin, float4 strength) {
    float4 phase = liquidPhase(p, rates, t);
    return liquidResponse(p, n, flow, phase, fwidth(phase), length(fwidth(p)), thin, strength);
}

// A thin rounded jet refracts twice. Approximate its opposite interface
// by reflecting the entry normal across the ray's transverse plane.
float3 liquidOutgoing(float3 transmitted, float3 normalAtEntry) {
    float3 back = normalAtEntry - 2.0f * dot(normalAtEntry,transmitted) * transmitted;
    return refract(transmitted, -back, 1.333333f);
}
"""

// Both raster backends already store the opaque hit's linear camera depth
// in alpha. The first refracted ray estimate can overshoot a sloping bed,
// especially at grazing incidence. A return to the unrefracted pixel in
// that case doubles submerged objects. Refine only a bracketed crossing.
@_spi(MeridianShaders) public let meridianLiquidBed = """
float2 endpoint = q, border = min(q,1.0f-q);
float high = 1.0f;
bool clipped = min(border.x,border.y) < 0.0f;
if (clipped) {
    // Stop at the image boundary. A near bed can still cross an initial
    // estimate whose far endpoint lies outside the viewport.
    float2 delta = q-entryUV;
    float2 room = mix(entryUV,1.0f-entryUV,step(float2(0),delta));
    float2 span = room / max(abs(delta),float2(1e-7f));
    float a = min(span.x,span.y);
    high = a*z/max(0.0001f,mix(endZ,z,a));
    q = mix(entryUV,q,a);
    through = LIQUID_BED(q);
}
// The reciprocal of camera depth is affine over a projected plane.
// Multiplying the gap by reciprocal bed depth makes the secant exact for
// a plane, and leaves a bounded bracket for steps, grates and sloped walls.
float nearGap = 1.0f - z/max(0.0001f,abs(same.a));
float farGap = 1.0f - mix(z,endZ,high)/max(0.0001f,abs(through.a));
if (nearGap > 0.0f && abs(same.a)-z <= 1.5f*thickness+0.02f && (farGap < 0.0f || (clipped && farGap < nearGap))) {
    float low = 0.0f, best = high, error = abs(farGap);
    // Preserve the optical thickness even where only the incoming end of
    // the ray is visible. Outside the image reuse the local opaque color.
    if (farGap >= 0.0f) best = min(1.0f,high*nearGap/(nearGap-farGap));
    for (int pass = 0; pass < 3; ++pass) {
        if (farGap >= 0.0f || error < 0.0003f) break;
        float t = mix(low,high,clamp(nearGap/(nearGap-farGap),0.025f,0.975f));
        float depth = mix(z,endZ,t);
        // Interpolate on the 3D ray before perspective division.
        float2 point = mix(entryUV,endpoint,t*endZ/max(0.0001f,depth));
        float4 candidate = LIQUID_BED(point);
        float gap = 1.0f - depth/max(0.0001f,abs(candidate.a));
        if (abs(gap) < error) {
            error = abs(gap);
            best = t;
            q = point;
            through = candidate;
        }
        if (gap > 0.0f) { low = t; nearGap = gap; }
        else { high = t; farGap = gap; }
    }
    travel *= best;
    thickness = max(0.003f, best*(endZ-z));
}
border = min(q,1.0f-q);
float onScreen = smoothstep(0.0f,0.012f,min(border.x,border.y));
through = abs(through.a) < z ? same : mix(same,through,onScreen);
"""
