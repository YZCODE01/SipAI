// AntigravitySessionFork.swift
// Branching an Antigravity CLI (`agy`) conversation: Create Branch, and an
// earlier message edited into a branch.
//
// agy makes the branch itself, over its own front end. `session/fork` naming a
// step of the conversation — `_meta.jetbrains.air.fork.messageId`, the
// "step-<index>" agy attaches to its reply chunks — makes a new conversation
// holding everything up to the end of the turn that step is in, ready for a
// message and resumable by its id in a later `agy acp` like any other. The
// turn the edited message opened is the one cut away, so the step named is
// the one just before that message — which agy refuses, in words, when that
// step is itself a message of the user's with no answer under it. Only the
// nested spelling of the key is read: the dotted "jetbrains.air.fork" key is
// ignored and the WHOLE conversation is forked without a word, which is why it
// is never sent. A step agy does not have is refused (-32602).
//
// agy copies the inherited steps into the branch's own store, but its
// transcript — what SipAI reads — keeps only the steps run in the branch,
// numbered on from its parent's. So the reader splices the parent's earlier
// steps in above the branch's own (`inheritance`, `AntigravityInherited`),
// following SipAI's own record of where a branch came from
// (`agent_session_branches`): agy's listing names no parent.

import Foundation

enum AntigravitySessionFork {
    /// The oldest agy measured to fork at a step.
    static let floor = "1.5.30"

    /// Whether the installed agy can make a branch. A version not read yet
    /// answers no.
    static func offered(agyVersion: String?) -> Bool {
        ChatOnlyAvailability.versionAtLeast(agyVersion, floor)
    }

    /// The pencil's gate beside the writer's (`AgentSessionFork.hasWriter`):
    /// for the Antigravity CLI, a version that can fork; any other agent is
    /// not this rule's to judge.
    static func versionAllows(agentKey: String, agyVersion: String?) -> Bool {
        agentKey != "agy" || offered(agyVersion: agyVersion)
    }

    /// The step a branch cut before the user's message at `userStep` is
    /// forked at: the one just before it, the end of the turn above — or nil
    /// when no message of the user's lies above it, and the edit simply
    /// starts a new conversation (`ForkError.nothingToBranch`).
    static func forkStep(beforeUserStep userStep: Int, userSteps: [Int]) -> Int? {
        guard userStep > 0, userSteps.contains(where: { $0 < userStep }) else { return nil }
        return userStep - 1
    }

    /// agy's `_meta` naming the step to fork at, in the spelling it reads.
    static func forkMeta(step: Int) -> [String: Any] {
        ["jetbrains": ["air": ["fork": ["messageId": "step-\(step)"]]]]
    }

    /// The steps of the user's messages in a conversation's rows, as their
    /// handles name them.
    static func userSteps(in items: [AgentSessionHistoryItem]) -> [Int] {
        items.compactMap { item in
            guard !item.isSystemNotice, case .userText = item.kind else { return nil }
            return item.recordUuid.flatMap { Int($0) }
        }
    }

    /// The steps of the user's messages in a whole conversation — what it
    /// inherits, then its own — read from the files with no row kept and no
    /// budget. What says whether a message has another of the user's above
    /// it: asked of a bounded read, a long conversation's earlier messages
    /// fall outside the window, the edited one reads as the first, and the
    /// edit starts a new conversation instead of a branch.
    static func userSteps(of transcript: URL, inherited: [AntigravityInherited]) -> [Int] {
        let marker = Data("USER_INPUT".utf8)
        var steps: [Int] = []
        func scan(_ file: URL, below bound: Int?) {
            var decoder = AntigravityTranscriptDecoder()
            AntigravitySessionScanner.forEachLine(of: file) { data in
                // Cheap pre-filter; what counts as a message is the reader's.
                guard data.range(of: marker) != nil else { return true }
                let rows = decoder.items(forLine: String(decoding: data, as: UTF8.self))
                for step in userSteps(in: rows) {
                    if let bound, step >= bound { return false }
                    steps.append(step)
                }
                return true
            }
        }
        for part in inherited { scan(part.transcript, below: part.belowStep) }
        scan(transcript, below: nil)
        return steps
    }

    /// Where a branch is cut for the message being edited: the message's
    /// step — the row's handle, or a live row found by its words among the
    /// conversation's rows, inherited ones included — and the steps of every
    /// message of the user's in the whole conversation (`userSteps(of:
    /// inherited:)`). Reads files: off the main actor.
    static func cutPoint(recordUuid: String?, originalText: String, attachedFiles: [String],
                         skippingNewer: Int, transcript: URL,
                         inherited: [AntigravityInherited]) throws -> (step: Int, userSteps: [Int]) {
        let handle = recordUuid ?? resolveCutPoint(
            matchingUserText: originalText, attachedFiles: attachedFiles,
            in: AntigravitySessionScanner.readHistory(of: transcript, maxTurns: .max, inherited: inherited),
            skippingNewest: skippingNewer)
        guard let handle, let step = Int(handle) else {
            throw AgentSessionFork.ForkError.cutPointNotFound
        }
        return (step, userSteps(of: transcript, inherited: inherited))
    }

