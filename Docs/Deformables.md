# Deformables

A deformable is an entity whose shape is simulated: a cloth, a rope or a soft body. All three are one layer. Each is a set of particles held together by constraints, stepped inside the 60 Hz tick, colliding with every collider and with terrain, and pushing on the dynamic bodies it touches or is tied to.

| Kind | Made from | Held together by | Operation |
| --- | --- | --- | --- |
| `cloth` | any triangle mesh, open or closed | edges that keep their length, folds that resist bending | `clothBody` |
| `rope` | a path of points | links that keep their length, a resistance to kinking | `rope` |
| `soft` | a closed triangle mesh | the cloth's constraints, the volume it encloses, and a pull back to its rest shape | `softBody` |

The older `cloth` component (a pinned rectangle of fabric), [garments](Garments.md) and hair are separate solvers. They are unchanged and their results are the same as before. Use a deformable when the thing has to be an arbitrary mesh, collide with the whole world, or push back on bodies.

Everything below is in [`Examples/Deformables.jsonl`](../Examples/Deformables.jsonl). Run it with `swift run meridian run Examples/Deformables.jsonl`. The numbers quoted are the ones that script prints.

## Cloth

A cloth is made from the entity's mesh: one particle at each distinct vertex position, one constraint along each edge, and one across each pair of triangles that share an edge. The entity needs a single mesh (a built-in, an OBJ or a `shape`) and no body.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[30,1,30],"color":[0.35,0.36,0.38]}
{"op":"put","name":"ball","mesh":"sphere","body":"kinematic","collider":"sphere","position":[0,0.6,0],"scale":[1.2,1.2,1.2],"color":[0.2,0.3,0.7]}
{"op":"shape","name":"sheet","kind":"plane","radius":1,"height":2,"segments":20}
{"op":"put","name":"cover","mesh":"sheet","position":[0,1.5,0],"color":[0.75,0.12,0.1]}
{"op":"clothBody","name":"cover"}
{"op":"step","ticks":240}
{"id":"cover","op":"deformableReport","name":"cover"}
```

The sheet is 2 m square with 441 particles. After four seconds it has draped over the ball: its highest particle is at 1.21 m, the ball's top plus the cloth's `thickness` of 0.01 m, and its corners hang 0.12 m above the floor. Its area is 4.012 m² against 4 m² at rest and no edge is stretched more than 5%.

Pins hold particles. A pin without `to` keeps its particles at their rest places in the entity's own frame, so a cloth whose entity rides on a parent is dragged along by its pins. A pin with `to` makes them follow another entity, or one of its model's joints with `joint`. `box` pins every particle inside a world box as the cloth lies now, which is easier than counting vertices:

```jsonl
{"op":"put","name":"pole","solid":true,"position":[3,1.5,0],"scale":[0.08,3,0.08],"color":[0.5,0.5,0.5]}
{"op":"shape","name":"banner","kind":"plane","radius":0.75,"height":1,"segments":12}
{"op":"put","name":"flag","mesh":"banner","position":[3.8,2.45,0],"pitch":1.5708,"color":[0.95,0.8,0.15]}
{"op":"clothBody","name":"flag","pins":[{"box":[[2.9,1.9,-0.1],[3.1,3,0.1]],"to":"pole"}]}
{"op":"environment","weather":{"wind":[7,0,2]}}
{"op":"step","ticks":240}
{"id":"flag","op":"deformableReport","name":"flag"}
{"op":"environment","weather":{"wind":[0,0,0]}}
```

The 13 particles along the pole are pinned. In a 7 m/s wind the flag flies: it streams 1.47 m downwind of the pole, its fastest particle moves at 4.6 m/s, and its area stays within 0.1% of 1.5 m². The wind pushes each triangle along its normal by the air moving through it, so a cloth edge-on to the wind feels little and one facing it feels the most. A rope is pushed only by the air that crosses it. With the wind set back to zero the flag falls and hangs along the pole.

## Rope

A rope is made from points, not from a mesh. `rope` creates the entity, places it at the first point, and draws it as a tube. Its ends can be held three ways: `pinStart`/`pinEnd` hold an end where it is, `startTo`/`endTo` make it follow an entity, and adding `startAttach`/`endAttach` ties it to a dynamic body both ways, so the body carries the end and the rope pulls on the body.

```jsonl
{"op":"put","name":"crate","body":"dynamic","mass":5,"position":[-3,3,2],"scale":[0.4,0.4,0.4],"color":[0.6,0.4,0.2]}
{"op":"rope","name":"line","points":[[-5,3,2],[-3,3,2]],"segments":20,"pinStart":true,"endTo":"crate","endAttach":true}
{"op":"put","name":"line","color":[0.85,0.75,0.5]}
{"op":"step","ticks":45}
{"id":"swing","op":"inspect","path":"/entities/crate/position"}
{"id":"line","op":"deformableReport","name":"line"}
{"op":"put","name":"postA","solid":true,"position":[-6,1,-3],"scale":[0.15,2,0.15]}
{"op":"put","name":"postB","solid":true,"position":[-3,1,-3],"scale":[0.15,2,0.15]}
{"id":"cable","op":"rope","name":"cable","points":[[-6,1.9,-3],[-3,1.9,-3]],"length":3.6,"segments":30,"radius":0.03,"startTo":"postA","endTo":"postB"}
{"op":"put","name":"cable","color":[0.1,0.1,0.1]}
```

The 5 kg crate starts level with the pin and swings down on a 2 m line. After 45 ticks it is near the bottom of the swing, moving at 6.3 m/s, and is 2.003 m from the pin. The rope is 2.006 m long: 0.3% over its rest length while carrying three times the crate's weight.

A rope whose `length` is more than its path starts already hanging in a sag between its ends. The cable is 3.6 m strung between posts 3 m apart: it starts with its lowest point at 1.01 m and no link stretched more than 0.1%.

A rope with zero `stretchCompliance` (the default) constrains the distance between held ends as well as each individual link. When the rope bears against a post, the distance follows the supported path. Each holder feels the load along its outgoing rope, and the post takes the reaction. For stretchable rope, the links themselves carry the tension.

## Soft bodies

A soft body is made from a closed mesh: every edge shared by exactly two triangles. Its surface is held like a cloth, the volume it encloses is kept, and the whole shape is drawn back toward its rest shape, turned and moved to fit where the particles are. `stiffness` is how much of the way back it goes each tick: low wobbles, high is firm.

```jsonl
{"op":"put","name":"jelly","mesh":"sphere","position":[4,2.5,-3],"color":[0.3,0.8,0.4]}
{"op":"softBody","name":"jelly"}
{"op":"shape","name":"pad","kind":"roundedBox","radius":0.7,"height":0.8,"thickness":0.15,"segments":8}
{"op":"put","name":"cushion","mesh":"pad","position":[7,0.6,-3],"color":[0.7,0.3,0.6]}
{"id":"pad","op":"softBody","name":"cushion","stiffness":0.1}
{"op":"step","ticks":40}
{"id":"squash","op":"deformableReport","name":"jelly"}
{"op":"put","name":"slab","body":"dynamic","mass":40,"position":[7,1.6,-3],"scale":[1.8,0.2,1.8],"color":[0.4,0.4,0.45]}
{"op":"step","ticks":260}
{"id":"jelly","op":"deformableReport","name":"jelly"}
{"id":"cushion","op":"deformableReport","name":"cushion"}
{"id":"slab","op":"inspect","path":"/entities/slab/position/1"}
{"id":"hung","op":"deformableReport","name":"cable"}
{"id":"settled","op":"deformableReport","name":"cover"}
{"id":"limp","op":"deformableReport","name":"flag"}
```

The jelly is a 2 m ball of 482 particles dropped from 1.5 m. At tick 40 it is in the middle of landing: squashed to 1.82 m tall and bulging to 2.02 m wide, with its volume 0.1% under its 4.122 m³. Five seconds later it is 1.93 m tall, at rest and asleep, and its volume is within 0.02%.

The cushion is a 590 kg rounded box of 56 particles. A 40 kg slab dropped on it lands without being thrown back and lies still at 0.908 m: the cushion's top, the particles' thickness and half the slab. The cushion holds 1.4803 m³ of its 1.4807. By the end of the script the cable has come to rest and is asleep, the cover has slowed below 0.02 m/s (settling to rest), and the flag, let go by the wind four seconds earlier, is still swinging against the pole.

`pressure` above 1 inflates a soft body to that multiple of its rest volume, and `volumeCompliance` above 0 lets the volume give.

### Mass-independent compliance and damping

`stiffness` moves each particle a share of the way back each tick regardless of mass, so a heavier soft body behaves stiffer. Set `shapeCompliance` (m/N, `0...1e6`) instead to replace `stiffness` with mass- and substep-independent XPBD shape matching (`fraction = h² / (h² + alpha · M)`). `wobbleDamping` (`0...100` /s, default `4`), `rollResistance` (`0...2` × weight, default `0.05`) and `slideGrip` (`0...2` × weight, default `0.1`) tune the soft body's internal damping and rolling/sliding resistance where it touches a collider.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[30,1,30]}
{"op":"shape","name":"v2pad","kind":"roundedBox","radius":0.7,"height":0.8,"thickness":0.15,"segments":8}
{"op":"put","name":"lightPad","mesh":"v2pad","position":[-3,0.41,0]}
{"op":"softBody","name":"lightPad","density":40,"stretchCompliance":0.002,"bendCompliance":0.002,"volumeCompliance":0.005,"gravity":0,"shapeCompliance":0.001,"wobbleDamping":12}
{"op":"put","name":"heavyPad","mesh":"v2pad","position":[3,0.41,0]}
{"op":"softBody","name":"heavyPad","density":400,"stretchCompliance":0.002,"bendCompliance":0.002,"volumeCompliance":0.005,"gravity":0,"shapeCompliance":0.001,"wobbleDamping":12}
{"op":"put","name":"slabL","body":"dynamic","mass":40,"position":[-3,0.93,0],"scale":[1.8,0.2,1.8]}
{"op":"put","name":"slabH","body":"dynamic","mass":40,"position":[3,0.93,0],"scale":[1.8,0.2,1.8]}
{"op":"step","ticks":300}
{"id":"v2_light","op":"deformableReport","name":"lightPad"}
{"id":"v2_heavy","op":"deformableReport","name":"heavyPad"}
```

