# Water and buoyancy

Read this when bodies must float, sink or ride waves, or when a scene needs a pond, a tank of sloshing liquid or an open sea.

## Pick the water

| Need | Use |
| --- | --- |
| A pond, river, flood or channel whose surface flows and carries bodies | `put` with `basin`: shallow water on a grid, centered on the entity |
| Liquid you see slosh, pour and splash in a small container | `put` with `liquid`: a closed tank of particles |
| An open sea with swell and breaking waves to the horizon | `environment` with `ocean`, mean level at y 0 |

A body floats by one of two fields, never both:

- `displacement` 0 to 1 is the sealed fraction of the collider's volume. Water density and the body's mass decide the waterline, so a 200 kg 1 m³ crate floats with 0.2 m under. Use 1 for a solid hull. Add `waterDrag`, `ballast` to lower the center of mass, and on the ocean `waveDamping` 0 to 4.
- `buoyancy` 0 to 20 is the maximum lift relative to the body's weight, whatever its size. At 2 it floats half submerged. Use it when the mass is arbitrary.

A body with neither sinks.

## Pond with floating and sunk bodies

A basin is water only. It has no floor collider: give it a solid bed, or a rock sinks through.

```jsonl
{"op":"reset","terrain":false,"seed":5}
{"op":"environment","sunDirection":[-0.4,0.7,0.5],"fogDensity":0}
{"op":"put","name":"Bed","solid":true,"position":[0,-0.25,0],"scale":[8,0.5,8],"color":[0.45,0.4,0.32]}
{"op":"put","name":"Pool","basin":{"columns":40,"rows":40,"cellSize":0.2,"level":1}}
{"op":"put","name":"Crate","body":"dynamic","mass":200,"position":[0,1.3,0],"displacement":1,"color":[0.6,0.42,0.25]}
{"op":"put","name":"Rock","body":"dynamic","mass":2000,"position":[2,1.3,0],"scale":[0.8,0.8,0.8],"displacement":1,"color":[0.35,0.35,0.37]}
{"op":"put","name":"Buoy","body":"dynamic","mass":50,"position":[-2,1.3,0],"scale":[0.6,0.6,0.6],"buoyancy":2,"color":[0.9,0.3,0.15]}
{"op":"step","ticks":300}
{"op":"assert","path":"/entities/Crate/position/1","min":1.25,"max":1.35}
{"op":"assert","path":"/entities/Rock/position/1","min":0.38,"max":0.42}
{"op":"assert","path":"/entities/Buoy/position/1","min":0.9,"max":1.05}
{"op":"basinSample","name":"Pool","xz":[1,1]}
{"op":"basinReport","name":"Pool"}
{"op":"fluidContact","point":[0,0.9,0]}
{"op":"adjustBasin","name":"Pool","xz":[-3,-3],"radius":0.6,"volume":2}
{"op":"step","ticks":30}
{"op":"render","width":640,"height":360,"png":"@renders/water-pond.png","viewpoint":{"position":[0,3.2,6.5],"lookAt":[0,0.8,0],"fovY":0.8}}
```

The crate's center sits at 1.3 (level 1, half height 0.5, 0.2 m under). The rock rests on the bed at 0.4. The buoy, at `buoyancy` 2, sits with its center near the surface. `basinSample` gives bed, surface elevation, depth, current and bed pressure at a world XZ point, or `null` outside the grid. `adjustBasin` pours a positive `volume` in m³, drains a negative one, or stirs with `velocity`.

## Tank of liquid

A `liquid` is a closed box of `size` metres around the entity, so it needs no floor. `fillMax` sets the filled fraction per axis, `spacing` the particle size. Smaller spacing costs time with the cube of the ratio.

