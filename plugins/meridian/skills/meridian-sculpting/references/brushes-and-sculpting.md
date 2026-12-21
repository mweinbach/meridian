# Brushes, multiresolution and dynamic topology

Reference for `sculptStrokes`, `sculptMask`, `sculptGroups`, `sculptFilter`, `sculptTransform`, `sculptExtract`, `sculptCompare`, `multires*` and dynamic topology operations. The `jsonl` blocks run in order in one fresh project.

## Brushes

`sculptStrokes` takes 1...256 entries of `{brush, stroke, path, ...}`. For additive brushes, one long straight pass reaches `depth * radius * strength` metres. `stroke` holds `radius` (or `pictureRadius` for pixel paths), `strength` (0...1, default 0.5), `falloff` (`smooth`, `sphere`, `root`, `sharp`, `linear`, `constant`), `hardness` (0...0.99), `spacing` (0.02...100 radii, default 0.2), `pressureRadius`, `pressureStrength` and `symmetry` (`mirror`, `radial`, `axis`, `pivot`).

| Brush | Effect | Notes |
| --- | --- | --- |
| `draw`, `drawSharp` | Raise along area normal; `drawSharp` makes a narrow ridge or cut | `depth` default 0.5 and 0.4 radii. |
| `clay`, `clayStrips` | Add up to a plane just above the area; `clayStrips` uses a turned square tip | `depth` 0.25; `accumulate` defaults true. |
| `layer` | Raise to one fixed height with a flat top | `depth` 0.25. |
| `inflate`, `blob` | Push along each vertex normal, or swell like a ball | `depth` 0.5; `blob` uses `pinch` 0...1. |
| `crease` | Cut a sharp valley and gather sides; `invert: true` pulls a sharp ridge | `depth` 0.4, `pinch` default 0.5. |
| `smooth` | Move vertices toward the mean of their neighbors | |
| `flatten`, `fill`, `scrape` | Move toward area plane, raise valleys only, or lower peaks only | `depth` shifts the plane. |
| `pinch` | Draw vertices toward the stroke; `invert: true` spreads them | |
| `grab`, `elastic` | Drag what the first sample covered; `elastic` reaches 3 radii and preserves volume | Take `move` or `pull` (strength defaults to 1); `volume` 0...1 for `elastic`. |
| `snakeHook` | Pull material out along the path | Use with dynamic topology or forms for long thin parts. |
| `nudge`, `thumb` | Push or smear along the surface | |
| `twist` | Turn the area about its normal along travel | `turn` in ±6.3 rad per radius (default 1). |
| `mask`, `group` | Paint mask (0 free, 1 held) or face group number | `invert` erases mask or paints group 0. |
| `restore` | Return toward the sculpt's saved or post-remesh form | Not an arbitrary undo; use `sculptUndo` for that. |
| `simplify` | Refine, coarsen and flip triangles toward `detail` without moving vertices | Dynamic topology only; uses `detail` and `strength`. |
| `cloth` | Local deterministic XPBD cloth stretch/bend relaxation and pinch/drag wrinkling | Respects masks, `groups`, `symmetry` and `falloff`. |

