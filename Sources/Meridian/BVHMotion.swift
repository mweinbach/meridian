import Foundation

/// A BVH take in the file's units and coordinate system. End Sites describe
/// bone lengths only. They have no channels and never appear as mappable joints.
public struct BVHMotion: Sendable {
    public struct Joint: Sendable {
        public let name: String
        public let parent: Int
        public let offset: D3
        public let endSite: D3?
        let channels: [Channel]
    }

    enum Channel: String, Sendable {
        case Xposition, Yposition, Zposition, Xrotation, Yrotation, Zrotation

        var axis: D3 {
            switch self {
            case .Xposition, .Xrotation: return D3(1, 0, 0)
            case .Yposition, .Yrotation: return D3(0, 1, 0)
            case .Zposition, .Zrotation: return D3(0, 0, 1)
            }
        }
    }

    public let joints: [Joint]
    public let frameCount: Int
    public let frameTime: Double
    public var seconds: Double { Double(frameCount - 1) * frameTime }
    /// BVH specifies intervals between samples. Keep the final sample, including
    /// for decimal approximations to 1/30 or 1/60, without adding a spare tick.
    public var ticks: Int { max(1, Int((seconds * 60).rounded())) }
    let width: Int
    let values: [Double]

    public init(data: Data) throws {
        guard data.count <= 64 * 1024 * 1024, let text = String(data: data, encoding: .utf8) else {
            throw TrackError("BVH needs UTF-8 text up to 64 MiB")
        }
        var reader = BVHReader(text: text[...])
        try reader.expect("HIERARCHY")
        try reader.expect("ROOT")
        try reader.joint(parent: -1, depth: 0)
        try reader.expect("MOTION")
        let count = try reader.count(after: "Frames")
        try reader.expect("Frame")
        try reader.label("Time")
        let dt = try reader.number()
        guard dt > 0, dt <= PoseClip.maximumTicks / 60 else { throw TrackError("BVH needs a positive frame time within one hour") }
        guard count > 0, reader.width > 0, count <= 2_000_000 / reader.joints.count,
              Double(count - 1) * dt * 60 <= PoseClip.maximumTicks + 0.0001 else {
            throw TrackError("BVH needs motion channels and 1...2,000,000 joint samples within one hour")
        }
        var samples: [Double] = []
        samples.reserveCapacity(min(data.count / 3, count * reader.width))
        var frame = 0
        while !reader.text.isEmpty {
            let row = reader.text.prefix { !$0.isNewline }
            reader.text = reader.text[row.endIndex...].drop(while: \.isNewline)
            let fields = row.split(maxSplits: reader.width, whereSeparator: \.isWhitespace)
            if fields.isEmpty { continue }
            frame += 1
            guard frame <= count else { throw TrackError("BVH has more than the declared \(count) frames") }
            guard fields.count == reader.width else {
                throw TrackError("BVH frame \(frame) has \(fields.count) values; expected \(reader.width) channels")
            }
            for (i, field) in fields.enumerated() {
                guard let value = Double(field), value.isFinite, abs(value) <= 1e9 else {
                    throw TrackError("BVH frame \(frame), channel \(i + 1) needs a finite number within ±1e9")
                }
                samples.append(value)
            }
        }
        guard frame == count else { throw TrackError("BVH declares \(count) frames but contains \(frame)") }
        joints = reader.joints
        width = reader.width
        frameCount = count
        frameTime = dt
        values = samples
    }
}

private struct BVHReader {
    var text: Substring
    var joints: [BVHMotion.Joint] = []
    var width = 0
    private var names = Set<String>()

    init(text: Substring) {
        self.text = text
        if self.text.first == "\u{FEFF}" { self.text.removeFirst() }
    }

    mutating func token() throws -> String {
        text = text.drop(while: \.isWhitespace)
        guard let first = text.first else { throw TrackError("Unexpected end of BVH hierarchy or motion header") }
        if first == "{" || first == "}" { text.removeFirst(); return String(first) }
        let word = text.prefix { !$0.isWhitespace && $0 != "{" && $0 != "}" }
        text = text[word.endIndex...]
        return String(word)
    }

    mutating func expect(_ label: String) throws {
        let word = try token()
        guard word == label else { throw TrackError("BVH expected \(label), got \(word.prefix(80))") }
    }

    mutating func label(_ key: String) throws {
        text = text.drop(while: \.isWhitespace)
        guard text.hasPrefix(key) else { throw TrackError("BVH expected \(key):") }
        text = text.dropFirst(key.count).drop(while: \.isWhitespace)
        guard text.first == ":" else { throw TrackError("BVH expected \(key):") }
        text.removeFirst()
    }

    mutating func count(after key: String) throws -> Int {
        try label(key)
        guard let n = Int(try token()) else { throw TrackError("BVH expected an integer after \(key)") }
        return n
    }

    mutating func number() throws -> Double {
        guard let n = Double(try token()), n.isFinite, abs(n) <= 1e9 else { throw TrackError("Invalid BVH offset or frame time") }
        return n
    }

    mutating func offset() throws -> D3 {
        try expect("OFFSET")
        return try D3(number(), number(), number())
    }

    mutating func joint(parent: Int, depth: Int) throws {
        guard depth < 128, joints.count < PoseClip.maximumJoints else { throw TrackError("BVH hierarchy is too deep or has too many joints") }
        let name = try token()
        guard name != "{", name != "}", name.count <= 256, names.insert(name).inserted else {
            throw TrackError("Expected a unique BVH joint name up to 256 characters, got \(name.prefix(80))")
        }
        try expect("{")
        let base = try offset()
        try expect("CHANNELS")
        guard let count = Int(try token()), (0...6).contains(count) else { throw TrackError("BVH \(name) needs 0...6 channels") }
        var channels = [BVHMotion.Channel]()
        for _ in 0..<count {
            let word = try token()
            guard let channel = BVHMotion.Channel(rawValue: word), !channels.contains(channel) else {
                throw TrackError("BVH \(name) has an unknown or repeated channel \(word.prefix(80))")
            }
            channels.append(channel)
        }
        width += count
        let index = joints.count
        joints.append(.init(name: name, parent: parent, offset: base, endSite: nil, channels: channels))
        while true {
            switch try token() {
            case "}": return
            case "JOINT": try joint(parent: index, depth: depth + 1)
            case "End":
                try expect("Site")
                try expect("{")
                let end = try offset()
                try expect("}")
                try expect("}")
                joints[index] = .init(name: name, parent: parent, offset: base, endSite: end, channels: channels)
                return
            default: throw TrackError("BVH \(name) expected JOINT, End Site or a closing brace")
            }
        }
    }
}
