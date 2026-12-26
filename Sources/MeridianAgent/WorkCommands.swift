import Meridian

extension Catalog {
    static let workSpec = Operation("A scoped contribution. Assign dependencies or delegate smaller tasks under a parent.", required: ["task", "title", "scopes"], [
        "task": "unique task ID", "title": "short deliverable", "brief": "self-contained handoff, placement and acceptance checks",
        "scopes": "exact record paths or prefix with trailing *, e.g. /entities/Dock*, /shapes/Dock*, /assets/Oak*, /environment/skyLight, /camera",
        "dependsOn": "task IDs that must merge before this task is ready", "parent": "same-scene parent that waits for uncancelled children. Release a parent before delegating its reserved scope"
    ])
    static let workCommands: [String: Operation] = [
        "planWork": Operation("Post a dependency graph of tasks on the linked project's shared work board. Tasks target the active saved scene.", required: ["tasks"], [
            "tasks": "array of scoped tasks, atomically validated for ID and dependency cycles"
        ]),
        "workBoard": Operation("Read claims, instructions, revisions, ready tasks, expired leases, blockers and submitted work across agent processes.", [
            "task": "optional ID to limit output"
        ]),
        "claimWork": Operation("Claim one ready task atomically. Omit task to take the next available job. A matching worker, task and revision renew a lease.", required: ["worker"], [
            "worker": "unique agent or subagent label", "task": "optional task ID", "leaseSeconds": "30...86400, default 3600",
            "revision": "include with task and worker only to renew your existing claim"
        ]),
        "stageWork": Operation("Run a proposed edit privately against the claimed scene. Generated files stay in a draft. Returns a new revision. Submit when ready for review.", required: ["task", "worker", "revision"], [
            "task": "claimed task ID", "worker": "claim owner", "revision": "latest revision on the board",
            "commands": "replacement array of scene and asset commands, or use script", "script": "project JSONL, e.g. @scripts/dock.jsonl",
            "append": "replay the prior recipe, then apply new commands", "submit": "end the lease and reserve the scope for review. Omit commands and script to submit the staged revision unchanged",
            "note": "handoff notes and validation evidence"
        ]),
        "reviewWork": Operation("Compare a draft to the current saved scene. Preview the proposed combination and inspect conflicting records without modifying the level.", required: ["task"], [
            "viewpoint": "private inspection camera with position, lookAt, orthographicHeight or fovY and optional lens",
            "task": "task ID", "details": "include before, current and after values", "offset": "first change to list", "limit": "page size 1...500",
            "preview": "render a private merged preview, default false", "backend": "software or metal",
            "width": "preview pixels", "height": "preview pixels", "scale": "internal scale 0.1...4", "exposure": "exposure in stops",
            "sequence": "optional cutscene", "ticks": "optional preview ticks 0...216000", "png": "optional preview path"
        ]),
        "mergeWork": Operation("Merge a submitted revision by entity and asset ID. Detect concurrent changes, verify references, publish new files and refresh the linked session.", required: ["task", "revision"], [
            "task": "submitted task ID", "revision": "exact revision reviewed"
        ]),
        "releaseWork": Operation("Return work to the queue for revision or cancel it. Releases the claim and drops unpublished draft files. A requeued task retains its command recipe.", required: ["task", "revision"], [
            "task": "task ID", "revision": "current revision", "worker": "required for an active lease",
            "cancel": "cancel this task only, leaving existing children on the board", "note": "reason or revision instructions"
        ])
    ]
}
