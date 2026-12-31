import Foundation

extension AgentGuideActions {
    /// Sign ONE account out the tool's own way, leaving the others signed
    /// in. Kimi Code: a key through kimi's own `provider remove` (the model
    /// aliases that name it go with it, and so does `default_model` when it
    /// was one of them — measured), the membership through kimi's own
    /// server's logout.
    func signOut(account: AgentAccount) {
        let key = account.agentKey
        guard progress[key] == nil else { return }
        failures[key] = nil
        Task { await self.performSignOut(account: account) }
    }

    private func performSignOut(account: AgentAccount) async {
        let key = account.agentKey
        if AgentHome.takesFolders(agentKey: key) {
            await performSignOut(home: AgentHome(agentKey: key, index: account.home))
            return
        }
        guard key == "kimi", let binary = AgentManager.binaryPath(for: key) else { return }
        progress[key] = Progress(phase: .signingOut)
        defer { progress[key] = nil }
        switch account.kind {
        case .apiKey:
            let remove = ["provider", "remove", account.provider]
            let result = await AgentCLIProbe.run(
                binary: binary, arguments: remove, ceiling: 60, outputCap: 16 * 1024, onSpawn: { _ in })
            if result.exitCode != 0 { failures[key] = result.output }
        case .membership:
            let scratch = await Task.detached(priority: .utility) { PlanUsageScratch.directory }.value
            switch await KimiWebServerCall.Session.start(binary: binary, scratchDirectory: scratch) {
            case .failed(let why):
                failures[key] = why
            case .started(let session):
                _ = await session.request(method: "POST", path: "/api/v1/oauth/logout", body: [:])
                await session.shutdown()
            }
            AgentAccountEmails.shared.note(email: nil, for: account.id)
        }
        await probeAfterAction(agentKey: key, binary: binary)
        KimiCatalog.shared.ensureLoaded()
    }
}

extension AgentGuideActions {
    /// Ask the tool who each of its folders is signed in as (`AgentHomeProbe`):
    /// the tool's own, for what it calls the account, and every folder SipAI
    /// made, for its sign-in too. Claude Code and Codex only.
    func probeHomes(agentKey key: String) async {
        guard AgentHome.takesFolders(agentKey: key), let binary = AgentManager.binaryPath(for: key) else { return }
        let scratch = await Task.detached(priority: .utility) { PlanUsageScratch.directory }.value
        for home in AgentHomes.all(key) {
            let answer = await AgentHomeProbe.answer(home: home, binary: binary, scratchDirectory: scratch)
            AgentHomeAccounts.shared.note(answer, for: home)
        }
    }
}

extension AgentGuideActions {
    /// The variable naming the folder a sign-in under way signs in to;
    /// nothing for the tool's own.
    func actionEnvironment(_ key: String) -> [String: String] {
        guard let index = actionHome[key] else { return [:] }
        return AgentHome(agentKey: key, index: index).environment()
    }

    /// Make the folder another account signs in to, readable by the user
    /// alone (it will hold the tool's login). False, with the reason on the
    /// row, when it cannot be made.
    func prepareActionHome(agentKey key: String) -> Bool {
        guard let index = actionHome[key], let folder = AgentHome(agentKey: key, index: index).folder()
        else { return true }
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            if config?.agentAccountHomes(for: key).contains(index) == false {
                config?.setAgentAccountHome(index, unfinished: true, for: key)
            }
            return true
        } catch {
            actionHome[key] = nil
            failures[key] = error.localizedDescription
            return false
        }
    }

    /// After a sign-in to another account's folder: the tool asked who the
    /// folder is signed in as, and the folder recorded as the agent's account
    /// once it is.
    func recordActionHome(agentKey key: String, binary: String) async {
        guard let index = actionHome[key] else { return }
        let home = AgentHome(agentKey: key, index: index)
        let scratch = await Task.detached(priority: .utility) { PlanUsageScratch.directory }.value
        let answer = await AgentHomeProbe.answer(home: home, binary: binary, scratchDirectory: scratch)
        if answer.kind.isSignedIn {
            config?.addAgentAccountHome(index, for: key)
            config?.setAgentAccountHome(index, unfinished: false, for: key)
        }
        AgentHomeAccounts.shared.note(answer, for: home)
        AgentHomeAccounts.shared.refresh()
        // Its sessions join the agent's section.
        if answer.kind.isSignedIn { agents?.reloadSessions() }
    }
}

extension AgentGuideActions {
    /// One Claude Code or Codex account signs out the tool's own way, in its
    /// folder: `claude auth logout`, codex's `account/logout`. The folder and
    /// its sessions stay; a folder SipAI made stays listed, Not signed in,
    /// until it is removed.
    fileprivate func performSignOut(home: AgentHome) async {
        let key = home.agentKey
        guard let binary = AgentManager.binaryPath(for: key) else { return }
        progress[key] = Progress(phase: .signingOut)
        defer { progress[key] = nil }
        switch key {
        case "claude_code":
            let result = await AgentCLIProbe.run(
                binary: binary, arguments: ["auth", "logout"], ceiling: 30, outputCap: 16 * 1024,
                extraEnvironment: home.environment(), onSpawn: { _ in })
            if result.exitCode != 0 { failures[key] = result.output }
        case "codex":
            guard let session = await CodexAppServerSession.start(binary: binary, home: home.environment()) else {
                failures[key] = Self.noAppServer
                return
            }
            let answer = await session.request(method: "account/logout", params: [:])
            if answer?["result"] == nil { failures[key] = Self.refusal(answer) }
            await session.close()
        default:
            return
        }
        if home.isOwn {
            await probeAfterAction(agentKey: key, binary: binary)
        } else {
            let scratch = await Task.detached(priority: .utility) { PlanUsageScratch.directory }.value
            let answer = await AgentHomeProbe.answer(home: home, binary: binary, scratchDirectory: scratch)
            AgentHomeAccounts.shared.note(answer, for: home)
        }
    }

    /// Forget another account's folder in SipAI: its sessions leave the
    /// sidebar, the account its menus. The folder, its sign-in and its
    /// sessions stay on disk, the tool's to keep — and it stays a folder
    /// SipAI made, which the next Sign in one more account takes again:
    /// given a new folder instead, the account could never be added back,
    /// and a task that names this one could never run again.
    func removeAccount(_ account: AgentAccount) {
        guard account.home >= 2 else { return }
        config?.removeAgentAccountHome(account.home, for: account.agentKey)
        config?.setAgentAccountHome(account.home, unfinished: true, for: account.agentKey)
        config?.setAgentAccountName(nil, for: account.id)
        AgentAccountEmails.shared.note(email: nil, for: account.id)
        AgentAccountEmails.shared.note(organization: nil, for: account.id)
        AgentHomeAccounts.shared.refresh()
        agents?.reloadSessions()
    }
}
