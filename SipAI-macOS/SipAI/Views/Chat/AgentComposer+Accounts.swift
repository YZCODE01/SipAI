import SwiftUI

/// The Account chip, left of the model chip: the account the next send runs
/// on, when the agent has two or more. Kimi Code keeps its accounts side by
/// side in its own config and picks one by the model a message is sent with
/// (`AgentAccounts`), so the chip moves the model to the account's and the
/// model menu lists that account's models. Claude Code and Codex keep one
/// sign-in per folder (`AgentHome`): the chip picks the folder a NEW session
/// starts in, and on an existing session it is a readout — a session keeps
/// the account it started on (its transcript is in that folder).
extension AgentComposer {
    /// Claude Code's and Codex's accounts: each folder the tool keeps a
    /// sign-in in, signed in or not.
    private var folderAccounts: [AgentAccount] { homeAccounts.accounts(agentKey) }

    var showsAccountChip: Bool {
        if isKimi { return kimiCaps.choosesAccount }
        guard AgentHome.takesFolders(agentKey: agentKey) else { return false }
        if accountHomeEditable { return folderAccounts.filter(\.signedIn).count > 1 }
        return folderAccounts.count > 1 || accountHome >= 2
    }

    /// An existing Claude Code or Codex session's account: nothing to pick.
    var accountChipIsReadout: Bool { !isKimi && !accountHomeEditable }

    var accountHint: String {
        guard accountChipIsReadout else {
            return String(localized: "Account", comment: "Instant hover hint for the account picker")
        }
        return String(localized: "This session stays on the account it started on.",
                      comment: "Hover hint on the Account chip of an existing Claude Code or Codex session")
    }

    /// The account the next send runs on: for Kimi Code the provider of the
    /// model picked, else of kimi's default (nil when kimi names neither);
    /// for Claude Code and Codex the page's folder.
    var accountInForce: AgentAccount? {
        if isKimi { return kimiCaps.account(forPick: options.model) }
        return folderAccounts.first { $0.home == accountHome }
            ?? AgentAccount(agentKey: agentKey, provider: "", kind: .membership, baseURL: nil,
                            home: accountHome, signedIn: false)
    }

    /// "Codex 2" is the second folder; a Kimi account's number is its place.
    private func accountNumber(_ account: AgentAccount) -> Int {
        isKimi ? kimiCaps.number(of: account) : account.home
    }

    private var accountChipTitle: String {
        guard let account = accountInForce else {
            return String(localized: "Account",
                          comment: "Account chip: no account is in force, because Kimi Code names no model for this send")
        }
        return AgentAccountDetails.shared.label(for: account, number: accountNumber(account), config: config)
    }

    /// The accounts a send can run on.
    private var choosableAccounts: [AgentAccount] {
        isKimi ? kimiCaps.accounts : folderAccounts.filter(\.signedIn)
    }

    private var accountRows: [AgentMenuRow] {
        let details = AgentAccountDetails.shared
        return choosableAccounts.map { account in
            let title = details.label(for: account, number: accountNumber(account), config: config)
            return AgentMenuRow(value: account.id, title: title, subtitle: details.kindLine(for: account))
        }
    }

    @ViewBuilder
    var accountButton: some View {
        if accountChipIsReadout {
            Text(verbatim: accountChipTitle)
                .sipFont(11, weight: .semibold)
                .foregroundColor(SipDesign.textSecondary)
                .padding(.vertical, 3)
                .padding(.horizontal, 5)
                .onAppear { AgentAccountDetails.shared.askHomesOnce(agentKey: agentKey) }
        } else {
            Button {
                showingAccountPopover = true
            } label: {
                trailingMenuLabel(accountChipTitle)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showingAccountPopover, arrowEdge: .bottom) {
                ComposerOptionList(rows: accountRows, selected: accountInForce?.id) { value in
                    if let account = choosableAccounts.first(where: { $0.id == value }) {
                        pickAccount(account)
                    }
                    showingAccountPopover = false
                }
            }
            .onAppear {
                if isKimi {
                    AgentAccountDetails.shared.askKimiMembershipOnce(accounts: kimiCaps.accounts)
                } else {
                    AgentAccountDetails.shared.askHomesOnce(agentKey: agentKey)
                }
            }
        }
    }

    /// Move the send to `account`: its last model, else kimi's default when
    /// it is the account's, else the account's first (`AgentAccounts
    /// .kimiPick`). A model pick, as the model menu makes one.
    private func pickAccount(_ account: AgentAccount) {
        guard account != accountInForce else { return }
        guard isKimi else {
            onAccountHomePicked?(account.home)
            return
        }
        let remembered = config.agentAccountModel(for: account.id)
        let landing = AgentAccounts.kimiPick(
            forAccount: account.provider, models: kimiCaps.modelProviders, defaultModel: kimiCaps.defaultModel,
            remembered: remembered)
        let value: String?
        switch landing {
        case .kimiDefault: value = nil
        case .model(let slug): value = slug
        case .none: return
        }
        onModelPicked?(value)
        var updated = options
        updated.model = value
        updated.modelFullId = nil
        options = updated.fitted(to: modelPickOffer(forModel: value))
    }

    /// The model menu's rows for the account in force; every row while there
    /// is no account to choose.
    func modelRowsForAccount(_ rows: [AgentMenuRow]) -> [AgentMenuRow] {
        guard isKimi, let account = accountInForce else { return rows }
        return rows.filter {
            AgentAccounts.kimiRowBelongs(value: $0.value, toAccount: account.provider,
                                         models: kimiCaps.modelProviders,
                                         defaultModel: kimiCaps.defaultModel)
        }
    }

    /// A model picked from the menu is the account's model from now on: the
    /// chip lands on it when it comes back to this account.
    func rememberAccountModel(_ value: String?) {
        guard isKimi, kimiCaps.choosesAccount else { return }
        let slug = value ?? kimiCaps.defaultModel
        guard let account = kimiCaps.account(forPick: slug) else { return }
        config.setAgentAccountModel(slug, for: account.id)
    }
}
