# Driven bodies, friction against turning, and bodies that settle

Eighteen corrections to the rigid-body solver. Each can be left out for a measurement, so that a number from before it can be had again and a number that moved can be laid at the right door. A game always runs with all of them, and none is saved with a scene.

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
| `paired` | Speculative rigid joint stops (`gap ≥ 0`) also project in the position pass, and awake dynamic-dynamic box-box pairs with a kept contact load retain a `min(0.1 mm, 0.5 · margin)` persistence skin in `BoxTest.overlaps` |

```sh
.build/release/meridian call physicsBenchmark '{"scene":"ragdolls","ticks":600,"without":"spin,stops"}'
.build/release/meridian call physicsBenchmark '{"ticks":120,"without":"all"}'
```

`"without":"all"` gives every checksum the benchmark had before them, `"without":"springs,rollingLoad,held,claimed,corners,wedged,shared,meshCorners,carried,slack,paired"` every one it had with the first seven, `"without":"held,claimed,corners,wedged,shared,meshCorners,carried,slack,paired"` every one `rollingLoad` gave on its own, `"without":"claimed,corners,wedged,shared,meshCorners,carried,slack,paired"` every one it had with `held`, `"without":"shared,meshCorners,carried,slack,paired"` every one it had with `wedged`, `"without":"carried,slack,paired"` every one it had with `shared` and `meshCorners`, `"without":"slack,paired"` every one it had with `carried`, and `"without":"paired"` every one it had with `slack` (commit `dc4aa8d`). In Swift the same switch is `PhysicsBenchmark.run(without:)`, and `PhysicsChangesTests` holds six scenes to the bytes before and now, five each to the bytes of `held` and of `wedged`, and six each to the bytes of `shared`/`meshCorners` and of `carried`/`slack`. A fork and a load keep the switches of the game they came from.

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

**One body no longer holds up the world.** Before, a body that a stiff spring drove into its wall could spend all sixteen slices of a tick on a moment of no length, and every other body in the scene waited with it. The `sprung` benchmark, whose thirty-six bodies meet their obstacles together, stood all but still for as long as it was run. It now sleeps at tick 206, and at 1,088 with one substep.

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

**A slope a little steeper than the coefficient.** A ball there gathers speed at (tan − c) g · 5/7, and the rest rule puts to sleep whatever gathers less than a twentieth of a metre per second squared ([Islands.md](Islands.md)). So a ball set down at rest stays there until the tangent is 0.007 past the coefficient. This was so before for slopes under 0.007; above that a ball used to get away, because its resistance gave way while it started. On `rolling` 0.05 a tangent of 0.055 used to be enough and 0.06 is now.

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
2. **Cached dynamic-dynamic box-box persistence skin (`BoxTest.overlaps`, `PhysicsCollision.swift`; `PhysicsWorld.simulate`, `PhysicsWorld.swift`).** When `changes.paired` is on, an awake dynamic-dynamic box-box pair (`shape == nil`, `radius == 0`, `!sleeping`, `bodies[slot(i)].inverseMass > 0 && bodies[slot(j)].inverseMass > 0`) that already holds a kept contact load (`!manifolds.loads(ManifoldCache.key(i, j)).isEmpty`) keeps `overlap ≥ −min(ContactPatch.persistenceSkin, 0.5 · margin)` where `persistenceSkin = 0.0001 m` (capped at half `BoxTest.margin` so `faceContacts` retains the closest vertices on thin boxes; on every ragdoll limb and bridge plank `0.5 · margin ≥ 0.1 mm`). Cold pairs, sleeping pairs, triggers (which never enter `manifolds`), swept casts (`travel != .zero`), and dynamic-static pairs are untouched. Leaving `paired` out disables both changes and reproduces `dc4aa8d` bit for bit.

