# Rigid-body state: orientation, kept loads and the solver benchmark

Three things changed under the rigid-body solver. Entities can hold their orientation as a quaternion, so a tumbling body is no longer rounded through three Float angles sixty times a second. The solver keeps the load on every touching point and every joint from one solve to the next and starts from it. A fixed set of workloads measures the result. Scenes written before any of this load unchanged and save without new keys until they use the new state.

## Orientation

`Entity.orientation` is an optional unit quaternion, saved as `[x, y, z, w]` in doubles. `yaw`, `pitch` and `roll` remain and still mean R = Ry(−yaw) · Rx(pitch) · Rz(roll), with yaw turning about −Y as `spin` does.

- An entity authored in angles has no `orientation`, and its JSON is byte-identical to what earlier builds wrote.
- Setting `orientation` rewrites the three angles as the nearest Float decomposition, so renderers, garments and every other reader of the angles keep working.
- Setting any angle to a different value clears `orientation`. The angles are then authoritative again.
- `Entity.rotation` reads whichever is stored and always returns a quaternion. Assigning it stores one.
- A dynamic body that rotates in a tick writes its quaternion back. A body that never turns keeps its angles and its file format.
- Parent and child compose as quaternions when either has one. Two angle-only entities take the earlier matrix path and produce the same Floats as before.

`Quaternion` is public: `identity`, `init(axis:angle:)`, `init(rotationVector:)`, `init(pitch:yaw:roll:)`, `*`, `conjugate`, `rotate(_:)`, `turned(by:)`, `rotationVector`, `slerp(to:_:)`, `normalized`, `axes` and `euler`. `slerp` takes the short arc. `isValid` accepts lengths within 1e-6 of one; a scene with any other value is rejected on load.

Over the agent interface, `put` accepts `"orientation":[x,y,z,w]` and normalizes it, or `null` to return to angles. The squared length must lie between 1e-6 and 1e6. Giving it together with `yaw`, `pitch` or `roll` is an error. `world` always reports `orientation`, derived from the angles when none is stored.

```sh
m="$PWD/.build/release/meridian"
"$m" call put '{"name":"arm","position":[0,2,0],"orientation":[0.7071,0,0,0.7071]}'
"$m" call world '{"name":"arm"}'
```

## What the solver keeps

Each `Game` owns one `PhysicsWorld` for as long as its scene lives. Pose and velocity are still read from the entities at the start of every tick, because the entity table is what tools edit and what a save records. What persists is everything the solver accumulates.

**Handles.** Slot 0 is the terrain. Every other collider takes the next slots in sorted-ID order, one per rigid shape; a fractured wall takes one slot per collision run. The numbering depends only on which colliders exist, so a world that kept running and one rebuilt from a save agree on it. It changes only when a collider is added, removed or re-fractured, and the kept loads are then carried across by name.

**Manifolds.** Loads are cached per ordered pair of shape slots, and within a pair per `ContactFeature`, an opaque 64-bit name for the two geometric features that met. The cache never interprets it. Box faces name the reference face, the incident face and, for each corner of the clipped polygon, the two edges that cross there. Edge pairs name both edges. Terrain names the sample. Spheres have one point. The low 32 bits belong to the feature pair and the high 32 bits name a sub-shape: the triangle of a mesh and the part of a decomposed collider. Capsules, cylinders, hulls and meshes fill the same field; their layout is in [Colliders.md](Colliders.md).

**Loads, not impulses.** A point stores newtons along the normal, friction in newtons and rolling resistance in N·m in world axes; that one moment now also carries the part about the normal, which is friction against spin. A joint stores newtons per row. A tick is split into four substeps and each substep into as many as sixteen slices at times of impact, so slices differ in length. A force resumes correctly into a slice of any length. The solver applies force × duration before its first iteration and iterates from there.

