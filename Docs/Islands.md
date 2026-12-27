# Islands: solving, sleeping and waking bodies in groups

The rigid-body solver divides every slice into islands, solves each by itself, puts each to sleep by itself and wakes each by itself. This guide says what an island is, what you can read and set, why a heap of bodies used to creep and what stopped it, and what was measured. [RigidBodyState.md](RigidBodyState.md) describes the loads the solver keeps, [Colliders.md](Colliders.md) the shapes and [Joints.md](Joints.md) the joints.

## What an island is

Two dynamic bodies share an island when a contact, a distance joint, a six-axis joint or a coupling acts on both. A body that cannot be moved joins nothing: the terrain, a static wall, a kinematic lift. Two piles on one floor are two islands, and so are two figures hanging from one beam. A body that touches nothing that moves is an island of one.

Islands are found again in every slice, from the rows of that slice, by union-find over body slots. An island is numbered by its lowest slot, and a slot depends only on which colliders exist, so the order in which contacts were found never reaches the numbering or the result.

```swift
for island in game.bodyIslands {            // as the latest tick left them
    print(island.bodies, island.sleeping)   // names in ascending order
}
let one = game.bodyIsland(of: "crate")      // nil when it is not a dynamic body
```

```sh
meridian call physicsIslands '{}'
meridian call physicsIslands '{"name":"crate"}'
```

`physicsIslands` returns `count`, `awake`, `sleeping`, `largest` (bodies in the largest island) and `islands`, each with `bodies` and `sleeping`. The list is in order of each island's first body. A collider attached under a dynamic body is named by that body. The per-body report keeps its `sleeping` field, and `Game.sleepingBodyCount` still counts sleeping bodies.

## Solving

Each island is solved by itself: its kept loads are resumed, its velocity rows are iterated until the largest change of any row falls under 1e-7 m/s or the iteration limit is reached, and its positions are then projected the same way. A small island that has settled stops there, where before every row of the scene was iterated until the last had settled. Within an island the rows keep the order of the whole scene, so a scene that is one island is solved exactly as it was.

Nothing one island writes is read by another during a slice. An island writes the motions of its own bodies, its own rows and its own contact reports, and reads bodies that cannot move. The result is therefore the same in whatever order islands are solved, and on however many threads.

### Threads

```swift
game.physicsThreads = 8     // 1...64, default 1
```

```sh
meridian call physicsThreads '{"threads":8}'
meridian call physicsThreads '{}'            # reads it, with the processor count
```

The limit applies to two successive stages. It defaults to one and is never saved with a scene.

- **Finding contacts.** After each advance, the narrow phase can intersect collider pairs concurrently, including inside a fast TOI group and in the calm pass. Below 128 admitted pairs it stays on the caller. Larger lists get one worker per 64 pairs up to the thread limit. Each worker intersects a contiguous range of at most 512 pairs with its own scratch and the same read-only poses and manifold loads. The caller reads the ranges back in order, then starts the next batch. The order of the two colliders and of every hit in a patch stays intact. Only the caller wakes sleepers, records triggers and impulses, and builds rows. Admission, turning sweeps and terrain stay serial.
- **Solving islands.** Once all contacts are registered, a slice with at least 1,500 rows outside its largest island can use the workers again. Each takes the next island from a shared counter. Smaller solves stay on the caller.

To compare one, two and four threads on a small stack, a dense mound, a mostly sleeping field and disconnected piles, run the opt-in release test.

```sh
MERIDIAN_CONTACT_BENCHMARK=1 swift test -c release --filter PhysicsPairContactTests/testContactBenchmark
```

The test compares saved bytes and prints wall milliseconds per tick for the whole step and for pair intersection through registration. It counts nonempty pair lists, admitted candidates, touching pairs, hit points, constraint rows, parallel batches, pairs sent to them and the largest worker count requested. Counters include retries. The pair timer excludes terrain, sweeps and island solving. The sizes above are scheduling choices. Measure on the target machine before selecting a thread count.

## Per-island TOI sub-stepping

When a single fast projectile or spinning body triggers a continuous-collision split (`duration < dt`), `PhysicsWorld` (`PhysicsIslandTOI.swift`, switch `PhysicsChange.islandTOI`) no longer slices every calm or distant island in the scene.

