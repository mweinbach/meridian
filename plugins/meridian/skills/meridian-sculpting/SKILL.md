---
name: meridian-sculpting
description: Sculpt organic characters and forms in Meridian from block-out to a rigged, painted asset. Covers skin graphs, sculpting brushes, forms, masks, face groups, landmarks, probes, checkpoints, multiresolution, dynamic topology and trim, voxel and quad remeshing, manual retopology drawing, UV editing, detail baking and layered 3D surface painting. Use when the user asks to sculpt a creature, head, character or organic prop, retopologize or unwrap a mesh, bake normal or occlusion maps, or paint textures on a 3D model.
---

# Meridian sculpting

Read the `meridian` skill first for projects, tools, units and the render loop. Every sculpting, remeshing, UV, baking and painting operation calls the same engine function as Meridian Studio, so a person and an agent can save and continue the same work.

A sculpt is a named asset stored in its own `.sculpt` file (written on `save`). Draw it on an entity with `put` and `"mesh": "<name>"`, or pass its name as `source` to remeshing, retopology, baking and polygon shapes.

## The character path

1. **Block out.** Build a branching `skin` shape (`shape` with `kind: "skin"`), or start from a primitive or signed distance form.
2. **Sculpt.** Turn it into a sculpt (`sculptCreate`), keep the skin even (`sculptRemesh`), add or carve solids (`sculptForm`), and shape with `sculptStrokes`, masks, face groups, filters and masked transforms.
3. **Add detail.** Subdivide with `sculptRemesh`, step up with multiresolution (`multiresCreate` on a clean cage), or refine locally with dynamic topology (`sculptDynamicTopology` and `detail`).
4. **Retopologize.** Build a light quad cage with `retopologizeMesh` (`as: "shape"`, `symmetry: "x"`, `target: true`) or the `quadRemesh` modifier, then refine loops with `retopologyTarget` and drawing edits if needed.
5. **Unwrap.** Mark seams (`seam`), flatten and relax (`uvUnwrap` with `mode: "organic"` for automatic character seams, or `seams`/`charts`, plus `uvRelax`), and pack (`uvPack`). Check with `uvLayout` and `previewAsset` (`shading: "uvCheck"`).
6. **Bake.** Transfer normals, height, occlusion and curvature from the dense sculpt onto the UV-mapped cage with `bakeDetail` (or `multiresBake` between multires levels).
7. **Paint.** Build a layered document (`paintSurface`) using the baked normal map and optional baked mask maps, paint strokes in 3D (`paintStrokes`), and write the material set (`flattenPaint`).
8. **Rig and pose.** Extract a skeleton from the original skin shape (`skeleton` with `fromShape`), bind the quad cage (`bind`), tune weights (`weights`, `editWeights`), and hand off to `meridian-animation` and `meridian-film`.

## Which operation for which job

