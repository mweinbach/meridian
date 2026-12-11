import Foundation
import MeridianAgent

struct ProjectCLI {
    struct Invalid: Error, CustomStringConvertible {
        let description: String
        init(_ reason: String) { description = reason }
    }

    var request = [String: Any]()
    var folders = [String: String]()

    init(_ command: String, args: inout ArraySlice<String>) throws {
        guard ["call", "project", "work"].contains(command) else { return }
        guard let name = args.popFirst() else { throw Invalid("Expected an operation name.") }
        if command == "work" {
            if name == "plan" {
                guard let file = args.popFirst() else { throw Invalid("Specify a JSON file containing a task array.") }
                let data = try Data(contentsOf: URL(fileURLWithPath: file))
                request = ["op": "planWork", "tasks": try JSONSerialization.jsonObject(with: data)]
            } else {
                let commands = ["board": "workBoard", "claim": "claimWork", "stage": "stageWork", "submit": "stageWork",
                                "review": "reviewWork", "merge": "mergeWork", "release": "releaseWork"]
                guard let op = commands[name] else { throw Invalid("Unknown work command \(name).") }
                request["op"] = op
                if name == "submit" { request["submit"] = true }
                if let id = args.first, !id.hasPrefix("--") { request["task"] = args.popFirst()! }
            }
        } else if command == "call" {
            if let raw = args.first, !raw.hasPrefix("--") {
                _ = args.popFirst()
                guard let fields = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                      fields["op"] == nil else { throw Invalid("Pass one JSON object without an op field.") }
                request = fields
            }
            request["op"] = name
        } else {
            switch name {
            case "create", "link":
                guard let path = args.popFirst(), !path.hasPrefix("--") else { throw Invalid("Expected a project directory.") }
                request = ["op": name == "create" ? "createProject" : "linkProject", "path": path, "remember": true]
            case "info": request["op"] = "projectOverview"
            case "configure": request["op"] = "configureProject"
            case "files": request["op"] = "projectFiles"
            default: throw Invalid("Unknown project command \(name).")
            }
        }
    }

    var linking: Bool {
        let op = request["op"] as? String
        return op == "linkProject" || op == "createProject"
    }

    mutating func option(_ key: String, args: inout ArraySlice<String>) throws {
        func value() throws -> String {
            guard let arg = args.popFirst() else { throw Invalid("Missing value after \(key).") }
            return arg
        }
        switch key {
        case "--worker", "--note", "--script", "--backend", "--sequence":
            request[String(key.dropFirst(2))] = try value()
        case "--revision", "--lease", "--width", "--height", "--ticks", "--limit", "--offset":
            guard let n = try Int(value()) else { throw Invalid("Expected an integer after \(key).") }
            request[key == "--lease" ? "leaseSeconds" : String(key.dropFirst(2))] = n
        case "--append", "--submit", "--cancel", "--preview", "--details":
            request[String(key.dropFirst(2))] = true
        case "--png":
            request["png"] = try value()
            request["preview"] = true
        case "--name": request["name"] = try value()
        case "--entry": request["entryScene"] = try value()
        case "--scene": request["scene"] = try value()
        case "--terrain": request["terrain"] = true
        case "--no-remember": request["remember"] = false
        case "--folder":
            let arg = try value()
            if request["op"] as? String == "projectFiles" { request["folder"] = arg; return }
            let pair = arg.split(separator: "=", maxSplits: 1)
            guard pair.count == 2 else { throw Invalid("Expected --folder role=path.") }
            folders[String(pair[0])] = String(pair[1])
            request["folders"] = folders
        default: throw Invalid("Unknown option \(key).")
        }
    }
}