Alternatives rejected during testing:
- *Relaxing `carried` to positive residuals, load averaging (0.5×), or warm-start damping (0.8×) / dropping speculative limit warm starts*: relaxing `carried` left `1478n` and Class-1 runs at `600+` because `thighR–forearmR` physically vanishes on odd substeps; damping or zeroing speculative warm starts left all 12 snapshots at `600+`.
- *Symmetric Gauss-Seidel / reversed position sweeps*: raw row reversal puts `meanSupport` centroids after face corners and keeps `stack` awake; placing mechanisms before contacts on odd iterations raises `ragdolls` joint drift from `0.30 mm` to `12.3 mm`; patch-preserving reversal left 2 runs `≥ 1,000` in `k = 0..959` (`max = 1,444`) and tripled `piles` velocity iterations (`7.44 → 23.12`).
- *Cached or unconditional skin on dynamic-static box-box pairs*: giving `min(0.1 mm, 0.5 · margin)` to dynamic-static pairs too slowed `sprung` at 1 substep (`chain0` against its static rail) from `1,088` to `1,217` ticks, past `SpringSweepTests`'s `1,200`-tick bound, whereas restricting the persistence skin to dynamic-dynamic pairs leaves `sprung` at 1 substep (`1,088`, checksum `aca8d11aca6bf719`), `mill` at 1 substep (`31`, `eb678ad8e99d616`), `stack`, `piles`, `cart`, `rollers`, `loaded` and `field` bit-identical.

`PairedSettlingTests` checks speculative rigid stop projection in `JointRow.limit` (no impulse when idle, exact clamping when crossing, velocity-only when disabled), `ContactPatch.intersect`'s `min(0.0001 m, 0.5 · margin)` persistence skin (including the tighter cap on 1 cm thin boxes), `PhysicsWorld.simulate`'s gating (kept only for cached awake dynamic-dynamic box-box pairs across a 0.05 mm gap, never for cold pairs, dynamic-static pairs, or `without: [.paired]`), sleep from tick 0 on `k = 1,478` (`without: [.shared, .meshCorners]`, `146`), `k = 1,362` (`without: [.shared, .meshCorners]`, `146`) and `k = 1,093` (all eighteen, `209`), mid-run recovery in `25` ticks from tick-1,500 forks on both `k = 1,478` and `k = 1,362` while the `without: [.paired]` controls stay awake, and bit-identity against `dc4aa8d` on nine benchmark scenes.

## Benchmark

Four scenes were added to `physicsBenchmark`:

- `mill`: fourteen blades, 2 m by 1 cm, on 400 N·m motors asking 60 rad/s, seven on the motor's hinge and seven fixed to a hub, each with a 2 cm post in its path at the same angle. It sleeps once every blade has stopped at its post. Hardest at one substep.
- `rollers`: thirty-two balls, capsules and cylinders sent rolling at 1 to 3 m/s or spinning in place on cloths with `rolling` 0.05 and 0.02, and eight balls on two ramps of tangent 0.03 and 0.08 over the 0.05 cloth.
- `sprung`: thirty-six bodies that springs push at thin things. Eight plates and twelve blades, all a centimetre thick, at two-centimetre walls and posts, four slabs at a floor, and two chains of four sprung links swung onto a rail. The springs run from 5 Hz to 10,000 Hz and from 10³ to 10¹⁵.
- `loaded`: twenty-eight bodies on a rubber mat with no coefficient set: twelve balls and four drums of stone, wood, metal and rubber rolling at 1 m/s, two rubber balls of one size and 5 and 300 kg, and two boards of 20 and 400 kg, each carried on four rubber balls.

### The last one, against `carried` and `slack`

Release build (`-c release -Xswiftc -enable-testing`), Apple M5 Ultra, 16 December 2026, default solver settings, one thread, all in one binary, before being `"without":"paired"` (commit `dc4aa8d`). Rest ticks over 3,000 ticks; checksums at 120 ticks. `"without":"paired"` matches every `dc4aa8d` checksum below bit for bit (20 of 20). Ten of twenty scenes (`stack`, `chain`, `scatter`, `cart`, `piles`, `field`, `mill`, `rollers`, `sprung` and `loaded`) are unchanged and bit-identical through 3,000 ticks; the other ten are moved by `paired`.

