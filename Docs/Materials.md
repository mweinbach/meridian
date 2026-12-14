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
| `uv` | `uvMapping` object | Projection, scale, offset and rotation |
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
| Software rasteriser | Yes, per texel, added after lighting | No. Add a light to the entity (`light`) to stand in for it |
| Metal real-time and film raster | Yes, per texel, added after lighting, so it feeds bloom | Only through the scene's indirect lighting (`environment.indirect`), which gathers the map texel by texel at a coarse level. It casts no sharp shadows. Add a `light` for a direct, shadowed contribution |
| Desktop GL and Android | No change: they do not read the map | No |

Direct sampling of emitters is unbiased: it changes the noise, not the image a render converges to. `EmissionLightTests` checks a panel-lit room against the closed form, with sampling on and off.

Emitters are sampled by area, so a very large dim emitter and a tiny bright one are both handled. A scene with thousands of separate emitting objects is still one list with one sample per bounce; noise grows with how many of them matter at a point.

A polished object beside a bright emitter throws caustics, which a path tracer renders as scattered bright pixels. `clamp` on `render` limits them at the cost of some bounced light; see [Bright single pixels](Environments.md#bright-single-pixels).

`Examples/Emission` holds three scenes lit only by emission: a generated neon sign in a room, glowing cracks from a texture graph, and a lamp panel over three spheres. Run them in a project, as the texture presets are run:

```sh
meridian project create Lab --workspace "$ws" --no-remember
meridian run Examples/Emission/NeonSign.jsonl --workspace "$ws" --project Lab
```

Each writes a CPU path-traced, a Metal path-traced and a Metal raster still to `Lab/Renders`. The raster still shows the glow and none of its light, as the table says.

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

`put` accepts `visualMaterial` (a string, or `null` to unbind), and `emissionMap` and `emissionStrength` beside `emission`. `inspect` and `assert` expose the library at `/visualMaterials/<name>/<field>`. The MCP tool schema types each field, including the action enum, ranges and nullable map keys.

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