| Job | Operation | Notes |
| --- | --- | --- |
| Branching base mesh and matching joints | `shape` with `kind: "skin"` | `points`, `radii`, `links`, optional `names`, `secondRadii`, `flatEnds`. Subdivided twice, it lands on `radii`. |
| Start a sculpt | `sculptCreate` | From `shape`, `mesh`, `model` (+ `part`), `sculpt`, or `form`. Optional `subdivide` 0...6. |
| Add, carve or intersect a solid | `sculptForm` | Takes `form` (SDF node) or `source` asset. Rebuilds an even quad skin; `blend` rounds the seam. |
| Rebuild even quads, quad-remesh, or subdivide | `sculptRemesh` | `size`/`resolution`/`faces` (voxel), `quads`/`edgeLength` (retopo), or `subdivide` 1...6 alone. |
| Sculpt with brushes | `sculptStrokes` | 1...256 strokes across 24 brushes (including XPBD `cloth` wrinkles), with `path`, `move`/`pull`, `symmetry`, `alpha`, optional `detail`. |
| Whole-surface smoothing, inflate, facets or noise | `sculptFilter` | `smooth`, `volumeSmooth`, `relax`, `sharpen`, `inflate`, `noise`, `sphere`, `flattenFacets`. Respects masks and `groups`. |
| Hold vertices still or extract a shell | `sculptMask`, `sculptExtract` | `fill`, `clear`, `invert`, `blur`, `sharpen`, `grow`, `shrink`, `select`, `gradient`, `normal`, `cavity`, `group`, `lasso`. |
| Organize, isolate or hide regions | `sculptGroups` | `parts`, `shells`, `mask`, `flood`, `grow`, `shrink`, `set`; session-only `hide`, `show`, `isolate`, `showAll`. |
| Move, rotate or scale unmasked regions | `sculptTransform` | `move`, `axis`, `angle`, `scale`, `pivot`, `groups`. |
| Copy one half across a plane | `sculptSymmetrize` | `axis` (`x`/`y`/`z`), `keep` (`positive`/`negative`), `pivot`. |
| Name points that ride on the surface | `sculptLandmarks` | `set`, `remove`. Saved with the scene; shown in `preview` with pixel coordinates. |
| Measure point, normal, curvature, thickness | `sculptProbe` | Up to 64 points; also reports pairwise distances and angles. |
| Check counts, bounds, closure, symmetry | `sculptInfo` | Optional `pivot` and `preview` contact sheet. |
| Compare outline against a reference PNG | `sculptCompare` | Saves view as `compare` so a stroke can aim directly at gaps. |
| Save a session rollback point | `sculptCheckpoint`, `sculptUndo`, `sculptRedo` | Undo by `count` or `to` a checkpoint name. Session-only, not saved. |
| Multiresolution sculpting (levels 0...8) | `multiresCreate`, `multiresLevel`, `multiresSubdivide`, `multiresApplyBase`, `multiresReproject`, `multiresUnsubdivide`, `multiresBake`, `multiresExport`, `multiresDeleteHigher`, `multiresDeleteLower`, `multiresInfo` | Tangent-space displacements on a fixed base cage. Also works as a trailing `multires` stack edit on skinned shapes. |
| Local triangle tessellation while sculpting | `sculptDynamicTopology`, `sculptDetailFlood`, `sculptTrim` | Also `detail` on `sculptStrokes` and the `simplify` brush. |
| Voxel-remesh any mesh or kitbash | `remeshMesh`, `transferAttributes` | Writes a new closed all-quad model; `transferAttributes` copies parts, UVs, sharp edges and creases. |
| Auto quad cage from a sculpt or mesh | `retopologizeMesh` | `as: "shape"` keeps true quads and supports `"target": true` for follow-up drawing. |
| Draw or snap a cage onto a surface | `retopologyTarget`, `retopologyInfo` | Stack kinds `drawFace`, `drawStrip`, `extendLoop`, `fillPatch`, `relaxOnSurface` via `shapeEdits`. |
| Edit and inspect UVs on a shape | `shapeEdits`, `uvLayout` | Stack kinds `seam`, `uvProject`, `uvUnwrap`, `uvRelax`, `uvTransform`, `uvAlign`, `uvStraighten`, `uvStitch`, `uvSplit`, `uvWeld`, `uvPack`, `uvDensity`. |
| Bake dense detail onto a UV-mapped mesh | `bakeDetail`, `multiresBake` | Always writes `color`, `normal`, `orm`; add `height`, `occlusion`, `curvature`, `cavity`, `thickness`, etc. |
| Layered 3D surface painting | `paintSurface`, `paintStrokes`, `paintInfo`, `flattenPaint` | 6 channels, masks with baked/procedural generators, 3D strokes across seams, `flattenPaint` registers `<name>/<map>`. |
| Hair grooming with brushes | `growGroom`, `groomStrokes`, `groomPreview` | Grow guides on a sculpt mask, face group or density map and brush with 9 tools (`comb`, `length`, `cut`, `puff`, `smooth`, `clump`, `part`, `add`, `delete`), reusing picture aiming and symmetry. Pair with `generateHairAtlas`. |
| Turn a skin shape into a rig and bind | `skeleton`, `bind`, `weights`, `editWeights` | `skeleton` takes `fromShape` on a `skin` shape. See `meridian-animation` for posing. |
| Inspect any asset from several sides | `previewAsset` | `views` sheet, `shading` (`scene`, `clay`, `matcap`, `normals`, `uvCheck`), `matcap`, `cavity`, `wireframe`, `grid`, `material`, plus optional path tracing (`samples`, `bounces`, `denoise`, `clamp`). |

