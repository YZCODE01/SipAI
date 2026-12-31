import Foundation

/// Claude Code's switch of a session's model (`ClaudeModelSwitch`), kept per
/// session id: what decides the model the session's next message names.
extension ConfigManager {
    static let modelSwitchesKey = "agent_session_model_switches"

    private var modelSwitchMap: [String: Any] {
        (raw[Self.modelSwitchesKey] as? [String: Any]) ?? [:]
    }

    func agentSessionModelSwitch(for sessionId: String) -> ClaudeModelSwitch? {
        guard !sessionId.isEmpty else { return nil }
        return ClaudeModelSwitch.change(stored: modelSwitchMap[sessionId])
    }

    /// The switch that decides the session's model now: one that holds for
    /// the session's pick.
    func agentSessionModelSwitch(for sessionId: String?, holdingFor pick: String?) -> ClaudeModelSwitch? {
        guard let sessionId, let change = agentSessionModelSwitch(for: sessionId),
              change.holds(forPick: pick) else { return nil }
        return change
    }

    /// Claude switched the session: the newest switch replaces any earlier
    /// one.
    func setAgentSessionModelSwitch(_ change: ClaudeModelSwitch, for sessionId: String) {
        guard !sessionId.isEmpty, agentSessionModelSwitch(for: sessionId) != change else { return }
        var map = modelSwitchMap
        map[sessionId] = ClaudeModelSwitch.stored(change)
        raw[Self.modelSwitchesKey] = map
        saveRaw()
    }

    /// The user picked a model on the session: the switch is over. A pick of
    /// Default keeps it, released, so a Default send names the default
    /// rather than leave claude's resume to restore the switched model.
    func endAgentSessionModelSwitch(for sessionId: String, picked: String?) {
        guard var change = agentSessionModelSwitch(for: sessionId) else { return }
        guard (picked ?? "").isEmpty else {
            clearAgentSessionModelSwitch(for: sessionId)
            return
        }
        change.released = true
        setAgentSessionModelSwitch(change, for: sessionId)
    }

    func clearAgentSessionModelSwitch(for sessionId: String) {
        var map = modelSwitchMap
        guard map.removeValue(forKey: sessionId) != nil else { return }
        raw[Self.modelSwitchesKey] = map
        saveRaw()
    }
}
