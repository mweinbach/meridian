# Water marks on basin surfaces

A rising basin wets the parts of a solid between the local bed and the
water surface. After withdrawal the submerged band stays darker and
gradually loses its gloss. This is a material response. It never removes
water, changes buoyancy or adds particle mass to a scene.

## Reproduce a receding line

Run the following block from the repository root after a release build.
It writes three PNGs in a new temporary directory. To use an MCP session,
start with a fresh scene, call each operation by name and omit `op`.

```sh
ws="$(mktemp -d)"
.build/release/meridian serve --workspace "$ws" <<'JSONL'
{"op":"reset","terrain":false}
{"op":"put","name":"Pool","basin":{"columns":48,"rows":24,"cellSize":0.05,"level":0.58}}
{"op":"put","name":"Timber","position":[-0.36,0.48,0],"scale":[0.31,0.96,0.31],"color":[0.26,0.13,0.063],"surface":"wood"}
{"op":"put","name":"Steel","position":[0.36,0.48,0],"scale":[0.31,0.96,0.31],"color":[0.41,0.42,0.43],"metallic":0.85,"surface":"metal"}
{"op":"camera","position":[0,0.91,2.15],"pitch":-0.20,"fovY":0.62}
{"op":"render","width":800,"height":450,"backend":"software","png":"full.png"}
{"op":"adjustBasin","name":"Pool","xz":[0,0],"radius":5,"volume":-10}
{"op":"render","width":800,"height":450,"backend":"software","png":"damp.png"}
{"op":"render","width":800,"height":450,"backend":"software","ticks":180,"png":"drying.png"}
{"op":"assert","path":"/tick","equals":0}
JSONL
echo "$ws"
```

The starting volume is approximately 1.67 m³. The requested drain
exceeds the amount in the pool, so it empties the pool. The final image
shows three seconds of drying on an isolated copy. The live clock stays
at zero. The same commands accept the Metal backend on Apple devices.

## Physical inputs

The solver records the highest recently wetted depth and elapsed seconds
in each cell. Draining a basin directly captures its pre-drain level even
if the world clock has never advanced. A restored checkpoint includes
the damp marks. Viewing a shot, switching cameras and sampling a probe
do not change them.

The baseline capillary length is √(σ/(ρg)). Surface tension σ is 0.073 N/m.
The density and gravity are the same world values as the flow solver.
At the defaults the length is about 2.73 mm. An empirical wick profile
scales that length using open porosity and surface retention. The shader
darkens the existing pigment and lowers its roughness. The texture's
grain, seams, normal map and metallic response remain visible.

An entity's named physical material takes precedence over the material
bound to its color texture. Otherwise the surface preset supplies
porosity. The nominal half-life is about 3.3 s for wood and 0.92 s for
metal. A smooth final fade retires old marks by 16 s. Changing porosity
changes absorption and drying immediately.

## Geometry and limits

- A vertical face probes 0.68 cell widths toward its outward normal.
  Horizontal surfaces read their own column. The two sides of a tall
  narrow bank can have different waterlines. The probe checks the bed
  as well as the top to keep a raised pool from wetting the space below.
- The current contact follows the local grid. The historical mark on
  a moving root is one immersion plane sampled at its center, stored in
  local coordinates and transformed with its children. It approximates
  a large hull spanning several waves. A dry arrival does not inherit
  a previous object's mark from the floor.
- The atlas contains the nearest eight visible basins whose origins are
  within 60 km per axis and at most 96 retained carrier planes. Current
  contact still works for other objects inside these grids. Coarse cells
  can show steps along a sloping bank. Choose spacing fine enough for the
  narrowest opening.
- The Metal and GL passes append the grid data to the existing shoreline
  texture without changing the ocean image or its cut table. The software
  rasterizer and both path tracers apply the same material response.

Run `swift test -c release --filter BasinFilmTests` for the material,
barrier, large-coordinate, carrier, snapshot and ocean coexistence checks.