## How to work

### 1. Look at every result

Pass `preview` on sculpt operations (or `sculptInfo` without changing the mesh) and `previewAsset` for shapes, cages, bakes and painted models. Use a contact sheet (`views: ["front", "right", "top", "threeQuarter"]`, `grid: true`) so every side shares one scale, and write `png` (for example `@renders/sculpt-01.png`) when inspecting from the CLI.

- `sculptInfo` checks `closed` (required before `sculptForm` and `sculptTrim`), `symmetric`, `meanEdge` and each face group's size and bounds.
- `preview` defaults to `clay` with `cavity: 0.5`. Add `difference: true` with `previewOnly: true` to tint outward moves orange and inward moves blue before keeping a stroke. Add `show: "mask"` or `show: "groups"` to check masks and groups.
- Use `target` (a landmark or point) and `zoom` (e.g. 3 to 5) for close-ups on eyes, mouths, ears and paws.
- On `previewAsset`, set `shading: "uvCheck"` to inspect UV stretch (red means stretched), `wireframe: true` to inspect quad flow (only polygon edges are drawn, not quad diagonals), and `material: "<name>"` to inspect a bake or flattened paint set on a mesh.

### 2. Aim strokes from pictures

Every picture-aiming operation (`sculptStrokes`, `sculptLandmarks`, `sculptProbe`, `sculptMask` `lasso`, `sculptTrim`, `drawFace`, `drawStrip` and `paintStrokes`) accepts the same explicit coordinate forms, so you never have to convert when reading a contact sheet or a single panel:

| Field | Coordinate space | Reference field |
| --- | --- | --- |
| `uv` (or `uv` in a sculpt point object; `boxUV` on `sculptTrim`) | Normalized `[u, v]` in `0...1` of one picture (`[0, 0]` top left, `[1, 1]` bottom right). With `grid: true`, line 2 is `0.2`. | `view`, `preview` (sculpt ops), or `sheet` + `picture` (or `lens` on `lasso`/`sculptTrim`). |
| `imagePixels` (or `imagePixel` in a sculpt point object; `boxPixels` on `sculptTrim`) | Whole-image `[x, y]` pixels when paired with `sheet` (or a named `preview` picture from a sheet), or `[x, y]` within `view.width × view.height` for a standalone `InspectionView`. | `sheet` (optional `picture`), `view`, or `preview` (sculpt ops also check the last preview sheet). |
| `pixels` (or `pixel` in a sculpt point object) | Existing form: normalized `[u, v]` with `view` or `preview`; whole-image `[x, y]` when paired with `sheet`. | `view`, `preview`, or `sheet` (optional `picture`). |
| `outline` / `box` (`sculptMask` `lasso`, `sculptTrim`) | Existing form: normalized `[u, v]` in `0...1`. | `view`, `preview`, `sheet` + `picture`, or `lens`. |

`sheet` accepts either the `pictures` array returned by `previewAsset`, `preview` or `show`, or `{"pictures": [...], "picture": "right"}`. For depth along a cardinal axis without guessing, pass a ray in sculpt commands: `{"from": [0, 0.1, 1], "direction": [0, 0, -1]}`. A plain `[x, y, z]` snaps to the nearest surface point, which can jump onto the wrong side of a thin or curved part.

### 3. Checkpoint before risky steps

Call `sculptCheckpoint` before remeshing, heavy filters, `sculptForm` carves or experimental strokes. `sculptUndo` with `to: "<name>"` jumps straight back. Checkpoints and hidden groups belong to the session and are not saved with the scene. Use `previewOnly: true` on `sculptStrokes`, `sculptFilter`, `sculptForm`, `sculptRemesh`, `remeshMesh`, `bakeDetail` and `paintSurface` to inspect cost and visuals without modifying state.

