import Foundation

/// Compose into the same tree the scene, animation and material readers use.
/// A cached parse is never edited. Each occurrence gets its own namespace.
final class USDComposition {
    private let assets: USDAssets
    private let convertBinary: Bool
    private var parsed: [String: USDLayer] = [:]
    private var stacks: [String: Stack] = [:]
    private var result = USDLayer()
    private var remaining = 1_000_000

    /// Conversion failures retain the importer's existing platform and
    /// convertBinary errors, including through several levels of text arcs.
    private struct ConversionFailure: Error {
        let cause: Error
    }

    init(assets: USDAssets, convertBinary: Bool) {
        self.assets = assets
        self.convertBinary = convertBinary
    }

    private struct Stack {
        var metadata: [String: USDValue] = [:]
        var roots: [String] = []
        var index: [String: [Spec]] = [:]
        var rate = 24.0
    }

    /// A prim opinion, its layer of origin and the reference that places it.
    private struct Spec {
        var prim: USDPrim
        let file, stack: String
        var original = ""
        var mounted = ""
        var offset = 0.0
        var scale = 1.0
        var rate = 24.0

        func at(_ child: USDPrim) -> Self {
            var copy = self
            copy.prim = child
            return copy
        }

        func map(_ path: String) -> String {
            // Resolve a relative relationship against its owning prim before
            // grafting the referenced subtree into the destination namespace.
            var target = path
            if !path.hasPrefix("/") {
                var base = prim.path
                while target.hasPrefix("../") {
                    guard let slash = base.lastIndex(of: "/") else { return path }
                    base.removeSubrange(slash...)
                    target.removeFirst(3)
                }
                if target.hasPrefix("./") { target.removeFirst(2) }
                target = base + (target.hasPrefix(".") ? "" : "/") + target
            }
            return USDPrim.remap(target, from: original, to: mounted)
        }

        func attribute(_ source: USDAttribute) -> USDAttribute {
            var a = source
            if !a.connections.isEmpty { a.connections = a.connections.map(map) }
            func anchor(_ value: USDValue) -> USDValue {
                if case .asset(let path) = value, let key = USDAssets.resolve(path, from: file) { return .asset(key) }
                return value
            }
            a.value = a.value.map(anchor)
            if !a.samples.isEmpty, offset != 0 || scale != 1 || a.type == "asset" {
                a.samples = a.samples.map { ($0.time * scale + offset, anchor($0.value)) }
            }
            return a
        }
    }

    func stage(animatePoints: Bool = false, maxSamples: Int = 100_000) throws -> USDLayer {
        do {
            let root = try stack(assets.root)
            result.metadata = root.metadata
            for name in root.roots {
                guard let specs = root.index["/" + name] else { continue }
                if let prim = try compose(name, specs, parent: nil, ancestors: [], depth: 0) { result.prims.append(prim) }
            }
        } catch let issue as ConversionFailure {
            throw issue.cause
        }
        try result.expandInstancers(animated: animatePoints, maxSamples: maxSamples)
        return result
    }

    private func read(_ name: String) throws -> USDLayer {
        if let existing = parsed[name] { return existing }
        guard let bytes = assets.read(name) else { throw USDError("Missing USD layer \(name)") }
        let text: Data
        if USDImportBinary.isBinary(bytes) {
            do { text = try USDImportBinary.convertToUSDA(bytes, label: name, allowConversion: convertBinary) }
            catch { throw ConversionFailure(cause: error) }
        } else { text = bytes }
        let layer = try USDParser.parse(text)
        parsed[name] = layer
        result.warnings += layer.warnings
        return layer
    }

