# Parallel authoring

## Run a project with five workers

The [parallel physics example](../Examples/ParallelPhysics.mjs) starts five independent native MCP processes. They edit an alloy, resize its owner, generate a 1,048,576-triangle ring, bake a 1K material and set gravity. The parent task waits for all five merges, then places and frames the ring. A separate process reloads the project, checks the gravity, both material bindings and the recalculated mass, and verifies that the reviewed and reopened PNGs are identical.

```sh
swift build -c release -j 4 --product meridian
node Examples/ParallelPhysics.mjs
```

Use Node 22 or newer. The example creates a private workspace, avoids the default project link and removes only its own scratch directory. Supply a parent directory as the first argument to keep a uniquely named project for inspection. On a Metal Mac, use `MERIDIAN_RENDERER=metal node Examples/ParallelPhysics.mjs`. Set `MERIDIAN_CLI` to override the server executable.

For your own worker, import `withMeridian` from [MeridianMCP.mjs](../Examples/MeridianMCP.mjs). Pass a workspace, a project path relative to that workspace and a worker name. The callback receives `call(toolName, arguments)` and owns the session until it returns. Omit the project to start unlinked. The [verification example](../Examples/VerifyPhysics.mjs) uses this client to compare several live simulations without publishing any changes.

The five worker implementations are deterministic scripts. A separate agent can use each client's same claim, stage and review operations. File leases coordinate concurrent editing. The server does not create AI agents or send data to an outside service.

Meridian coordinates work through the saved project. Give each agent its own CLI process or MCP connection, the same workspace and project, and a unique worker name. One connection handles one command at a time. The coordinator chooses and starts the agents. The board records their assignments, private drafts and review decisions.

## Split a scene into tasks

Suppose a lead wants a pier, a buoy and a camera framing both. The pier and buoy can be built in parallel. The lead takes the camera task once both changes have landed. Start in an empty workspace with `meridian` on the path and run `meridian project create Harbor`. This remembers the project in that workspace. For an existing project, use `meridian project link Harbor` or pass `--workspace /path/to/workspace --project Harbor` on each command.

Save this array as `tasks.json` in the invoking directory.

```json
[
  {"task":"frame","title":"Frame the pier and buoy","scopes":["/camera"]},
  {"task":"deck","title":"Block out the pier","parent":"frame","scopes":["/entities/Pier*"],"brief":"Put a 4 m wide deck at [0,0,-5]. Keep the east side clear."},
  {"task":"buoy","title":"Mark the east edge","parent":"frame","scopes":["/entities/Buoy"],"brief":"Put an orange sphere east of the pier at [3,0.4,-5]."}
]
```

```sh
meridian work plan tasks.json
meridian work board
```

The board lists `deck` and `buoy` in `ready`. It lists both under `blockedBy.frame`. The order of task definitions in a single plan does not matter for references. IDs are unique across the project, including its completed tasks.

### Give a worker its handoff

> Open Harbor in the shared workspace. Use worker name carpenter and claim deck. Read its brief and check the active scene. Stay inside the declared scopes. Stage your changes, check the diff and a preview, submit, then report the task ID, revision, files, checks and any remaining concerns. Leave merging to the lead.

Give the second worker the `buoy` task and a distinct name such as `painter`. Either worker can finish first. A worker allowed to take any available job can omit the task from `work claim`. Always take the next revision from the successful response. The numbers below assume a fresh plan and no lease renewals.

## Stage and review from the CLI

The carpenter saves the following JSONL as `Harbor/Scripts/deck.jsonl`. Use one command per line.

```jsonl
{"op":"put","name":"PierDeck","position":[0,0,-5],"scale":[4,0.25,3],"solid":true,"surface":"wood","color":[0.36,0.19,0.08]}
{"op":"assert","path":"/entities/PierDeck/solid","equals":true}
```

```sh
meridian work claim deck --worker carpenter --lease 1800
meridian work stage deck --worker carpenter --revision 1 --script @scripts/deck.jsonl
meridian work review deck --details --png @renders/deck.png --width 480 --height 270
meridian work submit deck --worker carpenter --revision 2 --note "Checked deck dimensions, collision and preview."
```

The claim captures the saved scene. The stage runs privately against that snapshot. Review compares it to the latest saved scene. The explicit PNG is a project output. The scene and generated art remain private until merge. Submitting an existing draft without new commands keeps the exact staged bytes and advances the revision to 3.

The painter can submit a small inline proposal in one step.

```sh
meridian work claim buoy --worker painter
meridian call stageWork '{"task":"buoy","worker":"painter","revision":1,"commands":[{"op":"put","name":"Buoy","mesh":"sphere","position":[3,0.4,-5],"scale":[0.4,0.4,0.4],"color":[1,0.22,0.02]}],"submit":true}'
```

