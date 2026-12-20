---
name: meridian-modeling
description: Make models and surfaces in Meridian. Covers shapes, polygon edits and non-destructive modifiers (bevel, inset, extrude, shrinkwrap, lattice, smooth, deform, wireframe, screw, skin), curves, lofts, NURBS patches, 3D text and SVG import, booleans, mesh repair, voxel and quad remeshing, UV editing and inspection, generateForm recipes, trees with generateGrowth, scatter, sweepMesh, generateMaterial and generateTexture graphs, detail baking, principled PBR materials, emission, area lights and local shadow maps, modeling views with path-traced previews and generated HDR skies. Use when the user asks to model, build curves or text, remesh, unwrap, texture, shade or light a prop, rock, tree, terrain, lamp or sky in a Meridian project. For sculpting characters and layered 3D painting use meridian-sculpting.
---

# Meridian modeling

Read the `meridian` skill first for projects, tools and the render loop. This skill makes the things in the scene. Every generator writes a file under `@models`, `@textures` or `@environments` and registers it under the `name` you give. Put a model in the scene with `put` and `"mesh":"<name>"`; give it a texture set with `"material":"<name>"`.

## Which operation for which job

| Job | Operation | Notes |
| --- | --- | --- |
| Hard-surface prop with crisp edges: crate, table, panel | `shape` with `edits` | Polygon stack: `bevel`, `inset`, `extrude`, `loopCut`, `subdivide`, `spin`, `extrudeAlongPath`, plus modifiers (`shapeModifiers`). `kind: "mesh"` also accepts `part` for named glTF parts. Saved as a recipe, rebuilt on load. |
| Non-destructive deformation, cleanup or branching base | `shape` `edits` or `kind: "skin"` | `shrinkwrap`, `smooth`, `lattice`, `curveDeform`, `cast`, `wireframe`, `weld`, `screw`, `weightedNormals`, `edgeSplit`, `mask`, `selection`, `voxelRemesh`, `quadRemesh`, `multires`, `skin`. |
| Splines, lofts, NURBS patches, 3D text, SVG logos | `shape` (`curve`, `loft`, `text`), `curveEdit`, `importSVG`, `fontInfo` | Sweeps, flat extruded fills with bevels, variable fonts, text on a path, painter's-order SVG parts. |
| Organic sculpting, dynamic topology, multires, 3D painting | `meridian-sculpting` | Dedicated skill for sculpting from a `skin` graph or form through retopology, UVs, baking, painting and rigging. |
| Hair grooming with brushes | `growGroom`, `groomStrokes`, `groomPreview` | Plant guides on a region (`groups`, `selection`, `mask`, `densityMap`, `region`, `facing`) and shape with `comb`, `length`, `cut`, `puff`, `smooth`, `clump`, `part`, `add`, `delete`. Pair with `generateHairAtlas`. See `meridian docs Grooming`. |
| Smooth or organic solid: mug, bust, bracket, boulder | `generateForm` | Tree of solids, blends and modifiers. Always closed. Detail from `triangleBudget`. |
| Tree, shrub, conifer, coral, roots | `generateGrowth` | Wood and leaves in two parts, plus `lod` copies. |
| Pipe, rail, cable, trim, lamp arm | `sweepMesh` | A profile along a spine. `fillet` gives exact bends. |
| Many rocks, plants or props on a surface | `scatter` | `as:"instances"` for movable copies, `as:"mesh"` for one merged model. |
| Ground, terrain, displaced tile | `generateForm` with a `plane`, or `generateMesh` | Erosion lives in `generateTexture` (`erode` node). |
| Cut, join, mend, lighten a mesh once | `booleanMesh`, `repairMesh`, `decimateMesh` | Results are new models. Live versions are stack entries on a `shape`. |
| Voxel remesh, attribute transfer, quad retopology | `remeshMesh`, `transferAttributes`, `retopologizeMesh`, `retopologyTarget` | Closed all-quad voxel rebuilds, attribute copying, auto quad cages (`as: "shape"`) and manual drawing on a target. |
| Texture layout and UV editing | `shapeEdits` (`seam`, `uv*`), `uvLayout`, `unwrapMesh`, `uv` on `put` | Seams, `uvUnwrap`, `uvProject`, `uvRelax`, `uvTransform`, `uvStraighten`, `uvStitch`, `uvPack`, `uvDensity`. Wrap models in a `mesh` shape to edit UVs. |
| Bake dense normals, height, occlusion onto a light mesh | `bakeDetail` | Writes `color`, `normal`, `orm` and requested maps as a material set. See `meridian-sculpting` for details. |
| Layered 3D surface painting | `paintSurface`, `paintStrokes`, `paintInfo`, `flattenPaint` | 6-channel stack with procedural/baked masks and 3D strokes across seams. See `meridian-sculpting`. |
| Ready-made PBR set | `generateMaterial` | Twelve patterns: `granite`, `weatheredTimber`, `paintedSteel`, `concrete` and more. |
| Your own PBR set | `generateTexture` | Node graph: noise, cells, bricks, scratches, ramps, filters. Editable visually in Studio with Option-Command-G. |
| One look shared by many entities | `material` with `action:"set"`, then `put.visualMaterial` | Presets: `matte`, `plastic`, `rubber`, `steel`, `gold`, `glass`, `stone`, `wood`, `skin`, `lamp`, `carPaint`, `ceramic`, `clearGlass`, `frostedGlass`, `velvet`, `wax`, `jade`. Optional principled channels (`clearcoat`, `sheen`, `transmission`, `ior`, `subsurface`, `specular`, `opacity`, `anisotropy`, `anisotropyRotation`, `energyCompensation`) and optional maps (`clearcoatMap`, `sheenMap`, `transmissionMap`, `opacityMap`). |
| Glow | `put.emission` and `emissionStrength`, or an `emission` output | Lights the scene in every renderer except desktop GL and Android. |
| Area lights, local shadow maps and light linking | `setAreaLight`, `clearAreaLight`, `listAreaLights` | `rectangle`, `disk`, `sphere`, `tube` with `normalize`, `spread`, `twoSided`, `visibleInCamera`, `castsShadow` (including omnidirectional 6-face cube maps for `sphere`, `tube` and omni `PointLight`), plus `includeCollections` / `excludeCollections` light linking on `AreaLight` and `PointLight`. |
| Sky, sun, studio lighting and GTAO | `generateEnvironment`, then `environment.skyLight` / `effects.ambientOcclusion` | HDR panorama from a recipe of layers; optional horizon-based GTAO (`ambientOcclusion`) replaces the legacy 20-tap contact probe. |
| Look at one asset alone | `previewAsset` | `views` contact sheet, `shading` (`scene`, `clay`, `matcap`, `normals`, `uvCheck`), `cavity`, `wireframe`, `grid`, `material`, plus optional path tracing (`samples`, `bounces`, `denoise`, `clamp`). |

