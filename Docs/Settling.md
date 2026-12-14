# Driven bodies, friction against turning, and bodies that settle

Seven corrections to the rigid-body solver. Each can be left out for a measurement, so that a number from before it can be had again and a number that moved can be laid at the right door. A game always runs with all of them, and none is saved with a scene.

| `without` | What it leaves out |
| --- | --- |
| `drives` | The bound on how far the position pass turns a body that a motor drives |
| `depths` | No point of a contact patch reported deeper than its pair |
| `spin` | Friction about the contact normal, the hold against starting to roll, and a material's `rolling` and `spin` |
| `squeezed` | Sleep for a body held between two others |
| `stops` | A joint's locks answering its stops, motors, springs and friction at once |
| `stalls` | A turning pair that closes where it touches left to its rows after one slice of no length |
| `parted` | The millimetre by which `depths` still let a point be deeper than its pair, so that the position pass cannot part a pair that touches |

```sh
.build/release/meridian call physicsBenchmark '{"scene":"ragdolls","ticks":600,"without":"spin,stops"}'
.build/release/meridian call physicsBenchmark '{"ticks":120,"without":"all"}'
```

`"without":"all"` gives every checksum the benchmark had before them. In Swift the same switch is `PhysicsBenchmark.run(without:)`, and `PhysicsChangesTests` holds six scenes to both sets of bytes. A fork and a load keep the switches of the game they came from.

## A body a motor drives

A slice is swept with the velocities it begins with. What a motor adds within the slice is not swept, and the position pass then moved the body by what the solve had changed of its velocity, on the grounds that the change answers a load the body was already under. A motor's push is not such an answer. A two-metre blade a centimetre thick on a 400 N·m motor was stopped at a post by the sweep and then turned through it by the position pass: a sixth of a radian in one tick at one substep.

The position pass now turns no point of a driven body further than the body's own weight carried it in the slice, and carries none further than that either (`IslandSolver.boundDriven`, `PhysicsIslandDrive.swift`). A body with no weight is given nothing. What the motor added stays in the velocity, where the next slice sweeps it. Every body of a mechanism that holds a motor is bounded, since a lock passes the push on to whatever is fixed to the arm. A mechanism without a motor is left alone, which is every joint of a ragdoll or a bridge, and a scene without a motor pays one check per mechanism per slice.

Blades that pass the post, of seven angles, debug build, `DrivenSweepTests`:

| Rig | Substeps | Before | Now |
| --- | ---: | ---: | ---: |
| Blade on the motor's hinge | 1 | 6 | 0 |
| | 2 | 3 | 0 |
| | 4 and 8 | 0 | 0 |
| Blade fixed to a hub the motor turns | 1 | 3 | 0 |
| | 2 | 4 | 0 |
| Weightless blade on the hinge | 1 | 0 | 0 |
| `mill`: fourteen such blades arriving together | 1 | 14 of 14 | 0 |
| | 2 | 7 of 14 | 0 |

**Kinematic and keyed bodies were already swept.** A kinematic blade given a spin is followed by the turning sweep with the motion prescribed for it, and strikes a thin free post in its path; `testAKinematicSpinningBladeStrikesAThinFreePost` passed on the old code as it does now. Nothing was changed for them.

`bodyReport` returns `driven: true` for a body of such a mechanism.

## No point of a patch deeper than its pair

A clipped contact patch measured each point along the contact axis to the plane of the reference face. Where that face leant away from the axis the distance grew without limit: a corner 20 cm under the plane of a cap that leant 80° was reported a metre deep, and the position pass threw the pair apart. Moving a pair apart by its own depth along the axis separates it, so no point can need more, and `depths` reports none deeper than the pair plus a millimetre (`ConvexContacts`, `PhysicsClip.swift`). `parted`, below, takes the millimetre away.

| Deepest point handed to the solver in 600 ticks | Before | With `depths` |
| --- | ---: | ---: |
| shapes | 1.017 m | 0.070 m |
| mound | 0.112 m | 0.063 m |

