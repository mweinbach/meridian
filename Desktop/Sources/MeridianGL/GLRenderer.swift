#if os(Android) || canImport(CSDL3)
import Foundation
#if os(Android)
import CAndroidApp
#else
import CSDL3
#endif
@_spi(MeridianShaders) import Meridian

/// Owns a GL 3.3 or GLES 3 context's rendering state. Construct, present and release with that
/// context current on the same thread. Presentation leaves buffer swapping to the host.
public final class GLRenderer {
    private let gl: GL
    private var hud: MissionHUD?
    private let surface, water, shadow, sky, display: Program
    private let target, reflection, refraction, shadowMap: Target
    private var focused, bokehPlate: Target?
    private var gatherBackground: Program?
    private var optics, strands, rain, liquid, liquidExit, glass, whitewater: Program?
    private var paneDepth: Program?
    private var windowGuide: Target?
    private let white: Image
    private var graphCode: GLuint = 0
    private var graphWords = [V4]()
    private var panorama: Image?
    private var empty: GLuint = 0, blockerSampler: GLuint = 0
    private var geometry: [Geometry.Key: Geometry] = [:]
    private var indices: [ObjectIdentifier: MeshIndices] = [:]
    private var images: [ObjectIdentifier: Image] = [:]
    private var frame = [V4](repeating: .zero, count: Shader.frameCount)
    private var object = [V4](repeating: .zero, count: 8)

    public init() throws {
        let gl = GL()
        self.gl = gl
        target = Target(gl)
        reflection = Target(gl)
        refraction = Target(gl)
        shadowMap = Target(gl, shadow: true)
        white = Image(try Texture2D(width: 1, height: 1, pixels: [V4(repeating: 1)]), gl: gl)
        surface = try Program(gl, vertex: Shader.mesh, fragment: Shader.material)
        water = try Program(gl, vertex: Shader.mesh, fragment: Shader.water)
        shadow = try Program(gl, vertex: Shader.caster, fragment: Shader.cutout)
        sky = try Program(gl, vertex: Shader.screen, fragment: Shader.sky)
        display = try Program(gl, vertex: Shader.screen, fragment: Shader.display)
        gl.genVAO(1, &empty)
        // Read the same shadow texture as raw depth and hardware-filtered comparison.
        gl.genSamplers(1, &blockerSampler)
        gl.samplerParameter(blockerSampler, GLenum(GL_TEXTURE_MIN_FILTER), GL_NEAREST)
        gl.samplerParameter(blockerSampler, GLenum(GL_TEXTURE_MAG_FILTER), GL_NEAREST)
        gl.samplerParameter(blockerSampler, GLenum(GL_TEXTURE_WRAP_S), GL_CLAMP_TO_EDGE)
        gl.samplerParameter(blockerSampler, GLenum(GL_TEXTURE_WRAP_T), GL_CLAMP_TO_EDGE)
    }

    deinit {
        gl.deleteTextures(1, &graphCode)
        gl.deleteSamplers(1, &blockerSampler)
        gl.deleteVAO(1, &empty)
    }

    private func bind(_ texture: Texture2D?, unit: GLint) {
        gl.activate(GLenum(GL_TEXTURE0 + unit))
        guard let texture else { white.bind(); return }
        image(texture).bind()
    }

    private func image(_ texture: Texture2D) -> Image {
        let id = ObjectIdentifier(texture)
        if let existing = images[id] { return existing }
        let image = Image(texture, gl: gl)
        images[id] = image
        return image
    }

    private func begin(_ program: Program, vectors: GLsizei = GLsizei(Shader.frameCount)) {
        gl.use(program.id)
        frame.withUnsafeBytes {
            gl.uniformVec(program.frame, vectors, $0.baseAddress!.assumingMemoryBound(to: Float.self))
        }
    }

    private func fullscreen(_ program: Program, parameters: V4) {
        gl.bindVAO(empty)
        gl.use(program.id)
        withUnsafeBytes(of: parameters) {
            gl.uniformVec(program.frame, 1, $0.baseAddress!.assumingMemoryBound(to: Float.self))
        }
        gl.drawArrays(GLenum(GL_TRIANGLES), 0, 3)
    }

