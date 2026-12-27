# Rigging

After binding a skeleton or importing a skinned character, open [Character controls](CharacterControls.md) to map joints, plant a hand or foot, and switch between IK and FK at the playhead.

A shape modelled in Meridian can be given a skeleton, weights and shape keys, and from then on it is a skinned model like an imported one. Pose clips, pose stacks, constraints, retargeting, sequences, export and the renderers have no separate path for it. Four things make that up:

- **Skeletons** are scene assets (`Game.skeletons`, saved as `skeletons`): named joints with a parent, a rest transform, an optional tail and optional rotation limits.
- **Bindings** (`Game.bindings`, saved as `bindings`) skin one shape recipe to one skeleton. A binding is a model asset under its own name, so an entity draws it with `put.mesh`.
- **Weights** are computed automatically by bone heat or by distance, then edited with the same operations a brush uses.
- **Shape keys** are named offsets of the cage, applied before skinning, with a value an entity sets or a track animates.

Every JSONL block below is run by `RiggingDocTests`, which also checks the numbers quoted here. The first six blocks are [Examples/RiggedArm.jsonl](../Examples/RiggedArm.jsonl) line for line; run it with `swift run meridian run Examples/RiggedArm.jsonl`.

## An arm from a sweep, bound and animated

```jsonl
{"op":"reset","terrain":false,"seed":11}
{"op":"shape","name":"limb","kind":"sweep","segments":12,"spine":[[0,0.0,0],[0,0.1,0],[0,0.2,0],[0,0.3,0],[0,0.4,0],[0,0.5,0],[0,0.6,0],[0,0.7,0],[0,0.8,0],[0,0.9,0],[0,1.0,0],[0,1.1,0],[0,1.2,0],[0,1.3,0],[0,1.4,0],[0,1.5,0],[0,1.6,0],[0,1.68,0],[0,1.76,0],[0,1.82,0],[0,1.85,0]],"radii":[0.105,0.118,0.128,0.132,0.13,0.122,0.11,0.098,0.092,0.098,0.102,0.098,0.09,0.08,0.07,0.064,0.07,0.092,0.09,0.062,0.022],"edits":[{"kind":"subdivide"}]}
{"op":"skeleton","name":"armature","skeleton":{"joints":[{"name":"upperarm"},{"name":"forearm","parent":"upperarm","position":[0,0.8,0]}]}}
{"op":"editSkeleton","skeleton":"armature","action":"add","joint":"hand","parent":"forearm","head":[0,1.6,0],"tail":[0,0.25,0]}
{"op":"bind","name":"arm","shape":"limb","skeleton":"armature","weights":"heat","skinning":"dualQuaternion"}
{"op":"assert","path":"/models/arm/jointNames","equals":["upperarm","forearm","hand"]}
```

`limb` is a sweep with a radius at every spine point: a thick upper arm, a narrower elbow, a forearm and a rounded hand, 1.85 m tall, ending in one `subdivide`. The skeleton starts with two joints given as local rest transforms. `editSkeleton add` places the hand by its head in model space and gives it a 25 cm tail, so the hand weights as a bone and not as a point. `bind` computes bone-heat weights for the 254 cage vertices and stores the binding as model `arm` with joints `upperarm`, `forearm` and `hand`. Its report shows no vertex was hidden from its bone and no shell fell back.

```jsonl
{"op":"weights","binding":"arm","select":{"kind":"nearest","element":"vertex","point":[0,0.8,0.092]}}
{"op":"editWeights","binding":"arm","edits":[{"kind":"smooth","count":1,"amount":0.5,"select":{"kind":"box","element":"vertex","low":[-1,0.65,-1],"high":[1,0.95,1]}},{"kind":"prune","amount":0.01},{"kind":"limit","count":2}]}
```

The ring at the elbow is weighted 0.50 to each side, and the blend falls away over about three rings in each direction. The `editWeights` call is one change of three edits: smooth the elbow once, drop influences under 0.01, and keep at most two joints per vertex. If any edit fails, none is applied, and the error names the edit by index.

