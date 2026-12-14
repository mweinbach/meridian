# Models generated from a recipe

Three operations build dense models from a short description, with no modelling by hand:

| Operation | What it makes |
| --- | --- |
| `generateForm` | A solid described as a tree of shapes, combinations and modifiers, meshed at any resolution up to 8,388,608 triangles. |
| `sweepMesh` | A profile carried along a path, or a loft through several profiles: pipes, rails, cables, trim, horns. |
| `scatter` | Seeded copies of registered models over a surface or through a box, as scene entities or one merged model. |

`formNodes` returns the reference for every recipe node, so a script can read the fields instead of this page.

The same request gives the same vertices and triangles, in the same order, on every run and for any number of threads. Every mesh is closed, wound outward and manifold, so `decimateMesh`, `unwrapMesh`, `booleanMesh`, `repairMesh`, refinement and colliders accept it as it is. Lengths are metres, angles radians, Y is up.

The results are ordinary registered models: they are written as `.glb` under `@models`, appear in `inspect.meshNames` and in Studio's mesh pickers, and go into a scene with `put`.

## Try the examples

[Examples/Models](../Examples/Models) holds eight scripts. Each generates a model, lights it and renders two stills, one of them path traced. Run one against an empty folder so nothing lands in the repository:

```sh
swift build -c release --product meridian
ws="$(mktemp -d)"
.build/release/meridian run Examples/Models/Gear.jsonl --workspace "$ws"
open "$ws/Gear.png" "$ws/Gear-close.png"
```

Use a fresh folder for each run of a script you have edited: a generated file that differs from the one already there is refused unless the request says `"overwrite": true`.

| Script | What it builds | Triangles | Stills |
| --- | --- | --- | --- |
| `Boulder.jsonl` | Granite boulder: blended ellipsoids, ridged and fine noise, cut flat at the ground | 356,412 | `Boulder.png`, `Boulder-low.png` |
| `Tree.jsonl` | Stylised tree: tapered tube trunk, five roots, four branches, a cellular-noise canopy in a second material | 539,668 | `Tree.png`, `Tree-side.png` |
| `Bust.jsonl` | Creature bust: blended head, snout, horns and shoulders, carved mouth and nostrils, glossy eyes | 620,568 | `Bust.png`, `Bust-profile.png` |
| `Mug.jsonl` | Hollow revolved mug with a rounded rim and a blended handle | 449,772 | `Mug.png`, `Mug-above.png` |
| `Gear.jsonl` | 22-tooth gear: extruded outline, hub, bore with keyway, six lightening holes | 822,352 | `Gear.png`, `Gear-close.png` |
| `Crate.jsonl` | Sci-fi crate: body and lid, corner guards, latches, vents, grab handles, four materials | 817,180 | `Crate.png`, `Crate-end.png` |
| `PipeRun.jsonl` | Swept pipe with elbows, a lofted reducer, swept stands and five meshed bolt flanges | 224,592 per flange; sweeps 28 to 2,316 | `PipeRun.png`, `PipeRun-joint.png` |
| `RockField.jsonl` | Displaced ground, 160 scattered rock entities and 1,338 pebbles merged into one model | ground 451,012; pebbles 567,312 | `RockField.png`, `RockField-low.png` |

Each script takes about a second on an M5 Ultra, renders included.

## generateForm

A form is a tree. Leaves are solids. A combination or modifier has `children`. A modifier given several children works on their union.

```json
{"op":"generateForm","name":"Bracket","detail":0.004,"form":
  {"kind":"subtract","blend":0.004,"children":[
    {"kind":"union","blend":0.03,"children":[
      {"kind":"box","size":[0.4,0.08,0.3],"part":"plate","color":[0.6,0.1,0.1]},
      {"kind":"cylinder","radius":0.07,"height":0.3,"position":[0,0.15,0],"part":"post","metallic":1,"roughness":0.3}]},
    {"kind":"cylinder","radius":0.03,"height":1}]}}
```

### Request fields

