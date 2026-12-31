import Foundation

extension PlanAccountDetector {
    /// One account folder's sign-in, read off its files as `read(agentKey:)`
    /// reads the tool's own: Claude Code's `.claude.json` and settings inside
    /// the folder (measured: claude keeps them there when its variable names
    /// the folder), Codex's `auth.json`. The tool's own folder is read as
    /// before.
    nonisolated static func read(home: AgentHome) -> Reading {
        guard !home.isOwn, let folder = home.folder() else { return read(agentKey: home.agentKey) }
        let env = ProcessInfo.processInfo.environment
        switch home.agentKey {
        case "claude_code":
            let claudeJSON = try? Data(contentsOf: folder.appendingPathComponent(".claude.json"))
            let settings = ["settings.json", "settings.local.json"]
                .compactMap { try? Data(contentsOf: folder.appendingPathComponent($0)) }
            let verdict = claudeKind(claudeJSON: claudeJSON, settings: settings, environment: env)
            let fingerprint = claudeFingerprint(claudeJSON: claudeJSON, settings: settings, environment: env)
            return Reading(verdict: verdict, fingerprint: fingerprint)
        case "codex":
            let authJSON = try? Data(contentsOf: folder.appendingPathComponent("auth.json"))
            let verdict = codexKind(authJSON: authJSON, environment: env)
            return Reading(verdict: verdict, fingerprint: codexFingerprint(authJSON: authJSON, environment: env))
        default:
            return Reading(verdict: .unknown, fingerprint: "")
        }
    }
}

/// Claude Code's and Codex's accounts while SipAI runs: each folder SipAI
/// made beside the tool's own (`AgentHome`) and its sign-in — read off its
/// files on the five-second tick, refined by the tool's own answer — and the
/// agent's accounts as lists, chips and usage show them. The tool's own
/// folder's sign-in is the one presence already reads.
@MainActor
final class AgentHomeAccounts: ObservableObject {
    static let shared = AgentHomeAccounts()

    /// Each other folder's sign-in, by `AgentHome.id`.
    @Published private(set) var kinds: [String: PlanAccountKind] = [:]
    /// The tool's own answer for a folder, kept while its files say what
    /// they said when it answered.
    private var answers: [String: (kind: PlanAccountKind, fingerprint: String)] = [:]
    private var fingerprints: [String: String] = [:]
    /// A sign-out read off a folder's files, waiting for its second reading
    /// (`settled`): the reading's fingerprint, by `AgentHome.id`.
    private var pendingSignOut: [String: String] = [:]
    private var reading = false
    /// Called when a folder's sign-in moved: the agent's presence reads it.
    var onChange: (() -> Void)?

    private init() {}

    /// Read every other folder's files off the main actor. Cheap: two small
    /// files a folder.
    func refresh() {
        guard !reading else { return }
        let homes = AgentHomes.extra("claude_code") + AgentHomes.extra("codex")
        guard !homes.isEmpty || !kinds.isEmpty else { return }
        reading = true
        Task.detached(priority: .utility) {
            let readings = homes.map { ($0, PlanAccountDetector.read(home: $0)) }
            await MainActor.run { self.absorb(readings) }
        }
    }

    private func absorb(_ readings: [(AgentHome, PlanAccountDetector.Reading)]) {
        reading = false
        var next: [String: PlanAccountKind] = [:]
        for (home, reading) in readings {
            let id = home.id
            if let answer = answers[id], answer.fingerprint == reading.fingerprint {
                fingerprints[id] = reading.fingerprint
                pendingSignOut[id] = nil
                next[id] = answer.kind
                continue
            }
            let step = Self.settled(
                previous: kinds[id], reading: reading.verdict, fingerprint: reading.fingerprint,
                pending: pendingSignOut[id])
            pendingSignOut[id] = step.pending
            next[id] = step.kind
            // A reading held back leaves the tool's own answer, and the
            // fingerprint it was given under, where they are.
            guard step.kind == reading.verdict else { continue }
            fingerprints[id] = reading.fingerprint
            answers[id] = nil
        }
        pendingSignOut = pendingSignOut.filter { next[$0.key] != nil }
        guard next != kinds else { return }
        kinds = next
        onChange?()
    }

