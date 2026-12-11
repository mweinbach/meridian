import Foundation

extension Ocean {
    /// Linear absorption per metre. Dark, turbid water hides a submerged
    /// surface sooner, with red light extinguished before green and blue.
    var bedExtinction: V3 {
        let c = V3(max(0.01, color.x), max(0.01, color.y), max(0.01, color.z))
        return V3(1.32, 1.08, 0.81) - 0.62 * V3(logf(c.x), logf(c.y), logf(c.z))
    }
}

// Both GPU raster paths use the same linear camera Z, stored in HDR alpha.
// OCEAN_BED is a point read. Filtering would mix a foreground post with the
// submerged texel immediately beside it before either depth can be checked.
@_spi(MeridianShaders) public let meridianOceanTransmission = """
float3 bedBehind = float3(0.0f), bedThrough = float3(0.0f);
if (spectral && eyeHeight > 0.0f) {
    float3 bedIncident = unit(relative);
    float3 bedNormal = dot(waterN,bedIncident) < 0.0f ? waterN : geometric;
    float3 bedRay = refract(bedIncident,bedNormal,0.7502f);
    float bedRate = dot(bedRay,forward);
    if (bedRate > 0.08f && bedRay.y < 0.0f) {
        float bedZ = dot(relative,forward);
        float bedEpsilon = max(0.0005f,0.00055f*bedZ);
        float2 bedSlope = 0.5f*float2(dot(bedRay,right.xyz)/right.w,dot(bedRay,up.xyz)/up.w)
                        - (bedCoord-0.5f)*bedRate;
        // Sweep the bent ray even when the straight view sees open water.
        // On a miss there is no surface to transmit. Never reuse center RGB.
        const float bedLimit = 2.6f;
        float bedRun = 0.0f, bedLo = 0.0f, bedHi = 0.0f;
        float bedLoGap = 65504.0f, bedHiGap = 0.0f;
        float bedError = 65504.0f, bedPath = 0.0f, bedEdge = 1.0f;
        // Sample densely near entry. Coarsen by projected footprint offshore.
        float bedStride = max(0.027f,1.8f*bedZ*pixelAngle);
        int bedRefine = 0;
        for (int bedStep = 0; bedStep < 12; ++bedStep) {
            float bedTrialZ = bedZ+bedRun*bedRate;
            float2 bedUV = bedCoord+bedSlope*(bedRun/bedTrialZ);
            if (min(bedUV.x,bedUV.y) <= 0.0f || max(bedUV.x,bedUV.y) >= 1.0f) break;
            float4 bedTap = OCEAN_BED(bedUV);
            float bedHitZ = abs(bedTap.a);
            float3 bedOffset = (relative+bedRun*bedRay)*(bedHitZ/bedTrialZ)-relative;
            bool bedValid = bedHitZ > bedZ+bedEpsilon && bedHitZ < 65000.0f
                         && bedOffset.y < 0.0f && dot(bedOffset,geometric) < 0.0f;
            float bedGap = bedValid ? bedHitZ-bedTrialZ : 65504.0f;
            if (bedStep == 0 && bedHitZ < 65000.0f && abs(bedHitZ-bedZ) <= bedEpsilon) {
                // At the contact itself, half-float Z cannot distinguish the
                // two surfaces and there is no appreciable optical path.
                bedBehind = bedTap.rgb;
                bedError = 0.0f;
                break;
            }
            if ((bedGap <= bedEpsilon || bedHi > 0.0f) && abs(bedGap) < bedError) {
                bedError = abs(bedGap);
                bedPath = length(bedOffset);
                bedBehind = bedTap.rgb;
                float2 margin = min(bedUV,1.0f-bedUV);
                float reach = min(0.042f,length(bedUV-bedCoord));
                bedEdge = smoothstep(0.0f,max(0.0001f,reach),min(margin.x,margin.y));
            }
            if (bedError <= bedEpsilon) break;
            if (bedGap < 0.0f) {
                bedHi = bedRun;
                bedHiGap = bedGap;
            } else {
                bedLo = bedRun;
                bedLoGap = bedGap;
            }
            if (bedHi > 0.0f) {
                // Refine the first crossing. Bisect across a silhouette
                // where the previous tap has no usable scene depth.
                if (++bedRefine > 3) break;
                float fraction = bedLoGap < 65000.0f ? clamp(bedLoGap/(bedLoGap-bedHiGap),0.08f,0.92f) : 0.5f;
                bedRun = mix(bedLo,bedHi,fraction);
            } else {
                if (bedRun >= bedLimit) break;
                bedRun = min(bedLimit,bedRun*1.71f+bedStride);
            }
        }
        float tolerance = 0.006f+0.035f*bedPath;
        float bedCoverage = bedEdge*(1.0f-smoothstep(tolerance,3.0f*tolerance,bedError));
        if (bedCoverage > 0.0f) {
            float3 bedExtinction = float3(1.32f,1.08f,0.81f)-0.62f*log(clamp(bedTint,float3(0.01f),float3(1.0f)));
            float3 bedTransmittance = bedCoverage*exp(-bedPath*bedExtinction)*(1.0f-smoothstep(1.6f,bedLimit,bedPath));
            body *= 1.0f-bedTransmittance;
            bedThrough = bedTransmittance*((1.0f-fresnel)*(1.0f-foam));
        }
    }
}
"""
