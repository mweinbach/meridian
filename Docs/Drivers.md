# Property drivers

A property driver computes one presented scalar channel of an animatable property, one shape-key weight, or one local rig joint channel from live scene variables using a deterministic math expression and/or an existing Meridian [curve](AnimationCurves.md).

Drivers live in `Game.drivers` (saved as an optional top-level `drivers` array, omitted when empty). Drivers only affect the presentation. A driver leaves authored transforms, colliders and saved entity fields intact. To transfer control to and from rigid simulation, use [physics.kinematic keys](AnimationCurves.md#keyframed-colliders) on a sequence or loop.

## Example: wheel roll, distance lamp and angle dial

Paste these commands into `.build/release/meridian serve`. The repository test `DriversDocTests` executes this block.

```jsonl
{"op":"reset","terrain":false}
{"op":"put","name":"Car","mesh":"cube","position":[2,0,0]}
{"op":"put","name":"Wheel","mesh":"sphere","position":[0,0.5,0]}
{"op":"put","name":"Lamp","mesh":"sphere","position":[5,0,0],"emission":[1,0.7,0.3]}
{"op":"put","name":"Dial","mesh":"cube","position":[0,0,0]}
{"op":"put","name":"Compass","mesh":"cube","position":[0,0,2],"yaw":1.5707963267948966}
{"op":"setDriver","name":"wheelRoll","target":{"kind":"property","target":"entity:Wheel","path":"yaw"},"variables":[{"name":"x","kind":"property","target":"entity:Car","path":"position","channel":0}],"expression":"-x / 0.5"}
{"op":"setDriver","name":"lampGlow","target":{"kind":"property","target":"entity:Lamp","path":"emissionStrength"},"variables":[{"name":"d","kind":"distance","a":{"entity":"Car"},"b":{"entity":"Lamp"}}],"expression":"clamp(10 - d * 2, 0, 10)"}
{"op":"setDriver","name":"dialRamp","target":{"kind":"property","target":"entity:Dial","path":"scale","channel":1},"variables":[{"name":"ang","kind":"angleBetween","a":{"entity":"Dial"},"b":{"entity":"Compass"}}],"curve":{"keys":[{"tick":0,"value":1,"interpolation":"linear"},{"tick":1.5707963267948966,"value":3,"interpolation":"linear"}]}}
{"op":"listDrivers"}
{"op":"evaluateDrivers","names":["wheelRoll","lampGlow","dialRamp"]}
{"op":"presented","name":"Lamp"}
{"op":"world","name":"Lamp"}
{"op":"removeDriver","name":"dialRamp"}
{"op":"removeDriver","name":"dialRamp","ifExists":true}
```

At `Car.position = [2, 0, 0]`:

- `wheelRoll` evaluates to `-4` rad.
- `lampGlow` sees distance `3` m and evaluates to `4`.
- `dialRamp` sees `π/2` rad between the two `+Z` axes and maps it through the curve to `3`.
- `presented` reports `Lamp.emissionStrength = 4`, while `world` keeps the authored value untouched.

## Example: driving rig joints

A driver with `kind: "joint"` writes one local rotation channel (`rotX`, `rotY`, `rotZ` in radians) or one local translation channel (`posX`, `posY`, `posZ` in meters) as an offset from the joint's rest pose. Joint drivers run before pose constraints and feed downstream property and shape-key drivers on the same frame.

```jsonl
{"op":"reset","terrain":false}
{"op":"asset","name":"courier","kind":"model","path":"Examples/Models/Courier.gltf"}
{"op":"put","name":"Courier","mesh":"courier","position":[0,0,0]}
{"op":"put","name":"Slider","mesh":"cube","position":[0.5,0,0]}
{"op":"setDriver","name":"armLift","target":{"kind":"joint","entity":"Courier","joint":"mixamorig:RightArm","channel":"rotX"},"variables":[{"name":"x","kind":"property","target":"entity:Slider","path":"position","channel":0}],"expression":"x * 1.2"}
{"op":"setDriver","name":"foreFollow","target":{"kind":"joint","entity":"Courier","joint":"mixamorig:RightForeArm","channel":"rotX"},"variables":[{"name":"a","kind":"jointAngle","entity":"Courier","joint":"mixamorig:RightArm","axis":"x"}],"expression":"a * 0.5"}
{"op":"evaluateDrivers","names":["armLift","foreFollow"]}
{"op":"joints","entity":"Courier"}
```

With `Slider.position.x = 0.5`, `armLift` drives `mixamorig:RightArm.rotX` to `0.6` rad and `foreFollow` reads the driven angle and sets `mixamorig:RightForeArm.rotX` to `0.3` rad.

## Data model and limits

| Field | Range / rule |
| --- | --- |
| `name` | Required, unique, non-blank, 1...160 characters. |
| `enabled` | Optional boolean, default `true`. Disabled drivers are skipped. |
| `target` | Required `driverTarget`: `property` (`target`, `path`, optional `channel` in `0..<channels`, default `0`), `shapeKey` (`entity`, `shapeKey`), or `joint` (`entity`, `joint`, `channel` in `rotX`, `rotY`, `rotZ`, `posX`, `posY`, `posZ`). |
| `variables` | Required array of 1...16 uniquely named `driverVariable` entries matching `[a-zA-Z_][a-zA-Z0-9_]*`, not colliding with built-in constants or functions. |
| `expression` | Optional math expression, max 1,024 characters, max AST depth 32. |
| `curve` | Optional Meridian `Curve` mapping the expression result (or the sole variable when `expression` is omitted) to the output. |
| `clampMin`, `clampMax` | Optional finite inclusive output bounds with `clampMin ≤ clampMax`. |

At least one of `expression` or `curve` must be provided. When `expression` is omitted, `variables` must contain exactly one variable. At most **2,048** drivers may be stored per scene.

### Variable kinds

| Kind | Fields | Value |
| --- | --- | --- |
| `property` | `target`, `path`, `channel?` | One channel of any animatable property. |
| `shapeKey` | `entity`, `shapeKey` | Current presented shape-key weight (or the binding's resting value if unset on the entity). |
| `jointAngle` | `entity`, `joint`, `axis?` | Joint's local rotation offset from rest in radians: `x`/`pitch`, `y`/`yaw`, `z`/`roll`, or `angle` (default, total shortest-arc angle in `0...π`). |
| `distance` | `a`, `b` (`poseTarget`) | Euclidean world distance in meters between two entities, joints, the camera or world offsets. |
| `angleBetween` | `a`, `b`, `axisA?`, `axisB?`, `orientation?` | Angle in radians (`0...π`) between `a`'s and `b`'s rotated local axes (default `+Z` each), or the shortest rotational angle between their orientations when `orientation: true`. |

## Expression language and safe domain rules

Expressions are parsed by a portable recursive-descent parser into a flat AST (`NSExpression` is never used).

- **Operators:** `+`, `-`, `*`, `/`, `%`, unary `+`/`-`, right-associative `^` (unary `-` binds looser than `^`, so `-2^2 = -4` and `2^-3 = 0.125`), parentheses `(...)`.
- **Literals:** decimal and scientific notation (finite IEEE `Double`).
- **Constants:** `pi`, `tau` (`2π`), `e`.
- **Functions:** `abs`, `sign`, `min`, `max`, `clamp`, `floor`, `ceil`, `round`, `sqrt`, `sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `atan2`, `exp`, `log`, `pow`, `lerp`, `smoothstep`, `deg`, `rad`, `select(cond, a, b)` (returns `a` if `cond > 0`, else `b`).
- **Safe domain handling:** division or modulo by zero, `sqrt(x < 0)`, `log(x ≤ 0)`, `asin`/`acos` outside `-1...1`, invalid `pow` domains (`0` to a negative power, negative base to a non-integer exponent), and any non-finite overflow (`NaN`/`±Inf`) deterministically return `+0.0`. Negative zero (`-0.0`) is normalized to `+0.0`.

## Evaluation order

1. Avatar pose, world-clock scene loops, sequence actor keys and sequence property tracks evaluate first.
2. Whole-entity constraints (`copyTransform`, `childOf`, `copyScale`, `limitLocation`, `limitScale`, `floor`, `followPath`, `copyLocation`, `copyRotation`, `limitDistance`, `dampedTrack`, `stretchTo`) resolve.
3. Active property drivers run in deterministic topological order (ties broken lexicographically by `name`), reading the post-track state and any earlier driver's output. For each driver: evaluate `expression` (or the sole variable), apply optional `curve`, apply optional `clampMin`/`clampMax`, then clamp to the target property's, shape key's, or joint channel's valid range (`±1000` rad for `rotX`/`rotY`/`rotZ`, `±1e4` m for `posX`/`posY`/`posZ`).
4. Inside skeletal pose evaluation, driven joint channels (`DriverStage.joints`) are applied after layers and joint keys and before reaches and pose constraints, so joint drivers feed into constraints and downstream shape-key or property drivers on the same frame.
5. Final mesh skinning and shape-key deformation read the driven joints and shape-key weights on the same frame.

Duplicate canonical targets (including `shapeKey.<name>` vs `kind: "shapeKey"` and duplicate `(entity, joint, channel)` targets) and overlapping Euler/aim targets (`rotation[0]` vs `yaw`, etc.) are rejected at `setDriver` and scene load. Independent channels on the same joint (for example `rotX` and `rotY`) can be driven separately and can even chain (`rotX -> rotY`). Cycles among active drivers (including self-loops and spatial cycles through `distance`/`angleBetween` on a driven joint's descendant) are rejected naming the cycle (`a -> b -> a`).

Renaming a skeleton joint via `editSkeleton` (`rename`) or `Game.renameJoint` with `rewriteReferences: true` rewrites both `DriverTarget.joint` and `DriverVariable` joint references atomically. When `rewriteReferences` is `false`, or when removing a driven entity or dropping a driven joint from a skeleton, the edit fails and names the driver.

## Agent operations and Studio parity

Both the agent operations and Studio's **Drivers** panel (toggled from the header toolbar via `function`) call `Game.setDriver`, `Game.removeDriver`, `Game.validateDriver` and `Game.evaluateDrivers`.

| Op | Purpose |
| --- | --- |
| `setDriver` | Create or replace a driver by name atomically; returns parsed variable names, readings and current value. |
| `removeDriver` | Remove a driver by name (errors if missing unless `ifExists: true`). |
| `listDrivers` | Return sorted driver definitions with current variable readings and values (optional `entity` filter). |
| `evaluateDrivers` | Evaluate all or named drivers at the current state or an optional `sequence` and `tick` without mutating the scene. |

## Performance and limits

- **Measured speed (500 active chained drivers, release):** 0.71 ms/frame (0.7138 ms/frame, 200-iteration average in `PropertyDriverTests.testFiveHundredActiveDriversBenchmark`, single-threaded after plan compilation).
- **Limits:** drivers are compiled once on mutation; up to 2,048 drivers per scene, 16 variables per driver, 1,024-character expressions, AST depth 32. Transcendental functions (`sin`, `cos`, `pow`, etc.) follow the platform `libm` implementation via `Foundation`, matching animation rotation tracks. Fixed-matrix glTF joints cannot be driven; joint drivers target local rotation (`rotX`/`rotY`/`rotZ`) and translation (`posX`/`posY`/`posZ`) offsets from rest, not local joint scale.
