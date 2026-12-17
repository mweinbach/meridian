# Driven bodies, friction against turning, and bodies that settle

Twenty-one corrections to the rigid-body solver. Each can be left out for a measurement, so that a number from before it can be had again and a number that moved can be laid at the right door. A game always runs with all of them, and none is saved with a scene.

| `without` | What it leaves out |
| --- | --- |
| `drives` | The bound on how far the position pass turns a body that a motor drives |
| `depths` | No point of a contact patch reported deeper than its pair |
| `spin` | Friction about the contact normal, the hold against starting to roll, and a material's `rolling` and `spin` |
| `squeezed` | Sleep for a body held between two others |
| `stops` | A joint's locks answering its stops, motors, springs and friction at once |
| `stalls` | A turning pair that closes where it touches left to its rows after one slice of no length |
| `parted` | The millimetre by which `depths` still let a point be deeper than its pair, so that the position pass cannot part a pair that touches |
| `springs` | The bound on what a spring, a soft stop, an unbounded motor or a gear pushes a body through |
| `rollingLoad` | Rolling resisted by the travel of the contact, on a patch that grows with the load |
| `held` | A point starting from rest held about the axis its loads would roll it on, under `rollingLoad` |
| `claimed` | A contact on a ridge or a peak of a triangle mesh that no triangle about it reaches first |
| `corners` | Friction against spin where two bodies that do not roll touch at one point; against a triangle mesh only with `meshCorners` |
| `wedged` | Sleep for a body its contacts lift by half its weight, friction included |
| `shared` | A corner's friction against spin bounded by what its sliding friction leaves of one budget, under `corners` |
| `meshCorners` | `corners` applied against a triangle mesh where the other body meets it with a corner or an edge rather than a face |
| `carried` | An already-touching sustained slice closing below 0.5 m/s keeps its solved contact load when the velocity solve still leaves closing speed past `slop / Game.timeStep` (`slop / duration` on a flat face patch with a centroid `meanSupport` row), excluding contested islands where `IslandSolver.settle` ran |
| `slack` | A zero-`maxForce` spring (such as `Ragdoll.slack`) is not treated as an active spring by `IslandSolver.hold` or `PhysicsRest.settle` |
| `rolled` | `PhysicsRest.settle` measures a sphere, capsule or cylinder's turning speed from its exact furthest surface speed about the angular-velocity axis instead of its bounding-box half-diagonal |
| `downslope` | `PhysicsRest.settle` refuses to sleep a free body on a sloped contact whose post-`atRest` velocity changes strictly downhill for at least six consecutive quiet ticks |
| `stacked` | A hovering row (`depth < 0`) on an already-touching, slow-closing flat face patch from `ContactPatch.general` (`a.shape != nil \|\| b.shape != nil`) or on a coarse-slice primitive box-box flat face patch (`drive² > 0.005`) gets the speculative velocity target `depth / duration` instead of `0`; `ContactPatch.faceContacts` also keeps a box-box pair's prior cached `meanSupport` reference face while its axis stays within `0.01` cosine of the SAT normal and the clipped patch still has at least three corners plus its centroid row |
| `paired` | Speculative rigid joint stops (`gap ≥ 0`) also project in the position pass, and awake dynamic-dynamic box-box and non-mesh convex (`ContactPatch.general`) pairs with a kept contact load retain a `min(0.1 mm, 0.5 · margin)` persistence skin in `BoxTest.overlaps` and `ContactPatch.general` |

```sh
.build/release/meridian call physicsBenchmark '{"scene":"ragdolls","ticks":600,"without":"spin,stops"}'
.build/release/meridian call physicsBenchmark '{"ticks":120,"without":"all"}'
```

`"without":"all"` gives every checksum the benchmark had before them, `"without":"springs,rollingLoad,held,claimed,corners,wedged,shared,meshCorners,carried,slack,rolled,downslope,stacked,paired"` every one it had with the first seven, `"without":"held,claimed,corners,wedged,shared,meshCorners,carried,slack,rolled,downslope,stacked,paired"` every one `rollingLoad` gave on its own, `"without":"claimed,corners,wedged,shared,meshCorners,carried,slack,rolled,downslope,stacked,paired"` every one it had with `held`, `"without":"shared,meshCorners,carried,slack,rolled,downslope,stacked,paired"` every one it had with `wedged`, `"without":"carried,slack,rolled,downslope,stacked,paired"` every one it had with `shared` and `meshCorners`, `"without":"slack,rolled,downslope,stacked,paired"` every one it had with `carried`, `"without":"rolled,downslope,stacked,paired"` every one it had with `slack` (commit `dc4aa8d`), `"without":"downslope,stacked,paired"` every one it had with `rolled` (commit `ea8f2c7`), `"without":"stacked,paired"` every one it had with `downslope` (commit `487199f`), and `"without":"paired"` every one it had with `stacked` (`487199f` plus `t3/hull-stack-settling`). In Swift the same switch is `PhysicsBenchmark.run(without:)`, and `PhysicsChangesTests` holds six scenes to the bytes before and now, five each to the bytes of `held` and of `wedged`, and six each to the bytes of `shared`/`meshCorners`, `carried`, `slack`, `rolled`, `downslope`, and `stacked` (`RolledSleepTests` adds four more plus `rollers` at 1,500 ticks, and `PairedSettlingTests` checks ten scenes at `without: [.stacked, .paired]` and `without: [.paired]`). A fork and a load keep the switches of the game they came from.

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

## A body a spring pushes

`drives` covered a motor and nothing else. A spring adds speed within a slice just as a motor does, and a stiff one adds more: the row asked for the speed that closes the whole error in one substep, after the sweep had looked. A two-metre blade a centimetre thick on a 10 kHz torsional spring passed a two-centimetre post at one, two and four substeps. `springs` bounds the push of every row that pushes: a spring, a stop with a stiffness, an orientation drive, a motor whatever its force, and whatever a coupling passes on from one of them (`PhysicsIslandDrive.swift`, `PhysicsShiftSweep.swift`, `JointDrive.swift`).

- **A push is paced by the slice.** A spring's row asks for the share of its oscillator's motion that belongs to the slice and not for the substep's. Taken whole, or a body that meets nothing, it is the oscillator it was.
- **A push goes first.** Rows that push are solved before the locks and the contacts, so the last word in an iteration is the obstacle's. Where a push would still change a speed when the iterations are spent, the contacts, stops and locks are iterated again with the pushes held, as many times over at most: 24 more by default.
- **What the push adds is not walked by the position pass**, as for a motor, and the small moves that pass does make on such a mechanism are swept like any other motion.
- **A body that lies against its obstacle is left to its rows** once the slice is down to a sixty-fourth of a substep.

Passing through, of the angles tried. Four angles a rig for the blades, one for the others, at eight stiffnesses: 5, 30, 200 and 10,000 Hz with a fifth of critical damping, and 10³, 10⁶, 10¹⁰ and 10¹⁵ N/m or N·m a radian with none. Rows that are not listed never passed, before or now: a plate on a slide, weightless or not, a plate and a slab on a distance spring, and every softer spring.

| Rig | Substeps 1, 2, 4, 8, before | Now, 1 to 8 |
| --- | --- | --- |
| Blade on a spring hinge, 10 kHz | 4, 4, 4, 0 of 4 | 0 |
| Blade fixed to a hub on a spring hinge, 200 Hz | 3, 3, 3, 0 of 4 | 0 |
| The same, 10 kHz | 4, 3, 3, 4 of 4 | 0 |
| Four sprung links swung at a rail, 10 kHz | 0, 0, 1, 1 of 1 | 0 |
| The same, 10⁶ N·m a radian | 1, 0, 1, 0 of 1 | 0 |
| The same, 10¹⁰ and 10¹⁵ N·m a radian | 1, 1, 1, 1 of 1 | 0 |
| Blade on a motor of 10¹² N·m | 4, 4, 4, 0 of 4 | 0 |
| Blade geared to a hub that a 400 N·m motor turns | 4, 2, 0, 0 of 4 | 0 |
| Blade thrown at a stop of restitution 1 with a post behind it | 0 | 0 |
| Blade fixed to a kinematic hub turning at 20 rad/s | 4, 4, 4, 4 of 4 | 4, 4, 4, 4 |

The last is left alone. A kinematic body goes where it is told; welded to a blade that a fixed post stops, something has to give, and it is the blade. Give the weld a `breakForce` and it breaks there.

**A stretched spring lies still.** A plate, a slab, a blade and a blade on a hub, each held against its obstacle by each spring at 1, 2, 4 and 8 substeps, are asleep within two seconds, have no energy of motion and do not move in the next two (`testABodyHeldAgainstAnObstacleByItsSpringSleepsThere`). A free swing on a spring keeps the amplitude it had.

**One body no longer holds up the world.** Before, a body that a stiff spring drove into its wall could spend all sixteen slices of a tick on a moment of no length, and every other body in the scene waited with it. The `sprung` benchmark, whose thirty-six bodies meet their obstacles together, stood all but still for as long as it was run. It now sleeps at tick 206, and so did a hundred copies with every body nudged by up to a nanometre. Fewer substeps than the default four are too coarse for its two sprung chains: with one it sleeps at tick 1,088, but nudged copies took from 388 to 1,693 ticks, and in 5 of 64 the links of a chain were still swinging after 4,000 ticks (2 of 100 with two substeps). Nothing passed through in any of them.

**What it costs.** A scene with a driven or sprung mechanism iterates more: see Cost. No other scene changes by a bit. Left out together with `drives` the motors are unbounded again; either alone still stops the blades of `mill`.

## No point of a patch deeper than its pair

A clipped contact patch measured each point along the contact axis to the plane of the reference face. Where that face leant away from the axis the distance grew without limit: a corner 20 cm under the plane of a cap that leant 80° was reported a metre deep, and the position pass threw the pair apart. Moving a pair apart by its own depth along the axis separates it, so no point can need more, and `depths` reports none deeper than the pair plus a millimetre (`ConvexContacts`, `PhysicsClip.swift`). `parted`, below, takes the millimetre away.

| Deepest point handed to the solver in 600 ticks | Before | With `depths` |
| --- | ---: | ---: |
| shapes | 1.017 m | 0.070 m |
| mound | 0.112 m | 0.063 m |

## Friction against spin and rolling

Two bodies meet over a small patch and not at a point. That gives two moments, each bounded by the normal load times a lever arm (`TurningResistance`, `PhysicsTurningResistance.swift`):

- **Rolling.** The patch deforms and its centre of pressure shifts ahead of the roll. The arm is `rolling` times the radius the pair rolls on. A body at rest is held about the axis its loads are about to roll it on.
- **Spin.** Sliding friction spread over the patch resists a turn about the contact normal. The arm is `spin` times the same radius. Nothing resisted this before, and a ball spun in place for ever.

Both are implicit angular impulses: they stop a turn and cannot reverse one. Only a ball, a capsule and a cylinder have a rolling radius; a box gets neither.

**What counts as rolling.** With `n` the contact normal, `s` the speed at which one surface slides over the other at the contact and `ω` the spin of one relative to the other, the point of contact travels over the two surfaces at

```
u = lean · s + R · ω × n        lean = ½ (1/Ra − 1/Rb) / (1/Ra + 1/Rb)
```

where `Ra` and `Rb` are the two radii there, a flat side counting as no curvature, and `R = Ra·Rb / (Ra + Rb)`. That is the rolling velocity of contact mechanics, the mean speed at which the material of the two passes through the patch; for a ball on a floor that does not slip it is the speed of its centre. Rolling resistance is a moment about `n × u`, in full when nothing slips and by the share `1 − |s| / 2|u|` otherwise. The slide is taken without what this substep's loads just added, which friction is about to take back. It follows that:

- A body pivoting on a point has `ω` along `n`, so `ω × n` is nothing and so is `u`. Spin friction alone resists it.
- A capsule or a cylinder on its side touches along a line and rolls only across it. Pushed along its axis it slides, against friction; rocked end over end it is not rolling, and is no longer resisted as if it were.
- A cylinder standing on its flat end does not roll. On its rim it rolls as a tilted coin does. A capsule on its cap is a ball.

Before `rollingLoad` every turn about any tangent was resisted as rolling on the body's radius.

**A point starting from rest (`held`).** Without `held`, a point counted as rolling whenever its travel was more than half its slip, however small both were. A body at rest in a hollow, on a slope or against a wall keeps a little travel from the solver, a few micrometres a second, so it was resisted about the axis of that travel and nothing held it about the axis its weight would roll it on. Every row of one landscape run was counted: 142,903 rows on the ground and walls rolled on a point travelling slower than one substep of its loads would carry it, against 391 before `rollingLoad`, and 71,796 held a body against starting to roll, against 162,749. In the pile it was 55,077 against 246, and 14,830 against 34,118. Bodies resisted about the wrong axis crept, and their heaps slept later.

With `held`, a point that travels slower than one substep of its loads would carry it, and at which nothing slides but what those loads just added, is held about the loads' axis, as it was before. Anything faster rolls as above. Only heaps on the ground move: the pile, shapes, landscape, scatter and mound. `RollingLoadTests` pass with it as without it.

**Coefficients.** A physical material may set `rolling` and `spin`, each from 0 to 1 and saved only when set. Of two materials the larger decides, and neither moment can exceed what sliding friction gives at the full radius. Where no material sets one it is derived from the pair and the load, through the half-width of the patch the two meet over (`RollingPatch.swift`):

```
relief   = R · roughness                        what the roughness of the two flattens, squared
ball     a² = (3 N R / 4 E*)^(2/3)              Hertz, N the load in newtons, E* the pair's modulus
roller   b² = 4 N R / (π L E*)                  on a line of length L
rolling  = lossFactor · min(1/4, sqrt(relief +  k² a²) / R)      k = 3π/16;  for a roller  4/9 b²
spin     = friction   · min(1/6, sqrt(4/9 relief + k² a²) / R)   k = 3π/16;  for a roller  16/9π² b²
```

The relief is what there was before, so a body that weighs nothing to speak of rolls as it did. The Hertz part grows with the load: the rolling of a heavy ball, or of one under a stack, by up to the cube root of it. For rolling, `3π/16` is the ball's constant in Johnson's resistance of a patch that loses part of the work of loading it, `(3/16) α a / R`, with `α = π · lossFactor` the share lost; the roller's `2/3` is `(2/3π) α` in the same way. For spin it is the moment of Coulomb friction over the Hertz circle, `(3π/16) a N`. `youngModulus` and `poissonRatio` of the two physical materials give `E*`; no new field was needed. The load is the one the pair bore in the slice before, all its points together.

On stone, each body solid and of its own material, a quarter of a metre in radius, the wheel 20 cm wide. In brackets, relief alone, which is the coefficient before:

| | Mass | `rolling` | `spin` | Half-width of the patch |
| --- | ---: | --- | --- | ---: |
| Stone ball | 174 kg | 0.00142 (0.00141) | 0.0252 (0.0249) | 12.8 mm |
| Wooden ball | 45 kg | 0.00226 (0.00225) | 0.0190 (0.0188) | 11.3 mm |
| Rubber ball | 73 kg | 0.01335 (0.00825) | 0.0512 (0.0238) | 25.8 mm |
| Steel ball | 514 kg | 0.00099 (0.00097) | 0.0162 (0.0158) | 11.0 mm |
| Stone wheel | 104 kg | 0.00141 (0.00141) | 0.0249 (0.0249) | 12.6 mm |
| Wooden wheel | 27 kg | 0.00225 (0.00225) | 0.0188 (0.0188) | 11.1 mm |
| Rubber wheel | 44 kg | 0.00921 (0.00825) | 0.0263 (0.0238) | 13.5 mm |
| Steel wheel | 308 kg | 0.00097 (0.00097) | 0.0158 (0.0158) | 10.6 mm |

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

The ball stops 5.7 m on. `bodyReport` returns `turning`, one entry for each collider a round body touched in the latest tick: `on`, the `radius` the pair rolls on, the `rolling` and `spin` in force for it, set or derived, the `load` in newtons and the half-width of the `patch` in metres. `"spin":null` clears a coefficient.

**The defaults, and why.**

- *Rolling is derived, and now with the load, by default.* For stone, wood and steel on stone the load adds less than 2%: the relief of the surfaces is what they roll on, and a ball let go on a floor still rolls a long way. It matters where something is soft. A solid quarter-metre rubber ball on stone is resisted 62% more, a rubber wheel 12%, a steel ball on a rubber mat four and a half times as much, and a stone ball on soft ground more as well: 35% on grass, 27% on sand, 42% on snow and 2% on gravel. Those are the cases a patch sized by relief alone had wrong. What slows a body there is the stiffness its ground was already given, not a new figure. A scene that wants a ball to stop sets `rolling`, which takes precedence over both parts.
- *Spin friction is new and is on*, at the derived value, about 0.02 for the same pair. This changes existing scenes: a ball left spinning on the spot stops within a few seconds where it never did. It is taken as a correction, since no surface with friction lets a ball spin for ever.
- *The hold against starting to roll is on.* It changes nothing for a body that was already rolling, and lets a round body stand on a slope shallower than its rolling coefficient, about a twentieth of a degree for stone.

**The rubber ball, worked by hand.** A solid rubber ball of a quarter metre, 73.3 kg, bears 719 N on stone. The pair's `E*` is 10.46 MPa, so `a = (3 · 719 · 0.25 / 4 E*)^(1/3)` = 23.4 mm. The roughness of the two together is 0.000471, so relief alone is `sqrt(0.25 · 0.000471)` = 10.9 mm and gives 0.19 · 10.9 / 250 = 0.00825. With the load the arm is `sqrt(10.9² + (0.589 · 23.4)²)` = 17.5 mm and the coefficient 0.01335, 62% more. The Hertz part alone would give 0.0105, Johnson's `(3/16) α a / R` with `α = π · 0.19`. The least certain figure is `α`: half of that or twice it would make the rise 18% or 173%. A solid rubber tyre on a hard floor is commonly put at 0.01 to 0.02; relief alone was under that and the two together are inside it.

Measured, debug build, `TurningFrictionTests`:

| | Before | Now |
| --- | --- | --- |
| Ball, radius 0.25 m, rolling at 2 m/s on `rolling` 0.02 | Still at 1.41 m/s after 60 s | Stops at 14.266 m; the formula gives 14.271 |
| The same on `rolling` 0.05 | | Stops at 5.704 m; 5.708 |
| Ball spinning in place at 10 rad/s, no coefficient set | 10 rad/s after 60 s | Still in 304 ticks |
| The same on `spin` 0.01 and 0.05 | | Still in 612 and 123 ticks |
| Ball on a slope, `rolling` 0.05, tangent 0.03 and 0.045 | Rolls | Stands |
| The same, tangent 0.06 and 0.08 | Rolls | Rolls |

With `rollingLoad`, `RollingLoadTests`, every expectation worked out by hand from the two materials:

| | Expected | Measured within |
| --- | --- | ---: |
| Rubber ball of 60 kg rolling to rest on stone from 1 m/s | (1 + k²/R²) v² / 2cg, with k² = 2R²/5 for a solid ball | 2% |
| The same with its mass at its centre | v² / 2cg | 2% |
| Two balls of one size, light and heavy | Distances in the inverse ratio of their coefficients | 2% |
| `loaded`: rubber balls of 5 and 300 kg on rubber from 1 m/s | 9.39 m and 3.27 m; 13.34 m for both before | 2% |
| Ball on a slope, tangent 0.8 and 0.93 of `rolling` | Stands and sleeps | under 2 mm |
| The same at 1.3 and 1.6 | Gathers (tan − c) g cos / (1 + k²/R²) | 5% |
| Ball spinning in place | Stopped by `spin` alone, whatever `rolling` is | 3% |
| Drum rolling across its line | (1 + ½) v² / 2cg | 2% |
| The same drum sent along its line | v² / 2μg, sliding | 4% |
| Wheel on an axle, motor of torque τ, damper of d N·s/m | (τ/R − cN) / d; does not start below τ = cNR | 2% |
| Ball under a board on four | Its own share of the load, and the coefficient that gives | 3% and 0.1% |

**A slope a little steeper than the coefficient.** A ball there gathers speed at (tan − c) g · 5/7, and the rest rule puts to sleep whatever gathers less than a twentieth of a metre per second squared ([Islands.md](Islands.md)). So a ball set down at rest stays there until the tangent is 0.007 past the coefficient. This was so before for slopes under 0.007; above that a ball used to get away, because its resistance gave way while it started. On `rolling` 0.05 a tangent of 0.055 used to be enough and 0.06 is now. (With `downslope` below, `0.055`—and down to `0.0505` for a 0.25 m ball—rolls away again; only slopes below the `RigidBody.atRest` snap floor stay put.)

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

## A ridge or a peak no triangle claims

A triangle mesh reports a contact on one of its edges only from a face that owns the edge, so that a box sliding over a tessellated floor does not catch on its seams. A face owns an edge where the mesh bends over it by more than about three degrees (`TriangleMesh`, its active edges). On an edge of a flat or hollow run the contact is left to the neighbour, which meets the body on its face. At a ridge gentler than three degrees, and at a peak, no face owns the point and no neighbour reaches it either, and the plane that stands in gives a ball, or the end of a capsule, no point at all.

Ball b079 of the landscape, set down alone at (4.0998, 0.6, −4.1084), sits on the edge between two faces whose normals are two degrees apart, beside a corner whose faces all leave it to another. It had no contact for ten ticks and was 18 cm into the ground at the tenth, at a height of 0.46 m in place of 0.64, before the overlap pushed it out. Three of 240 landscapes lost a ball this way in the runs with `rollingLoad` and without `held`.

With `claimed`, a face leaves a point on an edge or a corner it does not own to another only if some triangle about that edge or corner has a corner further along the contact's axis than the point (`TriangleMesh.unclaimed`, `MeshFace.strikes`). That triangle meets the body first and reports the contact itself. Where none does, the point is the mesh's nearest to the body along that axis, and the face keeps it. The triangles about each vertex are kept with the mesh. The test is exact on purpose: a looser one, which asked only whether the axis lay between the normals of the faces about the point, kept contacts on the seams of a flat sheet whose axis leant along the seam, and the scatter, 2,500 bodies on a sheet, slept at tick 232 in place of 31.

A body let go over every corner and the middle of every edge of the land within 11.9 m of its centre, 9,025 drops, from its own size plus 25 cm above, for 60 ticks, release build:

| Body | Without `claimed`: drops deeper than 1 cm, deeper than 5 cm | Drops that lost the land, and ticks without it | Now |
| --- | --- | --- | --- |
| Ball, 1 m | 495, 114 | 859, 2,290 | none |
| Ball, 0.6 m | 408, 160 | 745, 2,345 | none |
| Ball, 0.2 m | 239, 118 | 480, 2,857 | none |
| Capsule, 0.8 by 0.4 m, lying | 40, 39 | | none |
| Cylinder, 0.8 by 0.4 m, lying | 1, 1 | | none |
| Gem, 0.8 m | none | | none |

A ball touches the land at one point and loses it there. A capsule or a cylinder lying down has two, and sinks only where both ends meet such a point at once; a gem has corners, which the faces about them own.

`UnclaimedContactTests` sets b079 down at that spot and drops balls of 0.6 and 0.2 m over every corner and edge within a metre of it: with `claimed` none sinks a centimetre into the land and the ball touches it every tick; without, some sink more than five.

## A corner resists spin

Friction against spin was given where a round body rolls, and nowhere else: a box or a hull caught at one corner had none. In two of 240 mounds with `held` a hull or a box ended turning for good between two corners, at 1 to 2.5 rad/s. The hull, b0099, touched the floor and a neighbour at one point each and turned at (0.67, −1.21, −0.95) rad/s, largely about the normals of both. Nothing in the contacts could stop it.

With `corners`, a point where two bodies that do not roll touch alone, a contact of one row, is taken as a corner rounded to the least half-width of the thinner body by the relief of the pair, and given the friction against spin a ball of that size would have on relief alone: an arm of `size · min(μ, spin ?? slope · μ · 2/3)`, with `slope = min(¼, √(roughness / size))`, the same as for a ball, and never more than sliding friction at that size allows (`ContactSurfaces.contact`). Originally pairs with a triangle mesh were left out; `meshCorners` enables them and `shared` bounds spin friction by the same budget as sliding, both below.

A stone cube of half a metre balanced on one corner on a stone floor and spun at 3 rad/s about its upright diagonal slows by 1.19 rad/s² for as long as it stays balanced, within 2% of what the arm, its weight and its moment of `m s² / 6` give, and does not move off the spot. Without `corners` it spins at 3 rad/s for good; `CornerSpinTests`.

## A body friction holds up

The rest rule counted a body as borne by a contact from below, a joint, or a squeeze. One mound in 240 with `held` ended with a ball held between two bodies by friction alone. Its contact normals were all but level, under 0.12 upward, and their pushes did not cancel closely enough to be a squeeze: their sum was 0.26 of the sum of their sizes, where a squeeze is under a quarter. So it was borne by nothing and kept its heap awake while it stood still.

With `wedged`, the whole impulse each contact gave over the tick, friction included, is kept with the contact (`PhysicsWorld.thrusts`, gathered where the loads are), and a body whose contacts lift it by at least half its weight over the tick is borne. No threshold was changed. A falling body has no such lift, nor does one brushing a wall, and one lifted by the contact under it was already borne.

A rubber box jammed in a taper between two rubber walls that lean five degrees and face 140° apart is held there by friction. With `wedged` it counts its ticks and sleeps while a ball rolls on elsewhere in the world; without it the box is borne by nothing and stays awake while anything moves; `WedgedSleepTests`. Alone in its world the box comes to rest either way: once nothing moves at all the world stops without asking what bears what, at tick 9, and with `wedged` it sleeps by the count at tick 26. In the heap it is the count that matters. `wedged` moves no checksum, since a rule of sleep moves nothing awake, and no rest tick of the default runs; it shows in the many runs below.

## One friction budget at a corner