With the same `shapeCompliance` of `0.001` m/N, a 40 kg slab settles to `0.573 m` on the 59 kg pad and `0.573 m` on the 592 kg pad, within 1% across a 10× mass difference (and within 2% between 8 and 16 substeps).

## Collision

A deformable collides with every collider shape (box, sphere, capsule, hull and triangle mesh), with solids, with kinematic bodies along the path they took this tick, with dynamic bodies and with terrain. `friction` is combined with the collider's.

Each particle's path through a substep is swept against each collider, and a particle that touched a face is kept on the side it came from. A cloth moving faster than a plate's thickness in a step therefore does not pass through it, and a cloth resting on a thin plate is not dragged through it.

Contact with a dynamic body goes both ways. The particles and the body exchange normal and friction impulses, including the torque at the point of impact. The rigid solver runs first. For fast impacts, the deformable solve can trim the body's remaining normal travel and follow the changed velocity through the remaining substeps. This lets a light prop stop on the incoming side of a pinned sheet even when it would have cleared the sheet in one tick.

`collisions: false` turns all of it off for one deformable.

### Face-vs-rigid-body collision

For cloth and soft bodies, each substep also runs a deterministic triangle-vs-rigid-body pass (`DeformableFaceContact.swift`) in sorted `(deformableID, rigidID, triIndex)` order after the particle pass. It covers spheres, capsules, oriented boxes (all 8 corners plus interior triangle-edge piercing), cylinders, convex hulls, and compound hulls against both static/kinematic and dynamic rigid bodies. Triangles whose three corners were already resolved against that exact convex collider in the particle pass are skipped to avoid double-counting. Penetrations are distributed across the three vertices by clamped barycentric coordinates using XPBD inverse-mass weighting, with equal-and-opposite normal impulses and end-of-tick Coulomb friction applied to dynamic rigid bodies (waking sleeping bodies on contact). Small rigid objects, such as a `0.2 m` box dropped onto an 8-vertex `1.5 m` soft cube or a `0.2 m` box/sphere dropped onto a coarse 2x2 pinned cloth hammock, therefore rest stably on the open faces without falling through, and thin static pegs catch a falling coarse cloth.

