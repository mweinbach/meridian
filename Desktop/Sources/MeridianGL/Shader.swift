import Foundation
@_spi(MeridianShaders) import Meridian

enum Shader {
    // Camera and lights 0–107, tile masks 108–179, skin and shafts 180–181,
    // storm and ocean 182–183, probe and SH 184–194, sampling parameters 195,
    // four camera-relative shelter transforms 196–207.
    static let frameCount = 208

    static let screen = """
    #version 330 core
    out vec2 uv;
    void main() {
        uv = vec2((gl_VertexID << 1) & 2, gl_VertexID & 2);
        gl_Position = vec4(2.0 * uv - 1.0, 1.0, 1.0);
    }
    """

    private static let vertex = """
    #version 330 core
    uniform vec4 frame[\(frameCount)];
    uniform vec4 object[8];
    layout(location=0) in vec3 position;
    layout(location=1) in vec3 normal;
    layout(location=2) in vec2 texcoord;
    layout(location=3) in vec4 liquidAttribute;
    out vec2 uv;
    out vec4 liquidData;
    out vec3 p, n;
    void transformVertex() {
        float c = object[0].w, s = object[1].w;
        mat3 rotation = mat3(c,0,s, 0,1,0, -s,0,c);
        p = rotation * (position * object[1].xyz) + object[0].xyz;
        // Lakes carry signed bed depth, oceans carry analytic world normals.
        n = object[4].x == 2.0 ? normal : normalize(rotation * (normal / object[1].xyz));
        if (object[4].x == 3.0) {
            vec2 world = (p.xz + frame[5].xz) * (6.2831853 / 4096.0);
            float gust = sin(dot(world,vec2(167,91)) + frame[5].w * 1.7);
            float flutter = sin(dot(world,vec2(-611,519)) + frame[5].w * 3.6);
            p.xz += vec2(.041,.019) * (gust + .31 * flutter);
        }
        uv = texcoord;
        liquidData = liquidAttribute * vec4(100,1,32,32);
    }
    """

    static let caster = vertex + """

    void main() {
        transformVertex();
        vec4 q = vec4(p, 1.0);
        gl_Position = vec4(dot(frame[7],q), dot(frame[8],q), dot(frame[9],q), 1.0);
    }
    """

    static let cutout = """
    #version 330 core
    uniform vec4 object[8];
    uniform sampler2D albedo;
    in vec2 uv;
    void main() {
        if (object[4].y > 0.0 && texture(albedo, uv).a < object[4].y) discard;
    }
    """

    static let mesh = vertex + """

    void main() {
        transformVertex();
        float z = dot(p,frame[2].xyz), a = frame[2].w, b = frame[3].w;
        gl_Position = vec4(dot(p,frame[0].xyz)/frame[0].w, dot(p,frame[1].xyz)/frame[1].w,
                           frame[194].w > 0.0 ? (2.0*z-a-b)/(b-a) : ((a+b)*z-2.0*a*b)/(b-a),
                           frame[194].w > 0.0 ? 1.0 : z);
    }
    """

    static let strandVertex = """
    #version 330 core
    uniform vec4 frame[\(frameCount)];
    uniform vec4 object[8];
    layout(location=0) in vec4 centerU;
    layout(location=1) in vec4 normalV;
    layout(location=2) in vec4 spanSide;
    out vec2 uv, strandFilter;
    out float vPerPixel;
    out vec3 p, n, strandTangent;
    vec3 unit(vec3 v) { return v*inversesqrt(max(dot(v,v),1e-30)); }
    void main() {
        float c = object[0].w, s = object[1].w;
        mat3 rotation = mat3(c,0,s, 0,1,0, -s,0,c);
        vec3 scale = object[1].xyz;
        p = rotation*(centerU.xyz*scale)+object[0].xyz;
        n = unit(rotation*(normalV.xyz/scale));
        uv = vec2(centerU.w,normalV.w);
        vec3 width = rotation*(spanSide.xyz*scale);
        strandTangent = unit(cross(n,width));
        vec3 right = frame[0].xyz, up = frame[1].xyz, forward = frame[2].xyz;
        float z = dot(p,forward), a = frame[2].w, b = frame[3].w, d = frame[194].w > 0.0 ? 1.0 : max(z,a);
        vec2 xy = vec2(dot(p,right),dot(p,up));
        vec2 axis = vec2(dot(strandTangent,right),dot(strandTangent,up)) - xy*(frame[194].w > 0.0 ? 0.0 : dot(strandTangent,forward)/d);
        vec2 side = vec2(-axis.y,axis.x)*inversesqrt(max(dot(axis,axis),1e-16));
        float radius = .25*length(width)/(d*frame[1].w*frame[10].y);
        float coc = min(22.0,object[5].w*abs(1.0-object[6].w/d));
        float support = sqrt(1.0+1.5*coc*coc);
        float repeatUnits = floor(.25*spanSide.w+.5);
        float meters = repeatUnits / (8192.0*max(length(transpose(rotation)*strandTangent/scale),1e-8));
        vPerPixel = meters > 0.0 ? (2.0*d*frame[1].w*frame[10].y)/max(meters*length(axis),1e-8) : 0.0;
        float offset = (spanSide.w-4.0*repeatUnits)*(radius+support);
        vec2 projected = xy/vec2(frame[0].w,frame[1].w) + side*(2.0*offset*d)*frame[10].xy;
        gl_Position = vec4(projected,frame[194].w > 0.0 ? (2.0*z-a-b)/(b-a) : ((a+b)*z-2.0*a*b)/(b-a),
                           frame[194].w > 0.0 ? 1.0 : z);
        // ES 3.0 has no noperspective qualifier. Cancel perspective correction
        // with clip W here and gl_FragCoord.w in the fragment shader.
        strandFilter = vec2(offset,radius)*(gl_Position.w/support);
    }
    """

    private static let shaftIntegral = meridianShaftIntegral
        .replacingOccurrences(of: "float2", with: "vec2")
        .replacingOccurrences(of: "float3", with: "vec3")
        .replacingOccurrences(of: "float4", with: "vec4")
        .replacingOccurrences(of: "saturate(", with: "sat(")
        .replacingOccurrences(of: "noise2(", with: "field(")