```jsonl
{"op":"shapeKey","binding":"arm","action":"set","name":"flex","edits":[{"kind":"transform","select":{"kind":"nearest","element":"vertex","point":[0,0.4,0.13]},"offset":[0,0,0.07],"radius":0.3,"falloff":"smooth"}]}
{"op":"put","name":"Arm","mesh":"arm","position":[0,0,0],"color":[0.85,0.55,0.4],"roughness":0.6}
{"op":"put","name":"Floor","mesh":"cube","position":[0,-0.05,0],"scale":[6,0.1,6],"color":[0.55,0.57,0.6],"roughness":0.9}
{"op":"shapeKey","binding":"arm","action":"value","name":"flex","value":0,"entity":"Arm"}
{"op":"assert","path":"/entities/Arm/shapeKeys/flex","equals":0}
```

`flex` is a shape key made from an edit of the cage: the vertex at the front of the upper arm moves 7 cm forward and its neighbours follow within 30 cm. It moves 52 cage vertices. The entity gets its own value for the key, which is what a track animates.

```jsonl
{"op":"poseClip","name":"Curl","clip":{"model":"arm","duration":60,"loop":false,"joints":[{"joint":"forearm","rotation":[{"keys":[{"tick":0,"value":0,"interpolation":"bezier"},{"tick":60,"value":0}]},{"keys":[{"tick":0,"value":0,"interpolation":"bezier"},{"tick":60,"value":1.5}]},{"keys":[{"tick":0,"value":0,"interpolation":"bezier"},{"tick":60,"value":0}]}]},{"joint":"hand","rotation":[{"keys":[{"tick":0,"value":0,"interpolation":"bezier"},{"tick":60,"value":0}]},{"keys":[{"tick":0,"value":0,"interpolation":"bezier"},{"tick":60,"value":0.6}]},{"keys":[{"tick":0,"value":0,"interpolation":"bezier"},{"tick":60,"value":0}]}]}]}}
{"op":"cutscene","name":"Flex","timeline":{"duration":120,"cameras":[{"tick":0,"position":[3.2,1.5,2.4],"target":"Arm","aimOffset":[0,0.9,0.3],"fovY":0.6}]}}
{"op":"poseStack","entity":"Arm","sequence":"Flex","stack":{"layers":[{"clip":"Curl","blend":"override","inTick":20,"outTick":80,"loop":false}]}}
{"op":"trackKey","tick":20,"value":0,"interpolation":"bezier","sequence":"Flex","target":"entity:Arm","path":"shapeKey.flex"}
{"op":"trackKey","tick":80,"value":1,"sequence":"Flex","target":"entity:Arm","path":"shapeKey.flex"}
```

`Curl` bends the forearm by 1.5 rad and the hand by a further 0.6 rad over one second. The `Flex` strip plays from tick 20 through tick 80, alongside the `shapeKey.flex` ramp. With looping off it shows the last key at 80. Outside that range the clip contributes nothing, so any animation below it is visible. The shape key holds its value independently.

