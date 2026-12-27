# Pass a physical prop

Place a dynamic root body on the table. Stage two rigged actors in a sequence and animate their carrying and throwing motions. Pick wrist pivots in the rig. Each grip is a vector in metres from the prop origin in the prop's axes. Give opposite sides of a wide object different grips.

In **Studio → Director → Prop handoff**, choose the prop, giver and receiver. Pick a wrist and an arm root on each character for chain IK. Omit the root only for a wrist control that can translate freely. A missed reach over 2 mm fails the entire edit. Move the character or bring the grip within reach.

Use **Pick up**, **Handoff** and **Let go** to mark the playhead. Edit the three fields on each row to set contact time, approach length and withdrawal length in 60 Hz ticks. The windows must fit the sequence and stay separate. Leave **Set transfer point** off to follow the giver's staged motion, or set the world position of the prop at transfer. Create the handoff in one undo step.

## Agent

The same edit is available through the scene agent. For example, in a 120-tick sequence with a dynamic cup and two actors with translatable wrist controls, send this object as one operation.

```json
{
  "op": "propHandoff", "sequence": "Pass", "prop": "cup",
  "giver":    {"actor":"A", "joint":"RightHand", "offset":[-0.04,0,0]},
  "receiver": {"actor":"B", "joint":"LeftHand",  "offset":[ 0.04,0,0]},
  "pickUp":  {"tick":18, "lead":10, "trail":8},
  "handOff": {"tick":48, "lead":12, "trail":8},
  "letGo":   {"tick":84, "lead":8,  "trail":6}
}
```

Use the actor's exact joint names from `joints`. Add `root` to either grip for a chain. The optional `meeting` field takes a world point in metres. Change just the timing and submit the plan again to retain captured wrist frames, including after reopening a project. Changing a grip or meeting point captures new goals. For new clips or staging use **Recapture from animation** or `recapture: true`. The original unpinned transfer and release follow the base performance so that a throw keeps its incoming speed.

## Editing and playback

Each sequence stores the source under `handoffs` by prop ID. Apply rebuilds the generated wrist constraints and the prop's position, rotation and `physics.kinematic` curves. **Detach and keep keys** makes them independent before editing them directly. The matching agent operation is `{"op":"removePropHandoff","sequence":"Pass","prop":"cup","keepKeys":true}`. Omit `keepKeys` to remove the generated keys as well.

The prop holds its initial table pose from tick zero. It follows only A from pickup to transfer and only B from transfer to let-go, with a matched rigid offset at each switch. The compiler evaluates contacts using sequence motion from world tick zero and stores intermediate samples every quarter tick, or every half tick for held intervals over 1,023 ticks. The held interval can span at most 2,047 ticks. A prop must be unparented and have no competing transform keys, transform driver or holder targeting it.

The final keyed sweep transfers linear and angular velocity to the dynamic body. Seek anywhere before release for an exact keyed pose and zero capture velocity. To review the throw, seek to the preceding tick and simulate through release. Seeking directly into free flight keeps the current simulation state. See [keyframed colliders](AnimationCurves.md#keyframed-colliders).