    /// Within a stack the root is strongest, followed by sublayers in list order.
    private func stack(_ root: String) throws -> Stack {
        if let existing = stacks[root] { return existing }
        var stack = Stack(), seen: Set<String> = []
        func collect(_ name: String, offset: Double, scale: Double, parentRate: Double?, parents: Set<String>) throws {
            guard !parents.contains(name), parents.count < 64 else {
                result.warnings.append("\(name): sublayer cycle or depth limit")
                return
            }
            guard seen.insert(name).inserted else { return }
            let layer = try read(name)
            let rate = layer.metadata["timeCodesPerSecond"]?.number ?? layer.metadata["framesPerSecond"]?.number ?? 24
            guard rate.isFinite, rate > 0 else { throw USDError("\(name): invalid layer time code rate") }
            if name == root { stack.rate = rate }
            let scale = scale * ((parentRate ?? rate) / rate)
            stack.metadata.merge(layer.metadata) { strong, _ in strong }
            for prim in layer.prims {
                let spec = Spec(prim: prim, file: name, stack: root, offset: offset, scale: scale, rate: rate)
                if stack.index[prim.path] == nil { stack.roots.append(prim.name) }
                var pending = [prim]
                while let p = pending.popLast() {
                    stack.index[p.path, default: []].append(spec.at(p))
                    pending += p.children
                }
            }
            for case .arc(let arc) in layer.metadata["subLayers"]?.items ?? [] {
                guard let file = USDAssets.resolve(arc.file, from: name) else {
                    result.warnings.append("\(name): invalid sublayer path \(arc.file)")
                    continue
                }
                do {
                    try collect(file, offset: offset + arc.offset * scale, scale: scale * arc.scale, parentRate: rate,
                                parents: parents.union([name]))
                } catch {
                    if error is ConversionFailure { throw error }
                    result.warnings.append("\(name): sublayer \(arc.file): \(error)")
                }
            }
        }
        try collect(root, offset: 0, scale: 1, parentRate: nil, parents: [])
        stacks[root] = stack
        return stack
    }

    /// List edits are applied weak to strong. An explicit list (including
    /// None) replaces weaker arcs, unlike prepend/append.
    private func arcs(_ key: String, _ specs: [Spec]) -> [(USDArc, Spec)] {
        var list: [(USDArc, Spec)] = []
        for spec in specs.reversed() {
            for edit in spec.prim.arcs[key] ?? [] {
                let items = edit.arcs.map { ($0, spec) }
                if edit.operation == "explicit" { list = items; continue }
                if edit.operation == "reorder" {
                    let ordered = items.compactMap { item in list.first { $0.0 == item.0 } }
                    list.removeAll { edit.arcs.contains($0.0) }
                    list.insert(contentsOf: ordered, at: 0)
                    continue
                }
                list.removeAll { edit.arcs.contains($0.0) }
                switch edit.operation {
                case "delete": break
                case "prepend": list.insert(contentsOf: items, at: 0)
                default: list += items
                }
            }
        }
        return list
    }

    /// Resolve references and payloads at the destination, so an over on a
    /// nested child can select a variant defined inside the referenced layer.
    private func expand(_ local: [Spec], at path: String, ancestors: Set<String>,
                        selections: [String: String], depth: Int) throws -> [Spec] {
        guard depth < 64 else { throw USDError("\(path): composition deeper than 64 arcs") }
        remaining -= local.count
        guard remaining >= 0 else { throw USDError("\(path): USD composition exceeds one million prim opinions") }
        var specs = local
        let selected = variantSelections(local, inherited: selections)
        for (set, selection) in selected.sorted(by: { $0.key < $1.key }) {
            let opinions = local.compactMap { s in s.prim.variants[set]?[selection].map { s.at($0) } }
            if !opinions.isEmpty {
                specs += try expand(opinions, at: path, ancestors: ancestors, selections: selected, depth: depth + 1)
            }
        }
        for key in ["references", "payload"] {
            for (arc, spec) in arcs(key, local) {
                guard let file = arc.file.isEmpty ? spec.stack : USDAssets.resolve(arc.file, from: spec.file) else {
                    result.warnings.append("\(path): invalid \(key) path \(arc.file) in \(spec.file)")
                    continue
                }
                let stack: Stack
                do { stack = try self.stack(file) }
                catch {
                    if error is ConversionFailure { throw error }
                    result.warnings.append("\(path): \(key) \(file): \(error)")
                    continue
                }
                var target = arc.target
                if target.isEmpty, let name = stack.metadata["defaultPrim"]?.text {
                    target = name.hasPrefix("/") ? name : "/" + name
                }
                let id = file + "#" + target
                guard !ancestors.contains(id) else {
                    result.warnings.append("\(path): \(key) cycle through \(file)<\(target)> skipped")
                    continue
                }
                let next = ancestors.union([id])
                guard let sources = try opinions(at: target, in: stack, ancestors: next, depth: depth + 1) else {
                    result.warnings.append("\(path): \(key) \(file) has no \(target.isEmpty ? "defaultPrim" : "prim " + target)")
                    continue
                }
                // Arc offsets are in the authoring layer's clock. Only the
                // referenced codes (including its sublayer offsets) change rate.
                let factor = arc.scale * spec.rate / stack.rate
                let mounted = sources.map { source in
                    var s = source
                    s.original = source.prim.path
                    s.mounted = path
                    s.offset = spec.offset + (arc.offset + source.offset * factor) * spec.scale
                    s.scale *= factor * spec.scale
                    return s
                }
                specs += try expand(mounted, at: path, ancestors: next, selections: selected, depth: depth + 1)
            }
        }
        return specs
    }