```jsonl
{"id":"bicep0","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":0,"select":{"kind":"nearest","element":"vertex","point":[0,0.4,0.13]},"expect":[0,0.4,0.1249],"tolerance":0.0005}
{"id":"forearm0","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":0,"select":{"kind":"nearest","element":"vertex","point":[0,1.2,0.09]},"expect":[0,1.2,0.0867],"tolerance":0.0005}
{"id":"tip0","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":0,"select":{"kind":"nearest","element":"vertex","point":[0,1.85,0]},"expect":[0.0002,1.85,0],"tolerance":0.0005}
{"id":"bicep50","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":50,"select":{"kind":"nearest","element":"vertex","point":[0,0.4,0.13]},"expect":[0,0.3983,0.1522],"tolerance":0.0005}
{"id":"forearm50","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":50,"select":{"kind":"nearest","element":"vertex","point":[0,1.2,0.09]},"expect":[0,1.0344,0.3355],"tolerance":0.0005}
{"id":"tip50","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":50,"select":{"kind":"nearest","element":"vertex","point":[0,1.85,0]},"expect":[0.0002,1.5097,0.7622],"tolerance":0.0005}
{"id":"bicep80","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":80,"select":{"kind":"nearest","element":"vertex","point":[0,0.4,0.13]},"expect":[0,0.3962,0.18],"tolerance":0.0005}
{"id":"forearm80","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":80,"select":{"kind":"nearest","element":"vertex","point":[0,1.2,0.09]},"expect":[0,0.7437,0.4054],"tolerance":0.0005}
{"id":"tip80","op":"weights","binding":"arm","entity":"Arm","sequence":"Flex","tick":80,"select":{"kind":"nearest","element":"vertex","point":[0,1.85,0]},"expect":[0.0002,0.7304,1.0138],"tolerance":0.0005}
{"op":"render","sequence":"Flex","ticks":80,"width":320,"height":240}
{"op":"assert","path":"/frame/visibleDraws","equals":2}
```

`weights` with an `entity` reports `posed`: where the displayed surface puts each listed cage vertex, in world space, at a tick of a sequence or of the world clock. With `expect` it is an assertion on one vertex. These nine lines check three vertices at ticks 0, 50 and 80:

- The hand tip follows the hand joint rigidly. At tick 80 the hand joint is at (0, 0.857, 0.798) and has turned 2.1 rad, so the tip, 25 cm along it, is at (0, 0.730, 1.014).
- The forearm vertex swings with the forearm to (0, 0.744, 0.405).
- The bicep vertex moves from z = 0.125 to z = 0.180 as the key reaches 1. The cage offset is 7 cm; the subdivided surface moves 5.5 cm.

At rest the vertices are not at their cage positions: the bicep vertex is at z = 0.125, not 0.13, because the surface is the subdivided one.

```jsonl
{"op":"director","action":"play","name":"Flex"}
{"op":"step","ticks":80}
{"id":"live-bicep","op":"weights","binding":"arm","entity":"Arm","select":{"kind":"nearest","element":"vertex","point":[0,0.4,0.13]},"expect":[0,0.3962,0.18],"tolerance":0.0005}
{"id":"live-forearm","op":"weights","binding":"arm","entity":"Arm","select":{"kind":"nearest","element":"vertex","point":[0,1.2,0.09]},"expect":[0,0.7437,0.4054],"tolerance":0.0005}
{"id":"live-tip","op":"weights","binding":"arm","entity":"Arm","select":{"kind":"nearest","element":"vertex","point":[0,1.85,0]},"expect":[0.0002,0.7304,1.0138],"tolerance":0.0005}
```

Playing the sequence and stepping 80 ticks presents the same pose the sequence query reported.

## More operations

```jsonl
{"op":"skeleton","name":"legs","skeleton":{"joints":[{"name":"hips","position":[0,1,0]},{"name":"thigh.L","parent":"hips","position":[0.15,-0.1,0]},{"name":"shin.L","parent":"thigh.L","position":[0,-0.45,0],"tail":[0,-0.45,0],"limit":{"min":[0,-2.4,0],"max":[0,0,0]}}]}}
{"op":"editSkeleton","skeleton":"legs","action":"mirror","joint":"thigh.L"}
{"op":"editSkeleton","skeleton":"legs","action":"insert","joint":"knee.L","above":"shin.L"}
{"op":"editSkeleton","skeleton":"legs","action":"move","joint":"knee.L","head":[0.15,0.5,0.05]}
{"op":"editSkeleton","skeleton":"legs","action":"rename","joint":"knee.L","to":"patella.L"}
{"op":"editSkeleton","skeleton":"legs","action":"remove","joint":"patella.L"}
{"op":"skeleton"}
{"op":"shapeKey","binding":"arm","action":"mirror","name":"flex","axis":"z","as":"extend"}
{"op":"shapeKey","binding":"arm"}
{"op":"shapeEdits","name":"limb","action":"insert","index":0,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.092,0.85,0]},"count":1}]}
{"op":"bind","name":"arm"}
{"op":"exportAnimatedModel","model":"arm","path":"arm.glb"}
```