    private func submit(_ draw: Draw, to program: Program, strandOptics: V4? = nil, behindGlass: Bool = false) {
        let m = draw.material
        object[0] = V4(draw.offset, cosf(draw.yaw))
        object[1] = V4(draw.scale, sinf(draw.yaw))
        object[2] = V4(m.color, m.metallic)
        object[3] = V4(m.emission, m.roughness)
        let gi = program === surface || strandOptics != nil ? draw.irradiance : nil
        object[4] = V4(Float(m.kind.rawValue), m.alphaCutoff, m.normalMap == nil ? 0 : 1, behindGlass ? -1 : gi?.strength ?? 0)
        if let gi {
            object[5] = V4(gi.origin, 0)
            object[6] = V4(gi.density, 0)
            object[7] = V4(gi.size, 0)
            bind(gi.texture, unit: 7)
        }
        if let strandOptics {
            // The atlas uses only xyz. The strand vertex shader also needs
            // the lens radius and focal distance, including a zero-radius mirror.
            object[5].w = strandOptics.x
            object[6].w = strandOptics.y
        } else if m.kind == .eye { object[5].w = m.corneaRadius }
        let basin = frame[191].w > 0 && program === surface && (m.kind == .standard || m.kind == .terrain)
        if basin {
            object[5].w = m.basinResponse.x
            object[6].w = m.basinResponse.y
            object[7].w = m.basinResponse.z
        }
        if m.kind == .liquid {
            object[5] = V4(m.liquidIsOpen ? 1 : 0, 0, 0, m.hasLiquidMaps ? 1 : 0)
            object[6] = m.liquidFrequencies
            object[7] = m.liquidStrength
        }
        object.withUnsafeBytes {
            let count: GLsizei = gi != nil || strandOptics != nil || basin || m.kind == .liquid ? 8 : m.kind == .eye ? 6 : 5
            gl.uniformVec(program.object, count, $0.baseAddress!.assumingMemoryBound(to: Float.self))
        }
        bind(m.albedo, unit: 0)
        if program !== shadow {
            bind(m.normalMap, unit: 1)
            bind(m.orm, unit: 2)
        }
        if program === surface || program === strands {
            bind(m.emissionMap, unit: 4)
            bindGraph(m)
        }
        let id = Geometry.Key(mesh: ObjectIdentifier(draw.mesh), strand: strandOptics != nil)
        if geometry[id] == nil {
            let key = ObjectIdentifier(draw.mesh.topology)
            let faces = indices[key] ?? MeshIndices(draw.mesh.topology, gl: gl)
            indices[key] = faces
            geometry[id] = Geometry(draw.mesh, indices: faces, strandColumns: id.strand ? draw.strandColumns : 0, gl: gl)
        }
        geometry[id]!.draw()
    }

    /// ES 3.0 guarantees 16 fragment samplers. The last slot carries the
    /// program as a row of floats, leaving the shared frame uniform block alone.
    private func bindGraph(_ material: Material) {
        let words = material.shader?.words ?? [.zero]
        if graphCode == 0 {
            gl.genTextures(1, &graphCode)
            gl.activate(GLenum(GL_TEXTURE15))
            gl.bindTexture(tex2D, graphCode)
            gl.parameter(tex2D, GLenum(GL_TEXTURE_MIN_FILTER), GL_NEAREST)
            gl.parameter(tex2D, GLenum(GL_TEXTURE_MAG_FILTER), GL_NEAREST)
        }
        if words != graphWords {
            gl.activate(GLenum(GL_TEXTURE15))
            gl.bindTexture(tex2D, graphCode)
            words.withUnsafeBytes {
                gl.image(tex2D, 0, GL_RGBA32F, GLsizei(words.count), 1, 0, rgba, floatType, $0.baseAddress)
            }
            graphWords = words
        }
        if material.shader != nil {
            for i in 0..<ShaderGraph.maxTextures { bind(material.shaderImage(i), unit: GLint(11 + i)) }
        }
    }

    private func worldPhase(_ scene: RenderScene) -> V4 {
        let eye = scene.camera.position
        return V4(Float(eye.x.truncatingRemainder(dividingBy: 4096)), Float(eye.y),
                  Float(eye.z.truncatingRemainder(dividingBy: 4096)), scene.time)
    }

