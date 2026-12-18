# Detail baking, surface painting and rigging handoff

Reference for `bakeDetail`, `multiresBake`, `paintSurface`, `paintStrokes`, `paintInfo`, `flattenPaint` and passing a sculpted character to rigging. The `jsonl` blocks run in order in one fresh project.

## Detail baking

`bakeDetail` casts rays from a cage around `low` to one or more `high` assets in their own model space (entity positions and rotations are ignored). `color`, `normal` and `orm` are always written and registered as `<name>/color`, `<name>/normal` and `<name>/orm` under `@textures/<name>`.

- **Extra `maps`**: `objectNormal`, `height` (16-bit grey, `0.5 + h / heightAmount`), `occlusion`, `curvature` (0.5 flat, light convex, dark concave), `cavity`, `thickness`, `bentNormal`, `position`, `id`, `roughness`, `metallic`, `emission`.
- **Key fields**: `size` (or `width`, `height`, 64...8192, default 1024), `samples` (1, 4, 16), `margin` (0...256, default 8), `cageDistance` (fixed) or `cageLimit` (automatic, default 1/10 of low diagonal), explicit `cage`, `hardEdges`, `match` (`all`/`name`/`number`), `matchedOcclusion`, `rays` (1...1024, default 64), `occlusionDistance`, `cavityDistance`, `thicknessDistance`, `curvatureRadius`, `bits` (8 or 16), `exr` (float EXR for `height`, `normal`, `objectNormal`, `bentNormal`, `position`, `emission`), `overwrite`, `previewOnly`.
- **Normal green**: Meridian expects `+v` (down the image). Leave `flipGreen` false for renders inside Meridian; enable it only when exporting to a tool expecting `+v` up.
- **Check the reply**: inspect `report.coverage`, `report.missed` (and `missedRegions`), `report.overlap` and `report.heightAmount`. High `missed` means `cageLimit` or `cageDistance` is too small.
- `multiresBake` takes the same baking fields with `name` (multires sculpt), `as` (output material key), `from` (default `maxLevel`) and `to` (default 0). `bakeDetail` can also read a multires sculpt by name at its active level.

## Layered 3D surface painting

- `paintSurface` creates or edits `@textures/<name>/paint.json`. `source`, `part`, `width` and `height` (256...8192, default 2048) are fixed at creation. Pass `normalMap: "<Bake>/normal"` so painted height combines onto the baked tangent normal map.
- **Channels**: `color`, `roughness`, `metallic`, `height` (-1...1, neutral 0, scaled by `heightScale` metres), `emission`, `occlusion`. Colors accept `"#rrggbb"` (sRGB) or linear `[r, g, b]`.
- **Layers** (bottom first, at most 64): `kind` `paint`, `fill` or `group` (nest up to 8 deep). Set `channels`, `opacity` (0...1), `blend` (`normal`, `multiply`, `add`, `subtract`, `screen`, `overlay`, `max`, `min`), `channelBlend`, `visible`, `mask`. Edit an existing stack with `remove`, `replace`, `add` (+ `group`) and `move` (`{layer, index, group}`).
- **Fills**: constant `values`, a registered `material` set, or an inline texture `graph` (`{nodes, outputs, size, seed}`). `projection`: `uv` (default), `box` (`sharpness` 1...64) or `plane` (`axis`).
- **Masks**: `base` (0...1, default 1), up to 16 `generators` folded in order, plus painted strokes (`paintStrokes` with `"mask": true`). Generator `kind`: `curvature`, `cavity`, `occlusion`, `facing`, `height`, `noise`, `part`, `map` (reads a registered texture such as `"Bake/occlusion"` or `"Bake/curvature"` with `channel`: `r`/`g`/`b`/`a`). Each generator applies `levels`, `gamma`, `blur` (metres, within one UV chart), `invert`, then `combine` (`multiply`/`add`/`subtract`). To hide part of a generated mask, paint `"tool": "paint", "mask": 0`; `"tool": "erase"` removes only painted mask strokes and reveals the generator again.
- **Strokes**: `paintStrokes` with `tool` (`paint`, `erase`, `blur`, `smudge`, `clone`), `brush` (`radius`, `strength`, `falloff`, `hardness`, `spacing` 0.02...100 radii, `symmetry`), `values`, `opacity`, optional `stamp` (`texture`, `channel`, `rotation`: `follow`/`fixed`/`seeded`, `angle`, `seed`) and `clone` offset. Set `"paintThrough": true` (optional `"depth"` in metres, default `2 * radius`) to paint onto back-facing surfaces behind the dab so thin horns, ears and fins can be covered from one side without painting across a thick body. Set `"dots": true` (incompatible with `curved`) to lay one separate dab at each point with no connecting line, for spots and scales (or raise `brush.spacing` above 2 radii for spaced dabs along a path).
- **Live preview and sheet aiming**: pass `show` on `paintSurface`, `paintStrokes` or `flattenPaint` with `previewAsset` fields plus optional `channel` (`color`, `roughness`, `metallic`, `occlusion`, `height`, `emission`, `normal`, or `mask:<layer>`). It draws from memory without flattening and returns `pictures`. Aim strokes with `uv` (normalized `0...1` with `view`, `preview`, or `sheet` + `picture`), `imagePixels` (whole-image `[x, y]` with `sheet`, or view pixels with `view`), or `pixels` (whole-image `[x, y]` with `sheet`, normalized `[u, v]` with `view` or `preview`).
- `flattenPaint` writes and registers `<name>/color`, `/normal`, `/orm` (and `/height`, `/emission` when written) for `put.material`. Pass `layers: ["..."]` to bake a layer's strokes into `.tiles` without rewriting the maps.

