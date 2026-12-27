import Meridian

extension Catalog {
    static let autonomyCommands: [String: Operation] = [
        "agent": Operation("""
            Assign or replace a visual actor's autonomous plan. Sight interrupts the patrol. Inspect /routes/{name}/agent \
            for current behavior, last known position, waiting, yielding and path budget ticks. Use navigate with to:null to stop.
            """, required: ["name"], [
            "name": "actor ID, stationary visual root with origin at feet, as for navigate",
            "patrol": "up to 64 [x,y,z] points at feet, in order, repeated. Empty or omitted stands watch",
            "waitTicks": "0...36000 ticks at each stop, default 60", "lookAt": "optional [x,y,z] facing point while waiting",
            "target": "entity ID with feet at origin, omitted or null for the playable character",
            "reaction": "ignore | look (default) | follow | investigate | flee",
            "sightRange": "0.1...100 meters, default 14", "fieldOfView": "horizontal cone 1...360 degrees, default 120",
            "memoryTicks": "0...36000 ticks to remember a sighting or cue, default 240",
            "followDistance": "0.7...50 meters to leave in front, default 1.4",
            "traveler": "true replaces the root visual with the engine's human traveler and procedural gait, default false",
            "speed": "0.05...12 m/s, default 2.2", "yawOffset": "model forward adjustment in radians",
            "walkClip": "native or retarget clip during travel", "idleClip": "clip while stationary. Omit both clips with traveler"
        ]),
        "signalAgents": Operation("Send one positional cue to nearby actors. Returns listeners in ID order. Sight wins over hearing.",
                                  required: ["point", "radius"], [
            "point": "world [x,y,z] at walkable height", "radius": "hearing radius in meters, 0...512"
        ])
    ]
}

extension AgentSession {
    func autonomyOperation(_ op: String, _ a: Arguments) throws -> any Encodable {
        if op == "signalAgents" {
            return try changed(game.signalAgents(at: a.vector("point", default: .zero),
                                                radius: a.double("radius", default: 12, in: 0...512)))
        }
        let name = try a.string("name")
        let raw = try a.string("reaction", default: "look")
        guard let reaction = AgentPlan.Reaction(rawValue: raw) else {
            throw Fault("reaction must be ignore, look, follow, investigate or flee")
        }
        let patrol: [D3] = try a.fields["patrol"] == nil ? [] : a.vectors("patrol")
        let lookAt: D3? = try a.fields["lookAt"] == nil ? nil : a.vector("lookAt", default: .zero)
        let plan = try AgentPlan(patrol: patrol, waitTicks: a.integer("waitTicks", default: 60), lookAt: lookAt,
                                 target: a.mapName("target", keeping: nil), reaction: reaction,
                                 sightRange: a.double("sightRange", default: 14, in: 0.1...100),
                                 fieldOfView: a.double("fieldOfView", default: 120, in: 1...360),
                                 memoryTicks: a.integer("memoryTicks", default: 240),
                                 followDistance: a.double("followDistance", default: 1.4, in: 0.7...50),
                                 traveler: a.bool("traveler", default: false))
        try game.setAgent(plan, on: name, speed: a.double("speed", default: 2.2, in: 0.05...12),
                          yawOffset: a.float("yawOffset", default: 0), walkClip: a.mapName("walkClip", keeping: nil),
                          idleClip: a.mapName("idleClip", keeping: nil))
        return changed(game.routes[name])
    }
}