Common per-stroke flags: `invert`, `autosmooth` (0...1), `accumulate`, `frontOnly` (protects the back of thin walls), `connected` (reaches only topology joined within radius), `sameGroup` (stays inside the first dab's face group), `holdBorders`, `groups`, `pressureCurve` (0.25...4), and `alpha` (`texture`, `rotation`: `fixed`/`travel`/`random`, `angle`, `seed`, `tile`, `middle` 0...0.95).

## Filters, masks, groups and transforms

- **`sculptFilter`**: `filter: {kind, strength (0...1), count (1...200), groups, distance, size, octaves (1...8), seed}`. Kinds: `smooth` (shrinks slightly), `volumeSmooth` (preserves volume), `relax` (evens spacing along the surface), `sharpen`, `inflate`, `noise`, `sphere`, `flattenFacets` (planarizes regions into crisp facets).
- **`sculptMask`**: `mask: {kind, combine (replace|add|subtract|multiply), invert, ...}`. Kinds: `fill` (`value`), `clear`, `invert`, `blur`/`sharpen`/`grow`/`shrink` (`count` 1...200), `select` (`selector`), `gradient` (`from`, `to`), `normal` (`direction` or `view`/`preview`, `angle`), `cavity` (`strength` negative for ridges), `group` (`groups`), `lasso` (`outline`/`uv`/`imagePixels`/`pixels` with `lens`/`view`/`preview`/`sheet`, `frontOnly`).
- **`sculptGroups`**: `groups: {kind, group, angle, count, from}` with kinds `parts`, `shells`, `mask`, `flood`, `grow`, `shrink`, `set`. Session visibility: `hide`, `show`, `isolate`, `showAll`. Hidden groups are skipped by previews, raycasts and edits without explicit `groups`.
- **`sculptTransform`**: `transform: {move, axis, angle, scale, pivot, groups}`. Moves only unmasked vertices (scaled by `1 - mask`).
- **`sculptExtract`**: `as`, optional `path`, `thickness` (0 sheet, positive outward, negative inward closed shell), `subdivide` (0...6).
- **`sculptSymmetrize`**: `axis` (`x`/`y`/`z`), `keep` (`positive`/`negative`), `pivot`.
- **`sculptCompare`**: `reference` (`.png` path or texture key), `view` (default `front`), `background`, `tolerance` (0...1), `fit`, `size` (64...1024), `gaps` (0...32), `png`. Keeps the view as `compare` so the next stroke can aim with `preview: "compare"`.

## Masks, groups, extract and dynamic topology recipe

```jsonl
{"op":"sculptCreate","name":"puck","form":{"kind":"sphere","radius":0.12},"resolution":28}
{"op":"sculptMask","name":"puck","mask":{"kind":"normal","direction":[0,1,0],"angle":0.9}}
{"op":"sculptGroups","name":"puck","groups":{"kind":"mask","group":1}}
{"op":"sculptExtract","name":"puck","as":"puckCap","thickness":0.015}
{"op":"sculptMask","name":"puck","mask":{"kind":"clear"}}
{"op":"sculptDynamicTopology","name":"puck","enabled":true,"symmetry":{"mirror":["x"]}}
{"op":"sculptStrokes","name":"puck","symmetry":{"mirror":["x"]},"detail":{"sizing":"constant","size":0.012,"mode":"both"},"strokes":[{"brush":"snakeHook","stroke":{"radius":0.04,"strength":0.95,"spacing":0.15},"path":{"points":[[0.055,0.085,0.01],[0.095,0.16,-0.02]],"curved":true}},{"brush":"simplify","stroke":{"radius":0.035,"strength":1},"detail":{"sizing":"constant","size":0.018,"mode":"coarsen"},"path":{"points":[[0.055,0.085,0.01]]}}]}
{"op":"sculptDetailFlood","name":"puck","size":0.014,"mode":"refine","passes":1,"symmetry":{"mirror":["x"]}}
{"op":"sculptTrim","name":"puck","box":[[0,0.82],[1,1]],"view":"front","orthographic":true,"detail":0.014}
{"op":"sculptDynamicTopology","name":"puck","enabled":false}
```

Key `detail` fields: `sizing` (`constant` metres, `relative` share of brush radius, or `perDab`), `size`, `mode` (`refine`, `coarsen`, `both`), `timing` (`before`, `after`, `both`), `collapseRatio` (`0.1...0.49`, default `0.4`). Turning dynamic topology off compacts dead slots back into a plain triangle sculpt; dropped UVs do not return unless you undo entry.

## Multiresolution sculpting

Multires stores a base `PolyMesh` cage (level 0) and up to 8 Catmull-Clark levels (16,777,216 vertex limit; a 6,000-quad cage reaches level 5). Each level `k >= 1` stores `Float32` displacements in the smooth surface's tangent frame, so edits at a coarse level move fine detail with them without shearing.

- `multiresCreate`: from `shape`, `mesh`, `model` (+ `part`) or `sculpt`. Pass `levels` (0...8), `unsubdivide` (1...8 on an already-subdivided manifold all-quad mesh), or `source` (plus `maxDistance`, `normalAngle`, `includeBase`, `project`, `smooth`) to reproject a dense sculpt onto the new hierarchy.
- Pass `level` (`0...maxLevel`) on `sculptStrokes`, `sculptFilter`, `sculptMask`, `sculptGroups` and `sculptTransform`, or switch with `multiresLevel`.
- `multiresApplyBase` pulls the level-0 cage toward the sculpted surface while preserving the finest level.
- `multiresDeleteHigher` drops levels above the active one; `multiresDeleteLower` bakes the active level into level 0 (must fit within 2,097,152 triangles).
- `multiresReproject` projects a dense `source` progressively from coarse to fine.
- `multiresExport` writes one level as a `shape` or `.obj` `mesh`.
- `multiresBake` bakes `from` a high level `to` a low level (default `maps: ["height"]`, always adds `color`, `normal`, `orm`).

```jsonl
{"op":"shape","name":"mrCage","kind":"box","radius":0.1,"height":0.2,"edits":[{"kind":"unwrap"}]}
{"op":"multiresCreate","name":"mrClay","shape":"mrCage","levels":3}
{"op":"sculptStrokes","name":"mrClay","level":3,"strokes":[{"brush":"draw","stroke":{"radius":0.05,"strength":0.8},"path":{"points":[[0,0.1,0]]}}]}
{"op":"multiresLevel","name":"mrClay","level":1}
{"op":"sculptStrokes","name":"mrClay","strokes":[{"brush":"inflate","stroke":{"radius":0.12,"strength":0.3},"path":{"points":[[0.1,0,0]]}}]}
{"op":"multiresSubdivide","name":"mrClay"}
{"op":"multiresApplyBase","name":"mrClay"}
{"op":"multiresInfo","name":"mrClay"}
{"op":"multiresBake","name":"mrClay","as":"MrMaps","from":4,"to":0,"size":128,"samples":1}
{"op":"multiresExport","name":"mrClay","as":"mrLow","level":1,"kind":"shape"}
```

Full guides: `meridian docs Sculpting` and `meridian docs Multires`.
