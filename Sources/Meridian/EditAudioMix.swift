import Foundation

/// A second copy of a clip after its fades, gain and balance. Only inputs
/// can send. Buses always feed the master, so a return cannot feed itself.
public struct EditAudioSend: Codable, Equatable, Sendable {
    public var bus: String
    public var gain: Float

    public init(bus: String, gain: Float = 0.25) {
        self.bus = bus
        self.gain = gain
    }
}

/// Stereo-linked peak compressor, with a 5 ms attack and 100 ms release.
public struct EditAudioCompressor: Codable, Equatable, Sendable {
    public var thresholdDB: Float
    public var ratio: Float

    public init(thresholdDB: Float = -18, ratio: Float = 3) {
        self.thresholdDB = thresholdDB
        self.ratio = ratio
    }
}

/// A stereo channel strip. Gain and pan use record ticks. A gain curve
/// multiplies the base fader, a pan curve adds to the stereo balance.
public struct EditAudioBus: Codable, Equatable, Sendable {
    public var name: String
    public var gain: Float?
    public var pan: Float?
    public var gainCurve: Curve?
    public var panCurve: Curve?
    public var mute: Bool?
    public var solo: Bool?
    /// A fully wet delay for a parallel return. One tap, no feedback path.
    public var delayTicks: Int?
    /// Low and high shelving gains in decibels, centred at 200 Hz and 4.5 kHz.
    public var lowDB: Float?
    public var highDB: Float?
    public var compressor: EditAudioCompressor?
    /// Stereo-linked sample peak limit in linear units. Nil bypasses the limiter.
    public var ceiling: Float?

    public init(_ name: String, gain: Float? = nil, pan: Float? = nil,
                gainCurve: Curve? = nil, panCurve: Curve? = nil,
                mute: Bool? = nil, solo: Bool? = nil, lowDB: Float? = nil, highDB: Float? = nil,
                compressor: EditAudioCompressor? = nil, ceiling: Float? = nil, delayTicks: Int? = nil) {
        self.name = name
        self.gain = gain
        self.pan = pan
        self.gainCurve = gainCurve
        self.panCurve = panCurve
        self.mute = mute
        self.solo = solo
        self.delayTicks = delayTicks
        self.lowDB = lowDB
        self.highDB = highDB
        self.compressor = compressor
        self.ceiling = ceiling
    }

    func validate() throws {
        func fail(_ message: String) -> TrackError { TrackError("Audio bus \(name) \(message)") }
        guard EditAudioClip.gainRange.contains(gain ?? 1), (-1...1).contains(pan ?? 0) else {
            throw fail("needs gain in 0...4 and pan in -1...1")
        }
        if let problem = gainCurve?.problem { throw fail("gain curve \(problem)") }
        if let problem = panCurve?.problem { throw fail("pan curve \(problem)") }
        if let delayTicks, !(1...30).contains(delayTicks) { throw fail("delay must be in 1...30 ticks") }
        guard (-18...18).contains(lowDB ?? 0), (-18...18).contains(highDB ?? 0) else {
            throw fail("EQ must be in -18...18 dB")
        }
        if let compressor {
            guard (-60...0).contains(compressor.thresholdDB), (1...20).contains(compressor.ratio) else {
                throw fail("compressor needs a threshold in -60...0 dB and ratio in 1...20")
            }
        }
        if let ceiling, !(0.01...1).contains(ceiling) { throw fail("limiter ceiling must be in 0.01...1") }
    }
}

/// Ordered buses make summation stable. The default bus receives linked
/// footage, sequence audio and any extra clips without an explicit route.
public struct EditAudioMix: Codable, Equatable, Sendable {
    public static let maximumBuses = 16
    public static let masterName = "Master"
    public var buses: [EditAudioBus]
    public var defaultBus: String
    public var master: EditAudioBus

    public init(buses: [EditAudioBus] = [.init("Dialogue"), .init("Music"), .init("Effects")],
                defaultBus: String = "Effects", master: EditAudioBus = .init("Master", ceiling: 0.98)) {
        self.buses = buses
        self.defaultBus = defaultBus
        self.master = master
    }

    func validate(tracks: [EditAudioClip]) throws {
        guard (1...Self.maximumBuses).contains(buses.count) else {
            throw TrackError("An edit mixer needs 1...\(Self.maximumBuses) buses")
        }
        guard master.name == Self.masterName, master.solo != true, master.delayTicks == nil else {
            throw TrackError("The master output must be named Master and cannot be soloed or delayed")
        }
        try master.validate()
        var names: Set<String> = []
        for bus in buses {
            guard !bus.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, bus.name.count <= 64,
                  bus.name != Self.masterName, names.insert(bus.name).inserted else {
                throw TrackError("Use distinct bus names of 1...64 characters, reserving Master for the output")
            }
            try bus.validate()
        }
        guard names.contains(defaultBus) else { throw TrackError("Unknown default bus \(defaultBus)") }
        for track in tracks {
            let bus = track.bus ?? defaultBus
            guard names.contains(bus) else { throw TrackError("\(track.label) uses unknown bus \(bus)") }
            if let send = track.send {
                guard names.contains(send.bus), send.bus != bus, (0...1).contains(send.gain) else {
                    throw TrackError("\(track.label) needs a send to a different bus at gain 0...1")
                }
            }
        }
    }
}

/// Curve.slope builds control points for eased/Bezier extrapolation.
/// Compute those two tangents once outside the inner sample loop.
struct AudioAutomation {
    let curve: Curve?
    let before, after: Double

    init(_ curve: Curve?) {
        self.curve = curve
        before = curve?.before == .linear ? curve?.slope(atEnd: false) ?? 0 : 0
        after = curve?.after == .linear ? curve?.slope(atEnd: true) ?? 0 : 0
    }

    func value(at tick: Double, or fallback: Double) -> Double {
        guard let curve else { return fallback }
        if curve.before == .linear, let first = curve.keys.first, tick < first.tick {
            return first.value + before * (tick - first.tick)
        }
        if curve.after == .linear, let last = curve.keys.last, tick > last.tick {
            return last.value + after * (tick - last.tick)
        }
        return curve.value(at: tick)
    }
}
