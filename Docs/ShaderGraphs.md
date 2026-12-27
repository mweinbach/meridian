# Live shader graphs

A library material's `shaderGraph` can mix live, view-dependent shading with UV layers shared by the renderers. The graph stays editable. Meridian builds the maps in memory when the graph or a source image changes. The existing BSDF, light sampler and shadow code consume them. [Texture graphs](TextureGraphs.md) generate separate reusable image assets.

## Edit a material in Studio

1. In **Materials**, create or select a library material. Assign it to the objects you want to shade. Use **Make Unique** first for a local variation.
2. In **Surface**, choose **Add Live Shader Graph**. Start with **Checker example**, or add individual nodes. The editor arranges them in dependency order, with **Surface** at the right.
3. Click an output circle and a matching input. Cyan carries UV coordinates, orange carries one number and mint carries RGB. Each input menu also lists compatible sources and can disconnect a wire. A second wire to the same input replaces the first. Cycles are rejected.
4. Change the colors, frequency or finish while looking at the viewport. Every object using the material and its library swatch updates. The graph window stays open while you inspect the scene. Undo and redo use Studio's scene history. Save the scene to keep the graph, including unwired nodes. Remove the graph to return to the underlying surface fields.

## Edit from an agent

Use `material` with `action:"set"`. Supplying `shaderGraph` replaces the whole graph, omitting it keeps it, and `null` removes it. A node name in a socket is a link. Values, frequency, texture keys and mapping vectors are literal parameters.

```jsonl
{"op":"material","action":"set","name":"Glaze","shaderGraph":{"nodes":{"cool":{"kind":"color","value":[0.04,0.09,0.4]},"warm":{"kind":"color","value":[0.9,0.44,0.09]},"eye":{"kind":"facing"},"paint":{"kind":"mix","a":"cool","b":"warm","factor":"eye"}},"outputs":{"color":"paint","roughness":"eye"}}}
{"op":"put","name":"Cup","mesh":"sphere","position":[0,1,-3],"visualMaterial":"Glaze"}
{"op":"material","action":"set","name":"Glaze","shaderInputs":{"warm":{"value":[0.05,0.65,0.6]},"paint":{"factor":null}}}
{"op":"material","action":"get","name":"Glaze"}
```

`shaderInputs` patches literal values and links on existing nodes as one validated edit. A null field restores a default or disconnects a port. The material is unchanged if any field fails. Use a full graph for structural changes. Copies, project saves and reloads retain nodes, links, referenced images and the UV bake size. Both GLB and USD flatten the graph for interchange.

Try [WetLantern.jsonl](../Examples/WetLantern.jsonl) in a scratch project. It builds a rain-beaded illuminated lantern, changes the UV offset and lamp strength, then moves closer. Its three small renders include a path trace. Inspect the surface ports in Studio and select the bake size above the graph. Each change uses the same undo history as other material edits.

```jsonl
{"op":"material","action":"shaderInfo","name":"WetLantern"}
{"op":"material","action":"set","name":"WetLantern","shaderInputs":{"rain":{"frequency":18},"pulse":{"value":0.92}}}
```

Run [LiveShader.jsonl](../Examples/LiveShader.jsonl) from the repository root in a scratch project for two small before/after raster frames and one CPU path trace.

```sh
meridian project create ShaderLab --workspace "$ws" --no-remember
meridian run Examples/LiveShader.jsonl --workspace "$ws" --project ShaderLab
```

## Surface inputs

| Output | Type | Composition |
| --- | --- | --- |
| `color` | color | Linear tint multiplied by the material color, entity tint, model part and albedo map |
| `roughness` | scalar | Replaces the material factor before ORM green and the renderer's roughness floor |
| `metallic` | scalar | Replaces the material factor before ORM blue |
| `normal` | normal | Tangent normal. Slopes add to the existing normal map in the same tangent frame |
| `bump` | scalar | Height per UV repeat. Central differences add a slope to the tangent normal. Start with 0.001 times your mask |
| `emission` | color | Linear HDR multiplier on the emission map. Without a radiance color the factor defaults to white times emission strength. Mapped emitters participate in path light sampling |
| `opacity` | scalar | With a positive alpha cutoff, multiplies albedo alpha for visible and shadow cutouts. Otherwise multiplies the smooth opacity map |
| `transmission` | scalar | Multiplies the transmission map. The material factor, IOR, attenuation and metalness still govern transmission |
| `displacement` | scalar | Signed distance along the posed vertex normal, clamped to ±1 object unit. The displaced render mesh is shared by camera, shadows, rays and exports |

