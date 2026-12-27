import Foundation
import Meridian

extension AgentSession {
    func importBVH(_ a: Arguments) throws -> any Encodable {
        let model = try a.string("model")
        guard let target = game.model(model) else { throw Fault("Unknown target model '\(model)'", code: "notFound") }
        guard (a.fields["path"] == nil) != (a.fields["bvh"] == nil) else { throw Fault("Give path or bvh, one of them") }
        let data: Data
        if a.fields["path"] != nil {
            let url = try file(a.string("path"), suffix: ".bvh")
            data = try Data(contentsOf: url, options: .mappedIfSafe)
        } else { data = Data(try a.string("bvh").utf8) }
        let motion = try BVHMotion(data: data)
        let options = try bvhOptions(a)
        if try a.bool("preview", default: false) { return try motion.preview(on: target, options: options) }
        return changed(try game.importBVH(motion, model: model, as: a.string("name"), options: options))
    }

    private func bvhOptions(_ a: Arguments) throws -> BVHOptions {
        func choice<T: RawRepresentable & CaseIterable>(_ key: String, _ fallback: T) throws -> T where T.RawValue == String {
            guard let result = T(rawValue: try a.string(key, default: fallback.rawValue)) else {
                throw Fault("\(key) must be one of " + T.allCases.map(\.rawValue).joined(separator: ", "))
            }
            return result
        }
        var options = BVHOptions()
        options.handedness = try choice("handedness", options.handedness)
        options.up = try choice("up", options.up)
        options.rest = try choice("rest", options.rest)
        options.root = try choice("root", options.root)
        options.metersPerUnit = try a.double("metersPerUnit", default: options.metersPerUnit, in: 1e-8...1e4)
        options.smoothing = try a.double("smoothing", default: 0, in: 0...1)
        options.detectContacts = try a.bool("detectContacts", default: false)
        if let bones = a.fields["bones"] {
            guard case .object(let entries) = bones else { throw Fault("bones must map BVH names to target joint names") }
            for (source, target) in entries {
                guard case .string(let name) = target else { throw Fault("bones.\(source) needs a target joint name") }
                options.bones[source] = name
            }
        }
        if a.fields["ignore"] != nil { options.ignore = Set(try a.strings("ignore")) }
        if a.fields["locks"] != nil {
            for (i, lock) in try a.array("locks").enumerated() {
                let plant: BVHFootLock = try Catalog.decodePose(lock, "bvhLock", at: "locks[\(i)]")
                options.locks.append(plant)
            }
        }
        return options
    }
}