| Field | Meaning | Default |
| --- | --- | --- |
| `name` | Model key for `put.mesh`. Required. | |
| `form` | The root node. Required. | |
| `detail` | Cell size in metres: the smallest feature the mesh can hold. | chosen from the budget |
| `resolution` | Cells across the longest side, 4...16384, instead of `detail`. | |
| `triangleBudget` | Most triangles, 1...8,388,608. Alone, the mesh is made as fine as this allows. With `detail` or `resolution`, exceeding it is an error. | 100,000 |
| `lower`, `upper` | Corners of a box to cut the form to. Required when the form has no end, such as a `plane`. | the form's own bounds |
| `sharpAngle` | Faces meeting at more than this many degrees shade as a hard edge, 0...180. | 40 |
| `seed` | Whole number mixed into every `displace` seed. | 0 |
| `minimumShell` | Leave out separate pieces with fewer triangles than this. The largest piece always stays. | 0, keep all |
| `unwrap` | Give each part a texture layout with the defaults of `unwrapMesh`. | false |
| `threads` | Worker threads, 1...64. The result does not depend on it. | every core |
| `previewOnly` | Report the cost without building, writing or registering. | false |
| `path`, `overwrite` | Output `.glb`, and whether a differing file may be replaced. | `@models/<name>.glb`, false |

The reply gives `detail`, `cells`, `triangles`, `vertices`, `meshBytes`, `fileBytes`, `surfaceCells`, the bounds `lower` and `upper`, `shells`, `droppedShells`, and one entry in `parts` for each material slot. With `previewOnly`, `exact` says whether `triangles` was counted or predicted from a coarser pass.

### Fields every node takes

| Field | Meaning | Default |
| --- | --- | --- |
| `kind` | What the node is. Required. | |
| `position` | Where the finished node sits in its parent, `[x,y,z]`. | `[0,0,0]` |
| `roll`, `pitch`, `yaw` | Turns about +Z, +X and −Y, applied in that order. | 0 |
| `scale` | One number or `[x,y,z]`, 0.001...1000. | 1 |
| `part` | Name of the material slot for this node's surface, 1...64 characters. Nodes with the same name share a slot; at most 64 slots. | none |
| `color` | Base colour of the slot, linear `[r,g,b]` in 0...1. A colour without a `part` makes a slot of its own. | `[0.8,0.8,0.8]` |
| `metallic`, `roughness` | 0...1 each. | 0 and 0.7 |

Every solid is centred on its own origin. A node's `part` covers its children unless a child names its own. Unknown or misplaced fields are refused with the list the node does take.

### Solids

| Kind | Fields and defaults |
| --- | --- |
| `sphere` | `radius` 0.5 |
| `ellipsoid` | `radii` `[x,y,z]`, required; the longest at most 64 times the shortest |
| `box` | `size` one number or `[x,y,z]`, 1; `round` edge radius, 0 |
| `wedge` | `size` of the box it is cut from, 1. Full height at −X falling to nothing at +X |
| `capsule` | `from` `[0,-0.25,0]`, `to` `[0,0.25,0]`, `radius` 0.25, `radius2` at `to`, same as `radius` |
| `cylinder` | `radius` 0.5, `height` 1 along Y, or `from` and `to`; `round` rim radius, 0 |
| `cone` | `radius` 0.5 at the bottom, `radius2` 0 at the top, `height` 1, or `from` and `to`; `round` 0 |
| `torus` | `radius` 0.5 to the middle of the tube, `tubeRadius` 0.1. Lies flat in XZ |
| `plane` | `normal` `[0,1,0]` pointing out of the solid, `offset` 0 along it. Needs `lower` and `upper` on the request |
| `prism` | `sides` 3...64, 6; `radius` 0.5 centre to corner; `height` 1; `round` 0 |
| `tube` | `points` 2...1024 positions, required; `radius` 0.1 or one of `radii` per point; `blend` 0 at the joints |
| `revolve` | `profile` 3...1024 `[radius, y]` points in one closed loop, spun about Y. Include the inside wall to make it hollow |
| `extrude` | `outline` 3...1024 `[x, z]` points in one closed loop; `height` 1, centred on y = 0 |

