import Foundation

/// What SipAI keeps about an agent's accounts (`AgentAccount`), by the
/// account's id: the name the user gave it — SipAI's own, never written into
/// the tool — and the model the account was last used with, which the
/// Account chip lands on when it moves to the account.
extension ConfigManager {
    static let accountNamesKey = "agent_account_names"
    static let accountModelsKey = "agent_account_models"

    private var accountNames: [String: String] {
        (raw[Self.accountNamesKey] as? [String: String]) ?? [:]
    }

    private var accountModels: [String: String] {
        (raw[Self.accountModelsKey] as? [String: String]) ?? [:]
    }

    /// The user's name for the account, nil when it has none.
    func agentAccountName(for accountId: String) -> String? {
        let name = accountNames[accountId]?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (name?.isEmpty == false) ? name : nil
    }

    /// Set (or, with nil or blank, clear) the user's name for the account.
    func setAgentAccountName(_ name: String?, for accountId: String) {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        var map = accountNames
        if trimmed.isEmpty {
            guard map.removeValue(forKey: accountId) != nil else { return }
        } else {
            guard map[accountId] != trimmed else { return }
            map[accountId] = trimmed
        }
        raw[Self.accountNamesKey] = map
        saveRaw()
    }

    /// The model the account was last used with (a kimi model alias).
    func agentAccountModel(for accountId: String) -> String? {
        accountModels[accountId]
    }

    func setAgentAccountModel(_ model: String?, for accountId: String) {
        var map = accountModels
        if let model, !model.isEmpty {
            guard map[accountId] != model else { return }
            map[accountId] = model
        } else {
            guard map.removeValue(forKey: accountId) != nil else { return }
        }
        raw[Self.accountModelsKey] = map
        saveRaw()
    }
}

/// The folders SipAI made for an agent's other accounts (`AgentHome`, from 2:
/// `~/.claude-2`, `~/.codex-2`), and the account a new session of the agent
/// starts on. The folders themselves are the tool's; a Factory reset forgets
/// this record and leaves them where they are.
extension ConfigManager {
    static let accountHomesKey = "agent_account_homes"
    static let draftAccountHomeKey = "agent_account_draft_home"

    private var accountHomes: [String: [Int]] {
        var map: [String: [Int]] = [:]
        for (key, value) in (raw[Self.accountHomesKey] as? [String: Any]) ?? [:] {
            map[key] = ((value as? [Int]) ?? []).filter { $0 >= 2 }.sorted()
        }
        return map
    }

    /// The folders SipAI made for the agent's other accounts, by index.
    func agentAccountHomes(for agentKey: String) -> [Int] {
        accountHomes[agentKey] ?? []
    }

    func addAgentAccountHome(_ index: Int, for agentKey: String) {
        guard index >= 2 else { return }
        var map = accountHomes
        var list = map[agentKey] ?? []
        guard !list.contains(index) else { return }
        list.append(index)
        map[agentKey] = list.sorted()
        raw[Self.accountHomesKey] = map
        saveRaw()
        publishAccountHomes()
    }

    func removeAgentAccountHome(_ index: Int, for agentKey: String) {
        var map = accountHomes
        guard var list = map[agentKey], let at = list.firstIndex(of: index) else { return }
        // Asked while the folder is still recorded: afterwards the pick
        // reads as the tool's own, and the stored one would stay to pick a
        // later account that is given the same folder.
        let wasDraftPick = agentDraftAccountHome(for: agentKey) == index
        list.remove(at: at)
        map[agentKey] = list.isEmpty ? nil : list
        raw[Self.accountHomesKey] = map
        if wasDraftPick { setAgentDraftAccountHome(1, for: agentKey) }
        saveRaw()
        publishAccountHomes()
    }

    /// Hand the record to the readers that run off the main actor (the
    /// scanners, the heartbeat store). Cheap: called on every agent reload.
    func publishAccountHomes() {
        AgentHomes.set(accountHomes)
    }

    /// The account a new session of the agent starts on (its folder's
    /// index): the one picked last, while SipAI still records its folder.
    func agentDraftAccountHome(for agentKey: String) -> Int {
        let picked = ((raw[Self.draftAccountHomeKey] as? [String: Any])?[agentKey] as? Int) ?? 1
        return picked >= 2 && !agentAccountHomes(for: agentKey).contains(picked) ? 1 : picked
    }

    func setAgentDraftAccountHome(_ index: Int, for agentKey: String) {
        var map = (raw[Self.draftAccountHomeKey] as? [String: Any]) ?? [:]
        guard (map[agentKey] as? Int) != index else { return }
        map[agentKey] = index <= 1 ? nil : index
        raw[Self.draftAccountHomeKey] = map
        saveRaw()
    }
}

/// The folders SipAI made that hold no account of its record: one made for a
/// sign-in that did not finish (cancelled or refused), and one whose account
/// was removed in SipAI. A tool writes into its folder the moment it starts,
/// so the folder is no longer empty; the next sign-in of another account
/// takes it again rather than the next number.
extension ConfigManager {
    static let unfinishedAccountHomesKey = "agent_account_unfinished_homes"

    func agentUnfinishedAccountHomes(for agentKey: String) -> [Int] {
        let value = (raw[Self.unfinishedAccountHomesKey] as? [String: Any])?[agentKey]
        return ((value as? [Int]) ?? []).filter { $0 >= 2 }.sorted()
    }

    func setAgentAccountHome(_ index: Int, unfinished: Bool, for agentKey: String) {
        var list = agentUnfinishedAccountHomes(for: agentKey)
        if unfinished {
            guard index >= 2, !list.contains(index) else { return }
            list.append(index)
        } else {
            guard let at = list.firstIndex(of: index) else { return }
            list.remove(at: at)
        }
        var map = (raw[Self.unfinishedAccountHomesKey] as? [String: Any]) ?? [:]
        map[agentKey] = list.isEmpty ? nil : list.sorted()
        raw[Self.unfinishedAccountHomesKey] = map
        saveRaw()
    }
}
