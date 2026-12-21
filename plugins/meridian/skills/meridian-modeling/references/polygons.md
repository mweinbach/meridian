# Polygon modeling and mesh tools

Use a `shape` with an `edits` stack for props you would box-model by hand: furniture, panels, brackets, anything with deliberate edges. Use the one-shot mesh tools to cut, mend, lay out and lighten a mesh once and keep the result as a new model.

## How a stack runs

`shape` builds a primitive (`box`, `cylinder`, `sphere`, `torus`, `plane`, `lathe`, `extrude` and more), welds it into quads and n-gons, then runs each edit in order. Each edit's `select` is resolved against the mesh the steps before it produced, so a selector is a saved query, not a list of indices. The stack is saved with the scene and rebuilt on load. Change an early step, such as the box size, and every later step runs again on the new geometry.

`radius` on a `box` is half its width and `height` its full height, so `{"kind":"box","radius":0.5,"height":1}` is a 1 m cube centred on the origin.

Change a stack later with `shapeEdits` (`append`, `insert`, `replace`, `remove`, `disable`, `enable`, `apply`). Check any step with `shapeTopology`: `upTo` stops after that many edits, and `select` resolves a selector on the result so you can see what it picks before an edit uses it.

## Selectors

| kind | Picks |
| --- | --- |
| `normal` with `direction`, `angle` | Faces facing that way, within `angle` radians (default 0.0175). The usual way to pick a side. |
| `box` with `low`, `high`, `element` | Vertices, edge midpoints or face centroids inside the box. Default element `vertex`. |
| `nearest` with `point`, `count`, `element` | The elements closest to a point. Good for "the edge on this side". |
| `sharp` with optional `angle` | Edges flagged sharp, or bent more than `angle`. Primitives arrive with their hard edges flagged. |
| `boundary` | Open edges, such as the rim left by `delete`. |
| `loop`, `ring`, `linked`, `grow`, `shrink` with `of` | Topology from another selector. |
| `union`, `intersect`, `subtract`, `invert` with `of` | Set operations. |
| `index`, `part`, `coplanar`, `all` | By number (fragile), by material part, by flat region, everything. |

## Edits

The everyday ones: `bevel` (`amount`, `count`, `profile`), `inset` (`amount`, `depth`), `extrude` (`amount`, `mode` `region` or `individual`), `loopCut` (`count`), `transform` (`scale`, `rotation`, `offset`, `pivot`), `delete`, `bridge` (`count` rows), `mirror` (with optional `clip`), `array` (`linear`, `radial`, `fit`, `path`, `startCap`, `endCap`), `solidify` (`side`, `even`, `rim`), `crease` (`amount` 1 holds an edge through subdivision) and `subdivide` (`count` Catmull-Clark levels, 1 to 6). Modifiers that also live in the stack: `boolean`, `decimate` (optional `quads`), `repair`, `unwrap`, `limitedDissolve`, `voxelRemesh`, `quadRemesh`, `multires`, `spin` (`duplicate`, `autoMerge`), `extrudeAlong`, `extrudeAlongPath` (`curve`, `steps`, `twist`, `taper`), `screw`, `deform` (`bend`, `twist`, `taper`, `stretch`, `shear`), `displace`, `shrinkwrap`, `smooth`, `lattice`, `curveDeform`, `cast`, `wireframe`, `weld`, `weightedNormals`, `edgeSplit`, `mask` and `selection` (saved for the `named` selector). UV entries (`seam`, `uvProject`, `uvUnwrap`, `uvRelax`, `uvTransform`, `uvAlign`, `uvStraighten`, `uvStitch`, `uvSplit`, `uvWeld`, `uvPack`, `uvDensity`) and retopology entries (`drawFace`, `drawStrip`, `extendLoop`, `fillPatch`, `relaxOnSurface`) run in the same stack; see `meridian-sculpting` for their full tables and `remeshMesh`, `transferAttributes`, `retopologizeMesh` and `uvLayout`. `shapeModifiers` lists every kind with its fields.

## Recipes

These run in order in one empty project.

**A chair from one slab, and a mug with a bridged handle.** The seat is a 44 cm slab. Two loop cuts make a 5 × 5 grid, the four corner cells underneath extrude into legs, and the back row on top rises into the backrest. The mug starts as a 16-sided cylinder: the top is inset and pushed down to hollow it, two faces on the side are extruded, turned to face each other, deleted, and the two open loops are bridged into a handle. Creases keep the rim and base while two levels of subdivision round the rest.

