# Colliders: capsules, cylinders, hulls, triangle meshes and decompositions

A rigid body collides as a box, a sphere, a capsule, a cylinder, the convex hull of its mesh, its triangle mesh, or a set of convex parts cut from its mesh. Boxes and spheres run the code they always ran: a body whose `shape` is `box`, `sphere` or absent never reaches anything described here, and every scene saved before these shapes existed loads and steps to the same bits.

## Choosing a collider

| `collider` | Shape | Body kinds | Options |
| --- | --- | --- | --- |
| `box` (default) | The entity's scaled unit cube. A new body put on the built-in `sphere` mesh defaults to `sphere` instead | any | |
| `sphere` | Diameter is the smallest scale component | any | |
| `capsule` | Length along `colliderAxis`, diameter the smaller of the other two; the caps are inside the length | any | `colliderAxis` |
| `cylinder` | The same dimensions with flat caps and a rim rounded by 1 cm, or a tenth of the smaller of radius and half length if that is less | any | `colliderAxis` |
| `hull` | Convex hull of the entity's mesh at its scale | any | `hullVertices` 4...64, default 32 |
| `decomposed` | Up to `colliderParts` convex hulls cut from the mesh | any | `colliderParts` 1...32, default 8; `hullVertices` per part |
| `concave` | Closed solid fitted to a compound with measured fit limits | any | `colliderQuality`, `colliderParts` 1...32 (default 16), `hullVertices` 4...64 per part (default 64) |
| `mesh` | The triangles of the entity's mesh | kinematic only | `twoSided` |

```sh
meridian call put '{"name":"log","body":"dynamic","collider":"cylinder","colliderAxis":"x","scale":[1.6,0.6,0.6]}'
meridian call shape '{"name":"ring","kind":"torus","radius":1,"thickness":0.25}'
meridian call put '{"name":"hoop","mesh":"ring","body":"dynamic","collider":"decomposed","colliderParts":8}'
meridian call put '{"name":"floor","mesh":"ground","body":"kinematic","collider":"mesh"}'
meridian call colliderReport '{"name":"hoop"}'
```

The mesh may be a built-in, an OBJ, a model (all its parts together) or a `shape` recipe. An option given to a collider that does not take it is an error. Changing the collider drops the options the new one does not take. A hull or a decomposition of a mesh that encloses no volume is refused with the reason, and so is a mesh collider on a body that is not kinematic: a triangle surface has no inside to push a moving body out of. A mesh that does not move is a kinematic body at rest.

Saved fields, all optional and absent when unused, so a scene without them saves byte for byte as before:

- `body.shape`: `capsule`, `cylinder`, `hull`, `mesh`, `decomposed`, `concave` beside the existing `box` and `sphere`.
- `body.collider`: `{ "axis": "x|y|z", "vertices": n, "parts": n, "twoSided": true, "quality": "coarse|balanced|fine" }`, only the keys that were set.

Geometry is not saved. It is rebuilt from the mesh on load, deterministically, and cached per mesh, scale and settings. Replacing a mesh under its name rebuilds the colliders that use it and wakes what rested on them.

`colliderReport` returns what a hull, a decomposition or a mesh collider kept: source vertices and triangles, the parts with their vertex and face counts and volumes, a mesh's triangle count and how many of its edges can be struck, the enclosed volume, `excess` (collider volume over source volume, minus one), for a hull `error` (the farthest any source vertex was left outside because the vertex budget ran out), the centre of mass, radii of gyration and bounds. `bodyReport` gains `centerOfMass` when it is not the entity's origin.

## Moving a closed concave solid

In Studio, choose **Motion & collision → Collider → Concave solid**, then **Show colliders in the viewport**. Fit and both budgets affect the same pieces seen by the solver, character controller, rays, sweeps and overlap tests. To check the clearance needed by a prop, sweep a sphere of its diameter along the intended path. A centre ray alone can miss both walls of a narrow slot.

