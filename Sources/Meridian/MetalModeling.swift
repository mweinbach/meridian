#if canImport(MetalKit)
import MetalKit

/// What the shaders read of one draw's modeling view. The layout is that of
/// `Modeling` in `meridianModelingSource`.
struct ModelingUniforms: BitwiseCopyable {
    struct Eight: BitwiseCopyable {
        var a = V4.zero, b = V4.zero, c = V4.zero, d = V4.zero, e = V4.zero, f = V4.zero, g = V4.zero, h = V4.zero

        init(_ values: [V4]) {
            precondition(values.count <= 8)
            withUnsafeMutableBytes(of: &self) { bytes in
                for (i, value) in values.enumerated() { bytes.storeBytes(of: value, toByteOffset: i * 16, as: V4.self) }
            }
        }
    }

    static let wire: UInt32 = 1, flat: UInt32 = 2, tinted: UInt32 = 4, edges: UInt32 = 8, turned: UInt32 = 16

    /// Shading, cavity strength, flags.
    var mode: V4
    /// What exposure multiplies light by, the display's headroom, the width of a line in pixels, and the object-space ring bitmask.
    var tone: V4
    /// Rings, planes, and the two distances in pixels at which cavity compares facings.
    var counts: V4
    /// Rows of the 3x3 matrix mapping a camera-relative offset back to unscaled object space.
    var ringBasisX, ringBasisY, ringBasisZ: V4
    /// Centre and radius, then normal and inner radius.
    var ringCenter, ringNormal: Eight
    /// `planeSide.w` is 1 where only the half on that side is drawn.
    var planePoint, planeNormal, planeSide, planeColor: Eight

    /// `edges` says the draw comes with a byte a triangle naming its polygon sides.
    init(_ look: ModelingLook, edges: Bool, exposure: Float, headroom: Float, height: Int) {
        var flags: UInt32 = 0
        if look.view.wireframe { flags |= Self.wire }
        if look.view.flat { flags |= Self.flat }
        if look.tinted { flags |= Self.tinted }
        if edges { flags |= Self.edges }
        // Metal calls the faces the engine winds as fronts the back, and a mirrored scale turns them over once more.
        if look.mirrored { flags |= Self.turned }
        let shading = Float(ModelingShading.allCases.firstIndex(of: look.view.shading)!)
        var ringMask: UInt32 = 0
        for (i, ring) in look.rings.enumerated() where ring.objectSpace { ringMask |= 1 << UInt32(i) }
        mode = V4(shading, look.view.cavity, Float(flags), 0)
        tone = V4(exp2f(exposure), headroom, ModelingLook.lineWidth(height: height), Float(ringMask))
        let radii = ModelingLook.cavityRadii(height: height)
        counts = V4(Float(look.rings.count), Float(look.planes.count), Float(radii.0), Float(radii.1))
        ringBasisX = V4(look.ringBasisX, 0)
        ringBasisY = V4(look.ringBasisY, 0)
        ringBasisZ = V4(look.ringBasisZ, 0)
        ringCenter = Eight(look.rings.map { V4($0.center, $0.radius) })
        ringNormal = Eight(look.rings.map { V4($0.normal, $0.inner) })
        planePoint = Eight(look.planes.map { V4($0.point, 0) })
        planeNormal = Eight(look.planes.map { V4($0.normal, 0) })
        planeSide = Eight(look.planes.map { V4($0.side, $0.side == .zero ? 0 : 1) })
        planeColor = Eight(look.planes.map { V4($0.color, 0) })
    }
}

/// What both Metal renderers share to draw modeling views: the looks as
/// textures and a buffer to stand in where a draw has no tints or edges.
final class MetalModelingAssets {
    private var looks = [ObjectIdentifier: any MTLTexture]()
    let blank: any MTLBuffer