    private static let atmosphere = """
    #version 330 core
    uniform vec4 frame[\(frameCount)];
    uniform sampler2D panorama;
    #define storm frame[182]
    #define sea frame[183]
    #define probeGain frame[184]
    #define probeOptions frame[185]
    in vec2 uv;
    out vec4 color;
    float sat(float x) { return clamp(x,0.0,1.0); }
    vec3 unit(vec3 v) { return v * inversesqrt(max(dot(v,v), 1e-30)); }
    float field(vec2 q, int mask);
    \(shaftIntegral)
    vec3 scatteredLight(vec3 ray, float distance) {
        if (frame[181].x == 0.0) return vec3(0);
        float cosine = max(1e-6, dot(ray, frame[2].xyz));
        float start = frame[2].w / cosine, end = min(distance, frame[3].w / cosine);
        if (frame[6].x > 0.0) {
            if (ray.y <= 0.0) return vec3(0);
            start = max(start, -frame[10].w / ray.y);
        }
        if (start >= end) return vec3(0);
        vec3 mist = vec3(0.5 * frame[5].xz - 35.0 * frame[107].xy, sat(2.0 * frame[107].z));
        vec3 result = vec3(0);
        for (int i = 0; i < 4; ++i) {
            int word = int(frame[181][i]);
            if (word == 0) break;
            int slot = 11 + 3 * (word & 31);
            vec4 source = frame[slot], power = frame[slot+1];
            float amount = shaftIntegral(ray, start, end, source.xyz, source.w,
                                         frame[slot+2], power.w, frame[5].y, frame[4].w, mist);
            result += power.xyz * (float(word >> 5) * (1.0 / 4096.0) * amount);
        }
        return result;
    }
    vec3 sky(vec3 ray) {
        float mu = sat(dot(ray,frame[3].xyz));
        vec3 horizon = mix(vec3(.68,.79,.92),vec3(1.26,.85,.51),pow(mu,4.0));
        vec3 gradient = mix(horizon,vec3(.047,.16,.39),sqrt(sat(ray.y)));
        vec3 clearSky = gradient + frame[4].xyz * (.14*pow(mu,32.0) + 15.0*smoothstep(.99994,.99998,mu));
        return mix(clearSky, vec3(.23,.28,.33), .86*frame[107].z);
    }
    vec3 probeLocal(vec3 d) {
        return vec3(d.x*probeOptions.x + d.z*probeOptions.y, d.y, d.z*probeOptions.x - d.x*probeOptions.y);
    }
    vec3 probeRadiance(vec3 ray, float mip, float horizon) {
        vec3 d = probeLocal(ray);
        float longitude = dot(d.xz,d.xz) > 1e-16 ? atan(d.x,-d.z) : 0.0;
        float elevation = asin(clamp(d.y,-1.0,1.0));
        // Remap latitude only on distant sky rays. Materials retain the full sphere.
        if (horizon > 0.0) elevation = horizon + max(0.0,elevation)*(1.0-.63661977*horizon);
        vec2 st = vec2(.5 + .159154943*longitude, .5 - .318309886*elevation);
        return textureLod(panorama,st,max(0.0,mip-frame[195].z)).rgb * probeGain.rgb;
    }
    vec3 probeSky(vec3 ray, float mip) { return probeRadiance(ray,mip,frame[186].w); }
    vec3 probeDiffuse(vec3 normal) {
        vec3 d = probeLocal(normal);
        vec3 sum = frame[186].xyz + frame[187].xyz*d.x + frame[188].xyz*d.y + frame[189].xyz*d.z;
        sum += frame[190].xyz*(d.x*d.x) + frame[191].xyz*(d.y*d.y) + frame[192].xyz*(d.x*d.y);
        sum += frame[193].xyz*(d.x*d.z) + frame[194].xyz*(d.y*d.z);
        return max(vec3(0),sum) * probeGain.rgb;
    }
    vec3 probeReflection(vec3 ray, float rough) {
        return probeRadiance(ray,probeGain.w + 2.0*log2(max(.02,rough)) - 1.4,0.0);
    }
    float hashCorner(ivec2 q) {
        uint h = uint(q.x) * 0x8da6b343u ^ uint(q.y) * 0xd8163841u;
        h = (h ^ (h >> 16u)) * 0x7feb352du;
        h = (h ^ (h >> 15u)) * 0x846ca68bu;
        return float(h ^ (h >> 16u)) * 2.3283064365386963e-10;
    }
    float field(vec2 q, int mask) {
        ivec2 i = ivec2(floor(q));
        vec2 t = fract(q);
        t = t*t*(3.0-2.0*t);
        return mix(mix(hashCorner(i & mask),hashCorner((i+ivec2(1,0)) & mask),t.x),
                   mix(hashCorner((i+ivec2(0,1)) & mask),hashCorner((i+ivec2(1,1)) & mask),t.x),t.y);
    }
    float clouds(vec2 q, int octaves) {
        float sum = 0.0, w = 1.0, total = 0.0;
        for (int i=0; i<octaves; ++i) {
            sum += field(q,-1)*w;
            total += w;
            w *= .52;
            q = mat2(1.62,-1.23,1.23,1.62)*q + vec2(19.4,7.1);
        }
        return sum/total;
    }
    vec3 atmosphere(vec3 ray) {
        if (probeGain.w >= 0.0) {
            // Background blur and gain belong only to the primary camera.
            if (frame[6].x > 0.0) return probeSky(ray,0.0);
            vec3 background = probeSky(ray,probeOptions.w);
            if (storm.x > 0.0 && ray.y > -.07) {
                vec2 q = ray.xz*(1.8/(max(0.0,ray.y)+.195)) + frame[107].xy;
                float f = clouds(q,5), bank = smoothstep(.25,.76,f + storm.x*.29);
                vec3 scatter = probeDiffuse(vec3(0,1,0))*(.28+.55*(1.0-f));
                background = mix(background,scatter*vec3(.72,.84,1.06),storm.x*bank*smoothstep(-.07,.15,ray.y));
            }
            return background*probeOptions.z;
        }
        vec3 clearSky = sky(ray);
        if (ray.y <= .025) return clearSky;
        vec2 q = ray.xz * (2.35/(ray.y+.045)) + frame[107].xy;
        float f = clouds(q,6), g = clouds(q + frame[3].xz*.19,3);
        float cover = smoothstep(.49,.64,f+.19*frame[107].z+.22*storm.x)*smoothstep(.025,.19,ray.y);
        float lit = sat(.5 + 3.2*(f-g) + (.6-f));
        float mu = sat(dot(ray,frame[3].xyz));
        vec3 cloud = mix(vec3(.30,.40,.54),vec3(1.42,1.31,1.18),lit)
                   + frame[4].xyz*pow(mu,8.0)*(.10+.25*lit);
        return mix(clearSky,mix(cloud,cloud*vec3(.29,.34,.42),frame[107].z),.94*cover);
    }
    """

    static let sky = atmosphere + """

    void main() {
        vec2 ndc = uv*2.0-1.0;
        vec3 d = frame[2].xyz + frame[0].xyz*frame[0].w*ndc.x + frame[1].xyz*frame[1].w*ndc.y;
        vec3 ray = frame[194].w > 0.0 ? frame[2].xyz : normalize(d);
        color = vec4(min(vec3(65504), atmosphere(ray) + scatteredLight(ray, 1e20)), 65504.0);
    }
    """

    private static let localLights = atmosphere + """

    in vec3 p, n;
    float logDepth() {
        float depth = dot(p,frame[2].xyz);
        return frame[194].w > 0.0 ? (depth-frame[2].w)/(frame[3].w-frame[2].w) : log2(1.0+depth)/frame[10].z;
    }
    uint tileLights() {
        vec2 st = gl_FragCoord.xy * frame[10].xy;
        ivec2 cell = min(ivec2(15,8),ivec2(vec2(st.x,1.0-st.y)*vec2(16,9)));
        int tile = cell.y*16+cell.x;
        vec4 pair = frame[108+tile/2];
        vec2 halves = tile%2 == 0 ? pair.xy : pair.zw;
        return uint(halves.x) | (uint(halves.y) << 16u);
    }
    vec3 lightPower(int i, float cutoff, out vec3 L) {
        vec4 source = frame[11+3*i], radiance = frame[12+3*i];
        vec3 delta = source.xyz-p;
        float d2 = dot(delta,delta), fade = 1.0-d2*source.w;
        L = unit(delta);
        if (d2 < 1e-12 || fade <= 0.0) return vec3(0);
        float weight = 1.0;
        if (radiance.w > 0.0) {
            vec4 cone = frame[13+3*i];
            weight = smoothstep(0.0,1.0,(-dot(L,cone.xyz)-cone.w)*radiance.w);
        }
        return radiance.rgb*(weight*fade*fade/max(cutoff,d2));
    }
    """

    static let rain = localLights + """

    void main() {
        if (frame[6].x > .5 && p.y+frame[10].w < 0.0) discard;
        float taper = sat(1.0-abs(2.0*uv.x-1.0)/max(.0001,uv.y));
        float coverage = taper*smoothstep(0.0,.52,uv.y)*(1.0-smoothstep(.82,1.0,uv.y));
        float depth = length(p);
        vec3 light = vec3(.32,.41,.51) + .118*frame[4].xyz + storm.y*vec3(.54,.69,1);
        uint mask = tileLights();
        for (int i=0; i<int(frame[6].z) && mask!=0u; ++i,mask>>=1u) {
            vec3 L;
            if ((mask & 1u) != 0u) light += .128*lightPower(i,.2,L);
        }
        float alpha = .39*coverage*smoothstep(.46,1.6,depth)*(1.0-smoothstep(7.0,11.2,depth));
        color = vec4(min(light,vec3(8)),alpha);
        gl_FragDepth = logDepth();
    }
    """

