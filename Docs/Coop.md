# Local two-player relay

Run `swift run -c release meridian coop`. Two people choose the controls for
the same interval, one column per seat. Each line advances 1–600 fixed ticks.
Three metres per second is 5 cm per tick. The terminal waits between turns.

```text
1 e -
60 d -
save
1 - e
60 - d
1 - e
load
quit
```

The runner (blue) picks up the parcel and walks right for a second. The
receiver (orange) takes it from the runner, walks right and delivers it to the
green pad. Each interaction needs a clear line of sight within 1.65 m of the
hand. `load` returns to the handoff. Use `w a s d` for forward, left, back,
right, `j` for jump, `e` for one interaction and `-` for neutral input.

`swift run -c release meridian coop --demo` runs two peers with repeating
loss, delay and out-of-order delivery. It takes a checkpoint before the pass,
rewinds it, delivers the parcel and fails if either peer disagrees with the
host. `swift test -c release --filter CoopTests` exercises the protocol.
Everything runs in memory. No network interface, socket or discovery is used.

## Author a relay

Pass a scene file or project folder to `meridian coop PATH`. The CLI reads
the project and plays a fork. Nothing is written. Add four distinct, visible,
stationary roots with no parent, route, solid flag, body or colliding children.
Keep their transforms free of tracks, drivers and gameplay actions.

| Default ID | Marker placement |
| --- | --- |
| `runner`, `receiver` | Player feet at walkable spawns. Put visuals under each root. Yaw sets the initial movement frame. |
| `parcel` | Pickup point and carried visual, about a metre above the ground. |
| `goal` | Delivery point and final resting position of the parcel. |

Use ordinary solid geometry or terrain for the floor and obstacles. The two
controllers can cross each other. They share static collision geometry. A fall
12 metres below spawn returns that seat to its start. Leaving while carrying
returns the parcel to pickup. Delivery is final until a restore or new session.

## Drive the portable API

```swift
let level = try CoopLevel(scene: game, runner: "Ada", receiver: "Bo",
                          parcel: "Satchel", goal: "Table", assetRevision: "set-v3")
let link = try CoopLoopback(level: level)
let local = try link.join(.runner)
try link.join(.receiver)
link.step(runner: CoopInput(interact: true), receiver: CoopInput(Input(move: V3(-3, 0, 0))))
let frame = local.scene(at: Double(local.state.tick) - 2)
```

The loopback and the host are single-writer objects. Drive one step per
`Game.timeStep`, including idle ticks. Each optional entry in `upstream` or
`downstream` delays that tick's datagrams by 0–120 ticks. Nil drops them.
The pattern cycles in seat order with a shared clock. Control operations are
immediate. Gameplay datagrams can remain in flight during a roster change or
restore.

For a different transport, bind the sending connection to a seat at
`CoopHost.join(_:scene:)` and initialize its `CoopPeer` with the full welcome.
The scene ID compares the wire version and a digest of the saved scene,
marker names and caller-supplied asset revision. Supply the same revision of
external files at both ends. The digest doesn't read those files.

1. Submit one `CoopInput` per seat per tick. Send each returned `CoopCommand`
   to `host.receive(_:from:)`. The host owns movement, collisions, interaction
   distance, possession and delivery. Only the last three inputs are repeated.
   A gap is skipped when newer samples arrive. Silence never holds an axis.
2. Broadcast the `CoopSnapshot` returned by `host.step()` to both peers.
   These messages and commands are Codable. Every sixth broadcast is full.
   A missing delta costs one update. A missing base stalls updates until the
   next full broadcast. `host.snapshot()` requests an immediate full state.
3. Read `peer.state` for authoritative gameplay. The client restores the
   acknowledged controller and replays up to twelve pending movement samples.
   `view(at:)` and `scene(at:)` sample a fractional remote tick, clamped to
   recent history. They use the predicted local pose and camera.
4. Call `host.leave(_:connection:)` on disconnect. Silent seats expire after
   180 ticks. Rejoin with a fresh welcome and connection number. A host can
   retain `try host.checkpoint()` in memory and broadcast `try host.restore(point)`.
   Restore keeps the live roster, resets input histories and advances the epoch.

Only the two controllers, parcel and delivery state are replicated. Other
scenery on clients stays at the authored state. Use static gameplay geometry
for this mode. Moving supports, dynamic world replication, avatars driven by
the single-player mission, scripts, persistent multiplayer saves and host
migration are outside this example. For production, a transport would also
need authenticated connection binding, secure packet framing, size and rate
limits, asset distribution, clock estimation and measured bandwidth budgets.
