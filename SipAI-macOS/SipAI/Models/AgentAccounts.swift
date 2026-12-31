// AgentAccounts.swift
// SipAI macOS — the accounts an agent runs on, and the one rule for what
// each is called.
//
// Kimi Code keeps several accounts side by side in its own config.toml:
// its membership (signed in through kimi's own login) and a key for each
// Moonshot platform, every model alias naming the provider that runs it
// (`[models."<provider>/<model>"] provider = "<provider>"`). An account
// here is one such provider, and a Kimi session's account is the provider
// of the model it sends with — kimi resolves it per message.
//
// Every rule is a pure `nonisolated static func` of plain values, so
// `Verification/AgentAccounts/run.sh` compiles this file against a driver.

import Combine
import Foundation

/// One account an agent runs on.
struct AgentAccount: Identifiable, Equatable, Hashable {
    enum Kind: Equatable, Hashable {
        /// A plan signed in through the tool's own login.
        case membership
        /// An API key kept in the tool's own config.
        case apiKey
    }

    let agentKey: String
    /// The provider id in the tool's config — what its models name. Empty
    /// for a tool whose account is its folder (Claude Code, Codex).
    let provider: String
    let kind: Kind
    /// The API base a key runs on (`base_url`); nil for a membership.
    let baseURL: String?
    /// The folder the tool keeps this sign-in in (`AgentHome.index`): 1 is
    /// the tool's own, 2 and up the folders SipAI made beside it.
    var home: Int = 1
    /// False for a folder SipAI made whose sign-in is gone: still listed,
    /// with Sign In and Remove, never a choice for a send.
    var signedIn: Bool = true

    /// Stable across launches: a name of the user's own is filed under it.
    var id: String { Self.id(agentKey: agentKey, provider: provider, home: home) }

    /// `kimi:<provider>`; `claude_code` for the tool's own folder,
    /// `claude_code@2` for the second.
    nonisolated static func id(agentKey: String, provider: String, home: Int = 1) -> String {
        let base = home > 1 ? "\(agentKey)@\(home)" : agentKey
        return provider.isEmpty ? base : "\(base):\(provider)"
    }
}

/// Where `KimiCatalog` reads kimi's accounts from: `KimiConfigProviders
/// .readAccounts`, installed at launch (`SipAIApp`). A provider rather than
/// a direct call, as `CLIScrapeEnvironment` is, because the headless
/// harnesses compile the catalog without the readers' files; unset, kimi
/// reads as having no accounts.
enum AgentAccountSources {
    static var kimi: (@Sendable () -> [AgentAccount])? = nil
}

/// What a tool reports an account is called, which labels the account
/// where the user gave it no name (`AgentAccounts.label`): its e-mail, and
/// its organization's or workspace's name (Claude Code's `orgName`, Codex's
/// `workspaceName`). Held in memory and nowhere else — never a file, a
/// setting or a log — and asked for again each launch: by the Guide's
/// account probe and by the usage read.
@MainActor
final class AgentAccountEmails: ObservableObject {
    static let shared = AgentAccountEmails()

    /// By account id (`AgentAccount.id`).
    @Published private(set) var byAccount: [String: String] = [:]
    @Published private(set) var organizations: [String: String] = [:]

    private init() {}

    /// Record what the tool said; nil forgets an e-mail the account no
    /// longer has (its login is gone).
    func note(email: String?, for accountId: String) {
        guard byAccount[accountId] != email else { return }
        byAccount[accountId] = email
    }

    func note(organization: String?, for accountId: String) {
        guard organizations[accountId] != organization else { return }
        organizations[accountId] = organization
    }
}

enum AgentAccounts {
    /// A model and the account it runs on (`KimiCatalog.modelProviders`).
    typealias ModelAccount = (slug: String, provider: String?)
    /// A key platform the app offers: its provider id and its API base.
    typealias KeyPlatform = (id: String, apiBase: String)

    /// Kimi Code's membership provider, as kimi's own login writes it.
    static let kimiMembershipProvider = "managed:kimi-code"

    /// Kimi Code's membership as an account id: where its e-mail is filed.
    static var kimiMembershipId: String {
        AgentAccount.id(agentKey: "kimi", provider: kimiMembershipProvider)
    }

    // MARK: The label

    /// What an account is called, first answer wins: the name the user gave
    /// it in SipAI; the tool's own name for the account's organization or
    /// workspace; the account's e-mail; else the tool and the account's
    /// number ("Codex 2").
    ///
    /// Claude Code names a personal account's organization "<e-mail>'s
    /// Organization" (measured) — the e-mail again, so the e-mail itself is
    /// the shorter answer.
    nonisolated static func label(given: String?, organization: String?, email: String?,
                                  toolLabel: String, number: Int) -> String {
        if let given = nonBlank(given) { return given }
        if let organization = nonBlank(organization), !isEmailOrganization(organization) {
            return organization
        }
        if let email = nonBlank(email) { return email }
        return String(localized: "\(toolLabel) \(number)",
                      comment: "An agent account with no name of its own: the agent's name and the account's number, e.g. Codex 2")
    }

