extension Ocean {
    /// Quantize only the shading axes so the 16 m ripple tile closes across
    /// the 4096 m floating-origin wrap. Gravity waves use the authored heading.
    @_spi(MeridianShaders) public var detailAxis: V2 {
        let d = direction * (256 / (direction * direction).sum().squareRoot())
        return V2(d.x.rounded(), d.y.rounded()) / 256
    }

    /// Salt spray soaks the foot of exposed rock and timber, even after rain
    /// stops. The irregular high-water mark stays fixed as each swell passes.
    func splashWetness(at p: V2, elevation: Float) -> Float {
        let reach = min(1.6, 0.12 + 0.87 * swellHeight)
        guard elevation < reach else { return 0 }
        let stain = 0.78 * softwareNoise(p, mask: 4095) + 0.22 * softwareNoise(p * 8, mask: 32767)
        let limit = reach * (0.56 + 0.42 * stain)
        return 0.96 * (1 - softwareSmooth(0.34 * limit, limit, elevation))
    }
}

@_spi(MeridianShaders) public let meridianOceanSplash = """
float splashWetness(float2 p, float elevation, float height) {
    float reach = min(1.6f, 0.12f + 0.87f*height);
    if (elevation >= reach) return 0.0f;
    float stain = 0.78f*noise2(p,4095) + 0.22f*noise2(p*8.0f,32767);
    float limit = reach*(0.56f+0.42f*stain);
    return 0.96f*(1.0f-smoothstep(0.34f*limit,limit,elevation));
}
"""

// Both views sample the same chart aligned to the floating world origin.
// Texture dimensions of one select the neutral fallback in legacy scenes.
@_spi(MeridianShaders) public let meridianContactUV = """
float2 shorelineUV(float2 relative, float2 origin) {
    float2 offset = fract(origin*\(OceanContact.density)f)/\(OceanContact.density)f;
    return 0.5f+(relative+offset)/\(2*OceanContact.reach)f;
}
float shorelineFilm(float4 shore, float elevation) {
    float level = shore.z / max(0.001f,shore.w);
    float line = 1.0f-smoothstep(0.008f,0.058f+0.16f*shore.w+0.125f*shore.y,elevation-level);
    return line * smoothstep(0.025f,0.61f,shore.w);
}
// Water left on the solid side of the curve. The patch clings to the
// material in world space. Only the draining, bubbly ligaments move.
float shorelineWash(float4 shore, float3 p, float3 n, float time) {
    if (shore.w < 0.025f || shore.y < 0.065f) return 0.0f;
    float above = p.y-shore.z/shore.w;
    if (above < -0.094f || above > 0.158f) return 0.0f;
    float2 wall = p.xz + n.xz*(0.68f*p.y);
    float2 v = float2(-n.z,n.x)*0.23f;
    float island = noise2(wall*8.0f,32767);
    float froth = noise2((wall+0.048f*island)*32.0f+v*time,131071);
    float grit = noise2((wall+0.014f*froth)*64.0f-v*time,262143);
    float rim = (0.007f+0.065f*shore.y+0.20f*shore.x)*(0.33f+0.91f*island+0.51f*froth);
    float mantle = smoothstep(-0.094f,-0.021f,above)*(1.0f-smoothstep(-0.009f,rim,above));
    float bubble = smoothstep(0.36f,0.73f,0.46f*froth+0.36f*grit+0.18f*island);
    return mantle*shore.y*smoothstep(0.04f,0.39f,shore.w)*(0.048f+0.78f*bubble);
}
"""