- **Fast single-step path:** if no body or broadphase pair requires a split over `dt`, the solver executes the exact global single-step path, bit-identical to `inStep` / `without: islandTOI`, with zero union-find work.
- **Deterministic partition:** when at least one split occurs, awake dynamic root bodies are grouped deterministically by lowest root slot using union-find over full-substep swept-AABB broadphase pairs, active distance joints, and active 6-axis mechanisms and couplings. Static, kinematic, and sleeping bodies do not bridge separate dynamic groups; sleeping bodies are pulled in only if overlapped by a moving body's swept AABB and wake via the normal tick replay.
- **Isolated sub-stepping:** each fast group (containing at least one splitting body or pair) advances and sub-steps up to 16 times using its own small manifold cache, while every calm separated group takes 1 single step of `dt`. Moving kinematic colliders touched by a fast group are posed at each sub-slice time and restored before the calm pass.
- **Rebound safety:** on rebound slices, if a fast collider leaves its initial `dt` swept AABB, a lazily built `BoundsTree` checks exact AABB overlaps against the rest of the world. New static non-trigger colliders are added to the group in sorted order; encountering a dynamic, sleeping, or moving-kinematic collider rolls back only the fast group's edits and runs the global TOI loop for that substep so no collision is ever dropped.
- **Diagnostics:** `SolverWork` records `toiSplits`, `toiFastSubsteps`, `toiCalmSubsteps`, `toiFastBodyAdvances`, `toiCalmBodyAdvances`, `toiFallbacks`, and `maxTOISubsteps` (also exposed as `PhysicsWorld.lastTOISubsteps`).

Measured scaling (`PerIslandTOITests.testScalingBenchmark1kAnd10k`, Apple Silicon, release build, 1 fast elastic sphere bouncing at 250 m/s inside a 0.6 m corridor alongside N awake calm crates on a floor, 4 substeps per tick, peak 4 TOI slices per substep, 0 fallbacks):

| Calm bodies (N) | Global TOI | Per-island TOI | Speedup |
| --- | ---: | ---: | ---: |
| 1,000 | 44.37 ms/tick | 18.59 ms/tick | 2.39x |
| 10,000 | 485.83 ms/tick | 198.62 ms/tick | 2.45x |

On the 120-tick `PhysicsBenchmark` suites, `stack`, `bridge`, `pile`, `cart`, and `ragdolls` keep their exact checksums; `shapes` moves from `c6642328b7c001e2` to `aba3161d4ffe3e2c` (5.16 ms/tick) because calm islands stop being sliced by unrelated fast convex shapes. Pass `without: "islandTOI"` to `physicsBenchmark` to reproduce prior global-TOI checksums.

## Sleep

A body counts quiet ticks. It is quiet when all of these hold:

- Something bears it: a contact from below, a joint, or contacts that press it from opposite sides, as two leaning walls hold a ball between them.
- It is slow: under 0.04 m/s, and turning under 0.05 m/s at its own reach.
- It has not moved more than 4 mm from where its count began.
- If a joint holds it, its velocity changed by less than 0.0005 m/s over the tick. A pendulum at the top of its swing is slow but turning back.
- If a spring, an orientation drive or a stop with a stiffness holds it, it is all but still: within 0.0005 m/s of its resting motion, in travel and in turning. A mass swings on a spring however slowly and returns to where its count began, so the 4 mm rule alone would put it to sleep in the middle of a swing. Its resting motion is not zero: a spring holds a body up by giving back, every substep, the speed its weight added, and that speed, 0.04 m/s under ordinary gravity, is what the body shows at rest.

An island sleeps when every body in it has been quiet for 24 ticks. For this purpose an island is everything tied over the whole tick, and an island held only through joints must reach something that does not move, so two bodies tied together in a slow fall do not hold each other up. A sleeping island has no rows, costs nothing and keeps the loads it fell asleep with, so it wakes already bearing its weight.

**Jointed bodies sleep.** A body held by a joint used to stay awake for ever, and with it a bridge, a ragdoll or a parked cart on its springs. They now fall asleep by the rules above.

**Calming.** A hinged span or a hanging figure sways by millimetres that no contact or joint in the model resists. While an island with a joint in it is borne, reaches something fixed and, taken together, moves slower than 0.04 m/s, each of its bodies keeps 29/30 of its velocity per tick. A free body is never slowed this way: one that is slow because it has just begun to roll or topple must be left to do so. Nor is an island with a spring in it, which would sink a little if its resting motion were taken from it.