Before `shared`, a corner's friction against spin was a separate, full `arm · N` budget on top of its sliding friction `μN`. A tumbling body that struck a surface on one corner while sliding received a full spin-braking torque even when sliding had already saturated the Coulomb disk. That altered how heaps packed during landing and tumbling and caused `landscape` to settle later when `corners` was enabled against meshes.

With `shared`, one patch holds one limit-surface friction budget (`PhysicsConstraint.solve`, `PhysicsSolver.swift`):

```
(slide / μN)² + (spin / arm·N)² ≤ 1
turning = sqrt(max(0, (μN)² − |slide|²)) / μ
```

`ContactSurface.shares` carries the flag for corner contacts. Warm start and `begin` are unchanged, and `shared` applies only with `corners`. A spinning cube at rest on one corner keeps its full spin resistance; sliding fast enough to saturate friction leaves virtually none, whereas without `shared` it still receives the full torque (`CornerSpinTests`).

## A corner on a triangle mesh

`corners` originally left pairs containing a triangle mesh out because applying it to every single-row mesh contact delayed `landscape` (see below). Testing the earlier hypothesis—that a flat face resting on a mesh vertex or ridge was being misclassified—showed it was not the cause: excluding flat faces alone without `shared` made `landscape` worse (median 692.5, mean 856.4 over 240 runs). Branching identical states at tick 300 showed no systematic difference (54 later, 52 earlier, mean +5): the delay happens while bodies land and tumble, from unshared spin braking on sliding corners.

With `meshCorners` paired with `shared`, `corners` also applies when one body is a triangle mesh and the other is not (`ContactSurfaces.contact`). The contact counts as a corner unless a face of the non-mesh body aligns with the outward contact normal, tested by `RigidBody.flat(along:)` (`PhysicsNarrowphase.swift`, dot product `> 1 − 1e-4` for hull faces, compound hull faces, and boxes with `radius == 0`). Capsules, cylinders and meshes are never flat, and mesh-against-mesh is never a corner. Because a triangle mesh is a surface rather than a solid—and a flat sheet has its half-extent clamped to 0.01 m for solver tolerances (`PhysicsShapeBuild`)—only the non-mesh body's least half-extent sets `size`, avoiding a fivefold drop in spin resistance on flat mesh floors. `meshCorners` applies only with `corners`.

`CornerSpinTests` checks `flat(along:)` on axis-aligned and rotated boxes, spheres and convex hulls, and verifies that a box spinning on its face atop a mesh peak gets no spin resistance while a box spinning on its corner on a flat mesh triangle slows at the expected rate with `meshCorners` and spins freely without it.

## A contact keeps its load

Warm-starting was asymmetric between joints and contacts. `MechanismState.keep` (`PhysicsMechanisms.swift`) and distance-joint `linkLoads` (`PhysicsIslandSolve.swift`) keep every joint's solved load on any sustained slice (at least a quarter substep), with no speed gate. `PhysicsConstraint.load` (`PhysicsSolver.swift`), however, refused to store or raise a cached `ContactLoad` unless the contact also passed `steady` (`−speed ≤ supportSpeed`), where `supportSpeed = bias + slop / Game.timeStep` when touching (`0.04147 m/s` on a floor at four substeps, and only `0.0006 m/s` between two dynamic bodies sharing the same gravity because their external accelerations cancel to `bias = 0`).

At `wedged` (`without: [.shared, .meshCorners, .carried]`), box-limbed `ragdolls` `k = 298` and `k = 328` stayed awake past tick 3,000. On `k = 298`, the isolated `doll4` figure sits with its 2 kg right upper arm (`doll4.armR`) bearing roughly 164 N from its 25 kg torso (a 12.5:1 mass ratio) through the shoulder joint onto floor corner `f = 2001`. Once that corner misses the contact cache, the shoulder joint continues warm-starting from ~164 N downward every substep while 24 velocity iterations cannot climb from zero to 164 N across the 12.5:1 mass ratio, leaving a residual closing speed of `−0.00678 m/s`. On the next substep gravity adds `−0.04087 m/s`, pushing the incoming closing speed to `0.0477–0.0511 m/s > 0.04147 m/s`, so `steady` is false and `load` drops the solved normal and friction forces again every substep while the figure's other floor contacts warm-start normally. That asymmetric cold-start rocks the figure on its corners with the pelvis sliding on the edge of its friction cone, creeping roughly 3.6 mm/s. Manually seeding `doll4.armR <-> floor` (`f = 2001`, 163.84 N) at tick 1,500 without altering any velocity puts `k = 298` to sleep at tick 1,525 (one `PhysicsRest.interval` of 24 ticks); retaining only the normal load without friction does not settle it until tick 2,477.

With `carried`, `PhysicsConstraint.load` keeps its solved load (normal, friction and rolling/spin moments) on any sustained slice that either passes `steady` or meets three checks:

1. **Already touching at the start of the slice**, using the same reconstructed-gap test as `supportSpeed` (`hit.depth + speed * duration ≥ −slop − carryClear`), except replacing the cancelled relative `bias` with each body's own inward normal drive `drive = max(bias, max(0, −a_ext · n), max(0, b_ext · n))` (so equal-gravity dynamic-dynamic pairs retain their floor-like `g · dt` clearance while zero-gravity and purely horizontal pairs get none).
2. **Below the blow threshold**, closing slower than `PhysicsConstraint.blowSpeed` (`0.5 m/s`).
3. **Unconverged after the velocity solve**, still closing faster than `−carryNoise` using the solved body motions passed from `PhysicsWorld.keepLoads`, on an island whose springs and motors were not left contested (`spent[island].velocityIterations ≤ settings.velocityIterations`, so `IslandSolver.settle` did not run; contested stiff springs carry transient `patience`-clamped slice impulses rather than steady loads, and leaving them on `steady` keeps `sprung` at 1 substep settling within `1,200` ticks and `RagdollGoldenTests` at its `4db6f02` digests). For single-point and edge contacts, `carryNoise = slop / Game.timeStep` (`0.0006 m/s`). For a flat face patch carrying a centroid `meanSupport` row across 3+ corners (`patch.hits.contains(where: \.meanSupport)` in `PhysicsWorld.swift`), `carryNoise = max(slop / Game.timeStep, slop / duration)` (`0.0024 m/s` at four substeps, `.infinity` when `duration == 0`).

Faster blows, gap-crossing landings (such as a 1 cm drop arriving at `0.443 m/s`, which starts 1.85 mm clear), already-converged contacts above `supportSpeed`, and short continuous-collision slices still cannot create or raise a cached load, and any slice may still lower an oversized one. Impact reporting and contact work (`accumulate`) still use `supportSpeed` unchanged.

Raising `carryNoise` to `slop / duration` on flat face patches prevents a redundant-corner ratchet observed on the yawed five-hull tower in `ColliderDynamicsTests.testStacksOfRoundAndHullShapesStayUp` (four yawed hull crates `crate0..3` topped by an off-centre right-triangular hull `wedge`, forming 38 coupled rows in one island: 5 on `crate0–floor`, 9 each on `crate0–crate1`, `crate1–crate2` and `crate2–crate3`, and 6 on `crate3–wedge`, every patch carrying a centroid `meanSupport` row). At `716c596`, the 24-iteration velocity solve left sub-`slop`-per-slice residuals of `−0.0006` to `−0.0015 m/s` (above `0.0006 m/s` but below `0.0024 m/s`). `carried` kept three sets of rows: initial inter-crate corners on tick 1 (`crate0–crate1` `f = 1610633442`, `crate1–crate2` `f = 1610633379`, `crate2–crate3` `f = 1610633379`), alternating `crate0–floor` corners (`+z` `f = 1615865891` ramped `0.15 → 11.63 N` at saturated friction while centroid `f = 1615867903` held `45.0 N` steadily, then `−z` `f = 1615866017` `1.16 → 4.65 N` and `f = 1615865952` `0.66 → 1.37 N`), and periodic cold re-impact spikes after `crate0–crate1` briefly parted (e.g. tick 201 slice 1, centroid `f = 1610637311` at `70.49 N` and `−0.00164 m/s`, ~1.8× resting weight), pumping a ~4.5 mm/s cycle that kept the tower awake past tick 600 on 100/100 gravity perturbations (drift up to `0.0449 m`). Requiring `slop / duration` on `meanSupport` patches blocks both the warm corner ratchet and the cold re-impact spike while leaving 1- and 2-point contacts (such as `doll4.armR–floor` `f = 2001`, 2 points, `−0.0066` to `−0.0115 m/s`) on `slop / Game.timeStep`: the full `ColliderDynamicsTests` scene is now bit-identical to `without: [.carried]` on every tick 1–600 (rest tick `25`, drift `0.00407 m`, `0/100` failures across `k = 0..99`), the solo tower matches `without: [.carried]` (`drift = 0.0178 m`, asleep), and the full scene at `substeps = 2` sleeps at tick `25` (`drift = 0.00273 m`, vs `271` / `0.09898 m` without `carried` and awake at `716c596`).

Because `carried` also stops already-touching, unconverged dynamic-dynamic contacts in tumbling heaps from dropping their warm-start load whenever `bias = 0` (`supportSpeed = 0.0006 m/s`), it pulls `shapes` below `wedged` on both `k 0–239` and pooled 480 runs without altering `shared` or `meshCorners`, speeds up settling across `pile`, `mound` and `ragdolls` (box and capsule limbs), and leaves converged scenes such as `piles`, `pyramid` and `field` (60/60 gravities) untouched. `CarriedLoadTests` checks `PhysicsConstraint.load`'s gate (normal and friction kept when touching, slow and unconverged; short slices, converged/sub-noise residuals, gap-crossing drops and blows `≥ 0.5 m/s` blocked; `face: true` blocking `−0.002 m/s` on cold and warm rows while carrying `−0.003 m/s`; equal-gravity dynamic-dynamic pairs keeping floor-like clearance; oversized loads lowered), the `ragdolls` `k = 298` and `k = 328` runs on the `wedged` trajectory (both sleep from tick 0, and enabling `carried` on a fork at tick 1,000 puts `k = 298` to sleep at tick 1,054 and `k = 328` at tick 1,095 while the forks left without it keep running past tick 3,000), and the solo yawed hull stack across `k = 0..19` at 4 substeps and `k = 0` at 8 substeps (all asleep within 600 ticks, `drift < 0.02 m`, `speed < 0.002 m/s`, matching `without: [.carried]`'s rest tick at default substeps).

## A slack drive does not hold a limp limb

Every ragdoll created by `buildRagdoll` installs `Ragdoll.slack = Joint.Spring(frequency: 1, dampingRatio: 1, maxForce: 0)` (`Ragdoll.swift`, `RagdollBuild.swift`, `RagdollDrive.swift`) on its limp joints so their `loads` slots stay in place when power returns; by contrast, the `ragdolls` and `crowd` benchmarks construct joints with `drive = nil`. When `springs` was added, `JointRow.spring` (`JointDrive.swift`) already cleared `sprung = false` whenever `upper <= 0`, keeping `PhysicsIslandDrive` (`pushes`, `boundDriven`, `settle`) from treating a slack drive as active. Two other sites were missed:

1. **`IslandSolver.sprung` (`PhysicsIslandHold.swift`)** checked `mechanism.rows[r].softness > 0`, which stays true on `Ragdoll.slack` even after `upper` is clamped to zero. Every limp ragdoll bone was therefore excluded from `IslandSolver.hold` (disabling `hold` manually on all jointed islands left `Courier` identical while breaking `PhysicsBenchmark.ragdolls` from tick 160 to never). Each substep the figure fell by `g · dt² = 0.170 mm` without `hold` restoring its pre-slice pose, leaving `mechanism.lead`'s uncompensated pure-angular impulses (`2–3 mrad` on `k = 0`, up to `7.5 mrad` on `k = 4` without `carried`, with `s.linear = 0`) to fight normal-only contact depenetration and joint stops; `RightHand` crept `0.266 mm/tick` (`77×` `v · dt`), and skipping `mechanism.lead` alone cut `Courier`'s awake count from `21/40` to `0/40`.
2. **`Joint.gives` (`JointLayout.swift`)** checked `drive != nil` without checking `maxForce`, so `PhysicsRest.settle` (`PhysicsRestSettle.swift`) marked every limp ragdoll bone as `sprung`, tightening its sleep speed limit from `slow` (`0.04 m/s`) to `steady` (`0.0005 m/s`, angular `0.05 → 0.0005 m/s`) and disabling island `calming`.

With `slack`, `Joint.Spring.active` tests `(maxForce ?? .infinity) > 0`, `JointRow.spring` sets `row.slack = true` when `!spring.active`, `IslandSolver.sprung` skips rows marked `slack` (gated by `holdsSlack`), and `Joint.gives(activeOnly:)` ignores inactive springs when `PhysicsChange.slack` is on. Tracking `slack` separately from `upper <= 0` matters because `JointRow.soften`'s `patience` bound also yields `upper == 0` on a live spring that starts at zero error and zero closing speed: checking `row.sprung` directly altered `cart` (`2ee93e99dd290552 → 4d30db4060ce30c`) and `sprung` (`206 → 213`), whereas checking `row.slack` leaves both bit-for-bit identical.

Over the 40-gravity `Courier` limp-fall sweep (`g · (1 + k · 10⁻⁶)`, `k = 0..39`, 3,000 ticks, awake counted as 3,000, default 4 substeps):

| Configuration | `k = 0` | `≤ 1,500` | Awake at 3,000 | Median | Mean | Max |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| `4db6f02` (`without: carried,slack`) | 431 | 14 / 40 | 2 / 40 | 1,787.0 | 1,617.2 | 3,000 |
| `carried` (`716c596`, `without: slack`) | 3,000 | 16 / 40 | 21 / 40 | 3,000.0 | 2,057.0 | 3,000 |
| All 17 (`carried` + `slack`) | 196 | 40 / 40 | 0 / 40 | 191.5 | 191.1 | 267 |
| `without: carried` (`slack` on) | 172 | 40 / 40 | 0 / 40 | 171.0 | 172.3 | 209 |

In ablation (measured at `716c596`, before the flat-face `carried` floor), fixing `hold` alone already gave `0/40` awake (median `198.0`, mean `205.3`, max `517`, `k = 0` mid-creep recovery at `1,526`), fixing `gives` alone gave `1/40` awake (median `601.0`, max `3,000`, recovery `2,394`), and combining both matched removing `joint.drive = nil` altogether (`rest = 168`, `RightArm.y = 0.46109 m`, exact position/rotation/velocity equality) and put a creeping `without: [.slack]` `k = 0` fork at tick `1,500` to sleep at tick `1,524` (one `PhysicsRest.interval` of 24 ticks). Box-limbed `Courier` `k = 0` dropped from `>1,500` (`4db6f02`) and `233` (`carried`) to `156`; capsule `k = 0` dropped to `201` at 2 substeps and `183` at 8 substeps. Two alternatives were rejected: tangential friction anchors inside `PhysicsConstraint.project` worsened `Courier` (`24/40` and `40/40` awake, `lying.angular = 0.0054 > 0.005`) because `RightHand`'s floor contacts were already saturated while `hold` was missing, and angular stop slop (`0.1–3.0 mrad`) in `JointRow.limit` left `0–2/40` awake with medians `903–1,480` while perturbing `ragdolls`.

`SlackDriveTests` verifies `Joint.Spring.active` and `Joint.gives(activeOnly:)`, exact equivalence between `Ragdoll.slack` and `drive = nil`, tick-1,500 recovery in 24 ticks plus previously creeping gravities, and bit-identity on `cart` and `sprung`. `RagdollCapsuleTests.testALimpCapsuleFigureLiesOnTheFloorAndFallsAsleep` is restored to assert sleep at 4 substeps with all 17 corrections on (raising the `is down` height bound from `0.45` to `0.50 m` because the top shoulder `RightArm` of the left-side-lying figure rests at `0.450 m` at `k = 0` — `0.461 m` before the flat-face floor, matching `drive = nil` verbatim).

## A round body's reach in sleep

At `dc4aa8d`, `landscape` was the only heap not strictly faster than before `carried` (`4db6f02`): pooled over `k = 0–479`, its median was `609.0` (vs `606.0`) and its mean `708.9` (vs `709.5`), with 0 awake. Classifying the last-awake body across the first 240 gravities (`k = 0–239`, median `622.0`, mean `743.1`, max `2,903` at `k = 113`) showed that—even though capsules are only 36 of the 200 bodies (18%, alongside 45 spheres, 37 cylinders, 43 boxes and 39 hulls)—115 of 240 runs ended on a capsule (65 of 97 with rest `≥ 700`), 47 on a sphere (22 of 97), 12 on a cylinder (4 of 97), 2 on a hull, 1 on a box, and 63 on the main heap (`> 5` awake, mean `520.8`). All 40 slowest runs ended on either a capsule (32) or a sphere (8).

Rolling resistance was not missing on mesh triangle contacts, and the solver was not injecting energy. Auditing ten of the slowest runs (`k = 27, 34, 62, 113, 141, 168, 176, 205, 224, 231`, 18,350 sampled constraint rows) showed zero rows missing a rolling term, integrated rolling dissipation matching `c_r · m · g · d` within 3% (`−0.8%` to `+2.7%`; e.g. `k = 62` `b070`: expected `−2.428 J`, estimated `2.494 J`; `k = 113` `b174`: `−8.358 J` vs `8.375 J`), and negligible positive-`ΔE` ticks (`0.000` to `0.047 J` total out of `0.494` to `19.478 J` lost). `landscape` rolls farther than `shapes` simply because its untagged `land` triangle mesh falls back to `.stone` (`youngModulus = 52 GPa`, `lossFactor = 0.028`, `roughness = 0.00045`, giving `c_r ≈ 0.00109–0.00179`), whereas `shapes`'s generated terrain uses `.sand` (`45 MPa`, `lossFactor = 0.38`).

The solver bug was in `PhysicsRest.settle` (`PhysicsRestSettle.swift`), which tested `body.motion.angular.norm * body.half.norm < 0.05` (`limit.turn`), using the bounding-box half-diagonal instead of the actual surface distance from the rotation axis:

- For a **sphere** of radius `r`, `half = (r, r, r)` so `half.norm = √3 · r` (`1.732 r`), rejecting sleep whenever rolling speed exceeded `0.05 / √3 = 0.0289 m/s` despite the `0.04 m/s` linear threshold (`PhysicsRest.slow`).
- For a **2:1 capsule** (all benchmark capsules in `PhysicsBenchmark.mixed`) rolling about its long symmetry axis, `half = (r, r, 2r)` so `half.norm = √6 · r` (`2.4495 r`), rejecting sleep whenever rolling speed exceeded `0.05 / √6 = 0.0204 m/s`—half of `PhysicsRest.slow`—even though points along the axis contribute nothing to `ω × p`.

Over `landscape` `k = 0–143` (rest `615.0 / 743.5`), the last tick with `|ω| · half.norm ≥ 0.05` had median `583.5` / mean `715.0`, whereas the last tick with true surface turning speed `≥ 0.05` was `569.0 / 687.9` (gap median `15.5`, mean `27.1`, max `249` ticks) and `|v| ≥ 0.04` was `575.0 / 691.4`.

With `rolled`, `PhysicsRest.settle` checks `RigidBody.surfaceTurnSpeed` (`PhysicsRestSettle.swift`), which computes the exact `max |ω × p|` over the collider surface (leaving boxes, hulls and compounds on `rate * half.norm`, and changing no force, velocity or sleep threshold):

- **Sphere** (`shape == nil`, `radius > 0`): `rate * radius`.
- **Capsule** (axis `a`, core half-length `h`, radius `r`): `|ω_⊥| · h + |ω| · r`, where `ω_⊥ = ω − (ω · a) a`.
- **Cylinder** (axis `a`, half-length `h`, radius `r`): `|ω| · √(h² + r²)` when `r · |ω_⊥| ≥ h · |ω · a|`, and `h · |ω_⊥| + r · |ω · a|` otherwise (division-free, so degenerate `r = 0` stays finite).

Enabling `rolled` mid-run on identical `without: [.rolled]` states (so early-heap chaos is excluded) directly shortens the slow `landscape` runs: `k = 62` forked at tick `1,000` drops `2,451 → 1,128` (`−1,323`), `k = 71` forked at `1,000` drops `1,826 → 1,784` (`−42`), `k = 34` forked at `1,000` drops `1,660 → 1,638` (`−22`), and `k = 113` forked at `1,500` drops `2,903 → 2,621` (`−282`). On `k = 62`, the lone 2:1 capsule `b070` (`half = (0.189, 0.189, 0.377)` m) rocks across a `0.50 m` wide, `1.04 cm` deep hollow (`maxV = 0.40 m/s` on ticks `1,000–1,400`); on ticks `1,104–1,127` it reverses inside `3.6 mm` (`0.09 mm` vertical rise) with `|v| ≤ 0.0381 m/s < 0.04` and `surfaceTurnSpeed ≤ 0.0387 m/s < 0.05`, where `|ω| · half.norm` had reached `0.0939 m/s > 0.05`.

`RolledSleepTests` checks `surfaceTurnSpeed` against dense brute-force sampling for spheres (including non-uniform scale), capsules and cylinders across all three axes, both cylinder regimes, the exact boundary `r · |ω_⊥| = h · |ω · a|`, and a degenerate zero-radius cylinder; verifies that a slow-rolling capsule or sphere at `0.036 m/s` starts counting toward sleep immediately under `rolled` (and is rejected without it) while preserving `without: [.rolled]` across `fork` and `save`/`load`; confirms a capsule spinning fast (`0.20 m/s` surface speed) or released from rest / rolled uphill on a `tan = 0.05` stone slope stays awake and rolls away; checks the `landscape` `k = 62` tick-1,000 fork recovery at tick `1,128` (under `without: [.downslope]` once `downslope` is added); and pins `without: [.rolled, .downslope]` against `dc4aa8d` on `landscape`, `crowd`, `mound`, `loaded` and `rollers` (1,500 ticks).

## Refusing to freeze on a slope

`PhysicsRest.settle` checks `|v| < 0.04 m/s`, `turn < 0.05 m/s` and `|p − origin| ≤ 4 mm` over 24 ticks (`0.4 s`), without checking whether the body is still accelerating downhill. On a shallow slope slightly steeper than what rolling resistance (or static friction) can hold, a free body arriving at a turnaround apex—or released from rest—can stay inside all three bounds across all 24 ticks and freeze on the slope. That already happened without `rolled` (a 0.25 m ball on `rolling = 0.05` felt froze at tick `25` on `tan = 0.055`, a sphere on stone froze at `tan = 0.01–0.02`, and in `landscape` capsule `b070` froze under `dc4aa8d` at tick `1,051` on `k = 56` and `1,220` on `k = 87` while still accelerating downhill), and became easier to hit once `rolled` lifted the capsule's effective rolling-speed limit from `0.0204` to `0.04 m/s` (freezing `b070` on `k = 62` at tick `1,128` during a `3.6 mm` turnaround, and `b074` on `k = 58` at tick `892`).

With `downslope`, `PhysicsRest.settle` refuses to sleep a free (`!held`) body resting on a non-horizontal contact whose post-`atRest` velocity has changed strictly downhill for at least `PhysicsRest.downhillRun = interval / 4` (`6` consecutive quiet ticks, `0.1 s`):

1. **Start-of-tick velocity (`PhysicsSeating.swift`, `PhysicsWorld.swift`).** `PhysicsWorld.rouse` already recorded `body.motion` into `started` whenever joints existed; with `downslope` on it records `started` for all scenes so free bodies can compare against the velocity at the start of the tick.
2. **Non-horizontal support (`PhysicsRestSettle.swift`).** When a non-trigger supporting contact has `|c.normal.y| > 0.12` and `c.normal.x² + c.normal.z² > 1e-8` (slope `tan > 10⁻⁴`, avoiding `1 − cos θ` cancellation in `Float`), the supported slot is marked `sloped`. Flat horizontal ground (`n = (0, 1, 0)`) and jointed bodies (`held[slot]`, including every ragdoll bone and `Courier`) are untouched.
3. **Downhill streak (`PhysicsRest.swift`, `PhysicsRestSettle.swift`).** On each quiet tick for a free sloped body, `dv = entity.velocity - world.started[slot].linear`. If `dv.y < −1e-9` and `|dv|² ≥ 1e-10` (`|dv| ≥ 10⁻⁵ m/s`), `sample.downhill` increments (capped at `interval = 24`); otherwise it clears to `nil`. Using post-`atRest` `entity.velocity` instead of `body.motion.linear` keeps bodies snapped to zero by `RigidBody.atRest` (`Physics.swift`) from accumulating solver residuals (without that, `shapes` `k = 0` jumped from `389` to `1,201`), while preserving an unbroken streak across a single-tick exact-apex zero crossing (`0 − v_prev` then `v_next − 0` both have `dv.y < 0`). At `sample.ticks == interval`, `sample.downhill >= 6` blocks `candidate[slot] = false` (leaving `sample.ticks` at `interval − 1`). `Sample.downhill` is optional in JSON (omitted when zero, asleep, or `without: [.downslope]`), persists across `fork()` and `save()`/`load()`, clears when the body sleeps, and `PhysicsRest.valid` rejects out-of-range values or any sleeping sample with `downhill != nil`.

Three alternatives were rejected:

