// AntigravityChatOnlyPlugin.swift
// The MainActor side of Chat only for the Antigravity CLI
// (`AntigravityChatOnly`): the plugin's state as the composer shows it, and
// the two things the user can ask from there — add the plugin, or turn it
// back on with agy's own command.

import Foundation

@MainActor
final class AntigravityChatOnlyPlugin: ObservableObject {
    static let shared = AntigravityChatOnlyPlugin()

    /// nil until the files have been read once.
    @Published private(set) var state: AntigravityChatOnly.PluginState?
    /// An add or a turn-on under way.
    @Published private(set) var working = false
    /// What went wrong the last time, in words; nil once it went right.
    @Published private(set) var failure: String?

    private init() {}

    /// Whether a Chat only message waits on the plugin: what it waits on,
    /// or nil when it can go — the plugin ready, or SipAI's own and written
    /// again as the message goes. Not read yet waits too: the read takes a
    /// moment, and a message sent before it would run with every tool.
    var holdsSend: AntigravityChatOnly.PluginState? {
        switch state {
        case .ready?, .outdated?: return nil
        case nil: return .missing
        case let other?: return other
        }
    }

    /// Read the files again, off the main thread.
    func refresh() {
        Task {
            let read = await Task.detached(priority: .userInitiated) { AntigravityChatOnly.readState() }.value
            if read != state { state = read }
        }
    }

    /// Add the plugin, the user having said so — or write SipAI's own again.
    func add() async {
        working = true
        defer { working = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                let state = AntigravityChatOnly.readState()
                guard state == .missing || state == .outdated else { return }
                try AntigravityChatOnly.write()
            }.value
            failure = nil
        } catch {
            failure = error.localizedDescription
        }
        state = await Task.detached(priority: .userInitiated) { AntigravityChatOnly.readState() }.value
    }

    /// Turn the plugin back on with agy's own command, `agy plugin enable`,
    /// which writes agy's own `config.json`.
    func turnOn() async {
        guard let binary = AgentManager.binaryPath(for: "agy") else { return }
        working = true
        defer { working = false }
        let result = await AgentCLIProbe.run(
            binary: binary, arguments: ["plugin", "enable", AntigravityChatOnly.pluginName],
            ceiling: 30, outputCap: 8_192, extraEnvironment: AntigravityUsage.environment,
            onSpawn: { _ in })
        let read = await Task.detached(priority: .userInitiated) { AntigravityChatOnly.readState() }.value
        state = read
        // agy's own words when it did not turn the plugin on.
        let said = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        failure = read == .turnedOff && !said.isEmpty ? said : nil
    }
}