**A body lying exactly still.** A tick in which nothing moved leaves nothing to solve, and the scene stops being stepped. That used to happen before the bodies had counted their 24 ticks, so they were at rest but not asleep, and waking one of them would have woken all. The scene now steps on until every body that is counting has finished.

**A slow topple is not put to sleep.** A post leaning a hair past its balance gathers speed from rest and is under every speed threshold for many ticks. The travel rule keeps it awake: a body that gathers speed faster than 0.05 m/s² leaves the 4 mm of its count before the count completes, and the count begins again from the new place. `PhysicsCreepTests` leans a two-metre post 0.6° past its balance. It turns slower than the quiet speed for more than a whole count, is never asleep while it stands, and ends asleep lying flat. A lean so slight that the post gathers speed more slowly than that would be put to sleep standing; see Limits.

## Waking

An island wakes as one, and only that island:

| What happens | What wakes |
| --- | --- |
| A moving body or a moved kinematic collider touches a sleeping body | That body's island |
| A sleeping body's support moves or is carried away | Its island |
| An impulse, or a velocity set on a body | That body's island |
| `setBodyJoint` that changes only values: a motor's speed, a spring's target, a limit's range | The islands of the joint's two bodies |
| `setCoupling` | The islands of both joints |
| A ragdoll bone released or powered | The island of that bone |
| A trigger slides a body | The island of that body |
| Any other edit: an entity put, moved or removed, a joint added, replaced or removed, a collider or a physical material changed, world physics settings | Everything |

A tick that finds a sleeping body struck is replayed with that island awake, so the blow meets the island's real masses. Each replay wakes one more island; a tick that needs more than eight wakes the whole scene.

A wake passes from body to body only through sleeping bodies: through contacts, joints and couplings. It never passes through the floor, a wall or any other collider that cannot move, so a pile at one end of a floor does not wake the pile at the other.

## Why a resting heap crept, and what holds it now

Each substep adds gravity to a body's velocity, moves every body by its velocity, and only then finds and solves contacts and joints. A resting body is therefore carried g·dt² = 0.17 mm downwards before anything stops it. The position pass pushes it back out along each contact normal and closes each joint, which undoes the part of that fall that went into a surface or stretched a lock. Nothing undid the rest.

- A box held on a slope by friction slid downhill by 0.17 mm × sin(slope) every substep, at no speed at all: 41 mm in ten seconds on a slope of 0.1 radian, 140 mm on 0.35. Its velocity was zero after every solve, so no speed threshold saw it.
- A heap is full of bodies leaning on each other at such angles. Every one crept, the creep moved contact points from feature to feature, renamed points started from zero load, and the heap never settled.
- A hinged span sagged the same way along every freedom its hinges leave, and was brought back by the next solve, for ever.

The two approaches recorded in [Colliders.md](Colliders.md), sharing a departed point's load and matching points by position, treated the renaming. The renaming was a symptom.

**The hold.** After an island's velocities are solved, the position pass begins from the slice moved again by what the solve changed of each body's velocity: shift = (velocity after − velocity before) × slice length. That is the same slice integrated with the velocity the island allowed. A body at rest is put back exactly where the slice found it. The island cannot have stopped more of a body's fall than there was, so the shift is limited to what the body's weight added in the substep; a blow, which acts at the end of the slice and should be given nothing, is given at most 0.17 mm. A body with no weight on it gets nothing.

**Clearance.** A held body hovers over its support by up to one slice of fall, where before it sank that far in. A contact is therefore kept while the gap is within the fall of one slice, and never farther than a drop that would land under 0.1 m/s, so a real gap still ends in a strike.

**A graze does not wake.** A waking body at rest beside a sleeping one falls by one substep's worth before its supports stop it, while the sleeper stays where it is, so the two can meet for part of a slice without either having moved. Taken for a touch, that woke the sleeper; each then fell asleep alone in its turn, and the two woke each other for ever, which kept a heap from ever being wholly asleep. A sleeping body is now woken only by hits deeper than the waking body's own weight carried it in the slice. A body that really arrives is deeper than that within a substep, and the tick is replayed from its start with the sleeper awake, as before.