### 4. Match brush size and symmetry to the mesh

- Read `meanEdge` and each stroke's `radiusInEdges`. A brush radius under 2 mean edges leaves facets; 3 or more looks smooth. Features narrower than about 2 mean edges disappear during a voxel rebuild.
- In `sculptStrokes`, `pictureRadius` sets radius as a fraction of the picture height at the first hit depth (for pixel paths). For `grab`, `elastic`, `snakeHook`, `thumb` and `twist`, pass one point plus `move: [x, y, z]` or `pull` (metres along the normal); strength then defaults to 1.
- Pass `symmetry: "x"` on every `sculptForm`, `sculptRemesh`, `retopologizeMesh` and `retopologyTarget` of a symmetric character so the voxel grid centers on `x = 0`, and `symmetry: {"mirror": ["x"]}` on strokes. Face characters along `+Z` (matching `previewAsset` `front` and `meridian-animation`), where `+X` is the character's left (`.L`) and `-X` is right (`.R`).
- Blur linear gradient masks before `sculptTransform` (e.g. `blur` with `count: 40` to `80`) so the mask edge does not leave a ridge.

### 5. Multiresolution versus dynamic topology

| Need | Use | Why |
| --- | --- | --- |
| Exploratory shapes, pulling horns or tails, cutting chunks off | Dynamic topology (`sculptDynamicTopology` / `detail`) or voxel remesh (`sculptForm` / `sculptRemesh`) | Refines and coarsens triangles locally under the brush, or fuses closed volumes cleanly. |
| Fine detail on a clean quad cage, stepping back to fix big proportions, or rendering high detail on a posed rig | Multiresolution (`multiresCreate`) | Stores tangent-space displacements per Catmull-Clark level (0...8). Editing a coarse level carries fine detail along; keeps cage UVs and topology. |
| Preserving UVs while sculpting | Fixed-topology `Sculpt` or multiresolution | Dynamic topology splits quads into triangles and drops UVs immediately (undoing entry restores them). |

The two modes do not mix: a multires sculpt refuses `sculptForm`, `sculptRemesh`, `sculptDynamicTopology`, `sculptDetailFlood`, `sculptTrim`, `detail` on `sculptStrokes` and the `simplify` brush. A plain sculpt refuses `level` on `sculptStrokes`, `sculptFilter`, `sculptMask`, `sculptGroups` and `sculptTransform`. Finish major silhouette changes before entering multires, or call `multiresExport` and `multiresReproject` onto a new cage.

## A runnable end-to-end recipe

A small stylized sprout-idol: skin graph base, sculpted snout and ear nubs, landmark and stroke aimed with a pixel and a ray, checkpoint/undo, quad retopology, UV unwrap, normal and occlusion bake, layered paint using the bake, skeleton from the skin graph, binding and preview. Every block below runs in order in one fresh project.

