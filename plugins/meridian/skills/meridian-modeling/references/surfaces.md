# Surfaces, materials and light

Read this when the look of a surface matters: writing texture graphs, choosing a generated material, turning a height map into real relief, sharing one material across many entities, making things glow, and lighting with generated skies and studios. The recipes run in order as one script.

## Three ways to get a surface

| Want | Use |
| --- | --- |
| A good material fast | `generateMaterial` with a `pattern`: `weatheredTimber`, `paintedSteel`, `brushedMetal`, `concrete`, `granite`, `leather`, `rope`, `wool`, `cottonTwill`, `waxedCanvas`, `waterRipple`. Tune `color`, `wear`, `relief`, `roughness`, `seed`. |
| A pattern of your own | `generateTexture`: a graph of `nodes` and an `outputs` map. Each output is a node name, a number or a `#rrggbb` colour. |
| One look on many entities | `material` with `action: "set"`, bound by `put.visualMaterial`. Change it once and every user changes. |

Every generated set registers `<name>/color`, `/normal`, `/orm` and, when asked, `/height` and `/emission`; `put.material` takes the set's name. A set with no `color` output cannot be a material.

## Writing a texture graph

- Build masks, ids and heights from the same pattern node with the same inputs, so they line up: `bricks`, `tiles` and `hexagons` give `mask`, `id`, `bevel` and `edge` outputs.
- `variation` with an `id` gives each brick or board its own shade. `hsv` with a scalar `value` adds speckle.
- Drive `roughness` from the same masks as colour: mortar rougher than brick, scratches smoother than metal.
- Height is 0.5 neutral. Add a small signed detail to 0.5 rather than outputting a mask straight.
- Pattern `scale` and `count` are whole numbers so the tile repeats. `rotate` keeps tiling at multiples of 90 degrees.
- Read the reply's `unused` list: a node that feeds nothing is a typo somewhere.

## Recipes

**Studio.** A dark backdrop with a low key light from the right rakes across the tiles, so relief shows. `sunColor` is zero because the image itself carries the lights.

```jsonl
{"op":"generateEnvironment","name":"Studio","width":1024,"backdrop":{"top":[0.05,0.05,0.05],"bottom":[0.02,0.02,0.02]},"lights":[{"azimuth":80,"elevation":12,"width":30,"height":20,"radiance":16,"temperature":5200},{"azimuth":-40,"elevation":35,"width":50,"height":40,"radiance":2,"temperature":7000},{"shape":"strip","azimuth":170,"elevation":25,"radiance":10}],"ground":{"color":[0.2,0.2,0.2],"haze":0}}
{"op":"environment","skyLight":{"map":"Studio"},"sunColor":[0,0,0],"fogDensity":0}
{"op":"put","name":"Table","position":[0,-0.05,0],"scale":[12,0.1,12],"color":[0.05,0.05,0.05],"roughness":0.8}
```

**Four material swatches with real relief.** A plank graph, a worn steel graph and two pattern materials, each displaced on a 1 m tile and stood up facing the camera.