**Springs are left alone.** A body that a spring, an orientation drive or a soft stop acts on is not held. The spring's step is exact for a body that is moved first and solved after, and a damper that saw the fall of every substep would carry part of the weight: a 2 kg mass on a 500 N/m spring with an 8 N·s/m damper came to rest 0.66 mm high when this was tried. Such a body rests as it always did, and if friction alone holds it on a slope it still creeps.

With the hold, the box on the slope moves by nothing in ten seconds, and the sleep rule could be tightened from 7.5 mm of travel in 24 ticks to 4 mm, because a resting body no longer creeps under it.

## Benchmark

Four scenes were added to `PhysicsBenchmark` to show how cost follows what is awake.

| Scene | Contents |
| --- | --- |
| `piles` | 100 separate walls of six half-metre boxes, three metres apart on a flat floor, each box released a little above its place |
| `mound` | 392 mixed bodies dropped into one pen on a flat floor: one large island |
| `field` | 1,600 crates lying two metres apart on a flat floor, and a 300 kg ball rolled through them at 7 m/s |
| `crowd` | 32 limp figures of eleven bodies each, dropped apart from one another |

The result gains four fields.

| Field | Meaning |
| --- | --- |
| `islands` | Islands per solved slice, mean |
| `largestIsland` | Most bodies in one island in any slice |
| `awakeBodies` | Dynamic bodies awake per tick, mean over the run; a tick in which nothing is stepped counts none |
| `sleeping` | Bodies asleep at the end |

`islands` is `split`, `together` or `before`. `together` iterates every island until the last has settled. `before` is the solver as it was before this work: together, with no hold, and with jointed bodies kept awake. It reproduces the checksums of the commit this work started from, and a test holds it to them. `threads` is 1 to 64.

Two later options: `limbs` is `box` or `capsule` and gives the figures of `ragdolls` and `crowd` capsule arms and legs ([Ragdolls.md](Ragdolls.md)); `sweeps` is `turning` or `travel`, and `travel` sweeps every pair by how its centres move alone, as the solver did before sweeps followed rotation ([Colliders.md](Colliders.md)). `before` implies `travel`.

```sh
.build/release/meridian call physicsBenchmark '{"scene":"piles","ticks":600}'
.build/release/meridian call physicsBenchmark '{"scene":"field","ticks":1200,"threads":8}'
.build/release/meridian call physicsBenchmark '{"islands":"before"}'
```

### Measured

Release build, Apple M5 Ultra, 13 December 2026, default solver settings (24 velocity and 10 position iterations), warm start, one thread. "Before" is `"islands":"before"`, which reproduces the checksums of commit `7948932`, where this work started, on all ten scenes that existed then. Times are single runs on a shared machine and vary by about 10%. Everything else is the same on every run.

`restTick` now means more than it did. It is still the first tick with nothing left to solve, but the scene is no longer left unstepped until every body that lies still has counted its 24 ticks and is asleep. The pyramid lies still at tick 14, as before, and reports 29.

**Six hundred ticks.**