    private func shadows(_ scene: RenderScene) throws {
        #if os(Android)
        let size = 1024
        #else
        let size = 2048
        #endif
        let reach = scene.shadowRadius ?? 60, depth = max(24, reach * 3)
        let sun = normalized(scene.sunDirection)
        let reference = abs(sun.y) > 0.99 ? V3(0, 0, 1) : V3(0, 1, 0)
        let x = normalized(cross(reference, sun)), y = cross(sun, x)
        let focus = scene.shadowRadius.map { scene.camera.lens?.focusDistance ?? 0.57 * $0 } ?? 32
        let eye = scene.camera.position, center = scene.camera.forward * focus
        // Quantize the orthographic center in absolute light space, but send only small
        // camera-relative values to the GPU. Both eyes sample this same shadow map.
        func row(_ axis: V3) -> V4 {
            let absolute = eye.x * Double(axis.x) + eye.y * Double(axis.y) + eye.z * Double(axis.z)
            let offset = dot(center, axis)
            let snap = (absolute + Double(offset)).remainder(dividingBy: 2 * Double(reach) / Double(size))
            return V4(axis, Float(snap) - offset) / reach
        }
        frame[5] = worldPhase(scene)
        frame[7] = row(x)
        frame[8] = row(y)
        frame[9] = V4(-sun, dot(center, sun)) / depth
        let texel = scene.shadowRadius == nil && scene.effects == nil ? 0 : 2 * reach / Float(size)
        frame[195] = V4(texel, tanf(scene.effects?.sunAngle ?? 0), 0, 0)
        try shadowMap.bind(width: size, height: size)
        gl.clear(GLbitfield(GL_DEPTH_BUFFER_BIT))
        if scene.sunColor == .zero { return }
        begin(shadow, vectors: 10)
        for draw in scene.allDraws where draw.material.kind.castsShadow && draw.strandColumns == 0 {
            let s = draw.scale, delta = draw.offset - center
            let radius = draw.mesh.radius * max(abs(s.x), abs(s.y), abs(s.z)) + 0.2
            guard abs(dot(delta, x)) <= reach + radius, abs(dot(delta, y)) <= reach + radius,
                  abs(dot(delta, sun)) <= depth + radius else { continue }
            submit(scene.shadowCaster(draw, texel: 2 * reach / Float(size)), to: shadow)
        }
    }

    private func environment(_ scene: RenderScene) {
        frame[182] = V4(scene.cloudCover, scene.flash, scene.weather?.wind.x ?? 0, scene.weather?.wind.z ?? 0)
        frame[183] = scene.ocean?.shaderControls ?? .zero
        gl.activate(GLenum(GL_TEXTURE8))
        guard let lighting = scene.imageLighting else {
            frame[184] = V4(0, 0, 0, -1)
            panorama = nil
            white.bind()
            return
        }
        let source = lighting.probe.panorama, sky = lighting.sky
        if panorama?.source !== source { panorama = Image(source, gl: gl, panorama: true) }
        panorama!.bind()
        frame[195].z = Float(panorama!.firstMip)
        frame[184] = V4(sky.tint * sky.intensity, Float(source.levels.count - 1))
        frame[185] = V4(cosf(sky.rotation), sinf(sky.rotation), sky.background, sky.blur)
        for (i, coefficient) in lighting.probe.diffuse.enumerated() { frame[186 + i] = V4(coefficient, 0) }
        frame[186].w = sky.horizon ?? 0
    }