    private static let lighting = localLights + """

    uniform vec4 object[8];
    uniform sampler2D albedo, normalMap, orm, blockers, shoreline;
    \(meridianContactUV.replacingOccurrences(of: "float2", with: "vec2")
        .replacingOccurrences(of: "float3", with: "vec3").replacingOccurrences(of: "float4", with: "vec4")
        .replacingOccurrences(of: "noise2(", with: "field("))
    vec2 basinCoat(vec3 point, vec3 normal) {
        vec3 response = vec3(object[5].w,object[6].w,object[7].w);
        vec4 params = vec4(frame[190].w,frame[191].w,frame[192].w,frame[193].w);
        #define BASIN_FETCH(i,j) texelFetch(shoreline,ivec2(i,j),0)
        \(meridianBasinFilm.replacingOccurrences(of:"float2",with:"vec2")
            .replacingOccurrences(of:"float3",with:"vec3").replacingOccurrences(of:"float4",with:"vec4"))
        #undef BASIN_FETCH
    }
    vec4 shoreSample(vec2 relative) {
        if (textureSize(shoreline,0).x == 1) return vec4(0);
        vec2 uv = shorelineUV(relative, frame[5].xz);
        if (any(lessThanEqual(uv,vec2(0))) || any(greaterThanEqual(uv,vec2(1)))) return vec4(0);
        int side = textureSize(shoreline,0).x, rows = textureSize(shoreline,0).y;
        int original = frame[191].w > 0.0 ? int(frame[190].w) : rows;
        if (original == 0) return vec4(0);
        if (rows <= side+side/4 && rows == original) return textureLod(shoreline,uv,0.0);
        // The tiled texture must not wrap the last segment row into the dry rim.
        float yCoord = clamp(uv.y*float(side),0.5,float(side)-0.5)/float(rows);
        vec4 raw = textureLod(shoreline,vec2(uv.x,yCoord),0.0);
        if (original <= side+side/4 || raw.x+raw.y+raw.w == 0.0) return raw;
        #define SHORE_FETCH(a,b) texelFetch(shoreline,ivec2(a,b),0)
        \(meridianContactFilter.replacingOccurrences(of:"float2",with:"vec2").replacingOccurrences(of:"float4",with:"vec4"))
        #undef SHORE_FETCH
    }
    uniform sampler2DShadow shadowMap;
    const float pi = 3.14159265;
    #ifdef FINE_STRAND
    in vec2 strandFilter;
    in float vPerPixel;
    in vec3 strandTangent;
    float strandCDF(float x) {
        float t = sat(1.0-abs(x));
        return x < 0.0 ? .5*t*t : 1.0-.5*t*t;
    }
    #endif
    \(meridianCharacterShader.replacingOccurrences(of: "float3", with: "vec3").replacingOccurrences(of: "saturate(", with: "sat("))
    \(meridianEyeShader.replacingOccurrences(of: "float2", with: "vec2").replacingOccurrences(of: "float3", with: "vec3").replacingOccurrences(of: "saturate(", with: "sat("))

    const vec2 shadowDisk[20] = vec2[20](\(meridianOpticalTaps.replacingOccurrences(of: "float2", with: "vec2")));
    float softShadow(vec3 st, vec3 geometric, float nl, vec2 texel) {
        // Estimate the penumbra from nearby blockers in shadow texels. GL's
        // light-space depth increases away from the source, and Y points up.
        float stepZ = .5*frame[195].x*length(frame[9].xyz), spread = frame[195].y;
        vec2 slope = vec2(dot(geometric,unit(frame[7].xyz)),dot(geometric,unit(frame[8].xyz)));
        slope *= stepZ * nl / max(.24*.24,nl*nl);
        float reach = min(30.0,1.4+126.0*spread), gapSum = 0.0, count = 0.0;
        for (int i=0; i<12; ++i) {
            vec2 delta = shadowDisk[i] * (reach * float(i) * .125);
            float raw = textureLod(blockers,st.xy+texel*delta,0.0).r;
            float gap = (st.z + dot(slope,delta) - raw) / stepZ;
            if (gap > .2 && gap*spread + 1.15 > length(delta)) {
                gapSum += min(gap,45.0/spread);
                count += 1.0;
            }
        }
        float radius = clamp(spread*gapSum/max(count,1.0),.92,34.0), lit = 0.0;
        for (int i=0; i<20; ++i) {
            vec2 delta = shadowDisk[i]*radius;
            lit += texture(shadowMap,st+vec3(delta*texel,dot(slope,delta)));
        }
        return .05*lit;
    }
    float visibility(vec3 geometric) {
        vec3 L = frame[3].xyz;
        float nl = dot(geometric,L);
        vec2 scale = frame[195].x > 0.0 ? vec2(1.6,.45)*frame[195].x : vec2(.092,.018);
        float skin = object[4].x == 4.0 ? 1.0 : 0.0;
        float side = object[4].x == 8.0 ? 1.0 : mix(sign(nl),1.0,skin);
        vec3 bias = geometric * side * scale.x * sqrt(max(0.0,1.0-nl*nl)) + scale.y*L;
        bias += geometric * (.0024*skin*(1.0-smoothstep(0.0,.44,abs(nl))));
        vec4 q = vec4(p + bias + vec3(0,frame[6].w,0),1);
        vec3 pos = vec3(dot(frame[7],q),dot(frame[8],q),dot(frame[9],q));
        float edge = max(abs(pos.x),max(abs(pos.y),abs(pos.z)));
        if (edge >= 1.0) return 1.0;
        vec3 st = .5*pos+.5;
        vec2 texel = 1.0/vec2(textureSize(shadowMap,0));
        if (frame[195].y > 0.0)
            return mix(softShadow(st,geometric,nl,texel),1.0,smoothstep(.82,1.0,edge));
        float sum = 0.0;
        // Hardware bilinear depth comparison per tap, tent reconstruction across taps.
        for (int y=-1; y<=1; ++y) {
            for (int x=-1; x<=1; ++x) {
                float weight = float((2-abs(x))*(2-abs(y)));
                sum += weight * texture(shadowMap,vec3(st.xy + vec2(x,y)*texel,st.z));
            }
        }
        return mix(sum/16.0,1.0,smoothstep(.78,1.0,edge));
    }

    vec3 brdf(vec3 N, vec3 V, vec3 L, vec3 diffuse, vec3 f0, float rough) {
        float nl = sat(dot(N,L)), nv = max(.001,dot(N,V));
        if (nl <= 0.0) return vec3(0);
        vec3 H = unit(V+L);
        float nh = sat(dot(N,H)), k = (rough+1.0)*(rough+1.0)*.125;
        float a2 = rough*rough*rough*rough, d = 1.0+(a2-1.0)*nh*nh;
        vec3 F = f0+(1.0-f0)*pow(1.0-sat(dot(V,H)),5.0);
        vec3 spec = F*a2/(4.0*d*d*mix(nv,1.0,k)*mix(nl,1.0,k));
        return ((1.0-F)*diffuse+spec)*(nl/pi);
    }
    vec3 direct(vec3 N, vec3 V, vec3 diffuse, vec3 f0, float rough, float shade, float mask, vec3 profile) {
        #ifdef FINE_STRAND
        profile = unit(strandTangent);
        #else
        if (object[4].x == 5.0) {
            vec2 a = dFdx(uv), b = dFdy(uv);
            profile = fiberDirection((dFdy(p)*a.x - dFdx(p)*b.x) * sign(a.x*b.y - a.y*b.x), N);
        }
        #endif
        vec3 sun = frame[3].xyz;
        float width = object[4].x == 8.0 && dot(profile,profile) > 0.0
            ? eyeSunRoughness(rough,frame[195].y) : rough;
        vec3 light = characterResponse(brdf(N,V,sun,diffuse,f0,rough), diffuse, N, V, sun,
                                       width, object[4].x, mask, profile) * frame[4].xyz * shade;
        uint activeLights = tileLights();
        for (int i=0; i<int(frame[6].z) && activeLights!=0u; ++i) {
            bool enabled = (activeLights & 1u) != 0u;
            activeLights >>= 1u;
            if (!enabled) continue;
            vec3 L, power = lightPower(i,.01,L);
            if (all(equal(power,vec3(0)))) continue;
            light += characterResponse(brdf(N,V,L,diffuse,f0,rough), diffuse, N, V, L,
                                       rough, object[4].x, mask, profile) * power;
        }
        return light;
    }
    vec3 direct(vec3 N, vec3 V, vec3 diffuse, vec3 f0, float rough, float shade, float mask) {
        return direct(N,V,diffuse,f0,rough,shade,mask,vec3(0));
    }
    vec3 mappedNormal(vec3 N, vec3 local) {
        vec3 dx = dFdx(p), dy = dFdy(p);
        vec2 u = dFdx(uv), v = dFdy(uv);
        float handed = sign(u.x*v.y-v.x*u.y);
        vec3 T = (dx*v.y-dy*u.y)*handed, B = (dy*u.x-dx*v.x)*handed;
        T = unit(T-N*dot(N,T));
        float orientation = sign(dot(cross(N,T),B));
        if (orientation == 0.0 || dot(local,local) == 0.0) return N;
        return unit(mat3(T,cross(N,T)*orientation,N)*local);
    }
    void outputHDR(vec3 lit, vec3 V, bool skin, vec3 backdrop, vec3 plateTransmission) {
        float density = max(0.0,frame[4].w);
        if (probeGain.w >= 0.0 || storm.x > 0.0)
            density *= exp(-.0048*max(0.0,frame[5].y+.5*p.y));
        float distance = frame[194].w > 0.0 ? dot(p,frame[2].xyz) : length(p), transmittance = exp(-density*distance);
        float z = clamp(dot(p,frame[2].xyz),0.0001,65504.0);
        vec3 haze = probeGain.w >= 0.0 ? probeSky(-V,5.0) : sky(-V);
        if (probeGain.w >= 0.0 && frame[186].w > 0.0 && transmittance < .92)
            haze = mix(haze, atmosphere(-V), smoothstep(.08, .86, 1.0-transmittance));
        vec3 shafts = scatteredLight(-V,distance);
        vec3 fogged = mix(haze,lit,transmittance) + shafts;
        // The transmitted backdrop already contains air scattering to the eye.
        fogged += plateTransmission*(backdrop - (haze*(1.0-transmittance) + shafts));
        color = vec4(clamp(fogged,0.0,65504.0),skin ? -z : z);
        // Logarithmic depth avoids losing distant layers with GL's [-1,+1] NDC range.
        gl_FragDepth = logDepth();
    }
    void outputHDR(vec3 lit, vec3 V, bool skin) {
        outputHDR(lit,V,skin,vec3(0),vec3(0));
    }
    """