// Metal and GLES use the same slope and foam field. The two backends
// supply their own texture reads and projection convention.
@_spi(MeridianShaders) public let meridianOceanDetail = """
// Cross-seas travel at different speeds and wavelengths. Integer shears
// keep all three bands periodic at the 4096 m camera-origin wrap.
float2 across = float2(-axis.y, axis.x);
float2 advected = world - 14.0f*drift;
float crest = saturate(wave.x), shore = saturate(wave.y);
float gust = shoreNoise(advected,0.25f,footprint);
float2 capillary, tilt, slope;
float slopeVariance = 0.0f, facetBias = 0.0f;
bool spectral = sea.x > 1.0f;
if (spectral) {
    // Preserve the two axes of the footprint at oblique angles. Large
    // derivatives at the horizon should not blur every wave across the frame.
    float pixel = max(0.0001f,abs(dot(relative,forward))*pixelAngle);
    float filterSize = sqrt(pixel * clamp(footprint, pixel, 5.0f*pixel));
    float mip = log2(filterSize*8.0f);
    float2 point = world + 0.14f*geometric.xz;
    float2 q = float2(dot(point,axis),dot(point,across))*(1.0f/16.0f);
    float2 gravity = OCEAN_BAND(q, max(0.0f,mip)).xy * 4.0f - 2.0f;
    // Cross the main train with a weaker oblique one. Rotating by a
    // quantized heading preserves rebasing without repeating whole rows.
    float2 sideAxis = floor((0.895f*axis + 0.446f*across)*256.0f+0.5f)/256.0f;
    float2 sideAcross = float2(-sideAxis.y,sideAxis.x);
    float2 crossUV = float2(dot(point,sideAxis),dot(point,sideAcross))*(1.0f/16.0f);
    float2 crossWave = OCEAN_BAND(crossUV+float2(0.49f,0.62f),max(0.0f,mip)).xy * 4.0f - 2.0f;
    // The short pattern rides on the particle motion of the longer band.
    capillary = OCEAN_BAND(8.0f*q+gravity*0.006f, max(0.0f,mip+3.0f)).zw * 4.0f - 2.0f;
    float speed = sea.x-2.0f;
    slopeVariance = (0.003f+0.00512f*speed)*smoothstep(0.0f,0.7f,speed);
    facetBias = slopeVariance * (0.35f+1.47f*smoothstep(0.027f,0.50f,filterSize));
    float amplitude = sqrt(slopeVariance)*(0.77f+0.46f*gust+0.19f*crest)*(1.0f-0.65f*pool.y);
    tilt = amplitude*(0.68f*gravity + 0.63f*capillary);
    slope = axis*tilt.x + across*tilt.y + amplitude*0.385f*(sideAxis*crossWave.x+sideAcross*crossWave.y);
} else {
    float2 q = float2(dot(advected,axis),dot(advected,across))*(1.0f/16.0f);
    float2 longWave = OCEAN_SLOPE(q-float2(0.038f,0.011f)*t);
    float2 swept = q + longWave*0.022f + geometric.xz*0.027f;
    float2 middle = float2(2.0f*swept.x+swept.y,2.0f*swept.y-swept.x);
    float2 shortWave = OCEAN_SLOPE(middle-float2(0.118f,-0.067f)*t);
    float2 fine = float2(8.0f*swept.x-3.0f*swept.y,3.0f*swept.x+5.0f*swept.y);
    capillary = OCEAN_SLOPE(fine-float2(0.15f,0.094f)*t);
    tilt = 0.67f*longWave + 0.255f*float2(2.0f*shortWave.x-shortWave.y,shortWave.x+2.0f*shortWave.y);
    tilt += 0.050f*float2(8.0f*capillary.x+3.0f*capillary.y,5.0f*capillary.y-3.0f*capillary.x);
    float energy = 0.42f + 0.55f*sea.z + 0.035f*min(12.0f,length(wind));
    // Propagating gravity-capillary waves break the long flat facets between swells.
    float2 phaseUV = fract(q);
    float3 phase = 6.2831853f*(phaseUV.x*float3(21,47,93)+phaseUV.y*float3(5,-19,44))
                 - t*float3(9.12f,13.96f,19.92f) + 3.1f*longWave.x;
    float3 filterWidth = float3(1.35f,3.17f,6.43f)*footprint;
    float3 ripple = cos(phase)*float3(0.043f,0.03f,0.018f)
                  * (1.0f-smoothstep(float3(0.14f),float3(0.50f),filterWidth));
    tilt += float2(dot(ripple,float3(0.97f,0.93f,0.90f)),dot(ripple,float3(0.23f,-0.37f,0.43f)));
    slope = (axis*tilt.x + across*(0.83f*tilt.y)) * energy * (0.48f+0.96f*gust+0.33f*crest);
    slope *= 1.0f - 0.72f*smoothstep(0.06f,0.76f,footprint);
}
float3 detailNormal = unit(geometric+float3(slope.x,0,slope.y));
float2 eddy = world - 8.0f*drift - 0.115f*t*axis + 0.21f*geometric.xz;
eddy += spectral ? 0.014f*slope : 0.085f*detailNormal.xz;
float wash = shoreNoise(eddy,1.0f,footprint);
float lace = shoreNoise(eddy+0.045f*t*across+0.2f*wash,4.0f,footprint);
float grit = shoreNoise(eddy+0.072f*axis*t+0.06f*lace,16.0f,grainWidth);
float fizz = shoreNoise(eddy + (spectral ? 0.006f : 0.05f)*capillary + 0.039f*t*across,32.0f,grainWidth);
float froth = 0.31f*wash+0.36f*lace+0.33f*grit;

float contact = 0.0f;
if (hasMirror && sea.w > 0.0f && footprint < 0.45f && coast.w < 0.24f) {
    // Reproject the water point into the existing mirrored eye. Its alpha
    // holds linear camera depth even when the reflection RGB is distorted.
    float lift = max(0.055f, relative.y + eyeHeight);
    float3 ray = float3(relative.x, -eyeHeight-lift, relative.z);
    float z = dot(ray,forward);
    if (z > 0.01f) {
        float2 clip = float2(dot(ray,right.xyz)/right.w, dot(ray,up.xyz)/up.w);
        float2 st = 0.5f + (0.5f/z)*clip;
        float2 edge = min(st,1.0f-st);
        float margin = min(edge.x,edge.y);
        if (margin > 0.0f) {
            float toMeters = length(ray)/z;
            float reach = 0.044f+0.054f*wash;
            float width = 0.21f + 0.20f*wash + 0.15f*crest;
            float jitter = 0.094f*(lace-0.5f)+0.066f*(grit-0.5f)+0.051f*(fizz-0.5f);
            float rim = 1.0f-smoothstep(0.006f,0.093f,abs(OCEAN_Z(st)-z)*toMeters);
            float surge = 0.0f;
            for (int i = -2; i <= 2; ++i) {
                float side = float(i)*reach+jitter;
                float liftOffset = 0.46f*side*(grit-0.5f)+0.025f*(wash-0.3f);
                float2 tap = st + (0.5f/z)*float2(side/right.w, liftOffset/up.w);
                float depth = (OCEAN_Z(tap)-z)*toMeters;
                float dist = sqrt(depth*depth+side*side);
                surge += (3.0f-abs(float(i)))*(1.0f-smoothstep(0.018f,width,dist));
            }
            contact = max(rim*(0.18f+0.49f*grit),surge*0.145f*smoothstep(0.12f,0.73f,froth));
            contact *= smoothstep(0.0f,0.04f,margin)*(1.0f-smoothstep(0.13f,0.45f,footprint));
        }
    }
}

float breaker = crest + shore*(0.39f+0.24f*sin(1.73f*t+wash*4.85f));
float bubbles = smoothstep(0.25f,0.71f,0.65f*froth+0.35f*fizz+0.1f*crest);
float folded = abs(0.55f*lace + 0.28f*grit + 0.17f*wash - 0.53f);
float streak = (1.0f-smoothstep(0.015f,0.074f,folded))*(1.0f-smoothstep(0.01f,0.08f,grainWidth));
float film = smoothstep(0.19f,0.73f,breaker+0.74f*(wash-0.5f)+0.34f*(lace-0.5f))
           * smoothstep(0.01f,0.16f,crest+shore);
float wisps = film*(0.16f+0.66f*bubbles+0.30f*streak);
float foam = sea.w*saturate(max(wisps,contact)*(0.61f+0.63f*fizz+0.23f*streak));
if (spectral && sea.w > 0.0f) {
    // Compression gathers a thin, ragged film along a breaking front.
    // Foam rides the broad swell. Small optical ripples do not drag it.
    float2 materialPoint = world - 8.0f*drift - 0.115f*t*axis;
    float2 uvFilm = materialPoint + (0.13f-0.08f*coast.w)*geometric.xz + 0.051f*(wash-0.5f);
    float2 seam = float2(dot(uvFilm,axis),dot(uvFilm,across)) * float2(0.5f,0.25f);
    seam += float2(lace-0.5f, wash-0.5f)*0.073f;
    float pixel = max(0.0001f,abs(dot(relative,forward))*pixelAngle);
    float mip = log2(max(1.0f,160.0f*clamp(grainWidth,pixel,3.5f*pixel)));
    float4 cells = OCEAN_FOAM(seam, mip);
    float walls = cells.x;
    // Sub-centimetre air pockets move with the water. Projecting these
    // through the changing surface normal stretches them into long streaks.
    // Filter the second footprint separately and fade before it aliases.
    float crisp = 1.0f-smoothstep(0.002f,0.012f,grainWidth);
    float pockets = 0.0f;
    if (crisp > 0.0f) {
        float2 p = materialPoint + 0.028f*geometric.xz + 0.014f*float2(grit,lace);
        float2 uv = float2(dot(p,axis),dot(p,across));
        float2 fineUV = float2(1.5f*uv.x-uv.y,uv.x+1.5f*uv.y);
        float4 micro = OCEAN_FOAM(fineUV,log2(max(1.0f,690.0f*grainWidth)));
        pockets = dot(micro,float4(0.62f,0.42f,0.70f,0.81f));
    }
    float mass = 0.49f*wash + 0.31f*lace + 0.20f*grit;
    float shear = 0.52f*lace + 0.28f*grit + 0.20f*fizz - 0.5f;
    float disturbance = 0.78f*(mass-0.5f)+0.14f*(fizz-0.5f);
    float lip = smoothstep(0.40f,0.76f,breaker + disturbance);
    float wake = smoothstep(0.082f,0.55f,breaker + disturbance);
    float shearLine = 1.0f-smoothstep(0.006f,0.068f,abs(shear-0.035f));
    float ribbons = dot(cells,float4(0.44f,0.20f,0.35f,0.47f)) + 0.54f*shearLine;
    ribbons = mix(ribbons,0.52f*ribbons + 0.55f*pockets + 0.19f*grit*shearLine,crisp);
    float broken = smoothstep(0.28f,0.77f,mass+0.26f*shear+0.16f*fizz);
    float surf = (0.21f*lip + wake*ribbons) * broken;
    // The crest hits a specific face, then the water shears along the
    // contour. Wetness follows the wash higher than the loose bubbles.
    float impact = coast.y*(0.69f+0.52f*fizz+0.15f*shear);
    float washed = smoothstep(0.045f,0.49f,coast.w);
    float rimFilm = 1.0f-smoothstep(0.055f,0.23f,abs(coast.w-0.35f-0.31f*shear));
    float washRim = max(0.65f*smoothstep(0.025f,0.75f,contact),
                        smoothstep(0.038f,0.93f,impact+0.19f*shear*washed));
    float boil = washRim*(0.033f+0.97f*ribbons)*(0.29f+0.71f*broken);
    boil += washed*impact*(0.045f+0.13f*grit)+rimFilm*impact*(0.055f+0.18f*broken);
    float threads = smoothstep(0.07f,0.32f,crest+0.48f*shore+0.17f*wash);
    float flecks = threads*(0.08f+0.48f*crest)*ribbons*smoothstep(0.39f,0.67f,mass);
    float protectedFoam = crest+shore > 0.0f ? (surf+flecks)*(1.0f-0.62f*pool.y) : 0.0f;
    // Coverage within a front is porous. A fully compressed crest can
    // still expose small windows of dark water between the bubble walls.
    float windows = 1.0f - crisp*(0.18f+0.26f*(1.0f-fizz))*(1.0f-smoothstep(0.1f,0.74f,pockets));
    foam = sea.w*windows*saturate(max(boil,protectedFoam));
    if (pool.y+pool.x+pool.z+pool.w > 0.0001f) {
        // Gather the air left by an impact into patches whose edges
        // follow the long waves, with smaller bubbles at the borders.
        float airCover = max(0.78f*pool.x+0.12f*pool.z,0.68f*pool.w);
        float eddies = smoothstep(0.0f,0.05f,slopeVariance)*smoothstep(0.30f,0.68f,0.69f*mass+0.31f*fizz);
        // Trace both phases upstream along the actual local current.
        // Reset one only while it is invisible to bound shear distortion.
        float2 base = world-14.0f*drift-0.17f*t*axis+0.13f*geometric.xz;
        // This chart already carries actual metres per second. Its motion
        // uses simulated seconds, independent of the optical ripple clock.
        float phase = fract(0.50f*elapsed);
        float blend = smoothstep(0.0f,1.0f,abs(2.0f*phase-1.0f));
        float islands = 0.0f;
        bool advect = dot(current,current) > 0.000001f;
        for (int pass = 0; pass < 2; ++pass) {
            float clock = pass == 0 ? phase : fract(phase+0.5f);
            float2 swirl = base-current*(2.0f*clock-1.0f);
            float turn = shoreNoise(swirl,1.0f,footprint)-0.5f;
            swirl += float2(0.19f*lace,0.24f*turn)+0.045f*detailNormal.xz;
            float raft = 0.08f*turn+0.58f*(shoreNoise(swirl,2.0f,footprint)-0.5f)
                       + 0.23f*(shoreNoise(swirl+0.0625f*t*across,4.0f,footprint)-0.5f)
                       + 0.11f*(shoreNoise(swirl+0.09f*wash,8.0f,grainWidth)-0.5f);
            if (!advect) { islands = raft; break; }
            islands += raft*(pass == 0 ? 1.0f-blend : blend);
        }
        float edge = islands+0.037f*(fizz-0.5f)+0.052f*airCover-0.056f;
        float vein = 1.0f-smoothstep(0.005f,0.025f+0.016f*airCover,abs(edge+0.063f+0.049f*shear));
        float torn = max(0.92f*vein,smoothstep(-0.007f,0.048f,edge));
        // Freshly stirred air is mostly below the surface. Shear breaks
        // the thin white film into patches until the bubbles have risen.
        float retained = smoothstep(0.07f,0.70f,pool.x+0.44f*pool.z);
        float energy = saturate(0.48f*pool.y*eddies+0.66f*airCover+0.41f*crest);
        float fresh = 0.53f*smoothstep(0.20f,0.96f,pool.w)*(1.0f-retained);
        float rimDensity = 0.21f+0.73f*smoothstep(-0.06f,0.14f,shear);
        float flake = smoothstep(0.001f,0.113f,edge+0.16f*shear);
        float web = flake*(0.17f+0.65f*saturate(ribbons+0.43f*shear));
        torn = mix(torn,max(vein*rimDensity,web),fresh);
        torn *= 0.90f+0.10f*lace+0.055f*walls;
        float churn = (0.016f+0.092f*broken)*airCover+0.086f*pool.z;
        foam = max(foam,sea.w*saturate(torn*energy+churn));
    }
}
float columnAir = 0.082f*pool.x+0.111f*pool.w+0.169f*crest*pool.y;
float3 waterN = unit(mix(detailNormal,geometric,foam*0.61f));
"""