## Bake and paint recipe

```jsonl
{"op":"generateForm","name":"OrbHigh","triangleBudget":30000,"form":{"kind":"displace","amplitude":0.015,"frequency":10,"octaves":3,"seed":2,"children":[{"kind":"sphere","radius":0.25}]}}
{"op":"shape","name":"OrbLow","kind":"sphere","radius":0.25,"segments":24,"edits":[{"kind":"uvUnwrap"}]}
{"op":"bakeDetail","high":"OrbHigh","low":"OrbLow","name":"OrbBake","maps":["height","occlusion","curvature"],"size":256,"samples":1,"rays":16}
{"op":"paintSurface","name":"OrbPaint","source":"OrbLow","width":256,"heightScale":0.005,"normalMap":"OrbBake/normal","base":{"color":"#5a6354","roughness":0.7},"layers":[{"name":"moss","kind":"fill","channels":["color","roughness","occlusion"],"opacity":0.85,"fill":{"values":{"color":"#2e4522","roughness":0.9,"occlusion":0.5}},"mask":{"base":1,"generators":[{"kind":"map","map":"OrbBake/occlusion","channel":"r","invert":true,"levels":[0.1,0.7]},{"kind":"facing","direction":[0,1,0],"levels":[0.2,0.8]}]}},{"name":"edgeWear","kind":"fill","channels":["color","roughness"],"opacity":0.6,"fill":{"values":{"color":"#9c9888","roughness":0.45}},"mask":{"generators":[{"kind":"map","map":"OrbBake/curvature","channel":"r","levels":[0.55,0.85]}]}},{"name":"marks","kind":"paint"}]}
{"op":"paintStrokes","name":"OrbPaint","layer":"marks","strokes":[{"path":{"points":[[0,0.05,0.25],[0.12,0.08,0.21]],"curved":true},"brush":{"radius":0.025,"strength":1,"hardness":0.6,"symmetry":{"mirror":["x"]}},"values":{"color":"#c45a28","roughness":0.4,"height":0.3}}]}
{"op":"paintInfo","name":"OrbPaint"}
{"op":"flattenPaint","name":"OrbPaint"}
{"op":"put","name":"Orb","mesh":"OrbLow","material":"OrbPaint","position":[0,0.25,0]}
```

## Handing off to rigging

1. Keep the original `skin` shape in the scene (it stays tiny in the scene JSON). Call `{"op":"skeleton","name":"charBones","fromShape":"charSkin"}` to get one joint per point, named by `names`, with tip tails equal to each tip's radius. Note that `flatEnds` tips sit just outside the subdivided cap with an outward tail, which can leave that joint un-weighted; omit `flatEnds` on deforming joints or adjust the joint with `editSkeleton`.
2. Adjust any joint moved during sculpting with `editSkeleton` (`move`, `insert`, `mirror`, `tail`, `limit`).
3. Bind the retopologized, UV-mapped quad cage shape: `{"op":"bind","name":"charRig","shape":"charCage","skeleton":"charBones","weights":"heat","skinning":"dualQuaternion"}`. The binding is a model asset (`put` with `"mesh": "charRig"`, `"material": "CharPaint"`).
4. Inspect with `weights` and tune with `editWeights` (`smooth`, `prune`, `limit`).
5. For high-resolution displacement on a posed rig, append `{"kind":"multires","sculpt":"charMultires","level":1,"renderLevel":4}` as the last enabled edit on the bound shape. Skinning runs on the cage, and subdivision plus tangent-space displacement evaluate after skinning. Interactive draws above 524,288 vertices clamp down and bake a temporary normal map when the cage has UVs; offline renders (`render` and `renderJob`) evaluate `renderLevel`.
6. Continue in `meridian-animation` for `poseClip`, `poseStack`, `generateClip` and `exportAnimatedModel`, and in `meridian-film` for cameras, `cutscene` and path-traced shots.

Full guides: `meridian docs Baking`, `SurfacePainting`, `Multires` and `Rigging`.
