#if os(macOS)
import Foundation
import Meridian
import SwiftUI

/// How the Studio viewport renders the stage outside playback.
enum ViewportRenderMode: String, CaseIterable, Equatable, Sendable {
    case raster = "Raster"
    case pathTrace = "Rendered"
}

/// Session-only viewport rendering settings. Kept on `Editor`, never saved in `.scene.json`.
struct ViewportRenderSettings: Equatable, Sendable {
    static let sampleRange = 1...1024
    static let bounceRange = RayRenderer.bounceRange
    static let maxClamp: Float = 65504
    static let interactiveScaleRange: ClosedRange<Float> = 0.25...1.0
    static let defaultSmokeSamples = 8

    var mode: ViewportRenderMode = .raster
    var samples: Int = 64
    var bounces: Int = 4
    var denoise: Bool = true
    /// Optional cap on bounced luminance past the first blurry surface (`>0...65504`). `nil` is unbiased.
    var clamp: Float? = nil
    /// Resolution scale reserved for reduced-resolution interactive previews (`0.25...1.0`).
    var interactiveScale: Float = 0.5
    /// Optional session-only live viewport view transform override (`nil` follows the active grade or Filmic).
    var viewTransform: DisplayTransform? = nil
    /// Whether the active scene/shot `CompositeStack` runs live in the viewport.
    var liveGrade: Bool = true

    static let liveTransforms: [DisplayTransform] = [.filmic, .agx, .agxPunchy]

    /// Returns a copy with all fields clamped to valid bounds.
    /// Non-positive, `NaN`, or infinite `clamp` values normalize to `nil` (off).
    func clamped() -> ViewportRenderSettings {
        var copy = self
        copy.samples = min(Self.sampleRange.upperBound, max(Self.sampleRange.lowerBound, samples))
        copy.bounces = min(Self.bounceRange.upperBound, max(Self.bounceRange.lowerBound, bounces))
        copy.interactiveScale = interactiveScale.isFinite
            ? min(Self.interactiveScaleRange.upperBound, max(Self.interactiveScaleRange.lowerBound, interactiveScale))
            : 0.5
        if let limit = clamp, limit.isFinite, limit > 0 {
            copy.clamp = min(Self.maxClamp, limit)
        } else {
            copy.clamp = nil
        }
        return copy
    }

    mutating func toggleMode() {
        mode = mode == .raster ? .pathTrace : .raster
    }

    /// Resolve the live viewport view transform and `CompositeStack` for the current frame.
    /// Strict precedence for grade: shot > scene environment (`Compositor.activeGrade`).
    /// Strict precedence for transform: session override > explicit shot transform > active grade transform > `.filmic`.
    func resolvedPresentation(shot: Shot?, environment: SceneEnvironment) -> (transform: DisplayTransform, grade: CompositeStack?) {
        let active = Compositor.activeGrade(item: nil, shot: shot?.grade, environment: environment.grade)
        let grade = liveGrade ? active : nil
        let transform: DisplayTransform
        if let override = viewTransform {
            transform = override
        } else if let shotTransform = shot?.transform {
            transform = shotTransform
        } else if liveGrade, let gradeTransform = active?.transform {
            transform = gradeTransform
        } else {
            transform = .filmic
        }
        return (transform, grade)
    }

    /// Parses a user-entered clamp field. Blank text clears the clamp (`nil`).
    static func parseClamp(_ text: String) -> Float? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let value = Float(trimmed), value.isFinite, value > 0 else { return nil }
        return min(maxClamp, value)
    }

    /// Formats an optional clamp value for the settings text field.
    static func formatClamp(_ value: Float?) -> String {
        guard let value, value.isFinite, value > 0 else { return "" }
        if value.rounded() == value, value < 1_000_000 { return String(Int(value)) }
        return String(format: "%.3g", value)
    }
}

/// Snapshot of progressive viewport accumulation.
struct ViewportPathTraceProgress: Equatable, Sendable {
    let completed: Int
    let target: Int
    var converged: Bool { completed >= target }
}

/// Separate observable object so per-sample progress updates only redraw the
/// compact readout pill instead of firing `Editor.objectWillChange`.
@MainActor final class ViewportPathTraceStatus: ObservableObject {
    @Published private(set) var progress: ViewportPathTraceProgress?
    @Published private(set) var pausedForInteraction = false

    func update(completed: Int, target: Int, pausedForInteraction: Bool = false) {
        let next = ViewportPathTraceProgress(completed: max(0, completed), target: max(1, target))
        if progress != next { progress = next }
        if self.pausedForInteraction != pausedForInteraction { self.pausedForInteraction = pausedForInteraction }
    }

    func clear() {
        if progress != nil { progress = nil }
        if pausedForInteraction { pausedForInteraction = false }
    }
}

/// Pure decision logic for choosing between raster, interactive raster fallback,
/// and progressive Metal path tracing for one viewport draw callback.
struct ViewportPathTraceDecision: Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case raster
        case rasterFallback
        case trace(samples: Int, bounces: Int, denoise: Bool, clamp: Float?)
    }

    let action: Action
    let shouldResetHistory: Bool
    let shouldReleaseRenderer: Bool

    static func decide(settings: ViewportRenderSettings, playing: Bool, hasEditMix: Bool,
                       interacting: Bool, wasTracing: Bool, hasRenderer: Bool) -> ViewportPathTraceDecision {
        let config = settings.clamped()
        guard config.mode == .pathTrace else {
            return ViewportPathTraceDecision(action: .raster, shouldResetHistory: false,
                                             shouldReleaseRenderer: hasRenderer)
        }
        if playing || hasEditMix || interacting {
            return ViewportPathTraceDecision(action: .rasterFallback,
                                             shouldResetHistory: wasTracing,
                                             shouldReleaseRenderer: false)
        }
        return ViewportPathTraceDecision(action: .trace(samples: config.samples, bounces: config.bounces,
                                                        denoise: config.denoise, clamp: config.clamp),
                                         shouldResetHistory: false, shouldReleaseRenderer: false)
    }

    /// Whether the viewport should request another draw call to keep accumulating.
    static func needsAnotherFrame(completed: Int, target: Int, presented: Bool) -> Bool {
        presented && completed < max(1, target)
    }
}

extension Editor {
    var pathTraceProgress: (completed: Int, target: Int)? {
        pathTraceStatus.progress.map { ($0.completed, $0.target) }
    }

    func viewportRenderChanged(from previous: ViewportRenderSettings) {
        if viewportRender.mode == .raster {
            pathTraceStatus.clear()
            viewport?.releasePathTracer()
        } else if previous.mode == .raster
                    || viewportRender.bounces != previous.bounces
                    || viewportRender.denoise != previous.denoise
                    || viewportRender.clamp != previous.clamp
                    || viewportRender.samples < (pathTraceStatus.progress?.completed ?? 0) {
            viewport?.resetPathTracer()
            pathTraceStatus.update(completed: 0, target: viewportRender.samples)
        } else if viewportRender.samples != previous.samples, let current = pathTraceStatus.progress {
            pathTraceStatus.update(completed: current.completed, target: viewportRender.samples,
                                   pausedForInteraction: pathTraceStatus.pausedForInteraction)
        }
        invalidate()
    }

    func toggleViewportPathTrace() {
        guard !playing else { return }
        viewportRender.toggleMode()
    }
}
#endif