## Friction against spin and rolling

Two bodies meet over a small patch and not at a point. That gives two moments, each bounded by the normal load times a lever arm (`TurningResistance`, `PhysicsTurningResistance.swift`):

- **Rolling.** The patch deforms and its centre of pressure shifts ahead of the roll. The arm is `rolling` times the radius the pair rolls on. This existed, but only once a body was rolling: a body at rest had no spin to take an axis from and no row, so on a slope it was set rolling for a slice before anything resisted, and never stood still. A body at rest is now held about the axis its loads are about to roll it on.
- **Spin.** Sliding friction spread over the patch resists a turn about the contact normal. The arm is `spin` times the same radius. Nothing resisted this before, and a ball spun in place for ever.

Both are implicit angular impulses: they stop a turn and cannot reverse one. Only a ball, a capsule and a cylinder have a rolling radius; a box gets neither.

**Coefficients.** A physical material may set `rolling` and `spin`, each from 0 to 1 and saved only when set. Of two materials the larger decides, and neither moment can exceed what sliding friction gives at the full radius. Where no material sets one it is derived from the pair:

```
slope    = min(0.25, sqrt(relief / radius))      half-width of the patch over the radius
rolling  = slope · lossFactor
spin     = slope · friction · 2/3
```

For a ball, with `g` the gravity it feels and `R` its radius:

```
stops rolling from v in     7 v² / (10 · rolling · g)
stands on a slope when      tan(slope) < rolling
loses spin at               2.5 · spin · g / R   rad/s²
```

```jsonl
{"op":"physicalMaterial","name":"Felt","base":"stone","rolling":0.05,"spin":0.03}
{"op":"put","name":"Table","position":[0,-0.5,0],"scale":[60,1,10],"solid":true,"physicalMaterial":"Felt"}
{"op":"put","name":"Ball","mesh":"sphere","position":[0,0.25,0],"scale":[0.5,0.5,0.5],"body":"dynamic","collider":"sphere","mass":20,"velocity":[2,0,0],"angularVelocity":[0,0,-8]}
{"op":"step","ticks":600}
{"op":"bodyReport","name":"Ball"}
```

The ball stops 5.7 m on. `bodyReport` returns `turning`, one entry for each collider a round body touched in the latest tick: `on`, the `radius` the pair rolls on, and the `rolling` and `spin` in force for it, set or derived. `"spin":null` clears a coefficient.

**The defaults, and why.**

- *Rolling is left derived.* For stone on stone and a quarter-metre ball it is about 0.001, so a ball let go on a floor still rolls a long way, as it did. A larger default would be a guess about what the floor is made of, and would slow every wheel and every ball in every existing scene. A scene that wants a ball to stop sets `rolling`.
- *Spin friction is new and is on*, at the derived value, about 0.02 for the same pair. This changes existing scenes: a ball left spinning on the spot stops within a few seconds where it never did. It is taken as a correction, since no surface with friction lets a ball spin for ever.
- *The hold against starting to roll is on.* It changes nothing for a body that was already rolling, and lets a round body stand on a slope shallower than its rolling coefficient, about a twentieth of a degree for stone.

Measured, debug build, `TurningFrictionTests`:

| | Before | Now |
| --- | --- | --- |
| Ball, radius 0.25 m, rolling at 2 m/s on `rolling` 0.02 | Still at 1.41 m/s after 60 s | Stops at 14.266 m; the formula gives 14.271 |
| The same on `rolling` 0.05 | | Stops at 5.704 m; 5.708 |
| Ball spinning in place at 10 rad/s, no coefficient set | 10 rad/s after 60 s | Still in 304 ticks |
| The same on `spin` 0.01 and 0.05 | | Still in 612 and 123 ticks |
| Ball on a slope, `rolling` 0.05, tangent 0.03 and 0.045 | Rolls | Stands |
| The same, tangent 0.055 and 0.08 | Rolls | Rolls |

## A body held between two others