    static let material = lighting + ShaderGraph.glsl + """

    uniform sampler2D irradiance, surfaceEmission;
    vec3 tracedAmbient(vec3 ambient, vec3 normal) {
        float c = object[0].w, s = object[1].w;
        mat3 inverseYaw = mat3(c,0,-s, 0,1,0, s,0,c);
        vec3 local = inverseYaw * (p - object[0].xyz);
        vec3 d = inverseYaw * normal, w = d*d;
        w *= w;
        vec3 size = object[7].xyz;
        vec3 q = clamp((local - object[5].xyz)*object[6].xyz, vec3(.5), size-.5);
        vec2 texel = 1.0/vec2(textureSize(irradiance,0));
        vec3 row = .5*vec3(lessThan(d,vec3(0)));
        vec4 light = vec4(0);
        if (w.x > .005) light += w.x*textureLod(irradiance,q.yz*texel+vec2(0,row.x),0.0);
        if (w.y > .005) light += w.y*textureLod(irradiance,(q.zx+vec2(size.y,0))*texel+vec2(0,row.y),0.0);
        if (w.z > .005) light += w.z*textureLod(irradiance,(q.xy+vec2(size.y+size.z,0))*texel+vec2(0,row.z),0.0);
        if (light.a <= .001) return ambient;
        float strength = object[4].w;
        return mix(ambient,light.rgb*(max(1.0,strength)/light.a),sat(strength));
    }
    \(meridianOceanSplash.replacingOccurrences(of: "float2", with: "vec2").replacingOccurrences(of: "noise2(", with: "field("))
    #define SHELTER_ROW(i) frame[196+i]
    float surfaceWetness(vec3 point) {
        float wet = frame[107].w;
        if (sea.x > 0.0 && (object[4].x == 0.0 || object[4].x == 1.0))
            wet = max(wet,splashWetness(point.xz+frame[5].xz,point.y+frame[10].w,sea.y));
        \(meridianSurfaceWetness.replacingOccurrences(of: "float4", with: "vec4"))
    }
    #undef SHELTER_ROW
    void waterFilm(inout vec3 N, inout float rough, vec3 geometric, float wet) {
        float kind = object[4].x;
        if (wet <= .001) return;
        if (kind == 4.0 || kind == 7.0) {
            // Skin and cloth retain drops in their own UV frame.
            vec2 q = uv * (kind == 4.0 ? 89.0 : 34.0);
            ivec2 cell = ivec2(floor(q));
            vec2 seed = vec2(hashCorner(cell),hashCorner(cell+ivec2(113,62)));
            vec2 xy = (fract(q)-.19-.61*seed)*vec2(1,.68+.24*seed.x);
            float radius = .047+.096*hashCorner(cell+ivec2(39,69));
            float size = max(.0001,max(fwidth(q.x),fwidth(q.y)));
            float bead = 1.0-smoothstep(radius-.22*size,radius+.65*size,length(xy));
            float caught = (kind == 4.0 ? .083 : .18)+.43*sat(geometric.y+.21);
            bead *= hashCorner(cell+ivec2(19,-12)) < caught*wet ? wet*(1.0-smoothstep(.14,.41,size)) : 0.0;
            N = unit(mix(N,mappedNormal(geometric,vec3(xy/radius,.82)),bead));
            rough = mix(rough,kind == 4.0 ? .217 : .165,bead);
        } else if (kind == 0.0 || kind == 1.0) {
            // Wrap cells on the same 4096 m grid as the camera origin.
            vec2 world = p.xz+frame[5].xz;
            float footprint = length(fwidth(world*4.0));
            if (geometric.y <= .78) return;
            float pool = .56*field(world*.5,2047)+.30*field(world*2.0,8191)+.14*field(world*8.0,32767);
            float cover = smoothstep(.63,.77,pool+wet*.31)*wet*smoothstep(.78,.995,geometric.y);
            vec2 q = world*4.0;
            ivec2 cell = ivec2(floor(q)) & 16383;
            vec2 seed = vec2(hashCorner(cell),hashCorner(cell+ivec2(113,62)));
            vec2 xy = fract(q)-.35-.3*seed;
            float dist = length(xy), age = fract(frame[5].w*(1.04+seed.x)+seed.y);
            float ring = dist-age*.43;
            float wave = sin(105.0*ring)*exp(-880.0*ring*ring)*(1.0-age);
            wave *= frame[107].z*(1.0-smoothstep(.015,.14,footprint));
            vec2 ripple = xy*(wave*.135/max(.001,dist));
            N = unit(mix(N,vec3(ripple.x,1,ripple.y),cover*.93));
            rough = mix(rough,.069,cover);
        }
    }
    vec3 biomeTint(float h, float slope) {
        vec3 g = mix(vec3(.29,.40,.14),vec3(.12,.25,.12),smoothstep(12.0,60.0,h));
        g = mix(vec3(1.05,.83,.56),g,smoothstep(1.8,6.0,h));
        g = mix(g,vec3(.51,.52,.56),max(smoothstep(.055,.225,slope),smoothstep(65.0,132.0,h)));
        g = mix(g,vec3(1.94,2.12,2.39),smoothstep(135.0,185.0,h-185.0*slope));
        return g*mix(.43,1.0,smoothstep(.12,1.2,h));
    }
    void terrain(inout vec3 base, inout vec3 N, inout float rough) {
        float h = p.y+frame[5].y;
        vec3 weights = N*N;
        weights *= weights;
        weights /= max(dot(weights,vec3(1)),1e-8);
        vec2 side = vec2(uv.y,h/8.0), front = vec2(uv.x,h/8.0);
        vec3 ground = texture(albedo,side).rgb * weights.x + base * weights.y
                    + texture(albedo,front).rgb * weights.z;
        vec3 macroColor = texture(albedo,uv/8.0).rgb / vec3(.42,.40,.36);
        base = ground * biomeTint(h,1.0-N.y) * mix(vec3(1),macroColor,.54);
        rough = mix(.38*rough,rough,smoothstep(.12,1.2,h));
        if (object[4].z > .5) {
            // Project each map's signed tangent perturbation into one world-space frame.
            vec2 a = texture(normalMap,side).xy * 2.0 - 1.0;
            vec2 b = texture(normalMap,uv).xy * 2.0 - 1.0;
            vec2 c = texture(normalMap,front).xy * 2.0 - 1.0;
            vec3 delta = weights.x*vec3(0,a.y,a.x) + weights.y*vec3(b.x,0,b.y) + weights.z*vec3(c,0);
            N = unit(N + delta - N*dot(N,delta));
        }
    }
    void main() {
        vec3 V = frame[194].w > 0.0 ? -frame[2].xyz : -unit(p), geometric = unit(n);
        bool foliage = object[4].x == 3.0;
        if ((foliage || object[4].x == 5.0 || object[4].x == 7.0) && dot(geometric,V)<0.0) geometric = -geometric;
        vec3 N = geometric;
        #ifdef FINE_STRAND
        vec2 dv = vec2(0.0,vPerPixel);
        vec4 texel = vPerPixel > 0.0 ? textureGrad(albedo,uv,dv,vec2(0.0)) : texture(albedo,uv);
        vec4 factors = vPerPixel > 0.0 ? textureGrad(orm,uv,dv,vec2(0.0)) : texture(orm,uv);
        #else
        vec4 texel = texture(albedo,uv);
        vec4 factors = texture(orm,uv);
        #endif
        GraphSurface graph = evaluateGraph(uv, dot(geometric,V), object[3].a, object[2].a);
        vec3 base = texel.rgb * graph.tint;
        float metal = sat(graph.metal*factors.b), rough = graph.rough*factors.g;
        if (object[4].x == 1.0) terrain(base,N,rough);
        else if (object[4].z > .5) {
            vec3 m = texture(normalMap,uv).rgb*2.0-1.0;
            N = mappedNormal(N,m);
            rough = filteredRoughness(rough, m);
        }
        if (texel.a < object[4].y || (frame[6].x > .5 && p.y+frame[10].w < 0.0)) discard;
        rough = clamp(rough,.05,1.0);
        base *= object[2].rgb;
        float wet = surfaceWetness(p);
        float film = wet*(.18+.82*sat(geometric.y));
        vec3 profile = vec3(0);
        bool cornea = object[4].x == 8.0 && object[5].w > 0.0 && factors.a > 0.0;
        if (cornea) {
            vec2 a = dFdx(uv), b = dFdy(uv);
            vec3 dx = dFdx(p), dy = dFdy(p);
            float handed = sign(a.x*b.y-a.y*b.x);
            IrisProjection eye = projectIris(uv,object[5].w,geometric,V,(dx*b.y-dy*a.y)*handed,
                                            (dy*a.x-dx*b.x)*handed,rough,dot(a,a)+dot(b,b));
            profile = eye.profile;
            cornea = dot(profile,profile) > 0.0;
            if (cornea) {
                vec3 pigment = textureGrad(albedo,eye.uv,a,b).rgb * object[2].rgb;
                base = mix(base,pigment*eye.transmission,sat(factors.a));
                rough = mix(rough,eye.roughness,sat(factors.a));
                film = 0.0;
            }
        }
        if (object[4].x == 4.0 && frame[180].w > 0.0 && factors.a > 0.0) {
            float raw = clamp(graph.rough*factors.g,.05,1.0);
            profile = makeSkinFilm(vec3(frame[180].xy,wet), factors.b, raw, geometric.y);
            metal *= 1.0 - sat(factors.a);
            film *= 1.0 - sat(factors.a);
        } else if (object[4].x == 4.0 && frame[180].w == 0.0) film *= .44;
        base *= 1.0 - .32*film*(1.0-metal);
        float floorRoughness = object[4].x == 7.0 ? max(.31,rough*.72) : .17;
        rough = mix(rough, min(floorRoughness,rough), film);
        float elevation = p.y+frame[10].w;
        if (sea.x > 1.0 && (object[4].x == 0.0 || object[4].x == 1.0) && elevation < max(4.1,1.36*sea.y+.52)) {
            vec4 coat = shoreSample(p.xz);
            float retained = shorelineFilm(coat,elevation);
            base *= 1.0-.27*retained*(1.0-metal);
            rough = mix(rough,min(.145,rough),retained);
            vec2 local = p.xz+frame[5].xz;
            float wash = shorelineWash(coat,vec3(local.x,elevation,local.y),geometric,frame[189].w);
            base = mix(base,vec3(.65,.76,.78),wash);
            rough = mix(rough,.77,wash);
            metal *= 1.0-wash;
        }
        if (frame[191].w > 0.0 && (object[4].x == 0.0 || object[4].x == 1.0)) {
            vec2 localFilm = basinCoat(p,geometric);
            base *= 1.0-localFilm.x*(1.0-0.54*metal);
            rough = mix(rough,min(rough,.13),localFilm.y);
        }
        waterFilm(N,rough,geometric,wet);
        vec3 diffuse = base*(1.0-metal), f0 = mix(vec3(cornea ? .021 : .04),base,metal);
        float shade = visibility(geometric);
        vec3 tissue = cornea ? eyeDiffuseNormal(N,profile,sat(factors.a)) : N;
        vec3 hemi = mix(vec3(.115,.092,.073),vec3(.34,.43,.58),.5+.5*tissue.y);
        if (probeGain.w >= 0.0) hemi = probeDiffuse(tissue);
        if (object[4].w > 0.0) hemi = tracedAmbient(hemi,geometric);
        vec3 R = reflect(-V,N);
        vec3 env = probeGain.w >= 0.0 ? probeReflection(R,rough)
                                      : mix(vec3(.11,.095,.075),min(sky(R),vec3(3)),smoothstep(-.22,.07,R.y));
        vec3 F = f0 + (max(vec3(1.0-rough),f0)-f0)*pow(1.0-sat(dot(N,V)),5.0);
        if (!cornea && probeGain.w >= 0.0) F *= 1.0-.56*rough;
        vec3 lit = hemi*diffuse + mix(env,hemi,rough*rough)*F;
        if (cornea) lit = mix(hemi*diffuse,mix(env,hemi,rough*rough),F);
        if (object[4].x == 4.0 && profile.x > 0.0) {
            float coat = sqrt(skinAlpha(rough*rough,profile));
            vec3 reflection = probeGain.w >= 0.0 ? probeReflection(R,coat) : env;
            lit = mix(lit,skinIndirect(profile,diffuse,hemi,env,reflection,dot(N,V),rough,coat),sat(factors.a));
        }
        lit *= sat(factors.r);
        if (probeGain.w >= 0.0) {
            vec3 dx = dFdx(N), dy = dFdy(N);
            rough = sqrt(min(1.0,rough*rough+min(.09,.16*(dot(dx,dx)+dot(dy,dy)))));
        }
        lit += direct(N,V,diffuse,f0,rough,shade,sat(factors.a),profile);
        if (foliage) {
            float back = sat(-dot(N,frame[3].xyz));
            float glow = pow(sat(dot(-V,frame[3].xyz)),5.0);
            lit += base*vec3(.93,1.0,.64)*frame[4].xyz*back*(.09+.23*glow)*shade;
        }
        vec3 emitted = object[3].rgb * max(vec3(0.0),texture(surfaceEmission,uv).rgb);
        outputHDR(lit+emitted,V,object[4].x == 4.0 && factors.a > 0.0);
        #ifdef FINE_STRAND
        // Integral of the normalized tent between the two physical edges.
        vec2 strip = strandFilter*gl_FragCoord.w;
        color.a = strandCDF(strip.x+strip.y) - strandCDF(strip.x-strip.y);
        #endif
    }
    """

