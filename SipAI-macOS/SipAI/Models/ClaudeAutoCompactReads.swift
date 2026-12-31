import Foundation

/// Claude Code's window for a model nobody has sent a message to from SipAI
/// yet, read without a message: `claude -p "/autocompact" --model <id>`, a
/// command claude answers itself (no request to the model, no transcript).
/// The Help card asks for the models claude offers as it opens, and the
/// composer for the model a session runs, so a reopened session's chip
/// divides by the window claude works within before its first message.
///
/// What a read finds goes into the same per-model store a message's answer
/// does, and never over one: a message states exact figures and where
/// claude compacts, a read neither (`ClaudeAutoCompact.merged`).
@MainActor
final class ClaudeAutoCompactReads: ObservableObject {
    static let shared = ClaudeAutoCompactReads()

    /// A read is under way; the card says it is asking.
    @Published private(set) var reading = false

    /// When each model was last asked about. A model claude answers with no
    /// figure (its whole window) or not at all is asked again only after
    /// this long, so the card and the composer appearing do not start a
    /// claude each time.
    private var askedAt: [String: Date] = [:]
    private static let askAgainAfter: TimeInterval = 600
    private var queue: [String] = []

    /// Read the window of each model that has nothing kept yet — or only an
    /// earlier read — one after another. Nothing is asked of a claude that
    /// does not have the window: an older one would send `/autocompact` to
    /// the model as a message.
    func fill(models: [String], config: ConfigManager) {
        let offered = ClaudeAutoCompact.offered(
            installedClaude: AgentManager.installedClaudeVersion()?.text,
            flagListed: ClaudeCapabilities.shared.chatOnlyHelp?.listsAutocompact == true)
        guard offered else { return }
        let now = Date()
        for model in models where !model.isEmpty && !queue.contains(model) {
            if let kept = config.agentModelAutoCompactWindow(forModelId: model), kept.said == nil { continue }
            if let asked = askedAt[model], now.timeIntervalSince(asked) < Self.askAgainAfter { continue }
            askedAt[model] = now
            queue.append(model)
        }
        guard !reading, !queue.isEmpty else { return }
        reading = true
        Task { @MainActor in
            while !queue.isEmpty {
                let model = queue.removeFirst()
                await read(model: model, config: config)
            }
            reading = false
        }
    }

    private func read(model: String, config: ConfigManager) async {
        guard let binary = AgentManager.binaryPath(for: "claude_code") else { return }
        let result = await AgentCLIProbe.run(
            binary: binary,
            arguments: ClaudeAutoCompact.readArguments(model: model),
            ceiling: 30,
            outputCap: 64 * 1024,
            currentDirectory: ClaudeAutoCompact.commandDirectory.path,
            onSpawn: { _ in })
        let extracted = ClaudeUsageProbe.extractResult(from: result.output)
        guard let text = extracted.text, !extracted.isError,
              let answer = ClaudeAutoCompact.answer(read: text, model: model) else { return }
        config.setAgentModelAutoCompactWindow(answer)
    }
}
