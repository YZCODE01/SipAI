import Foundation

extension AgentManager {
    /// The account a new session starts on (`AgentHome.startIndex`): the
    /// one its Account chip picked, else the agent's last pick — while
    /// SipAI still records that folder — else the tool's own. A folder
    /// known to be signed out is no account to start on: the first one
    /// signed in takes its place, the one the chip then shows. A scheduled
    /// run keeps the account its task names, signed in or not.
    func draftHomeIndex(_ draft: ClaudeSessionDraft) -> Int {
        let key = draft.agentKey
        guard AgentHome.takesFolders(agentKey: key) else { return 1 }
        let homes = AgentHomeAccounts.shared
        let signedOut = AgentHomes.all(key).filter { homes.kind(of: $0) == .signedOut }.map(\.index)
        return AgentHome.startIndex(
            picked: draft.homeIndex ?? config?.agentDraftAccountHome(for: key) ?? 1,
            recorded: AgentHomes.extra(key).map(\.index),
            keepsPick: draft.scheduledRun != nil,
            signedOut: Set(signedOut),
            firstSignedIn: homes.signedIn(key).first?.home)
    }
}