    private func opaque(_ scene: RenderScene, draws: [Draw], aspect: Float, output: Target,
                        width: Int, height: Int, eyeDelta: Float = 0, mirrored: Bool = false) throws {
        let camera = scene.camera
        let slope = camera.verticalExtent
        // Same projection flag in the last unused diffuse alpha as Metal.
        frame[194].w = camera.isOrthographic ? 1 : 0
        frame[0] = V4(camera.right, slope * aspect)
        frame[1] = V4(camera.up, slope)
        frame[2] = V4(camera.forward, camera.near)
        frame[3] = V4(normalized(scene.sunDirection), camera.far)
        frame[4] = V4(scene.sunColor, scene.fogDensity)
        frame[5] = worldPhase(scene)
        frame[6] = V4(scene.clipBelowWater ? 1 : 0, mirrored ? 1 : 0, Float(scene.lights.count), eyeDelta)
        let basin = scene.basinControls
        frame[190].w = basin.x
        frame[191].w = basin.y
        frame[192].w = basin.z
        frame[193].w = basin.w
        frame[107] = scene.climateUniform
        frame[180] = scene.skinUniform
        frame[181] = scene.shaftUniform
        for i in 0..<4 {
            let (x, y, z) = scene.shelterRows(i)
            frame[196 + i * 3] = x
            frame[197 + i * 3] = y
            frame[198 + i * 3] = z
        }
        frame[10] = V4(1 / Float(width), 1 / Float(height), log2f(1 + camera.far),
                       Float(camera.position.y - (scene.waterLevel ?? 0)))
        for (i, source) in scene.lights.enumerated() {
            let light = LocalLight(source, eye: camera.position)
            frame[11 + 3 * i] = light.position
            frame[12 + 3 * i] = light.power
            frame[13 + 3 * i] = light.cone
        }
        let masks = LightGrid(scene, aspect: aspect).masks
        // Two exact 16-bit values avoid sending arbitrary NaN bit patterns
        // through a float uniform on mobile drivers.
        for i in stride(from: 0, to: masks.count, by: 2) {
            let a = masks[i], b = masks[i + 1]
            frame[108 + i / 2] = V4(Float(a & 65535), Float(a >> 16), Float(b & 65535), Float(b >> 16))
        }
        try output.bind(width: width, height: height)
        gl.clear(GLbitfield(GL_DEPTH_BUFFER_BIT))
        gl.activate(GLenum(GL_TEXTURE3))
        gl.bindTexture(tex2D, shadowMap.depth)
        gl.activate(GLenum(GL_TEXTURE9))
        gl.bindTexture(tex2D, shadowMap.depth)
        gl.bindSampler(9, blockerSampler)
        // All active samplers need a complete texture, even when the first
        // material bypasses indirect light or the previous atlas was evicted.
        bind(nil, unit: 7)
        bind(scene.shorelineAtlas, unit: 10)
        begin(surface)
        for draw in draws where draw.material.kind != .water && draw.material.kind != .glass
            && draw.material.kind != .whitewater && !draw.material.isRainStreak && draw.strandColumns == 0 {
            // The mirrored camera has no second refraction pass.
            if draw.material.kind != .liquid || scene.clipBelowWater { submit(draw, to: surface) }
        }

        // Evaluate the cloud field only for pixels not covered by solid geometry.
        gl.depthFunc(GLenum(GL_LEQUAL))
        gl.bindVAO(empty)
        begin(sky)
        gl.drawArrays(GLenum(GL_TRIANGLES), 0, 3)
        gl.depthFunc(GLenum(GL_LESS))
        if scene.clipBelowWater {
            try foam(Draw.whitewater(in: draws, forward: camera.forward))
            try overlays(draws, scene: scene, height: height)
        }
    }

    /// The normal refraction snapshot can lend its depth plane until the
    /// pane pass. Larger frames need a full-resolution guide because their
    /// refraction image is capped at 2048 pixels.
    private func paneGuide(_ panes: [Draw], width: Int, height: Int) throws {
        if paneDepth == nil { paneDepth = try Program(gl, vertex: Shader.mesh, fragment: Shader.paneDepth) }
        let guide = windowGuide ?? refraction
        try guide.bind(width: width, height: height)
        gl.clear(GLbitfield(GL_DEPTH_BUFFER_BIT))
        gl.colorMask(0, 0, 0, 0)
        begin(paneDepth!)
        for draw in panes { submit(draw, to: paneDepth!) }
        gl.colorMask(1, 1, 1, 1)
        try target.bind(width: width, height: height)
        gl.activate(GLenum(GL_TEXTURE6))
        gl.bindTexture(tex2D, guide.depth)
        gl.bindSampler(6, blockerSampler)
    }

    private func foam(_ sheets: [Draw], behindGlass: Bool = false, coastal: Bool = false) throws {
        guard !sheets.isEmpty else { return }
        if whitewater == nil { whitewater = try Program(gl, vertex: Shader.mesh, fragment: Shader.whitewater) }
        if coastal {
            gl.activate(GLenum(GL_TEXTURE5))
            gl.bindTexture(tex2D,refraction.depth)
        } else { bind(nil,unit:5) }
        if !behindGlass { bind(nil,unit: 6) }
        gl.enable(GLenum(GL_BLEND))
        gl.blendFunc(GLenum(GL_SRC_ALPHA), GLenum(GL_ONE_MINUS_SRC_ALPHA))
        gl.depthMask(0)
        gl.colorMask(1, 1, 1, 0)
        begin(whitewater!)
        for draw in sheets { submit(draw, to: whitewater!, behindGlass: behindGlass) }
        if behindGlass { gl.bindSampler(6, 0) }
        gl.colorMask(1, 1, 1, 1)
        gl.depthMask(1)
        gl.disable(GLenum(GL_BLEND))
    }