Look up an operation's fields before first use (`findTools`, or `formNodes` for form nodes). Unknown fields are rejected with the list of fields the node does take.

## Work this way

1. **Light first.** A grey default sky flattens everything. Generate an environment and a sun before you judge a model.
2. **Start small, then raise.** Draft at 20,000 to 150,000 triangles, 512 px textures and 640 × 360 renders. For a final, raise `triangleBudget` toward 1,000,000, texture `size` to 2048 and add path tracing.
3. **Look at every result.** `previewAsset` shows a model alone. `render` with `viewpoint` shows it in place. Then measure with `inspectMesh` or `shapeTopology`: `isClosed`, `shells` and a positive `volume` mean a sound solid.
4. **A name is a file.** Changing a recipe and running it again under the same name fails. Add `"overwrite":true`, or pick a new name.

## Recipes

These blocks run in order in one empty project. The first sets the light the others use, and each later subject stands in its own corner of the world.

**Light a stage.** A physical sky with the sun left out of the image, so the raster and the path tracer both take the sun from `environment`. The reply's `sunlight` holds the `sunDirection` and `sunColor` to copy, as done here.

```jsonl
{"op":"generateEnvironment","name":"Day","width":1024,"sky":{"turbidity":3},"sun":{"elevation":40,"azimuth":-140,"inImage":false},"clouds":{"coverage":0.3},"ground":{"color":[0.3,0.28,0.25]}}
{"op":"environment","skyLight":{"map":"Day"},"sunDirection":[-0.492,0.643,0.587],"sunColor":[5.55,4.3,3.3],"fogDensity":0}
{"op":"put","name":"Floor","position":[0,-0.05,0],"scale":[30,0.1,30],"color":[0.2,0.19,0.18],"roughness":0.9}
```

