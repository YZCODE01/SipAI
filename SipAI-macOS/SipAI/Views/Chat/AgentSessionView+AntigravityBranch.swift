import SwiftUI

extension AgentSessionView {
    /// What this Antigravity CLI conversation inherits from the ones it was
    /// branched from (`AntigravitySessionFork.inheritance`): its own
    /// transcript keeps only the steps run in it.
    var agyInheritance: [AntigravityInherited] {
        guard case .existing(let id, _, _, _) = mode else { return [] }
        return AntigravitySessionFork.inheritance(of: id, source: config.agentSessionBranchSource)
    }

    /// The Antigravity CLI: forked by agy itself, over its own front end
    /// (`AntigravitySessionFork`). The cut is the user's message the edit
    /// replaces, as its step — the row's handle, or a live row matched by
    /// its words among the conversation's rows, inherited ones included;
    /// agy is asked to fork at the step before it.
    func forkAntigravity(sessionId: String, transcript url: URL, cwd: URL, recordUuid: String?,
                         originalText: String, attachedFiles: [String],
                         skippingNewer: Int) async throws
    -> (id: String, fileURL: URL, cut: String) {
        guard let binary = AgentManager.binaryPath(for: "agy") else {
            throw AgentSessionFork.ForkError.agentUnavailable
        }
        let inherited = agyInheritance
        let found = try await Task.detached(priority: .userInitiated) {
            try AntigravitySessionFork.cutPoint(
                recordUuid: recordUuid, originalText: originalText, attachedFiles: attachedFiles,
                skippingNewer: skippingNewer, transcript: url, inherited: inherited)
        }.value
        let id = try await AntigravitySessionFork.fork(binary: binary, sessionId: sessionId,
                                                       userStep: found.step,
                                                       userSteps: found.userSteps, cwd: cwd)
        guard let file = AntigravityStore.transcriptFile(forId: id) else {
            throw AgentSessionFork.ForkError.agentUnavailable
        }
        return (id, file, String(found.step))
    }
}