    private func overlays(_ draws: [Draw], scene: RenderScene, height: Int) throws {
        let fine = Draw.strands(in: draws, forward: scene.camera.forward)
        let raining = draws.contains { $0.material.isRainStreak }
        guard !fine.isEmpty || raining else { return }
        if !fine.isEmpty && strands == nil {
            strands = try Program(gl, vertex: Shader.strandVertex, fragment: Shader.strandFragment)
        }
        if raining && rain == nil { rain = try Program(gl, vertex: Shader.mesh, fragment: Shader.rain) }
        // Both layers test against the original scene without replacing its depth.
        gl.enable(GLenum(GL_BLEND))
        gl.blendFunc(GLenum(GL_SRC_ALPHA), GLenum(GL_ONE_MINUS_SRC_ALPHA))
        gl.depthMask(0)
        gl.colorMask(1, 1, 1, 0)
        if !fine.isEmpty, let strands {
            let lens = scene.clipBelowWater ? V4.zero : scene.camera.opticalParameters(height: height)
            begin(strands)
            for draw in fine { submit(draw, to: strands, strandOptics: lens) }
        }
        if raining, let rain {
            begin(rain)
            for draw in draws where draw.material.isRainStreak { submit(draw, to: rain) }
        }
        gl.colorMask(1, 1, 1, 1)
        gl.depthMask(1)
        gl.disable(GLenum(GL_BLEND))
    }

    private func backdrop(width: Int, height: Int, volumes: [Draw] = []) throws {
        try refraction.captureOpaque(from: target)
        if !volumes.isEmpty {
            // Keep the nearer of the opaque hit and liquid exit in the captured
            // depth attachment. This also bounds the thickness of flying drops.
            if liquidExit == nil { liquidExit = try Program(gl, vertex: Shader.mesh, fragment: Shader.liquidExit) }
            begin(liquidExit!)
            gl.colorMask(0, 0, 0, 0)
            for draw in volumes { submit(draw, to: liquidExit!) }
            gl.colorMask(1, 1, 1, 1)
        }
        try target.bind(width: width, height: height)
        gl.activate(GLenum(GL_TEXTURE5))
        gl.bindTexture(tex2D, refraction.color)
        gl.activate(GLenum(GL_TEXTURE6))
        gl.bindTexture(tex2D, refraction.depth)
    }

