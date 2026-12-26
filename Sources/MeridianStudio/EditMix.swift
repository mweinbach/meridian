#if os(macOS)
import AppKit
import Meridian

extension Editor {
    /// Inside a dissolve, fade, grade or overlay the viewport shows the edit's
    /// mixed frame, rendered and mixed as an edit render mixes it, at most 1280
    /// pixels wide. Nil when one ungraded clip fills the frame; the viewport
    /// draws that directly, adding the shot's exposure to its own.
    func editMix(_ renderer: AppleRenderer, settings: RenderSettings) throws -> (frame: HDRFrame, settings: RenderSettings)? {
        guard previewedEdit != nil, let preview = editPreview() else { return nil }
        _ = try? preview.seek(to: shots.editTick)
        guard preview.single == nil else { return nil }
        let shrink = max(1, Double(settings.width) / 1280)
        func even(_ size: Int) -> Int { max(2, Int(Double(size) / shrink / 2) * 2) }
        let output = try RenderSettings(width: even(settings.width), height: even(settings.height),
                                        scale: settings.scale, exposure: settings.exposure)
        let frames = FrameRenderer(name: renderer.name, indirect: true) { scene, settings, _ in try renderer.render(scene, settings: settings) }
        var frame = try preview.picture(frames, settings: output, assetRoot: root, view: framed)
        if preview.player.edit.overlays?.isEmpty == false {
            let resampled = frame.resampled(to: output)
            frame = EditOverlayRenderer.apply(preview.player.edit.overlays, at: preview.tick,
                                              to: resampled, texture: game.texture)
        }
        return (frame, output)
    }
}

/// The edit's mixed frame over the Metal view while a dissolve or fade shows.
@MainActor final class EditMixView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.contentsGravity = .resize
        isHidden = true
    }
    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ mix: (frame: HDRFrame, settings: RenderSettings)?, transform: DisplayTransform = .filmic) {
        let image = mix.map { picture in
            let rgb = (transform.isSDR ? transform : .filmic).rgb8(picture.frame, settings: picture.settings)
            return CompositorOperations.cgImage(rgb: rgb, width: picture.settings.width, height: picture.settings.height)
        }
        layer?.contents = image
        isHidden = image == nil
    }
}
#endif
