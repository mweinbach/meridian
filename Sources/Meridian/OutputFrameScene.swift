import Foundation

extension Game {
    /// The scene for one offline frame. Raster indirect light otherwise
    /// refines itself from the scenes built before, which made a frame depend
    /// on where its render started: a resumed frame, a frame from a cache and
    /// a frame of a longer sequence each differed in a few pixels. Here it is
    /// traced from this state alone, so the frame is a function of the state.
    public func frameScene(indirect: Bool, aspect: Float?) -> RenderScene {
        forgetLighting()
        return scene(indirect: indirect, aspect: aspect, forRender: true)
    }
}
