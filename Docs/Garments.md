# Skinned garments

`Entity.garment` adds secondary motion to a hanging band of an imported model.
It suits a coat hem or skirt that surrounds the wearer in the Y-up rest pose.
Omit the component to keep the original animation. Use `cloth` for a separate
sheet such as a flag.

## Fit a coat

In Studio, select a skinned actor and open **Garment dynamics**. Choose
the outer fabric as the **Driver**. Use **Layers** to add matching parts,
**Fit in rest pose** to adjust the band and **Body contacts** to attach
capsules. The same fields are available on the entity in scene JSON.

1. Select the outer fabric first in `parts`. Use the zero-based indices of
   `Model.parts`. Studio's **Per-part shaders** counts from one, so its
   **Part 21** has index `20`. Include the matching lining, piping,
   stitches, zip and fastenings in the same list.
2. Set `center` to the wearer's XZ centre in model rest space. Choose a
   `radius` large enough to include the outer layers and small enough to
   exclude sleeves sharing a material. The selection stays attached when
   the arms swing in front of the coat.
3. Put `pinY` at the waistband. Vertices at or above it keep their exact
   skinned positions. The movement allowance grows linearly to
   `maxDisplacement` at `hemY`. Nearby trim shares the bottom row.
   The effect fades out over the next fifth of the band height so
   distant pieces that share the material stay still.
4. Add body capsules using the model's joint names. Each endpoint and
   radius is measured in model rest coordinates. The solver follows each
   joint through clips, crossfades, retargeting and staged movement.

This component fits Mara's storm coat in Breakwater. Seven layers move.
The lining at index 26 has low vertices only in the sleeves, outside the
selected radius.

```json
{
  "garment": {
    "parts": [20, 21, 22, 23, 26, 27, 28, 29],
    "pinY": 1.025,
    "hemY": 0.81,
    "center": [0, -0.047],
    "radius": 0.26,
    "maxDisplacement": 0.042,
    "fabric": "canvas",
    "stiffness": 0.55,
    "damping": 0.18,
    "windResponse": 1,
    "capsules": [
      {
        "joint": "LeftUpLeg",
        "start": [0.095, 0.946, -0.051],
        "end": [0.106, 0.65, -0.048],
        "radius": 0.107
      },
      {
        "joint": "RightUpLeg",
        "start": [-0.095, 0.946, -0.053],
        "end": [-0.106, 0.65, -0.048],
        "radius": 0.107
      }
    ]
  }
}
```

## Tune and verify

`fabric` selects `canvas` (default), `cotton`, `wool`, `silk` or `nylon`.
The preset sets dry mass, water absorption, aerodynamic drag and contact
thickness. Rain accumulates over time and the added mass reduces wind
response. `stiffness` and `damping` range from 0 to 1. Higher stiffness
holds the cut closer to the skinned pose. Higher damping suppresses
oscillation after a sudden stop. `windResponse` ranges from 0 to 4.
Keep `maxDisplacement` positive and no larger than the radius or band
height. Each garment can use up to 16 joint capsules.

Each fixed tick samples 20 positions on each of six rings of the outer
fabric. Stretch, shear and bend constraints follow the animated distances
between samples. All selected parts interpolate one displacement and
rotation field, retaining their original topology, UVs and split normals.
Drawing from a second camera reuses the posed meshes. Saves and forks
retain the controls, carrier transform, velocities and absorbed water.

## Ocean contact

A garment or a sheet with a physical fabric preset can get wet directly
from the sea, a [basin](Basins.md) or a [particle tank](Liquids.md), even
under a roof. The solver samples the live surface and current once per
tick at the garment rings or sheet vertices. Each
submerged sample loses wind exposure. Drag acts on motion relative to the
current, including the movement of the wearer. A broad face catches more
water than an edge.

In Studio, open a sheet’s **Material overrides** to set **Fibre · kg/m³**.
The corresponding command field is `cloth.fabric.fiberDensity` and accepts
100 to 20,000 kg/m³. A fibre less dense than the water floats. A denser
one sinks. The pores can fill with water, so increasing the rendered hem
thickness does not increase flotation. The garment cage uses the fibre
density of its preset.

Try this in a fresh, empty scene. Hang a one metre square sheet with its
centre at sea level. The first reading should show half its area immersed.
Raising the sheet leaves moisture in the fabric, which dries as the scene
advances.

```jsonl
{"op":"reset","terrain":false}
{"op":"environment","ocean":{"height":0}}
{"op":"shape","name":"Panel","kind":"plane","radius":0.5,"height":1,"segments":12}
{"op":"put","name":"Towel","mesh":"Panel","position":[0,0,-3],"pitch":1.5707963,"cloth":{"gravity":0,"fabric":{"preset":"cotton","fiberDensity":1540}}}
{"op":"step","ticks":60}
{"op":"clothReport","name":"Towel"}
{"op":"put","name":"Towel","position":[0,2,-3]}
{"op":"step","ticks":12}
{"op":"clothReport","name":"Towel"}
```