| Scene | Rest tick, `dc4aa8d` → now | Checksum at 120, `dc4aa8d` | Now | Moved by |
| --- | --- | --- | --- | --- |
| stack | 38 | `9b7fe24d997c489b` | the same | nothing |
| pyramid | 29 | `aa8392a7a400b024` | `4949735a61099180` | paired |
| chain | never | `2e9d3bc1517299c4` | the same | nothing |
| pile | 584 → 454 | `e94fc52cf7f549b2` | `3c194b919e3cde76` | paired |
| shapes | 386 → 355 | `9b5c483b0d7982db` | `a8c9a598783587a5` | paired |
| landscape | 455 → 952 | `2732cb9bec52949c` | `198e4e732b524575` | paired |
| scatter | 31 | `c75c75eb55985b54` | the same | nothing |
| bridge | 1016 → 1091 | `8acd199983c68eac` | `2e5bc6fae9ed5991` | paired |
| ragdolls | 159 → 165 | `ce3eec5b84835cd5` | `5fdbcf6cbb92eedc` | paired |
| ragdolls, capsule limbs | 153 → 143 | `e69ce72dbb3ddb98` | `d25a2b457aa40c77` | paired |
| cart | never | `2ee93e99dd290552` | the same | nothing |
| piles | 28 | `a59047a2b1e5b51c` | the same | nothing |
| mound | 632 → 798 | `93e9c518ff4bf36` | `fc211d4a18761b68` | paired |
| field | 963 | `b5abfc41f282a0bb` | the same | nothing |
| crowd | 96 → 95 | `4a6fba6885b8820e` | `ed43d6625a490671` | paired |
| crowd, capsule limbs | 92 → 126 | `484c85b5dcba08ed` | `e1b4f5f6727da135` | paired |
| mill | 29 | `2bd2ca21cfec1e1c` | the same | nothing |
| rollers | 1347 | `97c29028d893c3c8` | the same | nothing |
| sprung | 206 | `c3d1fb85ba01feed` | the same | nothing |
| loaded | 1359 | `78fd2fe35d716497` | the same | nothing |

Across substep counts at `k = 0`, `mill` (1 substep: `31`, `eb678ad8e99d616`) and `sprung` (1 substep: `1,088`, `aca8d11aca6bf719`) remain bit-identical, and `ragdolls` sleeps on every count in `[2, 3, 4, 6, 8]` (box limbs: `333 → 151`, `168 → 162`, `159 → 165`, `181 → 164`, `177 → 170`; capsule limbs: `272 → 466`, `168 → 190`, `153 → 143`, `255 → 238`, `151 → 167`). `"without":"paired"` reproduces every `dc4aa8d` checksum above, and `"without":"all"` still reproduces every checksum from before all eighteen corrections.

**Ragdolls and `Courier`, under many gravities** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000, default 4 substeps):