```sh
meridian call reset '{"terrain":false}'
meridian call shape '{"name":"rim","kind":"torus","radius":1,"thickness":0.25,"segments":12}'
meridian call put '{"name":"hoop","mesh":"rim","body":"dynamic","collider":"concave","colliderQuality":"fine","colliderParts":12,"hullVertices":32,"angularVelocity":[0,5,0]}'
meridian call colliderReport '{"name":"hoop"}'
meridian call castShape '{"shape":"sphere","size":[0.24,0.24,0.24],"from":[0,2,0],"to":[0,-2,0]}'
meridian call castRay '{"from":[0.25,2,0.94],"to":[0.25,-2,0.94]}'
```

The sphere should pass through the centre. The ray should hit a numbered rim piece. Reducing the budget to one piece should refuse the edit and leave the previous collider intact.

Use a closed solid with consistent winding and at most 100,000 triangles. A bucket needs an inner wall, an outer wall, a lip and a bottom. Weld matching positions at seams. Each edge must have exactly two opposite uses. Avoid intersecting shells. For a floor or a wall with no thickness, keep a kinematic `mesh`.

`colliderQuality` sets the maximum absolute fractional volume mismatch. Coarse allows 20%, balanced 8% (default), fine 2%. The same fraction of the smallest scaled dimension bounds the sampled depth of material filling a recess. The allowed shortfall from the vertex budget is a quarter of that distance. Both limits have a rounding floor of two millionths of the diagonal. Check `colliderReport.fit` for the effective budgets, limits and measured depth, `error` for the vertex shortfall and `excess` for the signed volume mismatch.

The fitter tries radial seams for a ring or tube and otherwise cuts along local axes. The depth samples are clipped triangle corners and centroids. These checks can miss small features between samples. Inspect critical passages with shape casts. If the fit fails, increase the piece or vertex budget, choose a coarser target or simplify the source. The same budgets and quality rebuild the collider on load.

For this shape, the rigid body's volume, centre of mass and inertia come from integrating the closed, scaled source before fitting. Changing detail leaves the balance alone. The summed volume of the collision pieces is `fit.collisionVolume`.

## Mass properties

A capsule and a cylinder have their closed-form inertia. A hull and a decomposition integrate over their faces: volume, centre of mass and the full inertia tensor, which is then turned to principal axes. A dynamic body's geometry is stored about its centre of mass in those axes, so an impulse through the centre of mass of an L-shaped body moves it without turning it, and the entity's position remains where the mesh puts its origin. Mass itself is still the authored `mass`.

## Narrowphase

Pairs of boxes and spheres keep their own routines. Every other pair goes through one path:

