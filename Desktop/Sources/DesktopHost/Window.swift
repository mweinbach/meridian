import CSDL3

package struct DesktopError: Error, CustomStringConvertible {
    package let description: String
    package init(_ message: String = String(cString: SDL_GetError())) { description = message }
}

package func withWindow(title: String, width: Int32, height: Int32, hidden: Bool,
                        run: (OpaquePointer) throws -> Void) throws {
    guard SDL_Init(SDL_INIT_VIDEO) else { throw DesktopError() }
    defer { SDL_Quit() }
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_PROFILE_MASK, SDL_GL_CONTEXT_PROFILE_CORE)
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MAJOR_VERSION, 3)
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_MINOR_VERSION, 3)
    SDL_GL_SetAttribute(SDL_GL_CONTEXT_FLAGS, SDL_GL_CONTEXT_FORWARD_COMPATIBLE_FLAG)
    let flags = !hidden ? MeridianWindowFlags : MeridianSmokeFlags
    guard let window = SDL_CreateWindow(title, width, height, flags) else { throw DesktopError() }
    defer { SDL_DestroyWindow(window) }
    guard let context = SDL_GL_CreateContext(window) else { throw DesktopError() }
    defer { SDL_GL_DestroyContext(context) }
    if !hidden { SDL_GL_SetSwapInterval(1) }
    try run(window)
}
