import Foundation

extension KimiCatalog {
    /// Each model with the account it runs on, for the account rules.
    var modelProviders: [AgentAccounts.ModelAccount] {
        models.map { (slug: $0.slug, provider: $0.provider) }
    }

    /// Whether there is an account to choose: two or more.
    var choosesAccount: Bool { accounts.count > 1 }

    /// The account a send with `pick` runs on (`AgentAccounts.kimiProvider`),
    /// nil while there is nothing to choose or kimi names no model.
    func account(forPick pick: String?) -> AgentAccount? {
        guard choosesAccount else { return nil }
        let provider = AgentAccounts.kimiProvider(ofPick: pick, models: modelProviders, defaultModel: defaultModel)
        return accounts.first { $0.provider == provider }
    }

    /// The account's number: its place in kimi's order, from 1.
    func number(of account: AgentAccount) -> Int {
        (accounts.firstIndex(of: account) ?? 0) + 1
    }
}

extension KimiCatalog {
    /// Read the accounts again whatever config.toml's fingerprint says.
    /// A membership's sign-in or sign-out moves kimi's token file, which
    /// `ensureLoaded`'s fingerprint does not look at.
    func reloadAccounts() {
        Self.accountsGeneration += 1
        let generation = Self.accountsGeneration
        let read = AgentAccountSources.kimi
        Task.detached(priority: .utility) {
            let accounts = read?() ?? []
            await MainActor.run {
                guard generation == Self.accountsGeneration, self.accounts != accounts else { return }
                self.accounts = accounts
            }
        }
    }
}
