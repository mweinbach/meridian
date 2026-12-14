import Foundation
#if canImport(Dispatch)
import Dispatch
#endif

/// Runs rows on several threads. Each row is computed on its own, so the
/// result never depends on how many threads ran or in what order.
enum TextureWork {
    static var defaultThreads: Int { max(1, ProcessInfo.processInfo.activeProcessorCount) }

    /// Call `body` once for every index in 0..<count, spread over `threads`.
    static func rows(_ count: Int, threads: Int, _ body: @escaping @Sendable (Int) -> Void) {
        let workers = max(1, min(threads, count))
        @Sendable func run(_ worker: Int) {
            for y in stride(from: worker, to: count, by: workers) { body(y) }
        }
        #if canImport(Dispatch)
        if workers > 1 { DispatchQueue.concurrentPerform(iterations: workers, execute: run); return }
        #endif
        run(0)
    }
}

/// A whole wrapped image of a node, for filters and for nodes downstream of
/// them. One channel or three, 32-bit float, rows top to bottom.
final class TexturePlane: @unchecked Sendable {
    let width, height: Int
    let channels: [UnsafeMutableBufferPointer<Float>]

    init(width: Int, height: Int, channels: Int) {
        self.width = width
        self.height = height
        self.channels = (0..<channels).map { _ in
            let buffer = UnsafeMutableBufferPointer<Float>.allocate(capacity: width * height)
            buffer.initialize(repeating: 0)
            return buffer
        }
    }

    deinit { for c in channels { c.deallocate() } }

    var colour: Bool { channels.count == 3 }

    @inline(__always) func at(_ c: Int, _ x: Int, _ y: Int) -> Float {
        channels[c][TextureNoise.wrap(y, height) * width + TextureNoise.wrap(x, width)]
    }

    /// Fill every row from a span evaluation of `arg`.
    static func evaluate(_ arg: TextureProgram.Arg, colour: Bool, program: TextureProgram,
                         planes: [Int: TexturePlane], threads: Int) -> TexturePlane {
        let plane = TexturePlane(width: program.width, height: program.height, channels: colour ? 3 : 1)
        let w = program.width
        TextureWork.rows(program.height, threads: threads) { y in
            let evaluator = TextureSpanEvaluator(program: program, planes: planes)
            let lane = evaluator.value(arg, evaluator.row(y))
            for c in plane.channels.indices {
                let source = lane.channel(c)
                for x in 0..<w { plane.channels[c][y * w + x] = source[x] }
            }
        }
        return plane
    }

    /// Wrapped bilinear lookup with texel centres at (i + 0.5) / size.
    func lane(_ spot: TextureSpot) -> TextureLane {
        let n = spot.u.count
        var out = channels.map { _ in [Float](repeating: 0, count: n) }
        if let row = spot.row, n == width {
            for c in channels.indices { out[c] = Array(channels[c][row * width ..< (row + 1) * width]) }
        } else {
            let w = Float(width), h = Float(height)
            for i in 0..<n {
                let x = spot.u[i] * w - 0.5, y = spot.v[i] * h - 0.5
                let fx = floorf(x), fy = floorf(y), s = x - fx, t = y - fy
                let x0 = TextureNoise.wrap(Int(fx), width), y0 = TextureNoise.wrap(Int(fy), height)
                let x1 = x0 + 1 == width ? 0 : x0 + 1, y1 = y0 + 1 == height ? 0 : y0 + 1
                for c in channels.indices {
                    let p = channels[c]
                    let a = p[y0 * width + x0] + (p[y0 * width + x1] - p[y0 * width + x0]) * s
                    let b = p[y1 * width + x0] + (p[y1 * width + x1] - p[y1 * width + x0]) * s
                    out[c][i] = a + (b - a) * t
                }
            }
        }
        return out.count == 3 ? TextureLane(r: out[0], g: out[1], b: out[2]) : TextureLane(r: out[0])
    }
}
