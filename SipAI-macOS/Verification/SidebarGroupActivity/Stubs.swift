// Stubs.swift — the two row types `AgentSessionGrouping.swift` reads,
// and the three managers `AgentSessionsSection+LiveState.swift` reads, so
// both REAL files compile outside the app target.
//
// Each stub carries only the members those files read; the row types are
// the same pair `CustomGroupPlus` stubs. If one of these has to grow a
// behaviour, the rules have picked up a dependency they should not have.
// Nothing here is part of the product: this directory sits outside SipAI/
// and the Xcode project never names it.

import Foundation

// MARK: - From AgentSession.swift

enum AgentSessionOrigin: Hashable {
    case user
    case scheduled
    case subagent
}

struct AgentSession: Identifiable, Hashable {
    let id: String
    var title: String = ""
    var lastUserMessageAt: Date? = nil
    var modifiedAt: Date = Date()
    var projectPath: URL? = nil
    var origin: AgentSessionOrigin = .user

    var activityAt: Date { lastUserMessageAt ?? modifiedAt }
}

struct ScheduledAgentTask: Identifiable, Hashable {
    let name: String
    var description: String = ""
    var workingDirectory: URL? = nil
    var sessions: [AgentSession] = []

    var id: String { name }
    var lastActive: Date? { sessions.first?.activityAt }
}

// MARK: - From MCPBridge.swift, AgentManager.swift and ScheduledTaskScheduler.swift

/// A card waiting on the user: whose it is — nil while its new session
/// has no id yet — and whether it is a question.
struct StandInCard {
    let sessionId: String?
    let isQuestion: Bool
}

final class StandInBridge {
    var pending: [StandInCard] = []
    func owningSessionId(of card: StandInCard) -> String? { card.sessionId }
}

final class StandInAgents {
    var inFlightSends: [String: String] = [:]
    var externalInFlightSessions: Set<String> = []
    var unread: Set<String> = []
    func isSessionUnread(_ id: String) -> Bool { unread.contains(id) }
    func sidebarTier(forSession id: String) -> SidebarTier {
        .of(running: inFlightSends[id] != nil || externalInFlightSessions.contains(id),
            unread: unread.contains(id))
    }
}

/// `firing` holds a task for as long as the scheduler calls it running: a
/// run's whole length, the wait on a card included.
final class StandInScheduler {
    var firing: Set<String> = []
    func isRunning(_ taskName: String) -> Bool { firing.contains(taskName) }
}

/// What the section's own tests are an extension of.
struct AgentSessionsSection {
    let agents = StandInAgents()
    let mcpBridge = StandInBridge()
    let scheduler = StandInScheduler()
}