A body counted as borne only by a contact from below or by a joint. A ball wedged between two walls that lean five degrees has no contact whose normal points up enough to count, and never slept. A body whose contacts press it from opposite sides is now borne as well: the sum of its contact impulses, each along its normal, is under a quarter of the sum of their sizes (`PhysicsRest.settle`). A ball falling between two walls it only brushes is not put to sleep; `SqueezedSleepTests`.

## A joint's locks answer its other rows at once

A limb lying on a rigid hinge stop did not come to rest. The cause was in the row solve. A stop, a motor, a spring or joint friction is stepped by its response with the joint's own locks holding, which for a forearm is about a quarter of its free response. The locks themselves were restored only by the block solve at the end of the iteration. Between the two, a stop and the friction on the same hinge, or the three friction rows of a shoulder, each saw what the other had just done four times too large, and the iteration did not converge: row errors of 0.02 to 0.3 m/s through all twenty-four iterations on a heap that lay still.

After each such row's step the locks of its own joint now answer at once, by coefficients kept with the row (`MechanismRows.answer`, `JointIslandSolve.swift`), in the velocity pass and the position pass. No sleep threshold was changed.

A figure hung by one forearm and flung at 4 m/s loads its elbow stop to 600–750 N·m. The elbow passes its stop by at most 0.009 rad and the shoulder its cone by 0.016 rad, the same before and after; `JointStopRestTests`.

## Two turning bodies that meet

A turning pair that closes where it already touches cuts the slice to nothing, so that the solver stops the approach before either body moves. It went on cutting every slice after that for as long as the pair still closed at its deepest point, and the rows at another point of the same overlap do not prevent that. With friction against spin in force, three pairs of limbs in the heap of eight figures did so from tick 44 to tick 69: sixty-four slices a tick in which nothing moved, the scene hung in the air, and a tick cost two and a half times as much.

A pair now has one such slice in a substep. After it the pair is the solver's, as a pair that touches without closing is, and the slice is kept short enough that nothing comes further than the thinnest half-width before the pair is looked at again (`TurningSweep.fraction`). The deepest overlap in the heap while it falls, sampled every ten ticks, is 15 mm with the rule and 23 mm on the old code. `SweepStallTests` holds the heap to fewer than six slices a tick.

## A pair that touches is not parted

The heap of eight capsule-limbed figures did not fall asleep at the default four substeps: at 3,000 ticks 33 of its 88 bodies were asleep. One body kept its island awake, the left shin of one figure, which lay across the edge of another figure's torso and hung past it, held otherwise only by its knee. Slice by slice, at tick 1440:

1. The shin overlaps the torso by 0.245 mm. Its contact is one point, and the contact axis leans from the normal of the torso's face, because the shin meets the edge of the box and not the face. The point's depth was measured along that axis to the plane of the face, which gives the pair's depth over the square of the cosine of the lean: 0.313 mm.
2. The position pass takes out 0.85 of a point's depth less a slop of 0.01 mm, here 0.258 mm, which is more than the pair overlaps. The two are left 0.014 mm apart.
3. A contact is made only for a pair that overlaps or is within 0.4 µm of it, so the next slice has none. The shin falls for that slice on its knee alone, ends it at 0.024 m/s and is 0.118 mm into the torso again.
4. The slice after finds it overlapping, by now 0.244 mm, and coming down at 0.059 m/s. A pair that was not in contact in the slice before is solved as a blow, with nothing kept from before. It is stopped dead, measured too deep and parted again.

The contact is there every other substep, 200 times in 100 ticks. With an even number of substeps a tick always ends on the same half of the cycle, the falling one, and the velocity at the end of one tick differs from the last by about 1 mm/s, where a jointed body must hold within 0.5 mm/s to count as still. The shin creeps 0.035 mm a tick and its island never sleeps. The cycle keeps itself going only while 0.85 of the over-measured depth exceeds the overlap, which at this lean is an overlap of more than a tenth of a millimetre. How deep the shin strikes depends on how far it falls in one slice, so on the substep count.

