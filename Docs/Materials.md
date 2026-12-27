# Share surface materials across a scene

A visual material is a named look saved with the scene. Entities bind it with `visualMaterial`. When you edit the material, every user changes on the next frame in the Metal raster, CPU and Metal path tracers, the software renderer, desktop GL and Android. GLB and USD exports, `packageScene`, footsteps, vibration, fracture debris and asset validation all read it through `VisualMaterial.resolve`, the same function the renderers use.

Scenes saved before material libraries existed load and render exactly as before. The library is stored under an optional `visualMaterials` key, which is written only when the library is not empty. An entity's `visualMaterial` field is likewise omitted until you set it.

## What a material holds

In Studio, **Materials → Surface → Add Live Shader Graph** opens the [live shader editor](ShaderGraphs.md). Wire textures, procedural patterns and view-dependent inputs into color, roughness and metallic. Changes reach every assigned object on the next draw. The library serializes the graph in the scene, and the agent can change individual parameters with `shaderInputs`.

| Field | Range | Meaning |
| --- | --- | --- |
| `color` | linear RGB radiance, ≥ 0 | Base colour; multiplies `texture` |
| `emission` | linear RGB radiance, ≥ 0 | Emitted radiance |
| `emissionMap` | `texture` asset | Colour map whose texels multiply `emission`. With no emission colour the map glows at its own values |
| `emissionStrength` | 0…65504 | Multiplies the emitted radiance. Left out, it is 1 |
| `metallic`, `roughness` | 0…1 | Factors; multiply the ORM map's blue and green channels |
| `texture` | sRGB `texture` asset | Colour map; alpha drives `alphaCutoff` |
| `normalMap` | `normal` asset | Tangent-space normal map |
| `orm` | `orm` asset | Occlusion, roughness and metalness in red, green and blue |
| `height` | `height` asset | Height in metres. It is validated, bundled and exported as USD displacement, but renderers do not displace with it yet |
| `shading` | `standard`, `foliage`, `skin`, `hair`, `fabric`, `eye`, `glass` | Shading model |
| `alphaCutoff` | 0…1 | Alpha test threshold |
| `uv` | `uvMapping` object | Projection, scale, offset and rotation, and for a box projection an optional `blend` ([below](#box-projection-without-seams)) |
| `physicalMaterial` | scene or built-in physical material | Density, friction and sound for contact mechanics |

Texture keys must name registered assets of the right kind. `physicalMaterial` must exist in the scene's physical library or among the built-ins. A key may be at most 160 characters. The library holds at most 4,096 materials.

### Presets

These presets are always available and cannot be redefined: `matte`, `plastic`, `rubber`, `steel`, `gold`, `glass`, `stone`, `wood`, `skin`, `lamp`, `carPaint`, `ceramic`, `clearGlass`, `frostedGlass`, `velvet`, `wax` and `jade`. `steel` and `gold` link to the `metal` physical material. `rubber`, `stone` and `wood` link to the physical material of the same name. Bind a preset directly with `"visualMaterial":"steel"`, or copy it with `base` and change the copy.

## Precedence

An entity's inline look is applied on top of its material, field by field. The defaults leave the material unchanged:

| Inline field | Rule |
| --- | --- |
| `color` | Multiplies the material colour; white is neutral |
| `emission` | Adds to the material emission |
| `emissionMap`, `emissionStrength` | Override when set |
| `metallic` | Overrides when nonzero, or when pinned |
| `roughness` | Overrides when it is not 0.7, or when pinned |
| `texture`, `normalMap`, `orm`, `shading`, `alphaCutoff`, `uv`, `physicalMaterial` | Override when set |

For example, `{"visualMaterial":"Hull","color":[1,0.5,0.5]}` reddens one hull while it keeps the shared maps and roughness. A model part's own GLB material resolves first, and the entity's resolved look then applies on top with the same rules.

An inline metallic of 0 or roughness of 0.7 normally means "inherit". To override a material with exactly those values, pin the field with `materialOverrides`, a sorted list of field names:

```json
{"id":"Rail","visualMaterial":"steel","metallic":0,"materialOverrides":["metallic"]}
```

Only `metallic` and `roughness` can be pinned, because every other field already has a neutral value that can't be mistaken for an override. The list must be nonempty, sorted and free of duplicates. Scenes without pins don't write the key, so existing scenes load, resolve and save exactly as before. `extract` and `assign` with `keepOverrides:false` clear pins along with the rest of the inline look.

## Emission

A surface emits `emission` × `emissionMap` × `emissionStrength`, in the engine's radiance units: the same units as `environment.sunColor` and a panorama's pixels. A white wall under a sun of 5 reflects about 1.6, so an emission of 1 to 3 reads as a lit screen, 10 to 40 as a lamp, and several hundred as a bare filament.

- **Colour only.** `"emission":[6,5,3]` glows evenly.
- **A map.** `emissionMap` names a `texture` asset. Its texels multiply the colour, so a sign glows in its letters and stays dark between them. With `emission` left at zero the map glows at its own values, as if the colour were white.
- **Range above one.** A PNG stops at 1. Put the brightness in `emissionStrength`, or use an OpenEXR map, which keeps its values up to 65504. `generateTexture` writes one with `"exr":["emission"]` (see [TextureGraphs](TextureGraphs.md)).
- **Material sets.** `put` with `"material":"Name"` binds `Name/emission` when the set has one, along with the colour, normal and ORM maps. Nothing else is needed for a generated material to glow.

What each renderer does with it:

| Renderer | Sees the glow | Lights other surfaces |
| --- | --- | --- |
| CPU path tracer (`render` with `samples`) | Yes, per texel | Yes. Emitting triangles are sampled directly at every bounce, weighted by their power, and combined with scattered rays by multiple importance sampling. A map is sampled in proportion to its brightness, so a thin bright line in a dark map is found as easily as a full panel |
| Metal path tracer (`backend: metal` with `samples`) | Yes, per texel | Yes, with the same light list and the same weighting |
| Software rasteriser | Yes, per texel, added after lighting | Yes, directly. Each emitting surface becomes a few area lights, described [below](#light-from-emission-in-the-rasterisers). The four that matter most are shadowed with rays |
| Metal real-time and film raster | Yes, per texel, added after lighting, so it feeds bloom | Yes, directly, from the same area lights. The four that matter most are shadowed through depth maps. Light that has bounced comes from `environment.indirect`, which carries emitter light on through further bounces |
| Desktop GL and Android | No change: they do not read the map | No, as before: these two renderers were left as they are. Add a `light` to the entity to stand in for its glow |

Direct sampling of emitters is unbiased: it changes the noise, not the image a render converges to. `EmissionLightTests` checks a panel-lit room against the closed form, with sampling on and off.

Emitters are sampled by area, so a very large dim emitter and a tiny bright one are both handled. A scene with thousands of separate emitting objects is still one list with one sample per bounce; noise grows with how many of them matter at a point.

A polished object beside a bright emitter throws caustics, which a path tracer renders as scattered bright pixels. `clamp` on `render` limits them at the cost of some bounced light; see [Bright single pixels](Environments.md#bright-single-pixels).

`Examples/Emission` holds three scenes lit only by emission: a generated neon sign in a room, glowing cracks from a texture graph, and a lamp panel over three spheres. Run them in a project, as the texture presets are run:

```sh
meridian project create Lab --workspace "$ws" --no-remember
meridian run Examples/Emission/NeonSign.jsonl --workspace "$ws" --project Lab
```

Each writes four stills to `Lab/Renders`: CPU path-traced, Metal path-traced, Metal raster and software raster.

### Light from emission in the rasterisers

The software rasteriser and the Metal raster light a scene from its emitting surfaces without any setup. Nothing has to be baked, and an emitter that moves, or whose `emission` or `emissionStrength` is animated, lights from where it is and at its brightness in every frame.

**What an emitter becomes.** Each emitting draw is fitted with a few simple lights, from the same list of emitting triangles and the same texel means the path tracers sample, so both kinds of renderer agree on where a surface is bright:

| Surface | Light |
| --- | --- |
| A flat face of a closed body, such as a lamp panel or a screen | A rectangle that shines from its front |
| An open sheet, such as a plane | A rectangle that shines from both faces, as the sheet does when path traced |
| A ball, a bulb or any rounded mesh | A sphere of the same area |
| A mesh some two and a half times longer than it is wide, such as a strip or a neon tube | A tube |
| A mesh with up to six flat faces | A rectangle for each face, and a sphere for what is left |

A face with an emission map is lit from where the map is bright. A map that is mostly dark with one bright part gives a rectangle around that part. A face whose light is uneven is cut in two where its light parts, again and again, into at most eight rectangles. Each rectangle that is still uneven also carries a 32 × 32 picture of its own brightness, so that a stone on a bed of lava is lit by the cracks beside it and not by the average of the whole bed. Every texel of the picture is filled, however narrow the piece, and a point beside the rectangle reads it as finely as the part of the light nearest to it, so a wall right beside a sign is lit smoothly along the sign's edge.

**How a surface is lit.** The diffuse part uses the exact form factor of a rectangle or a sphere, including the case where the surface's own horizon cuts the light. The glossy part takes the one point of the light nearest the mirror direction and widens the highlight for the angle the light fills. This representative point was chosen over linearly transformed cosines because it needs no fitted lookup tables in either renderer and gives the software rasteriser and the shaders the same few lines. Its cost is accuracy on rough metal at grazing angles, where a highlight is somewhat wider than a path trace shows.

**Shadows.** The four emitting draws that matter most to the view are occluded. The Metal raster draws a cube of 512 pixel depth maps about each one and filters it wider the further a blocker stands from what it shades, so a shadow sharpens toward contact as it does under an area light. The software rasteriser casts sixteen rays a pixel at each of them. These are not shadowed:

- emitters past the first four, and lights that were merged for the budget;
- anything seen in a planar reflection;
- hair strands as casters in the Metal raster.

Water, liquid, glass and whitewater take no light from emitters.

The Metal raster casts shadows from one place, the centre of the light. Only what stands above the plane of the surface being shaded can hide light from it, so the cube counts no blocker beneath that plane, and a shadow fades in as a light sinks toward a surface's horizon. A round body close to a large light is therefore shaded as the software rasteriser shades it, without a band where it turns away from the light's centre.

**Budget.** A frame evaluates at most 32 of these lights. Each is scored by its power over one plus the square of its distance from the eye. Over budget, the top 24 are kept as they are and the rest are folded into 8 spheres that give off the same total power, so no light is dropped. `render` reports what happened:

```json
{"emitters":{"found":41,"kept":32,"merged":17,"shadowed":4}}
```

`found` counts fitted lights, `kept` those evaluated, `merged` those folded into spheres, and `shadowed` the draws that cast shadows. Set a lower budget, or zero to turn the lights off, on the environment. `null` restores 32:

```json
{"op":"environment","emitterBudget":8}
```

**The switch.** An entity with a glow and a `light` of its own is taken to be a lamp whose light already stands for its glow, and its emission lights nothing in the rasterisers. Any other emitter lights the scene. `emissionLight` on `put` says otherwise in either direction, and `null` returns to that rule:

```json
{"op":"put","name":"Lens","emissionLight":false}
{"op":"put","name":"Lamp","light":{"intensity":3,"radius":6},"emissionLight":true}
```

Use `false` for a glowing lens or pane that has a separate light in `environment.lights` beside it. In Studio the same switch is **Emission lights the scene** under the emission colour, and the budget is **Emitter lights** under **Environment**. The path tracers always light from every emitter and ignore both.

**How close it is.** `EmitterRenderTests` holds a floor under a panel to the closed form `EmissionLightTests` uses: 0.533 against 0.549 in all three rasterisers. `EmitterLightCommandTests` renders the three presets and compares the mean luminance of everything that is lit and does not itself emit:

| Preset | Path traced | One bounce | Software | Metal raster |
| --- | --- | --- | --- | --- |
| LampPanel | 0.230 | 0.218 | 0.222 | 0.212 |
| LavaCracks | 0.109 | 0.109 | 0.109 | 0.115 |
| NeonSign | 0.056 | 0.043 | 0.054 | 0.056 |

Both rasterisers are within 8% of the path trace. `environment.indirect` carries emitter light past its first bounce: each path the cache traces for its one bounce also notes how much of what it brings back came from emitters and which receiver it ended on, and that light is passed from receiver to receiver along the same paths, read from each chart as the renderers read it, until a bounce adds less than 1% of the first or eight have been carried. No ray is cast for this. Sky, sun and point lights keep their one bounce, so a scene without emitters is lit as before. Before this the neon room was about a fifth darker than its path trace, mostly on the walls that face away from the sign. Both room presets set `"indirect":1`; without it a closed room keeps the open sky's ambient light and gets no bounced light at all.

The chart is coarse, about 0.7 m a texel, and the renderers read between texels. A texel on the wall hidden behind the sign, or on the floor under a crate, sees only what stands a few centimetres in front of it, so the wall beside the sign used to read half its light from the dark behind the sign and came out about a fifth darker than the path trace in a band half a metre wide at the sign's sides. A texel more than half of whose paths end within 10 cm is now taken as buried: its emitter light, in the first bounce and in every bounce carried after it, is the weighted mean of the open texels beside it in the same chart, a texel that shares a side counting twice one that shares a corner, and buried texels with no open neighbour are filled ring by ring from those filled before them. That band is now within 2% of the path trace in both rasterisers (`testWallBesideTheNeonSignsSidesReadsLikeItsPathTrace`). Only emitter light is filled, so a scene without emitters is lit to the bit as before, and sky, sun and point lights still read buried texels as they did. Choosing the buried texels again costs about 0.03 ms a frame in Stormwatch, and only when a retraced path frees or buries one.

What is still approximate: in the Metal raster the chrome ball of the lamp room reflects less of the room than in the software rasteriser, which leaves that preset about 5% darker there. Smooth surfaces in a closed room still reflect the sky in both rasterisers, where a path trace reflects the room.

**A scene with no emitter** takes none of these paths and renders the same bytes as before. The Metal raster keeps two copies of the shaders that light a surface and a hair strand, one with emitter light and one without, and a view with no emitter light draws with the second. A scene without emitters, or with the budget at zero, therefore costs what it did before.

**What it costs.** Median time to render one 1280 × 720 frame in the Metal raster on an Apple M5 Ultra, from `profile` over 240 frames, three runs each:

| Scene | Emitter lights | Before | Now |
| --- | --- | --- | --- |
| Four boxes under a sun and one point light | none | 0.61 to 0.63 ms | 0.61 to 0.64 ms |
| Stormwatch, `emitterBudget` 0 | off | 4.9 to 5.1 ms | 4.9 to 5.2 ms |
| Stormwatch | 4, all shadowed | 4.9 to 5.1 ms | 6.1 to 6.4 ms |
| LampPanel | 6, the faces of one shadowed draw | 0.60 to 0.63 ms | 0.79 to 1.10 ms |
| LavaCracks | 1, shadowed | 0.66 ms | 0.79 to 1.02 ms |
| NeonSign | 8, the pieces of one shadowed draw | 0.62 ms | 0.89 to 0.98 ms |

Stormwatch's four are its two clock hands, the steward's lamp and the observatory fire. About 0.6 ms of its 1.3 ms goes to drawing their shadow cubes and the rest to shading. Set `emitterBudget` to 0 in a scene where that light is not worth its time.

Carrying emitter light past its first bounce is done on the CPU while the scene is built, not while it is drawn. In Stormwatch, whose clock hands move, so the cache relights every frame, it adds about 0.65 ms to building the scene: 3.1 to 3.6 ms before, 3.9 to 4.2 ms now. The neon room does not change once its cache has settled and builds in about 0.05 ms either way. A scene without emitters does none of it.

**Existing scenes.** These emitters have a separate light beside them and are now marked `emissionLight: false`, so they look as they did: the lamps, reactor and corona of Foundry and Stormwatch, the lantern lenses of Harbor and Lightkeeper, Lightkeeper's sunstone, star chart and buoy beacons, the arc core and optics of Breakwater's beacon, the lamp globe of the Breakwater bench levels, and the lens and porch lantern of Studio's headland. Emitters without a light beside them, such as the clock hands and steward of Stormwatch, Breakwater's window panes and the fire of the observatory that stands on generated terrain, now light what is near them.

## Box projection without seams

A box projection (`"uv":{"projection":"box"}`) gives each region of a mesh one of six flat projections, one per side of a box. On a rough shape such as a boulder the regions meet along stepped lines where the texture turns. `blend` hides those lines: near a change of direction the surface reads the maps along each direction its normal leans towards and mixes them by how far it leans, so one projection fades into the next. This is often called triplanar mapping.

```json
{"op":"put","name":"Rock","mesh":"Ridged Boulder","material":"Basalt","uv":{"projection":"box","scale":[0.7,0.7],"blend":0.2}}
```

| Field | Range | Meaning |
| --- | --- | --- |
| `blend` | 0…0.5, box only | 0, the default, keeps the hard lines. Above 0, a projection has a say wherever its part of the surface normal is within `blend` of the largest part. Where two directions meet, 0.2 fades over about 8 degrees on either side of the turn, 0.3 over about 12 and 0.5 over about 21 |

`blend` is refused on any projection other than `box`, and outside 0…0.5: past 0.5 a projection could still count where its side of the box turns away, and its map would show mirrored. The mix is weighted by the square of how far past that threshold each part of the normal reaches, so a face that leans clearly one way reads its one projection, exactly as before.

**What blends.** The colour, ORM, normal and emission maps. A normal map is not averaged texel by texel: each projection's texel is turned on to the surface in that projection's own tangent frame first, and only the turned normals are mixed. The same texel leans a different way in each frame, so averaging the texels would point the bumps the wrong way between two directions.

**What does not.** Surfaces that must read their maps at one place keep the charted coordinates: anything with an `alphaCutoff` (the cutout is tested along shadow rays and in shadow passes by coordinates), and `hair`, `eye`, liquid, water, terrain, rain and whitewater surfaces, which have coordinates or shading of their own. A draw with no map at all, or a mesh of strands, also stays as it is. For these `blend` is ignored.

**The mesh keeps its charts.** Blending is done in the renderers from the surface's position and normal. The mesh still carries the charted coordinates. Whatever reads coordinates alone is given a bake of the blend instead, described below:

| Target | What it shows |
| --- | --- |
| Software rasteriser | Blended |
| Metal real-time and film raster | Blended. Draws that blend use their own copy of the surface shader, compiled when a frame first meets one; every other draw keeps the shader it had |
| CPU path tracer | Blended |
| Metal path tracer | Blended |
| Desktop GL and Android | Blended, from the bake; forked bark is baked too. The bake runs in the background the first time a draw is seen. Until it is ready, a few seconds for a large rock, the draw shows the charted coordinates with the hard lines. `meridian-play --smoke` waits for it before its capture |
| glTF (`exportModel`) and USD (`exportUSD`) | Blended, from the bake; forked bark is baked too: the mesh is written on a layout of its own, with colour, ORM, normal and emission maps baked from the blend or the two sets. `"bakeBlend":false` writes the charted coordinates and the material's own maps instead. A USD part that deforms over time, and a modelled shape written with `polygons`, keep the charts |
| Saved scenes and `packageScene` | `blend` is saved with the mapping, and written only when it is not zero |

**The bake.** Neither glTF nor USD can say "mix three projections by the normal" or "mix two sets of bark coordinates by weight", and the GL renderers do not try, so these get the blend baked into ordinary maps. The mesh, at the draw's scale, is cut into charts of faces within 40 degrees of one another. Each chart is laid flat by looking at it along its mean normal, which needs no solve (`MeshUnwrapOptions.projected`); a chart that would fold is split. Every texel of the new layout reads the material's maps at its point of the surface exactly as the software rasteriser does. The normal map is turned on to the surface there and written back in the tangent frame of the new layout. Texels up to two outside a chart read the surface continued past its edge, so filtering across a chart edge shows no seam. Maps are square, a power of two from 256 to 2,048 texels, chosen to keep the texel density of the material's own maps. The colour, roughness, metallic and emission factors are not baked: they stay on the material and scale the baked maps as they scaled the originals. A map the material lacks is not baked. If the layout cannot be made, the draw keeps its charts. The last eight bakes are kept, by mesh, scale, maps and mapping.

Forked bark uses the same bake. Each texel of the new layout finds its triangle and the corners' shares of it, works out the two sets at its point and mixes the maps by the weight, as the software rasteriser draws them. A normal map texel is turned on to the surface in each set's own tangent frame before the turned normals are mixed, then written back in the new layout's frame. The baked draw keeps the single layout and maps, with `forked` off and no fork data in its vertices. Map sizes come from the texel density of the mesh's own bark coordinates.

`RidgedBoulder.jsonl`'s rock, 1.08 million triangles, bakes to 2,048 × 2,048 in about 10 s on an Apple M5 Ultra; its `exportModel` takes 14 s, where the charted export took 6 s. `BoxBlendTests` reimports the glTF and the USD and checks that every triangle reads what the live blend reads: colour and ORM within 0.015, normals within 2.6 degrees. `ForkBakeTests` checks the same for forked bark at triangle corners and centres, and that the baked colour does not slip across edges in the fork region.

**Emitters.** An emission map under a blended projection glows blended in all four renderers. The light it gives off agrees with what is drawn: the path tracers' light lists weigh each patch of a triangle by the blended map, and the rasterisers' area lights are fitted to the blended glow (`EmitterShapes.swift`, `RayEmitters.swift`). Both read the map with the same projections and weights as the camera does. `BoxBlendTests` checks the glow each renderer draws against that function, and the power of the fitted lights against the glow.

**Existing scenes** render exactly as before: a mapping saved without `blend` reads as 0, and 0 takes the old path in every renderer. The software rasteriser's sun shadows did change with this work, for every scene: the faint outline it drew on the blended boulder came from the shadow map, not the blend. Where smooth normals cover a faceted shape the old lookup shadowed the facets that turn from the sun as hard patches. It now steps off the surface along the normal as the Metal raster does (see [Lighting and weather](Authoring.md#lighting-and-weather)), and the outline is gone. The rock presets in `Examples/Models`, `Boulder.jsonl` and `RidgedBoulder.jsonl`, set `"blend":0.2`; the other rock presets colour by part and have no maps to blend.

**What it costs.** Each map is read up to three times where projections meet and once elsewhere, and a normal map is turned into up to three frames. Each projection's place and footprint are worked out once and serve every map, and a draw without a colour or emission map skips those reads rather than reading the white texture that stands in for them. All of this is done at the start of the surface shader, so none of it is held through the lighting.

Measured on an Apple M5 Ultra with `RidgedBoulder.jsonl`'s rock filling a 1280 × 720 view in the Metal raster. The GPU column is the median fragment time of the main pass over 270 frames of `profile`, from a Metal System Trace, two runs each. The frame column is the median frame time from `profile` over 240 frames, 24 runs each, the two builds taking turns:

| Mapping | GPU, main pass, before | GPU, now | Frame, before | Frame, now |
| --- | --- | --- | --- | --- |
| Box, no `blend` | 0.43 to 0.48 ms | 0.43 ms | 1.31 ms | 1.31 ms |
| Box, `"blend":0.2` | 0.88 ms | 0.78 to 0.79 ms | 1.76 ms | 1.65 ms |

A scene that does not blend costs what it did. One that does pays about 0.36 ms of GPU time per full screen of blended surface at this size, down from 0.45 ms, less as it covers less of the view. The frame times were taken while other work kept the machine busy, so they are higher than the 0.90 to 0.93 ms and 1.35 to 1.39 ms measured for the first version on a quiet machine, and vary by about 0.2 ms from run to run; the GPU times are not affected. The rewrite changes no pixel: renders before and after are identical.

**What is approximate.** The bake is capped at 2,048 texels a side, so a large surface comes out softer than the live blend: RidgedBoulder's rock gets about 470 texels a metre where its granite has 717. The bake's normals are written in a tangent frame that is constant over each triangle, so a glTF or USD reader that builds its own frame from smooth vertex normals turns them slightly differently. The path tracers filter each projection's map over the ray's footprint as it crosses that projection, which is close to, but not the same as, the rasterisers' screen-space filtering; fine maps far away can look a shade softer or sharper. Where `blend` is small and the surface is very rough, a projection can come and go across a few pixels, which shows as a short fade rather than a line. Texture stretch on faces that lean far from every axis is unchanged: the blend hides the lines, not the stretch.

## Animation

A sequence or loop can animate a library material with the target `material:<name>`. The `color`, `emission`, `emissionStrength`, `metallic`, `roughness`, `specular`, `specularTint`, `ior`, `clearcoat`, `clearcoatRoughness`, `sheen`, `sheenRoughness`, `sheenTint`, `transmission`, `attenuationColor`, `attenuationDistance`, `subsurface`, `subsurfaceRadius`, `subsurfaceScale`, `opacity`, `anisotropy` and `anisotropyRotation` fields are animatable, and every user of the material changes together. Material tracks change only what is drawn. The stored library value, saves and gameplay are untouched. Loops apply first, in name order, and the active sequence's tracks apply on top. Presets can't be animated directly; copy one into the library first.

Renaming a material retargets its tracks. Deleting it removes them, and a loop left with no tracks is removed too. Scenes without material tracks save exactly as before.

## Operations

`material` takes an `action`, which is one of the following:

- `list`: materials, preset names and the users of each material.
- `get`: one material or preset.
- `set`: create or update a material. Start from `base`, then apply only the fields you pass.
- `rename`: rename a material and rebind its users.
- `remove`: delete a material. Rejected while any entity uses it.
- `assign`: bind `entities`. `keepOverrides:false` also resets their inline looks to neutral. `name:null` unbinds them.
- `users`: list the entities that use a material.
- `extract`: turn an entity's inline look into a new material and bind it.

Every change is validated before anything commits. A rejected edit leaves the library, its users and their derived masses untouched.

```sh
m="$PWD/.build/release/meridian"
ws="$(mktemp -d)"
cat > "$ws/materials.jsonl" <<'EOF'
{"op":"createProject","path":"Yard","remember":false}
{"op":"generateMaterial","name":"Rust","pattern":"paintedSteel","size":128}
{"op":"material","action":"set","name":"Hull","base":"steel","roughness":0.35,"texture":"Rust/color","normalMap":"Rust/normal","orm":"Rust/orm"}
{"op":"put","name":"Bow","position":[0,1,0],"visualMaterial":"Hull"}
{"op":"put","name":"Stern","position":[3,1,0],"visualMaterial":"Hull","color":[1,0.6,0.6]}
{"op":"material","action":"set","name":"Hull","roughness":0.2}
{"op":"assert","path":"/visualMaterials/Hull/roughness","equals":0.2}
{"op":"put","name":"Lamp","mesh":"sphere","position":[1.5,2,0],"emission":[6,5,3],"roughness":0.3}
{"op":"put","name":"Beacon","position":[-2,1,0],"emissionMap":"Rust/color","emissionStrength":4}
{"op":"material","action":"extract","name":"Warm lamp","entity":"Lamp"}
{"op":"material","action":"users","name":"Hull"}
{"op":"save"}
EOF
"$m" run "$ws/materials.jsonl" --workspace "$ws"
```

`users` returns `["Bow","Stern"]`. After `extract`, `Lamp` binds `Warm lamp` and its inline fields return to neutral, so its render does not change. Reloading `Scenes/main.scene.json` restores the library and every binding.

### Physical links

A material's `physicalMaterial` becomes the default contact material for each user whose own field is not set. Mass, friction, footsteps and impact sounds follow it. Changing the link recomputes the derived mass of every dynamic user in the same transaction. A texture asset's own physical material is used only when neither the entity nor its visual material names one.

### Agents and MCP

`put` accepts `visualMaterial` (a string, or `null` to unbind), and `emissionMap` and `emissionStrength` beside `emission`. `put.uv` and `material.uv` take `blend` beside `projection`, `scale`, `offset` and `rotation`, and the MCP schema gives it its range. In Studio the UV mapping group, on an entity and in the material editor, shows a Blend slider when the projection is `box`; choosing another projection sets it back to 0. `inspect` and `assert` expose the library at `/visualMaterials/<name>/<field>`. The MCP tool schema types each field, including the action enum, ranges and nullable map keys.

## Swift API

```swift
try game.setVisualMaterial(VisualMaterial(color: V3(0.8, 0.7, 0.6), roughness: 0.4, texture: "Planks"), named: "Deck")
var deck = Entity(id: "Deck", position: D3(0, 1, 0))
deck.visualMaterial = "Deck"
try game.upsert(deck)
try game.renameVisualMaterial("Deck", to: "Teak")
try game.assignVisualMaterial("steel", to: ["Rail"], keepOverrides: false)
let look = game.appearance(of: game.entities["Deck"]!)   // the resolved Entity every renderer draws
```

`setVisualMaterial(nil, named:)` deletes a material and throws while it has users. `visualMaterialUsers(_:)` returns sorted IDs.

## Principled PBR layers

Every `VisualMaterial` (and `Material`) accepts optional physical BSDF layer fields. All of them default to `nil` and are omitted from saved JSON, glTF exports, and USD exports when unused. When every layer field is `nil` (or set to its neutral default), renderers take the unchanged legacy code path with zero extra uniform reads.

Layer fields live on `VisualMaterial` / `Material` (not inline on `Entity`, matching `height`), and are resolved through `VisualMaterial.applyLayers(of:library:to:)` alongside `VisualMaterial.resolve`. Non-nil fields on a bound `VisualMaterial` override the corresponding field of an imported model part's GLB material; `nil` fields leave the imported layer intact.

### Fields and ranges

| Field | Range | Default | Meaning |
| --- | --- | --- | --- |
| `specular` | 0…2 | `1` | Scales dielectric $F_0$: $F_{0,\text{diel}} = \min(1, F_{0,\text{ior}} \cdot \text{specular} \cdot \text{specularTint})$, with $F_{90,\text{diel}} = \min(1, \text{specular})$. Matches glTF `KHR_materials_specular` `specularFactor` over 0…1; `0` removes dielectric reflection |
| `specularTint` | linear RGB 0…1 | `[1, 1, 1]` | Tint multiplying dielectric $F_0$ |
| `ior` | 1…3 | `1.5` | Dielectric index of refraction. Sets $F_{0,\text{ior}} = ((n - 1)/(n + 1))^2$ (`0.04` at `1.5`) and controls Snell's-law refraction and total internal reflection for `transmission` |
| `clearcoat` | 0…1 | `0` | Weight of an IOR 1.5 ($F_0 = 0.04$) dielectric GGX coat over the base layer. Attenuates the base layer by $1 - \text{clearcoat} \cdot F_{\text{coat}}(N \cdot V)$ |
| `clearcoatRoughness` | 0…1 | `0.03` | GGX roughness of the clearcoat lobe |
| `sheen` | 0…1 | `0` | Weight of an Estevez-Kulla Charlie microfiber retro-reflection layer over the coat and base. Attenuates lower layers by $1 - \max(\text{sheen} \cdot \text{sheenTint}) \cdot E_{\text{sheen}}(N \cdot V, \alpha_s)$ |
| `sheenRoughness` | 0…1 | `0.5` | Sheen roughness ($\alpha_s = \max(0.07, r^2)$) |
| `sheenTint` | linear RGB 0…1 | `[1, 1, 1]` | Linear RGB tint of the sheen layer |
| `transmission` | 0…1 | `0` | Dielectric transmission weight (applied to the $1 - \text{metallic}$ fraction) |
| `attenuationColor` | linear RGB 0…1 | `[1, 1, 1]` | Volume transmittance color reached after travelling `attenuationDistance` metres |
| `attenuationDistance` | 0.0001…10⁶ m | `nil` (none) | Beer-Lambert absorption distance. Extinction is $\sigma_t = -\ln(\max(\text{attenuationColor}, 10^{-4})) / d$ |
| `thinWalled` | `true` / `false` | `false` | When `true`, skips Snell's-law refraction bending and Beer-Lambert volume absorption, and uses thin two-sided diffuse translucency for `subsurface` |
| `subsurface` | 0…1 | `0` | Subsurface scattering weight (applied to the opaque dielectric fraction) |
| `subsurfaceRadius` | 0.0001…10 m / ch | `[1, 0.2, 0.1]` | Per-channel relative mean free path in metres |
| `subsurfaceScale` | 0…10 m | `0.02` | Global multiplier on `subsurfaceRadius` in metres |
| `opacity` | 0…1 | `1` | Smooth geometric opacity, distinct from `alphaCutoff` |
| `anisotropy` | 0…1 | `0` | Anisotropic GGX microfacet strength using the Disney/Blender aspect split (`ax = alpha / sqrt(1 - 0.9 * a)`, `ay = alpha * sqrt(1 - 0.9 * a)`). `0` stays isotropic |
| `anisotropyRotation` | 0…1 turns | `0` | Rotates the tangent frame `(T, B)` around the shading normal in full turns (`0...1` turn = `0...2*pi` radians, matching Blender). Degenerate UV tangents fall back to a deterministic orthonormal basis |
| `energyCompensation` | `true` / `false` | `false` | When `true`, enables Turquin analytic multiple-scattering GGX energy compensation `1 + F0 * (1 / E_ess(mu, alpha) - 1)` using a 17x17 Catmull-Rom LUT of the exact height-correlated Smith-GGX directional albedo `E_ess`. `nil` or `false` keeps legacy single-scattering renders bit-identical |
| `clearcoatMap` | `texture` asset | `nil` | Single-channel (`r`) texture multiplying `clearcoat` (defaults scalar to `1` when `clearcoat` is omitted) |
| `sheenMap` | `texture` asset | `nil` | Single-channel (`r`) texture multiplying `sheen` (defaults scalar to `1` when `sheen` is omitted) |
| `transmissionMap` | `texture` asset | `nil` | Single-channel (`r`) texture multiplying `transmission` (defaults scalar to `1` when `transmission` is omitted) |
| `opacityMap` | `texture` asset | `nil` | Single-channel (`r`) texture multiplying scalar `opacity` (and shadow transmittance in path tracers) |

### Built-in layered presets

- `carPaint`: deep metallic crimson (`metallic: 0.72`, `roughness: 0.34`) under a crisp clearcoat (`clearcoat: 1`, `clearcoatRoughness: 0.03`).
- `ceramic`: warm off-white porcelain (`roughness: 0.14`, `ior: 1.54`, `clearcoat: 0.75`, `clearcoatRoughness: 0.04`).
- `clearGlass`: smooth refractive dielectric (`roughness: 0.01`, `ior: 1.52`, `transmission: 1`).
- `frostedGlass`: rough transmissive glass (`roughness: 0.28`, `ior: 1.52`, `transmission: 0.98`).
- `velvet`: deep plum base (`roughness: 0.88`, `specular: 0.25`) with bright grazing sheen (`sheen: 1`, `sheenRoughness: 0.32`, `sheenTint: [0.85, 0.55, 0.98]`).
- `wax`: warm beeswax (`roughness: 0.38`, `ior: 1.44`, `subsurface: 0.85`, `subsurfaceRadius: [1.0, 0.38, 0.12]`, `subsurfaceScale: 0.08`).
- `jade`: polished nephrite green (`roughness: 0.26`, `ior: 1.61`, `clearcoat: 0.25`, `subsurface: 0.75`, `subsurfaceRadius: [0.18, 0.9, 0.32]`, `subsurfaceScale: 0.06`).

### Renderer behavior

| Renderer | Layered BSDF | Transmission | Subsurface | Opacity |
| --- | --- | --- | --- | --- |
| CPU & Metal path tracers | Full energy-conserving layered BSDF with VNDF sampling, uniform-hemisphere sheen sampling, exact dielectric Fresnel, and MIS with direct lights | Rough GGX VNDF refraction (Snell's law + total internal reflection) with exact per-segment Beer-Lambert absorption inside closed meshes, or unbent thin-walled transmission. Shadow rays accumulate tinted non-caustic transmittance | Isotropic random-walk inside the struck mesh (up to 24 steps, Russian roulette after step 6) using Chiang single-scattering albedo mapping and hero-wavelength per-channel MIS over `subsurfaceRadius * subsurfaceScale`, with Lambertian direct lighting at the exit point. Thin-walled or `subsurfaceScale == 0` uses two-sided diffuse translucency | Stochastic passthrough without consuming bounce budget (capped at 32 passthroughs per ray) |
| Metal, Metal 4, and Software rasterisers | Exact `specular`/`ior`, clearcoat (direct + roughness-filtered environment), and Charlie sheen (direct + directional-albedo environment) | Sorted back-to-front translucent pass reading a copied opaque backdrop with screen-space refracted offset, multi-tap frost blur, and chord-estimated Beer-Lambert tint (raster approximation; falls back to refracted environment in planar reflections) | Normalized per-channel wrap diffuse plus forward-peaked backlit translucency scaled by `subsurfaceRadius * subsurfaceScale` | Back-to-front blending over the opaque backdrop (per-draw nearest front face to avoid double-blending back walls) |
| Desktop GL & Android | Unchanged (reads base PBR fields; compiles cleanly with the extended `Material` struct) | - | - | - |

### Offline transport for a window shot

For a CPU film render set `"renderer":"cpuPath","transport":"offline"` on the [job item](FilmOutput.md#render-jobs), or set `renderer.transport = .offline` on a `RayRenderer`. The setting applies to the frame and its lighting passes, including shutter samples. Omitting `transport` keeps the existing sampling, single absorbing solid and approximate tinted direct shadows. Validation rejects offline transport on Metal path tracing, Metal rasterization and software rasterization before rendering. The Metal kernel keeps its existing single-solid and water state.

- **Glass and water.** Use closed, outward-wound draws with principled `transmission: 1`, `thinWalled: false` and the absolute `ior` of each medium. For a filled glass, nest a 1.333 liquid solid inside 1.52 glass. A closed 1.0 region displaces liquid with air. Avoid coincident triangles. The innermost draw supplies the current extinction. Transmission changes the stack, while reflection and total internal reflection leave it alone. Absorption uses the actual segment length in metres. Each path stores at most 16 boundaries. A single first back face can initialize a lens inside a solid. The tracer does not infer a whole enclosing hierarchy at the lens. The legacy thin glass surface stays a sheet.
- **Caustics.** Use a finite window light or an emissive panel. For a matte receiver, half of the diffuse directions can target a cone covering a nearby refractor. The density used for direct light and continuation includes both proposals. The cone guides sampling only. The resulting path must still hit the geometry, refract, survive absorption and reach a source. Straight shadow connections through a refracting solid are suppressed. The solar disc is also evaluated on refracted escape. Ideal point sources have no area for a continuation ray to hit, so use a finite source for caustics. The first 16 eligible draws supply proposals, and other draws retain ordinary BSDF sampling. Start with 10–12 bounces for a tumbler, leave `clamp` and adaptive stopping off, and raise `samples` for small bright windows.
- **Skin and wax.** On a closed draw with positive `subsurfaceScale`, the CPU walk starts at the refracted angle, measures free flights against the skin draw alone, and samples internal Fresnel reflections. The diffuse exit is an approximation. The walk ends after 64 events at most, with roulette after six collisions. Keep each skin shell in one draw. Set scale and radius in scene metres, then check thin areas such as the ear against thicker cheek geometry. Open sheets still need `thinWalled`.

[WindowTransport.jsonl](../Examples/WindowTransport.jsonl) compares the same closed drink and two wax thicknesses at identical tick, sample and bounce budgets. Both outputs are small and deliberately unclamped.

```sh
ws="$(mktemp -d)"
meridian project create Window --workspace "$ws" --no-remember
meridian run Examples/WindowTransport.jsonl --workspace "$ws" --project Window
```

For a seed-controlled hardware comparison, `swift test -c release --filter OfflineTransportTests` checks Fresnel, masking, slab and shell absorption, the white furnace, the window lens and the wax free-flight distribution. Run `MERIDIAN_TRANSPORT_PNG_DIR="$ws" swift test -c release --filter OfflineTransportTests/testWindowStudy` to write the same two seeded camera views to `window-standard.png` and `window-offline.png`. On a ray-tracing Mac, `swift test -c release --filter PrincipledMaterialTests/testCPUAndMetalPathTracerAgreement` checks the standard kernels.

### Interchange mapping

- **glTF / GLB:** imports and exports `KHR_materials_ior`, `KHR_materials_specular` (when `specular > 1`, exported as `specularFactor: 1` with `specularColorFactor = specularTint * specular` so the `0...1` schema bound holds), `KHR_materials_clearcoat`, `KHR_materials_sheen` (`sheenColorFactor = sheen * sheenTint`), `KHR_materials_transmission`, `KHR_materials_volume` (`thicknessFactor = 0` for `thinWalled: true`, `1` otherwise), and `alphaMode: "BLEND"` (`baseColorFactor.a` ↔ `opacity`). Import also reads `KHR_materials_anisotropy` (`anisotropyStrength`, and `anisotropyRotation` converted from radians to `0...1` turns), `clearcoatTexture`, `sheenColorTexture` (reduced to scalar peak), `transmissionTexture`, and `BLEND` `baseColorTexture` alpha (extracted to `opacityMap` when any texel has alpha below 1). All extensions are omitted when unused. Subsurface has no ratified glTF extension and is omitted from glTF.
- **USD / USDZ:** maps `ior`, `clearcoat`, `clearcoatRoughness`, and `opacity` to `UsdPreviewSurface` `inputs:*`, and stores `specular`, `specularTint`, `transmission`, `sheen`, `sheenRoughness`, `sheenTint`, `subsurface`, `subsurfaceRadius`, `subsurfaceScale`, `attenuationColor`, `attenuationDistance`, and `thinWalled` as `custom` `meridian:*` attributes on `def Material` (omitted when `nil`; passes `usdchecker`).

### Authoring in Studio

In Studio's Material Editor, collapsible sections appear under **Surface** (**Specular & IOR** including the **Energy compensation** toggle, **Anisotropy** with Strength and Rotation in turns, **Clearcoat**, **Sheen**, **Transmission**, **Subsurface**, **Opacity**), and **Maps** includes pickers for **Clearcoat**, **Sheen**, **Transmission**, and **Opacity**. Each starts collapsed when all of its fields are `nil`, routes edits through `Editor.updateMaterial` (undo/redo coalescing and timeline keying via `.keyable`), keeps fields `nil` when returned to their default, and includes a **Reset** button. Swatches preview anisotropy, rotation, and multiple-scattering lift.

### Measured cost and limits

- Uniform packing extends `ObjectUniforms` from 160 to 256 bytes (16 `V4`s), matching `DirectFrame`'s existing 256-byte stride with zero extra uniform-arena bytes. When `lights.z == 0`, shaders skip reading `pbr0...pbr5`. On Metal and Metal 4, `surfacePrincipled` and `surfaceLitPrincipled` are compiled lazily from `meridianPrincipledSource` so the legacy `surface` pipeline stays untouched.
- Path-tracer delta on a single shader ball over a checkerboard floor (Apple M5 Ultra, release build, 6 bounces, standard `metallic: 0.72, roughness: 0.34` vs layered `+ clearcoat: 1, sheen: 0.25`):
  - CPU path tracer (`256×192`, 32 spp): `5309.2 ms` standard vs `5249.2 ms` layered (`-1.1%`, within run-to-run noise).
  - Metal path tracer (`512×384`, 128 spp): `29.6 ms` standard vs `33.9 ms` layered (`+14.4%`).
  - Metal path tracer anisotropic + MS-GGX sweep (`640×220`, 64 spp, 4 bounces, 5 spheres over floor, Apple M5 Ultra release): `64.3 ms`.
- **Limits:**
  - Standard CPU and Metal tracing assume non-overlapping closed refractive solids. For nested draws choose [offline CPU transport](#offline-transport-for-a-window-shot).
  - Random-walk subsurface expects closed meshes; open single-sided surfaces should set `thinWalled: true`.
  - Raster transmission is a single-layer screen-space approximation (no multi-bounce caustics or nested refraction). On Metal and Metal 4, overlapping translucent draws share a single opaque-pass backdrop snapshot, whereas the software rasterizer blends `opacity` back-to-front over the live tile buffer.
  - Standard direct shadows through transmissive solids approximate the Beer-Lambert path length from object scale.
  - By default (`energyCompensation` omitted or `false`), base and clearcoat GGX lobes are single-scattering (preserving legacy renders bit-identically). Enable `energyCompensation: true` for multiple-scattering GGX compensation on the base specular lobe; clearcoat remains single-scattering, and anisotropic multiple scattering uses the isotropic effective roughness `sqrt(ax * ay) = alpha`.
  - Per-channel maps (`clearcoatMap`, `sheenMap`, `transmissionMap`, `opacityMap`) sample the red channel using the shared UV set. They bind at `texture(15..18)` in `surfacePrincipled` / `surfaceLitPrincipled` on Metal and Metal 4 (leaving legacy `surface` untouched) and as bindless `MTLResourceID` fields inside `PathObject` in the Metal path tracer (no extra compute binding slots).
  - Raster shadow maps still use scalar `opacity` and `transmission` thresholds; per-texel shadow transmittance from `opacityMap` and `transmissionMap` runs in the CPU and Metal path tracers.
  - In Metal rasterizers, draws using `boxBlend`, `forked`, or `sceneFaceted` pipeline variants take precedence over `surfacePrincipled`.

### Shader-ball showcase

```jsonl
{"op":"reset","terrain":false}
{"op":"environment","sunDirection":[0.45,0.75,0.48],"sunColor":[3.0,2.8,2.5],"fogDensity":0}
{"op":"material","action":"set","name":"Emerald","base":"clearGlass","attenuationColor":[0.05,0.85,0.25],"attenuationDistance":0.5}
{"op":"material","action":"set","name":"Ghost","color":[0.25,0.55,0.95],"roughness":0.3,"opacity":0.4}
{"op":"put","name":"Floor","mesh":"cube","position":[0,-0.6,0],"scale":[16,0.2,16],"color":[0.7,0.7,0.68],"roughness":0.85}
{"op":"put","name":"PaintBall","mesh":"sphere","position":[-3.0,0.0,0],"scale":[0.5,0.5,0.5],"visualMaterial":"carPaint"}
{"op":"put","name":"VelvetBall","mesh":"sphere","position":[-1.5,0.0,0],"scale":[0.5,0.5,0.5],"visualMaterial":"velvet"}
{"op":"put","name":"GlassBall","mesh":"sphere","position":[0.0,0.0,0],"scale":[0.5,0.5,0.5],"visualMaterial":"Emerald"}
{"op":"put","name":"WaxBall","mesh":"sphere","position":[1.5,0.0,0],"scale":[0.5,0.5,0.5],"visualMaterial":"wax"}
{"op":"put","name":"GhostBall","mesh":"sphere","position":[3.0,0.0,0],"scale":[0.5,0.5,0.5],"visualMaterial":"Ghost"}
{"op":"render","viewpoint":{"position":[0,1.6,5.2],"lookAt":[0,0,0],"fovY":0.52},"width":320,"height":180,"png":"principled-showcase.png"}
```