```jsonl
{"op":"generateTexture","name":"Planks","size":512,"seed":5,"nodes":{"boards":{"kind":"bricks","count":[1,6],"bond":"stack","mortar":0.035,"output":"mask"},"boardId":{"kind":"bricks","count":[1,6],"bond":"stack","mortar":0.035,"output":"id"},"grainLines":{"kind":"rings","count":40,"stretch":16,"distortion":0.35},"grainTurned":{"kind":"rotate","input":"grainLines","angle":90},"wobble":{"kind":"fractal","scale":[8,2],"octaves":3},"grain":{"kind":"warp","input":"grainTurned","by":"wobble","amount":0.012},"wood":{"kind":"ramp","input":"figure","stops":[[0,"#5a371d"],[0.6,"#8f5f34"],[1,"#b07c48"]]},"boardTone":{"kind":"variation","input":"wood","id":"boardId","value":0.18,"hue":0.005,"saturation":0.05},"colour":{"kind":"mix","a":"#2a1c12","b":"boardTone","t":"boards"},"lift":{"kind":"multiply","a":"figure","b":0.05},"height":{"kind":"mix","a":0,"b":"lift","t":"boards"},"heightUp":{"kind":"add","a":"height","b":0.5},"fiber":{"kind":"fractal","scale":[2,48],"octaves":3,"seed":4},"fiberTurned":{"kind":"rotate","input":"fiber","angle":90},"figure":{"kind":"mix","a":"grain","b":"fiberTurned","t":0.3}},"outputs":{"color":"colour","height":"heightUp","roughness":0.6}}
{"op":"generateTexture","name":"Steel","size":512,"seed":9,"nodes":{"lines":{"kind":"scratches","count":400,"length":0.2,"width":0.0008,"angle":0,"spread":6},"swirl":{"kind":"scratches","count":80,"length":0.06,"width":0.0012,"seed":1},"marks":{"kind":"max","a":"lines","b":"swirl"},"blotch":{"kind":"fractal","scale":6,"octaves":4,"seed":2},"rough":{"kind":"remap","input":"blotch","to":[0.25,0.45]},"roughMarked":{"kind":"mix","a":"rough","b":0.15,"t":"marks"},"dent":{"kind":"multiply","a":"marks","b":-0.02},"height":{"kind":"add","a":"dent","b":0.5}},"outputs":{"color":"#b4b6b8","metallic":1,"roughness":"roughMarked","height":"height"}}
{"op":"generateMaterial","name":"Granite","pattern":"granite","size":512,"seed":47,"heightMap":true}
{"op":"generateMaterial","name":"Paint","pattern":"paintedSteel","size":512,"seed":3,"color":[0.03,0.09,0.06],"wear":0.5,"heightMap":true}
{"op":"generateMesh","name":"TilePlanks","form":"plane","span":[1,1],"segments":256,"rings":256,"heightMap":"Planks/height","displacement":0.03125}
{"op":"generateMesh","name":"TileSteel","form":"plane","span":[1,1],"segments":256,"rings":256,"heightMap":"Steel/height","displacement":0.03125}
{"op":"generateMesh","name":"TileGranite","form":"plane","span":[1,1],"segments":256,"rings":256,"heightMap":"Granite/height","displacement":0.03125}
{"op":"generateMesh","name":"TilePaint","form":"plane","span":[1,1],"segments":256,"rings":256,"heightMap":"Paint/height","displacement":0.03125}
{"op":"put","name":"Planks","mesh":"TilePlanks","position":[-1.65,0.52,-0.1],"material":"Planks","pitch":1.35}
{"op":"put","name":"Steel","mesh":"TileSteel","position":[-0.55,0.52,-0.1],"material":"Steel","pitch":1.35}
{"op":"put","name":"Granite","mesh":"TileGranite","position":[0.55,0.52,-0.1],"material":"Granite","pitch":1.35}
{"op":"put","name":"Paint","mesh":"TilePaint","position":[1.65,0.52,-0.1],"material":"Paint","pitch":1.35}
{"op":"render","width":800,"height":300,"backend":"metal","viewpoint":{"position":[0,0.75,3.1],"lookAt":[0,0.5,0],"fovY":0.6},"png":"@renders/swatches.png","samples":64,"denoise":true}
```

`displacement` 0.03125 m per height unit on a 1 m tile matches the normal map at strength 1, so the geometry and the shading agree. Multiply it by the tile width for larger tiles. The planks are the doc graph with more, tighter rings (`count` 40, `distortion` 0.35), less warp (0.012) and a fine fibre fractal mixed in; the first version had 20 wide wavy rings and read as sand ripples. For final quality raise `size` to 2048 and the tile `segments` and `rings` to 512 or more; check big meshes first with `previewOnly`, since a 2,000 by 2,000 plane is a 224 MB file.

**One glaze on three objects.** A named material binds by `visualMaterial`. An entity's inline `color` multiplies the material's colour, and inline maps, roughness other than 0.7 or nonzero metallic override it.