    static let strandFragment = material.replacingOccurrences(
        of: "#version 330 core", with: "#version 330 core\n#define FINE_STRAND"
    )

    static let liquidExit = localLights + """

    void main() {
        if (dot(n,p) <= 0.0) discard;
        gl_FragDepth = logDepth();
    }
    """

    private static let transparent = lighting + """

    uniform sampler2D opaqueColor, opaqueDepth;
    float opaqueZ(vec2 st) {
        float depth = texture(opaqueDepth,st).r;
        return frame[194].w > 0.0 ? mix(frame[2].w,frame[3].w,depth) : exp2(depth*frame[10].z)-1.0;
    }
    vec2 project(vec3 point) {
        vec2 plane = vec2(dot(point,frame[0].xyz)/frame[0].w,dot(point,frame[1].xyz)/frame[1].w);
        return .5 + .5*plane/(frame[194].w > 0.0 ? 1.0 : max(.0001,dot(point,frame[2].xyz)));
    }
    """

    static let paneDepth = localLights + """
    uniform vec4 object[8];
    uniform sampler2D albedo;
    void main() {
        if (object[4].y > 0.0 && texture(albedo,uv).a < object[4].y) discard;
        gl_FragDepth = logDepth();
    }
    """

    static let whitewater = lighting + """

    uniform sampler2D opaqueDepth, contactDepth;
    \(meridianWhitewaterShader.replacingOccurrences(of: "float2", with: "vec2")
        .replacingOccurrences(of: "float3", with: "vec3").replacingOccurrences(of: "float4", with: "vec4")
        .replacingOccurrences(of: "noise2(", with: "field(").replacingOccurrences(of: "saturate(", with: "sat("))
    void main() {
        if (frame[6].x > .5 && p.y+frame[10].w < 0.0) discard;
        if (object[4].w < 0.0 && logDepth() < texelFetch(opaqueDepth,ivec2(gl_FragCoord.xy),0).r) discard;
        vec3 V = frame[194].w > 0.0 ? -frame[2].xyz : -unit(p), N = unit(n);
        if (dot(N,V) < 0.0) N = -N;
        vec3 R = reflect(-V,N);
        float day = smoothstep(0.0,.4,frame[3].y);
        vec3 ambient = probeGain.w >= 0.0 ? probeDiffuse(unit(N+vec3(0,1.35,0)))
                                          : vec3(.32,.42,.63)*(.18+.82*day);
        vec3 env = probeGain.w >= 0.0 ? probeSky(R,2.6) : sky(R);
        vec3 key = frame[4].xyz*visibility(N);
        vec3 nearby = vec3(0);
        uint mask = tileLights();
        for (int i=0; i<int(frame[6].z) && mask!=0u; ++i,mask>>=1u) {
            vec3 L;
            if ((mask & 1u) != 0u) nearby += lightPower(i,.12,L);
        }
        vec3 world = p + vec3(frame[5].x,frame[10].w,frame[5].z);
        float z = dot(p,frame[2].xyz);
        float pixel = 2.0*frame[1].w*frame[10].y*(frame[194].w > 0.0 ? 1.0 : z);
        vec4 layer = whitewaterResponse(world,N,uv,object[2].rgb,object[3].a,V,frame[3].xyz,key,
                                        ambient,env,nearby,frame[189].w,pixel);
        ivec2 size = textureSize(contactDepth,0);
        if (size.x > 1) {
            float behind = exp2(texelFetch(contactDepth,ivec2(gl_FragCoord.xy),0).r*frame[10].z)-1.0;
            layer.a *= whitewaterContact(behind,z,pixel);
        }
        vec3 haze = probeGain.w >= 0.0 ? probeSky(-V,5.0) : sky(-V);
        layer.rgb = mix(haze,layer.rgb,exp(-max(0.0,frame[4].w)*length(p)));
        color = layer;
        gl_FragDepth = logDepth();
    }
    """