- **Saturated rolling-impulse flag (`|rolling.impulse| ≥ 0.999 · arm · N` in `PhysicsSolver.swift`).** Resting bodies wedged against two or more faces in a hollow or heap hold opposing saturated warm-started rolling impulses; blocking sleep on saturation left `landscape`'s entire 191-body heap awake (`2/4` awake at tick `1,000` on `k = 0–3`, median `971.0`). Even combining it with a per-tick `|dv|` or `|dω|` check jumped `landscape` `k = 0–23` to `720.0 / 796.5` (vs `553.5 / 632.2` under `rolled`).
- **Summing `Contact.normal` across `world.contacts`.** Triangle-mesh collisions merge all triangle hits into one `Contact` report whose `normal` is `patch.hits[0].normal` (`PhysicsWorld.swift`), so a resting capsule in a mesh V-crease yields a nonzero net tangent (e.g. `0.1725`).
- **Single-tick `|dv|` gate (`|dv| < 0.0005 m/s`) or un-scoped streak (`!sloped`).** Checking all contacts caused two tip-balanced `gem` hulls in `scatter` (`b0163`, `b1542`) toppling exponentially on the flat sheet to delay `scatter` from tick `31` to `109` (`never` within 120 ticks without `sloped`), and a single-tick gate false-triggered on alternating two-tick micro-chatter in a hollow (`landscape` `k = 0–119` `687.5 / 796.8` vs `658.0 / 792.7` with a 12-tick round-only streak). Using `downhillRun = 24` or `12` instead of `6` missed bodies that crossed a mesh crease mid-window and were already accelerating downhill (e.g. `k = 58` `b074` at tick `892` under `24`; `k = 112` `b073` at tick `985` with `dh = 7` accelerating `0.0288 → 0.0961 m/s` and `k = 9` `b073` at tick `897` with `dh = 10` accelerating `0.0091 → 0.0144 m/s` under `12`), while `6` still ignores 1–2 tick micro-chatter and lets felt turnarounds sleep once stopped.

Because `downslope` moves `landscape` (and `pile`, `mound`, `shapes`) sweep results by unfreezing bodies that previously stopped mid-turnaround, it is kept as a separate 19th switch rather than folded into `rolled`, so `"without":"downslope"` reproduces `ea8f2c7` and `"without":"rolled,downslope"` reproduces `dc4aa8d` bit for bit.

On a standalone slope (`diag_edge`, `diag_slope`, `diag_drop`, `diag_extra_edge`, `diag_thresh`):

- **0 of 390 turnaround freezes** across spheres, capsules and cylinders (`r = 0.2 m`) on stone at `tan = 0.005, 0.01, 0.02, 0.03, 0.05` and `v₀ = −0.050…0.000 m/s` (step `0.002`), plus `0` freezes on `tan = 0.002` and on `0.5 mm` bounce drops (`restitution = 0.1`, `v₀ = −0.015 m/s`) at `tan = 0.01, 0.02, 0.05`.
- **Sharp rollover threshold.** A `0.25 m` sphere on `rolling = 0.05` felt sleeps at tick `24` for `tan ≤ 0.050` and rolls away at `tan = 0.0505` (`0.169 m` in 10 s; without `downslope`, `tan = 0.055` froze at tick `25`). On stone, `r = 0.20 m` sleeps at `0.0016` and rolls at `0.0018`; `r = 0.42 m` sleeps at `0.0014` and rolls at `0.0018`. A box with `μ = 0.50` sleeps at `tan = 0.45` (`24`) and slides away at `tan = 0.505` (`8.70 m` in 10 s).
- **Held bodies still sleep:** spheres, capsules and cylinders on `rolling = 0.05` felt at `tan = 0.02` from rest (`24`) and rolling uphill (`24–58`), a capsule aligned along `tan = 0.02` stone (`24`), an upright cylinder on `tan = 0.02` stone (`24`), a sphere in a `±0.05` (`24`) or `±0.02` (`25`) stone V-hollow, and slow spheres/boxes on flat ground (`24–25`).

Forking identical `dc4aa8d` (`without: [.rolled, .downslope]`) states mid-run shows both effects cleanly without early-heap chaos: `downslope` exposes turnaround freezes that existed under both `dc4aa8d` (`k = 56`, `k = 87`) and `rolled` alone (`k = 62`, `k = 113`), while `rolled` still shortens every single run (`6/6`) once `downslope` is on:

| `landscape` run (fork tick) | `dc4aa8d` | `rolled` | `dc4aa8d + downslope` | `rolled + downslope` | `rolled` Δ under `downslope` |
| --- | ---: | ---: | ---: | ---: | ---: |
| `k = 62` (`1,000`) | 2,451 | 1,128 | 2,451 | 2,429 | −22 |
| `k = 71` (`1,000`) | 1,826 | 1,784 | 1,826 | 1,793 | −33 |
| `k = 34` (`1,000`) | 1,660 | 1,638 | 1,660 | 1,638 | −22 |
| `k = 56` (`1,000`) | 1,051 | 1,051 | 2,250 | 2,239 | −11 |
| `k = 87` (`1,150`) | 1,220 | 1,218 | 2,337 | 2,331 | −6 |
| `k = 113` (`1,500`) | 2,903 | 2,621 | 2,905 | 2,863 | −42 |

`RolledSleepTests` verifies spheres, capsules and cylinders on `tan = 0.005, 0.01, 0.02, 0.05` stone across `v₀ = −0.3, −0.05, −0.025, −0.015, 0.0 m/s` (all 60 stay awake and exceed `0.1 m/s` downhill, while `without: [.downslope]` freezes at `tan = 0.01, v₀ = −0.015`); the same bodies on `rolling = 0.05` felt at `tan = 0.02`, a box at `tan = 0.20, 0.45` (`μ = 0.50`), an along-slope capsule, an upright cylinder, a flat-ground sphere and a `±0.05` V-hollow sphere all sleeping; `downhill` persistence across `fork()` and `save()`/`load()`, omission when asleep, and rejection of `"downhill": 1` on a sleeping sample; and the `landscape` `k = 62` tick-1,000 fork staying at `1,128` under `without: [.downslope]` while continuing past `1,200` with `downslope` on.


## A hovering corner does not push a stack apart

With the first seventeen corrections (`dc4aa8d`), the yawed five-hull tower from `ColliderDynamicsTests.testStacksOfRoundAndHullShapesStayUp` slept at four and eight substeps, but failed at one and two substeps. At one substep the full scene stayed awake past tick 600 with `0.455 m` drift (and toppled to `4.455 m` with `without: [.carried]`), while the solo tower drifted `0.096 m` before sleeping at tick 513. At two substeps the solo tower stayed awake past tick 600 (`0.179 m` drift) while the full scene slept at tick 25 (`0.0027 m`). (The two scenes differed solely because `PhysicsWorld.timeToContact` sorts broadphase pairs along the widest AABB-spread axis: the solo tower spans `Δx = 3.0, Δy = 3.3` and sorts bottom-to-top along Y, whereas the full scene spans `Δx = 6.0` and sorts along X; adding a single static marker at `x = −3` reproduces the full scene bit-for-bit.)

The cause was an asymmetry between the position and velocity solves on hovering face-patch rows. `ContactPatch.general` (`PhysicsCollision.swift`, `PhysicsClip.swift`, `PhysicsNarrowphase.swift`) clips polygon patches to up to 8 corners plus a centroid `meanSupport` row and keeps hovering points down to `−margin` (`min(0.001, 0.005 × feature) = −1 mm`) with `depth < 0`, while the centroid averages all surviving depths. `PhysicsConstraint.init` (`PhysicsSolver.swift`) already set `correction = (hit.depth − slop) * 0.85` so the position pass allowed negative-depth gaps to close, but left `bounce = 0` for non-blows, forcing the velocity pass to enforce `v_rel ≥ 0` even across a positive gap. Under the off-centre right-triangular wedge (without it, or with it centred, the tower slept at tick 24 even at 1 substep), 24 PGS iterations let the stack tilt slightly toward `+Z` (`~0.005 rad` by tick 12 at 1 substep). On tick 15 at 1 substep, `crate0–crate1` had only one touching `+Z` corner (`depth = +0.0029 mm`, lifting off at `+0.00138 m/s`), while the warm-started centroid (`depth = −0.4726 mm`, `23.01 N`) and opposite `−Z` corners (`−0.795` to `−0.948 mm`) held the block in mid-air and pried the single touching corner past `skin = 1 µm`. On tick 16 `crate0–crate1` opened to a `+0.0185 mm` gap (0 contacts), dropping its warm-start cache so the upper blocks free-fell (`−0.163 → −0.326 → −0.489 m/s`) and slammed back down (`101 N`), repeating every 10–12 ticks (73 partings in `solo` and 114 in `full` at 1 substep; 69 in `solo` at 2). Raising `positionIterations` to 24 or 48 pushed the touching corner closer to `slop` and toppled the tower (`2.6–3.3 m`), and raising `velocityIterations` to 64 alone still failed `solo` at 1 substep (`0/40`, rest 539, drift `0.086 m`).

With `stacked`, `PhysicsConstraint.init` sets `bounce = hit.depth / duration` instead of `0` on non-blows (`speed ≥ −max(blowSpeed, supportSpeed)`) whenever `mayCarry && face && (a.shape != nil || b.shape != nil) && hit.depth < 0 && duration > 0`. Hovering rows on an already-touching, slow-closing general flat face patch can then close their own gap within the slice without pushing in mid-air, while preserving feature identity and warm-start continuity. Fast blows still keep `−speed * restitution`, gap-crossing landings (`!mayCarry`) and zero-length CCD slices stay on `0`, and no substep-count cutoff is used. Keeping the rule on `ContactPatch.general` flat face patches (`face && (a.shape != nil || b.shape != nil)`) was chosen from measured alternatives at 4 substeps:

- **Unconditional `depth < 0`** raised `pile` (`k 0–239`) from `477.0 / 513.4` to `513.5 / 551.7`, regressed an unyawed (`yaw = 0`) hull stack at 4 substeps (`0/10`, `>600`, drift `0.176 m`) because `carried`'s `slop / duration` face floor dropped touching corners while a hovering centroid stayed cached, and shifted `DistanceJointGoldenTests`.
- **Gating on `mayCarry` alone (all patches)** restored the unyawed hull stack (`10/10`) and `DistanceJointGoldenTests` and flattened `pile` across 480 runs (`499.0 / 524.2` vs `492.0 / 525.2`), but on 2-point non-face contacts raised `bridge` (60 runs: `936.0 → 1,266.5` median, `60/0/0` later, tick-300 kinetic energy `1.30 → 12.69 J`) and `field` (240 runs: `1,104.5 → 1,146.0` median, `+41.5`, 95% CI `[+12.0, +75.5]`).
- **Adding `face && massA > 0 && massB > 0` (including `BoxTest` pairs)** left `field` bit-identical (`968.5 / 1,067.0`) and improved `bridge`'s 60-run mean (`968.0 → 918.0`), but eroded `carried` warm-start retention on box-box patches in `pile` (480 runs: `525.2 → 545.9` mean, `+20.7`, 95% CI `[+0.9, +41.3]`) and box-limbed `ragdolls` (960 runs: `190.3 → 204.2` mean, `+13.9`, 95% CI `[+3.9, +25.8]`, runs `> 800`: `4 → 11`, `1/960` awake at 3,000, sleeping at 3,531).
- **Adding `face && (a.shape != nil || b.shape != nil)` (shipped)** keeps `BoxTest` and 2-point patches untouched (leaving 16 of 20 benchmark scenes, `pile`, `field`, `bridge`, all three `ragdolls` sweeps, and `Courier` bit-identical) while fixing every hull-stack substep and improving `landscape` and `mound`.

Across 40 gravity perturbations (`g · (1 + k · 10⁻⁶)`, `k = 0..39`, 600-tick limit; pass requires asleep, drift `< 0.02 m`, speed `< 0.002 m/s`, tilt `|Δpitch| + |Δroll| < 0.01`):

| Substeps | Scene | Pass (`dc4aa8d` → now) | Median rest tick (`k = 0`) | Worst drift, m | Worst tilt, rad |
| ---: | --- | --- | --- | --- | --- |
| 1 | `solo` | 0/40 → **40/40** | 513 → **31** | 0.09588 → **0.00393** | 0.00377 → **0.00092** |
| 1 | `full` | 0/40 → **40/40** | >600 → **33** | 0.49118 (`k=0`: 0.45457) → **0.00564** | 0.05760 → **0.00117** |
| 2 | `solo` | 0/40 → **40/40** | >600 → **25** | 0.17943 → **0.00148** | 0.00538 → **0.00039** |
| 2 | `full` | 40/40 → **40/40** | 25 → **25** | 0.00273 → **0.00138** | 0.00134 → **0.00040** |
| 4 | `solo` | 40/40 → **40/40** | 113 → **25** | 0.01778 → **0.00070** | 0.00486 → **0.00019** |
| 4 | `full` | 40/40 → **40/40** | 25 → **25** | 0.00407 → **0.00192** | 0.00140 → **0.00046** |
| 8 | `solo` | 40/40 → **40/40** | 24 → **24** | 0.00025 → **0.00016** | 0.00016 → **0.00009** |
| 8 | `full` | 40/40 → **40/40** | 24 → **24** | 0.00034 → **0.00014** | 0.00015 → **0.00009** |

Every passing run ends at speed `0.00000 m/s` with identical rest tick across all 40 gravities. At `k = 0`, all five tested crate yaw steps (`0.00, 0.20, 0.40, 0.60, 0.785 rad`) across all five substep counts (`1, 2, 3, 4, 8`) stand and sleep within 78 ticks with drift `≤ 0.0180 m` (`25/25`).

### Primitive box-box towers and `without: [.carried]`

With `102a299` (where `stacked` covered only `ContactPatch.general`), replacing the four `.hull` crates with identical-mass/inertia primitive `.box` crates (`invM = 1.0`, `invI = (10.25641, 7.40741, 10.25641)`, `half = (0.45, 0.30, 0.45)`) still failed (`368/800` `solo` across 5 yaws × 4 substeps × 40 gravities; at `yaw = 0.4`, `solo` slept at tick `303` with `0.0436 m` drift at 1 substep and tick `463` with `0.1217 m` drift at 2 substeps, `0.102 m` at `k = 0`, and `yaw = 0.0` / `0.6` even failed `7/40` and `25/40` runs at 4 substeps). Adding `paired` (`3516098`) improved the box tower to `747/800` `solo` and `680/800` `full`, but `solo` still failed `yaw = 0.0` at 4 substeps (`31/40`, `0.0262 m`), `yaw = 0.2` at 1 substep (`0/40`, `0.0455 m`), and `yaw = 0.6` at 2 substeps (`36/40`, `0.0304 m`), while `full` failed `yaw = 0.2` (`0/40`, `0.0439 m`), `0.4` (`0/40`, `0.0333 m`), and `0.785` (`0/40`, `3.6284 m` topple) at 1 substep.

Two causes acted together:

1. **Reference-face flips in `BoxTest`.** Unlike `PhysicsClip.swift:165` (which gives face A a `0.01` cosine hysteresis over face B), `BoxTest.overlaps` selects the shallowest of the six face axes with strict `<` and `faceContacts` binds `first = test.feature < 3` and the encoded feature IDs directly to it. On `box` `yaw = 0.4` at 1 substep, `crate0–floor` and `crate1–crate2` flipped from axis `1` to `4` on tick 2 (`resumed` `14/38`), and `crate0–crate1` flipped `1 → 4` on tick 3 when `o4 − o1 = −4.647 µm` (`dot = 1.00000000`), renaming every row (`[2431, 2335, 2360] → [9727, 9629, 9640]`) and wiping its warm-start cache, with repeated flips on ticks 14–17 (`resumed` `7/38`).
2. **Missing speculative velocity target on coarse-slice `BoxTest` face patches.** Even with `paired`'s `0.1 mm` persistence skin and reference-face hysteresis, hovering box-box rows kept `bounce = 0`; the default wedge orientation passed (`800/800`), but rotating the wedge by `π/2` or `π` at 1 substep still failed (`solo` `yaw = 0.4` awake `>600` / `0.088 m`, `yaw = 0.6` toppled `448` / `3.477 m`), and removing `paired` failed without the speculative target (`480/800` `solo`).

`stacked` is extended (no new switch) with two changes, keeping `"without":"stacked,paired"` bit-identical to `487199f`:

- **Prior reference-face hysteresis (`PhysicsCollision.swift`, `PhysicsWorld.swift`).** When a primitive box-box pair's cached manifold begins with a centroid `meanSupport` face row (`(feature & (1 << 20)) == 0` and `(feature & 0x7f) == 0x7f`), `ContactPatch.boxReferenceFace(of:)` decodes its face index (`0...5`) using the single `manifolds.loads` lookup already performed for `paired` and passed on to `register`. If that face differs from `test.feature` and its axis still aligns within `0.01` cosine of `test.normal` (`|axis · test.normal| ≥ 0.99`, matching `PhysicsClip.swift:166`), `faceContacts` retains it and caps projected depths at `min(test.depth, raw)` (so a projected vertex never exceeds the pair's overlap or turns a negative `paired` skin gap positive). If the clipped patch holds fewer than three corners plus its centroid (`hits.count < 4`, e.g. a box tipped onto a 1- or 2-point edge), `faceContacts` clears `hits` and falls back to `test.feature`.
- **Coarse-slice box-box speculative target (`PhysicsSolver.swift`).** `PhysicsConstraint.init` applies `bounce = hit.depth / duration` to `mayCarry && face` hovering rows when `a.shape != nil || b.shape != nil || drive * drive > 0.005` (the existing `clear` / `carryClear` saturation threshold `0.5 × (0.1 m/s)²`, true at 1 and 2 substeps under standard gravity where `g · dt > 0.0707 m/s`, and false at 4 and 8 substeps so default-substep `pile`, `ragdolls` and `bridge` solver behaviour stays unchanged).

Measured alternatives rejected before selecting the above:

- **Unconditional face-A hysteresis (`|n_A · n| ≥ |n_B · n| − 0.01` without prior cache)** flipped 2-point `crate–plank` contacts on `bridge` from plank to crate on landing, raising `bridge` 60 from `936.0 / 968.0` to `1,065.0 / 1,064.6` (`60/0/0` later on `102a299`).
- **SAT-axis overlap bias (`overlap < depth − margin` in `BoxTest.overlaps`)** left `bridge` flat (`936.0 / 965.8`) but kept tilted dynamic crate normals over the static floor normal on `field`, raising `field` 60 from `968.5 / 1,067.0` to `1,168.5 / 1,200.7` on `102a299`.
- **Prior-face hysteresis without the `hits.count < 4` revert** left a divergent `ragdolls` seed (`k = 2,567`, rest `144` → `4,399`) awake past tick 3,000 when a tilted limb kept a stale reference face; requiring `hits.count ≥ 4` restores `k = 2,567` to tick `144` and `0/5,760` awake.
- **Unconditional `mayCarry && face` speculative target at 4 substeps** shifted 11/20 benchmark scenes (including `bridge` and `ragdolls`), re-exposing the `pile`/`ragdolls` `carried` retention loss noted above.

Across all 5 yaw steps (`0.00, 0.20, 0.40, 0.60, 0.785 rad`), 4 substep counts (`1, 2, 4, 8`), and 40 gravity perturbations (`k = 0..39`, 600-tick limit; drift `< 0.02 m`, speed `< 0.002 m/s`, tilt `< 0.01`), on the combined 21-switch state (`3516098` → now):

| Yaw | Sub | Box `solo` pass (`3516098` → now) | `solo` max rest / worst drift | Box `full` pass (`3516098` → now) | `full` max rest / worst drift |
| ---: | ---: | --- | --- | --- | --- |
| 0.000 | 1 | 40/40 → **40/40** | 40/0.0104 → **45/0.0062** | 40/40 → **40/40** | 44/0.0138 → **35/0.0086** |
| 0.000 | 2 | 40/40 → **40/40** | 39/0.0023 → **25/0.0021** | 40/40 → **40/40** | 30/0.0042 → **25/0.0023** |
| 0.000 | 4 | 31/40 → **40/40** | 129/0.0262 → **67/0.0172** | 40/40 → **40/40** | 66/0.0076 → **42/0.0078** |
| 0.000 | 8 | 40/40 → **40/40** | 25/0.0002 → **24/0.0004** | 40/40 → **40/40** | 25/0.0021 → **24/0.0005** |
| 0.200 | 1 | 0/40 → **40/40** | 302/0.0455 → **31/0.0038** | 0/40 → **40/40** | 305/0.0439 → **31/0.0038** |
| 0.200 | 2 | 40/40 → **40/40** | 55/0.0078 → **25/0.0013** | 40/40 → **40/40** | 25/0.0036 → **25/0.0010** |
| 0.200 | 4 | 40/40 → **40/40** | 25/0.0026 → **66/0.0092** | 40/40 → **40/40** | 89/0.0158 → **66/0.0099** |
| 0.200 | 8 | 40/40 → **40/40** | 25/0.0021 → **25/0.0002** | 40/40 → **40/40** | 25/0.0012 → **24/0.0001** |
| 0.400 | 1 | 40/40 → **40/40** | 34/0.0072 → **31/0.0028** | 0/40 → **40/40** | 142/0.0333 → **31/0.0033** |
| 0.400 | 2 | 40/40 → **40/40** | 45/0.0057 → **25/0.0011** | 40/40 → **40/40** | 25/0.0023 → **25/0.0010** |
| 0.400 | 4 | 40/40 → **40/40** | 25/0.0035 → **67/0.0097** | 40/40 → **40/40** | 66/0.0110 → **68/0.0099** |
| 0.400 | 8 | 40/40 → **40/40** | 25/0.0021 → **25/0.0020** | 40/40 → **40/40** | 25/0.0006 → **24/0.0001** |
| 0.600 | 1 | 40/40 → **40/40** | 35/0.0104 → **33/0.0032** | 40/40 → **40/40** | 36/0.0085 → **31/0.0030** |
| 0.600 | 2 | 36/40 → **40/40** | 262/0.0304 → **25/0.0010** | 40/40 → **40/40** | 41/0.0050 → **25/0.0011** |
| 0.600 | 4 | 40/40 → **40/40** | 71/0.0113 → **68/0.0100** | 40/40 → **40/40** | 25/0.0010 → **78/0.0107** |
| 0.600 | 8 | 40/40 → **40/40** | 25/0.0006 → **25/0.0002** | 40/40 → **40/40** | 25/0.0003 → **24/0.0001** |
| 0.785 | 1 | 40/40 → **40/40** | 41/0.0125 → **31/0.0033** | 0/40 → **40/40** | 487/3.6284 → **31/0.0035** |
| 0.785 | 2 | 40/40 → **40/40** | 115/0.0151 → **25/0.0011** | 40/40 → **40/40** | 63/0.0107 → **25/0.0013** |
| 0.785 | 4 | 40/40 → **40/40** | 25/0.0029 → **71/0.0084** | 40/40 → **40/40** | 25/0.0039 → **70/0.0096** |
| 0.785 | 8 | 40/40 → **40/40** | 25/0.0020 → **25/0.0020** | 40/40 → **40/40** | 24/0.0004 → **25/0.0021** |
| **Total** | | **747/800 → 800/800** | **302/0.0455 → 71/0.0172** | **680/800 → 800/800** | **487/3.6284 → 78/0.0107** |

Every passing run ends at speed `0.0000 m/s` (worst tilt `0.0056 rad` `solo`, `0.0066 rad` `full`). The `.hull` tower stays `800/800` `solo` (`maxR = 83`, worst drift `0.0186 m`) and `800/800` `full` (`maxR = 51`, worst drift `0.0098 m`). Across all four 90° wedge rotations (`0, π/2, π, 3π/2`) × 5 yaw steps at 1 substep (`k = 0`), both `box` and `hull` pass `20/20` `solo` and `20/20` `full` (`30–51` ticks, `0.002–0.010 m`); resting the `box` tower on a same-size `0.9 × 0.6 × 0.9` static box also passes `4/4` (`34 / 0.0045 m` at 1 substep vs `>600 / 0.1974 m` before). Without `paired`, the `box` tower still passes `800/800` `solo` (`maxR = 121`, `0.0175 m`), while `full` drops `crate2–crate3` across a `7.8 µm` tick-2 cold-start gap on 1-substep X-sorted runs (`640/800`) because `spread.x > spread.y` sorts `crate2` ahead of `crate0`.

**Why `stacked` inherently requires `carried` at 1 substep.** Between two equal-gravity dynamic bodies, `driven = a.external.velocity − b.external.velocity` cancels to `bias = 0`, so `supportSpeed = slop / Game.timeStep = 0.0006 m/s`. With `carried` on (`hull`, 1 substep, `yaw = 0.4`), cached normal loads converge to the true resting weights (`49.0 / 39.2 / 29.4 / 19.6 / 9.8 N`) by tick 3 (`49.3 / 39.4 / 29.5 / 19.1 / 9.5 N`) and `wz` peaks at `+0.00503` (tick 9). With `without: [.carried]`, `PhysicsConstraint.load` refuses to store or raise any newly loaded `+Z` corner closing faster than `0.0006 m/s` (`steady == false`), while still lowering unloading `−Z` corners. Total cached weight therefore ratchets monotonically downward over ticks 1–8 (`crate0–crate1`: `36.7 → 36.4 → 36.9 → 35.9 → 35.1 → 35.0 → 34.1 N`; `crate1–crate2`: `27.4 → 26.2 → 24.8 → 24.4 → 23.5 → 22.3 N`; `crate2–crate3`: `18.2 → 13.2 → 13.2 → 13.2 → 12.7 → 10.1 N` — nearly halved), trapping `+Z` corners in a cold start every `16.7 ms` slice so 24 PGS iterations cannot hold the wedge's overturning torque (`wz` diverges `+0.00051 → +0.01592` by tick 12). On the combined 21-switch state with `without: [.carried]` (`yaw = 0.4`), `hull solo` stays awake past tick 600 at 1 substep (`1.98 m` drift; `2` substeps: `93 / 0.038 m`) and `box solo` stays awake past tick 600 at 1 substep (`0.547 m` drift; `2` substeps: `99 / 0.0124 m`, already within `0.02 m`), while `full` (`hull`) sleeps at `242` (`0.115 m`). Bypassing the `steady` load-raise guard when `carried` is off would violate `without: [.carried]`'s contract.

