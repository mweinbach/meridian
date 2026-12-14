import Foundation

/// What `generateTravel` makes: a rigged character walking, running or
/// trotting along a route, written as the entity's position and rotation
/// tracks plus a pose clip with every footfall planted where it lands.
/// Lengths are meters, angles radians, speeds meters per second and times
/// 60 Hz ticks. Every field is optional; defaults scale with the rig.
public struct TravelRecipe: Codable, Equatable, Sendable {
    /// Which way the body faces while it travels.
    public enum Facing: String, Codable, Sendable, CaseIterable { case path, target, fixed }
    public enum GaitName: String, Codable, Sendable, CaseIterable {
        case auto, walk, jog, run, sneak, trot, pace, canter, gallop, wave, ripple, tripod
    }
    public enum Legs: String, Codable, Sendable, CaseIterable { case auto, biped, quadruped, hexapod }

    // Route.
    /// World points to pass through, starting near the entity.
    public var points: [[Double]]?
    /// catmullRom (default) through the points, or linear.
    public var spline: String?
    /// A goal to reach by the engine's navigation from the entity's position.
    public var to: [Double]?
    public var facing: Facing?
    /// Point to face with `facing: target`, or an entity's position.
    public var lookAt: [Double]?
    public var lookAtEntity: String?
    /// Entity yaw to hold with `facing: fixed`, default the entity's yaw.
    public var yaw: Double?
    /// Added to the travel direction: π walks backward, ±π/2 strafes.
    public var facingOffset: Double?
    /// Largest turn rate of the travel direction, rad/s. Rounds corners.
    public var turnRate: Double?

    // Speed.
    /// Cruise speed, default the starting gait's natural speed.
    public var speed: Double?
    /// [distance along the route, speed] pairs, interpolated linearly.
    public var speeds: [[Double]]?
    public var acceleration, deceleration: Double?
    public var startFromRest, stopAtEnd: Bool?

    // Gait and body.
    public var gait: GaitName?
    public var legs: Legs?
    /// Biped speeds where a walk becomes a jog and a jog a run.
    public var jogAbove, runAbove: Double?
    /// Quadruped speeds where a walk becomes a trot, a canter and a gallop.
    public var trotAbove, canterAbove, gallopAbove: Double?
    /// Hexapod speeds where a wave becomes a ripple and a ripple a tripod.
    public var rippleAbove, tripodAbove: Double?
    public var joints: [String: String]?
    public var forward: [Double]?
    /// Model-space direction the middle joints of the left legs bend toward
    /// (the right legs mirror it), default from each leg's rest pose.
    public var bend: [Double]?
    public var mood: ClipRecipe.Mood?
    public var stepHeight, lean, bank: Double?
    /// Spine flexion and extension in a canter or gallop, radians.
    public var spineFlex: Double?
    /// Feet find the ground under each footfall, default true.
    public var ground: Bool?

    // Variation and style.
    /// 0…1 seeded per-step variation in placement, height and timing.
    public var variation: Double?
    public var seed: UInt64?
    /// 0…1 per leg: a limping leg bears weight for less of the cycle.
    public var limp: [Double]?
    /// 0…1 weight carried in the arms: shorter steps, bent arms, more crouch.
    public var load: Double?
    /// Ticks to settle into the standing pose after the last step, default 24.
    public var settle: Double?
    /// A footstep plan to use instead of planning one (from a previous result).
    public var footsteps: [TravelFootstep]?
    /// A sound asset to cue at every footfall in the sequence.
    public var stepSound: String?

    public init() {}
}

/// One planted footfall. The plan lists every leg's footfalls in time order;
/// the first per leg is where it stands at the start (lift equals land).
public struct TravelFootstep: Codable, Equatable, Sendable {
    public var leg: Int
    public var foot: String?
    /// Tick, from the start of the take, where the foot leaves its previous place.
    public var lift: Double
    /// Tick where it is planted here.
    public var land: Double
    /// The ground point under the ankle (biped) or paw (quadruped).
    public var position: [Double]
    /// Facing of the foot in the entity's yaw convention.
    public var yaw: Double
    public var normal: [Double]?
    /// The collider it stands on, when not the terrain.
    public var support: String?

    public init(leg: Int, foot: String? = nil, lift: Double, land: Double, position: [Double], yaw: Double,
                normal: [Double]? = nil, support: String? = nil) {
        self.leg = leg
        self.foot = foot
        self.lift = lift
        self.land = land
        self.position = position
        self.yaw = yaw
        self.normal = normal
        self.support = support
    }
}

/// A change of gait along the take.
public struct TravelGaitChange: Codable, Equatable, Sendable {
    public var tick: Int
    public var gait: String
    public var speed: Double
}

/// What `generateTravel` wrote and measured as the take plays back.
public struct GeneratedTravel: Codable, Equatable, Sendable {
    public var name: String
    public var duration: Double
    /// Meters the root covered over the ground, and seconds it took.
    public var distance: Double
    public var seconds: Double
    public var joints: Int
    public var keys: Int
    public var legs: [String]
    public var gaits: [TravelGaitChange]
    public var footsteps: [TravelFootstep]
    /// Largest drift of each foot while planted flat, meters.
    public var footSlide: [Double]
    /// Deepest a sole went into the ground at any tick, and the most a
    /// planted sole floated above it, meters.
    public var penetration: Double
    public var float: Double
    public var kneeBackwards: Int
    public var limitViolations: Int
    /// Per leg: knee-frames bent against the leg's own bend, and the deepest
    /// sink and most float of that leg's sole (four and six legs).
    public var legKneeBackwards: [Int]?
    public var legPenetration: [Double]?
    public var legFloat: [Double]?
    /// The fewest feet planted at any tick while the body moves (four and six legs).
    public var fewestPlanted: Int?
    public var end: [Double]
    public var endYaw: Double
    public var tracks: [GeneratedTrack]
    public var roles: [String: String]
}