    /// A folder's sign-in after a fresh read of its files, held to the two
    /// rules the tool's own folder is read by. A read that could not tell
    /// (`.unknown`: a state file caught mid-write) keeps the last answer,
    /// and a sign-out is taken on the SECOND consecutive reading, never the
    /// first: a tool rewriting its login file can be caught between the
    /// truncate and the write, and one such reading would take the account
    /// off the chip and its usage card for a tick — and unlist an agent
    /// signed in nowhere else, closing its open page mid-turn. `pending` is
    /// the fingerprint of a sign-out reading waiting for its second; the
    /// same reading confirms it, any other replaces it. A real sign-out
    /// costs one tick.
    nonisolated static func settled(
        previous: PlanAccountKind?, reading: PlanAccountKind, fingerprint: String, pending: String?
    ) -> (kind: PlanAccountKind, pending: String?) {
        guard let previous, previous.isSignedIn else { return (reading, nil) }
        if reading == .unknown { return (previous, nil) }
        if reading == .signedOut, pending != fingerprint { return (previous, fingerprint) }
        return (reading, nil)
    }

    /// What the tool answered for one folder (`AgentHomeProbe`). Its e-mail
    /// and organization label the account (memory only); for a folder SipAI
    /// made, the answer is its sign-in until its files move.
    func note(kind: PlanAccountKind, email: String?, organization: String?, for home: AgentHome) {
        let id = AgentAccount.id(agentKey: home.agentKey, provider: "", home: home.index)
        let signedIn = kind.isSignedIn
        AgentAccountEmails.shared.note(email: signedIn ? email : nil, for: id)
        AgentAccountEmails.shared.note(organization: signedIn ? organization : nil, for: id)
        guard !home.isOwn, kind != .unknown else { return }
        answers[home.id] = (kind, fingerprints[home.id] ?? "")
        pendingSignOut[home.id] = nil
        guard kinds[home.id] != kind else { return }
        kinds[home.id] = kind
        onChange?()
    }

    /// The tool's own folder's sign-in, as presence reads it — the Guide's
    /// answer first where it has one, installed at launch (`SipAIApp`): a
    /// closure, so a harness compiling this file needs no Guide.
    var ownKind: (String) -> PlanAccountKind = { UsageMonitor.shared.accounts[$0] ?? .unknown }

    /// A folder's sign-in: the tool's own folder's is presence's verdict.
    func kind(of home: AgentHome) -> PlanAccountKind {
        home.isOwn ? ownKind(home.agentKey) : (kinds[home.id] ?? .unknown)
    }

    /// The agent's accounts: the tool's own folder — while it is signed
    /// in, or beside folders SipAI made, where it can be signed in again —
    /// then each folder SipAI made, signed in or not.
    func accounts(_ agentKey: String) -> [AgentAccount] {
        guard AgentHome.takesFolders(agentKey: agentKey) else { return [] }
        var list: [AgentAccount] = []
        let others = !AgentHomes.extra(agentKey).isEmpty
        for home in AgentHomes.all(agentKey) {
            let kind = kind(of: home)
            if home.isOwn && !kind.isSignedIn && !others { continue }
            let account = AgentAccount(
                agentKey: agentKey, provider: "", kind: kind == .apiKey ? .apiKey : .membership, baseURL: nil,
                home: home.index, signedIn: kind.isSignedIn)
            list.append(account)
        }
        return list
    }

    /// The accounts a send can run on.
    func signedIn(_ agentKey: String) -> [AgentAccount] {
        accounts(agentKey).filter(\.signedIn)
    }

    /// Presence reads the tool's own folder's sign-in; an agent signed out
    /// there and signed in in another folder is still signed in.
    nonisolated static func presenceVerdict(own: PlanAccountKind?, others: [PlanAccountKind]) -> PlanAccountKind? {
        if let own, own.isSignedIn { return own }
        return others.first(where: \.isSignedIn) ?? own
    }

    func otherKinds(_ agentKey: String) -> [PlanAccountKind] {
        AgentHomes.extra(agentKey).map { kinds[$0.id] ?? .unknown }
    }
}
