import Foundation

/// How an agent's accounts are shown: each one's label and what it is. A
/// view that draws them observes `AgentAccountEmails` (the label), and
/// `AgentGuideActions` and `UsageMonitor` (the membership's name).
@MainActor
final class AgentAccountDetails {
    static let shared = AgentAccountDetails()

    private var askedKimi = false
    private var askedHomes: Set<String> = []

    private init() {}

    /// The account's label: the user's name, the tool's own, the e-mail,
    /// else the tool and the account's number.
    func label(for account: AgentAccount, number: Int, config: ConfigManager) -> String {
        AgentAccounts.label(given: config.agentAccountName(for: account.id),
                            organization: organization(of: account),
                            email: AgentAccountEmails.shared.byAccount[account.id],
                            toolLabel: toolLabel(for: account.agentKey, config: config),
                            number: number)
    }

    /// The label the account has with no name of the user's: what a cleared
    /// rename goes back to.
    func labelWithoutName(for account: AgentAccount, number: Int, config: ConfigManager) -> String {
        AgentAccounts.label(given: nil, organization: organization(of: account),
                            email: AgentAccountEmails.shared.byAccount[account.id],
                            toolLabel: toolLabel(for: account.agentKey, config: config),
                            number: number)
    }

    private func organization(of account: AgentAccount) -> String? {
        let names = AgentAccountEmails.shared.organizations
        return AgentAccounts.distinctOrganization(of: account.id, agentKey: account.agentKey, in: names)
    }

    /// What the account is, in the words the Guide's status line uses for a
    /// Kimi Code account: a membership with kimi's own name for it and the
    /// site it is on, or an API key and the platform that issued it.
    func kindLine(for account: AgentAccount) -> String {
        if AgentHome.takesFolders(agentKey: account.agentKey) { return folderKindLine(for: account) }
        switch account.kind {
        case .membership:
            switch (kimiMembershipName, kimiMembershipSite) {
            case let (name?, site?):
                return String(localized: "Membership · \(name) (\(site))",
                              comment: "Agent Guide: a Kimi membership; placeholders are Kimi's name for it and the site")
            case let (name?, nil):
                return String(localized: "Membership · \(name)",
                              comment: "Plan-usage card subtitle for a Kimi membership; placeholder is Kimi's name for it")
            case let (nil, site?):
                return String(localized: "Membership (\(site))",
                              comment: "Agent Guide: a Kimi Code membership; placeholder is the site it is signed in on, kimi.com or kimi.ai")
            case (nil, nil):
                return String(localized: "Membership",
                              comment: "Plan-usage card subtitle for a Kimi Code membership")
            }
        case .apiKey:
            guard let base = account.baseURL else {
                return String(localized: "API key", comment: "Agent Guide: the tool runs on an API key")
            }
            let platform = AgentSignIn.kimiKeyPlatform(forBaseURL: base)
            if AgentSignIn.kimiKeyProvider(forBaseURL: base)?.isKimiCodeKey == true {
                return String(localized: "Kimi Code key (\(platform))",
                              comment: "Agent Guide: kimi runs on a Kimi Code Console key; placeholder is the site")
            }
            return String(localized: "API key (\(platform))",
                          comment: "Agent Guide: kimi runs on an API key; placeholder is the platform the key is from, e.g. platform.moonshot.cn")
        }
    }

    /// Kimi's own name for its membership ("Allegretto"), from the newest
    /// account answer; nil while kimi has named none. A view that shows it
    /// observes `AgentGuideActions` and `UsageMonitor`.
    var kimiMembershipName: String? {
        let kind = AgentGuideActions.shared.probed["kimi"] ?? UsageMonitor.shared.accounts["kimi"]
        if case .plan(let name)? = kind { return name }
        return nil
    }

    /// The membership's site — kimi's own region answer, which is the
    /// saved login's site once there is one.
    var kimiMembershipSite: String? {
        KimiSite(region: AgentGuideActions.shared.kimiRegion)?.domain
    }