`StackedContactsTests` checks `PhysicsConstraint`'s speculative velocity target (including coarse vs fine primitive box-box slices, `stacked: false`, `depth ≥ 0`, `face: false`, `duration == 0`, `!mayCarry`, and fast-blow restitution), `ContactPatch.boxReferenceFace` and `faceContacts` hysteresis (retention within `0.01` cosine, depth cap at `test.depth`, revert on `< 4` hits, and revert beyond `0.01` cosine even when `hits.count ≥ 4`), the `hull` `solo`/`full` tower (`320` runs), and the primitive `box` `solo`/`full` tower across all 5 yaws × 4 substeps × 40 gravities (`1,600` runs) plus `without: [.stacked]` regressions.

## Coupled stops and pinched pairs

At commit `dc4aa8d` (all seventeen corrections), running box-limbed `ragdolls` over `k = 0..2,879` (2,880 gravities per config) left `0/2,880` awake with all seventeen on (`9` runs `≥ 1,000` ticks, max `2,822` at `k = 1,093`, median `170.0`, mean `189.6`) and `1/2,880` awake with `shared` and `meshCorners` left out (`k = 1,478` in `k = 960–1,919`, `66/88` asleep; `9` runs `≥ 1,000`, median `171.0`, mean `192.7`). Tracing `k = 1,478` and the slowest surviving tails showed two distinct, orthogonal substep-alternating mechanisms:

1. **Unprojected speculative rigid stops.** On `k = 1,362` (`without: [.shared, .meshCorners]`, `2,244` ticks; also `k = 1,267` at `2,341`, `k = 2,699` at `2,739`, and mirror-image `doll6.armL` on `k = 1,861` at `2,335` with all seventeen on), the isolated 11-body `doll4` island stays awake with zero parting contacts. `doll4.armR` (2 kg box resting on floor contacts `f = 8216` and `f = 8193`) alternates every substep between its shoulder twist stop (`slot 3`, limit `±0.80 rad`) and cone stop (`slot 4`, `1.30 rad`), flipping loads `0 ↔ −2.22 N·m` (`slot 3`), `−7.54 ↔ 0 N·m` (`slot 4`), `26.31 ↔ 39.72 N` (`f = 8216`), and `136.89 ↔ 145.68 N` (`f = 8193`, with post-solve normal velocity flipping `−0.00710 ↔ +0.00306 m/s`). On the even substep (`twist = +0.80458 rad`, `gap = −4.58 mrad`), `slot 3` sets `projects = true` (`correction = −0.00422 rad`); because the forward position pass solves contacts before mechanisms, the shoulder turn (`angShift.x = +0.005514 rad`) clears the stop to `twist = +0.79875 rad` (`gap = +1.25 mrad`) while pressing `f = 8193` down (`shN = −0.000011 m` vs `cor = +0.000215 m`, leaving `d = +0.000473 m`). On the odd substep (`gap > 0`), `JointRow.limit` (`JointRows.swift`) built `slot 3` speculatively in velocity (`bias = −0.3012 rad/s`, letting `ωx` whip to `−0.31226 rad/s`) but left `projects = false` in position, so `f = 8193` (`cor = +0.000394 m`) rolled `armR` unchecked by `angShift.x = −0.004335 rad` straight back past `0.80 rad`.
2. **Zero-skin transient parting between pinched dynamic boxes.** On the awake `k = 1,478` run (`without: [.shared, .meshCorners]`, 22 bodies awake: `doll4` + `doll6`, not `doll4.armR`; also `k = 2,418`, `570`, `344` and all-on `k = 1,093`, `1,148`, `1,557`, `792`), `doll4`'s legs (`thighR` 8 kg, `shinR` 4 kg, `thighL`, `shinL`) pinch `doll6.forearmR` (1.5 kg) onto the floor (`f = 8856`, `8833`). At tick `2,001`, substep `0`, `doll4.thighR <-> doll6.forearmR` (`f = 1048751`, edge-edge, `d = +0.00043 m`) arrives cold, solves to `74.87 N` with a positive residual (`postN = +0.00815 m/s`, so `carried` does not fire and drops the load), `doll4.shinR <-> doll6.forearmR` (`f = 1048749`) solves to `66.50 N` (`postN = −0.00026 m/s`, dropped), and `doll6.forearmR <-> floor` jumps from `11.87 + 21.29 N` to `84.74 + 53.47 N` (`CARRY`). Because the forward position pass solves floor contacts first and `doll4–doll6` contacts last, `thighR–forearmR` shifts past its overlap (`shN = +0.00048 m > d = +0.00043 m`, leaving `0.05 mm` of clearance plus `+0.00815 · dt = 0.034 mm` drift). Because `BoxTest.overlaps` (`PhysicsCollision.swift`) rejected `overlap < 0`, `thighR–forearmR` vanishes on substep `1` (and both `thighR` and `shinR` vanish on substep `3`), `forearmR–floor` unloads (`138.2 → 86.9 → 128.5 → 32.2 N`), and the legs fall back in to repeat the cycle.

Mid-run snapshot ablation across 12 `dc4aa8d` slow/awake runs (ticks after snapshot to sleep; `600+` remains awake; snapshots taken at tick `1,500` for `1478n`, `1,200` for `1362n`, `2418n`, `1093a`, `2699a`, `1267a`, `1861a`, `1148a`, `1,000` for `1557a`, and `800` for `570n`, `344n`, `792a`):

| Variant | `1478n` | `1362n` | `2418n` | `570n` | `344n` | `1093a` | `2699a` | `1267a` | `1861a` | `1148a` | `1557a` | `792a` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `dc4aa8d` (base) | 600+ | 600+ | 600+ | 553 | 509 | 600+ | 600+ | 600+ | 600+ | 600+ | 600+ | 408 |
| 48 vel / 20 pos iters | 600+ | 30 | 24 | 22 | 2 | 34 | 10 | 15 | 35 | 22 | 19 | 22 |
| Speculative stop proj. only | 600+ | 25 | 600+ | 600+ | 509 | 600+ | 11 | 11 | 29 | 600+ | 600+ | 495 |
| Box-box 0.1 mm skin only | 20 | 600+ | 24 | 21 | 2 | 6 | 600+ | 600+ | 600+ | 22 | 19 | 22 |
| Both (`paired`, dyn-dyn cached) | 25 | 25 | 24 | 21 | 2 | 6 | 15 | 11 | 29 | 22 | 19 | 22 |

With `paired`, both halves are fixed directly:

1. **Speculative rigid stop projection (`JointRow.limit`, `JointRows.swift`).** When a rigid stop or swing cone (`MechanismLink.build`, `JointLink.swift`, gated by `MechanismState.projectsStops = changes.paired`) is built speculatively (`gap ≥ 0`), it also sets `projects = true`, `correction = low ? −gap : gap`, and the matching unilateral bound (`shiftLower = 0` or `shiftUpper = 0`), mirroring `PhysicsConstraint.project` for negative-depth contacts. Non-crossing shifts do zero work; a contact shift that would push past the stop is clamped at it, and `MechanismRows.answer` keeps the joint's locks satisfied at once.
2. **Cached dynamic-dynamic persistence skin (`BoxTest.overlaps`, `PhysicsCollision.swift`; `ContactPatch.general`, `PhysicsNarrowphase.swift`; `PhysicsWorld.simulate`, `PhysicsWorld.swift`).** When `changes.paired` is on, an awake dynamic-dynamic pair (`!sleeping`, `bodies[slot(i)].inverseMass > 0 && bodies[slot(j)].inverseMass > 0`) that is either box-box (`shape == nil && radius == 0`) or a non-mesh convex pair going through `ContactPatch.general` (`(a.shape != nil || b.shape != nil) && a.mesh == nil && b.mesh == nil`) and already holds a kept contact load (`!manifolds.loads(ManifoldCache.key(i, j)).isEmpty`) keeps `overlap ≥ −min(ContactPatch.persistenceSkin, 0.5 · margin)` (for `general`, `skin = max(scale.skin, min(persistenceSkin, scale.margin * 0.5))`, applied to both the compound piece-pair reach check and `ConvexContacts.collide`), where `persistenceSkin = 0.0001 m`. Capping at half `margin` keeps the closest vertices even on thin boxes and shapes (on every ragdoll limb and bridge plank `0.5 · margin ≥ 0.1 mm`). Cold pairs, sleeping pairs, triggers (which never enter `manifolds`), swept casts (`travel != .zero`), triangle meshes, primitive sphere-sphere/sphere-box pairs, and dynamic-static pairs are untouched. Leaving `paired` out disables both changes and reproduces `487199f` plus `stacked` bit for bit (and leaving `stacked` and `paired` out reproduces `487199f` bit for bit).

Extending the skin beyond `BoxTest` to `ContactPatch.general` fixes the same zero-skin parting mechanism on capsule-limbed ragdolls. With the skin limited to box-box pairs, speculative rigid stop projection still diverged `ragdolls` (capsule limbs) at tick `1` when overlapping `doll5.shinL <-> doll7.shinR` (`d = +0.038425 m`) clamped `doll5.shinL`'s straight knee (`cor = −0.05000 rad`, `sh = +0.05618 rad`), and six runs landed in slow tails (`k = 653` at `2,038` ticks on `487199f + stacked`, `k = 105` at `817`, `k = 168` at `807`, `k = 330` at `763`, `k = 119` at `621`, and `k = 0` at `2` substeps at `466`, above `ContactPartingTests`'s `400`-tick bound; pooled `k = 0–959` mean rose `172.08 → 176.82`). Because `PairScale.skin` is `min(1e-6, feature · 1e-5)` (`0.5 µm` on a `0.10 m` shin capsule), a pinched capsule pair `doll0.shinR <-> doll4.thighL` (`feature = 0`) parted every third substep across `13–32 µm` transient shifts: on `k = 653` at tick `1,500`, `s = 0` drops the pair (`doll0.shinR <-> floor` falls `192.4 → 68.4 N`), `s = 1` arrives cold (`d = +0.000359 m`, `preN = −0.03044 m/s`, `sN = 186.3 N` `CARRY`, `shN = +0.000313 m`, floor jumps `68.4 → 174.9 N`), `s = 2` warm-starts (`d = +0.000049 m`, `sN = 152.2 N`, `postN = +0.00198 m/s`, `shN = +0.000054 m > d`, leaving `5 µm` position clearance plus `8 µm` drift `= 13 µm > 0.5 µm`), and `s = 3` vanishes again (`floor` drops `174.9 → 59.3 N`). `k = 105` at tick `500` repeats the same pair (`s = 0`: `d = +0.000025 m`, `shN = +0.000032 m`, `postN = +0.00593 m/s` → `32 µm` clearance; `s = 1` missing; `s = 2` cold `d = +0.000406 m`, `sN = 180.5 N` dropped because `postN = +0.00241 m/s > 0`), and on `k = 0` at `2` substeps (`t = 300`) the same pair hovers at `d = +0.000003 m`. Forking all six runs mid-cycle (ticks after fork to sleep):

| Capsule run (fork tick) | Box-only `paired` | `without: [.paired]` | With `ContactPatch.general` skin |
| --- | ---: | ---: | ---: |
| `k = 653` (`1,500`) | 538 | 547 | 14 |
| `k = 105` (`500`) | 317 | 317 | 19 |
| `k = 168` (`500`) | 307 | 309 | 24 |
| `k = 330` (`400`) | 363 | 363 | 24 |
| `k = 119` (`350`) | 271 | 440 | 24 |
| `k = 0`, 2 substeps (`250`) | 216 | 336 | 26 |

Alternatives rejected during testing:
- *Relaxing `carried` to positive residuals, load averaging (0.5×), or warm-start damping (0.8×) / dropping speculative limit warm starts*: relaxing `carried` left `1478n` and Class-1 runs at `600+` because `thighR–forearmR` physically vanishes on odd substeps; damping or zeroing speculative warm starts left all 12 snapshots at `600+`.
- *Symmetric Gauss-Seidel / reversed position sweeps*: raw row reversal puts `meanSupport` centroids after face corners and keeps `stack` awake; placing mechanisms before contacts on odd iterations raises `ragdolls` joint drift from `0.30 mm` to `12.3 mm`; patch-preserving reversal left 2 runs `≥ 1,000` in `k = 0..959` (`max = 1,444`) and tripled `piles` velocity iterations (`7.44 → 23.12`).
- *Cached or unconditional skin on dynamic-static box-box pairs*: giving `min(0.1 mm, 0.5 · margin)` to dynamic-static pairs too slowed `sprung` at 1 substep (`chain0` against its static rail) from `1,088` to `1,217` ticks, past `SpringSweepTests`'s `1,200`-tick bound, whereas restricting the persistence skin to dynamic-dynamic pairs leaves `sprung` at 1 substep (`1,088`, checksum `aca8d11aca6bf719`), `mill` at 1 substep (`31`, `eb678ad8e99d616`), `stack`, `piles`, `cart`, `rollers`, `loaded` and `field` bit-identical.
- *Also extending the persistence skin to primitive sphere-sphere and sphere-box pairs*: tested alongside `ContactPatch.general`, it slightly worsened capsule `ragdolls` `k = 0–239` (`160.0 / 167.3`, max `912` at `k = 230`, vs `158.0 / 164.4`, max `406`) and perturbed box ragdolls and `pile` without fixing any parting cycle, so primitive sphere pairs stay untouched.

`PairedSettlingTests` checks speculative rigid stop projection in `JointRow.limit` (no impulse when idle, exact clamping when crossing, velocity-only when disabled), `ContactPatch.intersect`'s `min(0.0001 m, 0.5 · margin)` persistence skin on both boxes (including the tighter cap on 1 cm thin boxes) and capsules, `PhysicsWorld.simulate`'s gating (kept only for cached awake dynamic-dynamic pairs across a 0.05 mm gap, never for cold pairs, dynamic-static pairs, or `without: [.paired]`), sleep from tick 0 on box `k = 1,478` (`without: [.shared, .meshCorners]`, `146`), `k = 1,362` (`without: [.shared, .meshCorners]`, `146`) and `k = 1,093` (all twenty-one, `207`), sleep from tick 0 on capsule `k = 653` (`141`) and `k = 0` at 2 substeps (`133`), mid-run recovery from tick-1,500 forks on both `k = 1,478` and `k = 1,362` while the `without: [.paired]` controls stay awake, bit-identity on ten benchmark scenes for both `without: [.stacked, .paired]` (`487199f`) and `without: [.paired]` (`487199f + stacked`), and the four combined 120-tick pins (`shapes`, `landscape`, `scatter`, `mound`). Because the non-mesh convex skin also bridges `crate0–crate1`'s `0.0185 mm` parting gap when `stacked` alone is left out (moving `soloOff1` `513 → 122`, `fullOff1` `nil → 133`, `soloOff2` `nil → 25`), `StackedContactsTests`'s historical regression checks pass `without: [.stacked, .paired]` (reproducing `513`, `nil`, `nil`), while all `40/40` `solo` and `full` hull-tower checks run with all twenty-one corrections on. `ContactPartingTests` updates its stale `without: [.parted]` control to omit `.parted` and every correction after it (`beforeParted`, restoring the pre-`parted` `33/88` asleep control past tick `1,500`).

## Benchmark

Four scenes were added to `physicsBenchmark`:

- `mill`: fourteen blades, 2 m by 1 cm, on 400 N·m motors asking 60 rad/s, seven on the motor's hinge and seven fixed to a hub, each with a 2 cm post in its path at the same angle. It sleeps once every blade has stopped at its post. Hardest at one substep.
- `rollers`: thirty-two balls, capsules and cylinders sent rolling at 1 to 3 m/s or spinning in place on cloths with `rolling` 0.05 and 0.02, and eight balls on two ramps of tangent 0.03 and 0.08 over the 0.05 cloth.
- `sprung`: thirty-six bodies that springs push at thin things. Eight plates and twelve blades, all a centimetre thick, at two-centimetre walls and posts, four slabs at a floor, and two chains of four sprung links swung onto a rail. The springs run from 5 Hz to 10,000 Hz and from 10³ to 10¹⁵.
- `loaded`: twenty-eight bodies on a rubber mat with no coefficient set: twelve balls and four drums of stone, wood, metal and rubber rolling at 1 m/s, two rubber balls of one size and 5 and 300 kg, and two boards of 20 and 400 kg, each carried on four rubber balls.

### Extending `stacked` for box-box stacks, against `3516098`

Release build (`-c release -Xswiftc -enable-testing`), Apple M5 Ultra, 16 December 2026, default solver settings (4 substeps, 24 velocity and 10 position iterations), one thread, comparing untouched `3516098` (all 21 switches before extending `stacked`) against the extended `stacked` (still 21 switches). Thirteen of twenty benchmark scenes (`stack`, `chain`, `scatter`, `bridge`, `ragdolls`, `ragdolls, capsule limbs`, `cart`, `crowd`, `crowd, capsule limbs`, `mill`, `rollers`, `sprung` and `loaded`) are bit-identical at 120 ticks. Only the seven below move (rest ticks over 3,000 ticks; checksums at 120 ticks):

| Scene | Rest tick, `3516098` → now | Checksum at 120, `3516098` | Now (all 21) | `without: paired` (if moved) |
| --- | --- | --- | --- | --- |
| pyramid | 29 → 29 | `4949735a61099180` | `51279ceaf493d213` | `ff8e441cd960547a` |
| pile | 431 → 964 | `3c194b919e3cde76` | `c876d468ca79fbfa` | `986e30aafc957488` |
| shapes | 410 → 377 | `86b18ec633510c1a` | `c6642328b7c001e2` | `956f2db5d541b7c` |
| landscape | 677 → 1389 | `788dad339e90e371` | `851b34f7e15542bb` | `db5cdc2f941ccf99` |
| piles | 28 → 28 | `a59047a2b1e5b51c` | `da15ef81f4aa2ead` | — |
| mound | 580 → 532 | `bf6c35fe40b45d04` | `8294a659681f91a4` | `cd41e9a308f37aa3` |
| field | 962 → 941 | `b5abfc41f282a0bb` | `60ba527d4dbddf7a` | — |

`"without":"stacked,paired"` still reproduces every `487199f` and `dc4aa8d` 120-tick checksum bit for bit (`10/10` in `PairedSettlingTests`, `6/6` in `PhysicsChangesTests`), and `"without":"all"` still reproduces every checksum from before all twenty-one corrections. At `k = 0`, `mill` (1 substep: `31`), `sprung` (1 substep: `1,088`), `Courier` (`170`; 40-gravity sweep `med = 172.0`, `max = 223`, `0/40` awake), and `DistanceJointGoldenTests` are unchanged; at 1 substep, `pyramid` drops to tick `50` and `stack` stays at `55`. On `landscape` `k = 0` (`677 → 1,389`), only capsule `b065` stays awake past tick 600, slowing smoothly (`0.266 m/s` at 600, `0.191 m/s` at 900, `0.110 m/s` at 1,200) until resting at `1,389`; `CornerSpinTests` raises its single-seed cap from `1,200` to `1,800`.

**Paired sweeps against `3516098`** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000, default 4 substeps; 4,000-draw paired bootstrap 95% CIs, seed `12345`; `0 / 8,700` awake):

| Sweep | Runs | Med (`3516098` → now) | Mean (`3516098` → now) | ΔMed [95% CI] | ΔMean [95% CI] | L/E/T | Max | Awake |
| --- | ---: | --- | --- | --- | --- | --- | --- | --- |
| ragdolls (all on) | 2,880 | 167.0 → 167.0 | 174.68 → 174.66 | +0.0 [−1.0, +1.0] | −0.02 [−1.57, +1.59] | 780/787/1313 | 927 → 1,408 | 0 → 0 |
| ragdolls (`-shared,-meshCorners`) | 2,880 | 167.0 → 166.0 | 174.69 → 173.98 | −1.0 [−1.0, +1.0] | −0.72 [−1.94, +0.47] | 753/764/1363 | 819 → 675 | 0 → 0 |
| ragdolls, capsule limbs | 960 | 158.0 → 158.0 | 164.87 → 164.87 | +0.0 [+0.0, +0.0] | +0.00 [+0.00, +0.00] | 0/0/960 | 447 → 447 | 0 → 0 |
| pile | 480 | 498.0 → 491.5 | 525.38 → 535.27 | −6.5 [−19.5, +13.0] | +9.89 [−8.99, +28.29] | 251/228/1 | 1,637 → 1,342 | 0 → 0 |
| shapes | 480 | 419.5 → 423.0 | 451.36 → 450.91 | +3.5 [−8.0, +13.5] | −0.46 [−13.39, +11.85] | 186/186/108 | 1,638 → 1,173 | 0 → 0 |
| landscape | 480 | 629.0 → 646.0 | 727.91 → 756.15 | +17.0 [−19.0, +54.5] | +28.24 [−12.23, +69.04] | 253/225/2 | 2,171 → 2,487 | 0 → 0 |
| mound | 240 | 464.5 → 469.5 | 502.05 → 506.58 | +5.0 [−15.0, +30.0] | +4.54 [−24.07, +33.43] | 121/119/0 | 1,288 → 2,048 | 0 → 0 |
| field (`k 0–59`) | 60 | 966.5 → 1,124.5 | 1,066.07 → 1,178.68 | +158.0 [−2.5, +208.0] | +112.62 [+30.38, +196.63] | 38/22/0 | 1,552 → 1,871 | 0 → 0 |
| field (`k 60–239`) | 180 | 1,118.0 → 1,007.5 | 1,134.83 → 1,074.86 | −110.5 [−174.5, −7.0] | −59.97 [−98.71, −19.77] | 77/102/1 | 1,918 → 1,866 | 0 → 0 |
| field (pooled `0–239`) | 240 | 1,101.5 → 1,055.5 | 1,117.64 → 1,100.82 | −46.0 [−128.0, +26.0] | −16.83 [−53.40, +21.00] | 115/124/1 | 1,918 → 1,871 | 0 → 0 |
| bridge | 60 | 1,101.0 → 1,101.0 | 1,090.33 → 1,089.53 | +0.0 [−1.5, +0.0] | −0.80 [−2.40, +0.00] | 0/1/59 | 1,399 → 1,399 | 0 → 0 |

Every pooled 95% CI spans zero. On `ragdolls` (all on), the lone run `≥ 1,000` is `k = 1,112` (`146 → 1,408`; `k = 2,547` stays at `927`), and forking `k = 1,112` at tick 600 without `stacked` stays awake past tick 3,000 (confirming `stacked` settles that chaotic pose rather than sustaining a cycle). On `ragdolls` (`-shared,-meshCorners`), `0/2,880` exceed `675` (`max = 675` at `k = 766`, down from `819`). On `field`, the `+158.0 / +112.62` shift on the small bimodal `k 0–59` slice reverses on fresh `k 60–239` (`−110.5 / −59.97`), leaving pooled `0–239` slightly faster (`−46.0 / −16.83`, runs `≥ 1,000` `149 → 131`).

**Dedicated least-of-5 timing** (`3516098` → clean extended `stacked`, 600 ticks, alternating binaries, load average `11.19 → 9.18` on 36 cores): `stack` `0.466 → 0.411 ms/tick` (`−11.8%` wall, bit-identical `vit 22.27`, `42.6` rows/slice), `pyramid` `4.125 → 2.759` (`−33.1%`, `vit 14.03 → 4.68`, `resumed 0.876 → 0.954`), `piles` `17.842 → 19.073` (`+6.9%`, `rest 28`, `resumed 0.925 → 0.955`; 10 identical brick columns retain a 6-row micro-yawed patch so max-island `vit` reports `7.44 → 23.12`), `shapes` `7.617 → 7.699` (`+1.1%`, `rest 410 → 377`), `landscape` `13.171 → 7.244` (`−45.0%`, `rows 514.1 → 259.9`), `mound` `18.438 → 13.727` (`−25.6%`, `rest 580 → 532`), `scatter` `65.661 → 65.773` (`+0.2%`, `−0.1%` CPU), `field` `3.084 → 3.058` (`−0.8%`), `pile` `5.526 → 5.598` (`+1.3%`, `rows 412.4 → 438.6`), and `ragdolls` `2.982 → 3.003` (`+0.7%`, bit-identical `vit 21.65`, `558.3` rows/slice).

**What extending `stacked` does to the 14 bundled examples** (replayed through `AgentSession` against `3516098`, all 14 `errs = 0`): 12 of 14 (`smoke`, `stormwatch-shots`, `USDRoundTrip` including all exported files, `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact`, `traverse`, `ContactAudio`, `ImmersedAudio`, `Animation/RagdollFall` and `Animation/BouncingBall`), plus `Examples/foundry.scene.json` (restored with `git checkout` afterward), are byte-identical to `3516098`. Only two differ: `foundry` (3 lines: `contacts` `62 → 60` at tick 100, `63 → 62` at tick 232, and a `~6 × 10⁻⁸ m` position / `~5 × 10⁻⁸ rad` pitch shift on line 101) and `stormwatch-replay` (7 lines: tick 460 `Coal bin` `tangentSpeed` drops `7.7 × 10⁻¹⁰ → 6.2 × 10⁻¹²` and `rollingSpeed` `1.3 × 10⁻⁹ → 0`, and post-break contact counts rearrange at ticks `517..1110`: `96 → 96`, `79 → 73`, `75 → 74`, `75 → 77`, `72 → 75`, `71 → 67`, with `lastFootfall` at tick 729 byte-identical).

### The last one, against `rolled`, `downslope` and `stacked`

Release build (`-c release -Xswiftc -enable-testing`), Apple M5 Ultra, 16 December 2026, default solver settings, one thread, all in one binary, before being `"without":"paired"` (`487199f` plus `stacked`). Rest ticks over 3,000 ticks; checksums at 120 ticks. `"without":"stacked,paired"` matches every `487199f` and `dc4aa8d` 120-tick checksum below bit for bit (20 of 20), and `"without":"paired"` matches `487199f + stacked` bit for bit (20 of 20, differing from `487199f` only on `shapes`, `landscape`, `scatter` and `mound`). Ten of twenty scenes (`stack`, `chain`, `scatter`, `cart`, `piles`, `field`, `mill`, `rollers`, `sprung` and `loaded`) are unchanged by `paired` and bit-identical through 3,000 ticks; the other ten are moved by `paired`.