Azimuth 0 faces -Z, 90 faces +X. A sun behind the camera's shoulder (here -140, from the left and behind a camera on +Z) gives modelled light; a sun in front of the camera gives silhouettes.

**A bevelled crate from a box.** Three rounded segments on every edge, then each side panel inset and sunk. `box` projection gives the timber texture a layout on any shape.

```jsonl
{"op":"generateMaterial","name":"Timber","pattern":"weatheredTimber","size":512,"seed":3}
{"op":"shape","name":"Crate","kind":"box","radius":0.4,"height":0.8,"edits":[{"kind":"bevel","select":{"kind":"sharp"},"amount":0.02,"count":3},{"kind":"inset","select":{"kind":"union","of":[{"kind":"normal","direction":[1,0,0]},{"kind":"normal","direction":[-1,0,0]},{"kind":"normal","direction":[0,0,1]},{"kind":"normal","direction":[0,0,-1]},{"kind":"normal","direction":[0,1,0]}]},"amount":0.05,"depth":-0.03}]}
{"op":"shapeTopology","name":"Crate"}
{"op":"put","name":"Crate","mesh":"Crate","position":[0,0.4,0],"yaw":0.3,"material":"Timber","uv":{"projection":"box","scale":[1.5,1.5]}}
{"op":"render","width":640,"height":360,"backend":"metal","viewpoint":{"position":[1.6,1.1,2.0],"lookAt":[0,0.4,0],"fovY":0.6},"png":"@renders/crate.png"}
```

`radius` on a box is half its width. `shapeTopology` reports `closed: true`, 134 faces and a volume of 0.435 m³.

**A mug from a recipe.** A revolved outline that includes the inside wall makes it hollow. The handle is a torus stood on edge, cut by a plane so only the outer half stays, then blended into the wall over 4 mm.

```jsonl
{"op":"generateForm","name":"Mug","triangleBudget":150000,"sharpAngle":50,"form":{"kind":"union","blend":0.004,"part":"glaze","color":[0.04,0.16,0.2],"roughness":0.2,"children":[{"kind":"round","radius":0.0008,"children":[{"kind":"revolve","profile":[[0,0],[0.039,0],[0.042,0.003],[0.042,0.094],[0.0398,0.095],[0.0375,0.094],[0.0375,0.01],[0.0345,0.007],[0,0.007]]}]},{"kind":"intersect","children":[{"kind":"torus","radius":0.027,"tubeRadius":0.0058,"pitch":1.5707963,"position":[0.054,0.05,0],"scale":[0.85,1,1]},{"kind":"plane","normal":[-1,0,0],"offset":-0.04}]}]}}
{"op":"inspectMesh","source":"Mug"}
{"op":"assert","path":"/models/Mug/parts","equals":1}
{"op":"put","name":"Mug","mesh":"Mug","position":[3,0,0],"yaw":0.6}
{"op":"render","width":640,"height":360,"backend":"metal","samples":48,"denoise":true,"viewpoint":{"position":[3.2,0.16,0.26],"lookAt":[3.005,0.045,0],"fovY":0.5},"png":"@renders/mug.png"}
```

`inspectMesh` reports `isClosed`, `isManifold` and one shell. A `plane` keeps the side its normal points away from. In `subtract`, the first child is what remains.

**Rocks on rough ground.** A texture graph makes lichened stone. Two rocks are noise on ellipsoids; the ground is a noisy plane cut to a box. Thirty copies are merged into one model, so one `put` gives them all the texture, and `blend` hides the seams of the box projection.

