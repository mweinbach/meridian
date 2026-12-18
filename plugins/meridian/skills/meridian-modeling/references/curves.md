# Curves, lofts, text, SVG and skin shapes

Four shape kinds build editable polygon meshes from splines, outlines, fonts or graphs. Every result supports a normal `edits` stack afterwards and rebuilds from the saved recipe on load. The `jsonl` blocks below run in order in one fresh project.

## Shape kinds and operations

| Kind or operation | Use it for | Key fields |
| --- | --- | --- |
| `shape` `kind: "curve"` | Swept tubes, bars, trim, or flat extruded fills with bevels | `curve: {splines, resolution, bevel, fill}`. Needs `bevel`, `fill`, or both. |
| `shape` `kind: "loft"` | Surfaces skinned through sections or NURBS patches | `loft: {sections, points, steps, interpolation, caps, rail, at}` or `{patch: {points, weights, order, knots, closed, resolution}}`. `interpolation`: `smooth`, `monotone` (no overshoot), `linear`. |
| `shape` `kind: "text"` | Extruded and bevelled 3D type, flat or along a path | `text: {string, font or systemFont, face, fallback, variation, ligatures, size, lineSpacing, tracking, kerning, alignment, width, depth, bevel, path, deform}`. |
| `shape` `kind: "skin"` | Branching all-quad base cages for sculpting and rigging | `skin: {points, radii, links, names, secondRadii, flatEnds}`. Subdivided twice, it lands on `radii`. `skeleton` `fromShape` turns it into joints. |
| `curveEdit` | Edit points, handles, radius, tilt, weight or topology | `name`, `target` (`splines`, `bevel`, `path`, `sections`, `rail`), `action` (`add`, `insert`, `move`, `remove`, `handle`, `radius`, `tilt`, `weight`, `close`, `open`, `reverse`, `split`, `join`, `fillet`, `offset`, `addSpline`, `removeSpline`), `spline`, `point` or `near`. |
| `importSVG` | Import `.svg` paths, basic shapes, `<style>`, `use`/`symbol` and strokes | `name`, `path` or `svg`, `size` or `scale`, `center`, `colors` (`unite`/`parts`), `strokes` (`tube`/`ribbon`), `depth`, `bevel`, `caps`. |
| `fontInfo` | Inspect metrics, kerning, missing glyphs and embedding licence | `path`, `font` or `systemFont`, optional `face`, `sample`. |

## Notes

- A spline's `kind` is `bezier` (default), `nurbs` or `poly`. Points accept `[x, y, z]` or `{position, in, out, handle, radius, tilt, weight}`. `resolution` is segments per span (1...256, default 12) or `{"error": metres}`.
- Fill and text bevels use a straight skeleton and clamp automatically on thin strokes (`bevelNarrowed: true`, `narrowestBevel`); set `"clamp": false` to refuse instead.
- `systemFont` uses installed fonts on macOS and embeds the used glyph outlines, metrics, kerning and ligatures in the saved scene so it loads on other platforms without the font. On other platforms, register a `.ttf`/`.otf`/`.ttc` with `asset` (`kind: "font"`).
- `importSVG` turns y up and lies in the XY plane facing `+Z`. With multiple fill colours it assigns one part per colour in painter's order.

## Recipe

```jsonl
{"op":"shape","name":"rail","kind":"curve","curve":{"splines":[{"points":[{"position":[-0.5,0,0],"radius":0.7},{"position":[0,0.35,0],"radius":1},{"position":[0.5,0,0],"radius":0.7}]}],"bevel":{"radius":0.025,"sides":8},"resolution":{"error":0.001}}}
{"op":"curveEdit","name":"rail","action":"tilt","point":1,"value":0.5}
{"op":"shape","name":"canopy","kind":"loft","loft":{"patch":{"points":[[[0,0,0],[0.5,0,0],[1,0,0]],[[0,0,0.5],[0.5,0.4,0.5],[1,0,0.5]],[[0,0,1],[0.5,0,1],[1,0,1]]],"order":[3,3],"resolution":[6,6]}}}
{"op":"importSVG","name":"emblem","svg":"<svg viewBox='0 0 100 100'><circle fill='#204080' cx='50' cy='50' r='45'/><rect fill='#e0a820' x='32' y='32' width='36' height='36'/></svg>","size":0.5,"depth":0.03,"bevel":{"width":0.003,"segments":2}}
{"op":"shapeTopology","name":"emblem"}
```

Full guides: `meridian docs Curves` and `meridian docs Modifiers`.
