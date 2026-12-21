import Foundation

/// Corrections to the solver that can each be left out, so that a result
/// from before one of them can be reproduced, and a number that moved can
/// be laid at the right door. Measurement only: a game always runs with all
/// of them, and nothing here is saved.
public enum PhysicsChange: String, CaseIterable, Codable, Sendable {
    /// The position pass turns a body that a motor drives no further than
    /// its own weight carried it in the slice. See `IslandSolver.boundDriven`.
    case drives
    /// No point of a clipped contact patch is deeper than its pair. See
    /// `ConvexContacts.manifold`.
    case depths
    /// Friction about the contact normal, a body at rest held against
    /// starting to roll, and the rolling and spin coefficients of a
    /// physical material. See `TurningResistance`.
    case spin
    /// A body squeezed between two others counts as borne, and may sleep.
    /// See `PhysicsRest.settle`.
    case squeezed
    /// A joint's locks answer each of its stops, motors, springs and
    /// friction at once, so that two of them on one joint agree and a limb
    /// lying on its stop lies still. See `MechanismRows.answer`.
    case stops
    /// A turning pair that closes where it already touches cuts a slice to
    /// nothing once in a substep, and is then left to its rows, so that it
    /// cannot stop the clock. See `TurningSweep.fraction`.
    case stalls
    /// No point of a contact patch is deeper than its pair by anything at
    /// all, where `depths` left it a millimetre, so that the position pass
    /// cannot part a pair that touches. Only with `depths`. See
    /// `ConvexContacts.manifold`.
    case parted
    /// A body that a spring, a soft stop, a motor of any strength or a gear
    /// pushes against what it touches is stopped there. Such rows are
    /// solved before the contacts and the locks, which settle among
    /// themselves when a push is still contested (`IslandSolver.settle`);
    /// the position pass bounds the body as it does one a motor drives
    /// (`IslandSolver.boundDriven`) and no shift carries a thin body
    /// through a thin one (`PhysicsWorld.sweepShifts`); a spring gives a
    /// slice its share of a substep's push and builds up no more than
    /// eight times what its own bodies need (`JointRow.soften`); and a
    /// pair that closes where it touches is left to its rows over a slice
    /// of a sixty-fourth of a substep, where `stalls` left an eighth.
    case springs
    /// Rolling resistance acts against the travel of the point of contact
    /// and so not against a turn that makes none, a capsule or a cylinder
    /// rolls only about its own axis and not at all on a flat end, and the
    /// patch two bodies meet over grows with the load it bears, by the
    /// Hertz contact of the two materials. Only with `spin`. See `RollingPatch`.
    case rollingLoad
    /// A body whose point of contact travels slower than one substep of its
    /// loads would carry it is starting from rest, and is held against
    /// starting to roll about the axis its loads would roll it on, as it was
    /// before `rollingLoad`. Otherwise the travel that was left, mostly
    /// noise, chose the axis, and a body rocking in a hollow or resting on
    /// a slope or a wall was resisted about the wrong one. Only with
    /// `rollingLoad`. See `TurningResistance.init(travelling:)`.
    case held
    /// A body that touches a triangle mesh at a ridge or a peak no triangle
    /// claims is given that contact. An edge or a corner of a mesh that a
    /// body cannot strike from outside is left to the triangle beside it,
    /// so that a box sliding over a tessellated floor does not trip on its
    /// seams; at a ridge too gentle to count as one, or at a peak, every
    /// triangle about it left it to another, and a ball there fell through
    /// the ground. See `TriangleMesh.unclaimed`.
    case claimed
    /// Two bodies that neither roll, touching at a single point, have
    /// friction against spin there, as a ball has. A box or a hull caught
    /// at a corner had none, and one held between two corners could turn
    /// about the line through them for good. Not against a triangle mesh
    /// but by `meshCorners`. Only with `spin`. See `ContactSurfaces.contact`.
    case corners
    /// A body whose contacts together carry its weight, friction included,
    /// is borne, though none of them is from below and their pushes do not
    /// cancel closely enough to count as a squeeze. A ball held between two
    /// bodies by friction alone, on normals all but level, kept its heap
    /// awake however still it stood. See `PhysicsRest.settle`.
    case wedged
    /// A corner resists spin only with what its friction against sliding
    /// leaves: one patch has one budget of friction, and a corner sliding
    /// with the whole of it has none left for spin. Before, a corner that
    /// struck and slid was also stopped turning, by a moment as large as at
    /// rest. Only with `corners`. See `PhysicsConstraint.solve`.
    case shared
    /// A body that touches a triangle mesh at one point has friction
    /// against spin there as `corners` gives it, where it meets the mesh
    /// with a corner or an edge of its own, and not where a face of it
    /// rests on a peak or a ridge of the mesh. Before, no pair with a mesh
    /// had it. Only with `corners`. See `ContactSurfaces.contact` and
    /// `RigidBody.flat(along:)`.
    case meshCorners
    /// A sustained contact that was already touching at the start of the slice
    /// (using each body's own inward normal drive so equal-gravity dynamic pairs
    /// keep their floor-like clearance), closes slower than a blow (`0.5 m/s`),
    /// and still leaves closing speed past `slop / Game.timeStep` (or past
    /// `slop / duration` on a flat face patch with a centroid `meanSupport` row,
    /// so redundant face corners cannot ratchet a rocking stack) after the
    /// velocity solve keeps its solved contact load, excluding contested islands
    /// where `IslandSolver.settle` ran. Before, a point loaded by a joint or
    /// another body whose cold-started solve left a tiny residual closing speed
    /// failed the `steady` check on the next substep and dropped its load every
    /// substep while warm-started joints kept pushing into it.
    /// See `PhysicsConstraint.load`.
    case carried
    /// A spring whose `maxForce` is zero (such as `Ragdoll.slack`, kept on limp
    /// ragdoll joints so their load slots stay intact when power returns) cannot
    /// push and is not treated as an active spring by `IslandSolver.hold` or
    /// `PhysicsRest.settle`. Before, `JointRow.spring` cleared `sprung` for
    /// `upper <= 0` while leaving `softness > 0`, and `Joint.gives` checked only
    /// `drive != nil`, so every limp ragdoll skipped the position-pass hold
    /// (falling by `g · dt²` each substep while inheriting uncompensated angular
    /// `mechanism.lead` impulses), tightened its sleep speed limit from `slow`
    /// (`0.04 m/s`) to `steady` (`0.0005 m/s`), and disabled `calming`.
    /// See `Joint.Spring.active`, `IslandSolver.sprung` and `Joint.gives`.
    case slack
    /// `PhysicsRest.settle` measures a round body's turning speed from its true
    /// furthest surface speed about the current angular-velocity axis rather
    /// than its bounding-box half-diagonal (`angular.norm * half.norm`), which
    /// overstates a sphere by √3 and a 2:1 capsule rolling about its own axis
    /// by √6 (2.45×).
    case rolled
    /// `PhysicsRest.settle` refuses to sleep a free body on a sloped contact
    /// whose velocity has accelerated consistently downhill over consecutive
    /// ticks, preventing round (or sliding) bodies from freezing at a shallow
    /// turnaround apex when the slope exceeds what rolling resistance or
    /// friction can hold.
    case downslope
    /// Stabilizes resting flat face patches (3+ corners with a centroid
    /// `meanSupport` row) at low and default substep counts. First, a hovering
    /// row (`depth < 0`, kept inside the clipping `margin` so the patch stays
    /// coherent) that was already touching at the start of the slice and closes
    /// below `blowSpeed` (`mayCarry`) gets the speculative velocity target
    /// `depth / duration` instead of `0` on every `ContactPatch.general` flat
    /// face patch (`a.shape != nil || b.shape != nil`) and on primitive box-box
    /// flat face patches on coarse slices where `clear` saturates (`drive *
    /// drive > 0.005`, i.e. 1 and 2 substeps under standard gravity), so
    /// hovering corners and the centroid cannot catch a tilting face in mid-air
    /// and pry the touching corner off. Second, `ContactPatch.faceContacts`
    /// keeps a primitive box-box pair's prior cached `meanSupport` reference
    /// face when its axis stays within `0.01` cosine of the SAT normal
    /// (matching `PhysicsClip.swift`) and the clipped patch still has at least
    /// three corners plus its centroid row (`>= 4` hits), preventing tiny tilt
    /// changes from swapping A and B as the reference face and dropping the
    /// warm-start cache.
    case stacked
    /// Keeps coupled contacts and rigid joint stops from flipping across zero on
    /// alternate substeps. First, a rigid stop (`JointRow.limit`, including a
    /// swing cone) that is built speculatively (`gap >= 0`) also projects in the
    /// position pass with `correction = low ? -gap : gap` and a unilateral shift
    /// bound, leaving non-crossing shifts alone while preventing a contact shift
    /// from rolling a resting limb past its stop. Second, an awake
    /// dynamic-dynamic box-box or non-mesh convex pair (capsule, cylinder, hull
    /// or compound) that already holds a kept contact load in `manifolds` keeps
    /// a persistence skin of `min(0.0001, 0.5 * margin)` in `BoxTest.overlaps`
    /// and `ContactPatch.general` so a transient position-pass separation
    /// between pinched limbs does not drop the manifold and its warm-start load,
    /// leaving cold pairs, sleeping pairs, triggers, meshes and dynamic-static
    /// pairs unchanged.
    case paired
    /// Partitions awake dynamic bodies into deterministic connected TOI groups
    /// when any body triggers a substep split (`duration < dt`), sub-stepping only
    /// fast groups up to 16 times while calm separated groups advance once across
    /// `dt`. No-split substeps stay on the exact global single-step path, and fast
    /// groups with active 6-axis mechanisms or cross-group rebound escapes fall
    /// back cleanly to the global loop.
    case islandTOI
}

