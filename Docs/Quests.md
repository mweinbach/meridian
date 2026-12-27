# Ferry ticket

Run the fixture from a workspace containing [FerryTicket.jsonl](../Examples/FerryTicket.jsonl).

~~~sh
swift run -c release meridian run Examples/FerryTicket.jsonl
~~~

The script writes a playable `FerryTicket.scene.json` in that workspace. It uses built-in shapes. Open the scene in Studio and select **Mission → Test**. Collect the coin with F, then answer Ada in the play inspector. Pay to go directly to the gate, or work for passage and collect the parcel with F. Present the ticket at the chain. The purser consumes it, stamps the crossing and sets a checkpoint. Walk forward to the seat and interact to finish.

**In Studio** select an entity and add an ordinary objective. **Branch this mission** gives each step a stable state ID and preserves the original sequence as its starting route. **Edit quest** opens the editable definition, with project details under `quest` and named states under each step. Commit related edits together. Studio validates the graph before recording one undo step. The step inspector also edits speaker, line, answer text, target, radius, line of sight, visibility, checkpoint and cutscene. Exiting Play restores the authored scene. The slot picker in Play persists runs independently.

**With an agent** the fixture's `quest` operation installs the definition. Inspection at `/mission` includes the graph and decision history. The following JSONL exercises both paths from a single saved conversation.

~~~jsonl
{"op":"load","path":"FerryTicket.scene.json","details":false}
{"op":"interact"}
{"op":"questStatus"}
{"op":"saveProgress","slot":"offer"}
{"op":"choose","state":"offer","choice":"pay"}
{"op":"interact"}
{"op":"assert","path":"/mission/progress/inventory/stamp","equals":1}
{"op":"loadProgress","slot":"offer"}
{"op":"choose","state":"offer","choice":"work"}
{"op":"interact"}
{"op":"continueQuest","path":"FerryTicket.scene.json"}
{"op":"interact"}
{"op":"assert","path":"/mission/progress/inventory/coin","equals":1}
{"op":"saveProgress","slot":"aboard"}
{"op":"view","mode":"firstPerson","feet":[0,0,-3.3]}
{"op":"interact"}
{"op":"loadProgress","slot":"aboard"}
{"op":"respawn"}
{"op":"restartMission"}
~~~

## Authoring

Ordinary `mission` sequences retain their array order and original file format. A `quest` has a portable project ID, positive compatibility version, entry ID, declared item IDs and up to 256 steps. Each step has a unique `state.id` and either `next` or one to eight explicit choices. Each choice has an ID, text and destination. Use `end` to finish. Dialogue uses optional `speaker` and `line` fields. The existing `cutscene` field starts a named cinematic on completion. Proximity steps cannot select dialogue answers.

State and choice `items` can require counts with `needs`, consume with `take` and award with `give`. Counts are 1…999 per declared item. The state exchange applies before the answer exchange. Both commit only when the whole interaction succeeds. An empty stack disappears. The validator rejects missing links, duplicate IDs, cycles, unreachable objectives and inventory dead ends. It explores up to 4,096 distinct state/inventory combinations.

## Host integration

- Read `game.missionStatus?.quest` for the active state, speaker, line, ordered replies with enabled flags, inventory and history. Read `mission.currentIndex` for the selected objective and `mission.completed(i)` for route membership. A branch can skip objectives. Use `mission.finished` for completion.
- Call `game.choose(state:choice:)` with the displayed IDs. Unavailable, stale and repeated answers do nothing. Ordinary steps still use `interact()`. A replay key can carry `"decision":{"state":"offer","choice":"work"}` instead of an action. The choice fires on its tick only.
- Use `game.loadContinuingQuest(_:assetRoot:)` to move between fresh scenes that share the same quest header and state definitions. Bind objectives to the new set's entities. The destination needs a player spawn and matching checkpoint flags. It keeps the run, reconstructs mission visibility in order and rebinds the checkpoint to arrival. Ordinary document loading and undo retain their snapshot semantics.
- Open the matching authored level and call `game.markLevelStart()` before resuming a slot. `QuestSlots(root:)` writes a full simulation snapshot atomically under `.meridian-saves/<project>/<slot>.json`. The host provides a writable player-data root. The agent and Studio use the project or scene root. Build packages contain the authored scene and referenced assets. The slot records the format, slot name, authored project ID and version. Loading also matches the complete authored quest and validates the saved journal and asset references before replacing live state.
- Respawn returns to the last checkpoint while preserving inventory and time. Loading a slot resumes at the saved pose. Restart mission clears mission-owned progress and visibility changes. Play Again restores the marked world. Neither operation erases a slot.
