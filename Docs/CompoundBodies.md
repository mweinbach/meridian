# Compound rigid bodies

Use a dynamic root for the mass and inertia of an entire assembly. Add child collision shapes where the object can actually be struck. Those shapes are called fixtures. They can be hidden, each can have a different surface, and a contact on any of them changes the motion of the same root.

## An off-center strike

This example adds a hidden 80 mm liner to a bracket on a 3 kg block. The liner is 0.95 m above the center of mass. A 1 kg steel sphere hits the liner at 16 m/s. Gravity and friction are off to isolate the contact. Paste the commands into `.build/release/meridian serve` in a fresh session, or send them to MCP using the value of `op` as the tool name.

```jsonl
{"op":"reset","terrain":false}
{"op":"physics","usesRecordedAudio":false}
{"op":"physicalMaterial","name":"Liner","base":"wood","friction":0,"restitution":0.5,"density":700,"youngModulus":9000000000}
{"op":"put","name":"Root","body":"dynamic","mass":3,"gravity":0}
{"op":"put","name":"Bracket","position":[0,0.75,0],"parent":"Root"}
{"op":"put","name":"Pad","position":[0,0.2,0],"scale":[0.08,0.74,0.75],"parent":"Bracket","solid":true,"hidden":true,"surface":"wood","physicalMaterial":"Liner"}
{"op":"put","name":"Shot","mesh":"sphere","position":[-0.22,0.95,0],"scale":[0.2,0.2,0.2],"body":"dynamic","mass":1,"collider":"sphere","gravity":0,"restitution":0.5,"friction":0,"surface":"metal","velocity":[16,0,0]}
{"op":"step","ticks":1}
{"op":"bodyReport","name":"Root"}
{"op":"bodyReport","name":"Shot"}
{"op":"acoustics","name":"Pad"}
```

In the release CLI, `step` reported `a: "Pad"`, `ownerA: "Root"` and `b: "Shot"`. The material at the interface was the liner's 700 kg/m³ wood. `bodyReport` on either the root or the pad reads the same body. A surface hit or an `acoustics` lookup still identifies the liner.

| Quantity | Before | After one tick |
| --- | ---: | ---: |
| Root linear momentum X, kg·m/s | 0 | 7.64737 |
| Striker linear momentum X, kg·m/s | 16 | 8.35263 |
| Root angular velocity Z, rad/s | 0 | −14.53001 |
| Combined angular momentum Z about the origin, kg·m²/s | −15.2 | −15.20000007 |
| Combined kinetic energy, J | 128 | 97.41052 |

The contact removed 30.5895 J, matching the loss of kinetic energy. The unit cube has a moment of inertia of 0.5 kg·m² about Z. The inverse effective mass along the normal is `1 + 1/3 + 0.95²/0.5`, so the effective point mass is about 0.31864 kg. The fixture adds a lever arm and a material interface. The authored root still weighs 3 kg.

The report keeps the historical world point for spatial audio and force inspection. `localPointA` and `localPointB` are the impulse-weighted material coordinates in metres on the two colliders. The receiver uses those coordinates even if the liner swings away before the next rendered frame. Here the liner strikes at approximately −0.04 m on local X, and the sphere at +0.1 m.

## Authoring and simulation

- A rigid collider attached through a stationary chain of parents follows the first dynamic ancestor. Geometry transforms include every parent's scale, orientation and offset. A local velocity or spin anywhere between the fixture and its dynamic ancestor makes that moving branch prescribed instead. A trigger remains a sensor.
- Author mass, center of mass, inertia dimensions, buoyancy and water drag on the root. A child does not duplicate those properties. A root still has its own collision shape. The engine supports boxes and spheres for the physical shapes, independently of the visible mesh.
- Each substep updates fixture positions and tangent velocities before continuous collision detection and again at the accepted time of impact. The solver includes the carrier's rotational inertia about the contact point when applying normal, friction and position corrections. Fixtures on the same owner cannot hit one another.
- `impulse` on a fixture applies its world impulse at that fixture's center unless a world-space `point` is supplied. It returns the updated dynamic root. `Game.dynamicOwner(of:)` resolves the body to query or manipulate in Swift. The child's local pose and local velocity remain unchanged.
- A joint anchored on a fixture acts on the carrier at the transformed anchor. A joint joining two fixtures of the same carrier is rejected. `collideConnected: false` suppresses only the two named endpoint shapes. For example, a moving handle can be connected to a frame, pass through the frame's simplified main shape, and still strike separate end stops.
- A sleeping assembly can rest on one or more fixtures. The contact cache tracks the owner, retains the shape IDs for inspection and wakes the supported group on impact. Editing a carrier or reparenting a fixture revalidates joint ownership.
- The assembly does not calculate mass distribution from its child meshes. Model the whole object's mass properties on the carrier. Use joints between separate dynamic bodies for articulated, flexible or detachable members.

## Friction and sound

A rolling sphere under load now experiences an opposing moment in the velocity solver. The local relief and mechanical damping determine a rolling lever arm, limited by the available traction. The impulse is proportional to normal load and limited by the actual angular response. It can slow rolling motion without reversing it. The resulting angular work is reported separately from sliding work.

The solver records the incoming velocity and fluid covering the contact. A sliding patch, an impact and rolling resistance can exchange work during a coupled solve. Positive estimates are limited to the net dissipated work for that pair. [Contact acoustics](ContactAcoustics.md) uses those measurements for the emitted sound.

In the first 30 ticks of the rolling test, the 1.2 kg sphere slowed from 2.2 to 2.15511 m/s. Linear and rotational kinetic energy together fell by 0.161870 J. The solver reported 0.161868 J of rolling work, 0.00000114 J of sliding work and no impact work. The difference from the measured energy loss was under 0.000001 J. Removing the road leaves the sphere's spin unchanged.

Run `swift test -j 4 --filter 'CompoundBodyTests|CompoundCommandTests'` for the contact, torque, sensor, joint, terrain, sleep, rolling, liquid and command checks.
