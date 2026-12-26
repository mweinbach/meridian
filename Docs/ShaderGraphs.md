# Live shader graphs

A library material's optional `shaderGraph` runs at each shaded point on the model. The same surface inputs feed the existing BSDF on visible fragments, reflections and secondary rays. A graph can respond to the viewing angle even when no input has changed. There is no resolution setting or bake step. [Texture graphs](TextureGraphs.md) still generate image assets. You can read one of those assets with an image node.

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

`shaderInputs` patches literal values and links on existing nodes as one validated edit. A null field resets its default or disconnects that port. The material is unchanged if any field fails. Use a full graph for structural changes. `get`, `list`, copies, scene saves and reloads retain the authored graph. The scene contains no executable source. Projects and scene packages should retain the original material and referenced textures. GLB and USD exports only carry the underlying standard fields and maps. They cannot represent this graph.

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

Connected values are clamped to 0…1 at the surface. Unconnected surface inputs retain their existing material values, including animation. Inline scalar overrides and pins still win. Normal, ORM, cutout, emission, physical contact and principled layer settings remain on the material. The outputs form one PBR surface, with the renderer still computing lighting and applying wetness and other effects.

## Node reference

IDs are 1–64 letters, digits, underscores or hyphens. The graph accepts up to 18 nodes and four distinct color texture keys. Unconnected UV inputs use mesh UVs. Other unconnected node inputs read zero, so an editor can store a work in progress. Cycles, missing sources, wrong types, unknown ports, bad literals and missing texture assets are rejected even on disconnected nodes.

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

Scalar literals and UV mapping components are limited to ±1024. Frequency is in 0…1024. Keep procedural frequencies appropriate for the projected size of the object. Very fine patterns can alias.

## Renderer coverage

The software rasterizer and CPU path tracer interpret the program directly. Metal raster (including the direct renderer), Metal ray tracing and desktop GL/GLES evaluate the same operations in shader code. GL and Android use four fixed sampler references and a row of float instruction data. Graph math uses linear colors and explicit level-zero image reads. Filtering of ordinary material maps, view-dependent rays, and lighting differ across renderers, so compare the pattern and BSDF response rather than expecting pixel-identical frames.

Use regular mesh surfaces for parity. Graph coordinates follow the primary interpolated UVs. Blended box projections and fork seams apply their additional sampling to the existing maps. Specialized ocean, fluid, particle, strand and modeling passes can replace or bypass the standard surface. Graphs do not change silhouettes, alpha, displacement, normal maps or emissive light sampling. No map files are written by editing or rendering a graph.