    static let glass = transparent + """

    vec3 paneBackdrop(vec2 st, float z, float rough) {
        vec2 size = vec2(textureSize(opaqueColor,0));
        if (any(lessThanEqual(st,vec2(0))) || any(greaterThanEqual(st,vec2(1))) || opaqueZ(st) <= z)
            st = gl_FragCoord.xy*frame[10].xy;
        vec4 center = textureLod(opaqueColor,st,0.0);
        // Filtering across a foreground edge also blends its depth. Keep
        // subpixel refraction on smooth surfaces and snap at discontinuities.
        vec4 nearest = texelFetch(opaqueColor,ivec2(st*size),0);
        if (abs(abs(center.a)-abs(nearest.a)) > .002*abs(nearest.a)) center = nearest;
        float spread = .105*rough*rough;
        float footprint = spread*sat(1.0-z/max(z,abs(center.a)));
        float radius = min(11.0,.5*footprint/(frame[1].w*frame[10].y));
        if (radius < .5) return center.rgb;
        // Match the Metal disk in GL's bottom-left viewport. The backdrop
        // stores signed camera Z in alpha, including the resolved liquid.
        int taps = radius > 4.0 ? 19 : 8;
        vec2 scale = vec2(1,-1)*frame[10].xy*radius*(taps == 8 ? 1.55 : 1.0);
        vec3 sum = center.rgb;
        float weight = 1.0;
        for (int i=0; i<taps; ++i) {
            vec2 q = st + shadowDisk[i]*scale;
            if (any(lessThanEqual(q,vec2(0))) || any(greaterThanEqual(q,vec2(1)))) continue;
            vec4 tap = texelFetch(opaqueColor,ivec2(q*size),0);
            if (abs(tap.a) <= z) continue;
            sum += tap.rgb;
            weight += 1.0;
        }
        return sum/weight;
    }
    void main() {
        vec3 V = frame[194].w > 0.0 ? -frame[2].xyz : -unit(p), geometric = unit(n);
        if (dot(geometric,V) < 0.0) geometric = -geometric;
        vec3 N = geometric;
        vec4 texel = texture(albedo,uv), factors = texture(orm,uv);
        float rough = object[3].a*factors.g;
        if (object[4].z > .5) {
            vec3 m = texture(normalMap,uv).rgb*2.0-1.0;
            vec3 mapped = mappedNormal(geometric,m);
            if (dot(mapped,V) > 0.0) N = mapped;
            rough = filteredRoughness(rough,m);
        }
        if (texel.a < object[4].y) discard;
        rough = clamp(rough,.057,1.0);
        // Unpolarized dielectric reflectance, including both plate interfaces.
        const float eta = 1.52;
        float c = sat(dot(N,V)), t = sqrt(1.0-(1.0-c*c)/(eta*eta));
        float rs = (c-eta*t)/(c+eta*t), rp = (eta*c-t)/(eta*c+t);
        float f = .5*(rs*rs+rp*rp), fresnel = 2.0*f/(1.0+f);
        vec3 tint = pow(clamp(texel.rgb*object[2].rgb,0.0,1.0),vec3(1.0/t));
        // A 6 mm parallel plate displaces the ray but preserves its direction.
        float z = dot(p,frame[2].xyz);
        vec3 exitPoint = p+refract(-V,N,1.0/eta)*(.006/t);
        float bed = abs(texelFetch(opaqueColor,ivec2(gl_FragCoord.xy),0).a);
        float beyond = max(0.0,bed-dot(exitPoint,frame[2].xyz))/max(.001,dot(-V,frame[2].xyz));
        vec2 at = bed < 65500.0 ? project(exitPoint - V*beyond) : gl_FragCoord.xy*frame[10].xy;
        vec3 behind = paneBackdrop(at,z,rough);
        vec3 R = reflect(-V,N);
        vec3 reflected = probeGain.w >= 0.0 ? probeSky(R,probeGain.w+2.0*log2(rough)-1.4) : sky(R);
        vec3 front = reflected*(fresnel*sat(factors.r)) + object[3].rgb;
        vec3 dx = dFdx(N), dy = dFdy(N);
        rough = sqrt(min(1.0,rough*rough+min(.09,.16*(dot(dx,dx)+dot(dy,dy)))));
        front += direct(N,V,vec3(0),vec3(.04258),rough,visibility(geometric),0.0);
        outputHDR(front,V,false,behind,tint*(1.0-fresnel));
    }
    """

    private static let liquidInterface = meridianLiquidShader
        .replacingOccurrences(of: "noise2(", with: "field(")
        .replacingOccurrences(of: "float2", with: "vec2")
        .replacingOccurrences(of: "float3", with: "vec3")
        .replacingOccurrences(of: "float4", with: "vec4")
        .replacingOccurrences(of: "saturate(", with: "sat(")

    static let liquid = transparent + liquidInterface + """

    in vec4 liquidData;
    void main() {
        vec3 V = frame[194].w > 0.0 ? -frame[2].xyz : -unit(p), N = unit(n);
        if (dot(N,V) < 0.0) N = -N;
        vec2 flow = uv;
        vec3 base = object[2].rgb;
        float rough = object[3].a, occlusion = 1.0;
        if (object[5].w > 0.0) {
            flow = liquidData.xy;
            vec3 cycle = liquidCycle(frame[5].w);
            vec2 a = uv - liquidData.zw * cycle.x, b = uv - liquidData.zw * cycle.y;
            base *= mix(texture(albedo,a).rgb, texture(albedo,b).rgb, cycle.z);
            vec2 factors = mix(texture(orm,a).rg, texture(orm,b).rg, cycle.z);
            occlusion = sat(factors.r);
            rough *= factors.g;
            if (object[4].z > .5) {
                vec3 m = mix(texture(normalMap,a).rgb, texture(normalMap,b).rgb, cycle.z) * 2.0 - 1.0;
                vec3 bent = mappedNormal(N,m);
                if (dot(bent,V) > 0.0 && dot(bent,N) > 0.0) N = bent;
                rough = filteredRoughness(rough,m);
            }
        }
        vec2 screen = gl_FragCoord.xy*frame[10].xy;
        vec4 same = textureLod(opaqueColor,screen,0.0);
        float z = dot(p,frame[2].xyz);
        float back = object[5].x > 0.0 ? abs(same.a) : opaqueZ(screen);
        float thickness = clamp(min(back,abs(same.a))-z,.003,1.32);
        float thin = thinLiquidExit(z,back,abs(same.a));
        vec4 surfaceFlow = liquidInterface(p-object[0].xyz,N,flow,object[6],frame[5].w,thin,object[7]);
        if (dot(surfaceFlow.xyz,V) > 0.0 && dot(surfaceFlow.xyz,N) > 0.0) N = surfaceFlow.xyz;
        float foam = surfaceFlow.w;
        vec3 R = reflect(-V,N);
        rough = max(.065,rough);
        vec3 nx = dFdx(N), ny = dFdy(N);
        float variance = min(.012,.1*(dot(nx,nx)+dot(ny,ny)));
        rough = mix(sqrt(sqrt(rough*rough*rough*rough+variance)),.54,foam);
        vec3 reflected = probeGain.w >= 0.0 ? probeRadiance(R,rough*6.0,0.0) : sky(R);
        vec3 ambient = probeGain.w >= 0.0 ? probeDiffuse(N) : vec3(.23,.32,.46);
        ambient *= occlusion;
        vec3 ray = refract(-V,N,.75);
        float travel = min(.88,thickness/max(.32,dot(ray,frame[2].xyz)));
        vec2 q = project(p+travel*ray);
        vec4 through = textureLod(opaqueColor,q,0.0);
        vec2 entryUV = screen;
        float endZ = dot(p+travel*ray,frame[2].xyz);
        #define LIQUID_BED(point) textureLod(opaqueColor,point,0.0)
        \(meridianLiquidBed.replacingOccurrences(of: "float2", with: "vec2").replacingOccurrences(of: "float4", with: "vec4"))
        #undef LIQUID_BED
        float freePath = abs(through.a)-z-thickness;
        float stream = smoothstep(.85,2.25,flow.x)*thin;
        if (stream > 0.0 && freePath > 0.0 && z+thickness >= back-.001) {
            vec3 outgoing = liquidOutgoing(ray,N);
            float beyond = min(.62,freePath/max(.3,dot(outgoing,frame[2].xyz)));
            vec2 st = project(p+travel*ray+beyond*outgoing);
            vec4 farSide = textureLod(opaqueColor,st,0.0);
            vec2 bend = st-q;
            float aperture = (.018+.055*flow.y+.52*rough*rough)*beyond;
            vec2 radius = bend/max(.016,length(bend))*aperture/((z+beyond)*vec2(frame[0].w,frame[1].w));
            vec3 core = textureLod(opaqueColor,st+.48*radius,0.0).rgb+textureLod(opaqueColor,st-.48*radius,0.0).rgb;
            vec3 outer = textureLod(opaqueColor,st+radius,0.0).rgb+textureLod(opaqueColor,st-radius,0.0).rgb;
            vec3 filtered = .32*farSide.rgb+.23*core+.11*outer;
            vec2 edge = min(st,1.0-st);
            float valid = smoothstep(0.0,.045,min(edge.x,edge.y))*smoothstep(0.0,.06,abs(farSide.a)-z-thickness);
            through.rgb = mix(through.rgb,filtered,.78*valid*stream);
        }
        vec3 absorption = liquidAbsorption(base);
        vec3 body = mix(base*(.36+1.43*ambient),through.rgb,exp(-absorption*travel));

        // Refine each crossing before sampling the reflected surface.
        float previous = 0.0, lastGap = z-abs(same.a);
        for (int i=1; i<=12; ++i) {
            float t = float(i);
            float along = .035*t*(1.0+.34*t);
            vec3 point = p + R*along;
            vec2 hit = project(point), edge = min(hit,1.0-hit);
            if (min(edge.x,edge.y) <= 0.0 || dot(point,frame[2].xyz) <= 0.0) break;
            vec4 sampleColor = textureLod(opaqueColor,hit,0.0);
            float gap = dot(point,frame[2].xyz)-abs(sampleColor.a);
            if (gap > 0.0 && lastGap < 0.0) {
                float travelToHit = mix(previous,along,-lastGap/(gap-lastGap));
                vec3 crossing = p + R*travelToHit;
                sampleColor = textureLod(opaqueColor,project(crossing),0.0);
                float error = abs(dot(crossing,frame[2].xyz)-abs(sampleColor.a));
                float confidence = 1.0-smoothstep(.012,.04+.044*travelToHit,error);
                reflected = mix(reflected,sampleColor.rgb,confidence*smoothstep(0.0,.085,min(edge.x,edge.y)));
                break;
            }
            previous = along;
            lastGap = gap;
        }
        float fresnel = .0204+.9796*pow(1.0-sat(dot(N,V)),5.0);
        vec3 bubbles = vec3(.61,.76,.81)*foam;
        vec3 lit = mix(body,reflected*occlusion,fresnel)*(1.0-foam) + bubbles*ambient;
        lit += direct(N,V,bubbles,vec3(.0204),rough,visibility(N),0.0);
        outputHDR(lit+object[3].rgb,V,false);
    }
    """

