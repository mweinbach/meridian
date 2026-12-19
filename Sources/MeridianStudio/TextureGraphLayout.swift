#if os(macOS)
import CoreGraphics
import Foundation
import Meridian

/// Shared geometry for node cards, sockets and hit-testing so wires always
/// anchor squarely to the rendered socket centers.
enum TextureGraphNodeMetrics {
    static let outputNodeID = "#output"
    static let nodeWidth: CGFloat = 178
    static let outputWidth: CGFloat = 172
    static let headerHeight: CGFloat = 28
    static let topPadding: CGFloat = 7
    static let bottomPadding: CGFloat = 9
    static let rowHeight: CGFloat = 21
    static let outputMaskGap: CGFloat = 10
    static let thumbGap: CGFloat = 7
    static let thumbSize: CGFloat = 88
    static let emptyBodyHeight: CGFloat = 12
    static let socketRadius: CGFloat = 5
    static let socketHitRadius: CGFloat = 12
    static let cornerRadius: CGFloat = 8

    static let primaryOutputs: [String] = TextureGraph.outputNames.filter { !TextureGraph.maskNames.contains($0) }
    static let maskOutputs: [String] = TextureGraph.maskNames

    static func inputPorts(for nodeID: String, graph: TextureGraph) -> [String] {
        if nodeID == outputNodeID { return TextureGraph.outputNames }
        guard let node = graph.nodes[nodeID], let entry = TextureGraphCatalog.entry(for: node.kind) else { return [] }
        return entry.wireableInputs.map(\.name)
    }

    static func width(for nodeID: String) -> CGFloat {
        nodeID == outputNodeID ? outputWidth : nodeWidth
    }

    static func size(for nodeID: String, graph: TextureGraph, showThumbnails: Bool) -> CGSize {
        if nodeID == outputNodeID {
            let rows = CGFloat(primaryOutputs.count + maskOutputs.count) * rowHeight
            return CGSize(width: outputWidth, height: headerHeight + topPadding + rows + outputMaskGap + bottomPadding)
        }
        let ports = inputPorts(for: nodeID, graph: graph)
        var height = headerHeight + topPadding + CGFloat(ports.count) * rowHeight
        if showThumbnails {
            if !ports.isEmpty { height += thumbGap }
            height += thumbSize
        } else if ports.isEmpty {
            height += emptyBodyHeight
        }
        height += bottomPadding
        return CGSize(width: nodeWidth, height: height)
    }

    static func rect(for nodeID: String, origin: CGPoint, graph: TextureGraph, showThumbnails: Bool) -> CGRect {
        CGRect(origin: origin, size: size(for: nodeID, graph: graph, showThumbnails: showThumbnails))
    }

    static func inputSocketPoint(for nodeID: String, port: String, origin: CGPoint, graph: TextureGraph) -> CGPoint? {
        if nodeID == outputNodeID {
            if let i = primaryOutputs.firstIndex(of: port) {
                let y = origin.y + headerHeight + topPadding + (CGFloat(i) + 0.5) * rowHeight
                return CGPoint(x: origin.x, y: y)
            }
            if let j = maskOutputs.firstIndex(of: port) {
                let base = headerHeight + topPadding + CGFloat(primaryOutputs.count) * rowHeight + outputMaskGap
                let y = origin.y + base + (CGFloat(j) + 0.5) * rowHeight
                return CGPoint(x: origin.x, y: y)
            }
            return nil
        }
        let ports = inputPorts(for: nodeID, graph: graph)
        guard let i = ports.firstIndex(of: port) else { return nil }
        let y = origin.y + headerHeight + topPadding + (CGFloat(i) + 0.5) * rowHeight
        return CGPoint(x: origin.x, y: y)
    }

    static func outputSocketPoint(for nodeID: String, origin: CGPoint) -> CGPoint? {
        guard nodeID != outputNodeID else { return nil }
        return CGPoint(x: origin.x + nodeWidth, y: origin.y + headerHeight * 0.5)
    }