A `plane` is solid on the side its normal points away from. `{"kind":"plane"}` is the ground below y = 0. To keep only what is above the ground, intersect with `{"kind":"plane","normal":[0,-1,0],"offset":0}`.

### Combinations

| Kind | Result | Fields |
| --- | --- | --- |
| `union` | All children together | `blend` 0 |
| `intersect` | Only what every child has in common | `blend` 0 |
| `subtract` | The first child with every other child cut out | `blend` 0 |

`blend` is a radius in metres. At 0 the seam is a sharp edge; above 0 the children melt together over that distance.

### Modifiers

| Kind | What it does | Fields and defaults |
| --- | --- | --- |
| `round` | Grows the solid, rounding every outward edge | `radius` 0.05 |
| `shell` | Hollows the solid, keeping a wall | `thickness` 0.05 |
| `elongate` | Inserts a straight section through the middle | `size` `[0,1,0]` |
| `twist` | Turns the solid about an axis, from none at its low end | `angle` 1.5708, ±100; `axis` y |
| `bend` | Curls a solid that runs along one axis into an arc | `angle` 1.5708, ±6; `axis` y; `toward` x |
| `taper` | Scales the cross-section along an axis | `start` 1, `end` 0.5, each 0.01...100; `axis` y |
| `mirror` | Adds the reflection across an axis | `axis` x; `blend` 0 |
| `repeat` | Copies in a line or a grid | `count` one number or `[x,y,z]`, each 1...4096, required; `spacing` `[1,0,0]`; `centered` false; `blend` 0 |
| `radial` | Copies turned about an axis | `count` 2...4096, 6; `axis` y; `angle` 6.2832; `blend` 0 |
| `displace` | Pushes the surface in and out | see below |

`displace` reads seeded 3D noise, or a registered height map:

| Field | Meaning | Default |
| --- | --- | --- |
| `amplitude` | Greatest offset in metres; negative inverts | 0.05 |
| `noise` | `fbm` (rolling), `ridged` (sharp crests) or `cellular` (pebbled) | `fbm` |
| `frequency` | Features per metre, 0.0001...10000 | 1 |
| `octaves` | Layers of finer detail, 1...8 | 4 |
| `lacunarity` | How much finer each layer is, 1...4 | 2 |
| `gain` | How much weaker each layer is, 0.01...1 | 0.5 |
| `seed` | Whole number | 1 |
| `map` | Texture key to displace by instead of noise, such as `Granite/height` | none |
| `channel` | `red`, `green`, `blue` or `alpha` | `red` |
| `projection` | `planar`, `cylindrical` or `spherical` | `planar` |
| `axis` | The axis the projection looks along or wraps round | y |
| `size` | `[u, v]` metres one repeat of the map covers | `[1,1]` |
| `midpoint` | Map value that leaves the surface in place, 0...1 | 0.5 |

Any registered texture works as a `map`; nothing here depends on how it was made.

### Materials and texture coordinates

Each `part` becomes one primitive of the model with its own material, named `<name> 1`, `<name> 2` and so on in the order the report lists them. Colour is carried by these slots, not by vertex colours. Texture coordinates are zero unless the request says `"unwrap": true`; without it, use box mapping on `put.uv` or run `unwrapMesh` later.

## Resolution and budgets

`detail` is the cell size. Halving it gives four times the triangles. A feature thinner than a cell is lost, and two surfaces closer together than a cell cannot be told apart.

Give one of three things:

- **Only `triangleBudget`.** The detail is chosen so the mesh comes in under the budget, usually by 7 to 13 percent. This is the simplest way to ask for "about a million triangles".
- **`detail`.** Use it when a size matters, such as a 0.5 mm chamfer. Give a `triangleBudget` too if 8,388,608 is more than you want to risk.
- **`resolution`.** Cells across the longest side, for a quick fixed grid.

Check the cost first with `"previewOnly": true`. It returns the detail, cell counts and triangle count without building or writing anything.

Measured with the release build on an M5 Ultra with 36 cores. Each time is one whole `meridian run`: starting the process, meshing, and writing the GLB.