    /// Kimi names its membership's e-mail only when asked through its own
    /// server, which the Guide does when it opens. Asked here once a
    /// launch, only where a label needs it: two or more accounts, a
    /// membership among them, and no e-mail for it yet.
    func askKimiMembershipOnce(accounts: [AgentAccount]) {
        guard !askedKimi, accounts.count > 1,
              let membership = accounts.first(where: { $0.kind == .membership }),
              AgentAccountEmails.shared.byAccount[membership.id] == nil else { return }
        askedKimi = true
        Task { await AgentGuideActions.shared.probe(agentKey: "kimi") }
    }

    /// Kimi's model rows with each model's account in its title, for a list
    /// that shows every account's models at once — a task card's picker,
    /// which draws titles alone: two accounts list the same models under the
    /// same names ("Kimi K3" on both Moonshot platforms, measured).
    func titledWithAccounts(_ rows: [AgentMenuRow], catalog: KimiCatalog,
                            config: ConfigManager) -> [AgentMenuRow] {
        guard catalog.choosesAccount else { return rows }
        return rows.map { row in
            guard let value = row.value, !row.isHeader,
                  let account = catalog.account(forPick: value) else { return row }
            let owner = label(for: account, number: catalog.number(of: account), config: config)
            return AgentMenuRow(value: value, title: "\(row.title) · \(owner)",
                                subtitle: row.subtitle, isHeader: false)
        }
    }

    private func toolLabel(for agentKey: String, config: ConfigManager) -> String {
        let name = AgentManager.registry.first { $0.key == agentKey }?.name ?? agentKey
        return config.agentLabel(for: agentKey, defaultName: name)
    }
}

/// An agent's accounts as the usage window and Settings → Usage draw them
/// once it has two or more: the account the plan's figures are for, then
/// each other account, which reports no figures there. Nothing is added
/// together — each account's usage is its own.
struct UsageAccounts: Equatable {
    struct Account: Equatable, Identifiable {
        let id: String
        /// The account's label (`AgentAccountDetails.label`).
        let name: String
        /// What it is (`AgentAccountDetails.kindLine`).
        let kind: String
        /// A Kimi Code Console key draws on the limits of the membership
        /// that issued it, rather than being billed per token.
        let drawsOnMembership: Bool
        /// The catalog's provider of a key, for its page (`PlanUsagePages`).
        let keyProviderId: String?
    }

    var count: Int
    /// The membership the card's figures are for; nil when no account is
    /// on a plan.
    var plan: Account?
    var others: [Account]
}

extension AgentAccountDetails {
    /// Kimi Code's accounts for the usage surfaces; nil for every other
    /// agent and while kimi has fewer than two.
    func usageAccounts(agentKey: String, config: ConfigManager, home: Int = 1) -> UsageAccounts? {
        if AgentHome.takesFolders(agentKey: agentKey) {
            return folderUsageAccounts(agentKey, home: home, config: config)
        }
        guard agentKey == "kimi" else { return nil }
        let catalog = KimiCatalog.shared
        guard catalog.choosesAccount else { return nil }
        func entry(_ account: AgentAccount) -> UsageAccounts.Account {
            let provider = account.baseURL.flatMap(AgentSignIn.kimiKeyProvider(forBaseURL:))
            return UsageAccounts.Account(
                id: account.id,
                name: label(for: account, number: catalog.number(of: account), config: config),
                kind: kindLine(for: account),
                drawsOnMembership: provider?.isKimiCodeKey == true,
                keyProviderId: provider?.id)
        }
        let accounts = catalog.accounts
        return UsageAccounts(count: accounts.count,
                             plan: accounts.first { $0.kind == .membership }.map(entry),
                             others: accounts.filter { $0.kind != .membership }.map(entry))
    }
}