```jsonl
{"op":"generateEnvironment","name":"Day","width":1024,"sky":{"turbidity":3},"sun":{"elevation":40,"azimuth":-140,"inImage":false},"ground":{"color":[0.3,0.28,0.25]}}
{"op":"environment","skyLight":{"map":"Day"},"sunDirection":[-0.492,0.643,0.587],"sunColor":[5.55,4.3,3.3],"fogDensity":0}
{"op":"put","name":"Floor","position":[0,-0.05,0],"scale":[30,0.1,30],"color":[0.2,0.19,0.18],"roughness":0.9}
{"op":"generateMaterial","name":"Oak","pattern":"weatheredTimber","size":512,"seed":8,"wear":0.15}
{"op":"shape","name":"Chair","kind":"box","radius":0.22,"height":0.04,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0,0.02,0.22]},"count":4},{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.22,0.02,0]},"count":4},{"kind":"extrude","mode":"individual","select":{"kind":"union","of":[{"kind":"nearest","element":"face","point":[0.18,-0.02,0.18]},{"kind":"nearest","element":"face","point":[-0.18,-0.02,0.18]},{"kind":"nearest","element":"face","point":[0.18,-0.02,-0.18]},{"kind":"nearest","element":"face","point":[-0.18,-0.02,-0.18]}]},"amount":0.42},{"kind":"extrude","select":{"kind":"box","element":"face","low":[-1,0.01,-1],"high":[1,0.03,-0.15]},"amount":0.45},{"kind":"bevel","select":{"kind":"sharp","angle":0.5},"amount":0.004}]}
{"op":"shapeTopology","name":"Chair","select":{"kind":"normal","direction":[0,-1,0]}}
{"op":"put","name":"Chair","mesh":"Chair","position":[0,0.44,0],"yaw":-0.5,"material":"Oak","uv":{"projection":"box","scale":[2,2]}}
{"op":"shape","name":"Cup","kind":"cylinder","radius":0.04,"height":0.1,"segments":16,"edits":[{"kind":"loopCut","select":{"kind":"nearest","element":"edge","point":[0.04,0,0]},"count":3},{"kind":"inset","select":{"kind":"normal","direction":[0,1,0]},"amount":0.005},{"kind":"extrude","select":{"kind":"shrink","of":[{"kind":"normal","direction":[0,1,0]}]},"amount":-0.09},{"kind":"extrude","select":{"kind":"union","of":[{"kind":"box","element":"face","low":[0.03,0.026,-0.01],"high":[0.05,0.049,0.01]},{"kind":"box","element":"face","low":[0.03,-0.049,-0.01],"high":[0.05,-0.026,0.01]}]},"amount":0.03},{"kind":"transform","select":{"kind":"box","element":"face","low":[0.06,0.026,-0.01],"high":[0.08,0.049,0.01]},"rotation":[0,0,-1.5708],"pivot":[0.0685,0.025,0]},{"kind":"transform","select":{"kind":"box","element":"face","low":[0.06,-0.049,-0.01],"high":[0.08,-0.026,0.01]},"rotation":[0,0,1.5708],"pivot":[0.0685,-0.025,0]},{"kind":"delete","select":{"kind":"box","element":"face","low":[0.06,-0.03,-0.01],"high":[0.1,0.03,0.01]}},{"kind":"bridge","select":{"kind":"boundary"},"count":2},{"kind":"crease","select":{"kind":"union","of":[{"kind":"box","element":"edge","low":[-1,0.049,-1],"high":[1,0.051,1]},{"kind":"box","element":"edge","low":[-1,-0.051,-1],"high":[1,-0.049,1]}]},"amount":1},{"kind":"subdivide","count":2}]}
{"op":"shapeTopology","name":"Cup","upTo":8}
{"op":"put","name":"Cup","mesh":"Cup","position":[0.04,0.51,0.06],"yaw":2.2,"color":[0.08,0.2,0.3],"roughness":0.2}
{"op":"render","width":640,"height":360,"backend":"metal","viewpoint":{"position":[1.2,0.95,1.3],"lookAt":[0.02,0.42,0],"fovY":0.6},"png":"@renders/chair.png"}
```

The query on the chair finds 25 downward faces: the two loop cuts split the underside into a 5 by 5 grid, and the four corner cells became the feet. A selection works on faces, so plan your cuts before you pick. After eight steps the cup is one closed shell with Euler characteristic 0, the sign of exactly one handle.

**A block that follows its cutter, and a rope sheave cut once.** A `boolean` entry keeps the cut live: rebuild the cutter and the block rebuilds with it. `booleanMesh` instead bakes the result into a new model, which `unwrapMesh` then lays out and `decimateMesh` lightens.