| Model | Budget asked | Triangles | Detail | Time | Peak memory | File |
| --- | --- | --- | --- | --- | --- | --- |
| Boulder, noise all over | 100,000 | 89,560 | 17.5 mm | 0.20 s | 55 MB | 2.8 MB |
| Boulder | 1,000,000 | 887,492 | 5.6 mm | 0.61 s | 210 MB | 25 MB |
| Boulder | 8,388,608 | 7,312,560 | 1.9 mm | 5.7 s | 1.6 GB | 206 MB |
| Gear, hard edges | 100,000 | 89,988 | 1.44 mm | 0.12 s | 49 MB | 2.7 MB |
| Gear | 1,000,000 | 920,088 | 0.45 mm | 0.30 s | 252 MB | 26 MB |
| Gear | 8,388,608 | 7,782,128 | 0.155 mm | 2.0 s | 1.9 GB | 219 MB |

On one thread the 1 M boulder takes 11.6 s and the 1 M gear 3.4 s. Noise costs more than plain solids because every sample evaluates every octave; fewer octaves or a lower `frequency` on the coarse layer is the first thing to try.

Work grows with the surface, not the volume: only the 16-cell blocks the surface passes through are sampled. A thin shell in a large box costs about what its area suggests.

Guidance for choosing a budget:

| Use | Triangles |
| --- | --- |
| Scattered props and far level-of-detail | 500 to 30,000 |
| A prop seen at arm's length | 100,000 to 500,000 |
| A hero object or a film close-up | 1,000,000 to 8,000,000 |

Build the fine model once and make the lighter ones from it with `decimateMesh`.

## sweepMesh

```json
{"op":"sweepMesh","name":"Rail","profile":{"size":[0.05,0.03],"round":0.008},
 "spine":[[0,0.9,0],[1.5,0.9,0],[2.5,1.4,0],[4,1.4,0]],"smooth":6}
```

| Field | Meaning | Default |
| --- | --- | --- |
| `name` | Model key. Required. | |
| `spine` | The path: 2...4096 points. End on the first point again for a closed loop. Required. | |
| `profile` | The cross-section, seen looking back along the path with x to the side and y up. | |
| `profiles` | Instead of `profile`: 2...64 profiles to loft through. All need the same number of corners in the same order. | |
| `at` | Where each profile sits along the path, rising from 0 to 1. | evenly spread |
| `smooth` | Extra rings on a curve through each span, 0...64. | 0, straight spans |
| `scales` | Size of the profile at each spine point, or two values for start and end, 0.0001...10000. | 1 |
| `twist` | Turn of the profile about the path from start to end. | 0 |
| `up` | The way the profile's y axis leans at the start. | world up, or −Z on a vertical start |
| `caps` | Close the two ends of an open path. | true |
| `sharpAngle` | Corners sharper than this many degrees shade as hard edges. | 40 |
| `color`, `metallic`, `roughness` | The one material. | `[0.8,0.8,0.8]`, 0, 0.7 |
| `previewOnly`, `path`, `overwrite` | As for `generateForm`. | |

A profile is one of:

- a list of `[x,y]` corners in order, 3...1024 of them, not crossing itself;
- `{"sides": 24, "radius": 0.1}` for a regular polygon, with `radii: [rx, ry]` for an ellipse and `angle` to turn it;
- `{"size": [w, h], "round": r}` for a rectangle with rounded corners.

How the mesh is made:

- The profile is carried without spinning about the path, so a bend does not twist it.
- Corners of the spine are mitred: the section is stretched across the bend so the pipe keeps its width on both sides.
- Hard corners in the profile or the path get split vertices and shade as creases.
- Texture coordinates run round the profile by distance and along the path by distance.
- A closed spine joins end to start with no seam in the surface. It takes whole turns of `twist` only, and the same scale at both ends.

A sweep costs two triangles for each profile corner on each ring. The pipe in `PipeRun.jsonl` has 40 corners and 2,316 triangles.