| Rest tick | Runs | Median: `dc4aa8d` → now | Mean: `dc4aa8d` → now | p95 | p99 | Max | `≥ 1,000` | Awake |
| --- | ---: | --- | --- | --- | --- | --- | --- | --- |
| ragdolls, k 0–59 | 60 | 176.0 → 165.0 | 180.8 → 171.7 | 235 → 223 | 264 → 349 | 264 → 349 | 0 → 0 | 0 → 0 |
| ragdolls, k 0–239 | 240 | 172.5 → 167.0 | 180.5 → 177.8 | 235 → 235 | 306 → 353 | 558 → 836 | 0 → 0 | 0 → 0 |
| ragdolls, k 240–479 | 240 | 171.5 → 169.0 | 191.4 → 177.3 | 299 → 227 | 640 → 283 | 860 → 788 | 0 → 0 | 0 → 0 |
| ragdolls, k 480–959 | 480 | 172.5 → 167.0 | 194.6 → 176.2 | 316 → 229 | 527 → 401 | 1,208 → 528 | 1 → 0 | 0 → 0 |
| ragdolls, k 0–959 | 960 | 172.0 → 167.0 | 190.3 → 176.9 | 297 → 229 | 536 → 369 | 1,208 → 836 | 1 → 0 | 0 → 0 |
| ragdolls, k 960–1,919 | 960 | 171.0 → 168.0 | 196.7 → 173.9 | 269 → 225 | 731 → 298 | 2,822 → 442 | 7 → 0 | 0 → 0 |
| ragdolls, k 1,920–2,879 | 960 | 168.0 → 166.0 | 181.8 → 173.8 | 244 → 222 | 404 → 325 | 2,739 → 927 | 1 → 0 | 0 → 0 |
| **ragdolls, pooled 0–2,879** | **2,880** | **170.0 → 167.0** | **189.6 → 174.9** | **266 → 225** | **527 → 327** | **2,822 → 927** | **9 → 0** | **0 → 0** |
| ragdolls (`without: shared,meshCorners`), k 0–239 | 240 | 173.5 → 168.0 | 187.6 → 176.6 | 270 → 228 | 410 → 275 | 724 → 522 | 0 → 0 | 0 → 0 |
| ragdolls (`without: shared,meshCorners`), k 240–479 | 240 | 174.0 → 169.0 | 204.3 → 178.3 | 372 → 216 | 738 → 320 | 1,309 → 819 | 1 → 0 | 0 → 0 |
| ragdolls (`without: shared,meshCorners`), k 480–959 | 480 | 172.0 → 168.0 | 201.5 → 177.8 | 336 → 230 | 849 → 384 | 1,353 → 848 | 3 → 0 | 0 → 0 |
| ragdolls (`without: shared,meshCorners`), k 0–959 | 960 | 173.0 → 168.5 | 198.7 → 177.6 | 334 → 226 | 724 → 334 | 1,353 → 848 | 4 → 0 | 0 → 0 |
| ragdolls (`without: shared,meshCorners`), k 960–1,919 | 960 | 169.0 → 166.0 | 191.7 → 173.5 | 268 → 224 | 638 → 309 | 3,000 → 543 | 3 → 0 | 1 → 0 |
| ragdolls (`without: shared,meshCorners`), k 1,920–2,879 | 960 | 169.0 → 166.0 | 187.8 → 173.6 | 263 → 229 | 542 → 324 | 2,442 → 524 | 2 → 0 | 0 → 0 |
| **ragdolls (`without: shared,meshCorners`), pooled 0–2,879** | **2,880** | **171.0 → 167.0** | **192.7 → 174.9** | **285 → 227** | **638 → 324** | **3,000 → 848** | **9 → 0** | **1 → 0** |
| ragdolls, capsule limbs, k 0–59 | 60 | 157.0 → 164.0 | 170.6 → 181.1 | 303 → 344 | 356 → 374 | 356 → 374 | 0 → 0 | 0 → 0 |
| ragdolls, capsule limbs, k 0–239 | 240 | 159.0 → 160.0 | 169.8 → 179.0 | 237 → 282 | 338 → 621 | 479 → 817 | 0 → 0 | 0 → 0 |
| ragdolls, capsule limbs, k 240–479 | 240 | 162.0 → 163.0 | 177.9 → 176.8 | 254 → 259 | 409 → 363 | 1,149 → 763 | 1 → 0 | 0 → 0 |
| ragdolls, capsule limbs, k 480–959 | 480 | 159.0 → 159.0 | 172.3 → 176.3 | 255 → 274 | 406 → 433 | 554 → 2,039 | 0 → 1 | 0 → 0 |
| **ragdolls, capsule limbs, pooled 0–959** | **960** | **159.0 → 160.5** | **173.1 → 177.1** | **253 → 272** | **369 → 440** | **1,149 → 2,039** | **1 → 1** | **0 → 0** |
| Courier limp fall, k 0–39 (all on) | 40 | 191.5 → 173.0 | 191.1 → 176.25 | 232 → 196 | 267 → 223 | 267 → 223 | 0 → 0 | 0 → 0 |
| Courier limp fall, k 0–39 (`without: carried`) | 40 | 171.0 → 166.5 | 172.3 → 169.68 | – → 203 | – → 205 | 209 → 205 | 0 → 0 | 0 → 0 |

On box-limbed `ragdolls`, paired bootstrap 95% CIs (4,000 draws) over `k = 0–2,879` show a clear drop in both configs: all eighteen `Δmedian = −3.0` (`[−5.0, −2.0]`), `Δmean = −14.73` (`[−19.40, −10.31]`, 1,301 later, 1,546 earlier, 33 tied; slowest `k = 2,547` at `927`, second `2,760` at `506`, and forking `k = 2,547` at tick 600 without `paired` still takes 275 ticks to `875`); `without: shared,meshCorners` `Δmedian = −4.0` (`[−5.0, −2.0]`), `Δmean = −17.84` (`[−22.46, −13.58]`, 1,246 later, 1,600 earlier, 34 tied; slowest `k = 766` at `848`). On capsule-limbed `ragdolls` (`k = 0–959`), the shift is indistinguishable from zero: `Δmedian = +1.5` (`[−2.0, +4.0]`), `Δmean = +4.00` (`[−1.93, +10.91]`, 497 later, 446 earlier, 17 tied); baseline `k = 274` drops `1,149 → 195`, while `k = 653` rises `144 → 2,039` with zero intermittent contacts (forking `k = 653` at tick 1,500 without `paired` takes `548` more ticks to `2,048`, 9 ticks slower without `paired`, and forking baseline `k = 274` at tick 800 with `paired` still takes `348` more ticks to `1,148`). On `Courier`, `k = 0` drops `196 → 171` (all eighteen) and is `198` with `carried` left out (all 40 sleep, max `223` and `205`).