```jsonl
{"op":"material","action":"set","name":"Glaze","base":"plastic","color":[0.45,0.06,0.04],"roughness":0.15}
{"op":"generateMesh","name":"Vase","form":"lathe","profile":[[0.001,0],[0.09,0],[0.13,0.08],[0.14,0.16],[0.1,0.28],[0.06,0.34],[0.07,0.38]],"segments":96,"rings":8}
{"op":"put","name":"Vase","mesh":"Vase","position":[3,0,0],"visualMaterial":"Glaze"}
{"op":"put","name":"Pebble","mesh":"sphere","position":[3.35,0.08,0.1],"scale":[0.24,0.16,0.24],"visualMaterial":"Glaze"}
{"op":"put","name":"Cup","mesh":"sphere","position":[2.7,0.07,0.15],"scale":[0.14,0.14,0.14],"visualMaterial":"Glaze","color":[0.5,0.9,1.4]}
{"op":"material","action":"set","name":"Glaze","roughness":0.3}
{"op":"assert","path":"/visualMaterials/Glaze/roughness","equals":0.3}
{"op":"material","action":"users","name":"Glaze"}
{"op":"material","action":"get","name":"Glaze"}
{"op":"render","width":640,"height":360,"backend":"metal","samples":64,"denoise":true,"viewpoint":{"position":[3.1,0.45,1.3],"lookAt":[3.05,0.15,0],"fovY":0.6},"png":"@renders/glaze.png"}
{"op":"captureEnvironment","name":"Shelf","position":[3,0.3,0.6],"mode":"raster","width":256,"exclude":["Vase"]}
```

`users` returns `["Cup","Pebble","Vase"]`, and the second `set` changed all three. `assert` on `/visualMaterials/Glaze/roughness` proves the edit landed. `captureEnvironment` renders the scene in every direction from a point into an HDR you can use as `skyLight` for an object set there; `exclude` leaves that object out. `raster` mode at width 256 is quick; the default path-traced capture at 1024 is the quality setting. Built-in bases for `set`: `carPaint`, `ceramic`, `clearGlass`, `frostedGlass`, `glass`, `gold`, `jade`, `lamp`, `matte`, `plastic`, `rubber`, `skin`, `steel`, `stone`, `velvet`, `wax`, `wood`.

**Light from surfaces at night.** A texture graph with an `emission` output written as EXR, and a named material with `emission` and `emissionStrength`. The path tracer lights the wall, floor and stone from both.

```jsonl
{"op":"generateEnvironment","name":"Night","width":1024,"sky":{"model":"gradient","zenith":[0.002,0.003,0.008],"horizon":[0.008,0.01,0.018],"nadir":[0.002,0.002,0.002]},"stars":{"density":0.4},"moon":{"elevation":35,"azimuth":25},"ground":{"color":[0.15,0.15,0.15]}}
{"op":"environment","skyLight":{"map":"Night"},"sunColor":[0,0,0],"fogDensity":0}
{"op":"generateTexture","name":"Panel","width":512,"height":256,"exr":["emission"],"nodes":{"cells":{"kind":"tiles","count":[8,4],"gap":0.12,"round":0.25,"output":"mask"},"id":{"kind":"tiles","count":[8,4],"gap":0.12,"round":0.25,"output":"id"},"on":{"kind":"threshold","input":"id","level":0.35},"hue":{"kind":"ramp","input":"id","stops":[[0,"#ffb347"],[1,"#ff6a2a"]]},"lit":{"kind":"multiply","a":"hue","b":"cells"},"lamps":{"kind":"multiply","a":"lit","b":"on"},"bright":{"kind":"multiply","a":"lamps","b":12},"body":{"kind":"mix","a":"#141414","b":"#2a2a2a","t":"cells"}},"outputs":{"color":"body","emission":"bright","roughness":0.4}}
{"op":"generateMesh","name":"PanelFace","form":"plane","span":[1.6,0.8],"segments":1,"rings":1}
{"op":"put","name":"Panel","mesh":"PanelFace","position":[-3,0.6,-0.6],"pitch":1.5708,"material":"Panel"}
{"op":"put","name":"Wall","position":[-3,1,-0.66],"scale":[4,2,0.1],"color":[0.3,0.3,0.3],"roughness":0.9}
{"op":"material","action":"set","name":"Ember","color":[0.05,0.05,0.05],"emission":[1,0.35,0.1],"emissionStrength":8}
{"op":"put","name":"Orb","mesh":"sphere","position":[-2,0.12,0.4],"scale":[0.24,0.24,0.24],"visualMaterial":"Ember"}
{"op":"put","name":"Stone","mesh":"sphere","position":[-3.6,0.25,0.3],"scale":[0.5,0.5,0.5],"color":[0.5,0.5,0.5],"roughness":0.6}
{"op":"render","width":640,"height":360,"backend":"metal","samples":128,"denoise":true,"exposure":1,"viewpoint":{"position":[-2.6,0.8,2.6],"lookAt":[-3,0.45,0],"fovY":0.75},"png":"@renders/glow.png"}
```