Limits: at most 8,192 rings after smoothing. A spine that turns back on itself by more than 150 degrees is refused; add points to round the corner. `smooth` lays a curve through the spine points, which swings wide of a sharp corner: 7 cm past a right angle between 1 m spans in the tests. For an exact elbow, put the arc's points in the spine as `PipeRun.jsonl` does.

## scatter

```json
{"op":"scatter","name":"Rock","sources":["Rock A","Rock B"],"surface":"Land","count":160,"seed":21,
 "slope":[0,24],"spacing":0.7,"scale":[0.25,1.0],"tilt":0.35,"align":0.7,"offset":-0.05}
```

| Field | Meaning | Default |
| --- | --- | --- |
| `name` | Prefix of the entities made, or the key of the merged model. Required. | |
| `sources` | 1...64 model or mesh keys; each copy picks one at random. Required. | |
| `surface` | An entity, used where it stands in the scene, or a model or mesh key at the origin. | fill the box instead |
| `count` | How many to place, 1...65536. | |
| `density` | Instead of `count`: copies per square metre of surface, or per cubic metre of the box. | |
| `seed` | Whole number that picks the arrangement. | 0 |
| `lower`, `upper` | The box to fill, or with a surface the region to keep. | |
| `slope` | `[least, greatest]` degrees from level. | any |
| `height` | `[least, greatest]` world height. | any |
| `mask`, `maskChannel` | Texture read at the surface's texture coordinates: the chance of keeping a place. Channel `r`, `g`, `b` or `a`. | none, `r` |
| `spacing` | Least distance between any two copies. | none |
| `yaw` | `[least, greatest]` turn about the copy's own up axis. | `[0, 6.2831853]` |
| `tilt` | Greatest random lean, 0...π. | 0 |
| `scale` | `[least, greatest]` size. | `[1,1]` |
| `align` | 0 stands every copy upright, 1 along the surface normal. | 1 |
| `offset` | Lift along the copy's up axis; negative sinks it in. | 0 |
| `as` | `instances`: one entity per copy. `mesh`: one merged model named `name`. | `instances` |
| `replace` | For instances: first remove entities left by an earlier scatter of this name. | false |
| `previewOnly`, `path`, `overwrite` | As for `generateForm`; the last two apply to `as: mesh`. | |

Places are drawn in proportion to triangle area, so a finely meshed patch gets no more than a coarse one of the same size. The reply gives `placed`, `asked` and `tried`, the `area` or `volume` scattered over, and how many copies each source got.

- **`count`** keeps trying until that many fit, and reports fewer when the limits leave no room.
- **`density`** tries that many places per unit and keeps those that pass the limits. The number placed is an expectation, not a promise: in `RockField.jsonl` a density of 7 over 474 m² of mesh tried 3,321 places and kept 1,338, those on ground no steeper than 30 degrees.

Instances are named `<name> 1`, `<name> 2` and so on, and are ordinary entities you can move or remove. A scatter makes at most 4,096 of them. Beyond that, or for anything that never needs to move, use `as: mesh`: the copies are baked into one model with one primitive for each source part, up to 8,388,608 triangles. Scatter light sources: 1,338 pebbles of 424 triangles each make a 567,312-triangle model.

## Detail on top

A generated form goes through the rest of the mesh tools unchanged. These are covered by tests:

| Step | Operation | Notes |
| --- | --- | --- |
| Finer surface | `generateMesh` with `form: "refine"`, or `refineModel` on the file | Each level quarters every triangle and keeps the solid sealed. |
| Relief from a texture | `refine` with `heightMap` and `displacement` | Needs texture coordinates: build the form with `"unwrap": true`. See the limit below. |
| Lighter copies | `decimateMesh` | A quarter of the triangles of a 6,000-triangle boulder stayed within 2 cm. |
| Texture layout | `unwrapMesh`, or `unwrap` on the form | No flipped triangles; angle distortion under 1.1 on the test boulder. |
| Checking | `inspectMesh`, `repairMesh` | A form is already closed, oriented and manifold; `repairMesh` adds and removes nothing. |
| Cutting and joining | `booleanMesh` | Forms combine exactly with each other and with other closed meshes. |
| Collision | `put` with `collider: "hull"`, `"decomposed"` or `"mesh"` | Hull and decomposed volumes came within 20 percent of the solid; a mesh collider keeps every triangle. |