    /// Modeling views compose over the picture in the fragment shader and
    /// find polygon edges from barycentric coordinates. A GPU without
    /// either draws the scene without them.
    static func isSupported(_ device: any MTLDevice) -> Bool {
        device.supportsFamily(.apple4) && device.supportsShaderBarycentricCoordinates
    }

    init(device: any MTLDevice) throws {
        guard let blank = device.makeBuffer(length: 64, options: .storageModeShared)
        else { throw MetalFailure("Cannot allocate modeling view storage") }
        memset(blank.contents(), 0, 64)
        self.blank = blank
    }

    func texture(_ look: Texture2D, device: any MTLDevice) throws -> any MTLTexture {
        if let made = looks[ObjectIdentifier(look)] { return made }
        let made = try metalTexture(look, device: device)
        looks[ObjectIdentifier(look)] = made
        return made
    }
}

extension MetalFrame {
    /// The draws of the main view a modeling view changes, each with its look.
    static func modeled(_ draws: [Draw]) -> [(draw: Draw, look: ModelingLook)] {
        draws.compactMap { draw in
            guard draw.display != nil, draw.metalLayer == .opaque, draw.mesh.indexCount > 0,
                  let look = ModelingLook(draw) else { return nil }
            return (draw, look)
        }
    }
}

