import Foundation

/// What Claude Code last stated about each model's auto-compact window
/// (`ClaudeAutoCompact.Answer`), keyed by the full model id claude was
/// running. The composer's context chip divides by it, and the Help card
/// lists it. Display-only: the one thing here that reaches a command line is
/// the model id the card hands back to claude's own `/autocompact`.
extension ConfigManager {
    static let autoCompactWindowsKey = "agent_model_autocompact_windows"

    private var autoCompactWindowMap: [String: Any] {
        (raw[Self.autoCompactWindowsKey] as? [String: Any]) ?? [:]
    }

    func agentModelAutoCompactWindow(forModelId id: String) -> ClaudeAutoCompact.Answer? {
        guard !id.isEmpty else { return nil }
        return ClaudeAutoCompact.answer(stored: autoCompactWindowMap[id], model: id)
    }

    /// Every model claude has stated a window for, ordered by id.
    func agentModelAutoCompactWindows() -> [ClaudeAutoCompact.Answer] {
        let map = autoCompactWindowMap
        return map.keys.sorted().compactMap { ClaudeAutoCompact.answer(stored: map[$0], model: $0) }
    }

    /// Record what claude stated, keeping the automatic window an earlier
    /// answer had (`ClaudeAutoCompact.merged`). An unchanged answer writes
    /// nothing: every claude turn states one, and a turn a minute must not
    /// rewrite config.
    func setAgentModelAutoCompactWindow(_ answer: ClaudeAutoCompact.Answer) {
        guard !answer.model.isEmpty, answer.window > 0 else { return }
        var map = autoCompactWindowMap
        let previous = ClaudeAutoCompact.answer(stored: map[answer.model], model: answer.model)
        let merged = ClaudeAutoCompact.merged(answer, over: previous)
        guard merged != previous else { return }
        map[answer.model] = ClaudeAutoCompact.stored(merged)
        raw[Self.autoCompactWindowsKey] = map
        saveRaw()
    }

    /// Forget what claude stated for a model: until its next message, the
    /// chip divides by the model's whole window.
    func clearAgentModelAutoCompactWindow(forModelId id: String) {
        var map = autoCompactWindowMap
        guard map.removeValue(forKey: id) != nil else { return }
        raw[Self.autoCompactWindowsKey] = map
        saveRaw()
    }
}
