#if os(macOS)
import AppKit
import Meridian

/// What the viewport shows when the edit or a camera takes over the view.
/// The free camera is set to the camera's eye, widened so the output frame
/// fits the view, so picks, gizmos and guides line up with what is drawn.
extension Editor {
    func shotPresentation() -> (game: Game, camera: Camera?)? {
        if let shown = editPresentation() { return shown }
        let staged = stagedGame(), source = staged ?? game
        var eye: Camera?
        if let id = shots.camera { eye = source.cameraView(id) }
        else if let staged, timeline.loop == nil, timeline.lookThrough { eye = staged.viewCamera }
        guard let eye else {
            if let free = shotCache.freeCamera {
                game.camera = free
                shotCache.freeCamera = nil
            }
            return nil
        }
        return present(source, through: eye)
    }

    /// Show `source` through `eye`, holding the free view to come back to.
    func present(_ source: Game, through eye: Camera) -> (game: Game, camera: Camera?) {
        let eye = framed(eye)
        if shotCache.freeCamera == nil { shotCache.freeCamera = game.camera }
        if game.camera != eye { game.camera = eye }
        return (source, eye)
    }

    /// A camera's eye widened so its output frame fits the view.
    func framed(_ eye: Camera) -> Camera {
        var eye = eye
        if let size = viewport?.bounds.size, size.height > 0 {
            let frame = outputFrame(in: size)
            if let height = eye.orthographicHeight, frame.height > 0 {
                eye.orthographicHeight = min(Camera.heightRange.upperBound, height * Float(size.height / frame.height))
            } else {
                eye.fovY = CameraGuides.viewFOV(eye.fovY, frame: frame, in: size)
            }
        }
        return eye
    }

    /// Run with the free view in place of a looked-through eye, so saves store the user's view.
    func withFreeCamera<T>(_ body: () throws -> T) rethrows -> T {
        guard let free = shotCache.freeCamera else { return try body() }
        let eye = game.camera
        game.camera = free
        defer { game.camera = eye }
        return try body()
    }

    /// Whether the view shows a camera's frame, and so its guides.
    var lookingThrough: Bool { previewedEdit != nil || shots.camera != nil || (posing && timeline.loop == nil && timeline.lookThrough) }

    /// The output frame in the view: the chosen aspect with a passepartout.
    func outputFrame(in size: CGSize) -> CGRect {
        CameraGuides.frame(in: size, aspect: shots.guides.aspect, margin: shots.guides.mask ? 0.05 : 0)
    }

    /// The camera the picture-in-picture shows: the selected camera, when the view is elsewhere.
    var pictureCamera: String? {
        guard shots.pictureInPicture, !playing, previewedEdit == nil, let id = cameraEntity?.id, id != shots.camera, id != steeredCamera else { return nil }
        return id
    }

    /// Render the picture-in-picture at most ten times a second, after the main view.
    func updatePictureInPicture(renderer: AppleRenderer) {
        guard let id = pictureCamera, let eye = cameraEye(id) else { shotCache.pip = nil; return }
        let now = CACurrentMediaTime()
        if let last = shotCache.pip, last.camera == id, now - last.time < 0.1 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.invalidate() }
            return
        }
        let width = 288, height = max(2, Int((Double(width) / shots.guides.aspect).rounded() / 2) * 2)
        guard let settings = try? RenderSettings(width: width, height: height),
              let frame = try? renderer.render((stagedGame() ?? game).scene(from: eye, aspect: settings.renderAspect), settings: settings),
              let image = Self.image(frame.rgba8(settings: settings), width: width, height: height) else { shotCache.pip = nil; return }
        shotCache.pip = (image, id, now)
    }

    static func image(_ rgba: [UInt8], width: Int, height: Int) -> CGImage? {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData), let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                       decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
#endif
