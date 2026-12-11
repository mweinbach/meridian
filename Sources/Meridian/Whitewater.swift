import Foundation

/// A depth guide is needed only when projected sheet and window bounds
/// overlap and a single ordering cannot account for all visible fragments.
@_spi(MeridianShaders) public enum WhitewaterOrder {
    case beforeGlass, afterGlass, crossing

    public init(sheets: [Draw], panes: [Draw], camera: Camera) {
        guard !sheets.isEmpty, !panes.isEmpty else { self = .beforeGlass; return }
        let forward = camera.forward, right = camera.right, up = camera.up
        func bounds(_ draw: Draw) -> (low: V3, high: V3) {
            let box = draw.mesh.bounds
            var low = V3(repeating: .infinity), high = -low
            for i in 0..<8 {
                let corner = V3(i & 1 == 0 ? box.low.x : box.high.x,
                                i & 2 == 0 ? box.low.y : box.high.y,
                                i & 4 == 0 ? box.low.z : box.high.z)
                let p = draw.transform(corner), z = dot(p,forward)
                let q = V3(dot(p,right)/max(z,camera.near),dot(p,up)/max(z,camera.near),z)
                low = pointwiseMin(low,q)
                high = pointwiseMax(high,q)
            }
            if low.z < camera.near {
                low.x = -.infinity; low.y = -.infinity
                high.x = .infinity; high.y = .infinity
            }
            return (low,high)
        }
        let windows = panes.map(bounds)
        var front = false, back = false
        for sheet in sheets {
            let s = bounds(sheet)
            for w in windows {
                if s.high.x < w.low.x || w.high.x < s.low.x || s.high.y < w.low.y || w.high.y < s.low.y { continue }
                front = front || s.low.z < w.high.z
                back = back || s.high.z >= w.low.z
                if front && back { self = .crossing; return }
            }
        }
        self = front ? .afterGlass : .beforeGlass
    }
}

extension Draw {
    /// Sheets, crests and droplets retain their submitted triangle order.
    /// Composite separate meshes far to near, even when several draw origins
    /// coincide at the camera and the positions are already camera-relative.
    @_spi(MeridianShaders) public static func whitewater(in draws: [Draw], forward: V3) -> [Draw] {
        func depth(_ draw: Draw) -> Float {
            let box = draw.mesh.bounds
            return dot(draw.transform((box.low + box.high) * 0.5), forward)
        }
        return draws.filter { $0.material.kind == .whitewater && !$0.mesh.indices.isEmpty }
            .sorted { depth($0) > depth($1) }
    }
}

// The solver supplies optical coverage and entrained air in UV.xy. Keep
// perforations transparent and make thin, clear sheets more transmissive.
// Use the same functions for OpenGL ES, desktop GL and both Metal paths.
@_spi(MeridianShaders) public let meridianWhitewaterShader = """
// A partial sheet ends over a few millimetres at a solid face or the
// moving sea. At long range half-float Z cannot resolve that interval.
float whitewaterContact(float behind, float z, float pixel) {
    float width = min(0.032f,0.008f+2.5f*pixel);
    return mix(smoothstep(0.0f,width,behind-z),1.0f,smoothstep(10.0f,30.0f,z));
}
float whitewaterCoverage(float thickness, float air, float nv) {
    float cover = saturate(thickness);
    // Low-density, highly aerated spray is carried by small rounded
    // volumes. Shorter chords at the silhouette soften their overlap.
    float mist = smoothstep(0.89f,0.97f,air)*(1.0f-smoothstep(0.20f,0.34f,cover));
    float chord = 0.07f+0.93f*nv*sqrt(nv);
    return cover*(1.0f-0.72f*(1.0f-cover)*(1.0f-air))*mix(1.0f,chord,mist);
}
float4 whitewaterResponse(float3 pos, float3 normal, float2 flow, float3 tint, float rough,
                          float3 V, float3 L, float3 key, float3 ambient, float3 environment,
                          float3 localLight, float seconds, float pixel) {
    float air = saturate(flow.y);
    float nv = saturate(dot(normal,V));
    float cover = whitewaterCoverage(flow.x,air,nv);
    float2 q = pos.xz + float2(0.37f,0.61f)*(pos.y+0.72f*seconds);
    float coarse = noise2(q*16.0f,65535)-0.5f;
    float fine = noise2(q*64.0f+2.0f*coarse,262143)-0.5f;
    float grain = 0.55f*coarse*(1.0f-smoothstep(0.016f,0.058f,pixel))
                + 0.45f*fine*(1.0f-smoothstep(0.004f,0.015f,pixel));
    cover += (0.29f+0.58f*air)*grain*cover*(1.0f-cover);

    // Foamy water carries light through both faces. On a thin sheet
    // more of the energy is in the reflected sky and the grazing lobe.
    float nl = dot(normal,L);
    float g = 1.0f-nv;
    float fresnel = 0.0204f + 0.9796f*g*g*g*g*g;
    float gloss = mix(0.29f,0.085f,air) * (0.56f+0.44f*fresnel);
    float highlight = pow(saturate(dot(normal,unit(L+V))),mix(110.0f,12.0f,saturate(rough+0.6f*air)));
    float3 irradiance = ambient*(0.70f+0.33f*air) + localLight*0.20f;
    irradiance += key*(0.082f+0.165f*max(nl,-0.67f*nl));
    float3 scatter = tint*irradiance*(0.49f+0.58f*air)*(1.0f+0.24f*grain);
    float3 reflection = environment*(0.18f+0.69f*fresnel) + key*highlight*0.52f;
    return float4(mix(scatter,reflection,gloss),saturate(cover));
}
"""

