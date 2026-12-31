import Foundation

/// The tool's own answer to who a folder is signed in as, with what it calls
/// the account: Claude Code's `auth status --json` (`email`, `orgName`) and
/// Codex's `account/read` (`email`, `workspaceName`) with its login's
/// workspaces (`CodexWorkspaces`), each run with the folder's variable.
/// Token-free: neither asks a model.
enum AgentHomeProbe {
    struct Answer: Equatable {
        var kind: PlanAccountKind
        var email: String?
        var organization: String?
        /// Codex: the login's ChatGPT workspaces, the one in use marked.
        var workspaces: [CodexWorkspace] = []
    }

    nonisolated static func answer(home: AgentHome, binary: String, scratchDirectory: URL) async -> Answer {
        switch home.agentKey {
        case "claude_code":
            let result = await AgentCLIProbe.run(
                binary: binary, arguments: ["auth", "status", "--json"], ceiling: AgentAccountProbe.claudeCeiling,
                outputCap: 64 * 1024, extraEnvironment: home.environment(),
                currentDirectory: scratchDirectory.path, onSpawn: { _ in })
            return claudeAnswer(output: result.output)
        case "codex":
            // Both in one codex; the workspace list is an experimental request.
            let answers = await CodexAppServerCall.run(
                binary: binary, requests: [CodexUsageProbe.accountRequest, CodexWorkspaces.listRequest],
                awaiting: [CodexUsageProbe.accountId, CodexWorkspaces.listId], experimental: true,
                home: home.environment())
            var answer = codexAnswer(answers[CodexUsageProbe.accountId])
            answer.workspaces = CodexWorkspaces.parse(answers[CodexWorkspaces.listId])
            return answer
        default:
            return Answer(kind: .unknown)
        }
    }

    /// The JSON object is the last thing claude prints; a warning line above
    /// it must not defeat the parse.
    nonisolated static func claudeAnswer(output: String) -> Answer {
        guard let start = output.firstIndex(of: "{") else { return Answer(kind: .unknown) }
        let data = Data(output[start...].utf8)
        guard let status = ClaudeAuthStatus.parse(data),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return Answer(kind: .unknown) }
        return Answer(kind: status.verdict, email: text(obj["email"]), organization: text(obj["orgName"]))
    }

    nonisolated static func codexAnswer(_ answer: [String: Any]?) -> Answer {
        let account = (answer?["result"] as? [String: Any])?["account"] as? [String: Any]
        let kind = CodexUsageAnswer.accountKind(answer)
        return Answer(kind: kind, email: text(account?["email"]), organization: text(account?["workspaceName"]))
    }

    nonisolated private static func text(_ value: Any?) -> String? {
        guard let value = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }
}

extension AgentHomeAccounts {
    func note(_ answer: AgentHomeProbe.Answer, for home: AgentHome) {
        note(kind: answer.kind, email: answer.email, organization: answer.organization, for: home)
        guard home.agentKey == "codex", answer.kind != .unknown else { return }
        CodexWorkspaceStore.shared.note(answer.kind.isSignedIn ? answer.workspaces : [], forHome: home.id)
    }
}