    /// A live row's message among the conversation's rows: the newest of the
    /// user's that reads `text` as the reader draws it — or, for a message of
    /// attached files alone, names `files` — with `skippingNewest` identical
    /// ones passed over. Its handle (the step), or nil. The wanted words go
    /// through the reader's own cleaner first: it sweeps a bare `<…>` out of
    /// a record's words, so a live row spelling one (`Vec<String>`) matches
    /// its record only once it has been through the same.
    static func resolveCutPoint(matchingUserText text: String, attachedFiles files: [String] = [],
                                in items: [AgentSessionHistoryItem],
                                skippingNewest: Int = 0) -> String? {
        let wanted = AgentSessionScanner.cleanUserText(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty || !files.isEmpty else { return nil }
        var skip = skippingNewest
        for item in items.reversed() where !item.isSystemNotice {
            guard case .userText(let words) = item.kind, let handle = item.recordUuid
            else { continue }
            let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
            let matches = wanted.isEmpty
                ? said.isEmpty && item.attachedFiles == files : said == wanted
            guard matches else { continue }
            if skip > 0 {
                skip -= 1
                continue
            }
            return handle
        }
        return nil
    }

    /// What `sessionId` inherits, farthest ancestor first. `source` answers
    /// where a branch came from — the parent and the user's step it was cut
    /// before — and each ancestor gives its steps below the smallest cut on
    /// the way up: a branch cut inside what its parent inherited takes
    /// nothing of the parent's own. `depthCap` links at most; a loop ends it.
    static func inheritance(of sessionId: String,
                            source: (String) -> (sourceId: String, recordUuid: String)?)
    -> [AntigravityInherited] {
        var parts: [AntigravityInherited] = []
        var id = sessionId
        var bound = Int.max
        var seen: Set<String> = [sessionId]
        for _ in 0..<depthCap {
            guard let link = source(id), let cut = Int(link.recordUuid),
                  !seen.contains(link.sourceId),
                  let transcript = AntigravityStore.transcriptFile(forId: link.sourceId)
            else { break }
            bound = min(bound, cut)
            parts.insert(AntigravityInherited(transcript: transcript, belowStep: bound), at: 0)
            seen.insert(link.sourceId)
            id = link.sourceId
        }
        return parts
    }

    static let depthCap = 8

    /// The Chat only turns a branch takes from its parent: those of the steps
    /// it inherits. A turn is recorded by its message's step, and a branch's
    /// own steps are numbered on from the cut — a turn of the parent's from
    /// the cut on would lend its look to whichever turn of the branch's own
    /// lands on that number.
    static func inheritedChatOnlyTurns(_ handles: [String], cutBefore cut: String) -> [String] {
        guard let cut = Int(cut) else { return [] }
        return handles.filter { handle in Int(handle).map { $0 < cut } ?? false }
    }

    /// A scan's sessions with the branches nobody has sent into yet listed.
    /// agy writes a conversation's transcript with its first own step, so a
    /// branch just made has none; the scan reads that as an empty shell,
    /// which the sidebar leaves out — and a branch made while the user
    /// looked elsewhere, or whose first message could not go, would be gone
    /// from the list with the message waiting in it. So a conversation SipAI
    /// branched (`isBranch`, its own record of where one came from) is
    /// listed while agy still keeps it (`holdsConversation`): one deleted
    /// leaves its row in agy's index too, and stays out.
    static func listingBranches(_ sessions: [AgentSession], isBranch: (String) -> Bool,
                                holdsConversation: (String) -> Bool) -> [AgentSession] {
        var listed = sessions
        for index in listed.indices where listed[index].agentKey == "agy" && listed[index].isEmptyShell {
            let id = listed[index].id
            if isBranch(id), holdsConversation(id) { listed[index].isEmptyShell = false }
        }
        return listed
    }

    /// Ask agy to branch `sessionId` before the user's message at
    /// `userStep`: one `agy acp` in the conversation's folder
    /// (`AntigravityAccount.conversation`). The new conversation is closed
    /// again before agy exits — left open, agy rewrites its listing row as it
    /// goes. Its id; or `nothingToBranch` (no message of the user's above),
    /// `cutPointNotFound` (a step agy does not have), agy's own words
    /// (`writeFailed`), or `agentUnavailable` (no answer).
    @MainActor
    static func fork(binary: String, sessionId: String, userStep: Int, userSteps: [Int],
                     cwd: URL) async throws -> String {
        guard let step = forkStep(beforeUserStep: userStep, userSteps: userSteps) else {
            throw AgentSessionFork.ForkError.nothingToBranch
        }
        let folder = CodexConfigRead.physicalPath(cwd.path)
        let outcome = await AntigravityAccount.conversation(binary: binary, directory: cwd) {
            acp -> Result<String?, Error> in
            do {
                let id = try await acp.forkSession(sessionId, cwd: folder,
                                                   meta: forkMeta(step: step),
                                                   timeout: AntigravityAccount.ceiling)
                if let id {
                    _ = try? await acp.closeSession(id, timeout: AntigravityAccount.ceiling)
                }
                return .success(id)
            } catch {
                return .failure(error)
            }
        }
        switch outcome {
        case .success(let id?)?:
            return id
        case .failure(let error as JSONRPCLinePeer.Failure)?:
            guard case .remote(let code, let message) = error else {
                throw AgentSessionFork.ForkError.agentUnavailable
            }
            if code == -32602 { throw AgentSessionFork.ForkError.cutPointNotFound }
            throw AgentSessionFork.ForkError.writeFailed(message)
        default:
            throw AgentSessionFork.ForkError.agentUnavailable
        }
    }
}
