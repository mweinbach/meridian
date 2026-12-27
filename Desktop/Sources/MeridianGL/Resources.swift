#if os(Android) || canImport(CSDL3)
#if os(Android)
import Foundation
import CAndroidApp
#else
import CSDL3
#endif
@_spi(MeridianShaders) import Meridian

public enum GraphicsError: Error {
    case shader(String), framebuffer(UInt32), openGL(UInt32)
}

let tex2D = GLenum(GL_TEXTURE_2D)
let framebuffer = GLenum(GL_FRAMEBUFFER)
let rgba = GLenum(GL_RGBA)
let floatType = GLenum(GL_FLOAT)

final class Program {
    let id: GLuint
    let frame, object: GLint
    private let gl: GL

    init(_ gl: GL, vertex: String, fragment: String) throws {
        let program = gl.createProgram()
        var log = [CChar](repeating: 0, count: 4096)
        var ok: GLint = 0
        for (kind, source) in [(GL_VERTEX_SHADER, vertex), (GL_FRAGMENT_SHADER, fragment)] {
            #if os(Android)
            let source = source.replacingOccurrences(of: "#version 330 core", with: """
            #version 300 es
            precision highp float;
            precision highp int;
            precision highp sampler2D;
            precision highp sampler2DShadow;
            """)
            #endif
            let shader = gl.createShader(GLenum(kind))
            defer { gl.deleteShader(shader) }
            source.withCString { text in
                var pointer: UnsafePointer<CChar>? = text
                gl.shaderSource(shader, 1, &pointer, nil)
            }
            gl.compile(shader)
            gl.shaderStatus(shader, GLenum(GL_COMPILE_STATUS), &ok)
            if ok == 0 {
                gl.shaderLog(shader, GLsizei(log.count), nil, &log)
                gl.deleteProgram(program)
                throw GraphicsError.shader(log.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
            }
            gl.attach(program, shader)
        }
        gl.link(program)
        gl.programStatus(program, GLenum(GL_LINK_STATUS), &ok)
        if ok == 0 {
            gl.programLog(program, GLsizei(log.count), nil, &log)
            gl.deleteProgram(program)
            throw GraphicsError.shader(log.withUnsafeBufferPointer { String(cString: $0.baseAddress!) })
        }
        gl.use(program)
        gl.uniformInt(gl.location(program, "albedo"), 0)
        gl.uniformInt(gl.location(program, "normalMap"), 1)
        gl.uniformInt(gl.location(program, "bokehPlate"), 1)
        gl.uniformInt(gl.location(program, "orm"), 2)
        gl.uniformInt(gl.location(program, "shadowMap"), 3)
        gl.uniformInt(gl.location(program, "reflectionColor"), 4)
        // Reflection and emission are read by disjoint programs.
        gl.uniformInt(gl.location(program, "surfaceEmission"), 4)
        gl.uniformInt(gl.location(program, "opaqueColor"), 5)
        gl.uniformInt(gl.location(program, "contactDepth"), 5)
        gl.uniformInt(gl.location(program, "opaqueDepth"), 6)
        gl.uniformInt(gl.location(program, "irradiance"), 7)
        gl.uniformInt(gl.location(program, "panorama"), 8)
        gl.uniformInt(gl.location(program, "blockers"), 9)
        gl.uniformInt(gl.location(program, "shoreline"), 10)
        gl.uniformInt(gl.location(program, "sgImage0"), 11)
        gl.uniformInt(gl.location(program, "sgImage1"), 12)
        gl.uniformInt(gl.location(program, "sgImage2"), 13)
        gl.uniformInt(gl.location(program, "sgImage3"), 14)
        gl.uniformInt(gl.location(program, "sgCode"), 15)
        frame = gl.location(program, "frame[0]")
        object = gl.location(program, "object[0]")
        id = program
        self.gl = gl
    }

    deinit { gl.deleteProgram(id) }
}

final class MeshIndices {
    let source: Mesh.Topology
    private let gl: GL
    private(set) var name: GLuint = 0
    var used = false

    init(_ topology: Mesh.Topology, gl: GL) {
        self.gl = gl
        source = topology
        gl.genBuffers(1, &name)
        gl.bindBuffer(GLenum(GL_ARRAY_BUFFER), name)
        topology.indices.withUnsafeBytes {
            gl.bufferData(GLenum(GL_ARRAY_BUFFER), GLsizeiptr($0.count), $0.baseAddress, GLenum(GL_STATIC_DRAW))
        }
    }

    deinit { gl.deleteBuffers(1, &name) }
}

final class Geometry {
    // A single mesh may also be drawn as an opaque, alpha-tested card.
    struct Key: Hashable {
        let mesh: ObjectIdentifier
        let strand: Bool
    }