    /// A shell may only author a reference and an over. Its named child
    /// then lives in the referenced layer, outside the shell's raw index.
    private func opinions(at target: String, in stack: Stack, ancestors: Set<String>, depth: Int) throws -> [Spec]? {
        let direct = stack.index[target]
        if direct?.contains(where: { $0.prim.specifier == "def" }) == true { return direct }
        let parts = target.split(separator: "/")
        guard parts.count > 1, let root = parts.first else { return direct }
        var path = "/" + String(root)
        guard var specs = stack.index[path] else { return nil }
        for child in parts.dropFirst() {
            let parents = try expand(specs, at: path, ancestors: ancestors, selections: [:], depth: depth)
            guard parents.compactMap({ $0.prim.metadata["active"]?.number }).first != 0 else { return nil }
            specs = parents.compactMap { s in s.prim.children.first { $0.name == child }.map { s.at($0) } }
            if specs.isEmpty { return nil }
            path += "/" + String(child)
        }
        return specs
    }

    private func variantSelections(_ specs: [Spec], inherited: [String: String] = [:]) -> [String: String] {
        var selected = inherited
        for spec in specs {
            if case .dictionary(let choices) = spec.prim.metadata["variants"] {
                for (key, value) in choices where selected[key] == nil { selected[key] = value.text }
            }
        }
        return selected
    }

    private func compose(_ name: String, _ local: [Spec], parent: USDPrim?, ancestors: Set<String>, depth: Int) throws -> USDPrim? {
        let path = (parent?.path ?? "") + "/" + name
        guard depth < 128 else { throw USDError("\(path): composed hierarchy deeper than 128 levels") }
        var active = ancestors
        for spec in local { active.insert(spec.stack + "#" + spec.prim.path) }
        let specs = try expand(local, at: path, ancestors: active, selections: [:], depth: 0)
        for (set, value) in variantSelections(specs).sorted(by: { $0.key < $1.key }) where !value.isEmpty {
            if !specs.contains(where: { $0.prim.variants[set]?[value] != nil }) {
                result.warnings.append("\(path): variant \(set)=\(value) was not found")
            }
        }
        let type = specs.first { !$0.prim.type.isEmpty }?.prim.type ?? ""
        let prim = USDPrim(specifier: specs.contains { $0.prim.specifier == "def" } ? "def" : "over",
                           type: type, name: name, path: path)
        prim.parent = parent
        var children: [String: [Spec]] = [:], order: [String] = []
        for spec in specs {
            let p = spec.prim
            active.insert(spec.stack + "#" + p.path)
            prim.metadata.merge(p.metadata) { strong, _ in strong }
            for (key, targets) in p.relationships where prim.relationships[key] == nil {
                prim.relationships[key] = targets.map(spec.map)
            }
            for (key, attribute) in p.attributes {
                var a = spec.attribute(attribute)
                guard a.samples.allSatisfy({ $0.time.isFinite }) else {
                    throw USDError("\(path).\(key): layer time mapping produced a non-finite code in \(spec.file)")
                }
                if var strong = prim.attributes[key] {
                    if strong.value == nil, strong.samples.isEmpty {
                        strong.value = a.value
                        strong.samples = a.samples
                    }
                    if strong.connections.isEmpty { strong.connections = a.connections }
                    strong.metadata.merge(a.metadata) { old, _ in old }
                    a = strong
                }
                prim.attributes[key] = a
            }
            for child in p.children {
                if children[child.name] == nil { order.append(child.name) }
                children[child.name, default: []].append(spec.at(child))
            }
        }
        guard prim.metadata["active"]?.number != 0 else { return nil }
        result.index[path] = prim
        for childName in order {
            guard let opinions = children[childName] else { continue }
            if let child = try compose(childName, opinions, parent: prim, ancestors: active, depth: depth + 1) {
                prim.children.append(child)
            }
        }
        return prim
    }
}
