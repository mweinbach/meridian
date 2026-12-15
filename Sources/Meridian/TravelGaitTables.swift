import Foundation

/// The four- and six-legged gait rows. Rates and speeds scale like a
/// pendulum of the leg's length (Froude similarity) from a 0.5 m leg.
extension TravelGaits {
    typealias Table = (presets: [TravelGaitState], thresholds: [Double], fixed: Bool)

    /// Leg order: hind left, hind right, front left, front right.
    static func quadruped(_ recipe: TravelRecipe, legLength l: Double) throws -> Table {
        let k = (l / 0.5).squareRoot()
        func q(_ name: String, _ rate: Double, _ speed: Double, _ duty: Double, _ offsets: [Double], bounce: Double,
               height: Double, flex: Double, vault: Double, crouch: Double, tail: Double, fold: Double, rock: Double) -> TravelGaitState {
            var g = TravelGaitState(name: name, rate: rate / k, duty: duty, offsets: offsets, stepHeight: height * l, bounce: bounce * l,
                                    sway: 0.01 * l, twist: 0.04, armSwing: 0, elbow: 0, lean: 0, crouch: crouch * l, heel: 0, toe: 0,
                                    headPitch: 0, vault: vault, spineFlex: recipe.spineFlex ?? flex, natural: speed * k)
            g.tail = tail; g.fold = fold; g.rock = rock
            return Self.mood(g, recipe.mood, legLength: l)
        }
        // Rates are strides per second at a 0.5 m hip height. A 20-25 kg dog
        // walks at 1.4-1.7, trots at 2.0-2.5 and gallops at 2.6-3.2 strides/s
        // (Heglund & Taylor 1988, J. Exp. Biol. 138, give 4.48 M^-0.14 Hz at
        // the trot-gallop transition; frequencies scale as sqrt(g/h) at equal
        // Froude number, Alexander & Jayes 1983). For the 0.58 m-hip hound the
        // leg-length scale k is 0.949, so these table rates give 1.53, 2.20,
        // 2.64 and 3.00 strides/s. Speeds are chosen so stride = speed / rate
        // stays sensible: a trotting dog's stride is 1.2-1.5 hip heights, and
        // the hound's 0.81 m trot stride is 1.39 hip heights. Duties are a
        // little shorter and crouches a little deeper than the old greyhound
        // table so those longer strides stay within reach through lean and
        // spine flex.
        let walk = q("walk", 1.45, 1.05, 0.60, [0, 0.5, 0.25, 0.75], bounce: 0.02, height: 0.16, flex: 0.02, vault: 1,
                     crouch: 0.11, tail: 0, fold: 0.8, rock: 0)
        let trot = q("trot", 2.09, 1.9, 0.42, [0, 0.5, 0.5, 0], bounce: 0.05, height: 0.26, flex: 0.03, vault: -1,
                     crouch: 0.10, tail: 0.15, fold: 1.1, rock: 0)
        let pace = q("pace", 1.9, 1.6, 0.42, [0, 0.5, 0, 0.5], bounce: 0.04, height: 0.22, flex: 0.02, vault: -1,
                     crouch: 0.08, tail: 0.1, fold: 1, rock: 0)
        let canter = q("canter", 2.50, 3.0, 0.36, [0.3, 0, 0.6, 0.3], bounce: 0.07, height: 0.3, flex: 0.14, vault: -1,
                       crouch: 0.1, tail: 0.25, fold: 1.3, rock: 0.09)
        let gallop = q("gallop", 2.85, 5.7, 0.24, [0.1, 0, 0.6, 0.5], bounce: 0.1, height: 0.32, flex: 0.22, vault: -1,
                       crouch: 0.17, tail: 0.35, fold: 1.5, rock: 0.04)
        switch recipe.gait ?? .auto {
        case .auto:
            let k = (l / 0.5).squareRoot()
            // Walk-trot near Fr = 0.5 and canter-gallop near Fr = 2.5 at the
            // hound's 0.58 m hip height (Alexander & Jayes 1983): 0.5 and
            // 2.5 x 9.81 x 0.58 give 1.69 and 3.77 m/s, or 1.78 and 3.98 table
            // speeds. Canter sits between them (Fr 1.15).
            return ([walk, trot, canter, gallop], [recipe.trotAbove ?? 1.78 * k, recipe.canterAbove ?? 2.7 * k, recipe.gallopAbove ?? 3.98 * k], false)
        case .walk: return ([walk], [], true)
        case .trot: return ([trot], [], true)
        case .pace: return ([pace], [], true)
        case .canter: return ([canter], [], true)
        case .gallop: return ([gallop], [], true)
        case .jog, .run, .sneak: throw TrackError("A quadruped walks, trots, paces, canters or gallops")
        case .wave, .ripple, .tripod: throw TrackError("A quadruped walks, trots, paces, canters or gallops; \(recipe.gait!.rawValue) needs six legs")
        }
    }