`submergedFraction` reports the current fraction of the sheet’s rest area
in water. `saturation` measures retained water relative to the fabric’s
capacity. Extra moisture darkens the fabric shader and lowers roughness
per sheet or selected garment part. Separate metal hardware keeps its
own finish. Saves preserve both readings.

## Tanks and channels

Each sample uses the first particle tank containing water at that point,
then the basin with the highest reachable bed, then the ocean. A sheet can
span several sources. Basin samples use the containing cell and stop at
the bed, a dry bank or the grid boundary. A tank uses its moving particles
and the same connected water column as a gameplay contact probe. A detached
jet above the surface adds no pressure to the pool below.

Tank flow and pressure follow the tank’s orientation. For example, a
sideways gravity override gives a sideways pressure gradient inside the
tank. The fabric’s own weight still follows world gravity. Density sets
the pressure and drag. With a `physicalMaterial` on the textile or its
colour texture, the open pore fraction limits water uptake and reduces
drag. A sealed coating can get glossy during immersion without retaining
extra water after withdrawal. Without an explicit coating, the fabric’s
absorbency and drag apply directly.

Compare a panel in a channel and a matching panel in a particle tank.
Both start underwater. Drain the channel and check the two readings
again. Use a new session because `reset` clears its running scene.

```jsonl
{"op":"reset","terrain":false}
{"op":"physics","gravity":0}
{"op":"shape","name":"Panel","kind":"plane","radius":0.2,"height":0.4,"segments":12}
{"op":"put","name":"Channel","position":[-1,0,0],"basin":{"columns":10,"rows":10,"cellSize":0.1,"level":0.5}}
{"op":"put","name":"Tank","position":[1,0.25,0],"liquid":{"size":[1,1,1],"spacing":0.1,"fillMax":[1,0.8,1]}}
{"op":"put","name":"Left","mesh":"Panel","position":[-1,0.25,0],"cloth":{"fabric":{"preset":"cotton"}}}
{"op":"put","name":"Right","mesh":"Panel","position":[1,0.25,0],"cloth":{"fabric":{"preset":"cotton"}}}
{"op":"step","ticks":30}
{"op":"clothReport","name":"Left"}
{"op":"clothReport","name":"Right"}
{"op":"adjustBasin","name":"Channel","xz":[-1,0],"radius":2,"volume":-0.5}
{"op":"step","ticks":12}
{"op":"clothReport","name":"Left"}
{"op":"clothReport","name":"Right"}
```

At tick 30 each 29.60 g panel should weigh about 50.49 g and read
78.4% saturated. At tick 42 the left panel should read zero immersion
and weigh about 50.45 g. The right should remain fully immersed and
weigh about 53.10 g.

Air and water drive the textile one way. The cloth does not push the fluid
back or remove liquid from its volume. The visible wet finish and retained
mass are averaged over each textile. Spray outside the solved water column
or particle set does not contribute to absorption.

## Panels, hardware and contacts

In **Garment dynamics**, open **Cage and contacts**. All contact switches
default to off. A scene without these fields retains its closed wrap,
shared trim field and any joint capsules. Try the small
[moving rail example](../Examples/WearableContacts.jsonl) in an empty
workspace with the two example character models. It transfers the walk
to the second skeleton and places a drape and hair on the moving actor.

* Set `openSeam` to the angle of a cut through the gap, in radians from
  +Z towards +X, between −π and π. Zero opens the front. The cage stretches
  its 20 columns across the occupied arc. Its two ends have independent
  bindings, normals and constraints. Omit the angle for a continuous wrap.
  Use one hanging panel or wrap per driver. A cut in the cage cannot split
  triangles which are sewn together in the source mesh.
* Put a separate buckle or clasp in **Layers** and switch on **Rigid**.
  For example, `"parts":[0,2,5],"rigidParts":[5]` binds part 5 to the
  moving frame near its centre. Supply the entire piece as a separate
  rest-space part with a mount in the fitted band. The part moves as a unit
  even when the driver stretches. The driver itself must stay flexible.
* `selfCollision` separates non-neighbouring folds by the fabric thickness.
  `collisions` enables terrain and solid props, including moving bodies.
  Body capsules remain active independently. Pinned controls and the
  displacement budget take precedence in a squeeze.
* For separate fitted garments, set `contactLayer` from 0 to 15. A shirt
  on layer 0 solves before a coat on layer 1. Only the higher layer moves
  away at contact. Garments on the same layer are independent. Within
  one component, overlapping render parts still share the driver field.
