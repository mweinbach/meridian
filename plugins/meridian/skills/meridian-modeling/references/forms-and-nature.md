# Forms, terrain, plants and scatter

Read this for natural and sculpted things: rock and cliffs, eroded ground, trees, things strewn over a surface, and turned or repeated architectural parts. The recipes below run in order as one script; each one places its subject away from the others so the renders do not overlap.

## How a form is built

`generateForm` takes one tree of nodes and meshes the solid it describes. Leaves are solids (`sphere`, `ellipsoid`, `box`, `capsule`, `cylinder`, `cone`, `torus`, `prism`, `wedge`, `plane`, `tube`, `revolve`, `extrude`). `union`, `intersect` and `subtract` combine their `children`, with `blend` in metres for a fillet. Modifiers wrap their `children` and change them:

| Modifier | Use it for |
| --- | --- |
| `displace` | Rough surfaces. `noise` `fbm` rolls, `ridged` gives sharp crests, `cellular` pebbles. Or `map` with a height texture. |
| `strata` | Sedimentary beds: hard layers stand proud, soft ones weather back. |
| `fracture` | Flat joint cuts, as rock splits. Needs a child with finite bounds. |
| `round`, `shell` | Round every outward edge (grows the solid by `radius`), or hollow it to a wall. |
| `twist`, `bend`, `taper`, `elongate` | Bend and stretch a solid along an axis. |
| `mirror`, `radial`, `repeat` | Copies: reflected, turned about an axis, or in a line or grid. |

`triangleBudget` sets the cell size; the reply's `detail` says what you got. Every node can carry `part`, `color`, `roughness` and `metallic`; nodes with the same `part` share one material slot. A form has no texture coordinates unless you pass `"unwrap": true`, so texture it with box mapping on `put` (see the main skill) or keep to plain colours as here. A `plane` or any solid with no end needs `lower` and `upper` on the request.

## Recipes

**Stage.** A low sun from the side (azimuth 115, elevation 28) rakes across the faces below so relief reads. The `sunlight` the reply returns is copied into `environment`.

```jsonl
{"op":"generateEnvironment","name":"Day","width":1024,"sky":{"turbidity":3},"sun":{"elevation":28,"azimuth":115,"inImage":false},"clouds":{"coverage":0.3},"ground":{"color":[0.3,0.28,0.25]}}
{"op":"environment","skyLight":{"map":"Day"},"sunDirection":[0.8,0.469,0.373],"sunColor":[5.32,3.95,2.81],"fogDensity":0}
{"op":"put","name":"Floor","position":[0,-0.05,0],"scale":[30,0.1,30],"color":[0.22,0.2,0.16],"roughness":0.95}
```

**A layered cliff with a scree apron.** `fracture` inside `strata` inside `displace` is the order that works: the cuts break the block, the beds run through every piece, and the outer noise roughens it all. A second, smaller form is scattered as fallen blocks.

```jsonl
{"op":"generateForm","name":"Cliff","triangleBudget":150000,"sharpAngle":55,"minimumShell":200,"lower":[-5,-0.5,-2],"upper":[5,5.6,2],"form":{"kind":"displace","amplitude":0.03,"frequency":5,"octaves":3,"seed":3,"part":"rock","color":[0.3,0.21,0.15],"roughness":0.9,"children":[{"kind":"strata","thickness":0.3,"amplitude":0.16,"angle":0.06,"seed":5,"children":[{"kind":"fracture","count":14,"amplitude":0.6,"seed":2,"blend":0.04,"children":[{"kind":"displace","amplitude":0.35,"frequency":0.45,"octaves":3,"seed":7,"children":[{"kind":"box","size":[9,5,2.2],"position":[0,2.3,-0.6]}]}]}]}]}}
{"op":"generateForm","name":"Apron","triangleBudget":30000,"lower":[-6,-0.5,-1],"upper":[6,1.2,4],"form":{"kind":"displace","amplitude":0.08,"frequency":1.2,"octaves":3,"seed":4,"part":"scree","color":[0.27,0.22,0.17],"roughness":0.95,"children":[{"kind":"ellipsoid","radii":[5.2,0.9,1.9],"position":[0,-0.15,0.9]}]}}
{"op":"generateForm","name":"Block","triangleBudget":3000,"form":{"kind":"fracture","count":9,"amplitude":0.12,"seed":3,"blend":0.01,"part":"stone","color":[0.28,0.22,0.17],"roughness":0.9,"children":[{"kind":"box","size":[0.5,0.3,0.4]}]}}
{"op":"put","name":"Face","mesh":"Cliff"}
{"op":"put","name":"Scree","mesh":"Apron"}
{"op":"scatter","name":"Talus","sources":["Block"],"surface":"Scree","count":60,"seed":12,"spacing":0.45,"scale":[0.35,1.3],"tilt":0.9,"align":0.6,"offset":-0.03}
{"op":"render","width":640,"height":400,"backend":"metal","viewpoint":{"position":[5.5,2.6,9.5],"lookAt":[0,2.0,0],"fovY":0.75},"png":"@renders/cliff.png"}
```