    static let water = transparent + """

    uniform sampler2D reflectionColor;
    vec3 waves(vec2 coords, out float crest) {
        float t = frame[189].w;
        vec2 q = (p.xz+frame[5].xz)*(2.0*pi/4096.0);
        // Integral wavenumbers keep the analytic swells continuous across origin rebases.
        float a = dot(q,vec2(398,241)) - t*2.39;
        float b = dot(q,vec2(-217,847)) - t*3.48;
        float c = dot(q,vec2(1921,-689)) + t*5.27;
        vec3 amplitude = cos(vec3(a,b,c));
        vec2 slope = vec2(.033,.020)*amplitude.x + vec2(-.007,.028)*amplitude.y + vec2(.016,-.006)*amplitude.z;
        crest = .5 + .24*sin(a) + .16*sin(b) + .10*sin(c);
        if (object[4].z > .5) {
            vec2 x = texture(normalMap,coords+t*vec2(.012,.003)).xy * 2.0-1.0;
            vec2 y = texture(normalMap,vec2(coords.y,-coords.x)*3.0+t*vec2(-.007,.027)).xy * 2.0-1.0;
            vec2 z = texture(normalMap,vec2(coords.x+coords.y,coords.y-coords.x)*7.0-t*vec2(.043,.021)).xy * 2.0-1.0;
            slope += .38*x + .235*vec2(-y.y,y.x) + .115*vec2(z.x-z.y,z.y+z.x);
        }
        return normalize(vec3(slope.x,1.0,slope.y));
    }
    float shoreNoise(vec2 q, float frequency, float footprint) {
        float fade = smoothstep(.25,.85,footprint*frequency);
        return mix(field(q*frequency,int(4096.0*frequency)-1),.5,fade);
    }
    vec3 oceanReflection(vec3 V, vec3 N) {
        vec3 R = reflect(-V,N);
        vec3 env = probeGain.w >= 0.0 ? probeSky(R,2.65) : sky(R);
        if (frame[6].y < .5) return env;
        vec2 q = project(mix(-V,vec3(R.x,-R.y,R.z),.18));
        q.y = 1.0-q.y;
        vec2 border = min(q,1.0-q);
        float valid = smoothstep(0.0,.035,min(border.x,border.y));
        vec2 dx = clamp(.25*dFdx(q),-.009,.009), dy = clamp(.25*dFdy(q),-.009,.009);
        vec3 sum = texture(reflectionColor,q-dx-dy).rgb + texture(reflectionColor,q+dx-dy).rgb
                 + texture(reflectionColor,q-dx+dy).rgb + texture(reflectionColor,q+dx+dy).rgb;
        return mix(env,sum*.25,valid);
    }
    // Reflection depth is linear camera Z in the alpha channel. Match the
    // nearest Metal read and convert top-left coordinates to GL's bottom left.
    float oceanDepth(vec2 q) {
        ivec2 size = textureSize(reflectionColor,0);
        ivec2 texel = ivec2(vec2(q.x,1.0-q.y)*vec2(size));
        return abs(texelFetch(reflectionColor,clamp(texel,ivec2(0),size-1),0).a);
    }
    void ocean() {
        #define OCEAN_Z(q) oceanDepth(q)
        #define OCEAN_SLOPE(q) (object[4].z > .5 ? texture(normalMap,q).xy*2.0-1.0 : vec2(0))
        #define OCEAN_BAND(q, lod) textureLod(normalMap,q,lod)
        #define OCEAN_FOAM(q, lod) textureLod(orm,q,lod)
        float pixelAngle = 2.0*frame[1].w*frame[10].y;
        float t = frame[189].w, elapsed = frame[5].w, eyeHeight = frame[10].w;
        vec3 relative = p, geometric = unit(n), forward = frame[2].xyz;
        vec2 world = p.xz+frame[5].xz;
        float px = length(dFdx(p.xz)), py = length(dFdy(p.xz));
        float footprint = max(px,py), grainWidth = sqrt(px*py);
        vec2 drift = frame[107].xy, wind = storm.zw, wave = uv;
        vec2 axis = vec2(frame[187].w,frame[188].w);
        vec4 right = frame[0], up = frame[1];
        bool hasMirror = frame[6].y > .5;
        vec4 coast = shoreSample(relative.xz);
        vec2 washUV = shorelineUV(relative.xz,frame[5].xz);
        vec4 pool = vec4(0);
        vec2 current = vec2(0);
        if (textureSize(albedo,0).x > 1 && all(greaterThan(washUV,vec2(0))) && all(lessThan(washUV,vec2(1)))) {
            if (textureSize(albedo,0).y == 2*textureSize(albedo,0).x) {
                washUV.y *= 0.5;
                vec3 flow = textureLod(albedo,washUV+vec2(0,0.5),0.0).xyz;
                current = flow.xy/max(0.32,flow.z);
            }
            pool = textureLod(albedo,washUV,0.0);
        }
        \(meridianOceanDetail.replacingOccurrences(of: "float2", with: "vec2")
            .replacingOccurrences(of: "float3", with: "vec3").replacingOccurrences(of: "float4", with: "vec4")
            .replacingOccurrences(of: "saturate(", with: "sat("))
        vec3 V = frame[194].w > 0.0 ? -frame[2].xyz : -unit(p), N = waterN;
        vec3 result;
        if (spectral) {
            #define OCEAN_SKY(r) (probeGain.w >= 0.0 ? probeSky(r,2.45)*probeOptions.z : sky(r))
            #define OCEAN_MIRROR(q) textureLod(reflectionColor,vec2((q).x,1.0-(q).y),0.0).rgb
            vec3 eyeRay = V;
            \(meridianOceanMirror.replacingOccurrences(of: "float2", with: "vec2")
                .replacingOccurrences(of: "float3", with: "vec3"))
            result = reflected;
            #undef OCEAN_SKY
            #undef OCEAN_MIRROR
        } else {
            result = oceanReflection(V,N);
        }
        #undef OCEAN_Z
        #undef OCEAN_SLOPE
        #undef OCEAN_BAND
        #undef OCEAN_FOAM
        vec3 ambient = probeGain.w >= 0.0 ? probeDiffuse(vec3(0,1,0)) : vec3(.32,.42,.63);
        float shade = visibility(vec3(0,1,0));
        float scatter = .075+.78*crest+.72*sat(dot(V,-frame[3].xyz))+.095*gust+.095*length(tilt);
        vec3 body = object[2].rgb*(ambient*(.38+scatter)+frame[4].xyz*shade*(.038+.16*scatter));
        body += ambient*vec3(.54,.79,.88)*columnAir;
        float nv = sat(max(dot(V,N),.29*V.y));
        nv = min(1.0,sqrt(nv*nv+(1.0-nv*nv)*facetBias));
        float fresnel = .0204+.9796*pow(1.0-nv,5.0);
        vec2 bedCoord = gl_FragCoord.xy*frame[10].xy;
        vec3 bedTint = object[2].rgb;
        #define OCEAN_BED(q) texelFetch(opaqueColor,ivec2((q)*vec2(textureSize(opaqueColor,0))),0)
        \(meridianOceanTransmission.replacingOccurrences(of: "float2", with: "vec2")
            .replacingOccurrences(of: "float3", with: "vec3").replacingOccurrences(of: "float4", with: "vec4"))
        #undef OCEAN_BED
        vec3 whitewater = vec3(.72,.82,.84)*foam;
        vec3 lit = mix(body,result,fresnel)*(1.0-foam)+whitewater*ambient;
        float rough = mix(.13+.16*smoothstep(.074,1.5,footprint),.88,foam);
        vec3 dx = dFdx(N), dy = dFdy(N);
        float alpha = rough*rough;
        rough = sqrt(sqrt(alpha*alpha+min(.009,.12*(dot(dx,dx)+dot(dy,dy)))));
        lit += direct(N,V,whitewater,vec3(.0204),rough,shade,0.0);
        outputHDR(lit+object[3].rgb,V,false,bedBehind,bedThrough);
    }
    void main() {
        if (sea.x > 0.0) { ocean(); return; }
        float crest;
        vec3 V = frame[194].w > 0.0 ? -frame[2].xyz : -unit(p), N = waves(uv,crest);
        vec4 texel = texture(albedo,uv+frame[189].w*vec2(.003,.007));
        vec3 factors = texture(orm,uv).rgb;
        if (texel.a < object[4].y) discard;
        float shade = visibility(vec3(0,1,0));
        vec2 screen = gl_FragCoord.xy*frame[10].xy;
        vec3 right = frame[0].xyz;
        vec2 bend = vec2(dot(N,right),dot(N,cross(vec3(0,1,0),right)));
        float waterZ = dot(p,frame[2].xyz);
        float path = max(0.0,opaqueZ(screen)-waterZ)*length(p)/waterZ;
        float depth = max(0.0,n.y);
        vec2 refractedUV = screen - bend*.088*smoothstep(.0,1.7,path);
        // A refracted ray may hit a foreground object. Reject it instead of pulling
        // silhouettes into the lake when they cross the shoreline.
        float hit = opaqueZ(refractedUV);
        float hitY = hit*(frame[2].y+(2.0*refractedUV.y-1.0)*frame[1].w*frame[1].y);
        if (hit <= waterZ || hitY+frame[10].w > 0.0) refractedUV = screen;
        vec3 bed = texture(opaqueColor,refractedUV).rgb;
        vec3 transmission = exp(-min(path,80.0)*vec3(.58,.215,.154));
        vec3 deep = texel.rgb*object[2].rgb*(.34 + .31*shade)*factors.r;
        vec3 body = mix(deep,bed,transmission);

        vec3 R = reflect(-V,N);
        vec2 mirrorUV = vec2(screen.x,1.0-screen.y)+bend*vec2(.132,.21);
        vec3 reflected = probeGain.w >= 0.0 ? probeSky(R,2.65) : sky(R);
        if (frame[6].y > .5) {
            vec2 border = min(mirrorUV,1.0-mirrorUV);
            float valid = smoothstep(0.0,.025,min(border.x,border.y));
            reflected = mix(reflected,texture(reflectionColor,mirrorUV).rgb,valid);
        }
        float fresnel = .022+.978*pow(1.0-sat(dot(N,V)),5.0);
        vec3 lit = mix(body,reflected,fresnel);
        float rough = clamp(object[3].a*factors.g,.105,1.0);
        lit += direct(N,V,vec3(0),vec3(.022),rough,shade,0.0);
        float shore = min(depth,path*max(.12,abs(V.y)));
        float foam = 1.0-smoothstep(.02,.48,shore+.16-.34*crest);
        float froth = smoothstep(.34,.78,crest+1.8*length(N.xz));
        vec3 whitewater = vec3(.33,.43,.49) + frame[4].xyz*shade*sat(frame[3].y)/pi;
        lit = mix(lit,whitewater,.74*foam*froth);
        outputHDR(lit+object[3].rgb,V,false);
    }
    """