The lead reviews the **submitted** revisions. A preview shows the proposal over the current saved level. It excludes other workers’ unmerged drafts. Recheck the second preview after the first merge to see them together.

```sh
meridian work review deck --details
meridian work merge deck --revision 3
meridian work review buoy --details --png @renders/pair.png
meridian work merge buoy --revision 2
meridian work board frame
meridian work claim frame --worker lead
meridian call stageWork '{"task":"frame","worker":"lead","revision":1,"commands":[{"op":"camera","position":[0,2,3],"pitch":-0.2}],"submit":true}'
meridian work review frame --details --png @renders/final.png
meridian work merge frame --revision 2
meridian work board
```

Only run each merge after approving its review. A successful merge saves the scene immediately. Other open editors and sessions should reload before continuing. Preserve any unsaved edits first.

## Delegate over MCP

Start a separate `meridian mcp --workspace /path/to/workspace --project Harbor` server for each client. After initialization, clients can read `meridian://project/work` or call `workBoard`. The tool names match the native operations. Use the command fields as `arguments`, with `op` only on commands nested inside a recipe.

Fresh connections open the project’s entry scene. For another level, call `linkProject` with `{"path":"Harbor","scene":"@scenes/night.scene.json"}` in each persistent connection before taking work there. Remembering a project stores its project path. It does not change the entry scene.

For example, the lead can delegate another pair of tasks after the CLI walkthrough. These are `tools/call` requests, one per line. The first is from the lead, the next two from worker `lighting`, and the final two from the reviewer.

```jsonl
{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"planWork","arguments":{"tasks":[{"task":"finish","title":"Final framing","scopes":["/camera"],"dependsOn":["frame"]},{"task":"beacon","parent":"finish","title":"Add a marker lamp","brief":"Attach a small emissive sphere to Buoy.","scopes":["/entities/Lamp"],"dependsOn":["buoy"]}]}}}
{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"claimWork","arguments":{"task":"beacon","worker":"lighting"}}}
{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"stageWork","arguments":{"task":"beacon","worker":"lighting","revision":1,"commands":[{"op":"put","name":"Lamp","parent":"Buoy","mesh":"sphere","position":[0,1,0],"scale":[0.24,0.24,0.24],"emission":[3,1,0.2]}],"submit":true}}}
{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{"name":"reviewWork","arguments":{"task":"beacon","details":true,"preview":true,"width":480,"height":270}}}
{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"mergeWork","arguments":{"task":"beacon","revision":2}}}
```

The text block at `result.content[0].text` contains the native JSON reply. Check `result.isError` and the nested `ok` value before using `result.revision` from that reply. A successful preview includes an inline PNG. The `finish` task becomes ready once its explicit prerequisite and its child are merged.

## Scope and scheduling rules

A worker tuning a substance can own `/physicalMaterials/Bell bronze` while another worker moves its instances under `/entities/No 4`. A settings worker can own just `/physics/gravity` or `/physics/airTemperature`. Material-derived friction, restitution and mass are recomputed against the final substance, dimensions and solid fraction at merge. Authored transforms, manual mass and bindings remain real edits. Both arrival orders are covered by [MaterialBindingTests](../Tests/MeridianAgentTests/MaterialBindingTests.swift).

Give an agent changing the water itself both the relevant entity and `/basinStates/Tide race` or `/liquidStates/Pump Wash water` when it modifies the saved fluid state. Separate workers may bake a mesh and author its placements when the placement task depends on the asset task. Avoid assigning two workers properties of one entity.

- Assign exact logical records such as `/entities/PierDeck`, `/shapes/PierPost`, `/assets/Oak~1color`, `/environment/fogDensity` or `/camera`. A final `*` matches a literal prefix. `/entities/Pier*` covers PierDeck and PierPost. `/entities/Pier` covers only Pier. Encode `/` in a record ID as `~1` and `~` as `~0`.
- Named shapes, assets, entities, physical materials, cutscenes, joints, routes, triggers, slides, footstep banks, motion caches and fluid states merge by name. Environment and world physics settings merge by top-level field. Other top-level values, including the camera, mission and terrain edit list, are each one record.
- Include every record a command can change. For example, a generated material named Oak needs `/assets/Oak~1*` for its three maps, plus the entity scopes for any placements. Removing a parent can remove descendants. The stage checks the final diff and rejects changes outside the assignment.
- A task waits for each explicit `dependsOn` ID and all its noncancelled children to merge. Add grandchildren with another `planWork` call. Parent and child target the same scene. The parent’s scopes describe its own final edit. A claimed parent may delegate disjoint work. Release it first if a child needs one of its reserved scopes.
- Plans are checked as a unit. Unknown IDs, duplicate IDs, cancelled dependencies and cycles reject the plan. Cycle detection includes active scope reservations. `workBoard` shows the active scene, ready IDs, expired claims and blockers. Only ready tasks for the active scene can be claimed.