```jsonl
{"op":"shape","name":"idolSkin","kind":"skin","skin":{"points":[[0,0.08,0],[0,0.22,0],[0,0.38,0],[0.11,0.23,0],[0.18,0.17,0.02],[-0.11,0.23,0],[-0.18,0.17,0.02]],"radii":[0.085,0.095,0.075,0.032,0.024,0.032,0.024],"links":[[0,1],[1,2],[1,3],[3,4],[1,5],[5,6]],"names":["hips","chest","head","arm.L","hand.L","arm.R","hand.R"]}}
{"op":"sculptCreate","name":"idolSculpt","shape":"idolSkin","subdivide":3}
{"op":"sculptRemesh","name":"idolSculpt","size":0.006,"symmetry":"x"}
{"op":"sculptForm","name":"idolSculpt","symmetry":"x","form":{"kind":"union","children":[{"kind":"ellipsoid","radii":[0.042,0.028,0.036],"position":[0,0.365,0.068]},{"kind":"mirror","axis":"x","children":[{"kind":"cone","from":[0.052,0.435,-0.01],"to":[0.095,0.505,-0.03],"radius":0.024,"radius2":0.006}]}]},"blend":0.012,"preview":{"views":["front","threeQuarter"],"width":512,"height":256,"grid":true,"png":"@renders/idol-base.png"}}
{"op":"sculptCheckpoint","name":"idolSculpt","checkpoint":"blocked"}
{"op":"sculptLandmarks","name":"idolSculpt","set":{"snout":{"from":[0,0.365,1],"direction":[0,0,-1]},"belly":{"pixel":[0.5,0.68],"preview":"front"}}}
{"op":"sculptStrokes","name":"idolSculpt","symmetry":{"mirror":["x"]},"strokes":[{"brush":"draw","invert":true,"stroke":{"radius":0.018,"strength":0.8},"path":{"points":[{"from":[0.032,0.402,1],"direction":[0,0,-1]}]}},{"brush":"draw","stroke":{"radius":0.022,"strength":0.6},"path":{"points":[{"from":[0.018,0.422,1],"direction":[0,0,-1]},{"from":[0.048,0.418,1],"direction":[0,0,-1]}],"curved":true}},{"brush":"crease","stroke":{"radius":0.012,"strength":0.9},"path":{"points":[{"from":[0,0.348,1],"direction":[0,0,-1]},{"from":[0.024,0.354,1],"direction":[0,0,-1]}],"curved":true}}]}
{"op":"sculptProbe","name":"idolSculpt","points":["snout","belly"]}
{"op":"sculptInfo","name":"idolSculpt","preview":{"views":["front","right","threeQuarter"],"width":768,"height":256,"png":"@renders/idol-sculpt.png"}}
{"op":"retopologizeMesh","name":"idolCage","source":"idolSculpt","quads":600,"symmetry":"x","as":"shape","target":true}
{"op":"retopologyInfo","name":"idolCage"}
{"op":"shapeEdits","name":"idolCage","action":"append","edits":[{"kind":"uvUnwrap","mode":"charts"},{"kind":"uvRelax","count":10},{"kind":"uvPack","rotate":"any","margin":4}]}
{"op":"uvLayout","name":"idolCage","islands":0,"png":"@renders/idol-uv.png"}
{"op":"bakeDetail","high":"idolSculpt","low":"idolCage","name":"IdolBake","maps":["occlusion","curvature"],"size":256,"samples":1,"rays":16}
{"op":"paintSurface","name":"IdolPaint","source":"idolCage","width":256,"normalMap":"IdolBake/normal","base":{"color":"#5f7a4e","roughness":0.72},"layers":[{"name":"crevices","kind":"fill","channels":["color","roughness","occlusion"],"opacity":0.8,"fill":{"values":{"color":"#232e1d","roughness":0.95,"occlusion":0.45}},"mask":{"base":1,"generators":[{"kind":"map","map":"IdolBake/occlusion","channel":"r","invert":true,"levels":[0.1,0.7]}]}},{"name":"details","kind":"paint"}]}
{"op":"paintStrokes","name":"IdolPaint","layer":"details","strokes":[{"path":{"points":[[0.032,0.402,0.068]]},"brush":{"radius":0.013,"strength":1,"hardness":0.85,"symmetry":{"mirror":["x"]}},"values":{"color":"#1a1410","roughness":0.1}}]}
{"op":"flattenPaint","name":"IdolPaint"}
{"op":"skeleton","name":"idolRigBones","fromShape":"idolSkin"}
{"op":"bind","name":"idolRig","shape":"idolCage","skeleton":"idolRigBones","weights":"heat","skinning":"dualQuaternion"}
{"op":"previewAsset","name":"idolCage","material":"IdolPaint","views":["front","threeQuarter"],"width":512,"height":256,"png":"@renders/idol-paint.png"}
```

## Mistakes and what each operation refuses