    private static let lensInput = """
    #version 330 core
    uniform vec4 frame[1];
    uniform sampler2D albedo;
    out vec4 color;
    #define float2 vec2
    #define float3 vec3
    #define float4 vec4
    #define int2 ivec2
    #define LENS_READ(q) texelFetch(albedo,q,0)

    """

    static let gatherBackground = lensInput + """
    void main() {
        vec4 optics = frame[0];
        ivec2 pixel = ivec2(gl_FragCoord.xy), dimensions = textureSize(albedo,0);
        \(meridianOpticalBackground)
        color = tile;
    }
    """

    static let optics = lensInput + """
    uniform sampler2D bokehPlate;
    #define LENS_AREA(q) textureLod(bokehPlate, (q) * plateScale, 0.0)
    const vec2 lensDisk[20] = vec2[20](\(meridianOpticalTaps));
    void main() {
        vec4 optics = frame[0];
        ivec2 pixel = ivec2(gl_FragCoord.xy), dimensions = textureSize(albedo,0);
        vec2 plateScale = 0.25 / vec2(textureSize(bokehPlate,0));
        \(meridianOpticalFilter)
        color = vec4(result,1.0);
    }
    """

    static let display = """
    #version 330 core
    uniform vec4 frame[1];
    uniform sampler2D albedo;
    in vec2 uv;
    out vec4 color;
    vec3 readPixel(ivec2 q) {
        return texelFetch(albedo,clamp(q,ivec2(0),textureSize(albedo,0)-1),0).rgb;
    }
    vec3 cubic(vec3 a, vec3 b, vec3 c, vec3 d, float t) {
        vec3 v = b+.5*t*(c-a+t*(2.0*a-5.0*b+4.0*c-d+t*(3.0*(b-c)+d-a)));
        return clamp(v,min(b,c),max(b,c));
    }
    vec3 row(ivec2 q, float t) {
        return cubic(readPixel(q-ivec2(1,0)),readPixel(q),readPixel(q+ivec2(1,0)),readPixel(q+ivec2(2,0)),t);
    }
    vec3 resolveImage() {
        vec2 ratio = frame[0].yz;
        if (all(equal(ratio,vec2(1)))) return texture(albedo,uv).rgb;
        if (all(lessThanEqual(ratio,vec2(1)))) {
            vec2 q = gl_FragCoord.xy*ratio-.5;
            ivec2 i = ivec2(floor(q));
            vec2 t = fract(q);
            return cubic(row(i-ivec2(0,1),t.x),row(i,t.x),row(i+ivec2(0,1),t.x),row(i+ivec2(0,2),t.x),t.y);
        }
        // Area-filter supersamples before exposure and display transfer.
        vec2 lo = (gl_FragCoord.xy-.5)*ratio, hi = lo+ratio;
        ivec2 end = min(ivec2(ceil(hi)),textureSize(albedo,0));
        vec3 sum = vec3(0);
        for (int y=int(lo.y); y<end.y; ++y) {
            for (int x=int(lo.x); x<end.x; ++x) {
                vec2 q = vec2(x,y), w = min(q+1.0,hi)-max(q,lo);
                sum += texelFetch(albedo,ivec2(x,y),0).rgb*(w.x*w.y);
            }
        }
        return sum/(ratio.x*ratio.y);
    }
    void main() {
        vec3 x = clamp(resolveImage()*frame[0].x,0.0,8.0);
        vec3 y = clamp(x*(2.51*x+.03)/(x*(2.43*x+.59)+.14),0.0,1.0);
        color = vec4(mix(12.92*y,1.055*pow(y,vec3(1.0/2.4))-.055,greaterThan(y,vec3(.0031308))),1.0);
    }
    """
}