| Scene | Rest tick, `487+stacked` → now | Checksum at 120, `487199f` | `487+stacked` | Now (all 21) | Moved at 120 |
| --- | --- | --- | --- | --- | --- |
| stack | 38 | `9b7fe24d997c489b` | the same | the same | nothing |
| pyramid | 29 | `aa8392a7a400b024` | the same | `4949735a61099180` | paired |
| chain | never | `2e9d3bc1517299c4` | the same | the same | nothing |
| pile | 612 → 431 | `e94fc52cf7f549b2` | the same | `3c194b919e3cde76` | paired |
| shapes | 372 → 410 | `9b5c483b0d7982db` | `27ea60f3aaf0b828` | `86b18ec633510c1a` | stacked, paired |
| landscape | 755 → 677 | `2732cb9bec52949c` | `b979873aa3854677` | `788dad339e90e371` | stacked, paired |
| scatter | 31 | `c75c75eb55985b54` | `f758870c037056e6` | `f758870c037056e6` | stacked |
| bridge | 1021 → 1100 | `8acd199983c68eac` | the same | `2e5bc6fae9ed5991` | paired |
| ragdolls | 159 → 165 | `ce3eec5b84835cd5` | the same | `5fdbcf6cbb92eedc` | paired |
| ragdolls, capsule limbs | 153 → 134 | `e69ce72dbb3ddb98` | the same | `bec89273125592e2` | paired |
| cart | never | `2ee93e99dd290552` | the same | the same | nothing |
| piles | 28 | `a59047a2b1e5b51c` | the same | the same | nothing |
| mound | 397 → 580 | `93e9c518ff4bf36` | `b45c2ede4913cb7e` | `bf6c35fe40b45d04` | stacked, paired |
| field | 962 | `b5abfc41f282a0bb` | the same | the same | nothing |
| crowd | 95 | `4a6fba6885b8820e` | the same | `ed43d6625a490671` | paired |
| crowd, capsule limbs | 92 → 126 | `484c85b5dcba08ed` | the same | `e1b4f5f6727da135` | paired |
| mill | 29 | `2bd2ca21cfec1e1c` | the same | the same | nothing |
| rollers | 1346 | `97c29028d893c3c8` | the same | the same | nothing |
| sprung | 206 | `c3d1fb85ba01feed` | the same | the same | nothing |
| loaded | 1356 | `78fd2fe35d716497` | the same | the same | nothing |

Across substep counts at `k = 0`, `mill` (1 substep: `31`, `eb678ad8e99d616`) and `sprung` (1 substep: `1,088`, `aca8d11aca6bf719`) remain bit-identical, and `ragdolls` sleeps on every count in `[2, 3, 4, 6, 8]` (box limbs: `333 → 150`, `168 → 161`, `159 → 165`, `181 → 163`, `177 → 169`; capsule limbs: `272 → 133`, `166 → 222`, `153 → 134`, `255 → 154`, `151 → 145` — fixing the pre-`general`-skin `272 → 466` tail at 2 substeps). `"without":"paired"` reproduces every `487+stacked` checksum above, `"without":"stacked,paired"` reproduces every `487199f` checksum above, and `"without":"all"` still reproduces every checksum from before all twenty-one corrections.

**Ragdolls and `Courier`, under many gravities** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000, default 4 substeps):

| Rest tick | Runs | Median: `dc4aa8d` → now | Mean: `dc4aa8d` → now | p95 | p99 | Max | `≥ 1,000` | Awake |
| --- | ---: | --- | --- | --- | --- | --- | --- | --- |
| ragdolls, k 0–59 | 60 | 176.0 → 165.0 | 180.8 → 171.5 | 235 → 223 | 264 → 349 | 264 → 349 | 0 → 0 | 0 → 0 |
| ragdolls, k 0–239 | 240 | 172.5 → 167.0 | 180.5 → 177.5 | 235 → 235 | 306 → 353 | 558 → 836 | 0 → 0 | 0 → 0 |
| ragdolls, k 240–479 | 240 | 171.5 → 168.0 | 191.4 → 177.1 | 299 → 227 | 640 → 283 | 860 → 788 | 0 → 0 | 0 → 0 |
| ragdolls, k 480–959 | 480 | 172.5 → 167.0 | 194.6 → 176.1 | 316 → 229 | 527 → 401 | 1,208 → 528 | 1 → 0 | 0 → 0 |
| ragdolls, k 0–959 | 960 | 172.0 → 167.0 | 190.3 → 176.7 | 297 → 229 | 536 → 369 | 1,208 → 836 | 1 → 0 | 0 → 0 |
| ragdolls, k 960–1,919 | 960 | 171.0 → 168.0 | 196.7 → 173.7 | 269 → 225 | 731 → 298 | 2,822 → 442 | 7 → 0 | 0 → 0 |
| ragdolls, k 1,920–2,879 | 960 | 168.0 → 166.0 | 181.8 → 173.6 | 244 → 222 | 404 → 325 | 2,739 → 927 | 1 → 0 | 0 → 0 |
| **ragdolls, pooled 0–2,879** | **2,880** | **170.0 → 167.0** | **189.6 → 174.7** | **266 → 225** | **527 → 327** | **2,822 → 927** | **9 → 0** | **0 → 0** |
| ragdolls (`without: shared,meshCorners`), k 0–239 | 240 | 173.5 → 168.0 | 187.6 → 176.5 | 270 → 228 | 410 → 275 | 724 → 522 | 0 → 0 | 0 → 0 |
| ragdolls (`without: shared,meshCorners`), k 240–479 | 240 | 174.0 → 169.0 | 204.3 → 178.2 | 372 → 216 | 738 → 320 | 1,309 → 819 | 1 → 0 | 0 → 0 |
| ragdolls (`without: shared,meshCorners`), k 480–959 | 480 | 172.0 → 168.0 | 201.5 → 177.3 | 336 → 230 | 849 → 384 | 1,353 → 675 | 3 → 0 | 0 → 0 |
| ragdolls (`without: shared,meshCorners`), k 0–959 | 960 | 173.0 → 168.0 | 198.7 → 177.3 | 334 → 226 | 724 → 334 | 1,353 → 819 | 4 → 0 | 0 → 0 |
| ragdolls (`without: shared,meshCorners`), k 960–1,919 | 960 | 169.0 → 166.0 | 191.7 → 173.3 | 268 → 224 | 638 → 309 | 3,000 → 543 | 3 → 0 | 1 → 0 |
| ragdolls (`without: shared,meshCorners`), k 1,920–2,879 | 960 | 169.0 → 166.0 | 187.8 → 173.4 | 263 → 229 | 542 → 324 | 2,442 → 524 | 2 → 0 | 0 → 0 |
| **ragdolls (`without: shared,meshCorners`), pooled 0–2,879** | **2,880** | **171.0 → 167.0** | **192.7 → 174.7** | **285 → 227** | **638 → 324** | **3,000 → 819** | **9 → 0** | **1 → 0** |
| ragdolls, capsule limbs, k 0–59 | 60 | 157.0 → 157.5 | 170.6 → 164.3 | 303 → 215 | 356 → 265 | 356 → 265 | 0 → 0 | 0 → 0 |
| ragdolls, capsule limbs, k 0–239 | 240 | 159.0 → 158.0 | 169.8 → 164.4 | 237 → 212 | 338 → 240 | 479 → 406 | 0 → 0 | 0 → 0 |
| ragdolls, capsule limbs, k 240–479 | 240 | 162.0 → 160.0 | 177.9 → 167.0 | 254 → 229 | 409 → 264 | 1,149 → 271 | 1 → 0 | 0 → 0 |
| ragdolls, capsule limbs, k 480–959 | 480 | 159.0 → 157.0 | 172.3 → 164.0 | 255 → 218 | 406 → 283 | 554 → 447 | 0 → 0 | 0 → 0 |
| **ragdolls, capsule limbs, pooled 0–959** | **960** | **159.0 → 158.0** | **173.1 → 164.9** | **253 → 218** | **369 → 268** | **1,149 → 447** | **1 → 0** | **0 → 0** |
| Courier limp fall, k 0–39 (all on) | 40 | 191.5 → 172.0 | 191.1 → 175.8 | 232 → 196 | 267 → 223 | 267 → 223 | 0 → 0 | 0 → 0 |
| Courier limp fall, k 0–39 (`without: carried`) | 40 | 171.0 → 165.5 | 172.3 → 169.4 | – → 201 | – → 205 | 209 → 205 | 0 → 0 | 0 → 0 |

On box-limbed `ragdolls`, paired bootstrap 95% CIs (4,000 draws) over `k = 0–2,879` show a clear drop in both configs (note `487199f + stacked` matches `dc4aa8d` on `k = 0–959` except for a `−0.2`-tick mean nudge from `rolled` on spherical heads): all twenty-one `Δmedian = −3.0` (`[−5.0, −2.0]`), `Δmean = −14.92` (`[−19.60, −10.50]`, 1,293 later, 1,553 earlier, 34 tied; slowest `k = 2,547` at `927`, second `193` at `836`); `without: shared,meshCorners` `Δmedian = −4.0` (`[−5.0, −2.0]`), `Δmean = −18.05` (`[−22.68, −13.79]`, 1,239 later, 1,603 earlier, 38 tied; slowest `k = 244` at `819`, with `k = 766` dropping `848 → 675` from `rolled`). On capsule-limbed `ragdolls` (`k = 0–959`), extending `paired`'s persistence skin to `ContactPatch.general` also drops the mean significantly against every baseline (`158.0 / 164.87`, `p95 = 218`, `p99 = 268`, `max = 447` at `k = 630`, `0` runs `≥ 500`): `Δmedian = −1.0` (`[−4.0, +1.0]`), `Δmean = −8.21` (`[−12.18, −4.34]`, 443 later, 499 earlier, 18 tied) vs `dc4aa8d` (`159.0 / 173.08`, `max = 1,149` at `k = 274`); `Δmedian = −1.5` (`[−4.0, +1.0]`), `Δmean = −7.21` (`[−10.74, −3.72]`, 449 later, 498 earlier, 13 tied) vs `"without":"paired"` (`487199f + stacked`: `159.5 / 172.08`, `p95 = 252`, `p99 = 372`, `max = 554` at `k = 589`, where `rolled` already reduced `k = 274` from `1,149 → 444`); and `Δmedian = −2.0` (`[−4.0, +0.5]`), `Δmean = −11.96` (`[−18.18, −6.81]`) vs box-only `paired` (`160.0 / 176.82`, `max = 2,038` at `k = 653`). Individual capsule runs: `k = 274` `1,149 → 444 → 143`, `k = 653` `144 → 2,038 → 141`, `k = 105` `151 → 817 → 183`, `k = 168` `156 → 807 → 150`, `k = 330` `173 → 763 → 159`, `k = 119` `173 → 621 → 151`. On `Courier`, `"without":"paired"` (`487+stacked`) is `190.0 / 190.50` (`max = 267`, `k = 0: 195`, `0/40` awake); all twenty-one drops to `172.0 / 175.82` (`max = 223`, `k = 0: 170`, `0/40` awake), and `without: carried` is `165.5 / 169.35` (`max = 205`, `k = 0: 198`, `0/40` awake).

**Five-hull yawed towers (`stacked` + `paired`)** stay `40/40` across all 40 gravities and all four substep counts (`320/320` total, identical rest ticks and worst drifts to `stacked` alone): `solo` `1`: `31` (`0.0039 m`), `2`: `25` (`0.0015 m`), `4`: `25` (`0.0007 m`), `8`: `24` (`0.0002 m`); `full` `1`: `33` (`0.0056 m`), `2`: `25` (`0.0014 m`), `4`: `25` (`0.0019 m`), `8`: `24` (`0.0001 m`).

**The other default sweeps** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000, all twenty-one on; `487199f` = `rolled + downslope` alone):

| Rest tick | Runs | Median: `dc4aa8d` → `487199f` → now | Mean: `dc4aa8d` → `487199f` → now | Max (now) | `≥ 1,000` (now) | Awake |
| --- | ---: | --- | --- | ---: | ---: | --- |
| pile, k 0–239 | 240 | 477.0 → 480.0 → 508.0 | 513.4 → 507.2 → 539.0 | 1,637 | 4 | 0 → 0 → 0 |
| pile, k 240–479 | 240 | 499.0 → – → 491.0 | 537.0 → – → 511.7 | 1,175 | 3 | 0 → – → 0 |
| pile, pooled 0–479 | 480 | 492.0 → – → 498.0 | 525.2 → – → 525.4 | 1,637 | 7 | 0 → – → 0 |
| shapes, k 0–59 | 60 | 424.5 → 451.0 → 426.5 | 463.8 → 483.5 → 442.5 | 936 | 0 | 0 → 0 → 0 |
| shapes, k 0–239 | 240 | 409.0 → 428.0 → 432.0 | 438.4 → 449.5 → 451.3 | 1,638 | 2 | 0 → 0 → 0 |
| shapes, k 240–479 | 240 | 439.5 → 449.5 → 413.0 | 466.0 → 468.6 → 451.4 | 1,091 | 3 | 0 → 0 → 0 |
| shapes, pooled 0–479 | 480 | 422.5 → 435.5 → 419.5 | 452.2 → 459.0 → 451.4 | 1,638 | 5 | 0 → 0 → 0 |
| landscape, k 0–239 | 240 | 622.0 → 672.0 → 624.0 | 743.1 → 790.1 → 722.6 | 2,171 | 36 | 0 → 0 → 0 |
| landscape, k 240–479 | 240 | 599.5 → 650.0 → 634.0 | 674.8 → 733.3 → 733.2 | 2,056 | 42 | 0 → 0 → 0 |
| landscape, pooled 0–479 | 480 | 609.0 → 665.5 → 629.0 | 708.9 → 761.7 → 727.9 | 2,171 | 78 | 0 → 0 → 0 |
| mound, k 0–239 | 240 | 486.0 → 490.5 → 464.5 | 523.5 → 532.0 → 502.1 | 1,288 | 4 | 0 → 0 → 0 |
| field, k 0–59 | 60 | 968.5 → 966.5 → 966.5 | 1067.0 → 1066.1 → 1066.1 | 1,552 | 29 | 0 → 0 → 0 |

All 1,740 runs in the table above (0 awake; 8,540 combined runs across both tables—5,760 box ragdolls, 960 capsule ragdolls, 80 `Courier`, and 1,740 heap/field runs—plus 40 `Courier` and 480 `landscape` controls `"without":"paired"` and 320 hull-tower runs, 9,380 total, all 0 awake) match or beat `487199f` and `dc4aa8d` within noise. On `pile`, the `+31.0 / +25.7` shift vs `dc4aa8d` in `k 0–239` reversed on fresh `k 240–479` (`−8.0 / −25.2`; max drops `2,323 → 1,637` and runs `≥ 1,000` drop `10 → 7`), giving pooled 480 `Δmedian = +6.0` (95% CI `[−6.0, +20.0]`), `Δmean = +0.21` (95% CI `[−19.34, +19.56]`, 245 later, 235 earlier, 0 tied). On `shapes`, pooled 480 (`419.5 / 451.36`) beats `dc4aa8d` (`422.5 / 452.2`), `487199f` (`435.5 / 459.0`), `dc4aa8d + stacked` (`424.0 / 454.5`), and box-only `paired` (`429.0 / 453.6`; paired CI `Δmedian = −9.5 [−21.5, +3.5]`, `Δmean = −2.26 [−17.17, +11.84]`). `mound` 240 (`464.5 / 502.05`, `max = 1,288`) beats every prior config (`dc4aa8d` `486.0 / 523.5`, `487199f` `490.5 / 532.0`, `dc4aa8d + stacked` `484.5 / 520.9`, box-only `paired` `479.0 / 510.0`). `field` 60 is bit-identical to `487199f` (`966.5 / 1,066.1`).

On `landscape`, pooled 480 drops from `487199f`'s `665.5 / 761.7` (`> 1k: 80`, `> 1.5k: 24`, `> 2k: 9`, `max = 2,856`) to `618.5 / 731.84` under `487199f + stacked` (`"without":"paired"`, `k 0–239`: `626.5 / 757.12`, `k 240–479`: `598.5 / 706.57`, `> 1k: 70`, `> 1.5k: 20`, `> 2k: 7`, `max = 2,568`) and to **`629.0 / 727.91`** with all twenty-one corrections on (`−36.5` median / `−33.8` mean vs `487199f`; vs `487+stacked`: `Δmedian = +10.5 [−24.0, +49.0]`, `Δmean = −3.93 [−48.79, +40.26]`, 237 later, 241 earlier, 2 tied; `> 1k: 78`, `> 1.5k: 24`, `> 2k: 4`, `min = 338`, `max = 2,171` at `k = 208`). Even though the pooled distribution improves substantially, the single seed `landscape k = 0` already moves above `600` ticks without `paired` because of `downslope` + `stacked` (`455` on `dc4aa8d`, `509` on `487199f`, `572` on `dc4aa8d + stacked`, `554` on `rolled + stacked`, **`755`** on `rolled + downslope + stacked` where sphere `b128` genuinely accelerates downhill `0.0408 → 0.1208 m/s`, `+ΔE = 0.00002 J`, `−ΔE = 1.83800 J`, waking the 172-body heap). On `dc4aa8d + paired` (`952`) and `rolled + downslope + paired` (`939`), diverging at tick `59` placed capsule `b054` 46 cm deeper inside a stone hollow where it rocked smoothly (`+ΔE = 0.00001 J`, `−ΔE = 2.56997 J`); on all twenty-one with box-only skin `k = 0` was `785` (capsule `b065`); with the `ContactPatch.general` skin it improves to **`677`** (sphere `b176` rolling off `b076` onto `b001`/`b102`, `+ΔE = 0.02609 J`, `−ΔE = 132.63590 J`). Because the post-`downslope` median exceeds `600` (`629.0`) and `k = 0` is `755` even with `paired` disabled, `CornerSpinTests` keeps its `1,200`-tick cap rather than restoring `600` or overfitting a solver constant to one chaotic seed.

**Dedicated per-tick timing** (`"without":"paired"` = `487199f + stacked` → all twenty-one, 600 ticks, least of five runs taking turns in one `-c release -Xswiftc -enable-testing` binary, single thread, zero self-contention; 1-minute host load average decayed from `74.78` to `41.48` across the run with the benchmark binary pinned at `97.5–99.9%` of one core on 36 cores, so best wall and best `CLOCK_THREAD_CPUTIME_ID` agree within `0.78%`):

| Scene, 600 ticks | Wall ms/solved tick | CPU ms/solved tick | Solved ticks | Rest tick (3,000t) | Vel. iters/slice | Rows/slice | Resumed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| stack | 0.361 → 0.366 | 0.360 → 0.366 | 34 | 38 | 22.27 | 42.6 | 0.703 |
| pyramid | 4.34 → 3.90 | 4.31 → 3.89 | 27 | 29 | 17.16 → 14.03 | 673.5 → 670.2 | 0.823 → 0.876 |
| piles | 20.15 → 20.30 | 20.01 → 20.16 | 26 | 28 | 7.44 | 4,345.4 | 0.925 |
| landscape | 10.68 → 14.67 | 10.62 → 14.60 | 569 | 755 → 677 | 21.38 → 23.98 | 380.0 → 514.1 | 0.839 → 0.876 |
| mound | 19.05 → 20.23 | 18.91 → 20.15 | 370 → 552 | 397 → 580 | 23.00 → 23.82 | 865.0 → 942.9 | 0.890 → 0.924 |

On the two bit-identical scenes (`stack` and `piles`), per-tick cost is flat within noise (`+1.5%` and `+0.8%` CPU; higher absolute wall times than `stacked`'s run at load `13.6–22.5` reflect the shared host load `74.8 → 41.5` during the run). `pyramid` runs `10.2%` faster (`−9.8%` CPU) because the persistence skin raises warm-start resumption (`0.823 → 0.876`) and drops velocity iterations (`17.16 → 14.03`). On the two divergent `k = 0` heaps, the higher ms/solved tick tracks the extra rows/slice and iterations on that single seed: `landscape` solves `+35.3%` more rows/slice (`380.0 → 514.1`, `vit 21.38 → 23.98`) because `"without":"paired"` spends more of ticks 1–600 in a light lone-sphere `b128` tail (while all twenty-one rests earlier at `677` vs `755`), giving `27.94 → 28.40 µs` per row-tick (`+1.6%`, and `1.307 → 1.184 µs` per row-iteration, `−9.4%`); `mound` solves `+9.0%` more rows/slice (`865.0 → 942.9`, `rest 397 → 580` on `k = 0`, vs `464.5 / 502.1` pooled over 240 runs), giving `21.86 → 21.37 µs` per row-tick (`−2.2%`, and `0.950 → 0.897 µs` per row-iteration, `−5.6%`).

**What all twenty-one corrections do to the bundled examples.** All fourteen physics scripts (`smoke`, `foundry`, `stormwatch-shots` with `.meridian/shots` created, `stormwatch-replay`, `USDRoundTrip` with a fresh workspace, `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact`, `traverse`, `ContactAudio` and `ImmersedAudio` with a separate workspace, and `Animation/RagdollFall` and `Animation/BouncingBall` via `serve` with `render` lines omitted) were replayed through the release `meridian` binary against untouched `dc4aa8d` (`meridian-base`; `487199f` and `stacked` both left all fourteen byte-identical). Every script passed with zero errors (`err=0`, `bad=0`). Eleven of the fourteen (`smoke`, `stormwatch-shots`, `USDRoundTrip` including its full workspace, `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact`, `traverse`, `ContactAudio`, `ImmersedAudio` and `Animation/BouncingBall`), plus `foundry.scene.json` (restored after replay) and `.meridian/shots/` (removed after replay along with the stray `.wav` files), are byte-identical. Only three differ:

- `foundry`: 2 lines (`contacts` only: `65 → 62` at tick 100, `64 → 63` at tick 232); `Coal bin` contacts, `lastFootfall` and `foundry.scene.json` are byte-identical, and the output is byte-identical to box-only `paired`.
- `stormwatch-replay`: 6 post-break lines (`tick 517..1110`): `contacts` counts `96 → 96`, `71 → 79`, `75 → 75`, `79 → 75`, `67 → 72`, `65 → 71`; the first five are byte-identical to box-only `paired` (`lastFootfall` at tick 729 shifts support from `Kiln wall/rubble:5` to `Hearthstone`, `y` `18.5046 → 18.2`), and tick 1110 differs from box-only `paired` only on `Kiln wall/rubble:44`'s contacts against `Gate sensor` and `Kiln wall` (`~1.5–1.9 cm` shift, `closingSpeed` `0.0421 → 0.0447 m/s`, `impactEnergy` `0.000847 → 0`, `impulse` `9.96 → 12.62`).
- `Animation/RagdollFall`: 1 line (final baked clip): `clipKeys` drops `522 → 516` (`position` track `keys` `[2, 13, 20] → [4, 13, 20]`, `maxError < 0.001 m`, `ticks: 150`, `ok: true`), byte-identical to box-only `paired`.

### `stacked`, against `slack`

Release build, Apple M5 Ultra, 16 December 2026, default solver settings (4 substeps, 24 velocity and 10 position iterations), one thread, all in one clean binary, before being `"without":"stacked"` (commit `dc4aa8d`). Rest ticks over 3,000 ticks; checksums at 120 ticks. Sixteen of the twenty benchmark scenes are bit-identical (`stack`, `pyramid`, `chain`, `pile`, `bridge`, `ragdolls`, `ragdolls, capsule limbs`, `cart`, `piles`, `field`, `crowd`, `crowd, capsule limbs`, `mill`, `rollers`, `sprung` and `loaded`); only the four below move:

| Scene | Rest tick, `dc4aa8d` → now | ms per solved tick (600 ticks, least of 5) | Checksum at 120, `dc4aa8d` | Now |
| --- | --- | --- | --- | --- |
| shapes | 386 → 365 | 8.134 → 7.741 (−4.8%) | `9b5c483b0d7982db` | `27ea60f3aaf0b828` |
| landscape | 455 → 572 | 12.637 → 9.104 (−28.0%) | `2732cb9bec52949c` | `b979873aa3854677` |
| scatter | 31 | 66.342 → 66.792 (+0.7%) | `c75c75eb55985b54` | `f758870c037056e6` |
| mound | 632 → 438 | 18.961 → 18.007 (−5.0%) | `93e9c518ff4bf36` | `b45c2ede4913cb7e` |

`"without":"stacked"` reproduces every `dc4aa8d` checksum bit-for-bit, and `"without":"all"` still reproduces every checksum from before all eighteen corrections. At one substep, `mill` stays bit-identical (rest `31`) and `sprung` stays unchanged (rest `1,088`).

**Dedicated least-of-5 timing** (600 ticks, alternating `"without":"stacked"` and all 18 in the clean binary, host load average 13.6–22.5 on 36 cores): `stack` `0.340 → 0.341 ms/tick` (`+0.2%`, rest `38`, `vit 22.27`, `43` rows/slice), `pyramid` `3.982 → 3.988 ms/tick` (`+0.2%`, rest `29`, `vit 17.16`, `674` rows/slice), `piles` `17.166 → 17.307 ms/tick` (`+0.8%`, rest `28`, `vit 7.44`, `4,345` rows/slice), `shapes` `8.134 → 7.741 ms/tick` (`−4.8%`, `397 → 387` rows/slice), `landscape` `12.637 → 9.104 ms/tick` (`−28.0%`, `424 → 540` awake ticks, `478 → 347` rows/slice), `mound` `18.961 → 18.007 ms/tick` (`−5.0%`, `573 → 410` awake ticks, `966 → 926` rows/slice), and `scatter` `66.342 → 66.792 ms/tick` (`+0.7%`, rest `31`, `vit 5.24`, `6,486` rows/slice). All unchanged scenes stay within `< 1%` noise.

**The heaps, under many gravities** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000; `0 / 3,660` awake):

