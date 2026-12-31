import SwiftUI

/// The accounts a tool runs on, under its card in Settings → Agent
/// Initialization, once it has two or more: each one's label and kind, a
/// name of the user's own (Rename…), and its own Sign out. Kimi Code keeps
/// its accounts side by side in its config.toml (`AgentAccounts`); Claude
/// Code and Codex one per folder (`AgentHome`), where a folder SipAI made
/// whose sign-in is gone offers Sign In and Remove instead.
struct AgentGuideAccountList: View {
    let agentKey: String
    let accounts: [AgentAccount]
    let label: String
    /// Sign out waits for a running turn and for the card's own action.
    let signOutDisabled: Bool
    let signOutHelp: String
    /// Sign a folder account in again (the card's sheet, in that folder).
    var onSignIn: (AgentAccount) -> Void = { _ in }
    @EnvironmentObject var config: ConfigManager
    @ObservedObject private var catalog = KimiCatalog.shared
    @ObservedObject private var emails = AgentAccountEmails.shared
    private let details = AgentAccountDetails.shared
    @ObservedObject private var actions = AgentGuideActions.shared
    /// Observed for the membership's name in its row (`kindLine`).
    @ObservedObject private var usage = UsageMonitor.shared
    @ObservedObject private var homeAccounts = AgentHomeAccounts.shared
    @ObservedObject private var workspaces = CodexWorkspaceStore.shared
    @Environment(\.sipFontScale) private var fontScale