- `editSkeleton mirror` copies the chain under `thigh.L` across X as `thigh.R` and `shin.R`, limits included. The names swap by the rules pose mirroring uses (`Left`/`Right`, `.L`/`.R`, `_L`/`_R` and the like). Mirroring again replaces the copies.
- `insert` puts `knee.L` between `thigh.L` and `shin.L`, halfway by default. `subdivide` splits a bone at its midpoint (above its primary child, or halfway along a leaf's tail). `move` places its head; children stay where they are in model space unless `childrenFollow` is set. `roll` rotates a joint's rest orientation by `angle` radians about its local `+Y` bone axis. `symmetrize` mirrors every sided chain on the chosen side (`positive` or `negative`) across an `axis` (`x`, `y` or `z`). `rename` rewrites the joint in weights, pose clips (including `rootMotion`), entity and sequence pose stacks (`PoseMask`, `JointTrack`, `PoseConstraint`, `JointLimit`, and `PoseTarget` references), sequence reach tracks, entity `joint` attachments and ragdolls atomically; pass `rewriteReferences: false` to refuse when any entity, sequence or ragdoll still names the joint. `remove` gives the joint's children and weights to its parent.
- `shapeKey mirror` reflects `flex` across Z as `extend`, the same swelling on the back of the arm. Every moved vertex found its counterpart.
- The loop cut inserted before the trailing `subdivide` changes the cage from 254 to 266 vertices. The binding is transferred, not dropped: `bind` with only a name returns it with `vertices` 266 and both keys.
- `exportAnimatedModel` writes the bound shape as a GLB with its skin, the `Curl` clip and both keys as named morph targets.

`skeleton` with `fromModel` copies the rest hierarchy of an imported skinned model, so a modelled shape can be bound to an existing rig and play its clips:

```json
{"op":"skeleton","name":"courierRig","fromModel":"courier"}
```

## How a bound shape is represented

A binding names a shape recipe and a skeleton and holds weights and keys for the shape's **cage**. Building it produces three things: the cage, the surface that is skinned, and a binary glTF in memory with one skinned mesh node, a node per joint, and the keys as morph targets. The engine loads those bytes through its own glTF importer. A bound shape is therefore a `Model` with a rig, and nothing downstream has a second code path for it. Exporters repack the same bytes.

The binding saves only the recipe name, the skeleton name, the cage vertex count, per-joint weight lists and keys. The model is rebuilt on load. A scene without skeletons or bindings saves exactly as it did before they existed.

## Where skinning sits in the stack

The cage is the shape's polygon mesh after its whole edit stack, less any `subdivide` entries at the end. Weights and key offsets index cage vertices. The trailing subdivision levels then run, and they carry weights and offsets with them: Catmull-Clark is linear in position and reads only topology and creases, so the same rules interpolate per-vertex values exactly as they interpolate the surface. The subdivided surface is what gets skinned.

So the order is: recipe, stack edits, **cage** (weights and keys live here), trailing subdivision, shape keys, skinning.

Editing the recipe or its stack rebuilds every binding of the shape:

| edit | what happens to weights and keys |
| --- | --- |
| Moves vertices without changing topology (`transform`, `deform`, `displace`, a recipe dimension that keeps counts) | Kept, by vertex index. |
| Adds or changes trailing `subdivide` levels | Kept. The cage does not change. |
| Changes cage topology (`loopCut`, `bevel`, `extrude`, `inset`, `decimate`, a boolean, a different segment count) | Interpolated. Each new vertex takes the weights and key offsets of the closest point on the old cage, blended across that triangle. Geometry far from the old surface, such as a boolean operand, inherits from the nearest old point. |
| A scene file whose stored vertex count does not match its cage | Refused on load, with the binding named. Weights are never dropped silently. |

A shape with a binding cannot be removed, and renaming it renames it in its bindings.

Each cage vertex keeps at most four joints, with positive weights that sum to one. A vertex with no weight follows the skeleton's first joint.

## Skeletons

| joint field | meaning |
| --- | --- |
| `name` | unique in the skeleton |
| `parent` | parent joint; omit for a root. Any number of roots. |
| `position`, `rotation`, `scale` | rest transform relative to the parent, or to model space for a root. Defaults: zero, identity, one. |
| `tail` | display tip in the joint's own axes. A leaf joint with a tail weights as a bone of that length. |
| `limit` | `min` and `max` as `[yaw, pitch, roll]` from rest, in radians |

Joints are stored parents first and otherwise in authored order; that order is the joint index of every skin bound to the skeleton. Validation rejects duplicate and empty names, unknown parents, cycles, more than 1024 joints, non-finite values, a rotation that is not unit length, a scale outside 1e-6…1e6 and a limit whose minimum exceeds its maximum.

Editing a skeleton rebuilds its bindings with the new rest pose. The surface stays where it is and follows the moved joints from then on. If a clip, entity or sequence would no longer fit, the edit is refused and nothing changes. A skeleton in use cannot be removed.

A joint's `limit` applies whenever a chain or limit constraint runs on the actor and does not list its own limit for that joint. A clip or a key can still pose the joint past it.

## Automatic weights

`bind` takes `weights`:

- `heat` (default) is bone heat (Baran and Popović 2007). Each vertex is heated by its nearest bone with strength 1/d² when the straight line to that bone stays inside the surface, and the heat diffuses over the cage. Weights follow the surface, so a limb does not pull on the one beside it.
- `distance` weights by the inverse fourth power of the distance to each bone and then smooths over the cage (`smoothing` passes, default 2). It is fast, and it bleeds across gaps narrower than a limb.

A joint's bone runs from its head to each child's head; a leaf reaches to its tail or is a point. `joints` restricts which joints may take weight. Both methods are deterministic: the same scene gives the same weights bit for bit.

The report says how far to trust the result: `hidden` counts vertices whose nearest bone was behind the surface (they took weights from neighbours), `fallback` counts vertices of shells in which nothing saw a bone, and `capped` counts vertices that had more than four influences.

### Measured quality

A tube 2 m long and 0.2 m in radius, 17 rings of 12, elbow in the middle (`SkinAutoWeightTests`):

| weights | skinning | volume lost, elbow at 90° | thinnest elbow ring | elbow ring, forearm twisted 90° | twisted 178° |
| --- | --- | --- | --- | --- | --- |
| distance | linear | 7.7% | 0.71 of rest | 0.71 | 0.02 |
| distance | dual quaternion | 0.5% | 1.00 | 1.00 | 1.00 |
| heat | linear | 8.3% | 0.71 | 0.71 | 0.02 |
| heat | dual quaternion | 0.6% | 1.00 | 1.00 | 1.00 |

On one limb the two methods are close. The skinning mode matters more: linear blending shrinks an evenly weighted ring by cos(twist / 2), which is the candy-wrapper collapse, and dual quaternion skinning does not. A pose with joint scale falls back to linear.

Trousers of 80 cage vertices with legs 0.2 m apart:

| weights | most weight a right-leg vertex takes from the left leg | right leg drift when the left thigh swings 0.8 rad |
| --- | --- | --- |
| distance | 0.127, also below the knee | 9.4 cm |
| heat | 0.047 at the crotch, 0.011 below the knee | 0.9 cm |

Heat is the default for this reason. It still shares a few percent across the crotch on a mesh this coarse, because the surface really does connect the legs there.

Neither method knows anatomy. The inside of a sharp bend still creases, and a shoulder still needs paint or a corrective shape key.

## Editing weights

`editWeights` applies `weightEdit` entries in order as one change. Every kind leaves the vertices it touched normalised with at most four influences.

| kind | fields | effect |
| --- | --- | --- |
| `set` | `joint`, `amount` | the joint's weight becomes `amount`; the other joints share what is left in proportion |
| `add`, `subtract` | `joint`, `amount` | raises or lowers the joint's weight |
| `smooth` | `amount` (default 0.5), `count` passes, optional `joint` | moves each vertex toward the mean of its neighbours |
| `normalize` | | rescales to sum to one |
| `mirror` | `axis` (default x), `side` `positive` or `negative` | copies one side to the other with left and right joints swapped; reports vertices with no counterpart |
| `prune` | `amount` threshold (default 0.01), optional `joint` | drops small influences |
| `limit` | `count` (default 4) | keeps the strongest influences |

`select` is a `PolySelector` on the rest cage. `point` and `radius` make the edit a brush whose strength falls from one at the point to zero at the radius by `falloff` (`smooth`, `linear`, `sharp`, `root` or `constant`). A `radius` without a point feathers the edit around the selection. Pass `autoNormalize: false` to update a joint without rebalancing the remaining joints on touched vertices (default `true`).

`weights` reads them back: per-joint totals, and for each selected cage vertex its rest position, joints and weights, up to `limit` vertices.

## Shape keys

A key lists cage vertices and one offset each, measured from the base cage. The displayed cage is the base plus each key's offsets times its value. Keys apply before skinning.

| field | meaning |
| --- | --- |
| `value` | resting value, default 0 |
| `minimum`, `maximum` | slider range, default 0…1, anywhere within ±10 |
| `relativeTo` | another key to measure from: at value 1 this key adds its own offsets less that key's |

`shapeKey` actions:

| action | fields | effect |
| --- | --- | --- |
| `list` | | keys with vertex count, range and reach (the largest offset) |
| `set` | `edits`, or `from`, or `vertices` and `offsets`; `value`, `minimum`, `maximum`, `relativeTo` | creates or updates a key. `edits` are stack edits applied to the cage that move vertices without changing topology. `from` is another shape whose cage has the same topology. Without a source, only the named fields change. |
| `value` | `value`, optional `entity` | sets the resting value, or one entity's value. `null` with an entity returns it to the resting value. |
| `duplicate` | `as` | copies the key (offsets, resting value, `relativeTo` and slider range) under a new unique name |
| `rename`, `move`, `remove` | `to`, `index` | rename follows into relative keys, entity values and tracks. Exporters write targets in list order. A key an entity sets, a track animates or another key measures from cannot be removed. |
| `mirror` | `axis`, `as` | reflects the key, as a new key or in place. `as` defaults to the left/right swapped name when the key has one. |

An entity's values are saved as `shapeKeys` on the entity. A property track animates one with the path `shapeKey.<name>` (list them with `animatable`); the entity must carry a value for the key first. A pose clip animates one with a `morphs` curve of the same name. When both drive a key, the entity's track wins. Tracks may run a key to ±10 whatever its slider range.

Shape keys export as glTF morph targets with `targetNames`, and as USD blend shapes. Imported glTF morph targets with names are shape keys too: an entity drawing an imported model sets them the same way.

## Saved fields

| where | field | absent when |
| --- | --- | --- |
| scene | `skeletons`: name → `{joints}` | no skeleton exists |
| scene | `bindings`: name → `{shape, skeleton, vertices, weights, keys?, skinning?}` | no binding exists |
| entity | `shapeKeys`: key name → value | the entity sets no key |

All three save, load, fork and replay identically, and maps are written in sorted order.

## Studio

A bound object's inspector has a **Rig** panel: the binding's shape and skeleton, **Edit skeleton**, **Paint weights**, an **Automatic** menu (Bone heat or Distance) and the skinning mode. Below it, **Shape keys** lists each key with a slider, a number field, a **Solo / Pin** preview button and a key diamond. With a sequence open, a slider whose key is animated, or any slider while auto-key is on, keys `shapeKey.<name>` at the playhead through the same path as every other keyed property. Otherwise it sets the entity's stored value. The diamond adds or removes a key at the playhead. Double-click a key name (or choose **Rename…** in the context menu) to rename it across relative keys, entity values and tracks. The context menu also solos, resets, duplicates, mirrors across **X**, **Y** or **Z**, reorders and removes keys. **New from cage** opens a temporary copy of the binding's cage in mesh-edit mode with a **Save shape key** banner (and **New key from cage** also appears in mesh edit whenever the active mesh matches a binding's cage topology), while **Add from shape** makes a key from another shape with the same cage. Every shape-key edit goes through `edit { }` and supports undo/redo.

**Edit skeleton** (from the **Rig** panel or the stage bar; mutually exclusive with Pose, Weight paint, Mesh edit, Sculpt, Paint, Groom and Curve edit modes) draws the rest-pose skeleton as octahedral bones with joint spheres, dashed parent links, an optional local-axis triad on the active bone showing roll, and optional joint name labels. Click to select (Shift to multi-select, drag to box-select), drag a joint or press `G` to move (with `X`/`Y`/`Z` axis lock, `Shift+X/Y/Z` plane lock and typed numeric entry), `E` to extrude a child bone, `Ctrl+R` to roll, `P` / `Option+P` to parent / unparent, `X` / `Delete` to delete, `F` to frame and `Esc` to clear or exit. The right-hand **Edit skeleton** panel exposes buttons for **Extrude / Add root**, **Subdivide**, **Parent**, **Unparent**, **Symmetrize**, **Delete**, head/tail coordinates, roll angle, inline rename (rewriting pose stacks and attachments), **X-Mirror**, **Children follow**, **Show axes**, **Show names** and **In front**; double-click a row in the **Skeleton** outliner to rename it inline.

**Paint weights** uses `WeightPaintSession` (cached `SurfaceTree` and lazy CSR adjacency) and streams only touched 256-vertex `VertexTint.weight` pages onto a `LiveMesh` over the posed cage — blue at 0 through green to red at 1 — with the skeleton drawn on top. The bound model asset is rebuilt and committed once when the stroke finishes, producing the exact same binding bytes as `Game.editWeights` in one undo step. On a 25,728-triangle (12,866-vertex) cage in a release build (`WeightPaintSessionTests.testDenseMeshDabLatencyBenchmark`), median mirrored-dab time drops from **12.695 ms** (rebuilding via `Game.editWeights` per dab) to **0.0341 ms** (**372.5×** faster), with a single **12.422 ms** commit on stroke end. Dragging paints; Option-drag still moves the camera. The brush has Add, Subtract, Replace, Smooth and Select modes, a radius in metres, a strength, a falloff, **Mirror** toggles (**Off / X / Y / Z**, sharing `WeightEdit.brushDab` and `BrushSymmetry` and displaying symmetry planes) and **Auto-normalize** (default on). Dabs are spaced a quarter radius apart along the path, so a stroke depends on where it went and not on how fast the pointer moved.

In Select mode a click picks a vertex and Shift adds or removes one. Picked vertices show their weights as numbers that can be typed, and they scope the clean-up buttons: Normalize, Smooth, Prune and Mirror (along the active mirror axis, defaulting to X).

The brush, the number fields and the buttons all share the engine's `WeightEdit` and `WeightPaintSession` rules with `Game.editWeights`.

## Limits

- A joint `limit` is enforced only while a constraint runs on the actor.
- With a sequence open, the weight-paint heatmap streams live onto the staged copy of the scene during a stroke, and repainted weights deform the posed surface once the stroke ends and rebuilds the bound model.