| Rest tick | Runs | Median: `dc4aa8d` → now | Mean: `dc4aa8d` → now | Awake at 3,000 | Note |
| --- | ---: | --- | --- | --- | --- |
| pile | 240 | 477.0 → 477.0 | 513.4 → 513.4 | 0 → 0 | bit-identical (boxes & spheres only) |
| shapes | 60 | 424.5 → 430.0 | 463.8 → 466.6 | 0 → 0 | max 1,051 |
| shapes, k 0–239 | 240 | 409.0 → 422.5 | 438.4 → 446.6 | 0 → 0 | max 1,108 |
| shapes, k 240–479 | 240 | 439.5 → 426.5 | 466.0 → 462.4 | 0 → 0 | max 1,268 |
| shapes, pooled | 480 | 422.5 → 424.0 | 452.2 → 454.5 | 0 → 0 | max 1,268 |
| landscape, k 0–239 | 240 | 622.0 → 597.5 | 743.1 → 714.4 | 0 → 0 | max 2,166 |
| landscape, k 240–479 | 240 | 599.5 → 580.5 | 674.8 → 670.1 | 0 → 0 | max 2,713 |
| landscape, pooled | 480 | 609.0 → 584.0 | 708.9 → 692.2 | 0 → 0 | max 2,713 |
| mound | 240 | 486.0 → 484.5 | 523.5 → 520.9 | 0 → 0 | max 1,329 |
| field | 60 | 968.5 → 968.5 | 1067.0 → 1067.0 | 0 → 0 | bit-identical |
| ragdolls | 960 | 172.0 → 172.0 | 190.3 → 190.3 | 0 → 0 | bit-identical (boxes & spheres only) |
| ragdolls (`without: shared,meshCorners`) | 960 | 173.0 → 173.0 | 198.7 → 198.7 | 0 → 0 | bit-identical (boxes & spheres only) |
| ragdolls, capsule limbs | 240 | 159.0 → 159.0 | 169.8 → 169.8 | 0 → 0 | 0/240 diffs (no `meanSupport` on capsule pairs) |

`landscape` pooled 480 drops by `25.0` ticks in median and `16.7` in mean (improving on both `k 0–239` and `k 240–479`), `mound` 240 drops by `1.5` in median and `2.6` in mean, and `shapes` pooled 480 stays flat (`+1.5` median, `+2.3` mean). The 40-gravity `Courier` limp-fall sweep is also unchanged (`k = 0` at `196`, median `191.5`, max `267`, `0/40` awake), as is `DistanceJointGoldenTests`.

**What `stacked` does to the bundled examples.** All ten standard scripts (`smoke`, `foundry`, `stormwatch-shots` with `.meridian/shots` created beforehand, `stormwatch-replay`, `USDRoundTrip` in a fresh workspace, `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact` and `traverse`) plus `Examples/Animation/RagdollFall.jsonl` (with `render` lines omitted) were replayed through `AgentSession` with `"without":"stacked"` and with all eighteen corrections on. Every script passed with zero errors and produced byte-identical responses, including `Examples/foundry.scene.json` (restored with `git checkout` afterward), `stormwatch-shots`'s exported EDL/OTIO/scene, and all 26 files written by `USDRoundTrip`.

### `downslope`, against `rolled`

Release build (`-c release -Xswiftc -enable-testing`), Apple M5 Ultra, 16 December 2026, default solver settings, one thread, all in one binary, before being `"without":"downslope"` (commit `ea8f2c7`). Because `downslope` is a pure sleep rule, all 20 benchmark scenes are bit-for-bit identical at 120 ticks to `rolled` (`ea8f2c7`) and `dc4aa8d` (20 of 20 verified in `-c release` WMO, along with `"without":"carried,slack,rolled,downslope"` matching all 20 `4db6f02` checksums and `"without":"all"` pinned in `PhysicsChangesTests`). Over 3,000 ticks, 18 of 20 scenes keep the exact same rest tick as `rolled` (including `landscape` `509`, `shapes` `389`, `mound` `431`, `field` `962`, `scatter` `31`, `rollers` `1,346`, `loaded` `1,356`, `sprung` `206`, `ragdolls` `159` and `153`, and `crowd` `95` and `92`); only two move: `pile` (`535 → 612`, first diverging at tick `439` when sphere `b168` accelerates downhill `0.000668 → 0.001452 m/s` on ticks `435–444` before sleeping at `460`) and `bridge` (`1,016 → 1,021`, `crate0`/`crate1`/`crate4`/`crate5` at `downhill = 21` on tick `1,015` on the sagging deck).

**The heaps, under many gravities** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000; all 1,500 re-run `now` trajectories—`landscape` 480, `shapes` 480, `pile` 240, `mound` 240, `field` 60—ran in `-c debug -Xswiftc -O`, `landscape` `without: rolled` (`dc4 + downslope`, 480 runs) ran in `-c release` WMO, and all 61 of 61 `-c release` WMO spot-checks matched verbatim across every family and moved default scene. The three `ragdolls` rows are unchanged because every body in `PhysicsBenchmark.figures` is linked by an unbreakable joint (`held[slot] == true`), so `downslope` (`!held[slot]`) is a no-op on them; 10 of 10 release spot-checks match `ea8f2c7` verbatim):

| Rest tick | Runs | Median: `4db6f02` → `dc4aa8d` → `rolled` → now | Mean: `4db6f02` → `dc4aa8d` → `rolled` → now | Awake at 3,000 |
| --- | ---: | --- | --- | --- |
| pile | 240 | 515.5 → 477.0 → 472.5 → 480.0 | 550.5 → 513.4 → 498.0 → 507.2 | 0 → 0 → 0 → 0 |
| shapes | 60 | 476.0 → 424.5 → 459.0 → 451.0 | 502.1 → 463.8 → 484.7 → 483.5 | 0 → 0 → 0 → 0 |
| shapes, k 0–239 | 240 | 446.5 → 409.0 → 423.5 → 428.0 | 488.4 → 438.4 → 443.9 → 449.5 | 0 → 0 → 0 → 0 |
| shapes, k 240–479 | 240 | 442.5 → 439.5 → 444.0 → 449.5 | 479.4 → 466.0 → 463.4 → 468.6 | 0 → 0 → 0 → 0 |
| shapes, pooled | 480 | 445.0 → 422.5 → 430.5 → 435.5 | 483.9 → 452.2 → 453.6 → 459.0 | 0 → 0 → 0 → 0 |
| landscape, k 0–239 | 240 | 629.0 → 622.0 → 592.0 → 672.0 | 729.9 → 743.1 → 669.8 → 790.1 | 0 → 0 → 0 → 0 |
| landscape, k 240–479 | 240 | 584.0 → 599.5 → 554.5 → 650.0 | 689.0 → 674.8 → 630.8 → 733.3 | 0 → 0 → 0 → 0 |
| landscape, pooled | 480 | 606.0 → 609.0 → 577.5 → 665.5 | 709.5 → 708.9 → 650.3 → 761.7 | 0 → 0 → 0 → 0 |
| mound | 240 | 542.5 → 486.0 → 487.0 → 490.5 | 603.5 → 523.5 → 528.6 → 532.0 | 0 → 0 → 0 → 0 |
| field | 60 | 969.0 → 968.5 → 966.5 → 966.5 | 1067.0 → 1067.0 → 1066.1 → 1066.1 | 0 → 0 → 0 → 0 |
| ragdolls (box), pooled | 960 | 181.0 → 172.0 → 172.0 → 172.0 | 220.6 → 190.3 → 190.1 → 190.1 | 0 → 0 → 0 → 0 |
| ragdolls (`without: shared,meshCorners`) | 960 | – → 173.0 → 173.0 → 173.0 | – → 198.7 → 198.5 → 198.5 | – → 0 → 0 → 0 |
| ragdolls, capsule limbs | 240 | 162.0 → 159.0 → 158.0 → 158.0 | 181.4 → 169.8 → 169.7 → 169.7 | 0 → 0 → 0 → 0 |

Full 2×2 factorial on `landscape` (480 runs, 0 awake in every cell):

| `landscape` configuration | `k 0–239` med / mean | `k 240–479` med / mean | Pooled 480 med / mean | `> 1k` / `> 1.5k` / `> 2k` | Max (`k`) |
| --- | --- | --- | --- | --- | --- |
| `dc4aa8d` (`without: rolled,downslope`) | 622.0 / 743.1 | 599.5 / 674.8 | 609.0 / 708.9 | – | 2,903 (`113` in `0–239`) |
| `rolled` (`without: downslope`) | 592.0 / 669.8 | 554.5 / 630.8 | 577.5 / 650.3 | 40 / 8 / 4 | 2,638 (`113`) |
| `dc4aa8d + downslope` (`without: rolled`) | 680.5 / 801.6 | 662.0 / 740.5 | 673.5 / 771.0 | 85 / 25 / 10 | 2,905 (`113`) |
| `rolled + downslope` (now) | 672.0 / 790.1 | 650.0 / 733.3 | 665.5 / 761.7 | 80 / 24 / 9 | 2,856 (`113`) |

What moved, and why:

- **Why `landscape` rose above the `595 / 695` target once turnaround freezes were fixed.** Both `dc4aa8d` and `rolled` alone were depressed by ~60–110 ticks because free stone bodies (`c_r ≈ 0.00109–0.00179`) froze mid-turnaround on shallow `tan ≈ 0.005–0.03` mesh slopes. Adding `downslope` to `dc4aa8d` alone raises `landscape` pooled 480 from `609.0 / 708.9` to `673.5 / 771.0` (`+64.5` median, `+62.1` mean; paired on `k = 0–239`: 103 later, 27 earlier, 110 tied, mean `+58.5`), because runs such as `k = 56` (`b070`, `1,051 → 2,250`, accelerating `0.0032 → 0.0433 m/s` at `dh = 24`) and `k = 87` (`b070`, `1,220 → 2,337`, `0.0139 → 0.1135 m/s`) keep rolling instead of freezing. Adding `downslope` to `rolled` gives `665.5 / 761.7` (exclusive quartiles `524.25` and `850.75`, min `319`, max `2,856` at `k = 113`, `0/480` awake; paired vs `rolled`: 287 later, 77 earlier, 116 tied; paired vs `dc4aa8d` on `k = 0–239`: **126 earlier**, 109 later, 5 tied, median `+50.0` 95% CI `[+18.0, +81.5]`, mean `+47.0` CI `[+23.1, +72.3]`). On the honest `downslope` baseline, `rolled` still improves `landscape` in both halves (`−8.5 / −11.5` and `−12.0 / −7.2`), in every tail count (`> 1k: 85 → 80`, `> 1.5k: 25 → 24`, `> 2k: 10 → 9`, `max: 2,905 → 2,856`), and on **311 of 480** paired runs (`311` earlier, `133` later, `36` tied, median diff `−8.0` CI `[−25.5, +7.5]`, mean diff `−9.3` CI `[−19.5, +1.2]`). All 9 runs exceeding `2,000` ticks are single rolling stone bodies (5 spheres: `k = 113` `2,856` `b174`, `k = 250` `2,598` `b174`, `k = 173` `2,257` `b174`, `k = 437` `2,135` `b079`, `k = 181` `2,033` `b174`; 3 capsules: `k = 62` `2,429` `b070`, `k = 87` `2,331` `b070`, `k = 56` `2,239` `b070`; 1 cylinder: `k = 324` `2,099` `b051`); tracing the `rolled` freeze ticks confirms active rolling on each (e.g. `k = 58` `b074` `0.0421 → 0.2055 m/s`, `k = 324` `b051` `0.0148 → 0.1715 m/s`, `k = 250` `b174` `0.0554 → 0.0704 m/s`).
- **Every other sweep stays within noise of `rolled` and `dc4aa8d` and well below `4db6f02` (0 awake across all 3,660 runs).** `field` 60 is identical to `rolled` on all 60 runs (`966.5 / 1,066.1`). `pile` 240 sits at `480.0 / 507.2` (SE `8.6`, 180/240 tied with `rolled`, 36 later, 24 earlier, max `1,255` at `k = 191`, 10 `> 800`, 3 `> 1,000`; `−6.2` mean vs `dc4aa8d`, `−35.5 / −43.3` vs `4db6f02`). `mound` 240 sits at `490.5 / 532.0` (SE `10.8`, 212/240 tied with `rolled`, 23 later, 5 earlier, max `1,681` at `k = 118`; `−52.0 / −71.5` vs `4db6f02`). `shapes` pooled 480 sits at `435.5 / 459.0` (SE `5.3`, 311/480 tied with `rolled`, 104 later, 65 earlier, max `1,309` at `k = 44`, 8 `> 800` vs 9 under `rolled`; `shapes` `k = 0–59` drops `459.0 → 451.0` / `484.7 → 483.5`; pooled is `−9.5 / −24.9` vs `4db6f02`).
- **Per-tick cost.** Identical-trajectory prefix timing in `-c release` WMO with `CLOCK_THREAD_CPUTIME_ID` (least of 10 alternating runs for `stack`/`pyramid`/`piles`/`bridge`/`ragdolls`/`cart`, 7 for `landscape`/`mound`, 5 for `scatter`/`crowd`, comparing `dc4aa8d` → `rolled` → `now`) shows no measurable overhead from keeping `started` and updating `sample.downhill` (`−0.81%` to `+1.28%` vs `rolled`, `−1.25%` to `+0.45%` vs `dc4aa8d`): `stack` `0.3385 → 0.3381 → 0.3386 ms/tick` (`+0.13%` vs `rolled`, `+0.01%` vs `dc4aa8d`), `pyramid` `3.9713 → 3.9544 → 3.9698` (`+0.39%` / `−0.04%`), `piles` `18.0895 → 17.9408 → 18.1709` (`+1.28%` / `+0.45%`), `scatter` (2,500 bodies) `75.4235 → 74.9670 → 75.1714` (`+0.27%` / `−0.33%`), `landscape` `8.7378 → 8.7480 → 8.7421` (`−0.07%` / `+0.05%`), `mound` `10.1662 → 10.1167 → 10.1648` (`+0.48%` / `−0.01%`), `bridge` `0.9845 → 0.9762 → 0.9780` (`+0.19%` / `−0.66%`), `ragdolls` `3.3729 → 3.3227 → 3.3306` (`+0.24%` / `−1.25%`), `cart` `0.1913 → 0.1924 → 0.1909` (`−0.81%` / `−0.22%`), and `crowd` `10.7965 → 10.7517 → 10.7396` (`−0.11%` / `−0.53%`).

**What `downslope` does to the bundled examples.** All fourteen scripts (`smoke`, `foundry`, `stormwatch-shots` with `.meridian/shots` created, `stormwatch-replay`, `USDRoundTrip` with a fresh workspace, `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact`, `traverse`, `Examples/Animation/RagdollFall.jsonl` and `Examples/Animation/BouncingBall.jsonl` with `render` lines omitted, `ContactAudio`, and `ImmersedAudio`) were replayed through `AgentSession` in `-c release` comparing `without: [.downslope]` against all nineteen corrections on. All fourteen passed with zero errors and are **byte-identical**—including `foundry.scene.json` (restored afterward with `git checkout`), `stormwatch-shots`'s 3 exported files, `USDRoundTrip`'s 26 generated files, and `RagdollFall`'s 522 baked keyframes. Against `4db6f02`, only `foundry` and `stormwatch-replay` still differ, both from `carried` alone.

### `rolled`, against `carried` and `slack`

Release build (`-c release -Xswiftc -enable-testing`), Apple M5 Ultra, 16 December 2026, default solver settings, one thread, all in one binary, before being `"without":"rolled"` (commit `dc4aa8d`). Rest ticks over 3,000 ticks; checksums at 120 ticks. Times are the least of five runs over 600 ticks, taking turns. The run shared the 36-core host with concurrent lanes (load average `33.5` at start, `34.2 → 82.8` during the dedicated five-scene check, `70.6` at finish, peaking near `88.3` during the 20-scene run), which inflates absolute wall-clock times and adds run-to-run jitter even on identical-trajectory scenes (compare the `dc4aa8d` column with the quieter run at load 29–30 in the previous section, and see the preemption-immune `CLOCK_THREAD_CPUTIME_ID` check below). Because `rolled` only changes the angular sleep threshold in `PhysicsRest.settle`, all twenty scenes are byte-identical to `dc4aa8d` at 120 ticks; eight rest ticks move over 3,000 ticks (`pile`, `shapes`, `landscape`, `mound`, `field`, `crowd`, `rollers` and `loaded`), six earlier and two later (`shapes` `386 → 389`, `landscape` `455 → 509`).

| Scene | Rest tick, `dc4aa8d` → now | ms per solved tick | Checksum at 120, `dc4aa8d` | Now | Moved at 120 |
| --- | --- | --- | --- | --- | --- |
| stack | 38 | 0.336 → 0.334 | `9b7fe24d997c489b` | the same | nothing |
| pyramid | 29 | 4.36 → 4.33 | `aa8392a7a400b024` | the same | nothing |
| chain | never | 0.108 → 0.107 | `2e9d3bc1517299c4` | the same | nothing |
| pile | 584 → 535 | 5.90 → 5.80 | `e94fc52cf7f549b2` | the same | nothing |
| shapes | 386 → 389 | 8.06 → 8.42 | `9b5c483b0d7982db` | the same | nothing |
| landscape | 455 → 509 | 17.0 → 16.1 | `2732cb9bec52949c` | the same | nothing |
| scatter | 31 | 76.7 → 74.9 | `c75c75eb55985b54` | the same | nothing |
| bridge | 1016 | 1.47 → 1.82 | `8acd199983c68eac` | the same | nothing |
| ragdolls | 159 | 5.87 → 6.23 | `ce3eec5b84835cd5` | the same | nothing |
| ragdolls, capsule limbs | 153 | 4.98 → 5.05 | `e69ce72dbb3ddb98` | the same | nothing |
| cart | never | 0.297 → 0.305 | `2ee93e99dd290552` | the same | nothing |
| piles | 28 | 30.4 → 30.7 | `a59047a2b1e5b51c` | the same | nothing |
| mound | 632 → 431 | 20.6 → 16.9 | `93e9c518ff4bf36` | the same | nothing |
| field | 963 → 962 | 6.10 → 5.28 | `b5abfc41f282a0bb` | the same | nothing |
| crowd | 96 → 95 | 14.4 → 12.3 | `4a6fba6885b8820e` | the same | nothing |
| crowd, capsule limbs | 92 | 9.83 → 9.77 | `484c85b5dcba08ed` | the same | nothing |
| mill | 29 | 0.508 → 0.518 | `2bd2ca21cfec1e1c` | the same | nothing |
| rollers | 1347 → 1346 | 0.369 → 0.368 | `97c29028d893c3c8` | the same | nothing |
| sprung | 206 | 0.713 → 0.726 | `c3d1fb85ba01feed` | the same | nothing |
| loaded | 1359 → 1356 | 0.259 → 0.260 | `78fd2fe35d716497` | the same | nothing |

`"without":"rolled"` reproduces every `dc4aa8d` checksum above (20 of 20), and `"without":"carried,slack,rolled"` reproduces every `4db6f02` checksum from the table below (20 of 20); `"without":"all"` still reproduces the pre-correction checksums pinned in `PhysicsChangesTests`.

**The heaps, under many gravities** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000; `now` ran all 3,660 trajectories in `-c debug -Xswiftc -O` and matched 63 of 63 spot-checks against the `-c release` WMO binary across all eight sweep families—`landscape` `k = 0–11, 62, 113, 173, 250, 437`, `shapes` `0–11`, `mound` `0–11`, `pile` `0–11`, `ragdolls` `298, 328, 377`, `ragdolls (without: shared,meshCorners)` `298`, `ragdolls, capsule limbs` `0–3`, and `field` `0–1`):

| Rest tick | Runs | Median: `4db6f02` → `dc4aa8d` → now | Mean: `4db6f02` → `dc4aa8d` → now | Awake at 3,000 |
| --- | ---: | --- | --- | --- |
| pile | 240 | 515.5 → 477.0 → 472.5 | 550.5 → 513.4 → 498.0 | 0 → 0 → 0 |
| shapes | 60 | 476.0 → 424.5 → 459.0 | 502.1 → 463.8 → 484.7 | 0 → 0 → 0 |
| shapes, k 0–239 | 240 | 446.5 → 409.0 → 423.5 | 488.4 → 438.4 → 443.9 | 0 → 0 → 0 |
| shapes, k 240–479 | 240 | 442.5 → 439.5 → 444.0 | 479.4 → 466.0 → 463.4 | 0 → 0 → 0 |
| shapes, pooled | 480 | 445.0 → 422.5 → 430.5 | 483.9 → 452.2 → 453.6 | 0 → 0 → 0 |
| landscape, k 0–239 | 240 | 629.0 → 622.0 → 592.0 | 729.9 → 743.1 → 669.8 | 0 → 0 → 0 |
| landscape, k 240–479 | 240 | 584.0 → 599.5 → 554.5 | 689.0 → 674.8 → 630.8 | 0 → 0 → 0 |
| landscape, pooled | 480 | 606.0 → 609.0 → 577.5 | 709.5 → 708.9 → 650.3 | 0 → 0 → 0 |
| mound | 240 | 542.5 → 486.0 → 487.0 | 603.5 → 523.5 → 528.6 | 0 → 0 → 0 |
| field | 60 | 969.0 → 968.5 → 966.5 | 1067.0 → 1067.0 → 1066.1 | 0 → 0 → 0 |
| ragdolls | 60 | 178.0 → 176.0 → 176.0 | 210.4 → 180.8 → 180.3 | 0 → 0 → 0 |
| ragdolls, k 0–239 | 240 | 181.0 → 172.5 → 172.0 | 205.1 → 180.5 → 180.3 | 0 → 0 → 0 |
| ragdolls, k 240–479 | 240 | 181.0 → 171.5 → 171.5 | 229.0 → 191.4 → 191.2 | 0 → 0 → 0 |
| ragdolls, k 480–959 | 480 | 181.0 → 172.5 → 172.0 | 224.2 → 194.6 → 194.5 | 0 → 0 → 0 |
| ragdolls, pooled | 960 | 181.0 → 172.0 → 172.0 | 220.6 → 190.3 → 190.1 | 0 → 0 → 0 |
| ragdolls (`without: shared,meshCorners`) | 960 | – → 173.0 → 173.0 | – → 198.7 → 198.5 | – → 0 → 0 |
| ragdolls, capsule limbs | 60 | 161.5 → 157.0 → 157.5 | 171.3 → 170.6 → 170.8 | 0 → 0 → 0 |
| ragdolls, capsule limbs | 240 | 162.0 → 159.0 → 158.0 | 181.4 → 169.8 → 169.7 | 0 → 0 → 0 |

What moved, and why:

- **`landscape` drops strictly below both `dc4aa8d` and `4db6f02` in both halves and pooled 480.** Pooled median falls `609.0 → 577.5` (`−31.5` vs `dc4aa8d`, `−28.5` vs `4db6f02`) and pooled mean falls `708.9 → 650.3` (`−58.6` vs `dc4aa8d`, `−59.2` vs `4db6f02`), exclusive quartiles `480.25` and `728.25`, min `317`, max `2,638` (`k = 113`), `0/480` awake. On `k = 0–239` (paired against `dc4aa8d`), 176 runs finish earlier, 56 later and 8 tie: median `622.0 → 592.0` (`−30.0`, bootstrap 95% CI `[−65.0, −6.0]`), mean `743.1 → 669.8` (`−73.3`, 95% CI `[−99.0, −48.7]`), runs `> 1,000` drop `41 → 23`, runs `> 1,500` drop `9 → 5`, and runs `> 2,000` drop `4 → 2` (`k = 62` `2,451 → 1,128`, `k = 176` `2,161 → 1,874`). Out-of-sample `k = 240–479` drops `599.5 → 554.5` (`−45.0`) in median and `674.8 → 630.8` (`−44.0`) in mean. Across all 480 runs, 40 exceed `1,000`, 8 exceed `1,500`, and only 4 exceed `2,000`—all four are large stone spheres, with zero capsules above `2,000`: `k = 113` `2,638` (`b174`, diameter `0.84 m`, was `2,903`), `k = 250` `2,277` (`b174`, was `2,259`), `k = 437` `2,066` (`b079`, was `2,213`), and `k = 173` `2,015` (`b174`, was `2,057`). The single `k = 0` run shifts `455 → 509` from early-heap sleep branching (first divergence at tick `164`, when capsule `b070` sleeps under `rolled` with zero position difference).
- **`pile`, `field` and all three `ragdolls` configs improve or hold steady; `shapes` and `mound` stay within noise and well below `4db6f02` (0 of 3,660 awake).** `pile` drops `477.0 → 472.5` in median and `513.4 → 498.0` in mean (max `1,099` at `k = 120`, 8 runs `> 800`, 2 `> 1,000`). `field` drops `968.5 → 966.5` / `1,067.0 → 1,066.1` (min `851`, max `1,552` at `k = 32`). Box-limbed `ragdolls` pooled 960 holds `172.0` median and trims mean `190.3 → 190.1` (`k = 298` `156`, `k = 328` `192`, `k = 377` `174`, max `1,208` at `k = 792`); with `shared,meshCorners` off, pooled 960 holds `173.0` and trims `198.7 → 198.5` (`k = 298` `199`, `k = 328` `172`, `k = 377` `187`, max `1,353` at `k = 570`); capsule-limbed `ragdolls` 240 moves `159.0 → 158.0` / `169.8 → 169.7` (max `479` at `k = 123`). `shapes` pooled 480 sits at `430.5` (`+8.0` vs `dc4aa8d`, single-sample SE `4.1`; `−14.5` vs `4db6f02`) and mean `453.6` (`+1.4`, single-sample SE `5.2`; `−30.3` vs `4db6f02`), with max dropping `1,258 → 1,112` (`k = 44`; 9 runs `> 800` vs 7 at `dc4aa8d`). `mound` 240 sits at `487.0` (`+1.0`, single-sample SE `7.5`; `−55.5` vs `4db6f02`) and mean `528.6` (`+5.1`, single-sample SE `10.5`; `−74.9` vs `4db6f02`, max `1,499` at `k = 118`).
- **Per-tick cost.** `surfaceTurnSpeed` runs once per awake body per tick inside `PhysicsRest.settle` with no divisions. Stepping identical-trajectory prefixes (before any sleep diverges) in `-c release` with `CLOCK_THREAD_CPUTIME_ID` (least of 10 alternating runs for `stack`/`pyramid`/`piles`, 7 for `landscape`/`mound`, 5 for `scatter`) isolates solver cost from OS preemption: `stack` (60 ticks, 34 awake) `0.3359 → 0.3352 ms/tick` (`−0.21%`), `pyramid` (60 ticks, 27 awake) `4.2206 → 4.2250` (`+0.10%`), `piles` (60 ticks, 26 awake) `19.7970 → 19.6359` (`−0.81%`), `scatter` (60 ticks, 27 awake, 2,500 bodies) `74.0398 → 74.0052` (`−0.05%`), `landscape` (160 ticks, 129 awake) `9.5728 → 9.4932` (`−0.83%`), and `mound` (120 ticks, 93 awake) `10.0043 → 9.9994` (`−0.05%`); four additional identical-trajectory checks confirm the noisy wall-clock bumps on `bridge` and `ragdolls` are purely preemption: `bridge` (120 ticks, 10 runs) `0.9293 → 0.9216` (`−0.84%`), `ragdolls` (120 ticks, 10 runs) `3.2180 → 3.2117` (`−0.20%`), `cart` (120 ticks, 10 runs) `0.1848 → 0.1797` (`−2.77%`), and `crowd` (90 ticks, 5 runs) `10.9253 → 10.9071` (`−0.17%`). In the dedicated least-of-5 wall-clock 600-tick run (`4db6f02 → dc4aa8d → now`, taking turns in one binary, host load average `34.2 → 82.8` on 36 cores): `stack` `0.330 → 0.331 → 0.333 ms/tick` (`34` awake, `resumed` `0.805 → 0.703 → 0.703`), `pyramid` `3.89 → 3.90 → 3.89` (`27` awake, `673.5` rows), `piles` `16.9 → 17.3 → 17.0` (`26` awake, `4,345.4` rows), `landscape` `14.8 → 17.5 → 14.4` (awake `356 / 424 / 477`, rows `464.5 / 477.6 / 496.6`, `vit` `23.96 / 23.70 / 23.97`), and `mound` `30.1 → 24.7 → 23.1` (awake `573 / 573 / 403`, rows `981.8 / 966.0 / 758.3`, `vit` `23.50 / 23.83 / 21.86`).