/// The arithmetic of `SoftwareModeling.shade`, drawn over the surface the
/// scene pass laid down. Only a renderer that meets a modeling view
/// compiles it.
let meridianModelingSource = meridianMetalHead + """

struct Modeling {
    float4 mode;   // shading, cavity strength, flags
    float4 tone;   // exposure gain, display headroom, line width in pixels, object-space ring bitmask
    float4 counts; // rings, planes, the two cavity distances in pixels
    float4 ringBasisX, ringBasisY, ringBasisZ; // rows mapping camera-relative offset to unscaled object space
    float4 ringCenter[8], ringNormal[8]; // w = radius, inner radius
    float4 planePoint[8], planeNormal[8], planeSide[8], planeColor[8]; // planeSide.w = 1 where one mean is drawn
};
struct ModelingSurface {
    float4 clip [[position]];
    float3 relative;
    float3 normal;
    float2 uv;
    float4 tint;
};
constant uint modelingWire = 1, modelingFlat = 2, modelingTinted = 4, modelingEdges = 8, modelingTurned = 16;

vertex ModelingSurface modelingVertex(VertexIn v [[stage_in]], uint id [[vertex_id]], constant Frame &f [[buffer(1)]],
                                      constant Object &o [[buffer(2)]], constant Modeling &m [[buffer(5)]],
                                      const device uint *tints [[buffer(6)]]) {
    float3 p = o.offset.xyz + yaw(v.position * o.scale.xyz, o.offset.w, o.scale.w);
    float3 n = yaw(unit(v.normal * o.inverseScale.xyz), o.offset.w, o.scale.w);
    float4 tint = 0;
    if (uint(m.mode.z) & modelingTinted) {
        // Colour times strength, so a vertex with no tint does not darken its neighbours.
        uint t = tints[id];
        float strength = float(t >> 24) / 255.0f;
        tint = float4(float3(t & 255, (t >> 8) & 255, (t >> 16) & 255) * (strength / 255.0f), strength);
    }
    float4 clip = cameraClip(p, f);
    // Drawn again over the surface the scene pass laid down: stand a hair nearer than it.
    clip.z *= 1.00001f;
    return {clip, p, n, v.uv, tint};
}

// Light as the display transform shows it, and the light it shows as `shown`.
float3 modelingDisplay(float3 light, float headroom) {
    if (headroom > 0) {
        float span = headroom - 0.75f;
        float3 x = max(light, float3(0));
        return min(x, float3(0.75f)) + span * (1 - exp(-max(x - 0.75f, float3(0)) / span));
    }
    float3 x = clamp(light, float3(0), float3(8));
    return saturate(x * (2.51f * x + 0.03f) / (x * (2.43f * x + 0.59f) + 0.14f));
}
float3 modelingLight(float3 shown, float headroom) {
    if (headroom > 0) {
        float span = headroom - 0.75f;
        float3 y = clamp(shown, float3(0), float3(0.75f + 0.98f * span));
        return min(y, float3(0.75f)) - span * log(1 - max(y - 0.75f, float3(0)) / span);
    }
    float3 y = clamp(shown, float3(0), float3(0.985f));
    float3 a = 2.51f - y * 2.43f, b = 0.03f - y * 0.59f;
    return (sqrt(b * b + a * y * 0.56f) - b) / (a * 2);
}
float modelingDecoded(float s) {
    return s <= 0.04045f ? s / 12.92f : pow((s + 0.055f) / 1.055f, 2.4f);
}
float3 modelingDecoded(float3 c) {
    return float3(modelingDecoded(c.x), modelingDecoded(c.y), modelingDecoded(c.z));
}
float modelingLuminance(float3 c) {
    return dot(c, float3(0.2126f, 0.7152f, 0.0722f));
}

// The plane of the triangle under a pixel, turned to face the viewer.
float3 modelingFacet(float3 p) {
    float3 n = unit(cross(dfdx(p), dfdy(p)));
    return dot(n, p) > 0 ? -n : n;
}
float3 modelingNormal(ModelingSurface in, bool front, uint flags) {
    if (flags & modelingFlat) return modelingFacet(in.relative);
    float3 soft = unit(in.normal);
    return front != bool(flags & modelingTurned) ? -soft : soft;
}

// The look of a surface facing `n`, read from its painted sphere.
float3 modelingPainted(texture2d<float> looks, float3 n, float3 direction, float3 up) {
    constexpr sampler plain(coord::normalized, address::clamp_to_edge, filter::linear);
    float3 across = unit(cross(direction, up)), along = cross(across, direction);
    float x = dot(n, across), y = dot(n, along), z = -dot(n, direction);
    float r = x * x + y * y;
    if (z < 0 || r > 1) {
        float s = 1 / max(1e-6f, sqrt(r));
        x *= s;
        y *= s;
    }
    float edge = 0.5f / float(looks.get_width());
    return looks.sample(plain, float2(clamp(x * 0.5f + 0.5f, edge, 1 - edge), clamp(0.5f - y * 0.5f, edge, 1 - edge)), level(0)).rgb;
}

// How much longer the texture lies along one direction of the surface than across it.
float modelingStretch(float3 e1, float3 e2, float2 t1, float2 t2) {
    float p11 = dot(e1, e1), p12 = dot(e1, e2), p22 = dot(e2, e2);
    float u11 = dot(t1, t1), u12 = dot(t1, t2), u22 = dot(t2, t2);
    float area = p11 * p22 - p12 * p12, mapped = u11 * u22 - u12 * u12;
    if (!(area > 0)) return 1;
    float mean = 0.5f * (p22 * u11 - 2 * p12 * u12 + p11 * u22) / area, product = mapped / area;
    float spread = sqrt(max(0.0f, mean * mean - product));
    if (!(mean - spread > 1e-12f * mean) || !(mean > 0)) return 1e30f;
    return sqrt((mean + spread) / (mean - spread));
}

// How sharply the surface turns at a pixel: above zero on a ridge, below in a crease.
float4 modelingFacing(texture2d<float> guide, float4 here, int2 at, int2 step, float limit) {
    int2 to = at + step;
    if (to.x < 0 || to.y < 0 || to.x >= int(guide.get_width()) || to.y >= int(guide.get_height())) return here;
    float4 there = guide.read(uint2(to));
    // A neighbour much nearer or farther is another surface.
    return there.w > 0 && abs(there.z - here.z) <= limit ? there : here;
}
float modelingBend(texture2d<float> guide, float4 here, int2 at, int r, float rowStep, bool ortho) {
    float limit = 8 * float(r) * (ortho ? 1.0f : here.z) * rowStep;
    return (modelingFacing(guide, here, at, int2(r, 0), limit).x - modelingFacing(guide, here, at, int2(-r, 0), limit).x)
         + (modelingFacing(guide, here, at, int2(0, -r), limit).y - modelingFacing(guide, here, at, int2(0, r), limit).y);
}

// The facing and distance of the nearest surface a cavity view shades.
fragment float4 modelingGuide(ModelingSurface in [[stage_in]], bool front [[front_facing]],
                              constant Frame &f [[buffer(1)]], constant Modeling &m [[buffer(5)]]) {
    float3 n = modelingNormal(in, front, uint(m.mode.z));
    return float4(dot(n, f.right.xyz), dot(n, f.up.xyz), dot(in.relative, f.forward.xyz), 1);
}

fragment float4 modeling(ModelingSurface in [[stage_in]], bool front [[front_facing]], float3 share [[barycentric_coord]],
                         uint primitive [[primitive_id]], float4 below [[color(0)]],
                         constant Frame &f [[buffer(1)]], constant Modeling &m [[buffer(5)]],
                         const device uchar *edges [[buffer(7)]],
                         texture2d<float> looks [[texture(14)]], texture2d<float> checker [[texture(15)]],
                         texture2d<float> guide [[texture(16)]]) {
    uint flags = uint(m.mode.z);
    int shading = int(m.mode.x);
    float gain = m.tone.x, headroom = m.tone.y;
    float3 p = in.relative, direction = viewDirection(p,f), soft = unit(in.normal);
    float depth = dot(p, f.forward.xyz), rowStep = 2 * f.up.w * f.viewport.y;
    // Every derivative is taken before a branch.
    float3 px = dfdx(p), py = dfdy(p), sx = dfdx(share), sy = dfdy(share);
    float2 ux = dfdx(in.uv), uy = dfdy(in.uv);
    float3 n = modelingNormal(in, front, flags);

    float3 color;
    if (shading == 0) {
        color = modelingDisplay(below.rgb * gain, headroom);
    } else if (shading <= 2) {
        color = modelingPainted(looks, n, direction, f.up.xyz);
    } else if (shading == 3) {
        color = modelingDecoded(n * 0.5f + 0.5f);
    } else {
        float form = modelingLuminance(modelingPainted(looks, n, direction, f.up.xyz));
        color = checker.sample(tiled, in.uv, gradient2d(ux, uy)).rgb * (0.38f + 0.62f * min(1.25f, form / 0.5f));
        color = mix(color, float3(0.9f, 0.1f, 0.06f), 0.6f * smoothstep(1.3f, 3.0f, modelingStretch(px, py, ux, uy)));
    }

    if (in.tint.w > 1e-4f) color = mix(color, modelingDecoded(in.tint.rgb / in.tint.w), saturate(in.tint.w));

    if (m.mode.y > 0) {
        int2 at = int2(in.clip.xy);
        float4 here = guide.read(uint2(at));
        float bend = here.w > 0 ? 0.5f * (modelingBend(guide, here, at, int(m.counts.z), rowStep, parallelView(f))
                                           + modelingBend(guide, here, at, int(m.counts.w), rowStep, parallelView(f))) : 0;
        float crease = smoothstep(0.03f, 0.5f, -bend), ridge = smoothstep(0.03f, 0.5f, bend);
        color = mix(color, color * 0.25f, saturate(0.6f * m.mode.y * crease));
        color = mix(color, color * 1.45f + 0.06f, saturate(0.4f * m.mode.y * ridge));
    }

    if (flags & modelingWire) {
        uint sides = flags & modelingEdges ? uint(edges[primitive]) : 7u;
        // A share falls from 1 at its corner to 0 on the side opposite, so
        // it over its slope is the distance to that side in pixels.
        float3 slope = max(sqrt(sx * sx + sy * sy), float3(1e-12f));
        float3 away = share / slope;
        float nearest = 1e30f;
        if (sides & 1) nearest = min(nearest, away.z);
        if (sides & 2) nearest = min(nearest, away.x);
        if (sides & 4) nearest = min(nearest, away.y);
        float ink = 1 - smoothstep(0.5f * m.tone.z, 0.5f * m.tone.z + 1, nearest);
        // Triangles a few pixels across would be all line: let them fade to a tone.
        ink *= 0.85f * saturate(1 / (5 * max(slope.x, max(slope.y, slope.z))));
        // Dark lines, turning light where the surface under them is too dark to show one.
        float pale = 1 - smoothstep(0.03f, 0.09f, modelingLuminance(color));
        color = mix(color, mix(color * 0.12f, color + (1 - color) * 0.6f, pale), ink);
    }

    float pixel = cameraW(depth,f) * rowStep;
    uint ringMask = uint(m.tone.w);
    float3 rb0 = m.ringBasisX.xyz, rb1 = m.ringBasisY.xyz, rb2 = m.ringBasisZ.xyz;
    float rbDet = dot(rb0, cross(rb1, rb2));
    float3 brush = float3(1.0f, 0.94f, 0.80f);
    for (int i = 0; i < int(m.counts.x); ++i) {
        bool inObject = (ringMask & (1u << uint(i))) != 0u;
        float3 ringN = soft;
        if (inObject) {
            float3 nObj = float3(dot(cross(rb1, rb2), soft), dot(cross(rb2, rb0), soft), dot(cross(rb0, rb1), soft));
            if (rbDet < 0) nObj = -nObj;
            ringN = unit(nObj);
        }
        if (dot(ringN, m.ringNormal[i].xyz) <= -0.25f) continue;
        float3 delta = p - m.ringCenter[i].xyz;
        float d, invGrad = 1.0f;
        if (inObject) {
            float3 u = float3(dot(rb0, delta), dot(rb1, delta), dot(rb2, delta));
            d = length(u);
            float3 uHat = d > 1e-12f ? u / d : float3(1.0f, 0.0f, 0.0f);
            float3 grad = rb0 * uHat.x + rb1 * uHat.y + rb2 * uHat.z;
            invGrad = 1.0f / max(length(grad), 1e-12f);
        } else {
            d = length(delta);
        }
        float radius = m.ringCenter[i].w, inner = m.ringNormal[i].w;
        if (d < radius) color = mix(color, brush, 0.06f);
        float off = abs(d - radius) * invGrad;
        color *= 1 - 0.45f * (1 - smoothstep(0.75f * 2.2f * pixel, 1.75f * 2.2f * pixel, off));
        color = mix(color, brush, 1 - smoothstep(0.75f * pixel, 1.75f * pixel, off));
        if (inner > 0) color = mix(color, brush, 0.5f * (1 - smoothstep(0.75f * pixel, 1.75f * pixel, abs(d - inner) * invGrad)));
    }
    for (int i = 0; i < int(m.counts.y); ++i) {
        float3 q = p - m.planePoint[i].xyz;
        if (m.planeSide[i].w > 0 && dot(q, m.planeSide[i].xyz) < 0) continue;
        float off = abs(dot(q, m.planeNormal[i].xyz));
        color = mix(color, m.planeColor[i].rgb, 0.85f * (1 - smoothstep(0.75f * pixel, 1.75f * pixel, off)));
    }
    return float4(modelingLight(color, headroom) / gain, 1);
}
"""

/// `surface` and `surfaceLit` shading each triangle by its own plane, for a
/// modeling view that keeps the scene's light and asks for facets.
let meridianFacetedSource = meridianMetalHead
    + meridianSurfaceShader(emitters: false, faceted: true) + meridianFinishShader(emitters: false)
    + meridianSurfaceShader(emitters: true, faceted: true) + meridianFinishShader(emitters: true)
#endif