## Revisions, leases and recovery

The examples below show alternatives at different points before the deck is merged.

| Situation | Action |
| --- | --- |
| Long-running work | Renew **before** expiry with `meridian work claim deck --worker carpenter --revision 1 --lease 3600`. Use the returned revision on the next write. The lease defaults to 3,600 seconds and accepts 30 through 86,400. `expiresAt` is Unix time in seconds. |
| `workBusy` or `noReadyWork` | Read `meridian work board`. Wait for the blocking review, finish prerequisites or claim a different ready task. |
| `claimLost` or `staleRevision` | Stop writing and reread the task. An expired task can be claimed by another worker without a revision. Only the current owner can renew or stage. Claiming again gets a fresh snapshot. |
| Change a draft | Stage a replacement script or command array. Use `--append` to replay the prior recipe followed by your additions. A failed stage leaves the previous revision available. |
| Request a revision | Run `meridian work release deck --revision 3 --note "Move the deck east."` on a submitted task. For a live claim include `--worker carpenter`. Releasing drops private outputs and retains the recipe. Submitted work holds its scope until merged or released and has no lease timeout. |
| Rebuild after release or expiry | Check `meridian call readScript '{"task":"deck"}'`, claim the task and stage with the new revision. Omit the script and commands to replay the retained recipe on the latest saved base. Review again since imports and project files may have changed. |
| Abandon work | Add `--cancel` to release. Resolve explicit dependents first. Cancellation discards that task’s draft and recipe. A cancelled child no longer blocks its parent. Cancelling a parent leaves its existing children available to finish or cancel independently. |

Each successful claim, renewal, stage, submission, release or merge advances the revision. After a submission, the reviewer passes the **exact** reviewed revision to `mergeWork`. A task ID and a worker label coordinate trusted collaborators. They do not establish identity or enforce a separate reviewer role.

## How merges work

For each changed record, `--details` compares the worker’s original snapshot (`before`), the latest saved scene (`current`) and the proposal (`after`). An absent value means the record did not exist on that side. For a long diff, use `--offset` and `--limit` and follow `nextOffset`.

| Live value | Result |
| --- | --- |
| Still equal to the original | Apply the worker’s edit or removal. |
| Already equal to the proposal | Accept the matching result once. |
| Different from both | Flag the record path and leave the task submitted. |
| Outside the proposed changes | Keep the live value. |

Generated art and imports stay in the private draft until publication. Use the project’s configured model, texture, sound or environment folders. Staged `exportModel`, [`refineModel`](GeometryDetail.md#animated-control-meshes) and `bakeORM` require `registerAs`. A matching existing file can be reused. Different bytes at the same destination block publication even when the script uses `overwrite`. Use a new path for a different version of an asset.

Check `conflicts` for paths such as `/entities/PierDeck` and `file:Textures/Oak/color.png`. A text review can also catch missing entity parents and collisions between asset and shape names. Use a preview to load the combined scene and check the full set of engine references. A merge always runs full validation. A clean record diff alone cannot establish that a new cutscene, mission or joint is valid.

On `mergeConflict`, read the detailed diff and the recipe. Release for revision, reclaim against the latest save, and revise the recipe to preserve the live work. For `unsavedChanges`, save or preserve your session edits first. For `sceneConflict`, reread the saved scene and review again. If project folders or settings changed, relink on `projectConflict`.

### Limits

- The board lives in `.meridian/work.json` under the project. Private snapshots, recipes and files live under `.meridian/drafts/`. Share the same filesystem and keep those directories under Meridian’s control. Merging or cancelling removes the private recipe. Keep a separate project script for a reusable build.
- On macOS and Linux, cooperating processes use advisory directory locks. On Windows, workers on the same machine share a named mutex for each directory. Merge validation queues separately from claims and staging. Direct saves can still occur during validation. A merge retries when the live scene changes and leaves the proposal submitted if edits keep arriving.
- The claim snapshots scene records. It does not copy the whole art library. Keep shared source art stable and use versioned file names. External programs writing files without Meridian’s locks can race with a publish. Scene and board saves are individually atomic. A crash between file, scene and board writes can leave partial publication. Check the saved scene, board and proposed files before retrying the same revision.
- A draft supports scene edits, assertions and registered art generation. Keep simulation, rendering, direct saves, nested scripts, work commands and host builds outside the recipe. Use `reviewWork` for a render, including optional `sequence` and `ticks`. Each request or script line must fit within 1 MiB.
