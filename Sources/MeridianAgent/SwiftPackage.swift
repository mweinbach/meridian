import Foundation

struct PackageAction: Encodable {
    let arguments: [String]
    let output: String
    let truncated: Bool

    static func run(_ action: String, args: Arguments, root: URL) throws -> PackageAction {
        #if os(macOS) || os(Linux) || os(Windows)
        let configuration = try args.string("configuration", default: "debug")
        guard configuration == "debug" || configuration == "release" else {
            throw Fault("configuration must be debug or release")
        }
        var arguments = [action, "--configuration", configuration]
        let selector = action == "build" ? "product" : "filter"
        if args.fields[selector] != nil {
            let name = try args.string(selector)
            let punctuation = action == "build" ? "_-+." : "_./"
            guard let first = name.first, first != "-", name.utf8.count <= 256,
                  name.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || punctuation.contains($0)) }) else {
                throw Fault("Invalid \(selector): use a simple name, not options or a pattern")
            }
            arguments += ["--" + selector, name]
        }
        // SwiftPM otherwise walks up to an ancestor package, outside the selected workspace.
        guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Package.swift").path) else {
            throw Fault("No Package.swift in workspace", code: "swiftPM")
        }
        #if os(Windows)
        let separator: Character = ";"
        let executable = "swift.exe"
        #else
        let separator: Character = ":"
        let executable = "swift"
        #endif
        let search = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let tools = search.split(separator: separator).lazy.filter { (String($0) as NSString).isAbsolutePath }
            .map { URL(fileURLWithPath: String($0), isDirectory: true).appendingPathComponent(executable) }
        guard let swift = tools.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw Fault("Swift toolchain not found on PATH", code: "swiftPM")
        }

        let process = Process()
        process.executableURL = swift
        process.currentDirectoryURL = root
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // Drain while running so even a verbose build cannot block on the pipe. Keep a bounded tail.
        let limit = 64 * 1024
        var log = Data()
        var truncated = false
        while true {
            let chunk = pipe.fileHandleForReading.readData(ofLength: 16 * 1024)
            if chunk.isEmpty { break }
            log.append(chunk)
            if log.count > limit {
                log.removeFirst(log.count - limit)
                truncated = true
            }
        }
        process.waitUntilExit()
        let output = String(decoding: log, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw Fault("swift \(action) exited \(process.terminationStatus): \(output)", code: "swiftPM")
        }
        return PackageAction(arguments: arguments, output: output, truncated: truncated)
        #else
        throw Fault("SwiftPM actions require a desktop host", code: "disabled")
        #endif
    }
}