**What `rolled` does to the bundled examples.** The same ten scripts replayed for `carried` and `slack` (`smoke`, `foundry`, `stormwatch-shots`, `stormwatch-replay`, `USDRoundTrip` with a fresh workspace, `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact` and `traverse`) plus `Examples/Animation/RagdollFall.jsonl` (with `render` lines omitted) were replayed through `AgentSession` in `-c release` comparing `without: [.rolled]` against all eighteen corrections on. Every script passed with zero errors, and all eleven are byte-identical—including `foundry.scene.json` (restored afterward with `git checkout`), `stormwatch-shots`'s three exported files, `USDRoundTrip`'s 26 generated files, and `RagdollFall`'s 522 baked keyframes. Three additional physics/audio scripts (`ContactAudio`, `Examples/Animation/BouncingBall.jsonl` with `render` lines omitted, and `ImmersedAudio`) were also byte-identical against `without: [.rolled]` in `-c debug -Xswiftc -O`. Against `4db6f02`, only `foundry` and `stormwatch-replay` still differ, both from `carried` alone.

### The last two, against `shared` and `meshCorners`

Release build, Apple M5 Ultra, 16 December 2026, default solver settings, one thread, all in one binary, before being `"without":"carried,slack"` (commit `4db6f02`). Rest ticks over 3,000 ticks; checksums at 120 ticks. Times are the least of five runs over 600 ticks, taking turns (`stack` through `piles` overlapped with test compilation/execution; see the dedicated least-of-five timing run below for `stack`, `pyramid`, `piles`, `landscape` and `mound`). `slack` changes none of the 20 scenes (`"without":"slack"` is byte-identical to all 17 on every row); nine of twenty scenes (`pyramid`, `chain`, `scatter`, `cart`, `piles`, `field`, `mill`, `rollers` and `sprung`) are byte-identical to `4db6f02` at 120 ticks, and four more (`bridge`, `crowd`, `loaded` and `crowd, capsule limbs`, 13 of 20 total) are unchanged from `716c596`.

| Scene | Rest tick, `4db6f02` → now | ms per solved tick | Checksum at 120, `4db6f02` | Now | Moved by |
| --- | --- | --- | --- | --- | --- |
| stack | 38 | 0.327 → 0.332 | `e36f61f9d8f06b54` | `9b7fe24d997c489b` | carried |
| pyramid | 29 | 3.88 → 3.88 | `aa8392a7a400b024` | the same | nothing |
| chain | never | 0.0952 → 0.0941 | `2e9d3bc1517299c4` | the same | nothing |
| pile | 612 → 584 | 5.81 → 5.77 | `c0cae5d753613ecd` | `e94fc52cf7f549b2` | carried |
| shapes | 365 → 386 | 7.93 → 7.99 | `87f675088fc9fb43` | `9b5c483b0d7982db` | carried |
| landscape | 388 → 455 | 12.5 → 12.4 | `eb27bee4d99da148` | `2732cb9bec52949c` | carried |
| scatter | 31 | 64.3 → 64.4 | `c75c75eb55985b54` | the same | nothing |
| bridge | 1429 → 1016 | 0.937 → 0.926 | `96ee45cf0ae54e01` | `8acd199983c68eac` | carried |
| ragdolls | 184 → 159 | 2.93 → 3.04 | `f623ae04071576df` | `ce3eec5b84835cd5` | carried |
| ragdolls, capsule limbs | 139 → 153 | 3.01 → 3.04 | `2f6b4cf9c7d91fc5` | `e69ce72dbb3ddb98` | carried |
| cart | never | 0.183 → 0.183 | `2ee93e99dd290552` | the same | nothing |
| piles | 28 | 16.8 → 17.0 | `a59047a2b1e5b51c` | the same | nothing |
| mound | 606 → 632 | 18.3 → 18.6 | `4e061d59d828515a` | `93e9c518ff4bf36` | carried |
| field | 963 | 2.93 → 2.92 | `b5abfc41f282a0bb` | the same | nothing |
| crowd | 96 | 9.32 → 9.32 | `2c9b8e713980acb` | `4a6fba6885b8820e` | carried |
| crowd, capsule limbs | 94 → 92 | 7.79 → 8.59 | `1322fc6ba5b64916` | `484c85b5dcba08ed` | carried |
| mill | 29 | 0.474 → 0.473 | `2bd2ca21cfec1e1c` | the same | nothing |
| rollers | 1347 | 0.333 → 0.332 | `97c29028d893c3c8` | the same | nothing |
| sprung | 206 | 0.651 → 0.651 | `c3d1fb85ba01feed` | the same | nothing |
| loaded | 1359 | 0.237 → 0.237 | `f9054517f1018fed` | `78fd2fe35d716497` | carried |

`"without":"slack"` reproduces every `carried` checksum above, `"without":"carried,slack"` reproduces every `4db6f02` checksum above, `"without":"shared,meshCorners,carried,slack"` reproduces every `wedged` checksum below, and `"without":"all"` still reproduces every checksum from before all seventeen corrections. Because none of the 20 benchmark workloads or 3,660 sweep runs below uses a zero-`maxForce` spring, `slack` leaves every one of them bit-for-bit identical to `"without":"slack"`.

**The heaps, under many gravities** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000):

| Rest tick | Runs | Median: `wedged` → `4db6f02` → now | Mean: `wedged` → `4db6f02` → now | Awake at 3,000 |
| --- | ---: | --- | --- | --- |
| pile | 240 | 524.0 → 515.5 → 477.0 | 558.0 → 550.5 → 513.4 | 0 → 0 → 0 |
| shapes | 60 | 445.5 → 476.0 → 424.5 | 461.7 → 502.1 → 463.8 | 0 → 0 → 0 |
| shapes, k 0–239 | 240 | 429.5 → 446.5 → 409.0 | 453.0 → 488.4 → 438.4 | 0 → 0 → 0 |
| shapes, k 240–479 | 240 | 429.5 → 442.5 → 439.5 | 483.7 → 479.4 → 466.0 | 0 → 0 → 0 |
| shapes, pooled | 480 | 429.5 → 445.0 → 422.5 | 468.4 → 483.9 → 452.2 | 0 → 0 → 0 |
| landscape, k 0–239 | 240 | 616.0 → 629.0 → 622.0 | 726.8 → 729.9 → 743.1 | 0 → 0 → 0 |
| landscape, k 240–479 | 240 | 594.5 → 584.0 → 599.5 | 685.1 → 689.0 → 674.8 | 0 → 0 → 0 |
| landscape, pooled | 480 | 603.5 → 606.0 → 609.0 | 706.0 → 709.5 → 708.9 | 0 → 0 → 0 |
| mound | 240 | 559.0 → 542.5 → 486.0 | 624.0 → 603.5 → 523.5 | 0 → 0 → 0 |
| field | 60 | 969.0 → 969.0 → 968.5 | 1067.0 → 1067.0 → 1067.0 | 0 → 0 → 0 |
| ragdolls | 60 | 185.5 → 178.0 → 176.0 | 211.4 → 210.4 → 180.8 | 0 → 0 → 0 |
| ragdolls, k 0–239 | 240 | 181.0 → 181.0 → 172.5 | 204.4 → 205.1 → 180.5 | 0 → 0 → 0 |
| ragdolls, k 240–479 | 240 | 177.0 → 181.0 → 171.5 | 236.9 → 229.0 → 191.4 | 2 → 0 → 0 |
| ragdolls, k 480–959 | 480 | 179.0 → 181.0 → 172.5 | 218.3 → 224.2 → 194.6 | 0 → 0 → 0 |
| ragdolls, pooled | 960 | 179.0 → 181.0 → 172.0 | 219.5 → 220.6 → 190.3 | 2 → 0 → 0 |
| ragdolls (`without: shared,meshCorners`) | 960 | 179.0 → – → 173.0 | 219.5 → – → 198.7 | 2 → – → 0 |
| ragdolls, capsule limbs | 60 | 157.5 → 161.5 → 157.0 | 176.6 → 171.3 → 170.6 | 0 → 0 → 0 |
| ragdolls, capsule limbs | 240 | 163.0 → 162.0 → 159.0 | 178.8 → 181.4 → 169.8 | 0 → 0 → 0 |

What moved, and why:

- **`shapes` drops below `wedged` on both `k 0–239` and pooled 480.** `shared` already excludes spheres and capsules (`ContactSurfaces.contact` sets `shares` only on single-row contacts with `radius == 0`), so the `4db6f02` rise was not from round-on-flat sharing. Measuring a second 240 gravities (`k 240–479`) confirmed a real median rise (`429.5 → 445.0` pooled, +15.5, 95% CI `[+2.5, +31.0]`), while the `k 0–239` mean jump (`453.0 → 488.4`) was amplified by a quiet `wedged` tail (2 runs `> 800` vs 9 in `k 240–479`). With `carried` on (including the flat-face floor), `shapes` `k 0–239` falls to median `409.0` (−37.5 vs `4db6f02`, 95% CI `[−64.5, −17.5]`), mean `438.4` (−50.0, 95% CI `[−75.4, −24.3]`; 95 later, 145 earlier, 0 tied), exclusive quartiles `365.25` and `487.0` (down from `382.0` and `544.0`; `wedged` `383.0` and `498.75`), 3 runs `> 800` (down from 12; `wedged` 2), max `1,258` (`k = 44`; second slowest `1,134` at `k = 143`), 0 awake. Out-of-sample `k 240–479` lands at `439.5 / 466.0` (4 runs `> 800`, max `968` at `k = 404`, down from `2,746` at `4db6f02` and `2,132` at `wedged`), giving pooled 480 `422.5 / 452.2` (−22.5 median vs `4db6f02`, 95% CI `[−37.5, −7.0]`; −31.7 mean, 95% CI `[−50.8, −13.4]`; 215 later, 265 earlier, 0 tied; 7 runs `> 800`). (At `716c596`, turning `shared` off vs on with `carried` over `k 0–239` gave `420.0 / 454.6` vs `428.0 / 451.2`, confirming that keeping unconverged warm-start loads across already-touching dynamic-dynamic contacts eliminates the regression without changing `shared`.)
- **`pile`, `mound` and `ragdolls` all settle sooner, with 0 of 1,920 box-limbed ragdolls awake (0 of 3,660 across the full table).** `pile` drops by 38.5 ticks in median and 37.1 in mean (`515.5 → 477.0`, `550.5 → 513.4`); `mound` drops by 56.5 in median and 80.0 in mean (`542.5 → 486.0`, `603.5 → 523.5`); capsule-limbed `ragdolls` drops to `159.0 / 169.8` (0 awake). Across 960 box-limbed `ragdolls`, median falls `181.0 → 172.0` (−9.0, 95% CI `[−12.0, −5.0]`) and mean falls `220.6 → 190.3` (−30.3, 95% CI `[−39.7, −21.0]`; 408 later, 546 earlier, 6 tied; max `1,208` at `k = 792`; 0 awake). With `shared` and `meshCorners` left off, median falls `179.0 → 173.0` (−6.0, 95% CI `[−10.0, −3.0]`) and mean falls `219.5 → 198.7` (−20.8, 95% CI `[−33.7, −9.0]`; 421 later, 531 earlier, 8 tied; max `1,353` at `k = 570`; 0 awake): `k = 298` (199), `k = 328` (172) and `k = 377` (187) all sleep. `field` 60 is identical to `4db6f02` on all 60 runs (`968.5 / 1,067.0`).
- **What got worse or stayed flat, and per-tick cost.** On pooled 480 `landscape`, the `716c596` awake run (`k = 113`) now sleeps at tick `2,903` (and the earlier v1 `k = 219` sleeps at `713`), bringing `landscape` to `0/480` awake with pooled mean `708.9` (`−0.6` vs `4db6f02`'s `709.5`, `−4.7` vs `716c596`'s `713.6`), while the pooled median sits slightly higher at `609.0` (`+3.0` vs `4db6f02`'s `606.0`, `+9.0` vs `716c596`'s `600.0`). Compared with `716c596` (before the flat-face floor), `pile` (`474.0 → 477.0` / `505.4 → 513.4`), `mound` (`472.0 → 486.0` / `501.9 → 523.5`) and `ragdolls, capsule limbs` (`158.0 → 159.0` / `169.0 → 169.8`) are slightly slower though still well below `4db6f02`, while `shapes` (`432.0 → 422.5` / `458.8 → 452.2`) and `ragdolls` (`197.1 → 190.3` all-on, `201.1 → 198.7` `without: shared,meshCorners`) improved further; `stack` returns from `37` to `38` (`resumed` `0.703` vs `0.805` at `4db6f02`). In a dedicated least-of-5 timing run (`4db6f02` → `without: slack` → all 17, 600 ticks, taking turns in one binary, host load average 29–30 on 36 cores): `stack` `0.325 → 0.332 → 0.314 ms/tick` (`vit` `22.27 → 22.27`, `resumed` `0.805 → 0.703`, rest `38 → 38`), `pyramid` `3.82 → 3.80 → 3.82 ms/tick` (`17.16 → 17.16`, rest `29`, identical checksum), `piles` `16.3 → 16.3 → 16.4 ms/tick` (`7.44 → 7.44`, `resumed` `0.925`, 4,345 rows/slice, 26 awake ticks, rest `28`, identical checksum), `landscape` `12.1 → 12.2 → 12.2 ms/tick` (`23.96 → 23.70`, awake ticks `356 → 424`, rest `388 → 455`), and `mound` `18.1 → 18.3 → 17.9 ms/tick` (`23.50 → 23.83`, rows `982 → 966`, 573 awake ticks in the first 600, rest `606 → 632`). The earlier `Courier` limp-fall creep regression is resolved by `slack` above (`21/40 → 0/40` awake, median `3,000 → 191.5`, max `267`).

**What `carried` and `slack` do to the bundled examples.** Ten scripts were replayed through `AgentSession` before (`without` `carried,slack`, and also `without` `slack`) and after (all seventeen on): the seven checked for `shared`/`meshCorners` (`smoke`, `foundry`, `stormwatch-shots`, `stormwatch-replay`, `USDRoundTrip` with a fresh workspace, `RiggedArm`, `Deformables`) plus `ContactPatch`, `LiquidImpact` and `traverse`. Every script passed with zero errors. All ten are byte-identical against `without` `slack` (`carried` alone). Against `4db6f02` (`without` `carried,slack`), eight of the ten—`smoke`, `stormwatch-shots` (including its exported EDL, OTIO and scene), `USDRoundTrip` (including both generated projects and USD exports), `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact` and `traverse`—are byte-identical, and `foundry.scene.json` saved by `foundry` is byte-identical. Only `foundry` and `stormwatch-replay` differ (both from `carried`, unchanged by `slack`):

- `foundry`: after the kiln wall breaks, rubble contacts rearrange (`69 → 65` at tick 100, `60 → 64` at tick 232), `Coal bin`'s contact on `Hearthstone` at tick 232 shifts by `64.4 nm` (`Counterweight` is unchanged), and the reported footfall at tick 227 moves from `Kiln wall/rubble:30.b` back to `Hearthstone` (both `stone`).
- `stormwatch-replay`: before the break (`tick 460`) everything is byte-identical. Post-break rubble contact counts rearrange (`71 → 71` at tick 641, `71 → 75` at 729, `73 → 79` at 752, `71 → 67` at 792, `68 → 65` at 1110); the reported footfall remains `Kiln wall/rubble:5` (`stone`) at tick 729 (world point shifts by `0.187 mm`), `Coal bin–Hearthstone` and `Coal bin–Counterweight` contact points stay at the same coordinates (differing only in `wetness` `0.9055411 → 0.906435` and `tangentSpeed` `2.367092e-18 → 2.3670745e-18`), and all assertions pass.

In addition, `Examples/Animation/RagdollFall.jsonl` (replayed with `render` lines omitted, the only bundled script with a `mode: "limp"` ragdoll) passes with zero errors and drops from `910` to `522` baked keyframes over 150 ticks (vs `527` at `716c596`) because the limp figure stops jittering and settles cleanly.

### The last two, against `wedged`

Release build, Apple M5 Ultra, 15 December 2026, default solver settings, one thread, all in one binary, before being `"without":"shared,meshCorners"`. Rest ticks over 3,000 ticks; checksums at 120 ticks. Times below are the least of five runs over 600 ticks (the initial full sweep ran under load average 14–20; `landscape` and `scatter` were also re-timed together under lighter load in the cost check below). Rows not listed did not move: stack, pyramid, chain, cart, piles, field, mill, rollers, sprung and loaded.

| Scene | Rest tick, `wedged` → now | ms per solved tick | Checksum at 120, `wedged` | Now | Moved by |
| --- | --- | --- | --- | --- | --- |
| pile | 559 → 612 | 5.90 → 5.84 | `51444b0f86fd2884` | `c0cae5d753613ecd` | shared |
| shapes | 461 → 365 | 8.06 → 7.96 | `5230e244e7566f50` | `87f675088fc9fb43` | shared |
| landscape | 516 → 388 | 9.21 → 12.5 | `24edec1bcca368d` | `eb27bee4d99da148` | shared, meshCorners |
| scatter | 31 | 64.3 → 64.2 | `b742a45b46446c6a` | `c75c75eb55985b54` | meshCorners |
| bridge | 1457 → 1429 | 0.953 → 0.947 | `58bef4f9ab9098f` | `96ee45cf0ae54e01` | shared |
| ragdolls | 152 → 184 | 3.11 → 3.00 | `d15e248a097b314b` | `f623ae04071576df` | shared |
| ragdolls, capsule limbs | 151 → 139 | 2.93 → 2.98 | `c8f3314bdc04d9b` | `2f6b4cf9c7d91fc5` | shared |
| mound | 633 → 606 | 14.9 → 18.4 | `8d05984fd4623823` | `4e061d59d828515a` | shared |
| crowd | 94 → 96 | 9.51 → 9.53 | `25fb0fd5b97b3491` | `2c9b8e713980acb` | shared |
| crowd, capsule limbs | 94 | 7.93 → 7.86 | `c51622330ae46736` | `1322fc6ba5b64916` | shared |

`"without":"shared,meshCorners"` reproduces every `wedged` checksum above, and `"without":"all"` still reproduces every checksum from before all fifteen corrections.

**Per-tick cost.** The apparent rise in `ms per solved tick` on `landscape` and `mound` is a trajectory and tail-length artifact, not per-contact cost. `PhysicsBenchmark.Result.millisecondsPerTick` divides only by `awakeTicks` (ticks with at least one solved slice). In a dedicated 600-tick timing run (least of five per run, and least of five per tick for the binned breakdown):

| Scene, 600 ticks | Condition | ms/tick | Awake ticks | Total ms | Rows/slice | Vel. iters/slice | Mean awake/tick (600) | Tail ticks (1–25 awake) | Heavy ticks (176–225 or 226–400 awake) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- | --- |
| landscape | `wedged` (both off) | 8.76 | 485 | 4084.0 | 335 | 18.1 | 123.0 | 139 × 0.46 ms | 346 × 11.62 ms |
| landscape | `shared` only | 7.65 | 569 | 4486.1 | 315 | 23.7 | 130.5 | 201 × 0.56 ms | 368 × 11.88 ms |
| landscape | `meshCorners` only | 11.1 | 328 | 3756.3 | 462 | 24.0 | 117.4 | none | 328 × 11.45 ms |
| landscape | now (both on) | 11.2 | 356 | 3951.4 | 465 | 24.0 | 124.9 | none | 356 × 11.10 ms |
| mound | `wedged` (both off) | 13.2 | 573 | 7496.8 | 737 | 18.6 | 299.8 | 132 × 1.11 ms | 441 × 16.67 ms |
| mound | `shared` only | 16.8 | 573 | 9400.1 | 982 | 23.5 | 370.0 | 13 × 1.12 ms | 560 × 16.76 ms |
| mound | `meshCorners` only | 13.8 | 573 | 7491.0 | 737 | 18.6 | 299.8 | 132 × 1.11 ms | 441 × 16.65 ms |
| mound | now (both on) | 17.3 | 573 | 9391.1 | 982 | 23.5 | 370.0 | 13 × 1.12 ms | 560 × 16.74 ms |

On `landscape`, `now` has no cheap 1–25-body straggler tail at all (356 heavy ticks vs 346 heavy + 139 tail ticks), so total time actually falls by 3.2% (4,084 → 3,951 ms) and heavy-tick cost falls by 4.5% (11.62 → 11.10 ms). On `mound`, `now` keeps the main island awake for 560 ticks instead of 441 + 132 tail ticks (driven purely by `shared`, as `mound` has no mesh), while heavy-tick cost is 16.67 → 16.74 ms (+0.4%). Stepping identical forked states from `wedged` for a single tick (least of nine) confirms zero measurable per-contact overhead across all active checkpoints: `landscape` `t = 60, 100, 150, 220, 300` (200–188 awake) runs `6.14 → 6.08`, `12.42 → 12.21`, `16.04 → 16.04`, `16.58 → 16.33`, `15.90 → 15.62` ms (−1.8% to 0.0%); `mound` `t = 60, 100, 150, 220, 320, 450` (392–377 awake) runs `5.53 → 5.45`, `14.92 → 14.92`, `19.10 → 19.11`, `20.41 → 20.26`, `20.26 → 20.28`, `19.72 → 19.85` ms (−1.4% to +0.7%). In the same run `scatter` timed 55.1 → 55.5 ms/tick (+0.7%) and `landscape` 8.22 → 11.2 ms/tick.

**The heaps, under many gravities** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000):

| Rest tick | Runs | Median: `wedged` → now | Mean: `wedged` → now | Awake at 3,000 |
| --- | ---: | --- | --- | --- |
| pile | 240 | 524 → 515.5 | 558 → 550.5 | 0 → 0 |
| shapes | 60 | 445.5 → 476.0 | 461.7 → 502.1 | 0 → 0 |
| shapes | 240 | 429.5 → 446.5 | 453.0 → 488.4 | 0 → 0 |
| landscape | 240 | 616 → 629 | 726.8 → 729.9 | 0 → 0 |
| landscape, k from 240 | 240 | 594.5 → 584 | 685.1 → 689.0 | 0 → 0 |
| landscape, pooled | 480 | 603.5 → 606 | 706.0 → 709.5 | 0 → 0 |
| mound | 240 | 559 → 542.5 | 624 → 603.5 | 0 → 0 |
| field | 60 | 969 → 969 | 1067 → 1067 | 0 → 0 |
| ragdolls | 60 | 185.5 → 178 | 211.4 → 210.4 | 0 → 0 |
| ragdolls, k 0–239 | 240 | 181 → 181 | 204.4 → 205.1 | 0 → 0 |
| ragdolls, k 240–479 | 240 | 177 → 181 | – → 229.0 | 2 → 0 (of 960) |
| ragdolls, k 480–959 | 480 | 179 → 181 | – → 224.2 | (included above) |
| ragdolls, capsule limbs | 60 | 157.5 → 161.5 | 176.6 → 171.3 | 0 → 0 |
| ragdolls, capsule limbs | 240 | 163 → 162 | 178.8 → 181.4 | 0 → 0 |

Across the 480 pooled `landscape` runs, `now` is later on 246, earlier on 232 and tied on 2 (mean difference +3.5 ticks, 95% CI −28.5 to +36.5), showing no delay relative to `wedged`. Leaving either switch out hurts `landscape`:

| Landscape combination | Runs | Median | Mean | Awake at 3,000 |
| --- | ---: | ---: | ---: | ---: |
| `wedged` (neither) | 480 | 603.5 | 706.0 | 0 |
| `corners` on all mesh pairs (no `shared`) | 240 | 643.0 | 774.2 | 1 |
| `meshCorners` alone (no `shared`) | 240 | 692.5 | 856.4 | 0 |
| `shared` alone (no `meshCorners`) | 480 | 658.5 | 768.2 | 1 |
| `shared` + all mesh pairs | 240 | 653.0 | 765.4 | 0 |
| `shared` + `meshCorners` (now) | 480 | 606.0 | 709.5 | 0 |

**Why `shapes` rose** (resolved by `carried` above). `shapes` sits on terrain with no triangle mesh (`without: [.meshCorners]` gives identical ticks), so `shared` alone moves it. Over 240 runs (`k 0–239`), the shift is real and concentrated in the upper tail: median `429.5 → 446.5` (+17.0, 95% CI `[0.0, +45.5]`), mean `453.0 → 488.4` (+35.4 ± 23.7, 128 later, 110 earlier, 2 tied), lower quartile unchanged (`383 → 382`), upper quartile `498.75 → 544.0`, max `980 → 1,419`, 0 awake at 3,000. On the same 240 gravities, `shapes` without `corners` is `441.5 / 482.1 / 0`, and before `rollingLoad` (`without` the last eight) is `528.5 / 629.1 / 1`. Unshared `corners` had artificially damped sliding corners and shaved ~29 ticks off the mean below the un-cornered baseline; `shared` returns `shapes` to that baseline while remaining 15.5% faster in median than before `rollingLoad`. The four slowest `now` runs (`k = 18, 119, 124, 128`) all end on rolling spheres and capsules, not spinning boxes or hulls.

**Why box-limbed ragdolls looked late at 60 runs.** The 60-gravity median has a standard error of about 12 ticks, and rest ticks are chaotic across gravities. Over 960 runs (`k 0–239`, `240–479`, `480–959`), `wedged` gave medians `181, 177, 179` against `181, 182.5, 181` before `rollingLoad`, so the earlier 185.5 vs 171 gap was sampling noise. With `shared` and `meshCorners`, the 60-run median is 178 and all three larger blocks have median 181 with 0 of 960 awake at 3,000.

**What the two do to the bundled examples.** Seven scripts were run with `.build/release/meridian run` before (`without` `shared,meshCorners`) and with both on: `smoke`, `foundry`, `stormwatch-shots`, `stormwatch-replay`, `USDRoundTrip` (with a fresh `--workspace`), `RiggedArm` and `Deformables`. Every script passed with zero errors. `smoke`, `stormwatch-shots` (including its exported EDL, OTIO and scene), `USDRoundTrip` (including both generated projects and USD exports), `RiggedArm` and `Deformables` are byte-identical, and `foundry.scene.json` saved by `foundry` is byte-identical. Only `foundry` and `stormwatch-replay` change, both after the kiln wall breaks: rubble contacts rearrange (`Coal bin` contact points shift by under 50 nm), and the reported footfall moves from grass to a rubble stone (`Kiln wall/rubble:30.b` at tick 227 in `foundry`; `Kiln wall/rubble:5` at tick 729 in `stormwatch-replay`).

### The last three, against `held`

Release build, Apple M5 Ultra, 15 December 2026, default solver settings, one thread, all in one binary, before being `"without":"claimed,corners,wedged"`. Rest ticks over 3,000 ticks; times the least of seven runs over 600 ticks, taking turns, on a machine with a load average of 21. Rows not listed did not move: stack, pyramid, chain, cart, piles, field, mill, rollers, sprung and loaded.

| Scene | Rest tick, `held` → now | ms per solved tick | Checksum at 120, `held` | Now | Moved by |
| --- | --- | --- | --- | --- | --- |
| pile | 555 → 559 | 6.28 → 6.17 | `70c4ede5845cdbf2` | `51444b0f86fd2884` | corners |
| shapes | 374 → 461 | 8.08 → 8.34 | `86cab516c56047f0` | `5230e244e7566f50` | corners |
| landscape | 631 → 516 | 12.7 → 10.3 | `5521eacf0bc2b304` | `24edec1bcca368d` | claimed, corners |
| scatter | 31 | 73.9 → 72.5 | `b742a45b46446c6a` | the same | nothing |
| bridge | 1447 → 1457 | 0.98 → 1.05 | `59c5b1e2bac9d4b1` | `58bef4f9ab9098f` | corners |
| ragdolls | 144 → 152 | 3.07 → 3.23 | `cc0d0eae02a7a017` | `d15e248a097b314b` | corners |
| ragdolls, capsule limbs | 173 → 151 | | `3a7135ce0ebf164f` | `c8f3314bdc04d9b` | corners |
| mound | 481 → 633 | 19.1 → 16.4 | `ac2b079f7d718e3e` | `8d05984fd4623823` | corners |
| crowd | 97 → 94 | 11.0 → 9.6 | `356a2cd8e588f9d3` | `25fb0fd5b97b3491` | corners |
| crowd, capsule limbs | 94 | | `1512d367b5bca1ad` | `c51622330ae46736` | corners |

"Moved by" names what, left out alone, changes the checksum at 120 ticks; `wedged` changes none. The landscape rests at 712 without `claimed`, 460 without `corners` and 516 without `wedged`. `"without":"claimed,corners,wedged"` gives every checksum `held` gave, `"without":"springs,rollingLoad,held,claimed,corners,wedged"` every one before `rollingLoad`, and `"without":"all"` every one before all of them.

**The heaps, under many gravities**, as for `held` below, and with the landscape run again over a second 240 gravities, k from 240:

| Rest tick | Runs | Median: before `rollingLoad`, `held`, now | Mean | Awake at 3,000 |
| --- | ---: | --- | --- | --- |
| pile | 240 | 546, 533, 524 | 664, 594, 558 | 3, 1, 0 |
| shapes | 60 | 606, 415, 446 | 666, 492, 462 | 0, 0, 0 |
| landscape | 240 | 609, 638, 616 | 760, 790, 727 | 5, 3, 0 |
| landscape, k from 240 | 240 | 615, –, 595 | 762, –, 685 | 4, –, 0 |
| mound | 240 | 563, 574, 559 | 677, 680, 624 | 1, 3, 0 |
| field | 60 | 1158, 969, 969 | 1190, 1067, 1067 | none |
| ragdolls | 60 | 171, 183, 186 | 214, 236, 211 | none |
| ragdolls, capsule limbs | 60 | 157, 162, 158 | 179, 187, 177 | none |

None of the 960 heaps was awake at 3,000 ticks. Before `rollingLoad` 13 of the same 960 were, and with `held` 7 of the 720 it was run on. Each median is within 5% of before `rollingLoad` but that of the heap of box-limbed figures, which `held` had already put 7% later and which is now 9% later, 15 ticks. Its mean is 1.5% under before, and sixty runs of it give a median with a standard error of about 12 ticks.

Each correction left out alone, over the first 240 landscapes, with `corners` given to every pair as it first was:

| Landscape, 240 runs | Median | Mean | Awake at 3,000 |
| --- | ---: | ---: | ---: |
| All three | 643 | 774 | 1 |
| Without `claimed` | 696 | 873 | 2 |
| Without `corners` | 600 | 742 | 3 |
| Without `wedged` | 654 | 802 | 2 |

**Why `corners` originally left a mesh alone** (resolved by `shared` and `meshCorners` above). Given to every pair, `corners` put the landscape's median at 643 and 657 over the two sets of 240, against 600 and 620 without it and 609 and 615 before `rollingLoad`. Over the 480 the median was 41 ticks later, with a 95% interval by resampling of 4 to 66, and the mean 34 ± 27. Most of the cost was in the slow half: the lower quartile was the same, and run by run it was later as often as it was earlier. The long runs traced are a ball or a capsule rolling to and fro in a hollow of the land, or a ball that rolled about the dish and back into the heap, none of them at a corner; the switch changes which runs end that way, and the cause was not found. On this land one point of contact is more often a vertex of the mesh under the face of a box or a gem than a corner of the body, and taking it as a corner rounded to the body's size gives it far more friction against spin than a vertex has. Left off pairs with a mesh, the landscape's medians are 616 and 595 and none of 480 is awake at 3,000. The case `corners` was made for, a hull or a box on a floor and between neighbours, is a pair of convex bodies and keeps it.

**What the three do to the bundled examples.** The smoke test, the rigged arm, the contact patch, the workshop, the harbour, the lightkeeper, the traverse, the liquid impact, the deformables, Breakwater and Sluice give the same output, and the foundry, the harbour and the lightkeeper save the same scenes. In the foundry and in Stormwatch's replay the rubble of the broken kiln wall, whose pieces land on their corners, lies otherwise: the contacts reported at the end name other pieces with other impulses, and in the replay the footfall reported at tick 729 is taken on grass where it was taken on the hearthstone. No entity those two report moved, and every example finishes as before.

### Now, against the first seven

Release build, Apple M5 Ultra, 14 December 2026, default solver settings, one thread. Before is the commit `springs` and `rollingLoad` started from. Times are the least of five runs over 600 ticks, the two builds taking turns, on a machine busy with other work. The checksum is after 120 ticks. The five rows `held` moves were run again on 15 December, rest ticks over 3,000 ticks, times in one binary with `"without":"springs,rollingLoad,held"` for before, the least of ten runs on a machine with a load average of 27 to 47; two runs of five of the same build differed by up to a tenth.

| Scene | Rest tick | Asleep at 2,400 | ms per solved tick | Checksum at 120, before | Now | Moved by |
| --- | --- | ---: | --- | --- | --- | --- |
| stack | 38 | 10 | 0.37 → 0.37 | `e36f61f9d8f06b54` | the same | nothing |
| pyramid | 29 | 55 | 3.79 → 3.88 | `aa8392a7a400b024` | the same | nothing |
| chain | never | 0 | 0.09 → 0.10 | `2e9d3bc1517299c4` | the same | nothing |
| pile | 472 → 555 | 200 | 6.26 → 6.72 | `1a37a2890134c9fb` | `70c4ede5845cdbf2` | rollingLoad, held |
| shapes | 727 → 374 | 200 | 11.9 → 9.53 | `9ac5426ad2db87e3` | `86cab516c56047f0` | rollingLoad, held |
| landscape | 534 → 631 | 200 | 15.3 → 13.0 | `b4158b1551c16dfe` | `5521eacf0bc2b304` | rollingLoad, held |
| scatter | 31 | 2,500 | 85.8 → 81.4 | `9873b29bfbbef7be` | `b742a45b46446c6a` | rollingLoad, held |
| bridge | 1447 | 36 | 0.92 → 0.92 | `59c5b1e2bac9d4b1` | the same | nothing |
| ragdolls | 169 → 144 | 88 | 2.99 → 3.00 | `c45ad6ca0459e371` | `cc0d0eae02a7a017` | rollingLoad |
| ragdolls, capsule limbs | 255 → 173 | 88 | 3.37 → 2.87 | `e84a5834ff0bb149` | `3a7135ce0ebf164f` | rollingLoad |
| cart | never | 0 | 0.152 → 0.188 | `d52e3a2230c823af` | `2ee93e99dd290552` | springs, rollingLoad |
| piles | 28 | 600 | 15.7 → 16.4 | `a59047a2b1e5b51c` | the same | nothing |
| mound | 525 → 481 | 392 | 13.1 → 20.6 | `e29196b2df7885fd` | `ac2b079f7d718e3e` | rollingLoad, held |
| field | 1130 → 963 | 1,601 | 3.47 → 3.54 | `4a8a0808d623530a` | `b5abfc41f282a0bb` | rollingLoad |
| crowd | 97 | 352 | 10.1 → 10.3 | `e14b6989ed3f8418` | `356a2cd8e588f9d3` | rollingLoad |
| crowd, capsule limbs | 94 | 352 | 8.20 → 8.38 | `3bfbd824e7db8a11` | `1512d367b5bca1ad` | rollingLoad |
| mill | 29 | 21 | 0.52 → 0.50 | `1bfb24865e9a09a0` | `2bd2ca21cfec1e1c` | springs |
| rollers | 1347 | 40 | 0.32 → 0.33 | `6bcff0d172dcaa32` | `97c29028d893c3c8` | rollingLoad |
| sprung | 206 | 36 | 0.66 | new | `c3d1fb85ba01feed` | springs |
| loaded | 1359 | 28 | 0.23 | new | `f9054517f1018fed` | rollingLoad |

The chain of rods swings on without loss and the cart is driven without end; neither ever rested. `"without":"springs,rollingLoad,held"` gives the checksum before, `"without":"held"` the one `rollingLoad` gave on its own (pile `f0e544aa1be6e323`, shapes `45c32a890d64e1ec`, landscape `262201f848ccf48e`, scatter `ae1bddffce24b67f`, mound `d2bce04e22aba34f`), and `"without":"all"` the one `all` gave before, in every scene that had one.

**The heaps, under many gravities.** A heap is chaotic: one part in a million on gravity moves its rest tick by hundreds, so one run says little. In the default run the pile rests at 555, the landscape at 631 and the mound at 481, against 472, 534 and 525 before and 540, 723 and 603 with `rollingLoad` and without `held`. Each heap was run for 3,000 ticks under gravities `g · (1 + k · 10⁻⁶)`, k from 0, and one awake at the end counted as 3,000:

| Rest tick | Runs | Median: before, without `held`, now | Mean | Awake at 3,000 |
| --- | ---: | --- | --- | --- |
| pile | 240 | 546, 519, 533 | 664, 599, 594 | 3, 3, 1 |
| shapes | 60 | 606, 422, 415 | 666, 514, 492 | 0, 1, 0 |
| landscape | 240 | 609, 612, 638 | 760, 809, 790 | 5, 9, 3 |
| mound | 240 | 563, 555, 574 | 677, 699, 680 | 1, 5, 3 |
| field | 60 | 1158, 969, 969 | 1190, 1067, 1067 | none |
| ragdolls | 60 | 171, 183, 183 | 214, 236, 236 | none |
| ragdolls, capsule limbs | 60 | 157, 162, 162 | 179, 187, 187 | none |

Over 240 landscapes the mean is 4% later than before, 31 ± 41 ticks taken gravity by gravity, where without `held` it was 6.5%, 49 ± 46. The first sixty gravities alone give 691, 800 and 873: the 16% that was reported without `held` came from them, and sixty draws are too few for a tail this long, whose mean has a standard error of 60 to 70 ticks. The mound is as it was before within half a percent and the pile is 11% earlier. Three of the nine landscapes awake without `held` had lost a ball through the ground (see below) and the other six had not; none was lost with it, which is chance.

Of the three mounds awake now, one is a hull and one a box turning for good between two corners; the box's mound is awake without `held` too. The third is a ball held between two bodies by friction alone, with contact normals nearly level, so that it is neither borne nor squeezed. The mound awake before and the three landscapes awake now were not looked at. The field and both heaps of figures are not moved by `held`.

**Cost.** The cart, whose springs and motors are now bounded, costs 24% more, 0.04 ms a tick. Elsewhere the difference is a few percent or follows from how long the heap stays awake: the mound has 391 of 392 asleep at tick 600, and is solved to the end of the run. `sprung` takes 0.27 to 0.95 ms a tick over 1 to 8 substeps, where it took 3.3 to 18 without `springs`.

**What `held` does to the bundled examples.** The smoke test, the rigged arm, the contact patch, the workshop, the harbour, the lightkeeper, the traverse, the liquid impact, the deformables, the foundry, Stormwatch's replay and Sluice give the same output with it as without it. In Breakwater one contact point of its verification moves by 2 µm.

**What `rollingLoad` does to the bundled examples.** The smoke test, the rigged arm, the contact patch, the workshop, the harbour, the lightkeeper, the traverse, the liquid impact and the deformables give the same output. Stormwatch and its replay differ by 3 µm at most, Breakwater by 0.07 mm and Sluice by 0.02% in its peak force. The foundry's rolling ball ends 3 cm from where it did, 4% slower.

**Thread sanitizer.** The run listed at the end of the next section, with `JointCouplingTests`, `SpringSweepTests` and `RollingLoadTests` added to its filter: 76 tests, one of them a measurement that is skipped, no failures, and no report from the sanitizer.

### The first seven, against what there was

Release build, Apple M5 Ultra, 14 December 2026, default solver settings, one thread. Before is the commit the first six corrections started from, and now is with those and `parted`, the first seven. Times are the least of three runs on a shared machine and vary by about 5%; everything else is the same on every run. The five rows `parted` moved were timed again with it on a busier day, so their times are not to be read against the others: Cost, below, has them back to back.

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

| Longer runs: rest tick, and bodies asleep where it never came | Before | With six | With seven |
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
- **Replays pinned from older commits.** `RagdollGoldenTests` leaves every correction out to replay a scene saved before capsules, and `DistanceJointGoldenTests` leaves `spin` out, since its rods and ropes hang balls that roll on a floor; with those left out both give the bytes they always gave (with the tightened gate, `carried` no longer moves `DistanceJointGoldenTests`). No other pinned replay moved.
- **Thread sanitizer.** `swift test --sanitize=thread --filter "PhysicsIslandTests|IslandCrossLaneTests|PhysicsIslandCommandTests|TurningSweepTests|DrivenSweepTests|TurningFrictionTests|SqueezedSleepTests|SweepStallTests|JointStopRestTests/testALimb|JointStopRestTests/testAFigure|PhysicsChangesTests/testAFork"` runs the island and sweep tests and the new ones: 43 tests, no failures, and no report from the sanitizer.

## What is approximate or missing

- **Two heaps sleep a little later with `parted`.** Shapes at tick 727 in place of 650, and the capsule-limbed heap at eight substeps at 175 in place of 152. In shapes the last body awake was looked at and is a capsule rolling at a centimetre a second; the heap at eight substeps was not looked at.
- **The cycle was traced at four substeps only.** That the heap slept at two, three, six and eight without `parted` is put down to how deep the shin strikes in each, which was reasoned and not measured.
- **Only what a point's depth asks for is bounded.** A pair is still moved by the position pass for every other contact and joint of its two bodies, and nothing keeps those from carrying it apart. In the heap between ticks 1400 and 1500 no other pair was parted more than a few times. A resting body may also be put back a hair clear of what bears it, by no more than its loads carry it in a slice; that pair keeps its contact and was not changed.
- **With `depths` left out the over-measure is back**, whatever is asked of `parted`, so that the bytes from before both can be had.
- **The bound gives a driven body no more position correction than its weight's fall.** A weightless driven body is corrected only through its velocity.
- **A kinematic body still drags what is welded to it through a fixed thing**, as the table of springs says.
- **A corner's patch is a guess.** `corners` takes a corner as rounded to the least half-width of the thinner body (ignoring a triangle mesh's AABB, which clamps flat sheets to 0.01 m), as a ball of that size flattened by relief alone, because nothing in a box or a hull says how sharp its corners are. A sharp corner on a hard floor has a smaller patch and less friction against spin; the guess is enough to stop a hull or a box turning between two corners for good, which none of 480 heaps without a mesh did. A one-row contact of a box that is in fact an edge seen end-on is taken as a corner too. `shared` evaluates the remaining spin budget from the current iteration's stored `slide` before updating `slide`, and leaves warm start and `begin` unchanged.
- **`stacked` requires `carried` at 1 substep (and `paired` for X-sorted 1-substep `full` box towers).** Primitive `.box` towers now pass `800/800` `solo` and `800/800` `full` across all five yaw steps (`0.00–0.785 rad`), substeps `1, 2, 4, 8`, and `k = 0..39` under the extended `stacked` plus `paired`. Without `carried`, dynamic-dynamic faces have `bias = 0` (`supportSpeed = slop / Game.timeStep = 0.0006 m/s`), so `PhysicsConstraint.load` cannot raise newly loaded `+Z` corners while lowering unloading `−Z` corners and cached stack weights drain over ticks 1–8 (`crate2–crate3`: `18.2 → 10.1 N` vs `19.6 N`); at 1 substep both `hull solo` (`1.98 m`) and `box solo` (`0.547 m`) stay awake past tick 600, which is inherent to leaving `carried` off. Without `paired`, `box solo` remains `800/800` while X-sorted 1-substep `box full` drops `crate2–crate3` across a `7.8 µm` tick-2 cold-start gap (`640/800`). Separately, at very high velocity iteration counts (e.g. `vit = 64` at 1 substep without `stacked`), `IslandSolver.hold`'s per-body `min(1, gain / speed)` clamp scales adjacent stacked bodies by slightly different fractions and can open a small gap between them.
- **The persistence skin in `paired` covers cached dynamic-dynamic box-box and non-mesh convex (`ContactPatch.general`) pairs, clearing every awake run and `≥ 1,000`-tick tail across 6,720 ragdoll runs.** The self-sustaining cold-start crawl on `ragdolls` `k = 298` at `wedged` was cleared by `carried`, and the remaining substep-alternating cycles (unprojected speculative rigid stops on isolated `doll4`/`doll6` limbs, zero-skin transient parting between pinched dynamic boxes on `k = 1,478` and the other slowest box tails, and `0.5 µm`-skin parting on pinched capsule limbs such as `doll0.shinR <-> doll4.thighL` on `k = 653` and `k = 105`) are fixed by `paired` (box all twenty-one: `0/2,880` awake, `max = 927`; box `without: shared,meshCorners`: `0/2,880` awake, `max = 819`; capsule all twenty-one: `0/960` awake, `mean = 164.87`, `max = 447`, down from `1,149` on `dc4aa8d`, `554` on `487199f + stacked`, and `2,038` with box-only `paired`; capsule `k = 0` at 2 substeps: `133` vs `466` with box-only `paired`; box `k = 1,478` `3,000 → 146`, `k = 1,362` `2,244 → 146`, `k = 1,093` `2,822 → 207`). Primitive sphere-sphere and sphere-box pairs, triangle meshes, cold pairs, sleeping pairs, triggers, swept casts, and dynamic-static pairs intentionally keep their existing zero-skin/margin behaviour (adding the skin to dynamic-static box-box pairs slowed `sprung` at 1 substep from `1,088` to `1,217` ticks, while keeping it dynamic-dynamic leaves `sprung` at 1 substep bit-identical at `1,088`; adding it to primitive sphere pairs slightly worsened capsule `ragdolls` `k = 0–239` to `max = 912`).
- **Active-spring bodies still skip `hold`, while limp ragdoll `Courier` creep is fixed by `slack`.** The `Courier` limp-fall creep (`2/40` awake, median `1,787` at `4db6f02`; `21/40` awake, median `3,000` with `carried` alone at `716c596`) was caused by `Ragdoll.slack` (`maxForce: 0`) still failing the `softness > 0` check in `IslandSolver.sprung` and `drive != nil` in `Joint.gives`, leaving every limp bone without `hold` or `calming` and under the `0.0005 m/s` `steady` threshold. With `slack`, `40/40` `Courier` runs sleep at tick `164–267` (median `191.5`, `k = 0` at `196`, identical to `drive = nil`; `0/40` awake without `carried` as well, median `171.0`, max `209`), and `RagdollCapsuleTests.testALimpCapsuleFigureLiesOnTheFloorAndFallsAsleep` is restored at 4 substeps with all corrections on (`maxY` bound `0.45 → 0.50 m` for the side-lying `RightArm` shoulder at `0.450 m` at `k = 0`). A body with a genuinely *active* spring (`maxForce == nil` or `> 0`) still intentionally skips `hold` (so a damper does not carry gravity) and `calming`, relying on `mechanism.lead` and `PhysicsConstraint.project`.
- **`wedged` asks for half the weight over the tick.** A body lifted by less, a quarter of its weight by friction while it leans on a sleeping neighbour for the rest, is not borne by it. The body is borne by the lift of the tick as solved, so one whose contacts carry it only every other tick is not.
- **Round bodies rock in the hollows of the land.** `rolled` removes the `half.norm` overcount in `PhysicsRest.settle` so spheres and 2:1 capsules are no longer held awake down to `0.0289` and `0.0204 m/s`, and `downslope` prevents free bodies from freezing at a shallow turnaround apex when a slope exceeds what rolling resistance or friction can hold (leaving pooled 480 `landscape` at `665.5 / 761.7`, 0 awake, max `2,856` at `k = 113`, vs `673.5 / 771.0` for `dc4aa8d + downslope` and `577.5 / 650.3` for `rolled` alone without `downslope`). The remaining tail is genuine low-loss stone-on-stone rolling (`c_r ≈ 0.00109–0.00179`) in shallow mesh hollows. Combining `stacked` and `paired` lowers pooled 480 `landscape` to `629.0 / 727.91` (`0` awake, `4` runs `> 2,000`, `max = 2,171` at `k = 208`), while `k = 0` sits at `755` without `paired` and `677` with all twenty-one corrections on (above the original `600`-tick cap in `CornerSpinTests`, which stays at `1,200`). Only ultra-shallow slopes starting from rest whose single-tick velocity stays inside `RigidBody.atRest`'s `0.0001` snap floor (`tan − c_r ≲ 0.00086 · min(1, r)`) still remain stationary (e.g. a 0.20 m stone ball sleeps at `tan = 0.0016` and rolls at `0.0018`; a 0.25 m ball on `rolling = 0.05` felt sleeps at `tan = 0.050` and rolls at `0.0505`).
- **The patch is the last slice's.** A ball that has just landed is resisted by relief alone until its load is carried over, a tick or so, and a blow does not count as a load.
- **Hertz is for a patch small beside the body**, and the half-width is bounded at a quarter of the radius for rolling. A soft tyre, which bears on the air in it and not on its rubber, needs `rolling` set.
- **A cylinder's line contact is taken as evenly pressed**, its ends included.
- **An undamped torsional spring gains a few percent of amplitude a swing at one substep.** This was so before `springs` and is the same with it.
- **The other points of a touching pair are still bounded by the slice**, not swept, and a followed pair may still be stopped with another point overlapping by up to a twelfth of the thinnest half-width. Neither was changed. Late overlap in shapes, bridge and mound was looked for with the sweep probe and came from bodies still creeping into one another, not from a pair the sweep had stopped.