    private func render(_ scene: RenderScene, _ settings: RenderSettings) throws {
        for asset in scene.residentTextures { image(asset).used = true }
        let aspect = Float(settings.width) / Float(settings.height)
        let w = settings.renderWidth, h = settings.renderHeight
        // A blended box projection is drawn from its baked layout once that is
        // ready: these shaders read coordinates alone.
        let draws = scene.visibleDraws(aspect: aspect, height: h).map(\.coordinatesOnly)
        let hasWater = draws.contains { $0.material.kind == .water }
        let mirror = hasWater ? scene.reflection() : nil
        gl.enable(GLenum(GL_DEPTH_TEST))
        try shadows(scene)
        environment(scene)
        frame[189].w = scene.waterTime
        if let axis = scene.ocean?.detailAxis {
            frame[187].w = axis.x
            frame[188].w = axis.y
        }
        if let mirror {
            let scale = min(0.5, 1024 / Float(max(w, h)))
            let reflectedHeight = max(1, Int(Float(h) * scale))
            try opaque(mirror, draws: mirror.visibleDraws(aspect: aspect, height: reflectedHeight).map(\.coordinatesOnly),
                       aspect: aspect, output: reflection,
                       width: max(1, Int(Float(w) * scale)), height: reflectedHeight,
                       eyeDelta: Float(mirror.camera.position.y - scene.camera.position.y))
        }
        try opaque(scene, draws: draws, aspect: aspect, output: target, width: w, height: h, mirrored: mirror != nil)
        let readsBed = hasWater && (scene.ocean.map { $0.hasCoastalSurface && scene.camera.position.y > $0.level } ?? true)
        if hasWater {
            if readsBed { try backdrop(width: w, height: h) }
            else {
                bind(nil, unit: 5)
                bind(nil, unit: 6)
            }
            gl.activate(GLenum(GL_TEXTURE4))
            if mirror != nil { gl.bindTexture(tex2D, reflection.color) } else { white.bind() }
            begin(water)
            for draw in draws where draw.material.kind == .water { submit(draw, to: water) }
        }
        let volumes = draws.filter { $0.material.kind == .liquid }
        if !volumes.isEmpty {
            if liquid == nil { liquid = try Program(gl, vertex: Shader.mesh, fragment: Shader.liquid) }
            try backdrop(width: w, height: h, volumes: volumes.filter { !$0.material.liquidIsOpen })
            begin(liquid!)
            for draw in volumes { submit(draw, to: liquid!) }
        }
        let sheets = Draw.whitewater(in: draws, forward: scene.camera.forward)
        let panes = draws.filter { $0.material.kind == .glass }
        let order = WhitewaterOrder(sheets: sheets, panes: panes, camera: scene.camera)
        // A scaled refraction image may report the post in the next pixel.
        // Keep hardware depth testing and skip soft contact in that case.
        let fullResolution = max(w,h) <= Target.captureLimit
        let softContact = readsBed && scene.ocean != nil && fullResolution && !sheets.isEmpty
        if softContact && order != .afterGlass {
            try refraction.captureOpaque(from:target,depthOnly:true)
            try target.bind(width:w,height:h)
        }
        // A split draw needs the original ocean depth and the nearest pane
        // at the same time. Reuse the refraction target when it is free.
        if order == .crossing && (softContact || !fullResolution) {
            if windowGuide == nil { windowGuide = Target(gl,shadow:true) }
        } else { windowGuide = nil }
        if order == .crossing { try paneGuide(panes, width: w, height: h) }
        if order != .afterGlass { try foam(sheets, behindGlass: order == .crossing, coastal: softContact) }
        if !panes.isEmpty {
            if glass == nil { glass = try Program(gl, vertex: Shader.mesh, fragment: Shader.glass) }
            // The plate sees the finished water and liquid. All panes read
            // this same snapshot, and depth writes select the closest one.
            try backdrop(width: w, height: h)
            begin(glass!)
            for draw in panes { submit(draw, to: glass!) }
        }
        if order != .beforeGlass { try foam(sheets, coastal:softContact) }
        if scene.camera.needsOpticalPass(draws, height: h) {
            if optics == nil { optics = try Program(gl, vertex: Shader.screen, fragment: Shader.optics) }
            if focused == nil { focused = Target(gl, colorOnly: true) }
            let parameters = scene.camera.opticalParameters(height: h)
            gl.disable(GLenum(GL_DEPTH_TEST))
            if parameters.x > 6 {
                if gatherBackground == nil {
                    gatherBackground = try Program(gl, vertex: Shader.screen, fragment: Shader.gatherBackground)
                }
                if bokehPlate == nil { bokehPlate = Target(gl, colorOnly: true) }
                try bokehPlate!.bind(width: (w + 3) / 4, height: (h + 3) / 4)
                gl.activate(GLenum(GL_TEXTURE0))
                gl.bindTexture(tex2D, target.color)
                fullscreen(gatherBackground!, parameters: parameters)
            } else { bokehPlate = nil }
            try focused!.bind(width: w, height: h, sharedDepth: target.depth)
            gl.activate(GLenum(GL_TEXTURE1))
            gl.bindTexture(tex2D, bokehPlate?.color ?? target.color)
            gl.activate(GLenum(GL_TEXTURE0))
            gl.bindTexture(tex2D, target.color)
            fullscreen(optics!, parameters: parameters)
            gl.enable(GLenum(GL_DEPTH_TEST))
        } else { focused = nil; bokehPlate = nil }
        try overlays(draws, scene: scene, height: h)
        gl.disable(GLenum(GL_DEPTH_TEST))
        // Hold the source while its identity is cached. Discard streamed-out resources
        // before the next frame so a long flight never retains the entire world.
        for (id, entry) in geometry {
            if !entry.used { geometry.removeValue(forKey: id) }
            entry.used = false
        }
        for (id, entry) in indices {
            if !entry.used { indices.removeValue(forKey: id) }
            entry.used = false
        }
        for (id, entry) in images {
            if !entry.used { images.removeValue(forKey: id) }
            entry.used = false
        }
    }

    public func present(_ scene: RenderScene, settings: RenderSettings) throws {
        try present(scene, settings: settings, x: 0, y: 0)
    }