// Shoot the reflected ray from the actual displaced surface. The depth
// channel of the planar reflection estimates the distance to its caster.
// Nearby fittings get little parallax, while a sky ray can turn freely.
@_spi(MeridianShaders) public let meridianOceanMirror = """
float3 dir = reflect(-eyeRay,waterN);
float3 reflected = OCEAN_SKY(dir);
if (hasMirror) {
    float3 start = float3(relative.x,-2.0f*eyeHeight-relative.y,relative.z);
    float3 outgoing = float3(dir.x,-dir.y,dir.z);
    float3 guess = mix(unit(start),outgoing,0.32f);
    float z0 = max(0.001f, dot(guess,forward));
    float2 uv0 = 0.5f + (0.5f/z0)*float2(dot(guess,right.xyz)/right.w,dot(guess,up.xyz)/up.w);
    float depth = OCEAN_Z(uv0);
    float3 guide = OCEAN_MIRROR(uv0);
    float waterZ = dot(start, forward);
    float distanceAlong = (depth-waterZ)/max(0.16f,dot(outgoing,forward));
    float3 target = start+outgoing*clamp(distanceAlong,0.12f,6.0f*length(start));
    float z = max(0.001f,dot(target,forward));
    float2 uv = 0.5f + (0.5f/z)*float2(dot(target,right.xyz)/right.w,dot(target,up.xyz)/up.w);
    float2 edge = min(uv,1.0f-uv);
    float valid = smoothstep(0.0f,0.035f,min(edge.x,edge.y));
    float hit = OCEAN_Z(uv);
    // A finite caster in the initial sample can hide behind an unrelated
    // foreground object when reprojected. Never stretch it over the sea.
    float front = smoothstep(waterZ-0.19f,waterZ+0.09f,hit);
    float skyHit = step(65000.0f,hit);
    float2 spread = min(float2(0.0035f),float2(0.0007f,0.0013f)*(1.0f+pixelAngle*waterZ));
    float3 sceneColor = 0.5f * OCEAN_MIRROR(uv);
    sceneColor += 0.25f * (OCEAN_MIRROR(uv+spread)+OCEAN_MIRROR(uv-spread));
    float keep = (1.0f-step(65000.0f,depth)) * (1.0f - 0.6f*step(0.7f,dir.y));
    sceneColor = mix(sceneColor,reflected,skyHit);
    float trust = front*(1.0f-0.63f*skyHit*keep);
    reflected = mix(reflected,mix(guide,sceneColor,trust),valid);
}
// Downward rays meet the body of the next wave before they see the sky.
float skyVisibility = smoothstep(-0.20f,0.10f,dir.y);
float unresolved = smoothstep(0.008f,0.27f,pixelAngle*length(relative));
reflected *= mix(0.14f+0.86f*skyVisibility,0.78f,unresolved*0.91f);
"""
