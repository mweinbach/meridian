# Progressive fracture

## Play the landing

Run `swift run meridian run Examples/BreakableLanding.jsonl` in the project root. The recipe resets the scene and saves `BreakableLanding.scene.json` in the workspace. Open that file in Studio and press Play. Cross the blue deck to the signal. The parcel on the amber side is the light service load. Aim at the wood seam near the parcel and use Impact repeatedly. Dark fissures grow as the nose wears out. The blue route has its own pier and remains attached.

Stop Play to restore the authored layout. To cut the pier directly, select **Amber sill** and use **Joints → West pier → Cut support**. Watch the two amber members fall together. Each progressive connection retains its ID and endpoints, damage, failure cause and tick. **Reset bond** clears its history and welds separated ends in their current relative pose. Undo and redo apply to these authoring edits. Use **Remove joint** to discard the record and free its references.

The following agent operations work after authoring or loading the fixture. The first 90 ticks let the parcel settle. Repeat the damage and single-step pair to see the crack grow to failure. A damage command stages a local pulse for the next physics tick.

```jsonl
{"op":"step","ticks":90}
{"op":"damage","position":[-1.5,2.85,-3],"radius":0.4,"energy":2}
{"op":"step","ticks":1}
{"op":"jointReport","name":"Amber seam"}
{"op":"bodyJoint","name":"Amber seam","resetBond":true}
{"op":"bodyJoint","name":"West pier","cutBond":true}
{"op":"step","ticks":30}
{"op":"jointReport"}
```

Read `/jointStates/<name>/bond` for the peak load, recovering stress, plastic set, slip in metres, fatigue, cause and failure tick. `jointReport.unsupportedFragments` lists dynamic pieces without a fixed path to the world or a static or kinematic anchor. A piece on the ground can be detached and still rest there. Intact joints continue to hold disconnected pieces together. Gravity, collision reactions and the redistributed solver loads determine their motion.

## Author a bond

Set a force rating in newtons or a torque rating in newton-metres on a fixed joint. Enable **Progressive damage** in the joint inspector. For Voronoi cells use **Cell fracture**, set an area-based strength or torque rating and enable the same material. Each cut face gets its own history. In Swift, assign `joint.bond = BondMaterial()` or pass `bondMaterial:` to `fractureEntity` or `CellFractureTrigger`. A missing material preserves instantaneous failure and existing scene encoding.

```jsonl
{"op":"bodyJoint","name":"West pier","bond":{"endurance":0.3,"yieldPoint":0.65,"plasticRate":2,"fatigueRate":1,"recovery":3,"yieldTravel":0.015,"impactEnergy":20}}
{"op":"put","name":"Plinth","position":[6,3,0],"scale":[1,2,1],"body":"dynamic","mass":24}
{"op":"fractureEntity","name":"Plinth","count":8,"seed":31,"bondStrength":5000,"bondTorque":4000,"bondMaterial":{"fatigueRate":1}}
```

The same `bondMaterial` field works on `setCellFracture` with an impact threshold. Shards of a replaced dynamic body share its actual mass by volume, with a minimum 0.001 kg each. A smaller source is refused before the scene changes. The transfer uses the hull centres and moments to match the source's world linear and angular momentum. Static assets still use density. Opening a bond only removes a constraint, leaving the existing masses and velocities in place.

## Timing and limits

At each 60 Hz tick the bond uses the greater of the normalized reaction force and torque over the solver slices. A radial damage pulse adds energy at each anchor with a squared falloff in distance. `impactEnergy` sets that local energy at full load. Ordinary contacts supply actual solver reactions. The following rates are per second.

* Below `endurance`, the peak stress reading relaxes by `recovery` when the weight comes off. Fatigue and plastic damage never heal on their own.
* Above endurance, fatigue increases by `fatigueRate × (load − endurance)² / 60`. Above `yieldPoint`, plastic damage also increases by `plasticRate × (load − yieldPoint) / 60`. The solver lets the joint's rest point move permanently against its reaction, up to `yieldTravel` metres.
* Failure latches when load plus permanent damage reaches one. All bonds see the same completed solve. Up to four connections release per tick, in sorted name order. The next solve transfers their loads. Pending pulses, accumulated wear, queued failures, open faces and causes live on the joints, so ordinary saves and replay snapshots preserve the sequence.
* The solver permits 4,096 six-axis joints per scene. Voronoi fracture uses at most 256 sites. The progressive pass never spawns additional pieces. Sparse, flat cube members use the masonry crack mesh. Arbitrary meshes expose their cut faces, and the inspector displays their wear.