**The other default sweeps** (`g · (1 + k · 10⁻⁶)`, 3,000 ticks, awake counted as 3,000, all eighteen on):

| Rest tick | Runs | Median: `dc4aa8d` → now | Mean: `dc4aa8d` → now | Max (now) | `≥ 1,000` (now) | Awake |
| --- | ---: | --- | --- | ---: | ---: | --- |
| pile, k 0–239 | 240 | 477.0 → 504.0 | 513.4 → 535.6 | 1,245 | 2 | 0 → 0 |
| pile, k 240–479 | 240 | 499.0 → 492.0 | 537.0 → 513.3 | 1,377 | 2 | 0 → 0 |
| pile, pooled 0–479 | 480 | 492.0 → 497.5 | 525.2 → 524.5 | 1,377 | 4 | 0 → 0 |
| shapes, k 0–59 | 60 | 424.5 → 427.0 | 463.8 → 466.7 | 1,137 | 1 | 0 → 0 |
| shapes, k 0–239 | 240 | 409.0 → 428.5 | 438.4 → 452.5 | 1,137 | 2 | 0 → 0 |
| shapes, k 240–479 | 240 | 439.5 → 431.0 | 466.0 → 454.8 | 1,223 | 1 | 0 → 0 |
| shapes, pooled 0–479 | 480 | 422.5 → 429.0 | 452.2 → 453.6 | 1,223 | 3 | 0 → 0 |
| landscape, k 0–239 | 240 | 622.0 → 611.0 | 743.1 → 707.2 | 2,064 | 31 | 0 → 0 |
| landscape, k 240–479 | 240 | 599.5 → 557.5 | 674.8 → 680.1 | 2,352 | 33 | 0 → 0 |
| landscape, pooled 0–479 | 480 | 609.0 → 582.5 | 708.9 → 693.7 | 2,352 | 64 | 0 → 0 |
| mound, k 0–239 | 240 | 486.0 → 479.0 | 523.5 → 510.0 | 1,601 | 2 | 0 → 0 |
| field, k 0–59 | 60 | 968.5 → 968.5 | 1067.0 → 1067.0 | 1,552 | 29 | 0 → 0 |

All 1,740 runs in the table above (0 awake; 8,540 new runs across both tables—5,760 box ragdolls, 960 capsule ragdolls, 80 `Courier`, and 1,740 heap/field runs—all 0 awake) match or beat `dc4aa8d` within noise. On `pile`, the `+27.0 / +22.2` shift in `k 0–239` reversed on fresh `k 240–479` (`−7.0 / −23.6`, baseline measured with `"without":"paired"` on the same binary; baseline max dropped `2,323 → 1,377` and runs `≥ 1,000` dropped `10 → 4`), giving pooled 480 `Δmedian = +5.5` (95% CI `[−8.0, +21.5]`), `Δmean = −0.70` (95% CI `[−20.21, +18.24]`, 239 later, 240 earlier, 1 tied). On `shapes`, pooled 480 mean is flat (`452.2 → 453.6`, max `1,258 → 1,223`, runs `> 800` `7 → 6`). `landscape` pooled 480 drops `609.0 → 582.5` median and `708.9 → 693.7` mean (even though `k = 0` moves `455 → 952`, where only capsule `b054` remains rolling past tick 600 at `0.197 m/s`, dropping to `0.023 m/s` at tick 900; `CornerSpinTests` raises its `landscape` tick cap from 600 to 1,200). `mound` 240 drops `486.0 → 479.0` median and `523.5 → 510.0` mean, and `field` 60 is unchanged (`968.5 / 1,067.0`).