    private let gl: GL
    private var vao: GLuint = 0, vertex: GLuint = 0
    private let index: MeshIndices
    private let count: GLsizei
    let source: Mesh
    var used = false

    init(_ mesh: Mesh, indices: MeshIndices, strandColumns: Int, gl: GL) {
        self.gl = gl
        source = mesh
        index = indices
        count = GLsizei(mesh.indices.count)
        gl.genVAO(1, &vao)
        gl.bindVAO(vao)
        gl.genBuffers(1, &vertex)
        gl.bindBuffer(GLenum(GL_ARRAY_BUFFER), vertex)
        gl.bindBuffer(GLenum(GL_ELEMENT_ARRAY_BUFFER), index.name)
        if strandColumns > 0 {
            uploadStrands(mesh.vertices, columns: strandColumns)
        } else {
            mesh.vertices.withUnsafeBytes {
                gl.bufferData(GLenum(GL_ARRAY_BUFFER), GLsizeiptr($0.count), $0.baseAddress, GLenum(GL_STATIC_DRAW))
            }
            let layout = MemoryLayout<Vertex>.self
            let offsets = [layout.offset(of: \.position)!, layout.offset(of: \.normal)!, layout.offset(of: \.uv)!]
            for i in 0..<3 {
                gl.enableAttribute(GLuint(i))
                gl.attribute(GLuint(i), i == 2 ? 2 : 3, floatType, 0, GLsizei(layout.stride), UnsafeRawPointer(bitPattern: offsets[i]))
            }
            gl.enableAttribute(3)
            gl.attribute(3, 4, GLenum(GL_SHORT), 1, GLsizei(layout.stride), UnsafeRawPointer(bitPattern: layout.offset(of: \.liquid)!))
        }
    }

    // GL 3.3 and ES 3.0 lack vertex-stage storage buffers. Pack each posed
    // row once in place of the normal vertex upload. Three vec4s occupy the
    // same space as Vertex, and the main and reflected eyes share the VAO.
    private func uploadStrands(_ vertices: [Vertex], columns: Int) {
        let size = MemoryLayout<V4>.stride
        withUnsafeTemporaryAllocation(of: V4.self, capacity: vertices.count * 3) { data in
            for first in stride(from: 0, to: vertices.count, by: columns) {
                let a = vertices[first], b = vertices[first + columns - 1]
                let uv = (a.uv + b.uv) * 0.5
                let center = V4((a.position + b.position) * 0.5, uv.x)
                let normal = V4(a.normal + b.normal, uv.y)
                let span = b.position - a.position
                for column in 0..<columns {
                    let i = (first + column) * 3
                    data[i] = center
                    data[i + 1] = normal
                    // Pack the repeat and the three side values exactly in
                    // the fourth float, retaining the 48-byte strand stride.
                    let side: Float = column == 0 ? -1 : column == columns - 1 ? 1 : 0
                    data[i + 2] = V4(span, 4 * Float(a.strandRepeat) + side)
                }
            }
            gl.bufferData(GLenum(GL_ARRAY_BUFFER), GLsizeiptr(data.count * size), data.baseAddress, GLenum(GL_STATIC_DRAW))
        }
        for i in 0..<3 {
            gl.enableAttribute(GLuint(i))
            gl.attribute(GLuint(i), 4, floatType, 0, GLsizei(3 * size), UnsafeRawPointer(bitPattern: i * size))
        }
    }

    func draw() {
        used = true
        index.used = true
        gl.bindVAO(vao)
        gl.draw(GLenum(GL_TRIANGLES), count, GLenum(GL_UNSIGNED_INT), nil)
    }

    deinit {
        gl.deleteVAO(1, &vao)
        gl.deleteBuffers(1, &vertex)
    }
}

final class Image {
    private let gl: GL
    private var name: GLuint = 0
    let source: Texture2D
    let firstMip: Int
    var used = false

    init(_ texture: Texture2D, gl: GL, panorama: Bool = false) {
        self.gl = gl
        source = texture
        #if os(Android)
        // Use the existing mip pyramid to bound the sky to 2048x1024 on mobile.
        firstMip = panorama ? texture.levels.firstIndex { $0.width <= 2048 } ?? 0 : 0
        #else
        firstMip = 0
        #endif
        gl.genTextures(1, &name)
        gl.bindTexture(tex2D, name)
        if panorama { gl.parameter(tex2D, GLenum(GL_TEXTURE_WRAP_T), GL_CLAMP_TO_EDGE) }
        gl.parameter(tex2D, GLenum(GL_TEXTURE_MIN_FILTER), texture.levels.count == 1 ? GL_LINEAR : GL_LINEAR_MIPMAP_LINEAR)
        for (level, mip) in texture.levels.dropFirst(firstMip).enumerated() {
            if case .rgba8(let bytes, let sRGB) = mip.storage {
                bytes.withUnsafeBytes {
                    gl.image(tex2D, GLint(level), sRGB ? GL_SRGB8_ALPHA8 : GL_RGBA8, GLsizei(mip.width),
                             GLsizei(mip.height), 0, rgba, GLenum(GL_UNSIGNED_BYTE), $0.baseAddress)
                }
            } else {
                mip.pixels.withUnsafeBytes {
                    gl.image(tex2D, GLint(level), GL_RGBA16F, GLsizei(mip.width), GLsizei(mip.height), 0, rgba, floatType, $0.baseAddress)
                }
            }
        }
    }