* On a groom, enable `hair.clothCollisions` for solved garments and sheets,
  and `hair.collisions` for solid props and terrain. See
  [runtime hair contacts](Grooming.md#runtime-contacts).

## Swept contacts

In Studio, enable **Swept contacts** in **Cage and contacts** or in the groom's
**Guide physics** section. Scene settings accept the same optional object
inside either `garment` or `hair`.

```json
"contactResponse": {"clearance": 0.002, "friction": 1, "impulseLimit": 0.04}
```

Omission keeps the original projection. An empty object enables the values
above. **World collisions** gates solids, terrain and prop feedback. The
garment's layer, self-contact switch, groom fabric switch and authored body
capsules still determine which other surfaces participate. Fit joint
capsules on each garment first. Set a shirt to layer 0, a coat to 1 and
loose trim to 2. Solve order uses layer and then ID. Each outer layer yields
to lower ones. Guides yield to the solved cages and sheets. Anatomical
volumes take precedence in a squeeze, subject to pin, length and travel
limits. Equal-layer garments and separate guides do not repel each other.

* **Gap** adds 0–20 mm in world space beyond contact thickness. A seam
  cut, a joint capsule and a larger travel allowance can help in tight poses.
* **Friction** multiplies the material pair's sliding resistance from 0 to 2.
  Zero allows slip. Travel is measured relative to the moving surface.
  A fully saturated garment contributes 50% more friction and carries its
  wet mass. Hair uses the local weather and divides a nominal 45 g dry mass
  among mobile knots, independent of render detail.
* **mN·s / tick** limits the sum of prop impulses from one wearer in one
  step. The editor displays 40 for a JSON value of 0.04 N·s. Zero gives
  one-way contacts. A dynamic prop shares another
  0.25 N·s ceiling across all fixtures and wearers, with up to 1 m/s and
  8 rad/s of added speed per step. Linear and angular velocity feed the next
  rigid solve. Position repairs do not generate an impulse. Triggers are
  ignored, prescribed bodies cannot be pushed, and pre-roll leaves rigid
  motion alone. Garments and guides do not drive the character or sheets.

The inspector and `game.wearableContacts(for: id)` show the last tick.
Contact counts include repeated constraint visits. The peak is the largest
requested correction before travel limits. `impulse` sums the actual
impulse magnitudes. `limited` counts hits whose impulse was reduced.
`truncated` counts candidate or sweep limits reached. Reports clear on
restore. The prior posed joint capsules, cage velocities, wetness, guide
history and prop motion travel with ordinary saves and simulation caches.

### Small visual check

Run `swift run -c release meridian run Examples/LayeredWearables.jsonl`
from the repository root. The script uses the bundled retargeted character
and three scaled copies of its fitted band as a shirt, coat and open scarf.
The wire holds a lightweight lantern in front of the free edge. For a
software comparison, append the following lines to a temporary copy of
the recipe in the same workspace. These commands write two small images.

```jsonl
{"op":"render","width":640,"height":420,"backend":"software","png":"wearable-12.png"}
{"op":"step","ticks":24}
{"op":"render","width":640,"height":420,"backend":"software","png":"wearable-36.png"}
```

Check the moving pin line, the locks over the collar and the free edge as
the lantern swings through. Replay with the scarf impulse limit set to zero
to isolate its effect on the lantern. The [guide contact controls](Grooming.md#runtime-contacts)
work on attached guides with the same scene settings.

## Limits and tests

Legacy contacts are one-way and sampled at cage controls. Each wearer
considers up to 16 nearby solid props and eight fabric surfaces per tick.
Swept contacts add up to three probes per span and up to eight angular
intervals for spinning props. A swept hierarchy limits queries to 48 face
candidates per sheet and sample with 12 relative advancement steps and
an endpoint check per face. Rigid sweeps use the end pose and inherited velocity. A teleport or
an abrupt velocity change within a tick can violate that approximation.
The response uses one representative velocity contact per free sample.
Extremely dense folds can exhaust the budget. Inspect the query counters.
The solver checks nonlocal controls against faces without testing every rendered
edge pair. Thin details, very fast folds and a badly intersecting base
pose can still clip. Use joint capsules for the animated body and keep
enough driver samples across the panel. The seam cannot represent several
disconnected tails on one driver.

Run `swift test -j 2 --filter WearableResponseTests` for thin props, friction,
moving collars, dense grooms and momentum. Run
`swift test -j 2 --filter GarmentTests` for seams, turns, weather,
clip blending, retargeting and deterministic continuation. Run
`swift test -j 2 --filter 'FabricWaterTests|FabricDomainTests'` for
immersion, material response, mixed fluids and drying. The full Breakwater
model is opt-in because of its size.
To verify Mara's running
pose and grounded legs, run
`MERIDIAN_VERIFY_MARA=1 swift test -c release -j 2 --filter GarmentTests`.
