# Baking detail

A detail bake moves what a dense model has onto the texture layout of a light one. Rays leave a cage around the light model, find the dense surface and write what they find into maps: the dense model's normals as a tangent-space normal map, its distance from the light surface as a height map, how open each point is as occlusion, and more. The light model then draws with those maps and looks close to the dense one at a fraction of the triangles.

The bake is one engine function, `DetailBake.bake`. The agent operation `bakeDetail` and the Studio Bake panel both call it, write the maps the same way and register them as a material set, so `put` with `"material": name` draws a model with them.

Every example below runs as agent operations. Use them with `meridian call`, a JSONL script or the MCP tools. The repository test `BakingDocTests` runs each block in this file.

## A rock from a million triangles

```jsonl
{"op":"generateMaterial","name":"Stone","pattern":"granite","size":256,"heightMap":true}
{"op":"generateMesh","name":"Rock","form":"sphere","radius":0.5,"segments":512,"rings":256,"heightMap":"Stone/height","displacement":0.04}
{"op":"generateMesh","name":"RockLow","form":"sphere","radius":0.5,"segments":32,"rings":16}
{"op":"bakeDetail","high":"Rock","low":"RockLow","name":"RockBake","maps":["height","occlusion","curvature"],"size":512,"rays":32,"previewOnly":true}
{"op":"bakeDetail","high":"Rock","low":"RockLow","name":"RockBake","maps":["height","occlusion","curvature"],"size":512,"rays":32}
{"op":"put","name":"boulder","mesh":"RockLow","material":"RockBake","position":[0,0.5,-2]}
```

`generateMaterial` makes a granite set with a 16-bit height map. The first `generateMesh` displaces a sphere of 261,120 triangles by that map, up to 2 cm in and out. The second is a plain sphere of 960 triangles with the same radius and its own UVs. Both sit at the origin of their own model space, which is where a bake reads them.

The preview checks every field, key and path and predicts the cost without baking: 48.6 MB at the peak, 8.85 million rays and about half a second. The bake then writes six PNG files and a `bake.json` record to `@textures/RockBake` and registers them as `RockBake/color`, `/normal`, `/orm`, `/height`, `/occlusion` and `/curvature`. Its reply reports that the charts cover 94.1% of the image, no texel was missed and no UVs overlap. The height map's 0 and 1 stand for ±15.5 mm along the light normal (`heightAmount` 0.0311 m), and the bake traced 8.88 million rays in 0.42 s. The last line draws the light sphere with the baked set.

![The dense rock, the plain sphere and the plain sphere with its bake](Previews/Baking/Rock.png)

Left to right, in the software renderer: the dense model with a million triangles (segments 1024, rings 512), the light model without maps, and the light model with a 1024 × 1024 bake of color, normal, ORM, height and occlusion. The baked sphere shows the same granite relief as the dense one; only the outline stays round.

## Files for other tools

```jsonl
{"op":"bakeDetail","high":"Rock","low":"RockLow","name":"RockExport","maps":["height","objectNormal","position"],"size":256,"samples":16,"bits":16,"exr":["height","normal"],"flipGreen":true}
```

Here the height and tangent normals go to 32-bit float OpenEXR files, and the other linear maps are 16-bit PNGs. `flipGreen` stores normal green toward the top of the image, for tools that read it that way. Meridian's own renderers read the default, so do not set it for maps you draw in Meridian. Sixteen samples per texel smooth chart edges and detail finer than a texel.

## Maps

| Map | Channels | What a texel holds |
| --- | --- | --- |
| `color` | sRGB | the dense model's base colour times its albedo map at the hit |
| `normal` | RGB | the dense normal in the light model's tangent frame, × 0.5 + 0.5; green along +v (down the image) |
| `orm` | RGB | packed occlusion (1 when not baked), roughness and metalness, the layout `put` reads |
| `objectNormal` | RGB | the dense normal in model space, × 0.5 + 0.5 |
| `height` | grey, 16-bit | 0.5 + h / `heightAmount`, h the signed distance from the light surface to the dense one along the light normal |
| `occlusion` | grey | the share of cosine-weighted hemisphere rays that leave without a hit within `occlusionDistance` |
| `curvature` | grey | 0.5 + 0.5 × mean curvature × `curvatureRadius`: convex is lighter, concave darker, flat 0.5 |
| `cavity` | grey | like occlusion with the short `cavityDistance`, so only creases and pits darken |
| `thickness` | grey | the mean distance rays travel inside the dense model before leaving it, over `thicknessDistance` |
| `bentNormal` | RGB | the mean unblocked direction in the tangent frame, × 0.5 + 0.5 |
| `position` | RGB | the hit point scaled into the dense model's bounds, reported as `positionBounds` |
| `id` | sRGB | a flat colour per dense part or material, listed in `identities` |
| `roughness`, `metallic` | grey | the dense material's factor times its ORM map |
| `emission` | sRGB | the dense material's emission times its emission map; values above 1 need `exr` |

