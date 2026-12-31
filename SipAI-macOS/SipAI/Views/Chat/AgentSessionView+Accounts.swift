import SwiftUI

extension AgentSessionView {
    /// The account this page runs on (`AgentHome.index`): an existing
    /// session's — the folder its transcript lies in, which it keeps — or
    /// the one a new session starts on. A new session whose first message
    /// has gone is on its runner's account, fixed when the runner was made:
    /// asked again, the rule could name another (an account signed out
    /// since) while the turn runs where it started.
    var pageHomeIndex: Int {
        switch mode {
        case .draft(let draft):
            return agents.cachedRunner(forDraft: draft)?.home.index ?? agents.draftHomeIndex(draft)
        case .existing(_, let fileURL, _, _):
            return currentRunner?.home.index
                ?? AgentHome.index(ofPath: fileURL.path, agentKey: sessionAgentKey)
        case .empty:
            return 1
        }
    }
}