    /// The tool's name for an account's organization or workspace, unless
    /// another of the agent's accounts carries the same one: two logins in
    /// one workspace would read alike, and the e-mail tells them apart.
    nonisolated static func distinctOrganization(
        of accountId: String, agentKey: String, in organizations: [String: String]
    ) -> String? {
        guard let own = nonBlank(organizations[accountId]) else { return nil }
        let shared = organizations.contains { id, name in
            guard id != accountId, belongs(id, to: agentKey), let name = nonBlank(name) else { return false }
            return name.caseInsensitiveCompare(own) == .orderedSame
        }
        return shared ? nil : own
    }

    /// The accounts one usage card of Claude Code's or Codex's lists, while
    /// two or more of the agent's folders are signed in: the account the
    /// card's figures are for and — under the LAST plan account's card
    /// alone — the accounts on a key, which have no card of their own and
    /// would otherwise be counted in the title and listed nowhere. nil for
    /// a card whose folder is not signed in, and with fewer than two.
    nonisolated static func folderCardAccounts(
        signedIn: [AgentAccount], home: Int
    ) -> (own: AgentAccount, others: [AgentAccount])? {
        guard signedIn.count > 1, let own = signedIn.first(where: { $0.home == home }) else { return nil }
        let lastPlan = signedIn.last { $0.kind != .apiKey }?.home
        return (own, home == lastPlan ? signedIn.filter { $0.kind == .apiKey } : [])
    }

    /// Whether an account id is one of the agent's (`AgentAccount.id`).
    nonisolated static func belongs(_ accountId: String, to agentKey: String) -> Bool {
        accountId == agentKey || accountId.hasPrefix(agentKey + "@") || accountId.hasPrefix(agentKey + ":")
    }

    nonisolated static func isEmailOrganization(_ name: String) -> Bool {
        guard name.contains("@") else { return false }
        return name.hasSuffix("'s Organization") || name.hasSuffix("\u{2019}s Organization")
    }

    nonisolated private static func nonBlank(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }

    // MARK: Kimi Code: what it can still hold

    /// What Kimi Code can add beside the accounts it has, in the sheet's
    /// order: a membership when it has none — kimi keeps one login — and a
    /// key for each Moonshot platform it has no key for. A platform counts
    /// as taken when a keyed provider runs on its API base, whatever the
    /// provider's id: an older kimi wrote `moonshot-ai` where the catalog
    /// now says `moonshotai`, and a second key for the same platform under
    /// another id would be a second provider kimi does not offer.
    enum KimiOffer: Equatable, Hashable {
        case membership
        case key(providerId: String)
    }

    /// `platforms` are the catalog's key providers SipAI offers, by id and
    /// API base (`AgentSignIn.kimiKeyProviders` without the Kimi Code keys).
    nonisolated static func kimiOffers(accounts: [AgentAccount], platforms: [KeyPlatform]) -> [KimiOffer] {
        var offers: [KimiOffer] = []
        if !accounts.contains(where: { $0.kind == .membership }) {
            offers.append(.membership)
        }
        let takenIds = Set(accounts.map(\.provider))
        let takenBases = Set(accounts.compactMap(\.baseURL).map(normalizedBase))
        for platform in platforms
        where !takenIds.contains(platform.id) && !takenBases.contains(normalizedBase(platform.apiBase)) {
            offers.append(.key(providerId: platform.id))
        }
        return offers
    }

    nonisolated static func normalizedBase(_ url: String) -> String {
        url.trimmingCharacters(in: .whitespaces).lowercased()
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    // MARK: Kimi Code: the account a model belongs to

    /// What a send runs on when the chip moves to an account.
    enum KimiPick: Equatable {
        /// Kimi's own default model, which is this account's.
        case kimiDefault
        /// A model of this account, named on the send.
        case model(String)
        /// The account has no model kimi lists yet.
        case none
    }

    /// The model a switch to `provider` lands on: the model last used with
    /// that account while kimi still lists it, else kimi's default when it
    /// is that account's, else the account's first model in kimi's order.
    /// A remembered model that IS kimi's default is Default, so the session
    /// keeps following kimi's own setting.
    nonisolated static func kimiPick(
        forAccount provider: String, models: [ModelAccount], defaultModel: String?, remembered: String?
    ) -> KimiPick {
        let own = models.filter { $0.provider == provider }.map(\.slug)
        let defaultIsOwn = defaultModel.map { own.contains($0) } ?? false
        if let remembered, own.contains(remembered) {
            return remembered == defaultModel ? .kimiDefault : .model(remembered)
        }
        if defaultIsOwn { return .kimiDefault }
        return own.first.map(KimiPick.model) ?? .none
    }

    /// The provider a send with `pick` runs on: the picked model's, else the
    /// default model's. nil when kimi names neither.
    nonisolated static func kimiProvider(ofPick pick: String?, models: [ModelAccount],
                                         defaultModel: String?) -> String? {
        let slug = (pick?.isEmpty == false) ? pick : defaultModel
        guard let slug else { return nil }
        return models.first { $0.slug == slug }?.provider
    }

    /// Whether a model-menu row belongs to the account: a model by its
    /// provider, and the Default row when kimi's default is the account's.
    nonisolated static func kimiRowBelongs(
        value: String?, toAccount provider: String, models: [ModelAccount], defaultModel: String?
    ) -> Bool {
        let slug = value ?? defaultModel
        guard let slug else { return false }
        return models.first { $0.slug == slug }?.provider == provider
    }
}