```jsonl
{"op":"reset","terrain":false,"seed":6}
{"op":"environment","sunDirection":[-0.4,0.7,0.5],"fogDensity":0}
{"op":"put","name":"Stand","solid":true,"position":[0,-0.1,0],"scale":[3,0.2,2],"color":[0.3,0.3,0.32]}
{"op":"put","name":"Tank","position":[0,0.6,0],"liquid":{"size":[2.4,1.2,1.2],"spacing":0.08,"fillMax":[1,0.5,1]}}
{"op":"put","name":"Cork","body":"dynamic","mass":20,"position":[0,0.9,0],"scale":[0.4,0.4,0.4],"displacement":1,"color":[0.8,0.6,0.3]}
{"op":"step","ticks":180}
{"op":"assert","path":"/entities/Cork/position/1","min":0.5,"max":0.7}
{"op":"liquidReport","name":"Tank"}
{"op":"render","width":640,"height":360,"png":"@renders/water-tank.png","viewpoint":{"position":[0,1.6,3.2],"lookAt":[0,0.4,0],"fovY":0.8}}
```

Change `density`, `gravity`, `dynamicViscosity` in Pa·s, or add a `jet` inside `liquid` with a later partial `put`. Changing `size`, `spacing` or the fill reseeds the particles.

## Open sea

```jsonl
{"op":"reset","terrain":false,"seed":7}
{"op":"environment","ocean":{"height":0.3,"wavelength":10},"sunDirection":[-0.4,0.6,0.6]}
{"op":"put","name":"Buoy","body":"dynamic","mass":50,"position":[0,1,0],"scale":[0.6,0.6,0.6],"buoyancy":2,"color":[0.9,0.3,0.15]}
{"op":"put","name":"Raft","body":"dynamic","mass":300,"position":[3,1,0],"scale":[2,0.4,1.5],"displacement":1,"waveDamping":0.5,"color":[0.55,0.4,0.25]}
{"op":"put","name":"Stone","body":"dynamic","mass":300,"position":[-3,1,0],"scale":[0.5,0.5,0.5]}
{"op":"step","ticks":300}
{"op":"assert","path":"/entities/Buoy/position/1","min":-0.6,"max":0.4}
{"op":"assert","path":"/entities/Raft/position/1","min":-0.4,"max":0.4}
{"op":"assert","path":"/entities/Stone/position/1","max":-5}
{"op":"oceanSample","xz":[3,0]}
{"op":"render","width":640,"height":360,"png":"@renders/water-ocean.png","viewpoint":{"position":[0,2.5,8],"lookAt":[0,0,0],"fovY":0.8}}
```

`oceanSample` returns the wave height, normal and orbital velocity at a world XZ point; `ticks` looks ahead without moving the clock. The sea has no bottom, so the stone falls forever. `physics` with `waterDensity` and `gravity` changes every water at once.

## Mistakes

| What you see | Cause and fix |
| --- | --- |
| A heavy body falls through a basin and keeps going | A basin has no floor. Put a `solid` bed under it, or bake one with `bakeBasinBed`. |
| `invalidEntity("A")` on a body with `displacement` and `buoyancy` | Pick one. |
| `invalidEntity("B")` with `waveDamping` | It needs a positive `displacement`, not `buoyancy`. |
| `invalidEntity("C")` on a `put` with `basin` and `liquid` | One water per entity. |
| `invalidEntity("E")` on a big basin | At most 512 per side and 65,536 cells. Raise `cellSize` instead. |
| `Physics properties require a body` | `displacement` or `buoyancy` on a `solid`. Floating needs `body:"dynamic"`. |
| `basinSample` returns `null` | The point is outside the grid, which spans `columns` × `cellSize` centered on the entity, or the name is wrong. |
| `oceanSample` returns `null` | The scene has no ocean. A `reset` gives none; set `environment.ocean`. |
| A floating body sits too high or too low | `displacement` uses the real mass. Check `mass` against volume × 1000 kg/m³, or switch to `buoyancy`. |

Full guides: `meridian docs Basins`, `meridian docs Liquids`, `meridian docs OceanPhysics`.