    @State private var renaming: AgentAccount? = nil
    @State private var draftName = ""
    @State private var signingOut: AgentAccount? = nil
    @State private var removing: AgentAccount? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 6 * SipFont.ratio(fontScale)) {
            ForEach(accounts) { account in
                row(account)
            }
        }
        .padding(.leading, 24)
        .alert(removeTitle, isPresented: removingBinding) {
            Button(role: .destructive) {
                if let account = removing { actions.removeAccount(account) }
                removing = nil
            } label: {
                Text("Remove", comment: "Agent Guide: forget one of an agent's account folders in SipAI")
            }
            Button(role: .cancel) {
                removing = nil
            } label: {
                Text("Cancel", comment: "Dismiss the delete-group confirmation")
            }
        } message: {
            Text(verbatim: removeMessage)
        }
        .alert(String(localized: "Rename this account",
                      comment: "Agent Guide: title of the alert that renames one of an agent's accounts"),
               isPresented: renamingBinding) {
            TextField(String(localized: "Name", comment: "Agent Guide: placeholder of an account's name field"),
                      text: $draftName)
            Button {
                if let account = renaming { config.setAgentAccountName(draftName, for: account.id) }
                renaming = nil
            } label: {
                Text("Save", comment: "Save the edited label")
            }
            Button(role: .cancel) {
                renaming = nil
            } label: {
                Text("Cancel", comment: "Dismiss the delete-group confirmation")
            }
        } message: {
            Text(verbatim: renameMessage)
        }
        .alert(signOutTitle, isPresented: signingOutBinding) {
            Button(role: .destructive) {
                if let account = signingOut { actions.signOut(account: account) }
                signingOut = nil
            } label: {
                Text("Sign out", comment: "Agent Guide: sign-out link and confirm button")
            }
            Button(role: .cancel) {
                signingOut = nil
            } label: {
                Text("Cancel", comment: "Dismiss the delete-group confirmation")
            }
        } message: {
            Text(verbatim: signOutMessage)
        }
    }

    private func row(_ account: AgentAccount) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            rowLine(account)
            // A Codex login's workspaces, where it has two or more.
            let home = AgentHome(agentKey: agentKey, index: account.home)
            if agentKey == "codex", account.signedIn,
               let line = CodexWorkspaces.line(workspaces.byHome[home.id] ?? [], agentLabel: label) {
                Text(verbatim: line)
                    .sipFont(12)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func rowLine(_ account: AgentAccount) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: name(of: account))
                .sipFont(12, weight: .medium)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(verbatim: details.kindLine(for: account))
                .sipFont(12)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            LinkButton(title: String(localized: "Rename…", comment: "Agent Guide: rename one of an agent's accounts in SipAI"),
                       size: 12) {
                draftName = config.agentAccountName(for: account.id) ?? ""
                renaming = account
            }
            if account.signedIn {
                LinkButton(title: String(localized: "Sign out", comment: "Agent Guide: sign-out link and confirm button"),
                           size: 12) {
                    signingOut = account
                }
                .disabled(signOutDisabled)
                .help(signOutHelp)
            } else {
                LinkButton(title: String(localized: "Sign In", comment: "Agent Guide: sign the agent's command-line tool in"),
                           size: 12) {
                    onSignIn(account)
                }
                .disabled(signOutDisabled)
                if account.home >= 2 {
                    LinkButton(title: String(localized: "Remove", comment: "Agent Guide: forget one of an agent's account folders in SipAI"),
                               size: 12) {
                        removing = account
                    }
                }
            }
        }
    }

    /// "Codex 2" is the second folder; a Kimi account's number is its place.
    private func number(of account: AgentAccount) -> Int {
        AgentHome.takesFolders(agentKey: agentKey) ? account.home : catalog.number(of: account)
    }

    private func name(of account: AgentAccount) -> String {
        details.label(for: account, number: number(of: account), config: config)
    }

    private var removeTitle: String {
        guard let account = removing else { return "" }
        return String(localized: "Remove “\(name(of: account))” from SipAI?",
                      comment: "Agent Guide: title of the confirmation that forgets an account folder; placeholder is the account's label")
    }

    private var removeMessage: String {
        guard let account = removing,
              let folder = AgentHome(agentKey: agentKey, index: account.home).folder()?.lastPathComponent
        else { return "" }
        return String(localized: "SipAI stops listing this account and its sessions. Its folder, ~/\(folder), stays on this Mac as it is, sessions and all.",
                      comment: "Agent Guide: body of the confirmation that forgets an account folder; placeholder is the folder's name, e.g. .codex-2")
    }

    private var removingBinding: Binding<Bool> {
        Binding(get: { removing != nil }, set: { if !$0 { removing = nil } })
    }

    private var renameMessage: String {
        guard let account = renaming else { return "" }
        let fallback = details.labelWithoutName(for: account, number: number(of: account), config: config)
        return String(localized: "The name is SipAI's: \(label) doesn't see it. Leave it empty to go back to “\(fallback)”.",
                      comment: "Agent Guide: body of the account rename alert; placeholders are the agent's name and what the account is called without a name of the user's")
    }

    private var signOutTitle: String {
        guard let account = signingOut else { return "" }
        return String(localized: "Sign out of “\(name(of: account))”?",
                      comment: "Agent Guide: title of the confirmation that signs one account out; placeholder is the account's label")
    }

    private var signOutMessage: String {
        guard let account = signingOut else { return "" }
        if AgentHome.takesFolders(agentKey: agentKey) {
            return String(localized: "\(label) signs this account out in its folder. Its sessions stay on this Mac, and your other accounts stay signed in.",
                          comment: "Agent Guide: body of the confirmation that signs one Claude Code or Codex account out; placeholder is the agent's name")
        }
        let holdsDefault = catalog.defaultModel.flatMap { catalog.account(forPick: $0) } == account
        var parts: [String] = []
        switch account.kind {
        case .apiKey:
            parts.append(String(localized: "\(label) removes this key from its config.toml with its own command, with the models that use it. Your other accounts stay signed in.",
                                comment: "Agent Guide: body of the confirmation that removes one Kimi Code key account; placeholder is the agent's name"))
        case .membership:
            parts.append(String(localized: "\(label) signs this membership out. Your other accounts stay signed in.",
                                comment: "Agent Guide: body of the confirmation that signs a Kimi Code membership out; placeholder is the agent's name"))
        }
        if holdsDefault {
            parts.append(String(localized: "\(label)'s default model is one of this account's. Afterwards \(label) has no default model: pick a model in a session before you send.",
                                comment: "Agent Guide: added to the sign-out confirmation when the account holds Kimi Code's default model; placeholders are the agent's name"))
        }
        return parts.joined(separator: " ")
    }

    private var renamingBinding: Binding<Bool> {
        Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
    }

    private var signingOutBinding: Binding<Bool> {
        Binding(get: { signingOut != nil }, set: { if !$0 { signingOut = nil } })
    }
}