Each point is now held to exactly its pair's depth (`ConvexContacts.manifold`, `PhysicsClip.swift`). The position pass then takes out at most 85% of an overlap, and a pair that touches still touches in the next slice. No sleep threshold was changed. `parted` acts only with `depths`: with `depths` left out a point is unbounded, as it was before either. The over-measure is older than all seven corrections; with all of them left out the heap falls another way and sleeps at tick 1764.

`ContactPartingTests`, debug build:

| | Without `parted` | Now |
| --- | --- | --- |
| Capsule over the edge of a box, leaning 0.5 rad and 0.300 mm into it: depth of its point | 0.390 mm | 0.300 mm |
| Capsule lying flat on the face, 0.2 mm in: depth of its two points | 0.200 mm | 0.200 mm |
| Stick hinged at its upper end and lying over the edge of a block at 0.7 rad | Awake after 240 ticks, and more than 1 mm further on in the last 120 | Asleep within 120 ticks |
| Heap of eight capsule-limbed figures, four substeps | Not asleep at 1,500 ticks, 33 of 88 | Asleep at tick 255 |

| Rest tick of the heap of figures, by substeps | 2 | 3 | 4 | 6 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Capsule limbs, without `parted` | 370 | 351 | never by 3,000 | 244 | 152 |
| Capsule limbs, now | 154 | 205 | 255 | 166 | 175 |
| Box limbs, either way, the same bytes | 241 | 140 | 169 | 188 | 175 |

## Benchmark

Two scenes were added to `physicsBenchmark`:

- `mill`: fourteen blades, 2 m by 1 cm, on 400 N·m motors asking 60 rad/s, seven on the motor's hinge and seven fixed to a hub, each with a 2 cm post in its path at the same angle. It sleeps once every blade has stopped at its post. Hardest at one substep.
- `rollers`: thirty-two balls, capsules and cylinders sent rolling at 1 to 3 m/s or spinning in place on cloths with `rolling` 0.05 and 0.02, and eight balls on two ramps of tangent 0.03 and 0.08 over the 0.05 cloth.

Release build, Apple M5 Ultra, 14 December 2026, default solver settings, one thread. Before is the commit the first six corrections started from, and now is with all seven. Times are the least of three runs on a shared machine and vary by about 5%; everything else is the same on every run. The five rows `parted` moved were timed again with it on a busier day, so their times are not to be read against the others: Cost, below, has them back to back.

| Scene, 600 ticks | Rest tick | Asleep at 600 | Penetration, mm | ms per solved tick | Checksum now | Moved by |
| --- | --- | --- | --- | --- | --- | --- |
| stack | 38 | 10 | 0.29 | 0.32 → 0.33 | `e36f61f9d8f06b54` | nothing |
| pyramid | 29 | 55 | 0.21 | 3.60 → 3.78 | `aa8392a7a400b024` | nothing |
| chain | never | 0 | 0.00 | 0.09 → 0.09 | `4846c6b51e81db60` | nothing |
| pile | never → 472 | 0 → 200 | 0.21 | 5.13 → 5.26 | `1e1c9fda766145b4` | spin |
| shapes | never | 9 → 6 | 0.70 → 0.22 | 8.00 → 8.67 | `a26ff2c5d47acca8` | depths, spin, stalls, parted |
| landscape | never → 534 | 197 → 200 | 0.32 → 0.21 | 8.89 → 15.18 | `59f8bd742b53f08b` | depths, spin, parted |
| scatter | 31 | 2,500 | 0.21 | 61.4 → 65.7 | `9873b29bfbbef7be` | spin, parted |
| bridge | never | 0 | 0.34 → 0.02 | 0.89 → 0.89 | `469ffdc76e56ae44` | stalls |
| ragdolls | 255 → 169 | 88 | 0.21 | 2.92 → 2.97 | `d2719d6bdba58afc` | spin, stops, stalls |
| cart | never | 0 | 0.30 | 0.13 → 0.15 | `3b85aea29f354dfb` | spin, stops |
| piles | 28 | 600 | 0.21 | 14.8 → 15.5 | `a59047a2b1e5b51c` | nothing |
| mound | never → 525 | 5 → 392 | 0.81 → 0.21 | 18.0 → 12.8 | `3303bbf9cccd0340` | depths, spin, stalls, parted |
| field | never | 1,598 → 1,596 | 0.21 | 2.93 → 3.04 | `2324a3f74f6ff2f4` | spin |
| crowd | 94 → 97 | 352 | 0.21 | 8.47 → 9.00 | `e14b6989ed3f8418` | spin, stops |
| mill | 29 | 21 | 0.01 | 0.45 | `1bfb24865e9a09a0` | new |
| rollers | never | 22 of 40 | 0.21 | 0.33 | `ad906e7ff4ddcab0` | new; spin, parted |