The cliff takes 127,276 triangles at a detail of 5.7 cm and drops one loose shell under `minimumShell`. For a hero shot raise its budget to 600,000. Keep rock colours below about 0.35: a 0.42 base under a 5.5 sun reads as pale sandstone.

**An eroded valley with firs and fallen stones.** The `erode` node of `generateTexture` wears a height map the way rain and rockfall do, and returns height, flow and deposition in its red, green and blue. Feed `height` to `generateMesh`, colour the ground from slope and deposition in the same graph, and scatter by those maps.

```jsonl
{"op":"put","name":"Meadow","position":[40,-0.06,0],"scale":[200,0.1,200],"color":[0.08,0.1,0.05],"roughness":0.95}
{"op":"generateTexture","name":"Valley","size":256,"seed":11,"normalStrength":8,"nodes":{"ridge":{"kind":"fractal","type":"ridged","scale":3,"octaves":6,"seed":3},"roll":{"kind":"fractal","scale":2,"octaves":5,"seed":5},"rough":{"kind":"mix","a":"roll","b":"ridge","t":0.55},"dome":{"kind":"gradient","shape":"radial","radius":0.55},"soft":{"kind":"smoothstep","input":"dome","low":0,"high":1},"land":{"kind":"multiply","a":"rough","b":"soft"},"worn":{"kind":"erode","input":"lift","iterations":60,"strength":5,"thermal":0.3,"relief":0.25,"focus":8},"height":{"kind":"channel","input":"worn","channel":"r"},"flow":{"kind":"channel","input":"worn","channel":"g"},"laid":{"kind":"channel","input":"worn","channel":"b"},"steep":{"kind":"slope","input":"height","scale":0.12},"flat":{"kind":"smoothstep","input":"steep","low":0.3,"high":0.15},"rock":{"kind":"ramp","input":"height","stops":[[0,"#4d4034"],[0.5,"#6a5b4d"],[1,"#958b81"]]},"grass":{"kind":"mix","a":"rock","b":"#3f4f26","t":"flat"},"fan":{"kind":"smoothstep","input":"laid","low":0.2,"high":0.8},"color":{"kind":"mix","a":"grass","b":"#8b7656","t":"fan"},"lift":{"kind":"multiply","a":"land","b":1.3}},"outputs":{"color":"color","height":"height","flow":"flow","deposition":"laid","slope":"steep"}}
{"op":"generateMesh","name":"Valley","form":"plane","span":[24,24],"segments":256,"rings":256,"heightMap":"Valley/height","displacement":6,"midpoint":0}
{"op":"put","name":"Hills","mesh":"Valley","position":[40,0,0],"material":"Valley","roughness":0.9}
{"op":"generateGrowth","name":"Fir","seed":11,"triangleBudget":30000,"trunk":{"length":3,"radius":0.08,"taper":0.05,"segments":10,"flare":0.4},"levels":[{"count":30,"start":0.1,"end":0.98,"length":0.36,"falloff":0.92,"radius":0.25,"angle":1.45,"arrangement":"whorl","whorl":4,"gravity":0.35},{"count":14,"start":0.1,"length":0.4,"angle":0.8,"arrangement":"alternate","randomness":0.3}],"envelope":{"kind":"cone","size":[2.2,3.2,2.2],"center":[0,1.6,0]},"bark":{"color":[0.26,0.19,0.14],"roughness":0.9},"leaves":{"count":28,"size":[0.12,0.01],"start":0,"shape":"needle","droop":0.15,"bend":0.75,"color":[0.1,0.19,0.09]}}
{"op":"scatter","name":"Firs","sources":["Fir"],"surface":"Hills","count":40,"seed":5,"slope":[0,22],"height":[0,2.2],"spacing":1.2,"scale":[0.6,1.2],"align":0}
{"op":"assert","path":"/entities/Firs 40/mesh","equals":"Fir"}
{"op":"generateForm","name":"Stone","triangleBudget":2000,"form":{"kind":"displace","amplitude":0.06,"frequency":3,"seed":2,"part":"stone","color":[0.12,0.11,0.1],"roughness":0.9,"children":[{"kind":"ellipsoid","radii":[0.22,0.15,0.2]}]}}
{"op":"scatter","name":"Debris","sources":["Stone"],"surface":"Hills","count":120,"seed":4,"mask":"Valley/deposition","spacing":0.4,"scale":[0.6,1.6],"tilt":0.6,"align":0.7,"offset":-0.03,"as":"mesh"}
{"op":"put","name":"Debris","mesh":"Debris"}
{"op":"render","width":640,"height":400,"backend":"metal","viewpoint":{"position":[55,5.5,15],"lookAt":[40,2,0],"fovY":0.8},"png":"@renders/valley.png"}
```