| Message or symptom | Cause and fix |
| --- | --- |
| `sculptForm` or `sculptTrim` refuses an open sculpt | Both require a closed surface. Check `sculptInfo` for `closed`, or run `sculptRemesh` (voxel) first. |
| `sculptForm`, `sculptRemesh`, `sculptDynamicTopology`, `sculptDetailFlood`, `sculptTrim`, `detail` or `simplify` refused on a multires sculpt | They replace topology. Export a level with `multiresExport` or finish reshaping before `multiresCreate`. |
| `level` refused on `sculptStrokes` / `sculptFilter` / `sculptMask` | `level` only applies to a multires sculpt, not a plain sculpt. |
| `sculptRemesh` or `sculptForm` refused at high density | Voxel remesh tops out at 1,048,576 quads and 2,048 voxels per axis. Pass a larger `size`. |
| Stroke looks faceted or `radiusInEdges` hint warns under 2 | Raise brush `radius`, or subdivide / voxel-remesh finer before detailing. |
| `sculptMask` gradient transform leaves a sharp ridge | Blur the mask first (`{"kind":"blur","count":60}`). |
| `retopologyTarget` `clear: true` refused | Entries in the stack still draw with `pixels`. Run `shapeEdits` with `action: "apply"` first. |
| `fillPatch` refuses an open loop | The border has an odd edge count, or no fold-free quad layout fits those corners. Adjust the rim by one face, draw a strip across the hole, or change `count`/`points`. |
| `uvLayout` or `shapeEdits` refused on a model or mesh | UV edits run only on shapes. Wrap it with `{"op":"shape","name":"s","kind":"mesh","source":"m"}`. |
| `uvStitch` refuses to close a seam | A closed shell must keep at least one seam chain, and no stitched island may collapse to zero area. |
| `bakeDetail` refuses `low` with no UV area, or shows missed texels | Unwrap `low` first. Build `high` and `low` on top of each other in model space (entity transforms are ignored). If `missed` is high, raise `cageLimit` or `cageDistance`. |
| Baked normals look inverted in green | Do not pass `flipGreen: true` for Meridian; Meridian expects green along `+v` (down the image). |
| `paintStrokes` `tool: "erase"` leaves a generated mask visible | `erase` removes only painted mask strokes, revealing the underlying generator. Paint with `"tool": "paint", "mask": 0` to hide part of a generated mask. |
| `paintStrokes` or `sculptStrokes` lands in the wrong spot from a picture | Prefer the explicit `uv` (normalized `0...1`) or `imagePixels` (whole-image `[x, y]`) fields instead of `pixels`. `pixels` means whole-image `[x, y]` with `sheet` and normalized `[u, v]` with `view` or `preview`. |
| `paintSurface` refuses `source` | UVs must lie in `0...1` without overlap across painted parts. |
| `shape` `kind: "skin"` refuses a joint | Links leave a point too close together for their radii, or a loop exists. Spread the links, shorten radii, or lengthen edges. |
| `sculptUndo` says a checkpoint or state is gone | History holds 256 session edits and is not saved. Save important states with `save` or a copied sculpt (`sculptCreate` with `sculpt`). |

## Go deeper

- [references/brushes-and-sculpting.md](references/brushes-and-sculpting.md): all 24 brushes, `BrushStroke` fields, masks, face groups, filters, alphas, multiresolution and dynamic topology recipes.
- [references/retopo-and-uvs.md](references/retopo-and-uvs.md): voxel remesh, attribute transfer, quad retopology, manual retopology drawing on a target, UV seams, stack edits and `uvLayout`.
- [references/bake-paint-and-rig.md](references/bake-paint-and-rig.md): `bakeDetail` and `multiresBake` maps, `paintSurface` layers and mask generators, `show` sheet aiming, `flattenPaint`, and rigging from a skin graph or with multires.

Full guides: `meridian docs Sculpting`, `meridian docs Multires`, `meridian docs Remeshing`, `meridian docs UVEditing`, `meridian docs Baking`, `meridian docs SurfacePainting`, `meridian docs Grooming`, `meridian docs ModelingViews`, `meridian docs Modifiers` and `meridian docs Rigging`.