```jsonl
{"op":"generateTexture","name":"Lichen","size":512,"seed":4,"nodes":{"grain":{"kind":"fractal","scale":8,"octaves":6},"bend":{"kind":"fractal","scale":3,"octaves":3,"seed":2},"cellsFlat":{"kind":"cellular","output":"f2-f1","scale":3},"cells":{"kind":"warp","input":"cellsFlat","by":"bend","amount":0.08},"crack":{"kind":"smoothstep","input":"cells","low":0.03,"high":0.0},"stone":{"kind":"ramp","input":"grain","stops":[[0,"#55514b"],[0.55,"#8a847a"],[1,"#aaa497"]]},"patchNoise":{"kind":"fractal","scale":4,"octaves":6,"seed":7},"patch":{"kind":"smoothstep","input":"patchNoise","low":0.6,"high":0.7},"moss":{"kind":"ramp","input":"grain","stops":[[0,"#55593a"],[1,"#8e8d62"]]},"tone":{"kind":"mix","a":"stone","b":"moss","t":"patch"},"color":{"kind":"mix","a":"tone","b":"#3a352e","t":"crack"},"lift":{"kind":"multiply","a":"grain","b":0.6},"cut":{"kind":"multiply","a":"crack","b":0.15},"height":{"kind":"subtract","a":"lift","b":"cut"},"rough":{"kind":"mix","a":0.8,"b":0.95,"t":"patch"}},"outputs":{"color":"color","height":"height","roughness":"rough"}}
{"op":"generateForm","name":"Rock","triangleBudget":20000,"form":{"kind":"displace","noise":"fbm","amplitude":0.025,"frequency":6,"octaves":3,"seed":2,"children":[{"kind":"displace","noise":"ridged","amplitude":0.14,"frequency":1.4,"octaves":4,"seed":1,"children":[{"kind":"ellipsoid","radii":[0.5,0.32,0.42]}]}]}}
{"op":"generateForm","name":"Rock B","triangleBudget":20000,"form":{"kind":"displace","noise":"fbm","amplitude":0.025,"frequency":6,"octaves":3,"seed":5,"children":[{"kind":"displace","noise":"ridged","amplitude":0.14,"frequency":1.4,"octaves":4,"seed":3,"children":[{"kind":"ellipsoid","radii":[0.4,0.38,0.36]}]}]}}
{"op":"generateForm","name":"Ground","triangleBudget":80000,"lower":[-10,-1,-10],"upper":[10,1,10],"form":{"kind":"displace","amplitude":0.35,"frequency":0.25,"octaves":3,"seed":3,"part":"soil","color":[0.1,0.085,0.065],"roughness":0.95,"children":[{"kind":"plane"}]}}
{"op":"put","name":"Land","mesh":"Ground","position":[60,0,0]}
{"op":"scatter","name":"Boulders","as":"mesh","sources":["Rock","Rock B"],"surface":"Land","lower":[55,-1,-5],"upper":[65,1,5],"count":30,"seed":7,"slope":[0,25],"spacing":0.9,"scale":[0.4,1.3],"tilt":0.3,"offset":-0.08}
{"op":"put","name":"Boulders","mesh":"Boulders","material":"Lichen","uv":{"projection":"box","scale":[1.5,1.5],"blend":0.2}}
{"op":"render","width":640,"height":360,"backend":"metal","viewpoint":{"position":[63.6,1.5,4],"lookAt":[59.7,-0.1,-0.4],"fovY":0.6},"png":"@renders/rocks.png"}
```

A merged scatter is built where the surface entity stands, so its entity goes at the origin. Use `as:"instances"` (the default) when copies must move or carry physics; they are named `Boulders 1`, `Boulders 2` and so on.

**A tree.** Three levels of branches inside an ellipsoid envelope, a barked trunk and a crown of leaves. `lod` adds a lighter copy named `Maple LOD1`.

```jsonl
{"op":"generateMaterial","name":"Bark","pattern":"weatheredTimber","size":512,"seed":2,"color":[0.32,0.24,0.17]}
{"op":"generateGrowth","name":"Maple","seed":3,"triangleBudget":60000,"trunk":{"length":2.6,"radius":0.14,"taper":0.35,"randomness":0.15,"flare":0.6},"levels":[{"count":7,"start":0.4,"length":0.7,"angle":0.95,"randomness":0.3,"phototropism":0.5},{"count":6,"length":0.5,"angle":0.8,"randomness":0.4},{"count":5,"length":0.45,"angle":0.7}],"envelope":{"kind":"ellipsoid","size":[5,6,5],"center":[0,2.7,0]},"bark":{"material":"Bark","tile":[0.4,0.8]},"leaves":{"count":16,"size":[0.22,0.13],"color":[0.16,0.3,0.07]},"lod":[0.25]}
{"op":"assert","path":"/models/Maple/parts","equals":2}
{"op":"put","name":"Maple","mesh":"Maple","position":[-40,0,0]}
{"op":"put","name":"Lawn","position":[-40,-0.05,0],"scale":[40,0.1,40],"color":[0.07,0.1,0.04],"roughness":0.95}
{"op":"render","width":640,"height":360,"backend":"metal","viewpoint":{"position":[-35,1.5,6],"lookAt":[-40,2.1,0],"fovY":0.75},"png":"@renders/tree.png"}
```