    /// Leg order: hind left, hind right, middle left, middle right, front left,
    /// front right. A wave lifts one leg at a time, back to front up the left
    /// side and then the right; a ripple runs a wave up each side with the
    /// sides half a cycle apart; a tripod swaps two sets of three.
    static func hexapod(_ recipe: TravelRecipe, legLength l: Double) throws -> Table {
        let k = (l / 0.5).squareRoot()
        func h(_ name: String, _ rate: Double, _ speed: Double, _ duty: Double, _ offsets: [Double], bounce: Double,
               height: Double, roll: Double, yaw: Double) -> TravelGaitState {
            let g = TravelGaitState(name: name, rate: rate / k, duty: duty, offsets: offsets, stepHeight: height * l, bounce: bounce * l,
                                    sway: roll, twist: yaw, armSwing: 0, elbow: 0, lean: 0, crouch: 0, heel: 0, toe: 0,
                                    headPitch: 0, vault: -1, spineFlex: 0, natural: speed * k)
            return Self.mood(g, recipe.mood, legLength: l)
        }
        let wave = h("wave", 0.9, 0.22, 5.0 / 6, [0, 0.5, 5.0 / 6, 1.0 / 3, 2.0 / 3, 1.0 / 6], bounce: 0.004, height: 0.14, roll: 0.012, yaw: 0.01)
        let ripple = h("ripple", 1.3, 0.5, 2.0 / 3, [0, 0.5, 2.0 / 3, 1.0 / 6, 1.0 / 3, 5.0 / 6], bounce: 0.006, height: 0.16, roll: 0.02, yaw: 0.02)
        let tripod = h("tripod", 1.9, 1.0, 0.55, [0, 0.5, 0.5, 0, 0, 0.5], bounce: 0.01, height: 0.18, roll: 0.03, yaw: 0.035)
        switch recipe.gait ?? .auto {
        case .auto: return ([wave, ripple, tripod], [recipe.rippleAbove ?? 0.33 * k, recipe.tripodAbove ?? 0.72 * k], false)
        case .wave: return ([wave], [], true)
        case .ripple: return ([ripple], [], true)
        case .tripod: return ([tripod], [], true)
        default: throw TrackError("A six-legged body walks with wave, ripple or tripod; \(recipe.gait!.rawValue) is for two or four legs")
        }
    }

    /// Mood on four or six legs. Tired: head and tail low, body lower, a
    /// shorter and slower stride. Sad: head lower still, slow. Proud: head and
    /// tail up, higher steps, a little slower. Happy: bouncier and quicker,
    /// tail high.
    static func mood(_ g: TravelGaitState, _ mood: ClipRecipe.Mood?, legLength l: Double) -> TravelGaitState {
        var g = g
        switch mood ?? .neutral {
        case .neutral: break
        case .tired:
            g.rate *= 0.86; g.natural *= 0.78; g.stepHeight *= 0.65; g.bounce *= 0.6; g.headPitch += 0.35; g.crouch += 0.04 * l
            g.tail -= 0.35; g.fold *= 0.7; g.spineFlex *= 0.8
        case .sad:
            g.rate *= 0.9; g.natural *= 0.84; g.stepHeight *= 0.75; g.bounce *= 0.7; g.headPitch += 0.45; g.tail -= 0.5
        case .proud:
            g.rate *= 0.95; g.stepHeight *= 1.3; g.headPitch -= 0.3; g.tail += 0.3; g.crouch -= 0.02 * l; g.fold *= 1.2
        case .happy:
            g.rate *= 1.07; g.natural *= 1.05; g.bounce *= 1.5; g.stepHeight *= 1.2; g.headPitch -= 0.1; g.tail += 0.45
        }
        return g
    }
}