**When a load is updated.** A slice of at least a quarter substep replaces the estimate when the point closes no faster than its own driven support speed (`steady`), or — with `PhysicsChange.carried` — when it was already touching at the start of the slice (using each body's own inward normal drive so equal-gravity dynamic pairs keep their floor-like clearance), closes slower than the blow threshold (0.5 m/s), and still leaves closing speed past `slop / Game.timeStep` (`slop / duration` on a flat face patch carrying a centroid `meanSupport` row across 3+ corners, clamped below by `slop / Game.timeStep`, so redundant corners on a rocking stack do not ratchet) after the velocity solve (excluding islands whose springs or motors stayed contested and ran `IslandSolver.settle`, whose transient slice impulses stay on `steady`). A faster blow, a gap-crossing landing, a converged approach above `supportSpeed`, or a slice cut short by an impact may lower the estimate but never raise it. Only the same pair of features resumes; a renamed point starts from zero. A pair that stops touching is dropped. A sleeping island is not solved, so it keeps the loads it fell asleep with, and wakes already bearing its weight.

**Determinism.** A wake that replays the tick first restores the loads the tick began with. A tick in which nothing moved leaves the loads as they were, so a reloaded copy, which steps once more than the original, repeats that tick exactly.

## Saved state

A save gains one optional key, `physicsCache`, only when there is something to resume.

```json
"physicsCache": {
  "manifolds": [
    { "a": "crate", "b": "", "points": [ { "feature": 4, "normal": 12.26 } ] },
    { "a": "crate", "b": "wall", "partB": 2,
      "points": [ { "feature": 2305, "normal": 4.9, "friction": [0.3, 0, 0] } ] }
  ],
  "joints": { "rope": [-58.8] }
}
```

Shapes are named by entity. `partA` and `partB` give the run of a fractured wall and are omitted for the first. The empty name is terrain. Manifolds are written in handle order and never in hash order. A file without the key loads and starts cold, as every file did before. `fork()` carries the same state without encoding it.

`joints` holds distance joints, six-axis joints and couplings alike, by name. A six-axis joint keeps one load per row its definition can emit, at most sixteen: locked and limited axes first, linear before angular, then motors and springs, then the orientation drive. The order depends on the definition alone and never on the pose, so a load always returns to its own row; an array of another length is ignored and the joint starts cold. A coupling keeps its load and the slip it has accumulated. A scene with six-axis joints also gains `bodyJoints` and `couplings`, and one with ragdolls gains `ragdolls`; [Joints](Joints.md) and [Ragdolls](Ragdolls.md) describe them. None of the three keys is written by a scene that does not use the feature.

Loading validates before replacing anything: every named shape must be a collider, a part needs a fractured entity, a manifold has 1 to 64 points, loads are finite and at most 1e18, normal loads are not negative, joints must exist and have 1 to 16 rows. A file that fails leaves the live scene untouched. Points for a pair that no longer touches are harmless and are discarded at the first tick.

## Edits between ticks

Edits cannot know handles, so they name what they invalidate and the world applies it at the next tick or the next save, whichever comes first.

| Edit | Forgotten |
| --- | --- |
| Position, scale, rotation, parent, `solid`, body other than velocity, wall thickness, fracture or physical material of an entity | Every manifold and joint row touching that entity or anything parented under it |
| Linear or angular velocity only | Nothing |
| Removing an entity | Its manifolds and joints |
| A physical material redefined | Every entity bound to it |
| `setJoint`, including replacement and removal | That joint's rows |
| `setBodyJoint` that changes the bodies, a frame, or which rows the joint has: an axis locked, limited or freed, a motor, spring, friction or drive added or removed | That joint's rows |
| `setBodyJoint` that changes only values: a motor's speed, a spring's target or stiffness, a limit's range, a breaking load | Nothing |
| `setCoupling` | That coupling's rows |
| World physics settings | Everything |
| Adding a collider | Nothing; handles are renumbered and loads carried by name |

Agent operations, Studio, missions and fracture all reach the scene through `upsert`, `remove` and `setJoint`, which is where these hooks live.

## Benchmark

`PhysicsBenchmark` builds sixteen scenes from integers and a fixed seed and steps them through the ordinary `Game.step`. Everything it reports except wall time is identical on every run.

| Scene | Contents |
| --- | --- |
| `stack` | Ten 1 m, 1 kg boxes, each released two centimetres above the one below |
| `pyramid` | Five levels, 55 boxes, each resting on four |
| `chain` | Twenty 1 kg links on rigid 0.5 m rods, released horizontal from a fixed point |
| `pile` | 200 boxes and spheres of 0.6 to 1 m and 400 kg/m³, dropped in eight layers onto generated terrain inside a walled pen nine metres square |
| `shapes` | The pile's pen and terrain with 200 boxes, spheres, capsules, cylinders and twelve-cornered hulls in equal numbers |
| `landscape` | The same 200 mixed bodies dropped into a 24 m dish of 4,608 triangles, a kinematic mesh collider, inside the pen walls |
| `scatter` | 2,500 mixed bodies at three-metre pitch over a 150 m mesh floor of 20,000 triangles, released a few centimetres up, among 625 fixed posts |
| `bridge` | Thirty 4 kg planks hinged end to end between two fixed pins in a shallow arc, with six 40 kg crates dropped along it |
| `ragdolls` | Eight limp figures of eleven bodies each, on cone-twist and hinge joints with limits and friction, dropped in a heap onto a floor |
| `cart` | A 300 kg chassis on four sprung 20 kg wheels, driven by its rear axle across generated terrain with the front wheels held turned |
| `piles`, `mound`, `field`, `crowd` | A hundred separate walls, one large heap, 1,600 crates with a ball rolled through them, and 32 figures apart: see [Islands.md](Islands.md) |
| `mill`, `rollers` | Fourteen thin blades that motors swing into posts, and forty round bodies rolling and spinning to rest on cloths and ramps: see [Settling.md](Settling.md) |
| `sprung`, `loaded` | Thirty-six bodies that springs push at thin plates, posts and rails, and balls and drums of four materials rolling to rest on a rubber mat, some under boards: see [Settling.md](Settling.md) |

```sh
swift build -c release --product meridian
.build/release/meridian call physicsBenchmark '{"start":"both"}'
.build/release/meridian call physicsBenchmark '{"scene":"pile","ticks":1800,"velocityIterations":12,"positionIterations":6}'
```

`start` is `warm`, `cold` or `both`. A cold run solves every slice from zero, which is the solver as it was. `joints` is `block` or `rows`: `rows` solves six-axis joints one row at a time with no inertia floor, the baseline the block solve is measured against. It changes nothing in scenes without six-axis joints. `substeps`, `velocityIterations` and `positionIterations` override the open scene's settings for the run. The open scene is not touched. `without` names corrections to leave out, or `all`: `drives`, `depths`, `spin`, `squeezed`, `stops` and `stalls`, which [Settling.md](Settling.md) describes. With all of them left out every checksum from before them stands. `broadphase` is `automatic`, `sweep` or `tree` and forces how overlapping colliders are found; the three give the same run, checksum included, and differ only in time. `islands` is `split`, `together` or `before`, and `threads` is 1 to 64; [Islands.md](Islands.md) describes both, with the fields `islands`, `largestIsland`, `awakeBodies` and `sleeping`.

| Field | Meaning |
| --- | --- |
| `restTick` | First tick with nothing left to solve, which is when every body that lies still has also fallen asleep; absent if the scene never came to rest |
| `penetration` | Deepest overlap handed to the solver in the last five solved ticks, m. Includes one slice of free fall, about 0.17 mm |
| `drift` | Stack and pyramid: farthest any box ends from its ideal resting place. Chain: largest rod length error at any tick. Pile, shapes, landscape and scatter: farthest any body moved in the final second. Bridge, ragdolls and cart: largest error of any six-axis joint at any tick. m |
| `kineticEnergy`, `energyChange` | Joules of motion left, and the change in kinetic plus gravitational energy over the run |
| `moving` | Bodies still faster than 1 cm/s |
| `rows`, `velocityIterations`, `positionIterations` | Means per solved slice |
| `resumed` | Fraction of rows that started from a kept load |
| `millisecondsPerTick` | Wall time of a whole `Game.step`, averaged over ticks that solved contacts |
| `checksum` | FNV-1a of every final position |

### Measured

These tables record the change they describe, as measured then. Since then a resting body is held where the slice found it, every checksum has moved, jointed bodies sleep and the pile comes to rest; [Islands.md](Islands.md) has the present numbers, and `"islands":"before"` still reproduces the ones below.

Release build, Apple M5 Ultra, 13 December 2026. "Before" is commit `e140d48` with the same benchmark and counters added and nothing else changed. A cold run of the current build reproduces its numbers; on the chain the two agree to the last bit. Time is the best of five runs and covers the whole `Game.step`. The two numbers after each label are velocity and position iterations.

| Scene, ticks | Solver | Rest tick | Penetration, mm | Drift, mm | Kinetic, J | Energy change, J | Moving | Resumed | ms per solved tick |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| stack, 600 | Before, 24/10 | never | 0.58 | 1.99 | 0.00974 | -10.92 | 10 | 0% | 0.319 |
| stack, 600 | After, 24/10 | 38 | 0.44 | 1.31 | 0 | -10.88 | 0 | 80% | 0.318 |
| stack, 600 | After, 20/8 | 38 | 0.55 | 1.89 | 0 | -10.92 | 0 | 75% | 0.263 |
| stack, 600 | After, 16/8 | never | 0.86 | 3.53 | 0.0267 | -11 | 10 | 29% | 0.244 |
| stack, 600 | After, 12/6 | never | 1.38 | 41.71 | 0.0542 | -11.1 | 10 | 25% | 0.204 |
| pyramid, 600 | Before, 24/10 | 11 | 0.23 | 0.08 | 0 | -10.32 | 0 | 0% | 3.634 |
| pyramid, 600 | After, 24/10 | 14 | 0.22 | 0.08 | 0 | -10.32 | 0 | 74% | 3.968 |
| pyramid, 600 | After, 20/8 | 30 | 0.23 | 0.10 | 0 | -10.33 | 0 | 83% | 3.893 |
| pyramid, 600 | After, 16/8 | 30 | 0.23 | 0.10 | 0 | -10.33 | 0 | 78% | 3.394 |
| pyramid, 600 | After, 12/6 | 30 | 0.26 | 0.12 | 0 | -10.33 | 0 | 75% | 2.806 |
| chain, 600 | Before, 24/10 | never | 0.00 | 6.78 | 456 | -567.8 | 20 | 0% | 0.080 |
| chain, 600 | After, 24/10 | never | 0.00 | 1.56 | 585 | -358.5 | 20 | 100% | 0.083 |
| chain, 600 | After, 20/8 | never | 0.00 | 2.13 | 584 | -355.6 | 20 | 100% | 0.074 |
| chain, 600 | After, 16/8 | never | 0.00 | 2.52 | 582 | -355.8 | 20 | 100% | 0.068 |
| chain, 600 | After, 12/6 | never | 0.00 | 3.17 | 577 | -364 | 20 | 100% | 0.060 |
| pile, 1800 | Before, 24/10 | never | 0.83 | 73.73 | 1.99 | -1.645e6 | 12 | 0% | 6.048 |
| pile, 1800 | After, 24/10 | never | 0.60 | 31.33 | 1.4 | -1.648e6 | 6 | 93% | 5.834 |
| pile, 1800 | After, 20/8 | never | 0.58 | 31.87 | 0.056 | -1.646e6 | 1 | 89% | 5.248 |
| pile, 1800 | After, 16/8 | never | 0.48 | 37.80 | 0.101 | -1.65e6 | 5 | 90% | 4.811 |
| pile, 1800 | After, 12/6 | never | 0.41 | 505.01 | 1.34 | -1.639e6 | 7 | 88% | 4.325 |

- **Stack.** Before, ten boxes never came to rest in ten seconds; they kept 0.01 J of jitter and every tick was solved. Now they sleep at tick 38, 1.3 mm from ideal. The run costs 34 solved ticks in place of 597.
- **Pyramid.** Unchanged within noise. It rests in under a quarter second either way. Its time averages only the 9 to 28 ticks of landing, which differ in how many slices they hold, so that column is not comparable between rows.
- **Chain.** The largest rod error falls from 6.8 mm to 1.6 mm, and the energy the solver removes from a swing that should conserve it falls from 568 J to 358 J.
- **Pile.** No clear change in thirty seconds: fewer bodies still creep, 6 against 12, at about the same cost. A jumble of two hundred bodies renames its contact points constantly, which is the limit of feature matching described below.
- **Cost.** Keeping and resuming loads is within a few percent per solved tick: 4% more on twenty joints, 4% less on the pile.

### Six-axis joints

Same build and machine. "Rows" is `"joints":"rows"`; "Block" is the default. Both resume kept loads. A body held by a joint never slept when this was measured, so none of these scenes has a rest tick; the ragdolls now rest at tick 573 and the bridge at 808.

| Scene, ticks | Solver | Rest tick | Penetration, mm | Drift, mm | Kinetic, J | Energy change, J | Moving | Resumed | ms per solved tick |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| bridge, 600 | Rows, 24/10 | never | 0.45 | 6.18 | 0.780 | -1766 | 31 | 99% | 0.730 |
| bridge, 600 | Block, 24/10 | never | 0.37 | 0.03 | 0.0037 | -1734 | 0 | 99% | 0.942 |
| ragdolls, 600 | Rows, 24/10 | never | 0.48 | 2.55 | 0.0549 | -13651 | 12 | 93% | 2.659 |
| ragdolls, 600 | Block, 24/10 | never | 0.69 | 1.20 | 0.0066 | -13633 | 4 | 92% | 3.129 |
| cart, 600 | Rows, 24/10 | never | 0.30 | 0.0008 | 2772 | +10882 | 5 | 99% | 0.113 |
| cart, 600 | Block, 24/10 | never | 0.30 | 0.0008 | 2772 | +10881 | 5 | 99% | 0.122 |

- **Bridge.** Row by row, the hinges of a thirty-plank span under 240 kg of crates open by 6 mm and the deck never stops quivering: 31 bodies still move after ten seconds. Solved as one block they stay within 0.03 mm and the span is still, for 29% more time per tick.
- **Ragdolls.** The largest joint error, which occurs as the heap lands, halves, and the heap is quieter afterwards, for 18% more time. Limits, friction and contacts still iterate row by row, so the gain is smaller than on the bridge.
- **Cart.** No difference. Four short mechanisms with well-matched masses converge either way; the energy gained is the work of the motors.

### Iteration counts

The early exit at 1e-7 almost never fires, with or without resumed loads, so kept loads buy accuracy at the same count, not fewer iterations by themselves. The defaults stay at 24 velocity and 10 position iterations.

The measured headroom is 20 and 8. With those as defaults every existing test and all four replay and verification scripts pass, the stack still sleeps at tick 38, and a solved tick costs 10 to 17% less on the stack, the chain and the pile. At 16 velocity iterations the stack never comes to rest and at 12 it leans by 42 mm (19 mm since bodies are held). Position iterations are less sensitive: the stack rests at tick 38 with as few as 4.

Three things argued against taking the 20/8 step here. `velocityIterations` also limits the liquid coupling passes, which these scenes do not measure. A scene saved with default physics omits the settings and would silently run at the new counts. And the margin to the cliff at 16 is one step. To take it, change the two defaults in `WorldPhysics.init` and the two "default" strings in the `physics` operation.

## For new shapes and joints

- A collider only has to fill `PhysicsHit.feature`. Keep the low 32 bits for the feature pair and put a triangle or hull-face index in the high 32. The value must be the same on the next tick for the same physical point and must not depend on array order, a position or anything else that moves.
- What follows was the advice before the shapes existed; [Colliders.md](Colliders.md) records what was built.
- Capsules: name the end cap or the side, and for a side contact against a face the reference face and which end of the segment. Two points per manifold are enough.
- Convex hulls: the box scheme generalizes. Reference face index, incident face index, and per clipped vertex the two edge indices that cross.
- Triangle meshes: one manifold per shape pair still, with the triangle index in the high bits. Sixty-four points per saved manifold is the validation limit; reduce before that.
- What made a settling heap rename its points without end was creep, not the naming: see [Islands.md](Islands.md). The two attempts below treated the symptom.
- A point is renamed when a corner slides past the edge of the face below, which happens constantly between equal boxes that shift by a hair. The new point starts from zero. Sharing the departed point's load among the arrivals was tried and measured: it launches bodies out of a settling pile. Matching by position within a tolerance, with a local anchor stored per point, was then tried on the mixed-shape scenes and measured: across the tolerances tried the resumed share fell by up to two points in `shapes` and rose by up to three in `landscape`, the bodies still creeping went from 7 to between 7 and 13 in one and from 15 to between 7 and 15 in the other, and no scene came to rest that had not. It was removed. The numbers are in [Colliders.md](Colliders.md).
- Joints: `jointLoads[name]` is an array, one double per row, and the save format and validation allow sixteen. Six-axis joints use it as described under Saved state. A limit row resumes only while the limit is engaged, and a motor row is clamped to the motor's present maximum, as the rope row clamps to tension.
- A new edit path that bypasses `upsert` must call `physicsWorld.forget(_:)` for what it moves, or `forgetAll()`.
- The new shapes went into three new scenes of the same harness, `shapes`, `landscape` and `scatter`, rather than into `pile`, so that the four original scenes keep their checksums as evidence that box and sphere behaviour did not change. Add a further shape to `PhysicsBenchmark.mixed`; those three checksums will change and nothing depends on their values.