The envelope must contain the foot of the trunk at y = 0. Far trees take `Maple LOD1`.

**A street lamp at dusk.** A tube swept up and over with a filleted bend, a lampshade from a shelled cone, a glowing bulb, paving from a brick graph repeated over a plane, and a blue-hour sky from a gradient.

```jsonl
{"op":"generateTexture","name":"Paving","size":512,"seed":3,"nodes":{"shape":{"kind":"bricks","count":[4,8],"mortar":0.05,"bevel":0.15,"output":"bevel"},"mask":{"kind":"bricks","count":[4,8],"mortar":0.05,"output":"mask"},"id":{"kind":"bricks","count":[4,8],"mortar":0.05,"output":"id"},"grain":{"kind":"fractal","scale":16,"octaves":4},"face":{"kind":"variation","input":"#6e6a63","id":"id","value":0.25},"speck":{"kind":"remap","input":"grain","to":[0.8,1.1]},"faceGrain":{"kind":"hsv","input":"face","value":"speck"},"color":{"kind":"mix","a":"#24221f","b":"faceGrain","t":"mask"},"pits":{"kind":"multiply","a":"grain","b":0.06},"height":{"kind":"add","a":"shape","b":"pits"},"rough":{"kind":"mix","a":0.95,"b":0.55,"t":"mask"}},"outputs":{"color":"color","height":"height","roughness":"rough"}}
{"op":"generateMesh","name":"Street","form":"plane","span":[16,16],"segments":1,"rings":1,"uvScale":[16,16]}
{"op":"put","name":"Street","mesh":"Street","material":"Paving","position":[0,0.001,-30]}
{"op":"sweepMesh","name":"LampPole","profile":{"sides":24,"radius":0.05},"spine":[[0,0,0],[0,3.2,0],[1,3.2,0]],"fillet":0.45,"color":[0.05,0.055,0.06],"metallic":0.9,"roughness":0.35}
{"op":"generateForm","name":"LampHood","triangleBudget":30000,"form":{"kind":"subtract","part":"hood","color":[0.05,0.055,0.06],"metallic":0.9,"roughness":0.35,"children":[{"kind":"shell","thickness":0.008,"children":[{"kind":"cone","radius":0.28,"radius2":0.05,"height":0.22}]},{"kind":"cylinder","radius":0.3,"height":0.05,"position":[0,-0.12,0]}]}}
{"op":"put","name":"Pole","mesh":"LampPole","position":[-0.5,0,-30]}
{"op":"put","name":"Hood","mesh":"LampHood","position":[0.5,3.05,-30]}
{"op":"put","name":"Bulb","mesh":"sphere","position":[0.5,3.0,-30],"scale":[0.11,0.11,0.11],"emission":[1,0.72,0.42],"emissionStrength":1000}
{"op":"generateEnvironment","name":"Dusk","width":1024,"sky":{"model":"gradient","zenith":[0.006,0.012,0.035],"horizon":[0.045,0.032,0.04],"nadir":[0.01,0.01,0.01]},"ground":{"color":[0.15,0.15,0.15]}}
{"op":"environment","skyLight":{"map":"Dusk"},"sunColor":[0,0,0]}
{"op":"render","width":640,"height":360,"backend":"metal","samples":64,"denoise":true,"exposure":1,"clamp":4,"viewpoint":{"position":[3.4,1.2,-26.8],"lookAt":[0.2,1.75,-30],"fovY":0.85},"png":"@renders/lamp.png"}
```

Emission is radiance: 1 to 3 reads as a screen, 10 to 40 as a lamp face, hundreds as a small bulb. A small emitter needs a high `emissionStrength` to light the ground around it.

## Mistakes and what the engine says

