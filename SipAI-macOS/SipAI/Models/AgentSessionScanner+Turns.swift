import Foundation

extension AgentSessionScanner {
    // MARK: - The transcript walked back from its end

    /// Hands a claude transcript's conversation lines to `visit`, newest
    /// first, until `visit` answers false, the file's first line has been
    /// handed over, or `ceiling` bytes of the file have been read. Blank
    /// lines and claude's request records (`isRequestRecord`) are passed
    /// over unseen. Answers whether the walk reached the file's start; nil
    /// when the file cannot be opened.
    ///
    /// A line is a slice of the walk's own buffer, valid during the call
    /// alone: a caller that keeps one copies it. The newest line may be a
    /// live writer's half line; it fails JSON parsing, as with
    /// `boundedTail`.
    static func walkConversationBackwards(of url: URL, ceiling: UInt64,
                                          _ visit: (Data) -> Bool) -> Bool? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let chunkSize: UInt64 = 1 << 20
        var position = size
        var readBytes: UInt64 = 0
        // The bytes of the oldest line seen so far, whose start lies
        // before `position` (not read yet).
        var pending = Data()

        func give(_ line: Data) -> Bool {
            line.isEmpty || isRequestRecord(line) || visit(line)
        }

        var stopped = false
        while position > 0, !stopped, readBytes < ceiling {
            let count = min(chunkSize, position)
            position -= count
            try? handle.seek(toOffset: position)
            guard var chunk = try? handle.read(upToCount: Int(count)) else { return nil }
            readBytes += UInt64(chunk.count)
            chunk.append(pending)
            // Whole lines newest first; the piece before the first
            // newline starts further back and waits for the next chunk.
            // The newline search is Foundation's own: a collection walk
            // over `Data` goes through its representation per byte, and
            // in a build without optimisation that costs the sidebar's
            // whole-store scan many times its length.
            var end = chunk.endIndex
            while let found = chunk.range(of: newlineByte, options: .backwards,
                                          in: chunk.startIndex..<end) {
                let newline = found.lowerBound
                if !give(chunk[(newline + 1)..<end]) { stopped = true; break }
                end = newline
            }
            pending = chunk[chunk.startIndex..<end].withUnsafeBytes { Data($0) }
        }
        guard !stopped, position == 0 else { return false }
        // The file's first line, with no newline above it.
        _ = give(pending)
        return true
    }

    private static let newlineByte = Data([0x0A])

    // MARK: - The newest turn

    /// How much of a file a turn reader reads before it takes the file to
    /// hold no turn in reach. A turn's opening message can sit megabytes
    /// of tool output behind its end, so the reach is bounded by bytes
    /// read and never by a window of conversation: a window gives up on
    /// exactly the long turns, and the composer's clock then disappears
    /// from them.
    private static let turnWalkCeiling: UInt64 = 128 << 20

    /// Seconds the NEWEST finished turn in this transcript took — the
    /// cold seed for the composer's turn clock, so a session this app
    /// has not run still shows its last turn's time. 0 when no finished
    /// turn is in reach.
    ///
    /// Walks backwards to the newest turn END and answers from whatever
    /// kind it turns out to be. Both kinds are needed:
    ///
    /// * `{"type":"system","subtype":"turn_duration","durationMs":…}` —
    ///   claude's own number, used verbatim. Only a minority of
    ///   transcripts carry one, so it cannot be the sole source; a
    ///   `turn_duration`-only seed leaves most of the store blank.
    /// * otherwise the assistant record whose `stop_reason` terminates
    ///   the turn, timed back to the user's message that opened it
    ///   (`isTurnStartUser`), however far back that sits. The walk takes
    ///   the newest turn end of EITHER kind rather than preferring the
    ///   recorded one: a turn can end after the newest recorded
    ///   `turn_duration`, and the derived value is then the more current
    ///   answer.
    ///
    /// A background task's report is part of the turn that started the
    /// task: claude answers, the task finishes, and claude opens a turn of
    /// its own on the task's notice to report it, while the live clock
    /// goes on counting from the user's message. The notice is no opener,
    /// so the answer here is the live clock's.
    ///
    /// `away_summary` / `stop_hook_summary` are deliberately NOT turn
    /// ends here even though `AgentSessionTailer` treats them as
    /// liveness signals: they are written when the user walks away,
    /// minutes after the turn, and timing to them would inflate every
    /// derived value by exactly that idle gap.
    ///
    /// There is no `type: "result"` branch: stream-json emits those,
    /// the transcript does not.
    ///
    /// Reads files. Call it off the main thread (see
    /// `AgentSessionView.startHistoryLoad`).
    static func lastTurnDurationSeconds(of url: URL) -> Double {
        var seconds: Double = 0
        // The newest turn end, once the walk has met it.
        var end: Date?
        // On the way back from that end to the message that opened it,
        // every wait on the user that the transcript can show is left
        // out: the composer's clock held still through it while the turn
        // ran. A question and a plan handed over for approval are calls
        // that do nothing BUT wait for the user, so the whole gap between
        // the call's tool_use record and the record carrying its result
        // is the wait. Walking backwards, the result is met first.
        //
        // A permission card's wait is not recoverable this way: the gap
        // around an ordinary tool call is the wait plus the tool's own
        // run, and nothing in the transcript says where one ends.
        var answeredAt: [String: Date] = [:]
        var waits: [(from: Date, to: Date)] = []

        _ = walkConversationBackwards(of: url, ceiling: turnWalkCeiling) { line in
            guard let endedAt = end else {
                // Cheap pre-filter; correctness comes from the parse.
                guard turnEndMarkers.contains(where: { line.range(of: $0) != nil }),
                      let obj = record(line),
                      (obj["isSidechain"] as? Bool) != true else { return true }
                let type = obj["type"] as? String
                if type == "system", obj["subtype"] as? String == "turn_duration" {
                    let ms = obj["durationMs"]
                    let value = (ms as? Int) ?? Int((ms as? Double) ?? 0)
                    if value > 0 {
                        seconds = Double(value) / 1000.0
                        return false
                    }
                }
                if type == "assistant",
                   let msg = obj["message"] as? [String: Any],
                   let stop = msg["stop_reason"] as? String,
                   AgentSessionTailer.terminatingStopReasons.contains(stop),
                   let ts = isoDate(obj["timestamp"]) {
                    end = ts
                }
                return true
            }
            // Back to the message that opened it. A `tool_result`
            // round-trip is also `type: user` and must not count as the
            // turn's start — that is claude answering itself mid-turn.
            let mayBeUser = line.range(of: userMarker) != nil
            let mayAsk = userWaitToolMarkers.contains { line.range(of: $0) != nil }
            guard mayBeUser || mayAsk, let obj = record(line) else { return true }
            let type = obj["type"] as? String
            if type == "user" {
                if isTurnStartUser(obj), let start = isoDate(obj["timestamp"]) {
                    seconds = max(0, endedAt.timeIntervalSince(start) - unionLength(of: waits))
                    return false
                }
                if let at = isoDate(obj["timestamp"]) {
                    for id in toolResultIds(in: obj) { answeredAt[id] = at }
                }
            } else if type == "assistant", mayAsk, let asked = isoDate(obj["timestamp"]) {
                for id in userWaitToolUseIds(in: obj) {
                    if let at = answeredAt[id], at > asked {
                        waits.append((asked, at))
                    }
                }
            }
            return true
        }
        return seconds
    }

    /// The calls whose whole life is a wait on the user: claude's
    /// question tool, and the call that hands a plan over for approval.
    private static let userWaitTools: Set<String> = ["AskUserQuestion", "ExitPlanMode"]

    /// The bytes a line naming one of `userWaitTools` holds, for the walk's
    /// pre-filter.
    private static let userWaitToolMarkers = userWaitTools.map { Data("\"\($0)\"".utf8) }
    private static let userMarker = Data(#""user""#.utf8)
    private static let turnEndMarkers = [Data("turn_duration".utf8), Data("stop_reason".utf8)]

    private static func record(_ line: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: line)) as? [String: Any]
    }

    /// How long the given waits cover between them. Two that overlap are
    /// one stretch of waiting, not two — the live clock stops once while
    /// any card is up.
    private static func unionLength(of waits: [(from: Date, to: Date)]) -> TimeInterval {
        var total: TimeInterval = 0
        var covered: Date? = nil
        for wait in waits.sorted(by: { $0.from < $1.from }) {
            let from = max(wait.from, covered ?? wait.from)
            if wait.to > from {
                total += wait.to.timeIntervalSince(from)
                covered = wait.to
            }
        }
        return total
    }

    /// The tool calls a user record answers — its `tool_result` blocks.
    private static func toolResultIds(in obj: [String: Any]) -> [String] {
        guard let message = obj["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { block in
            block["type"] as? String == "tool_result" ? block["tool_use_id"] as? String : nil
        }
    }

    /// The calls in an assistant record that only wait on the user
    /// (`userWaitTools`).
    private static func userWaitToolUseIds(in obj: [String: Any]) -> [String] {
        guard let message = obj["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { block in
            guard block["type"] as? String == "tool_use",
                  let name = block["name"] as? String,
                  userWaitTools.contains(name) else { return nil }
            return block["id"] as? String
        }
    }

    /// A message the user sent: not a subagent record, not a `tool_result`
    /// round-trip, and not a record claude writes as the user itself — a
    /// meta record, a compaction summary, a finished background task's
    /// notice, the interrupt marker. The one rule both turn readers ask.
    private static func isTurnStartUser(_ obj: [String: Any]) -> Bool {
        guard obj["type"] as? String == "user",
              (obj["isSidechain"] as? Bool) != true,
              (obj["isMeta"] as? Bool) != true,
              // A compaction summary is written as a user record in the
              // middle of a turn. Counted as a turn start it re-times
              // the sidebar row (`activityAt`) and the composer's clock
              // for an external turn to the moment the agent summarised
              // itself.
              (obj["isCompactSummary"] as? Bool) != true else { return false }
        let content = (obj["message"] as? [String: Any])?["content"]
        if let blocks = content as? [[String: Any]],
           blocks.contains(where: { $0["type"] as? String == "tool_result" }) {
            return false
        }
        // A finished background task's notice opens a turn of claude's own
        // to report the task, which the live clock counts as part of the
        // turn that started it. Taken for an opener, a reopened session
        // times the last report alone, and the clock of a turn run
        // elsewhere restarts at it.
        let rawText = extractText(fromContent: content ?? "")
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        return !isHarnessNotice(rawText) && !trimmed.hasPrefix("[Request interrupted")
    }

    /// Timestamp of the newest turn-START user record — when the turn
    /// currently in flight began, read from the writer's OWN record
    /// stamps. Powers the composer's turn clock for turns some other
    /// process is running (an orphaned `claude -p` after an app
    /// relaunch, another SipAI instance): this app has no local clock
    /// for those, but the transcript does, so the chip can tick
    /// truthfully instead of sitting dead. Also the sidebar's time for
    /// the session (`AgentSession.lastUserMessageAt`). The walk goes as
    /// far back as the message sits, which on a tool-heavy turn is a
    /// whole turn's records back from EOF.
    ///
    /// Reads files; call off the main thread.
    static func lastTurnStartDate(of url: URL) -> Date? {
        var found: Date?
        _ = walkConversationBackwards(of: url, ceiling: turnWalkCeiling) { line in
            // Cheap pre-filter; correctness comes from the parse.
            guard line.range(of: userMarker) != nil, let obj = record(line),
                  isTurnStartUser(obj) else { return true }
            // Wrapper-only records (system-reminder injections) are claude
            // bookkeeping, not the user opening a turn — same rule as the
            // tailer's liveness check. A message of attached files alone
            // is the user's, words or not.
            let msg = obj["message"] as? [String: Any] ?? [:]
            let rawText = extractText(fromContent: msg["content"] ?? "")
            guard !cleanSessionMetaText(rawText).isEmpty
                    || !AttachmentInline.names(in: rawText).isEmpty else { return true }
            found = isoDate(obj["timestamp"])
            return false
        }
        return found
    }

    // MARK: - Claude's notices: a model switched, a line of its own

    /// The words claude's own terminal draws for one of its notices: the
    /// model switched after its safeguards refused a message
    /// (`model_refusal_fallback`), switched for one turn (`model_fallback`,
    /// `model_consent_fallback`), and its `informational` lines ("…'s
    /// safeguards stopped the response above · continuing once with that
    /// noted", "Raised this conversation's auto-compact window …"). The same
    /// record on claude's stdout and in its transcript, so the live feed, a
    /// turn watched in another process and a reopen each draw one notice.
    static func claudeNotice(ofRecord obj: [String: Any]) -> String? {
        guard (obj["type"] as? String) == "system",
              let subtype = obj["subtype"] as? String, claudeNoticeSubtypes.contains(subtype),
              (obj["isMeta"] as? Bool) != true,
              let content = obj["content"] as? String
        else { return nil }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    static let claudeNoticeSubtypes: Set<String> = [
        "informational", "model_refusal_fallback", "model_fallback", "model_consent_fallback",
    ]

    /// The messages a `model_refusal_fallback` takes back — the refused
    /// partial reply as it was streamed, and its tool results — as claude's
    /// stdout spells them (`retracted_message_uuids`) and as its transcript
    /// does (`retractedMessageUuids`).
    static func claudeRetractedMessages(ofRecord obj: [String: Any]) -> [String] {
        guard (obj["subtype"] as? String) == "model_refusal_fallback" else { return [] }
        let list = obj["retracted_message_uuids"] ?? obj["retractedMessageUuids"]
        return ((list as? [Any]) ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
    }

    /// Claude names each block of a message by the message's uuid cut to its
    /// first 24 characters and the block's index, and takes a message back
    /// by that prefix: a row is matched the same way.
    static func claudeRecordPrefix(_ uuid: String) -> String {
        String(uuid.prefix(24))
    }
}
