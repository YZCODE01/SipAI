import Foundation

extension KimiConfigProviders {
    /// Kimi Code's accounts, in config.toml's order: the membership when its
    /// login stands (`membershipSignedIn`: kimi's token file beside
    /// `[providers."managed:kimi-code"]`, the test `PlanAccountDetector
    /// .kimiKind` makes), then each provider that carries an API key. A
    /// provider with neither — a table a sign-out left, a custom base with no
    /// key — runs nothing and is no account.
    nonisolated static func accounts(configText: String, membershipSignedIn: Bool) -> [AgentAccount] {
        let tables = read(configText)
        var accounts: [AgentAccount] = []
        if membershipSignedIn {
            accounts.append(AgentAccount(agentKey: "kimi", provider: AgentAccounts.kimiMembershipProvider,
                                         kind: .membership, baseURL: nil))
        }
        for id in tables.providers
        where id != AgentAccounts.kimiMembershipProvider && tables.keyed.contains(id) {
            accounts.append(AgentAccount(agentKey: "kimi", provider: id, kind: .apiKey,
                                         baseURL: tables.baseURL[id]))
        }
        return accounts
    }

    /// Kimi Code's accounts as its config.toml holds them now: the
    /// membership while kimi's login token is on disk, then every provider
    /// that carries a key. `KimiCatalog` reads it through
    /// `AgentAccountSources.kimi`.
    nonisolated static func readAccounts() -> [AgentAccount] {
        guard let data = try? Data(contentsOf: KimiSessionScanner.configFile) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        let membershipSignedIn = PlanAccountDetector.kimiOAuthKey(configText: text)
            .flatMap(PlanAccountDetector.kimiTokenStorageName(oauthKey:))
            .map { FileManager.default.fileExists(atPath: PlanAccountDetector.kimiTokenFile(storageName: $0).path) }
            ?? false
        return accounts(configText: text, membershipSignedIn: membershipSignedIn)
    }

    /// Kimi's own `default_model`, or nil when config.toml names none.
    nonisolated static func defaultModel(configText: String) -> String? {
        read(configText).defaultModel
    }
}