A value that did not change is given once. "Moved by" names the corrections that, left out one at a time, each change the scene's checksum at 120 ticks; `drives` and `squeezed` move none there. Leaving `depths` out leaves `parted` out with it, and in scatter and rollers that is all it does: the two give the same bytes. `parted` moves the five scenes that name it and no other; with it left out all sixteen give the bytes they gave with six. The checksums before are in [Islands.md](Islands.md) and [Ragdolls.md](Ragdolls.md), and `"without":"all"` still gives every one of them.

| Longer runs: rest tick, and bodies asleep where it never came | Before | With six | Now |
| --- | --- | --- | --- |
| pile | 1582 | 472 | 472 |
| shapes | 1114 | 650 | 727 |
| landscape | 812 | 942 | 534 |
| bridge | 1051 | 1447 | 1447 |
| mound | never, 389 of 392 at 3,000 | 1048 | 525 |
| ragdolls, box limbs | 255 | 169 | 169 |
| ragdolls, capsule limbs | 1764 | never, 33 of 88 at 3,000 | 255 |
| crowd, box and capsule limbs | 94 and 95 | 97 and 94 | 97 and 94 |
| rollers | | 1347 | 1347; without `spin` 27 of 40 still move at 3,000 |
| mill at one substep | | 31 | 31; without `drives` 105, once each blade has gone round |

What changed, and why:

- **The mound sleeps whole**, at tick 525, and at 1048 before `parted`. It ended with two balls spinning in place at 0.40 and 0.13 rad/s for good. **The pile** sleeps at 472 in place of 1582: its last roller stops, and its balls wedged against the pen walls count as borne.
- **Settling times of the other heaps moved both ways**, as they do when anything changes in a heap: shapes 1114 to 650 and then 727, landscape 812 to 942 and then 534, the bridge 1051 to 1447. Each of these changes with every correction that touches the scene. Shapes is asleep at tick 563 without `stalls` and the mound at 589 without `depths`; neither says the correction is wrong, only that the last body to stop is a matter of how the heap happened to fall. In shapes with all seven it is a capsule rolling at a centimetre a second on contacts that hold, which sleeps once it is slower.
- **Penetration while a scene still moves** fell in shapes, the bridge and the mound. On the bridge it is the stall rule alone: 0.34 mm without it and 0.02 mm with, which is what it was before sweeps followed rotation. Shapes was 0.86 mm without the rule and 0.21 mm with before `parted`; with it shapes is asleep within 600 ticks when the rule is left out, and the two are no longer compared while moving.
- **The heap of capsule-limbed figures sleeps**, at tick 255, where it was not asleep at 3,000. Without `stops` it sleeps at 657, without `stalls` at 239, without `spin` at 140.
- **The heap of box-limbed figures** sleeps at tick 169 in place of 255 and costs the same per tick. Without `stalls` it sleeps at 179 and a tick costs 7.0 ms, because of the twenty-five ticks spent on slices of no length; without `stops` it sleeps at 531.
- **Cost.** A scene full of round bodies has one more row for each of their contact points: scatter cost 6% more with the six, 64.9 ms against 61.4. A jointed scene pays for the locks' answers: crowd 6%, cart 0.15 ms against 0.13. Scenes with no round body and no joint are within the spread.
- **`parted` costs nothing that can be measured.** It is one comparison where a patch is made. The five rows it moved were timed again with it, on a machine busier than when the rest of the table was taken, and back to back with the build without it:

  | ms per solved tick, 600 ticks, least of seven and of eleven for scatter | Without `parted` | Now | Awake bodies and rows a slice, without and now |
  | --- | ---: | ---: | --- |
  | shapes | 8.64 | 8.67 | 192 and 451, 196 and 446 |
  | landscape | 13.66 | 15.18 | 191 and 515, 173 and 551 |
  | scatter | 66.8 | 65.7 | 116 and 6,486 either way |
  | mound | 19.2 | 12.8 | 383 and 1,005, 222 and 561 |
  | rollers | 0.33 | 0.33 | 30 and 40 either way |

  Where the heap is the same, the time is the same. The landscape is now asleep at tick 534 and solves more rows a slice while it is awake; the mound is asleep at 525 where it was awake throughout. With `parted` and without, the heap of figures costs 3.01 and 3.08 ms a solved tick with box limbs, and 3.07 and 3.08 with capsule limbs over its first 150 ticks; the crowd 9.10 and 9.05, and 7.60 and 7.75 with capsule limbs.