`color`, `normal` and `orm` are always made, because a material set needs them. The height map works as a `displace` texture with midlevel 0.5 and amount `heightAmount`, and with `generateMesh` displacement of `heightAmount` per unit.

## Fields

| Field | Range | Default | Meaning |
| --- | --- | --- | --- |
| `high` | key or array of keys | required | the dense mesh, shape or model assets, baked together |
| `low` | key | required | the light mesh, shape or model with UVs; every part bakes into one image. A model whose UVs cover no area, such as a form made without `unwrap`, is refused |
| `name` | text without `/` | required | the set's key; maps register as `<name>/<map>` |
| `maps` | names above | none | extra maps beyond `color`, `normal` and `orm` |
| `size` | 64...8192 | 1024 | square size in pixels |
| `width`, `height` | 64...8192 | `size` | each side on its own; non-square is fine |
| `samples` | 1, 4 or 16 | 4 | rays per texel, on a fixed grid inside the texel |
| `margin` | 0...256 texels | 8 | how far each chart's edge texels spread outward |
| `cageDistance` | above 0 to 1,000,000 m | automatic | push the cage out this far everywhere |
| `cageLimit` | above 0 to 1,000,000 m | a tenth of the light model's diagonal | for the automatic cage: dense detail farther than this is not reached |
| `cage` | mesh or model key | none | an explicit cage with the light model's vertices and triangles, moved outward |
| `hardEdges` | boolean | false | rays follow each corner's own normal and part at hard edges |
| `match` | `all`, `name`, `number` | `all` | which dense parts a light part reads: all, the same material name, or the same part index |
| `matchedOcclusion` | boolean | false | only the matched dense parts block occlusion, cavity and thickness rays |
| `rays` | 1...1024 | 64 | hemisphere rays per texel for occlusion, cavity, thickness and bent normals |
| `occlusionDistance` | above 0 to 1,000,000 m | a quarter of the dense diagonal | occlusion ray length |
| `cavityDistance` | above 0 to 1,000,000 m | a fiftieth of the dense diagonal | cavity ray length |
| `thicknessDistance` | above 0 to 1,000,000 m | a quarter of the dense diagonal | thickness ray length |
| `curvatureRadius` | above 0 to 1,000,000 m | 1% of the dense diagonal | the radius of curvature that reads as full white or black |
| `flipGreen` | boolean | false | normal green toward the top of the image |
| `identity` | `part`, `material` | `part` | what one `id` colour stands for |
| `bits` | 8 or 16 | 8 | PNG depth of the linear maps; `height` is always 16, colour maps always 8 |
| `exr` | `height`, `normal`, `objectNormal`, `bentNormal`, `position`, `emission` | none | write these as 32-bit float OpenEXR |
| `path` | project path | `@textures/<name>` | the folder the files go to |
| `overwrite` | boolean | false | replace differing files; identical files are left alone |
| `previewOnly` | boolean | false | check everything and predict `predictedBytes`, `predictedRays` and `predictedSeconds` |

The reply holds the maps, the registered assets and a `report`: `coverage` (the share of texels a chart covers), `missed` and `missedRegions` (covered texels whose ray found nothing, with the UV box of the largest groups), `overlap` and `overlapRegions` (texels two triangles claim), `heightRange` and `heightAmount`, `cageOffsets` (the smallest and largest automatic offset), `rays` and `seconds` for each stage. A refusal changes nothing: every key, path and value is checked before the bake starts.

In Studio, select a mesh or model object and press **Bake detail onto this…** in its Geometry section. Tick the dense objects, the maps and the size, and set the cage. The cage shows as an orange outline over the object and follows every change. **Bake** runs on a worker thread with a progress bar and **Cancel**. When it finishes, the set is registered and, unless you untick it, put on the object, as one step you can undo.

## How it works

The light and dense parts are concatenated into two surfaces. Each distinct set of dense parts a light part may read, by `match`, gets one bounding volume tree (`SurfaceTree`), built once and shared.

**Cage.** Each light vertex gets a direction and an offset. The direction is the angle-weighted mean of the normals of every corner at that position, so rays stay continuous across hard edges and UV seams; with `hardEdges` it is the corner's own normal. The automatic offset finds how far the dense surface stands outside the light one: each dense vertex is projected onto the nearest light triangle within `cageLimit`, each light vertex onto the nearest dense point, and the largest distance reaching a vertex, × 1.15 plus a small floor, becomes its offset. Three smoothing passes let a vertex take half of its neighbours' mean when that is larger, so the cage has no dents. A ray starts at the cage point above the light point and travels inward twice the offset. It takes the first front-facing hit, or the first hit of either side when none faces it.