Notes on the numbers:

- `relief` on `erode` should equal `displacement` over the span (6 / 24 = 0.25), so the carving sees the slopes the mesh will have.
- `midpoint: 0` keeps the lowest point at y = 0. The default 0.5 sinks half the land below the ground.
- The growth reply lists 23,844 wood triangles and 11,816 needles; 403 twigs were too thin to mesh and were left out, their needles kept. Needles of 0.12 by 0.01 m, 28 per twig, read as foliage at this distance. A first try with 8 twigs per branch and 16 needles of 0.08 m looked like bare sticks.
- `slope: [0,22]` and `height: [0,2.2]` keep the firs on the lower, gentler ground. `align: 0` stands them upright on a slope.
- The stones use `mask` (read at the surface's texture coordinates, so the surface needs them: `generateMesh` planes have them, forms do not) and `as: "mesh"` to bake 120 copies into one model. A merged scatter is built in world coordinates where the surface stands, so put it at the origin.

For final quality: texture `size` 1024, `iterations` 80, mesh `segments` and `rings` 512, and a growth budget of 150,000 with `lod: [0.25]` for distant copies. At 1024 erosion takes about 6 s.

**Turned, fluted and repeated parts.** A fluted column is a cylinder with a `radial` ring of capsules cut out. A twisted pillar is a rounded box inside `twist`. A balustrade is one `revolve` profile in a `repeat`, joined to a rail. A planter is a rounded box with a box subtracted.

```jsonl
{"op":"put","name":"Court","position":[-40,-0.05,0],"scale":[30,0.1,30],"color":[0.25,0.24,0.22],"roughness":0.95}
{"op":"generateForm","name":"Column","triangleBudget":60000,"sharpAngle":40,"form":{"kind":"subtract","part":"marble","color":[0.42,0.4,0.37],"roughness":0.35,"children":[{"kind":"cylinder","radius":0.2,"height":2.4,"position":[0,1.2,0]},{"kind":"radial","count":16,"children":[{"kind":"capsule","from":[0.2,0.15,0],"to":[0.2,2.25,0],"radius":0.035}]}]}}
{"op":"generateForm","name":"Twist","triangleBudget":30000,"form":{"kind":"twist","angle":3.1416,"part":"marble","color":[0.42,0.4,0.37],"roughness":0.35,"children":[{"kind":"box","size":[0.3,2.4,0.3],"round":0.03,"position":[0,1.2,0]}]}}
{"op":"generateForm","name":"Rail","triangleBudget":80000,"form":{"kind":"union","part":"stone","color":[0.45,0.42,0.38],"roughness":0.8,"children":[{"kind":"repeat","count":[7,1,1],"spacing":[0.3,0,0],"centered":true,"children":[{"kind":"revolve","profile":[[0,0],[0.07,0],[0.07,0.05],[0.04,0.08],[0.075,0.3],[0.03,0.52],[0.05,0.56],[0.05,0.6],[0,0.6]]}]},{"kind":"box","size":[2.2,0.08,0.18],"round":0.01,"position":[0,0.64,0]}]}}
{"op":"generateForm","name":"Planter","triangleBudget":40000,"form":{"kind":"subtract","part":"clay","color":[0.45,0.2,0.12],"roughness":0.8,"children":[{"kind":"round","radius":0.02,"children":[{"kind":"box","size":[0.6,0.45,0.6],"position":[0,0.225,0]}]},{"kind":"box","size":[0.5,0.45,0.5],"position":[0,0.5,0]}]}}
{"op":"put","name":"Column","mesh":"Column","position":[-40.8,0,-1]}
{"op":"put","name":"Twist","mesh":"Twist","position":[-39.2,0,-1]}
{"op":"put","name":"Rail","mesh":"Rail","position":[-40,0,0]}
{"op":"put","name":"Planter","mesh":"Planter","position":[-41.7,0,0.8],"yaw":0.4}
{"op":"render","width":640,"height":400,"backend":"metal","viewpoint":{"position":[-37.6,1.4,3.8],"lookAt":[-40.2,1.0,-0.4],"fovY":0.75},"png":"@renders/forms.png"}
```

`radial` copies about the Y axis through the node's own origin, so place the copy at the radius (here `[0.2, ..., 0]`) inside it. `repeat` with `centered: true` spreads seven balusters 0.3 m apart about the middle. `round` grows the box by its radius, so the planter's foot sits 2 cm below its `position`; sink or lift it to suit.

## Scatter

- `count` keeps trying until that many fit and reports `placed` when the limits leave less room. `density` is copies per square metre and is an expectation, not a promise. `exact: true` refuses instead of placing fewer.
- `as: "instances"` (default) makes one entity per copy, named `<name> 1`, `<name> 2` and so on, at most 4,096. Use `as: "mesh"` for anything that never moves, or `"auto"`.
- Masks: any registered single-channel map, such as `<texture>/deposition`, `/flow`, `/slope` or `/height`. A mask on a surface without texture coordinates reads one texel everywhere and does nothing useful.
- `spacingBySize: true` gives big copies more room than small ones.

## Growth settings that change the look

| Look | What to set |
| --- | --- |
| Broadleaf crown | 2 or 3 `levels`, `angle` about 0.7 to 0.9, an `ellipsoid` `envelope`, `leaves` `shape` `leaf` |
| Conifer | One level of many `whorl` branches (`angle` about 1.45, `falloff` about 0.9, `gravity` 0.35), a `cone` envelope, a trunk `taper` near 0.05, `needle` leaves |
| Shrub | `trunk` `count` 3 to 5 with `spread`, short levels |
| Weeping | `gravity` 1 or more on the last level, `droop` near 1 |
| Bare winter tree | No `leaves`, 4 levels, lower `chance` on the last |

## Mistakes and what the engine says

| Message or symptom | Fix |
| --- | --- |
| `fracture: cannot fracture a solid with no end, such as a bare plane` | Fracture a bounded solid such as a box, then intersect or place it. |
| `strata: blend must be within 0.0...0.1` | `blend` is at most half the bed `thickness` (here 0.2). |
| `twist: angle must be within -100.0...100.0` | Angles are radians. One full turn is 6.2832. |
| `A growth has at most 6 levels` | Fewer levels with more `count` each. |
| `leaves.shape is one of: leaf, card, needle` | Use one of those; size and colour do the rest. |
| `5000 copies is more than the 4096 entities a scatter makes; place fewer or use as: mesh` | `as: "mesh"` or `"auto"`. |
| `Only 8 of 50 copies fit in 4096 tries. Loosen the slope, height, mask, box or spacing limits, or ask for fewer` | Seen with `exact: true`. Without it the same request places 8 and says so in `placed`. |
| `Give a surface to scatter on, or lower and upper for a box to fill` | Name a surface entity, or give a box. |
| `No texture registered as H/color` | A mask must be a single-channel map (`height`, `flow`, `deposition`, `slope`), not `color`. |
| Copies under the ground and on its edges | A `generateForm` ground is a slab with an underside: in a test 16 of 40 copies landed under it. Give `slope: [0, 30]` or a `lower`/`upper` region. The reply's `area` (48 m² for a 4 by 4 m slab) shows it. |
| Scattered mesh far from the ground | A merged scatter is already in world coordinates. `put` it at the origin, not at the surface's position. |
| Terrain half below the floor | `generateMesh` with a `heightMap` centres on `midpoint` 0.5. Pass `midpoint: 0`. |
| Pale, flat rock | Front light and a base colour near 0.4. Light from the side and keep rock colours under 0.35. |

For every field, run `meridian schema` and read `generateForm`, `generateGrowth`, `scatter` and `generateTexture`; the guides are `meridian docs GeneratedModels` and `meridian docs TextureGraphs`.
