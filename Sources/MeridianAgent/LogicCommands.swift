import Meridian

extension Catalog {
    static let logicGraph = Operation("Named gameplay component. One start per event, no cycles or disconnected nodes.",
                                     required: ["name", "nodes"], [
        "name": "Component name, 1...96 UTF-8 bytes",
        "parameters": "Read-only named boolean, integer or string inputs",
        "locals": "Named, mutable initial values of the same scalar types. Use at most 32 names total",
        "nodes": "1...64 logicNode objects. Authored order resolves simultaneous waits"
    ])
    static let logicNode = Operation("Event, typed condition, assignment, timer or trigger action.", required: ["id", "kind"], [
        "id": "Unique node ID in this component",
        "kind": "enter | exit | interact (player in trigger) | tick | branch | set | wait | action",
        "next": "Destination node ID. Required for events and waits. True output on a branch",
        "otherwise": "False output node ID on a branch. Omitted outputs stop",
        "variable": "branch reads a local or input. set writes a local",
        "value": "Literal matching variable type for branch or set. For wait use 1...216000 gameplay ticks",
        "source": "Named parameter or local instead of value. Wait accepts only immutable durations",
        "comparison": "branch defaults to equal. Integers also allow less and greater",
        "action": "triggerAction with show, hide, slide, sound or cutscene. Required on action nodes",
        "position": "Optional editor position [x,y] in 0...\(Int(LogicGraph.canvasLimit))"
    ])
}

extension Arguments {
    func logicGraph() throws -> LogicGraph? {
        if let input = fields["graph"], input != .null {
            try Catalog.logicGraph.decode(input, at: "graph") { graph in
                for (i, item) in try graph.array("nodes").enumerated() {
                    try Catalog.logicNode.decode(item, at: "graph.nodes[\(i)]") { node in
                        if let action = node.fields["action"] {
                            try Catalog.triggerAction.decode(action, at: "action") { fields in
                                if let slide = fields.fields["slide"] {
                                    try Catalog.slideInput.decode(slide, at: "action.slide") { _ in }
                                }
                            }
                        }
                    }
                }
            }
        }
        return try patch("graph", nil)
    }
}