| Message or symptom | Fix |
| --- | --- |
| First render is one flat colour | The default camera sits at the origin, inside your model. Pass `viewpoint` with `position` and `lookAt`, or use `previewAsset`. |
| `File already exists. Choose a different path or set overwrite for Models/Mug.glb.` | The recipe changed but the name did not. Add `"overwrite":true` or use a new name. |
| A texture set shows as one flat colour on a generated model | `generateForm` makes no UVs. Add `"uv":{"projection":"box","blend":0.2}` on `put`, or `"unwrap":true` on the form. |
| Generated model is white and blown out in sunlight | No `color` on the part: the default is 0.8. Most real surfaces sit between 0.05 and 0.5. |
| `The form has no end. Give lower and upper, the corners of the box to cut it to` | A `plane` in `generateForm` needs `lower` and `upper` on the request. |
| `The form has no surface: it is empty, or thinner than 1/1500 of its length` | A `subtract` or `intersect` removed everything. Check child order and which side of a `plane` is solid. |
| `size does not apply to a sphere. It takes: radius` | Wrong field for the node. `formNodes` with `kind` lists the right ones. |
| `A detail of 0.001 m needs about 9460757 triangles, over the budget of 5000` | Give only `triangleBudget`, or a coarser `detail`. |
| `No trunk fits in the envelope. Move or enlarge it to hold the foot of the trunk` | The envelope must reach down to y = 0. Lower its `center` or raise its height. |
| `Bevel 0.6 m is too wide for a side 1.0 m long. Use at most 0.5 m, or select fewer edges` | Neighbouring strips would cross. Narrow the bevel, or cut the long sides only. |
| An inset panel does not show | Its ring slopes less than the 30° auto-smooth angle. Give `depth` close to `amount`, or lower the shape's `smoothing`. |
| `The second boolean operand is not a closed, consistently oriented surface (128 unmatched edges). Repair it first.` | Booleans need closed solids. Use a box or cylinder, not a `plane`, as a cutter. |
| `outputs.height needs a single value but gets a colour. Use a channel node or a scalar node` | Feed scalar outputs (`height`, `roughness`, masks) a scalar node, not a `ramp`. |
| `node "c" (fractal) input "scale": expected whole numbers 1.0...4096.0, got 6.5` | Texture scales are whole so the tile repeats. |
| `No texture set named Nope has a color map` on `put` | `material` names a texture set that was never generated. Library looks go in `visualMaterial`. |
| `uv: blend needs the box projection` | `blend` works only with `"projection":"box"`. |
| Emission from a texture is dim | PNG stops at 1. List `"exr":["emission"]` in `generateTexture`, or raise `emissionStrength` on `put`. |
| Two shadows and a washed-out frame after setting `skyLight` | The default sun, `[5.8,4.4,3]`, is still on beside the sun drawn in the sky image. Set `sunColor` to `[0,0,0]`, or generate the sun with `"inImage":false` and copy the reply's `sunlight`, as the stage recipe does. |

## Go deeper

- [references/polygons.md](references/polygons.md): polygon edit stacks, selectors, live booleans and modifiers, and the one-shot mesh tools (`booleanMesh`, `repairMesh`, `unwrapMesh`, `decimateMesh`). Read it before modelling a prop by hand or fixing an imported mesh.
- [references/curves.md](references/curves.md): Bézier, NURBS and poly curve shapes, lofts, NURBS patches, extruded text, variable fonts, `importSVG`, `curveEdit` and `skin` shapes. Read it for profiles, type, logos and branching cages.
- [references/forms-and-nature.md](references/forms-and-nature.md): `generateForm` modifiers, rock and cliff recipes, eroded terrain, conifers, scatter masks, and turned, fluted and repeated parts. Read it for landscapes and organic shapes.
- [references/surfaces.md](references/surfaces.md): texture graph patterns, displacement from height maps, the material library, emission maps, studio and night skies, and captured environments. Read it when a surface or the light needs work.
- `meridian-sculpting`: sculpting brushes, multiresolution, dynamic topology, voxel and quad remeshing, manual retopology, UV editing, detail baking and layered surface painting.

Full guides: `meridian docs GeneratedModels`, `meridian docs PolygonModeling`, `meridian docs Modifiers`, `meridian docs Curves`, `meridian docs MeshTools`, `meridian docs Remeshing`, `meridian docs UVEditing`, `meridian docs Sculpting`, `meridian docs Multires`, `meridian docs Baking`, `meridian docs SurfacePainting`, `meridian docs Grooming`, `meridian docs ModelingViews`, `meridian docs Materials`, `meridian docs AreaLights`, `meridian docs Shadows`, `meridian docs TextureGraphs`, `meridian docs HighResolutionTextures`, `meridian docs Environments`, `meridian docs DenseModels` and `meridian docs GeometryDetail`.