**Raster.** Each light triangle is rasterized in its UVs at the sample points of every texel. An edge shared by two triangles is evaluated from the same end in both, so each sample belongs to exactly one of them. Where triangles overlap in UV space, the lower triangle number wins and the texel counts as overlapping. Triangles with a UV area but almost no area in space are skipped, since their tangent frame is undefined. The image is traced in bands of four rows across all cores; a band reads one immutable copy of the bake's state and writes only its own rows, so the result does not depend on the thread count.

**Tangent frame.** For each light triangle, dP/du and dP/dv come from its positions and UVs. At a sample, the tangent is dP/du with the interpolated normal's component removed; the bitangent is normal × tangent, turned to agree with dP/dv, so mirrored charts flip it. This is the frame the Metal and software renderers rebuild per pixel and the frame a GLB without tangents implies, so a baked normal shades back to the dense normal. `DetailBakeTests` shades each map back through that frame and compares it with the dense normals: within 0.05° on a hard-edged box from a rounded one, 1° across a mirrored chart, and 0.35° on average on a displaced sphere. `DetailBakePictureTests` renders the three models of a finer bumpy sphere and finds the mapped light model 5.6 times closer to the dense one than the plain light model.

**Hemisphere.** Occlusion, cavity, thickness and bent normals cast `rays` cosine-weighted directions from a fixed spiral set, turned about the dense normal by an angle hashed from the texel position. The pattern varies from texel to texel without randomness, so the same input gives the same bytes.

**Fill.** Texels whose rays missed and empty texels within `margin` of a chart take the value of the nearest baked texel, found by jump flooding with ties broken toward the lower texel index. Covered texels are never changed, so one chart's margin cannot write over another chart; an empty texel between two charts takes the nearer one. Texels farther out get a neutral value: flat normal, height 0.5, occlusion 1.

## Measured costs

On an Apple M5 Ultra with 36 cores (12 performance, 24 efficiency), release build, from a displaced sphere of 1,046,528 triangles onto one of 3,968:

| Bake | Rays | Total | Trace | Build | Fill |
| --- | --- | --- | --- | --- | --- |
| 4096 × 4096 normal and height, 1 sample | 16.3 M | 1.23 s | 0.69 s | 0.33 s | 0.18 s |
| 4096 × 4096 normal and height, 4 samples | 65.0 M | 2.48 s | 1.94 s | 0.32 s | 0.19 s |
| 4096 × 4096 occlusion with 64 rays, 1 sample | 1.06 G | 40.4 s | 39.9 s | 0.31 s | 0.25 s |
| 1024 × 1024 color, normal, ORM, height, occlusion (64 rays), 4 samples, onto 960 triangles | 67.0 M | 4.97 s | 4.48 s | 0.42 s | 0.04 s |
| The worked example above, 261,120 triangles, 512 × 512 | 8.88 M | 0.42 s | 0.33 s | 0.07 s | 0.01 s |

Hemisphere rays cost 1.4 to 2.5 core-microseconds each against a million triangles; a single core traces about 1.3 million primary rays a second. Memory peaks at four bytes per texel per channel of every map, nine bytes per texel for the fill, and the trees, which the estimate counts at 120 bytes per dense triangle: 48.6 MB for the example, about 2.3 GB for a 4096 × 4096 bake of all fifteen maps. `previewOnly` predicts both from the same rates and from the light model's UV area; it lands within a factor of two of the measured time.

## Limits

- Models are read at rest in their own model space. Object positions, rotations and scales in the scene are not applied, so build the dense and light models on top of each other there. Skinned models bake in their bind pose.
- The normal map is exact for any rotation and uniform scale of the drawn object. A non-uniform scale changes the tangent frame the renderer rebuilds, and the shaded normal drifts from the dense one.
- Meridian reads normal green along +v, down the image. `flipGreen` writes the other convention for other tools; Meridian then shades those maps upside down in green.
- Each sample keeps the first hit along its cage ray. Where dense parts nest, such as a button on a shirt, use `match` and `matchedOcclusion` to pick which parts a light part sees.
- Overlapping UVs keep the lower triangle's value. Mirrored charts are right for tangent normals, height and colour, but occlusion, position and other object-space maps then show one side's values on both.
- `heightAmount` is chosen per bake from the largest distance found, so heights from two bakes do not share a scale unless their reported amounts match.
- Missed texels are filled from their neighbours; check `missed` and `missedRegions`, and raise `cageLimit` or `cageDistance` when they are large.
- Colour, roughness, metallic and emission transfers read the dense model's maps at full resolution without filtering across the texel, so a dense texture much finer than the bake can alias. Emission above 1 needs `exr`.
- An explicit `cage` must have the light model's parts, vertex counts and triangles in the same order.
- The bake runs on the CPU only.