### Contact between particles

Fast convex obstacles are swept against whole triangles and intact links. The solver advances using the distance between convex features, including edges, and evaluates the actual intermediate angle of a turning obstacle. It uses the incoming normal and the furthest travel of the point of contact along that normal. Slow contacts keep the resting projection. Try dropping a small sphere between the vertices of a coarse pinned sheet, or spinning a narrow box under a long rope link. The existing `substeps` control sets the temporal resolution.

A small mesh post can hit the middle of a cloth triangle, a soft body's face or a rope link even when every particle misses. The solver queries the scenery mesh's bounds tree with the swept element in collider axes. It advances the nearest edge and face features using relative motion and projects on the incoming side. It respects one-sided mesh winding. Dense surfaces use a second, refitted bounds tree for nearby obstacles. Candidates are sorted in element order before projection.

For a rope, the two endpoint weights come from the closest point on the **whole link**. The same inverse-mass projection, normal impulse and friction used by surface triangles act on the two ends. Broken links do not collide across the break. Dynamic posts receive both impulse and torque. Mesh scenery follows the rigid solver's static and kinematic restrictions.

On a held span with zero stretch compliance the solver rebuilds a path through nearby supports at the start of each tick. Each holder feels the tangent of its own end. A post carries the difference between the incoming and outgoing tangents. A moving support changes path length, and a dynamic support contributes its mass and inertia. A straight span keeps its original direct solve. The solver reconstructs the path from saved particle positions and colliders, so a replay needs no separate wrapping state.

### Self collision

