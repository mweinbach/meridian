#if os(macOS)
import Meridian
import SwiftUI

/// A path of points typed by number. Rows move up and down and go away; a new point continues
/// the path by its last step. Each change is one call to `update`, so one undo step.
struct MeshPointList: View {
    let label: String
    let points: [V3]
    let range: ClosedRange<Int>
    let update: ([V3]) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.system(size: 11)).foregroundStyle(Ink.muted)
                Spacer()
                Text("\(points.count) points").font(.system(size: 10)).foregroundStyle(Ink.muted)
                GlyphButton("plus", "Add a point at the end") { update(Self.extended(points)) }.disabled(points.count >= range.upperBound)
            }
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                HStack(spacing: 3) {
                    Text("\(index + 1)").font(.system(size: 9, weight: .bold, design: .monospaced)).foregroundStyle(Ink.muted).frame(width: 14)
                    ForEach(0..<3, id: \.self) { axis in
                        NumberField(value: Double(point[axis]), axis: axis, labels: ["X", "Y", "Z"], fieldLabel: "\(label) point \(index + 1)") { v in
                            var next = points
                            next[index][axis] = Float(v)
                            update(next)
                        }
                    }
                    GlyphButton("arrow.up", "Move earlier") { update(Self.swapped(points, index, index - 1)) }.disabled(index == 0)
                    GlyphButton("minus", "Remove this point") {
                        var next = points
                        next.remove(at: index)
                        update(next)
                    }.disabled(points.count <= range.lowerBound)
                }
            }
        }
    }

    /// One more point, a step past the last as far as the last step went.
    static func extended(_ points: [V3]) -> [V3] {
        guard let last = points.last else { return [.zero, V3(0, 1, 0)] }
        let step = points.count > 1 ? last - points[points.count - 2] : V3(0, 1, 0)
        return points + [last + (length(step) > 0 ? step : V3(0, 1, 0))]
    }

    static func swapped(_ points: [V3], _ a: Int, _ b: Int) -> [V3] {
        guard points.indices.contains(a), points.indices.contains(b) else { return points }
        var next = points
        next.swapAt(a, b)
        return next
    }
}
#endif