Color, roughness, metallic, opacity and transmission clamp to 0…1. Emission keeps positive HDR values. Unconnected ports retain material values, including animation. Inline scalar overrides and pins still win. A connected layer composes with the resolved map, including any inline map override. Use a subdivided UV mesh for displacement. Existing vertices move and normals follow the surface. No tessellation, physics or collision changes are applied.

## Node reference

IDs are 1–64 letters, digits, underscores or hyphens. The graph accepts 128 nodes and 16 distinct image keys. Unconnected UV inputs use mesh UVs. Other links read zero, with flat tangent normals by default. Validation covers disconnected nodes. A texture key must have one interpretation throughout the graph.

| Kind | Returns | Links and parameters |
| --- | --- | --- |
| `uv` | UV | Interpolated mesh coordinates |
| `mapping` | UV | `uv` multiplied by `scale` (default [1,1]) plus `offset` (default [0,0]) |
| `u`, `v` | scalar | Corresponding component of `uv` |
| `facing` | scalar | Absolute cosine between the interpolated normal and the viewing direction before normal mapping |
| `scalar` | scalar | `value`, default 0.5 |
| `color` | color | `value` as linear RGB in 0…1, or an sRGB `#rrggbb` string. Default white |
| `image` | color | `texture` names a registered color texture. Reads RGB at `uv` with repeat addressing and bilinear filtering at level zero |
| `checker`, `wave` | scalar | Alternating cells across UV or a sinusoid along U. `frequency` is cells or cycles per repeat, default 8 |
| `add`, `multiply` | scalar | Sum or product of scalars `a` and `b` |
| `invert` | scalar | One minus scalar `x` |
| `luminance` | scalar | Rec. 709 luminance of `color` |
| `mix`, `blend` | color, scalar respectively | Interpolate `a` and `b` with scalar `factor` clamped to 0…1 |
| `tint` | color | Componentwise product of colors `a` and `b` |
| `scaleColor` | color | Multiply `color` by scalar `strength` |
| `rgb` | color | Pack scalar `r`, `g`, `b` |
| `subtract`, `divide`, `minimum`, `maximum`, `power` | scalar | Operate on `a`, `b`. Division returns zero for a divisor smaller than 10⁻⁶ in magnitude. Power returns zero for a nonpositive base and limits exponents to ±16 |
| `clamp`, `smoothstep` | scalar | Saturate `x` or interpolate cubically from `low` to `high`. Reversed edges work. Equal edges give a step |
| `noise` | scalar | Deterministic cubic value noise on `uv`, controlled by `frequency`. Repeats every 251 lattice cells |
| `rotate`, `combineUV` | UV | Rotate `uv` around the center by scalar `turns`, or pack scalar `u` and `v` |
| `normalMap`, `normalImage` | normal | Decode a linear encoded `color` or read a registered linear normal `texture` at `uv`. A flat RGB normal is [0.5,0.5,1] |

Scalar literals and UV mapping components are limited to ±1024. Frequency is in 0…1024. Keep procedural frequencies appropriate for the projected size of the object. Very fine patterns can alias.

## Renderer coverage

The first three outputs run per hit when their combined dependencies fit 18 nodes and four images. The same prefix runs in software, CPU path tracing, Metal raster and rays, GL and GLES. Additional layers and over-budget UV programs are sampled at texel centers over one repeating UV square. Their mipmaps use the ordinary material samplers, with no extra live image slots. Set the optional graph field `bakeSize` to 64, 128, 256 (default) or 512. Choose enough samples for the finest visible detail. Sub-texel features can alias. Use the material's existing UV transform to animate a static field without rebuilding the maps.

`facing` is legal only within the live prefix. A view-dependent UV field or an oversized view-dependent prefix fails validation. Studio reports the selected path above the graph. Hover for diagnostic details or request `material.shaderInfo`. CPU and Metal use the existing principled layers. Standard GL/GLES previews smooth opacity and dielectric transmission as opaque. Alpha cutouts, tangent normals and emission maps still work there. Ordinary material shadow rules apply. Raster shadow maps use binary coverage. The ray pipelines sample smooth masks as principled maps. Specialized water, fluid, strand and modeling passes may replace the standard surface.

GLB and USD export regular UV maps and displaced triangles. GLB packs smooth coverage in base color alpha and uses KHR_materials_transmission for the transmission map. USD carries transmission as Meridian metadata. A portable surface cannot preserve a view-dependent response, so automatic export captures `facing` at 1. Keep the project for editing. For a chosen angle or resolution use `try program.bake(over: base, size: 512, facing: 0.5)` on the original resolved material before binding. It returns a standard material. Omitting the angle for a view-dependent bake throws. `program.resolve(into: &material)` binds the hybrid material for a custom draw. Library assignments do this automatically.