| Scene | Solver | Rest tick | Drift, mm | Moving | Awake bodies, mean | Islands per slice | ms per solved tick | Checksum |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| stack | Before | 38 | 1.31 | 0 | 0.6 | 1 | 0.28 | `f904c9de3c594cf9` |
| stack | Now | 38 | 0.50 | 0 | 0.6 | 1 | 0.31 | `e36f61f9d8f06b54` |
| pyramid | Before | 14 | 0.08 | 0 | 1.2 | 3.1 | 3.74 | `97bef404c5de61b0` |
| pyramid | Now | 29 | 0.08 | 0 | 2.6 | 2.7 | 3.50 | `aa8392a7a400b024` |
| chain | Before | never | 1.56 | 20 | 20 | 1 | 0.08 | `f19d4d9da31fe9bd` |
| chain | Now | never | 1.47 | 20 | 20 | 1 | 0.08 | `4846c6b51e81db60` |
| pile | Before | never | 212 | 11 | 199.7 | 8.1 | 4.90 | `9a663af59c1a91a` |
| pile | Now | never | 616 | 2 | 199.9 | 8.6 | 4.34 | `df4e5eec24938341` |
| shapes | Before | never | 449 | 5 | 197.3 | 10.6 | 7.66 | `a8da3ae2b011b1dd` |
| shapes | Now | never | 221 | 3 | 193.9 | 10.8 | 6.70 | `53ecf33539bc44ee` |
| landscape | Before | never | 778 | 14 | 197.6 | 11.5 | 11.90 | `a579b7d9990c925f` |
| landscape | Now | never | 111 | 2 | 144.1 | 12.4 | 7.71 | `5e12b870ccd150d4` |
| scatter | Before | 31 | 0 | 0 | 115.9 | 2,247 | 60.7 | `f51fb2f136e3ab67` |
| scatter | Now | 31 | 0 | 0 | 115.9 | 2,246 | 50.9 | `3f5c72538844919a` |
| bridge | Before | never | 0.03 | 0 | 36 | 1 | 0.83 | `d65e025711839101` |
| bridge | Now | never | 0.02 | 32 | 36 | 1 | 0.80 | `59641988bfb643be` |
| ragdolls | Before | never | 1.20 | 4 | 88 | 2.1 | 2.80 | `ea0a3710a74a9844` |
| ragdolls | Now | 573 | 0.47 | 0 | 37.3 | 2.1 | 1.22 | `f19d67d40f1a7dac` |
| cart | Before | never | 0.0008 | 5 | 5 | 1 | 0.12 | `198ea280ee810b7d` |
| cart | Now | never | 0.0008 | 5 | 5 | 1 | 0.12 | `322a80ad38ddc057` |
| piles | Before | 29 | 0 | 0 | 27 | 107.8 | 27.2 | `70723419b513cfdb` |
| piles | Now | 28 | 0 | 0 | 27 | 107.8 | 12.9 | `a59047a2b1e5b51c` |
| mound | Before | never | 749 | 11 | 389 | 13.8 | 16.2 | `99831c2ec38d55d2` |
| mound | Now | never | 10.7 | 2 | 383 | 17.2 | 15.0 | `c0d3520bb7e4f2e5` |
| field | Before | never | 1,239 | 2 | 69.4 | 65.1 | 2.50 | `ec7d82e12e82966a` |
| field | Now | never | 1,349 | 1 | 70.5 | 66.2 | 2.36 | `9a36443f6b5fdde2` |
| crowd | Before | never | 0.21 | 0 | 352 | 32 | 11.6 | `aef664e97cdfa380` |
| crowd | Now | 94 | 0.19 | 0 | 51.7 | 30.3 | 7.64 | `39e949827698a1c3` |

Drift is defined per scene in [RigidBodyState.md](RigidBodyState.md). For the heaps and the field it is the farthest any body moved in the final second, so a single ball still rolling sets it: in the pile one ball rolls off the heap and lands near tick 607, and in the field the figure is the ball that was rolled.

- **Every checksum moved**, and that was the point: a resting body is now put back where the slice found it. The `before` rows are the evidence that nothing else changed.
- **piles.** A hundred small islands cost 12.9 ms a tick in place of 27.2. Each wall stops iterating when it has settled: 7.4 velocity iterations per slice in place of 23.1.
- **crowd.** Thirty-two figures used to be solved for ever. They are asleep at tick 94; the mean number of awake bodies over ten seconds falls from 352 to 52.
- **ragdolls.** The heap of eight figures is asleep at tick 573, and costs 1.2 ms a tick while it settles in place of 2.8: figures that land apart from the heap fall asleep early, and 37 of 88 bodies are awake on average.
- **field.** Seventy of 1,601 bodies are awake on average while the ball rolls through, and a tick costs 2.4 ms. This was already so for bodies without joints; the scene is here to show it stays so.
- **scatter.** 2,246 islands of one body each: 51 ms in place of 61. Finding contacts, not solving them, is the cost.
- **bridge.** The span and its crates are still swaying at ten seconds (32 bodies above 1 cm/s where there were none) and asleep at tick 808. The hold lets the deck keep the last of its swing instead of sagging and being pulled back every substep, and calming then removes it.
- **stack.** Ends 0.5 mm from ideal in place of 1.3 mm.

**Longer runs.**