There are two ways to add relief from a height map, and they suit different forms:

- **In the recipe**, with `displace` and `map`. The relief is part of the solid, so it works on any form, creased or smooth, and the result is still one sealed surface. Prefer this.
- **On the finished mesh**, with `refine` and `heightMap`. This follows the form's own texture layout. It works on smooth forms: a 20,000-triangle `fbm` rock took 1 cm of relief at two levels and 4 mm at three. It is refused with "Displacement collapsed or inverted triangle" on forms with sharp creases that wander, such as `ridged` noise, because the mesh has a few needle-thin triangles along such creases.

## Three worked examples

Each block is a script. Save it as a `.jsonl` file and run it with `meridian run FILE --workspace "$(mktemp -d)"`. All three were run as written; together they take 0.8 s.

### A mug

A revolved outline that includes the inside wall makes the cup hollow. The handle is a torus stood on edge and cut by a plane so that only the half outside the wall remains, then blended into the body over 4 mm.

```json
{"op":"reset","terrain":false}
{"op":"generateForm","name":"Mug","triangleBudget":200000,"sharpAngle":50,"form":{"kind":"union","blend":0.004,"part":"glaze","color":[0.82,0.8,0.74],"roughness":0.22,"children":[{"kind":"revolve","profile":[[0,0],[0.04,0],[0.042,0.002],[0.042,0.095],[0.0375,0.095],[0.0375,0.008],[0,0.008]]},{"kind":"intersect","children":[{"kind":"torus","radius":0.027,"tubeRadius":0.006,"pitch":1.5707963,"position":[0.054,0.05,0]},{"kind":"plane","normal":[-1,0,0],"offset":-0.04}]}]}}
{"op":"inspectMesh","source":"Mug"}
{"op":"put","name":"Cup","mesh":"Mug","position":[0,1,0]}
```

Result: 179,108 triangles at a detail of 0.91 mm, one shell, closed and manifold.

### A handrail on turned posts

The rail is a rounded rectangle swept along four points with a curve through them. Each post is a loft through three circles of different sizes.

```json
{"op":"reset","terrain":false}
{"op":"sweepMesh","name":"Rail","profile":{"size":[0.05,0.03],"round":0.008},"spine":[[0,0.9,0],[1.5,0.9,0],[2.5,1.4,0],[4,1.4,0]],"smooth":6,"color":[0.35,0.2,0.1],"roughness":0.5}
{"op":"sweepMesh","name":"Post","profiles":[{"sides":32,"radius":0.03},{"sides":32,"radius":0.045},{"sides":32,"radius":0.02}],"at":[0,0.3,1],"spine":[[0,0,0],[0,0.9,0]],"smooth":8,"color":[0.35,0.2,0.1],"roughness":0.5}
{"op":"put","name":"Handrail","mesh":"Rail"}
{"op":"put","name":"Post 1","mesh":"Post","position":[0,0,0]}
{"op":"put","name":"Post 2","mesh":"Post","position":[1.5,0,0]}
```

Result: the rail has 22 rings and 1,228 triangles over 4.13 m; the post has 636 triangles.

### Rocks on rough ground, with relief, a far copy and a collider

The ground is a plane pushed about by noise and cut to a 12 m box. The rock is built with a texture layout, refined two levels with granite relief for the close copy, and decimated to a tenth for the far one. Sixty rocks are scattered on ground no steeper than 25 degrees, and one fine rock is dropped in as a rigid body.

