// CodexWorkspaces.swift
// SipAI macOS — the ChatGPT workspaces of a Codex login.
//
// A ChatGPT login can belong to several workspaces — the personal one and
// a team's — each with its own Codex limits. Codex works in ONE at a time,
// for everything in its folder (`accountSession/switch` moves the whole
// folder), and reports the limits of that one. SipAI lists a login's
// workspaces under its account, the one in use marked, and switches none:
// the switch is Codex's own.
//
// The list is Codex's own answer to `accountSession/list`, one of its
// experimental requests, asked beside `account/read` with the experimental
// handshake: no model is called. A codex without the request answers it
// with an error, which lists nothing.
//
// Every rule here is pure, so `Verification/CodexWorkspaces/run.sh` compiles
// this file against a driver.

import Combine
import Foundation

/// One ChatGPT workspace of a Codex login.
struct CodexWorkspace: Equatable, Hashable {
    /// Codex's name for it; a personal workspace has none.
    var name: String?
    var personal: Bool
    /// The one the folder uses now: its limits are the ones Codex reports.
    var inUse: Bool
}

enum CodexWorkspaces {
    static let listId = 3
    /// `refreshWorkspaceMetadata` lets codex ask OpenAI for the workspaces'
    /// names and kinds; without it a personal workspace's kind is unknown.
    static let listRequest =
        #"{"jsonrpc":"2.0","id":3,"method":"accountSession/list","params":{"refreshWorkspaceMetadata":true}}"#

    /// The workspaces of the login codex uses in the folder, in Codex's
    /// order; empty for an error, a codex without the request, or no login.
    nonisolated static func parse(_ answer: [String: Any]?) -> [CodexWorkspace] {
        guard let result = answer?["result"] as? [String: Any],
              let sessions = result["sessions"] as? [[String: Any]] else { return [] }
        let activeId = result["activeSessionId"] as? String
        let active = sessions.first { ($0["sessionId"] as? String).map { $0 == activeId } ?? false }
            ?? sessions.first { $0["isActive"] as? Bool == true }
        guard let session = active, let workspaces = session["workspaces"] as? [[String: Any]] else { return [] }
        let selected = session["selectedWorkspaceAccountId"] as? String
        return workspaces.map { workspace in
            let name = (workspace["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return CodexWorkspace(
                name: name?.isEmpty == false ? name : nil,
                personal: workspace["kind"] as? String == "personal",
                inUse: selected != nil && workspace["accountId"] as? String == selected)
        }
    }

    /// The line under a Codex account whose login has two or more
    /// workspaces; nil otherwise — one workspace is the account itself.
    static func line(_ workspaces: [CodexWorkspace], agentLabel: String) -> String? {
        guard workspaces.count > 1 else { return nil }
        let names = workspaces.map { workspace -> String in
            let name = workspace.name ?? (workspace.personal
                ? String(localized: "Personal", comment: "Agent Guide: a Codex login's personal ChatGPT workspace, which has no name")
                : String(localized: "Unnamed workspace", comment: "Agent Guide: a Codex login's ChatGPT workspace that Codex gives no name"))
            guard workspace.inUse else { return name }
            return String(localized: "\(name) (in use)",
                          comment: "Agent Guide: the ChatGPT workspace a Codex account works in now; placeholder is its name")
        }
        let list = names.joined(separator: " · ")
        return String(localized: "Workspaces: \(list). \(agentLabel) works in one at a time; its limits are the ones shown.",
                      comment: "Agent Guide: under a Codex account whose login belongs to two or more ChatGPT workspaces; placeholders are the list and the agent's name")
    }
}

/// The workspaces each Codex folder's login has, as the Guide's probe last
/// read them (`AgentHomeProbe`). Memory only, asked again whenever the
/// Guide opens.
@MainActor
final class CodexWorkspaceStore: ObservableObject {
    static let shared = CodexWorkspaceStore()

    /// By folder (`AgentHome.id`).
    @Published private(set) var byHome: [String: [CodexWorkspace]] = [:]

    private init() {}

    func note(_ workspaces: [CodexWorkspace], forHome homeId: String) {
        guard byHome[homeId] != workspaces else { return }
        byHome[homeId] = workspaces
    }
}