| Scene, ticks | Solver | Rest tick | Drift, mm | Moving | Asleep at the end | Awake bodies, mean | ms per solved tick | Checksum |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| pile, 1800 | Before | never | 31.3 | 6 | 1 | 199.6 | 5.59 | `8eb333d444acf6f` |
| pile, 1800 | Now | 1582 | 0 | 0 | 200 | 86.0 | 2.28 | `b2ebf7b59af3c1b9` |
| shapes, 1800 | Before | never | 59.9 | 3 | 3 | 196.5 | 8.46 | `fc2699d28c777aef` |
| shapes, 1800 | Now | 1121 | 0 | 0 | 200 | 119.7 | 6.97 | `4762a3ec497ce993` |
| landscape, 1800 | Before | never | 726 | 3 | 9 | 196.3 | 13.4 | `1328b8e53cff554a` |
| landscape, 1800 | Now | 812 | 0 | 0 | 200 | 48.4 | 5.81 | `2582a3dfe59e6c05` |
| mound, 1800 | Now | 1496 | 0 | 0 | 392 | 315.2 | 15.4 | `f223509e979ef3e5` |
| bridge, 1800 | Now | 808 | 0.02 | 0 | 36 | 16.1 | 0.81 | `1f97718496e05845` |
| field, 1200 | Now | 1179 | 22.6 | 0 | 1,601 | 36.3 | 2.18 | `36fb71895028119e` |

Four rows of these tables have since moved, when sweeps began to follow rotation: shapes, bridge, ragdolls and mound. The section after the tables has their present figures. `"sweeps":"travel"` still gives every row above as printed.

Every heap now comes to rest and falls asleep whole, where none did in thirty seconds before. What sets the tick is the last body still rolling. In the pile one ball keeps the heap's island awake until tick 1582, though on average only 86 of the 200 bodies are awake over the run.

### After sweeps that follow rotation

Release build, Apple M5 Ultra, 14 December 2026, one thread, single runs on a shared machine. A pair is now swept along its turning when the turn alone could carry a point further in a slice than half the thinnest half-width in the pair ([Colliders.md](Colliders.md)). Ten of the fourteen scenes keep their checksums: stack, pyramid, chain, pile, landscape, scatter, cart, piles, field and crowd. Four moved.

| Scene, 600 ticks | Sweeps | Rest tick | Drift, mm | Penetration, mm | Moving | Asleep | ms per solved tick | Checksum |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| shapes | travel | never | 221 | 0.24 | 3 | 9 | 7.37 | `53ecf33539bc44ee` |
| shapes | turning | never | 17.8 | 0.70 | 8 | 9 | 7.79 | `1c5df745e660884` |
| bridge | travel | never | 0.02 | 0.01 | 32 | 0 | 0.90 | `59641988bfb643be` |
| bridge | turning | never | 0.02 | 0.34 | 35 | 0 | 0.88 | `24c3a73c15700a5` |
| ragdolls | travel | 573 | 0.47 | 0.21 | 0 | 88 | 1.33 | `f19d67d40f1a7dac` |
| ragdolls | turning | 255 | 0.34 | 0.22 | 0 | 88 | 2.96 | `2f66ee01a286b469` |
| mound | travel | never | 10.7 | 0.36 | 2 | 13 | 16.3 | `c0d3520bb7e4f2e5` |
| mound | turning | never | 10.4 | 0.81 | 2 | 5 | 17.5 | `823e9c3fd85c6562` |

| Scene, ticks | Sweeps | Rest tick | Asleep at the end | Penetration, mm | Checksum |
| --- | --- | ---: | ---: | ---: | --- |
| shapes, 1800 | travel | 1121 | 200 | 0.21 | `4762a3ec497ce993` |
| shapes, 1800 | turning | 1114 | 200 | 0.34 | `30609f1b2c4a15cc` |
| bridge, 1800 | travel | 808 | 36 | 0.01 | `1f97718496e05845` |
| bridge, 1800 | turning | 1051 | 36 | 0.01 | `e7d1ccc71a898618` |
| mound, 1800 | travel | 1496 | 392 | 0.21 | `f223509e979ef3e5` |
| mound, 1800 | turning | never | 389 | 0.21 | `4a709a69f49c40d7` |

Why each moved, found by switching the two changes off one at a time in a build made for it:

- **shapes, bridge, mound** moved only because pairs were followed: 129, 335 and 72 pairs in 600 ticks, counted with a temporary counter. In every one the turn was between a half and one thinnest half-width a slice; which bodies they were was not looked at. With turning not followed, all three give their old bytes whichever rule judges a touching pair.
- **ragdolls** moved for two reasons, and each alone moves it. 1,461 pairs were followed, seven of them turning more than one thinnest half-width a slice. And a touching pair is now left to its rows only if it does not close where it touches, where before any touching pair with a jointed body was left; two pairs of limbs in 600 ticks close where they touch and are now cut at their time of impact.
- With both off, all fourteen scenes give the checksums of the tables above. `"sweeps":"travel"` is that switch, and a test holds the solver as it was before islands to the nine checksums it has always had.

What changed in the figures:

- **ragdolls** sleeps at tick 255 in place of 573. Each solved tick costs more, 2.9 ms against 2.3 over the first 120 ticks, because limbs in flight are swept along their turning; the whole run to sleep is 0.76 s of solving either way.
- **Penetration in motion** is higher in shapes, the bridge and the mound while they are still moving. The cause was not traced. The sweep allows it: a followed pair is stopped on its nearest points, and another point of the same pair may then overlap by up to a twelfth of the thinnest half-width, which the contact pushes out over the next ticks. On the bridge the figure is 0.34 mm in some ticks and 0.01 to 0.02 mm in others, and 0.01 mm once asleep, as before.
- **Settling times** moved both ways, as they do when anything changes in a heap: shapes 1121 to 1114, the bridge 808 to 1051. The mound no longer sleeps whole; see the limits.
- **Time** in the ten scenes that did not move is within the run-to-run spread: the gate is a few multiplies and a compare per pair. Back to back, pile 4.64 and 4.88 ms, piles 14.2 and 14.6, crowd 8.1 and 8.3, landscape 8.4 and 8.6, scatter 56.1 and 56.9, pyramid 3.51 and 3.55.

**Since then** nine corrections have moved ten of the fourteen scenes again: friction against spin and rolling, the latter by the load, a bound on what a motor or a spring pushes, a bound on contact depth that keeps the position pass from parting a pair that touches, a joint's locks answering its other rows at once, and a rule that keeps two turning bodies from stopping the clock. [Settling.md](Settling.md) has the present figures for every scene, and `"without":"all"` gives the tables of this page as printed.

**Thread sanitizer.** The island solver's original 19 tests passed without a sanitizer report. To include the contact scheduler, run `swift test --sanitize=thread --filter "PhysicsPairContactTests|PhysicsIslandTests|IslandCrossLaneTests|PhysicsIslandCommandTests|TurningSweepTests"`.

**A box on a slope**, held by friction, awake, over ten seconds:

| Slope, rad | Before, mm | Now, mm |
| ---: | ---: | ---: |
| 0.1 | 40.8 | 0 |
| 0.2 | 81.2 | 0 |
| 0.35 | 140.1 | 0 |

The figures before are g·dt²·sin(slope) per substep to within 5%, which `PhysicsCreepTests` checks with the hold switched off.

**Fewer iterations.** The stack at 20 velocity and 8 position iterations rests at tick 38, 0.85 mm from ideal. At 16 and 8 it still does not rest, and at 12 and 6 it leans by 19 mm where it leant by 42.

**Threads before parallel pair intersection.** 120 ticks, milliseconds per solved tick. The checksum is the same in every column.

| Scene | Islands per slice | 1 | 2 | 4 | 8 |
| --- | ---: | ---: | ---: | ---: | ---: |
| piles | 108 | 13.2 | 9.7 | 8.0 | 7.6 |
| crowd | 30 | 7.6 | 5.6 | 4.6 | 4.5 |
| scatter | 2,246 | 51.1 | 52.1 | 49.9 | 53.2 |
| field | 66 | 4.3 | 4.1 | 4.1 | 4.6 |
| mound | 17 | 7.4 | 7.4 | 7.4 | 7.4 |

These figures measured island solving with serial contact finding. They predate the contact scheduler. Use the comparison above to measure both stages together.

## Limits

