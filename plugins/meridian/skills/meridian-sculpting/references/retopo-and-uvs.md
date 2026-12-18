# Remeshing, retopology and UV editing

Reference for voxel remeshing, quad retopology, drawing a cage on a target, and UV stack editing. The `jsonl` blocks run in order in one fresh project.

## Voxel remeshing and attribute transfer

- `remeshMesh` rebuilds one `source` or several placed `sources` (`{source, part, position, scale, yaw, pitch, roll}`) as a closed, manifold, outward-wound all-quad model.
- Give at most one of `size` (voxel metres), `resolution` (4...2048, default 128) or `faces` (8...1,048,576). Optional `sharpAngle` (degrees, omit for smooth sculpting skins), `project` (0...1), `smooth` (0...100), `adaptivity` (0...1), `symmetry` (`x`/`y`/`z`), `shell` (thickness for open sheets, at least 1.5 voxels; 0 treats everything as a closed skin), `transfer` (default true), `previewOnly`.
- The live stack modifier is `voxelRemesh` (uses `count` for `faces`, `angle` in radians for `sharpAngle`, `axis` for `symmetry`).
- `transferAttributes` copies `parts`, `uvs` and `edges` (sharp flags, creases, seams) from `source` to `target` within optional `distance` and `normalAngle` (degrees, default 60).

## Quad retopology

- `retopologizeMesh` produces a light quad cage whose loops follow curvature, creases, open borders and optional `guides` (`[{points, strength}]`).
- Give `quads` (6...120,000) or `edgeLength` (metres). Optional `adaptive` (0...1), `sharp` (default true), `sharpAngle` (degrees 3...180, default 40), `symmetry` (`x`/`y`/`z`), `symmetrySide` (`positive`, `negative`, `average`), `density` (per source vertex, 0.1...10), `transfer` (copy source UVs) or `unwrap` (generate UVs; never both).
- Set `"as": "shape"` to keep real quads as an editable shape (the default `"model"` writes a GLB of triangles with polygon-edge flags). Add `"target": true` (and optional `offset`) to keep the source as the retopology target.
- The live stack modifier is `quadRemesh` (`count`, `size`, `angle` in radians, `axis`, `sides`; selected edges become guides and selected faces/vertices get density multiplied by `amount`).

## Drawing a cage on a target

Attach a target with `retopologyTarget` (or `"target": true` on `retopologizeMesh`, or `retopology` on `shape`). While set, every created or moved vertex lands on the target raised by `offset` along its smooth normal, and `symmetry` keeps the cage mirrored with its center loop welded. UV edits (`seam`, `uv*`) do not re-mirror the cage, so you can unwrap and pack both halves without overlapping UVs while keeping the target attached, and marked seams survive symmetric geometry edits.

| Stack kind | Fields | Effect |
| --- | --- | --- |
| `drawFace` | `points` (3 or 4), or `uv`/`imagePixels`/`pixels` with `view` or `sheet` (+ optional `picture`), `limit`, `normal`, `part` | Add one quad or triangle; corners within `limit` snap to open vertices. |
| `drawStrip` | `points`, or `uv`/`imagePixels`/`pixels` (2...4,096) with `view` or `sheet` (+ optional `picture`), `amount` (width), `count` or `size`, `limit`, `normal` | Row of quads along a path. Cannot close on itself; use two strips or `extendLoop`. |
| `extendLoop` | `select` open edges, `amount` (total metres), `count` (1...64 rows), `limit` | Extrude quad rows outward along the surface; stops short of folds or the mirror plane. |
| `fillPatch` | `select` an open edge or `point` near a hole, optional `count` (2...5 sides) or `points` | Fill an even-edged border loop with quads only. |
| `relaxOnSurface` | `select` vertices (default all), `count` (1...1000, default 10), `amount` (0...1, default 0.5) | Even spacing in the tangent plane and re-snap; open borders and sharp/creased loops stay fixed. |

Check a cage with `retopologyInfo`: `allQuads`, `poles`, `poleCounts`, `openEdges`, `vertexDistance`, `distance`, `meanDistance`, `flippedCount` and `symmetric`. `retopologizeMesh` closes thin-ridge notches along the symmetry plane automatically and reports `closed`, `unclosedEdges`, `unclosedPlaces` and a `warning` whenever any opening remains (close leftovers with `fillPatch` or a strip). Remove the target with `{"op":"retopologyTarget","name":"...","clear":true}` (run `shapeEdits` `action: "apply"` first if picture-drawn entries remain).

## Retopology recipe

