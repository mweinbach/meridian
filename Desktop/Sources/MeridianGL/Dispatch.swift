#if os(Android) || canImport(CSDL3)
#if os(Android)
import CAndroidApp
#else
import CSDL3
#endif

// Both hosts create a matching context before resolving its core entry points.
private func resolve<T>(_ name: String) -> T {
    #if os(Android)
    guard let address = meridian_gl_proc(name) else { preconditionFailure("OpenGL ES 3 missing \(name)") }
    #else
    guard let address = SDL_GL_GetProcAddress(name) else { preconditionFailure("GL 3.3 missing \(name)") }
    #endif
    return unsafeBitCast(address, to: T.self)
}

struct GL {
    let createProgram: PFNGLCREATEPROGRAMPROC = resolve("glCreateProgram")
    let createShader: PFNGLCREATESHADERPROC = resolve("glCreateShader")
    let shaderSource: PFNGLSHADERSOURCEPROC = resolve("glShaderSource")
    let compile: PFNGLCOMPILESHADERPROC = resolve("glCompileShader")
    let attach: PFNGLATTACHSHADERPROC = resolve("glAttachShader")
    let deleteShader: PFNGLDELETESHADERPROC = resolve("glDeleteShader")
    let shaderStatus: PFNGLGETSHADERIVPROC = resolve("glGetShaderiv")
    let shaderLog: PFNGLGETSHADERINFOLOGPROC = resolve("glGetShaderInfoLog")
    let link: PFNGLLINKPROGRAMPROC = resolve("glLinkProgram")
    let programStatus: PFNGLGETPROGRAMIVPROC = resolve("glGetProgramiv")
    let programLog: PFNGLGETPROGRAMINFOLOGPROC = resolve("glGetProgramInfoLog")
    let use: PFNGLUSEPROGRAMPROC = resolve("glUseProgram")
    let deleteProgram: PFNGLDELETEPROGRAMPROC = resolve("glDeleteProgram")
    let location: PFNGLGETUNIFORMLOCATIONPROC = resolve("glGetUniformLocation")
    let uniformInt: PFNGLUNIFORM1IPROC = resolve("glUniform1i")
    let uniformVec: PFNGLUNIFORM4FVPROC = resolve("glUniform4fv")
    let genVAO: PFNGLGENVERTEXARRAYSPROC = resolve("glGenVertexArrays")
    let bindVAO: PFNGLBINDVERTEXARRAYPROC = resolve("glBindVertexArray")
    let deleteVAO: PFNGLDELETEVERTEXARRAYSPROC = resolve("glDeleteVertexArrays")
    let genBuffers: PFNGLGENBUFFERSPROC = resolve("glGenBuffers")
    let bindBuffer: PFNGLBINDBUFFERPROC = resolve("glBindBuffer")
    let bufferData: PFNGLBUFFERDATAPROC = resolve("glBufferData")
    let deleteBuffers: PFNGLDELETEBUFFERSPROC = resolve("glDeleteBuffers")
    let enableAttribute: PFNGLENABLEVERTEXATTRIBARRAYPROC = resolve("glEnableVertexAttribArray")
    let attribute: PFNGLVERTEXATTRIBPOINTERPROC = resolve("glVertexAttribPointer")
    let genTextures: PFNGLGENTEXTURESPROC = resolve("glGenTextures")
    let bindTexture: PFNGLBINDTEXTUREPROC = resolve("glBindTexture")
    let deleteTextures: PFNGLDELETETEXTURESPROC = resolve("glDeleteTextures")
    let activate: PFNGLACTIVETEXTUREPROC = resolve("glActiveTexture")
    let image: PFNGLTEXIMAGE2DPROC = resolve("glTexImage2D")
    let parameter: PFNGLTEXPARAMETERIPROC = resolve("glTexParameteri")
    let genSamplers: PFNGLGENSAMPLERSPROC = resolve("glGenSamplers")
    let deleteSamplers: PFNGLDELETESAMPLERSPROC = resolve("glDeleteSamplers")
    let bindSampler: PFNGLBINDSAMPLERPROC = resolve("glBindSampler")
    let samplerParameter: PFNGLSAMPLERPARAMETERIPROC = resolve("glSamplerParameteri")
    let genFBO: PFNGLGENFRAMEBUFFERSPROC = resolve("glGenFramebuffers")
    let bindFBO: PFNGLBINDFRAMEBUFFERPROC = resolve("glBindFramebuffer")
    let deleteFBO: PFNGLDELETEFRAMEBUFFERSPROC = resolve("glDeleteFramebuffers")
    let attachTexture: PFNGLFRAMEBUFFERTEXTURE2DPROC = resolve("glFramebufferTexture2D")
    let status: PFNGLCHECKFRAMEBUFFERSTATUSPROC = resolve("glCheckFramebufferStatus")
    let blit: PFNGLBLITFRAMEBUFFERPROC = resolve("glBlitFramebuffer")
    #if os(Android)
    func drawBuffer(_ target: GLenum) {
        var value = target
        glDrawBuffers(1, &value)
    }
    #else
    let drawBuffer: PFNGLDRAWBUFFERPROC = resolve("glDrawBuffer")
    #endif
    let readBuffer: PFNGLREADBUFFERPROC = resolve("glReadBuffer")
    let depthFunc: PFNGLDEPTHFUNCPROC = resolve("glDepthFunc")
    let depthMask: PFNGLDEPTHMASKPROC = resolve("glDepthMask")
    let colorMask: PFNGLCOLORMASKPROC = resolve("glColorMask")
    let draw: PFNGLDRAWELEMENTSPROC = resolve("glDrawElements")
    let drawArrays: PFNGLDRAWARRAYSPROC = resolve("glDrawArrays")
    let drawInstanced: PFNGLDRAWARRAYSINSTANCEDPROC = resolve("glDrawArraysInstanced")
    let divisor: PFNGLVERTEXATTRIBDIVISORPROC = resolve("glVertexAttribDivisor")
    let blendFunc: PFNGLBLENDFUNCPROC = resolve("glBlendFunc")
    let pixelStore: PFNGLPIXELSTOREIPROC = resolve("glPixelStorei")
    let viewport: PFNGLVIEWPORTPROC = resolve("glViewport")
    let clear: PFNGLCLEARPROC = resolve("glClear")
    let enable: PFNGLENABLEPROC = resolve("glEnable")
    let disable: PFNGLDISABLEPROC = resolve("glDisable")
    let readPixels: PFNGLREADPIXELSPROC = resolve("glReadPixels")
    let getError: PFNGLGETERRORPROC = resolve("glGetError")
}
#endif