- **A body on a spring is not held.** If friction alone keeps it on a slope, as with a parked cart on sprung wheels, it creeps as every body did, and it sleeps only once it is within 0.0005 m/s of rest.
- **The last roller sets the time.** A heap is asleep when its last body stops, and a ball rolling at a centimetre a second keeps its whole island awake. Friction against spin, a hold against starting to roll and sleep for a body wedged between two others now shorten this ([Settling.md](Settling.md)): the pile sleeps at tick 540 where it took 1,582. A ball on stone still rolls a long way, because the rolling coefficient derived for stone is about a thousandth; a material that sets `rolling` stops it.
- **A very slow topple can be put to sleep.** A body gathering speed from rest more slowly than 0.05 m/s² moves less than 4 mm in 24 ticks and sleeps where it stands. The post in the test leans 0.6° past balance and is safe; a much slighter lean was not tried.
- **Calming is not physical.** A jointed island that is borne, grounded and slower than 0.04 m/s loses a thirtieth of its speed each tick. A hanging body swinging that slowly is brought to rest sooner than its own friction would bring it.
- **A bridge takes twenty-four seconds to sleep**, tick 1447, and a heap of box-limbed figures two and a half, tick 144. Both are still to the eye long before. With capsule limbs the heap sleeps at tick 173, and within four seconds at two, three, six and eight substeps as well. It did not sleep at four until a contact point was held to its pair's depth; [Settling.md](Settling.md) has the trace.
- **A ball spinning in place now stops.** Friction about the contact normal resists it, where nothing did. The mound ended with two such balls, at 0.40 and 0.13 rad/s, and 389 of its 392 bodies asleep at 3,000 ticks; it now sleeps whole at tick 525.
- **A graze is not a touch.** A waking body may overlap a sleeping one by up to the fall of one substep, 0.17 mm, for part of a slice without waking it.
- **Most edits wake everything.** Only an impulse, a velocity, a joint's values, a coupling, a ragdoll bone and a trigger's slide wake one island. Putting, moving or removing an entity wakes the scene.
- **Contact registration stays serial.** The solver resumes loads and records the first touch of a pair in admission order, independent of worker count.
- **The benchmark's figures cannot be saved.** `PhysicsBenchmark.figures` sets the group that stops a figure's limbs colliding with each other directly, and a save does not carry it; a fork of such a scene lets them collide. Ragdolls made with `buildRagdoll` save their group and are not affected.
- **Fast groups with active 6-axis mechanisms or couplings use the global TOI loop.** When a splitting group contains an active 6-axis mechanism (such as a spinning motorized blade or a fast-turning ragdoll limb), or when `calmRootCount == 0`, that substep falls back cleanly to the global TOI loop so inertia stiffening and pinned solver baselines remain exact. Calm mechanisms alongside a fast free or distance-jointed body still take a single step.
- **Rotation is swept only when it is fast** against the thinnest thing in the pair, and the benchmark's figures have box limbs unless `limbs` asks for capsules. [Colliders.md](Colliders.md) and [Ragdolls.md](Ragdolls.md) say what is left.

## Files

| File | Holds |
| --- | --- |
| `PhysicsIslandTOI.swift` | Per-island TOI partitioning, isolated fast-group sub-stepping, lazy rebound escape detection and rollback |
| `PhysicsPairContacts.swift` | Collider-pair intersections, ordered registration and opt-in stage counters |
| `PhysicsIslands.swift` | `IslandList`, `SolverIslands`: the partition of one slice |
| `PhysicsIslandSolve.swift` | `IslandSolver`: resume, velocity and position iterations of one island; the worker threads |
| `PhysicsIslandHold.swift` | The hold, and the contact reports of one island |
| `JointIslandSolve.swift`, `PhysicsMechanismIslands.swift` | Mechanisms and couplings filed and solved by island |
| `PhysicsRest.swift`, `PhysicsRestSettle.swift` | Sleep counts, the rules above, calming, waking one island |
| `BodyIslands.swift` | `BodyIsland`, `Game.bodyIslands`, `Game.bodyIsland(of:)`, `Game.physicsThreads` |
| `PhysicsBenchmarkIslands.swift` | The four scenes |
| `PhysicsBenchmarkTurning.swift` | `mill` and `rollers` |
| `PhysicsBenchmarkSprings.swift` | `sprung` |
| `PhysicsBenchmarkLoaded.swift` | `loaded` |
| `PhysicsChanges.swift` | The corrections `without` can leave out |
| `PhysicsBenchmarkCommand.swift` (agent) | `physicsBenchmark`, `physicsIslands`, `physicsThreads` |
