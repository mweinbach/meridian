#if os(Android) || canImport(CSDL3)
#if os(Android)
import CAndroidApp
#else
import CSDL3
#endif
import Meridian

/// One instanced strip per stroke. All glyphs, the bearing and the panel share
/// one upload and one draw, independent of the scene's dynamic resolution.
final class MissionHUD {
    private let gl: GL
    private let program: Program
    private var vao: GLuint = 0, buffer: GLuint = 0
    private var hud = PortableHUD()

    init(_ gl: GL) throws {
        self.gl = gl
        program = try Program(gl, vertex: Self.vertex, fragment: Self.fragment)
        gl.genVAO(1, &vao)
        gl.bindVAO(vao)
        gl.genBuffers(1, &buffer)
        gl.bindBuffer(GLenum(GL_ARRAY_BUFFER), buffer)
        let layout = MemoryLayout<PortableHUD.Stroke>.self
        let offsets = [layout.offset(of: \.endpoints)!, layout.offset(of: \.shape)!, layout.offset(of: \.color)!]
        for (index, offset) in offsets.enumerated() {
            gl.enableAttribute(GLuint(index))
            gl.attribute(GLuint(index), 4, floatType, 0, GLsizei(layout.stride), UnsafeRawPointer(bitPattern: offset))
            gl.divisor(GLuint(index), 1)
        }
    }

    deinit {
        gl.deleteBuffers(1, &buffer)
        gl.deleteVAO(1, &vao)
    }

    func draw(_ game: Game, settings: RenderSettings, feedback: String?, gamepad: Bool) {
        hud.layout(game, width: settings.width, height: settings.height, gamepad: gamepad, feedback: feedback)
        draw(hud, settings: settings)
    }

    func draw(_ hud: PortableHUD, settings: RenderSettings) {
        guard !hud.strokes.isEmpty else { return }
        gl.bindVAO(vao)
        gl.bindBuffer(GLenum(GL_ARRAY_BUFFER), buffer)
        hud.strokes.withUnsafeBytes {
            gl.bufferData(GLenum(GL_ARRAY_BUFFER), GLsizeiptr($0.count), $0.baseAddress, GLenum(GL_STREAM_DRAW))
        }
        gl.use(program.id)
        var screen = V4(2 / Float(settings.width), -2 / Float(settings.height), -1, 1)
        withUnsafeBytes(of: &screen) {
            gl.uniformVec(program.frame, 1, $0.baseAddress!.assumingMemoryBound(to: Float.self))
        }
        gl.enable(GLenum(GL_BLEND))
        gl.blendFunc(GLenum(GL_SRC_ALPHA), GLenum(GL_ONE_MINUS_SRC_ALPHA))
        gl.drawInstanced(GLenum(GL_TRIANGLE_STRIP), 0, 4, GLsizei(hud.strokes.count))
        gl.disable(GLenum(GL_BLEND))
    }

    private static let vertex = """
    #version 330 core
    uniform vec4 frame[1];
    layout(location=0) in vec4 endpoints;
    layout(location=1) in vec4 shape;
    layout(location=2) in vec4 tint;
    out vec2 p;
    flat out vec2 axis;
    flat out vec3 extent;
    flat out vec4 ink;
    void main() {
        vec2 edge = vec2(gl_VertexID & 1, gl_VertexID >> 1);
        vec2 pad = shape.xy + shape.z + .5;
        vec2 lo = min(endpoints.xy, endpoints.zw) - pad;
        vec2 hi = max(endpoints.xy, endpoints.zw) + pad;
        vec2 pixel = mix(lo, hi, edge);
        p = pixel - endpoints.xy;
        axis = endpoints.zw - endpoints.xy;
        extent = shape.xyz;
        ink = tint;
        gl_Position = vec4(pixel * frame[0].xy + frame[0].zw, 0, 1);
    }
    """

    private static let fragment = """
    #version 330 core
    in vec2 p;
    flat in vec2 axis;
    flat in vec3 extent;
    flat in vec4 ink;
    out vec4 color;
    void main() {
        float t = clamp(dot(p, axis) / max(.0001, dot(axis, axis)), 0., 1.);
        vec2 q = max(abs(p - axis*t) - extent.xy, 0.);
        float coverage = clamp(extent.z + .5 - length(q), 0., 1.);
        color = vec4(ink.rgb, ink.a * coverage);
    }
    """
}
#endif
