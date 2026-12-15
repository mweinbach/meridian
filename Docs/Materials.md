# Share surface materials across a scene

A visual material is a named look saved with the scene. Entities bind it with `visualMaterial`. When you edit the material, every user changes on the next frame in the Metal raster, CPU and Metal path tracers, the software renderer, desktop GL and Android. GLB and USD exports, `packageScene`, footsteps, vibration, fracture debris and asset validation all read it through `VisualMaterial.resolve`, the same function the renderers use.

Scenes saved before material libraries existed load and render exactly as before. The library is stored under an optional `visualMaterials` key, which is written only when the library is not empty. An entity's `visualMaterial` field is likewise omitted until you set it.

## What a material holds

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

These presets are always available and cannot be redefined: `matte`, `plastic`, `rubber`, `steel`, `gold`, `glass`, `stone`, `wood`, `skin` and `lamp`. `steel` and `gold` link to the `metal` physical material. `rubber`, `stone` and `wood` link to the physical material of the same name. Bind a preset directly with `"visualMaterial":"steel"`, or copy it with `base` and change the copy.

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

What is still approximate: the chart is coarse, about 0.7 m a texel, so the wall right beside the sign's sides is somewhat darker than a path trace shows, where the chart blends the wall with the part hidden behind the sign. In the Metal raster the chrome ball of the lamp room reflects less of the room than in the software rasteriser, which leaves that preset about 5% darker there. Smooth surfaces in a closed room still reflect the sky in both rasterisers, where a path trace reflects the room.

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

**The mesh keeps its charts.** Blending is done in the renderers from the surface's position and normal. The mesh still carries the charted coordinates, so whatever reads coordinates alone sees them:

| Target | What it shows |
| --- | --- |
| Software rasteriser | Blended |
| Metal real-time and film raster | Blended. Draws that blend use their own copy of the surface shader, compiled when a frame first meets one; every other draw keeps the shader it had |
| CPU path tracer | Blended |
| Metal path tracer | Blended |
| Desktop GL and Android | The charted coordinates, with the hard lines. These renderers were left as they are |
| glTF and USD export | The charted coordinates. Neither format can say "mix three projections by the normal", so the exported mesh carries the same coordinates the charted look uses |
| Saved scenes and `packageScene` | `blend` is saved with the mapping, and written only when it is not zero |

**Emitters.** An emission map under a blended projection glows blended in all four renderers. The light it gives off agrees with what is drawn: the path tracers' light lists weigh each patch of a triangle by the blended map, and the rasterisers' area lights are fitted to the blended glow (`EmitterShapes.swift`, `RayEmitters.swift`). Both read the map with the same projections and weights as the camera does. `BoxBlendTests` checks the glow each renderer draws against that function, and the power of the fitted lights against the glow.

**Existing scenes** render exactly as before: a mapping saved without `blend` reads as 0, and 0 takes the old path in every renderer. The rock presets in `Examples/Models`, `Boulder.jsonl` and `RidgedBoulder.jsonl`, set `"blend":0.2`; the other rock presets colour by part and have no maps to blend.

**What it costs.** Each map is read up to three times where projections meet and once elsewhere, and a normal map is turned into up to three frames. Median time to render one 1280 × 720 frame in the Metal raster on an Apple M5 Ultra, from `profile` over 240 frames, three runs each, with `RidgedBoulder.jsonl`'s rock filling the view:

| Mapping | Before | Now |
| --- | --- | --- |
| Box, no `blend` | 0.90 to 0.93 ms | 0.90 to 0.93 ms |
| Box, `"blend":0.2` | — | 1.35 to 1.39 ms |

A scene that does not blend costs what it did. One that does pays about half a millisecond per full screen of blended surface at this size, less as it covers less of the view.

**What is approximate.** The path tracers filter each projection's map over the ray's footprint as it crosses that projection, which is close to, but not the same as, the rasterisers' screen-space filtering; fine maps far away can look a shade softer or sharper. Where `blend` is small and the surface is very rough, a projection can come and go across a few pixels, which shows as a short fade rather than a line. Texture stretch on faces that lean far from every axis is unchanged: the blend hides the lines, not the stretch.

## Animation

A sequence or loop can animate a library material with the target `material:<name>`. The `color`, `emission`, `emissionStrength`, `metallic` and `roughness` fields are animatable, and every user of the material changes together. Material tracks change only what is drawn. The stored library value, saves and gameplay are untouched. Loops apply first, in name order, and the active sequence's tracks apply on top. Presets can't be animated directly; copy one into the library first.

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