    func bind() {
        used = true
        gl.bindTexture(tex2D, name)
    }

    deinit { gl.deleteTextures(1, &name) }
}

final class Target {
    static let captureLimit = 2048
    private let gl: GL
    private var width: GLsizei = 0, height: GLsizei = 0
    private var fbo: GLuint = 0
    private(set) var depth: GLuint = 0
    private(set) var color: GLuint = 0

    init(_ gl: GL, shadow: Bool = false, colorOnly: Bool = false) {
        self.gl = gl
        gl.genFBO(1, &fbo)
        if !shadow { gl.genTextures(1, &color) }
        if !colorOnly { gl.genTextures(1, &depth) }
    }

    func bind(width: Int, height: Int, sharedDepth: GLuint = 0) throws {
        gl.bindFBO(framebuffer, fbo)
        let w = GLsizei(width), h = GLsizei(height)
        gl.viewport(0, 0, w, h)
        guard self.width != w || self.height != h else { return }
        let shadow = color == 0
        if shadow {
            gl.drawBuffer(GLenum(GL_NONE))
            gl.readBuffer(GLenum(GL_NONE))
        }
        gl.activate(GLenum(GL_TEXTURE0))
        for isDepth in [false, true] where isDepth ? depth != 0 : !shadow {
            let name = isDepth ? depth : color
            gl.bindTexture(tex2D, name)
            let filter = isDepth && !shadow ? GL_NEAREST : GL_LINEAR
            gl.parameter(tex2D, GLenum(GL_TEXTURE_MIN_FILTER), filter)
            gl.parameter(tex2D, GLenum(GL_TEXTURE_MAG_FILTER), filter)
            if shadow {
                gl.parameter(tex2D, GLenum(GL_TEXTURE_COMPARE_MODE), GL_COMPARE_REF_TO_TEXTURE)
                gl.parameter(tex2D, GLenum(GL_TEXTURE_COMPARE_FUNC), GL_LEQUAL)
            }
            gl.parameter(tex2D, GLenum(GL_TEXTURE_WRAP_S), GL_CLAMP_TO_EDGE)
            gl.parameter(tex2D, GLenum(GL_TEXTURE_WRAP_T), GL_CLAMP_TO_EDGE)
            gl.image(tex2D, 0, isDepth ? GL_DEPTH_COMPONENT32F : GL_RGBA16F, w, h, 0,
                     isDepth ? GLenum(GL_DEPTH_COMPONENT) : rgba, floatType, nil)
            gl.attachTexture(framebuffer, GLenum(isDepth ? GL_DEPTH_ATTACHMENT : GL_COLOR_ATTACHMENT0), tex2D, name, 0)
        }
        if sharedDepth != 0 {
            gl.attachTexture(framebuffer, GLenum(GL_DEPTH_ATTACHMENT), tex2D, sharedDepth, 0)
        }
        let status = gl.status(framebuffer)
        guard status == GLenum(GL_FRAMEBUFFER_COMPLETE) else { throw GraphicsError.framebuffer(status) }
        self.width = w
        self.height = h
    }

    /// Never sample from the draw attachment. Bound refraction memory even for supersampled frames.
    func captureOpaque(from source: Target, depthOnly: Bool = false) throws {
        let scale = min(1, Float(Self.captureLimit) / Float(max(source.width, source.height)))
        try bind(width: max(1, Int(Float(source.width) * scale)), height: max(1, Int(Float(source.height) * scale)))
        gl.bindFBO(GLenum(GL_READ_FRAMEBUFFER), source.fbo)
        gl.blit(0, 0, source.width, source.height, 0, 0, width, height,
                GLbitfield(depthOnly ? GL_DEPTH_BUFFER_BIT : GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT), GLenum(GL_NEAREST))
        gl.bindFBO(framebuffer, fbo)
    }

    deinit {
        gl.deleteTextures(1, &color)
        gl.deleteTextures(1, &depth)
        gl.deleteFBO(1, &fbo)
    }
}
#endif
