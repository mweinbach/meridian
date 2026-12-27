#if os(macOS)
import Foundation
import Meridian

extension Editor {
    var canProbeSequence: Bool {
        playing && showingDirector && game.playback?.paused == true &&
        resumeAfterSeek == nil && game.environment.ocean != nil
    }

    func waterTarget(uv: V2 = V2(repeating:0.5), displaced: Bool = false) -> (point: D3, label: String, owner: String?)? {
        guard game.environment.ocean != nil, !playing || canProbeSequence else { return nil }
        let camera = game.viewCamera, aspect = viewport?.renderAspect ?? 1
        if let hit = game.oceanTarget(uv:uv,aspect:aspect,displaced:displaced) {
            if let mesh = hit.mesh {
                return (hit.point, "\(mesh.id) · \(mesh.surface?.rawValue ?? mesh.shading)",mesh.id)
            }
            return hit.kind == .terrain ? (hit.point,"Terrain","") : (hit.point,"Open water",nil)
        }
        guard !displaced else { return nil }
        let ray = D3(camera.ray(through:uv,aspect:aspect))
        let ahead = min(Double(camera.far), max(Double(camera.near), 6))
        return (camera.rayOrigin(through: uv, aspect: aspect) + ray * ahead, String(format: "%.1f m ahead", ahead), nil)
    }

    func addBreakerInView() {
        guard !playing else { return }
        focusViewport()
        finishGesture()
        guard let sea = game.environment.ocean, (sea.breakers?.count ?? 0) < 8,
              let target = waterTarget() else { return }
        let wave = Ocean.Breaker(center: SIMD2(target.point.x, target.point.z), direction: sea.direction,
                                 width: 3, height: 1.2, firstTick: min(5_184_000, game.tick + 120))
        environment { $0.ocean?.breakers = (sea.breakers ?? []) + [wave] }
    }

    func probeWaterInView(uv: V2 = V2(repeating:0.5)) -> String? {
        guard let (point, label, hit) = waterTarget(uv:uv,displaced:true),
              let water = game.oceanSample(x: point.x, z: point.z, includeContact: true) else { return nil }
        let location = String(format: "X %.2f   Z %.2f m", point.x, point.z)
        var lines = [label, "\(location)   ·   tick \(game.tick)"]
        // A dry deck and a wet rock can share XZ. Name the actual film owner.
        if let film = water.runoff?.compactMap(\.film).max(by: { $0.depth < $1.depth }), film.depth >= 0.00005 {
            let owner = film.isTerrain == true ? "Terrain" : film.entity
            let depth = String(format: "%.1f mm film",film.depth*1000)
            if hit != film.entity { lines.append(depth+" on \(owner) · \(film.surface.rawValue)") }
            else {
                let speed = hypotf(film.velocity.x,film.velocity.y)
                lines.append(depth+String(format:"   ·   %.2f m/s   ·   %.0f%% air",speed,film.aeration*100))
            }
        } else {
            lines.append(String(format: "Sea %.2f m   ·   %.2f m/s", water.elevation, length(water.velocity)))
            if let contact = water.contact {
                lines.append(String(format: "%.1f cm run-up", contact.runUp * 100) + " · \(contact.surface.rawValue)")
            }
        }
        if let wake = water.runoff?.max(by: { $0.foam < $1.foam }),
           let flow = wake.foamVelocity, wake.foam >= 0.005 {
            lines.append(String(format: "Return foam %.0f%%   ·   %.2f m/s", wake.foam*100, hypotf(flow.x,flow.y)))
        }
        return lines.joined(separator: "\n")
    }
}
#endif