- **Replays pinned from older commits.** `RagdollGoldenTests` leaves every correction out to replay a scene saved before capsules, and `DistanceJointGoldenTests` leaves `spin` out, since its rods and ropes hang balls that roll on a floor; with those left out both give the bytes they always gave. No other pinned replay or example script moved.
- **Thread sanitizer.** `swift test --sanitize=thread --filter "PhysicsIslandTests|IslandCrossLaneTests|PhysicsIslandCommandTests|TurningSweepTests|DrivenSweepTests|TurningFrictionTests|SqueezedSleepTests|SweepStallTests|JointStopRestTests/testALimb|JointStopRestTests/testAFigure|PhysicsChangesTests/testAFork"` runs the island and sweep tests and the new ones: 43 tests, no failures, and no report from the sanitizer.

## What is approximate or missing

- **Two heaps sleep a little later with `parted`.** Shapes at tick 727 in place of 650, and the capsule-limbed heap at eight substeps at 175 in place of 152. In shapes the last body awake was looked at and is a capsule rolling at a centimetre a second; the heap at eight substeps was not looked at.
- **The cycle was traced at four substeps only.** That the heap slept at two, three, six and eight without `parted` is put down to how deep the shin strikes in each, which was reasoned and not measured.
- **Only what a point's depth asks for is bounded.** A pair is still moved by the position pass for every other contact and joint of its two bodies, and nothing keeps those from carrying it apart. In the heap between ticks 1400 and 1500 no other pair was parted more than a few times. A resting body may also be put back a hair clear of what bears it, by no more than its loads carry it in a slice; that pair keeps its contact and was not changed.
- **With `depths` left out the over-measure is back**, whatever is asked of `parted`, so that the bytes from before both can be had.
- **A spring's push is not bounded.** Only a mechanism that holds a motor is. A stiff spring that adds speed within a slice can still carry a thin body through a thin thing.
- **The bound gives a driven body no more position correction than its weight's fall.** A weightless driven body is corrected only through its velocity.
- **Rolling is about any tangent axis.** A capsule rocking end over end on a floor is resisted as if it rolled on its radius.
- **One patch, one radius.** The patch is not solved for; its half-width is taken from the relief of the two surfaces, to a quarter of the radius at most, and load does not widen it.
- **The other points of a touching pair are still bounded by the slice**, not swept, and a followed pair may still be stopped with another point overlapping by up to a twelfth of the thinnest half-width. Neither was changed. Late overlap in shapes, bridge and mound was looked for with the sweep probe and came from bodies still creeping into one another, not from a pair the sweep had stopped.
