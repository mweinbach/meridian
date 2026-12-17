#if os(macOS)
import AppKit
import MeridianAgent
import SwiftUI

/// Connects coding agents on this Mac to the engine inside this app.
@MainActor final class AgentConnections: ObservableObject {
    typealias Setup = @Sendable () throws -> AgentSetup

    @Published private(set) var agents: [AgentStatus] = []
    @Published private(set) var busy: Set<AgentHost> = []
    @Published private(set) var problems: [AgentHost: String] = [:]
    /// Set when Studio itself cannot connect anything.
    @Published private(set) var failure: String?
    /// An agent that is already open does not see a change until it restarts.
    @Published private(set) var changed = false

    private let setup: Setup

    init(setup: @escaping Setup = AgentConnections.bundled) { self.setup = setup }

    /// The engine packaged in the app, or the one built beside Studio.
    nonisolated static func bundled() throws -> AgentSetup {
        let places = [Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/meridian"),
                      Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("meridian")]
        guard let engine = places.compactMap({ $0 }).first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) else {
            throw StudioError.message("This copy of Studio does not include the meridian command. Install Meridian with its installer.")
        }
        return AgentSetup(installation: Installation(executable: engine))
    }

    var connectable: [AgentHost] {
        agents.filter { $0.state == .available || $0.state == .outdated }.map(\.host)
    }

    func refresh() async {
        let setup = setup
        do {
            agents = try await Task.detached { try setup().status() }.value
            failure = nil
        } catch { failure = Self.reason(error) }
    }

    func connect(_ hosts: [AgentHost]) async { await change(hosts) { try $0.install($1) } }
    func disconnect(_ host: AgentHost) async { await change([host]) { try $0.remove($1) } }

    /// One agent at a time: each may update the shared launcher link.
    private func change(_ hosts: [AgentHost], _ body: @escaping @Sendable (AgentSetup, AgentHost) throws -> [String]) async {
        let hosts = hosts.filter { !busy.contains($0) }
        busy.formUnion(hosts)
        for host in hosts {
            let setup = setup
            problems[host] = nil
            do {
                let status = try await Task.detached {
                    let setup = try setup()
                    _ = try body(setup, host)
                    return setup.status(host)
                }.value
                if let i = agents.firstIndex(where: { $0.host == host }) { agents[i] = status }
                changed = true
            } catch { problems[host] = Self.reason(error) }
            busy.remove(host)
        }
    }

    private static func reason(_ error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}

struct AgentConnectionsView: View {
    @ObservedObject var model: AgentConnections

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Give a coding agent the Meridian tools and skills. It can then build, animate and render scenes when you ask.")
                .foregroundStyle(Ink.muted).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 18).padding(.vertical, 14)
            Divider()
            if let failure = model.failure {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(Ink.gold)
                    .fixedSize(horizontal: false, vertical: true).padding(18)
            } else if model.agents.isEmpty {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking for agents").foregroundStyle(Ink.muted) }.padding(18)
            }
            ForEach(model.agents, id: \.host) { agent in
                AgentRow(model: model, agent: agent)
                Divider()
            }
            HStack {
                Text(model.changed ? "Start a new session in the agent to use Meridian." : "").foregroundStyle(Ink.muted)
                Spacer()
                Button("Connect All") { Task { await model.connect(model.connectable) } }
                    .keyboardShortcut(.defaultAction).disabled(model.connectable.isEmpty || !model.busy.isEmpty)
            }.padding(.horizontal, 18).padding(.vertical, 12)
        }
        .frame(width: 460).background(Ink.surface).foregroundStyle(Ink.text).font(.system(size: 12)).preferredColorScheme(.dark)
        .task { await model.refresh() }
    }
}

private struct AgentRow: View {
    @ObservedObject var model: AgentConnections
    let agent: AgentStatus

    private var detail: String {
        switch agent.state {
        case .missing: "Not installed on this Mac"
        case .available: "Not connected"
        case .connected: "Connected"
        case .outdated: "Connected to Meridian \(agent.version ?? "")"
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: agent.state == .connected ? "checkmark.circle.fill" : "circle")
                .foregroundStyle(agent.state == .connected ? Ink.mint : Ink.muted).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(agent.name).font(.system(size: 13, weight: .medium))
                Text(model.problems[agent.host] ?? detail)
                    .foregroundStyle(model.problems[agent.host] == nil ? Ink.muted : Ink.gold)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer()
            if model.busy.contains(agent.host) {
                ProgressView().controlSize(.small)
            } else {
                switch agent.state {
                case .missing: EmptyView()
                case .available: Button("Connect") { Task { await model.connect([agent.host]) } }
                case .outdated: Button("Update") { Task { await model.connect([agent.host]) } }
                case .connected: Button("Disconnect") { Task { await model.disconnect(agent.host) } }
                }
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 11)
        .accessibilityElement(children: .contain)
    }
}

/// The Connect Agents window, opened from the app menu.
@MainActor final class AgentConnectionsWindow {
    private let model = AgentConnections()
    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            Task { await model.refresh() }
            return
        }
        let hosting = NSHostingController(rootView: AgentConnectionsView(model: model))
        hosting.sizingOptions = .preferredContentSize
        let window = NSWindow(contentViewController: hosting)
        window.title = "Connect Agents"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        window.makeKeyAndOrderFront(nil)
        self.window = window
    }
}
#endif
