import Foundation

/// Captured `UsdVol` `OpenVDBAsset` payload(s) referenced by a `def Volume` prim.
/// A single constant sample at time 0 emits `<baseName>.vdb` as a default `filePath`;
/// animated sequences or non-zero start times preserve per-sample `.vdb` files with
/// `filePath.timeSamples` (deduplicating consecutive identical payloads).
struct USDVolume {
    var baseName: String = ""
    private(set) var hasActive = false
    private(set) var lastWasEmpty = false
    private(set) var grids: [String] = []
    private(set) var samples: [(time: Int, data: Data)] = []

    init() {}

    mutating func append(time: Int, encoded: OpenVDBExport.Encoded, active: Bool) {
        if active { hasActive = true }
        lastWasEmpty = !active
        for grid in encoded.grids where !grids.contains(grid) {
            grids.append(grid)
        }
        if samples.last?.data == encoded.data { return }
        samples.append((time: time, data: encoded.data))
    }

    private func fileName(for time: Int) -> String {
        if samples.count == 1 && time == 0 {
            return "\(baseName).vdb"
        }
        let digits = String(abs(time))
        let padded = digits.count < 4 ? String(repeating: "0", count: 4 - digits.count) + digits : digits
        let label = time < 0 ? "n\(padded)" : padded
        return "\(baseName).\(label).vdb"
    }

    var files: [(String, Data)] {
        samples.map { (fileName(for: $0.time), $0.data) }
    }

    func writeRelationships(primPath: String, out: inout USDText) {
        for grid in grids {
            out.line("rel field:\(grid) = <\(primPath)/\(grid)>")
        }
    }

    func writeAssets(out: inout USDText) {
        let entries = samples.map { ($0.time, "@./\(fileName(for: $0.time))@") }
        for grid in grids {
            out.open("def OpenVDBAsset \(USDNumber.quoted(grid))")
            out.line("token fieldDataType = \"float\"")
            out.line("token fieldName = \(USDNumber.quoted(grid))")
            out.samples("asset filePath", entries)
            out.close()
        }
    }
}