**Dedicated per-tick timing** (`"without":"paired"` → all eighteen, 600 ticks, least of five runs taking turns in one `-c release -Xswiftc -enable-testing` binary, single thread, zero self-contention; 1-minute host load average decayed from `126.4` to `36.8` across the run with the last three runs running at 97–100% of one core on 36 cores, so best wall and best `CLOCK_THREAD_CPUTIME_ID` agree within 0.6%):

| Scene, 600 ticks | Wall ms/solved tick | CPU ms/solved tick | Solved ticks | Rest tick | Vel. iters/slice | Rows/slice | Resumed |
| --- | --- | --- | --- | --- | --- | --- | --- |
| stack | 0.345 → 0.336 | 0.344 → 0.335 | 34 | 38 | 22.27 | 42.6 | 0.703 |
| pyramid | 3.94 → 3.58 | 3.93 → 3.57 | 27 | 29 | 17.16 → 14.03 | 673.5 → 670.2 | 0.823 → 0.876 |
| piles | 17.56 → 17.19 | 17.51 → 17.15 | 26 | 28 | 7.44 | 4,345.4 | 0.925 |
| landscape | 12.88 → 7.72 | 12.82 → 7.68 | 424 → 569 | 455 → 952 | 23.70 → 20.82 | 477.6 → 271.7 | 0.866 → 0.829 |
| mound | 19.04 → 19.68 | 18.98 → 19.60 | 573 | 632 → 798 | 23.83 | 966.0 → 1,007.2 | 0.911 → 0.919 |