The solver tests swept vertex/triangle and edge/edge pairs. Two long edges can cross with all four endpoints clear. The same tests run between entities with `collideOthers` enabled, including rope against cloth. The swept boxes include both substep poses. Candidates are sorted by primitive index before projection. A pin has zero inverse mass and a broken rope link contributes no edge. Split cloth uses the rebuilt triangles and edges.

Use `game.deformableContactWork(id)` to inspect the last solved tick. It reports candidate visits, sweeps, hits, `exhaustedSearches` when a broad-phase or candidate limit is reached and `exhaustedSweeps` when advancement runs out of iterations. The counters and spatial trees are transient. Increasing `substeps` shortens paths and usually reduces the number of overlapping primitives in a search.

`selfCollision: true` keeps a deformable out of itself. Each particle of a cloth or soft body is kept its `thickness` from every triangle it is not a corner of, on the side it is on, and each link of a rope from every link it does not join. The distance kept is never more than 0.4 of the spacing between particles, so the mesh's own neighbours are not pushed apart. It is off by default, because a draped cloth rarely needs it and it adds to the cost (see the table below). Turn it on for cloth that folds onto itself or rope that piles up.

### Collision between deformables

`collideOthers: true` enables two-way collision and Coulomb friction with every other deformable that also turns it on. Overlapping opt-in deformables are grouped into connected components in sorted entity-ID order, woken when a moving neighbour enters their padded bounds, and stepped together substep-by-substep at the group's highest substep count. Deformables without `collideOthers` keep stepping independently at zero extra cost.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[30,1,30]}
{"op":"put","name":"pillow","mesh":"sphere","position":[0,0.62,0],"scale":[0.6,0.6,0.6]}
{"op":"softBody","name":"pillow","density":400,"stiffness":0.45,"collideOthers":true}
{"op":"shape","name":"drape","kind":"plane","radius":1.0,"height":2.0,"segments":16}
{"op":"put","name":"blanket","mesh":"drape","position":[0,1.55,0]}
{"op":"clothBody","name":"blanket","collideOthers":true}
{"op":"step","ticks":200}
{"id":"v2_blanket","op":"deformableReport","name":"blanket"}
{"id":"v2_pillow","op":"deformableReport","name":"pillow"}
```

The 2 m cloth rests cleanly over the 1.2 m soft-body sphere: its top sits at `1.196 m`, `0.021 m` above the pillow's top (`1.175 m`), matching the combined `thickness` of both bodies with zero pass-through.

## Plasticity and tearing

**Plasticity** (cloth and soft bodies): set `plasticYield` (`0...2`) to let strain beyond `|L - L0| / L0` turn permanent. Each 60 Hz tick, a fraction `plasticRate` (`0...1`, default `0.25`, substep-normalized) of the excess strain is absorbed into edge rest lengths (and, for soft bodies, the rest shape and volume), clamped within `plasticLimit` (`0...5`, default `0.5`) of the undeformed shape.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[30,1,30]}
{"op":"shape","name":"clay","kind":"roundedBox","radius":0.6,"height":0.9,"thickness":0.16,"segments":8}
{"op":"put","name":"putty","mesh":"clay","position":[0,0.46,0]}
{"op":"softBody","name":"putty","density":200,"stretchCompliance":0.001,"volumeCompliance":0.003,"stiffness":0.45,"plasticYield":0.03,"plasticRate":0.4,"plasticLimit":0.48}
{"op":"put","name":"press","body":"kinematic","position":[0,1.25,0],"scale":[1.6,0.6,1.6]}
{"op":"step","ticks":5}
{"op":"put","name":"press","position":[0,0.95,0]}
{"op":"step","ticks":30}
{"op":"put","name":"press","position":[0,2.5,0]}
{"op":"step","ticks":160}
{"id":"v2_putty","op":"deformableReport","name":"putty"}
```

After the press lifts away, the clay stays permanently flattened at `0.511 m` (down from `0.91 m`) with `maxPlasticStrain` `0.456`, and comes to rest asleep.

