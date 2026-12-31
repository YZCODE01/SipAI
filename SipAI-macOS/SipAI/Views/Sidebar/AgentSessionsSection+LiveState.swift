// AgentSessionsSection+LiveState.swift
// What is true of a row right now — waiting on the user, running, or
// finished and unopened — and where that places it. Every row, header and
// group of the section asks these, so none of them can disagree with the
// rows it stands for.
//
// Read off the managers alone, never off a view: the checks in
// Verification/SidebarGroupActivity compile this file whole against
// stand-ins for them.

import Foundation

extension AgentSessionsSection {

    // MARK: - Live state

    func isRunning(_ sessionId: String) -> Bool {
        agents.inFlightSends[sessionId] != nil
            || agents.externalInFlightSessions.contains(sessionId)
    }

    /// Whether a row is running right now — a run waiting on the user
    /// included. The one test behind where a row is placed, whether its
    /// time is printed, and every activity dot in this section
    /// (`isPulsing`).
    ///
    /// A task counts while it has a run in flight AND while the
    /// scheduler is firing one: `scheduler.isRunning` covers the window
    /// a scheduled run spends as a fresh draft, with no session id until
    /// claude's first system.init lands, so a per-session check alone
    /// leaves the row inert for the first seconds of every run it fires.
    func isActive(_ item: AgentListItem) -> Bool {
        switch item {
        case .regular(let session):
            return isRunning(session.id)
        case .scheduled(let task):
            return scheduler.isRunning(task.name)
                || task.sessions.contains { isRunning($0.id) }
        }
    }

    /// Whether a row draws the PULSE: something in it is running with no
    /// card up for the user. A session with one shows the hand in the
    /// pulse's place, so every row standing for it — a task's, a FOLDED
    /// group's header, the COLLAPSED section's (`sectionLive`) — raises the
    /// hand for it (`waitingCard(in:)`) and pulses only for the others. One
    /// spelling, so a header can never say a group is idle while a row
    /// inside it pulses, or the reverse.
    ///
    /// The scheduler calls a task's run running from start to end, its
    /// wait on a card included, so what a task's runs are doing is asked
    /// of the runs. A task none of whose runs is going is having one fired:
    /// it has no session yet, and no card.
    func isPulsing(_ item: AgentListItem) -> Bool {
        guard isActive(item) else { return false }
        switch item {
        case .regular(let session):
            return waitingCard(session.id) == nil
        case .scheduled(let task):
            let going = task.sessions.filter { isRunning($0.id) }
            return going.isEmpty || going.contains { waitingCard($0.id) == nil }
        }
    }

    /// Whether a row finished a run nobody has opened since — the one
    /// test behind every STEADY dot in this section: a session row's
    /// glyph, a task row's dots, a folded group's header, the collapsed
    /// section's header. A task counts while any of its runs does. What
    /// is true NOW: it never reads the place an open row is held at
    /// (`tier`).
    func isUnread(_ item: AgentListItem) -> Bool {
        switch item {
        case .regular(let session):
            return agents.isSessionUnread(session.id)
        case .scheduled(let task):
            return task.sessions.contains { agents.isSessionUnread($0.id) }
        }
    }

    /// Where a row is PLACED — running, unread, or the rest (see
    /// `SidebarTier`), with the open row held at its best tier since it
    /// was opened. Running is what the pulse and the hand say, so a row is
    /// never placed as running without one of them — a task while the
    /// scheduler fires it included — and a row with a hand is never behind
    /// "Show all", even one whose run SipAI is not following (a turn left
    /// running by an earlier launch); otherwise a task stands with its
    /// best run.
    func tier(_ item: AgentListItem) -> SidebarTier {
        if isActive(item) || waitingCard(in: item) != nil { return .running }
        switch item {
        case .regular(let session):
            return agents.sidebarTier(forSession: session.id)
        case .scheduled(let task):
            return task.sessions
                .map { agents.sidebarTier(forSession: $0.id) }
                .min() ?? .rest
        }
    }

    /// The card of this session that waits on the user — a question
    /// before an approval — or nil: the one test behind every raised hand
    /// in this section. Matched through the bridge's ownership rule: a new
    /// session's FIRST turn asks under its draft's uuid for the whole
    /// turn, and that is exactly where an agent's clarifying questions
    /// arrive.
    func waitingCard(_ sessionId: String) -> WaitingCard? {
        mcpBridge.pending
            .filter { mcpBridge.owningSessionId(of: $0) == sessionId }
            .map { $0.isQuestion ? WaitingCard.question : .approval }
            .min()
    }

    /// The same for a row: a task's is the most pressing of its runs'.
    func waitingCard(in item: AgentListItem) -> WaitingCard? {
        switch item {
        case .regular(let session):
            return waitingCard(session.id)
        case .scheduled(let task):
            return task.sessions.compactMap { waitingCard($0.id) }.min()
        }
    }

    /// Which state bucket a row belongs in. Reads the same signals the row
    /// itself renders, so a row with a raised hand lands under "Waiting
    /// for you" and one with an activity dot under "Working".
    ///
    /// "Unread" asks the PLACED tier, so an unread session opened a moment
    /// ago stays under it until the user moves on, as it does in every
    /// other mode. The running groups ask what is true now: a group
    /// called "Working" makes a claim about the row.
    func groupState(for item: AgentListItem) -> AgentGroupState {
        switch item {
        case .regular(let session):
            if waitingCard(session.id) != nil { return .awaitingApproval }
            if agents.inFlightSends[session.id] != nil { return .working }
            if agents.externalInFlightSessions.contains(session.id) {
                return .runningElsewhere
            }
            if agents.sidebarTier(forSession: session.id) == .unread {
                return .unread
            }
            return .idle
        case .scheduled(let task):
            if waitingCard(in: item) != nil { return .awaitingApproval }
            if task.sessions.contains(where: { isRunning($0.id) }) {
                return .working
            }
            if task.sessions.contains(where: {
                agents.sidebarTier(forSession: $0.id) == .unread
            }) {
                return .unread
            }
            return .scheduled
        }
    }
}