/// Which corrections are in force. All of them, unless a measurement says otherwise.
struct PhysicsChanges: Equatable {
    var drives = true, depths = true, spin = true, squeezed = true, stops = true, stalls = true, parted = true
    var springs = true, rollingLoad = true, held = true, claimed = true, corners = true, wedged = true
    var shared = true, meshCorners = true, carried = true, slack = true, rolled = true, downslope = true, stacked = true, paired = true, islandTOI = true

    init(without left: Set<PhysicsChange> = []) {
        drives = !left.contains(.drives)
        depths = !left.contains(.depths)
        spin = !left.contains(.spin)
        squeezed = !left.contains(.squeezed)
        stops = !left.contains(.stops)
        stalls = !left.contains(.stalls)
        parted = !left.contains(.parted)
        springs = !left.contains(.springs)
        rollingLoad = !left.contains(.rollingLoad)
        held = !left.contains(.held)
        claimed = !left.contains(.claimed)
        corners = !left.contains(.corners)
        wedged = !left.contains(.wedged)
        shared = !left.contains(.shared)
        meshCorners = !left.contains(.meshCorners)
        carried = !left.contains(.carried)
        slack = !left.contains(.slack)
        rolled = !left.contains(.rolled)
        downslope = !left.contains(.downslope)
        stacked = !left.contains(.stacked)
        paired = !left.contains(.paired)
        islandTOI = !left.contains(.islandTOI)
    }
}