```jsonl
{"op":"generateForm","name":"Blob","triangleBudget":20000,"form":{"kind":"union","blend":0.06,"children":[{"kind":"sphere","radius":0.22},{"kind":"mirror","axis":"x","children":[{"kind":"capsule","from":[0.14,0.06,0],"to":[0.34,0.16,0],"radius":0.07,"radius2":0.04}]}]}}
{"op":"remeshMesh","name":"BlobVoxel","source":"Blob","faces":4000,"symmetry":"x","smooth":2}
{"op":"retopologizeMesh","name":"BlobCage","source":"Blob","quads":400,"symmetry":"x","as":"shape","target":true}
{"op":"shapeEdits","name":"BlobCage","action":"append","edits":[{"kind":"delete","select":{"kind":"nearest","element":"face","point":[0,0,0.22],"count":4}},{"kind":"extendLoop","select":{"kind":"boundary"},"amount":0.02,"count":1},{"kind":"fillPatch","point":[0,0,0.22]},{"kind":"relaxOnSurface","count":10}]}
{"op":"retopologyInfo","name":"BlobCage"}
```

## UV editing

UV edits are stack entries on a shape. To edit a model or mesh asset's UVs, wrap it in a shape first: `{"op":"shape","name":"s","kind":"mesh","source":"m"}`.

- **`seam`**: `mode` `mark` (default), `clear`, `islands` (mark existing UV breaks) or `sharp`. Seams survive `transform`, `subdivide`, `loopCut`, `extrude`, `inset`, `mirror`, `array`, `solidify`, `bevel` and `decimate`.
- **UV selectors**: `island` (`indices` or `of`), `uvBox` (`uvLow`, `uvHigh`, `element`), `seam`.

| Stack kind | Key fields | Effect |
| --- | --- | --- |
| `uvProject` | `mode` (`planar`/`box`/`cylinder`/`sphere`/`quads`), `normal`, `up`, `axis`, `pivot`, `point`, `fit`, `within` | Project coordinates; `quads` walks quad strips without crossing seams or sharp edges. |
| `uvUnwrap` | `mode` (`seams`/`charts`/`organic`, defaults to `seams` when any seam is marked), `pins`, `count` (relax 0...1000), `resolution`, `margin` | Unwrap and keep quads intact (`organic` places few seams along concave and less visible edges while respecting marked seams); packs automatically when unwrapping all faces with no pins. `shapeEdits` returns a `uv` summary (`islands`, `stretch`, `coverage`, `overlap`, `flipped`, `outside`). |
| `uvRelax` | `pins`, `count` (1...1000, default 20) | Lower symmetric Dirichlet stretch without flipping triangles. |
| `uvTransform` | `uvOffset`, `uvScale`, `uvRotation`, `uvPivot`, `mode` (`selection`/`islands`), `within` | Move, scale or rotate selected corners or whole islands. |
| `uvAlign` | `mode` (`u`/`v`/`auto`), `within` | Snap corners onto one line. |
| `uvStraighten` | `within` | Turn quad strips into rectangular grids or straighten edge chains. |
| `uvStitch` | `mode` (`island`/`average`) | Close seams; refuses if a closed shell loses its last seam or collapses to zero area. |
| `uvSplit`, `uvWeld` | `uvOffset` (`split`), `mode` (`vertices`/`point`) (`weld`), `within` | Separate faces into a new island or join coinciding corners. |
| `uvPack` | `mode` (`equal`/`keep`), `rotate` (`none`/`right`/`any`), `locked`, `tiles` (1...100), `resolution`, `margin` | Pack into 1 or more UDIM tiles along `u`. |
| `uvDensity` | `amount` (texels per metre), `resolution` | Scale islands in place; follow with `uvPack` `mode: "keep"` to avoid overlap. |

Inspect with `uvLayout` (`name`, `resolution`, `color`: `islands`/`stretch`/`angle`/`plain`, `checker`, `texture`, `highlight`, `islands`, `png`). Check `overlap`, `flipped`, `outside`, `coverage`, `densitySpread` and `stretch`.

```jsonl
{"op":"shape","name":"sleeve","kind":"cylinder","radius":0.1,"height":1,"segments":16,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.1,0,0]},"count":3}]}
{"op":"shapeEdits","name":"sleeve","action":"append","edits":[{"kind":"seam","select":{"kind":"sharp"}},{"kind":"seam","select":{"kind":"loop","of":[{"kind":"nearest","element":"edge","point":[0.1,0.125,0]}]}},{"kind":"uvUnwrap","count":10},{"kind":"uvPack","rotate":"any","margin":8}]}
{"op":"uvLayout","name":"sleeve","color":"stretch","checker":true,"islands":0,"png":"@renders/sleeve-uv.png"}
{"op":"previewAsset","name":"sleeve","shading":"uvCheck","views":["front","threeQuarter"],"width":512,"height":256,"png":"@renders/sleeve-check.png"}
```

Full guides: `meridian docs Remeshing` and `meridian docs UVEditing`.
