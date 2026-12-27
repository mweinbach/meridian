import Foundation

struct WorldPresentation {
    let direct: [String]
    var draws = [Draw]()
    var frame = WorldFrame()
}

/// The owner thread decides every admission, including reservations for
/// incomplete builds. Only presentation quality depends on worker timing.
final class WorldPager {
    let pins: Set<String>
    let manifest: WorldManifest
    private let policy: WorldStreaming

    private struct Request {
        let id: Int
        let distance: Double
        let visible: Bool
        let level: WorldPage.Level
    }
    private struct Slot {
        let level: WorldPage.Level
        var job: WorldTicket?
        var page: WorldPage?
    }
    private var slots = [Int: Slot]()

    init(game: Game, policy: WorldStreaming, pins: Set<String>, mask: CollectionVisibilityFilter?) {
        self.policy = policy
        self.pins = pins
        manifest = WorldManifest(game: game, policy: policy, pins: pins, mask: mask)
    }

    private func requests(_ camera: Camera, aspect: Float?) -> [Request] {
        var result = [Request]()
        let reach = D3(repeating: policy.range + policy.hysteresis)
        manifest.tree.overlapping(camera.position - reach, camera.position + reach) { id in
            let box = manifest.cells[id].bounds
            let prior = slots[id]?.level
            let d = box.distance(from: camera.position)
            guard d <= policy.range + (prior == nil ? 0 : policy.hysteresis) else { return }
            let visible = box.visible(camera, aspect: aspect)
            // Keep warm pages on a turn, subject to visible demand. Do not
            // request a fresh page just because the eye is close behind it.
            guard visible || prior != nil else { return }
            let threshold = policy.detailDistance + (prior == .detail ? policy.hysteresis : 0)
            let level: WorldPage.Level = visible ? (d <= threshold ? .detail : .proxy) : (prior ?? .proxy)
            result.append(Request(id: id, distance: d, visible: visible, level: level))
        }
        result.sort {
            if $0.visible != $1.visible { return $0.visible }
            if $0.distance != $1.distance { return $0.distance < $1.distance }
            return $0.id < $1.id
        }
        return result
    }

    func present(_ camera: Camera, aspect: Float?) -> WorldPresentation {
        var output = WorldPresentation(direct: manifest.direct)
        var metrics = WorldFrame()
        metrics.eye = camera.position
        metrics.forward = camera.forward
        metrics.manifestCount = manifest.cells.count
        metrics.directObjects = manifest.direct.count
        guard !manifest.cells.isEmpty else {
            output.frame = metrics
            return output
        }
        let box = WorldPage.box
        // The shared emergency proxy is charged exactly once. No source
        // mesh is sent to a renderer as an unbudgeted fallback.
        metrics.cpuBytes = box.pageBytes
        metrics.gpuBytes = box.pageBytes
        let requests = requests(camera, aspect: aspect)
        var next = [Int: Slot]()
        var admitted = [Int: WorldPage.Level]()
        for request in requests {
            let id = request.id, cell = manifest.cells[id]
            var level = request.level
            func fits(_ quality: WorldPage.Level) -> Bool {
                let bytes = cell.bytes(quality)
                return bytes.cpu <= policy.cpuBytes - metrics.cpuBytes && bytes.gpu <= policy.gpuBytes - metrics.gpuBytes
            }
            if !fits(level) {
                if request.visible { metrics.limited += 1 }
                guard level == .detail && fits(.proxy) else { continue }
                level = .proxy
            }
            let bytes = cell.bytes(level)
            metrics.cpuBytes += bytes.cpu
            metrics.gpuBytes += bytes.gpu
            admitted[id] = level
            if let prior = slots[id], prior.level == level {
                next[id] = prior
                if prior.job != nil { metrics.pending += 1 }
            }
        }
        for (id, slot) in slots where slot.page != nil && next[id] == nil { metrics.evictions += 1 }
        slots = next
        for request in requests {
            let id = request.id, cell = manifest.cells[id]
            if let job = slots[id]?.job, let page = job.poll() {
                slots[id]?.page = page
                slots[id]?.job = nil
                metrics.pending -= 1
                metrics.loads += 1
            }
            let center = cell.bounds.center
            if !request.visible {
                if slots[id] != nil {
                    metrics.cells.append(.init(center: center, state: .retained, objects: cell.objects))
                }
                continue
            }
            if let level = admitted[id], slots[id] == nil, metrics.pending < policy.maxPending {
                slots[id] = Slot(level: level, job: WorldTicket(cell, level: level))
                metrics.pending += 1
            }
            let state: WorldFrame.Cell.State
            if let slot = slots[id], let page = slot.page {
                state = slot.level == .detail ? .detail : .proxy
                for batch in page.batches {
                    output.draws.append(Draw(mesh: batch.mesh, material: batch.material, offset: V3(center - camera.position)))
                }
            } else {
                if admitted[id] == nil { state = .limited }
                else {
                    state = .loading
                    metrics.stalls += 1
                }
                for prop in cell.props { output.draws.append(prop.proxy(box, eye: camera.position)) }
            }
            metrics.cells.append(.init(center: center, state: state, objects: cell.objects))
            metrics.objects += cell.objects
        }
        metrics.draws = output.draws.count
        output.frame = metrics
        return output
    }
}