#if canImport(MetalKit)
let meridianWhitewaterMetal = """
\(meridianWhitewaterShader)
fragment float4 whitewaterFragment(Surface in [[stage_in]], constant Frame &f [[buffer(1)]],
                                   constant Object &o [[buffer(2)]], depth2d<float> shade [[texture(3)]],
                                   texture2d<float> panorama [[texture(6)]], texture2d<float> backdrop [[texture(7)]],
                                   depth2d<float> paneDepth [[texture(8)]],
                                   depth2d<float> wide [[texture(9)]]) {
    if (f.effects.y > 0 && in.relative.y+f.effects.x < 0) discard_fragment();
    if (o.material.w < 0 && in.clip.z > paneDepth.read(uint2(in.clip.xy))) discard_fragment();
    float3 V = -unit(in.relative), N = unit(in.normal);
    if (dot(N,V) < 0) N = -N;
    float3 R = reflect(-V,N);
    float day = smoothstep(0.0f,0.40f,f.sun.y);
    float3 ambient = f.probeGain.w >= 0 ? probeDiffuse(unit(N+float3(0,1.35f,0)),f)
                                       : float3(0.32f,0.42f,0.63f)*(0.18f+0.82f*day);
    float3 env = f.probeGain.w >= 0 ? probeSky(R,f,panorama,2.6f)
                                   : skylight(R,saturate(dot(R,f.sun.xyz)),day);
    float3 key = f.radiance.xyz*sunlight(in.relative,N,f,shade,wide,0,false);
    uint2 tile = min(uint2(15,8),uint2(in.clip.xy*f.viewport.xy*float2(16,9)));
    uint mask = f.tiles[tile.y*16+tile.x];
    float3 localLight = 0;
    while (mask != 0) {
        uint i = ctz(mask);
        mask &= mask-1;
        float3 delta = f.lights[i].position.xyz-in.relative;
        float d2 = dot(delta,delta), fade = 1-saturate(d2*f.lights[i].position.w);
        localLight += f.lights[i].power.xyz*(fade*fade*spotWeight(f.lights[i],unit(delta))/max(0.12f,d2));
    }
    float3 world = in.relative + float3(f.origin.x,f.effects.x,f.origin.z);
    float z = dot(in.relative,f.forward.xyz);
    float pixel = 2*f.up.w*f.viewport.y*z;
    float4 layer = whitewaterResponse(world,N,in.uv,o.color.xyz,o.emission.w,V,f.sun.xyz,key,
                                      ambient,env,localLight,f.diffuse[3].w,pixel);
    if (backdrop.get_width() > 1) {
        float d = backdrop.read(uint2(in.clip.xy)).r;
        float behind = 1.0f / mix(1.0f/f.sun.w,1.0f/f.forward.w,d);
        layer.a *= whitewaterContact(behind,z,pixel);
    }
    float3 haze = f.probeGain.w >= 0 ? probeSky(-V,f,panorama,5.0f)
                                    : skylight(-V,saturate(dot(-V,f.sun.xyz)),day);
    float transmission = exp(-max(0.0f,f.radiance.w)*length(in.relative));
    layer.rgb = mix(haze,layer.rgb,transmission);
    return layer;
}
"""
#endif