1. **GJK** finds the distance between the two shapes' cores and the closest points. A core is a point, a segment, a box, a disc-ended cylinder, a hull or a triangle, and each shape is its core grown by a radius: zero for a box or a hull, the capsule's radius, the cylinder's rim. Shallow contact is therefore a distance query, which is exact and cheap, and never needs a penetration search.
2. **EPA** runs only when the cores themselves overlap, and returns the shortest way out.
3. **Face clipping** turns the one axis and point pair from step 1 or 2 into a manifold. Each shape offers the feature that faces the axis: a point, the side line of a capsule or a cylinder, or a flat polygon (a box face, a hull face, a triangle, the flat of a cylinder's cap as a fixed octagon). The incident feature is clipped to the prism over the reference face, and what lies below the reference plane becomes the contact points. Two parallel side lines give the two ends of the stretch they share. If the features do not overlap, the closest-point pair stands as a single contact.

This was chosen over SAT with face and edge queries because it is one algorithm for every convex pair, including round ones that SAT cannot express, and over GJK with a persistent incremental manifold because clipping gives a resting body all its contact points in the first tick it touches, with names that depend on geometry and not on history. The cost is that EPA is the weak part: it is only used for overlap deeper than the rounding radius, which resting contact between round shapes never reaches and resting contact between hulls and boxes reaches by under a millimetre.

Details that matter:

- A cylinder's faces lie on its rounded surface: the octagon is as wide as the flat of the cap and the side line as long as the straight of the side. With corners drawn where a sharp rim would be, a can leaning on its rim was held 4 mm off the surface by a point the distance query did not see, the contact flickered, and residual overlap in a pile read 5 mm instead of 1 mm.
- The reference face is A's unless B's is flatter across the axis by more than 0.01 in the cosine. Two faces resting on each other are equally flat to within rounding, and a choice that followed the rounding renamed every point each tick, which made a stack of hulls creep.
- A single clip keeps up to eight points. Above that, and for a mesh or a decomposition whose triangles or parts add up to more than four points along one direction, the points are reduced to the corners of their planar outline, at most eight, chosen by position only. Depths flicker from tick to tick and a choice that followed them would rename the contacts. Reducing to four shrank the support polygon enough to tip a tower with an off-centre load.

### Feature names

The low 32 bits name the pair of features, the high 32 the sub-shapes:

| Bits | Meaning |
| --- | --- |
| 0...11 | The point: for a clipped corner the two lines that cross there, six bits each (edges of the incident face 0...31, sides of the reference face 32...63); `0xfff` is the mean-support row |
| 12...19, 20...27 | Incident face, reference face |
| 29 | Set when the reference face is A's |
| 30...31 | 0 closest-point pair, 1 polygon clipped by polygon, 2 line clipped by polygon, 3 two lines |
| 32...55 | Triangle of a mesh, as the entity's index buffer counts them |
| 48...55, 56...63 | Part of B, part of A, for decompositions. Against a mesh the body is A, so its part and the triangle never share bits |

Matching renamed points by position was tried, as the earlier notes proposed: each kept load stored its anchor in the first body's frame, and a new point with no load by name took the nearest unclaimed load within a reach of 5 mm, 2 cm, 5 cm or 10 cm. On the benchmark it did not help: the resumed share moved by under three points in either direction (shapes 600 ticks: 89.9% without, 87.6 to 89.8% with; landscape 1,800 ticks: 78.1% without, 78.8 to 81.1% with), no scene came to rest sooner, and bodies still moving and drift went up as often as down. It was removed. The rows that start from zero in a pile are new contacts, not renamed ones.

## Triangle meshes

A mesh collider welds the mesh's vertices, drops triangles without area, and builds a bounding hierarchy once, cached with the collider. A body is tested against the triangles whose boxes it reaches, each as a convex pair through the path above, and the points are grouped by direction and reduced.

**One side or two.** A triangle faces the way its winding says. A one-sided mesh ignores a body whose centre is behind the face, which is what lets a body leave a closed mesh it started inside of, and what lets a body that is forced centre-first through a face fall through. `twoSided` collides from both sides and treats the mesh as a sheet.

**Internal edges.** Each edge records whether a body can strike it from the front, and for a two-sided mesh from behind: a border edge can, a ridge can, an edge inside a flat or concave run cannot. A contact whose direction leans on an edge that cannot be struck is a ghost, left by testing triangles one at a time, and is dropped; the neighbouring triangle supplies the real one. A box slides across a tessellated floor without tripping on the seams, and a ball rolling over a ridge still feels the ridge. `colliderReport.activeEdges` counts the edges that can be struck.

**Moving meshes.** A kinematic mesh that is moved or keyed carries what rests on it, as a kinematic box does: the contact sees the mesh's velocity at the point, including its turn.

**Limits.** Two mesh colliders do not collide with each other. A mesh collider does not rest on terrain. Decompose a concave shape that must be dynamic.

## Convex hulls and decomposition

**Hull.** Quickhull over the welded vertices, starting from the extreme points, adding the farthest point outside each face until none is outside or the vertex budget is spent. Coplanar triangles are merged into one polygon per face, so a box-like hull has six faces of four corners and four contact points on each. Ties are broken by index, so the same mesh gives the same hull on every platform. `error` reports what the budget cost: 32 vertices on the built-in unit sphere leave points up to 0.13 radii outside and hold 82% of its volume.

**Decomposition.** Greedy, by axis-aligned cuts. Each piece is the part of the solid inside a box of cuts; at every step the cut that removes the most empty space from the hulls is taken, until the part budget is spent, no cut is worth 2% of the first hull's volume, or the hulls hold less than 2% more than the solid. Candidate planes are the levels where the piece's own corners sit, up to eight per axis, and five even steps. A piece keeps the corners that lie on its cuts: triangles in a cut plane go to the side the solid is on, and where three cuts meet inside the solid the corner is added after a point-in-solid test a little way into the piece. Without that, pieces cut more than once lost corners and their hulls shrank below the solid.

One cut is looked past: when no single cut gains, the piece is halved across each axis and the best cut of each half is counted. That is what opens a ring, a tube or a bowl, whose halves still span the hollow.

How good it is, with the default 32 vertices per part:

| Shape | Hull excess | Parts | Excess | Farthest source vertex outside every part |
| --- | ---: | ---: | ---: | ---: |
| L, U tray, stairs, plus sign, chevron (prisms) | 15% to 83% | 2 to 4 | 0 | 0 |
| Torus, R 1 m, r 0.25 m, 1,024 triangles | 59% | 4 | 19% | 37 mm |
| | | 8 | 3.3% | 26 mm |
| Tube, R 0.5 m, wall 0.1 m, 256 triangles | 172% | 4 | 64% | 0 |
| | | 8 | 17% | 0 |
| Sphere | none | 1 | | |

Shapes made of axis-aligned steps are decomposed exactly. A curve or a diagonal is followed in steps, and the 2% rule stops it at about eight parts however many are allowed. Vertices left outside are the per-part vertex budget on a curved surface, not the cuts. A torus of 1,024 triangles takes 0.6 s to decompose in a release build and about 15 s in a debug build; the result is cached. Meshes above 100,000 triangles are refused; decimate first. An open mesh is cut the same way without the inside test.

## Continuous collision

A body with a new shape is swept by conservative advancement: the distance query gives a gap and a direction, the body advances by the gap over the closing speed, and the tick is cut at the time of impact, as it is for boxes. Against a mesh the sweep visits the triangles the swept box reaches. This sweep carries the body without turning it; a slice is also kept short enough that no point turns through more than a fraction of the body's size, which covers a body that turns slowly. A body that turns fast is followed, as the next section describes.

A pair already touching at the start of a slice is judged by the velocity of the touching points, spin included. Judged by the centres alone, a spinning dart in contact with something forced slice after slice of zero length until the tick's sixteen slices were spent, and a second impact in the same tick was missed.

Tested at 900 m/s against a mesh of no thickness, one- and two-sided, for a 5 cm ball, capsules, cylinders and hulls in several orientations, and for two impacts in one tick.

### Sweeps that follow rotation

The sweeps above see how the centres travel. The tip of a long thin body turns much faster than its centre moves, and the slices that bound turning are no shorter than an eighth of a substep, so a 2 m bar at 40 rad/s moved its tip 2 cm a slice at four substeps and 8 cm at one, and went through a 2 cm wall whenever a slice happened to straddle it.

A pair is now swept along its true motion when turning matters to it. `TurningSweep` (`PhysicsSweepTurning.swift`) is conservative advancement in which both colliders are posed again at every step, turned as the world will turn them, and the step is the gap over the fastest any point can close it:

```
closing speed of the centres along the line of approach
  + |ωa × n| · reach of a  +  |ωb × n| · reach of b
```

A collider's reach is the farthest any of its points lies from the centre it turns about: nothing for a ball, the half diagonal of a box, half the length plus the radius of a capsule. For a collider another body carries, the centre is that body's and the reach includes the arm. No point can move toward the other shape faster than that, so a step cannot pass a contact wherever on the shape it happens. Within a hundredth of the thinnest half-width the two nearest points decide by their own velocities, which takes the last steps in one. It covers boxes and balls, every new shape, each piece of a decomposition, and meshes, one- and two-sided, turning or still.

**The gate.** A pair is followed when turning alone could carry a point further in the slice than half the thinnest half-width in the pair:

```
(|ωa| · reach of a + |ωb| · reach of b) · slice  ≥  0.5 · thinnest half-width
```

Below that the pair is swept exactly as it was, to the last bit. Half the half-width is also the distance below which straight travel is not swept, so the two kinds of motion that nothing looks at cannot together carry a point past the middle of the thinnest thing in the pair. For a slice one substep long at four substeps, a 2 m bar 2 cm thick is followed above 1.2 rad/s, a half-metre crate against that bar above 2.8 rad/s, and two half-metre crates only above 69 rad/s.

**A pair that touches.** A pair that touches as the slice begins is judged by the points that touch, leaving out the speed the substep's own loads have just added, which is the solver's to hold up. If those points close, the slice is cut there. If they do not, the contact belongs to the solver, and what else of a turning body swings in towards the same shape is not looked for. The slice is instead kept short enough that nothing can come further than the thinnest half-width before the pair is looked at again, to no less than an eighth of a substep. That is a plank falling flat about the end it rests on, or a blade folding onto the post it leans against.

For boxes and balls below the gate, whose sweep sees only the centres, a pair already in contact is left to its rows unless it closes where it touches. This used to hold only when one of the two was jointed, and then whether it closed or not. For anything else, a body pivoting about its contact brought its centre nearer for as long as it turned, and every slice was cut to nothing.

Measured, debug build, each scene a test in `TurningSweepTests`:

| Scene | Before | Now |
| --- | --- | --- |
| 2 m bar, 2 cm thick, 40 rad/s, 2 cm wall across its tip at 12 angles, 1 substep | Through at 9 of 12 | Stopped at all |
| The same at 2 substeps | Through at 5 of 12 | Stopped at all |
| The same at 4 substeps, the default | Stopped at all, by slice length | Stopped at all |
| The same at 120 rad/s, 4 substeps | Through at 6 of 12 | Stopped at all |
| Blade 2 m by 1 cm on a hinge, motor at 60 rad/s, 2 cm post at 7 angles | Through at 3 of 7 | Stopped at all |
| Two 2 m bars turning at 40 rad/s, tips crossing, 10 phases, 2 cm thick | No contact at 6 | Struck at all |
| The same 1 cm and 5 mm thick | No contact at 8 and at 10 | Struck at all |
| 2 m capsule, radius 1 cm, one end on a one-sided mesh, the rest coming down at 12 rad/s | Fell through the mesh | Lies on it |
| The same at 3 rad/s, and radius 5 mm at 4 rad/s | Hung in the air at 0.38 m; every tick ran out of slices, and a ball in free fall elsewhere fell 8 mm in half a second | Lies on it; the ball falls 1.236 m as it should |
| Plank 4 m by 4 cm falling flat at 3 rad/s about the end it rests on, on a box floor | The same: 64 slices a tick, plank hung at 0.76 m, time stopped | Flat in 12 ticks, 6 slices at most |

A capsule dropped clear of the mesh while tumbling at 40 to 120 rad/s stayed above it before as well as now: with its centre above a one-sided face an end that had sunk in was pushed back out. That test guards it and did not fail before.

## Queries

All three see every collider kind, including the openings of fractured walls, and report the triangle of a mesh or the part of a decomposition.

| Operation | API | Returns |
| --- | --- | --- |
| `castRay` | `Game.castSegment(from:to:excluding:includeTriggers:)` | Nearest `ColliderHit`: `id`, `point`, `normal`, `distance`, `surface`, `triangle` or `part` |
| `castShape` | `Game.castShape(_:from:to:excluding:includeTriggers:)` | First collider a box, sphere, capsule or cylinder touches when moved without turning: `point` on that collider, `normal` facing the shape, `distance` travelled by the shape's centre |
| `overlapShape` | `Game.overlaps(_:at:excluding:includeTriggers:)` | Every collider the shape overlaps, by name: deepest `point`, the `normal` that leads out, `depth` |

`QueryShape(kind, size:, axis:, orientation:)` reads `size` as an entity's scale. Terrain is not included; use `ground` and `terrainPoint` for it. A box swept face-first reports some point of the contact area, not its centre.

## The character

The walking capsule stands on, is stopped by and is carried by every collider. It rides the highest point of what is under its footprint, so it walks up a mesh ramp and a dish as it walks up a tilted box. For side contact a capsule or a cylinder is a twelve-sided prism inscribed in it, so the character can come about 5 cm inside a post a metre across; a triangle sheet stops it from both sides. It pushes dynamic capsules, cylinders and hulls as it pushes boxes, and trigger volumes of any shape report it.

## Broad phase

Overlapping boxes are found by sorting along the axis of greatest spread and sweeping. When the sweep has compared more than 256 boxes per collider it stops and a bounds tree, built once a tick and refitted each slice, finds the pairs instead, in the same order. Which of the two ran cannot be seen in the result.

Time to find the pairs, per call, release build, Apple M5 Ultra:

| Scene | Colliders | Sweep | Tree |
| --- | ---: | ---: | ---: |
| pile | 204 | 14 µs | 43 µs |
| shapes | 204 | 16 µs | 50 µs |
| scatter | 3,126 | 97 µs | 1.34 ms |
| 10,000 boxes on a grid | 10,001 | 0.82 ms | 3.36 ms |
| 40,000 boxes on a grid | 40,001 | 7.8 ms | 15.8 ms |
| 2,500 boxes under 200 long beams | 2,701 | 0.37 ms | 0.75 ms |
| 2,500 boxes under 800 long beams | 3,301 | 1.46 ms | 0.85 ms |
| 2,500 boxes under 3,200 long beams | 5,701 | 9.3 ms | 0.88 ms |

Scattered bodies overlap few others along the sweep axis, and the sweep is three to fourteen times faster than the tree there, at every size measured. Long static colliders that span the axis are the sweep's bad case: it compares each with every collider, and the tree is ten times faster among 3,200 of them, where a whole tick falls from 45.5 ms to 10.9 ms. The first version of this change used the tree above 48 colliders; measuring showed that made the common case slower, and the budget replaced it. At 2,500 scattered bodies finding pairs is 0.5% of a tick with the sweep and 8% with the tree.

`physicsBenchmark` takes `broadphase`: `automatic`, `sweep` or `tree`.

## Benchmark

Three scenes were added to `PhysicsBenchmark`; the first four are unchanged, and their checksums on this build equal those of the commit this work started from (`f904c9de3c594cf9`, `97bef404c5de61b0`, `f19d4d9da31fe9bd`, `9a663af59c1a91a`).

| Scene | Contents |
| --- | --- |
| `shapes` | The pile's pen, terrain and drop, with 200 boxes, balls, capsules, cylinders and eight-cornered hulls in equal shares |
| `landscape` | The same bodies and pen on a mesh collider: a dish of 4,608 triangles 24 m across with every corner up to 12 cm out of true |
| `scatter` | 2,500 of the same bodies three metres apart on a flat mesh of 20,000 triangles, among 625 fixed posts, released 2 to 5 cm up |

Release build, Apple M5 Ultra, 13 December 2026, 600 ticks, default solver settings, warm start. Times are single runs on a shared machine and vary by about 10%.

| Scene | Bodies | Rest tick | Penetration, mm | Drift, mm | Energy change, J | Moving | Resumed | ms per solved tick |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| stack, before | 10 | 38 | 0.44 | 1.3 | -10.9 | 0 | 80% | 0.36 |
| stack, after | 10 | 38 | 0.44 | 1.3 | -10.9 | 0 | 80% | 0.32 |
| pyramid, before | 55 | 14 | 0.22 | 0.1 | -10.3 | 0 | 74% | 3.97 |
| pyramid, after | 55 | 14 | 0.22 | 0.1 | -10.3 | 0 | 74% | 4.12 |
| chain, before | 20 | never | 0 | 1.6 | -358.5 | 20 | 100% | 0.08 |
| chain, after | 20 | never | 0 | 1.6 | -358.5 | 20 | 100% | 0.09 |
| pile, before | 200 | never | 0.37 | 212 | -1.615e6 | 11 | 90% | 5.99 |
| pile, after | 200 | never | 0.37 | 212 | -1.615e6 | 11 | 90% | 5.41 |
| shapes | 200 | never | 0.90 | 449 | -1.801e6 | 5 | 91% | 8.28 |
| landscape | 200 | never | 0.40 | 778 | -1.875e6 | 14 | 84% | 14.1 |
| scatter | 2,500 | 31 | 0.21 | 0 | -1.268e5 | 0 | 93% | 75.1 |

"Before" is the commit this work started from; it has only the first four scenes. Every column but time is identical before and after for them.

These numbers are from before bodies were divided into islands and a resting body was held in place. [Islands.md](Islands.md) has the present ones: every checksum has moved, and all three heaps now sleep.

- **shapes** costs about half as much again per tick as the pile of boxes and spheres, settles to the same residual overlap class, and like the pile never sleeps as a whole in ten seconds. After thirty seconds three bodies still move and drift is 60 mm, against six and 31 mm for the pile.
- **landscape** costs 14 ms a tick: each body is tested against the dozen or so triangles under it. It resumes fewer rows, 84%, because bodies keep sliding and rolling off a pile on a dish: the late movement is bodies landing after a slide, not energy being added. After thirty seconds three still move.
- **scatter** sleeps at tick 31. Warm starting takes its velocity iterations from 24 to 5.6 per slice and its time from 93 to 75 ms.

A capsule or a cylinder on its side rolls on its own radius, across the line it touches along and no other way, so a log on the flat slows instead of rolling for ever and one pushed along its length slides. On its cap a capsule is a ball, on its rim a cylinder rolls as a tilted coin does, and on its flat end it does not roll. The same radius serves friction against spinning in place and the hold against starting to roll, and a physical material may set both coefficients ([Settling.md](Settling.md)).

No point of a clipped patch is reported deeper than its pair plus a millimetre. A point is measured to the plane of the reference face, and where that face leant far from the contact axis a corner was reported a metre deep in a pair 2 cm deep; the deepest point handed to the solver in `shapes` fell from 1.017 m to 0.070 m.

## In Studio

Select a body. **Motion & collision** in the inspector has a **Collider** menu: box, sphere, capsule, cylinder, hull of the mesh, convex pieces of the mesh, and triangle mesh. Under it are only the settings the chosen shape takes:

| Shape | Settings shown |
| --- | --- |
| Capsule, cylinder | **Long axis**: X, Y or Z of the object |
| Hull of the mesh | **Corners at most**, 4 to 64 |
| Convex pieces of the mesh | **Corners at most** per piece, and **Pieces at most**, 1 to 32 |
| Triangle mesh | **Collide from both sides** |

Changing the shape drops the settings the new one does not take, and is one undo step like any other inspector field. A value equal to the engine's default is saved as absent. Below the settings the collider report reads in words: the volume, the corners a hull kept and how far the mesh pokes out of it, the number of pieces and their corners, the triangles of a mesh and the edges a body can strike, and how much more space the collider fills than the mesh.

When the engine would refuse a shape, nothing changes and the reason appears under the menu: a triangle mesh on a body that is not kinematic, a hull of a mesh with no volume, a decomposition of a mesh above the triangle limit. The same note stays there if a later change, such as a new mesh, leaves the collider unbuildable.

**Show colliders in the viewport** draws the collision shape of every selected body as wireframe: a box's edges, three rings for a sphere, the rings, side lines and end caps of a capsule or a cylinder, a hull's edges, each convex piece of a decomposition in its own tint, and a mesh's edges. It reads where the body is each frame, so it follows the simulation during Play. Each body's wire is built once per mesh, scale, shape and settings and then only moved. A body draws at most 4,096 edges and a frame at most 12,000; a dense mesh keeps its struck edges, its borders and ridges, and a thinned, even share of its flat seams. A 100,000-triangle floor and forty capsules take about 6 ms a frame in a debug build.

A worked example: add a cube, make it a dynamic body, scale it to 1.6 × 0.6 × 0.6, choose **Capsule** and set **Long axis** to X. The report reads a volume of 0.396 m³. Choose **Triangle mesh**: the note under the menu says only a kinematic body can use one, and the capsule stays. Turn on **Show colliders in the viewport** and press Play: the outline falls with the body.

## What is approximate or missing

- Water, buoyancy, liquids, cloth, acoustics, footsteps, navigation and the avatar inspector see a body with a new shape as the entity's box. `Body.volume(scale:)` of a hull, a mesh or a decomposition is the box's volume; `colliderReport.volume` is the real one. `wallThickness` is ignored for them.
- Mesh against mesh gives no contact, and a mesh collider does not rest on terrain.
- A one-sided mesh lets through a body whose centre is behind a face.
- Rotation is swept only above the gate. Below it a point can turn up to half the thinnest half-width into something in a slice before the contact is found, as before.
- A turning pair that closes where it already touches has one slice of no length in a substep and is then left to its rows; it used to cut every slice after it as well, and three pairs of limbs could hold a whole scene still for twenty-five ticks ([Settling.md](Settling.md)).
- Where a pair touches without closing, the rest of a turning body is bounded by the slice and not swept, and a slice is no shorter than an eighth of a substep. At four substeps that lets a far end come further than the thinnest half-width when it moves faster than 1,920 half-widths a second: 19 m/s for a 2 cm plank. The 2 m capsule at 12 rad/s above is past that for its 1 cm radius, at 24 m/s, and its test still finds it lying on the mesh; faster or thinner was not tried.
- A slice is swept with the velocities it begins with, and what a motor or a spring adds within one slice is never swept, but bounded. A body a motor drives is no longer turned through what stopped it: the position pass turns it no further than its own weight carried it, and the blade in the table, on a motor of 400 N·m that can add 10 rad/s in a sixtieth of a second, now stops at its post at all seven angles at one, two, four and eight substeps, where it passed at 6 of 7 at one and 3 of 7 at two ([Settling.md](Settling.md)). What a spring pushes is stopped the same way, at any stiffness.
- A decomposition is advanced piece against piece, and each step poses both bodies again, so a fast-turning pair costs more than a sliding one: up to 48 steps for each pair of pieces or each triangle in reach.
- Two meshes are not swept against each other, as they give no contact.
- Queries do not include terrain.
- The decomposition cuts only across the entity's own axes and looks one cut ahead.
- A pile of mixed shapes comes to rest and sleeps as a whole: `shapes` at tick 437, `landscape` at 723, the pile of boxes and spheres at 540 ([Settling.md](Settling.md); 1114, 812 and 1582 before friction against spin). The creep was every resting body being carried by the fall of one substep along whatever its contacts did not stop, and [Islands.md](Islands.md) describes what holds it. The time is set by the last body still rolling, which can be many seconds.
- The bounds tree is rebuilt once a tick. An incrementally updated tree would be needed before it could beat the sweep for scattered bodies.

## Files

| File | Holds |
| --- | --- |
| `PhysicsShape.swift` | `ColliderSettings`, `ColliderShape`, `ConvexHull`, `ColliderReport`, primitive mass properties |
| `PhysicsHull.swift` | Quickhull and face merging |
| `PhysicsDecompose.swift` | Convex decomposition |
| `PhysicsMassProperties.swift` | Volume, centre of mass and inertia of a closed surface |
| `PhysicsMesh.swift` | `TriangleMesh`, edge flags, per-body face view |
| `PhysicsBoundsTree.swift` | The hierarchy shared by meshes and the broad phase |
| `PhysicsConvex.swift` | Support functions, GJK and EPA |
| `PhysicsClip.swift` | Contact features and face clipping |
| `PhysicsNarrowphase.swift` | Pair dispatch, mesh contact, point reduction |
| `ColliderOutline.swift` | `Game.colliderOutline`, the edges of a built collider for drawing |
| `PhysicsShapeTerrain.swift` | New shapes on terrain |
| `PhysicsSweep.swift` | Conservative advancement along straight travel |
| `PhysicsSweepTurning.swift`, `PhysicsSweptCollider.swift` | Conservative advancement that follows turning; reach; whether a touching pair closes |
| `PhysicsShapeBuild.swift` | Building, caching and validating colliders from meshes |
| `ColliderQueries.swift`, `ColliderShapeQueries.swift` | Ray casts, shape sweeps and overlaps |
| `PhysicsCharacterShape.swift` | The character against new shapes |
| `PhysicsBenchmarkShapes.swift` | The three new benchmark scenes |
| `ColliderCommands.swift` (agent) | `put` collider fields, `colliderReport`, `castRay`, `castShape`, `overlapShape` |