    static func thumbnailRect(for nodeID: String, origin: CGPoint, graph: TextureGraph) -> CGRect? {
        guard nodeID != outputNodeID else { return nil }
        let ports = inputPorts(for: nodeID, graph: graph)
        var y = origin.y + headerHeight + topPadding + CGFloat(ports.count) * rowHeight
        if !ports.isEmpty { y += thumbGap }
        let x = origin.x + (nodeWidth - thumbSize) * 0.5
        return CGRect(x: x, y: y, width: thumbSize, height: thumbSize)
    }

    static func outputDividerY(origin: CGPoint) -> CGFloat {
        origin.y + headerHeight + topPadding + CGFloat(primaryOutputs.count) * rowHeight + outputMaskGap * 0.5
    }
}

/// Deterministic left-to-right layered topological layout (longest-path ranking +
/// barycenter ordering with alphabetical tie-breaking).
enum TextureGraphLayout {
    static let outputNodeID = TextureGraphNodeMetrics.outputNodeID
    static let horizontalGap: CGFloat = 78
    static let verticalGap: CGFloat = 24

    /// Incoming producer node names for `nodeID` (excluding self-loops and missing nodes).
    static func producers(of nodeID: String, in graph: TextureGraph) -> [String] {
        var result = [String]()
        var seen = Set<String>()
        func add(_ name: String) {
            if name != nodeID, graph.nodes[name] != nil, seen.insert(name).inserted {
                result.append(name)
            }
        }
        if nodeID == outputNodeID {
            for map in TextureGraph.outputNames {
                if let ref = TextureGraphCatalog.referenceName(in: graph.outputs[map]) { add(ref) }
            }
        } else if let node = graph.nodes[nodeID] {
            for port in TextureGraphNodeMetrics.inputPorts(for: nodeID, graph: graph) {
                if let ref = TextureGraphCatalog.referenceName(in: node.inputs[port]) { add(ref) }
            }
        }
        return result
    }

    /// Compute a clean, deterministic, non-overlapping left-to-right layout for every node
    /// in `graph` plus the special `#output` node.
    static func layout(graph: TextureGraph, showThumbnails: Bool = true) -> [String: CGPoint] {
        let names = graph.nodes.keys.sorted()
        var deps = [String: [String]]()
        var consumers = [String: [String]]()
        for name in names {
            let p = producers(of: name, in: graph)
            deps[name] = p
            for src in p { consumers[src, default: []].append(name) }
        }
        let outDeps = producers(of: outputNodeID, in: graph)
        deps[outputNodeID] = outDeps
        for src in outDeps { consumers[src, default: []].append(outputNodeID) }

        // Longest-path rank from sources, guarding against any cycle present in a corrupt file.
        var ranks = [String: Int]()
        var visiting = Set<String>()
        func rank(of id: String) -> Int {
            if let r = ranks[id] { return r }
            if visiting.contains(id) { return 0 }
            visiting.insert(id)
            var best = 0
            for src in deps[id] ?? [] {
                best = max(best, rank(of: src) + 1)
            }
            visiting.remove(id)
            ranks[id] = best
            return best
        }
        var maxNodeRank = -1
        for name in names {
            maxNodeRank = max(maxNodeRank, rank(of: name))
        }
        let outputRank = maxNodeRank + 1
        ranks[outputNodeID] = outputRank

        var columns = [[String]](repeating: [], count: outputRank + 1)
        for name in names { columns[ranks[name] ?? 0].append(name) }
        columns[outputRank].append(outputNodeID)
        for c in columns.indices { columns[c].sort() }

        // Two forward/backward barycenter sweeps to reduce wire crossings while keeping ties deterministic.
        func orderScore(_ id: String, neighbors: [String], index: [String: Int]) -> Double {
            let hits = neighbors.compactMap { index[$0] }
            guard !hits.isEmpty else { return Double(index.count) + 0.5 }
            return Double(hits.reduce(0, +)) / Double(hits.count)
        }
        for _ in 0..<2 {
            var prevIndex = [String: Int]()
            for c in columns.indices {
                if c > 0 && c < outputRank {
                    columns[c].sort { a, b in
                        let sa = orderScore(a, neighbors: deps[a] ?? [], index: prevIndex)
                        let sb = orderScore(b, neighbors: deps[b] ?? [], index: prevIndex)
                        return abs(sa - sb) > 1e-6 ? sa < sb : a < b
                    }
                }
                for (i, id) in columns[c].enumerated() { prevIndex[id] = i }
            }
            var nextIndex = [String: Int]()
            for c in columns.indices.reversed() {
                if c < outputRank {
                    columns[c].sort { a, b in
                        let sa = orderScore(a, neighbors: consumers[a] ?? [], index: nextIndex)
                        let sb = orderScore(b, neighbors: consumers[b] ?? [], index: nextIndex)
                        return abs(sa - sb) > 1e-6 ? sa < sb : a < b
                    }
                }
                for (i, id) in columns[c].enumerated() { nextIndex[id] = i }
            }
        }

        // Convert column order into centered graph-space coordinates.
        var positions = [String: CGPoint]()
        var x: CGFloat = 0
        for col in columns {
            guard !col.isEmpty else { continue }
            let sizes = col.map { TextureGraphNodeMetrics.size(for: $0, graph: graph, showThumbnails: showThumbnails) }
            let colWidth = sizes.map(\.width).max() ?? TextureGraphNodeMetrics.nodeWidth
            let totalHeight = sizes.map(\.height).reduce(0, +) + CGFloat(max(0, col.count - 1)) * verticalGap
            var y = -totalHeight * 0.5
            for (id, sz) in zip(col, sizes) {
                positions[id] = CGPoint(x: x.rounded(), y: y.rounded())
                y += sz.height + verticalGap
            }
            x += colWidth + horizontalGap
        }
        return positions
    }

