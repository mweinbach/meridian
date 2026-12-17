# Models generated from a recipe

Four operations build dense models from a short description, with no modelling by hand:

| Operation | What it makes |
| --- | --- |
| `generateForm` | A solid described as a tree of shapes, combinations and modifiers, meshed at any resolution up to 8,388,608 triangles. |
| `generateGrowth` | A branching model grown from a seed: trees, shrubs, conifers, root masses, coral. Wood, leaves and lighter copies. |
| `sweepMesh` | A profile carried along a path, or a loft through several profiles: pipes, rails, cables, trim, horns. |
| `scatter` | Seeded copies of registered models over a surface or through a box, as scene entities or one merged model. |

Terrain comes from a height map: the `erode` node of `generateTexture` wears a height down with water and slumping, and `generateMesh` displaces a plane by the result. See [Eroded terrain](#eroded-terrain).

`formNodes` returns the reference for every recipe node, so a script can read the fields instead of this page.

The same request gives the same vertices and triangles, in the same order, on every run and for any number of threads. Every mesh is closed, wound outward and manifold, so `decimateMesh`, `unwrapMesh`, `booleanMesh`, `repairMesh`, refinement and colliders accept it as it is. Lengths are metres, angles radians, Y is up.

The results are ordinary registered models: they are written as `.glb` under `@models`, appear in `inspect.meshNames` and in Studio's mesh pickers, and go into a scene with `put`.

## Try the examples

[Examples/Models](../Examples/Models) holds fifteen scripts. Each generates a model, lights it and renders two stills, one of them path traced. Run one against an empty folder so nothing lands in the repository:

```sh
swift build -c release --product meridian
ws="$(mktemp -d)"
.build/release/meridian run Examples/Models/Gear.jsonl --workspace "$ws"
open "$ws/Gear.png" "$ws/Gear-close.png"
```

Use a fresh folder for each run of a script you have edited: a generated file that differs from the one already there is refused unless the request says `"overwrite": true`.

| Script | What it builds | Triangles | Stills |
| --- | --- | --- | --- |
| `Boulder.jsonl` | Granite boulder: blended ellipsoids, ridged and fine noise, cut flat at the ground | 354,800 | `Boulder.png`, `Boulder-low.png` |
| `Tree.jsonl` | Stylised tree: tapered tube trunk, five roots, four branches, a cellular-noise canopy in a second material | 531,792 | `Tree.png`, `Tree-side.png` |
| `Bust.jsonl` | Creature bust: blended head, snout, horns and shoulders, carved mouth and nostrils, glossy eyes | 620,324 | `Bust.png`, `Bust-profile.png` |
| `Mug.jsonl` | Hollow revolved mug with a rounded rim and a blended handle | 449,736 | `Mug.png`, `Mug-above.png` |
| `Gear.jsonl` | 22-tooth gear: extruded outline, hub, bore with keyway, six lightening holes | 822,004 | `Gear.png`, `Gear-close.png` |
| `Crate.jsonl` | Sci-fi crate: body and lid, corner guards, latches, vents, grab handles, four materials | 845,690 | `Crate.png`, `Crate-end.png` |
| `PipeRun.jsonl` | Swept pipe with elbows, a lofted reducer, swept stands and five meshed bolt flanges | 224,418 per flange; sweeps 28 to 2,316 | `PipeRun.png`, `PipeRun-joint.png` |
| `RockField.jsonl` | Displaced ground, 160 scattered rock entities and 1,332 pebbles merged into one model | ground 450,924; pebbles 535,464 | `RockField.png`, `RockField-low.png` |
| `Oak.jsonl` | Grown oak with a flared foot, three levels of branches, 4,368 leaves and two lighter copies, barked with a `generateTexture` set | wood 238,250, leaves 52,416; copies 68,314 and 18,708 wood | `Oak.png`, `Oak-close.png` |
| `Conifer.jsonl` | Grown conifer: whorled tiers, needle clusters on twigs too thin to mesh | wood 182,678, 151,200 needles (604,800 triangles); copy 42,288 wood | `Conifer.png`, `Conifer-close.png` |
| `Coral.jsonl` | Six-stemmed coral grown into an ellipsoid, thick junctions, no leaves | 224,202 | `Coral.png`, `Coral-close.png` |
| `RidgedBoulder.jsonl` | Ridged boulder with box-mapped basalt, blended where the projections meet, refined two levels with its height map | 67,358 refined to 1,077,728 | `RidgedBoulder.png`, `RidgedBoulder-close.png` |
| `LayeredCliff.jsonl` | Cliff of fractured, layered rock over a scree apron with 90 scattered talus blocks | cliff 509,442; apron 72,010; blocks about 5,400 each | `LayeredCliff.png`, `LayeredCliff-close.png` |
| `ErodedPeak.jsonl` | 512 × 512 eroded height map on a 24 m plane, coloured from its flow and slope, with 120 boulders placed by the deposition mask | 524,288 | `ErodedPeak.png`, `ErodedPeak-above.png` |
| `HeatSink.jsonl` | Finned heat sink at 3 mm cells: sixteen fins 1.5 mm thick and a 1.8 mm wire bail over them, each thinner than a cell, in one closed piece | 487,286 | `HeatSink.png`, `HeatSink-close.png` |

Each script takes between 0.5 and 4 seconds on an M5 Ultra, renders included: under 1.3 s for the first eight, 2.3 s for `Oak.jsonl` with its 1,024-pixel bark set, 2.6 s for `Conifer.jsonl`, 4.0 s for `Coral.jsonl`, 2.0 s each for `RidgedBoulder.jsonl` and `ErodedPeak.jsonl`, 1.2 s for `LayeredCliff.jsonl` and 1.0 s for `HeatSink.jsonl`.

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
| `tidy` | Mend the needle-thin triangles meshing leaves along slanting or wandering creases: fold short edges, turn long ones and slide points back onto the surface, keeping the mesh closed and the creases in place. `false` gives the mesh exactly as first meshed. | true |
| `thin` | Hold plates, walls, fins, wires and slots thinner than two cells by halving the cells where they are, up to three times. See [Thin features](#thin-features). `false` meshes everything at the one cell size, as before. | true |
| `unwrap` | Give each part a texture layout with the defaults of `unwrapMesh`. | false |
| `threads` | Worker threads, 1...64. The result does not depend on it. | every core |
| `previewOnly` | Report the cost without building, writing or registering. | false |
| `path`, `overwrite` | Output `.glb`, and whether a differing file may be replaced. | `@models/<name>.glb`, false |

The reply gives `detail`, `cells`, `triangles`, `vertices`, `meshBytes`, `fileBytes`, `surfaceCells`, the bounds `lower` and `upper`, `shells`, `droppedShells`, `minimumQuality` (the worst triangle's shape, 1 for equilateral, 0 for a sliver), `thin` (what was done about features thinner than two cells, and what was too thin to hold), and one entry in `parts` for each material slot. With `previewOnly`, `exact` says whether `triangles` was counted or predicted from a coarser pass.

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
| `strata` | Layers the solid in beds of alternating hard and soft rock: hard beds stand out, soft beds weather back, and each bed boundary wavers a little | `thickness` 0.2 m per bed; `amplitude` 0.15 of the thickness, how far hard beds stand proud; `angle` 0 dip in radians, within ±π/2; `axis` y, the direction the beds stack along; `blend` metres over which a bed falls away into the seam on each side, up to half the thickness, by default three cells or an eighth of the thickness, whichever is more; `seed` |
| `fracture` | Breaks the solid along seeded flat cuts, as a rock splits along joints | `count` 8 cuts, 1...256; `amplitude` 0.15 of the smallest side, how deep a cut may go; `seed`; `blend` 0. Needs a child with finite bounds |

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

`strata` and `fracture` are the two rock modifiers. Put `fracture` inside `strata` and a `displace` round both, as `LayeredCliff.jsonl` does, for a broken cliff face whose layers run through every block. The beds follow the solid's own position, so two copies at different places get different layers. The seam between two beds is a groove with a round floor, `blend` wide on each side. `"blend": 0` gives the sharp V cut strata had at first, which is narrower than a cell for several cells of its depth and meshes as a row of spikes unless the detail is very fine.

### Materials and texture coordinates

Each `part` becomes one primitive of the model with its own material, named `<name> 1`, `<name> 2` and so on in the order the report lists them. Colour is carried by these slots, not by vertex colours. Texture coordinates are zero unless the request says `"unwrap": true`; without it, use box mapping on `put.uv` or run `unwrapMesh` later. Box mapping picks one of six flat projections for each region of the surface, not each triangle, so a rough rock is covered in a few large patches that meet along lines; a mesh of flat faces is mapped face by face as ever. Add `"blend"` to the mapping, as `Boulder.jsonl` and `RidgedBoulder.jsonl` do with 0.2, and the renderers fade one projection into the next instead, so the lines go; see [Box projection without seams](Materials.md#box-projection-without-seams). Desktop GL, Android and exported glTF and USD files get the blend baked into maps on a layout of their own.

## Resolution and budgets

`detail` is the cell size. Halving it gives four times the triangles. A feature thinner than two cells is meshed with smaller cells just where it is, down to a quarter of a cell thick; [Thin features](#thin-features) has the limit and the cost.

Give one of three things:

- **Only `triangleBudget`.** The detail is chosen so the mesh comes in under the budget, usually by 7 to 13 percent. This is the simplest way to ask for "about a million triangles".
- **`detail`.** Use it when a size matters, such as a 0.5 mm chamfer. Give a `triangleBudget` too if 8,388,608 is more than you want to risk.
- **`resolution`.** Cells across the longest side, for a quick fixed grid.

Check the cost first with `"previewOnly": true`. It returns the detail, cell counts and triangle count without building or writing anything.

Measured with the release build on an M5 Ultra with 36 cores. Each time is one whole `meridian run`: starting the process, meshing, and writing the GLB.

| Model | Budget asked | Triangles | Detail | Time | Peak memory | File |
| --- | --- | --- | --- | --- | --- | --- |
| Boulder, noise all over | 100,000 | 88,578 | 17.7 mm | 0.22 s | 65 MB | 2.6 MB |
| Boulder | 1,000,000 | 883,904 | 5.7 mm | 0.72 s | 273 MB | 25 MB |
| Boulder | 8,388,608 | 7,286,870 | 2.0 mm | 8.2 s | 2.0 GB | 205 MB |
| Gear, hard edges | 100,000 | 89,878 | 1.44 mm | 0.13 s | 57 MB | 2.7 MB |
| Gear | 1,000,000 | 919,630 | 0.45 mm | 0.33 s | 300 MB | 26 MB |
| Gear | 8,388,608 | 7,780,928 | 0.155 mm | 2.3 s | 2.3 GB | 219 MB |

On one thread the 1 M boulder took 11.6 s and the 1 M gear 3.4 s, measured before `tidy` was added. Noise costs more than plain solids because every sample evaluates every octave; fewer octaves or a lower `frequency` on the coarse layer is the first thing to try.

These include `tidy`. Turned off, it saves up to 10 percent of the time and 15 to 20 percent of the peak memory, and leaves slivers along the creases. The worst triangle's shape, 1 for equilateral:

| Model | Budget | Time, tidy on / off | Peak memory, on / off | Worst triangle, on / off |
| --- | --- | --- | --- | --- |
| Boulder | 1,000,000 | 0.72 / 0.65 s | 273 / 233 MB | 0.10 / 0.002 |
| Boulder | 8,388,608 | 8.2 / 7.8 s | 2.0 / 1.7 GB | 0.16 / 0.0007 |
| Gear | 1,000,000 | 0.33 / 0.31 s | 300 / 261 MB | 0.034 / 0.00004 |
| Gear | 8,388,608 | 2.3 / 2.7 s | 2.3 / 2.0 GB | 0.15 / 0.0006 |

The gear's 8.4 M time with tidy came in under the time without it on this run; the difference is within run-to-run noise on a busy machine.

Work grows with the surface, not the volume: only the 16-cell blocks the surface passes through are sampled. A thin shell in a large box costs about what its area suggests.

Guidance for choosing a budget:

| Use | Triangles |
| --- | --- |
| Scattered props and far level-of-detail | 500 to 30,000 |
| A prop seen at arm's length | 100,000 to 500,000 |
| A hero object or a film close-up | 1,000,000 to 8,000,000 |

Build the fine model once and make the lighter ones from it with `decimateMesh`.

### Thin features

A plate, wall, fin, wire or slot thinner than two cells cannot be held by cells of that size: it breaks into pieces, pinches shut or vanishes. So wherever the form is that thin the cells are halved: once for a feature one to two cells thick, twice down to half a cell, three times down to a quarter. A wire or a bored hole, round in section, gets one halving more. Only the blocks that hold the thin feature are cut finer. The rest of the form keeps the `detail` asked for, and the two are stitched into one closed, manifold surface.

**The limit is a quarter of the cell.** Down to it, plates, walls, slots and gaps come out closed, in the right number of pieces and with the right holes, with volume and area within 1 percent of the true form; wires within 5 percent of volume and 1.5 percent of area. Thinner than that, a feature is still meshed with the smallest cells, and the reply says where: `thin.lostPlaces` counts the grid cells that hold something under the limit, and `thin.lost` lists up to eight of them, thinnest first, each with a point `at` it, its `thickness` in metres and its `kind`, `solid` or `gap`. In the tests a plate or slot at 0.2 of a cell still came out whole; at 0.1 it was in pieces. Either way it is listed, never dropped in silence. If nothing at all can be meshed, the request is refused as before.

The reply's `thin` is `{levels, limit, thinnest, refinedTriangles, lostPlaces, lost}`: `levels` is how many times the cells were halved, 0 when nothing was thin; `limit` the thinnest plate this mesh holds true, in metres; `thinnest` the thinnest place found; `refinedTriangles` the triangles in the finer parts as first meshed.

Measured at 20 mm cells on five forms, each straight along the grid and tilted off all three axes: a plate, a rod, a hollow bowl with a wall of that thickness, a slot through a block, and two blocks a gap apart. "Right" is closed, manifold, the right pieces and holes, and volume and area within the tolerance above.

| Thickness, cells | With `"thin": false`, as before | Now |
| --- | --- | --- |
| 2 | Right, but for the rod: 4 percent fat in volume, 7 to 8 percent in area | Not halved. Right, but for the rod, as below |
| 1 | Tilted plate in 2 pieces, tilted rod in 13; tilted slot and gap bridged across in 8 and 18 places; straight rod 27 percent fat | All ten right; rods 3 percent lean |
| 0.5 | Straight plate and rod refused as empty; tilted plate in 14 pieces, bowl in 56 to 58; slots and gaps closed over, some leaving bubbles | All ten right |
| 0.25 | Plate and rod refused; tilted plate in 15 pieces holding 3 percent of its volume, bowl in 146 to 184; slots and gaps closed over | All ten right |

**Where a feature falls on the grid does not matter.** Each of the five forms was also set at six angles (square to the grid, nearly square, turned by 45 degrees about one axis and about two, and two others) and at 216 places a sixth of a cell apart on every axis, at each of the four thicknesses: 25,920 placements. A second run took 30,000 at random, of any thickness from a quarter of a cell to 2.2 cells. In all of them the sizes stitch, the mesh is closed and manifold with the right pieces and holes, nothing is listed as lost, and no point stands further from the true surface than **a twentieth of a cell**. Across the 25,920, the worst of each kind:

| Thickness, cells | Plates, bowls: volume, area | Slots, gaps: volume, area | Rods: volume, area | Furthest point from the surface |
| --- | --- | --- | --- | --- |
| 2 | 1.8, 1.5 percent | 0.5, 0.9 percent | 19, 5.3 percent | 0.05 cell |
| 1 | 0.5, 0.4 percent | 0.1, 0.5 percent | 3, 1.1 percent | 0.05 cell |
| 0.5 | 0.4, 0.4 percent | 0.1, 0.4 percent | 3, 0.9 percent | 0.025 cell |
| 0.25 | 0.2, 0.2 percent | 0.1, 0.2 percent | 3.5, 0.9 percent | 0.024 cell |

The tests hold a short version of this; `MERIDIAN_THIN_SWEEP=1 swift test --filter FormThinSweepTests/testEveryPlacementStitches` runs the whole of it.

Three things can still keep a feature from being held, and the reply says so each time, in `thin.lost` and `thin.lostPlaces`: it is thinner than the limit, the budget did not leave room for the halvings, or the finer cells could not be joined to the coarser ones. In the last case the form is meshed in cells of one size, with every thin place listed; no placement above brings it about.

A wire two to four cells across is not thin by this rule, so its cells are not halved. Its points lie on the true surface and the flats between them cut inside it: two cells across, it comes out up to 19 percent lean, depending on where it falls. Ask for a finer `detail` where that matters.

When cells are halved the whole grid is set a thirty-second of a cell lower first. The grid otherwise sits half a cell off the sides of the form's box, which would put the walls of every halved cell exactly along the faces of a plate or slab lying square to the axes, and its edges came out bevelled. So a form with something thin in it is sampled at slightly different points than the same form with `"thin": false`, and the two meshes differ a little everywhere, not only at the thin part.

What it costs: each halving quadruples the triangles on the thin part and nowhere else. The tilted plate takes 2,468 triangles at two cells thick, 12,708 at one, 44,034 at a half and 136,884 at a quarter. `HeatSink.jsonl` holds sixteen fins half a cell thick and a wire 0.6 of a cell across in 487,286 triangles, where the whole model at the fine cell size would take several million, and the script runs in a second.

How it meets the budget:

- **Only `triangleBudget`.** The detail is coarsened until the mesh fits, thin parts included. If the thin parts alone would take more than half the budget, one halving is given up instead, and whatever that leaves under the limit is listed in `thin.lost`.
- **`detail` or `resolution` with a budget.** Halvings are given up one at a time until the mesh fits, each loss listed. If the form has no surface at all without them, the request is refused and says how many triangles holding it would take.

What counts as thin is measured on the form without its `displace` and `strata`, so the relief on a rock is never mistaken for a thin wall, and a thin plate under relief is still held. Two more things are left alone on purpose. The edge of a blade or wedge thins to nothing, so it is cut finer but never listed as lost. And the crease where two surfaces meet at more than about six degrees is not a slot: nothing is refined there.

```json
{"op":"generateForm","name":"Shim","detail":0.01,"triangleBudget":12000,
 "form":{"kind":"box","size":[0.1,0.005,0.1],"yaw":0.3,"roll":0.2}}
```

The shim is half a cell thick. It comes out as one closed plate of 8,506 triangles with the volume of the box to 0.07 percent, `thin.levels` is 2 and `thin.lostPlaces` is 0. With `"thin": false` the same request gives 318 triangles in two pieces holding a third of the volume.

## generateGrowth

A trunk grows first. Each level then sprouts children along every branch of the level before, and each branch bends toward light and under gravity as it grows, and stops at the envelope. The wood is meshed as one closed solid with smooth forks; leaves are cards set on the last twigs, in a part of their own.

```json
{"op":"reset","terrain":false}
{"op":"generateGrowth","name":"Shrub","seed":4,"triangleBudget":40000,"trunk":{"length":1.2,"radius":0.05,"count":3,"spread":0.4,"flare":0.4},"levels":[{"count":5,"length":0.6,"angle":0.7},{"count":4,"length":0.5}],"leaves":{"count":10,"size":[0.08,0.04]},"lod":[0.25]}
{"op":"put","name":"Bush","mesh":"Shrub"}
```

### Request fields

| Field | Meaning | Default |
| --- | --- | --- |
| `name` | Model key for `put.mesh`. Lighter copies are registered as `<name> LOD1` and so on. Required. | |
| `seed` | Whole number that reshuffles every random choice. | 0 |
| `trunk` | The first stem or stems. See below. | a 3 m trunk |
| `levels` | Up to 6 generations of branches, first to last. See below. | none |
| `roots` | One more level grown from the foot of the trunk, with the same fields. | none |
| `envelope` | A shape no branch grows or sprouts outside. | none |
| `leaves` | Leaves on the last level's twigs. | none |
| `bark` | The wood's material and texture layout. | |
| `detail` | Cell size of the wood in metres. No branch is meshed thinner than 0.8 of it. | chosen from the budget |
| `triangleBudget` | Most wood triangles, 1,000...8,388,608. Leaves are not counted. | 150,000 |
| `junction` | Fillet at each fork, as a fraction of the child's radius, 0...3. | 0.6 |
| `lod` | Up to four fractions strictly between 0 and 1, such as `[0.3, 0.1]`, for lighter copies. | none |
| `threads` | Worker threads, 1...64. The result does not depend on it. | every core |
| `path`, `overwrite` | Output `.glb`; copies are written beside it as `<name>-LOD1.glb` and so on. | `@models/<name>.glb`, false |

`trunk`:

| Field | Meaning | Default |
| --- | --- | --- |
| `length`, `radius` | Metres. | 3, 0.15 |
| `taper` | Tip radius over base radius, 0.01...1. | 0.3 |
| `segments` | Steps along the trunk, 1...256. | 10 |
| `direction` | The way it starts growing. | `[0,1,0]` |
| `randomness` | How much each step wanders, 0...2. | 0.05 |
| `gravity`, `phototropism` | Pull down, and pull up toward the light, each 0...4. | 0, 0 |
| `flare` | Widening at the foot, 0...4. It fades over about one and a half radii. | 0 |
| `count`, `spread` | Stems from one foot, 1...16, and the angle between them. | 1, 0.3 |
| `points` | A path of at least two points to follow instead of growing. | |

Each entry of `levels`, and `roots`:

| Field | Meaning | Default (roots) |
| --- | --- | --- |
| `count` | Children on each parent, 0...1000. | 6 (6) |
| `start`, `end` | Where along the parent they sprout, 0...1. | 0.3, 1 (0, 0.03) |
| `length` | Length as a share of the parent's, 0...4. | 0.5 (0.3) |
| `falloff` | Children near the parent's tip are this much shorter, 0...1. | 0.4 |
| `radius` | Radius at the fork as a share of the parent's there, 0...0.9. | 0.6 |
| `taper` | Tip over base radius. | 0.4 (0.15) |
| `angle` | Radians from the parent. | 0.8 (1.9) |
| `arrangement` | `spiral`, `alternate`, `opposite` or `whorl`. | `spiral` (`whorl`) |
| `whorl` | Children in each whorl, 1...32. | 3 |
| `segments` | Steps along each child, 1...64. | 6 |
| `randomness` | 0...2. | 0.2 |
| `gravity`, `phototropism` | 0...4 each. | 0, 0.3 (0.6, 0.3) |
| `chance` | That each child grows at all, 0...1. | 1 |

`envelope` is `{kind, center, size}`: `kind` is `ellipsoid`, `cone`, `dome` or `box`, `size` is `[width, height, depth]`, and `center` defaults to half the height up. It must hold the foot of the trunk; if no trunk fits, the request is refused and says so.

`leaves`:

| Field | Meaning | Default |
| --- | --- | --- |
| `count` | On each last twig, 1...200. | 12 |
| `size` | `[length, width]` in metres. | `[0.12, 0.06]` |
| `start` | Where along the twig leaves begin, 0...1. | 0.3 |
| `scatter` | Random turn and size, 0...1. | 0.25 |
| `droop` | How far leaves hang, 0...1. | 0.3 |
| `bend` | How far leaf normals bend outward from the crown, 0...1, so a crown shades as one mass. | 0.6 |
| `shape` | `leaf` (12 triangles), `card` (2) or `needle` (4). | `leaf` |
| `part`, `color`, `roughness` | The leaf material slot. | `leaves`, `[0.2,0.36,0.12]`, 0.6 |
| `material` | A texture set, such as one from `generateTexture` with an opacity output. | none |
| `alphaCutoff` | Opacity below which a leaf texel is cut away. | 0.4 with a material |

`bark` is `{part, color, roughness, material, tile, blend}`: `part` defaults to `bark`, `color` to `[0.3,0.25,0.2]` (white with a material), `roughness` to 0.85, and `tile` `[0.3, 0.6]` is the metres one repeat covers around and along a branch. Bark texture coordinates run along each branch and round it, with a whole number of repeats round so the seam matches, continuing smoothly past rounded tip caps (and below the shared base of a multi-stem growth) instead of collapsing to a line. Near a fork a branch's vertices carry two sets of coordinates: its parent's, eased smoothly from the corner itself to a point sighted on the parent from inside it toward the crotch and unfolded locally so it stays the right way up, and its own. Any triangle whose carried set still cannot be unfolded keeps the branch's own set alone, so a bark normal map is never turned over. A weight eases from the first set to the second over `blend` radii of the branch, 2.5 by default, and reaches the branch's own set where three or more branches meet so the bark does not slip across the changeover. The software renderer, the Metal rasteriser and both path tracers read each map at both sets and mix the two by the weight. Neither set is broken or stretched, so the grain runs out of the trunk and turns along the branch with no ring, no slip and no squeeze in the crotch. For a short way both patterns show at once, faded into each other. A multi-stem growth builds a compact cylindrical virtual base trunk along the mean stem axis at the foot (sized to match the smooth-union base and stopping at the collar fillet) plus a planar top cap above it (engaged only when a wide spread exposes a flat central plateau, and kept clear of level-1 forks). Each root stem eases out of the virtual trunk along the collar—and out of the planar cap across the upper plateau—as siblings, so the grain flows smoothly out of a common base without turning sharply between stems or converging into a polar pinch on top. Where a branch touches an earlier non-sibling branch (including across a wide junction fillet), the later one eases out of the earlier one's bark in the same way. `"blend": 0` gives the hard join growths had before: each branch's own coordinates right down to the parent, a seam round its foot, and one set.

Readers that know only one set get the same bark baked. glTF and USD exports, desktop GL and Android unwrap the wood into a layout of their own and bake maps that show the two sets mixed by the weight, so the crotch does not slip. By default a GLB file and a USD export carry that bake and no `_FORK`. With `"bakeBlend":false` a GLB keeps the second set as a `_FORK` attribute of four shorts per vertex beside `TEXCOORD_0`, and Meridian reads it back. `TEXCOORD_0` is then a single set that eases from the parent's coordinates to the branch's own. Other tools reading that file see only that set. It has no ring, but in each crotch the grain is squeezed and the texture slips along a short line. An entity with a `uv` mapping of its own also reads that single set.

The reply lists `models`, the full model first and then each copy, each with `name`, `path`, `detail`, `woodTriangles`, `leafTriangles`, `leaves`, `vertices`, `fileBytes`, `branches` (per level), `roots`, `hiddenBranches`, `droppedShells`, `minimumQuality`, `lower`, `upper` and `parts`.

How the wood is built and what to expect:

- Branches thinner than 0.4 of a cell are left out of the wood, so the twigs of a fine crown do not crumble; their leaves stay. The reply counts them as `hiddenBranches`. `Conifer.jsonl` hides 8,129 twigs and keeps all 151,200 needles.
- When the first pass comes out over the budget, the wood is built again coarser, so the budget is never exceeded.
- A lighter copy takes its share of the wood triangles and about the square root of that share of the leaves.
- Branches pass into each other at forks; a child is never cut off where it leaves its parent.

| Script | Wood triangles | Leaves | Worst triangle | Whole script |
| --- | --- | --- | --- | --- |
| `Oak.jsonl` | 238,250; copies 68,314 and 18,708 | 4,368; copies 2,548 and 1,092 | 0.160 | 2.3 s, with a 1,024-pixel bark set and two stills; the growth alone 0.9 s |
| `Conifer.jsonl` | 182,678; copy 42,288 | 151,200 needles; copy 75,600 | 0.151 | 2.6 s |
| `Coral.jsonl` | 224,202 | none | 0.075 | 4.0 s |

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
| `fillet` | Instead of `smooth`: round every corner of the spine with a circular arc of this radius in metres, one ring every 11.25 degrees of turn. Where the spans beside a corner are shorter than twice the arc's reach, the radius shrinks to fit. | none, mitred corners |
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

Limits: at most 8,192 rings after smoothing. A spine that turns back on itself by more than 150 degrees is refused; add points to round the corner. `smooth` lays a curve through the spine points, which swings wide of a sharp corner: 7 cm past a right angle between 1 m spans in the tests. For an exact elbow, give `fillet` instead: a 2 m by 2 m bend with `"fillet": 0.5` follows the quarter circle to within 0.2 percent of its length.

## scatter

```json
{"op":"generateForm","name":"Rock A","triangleBudget":3000,"form":{"kind":"displace","amplitude":0.1,"children":[{"kind":"ellipsoid","radii":[0.5,0.3,0.4]}]}}
{"op":"generateForm","name":"Rock B","triangleBudget":3000,"form":{"kind":"displace","amplitude":0.1,"seed":2,"children":[{"kind":"sphere","radius":0.4}]}}
{"op":"generateForm","name":"Ground","triangleBudget":50000,"lower":[-8,-1,-8],"upper":[8,1,8],"form":{"kind":"displace","amplitude":0.6,"frequency":0.2,"children":[{"kind":"plane"}]}}
{"op":"put","name":"Land","mesh":"Ground"}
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
| `spacingBySize` | Measure `spacing` between copies of size 1: two copies keep `spacing` times the mean of their sizes apart, so big rocks get more room than pebbles. | false |
| `exact` | Place exactly `count`, or exactly the copies `density` asks for, trying up to 64 times as many places; refuse, saying how many fit, when they do not. | false |
| `yaw` | `[least, greatest]` turn about the copy's own up axis. | `[0, 6.2831853]` |
| `tilt` | Greatest random lean, 0...π. | 0 |
| `scale` | `[least, greatest]` size. | `[1,1]` |
| `align` | 0 stands every copy upright, 1 along the surface normal. | 1 |
| `offset` | Lift along the copy's up axis; negative sinks it in. | 0 |
| `as` | `instances`: one entity per copy. `mesh`: one merged model named `name`. `auto`: instances up to 4,096 copies, one merged model beyond; the reply's `as` says which. | `instances` |
| `replace` | For instances: first remove entities left by an earlier scatter of this name. | false |
| `previewOnly`, `path`, `overwrite` | As for `generateForm`; the last two apply to `as: mesh`. | |

Places are drawn in proportion to triangle area, so a finely meshed patch gets no more than a coarse one of the same size. The reply gives `placed`, `asked` and `tried`, the `area` or `volume` scattered over, and how many copies each source got.

- **`count`** keeps trying until that many fit, and reports fewer when the limits leave no room.
- **`density`** tries that many places per unit and keeps those that pass the limits, unless `exact` is set. The number placed is an expectation, not a promise: in `RockField.jsonl` a density of 7 over 474 m² of mesh tried 3,321 places and kept 1,338, those on ground no steeper than 30 degrees.

Instances are named `<name> 1`, `<name> 2` and so on, and are ordinary entities you can move or remove. A scatter makes at most 4,096 of them. Beyond that, or for anything that never needs to move, use `as: mesh`, or `as: auto` to choose by the count: the copies are baked into one model with one primitive for each source part, up to 8,388,608 triangles. Scatter light sources: 1,338 pebbles of 424 triangles each make a 567,312-triangle model.

## Eroded terrain

The `erode` node of `generateTexture` wears a height map down the way rain and rockfall do. Each round, rain falls on every texel and runs downhill, split between the lower neighbours by steepness. Water carves where it can carry more sediment than it holds and lays sediment down where it holds too much. Hollows fill like ponds, so water always finds its way to an edge and sediment settles in them. Then slopes steeper than the talus angle slump onto their neighbours.

```json
{"op":"reset","terrain":false}
{"op":"generateTexture","name":"Hills","size":128,"seed":2,"nodes":{"bumps":{"kind":"fractal","scale":3,"octaves":6},"dome":{"kind":"gradient","shape":"radial","radius":0.55},"land":{"kind":"multiply","a":"bumps","b":"dome"},"worn":{"kind":"erode","input":"land","iterations":30,"strength":2},"height":{"kind":"channel","input":"worn","channel":"r"},"flow":{"kind":"channel","input":"worn","channel":"g"},"laid":{"kind":"channel","input":"worn","channel":"b"},"steep":{"kind":"slope","input":"height","scale":0.12},"color":{"kind":"ramp","input":"steep","stops":[[0,"#4b5a2e"],[1,"#6a5b4d"]]}},"outputs":{"color":"color","height":"height","flow":"flow","deposition":"laid","slope":"steep"}}
{"op":"generateMesh","name":"Hills","form":"plane","span":[16,16],"segments":128,"rings":128,"heightMap":"Hills/height","displacement":4,"midpoint":0}
{"op":"put","name":"Ground","mesh":"Hills","material":"Hills"}
{"op":"generateForm","name":"Stone","triangleBudget":2000,"form":{"kind":"displace","amplitude":0.03,"children":[{"kind":"ellipsoid","radii":[0.2,0.12,0.16]}]}}
{"op":"scatter","name":"Stone","sources":["Stone"],"surface":"Ground","count":40,"seed":3,"mask":"Hills/deposition"}
```

| Field | Meaning | Default |
| --- | --- | --- |
| `input` | The height to erode, 0...1. Required. | |
| `iterations` | Rounds of rain, carving and slumping, 1...500. | 40 |
| `strength` | How fast water carves, 0...10. | 1 |
| `deposition` | Share of the sediment above what the water can carry that is laid down at each texel, 0...1. | 0.5 |
| `talus` | Degrees; steeper slopes slump. | 35 |
| `thermal` | How fast steep slopes slump, 0...1. 0 turns slumping off. | 0.5 |
| `relief` | The height of 1 in tile widths, which turns height steps into slopes. Match it to the mesh: displacement over span. | 0.25 |
| `focus` | How strongly water gathers into the steepest way down, 1...16. At 1 each texel shares its water among its lower neighbours by slope, which wears flanks evenly. 4 to 8 sends most of it down the steepest one, so it collects into channels that cut gullies. | 1 |

The node gives a colour. Pick its parts with `channel` nodes:

- **r**: the eroded height.
- **g**: flow, 0...1: the logarithm of the water through each texel over the logarithm of the texel count. Channels are bright, ridges dark.
- **b**: deposition, 0...1: sediment laid down, reaching 1 at the heaviest hundredth of texels.

Three more outputs write a linear 16-bit grey map each and register it beside the height map: `flow`, `deposition` and `slope` as `<name>/flow`, `<name>/deposition` and `<name>/slope`. Any scalar node can feed them. `scatter` reads them as a `mask`, and `generateMesh` and `displace` can read them as a height. The model format carries no vertex colours, so these maps are the way to colour or populate terrain by its erosion: drive a `ramp` or `mix` in the same graph for colour, as `ErodedPeak.jsonl` does, and pass a mask to `scatter` for placement.

The result is the same for every thread count. The water runs on one thread, from the highest texel to the lowest, and the slumping reads old heights and writes new ones. Water leaves at the image edges, so an eroded map does not tile, and the reply's `seams` says so. Carving is scaled so a recipe wears about alike at other sizes, but not exactly: rerun and look when you change `size`.

For gullies, raise `focus` and `strength` together and lower `thermal`, or the slumping fills the channels as fast as the water cuts them: `ErodedPeak.jsonl` uses `focus` 8, `strength` 5 and `thermal` 0.3. A high `focus` on a smooth slope draws straight, evenly spaced rills, so give the land some noise first.

Cost on an M5 Ultra, release build, 80 rounds: 1.3 s at 512 × 512 and 5.8 s at 1,024 × 1,024, the whole `meridian run`. Time grows with the texel count times `iterations`.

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
- **On the finished mesh**, with `refine` and `heightMap`. This follows the form's own texture layout. Smooth forms take the most: a 20,000-triangle `fbm` rock took 1 cm of relief at two levels and 4 mm at three. Creased forms take less. With `tidy` on, 75,000-triangle `ridged` and `cellular` rocks and a box turned off the axes each refine two levels to over a million triangles with 2 mm of relief and stay sealed, as `RidgedBoulder.jsonl` does; in trials 4 mm on the same rocks was refused with "Displacement collapsed or inverted triangle". With `tidy: false` even 2 mm is refused.

## Three worked examples

Each block is a script. Save it as a `.jsonl` file and run it with `meridian run FILE --workspace "$(mktemp -d)"`. All three were run as written; together they take 0.9 s. A test runs every block on this page, at reduced sizes, so they stay correct.

### A mug

A revolved outline that includes the inside wall makes the cup hollow. The handle is a torus stood on edge and cut by a plane so that only the half outside the wall remains, then blended into the body over 4 mm.

```json
{"op":"reset","terrain":false}
{"op":"generateForm","name":"Mug","triangleBudget":200000,"sharpAngle":50,"form":{"kind":"union","blend":0.004,"part":"glaze","color":[0.82,0.8,0.74],"roughness":0.22,"children":[{"kind":"revolve","profile":[[0,0],[0.04,0],[0.042,0.002],[0.042,0.095],[0.0375,0.095],[0.0375,0.008],[0,0.008]]},{"kind":"intersect","children":[{"kind":"torus","radius":0.027,"tubeRadius":0.006,"pitch":1.5707963,"position":[0.054,0.05,0]},{"kind":"plane","normal":[-1,0,0],"offset":-0.04}]}]}}
{"op":"inspectMesh","source":"Mug"}
{"op":"put","name":"Cup","mesh":"Mug","position":[0,1,0]}
```

Result: 179,054 triangles at a detail of 0.91 mm, one shell, closed and manifold.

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

Result: ground 269,878 triangles; rock 17,984; fine rock 287,744, still closed and manifold; far rock 1,798 within 7 mm of the original; 60 of 60 placed in 311 tries; the hull holds 0.266 m³ against the rock's 0.300 m³.

## Limits and what is approximate

- **Thin features** are held down to a quarter of a cell: volume and area within 1 percent for plates, walls, slots and gaps, 5 percent for wires. Below that they are listed in `thin.lost` and may come out in pieces. That holds wherever the feature falls on the grid, and no point of these meshes stands further than a twentieth of a cell from the form. A wire two cells across is not refined and comes out up to 19 percent lean in volume. Where two surfaces close on each other at an angle, as an eye does against a head, the crease is not treated as a slot, and the gap can still break into small closed bubbles: close it in the recipe, as `Bust.jsonl` does by seating the eyes into the head, or drop the bubbles with `minimumShell`. With `"thin": false` anything thinner than a cell is lost, as before.
- **Crumbs from noise.** Strong `displace` can break small pieces off a surface. The reply's `shells` shows it; `minimumShell` removes them. `Tree.jsonl` drops six.
- **Holes from noise.** Displacing a thin slab by more than half its thickness punches through it. Make the slab thicker than twice the amplitude, or displace a `plane`.
- **Needles on creases.** Meshing leaves a few needle-thin triangles along creases that run diagonally or wander. `tidy` mends them: in the tests, `ridged`, `cellular` and tilted-box forms have no triangle worse than 0.1 in shape, against 0.003 before. It does not reach every one, and which are left depends on where the form falls on the grid: `Tree.jsonl` still reports a worst triangle of 0.03 and `Gear.jsonl` 0.08. `minimumQuality` in the reply says how a mesh came out.
- **Sharp edges** are found, not approximated: a 1 m box meshed at 43 mm cells has every vertex within 0.1 mm of the box and every corner in place. An edge shorter than a cell is still lost.
- **Uneven `scale`** keeps the shape exact but makes `blend` and `round` distances approximate.
- **`twist`, `bend` and `taper`** stretch space, so thicknesses, `blend` and `round` distances are approximate after them. Keep angles moderate or raise the detail.
- **`repeat`** assumes a copy overhangs its neighbours by no more than one spacing.
- **`previewOnly`** counts exactly when the detail is coarse enough to count cheaply and predicts otherwise; `exact` says which. Vertex and byte figures in a preview are always estimates.
- **Budget overshoot.** When the prediction runs short on a very rough surface the form is rebuilt coarser, up to seven times, so a budget is never exceeded; it can cost a second build.
- **Colour** is one material per `part`. The model format carries no vertex colours, so none are written; add texture with `put.material` and a layout. For terrain, colour and masks come from the erosion maps instead, read at the plane's texture coordinates.
- **Scatter** places at most 4,096 entities, 65,536 copies or 8,388,608 merged triangles. `density` is an expectation unless `exact` is set. Spacing is between copy origins; with `spacingBySize` it grows with the copies' sizes, but it never looks at their shapes, so long copies can still overlap.
- **Growth.** Branches are chains of capsules: very sharp bends in one branch show as small kinks. Near each fork the bark shows two patterns faded into each other for up to `blend` radii. On a strongly striped texture this reads as a soft double image, not as a break. Where three or more branches meet, or where separate root stems and non-sibling branches touch across a junction fillet, the bark no longer slips across the changeover (0 m on the oak, conifer and six-stemmed coral presets, against 0.05 m on the conifer and 3.92 m on the coral before). On multi-stem growths, the shared virtual base trunk and planar top cap also remove the sharp directional turn between radiating stems without pinching the flat top plateau: on the six-stemmed coral preset, grain direction across shared edges turns by at most 9.3° across the base collar and 11.5° up the lower base wall (`y ≤ 0.065 m`, 0 edges above 15°, down from 176.2° with 1,049 and 1,162 edges above 15° before), while active mixed-set strained area stays at 0.023 over the base and 0.0006 across the inner plateau (both well below 0.050 on the rest of the growth). A triangle whose carried set still cannot be unfolded falls back to the branch's own set alone so no normal map turns over, leaving a tiny slip along its edges; on the oak, conifer and coral presets that count is now 0 (against 1 on the conifer and 10 on the coral before). A triangle whose two sets differ by 128 repeats or more at any corner keeps the single set, with its slip. glTF and USD exports, desktop GL and Android get forked bark baked into one layout and maps, so one-set readers show no crotch slip; in a few narrow crotch triangles the baked normal map can sit up to about 3° off the live mix where the carried set bends. The bake is at most 2,048 texels a side, so fine bark on a large tree can be softer there. A `"bakeBlend":false` export and an entity with a `uv` mapping of its own read the single eased set, which slips by up to half a repeat along a line about three quarters of the branch's radius long in each crotch, with the grain squeezed beside it; its strained share on the conifer preset is 0.048 (0.056 before), mostly because bark coordinates now run on round branch tips instead of collapsing there; on the oak it is slightly higher, 0.482 against 0.479. Leaves are flat cards; nothing keeps two leaves from crossing.
- **Strata.** A seam narrower than about three cells meshes as spikes, which is why `blend` defaults to three cells. On beds thinner than six cells the groove takes the whole bed and the layers read as ripples: use thicker beds or a finer detail.
- **Box mapping** leaves a line where two of its projections meet unless `blend` is set, and the texture is stretched up to three times on faces that lean far from all three axes, with or without it. `blend` costs up to three reads of each map where projections meet. Desktop GL, Android and glTF and USD files carry it as a bake, at most 2,048 texels a side, so a large surface is softer there than in the other renderers; GL shows the lines for the few seconds the bake takes, and `"bakeBlend":false` exports the charts with their lines. A layout from `unwrap` or `unwrapMesh` has no lines anywhere, and no stretch.
- **Erosion** works on a height map, so there are no overhangs or caves; carve those with `generateForm`. The water pass runs on one thread, because each texel needs the water its higher neighbours have already passed down: a 1,024 × 1,024 map with 80 rounds takes 5.8 s.
- **`inspectMesh`** is slow on a part with very many separate pieces, such as a leaf part: about four minutes for a part of some 100,000 needles. The presets inspect the wood alone with `"part": 0`.
- **Not here:** vines that climb other models, and wind animation.

## Workers and saved scenes

A worker draft may call `generateForm`, `formNodes`, `generateGrowth`, `sweepMesh` and `scatter`, and `generateTexture` as before. Its scope must name what the call makes: `/assets/<name>` for a model, `/assets/<name> LOD1` and so on for a growth's lighter copies, and `/entities/<name> N` for each scattered entity.

Nothing new is saved in a scene beyond what a generated model or texture already saves: an asset entry pointing at the `.glb` or `.png`, and ordinary entities for scattered instances. The masks of an eroded map are ordinary texture assets. A scene that uses none of this is unchanged.