```json
{"op":"reset","terrain":false}
{"op":"generateMaterial","name":"Stone","pattern":"granite","size":1024,"heightMap":true}
{"op":"generateForm","name":"Ground","triangleBudget":300000,"lower":[-6,-1,-6],"upper":[6,1,6],"form":{"kind":"displace","amplitude":0.5,"frequency":0.2,"octaves":3,"seed":3,"part":"soil","color":[0.36,0.3,0.22],"roughness":0.95,"children":[{"kind":"plane"}]}}
{"op":"generateForm","name":"Rock","triangleBudget":20000,"unwrap":true,"minimumShell":64,"form":{"kind":"displace","amplitude":0.14,"frequency":1.6,"seed":1,"part":"stone","color":[0.36,0.34,0.31],"roughness":0.9,"children":[{"kind":"ellipsoid","radii":[0.5,0.32,0.4]}]}}
{"op":"generateMesh","name":"Rock fine","form":"refine","source":"Rock","levels":2,"heightMap":"Stone/height","displacement":0.01}
{"op":"decimateMesh","name":"Rock far","source":"Rock","ratio":0.1}
{"op":"put","name":"Land","mesh":"Ground"}
{"op":"scatter","name":"Rock","sources":["Rock","Rock far"],"surface":"Land","count":60,"seed":7,"slope":[0,25],"spacing":0.9,"scale":[0.4,1.2],"tilt":0.3,"offset":-0.05}
{"op":"put","name":"Hero","mesh":"Rock fine","position":[0,3,0],"body":"dynamic","collider":"hull"}
{"op":"inspectMesh","source":"Rock fine"}
{"op":"colliderReport","name":"Hero"}
```

Result: ground 269,916 triangles; rock 17,984; fine rock 287,744, still closed and manifold; far rock 1,798 within 7 mm of the original; 60 of 60 placed in 303 tries; the hull holds 0.266 m³ against the rock's 0.300 m³.

## Limits and what is approximate

- **Thin features.** Anything thinner than a cell is lost. Two surfaces closer than a cell stay separate where the mesh can tell them apart, but the gap between them breaks into small closed bubbles. Either close the gap in the recipe, as `Bust.jsonl` does by seating the eyes into the head, or drop the bubbles with `minimumShell`.
- **Crumbs from noise.** Strong `displace` can break small pieces off a surface. The reply's `shells` shows it; `minimumShell` removes them. `Tree.jsonl` drops six.
- **Holes from noise.** Displacing a thin slab by more than half its thickness punches through it. Make the slab thicker than twice the amplitude, or displace a `plane`.
- **Needles on creases.** In the tests, smooth surfaces have no triangle thinner than 2 percent of a cell, and a box along the axes has none. A crease that runs diagonally or wanders keeps a few needle-thin triangles, under 0.2 percent on a tilted box. They are valid and render correctly, but they are why `refine` with a height map refuses such forms.
- **Sharp edges** are found, not approximated: a 1 m box meshed at 43 mm cells has every vertex within 0.1 mm of the box and every corner in place. An edge shorter than a cell is still lost.
- **Uneven `scale`** keeps the shape exact but makes `blend` and `round` distances approximate.
- **`twist`, `bend` and `taper`** stretch space, so thicknesses, `blend` and `round` distances are approximate after them. Keep angles moderate or raise the detail.
- **`repeat`** assumes a copy overhangs its neighbours by no more than one spacing.
- **`previewOnly`** counts exactly when the detail is coarse enough to count cheaply and predicts otherwise; `exact` says which. Vertex and byte figures in a preview are always estimates.
- **Budget overshoot.** When the prediction runs short on a very rough surface the form is rebuilt coarser, up to seven times, so a budget is never exceeded; it can cost a second build.
- **Colour** is one material per `part`. There are no vertex colours and no texture is written; add texture with `put.material` and a layout.
- **Scatter** places at most 4,096 entities, 65,536 copies or 8,388,608 merged triangles. `density` is an expectation. Spacing is between copy origins and takes no account of their sizes.
- **Not here:** growth generators such as branching trees with leaf cards, strata and erosion. Trees and rocks are built from the nodes above, as the examples do.

## Workers and saved scenes

A worker draft may call `generateForm`, `formNodes`, `sweepMesh` and `scatter`. Its scope must name what the call makes: `/assets/<name>` for a model, and `/entities/<name> N` for each scattered entity.

Nothing new is saved in a scene beyond what a generated model already saves: an asset entry pointing at the `.glb`, and ordinary entities for scattered instances. A scene that uses none of this is unchanged.
