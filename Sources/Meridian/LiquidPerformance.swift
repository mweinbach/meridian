import Foundation

/// Local measurements for one completed simulation tick. Count accepted
/// pressure iterations separately so a rejected dispatch never claims work.
public struct LiquidPerformance: Encodable, Sendable {
    public enum Fallback: String, Error, Encodable, Sendable {
        case unavailable, pipeline, allocation, command, cellCapacity, neighborCapacity, invalidResult
    }

    public internal(set) var metalPasses = 0, cpuPasses = 0
    public internal(set) var metalGrids = 0, cpuGrids = 0
    public internal(set) var peakActiveCells = 0
    public internal(set) var metalBatches = 0, bufferAllocations = 0
    public internal(set) var metalBufferBytes = 0
    /// Device execution time when the driver supplies timestamps. Excludes
    /// uploads, queue waits on the host and CPU contact projection.
    public internal(set) var metalMilliseconds: Double?
    public internal(set) var fallback: Fallback?
    /// Driver or shader compiler explanation, when supplied.
    public internal(set) var diagnostic: String?
}
