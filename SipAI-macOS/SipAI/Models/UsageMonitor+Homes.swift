import Foundation

extension PlanUsageCard: Identifiable {
    /// The agent, and the account folder for another account's card.
    var id: String { home > 1 ? "\(agentKey)@\(home)" : agentKey }
}

extension UsageMonitor {
    /// The plan accounts in folders SipAI made beside Claude Code's and
    /// Codex's own (`AgentHome`), each read with its folder's variable — the
    /// same token-free reads as the tool's own account's. True when an
    /// account was read: a pass that asked nobody is not a reading.
    func probeHomes(scratch: URL) async -> Bool {
        var read = false
        for agent in installed where isShown(agent.key) && AgentHome.takesFolders(agentKey: agent.key) {
            guard let binary = AgentManager.binaryPath(for: agent.key) else { continue }
            for home in AgentHomes.extra(agent.key) where AgentHomeAccounts.shared.kind(of: home).isPlan {
                homeFigures[home.id] = await Self.homeCard(
                    agent: agent, home: home, binary: binary, scratch: scratch, previous: homeFigures[home.id])
                read = true
            }
        }
        let live = Set(installed.flatMap { AgentHomes.extra($0.key).map(\.id) })
        homeFigures = homeFigures.filter { live.contains($0.key) }
        return read
    }

    nonisolated private static func homeCard(
        agent: AgentInfo, home: AgentHome, binary: String, scratch: URL, previous: PlanUsageCard?
    ) async -> PlanUsageCard {
        var card = PlanUsageCard(agentKey: agent.key, defaultName: agent.name)
        card.home = home.index
        switch agent.key {
        case "claude_code":
            let outcome = await ClaudeUsageProbe.run(
                binary: binary, scratchDirectory: scratch, home: home.environment())
            if let text = outcome.text {
                let report = ClaudeUsageText.parse(text)
                card.rows = ClaudeUsageText.merging(report.rows, report: outcome.report)
                card.contributing = ClaudeUsageText.contributing(in: text)
                if card.rows.isEmpty, report.kind != .apiKey { card.rawText = text }
                // The credits line rides the account's own state file.
                if let file = home.claudeStateFile(),
                   let credits = (try? Data(contentsOf: file)).flatMap(ClaudeUsageCache.read)?.credits {
                    card.notes = [credits]
                }
            } else {
                card.failure = outcome.errorText
            }
        case "codex":
            let outcome = await CodexUsageProbe.run(binary: binary, home: home.environment())
            let report = CodexUsageAnswer.parse(account: outcome.account, rateLimits: outcome.rateLimits)
            card.rows = report.rows
            card.notes = report.notes
            card.codex = report.detail
            if let failure = report.failure {
                card.failure = failure
            } else if !report.answered {
                card.failure = await MainActor.run { didNotAnswer }
            }
        default:
            break
        }
        // A failed read keeps the figures it had, dimmed under its words.
        if card.failure != nil, let previous, previous.hasFigures {
            let failure = card.failure
            card = previous
            card.failure = failure
            card.stale = true
            return card
        }
        card.updatedAt = Date()
        return card
    }

    /// Another account's cards, after the tool's own: each folder SipAI made
    /// that is signed in to a plan.
    func homeCards(for agent: AgentInfo) -> [PlanUsageCard] {
        guard AgentHome.takesFolders(agentKey: agent.key) else { return [] }
        return AgentHomes.extra(agent.key).compactMap { home in
            let kind = AgentHomeAccounts.shared.kind(of: home)
            guard kind.isPlan else { return nil }
            var card = homeFigures[home.id] ?? PlanUsageCard(agentKey: agent.key, defaultName: agent.name)
            card.home = home.index
            card.planName = kind.planName
            return card
        }
    }
}