    /// Keep saved positions for nodes that already have them, and place any newly added
    /// nodes using deterministic auto-layout shifted cleanly away from existing cards.
    static func mergeMissing(graph: TextureGraph, existing: [String: CGPoint], showThumbnails: Bool = true) -> [String: CGPoint] {
        let validIDs = Set(graph.nodes.keys).union([outputNodeID])
        var result = existing.filter { validIDs.contains($0.key) }
        if result.isEmpty { return layout(graph: graph, showThumbnails: showThumbnails) }
        let auto = layout(graph: graph, showThumbnails: showThumbnails)
        let missing = validIDs.subtracting(result.keys).sorted()
        guard !missing.isEmpty else { return result }
        var placedRects = result.map { TextureGraphNodeMetrics.rect(for: $0.key, origin: $0.value, graph: graph, showThumbnails: showThumbnails) }
        for id in missing {
            var candidate = auto[id] ?? .zero
            let size = TextureGraphNodeMetrics.size(for: id, graph: graph, showThumbnails: showThumbnails)
            while placedRects.contains(where: { $0.insetBy(dx: -12, dy: -12).intersects(CGRect(origin: candidate, size: size)) }) {
                candidate.y += size.height + verticalGap
            }
            result[id] = CGPoint(x: candidate.x.rounded(), y: candidate.y.rounded())
            placedRects.append(CGRect(origin: result[id]!, size: size))
        }
        return result
    }

    static func bounds(of positions: [String: CGPoint], graph: TextureGraph, showThumbnails: Bool) -> CGRect {
        let ids = Array(graph.nodes.keys) + [outputNodeID]
        var rect = CGRect.null
        for id in ids {
            let origin = positions[id] ?? .zero
            rect = rect.union(TextureGraphNodeMetrics.rect(for: id, origin: origin, graph: graph, showThumbnails: showThumbnails))
        }
        return rect.isNull ? CGRect(x: 0, y: 0, width: 400, height: 300) : rect
    }

    /// Encode node positions for a sidecar `material.layout.json` file without altering `TextureGraph` JSON.
    static func encode(_ positions: [String: CGPoint]) throws -> Data {
        let raw = positions.mapValues { [Double($0.x.rounded()), Double($0.y.rounded())] }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(raw)
    }

    static func decode(_ data: Data) -> [String: CGPoint]? {
        guard let raw = try? JSONDecoder().decode([String: [Double]].self, from: data) else { return nil }
        var out = [String: CGPoint]()
        for (key, pair) in raw where pair.count == 2 && pair[0].isFinite && pair[1].isFinite {
            out[key] = CGPoint(x: pair[0], y: pair[1])
        }
        return out
    }
}
#endif