    /// The editor presents at native scale inside its panels. Scaled resolves
    /// use framebuffer-relative fragment coordinates and require a zero origin.
    package func present(_ scene: RenderScene, settings: RenderSettings, x: Int, y: Int) throws {
        precondition((x == 0 && y == 0) || settings.scale == 1)
        try render(scene, settings)
        gl.bindFBO(framebuffer, 0)
        gl.viewport(GLint(x), GLint(y), GLsizei(settings.width), GLsizei(settings.height))
        gl.activate(GLenum(GL_TEXTURE0))
        gl.bindTexture(tex2D, focused?.color ?? target.color)
        fullscreen(display, parameters: V4(exp2f(settings.exposure), Float(settings.renderWidth) / Float(settings.width),
                                           Float(settings.renderHeight) / Float(settings.height), 0))
        try check()
    }

    public func render(_ scene: RenderScene, settings: RenderSettings) throws -> HDRFrame {
        try render(scene, settings)
        let w = settings.renderWidth, h = settings.renderHeight
        // Keep readback scratch bounded instead of duplicating a full HDR image at high resolutions.
        let rows = min(h, max(1, 1_048_576 / w))
        var pixels = [V4](repeating: .zero, count: rows * w)
        var flipped = [V3]()
        flipped.reserveCapacity(w * h)
        for end in stride(from: h, to: 0, by: -rows) {
            let count = min(rows, end)
            pixels.withUnsafeMutableBytes {
                gl.readPixels(0, GLint(end - count), GLsizei(w), GLsizei(count), rgba, floatType, $0.baseAddress)
            }
            for y in (0..<count).reversed() {
                for p in pixels[(y*w)..<((y+1)*w)] { flipped.append(V3(p.x, p.y, p.z)) }
            }
        }
        gl.bindFBO(framebuffer, 0)
        try check()
        return HDRFrame(width: w, height: h, pixels: flipped)
    }

    /// Draw at display resolution after exposure and reconstruction, before swapping.
    package func drawMission(_ game: Game, settings: RenderSettings, feedback: String?, gamepad: Bool = false) throws {
        if hud == nil { hud = try MissionHUD(gl) }
        hud?.draw(game, settings: settings, feedback: feedback, gamepad: gamepad)
        try check()
    }

    package func drawHUD(_ layout: PortableHUD, logicalSize: RenderSettings) throws {
        gl.viewport(0, 0, GLsizei(logicalSize.width), GLsizei(logicalSize.height))
        if hud == nil { hud = try MissionHUD(gl) }
        hud?.draw(layout, settings: logicalSize)
        try check()
    }

    /// Capture the actual back buffer, including overlays, without rendering the scene twice.
    package func capture(settings: RenderSettings, png: Bool) throws -> Data {
        let w = settings.width, h = settings.height, row = w * 3
        func read(_ base: UnsafeMutableRawPointer) throws {
            gl.pixelStore(GLenum(GL_PACK_ALIGNMENT), 1)
            gl.readPixels(0, 0, GLsizei(w), GLsizei(h), GLenum(GL_RGB), GLenum(GL_UNSIGNED_BYTE), base)
            gl.pixelStore(GLenum(GL_PACK_ALIGNMENT), 4)
            try check()
            // GL row zero is at the bottom; both file formats start at the top.
            withUnsafeTemporaryAllocation(byteCount: row, alignment: 1) { scratch in
                for i in 0..<(h / 2) {
                    let a = base + i * row, b = base + (h - i - 1) * row
                    scratch.baseAddress!.copyMemory(from: a, byteCount: row)
                    a.copyMemory(from: b, byteCount: row)
                    b.copyMemory(from: scratch.baseAddress!, byteCount: row)
                }
            }
        }
        if png {
            let rgb = try [UInt8](unsafeUninitializedCapacity: row * h) { buffer, count in
                try read(UnsafeMutableRawPointer(buffer.baseAddress!))
                count = buffer.count
            }
            return HDRFrame.png(width: w, height: h, rgb: rgb)
        }
        var ppm = Data("P6\n\(w) \(h)\n255\n".utf8)
        let header = ppm.count
        ppm.count += row * h
        try ppm.withUnsafeMutableBytes { (bytes: UnsafeMutableRawBufferPointer) in
            try read(bytes.baseAddress! + header)
        }
        return ppm
    }

    private func check() throws {
        let error = gl.getError()
        if error != 0 { throw GraphicsError.openGL(error) }
    }
}
#endif