**Tearing** (cloth and ropes): set `tearStrain` (`0.01...10`) to break links whose tensile strain `(L - L0) / L0` passes the threshold. A torn rope snaps into separate capped tube runs and drops tethers crossing the break. A torn cloth splits the higher-stress vertex across the plane perpendicular to the stretched edge (conserving mass by rest triangle area, up to the authored particle budget, processed deterministically by descending strain then link index), duplicating only the split render vertices and isolating smooth normals across the rip.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"floor","solid":true,"position":[0,-0.5,0],"scale":[30,1,30]}
{"op":"put","name":"weight","body":"dynamic","mass":30,"position":[0,2.2,0],"scale":[0.5,0.5,0.5]}
{"op":"rope","name":"cord","points":[[0,4.15,0],[0,2.45,0]],"segments":20,"stretchCompliance":0.002,"tearStrain":0.25,"pinStart":true,"endTo":"weight","endAttach":true}
{"op":"shape","name":"screen","kind":"plane","radius":1.2,"height":2.4,"segments":16}
{"op":"put","name":"curtain","mesh":"screen","position":[4,2.0,0],"pitch":1.5707963}
{"op":"clothBody","name":"curtain","stretchCompliance":0.0001,"tearStrain":0.18,"pins":[{"box":[[2.7,3.1,-0.2],[5.3,3.35,0.2]]},{"box":[[2.7,0.65,-0.2],[5.3,0.9,0.2]]},{"box":[[2.7,0.92,-0.2],[2.9,3.08,0.2]]},{"box":[[5.1,0.92,-0.2],[5.3,3.08,0.2]]}]}
{"op":"put","name":"shot","body":"dynamic","collider":"sphere","mass":15,"gravity":0,"position":[4,2.0,1.2],"scale":[0.85,0.85,0.85],"velocity":[0,0,-14]}
{"op":"step","ticks":45}
{"id":"v2_cord","op":"deformableReport","name":"cord"}
{"id":"v2_curtain","op":"deformableReport","name":"curtain"}
```

The overloaded cord snaps (`tornCount` `1`), dropping the 30 kg weight while its pinned top stays at `4.15 m`. The 15 kg sphere punches through the curtain. At tick 45 the tear has split 49 vertices, increasing the particle count from `289` to `338`. Resetting the deformable or stopping a physics preview restores the intact, elastic mesh.

## Settings

Every field is optional. `null` returns a field to its default; a field left out keeps its value.

| Field | Default | Meaning |
| --- | --- | --- |
| `density` | 0.3 kg/m² cloth, 0.1 kg/m rope, 400 kg/m³ soft | Mass, shared among the particles by the area, length or volume each stands for |
| `thickness` | 0.01 m, rope 0.02 m | Distance a particle keeps from a collider. A rope's is its `radius` |
| `stretchCompliance` | 0, soft 0.0001 | Stretch along an edge per newton. 0 does not stretch |
| `bendCompliance` | 0.5 cloth, 0.02 rope, 0.001 soft | Give across a fold. Larger folds more freely |
| `stiffness` | 0.25 | Soft only: share of the way back to the rest shape each tick. Ignored while `shapeCompliance` is set |
| `shapeCompliance` | none | Soft only: XPBD shape compliance in m/N, `0...1e6`. Replaces `stiffness` with mass- and substep-independent shape matching |
| `wobbleDamping` | 4 /s | Soft only: internal wobble lost each second, `0...100` |
| `rollResistance` | 0.05 | Soft only: rolling resistance as a multiple of weight where touching, `0...2` |
| `slideGrip` | 0.1 | Soft only: sliding grip as a multiple of weight where touching, `0...2` |
| `pressure` | 1 | Soft only: volume held, as a multiple of the rest volume |
| `volumeCompliance` | 0 | Soft only: volume change per pascal |
| `damping` | 0.6 cloth, 0.3 otherwise | Share of speed lost to the air each second |
| `friction` | 0.5 | Against colliders and terrain |
| `gravity` | 1 | Multiple of world gravity |
| `windResponse` | 1 | Multiple of the wind's force. 0 also removes air drag |
| `substeps` | 8 | Solver steps per tick, 1...64. Cost is in proportion |
| `collisions` | true | |
| `selfCollision` | false | |
| `collideOthers` | false | Two-way collision and friction with other deformables that also set this |
| `plasticYield` | none | Cloth and soft only: strain threshold for permanent deformation, `0...2` |
| `plasticRate` | 0.25 | Cloth and soft only: fraction of excess strain absorbed per 60 Hz tick, `0...1` |
| `plasticLimit` | 0.5 | Cloth and soft only: maximum cumulative plastic strain, `0...5` |
| `tearStrain` | none | Cloth and rope only: tensile strain `(L - L0) / L0` above which a link tears, `0.01...10` |
| `pins` | none | Up to 64 pins |
| `particleBudget` | 20,000 | Cloth or soft body, 1…100,000 welded particles. Includes tears. Pass null to restore the default. |

`clothBody`, `rope` and `softBody` change an existing deformable when called again: the fields given change and the particles stay where they are. Changing the mesh, the kind, a rope's path, or the entity's place, turn or scale starts the particles again from the rest shape at the entity's place. `"remove":true` makes the entity an ordinary one again.

`deformablePins` replaces the pins without touching anything else, so a cloth can be let go or caught mid-simulation:

```json
{"op":"deformablePins","name":"flag","pins":[]}
{"op":"deformablePins","name":"flag","pins":[{"vertices":[0,12],"to":"crate","attach":true}]}
```

`attach` needs `to` to be a dynamic body or a collider fixed to one. Without `attach` the particles follow the target and do not pull on it.

Workers in a [parallel session](ParallelAuthoring.md) may use `clothBody`, `rope`, `softBody` and `deformablePins`.

## Reading state

`deformableReport` answers with the settings and what the body is doing:

| Field | Meaning |
| --- | --- |
| `particles`, `pinned`, `attached` | Counts |
| `mass` | kg |
| `maxStrain`, `meanStrain` | Stretch of the edges or links, as a fraction of rest length |
| `kineticEnergy`, `peakSpeed` | J, and the fastest particle in m/s |
| `atRest` | True while it is asleep |
| `center`, `low`, `high` | Mean position and world bounds |
| `area`, `restArea` | Cloth and soft, m² |
| `length`, `restLength` | Rope, m |
| `volume`, `restVolume` | Soft, m³ |
| `tornCount` | Torn rope segments or cloth vertex splits (`0` when intact) |
| `maxPlasticStrain`, `meanPlasticStrain` | Largest and mean permanent strain relative to the undeformed rest shape (`0` when elastic) |

`"points":true` adds every particle's world position. A mesh that cannot be a deformable is refused with the reason: a model instead of a single mesh, a soft body whose mesh is open, more particles than its budget allows, a pin on a vertex that does not exist, an `attach` to something that is not a dynamic body.

## In Studio

Select an object with a single mesh and no body. The inspector has a section **Cloth and soft body** (for a rope, **Rope**) with a **Simulate as** menu: plain object, cloth, or soft body. A rope's menu offers rope or plain object. Under it are only the settings the kind takes, each with its unit: density, thickness (a rope's radius), stretch, bend give, and for a soft body firmness, volume held and volume give, then air damping, friction, gravity, wind response, substeps, and switches for **Collide with the world**, **Collide with itself** and **Collide with other deformables**, plus collapsible **Soft-body damping** (mass-independent shape compliance, wobble damping, roll resist, slide grip) and **Plasticity & tearing** sections. A setting left alone shows the engine's default in grey; once set, a small arrow beside it puts it back. A value equal to the default is saved as absent. Each change is one undo step, and quick changes of one field, or a drag of the firmness slider, are one step together.

When the engine would refuse a change, nothing changes and the reason appears under the menu in words: a soft body made from an open mesh, an object that still has a body or is solid (Motion & collision is hidden for a deformable, so set Body to None first), an attachment to something that is not a dynamic body, more than 64 pins. Editing the mesh of a shape a deformable is made from, in the Geometry fields or in mesh edit mode, is refused the same way when the deformable could not follow, for instance when a pinned vertex would go: the message says which object it is and that nothing was changed.

Below the settings the report reads: particles and constraints, how many points are pinned or attached and the mass, the largest and mean stretch, the area, length or volume now and at rest, and whether it is moving, still or asleep. **Test physics** runs the scene from here in the physics preview, deformables included; **Stop the test** puts everything back, rest shape and all. **Reset to rest shape** puts the particles back at the object's place: during the test it acts on the preview only, otherwise it clears the particles a saved scene carried, as one undo step.

**Pins.** **Pick points** turns the viewport into a picker for this object: its particles are drawn as dots, pinned ones as orange squares and attached ones as teal squares, and picked ones are ringed in yellow. Click a point, or drag a box around several; Shift adds and Command toggles. A rope also has **Start** and **End**, which pick its end points. With points picked:

- **Pin in place** holds them where they are, in the object's own frame.
- Choose a **Target**, and a **Joint** when the target is a rigged model, then **Pin to target**: the points follow it without pulling on it.
- **Attach to target** ties them to a dynamic body both ways.
- **Release** lets them go from every pin.

A point is held by one pin at most, so pinning it again moves it to the new pin. The list below shows each pin's target and how many points it holds, with a button to remove it. **Done**, or selecting another object, gives the viewport back its normal clicks.

**Ropes.** **Rope** in the hierarchy's **+** menu makes a rope 2 m wide in front of the camera, held in place at both ends and 25% longer than the gap, so it hangs. Its section adds **Segments**, **Length** (grey when the rope is as long as its path; the arrow pulls it taut) and **Sides**, and the points of its path in world metres, each with a button to add a point after it and one to remove it. While the rope is selected, each point of its path is a ring in the viewport: drag one to move it in the plane facing the camera, as one undo step. A path dragged longer than the rope makes the rope taut. Changing the segments keeps the pins at the same places along it.

**Show thickness in the viewport** is the collider overlay's switch. With it on, a selected cloth or soft body shows a ring of its thickness around its particles, and a rope the outline of its tube along its links, where they are this frame, also while playing. At most 2,000 rings are drawn a frame, an even share of a denser cloth, and 4,096 rope links: a 6,561-point cloth takes about 2 ms a frame in a debug build.

A worked example. Add a **Cylinder**, scale it to 0.08 × 3 × 0.08 and make it a **Solid box** for a pole. Add a **Plane** shape, rotate it 90° about X so it stands upright beside the pole, and choose **Simulate as: Cloth**. **Pick points**, drag a box around the column of points along the pole, choose the pole as **Target** and press **Pin to target**: the report reads the column as pinned. Add a cube, make it a **Dynamic** body and call it crate. Choose **+ › Rope**, drag its end ring to the crate, **Pick points**, press **End**, choose crate as **Target** and press **Attach to target**. Press **Test physics**: the flag falls and hangs from the pole, and the crate swings on the rope. **Stop the test** puts both back.

## Sleeping

A deformable in which nothing has moved faster than 0.02 m/s for 30 ticks goes to sleep: it is not stepped and costs almost nothing. One that is nearly still is slowed toward that (see Limits). It wakes when anything that could touch it changes: a collider near it moves, appears or goes, a pin's target moves, the wind or gravity changes, or one of its own settings does. A deformable that carries the weight of a dynamic body does not sleep, since the body would fall through it.

## Saved fields

A scene with no deformable saves exactly the bytes it did before. Each field is written only when it is used:

| Where | Field | Contents |
| --- | --- | --- |
| entity | `deformable` | `kind` and the settings above that are not at their defaults; `pins` with `vertices`, `to`, `joint`, `attach`, `offsets`; a rope's `rope` with `points`, `segments`, `length`, `sides` |
| scene | `deformableStates` | Per entity: `points` and `velocities` in world space, `calm` and `asleep` while settling or asleep, and optional `stretchRest`, `bendRest`, `restShape`, `tornLinks` and `splits` only when plasticity or tearing has occurred. Absent until the first tick |

Both are validated on load: a state must have one point and one velocity per particle of the mesh as it compiles now, all finite and in the world. The rest shape is not saved; it is rebuilt from the mesh, which gives the same particles in the same order every time.

Two runs of the same scene, a `Game.fork()`, and a save and load all continue with the same bits. A [simulation cache](SimulationCache.md) holds deformables like everything else the scene saves, and a frame between two ticks blends the particle positions linearly.

## How it is solved

Position-based dynamics with compliance (XPBD), in doubles, on one thread. Each tick is cut into `substeps`. A substep moves the particles under gravity, moves pins and kinematic colliders along their paths, then makes one pass in index order over the edge constraints, the bend constraints, a soft body's volume and shape, ties to bodies, collisions and self collision, and takes each particle's velocity from how far it moved. Ropes pass over their links twice, once each way. Nothing is iterated in the order of a dictionary and nothing depends on thread count.

Deformables step after the rigid bodies, at the end of the tick. Colliders are where the rigid step left them, and what a deformable does to a dynamic body arrives as a change of that body's velocity before the next rigid step.

## Performance

Simulation time per 60 Hz tick from `Examples/DeformableBenchmark.jsonl` (the `simulation` mean of `profile` over 120 ticks, 60 for the sleeping cloth), one deformable in an otherwise empty scene, on an Apple M5 Ultra on December 13, 2026. Deformables step on one thread. The empty scene costs 0.001 ms in release.

| Case | Particles | Release | Debug |
| --- | --- | --- | --- |
| 40×40 cloth draping over a sphere onto a floor | 1,681 | 1.17 ms | 50 ms |
| The same cloth with `selfCollision` | 1,681 | 6.1 ms | 197 ms |
| The same cloth asleep | 1,681 | 0.02 ms | 0.8 ms |
| 100-segment rope swinging a 5 kg box | 101 | 0.05 ms | 1.7 ms |
| Soft ball landing on a floor | 926 | 0.71 ms | 36 ms |
| 20×20 cloth draping over a soft-body sphere (`collideOthers`) | 441 + 482 | 2.07 ms | - |
| 16×16 cloth curtain tearing under a projectile | 289 | 0.19 ms | - |

A tick is 16.7 ms. Cost grows in proportion to particles and to `substeps`. Debug builds are 30 to 50 times slower than release for this code, so use a release build for anything but a small deformable.

### Dense meshes and offline simulation

Choose **Particle budget** on cloth or soft bodies in Studio or set it on `clothBody` or `softBody`. When a mesh already exceeds the default, Studio's first conversion sets the budget to the welded count. Increase it further to allow tearing. The engine rejects oversized meshes before building the constraint graph. Existing scenes without this field keep the 20,000 limit and omit the field when resaved.

The [dense fixture](../Examples/DeformableOffline.jsonl) builds a 143×143 quad grid (20,736 particles, 40,898 triangles), four narrow supports, and a three-frame cache. Run it in a temporary project with write access to its Caches folder. The authored sheet uses one substep in live play. The offline bake requests eight, and a 50,000 particle-step budget allows two. The [cache settings](SimulationCache.md) also apply to ropes and soft bodies.

The opt-in test `DeformableDenseTests.testMeasureDenseOfflineBake` runs the same resolution with eight localized obstacles. Set `MERIDIAN_MEASURE_DEFORMABLES=1` for the test run. It measures wall time and cache bytes, records process peak resident memory on macOS, compares candidate visits with exhaustive counts, and checks cache seeking against the same solver stepped directly. Peak resident memory includes the test runner. The budget controls integration work and does not reserve memory or guarantee a target frame time.

## Limits

- **Swept contacts.** Feature sweeps use at most 24 advances between deformables and 48 against rigid surfaces. Each self or body-pair search visits up to a million broad-phase candidates plus its final tree query and collects up to 32,768 constraints. Rigid candidates share a per-substep budget of 4,096 to 131,072 convex parts or scenery triangles. A dense fold, glancing impact or exceptionally fast turn can still miss a constraint when these limits are reached. A link bends only at its particles. Add links for a tighter wrap. Terrain height samples remain particle based.
- **Dynamic coupling.** The collider path is reconstructed from the rigid solver's final pose and motion. A previous rigid impact during the same tick can change that path. Translational correction does not rewind the rigid world's other contacts or re-solve its joints.
- **A light body sinks a few millimetres into what carries it.** It is held by being pushed off the particles a little each tick, so it rests slightly inside their `thickness`: 1 mm for the slab above, 6 mm for a 600 kg slab on a soft cube.
- **Default `stiffness` is mass-dependent.** When `shapeCompliance` is left unset, `stiffness` keeps its legacy ratio-per-tick behaviour for backward compatibility with existing scenes; set `shapeCompliance` when stiffness must be independent of mass and substep count.
- **Wrap resolution.** The load path uses one support per intact link and a common tension along the supported span. Closely spaced guides on a single link need more segments. Stretchable ropes still transmit loads through their compliant links.
- **Ropes stretch a little under a heavy swinging load**: 0.3% in the example, with one link at the body up to 3%.
- **A nearly still deformable is brought to rest.** Once nothing in it moves faster than 0.08 m/s it loses 5% of its speed each tick, so the creep of a draped cloth dies in about a second instead of carrying on for ten. A steady slide slower than that, driven by less than about a hundredth of gravity, is stopped by it too.
- **Tearing and inter-deformable scope.** Cloth and ropes can tear. Cloth and soft bodies can yield plastically. Cloth tearing splits existing vertices, up to 16 per substep within the authored particle budget. Inter-deformable collision runs on one thread between deformables that both set `collideOthers: true`.
- **Sizes.** Cloth and soft bodies default to 20,000 particles and accept up to 100,000. Each deformable takes at most 64 pins, and 2,048 links in a rope.
- **Studio picks points on screen.** A click or box picks every particle that projects there, those hidden behind the surface too. Points are picked on the rest shape, or on a saved scene's particles, never mid-test.

## Files

| File | Holds |
| --- | --- |
| `Deformable.swift` | Settings, pins, saved state |
| `DeformableRig.swift`, `DeformableMesh.swift`, `DeformableRope.swift` | Compiling a mesh or a path into particles and constraints; drawing |
| `DeformableSolver.swift`, `DeformableDistance.swift`, `DeformableSolid.swift` | The step, edge and bend constraints, volume and shape |
| `DeformableContact.swift`, `DeformableFaceContact.swift`, `DeformableSurfaceContact.swift`, `DeformableRigidSweep.swift`, `DeformableStrike.swift` | Rigid collider sweeps, terrain and impulse exchange |
| `DeformableSelf.swift`, `DeformablePairContact.swift`, `DeformableSweep.swift` | Swept feature pairs, weighted separation and contact diagnostics |
| `DeformablePlasticity.swift`, `DeformableTear.swift` | Plastic yielding of rest lengths and shapes; deterministic cloth and rope tearing |
| `DeformableTies.swift`, `DeformableBind.swift` | Attachments, tethers, pins |
| `DeformableAdvance.swift`, `DeformableScene.swift`, `DeformableReport.swift` | Stepping inside the game, sleeping, validation, reports |
| `DeformableLayout.swift` | The vertex-to-particle map, constraint counts and reset an editor uses |
| `MeridianAgent/DeformableCommands.swift`, `DeformableOperations.swift` | The operations |
| `MeridianStudio/DeformablePanel.swift`, `PinFields.swift`, `DeformableRules.swift`, `PinRules.swift`, `RopeRules.swift`, `DeformableEditing.swift` | The inspector section, pins and ropes |
| `MeridianStudio/DeformableInput.swift`, `DeformableOverlay.swift` | Picking, rope points and the thickness overlay in the viewport |