On the two bit-identical scenes (`stack` and `piles`), per-tick cost is flat within noise (`−2.7%` and `−2.1%`; `0.336` / `17.19` vs `dc4aa8d`'s `0.314` / `16.4` measured at load `29–30`). `pyramid` runs `9.0%` faster because the persistence skin raises warm-start resumption (`0.823 → 0.876`) and drops velocity iterations (`17.16 → 14.03`). `landscape` drops both per solved tick (`12.88 → 7.72`) and in total 600-tick wall time (`5.46 → 4.39 s`) because the extra solved ticks are the light lone-capsule tail. `mound` rises `3.3%` on `k = 0` alongside a `4.3%` rise in mean rows per slice (`966.0 → 1,007.2`) from its divergent trajectory (`19.71 → 19.54 µs` per row-tick, `−0.9%`).

**What `paired` does to the bundled examples.** The eleven scripts checked for `carried` and `slack` (`smoke`, `foundry`, `stormwatch-shots`, `stormwatch-replay`, `USDRoundTrip` with a fresh workspace, `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact`, `traverse`, and `Animation/RagdollFall` via `serve` with `render` lines omitted) were replayed through the release `meridian` binary against untouched `dc4aa8d` (`meridian-base`). Every script passed with zero errors. Eight of the eleven (`smoke`, `stormwatch-shots`, `USDRoundTrip` including its full workspace, `RiggedArm`, `Deformables`, `ContactPatch`, `LiquidImpact` and `traverse`), plus `foundry.scene.json` (restored after replay) and `.meridian/shots/`, are byte-identical. Only three differ:

- `foundry`: 2 lines (`contacts` only: `65 → 62` at tick 100, `64 → 63` at tick 232); `Coal bin` contacts, `lastFootfall` and `foundry.scene.json` are byte-identical.
- `stormwatch-replay`: 6 post-break lines (`tick 517..1110`): `contacts` rearrange (`96 → 96` at 517, `71 → 79` at 641, `75 → 75` at 729, `79 → 75` at 752, `67 → 72` at 792, `65 → 71` at 1110); `Coal bin–Hearthstone` and `Coal bin–Counterweight` keep identical contact coordinates (`wetness` `0.906435 → 0.90563154` on both, and `tangentSpeed` `2.3670745e-18 → 2.367076e-18` on `Counterweight`); `lastFootfall` at tick 729 (`stone`) shifts support from `Kiln wall/rubble:5` to `Hearthstone` (`y` `18.5046 → 18.2`, same `x`/`z` `0.228, −3.9637`).
- `Animation/RagdollFall`: 1 line (final baked clip): `clipKeys` drops `522 → 516` (`position` track `keys` `[2, 13, 20] → [4, 13, 20]`, `maxError < 0.001 m`, `ticks: 150`, `ok: true`).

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
- **The persistence skin in `paired` covers cached dynamic-dynamic box-box pairs only, and clears every awake run and `≥ 1,000`-tick tail across 5,760 box-limbed ragdoll runs.** The self-sustaining cold-start crawl on `ragdolls` `k = 298` at `wedged` was cleared by `carried`, and the two remaining substep-alternating cycles at `dc4aa8d` (unprojected speculative rigid stops on isolated `doll4`/`doll6` limbs, and zero-skin transient parting between pinched dynamic boxes on `k = 1,478` and the other slowest tails) are fixed by `paired` (`0/2,880` awake and `max = 927` with all eighteen on; `0/2,880` awake and `max = 848` with `shared,meshCorners` off; `k = 1,478` drops from awake past 3,000 to tick `146`, `k = 1,362` from `2,244` to `146`, `k = 1,093` from `2,822` to `209`, and mid-run forks at tick `1,500` on `1,478` and `1,362` sleep in `25` ticks). Capsule/convex-on-box contacts (`ConvexContacts`), cold pairs, sleeping pairs, swept casts, and dynamic-static box-box pairs intentionally keep their existing zero-skin/margin behaviour (adding the skin to dynamic-static pairs slowed `sprung` at 1 substep from `1,088` to `1,217` ticks, while keeping it dynamic-dynamic leaves `sprung` at 1 substep bit-identical at `1,088`). Capsule-limbed `ragdolls` over `k = 0–959` stays statistically unchanged (`0/960` awake, `1` run `≥ 1,000` either way: `274:1,149 → 653:2,039`, paired bootstrap 95% CI spanning zero for both median and mean).
- **Active-spring bodies still skip `hold`, while limp ragdoll `Courier` creep is fixed by `slack`.** The `Courier` limp-fall creep (`2/40` awake, median `1,787` at `4db6f02`; `21/40` awake, median `3,000` with `carried` alone at `716c596`) was caused by `Ragdoll.slack` (`maxForce: 0`) still failing the `softness > 0` check in `IslandSolver.sprung` and `drive != nil` in `Joint.gives`, leaving every limp bone without `hold` or `calming` and under the `0.0005 m/s` `steady` threshold. With `slack`, `40/40` `Courier` runs sleep at tick `164–267` (median `191.5`, `k = 0` at `196`, identical to `drive = nil`; `0/40` awake without `carried` as well, median `171.0`, max `209`), and `RagdollCapsuleTests.testALimpCapsuleFigureLiesOnTheFloorAndFallsAsleep` is restored at 4 substeps with all corrections on (`maxY` bound `0.45 → 0.50 m` for the side-lying `RightArm` shoulder at `0.450 m` at `k = 0`). A body with a genuinely *active* spring (`maxForce == nil` or `> 0`) still intentionally skips `hold` (so a damper does not carry gravity) and `calming`, relying on `mechanism.lead` and `PhysicsConstraint.project`.
- **`wedged` asks for half the weight over the tick.** A body lifted by less, a quarter of its weight by friction while it leans on a sleeping neighbour for the rest, is not borne by it. The body is borne by the lift of the tick as solved, so one whose contacts carry it only every other tick is not.
- **Round bodies rock in the hollows of the land.** The last body awake in the long landscape runs is a ball, a capsule or a cylinder rolling to and fro in a hollow of the land, over a few centimetres, at up to 0.1 to 0.2 m/s, losing its motion only to rolling resistance and a little at each crease it crosses, or a ball rolling about the dish and back into the heap. One landscape in 240 with all three of these given to every pair ended with a cylinder rocking so at 3,000 ticks. Nothing here changes it.
- **The patch is the last slice's.** A ball that has just landed is resisted by relief alone until its load is carried over, a tick or so, and a blow does not count as a load.
- **Hertz is for a patch small beside the body**, and the half-width is bounded at a quarter of the radius for rolling. A soft tyre, which bears on the air in it and not on its rubber, needs `rolling` set.
- **A cylinder's line contact is taken as evenly pressed**, its ends included.
- **An undamped torsional spring gains a few percent of amplitude a swing at one substep.** This was so before `springs` and is the same with it.
- **The other points of a touching pair are still bounded by the slice**, not swept, and a followed pair may still be stopped with another point overlapping by up to a twelfth of the thinnest half-width. Neither was changed. Late overlap in shapes, bridge and mound was looked for with the sweep probe and came from bodies still creeping into one another, not from a pair the sweep had stopped.
