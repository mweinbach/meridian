import Foundation

/// Optional macOS-only `usdcat` auto-conversion for binary `.usdc` layers (`PXR-USDC`).
/// Keeps `USDParser` 100% pure Foundation; on non-macOS platforms or when `usdcat` is
/// absent, throws a clear error instructing the caller to convert to `.usda`.
public enum USDImportBinary {
    static let magic = Data("PXR-USDC".utf8)

    /// True when `data` begins with the binary Crate (`PXR-USDC`) header.
    public static func isBinary(_ data: Data) -> Bool {
        data.starts(with: magic)
    }

    /// True when `usdcat` is installed and executable on this host (macOS only).
    public static var isAvailable: Bool { findUSDCat() != nil }

    /// Locate `usdcat` via `xcrun -f usdcat`, then `PATH` (never running `xcodebuild`).
    public static func findUSDCat() -> URL? {
        #if os(macOS)
        let fm = FileManager.default
        if fm.isExecutableFile(atPath: "/usr/bin/xcrun") {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
            process.arguments = ["-f", "usdcat"]
            let out = Pipe()
            let err = Pipe()
            process.standardOutput = out
            process.standardError = err
            process.standardInput = FileHandle.nullDevice
            if (try? process.run()) != nil {
                let data = out.fileHandleForReading.readDataToEndOfFile()
                _ = err.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    let path = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !path.isEmpty, fm.isExecutableFile(atPath: path) {
                        return URL(fileURLWithPath: path)
                    }
                }
            }
        }
        let envPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        var dirs = envPath.split(separator: ":").map(String.init)
        for fallback in ["/usr/bin", "/usr/local/bin", "/opt/homebrew/bin"] where !dirs.contains(fallback) {
            dirs.append(fallback)
        }
        for dir in dirs where !dir.isEmpty {
            let candidate = (dir as NSString).appendingPathComponent("usdcat")
            if fm.isExecutableFile(atPath: candidate) {
                return URL(fileURLWithPath: candidate)
            }
        }
        return nil
        #else
        return nil
        #endif
    }

    /// Convert a binary `.usdc` layer (or a staged `.usdz` layer set containing binary
    /// layers) into `.usda` text bytes using a fresh temp directory cleaned up in `defer`.
    static func convertToUSDA(_ data: Data, label: String, fileExtension: String = "usdc",
                              allowConversion: Bool = true,
                              stagedLayers: [(path: String, data: Data)] = [],
                              rootRelativePath: String? = nil,
                              flatten: Bool = false) throws -> Data {
        guard allowConversion else {
            throw USDError("Binary USD (.usdc) is not supported without conversion. Convert \(label) with usdcat -o file.usda first, or enable convertBinary on macOS.")
        }
        #if os(macOS)
        guard let tool = findUSDCat() else {
            throw USDError("Binary USD (.usdc) is not supported because usdcat was not found. Install usdcat or convert \(label) to .usda first.")
        }
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("meridian-usdcat-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let inputURL: URL
        if let rootRelativePath, !stagedLayers.isEmpty {
            for entry in stagedLayers {
                guard let safe = safeSubpath(entry.path) else { continue }
                let dest = tempDir.appendingPathComponent(safe)
                try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
                try entry.data.write(to: dest, options: .atomic)
            }
            guard let safeRoot = safeSubpath(rootRelativePath) else {
                throw USDError("Binary USD (.usdc) conversion failed for \(label): invalid archive root path")
            }
            inputURL = tempDir.appendingPathComponent(safeRoot)
        } else {
            let ext = fileExtension.isEmpty ? "usdc" : fileExtension
            inputURL = tempDir.appendingPathComponent("input.\(ext)")
            try data.write(to: inputURL, options: .atomic)
        }

        let outputURL = tempDir.appendingPathComponent("output.usda")
        var args: [String] = []
        if flatten {
            args.append("--flatten")
            args.append("--skipSourceFileComment")
        }
        args += ["-o", outputURL.path, inputURL.path]

        let process = Process()
        process.executableURL = tool
        process.arguments = args
        process.currentDirectoryURL = tempDir
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            throw USDError("Binary USD (.usdc) conversion via usdcat could not start for \(label): \(error.localizedDescription)")
        }
        let stdoutData = out.fileHandleForReading.readDataToEndOfFile()
        let stderrData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, fm.fileExists(atPath: outputURL.path) else {
            let errText = String(decoding: stderrData.isEmpty ? stdoutData : stderrData, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = errText.isEmpty ? "exit status \(process.terminationStatus)" : String(errText.prefix(400))
            throw USDError("Binary USD (.usdc) conversion via usdcat failed for \(label): \(detail)")
        }
        return try Data(contentsOf: outputURL)
        #else
        throw USDError("Binary USD (.usdc) is not supported on this platform; it requires usdcat (macOS) or a .usda file.")
        #endif
    }

    private static func safeSubpath(_ raw: String) -> String? {
        guard !raw.isEmpty, !raw.hasPrefix("/"), !raw.contains("\\"), !raw.contains("\0") else { return nil }
        var parts: [String] = []
        for component in raw.split(separator: "/") {
            if component == "." { continue }
            if component == ".." { return nil }
            parts.append(String(component))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "/")
    }
}
