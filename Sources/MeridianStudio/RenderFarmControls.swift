#if os(macOS)
import AppKit
import Meridian
import SwiftUI

/// Attach to an already submitted job. Keep remote coordination out of the
/// document and the local queue's snapshot and retry lifecycle.
struct RenderFarmControls: View {
    @ObservedObject var queue: RenderQueue
    @State private var status: RenderFarm.Status?
    @State private var error: String?
    @State private var changing = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Shared render", systemImage: "externaldrive.connected.to.line.below")
                Spacer()
                Button(queue.sharedRender == nil ? "Connect…" : "Change…") { chooseFolder() }
                if queue.sharedRender != nil {
                    Button("Disconnect") { queue.sharedRender = nil }
                }
            }
            if let folder = queue.sharedRender {
                Text(folder.path).lineLimit(1).truncationMode(.middle).foregroundStyle(Ink.muted)
                if let status {
                    let complete = status.completedFrames == status.totalFrames
                    ProgressView(value: Double(status.completedFrames), total: Double(status.totalFrames))
                    HStack {
                        Text("\(status.completedFrames) / \(status.totalFrames) frames · \(status.active.count) / \(status.workerLimit) workers")
                        Spacer()
                        if !complete, status.mode != .cancelled {
                            let paused = status.mode == .paused
                            Button(paused ? "Resume" : "Pause") {
                                changing = true
                                Task {
                                    defer { changing = false }
                                    await refresh(folder, mode: paused ? .running : .paused)
                                }
                            }
                        }
                    }
                    let memory = ByteCountFormatter.string(fromByteCount: status.workerBytes, countStyle: .memory)
                    let disk = ByteCountFormatter.string(fromByteCount: status.outputBytes + status.stagingBytes, countStyle: .file)
                    Text("Est. \(memory) buffers per worker · \(disk) disk").foregroundStyle(Ink.muted)
                    if let eta = status.etaSeconds, !complete, status.mode == .running {
                        Text("About \(Duration.seconds(eta).formatted(.time(pattern: .hourMinuteSecond))) left · \(status.sampledFrames) sampled frames")
                    } else {
                        Text(complete ? "Complete" : status.mode.rawValue.capitalized)
                    }
                    if let message = status.lastError { Text(message).foregroundStyle(Ink.gold) }
                }
            }
            if let error { Text(error).foregroundStyle(Ink.gold) }
        }.controlSize(.small).padding(.horizontal, 14).padding(.vertical, 8)
            .disabled(changing)
            .task(id: queue.sharedRender) {
                status = nil
                error = nil
                guard let folder = queue.sharedRender else { return }
                while !Task.isCancelled {
                    if !changing { await refresh(folder) }
                    do { try await Task.sleep(for: .seconds(4)) } catch { break }
                }
            }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "Monitor"
        if panel.runModal() == .OK { queue.sharedRender = panel.url }
    }

    private func refresh(_ folder: URL, mode: RenderFarm.Mode? = nil) async {
        do {
            let next = try await Self.read(folder, mode: mode)
            guard queue.sharedRender == folder, !Task.isCancelled else { return }
            status = next
            error = nil
        } catch {
            if queue.sharedRender == folder { self.error = error.localizedDescription }
        }
    }

    @concurrent nonisolated private static func read(_ folder: URL, mode: RenderFarm.Mode?) async throws -> RenderFarm.Status {
        let farm = try RenderFarm(directory: folder)
        if let mode { try farm.setMode(mode) }
        return try farm.status()
    }
}
#endif