extension AgentAccountDetails {
    /// A Claude Code or Codex account's kind, in the words the Guide's
    /// status line uses for the tool: its plan, or how it bills.
    func folderKindLine(for account: AgentAccount) -> String {
        guard account.signedIn else {
            return String(localized: "Not signed in",
                          comment: "Agent Guide: an account in a folder SipAI made, whose sign-in is gone")
        }
        let kind = AgentHomeAccounts.shared.kind(of: AgentHome(agentKey: account.agentKey, index: account.home))
        switch (account.agentKey, kind) {
        case ("codex", .plan(let name?)):
            return String(localized: "ChatGPT \(name)",
                          comment: "Plan-usage card subtitle for a Codex ChatGPT account; placeholder is the plan type")
        case (_, .plan(let name?)):
            return String(localized: "\(name) plan", comment: "Plan-usage card subtitle; placeholder is the plan tier")
        case ("claude_code", .apiKey):
            return String(localized: "API billing — Anthropic Console or an API key",
                          comment: "Agent Guide: claude runs on an API-billed account — a Console login, or an API key from its environment or settings")
        case (_, .apiKey):
            return String(localized: "API key", comment: "Agent Guide: the tool runs on an API key")
        default:
            return String(localized: "Subscription", comment: "Plan-usage card subtitle when the plan has no tier name")
        }
    }
}

extension AgentAccountDetails {
    /// Claude Code and Codex name an account's e-mail and organization only
    /// when asked (`AgentHomeProbe`), which the Guide does when it opens.
    /// Asked here once a launch where a label needs it: two or more accounts.
    func askHomesOnce(agentKey: String) {
        guard AgentHome.takesFolders(agentKey: agentKey), !askedHomes.contains(agentKey),
              !AgentHomes.extra(agentKey).isEmpty else { return }
        askedHomes.insert(agentKey)
        Task { await AgentGuideActions.shared.probeHomes(agentKey: agentKey) }
    }
}

extension AgentAccountDetails {
    /// One Claude Code or Codex card's accounts, while the agent has two or
    /// more signed in: the account the card is for — every plan account
    /// has a card of its own — and, under the last of those cards, the
    /// accounts on a key, which report no figures
    /// (`AgentAccounts.folderCardAccounts`).
    func folderUsageAccounts(_ agentKey: String, home: Int, config: ConfigManager) -> UsageAccounts? {
        let signedIn = AgentHomeAccounts.shared.signedIn(agentKey)
        guard let layout = AgentAccounts.folderCardAccounts(signedIn: signedIn, home: home) else { return nil }
        func entry(_ account: AgentAccount) -> UsageAccounts.Account {
            UsageAccounts.Account(
                id: account.id, name: label(for: account, number: account.home, config: config),
                kind: kindLine(for: account), drawsOnMembership: false, keyProviderId: nil)
        }
        return UsageAccounts(count: signedIn.count, plan: entry(layout.own), others: layout.others.map(entry))
    }
}

extension AgentAccountDetails {
    /// A session row's hover: what it is (`origin`), and — while its agent
    /// has two or more accounts — the account it runs on.
    func rowHint(origin: String?, session: AgentSession, config: ConfigManager) -> String? {
        var lines = origin.map { [$0] } ?? []
        if AgentHome.takesFolders(agentKey: session.agentKey),
           AgentHomeAccounts.shared.accounts(session.agentKey).count > 1 {
            let home = AgentHome.index(ofPath: session.fileURL.path, agentKey: session.agentKey)
            let listed = AgentHomeAccounts.shared.accounts(session.agentKey).first { $0.home == home }
            let account = listed ?? AgentAccount(
                agentKey: session.agentKey, provider: "", kind: .membership, baseURL: nil, home: home, signedIn: false)
            let name = label(for: account, number: home, config: config)
            lines.append(String(localized: "Account: \(name)",
                                comment: "Sidebar: hover on a session row, the account it runs on; placeholder is the account's label"))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }
}