```jsonl
{"op":"shape","name":"Cutter","kind":"box","radius":0.5,"height":1}
{"op":"shape","name":"Block","kind":"box","radius":0.5,"height":1,"edits":[{"kind":"boolean","mode":"difference","operand":"Cutter","offset":[0.5,0.5,0.5]},{"kind":"bevel","select":{"kind":"sharp"},"amount":0.02,"count":2}]}
{"op":"shapeTopology","name":"Block","upTo":1}
{"op":"shape","name":"Cutter","kind":"box","radius":0.35,"height":0.7}
{"op":"shapeTopology","name":"Block","upTo":1}
{"op":"put","name":"Block","mesh":"Block","position":[-1.2,0.5,0],"color":[0.12,0.13,0.15],"roughness":0.45}
{"op":"shape","name":"Blank","kind":"cylinder","radius":0.5,"height":0.3,"segments":96}
{"op":"shape","name":"Bore","kind":"cylinder","radius":0.12,"height":1,"segments":48}
{"op":"shape","name":"Groove","kind":"torus","radius":0.5,"thickness":0.09,"segments":96}
{"op":"booleanMesh","name":"Bored","operation":"difference","a":"Blank","b":"Bore"}
{"op":"booleanMesh","name":"Sheave","operation":"difference","a":"Bored","b":"Groove","merge":true}
{"op":"inspectMesh","source":"Sheave"}
{"op":"unwrapMesh","name":"SheaveUV","source":"Sheave","method":"angle","angle":40,"resolution":1024}
{"op":"decimateMesh","name":"SheaveLOD","source":"SheaveUV","ratio":0.25}
{"op":"generateMaterial","name":"Brushed","pattern":"brushedMetal","size":512}
{"op":"put","name":"Sheave","mesh":"SheaveUV","material":"Brushed","position":[0.4,0.5,-1.4],"roll":1.5708,"yaw":0.4}
{"op":"render","width":640,"height":360,"backend":"metal","viewpoint":{"position":[1.6,1.6,1.6],"lookAt":[-0.4,0.45,-0.7],"fovY":0.6},"png":"@renders/cuts.png"}
```

The notch first takes 0.125 m³ out of the block (volume 0.875, 9 faces). With the cutter rebuilt at 0.7 m, the same stack gives 0.957125, still 9 faces. The sheave is closed with Euler characteristic 0 and 0.185 m³. Its coordinates, inherited from three shapes, overlap over 80 percent of the texture until `unwrapMesh` cuts 10 charts with no overlap.

**Mend a broken surface.** A tetrahedron with one face missing, one wound backwards and one repeated.

```jsonl
{"op":"writeMesh","name":"Scan","positions":[[0,0,0],[1,0,0],[0,1,0],[0,0,1]],"indices":[0,2,1,0,3,1,0,3,2,0,2,1]}
{"op":"repairMesh","name":"Mended","source":"Scan"}
{"op":"inspectMesh","source":"Mended"}
```

The reply reports `removedDuplicates: 1`, `flippedTriangles: 1` and `filledHoles: 1`, and the result is closed with a volume of 1/6 m³. Non-manifold edges are counted but left alone; decide yourself what the surface should be.

## Which cut to use

- A `boolean` stack entry for a cut you may still change. It merges the cut back into clean polygons, so later `bevel` and `inset` edits work on it.
- `booleanMesh` for a cut you will not change, or between models that are not shapes. It leaves the cut faces as triangles.
- `generateForm` `subtract` with a `blend` for soft, filleted cuts on organic forms.

## Mistakes and what the engine says

| Message or symptom | Fix |
| --- | --- |
| `Edit 0 (bridge): Bridge needs edges on exactly two open loops with equal edge counts` | Delete faces first so there are two open loops, and give them the same number of edges. |
| `Edit 0 (part): face 9 does not exist; the mesh has 6` | An `index` selector broke when an earlier step changed. Select by `normal`, `box` or `nearest`. |
| `Edit 0 (boolean): no shape, mesh or model named Nothing` | The operand must exist before the shape that reads it. |
| `Shape C is still used by shapes B` | `shapeRemove` refuses while another shape reads it. `shapeDependencies` lists the readers. |
| `Shapes form a dependency cycle: C → B → C` | A shape may not read itself through others. |
| `The solids do not overlap, so their intersection is empty` | Check the `position` of `b`: it is placed in `a`'s space. |
| `The second boolean operand is not a closed, consistently oriented surface (128 unmatched edges). Repair it first.` | Cutters must be closed. Run `repairMesh`, or cut with a box. |
| A bevel inverts the shape with no error | `amount` is over half the shortest edge. `shapeTopology` shows a negative `volume`. |
| A shallow inset or bevel shades as one smooth surface | Faces meeting at less than the shape's `smoothing` angle (default 0.5236 rad, 30°) are smoothed together. Deepen the step or lower `smoothing`. |
| `decimateMesh` returns `reachedTarget: false` | Hard edges, seams and boundaries are kept. A cube asked for 4 triangles keeps 12. |
| A texture on a boolean result is scrambled | The operands' coordinates overlap. Run `unwrapMesh`, or use `box` projection on `put`. |