Emission maps stop at 1 in a PNG. List `emission` in `exr` and multiply the mask by the brightness you want (12 here); without the EXR the PNG clamps the 12 to 1 and the cells barely light the room. `emissionStrength` scales a material's `emission` the same way. Under a moonlit sky, keep `exposure` near 1 when lamps carry the scene, around 6 when only the moon does.

## Environments

- `sky` (`turbidity`, `model: "gradient"` with `zenith`, `horizon`, `nadir`) or `backdrop` (`top`, `bottom`), never both. Add `sun` or `moon`, `clouds`, `stars`, `lights` (softboxes; `shape` `strip` or `ring`) and `ground`.
- With `sun.inImage: false` the reply's `sunlight` gives a `sunDirection` and `sunColor` for `environment`, so raster and path tracer agree.
- `environmentPreset` with `action: "store"` saves the whole lighting setup under a name; `apply` brings it back.
- Azimuth 0 looks along -Z, 90 along +X. Radiance is linear: a studio key of 12 to 16 with a fill of 2 to 3 is a sensible start.

## Mistakes and what the engine says

| Message or symptom | Fix |
| --- | --- |
| `outputs.albedo is not a map. Maps: color, opacity, normal, height, occlusion, roughness, metallic, emission, flow, deposition, slope` | Use one of those output names. |
| `node "c" (checker): a checker needs even counts to repeat, got 7 by 7` | Even counts. |
| `File already exists. Choose a different path or set overwrite for Textures/T/height.png.` | A changed recipe under the same name needs `"overwrite": true`. |
| `Expected a material name, a known pattern and an unsigned 32-bit seed` | The `pattern` is not in the list above. |
| `Unknown base material plastik` | Use a built-in base or a material you have `set`. |
| `No texture set named T has a color map` on a set you did generate | Its graph has no `color` output, so it cannot be a material. Add one. |
| `Nothing named Nope is registered in this scene` on `visualMaterial` | `material` `set` it first. |
| `Environment recipe: use either a sky or a backdrop, not both` | Pick one. |
| `Use at least 8 rings to retain every profile edge and end cap` | A `lathe` needs `rings` of at least the profile's edges plus 2. |
| `scale needs exactly 3 components` | `put.scale` is always `[x,y,z]`, unlike a form node's `scale`. |
| Relief looks painted on, edges stay straight | The normal map alone does not move geometry. Displace a dense `generateMesh` with the `/height` map, or `displace` with `map` in a form. |
| Metal looks like a blurred mirror of nothing | Metal shows its surroundings. Give it a studio or sky with structure, and roughness from a map. |

For every field, run `meridian schema` and read `generateTexture`, `generateMaterial`, `material`, `generateEnvironment` and `captureEnvironment`; the guides are `meridian docs TextureGraphs`, `meridian docs Materials`, `meridian docs AreaLights`, `meridian docs HighResolutionTextures` and `meridian docs Environments`.
