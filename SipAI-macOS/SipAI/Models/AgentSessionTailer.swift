// AgentSessionTailer.swift
// DispatchSource-based monitor that tails a single agent session's
// transcript — a Claude Code session JSONL, a Codex rollout, a Kimi
// Code wire file (`Format`) — and streams new records out as
// `StreamEvent`s via a MainActor callback: the turn some OTHER process
// is running on the session, drawn live, with the sidebar's dot and
// the composer's gate following it.
//
// Ownership: one tailer per live `AgentRunner`. The runner suspends
// the tailer for the duration of its own subprocess run and resumes it
// at the current EOF afterwards so records the subprocess just wrote
// aren't re-rendered.
//
// External-in-progress tracking follows one canonical rule set per
// format. Claude: the flag may flip false ONLY on a result record, an
// assistant record with a terminating stop_reason, a system record
// with a turn-end subtype, or the synthetic "[Request interrupted by
// user…]" user message — and not on any of them while a headless
// claude (`claude -p`) still says it runs the session: such a run
// writes its answer and then holds the conversation until each
// background task it started has reported. Metadata records and
// mid-turn narration carry no signal. Three fallbacks close the gaps,
// all on the 3s sweep: the ~/.claude/sessions status files force TRUE
// while a record saying a turn runs (busy, or waiting on its user) has
// a live pid; the same store saying "not running" for the session
// (plus 3s of JSONL quiet) is the canonical tie-breaker that flips
// FALSE; and a 300s staleness guard covers writers that die leaving no
// status record at all. Do NOT reintroduce text-only/tool_use
// heuristics here — they would un-gate Send mid-external-turn.
//
// Codex and Kimi Code flip on their turn markers alone (codex
// `task_started` / `task_complete` / `turn_aborted`, kimi `turn.prompt`
// / `turn.ended` / `prompt.completed`, each spelled once in its
// scanner), and the sweep asks whether the WRITER still lives
// (`ExternalWriterProbe`): codex's own thread writer lock, a kimi
// process running in the session's folder. A writer seen and then gone
// ends the turn 3s later — a process killed mid-turn writes no end
// marker; one never seen falls back to the 300s guard.
//
// The Antigravity CLI writes no record when a turn ends: a turn starts on
// its transcript (the user's message, or a background task's report, on
// which agy runs a turn of its own) and ends when agy's index says the
// conversation is no longer running, read on the sweep — never in the moment
// after the turn opened, which the index takes to say a turn has begun. The
// writer is the conversation's presence lock, which agy's terminal and a
// headless run hold — tested, never taken.

import Foundation
import Darwin

final class AgentSessionTailer: @unchecked Sendable {

    /// Which CLI wrote the tailed file: how its records decode, which of
    /// them open and close a turn, and how a live writer is told from a
    /// dead one.
    enum Format: Equatable {
        case claude
        /// `threadId` names the thread's writer lock in `sessionRoot`'s
        /// codex home (`ExternalWriterProbe.codexThreadLocked`).
        case codex(threadId: String, sessionRoot: URL)
        /// `workDir` is the session's folder as a REAL path — how kimi
        /// records it, and how a running process reports its own.
        case kimi(workDir: String)
        /// The conversation's id names its lock and its row in agy's index.
        case antigravity(conversationId: String)
    }

    // MARK: - Callbacks

    /// Called on the MainActor with all StreamEvents parsed from one
    /// read burst. The runner appends them in a single mutation —
    /// per-line delivery would schedule one MainActor task and one
    /// SwiftUI re-render per JSONL line, saturating the main thread
    /// whenever a fast external turn streams.
    private let onEvents: @MainActor ([StreamEvent]) -> Void

    /// Called on the MainActor whenever the internal `externalInProgress`
    /// flag transitions. Not fired if the new value equals the old.
    private let onExternalInProgressChange: @MainActor (Bool) -> Void

    // MARK: - Fixed config

    /// Transcript being tailed.
    let fileURL: URL
    private let openRetry: DispatchTimeInterval

    /// What wrote it — see `Format`.
    let format: Format

    /// cwd used as a fallback when a system.init event carries no `cwd`.
    private let fallbackCwd: URL

    /// How long of silence before `externalInProgress` is force-cleared
    /// even without an explicit "turn complete" assistant message.
    private static let staleAfter: TimeInterval = 300.0

    // MARK: - State (all accesses on `queue`)

    private let queue: DispatchQueue

    /// Open fd for reads. `-1` when not open.
    private var fd: Int32 = -1

    /// DispatchSource watching fd for `.extend` events.
    private var source: DispatchSourceFileSystemObject?

    /// Fallback polling source when we couldn't open the fd at start
    /// time (file doesn't exist yet).
    private var fallbackTimer: DispatchSourceTimer?

    /// Staleness sweep timer. Fires every 3s; clears
    /// `externalInProgress` after `staleAfter` of quiet.
    private var staleTimer: DispatchSourceTimer?

    /// Byte offset we've read up to in the file. Reset by `resume(atOffset:)`.
    private var offset: UInt64 = 0

    /// Partial-line buffer for NDJSON splits that straddle a read
    /// chunk. Kept as raw bytes: a read() can end mid-UTF-8-sequence,
    /// and decoding must only ever happen on complete lines.
    private var leftoverData = Data()

    /// `true` while the DispatchSource has been suspended via
    /// `suspend()`. Prevents double-suspend (which would underflow
    /// DispatchSource's suspend count and crash on later resume).
    private var isSuspended: Bool = false

    /// `true` once `stop()` has run. Guards against re-entry.
    private var isStopped: Bool = false

    /// Current externalInProgress flag. Read and written on `queue`.
    private var externalInProgress: Bool = false

    /// Last time we saw *any* activity from the tailed file.
    private var lastActivityAt: Date = .distantPast

    /// True once claude's status store has ever named this session
    /// during this tailer's life. It distinguishes "this claude writes
    /// heartbeats and its one just disappeared" (writer gone) from
    /// "nothing here writes heartbeats at all" (no signal either way) —
    /// see the `.unknown` branch of the sweep.
    private var sawStatusRecord: Bool = false

    /// Codex, kimi and agy: the stateful per-record readers the reopened
    /// transcript uses, fed the appended lines — so a turn watched live
    /// and the same turn reopened read alike, and each format is spelled
    /// once, in its scanner.
    private var rollout = CodexSessionScanner.RolloutDecoder()
    private var wire = KimiSessionScanner.WireDecoder()
    private var antigravityRecords = AntigravityTranscriptDecoder()
    /// Claude: the skill loads `readHistory` reads, held the same way.
    private var claudeSkillLoads = ClaudeSkillLoadReader()

    /// Codex and kimi: the writer of the turn now running has been seen
    /// alive. Its disappearance then ends the turn in 3s; a writer never
    /// seen (a codex that keeps no lock, a kimi run from another folder
    /// with `-w`) leaves the turn to the `staleAfter` guard instead.
    /// Cleared at every turn start — it describes one turn's writer.
    private var sawWriter: Bool = false

    /// agy: when the turn now running opened — its first record read. agy's
    /// index says a turn runs about a second after the turn has begun; until
    /// `indexSettle` has passed it may still describe the conversation as
    /// the turn found it, idle, and believed then it would end a turn that
    /// has only just started.
    private var turnOpenedAt: Date = .distantPast
    private static let indexSettle: TimeInterval = 3

    // MARK: - Init

    /// - Parameter wordlessFailure: kimi: what a turn kimi recorded as
    ///   failed without words is drawn with (`KimiSessionScanner
    ///   .WireDecoder.wordlessFailure`).
    /// - Parameter openRetry: how often a file that is not there yet is
    ///   looked for again. A draft's transcript appears within a turn; a
    ///   compressed rollout's plain file only when a codex loads the
    ///   thread, if ever, so its watcher looks at the sweep's own pace.
    init(fileURL: URL,
         fallbackCwd: URL,
         format: Format,
         wordlessFailure: String? = nil,
         openRetry: DispatchTimeInterval = .milliseconds(500),
         onEvents: @escaping @MainActor ([StreamEvent]) -> Void,
         onExternalInProgressChange: @escaping @MainActor (Bool) -> Void) {
        self.fileURL = fileURL
        self.openRetry = openRetry
        self.format = format
        self.wire = KimiSessionScanner.WireDecoder(wordlessFailure: wordlessFailure)
        self.fallbackCwd = fallbackCwd
        self.onEvents = onEvents
        self.onExternalInProgressChange = onExternalInProgressChange
        self.queue = DispatchQueue(
            label: "sipai.tailer.\(UUID().uuidString)",
            qos: .utility
        )
    }

    deinit {
        // Last-resort cleanup if the owner forgot to call stop().
        // deinit implies zero references, so no queue races are
        // possible; cancel() is thread-safe, and a suspended source
        // must be resumed before release or libdispatch traps. The
        // source's cancel handler closes the fd it captured by value.
        staleTimer?.cancel()
        fallbackTimer?.cancel()
        if let s = source {
            s.cancel()
            if isSuspended { s.resume() }
        } else if fd >= 0 {
            close(fd)
            fd = -1
        }
    }

    // MARK: - Lifecycle

    /// Open the fd, wire the DispatchSource, and start watching at
    /// `initialOffset`. Safe to call once per instance. If the file
    /// can't be opened (e.g. it doesn't exist yet), falls back to a
    /// 0.5s polling timer that retries the open.
    func start(initialOffset: UInt64) {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard self.source == nil, !self.isStopped else { return }
            self.offset = initialOffset
            self.rollout.recordedTools.joinedMidTurn = initialOffset > 0
            self.lastActivityAt = Date()
            self.openTurnCheckPending = self.format != .claude
            self.installStaleTimer()
            if !self.openAndInstallSource() {
                self.installFallbackTimer()
            }
        }
    }

    /// Codex, kimi and agy: a turn another process started BEFORE this
    /// watcher did has its start marker behind `initialOffset`, so nothing
    /// read from here on would ever say it is running. The first sweep reads
    /// the file's tail for it instead (`adoptOpenTurn`) — agy's index, which
    /// is where agy says a turn runs. Never done in
    /// `start` itself: a draft's first turn starts its watcher while OUR
    /// OWN turn is open in the file under a live writer, and only the
    /// suspend that follows — which the sweep waits out — tells the two
    /// apart. Claude's own sweep answers the same question from its
    /// heartbeat files.
    private var openTurnCheckPending = false

    /// Live if the file's newest turn is still open AND its writer is
    /// alive — an open turn with no writer is the residue of a process
    /// killed mid-turn.
    private func adoptOpenTurn() {
        let open: Bool
        switch format {
        case .claude: return
        case .codex: open = CodexSessionScanner.latestTurn(of: fileURL)?.open == true
        case .kimi: open = KimiSessionScanner.latestTurn(of: fileURL)?.open == true
        case .antigravity(let id): open = AntigravitySummaries.conversationRunning(id: id) == true
        }
        guard open, writerAlive() else { return }
        sawWriter = true
        lastActivityAt = Date()
        setExternalInProgress(true)
    }

    /// Whether the process writing a codex, kimi or agy session still
    /// lives — see `ExternalWriterProbe`. Always false for claude, whose
    /// sweep reads its heartbeat files instead.
    private func writerAlive() -> Bool {
        switch format {
        case .claude:
            return false
        case .codex(let threadId, let sessionRoot):
            return ExternalWriterProbe.codexThreadLocked(threadId: threadId,
                                                         sessionRoot: sessionRoot)
        case .kimi(let workDir):
            return ExternalWriterProbe.kimiRunning(inDirectory: workDir)
        case .antigravity(let id):
            return AntigravityStore.isOpenElsewhere(id: id)
        }
    }

    /// Pause the DispatchSource. Idempotent; safe to call multiple
    /// times. No-op while the fallback timer is active — the fallback
    /// polling respects `isSuspended` too.
    func suspend() {
        queue.async { [weak self] in
            guard let self = self, !self.isStopped else { return }
            if self.isSuspended { return }
            // Deliver anything already parsed before our own subprocess
            // starts appending — a coalesce timer firing mid-turn would
            // otherwise append these OLDER external rows after the
            // turn's newer stdout events.
            self.flushPendingEvents()
            self.isSuspended = true
            if let s = self.source { s.suspend() }
        }
    }

    /// Unpause + update byte offset. Clears the leftover buffer so a
    /// mid-line straddle from before the suspend can't corrupt the
    /// new read. Idempotent.
    func resume(atOffset newOffset: UInt64) {
        queue.async { [weak self] in
            guard let self = self, !self.isStopped else { return }
            self.offset = newOffset
            self.rollout.recordedTools.joinedMidTurn = newOffset > 0
            self.leftoverData.removeAll()
            if self.isSuspended {
                self.isSuspended = false
                if let s = self.source { s.resume() }
            }
            // If the fallback timer is running (fd never opened), try
            // opening again now — the file may have appeared.
            if self.source == nil && self.fallbackTimer != nil {
                if self.openAndInstallSource() {
                    self.fallbackTimer?.cancel()
                    self.fallbackTimer = nil
                }
            }
            // Kick a read immediately so we catch up on anything
            // written while we were suspended.
            self.handleExtend()
        }
    }

    /// Cancel the DispatchSource and close the fd. Idempotent.
    /// Captures self STRONGLY on purpose: the hot-path caller is
    /// `AgentRunner.deinit`, so a weak capture would usually find the
    /// tailer already deallocated and never cancel the kqueue-registered
    /// source — leaving the deinit fd close to race a live source
    /// (undefined behavior once the fd number is recycled). The block
    /// just extends the tailer's life until cleanup has actually run.
    func stop() {
        queue.async { self.stopFromQueue() }
    }

    // MARK: - Source installation

    /// Open the fd and install the DispatchSource. Returns `true` on
    /// success. Runs on `queue`.
    private func openAndInstallSource() -> Bool {
        let opened = open(fileURL.path, O_RDONLY | O_NONBLOCK)
        if opened < 0 {
            return false
        }
        fd = opened
        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.extend, .delete, .rename],
            queue: queue
        )
        src.setEventHandler { [weak self] in
            guard let self = self else { return }
            let mask = src.data
            if mask.contains(.delete) || mask.contains(.rename) {
                // File went away — nothing we can do. Stop cleanly.
                self.stopFromQueue()
                return
            }
            self.handleExtend()
        }
        // The handler owns closing the fd, captured by VALUE: a [weak
        // self] capture no-ops when cancellation runs during/after
        // deinit, leaving the descriptor open (and deinit closing it
        // directly would race a still-registered kqueue source).
        let ownedFd = fd
        src.setCancelHandler {
            close(ownedFd)
        }
        source = src
        if isSuspended {
            // Installed while logically suspended (the fallback open
            // raced a runner suspend): leave the source unresumed so
            // our own subprocess's records aren't double-rendered.
            // `resume(atOffset:)` activates it and kicks the catch-up
            // read — resuming here as well would over-resume the
            // source, which libdispatch traps on.
            return true
        }
        src.resume()
        // Catch up on any bytes already past `offset`.
        handleExtend()
        return true
    }

    /// Poll every `openRetry` trying to `open(2)` the file. Used only
    /// when the fd failed to open at start time. Runs on `queue`.
    private func installFallbackTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + openRetry, repeating: openRetry)
        t.setEventHandler { [weak self] in
            guard let self = self, !self.isStopped else { return }
            if self.source != nil { return }  // already installed
            if self.openAndInstallSource() {
                self.fallbackTimer?.cancel()
                self.fallbackTimer = nil
            }
        }
        fallbackTimer = t
        t.resume()
    }

    /// Periodic sweep, every 3s. Three jobs:
    /// 1. Consult claude's own `~/.claude/sessions/<pid>.json` status
    ///    records, which anchor the busy verdict: a live record saying a
    ///    turn runs (busy, or waiting on its user) forces the flag TRUE
    ///    even while the JSONL is quiet (a long tool call, a permission
    ///    prompt), and keeps refreshing the activity clock so the
    ///    staleness guard can't fire mid-turn.
    /// 2. The 3s status-file tie-breaker: records exist for the session
    ///    and none says a turn runs under a live pid — claude's own
    ///    statement that the turn is over. One 3s beat of JSONL quiet guards
    ///    against racing a late end-of-turn flush. Without this the
    ///    flag would linger TRUE for up to `staleAfter` after every
    ///    external turn (composer gated, banner stuck).
    /// 3. Clear the flag after `staleAfter` of silence when the store
    ///    says nothing about the session at all — the fallback for
    ///    writers that died without a canonical end-of-turn marker.
    private func installStaleTimer() {
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + .seconds(3),
                   repeating: .seconds(3),
                   leeway: .seconds(1))
        t.setEventHandler { [weak self] in
            guard let self = self, !self.isStopped else { return }
            // Suspended means OUR OWN runner is mid-turn on this file.
            // Its claude subprocess writes the same busy records an
            // external one would — status files prove busyness, never
            // ownership — so the sweep must stay quiet until resume. The
            // same holds for a codex lock our own `codex exec` holds and
            // a kimi process we spawned.
            if self.isSuspended { return }
            if self.format != .claude {
                self.sweepWriter()
                return
            }
            let verdict = ClaudeSessionStatusStore.verdict(sessionId: self.claudeSessionId)
            if verdict != .unknown { self.sawStatusRecord = true }
            switch verdict {
            case .busy:
                self.lastActivityAt = Date()
                self.setExternalInProgress(true)
            case .idle:
                guard self.externalInProgress,
                      Date().timeIntervalSince(self.lastActivityAt) >= 3.0
                else { return }
                self.setExternalInProgress(false)
            case .unknown:
                // Nothing in the store mentions this session. If we
                // watched a live writer here earlier, its heartbeat
                // disappearing means the process is GONE — claude
                // removes the file on exit — so the turn is over now,
                // not in five minutes. This is the stopped/crashed
                // orphan: killed mid-turn, it never writes the
                // end-of-turn record that normally clears the flag, so
                // without this the row kept its activity dot for the
                // whole staleness window after Stop.
                let quiet = Date().timeIntervalSince(self.lastActivityAt)
                let timeout = self.sawStatusRecord ? 3.0 : Self.staleAfter
                guard self.externalInProgress, quiet >= timeout else { return }
                self.setExternalInProgress(false)
            }
        }
        staleTimer = t
        t.resume()
    }

    /// The codex / kimi / agy sweep. The markers decide that a turn started
    /// or ended — agy's end is its index's, read here; this otherwise only
    /// decides what the markers cannot — that a turn whose writer DIED is
    /// over, since a killed process writes no end marker. A live writer
    /// keeps refreshing the activity clock, so a long tool call writing
    /// nothing cannot time the turn out. It never turns a flag ON from the
    /// writer alone: a codex lock is held between turns too, a kimi process
    /// sits at its prompt, and agy's terminal holds its lock while idle.
    private func sweepWriter() {
        if openTurnCheckPending {
            openTurnCheckPending = false
            adoptOpenTurn()
            return
        }
        guard externalInProgress else { return }
        // agy writes no record when a turn ends; its index says so, about a
        // second later. Only a row that reads not running ends the turn: an
        // index that cannot be read says nothing, and neither does one read
        // in the moment after the turn opened, before it has caught up.
        if case .antigravity(let id) = format,
           Date().timeIntervalSince(turnOpenedAt) >= Self.indexSettle,
           AntigravitySummaries.conversationRunning(id: id) == false {
            setExternalInProgress(false)
            return
        }
        if writerAlive() {
            sawWriter = true
            lastActivityAt = Date()
            return
        }
        let quiet = Date().timeIntervalSince(lastActivityAt)
        let timeout = sawWriter ? 3.0 : Self.staleAfter
        guard quiet >= timeout else { return }
        setExternalInProgress(false)
    }

    /// stop() variant that skips the `async` jump — safe because it's
    /// already running on `queue`.
    private func stopFromQueue() {
        if isStopped { return }
        isStopped = true
        pendingEvents.removeAll()
        pendingProgressDelivery = nil
        flushScheduled = false
        if let t = staleTimer { t.cancel(); staleTimer = nil }
        if let t = fallbackTimer { t.cancel(); fallbackTimer = nil }
        if let s = source {
            // The source's cancel handler closes the fd (captured by
            // VALUE at install time) — don't close it here or we'd
            // race the handler. DispatchSource requires a suspended
            // source to be resumed before cancel can actually fire.
            s.cancel()
            if isSuspended {
                isSuspended = false
                s.resume()
            }
            source = nil
            fd = -1  // ownership passed to the cancel handler
        } else if fd >= 0 {
            // No source was ever installed — close fd directly.
            close(fd)
            fd = -1
        }
    }

    // MARK: - Reading

    /// A catch-up read must stay BOUNDED: a resume whose offset lags
    /// far behind EOF (worst case a transient stat failure feeding
    /// offset 0 on a multi-hundred-MB transcript) would otherwise read
    /// the whole file into memory and deliver it as one giant batch.
    /// Same bounded-lossy-tail rule as every other reader here.
    private static let catchUpByteCap: UInt64 = 4 * 1024 * 1024

    /// Pull bytes from `offset` to current EOF and parse any complete
    /// lines. Runs on `queue`.
    private func handleExtend() {
        guard fd >= 0 else { return }
        // Re-derive EOF each wake-up. A file that SHRANK (rewrite /
        // compaction) would leave `offset` past EOF and silently wedge
        // the tailer for the rest of the session; a file that grew far
        // past the cap gets a lossy tail window instead of a whole-file
        // read. After either jump the first (partial) line fails JSON
        // parse and is skipped — the drop-partial-leading-line rule.
        let eof = lseek(fd, 0, SEEK_END)
        if eof >= 0 {
            let size = UInt64(eof)
            if size < offset {
                offset = size
                leftoverData.removeAll()
            } else if size - offset > Self.catchUpByteCap {
                offset = size - Self.catchUpByteCap
                leftoverData.removeAll()
            }
        }
        _ = lseek(fd, off_t(offset), SEEK_SET)
        // 64 KB: a single tool-heavy record can exceed 4 KB many times
        // over, and a small buffer turned one catch-up into dozens of
        // read() round-trips.
        let bufSize = 64 * 1024
        var buf = [UInt8](repeating: 0, count: bufSize)
        var accumulated = Data()
        while true {
            let n = buf.withUnsafeMutableBufferPointer {
                read(fd, $0.baseAddress, bufSize)
            }
            if n > 0 {
                accumulated.append(buf, count: n)
                offset += UInt64(n)
                if n < bufSize { break }
            } else if n == 0 {
                break
            } else {
                // n < 0 — EAGAIN on non-blocking fd, or a real error.
                // Either way, stop for this wake-up.
                break
            }
        }
        guard !accumulated.isEmpty else { return }
        processData(accumulated)
    }

    /// Append the fresh bytes, split on `\n` BYTES, and decode only
    /// complete lines. A read() that ends inside a multi-byte UTF-8
    /// character must not throw the batch away (a whole-chunk
    /// `String(data:)` decode returns nil there and would lose every
    /// record in the read, desyncing `leftover` by a line).
    /// Runs on `queue`.
    private func processData(_ incoming: Data) {
        leftoverData.append(incoming)
        var batch: [StreamEvent] = []
        // Cursor walk with ONE tail copy at the end — a per-line
        // `removeSubrange` at the buffer front would memmove the
        // whole remainder for every line (O(bytes × lines) on a large
        // catch-up read).
        var cursor = leftoverData.startIndex
        while let nl = leftoverData[cursor...].firstIndex(of: 0x0A) {
            let lineData = leftoverData.subdata(in: cursor..<nl)
            cursor = nl + 1
            // Claude's request records hold no event and no turn marker,
            // and are the biggest lines it writes: parsed, every API call
            // of a watched turn costs a JSON pass over its whole prompt.
            // One still says the writer is at work.
            if format == .claude, AgentSessionScanner.isRequestRecord(lineData) {
                lastActivityAt = Date()
                continue
            }
            guard let raw = String(data: lineData, encoding: .utf8)
            else { continue }  // corrupt single line — skip it alone
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            // Pre-decode once for progress tracking. The parser will
            // decode again internally — cheap enough that it's not
            // worth complicating the parser's API to share state.
            guard let data = trimmed.data(using: .utf8),
                  let obj = (try? JSONSerialization.jsonObject(with: data))
                    as? [String: Any]
            else { continue }

            lastActivityAt = Date()
            switch format {
            case .claude:
                applyProgressTransition(forRawRecord: obj)
                batch.append(contentsOf: claudeEvents(forRecord: obj, line: trimmed))
            case .codex:
                applyMarker(obj)
                // Another process's turn is never Chat only: a thought is
                // kept exactly while compact view can draw it.
                rollout.includeThinking = CompactTranscript.isOn
                batch.append(contentsOf: rollout.items(forLine: trimmed)
                    .compactMap(Self.liveEvent(for:)))
            case .kimi:
                applyMarker(obj)
                wire.includeThinking = CompactTranscript.isOn
                batch.append(contentsOf: wire.items(forLine: trimmed)
                    .compactMap(Self.liveEvent(for:)))
            case .antigravity:
                applyMarker(obj)
                antigravityRecords.includeThinking = CompactTranscript.isOn
                batch.append(contentsOf: antigravityRecords.items(forLine: trimmed)
                    .compactMap(Self.liveEvent(for:)))
            }
        }
        if cursor > leftoverData.startIndex {
            leftoverData = Data(leftoverData[cursor...])
        }
        // Coalesced MainActor delivery (see `scheduleFlush`). Liveness
        // transitions above already ran in order on `queue`.
        guard !batch.isEmpty else { return }
        pendingEvents.append(contentsOf: batch)
        scheduleFlush()
    }

    /// Minimum spacing between MainActor deliveries. A fast external
    /// writer extends the file many times per second; even with
    /// per-burst batching that meant one whole-transcript SwiftUI
    /// re-render per burst — enough to wedge the app for the length of
    /// the external turn when a big session is open. 4 Hz keeps the
    /// stream visibly live while bounding render work.
    private static let uiFlushInterval: TimeInterval = 0.25

    /// Parsed events awaiting delivery. Runs on `queue`.
    private var pendingEvents: [StreamEvent] = []
    /// Liveness state awaiting delivery (nil = no change since the
    /// last flush). Coalesced WITH the events: a catch-up burst's
    /// records legitimately alternate live/ended many times, and
    /// firing one MainActor publish per flip re-rendered the sidebar
    /// and composer dozens of times per read burst. Only the burst's
    /// FINAL state matters to the UI. Runs on `queue`.
    private var pendingProgressDelivery: Bool? = nil
    private var flushScheduled = false
    private var lastFlushAt = Date.distantPast

    /// Deliver immediately when we haven't flushed recently (a fresh
    /// turn's first records show instantly); otherwise arm one timer
    /// for the remainder of the interval. Runs on `queue`.
    private func scheduleFlush() {
        if flushScheduled { return }
        let elapsed = Date().timeIntervalSince(lastFlushAt)
        if elapsed >= Self.uiFlushInterval {
            flushPendingEvents()
            return
        }
        flushScheduled = true
        queue.asyncAfter(
            deadline: .now() + (Self.uiFlushInterval - elapsed)
        ) { [weak self] in
            guard let self = self, !self.isStopped else { return }
            self.flushScheduled = false
            self.flushPendingEvents()
        }
    }

    private func flushPendingEvents() {
        let events = pendingEvents
        let progress = pendingProgressDelivery
        guard !events.isEmpty || progress != nil else { return }
        lastFlushAt = Date()
        pendingEvents = []
        pendingProgressDelivery = nil
        let onEvents = onEvents
        let onProgress = onExternalInProgressChange
        // ONE MainActor task for both, events first: the liveness flip
        // (whose false edge triggers the view's turn-end rescan) must
        // land after the burst that ended the turn — separate
        // unstructured tasks had no ordering guarantee.
        Task { @MainActor in
            if !events.isEmpty { onEvents(events) }
            if let p = progress { onProgress(p) }
        }
    }

    /// Stop reasons that end a turn.
    static let terminatingStopReasons: Set<String> = [
        "end_turn", "max_tokens", "stop_sequence", "refusal",
    ]

    /// System-record subtypes that end a turn.
    static let turnEndSystemSubtypes: Set<String> = [
        "turn_duration", "stop_hook_summary", "away_summary",
    ]

    /// Claude: the session the tailed transcript belongs to — the file is
    /// named for it, and every heartbeat that names it carries the same id.
    private var claudeSessionId: String {
        fileURL.deletingPathExtension().lastPathComponent
    }

    /// Apply the canonical turn-liveness rules. Runs on `queue`.
    ///
    /// A record that ends a turn does not end one a headless claude still
    /// says it runs: `claude -p` writes its answer and then holds the
    /// conversation, busy, until every background task it started has
    /// reported in a turn of its own — and says idle, or exits taking its
    /// heartbeat with it, once that is over, which the sweep reads. Ended at
    /// the record, the turn would read as finished (a notice beside the
    /// logo, the steady dot) and then as running again at the next sweep,
    /// which re-stamps the row as though a message had been sent. The
    /// heartbeat has been seen, so its going ends the turn within the sweep
    /// rather than after `staleAfter`.
    private func applyProgressTransition(forRawRecord obj: [String: Any]) {
        guard let state = Self.progressState(forRawRecord: obj) else { return }
        if !state, ClaudeSessionStatusStore.headlessRunIsRunning(sessionId: claudeSessionId) {
            sawStatusRecord = true
            return
        }
        setExternalInProgress(state)
    }

    /// Codex / kimi: flip on a turn marker. A turn's start asks for its
    /// writer at once, so one that dies before the next sweep is still
    /// known to have been seen. Runs on `queue`.
    private func applyMarker(_ obj: [String: Any]) {
        guard let live = Self.turnMarker(obj, format: format) else { return }
        if live {
            sawWriter = writerAlive()
            turnOpenedAt = Date()
        }
        setExternalInProgress(live)
    }

    /// True = a turn started, false = a turn ended, nil = not a turn
    /// marker, in the scanners' own spelling (`CodexSessionScanner
    /// .turnStarted` / `turnEnded`, `KimiSessionScanner.turnPromptId` /
    /// `turnEnded` / `promptCompletedId`) — never a second one. Kimi's
    /// inner `agent.turn.started` / `agent.turn.ended` and a mid-turn
    /// `turn.steer` carry no signal: `turn.prompt` opens every turn,
    /// including the one a finished background task drives, and
    /// `turn.ended` closes it. Claude's rules are `progressState`.
    static func turnMarker(_ obj: [String: Any], format: Format) -> Bool? {
        switch format {
        case .claude:
            return nil
        case .codex:
            if CodexSessionScanner.turnStarted(obj) != nil { return true }
            if CodexSessionScanner.turnEnded(obj) != nil { return false }
            return nil
        case .kimi:
            if KimiSessionScanner.turnPromptId(obj) != nil { return true }
            if KimiSessionScanner.turnEnded(obj)
                || KimiSessionScanner.promptCompletedId(obj) != nil {
                return false
            }
            return nil
        case .antigravity:
            // Its end is in agy's index, read on the sweep.
            return AntigravityRecord.opensTurn(obj) ? true : nil
        }
    }

    /// One claude record as live events, with its skill loads read the
    /// way the reopened transcript reads them (`ClaudeSkillLoadReader`):
    /// a skill's expanded text is never a bubble, loads SipAI sent ride
    /// under the message they came with, and a skill the user typed is
    /// drawn in the words they typed. Runs on `queue`.
    private func claudeEvents(forRecord obj: [String: Any], line: String) -> [StreamEvent] {
        let type = obj["type"] as? String
        let isToolResult = obj["toolUseResult"] != nil && !(obj["toolUseResult"] is NSNull)
        guard type == "user", !isToolResult else {
            var out: [StreamEvent] = []
            if type == "assistant" || type == "system" || (type == "user" && isToolResult) {
                out = claudeSkillLoads.flush().compactMap(Self.liveEvent(for:))
            }
            return out + AgentEventParser.parse(line: line, fallbackCwd: fallbackCwd,
                                                includeUserMessages: true,
                                                includeThinking: CompactTranscript.isOn)
        }
        let rawText = AgentSessionScanner.extractText(
            fromContent: ((obj["message"] as? [String: Any]) ?? [:])["content"] ?? "")
        let isMeta = (obj["isMeta"] as? Bool) == true
        let step = claudeSkillLoads.consume(record: obj, rawText: rawText)
        var out = step.rows.compactMap(Self.liveEvent(for:))
        if step.absorbed { return out }
        for event in AgentEventParser.parse(line: line, fallbackCwd: fallbackCwd,
                                            includeUserMessages: true,
                                            includeThinking: CompactTranscript.isOn) {
            guard case .userMessage(let text) = event.kind else {
                // claude's record of a stop is nobody's message: loads
                // still waiting become their own row, as on a reopen.
                if case .interrupted = event.kind {
                    out.append(contentsOf: claudeSkillLoads.flush().compactMap(Self.liveEvent(for:)))
                }
                out.append(event); continue
            }
            // A notice, claude's record of a stop and a `!` command are
            // nobody's message for a load to ride: loads still waiting
            // become their own row, as on a reopen.
            if event.isSystemNotice || event.shellCommand
                || text.hasPrefix(AgentSessionScanner.interruptionPrefix) {
                out.append(contentsOf: claudeSkillLoads.flush().compactMap(Self.liveEvent(for:)))
                out.append(event)
                continue
            }
            guard !isMeta else { out.append(event); continue }
            var item = AgentSessionHistoryItem(kind: .userText(text))
            item.attachedFiles = event.attachedFiles
            claudeSkillLoads.attach(to: &item)
            out.append(item.loadedSkills.isEmpty
                       ? event
                       : StreamEvent(kind: event.kind, isSystemNotice: false,
                                     attachedFiles: event.attachedFiles,
                                     loadedSkills: item.loadedSkills))
        }
        return out
    }

    /// One transcript row, decoded by the reader the reopened transcript
    /// uses, as a live event — so a codex or kimi turn watched live and
    /// the same turn reopened read alike. Thoughts never reach here: the
    /// readers are built without them, and a turn another process runs
    /// is never a Chat only turn, the only kind that draws them.
    static func liveEvent(for item: AgentSessionHistoryItem) -> StreamEvent? {
        switch item.kind {
        case .userText(let text):
            return StreamEvent(kind: .userMessage(text: text),
                               isSystemNotice: item.isSystemNotice,
                               sentIntoTurn: item.sentIntoTurn,
                               belongsToAnswer: item.belongsToAnswer,
                               attachedFiles: item.attachedFiles,
                               loadedSkills: item.loadedSkills,
                               shellCommand: item.shellCommand)
        case .assistantText(let text):
            return StreamEvent(kind: .assistantText(text: text))
        case .thinking(let text):
            // Kept by a reader only where compact view draws it.
            return StreamEvent(kind: .thinking(text: text))
        case .toolUse(let id, let name, let input):
            return StreamEvent(kind: .toolUse(toolUseId: id, name: name, input: input))
        case .toolResult(let id, let content, let isError):
            return StreamEvent(kind: .toolResult(toolUseId: id, output: content,
                                                 isError: isError))
        case .interrupted(let message):
            return StreamEvent(kind: .interrupted(message: message))
        case .compaction(let pre, let post):
            return StreamEvent(kind: .compaction(preTokens: pre, postTokens: post),
                               keptUserMessages: item.keptUserMessages)
        case .error(let message):
            return StreamEvent(kind: .error(message: message))
        case .shellOutput(let output):
            return StreamEvent(kind: .shellOutput(output))
        }
    }

    /// True = turn live, false = turn ended (CANONICAL markers only),
    /// nil = no signal (metadata records, non-allowlisted system
    /// subtypes — claude writes those mid-turn, so treating them as
    /// "ended" flickers the lock banner through a live turn).
    static func progressState(forRawRecord obj: [String: Any]) -> Bool? {
        switch (obj["type"] as? String) ?? "" {
        case "result":
            return false
        case "system":
            if let sub = obj["subtype"] as? String,
               turnEndSystemSubtypes.contains(sub) {
                return false
            }
            return nil
        case "assistant":
            let msg = (obj["message"] as? [String: Any]) ?? [:]
            if let stop = msg["stop_reason"] as? String,
               terminatingStopReasons.contains(stop) {
                return false
            }
            // Null or non-terminating stop_reason: mid-turn, whether
            // the content is narration text or tool_use blocks.
            return true
        case "user":
            // A tool_result round-trip means the turn is live.
            // NSNull-safe: a JSON null must read as ABSENT, not as
            // present — see the parent_tool_use_id note in
            // AgentEventParsing.
            if obj["toolUseResult"] != nil,
               !(obj["toolUseResult"] is NSNull) { return true }
            // A compaction summary is a user-role record the agent
            // wrote mid-turn. It is not the user starting one, and
            // reading it as such flips this session to "live" whenever
            // a summary lands.
            if (obj["isCompactSummary"] as? Bool) == true { return nil }
            let msg = (obj["message"] as? [String: Any]) ?? [:]
            if let arr = msg["content"] as? [Any], !arr.isEmpty {
                let allToolResults = arr.allSatisfy { block in
                    (block as? [String: Any])?["type"] as? String == "tool_result"
                }
                if allToolResults { return true }
            }
            // META cleaner: liveness must treat a record that is ONLY
            // command/system wrappers as no-signal — the display
            // cleaner keeps command text and would read claude's own
            // bookkeeping as the user starting a turn.
            let raw = AgentSessionScanner.extractText(fromContent: msg["content"] ?? "")
            let text = AgentSessionScanner.cleanSessionMetaText(raw)
            if text.hasPrefix("[Request interrupted by user") { return false }
            // Real user text starts a turn, and so does a message of
            // attached files alone; wrapper-only records (system-reminder
            // etc., injected mid-turn) are no signal.
            return text.isEmpty && AttachmentInline.names(in: raw).isEmpty ? nil : true
        default:
            return nil
        }
    }

    /// Flip `externalInProgress` and queue the MainActor delivery.
    /// No-op if the value is unchanged. Delivery rides the coalesced
    /// event flush (see `pendingProgressDelivery`) instead of firing
    /// its own task per flip. Runs on `queue`.
    private func setExternalInProgress(_ new: Bool) {
        if externalInProgress == new { return }
        externalInProgress = new
        pendingProgressDelivery = new
        scheduleFlush()
    }
}

// MARK: - Claude status files

/// Every claude process drops a `~/.claude/sessions/<pid>.json`
/// heartbeat carrying `{sessionId, pid, entrypoint, status, waitingFor,
/// startedAt, updatedAt}`, and removes it when it exits. A record whose
/// pid is still alive and whose `status` says a turn runs is claude's own
/// statement that one is running — authoritative for busyness (never for
/// ownership) even when the session JSONL is momentarily quiet.
enum ClaudeSessionStatusStore {
    static var sessionsDir: String {
        NSString(string: "~/.claude/sessions").expandingTildeInPath
    }

    /// The tool's own heartbeat folder, then each other account's
    /// (`AgentHome`): a session's id is unique across them, so a record
    /// is found wherever its account keeps it.
    static var sessionsDirs: [String] {
        [sessionsDir] + AgentHomes.extra("claude_code").compactMap { $0.claudeHeartbeats?.path }
    }

    /// Three-way read of the status store for one session. Cheap: the
    /// directory holds one small JSON per claude process.
    enum Verdict {
        /// A record saying a turn runs (busy, or waiting on its user)
        /// under a live pid.
        case busy
        /// Records mention the session but none says a turn runs under a
        /// live pid — claude's own statement that the turn is over (or
        /// that the writing process died).
        case idle
        /// Nothing in the store mentions the session — no signal
        /// either way (old claude, cleaned directory).
        case unknown
    }

    /// One matching heartbeat, digested. `busy` is the pivotal bit —
    /// see `recordIsBusy` for what counts.
    struct SessionRecord {
        let pid: Int32
        let busy: Bool
        /// A headless `claude -p` run (`entrypoint: "sdk-cli"`, whatever
        /// its status) — the one writer this app may stop: it runs one
        /// conversation for whoever started it, and the run an earlier
        /// launch of this app left behind has no terminal to stop it from.
        /// A record with no status from anything but a terminal counts
        /// too: an older claude's headless run wrote none.
        let headless: Bool
    }

    /// A record older than this is ignored: crash residue whose pid may
    /// have been recycled. Claude rewrites its record when its state
    /// changes, so this also ends a turn that stays in one state for a
    /// whole day.
    private static let busyRecordMaxAge: TimeInterval = 24 * 3600

    static func verdict(sessionId: String) -> Verdict {
        let records = sessionRecords(sessionId: sessionId)
        if records.contains(where: { $0.busy }) { return .busy }
        return records.isEmpty ? .unknown : .idle
    }

    /// All heartbeats naming this session, freshness- and pid-checked.
    static func sessionRecords(sessionId: String) -> [SessionRecord] {
        guard !sessionId.isEmpty else { return [] }
        var out: [SessionRecord] = []
        for dir in sessionsDirs {
            guard let names = try? FileManager.default
                .contentsOfDirectory(atPath: dir) else { continue }
            for name in names where name.hasSuffix(".json") {
                let path = (dir as NSString).appendingPathComponent(name)
                guard let data = FileManager.default.contents(atPath: path),
                      let rec = (try? JSONSerialization.jsonObject(with: data))
                        as? [String: Any],
                      rec["sessionId"] as? String == sessionId
                else { continue }
                let pid = pidValue(rec["pid"])
                let entrypoint = rec["entrypoint"] as? String
                out.append(SessionRecord(
                    pid: pid,
                    busy: recordIsBusy(rec, path: path, pid: pid),
                    headless: entrypoint == "sdk-cli"
                        || (!(rec["status"] is String) && entrypoint != "cli")
                ))
            }
        }
        return out
    }

    /// Does this heartbeat prove a turn is RUNNING?
    ///
    /// Both shapes that qualify need a fresh record under a live pid that
    /// is still the claude that wrote it:
    ///
    ///  * a `status` that says a turn runs (`statusSaysTurnRuns`). A
    ///    headless run (`claude -p`) says busy for its whole conversation,
    ///    the time it holds for its background tasks included, and idle
    ///    only when its input is open and nothing is left to run.
    ///  * NO `status` field at all, from anything but a terminal — an
    ///    older claude's headless run, which never wrote one; such a
    ///    process lives only while its run does, so record + live pid IS
    ///    mid-turn.
    ///
    /// "Record exists but not busy" must never read as idle: the activity
    /// dot would flap on every JSONL-quiet stretch of a turn (a long tool
    /// call), the 3 s sweep flipping the flag false and the next append
    /// flipping it back. Only a status that says no turn runs — or every
    /// recorded pid being dead — says the turn is over.
    private static func recordIsBusy(_ rec: [String: Any],
                                     path: String, pid: Int32) -> Bool {
        if let status = rec["status"] as? String {
            guard statusSaysTurnRuns(status, waitingFor: rec["waitingFor"] as? String) else {
                return false
            }
        } else if rec["entrypoint"] as? String == "cli" {
            // Belt: an interactive claude writes busy/idle explicitly,
            // so a status-less "cli" record carries no busy signal.
            return false
        }
        guard recordAge(rec, path: path) <= busyRecordMaxAge else {
            return false
        }
        // Fail-safe direction: an unverifiable pid counts as busy, so a
        // sysctl hiccup can never silently un-live a running session.
        return pidMatchesRecord(pid: pid, record: rec, strict: false)
    }

    /// Claude's own word for its session's state: `busy` while a turn
    /// runs, `waiting` while the turn is blocked on its user, `idle` once
    /// it is over — and a terminal's `shell`, idle with a background
    /// command still running.
    ///
    /// `waiting` is a turn still running: a permission prompt, a question,
    /// a sandbox or worker request (`waitingFor` names which). Read as
    /// over, the composer would offer Send under it — a second writer on
    /// the turn — and the dot would go out for as long as the user takes to
    /// answer. The exception is `waitingFor: "dialog open"`, a terminal
    /// showing one of its own screens (`/config`, `/model`): that is no
    /// turn, and read as one it would light the dot and then say the
    /// session finished when the screen closed.
    static func statusSaysTurnRuns(_ status: String, waitingFor: String?) -> Bool {
        switch status {
        case "busy": return true
        case "waiting": return waitingFor != "dialog open"
        default: return false
        }
    }

    /// Seconds since the record was refreshed: `updatedAt` (ms epoch)
    /// when present, else the heartbeat file's own mtime.
    private static func recordAge(_ rec: [String: Any], path: String) -> TimeInterval {
        var updatedMs: Double = 0
        switch rec["updatedAt"] {
        case let n as Double: updatedMs = n
        case let n as Int: updatedMs = Double(n)
        case let s as String: updatedMs = Double(s) ?? 0
        default: break
        }
        if updatedMs > 0 {
            return max(0, Date().timeIntervalSince1970 - updatedMs / 1000.0)
        }
        if let attrs = try? FileManager.default.attributesOfItem(atPath: path),
           let mtime = attrs[.modificationDate] as? Date {
            return max(0, Date().timeIntervalSince(mtime))
        }
        return 0
    }

    /// pid of an external writer this app may STOP: a headless run
    /// (`SessionRecord.headless`) whose record says a turn runs. A
    /// terminal's claude, or another app's, returns nil — stopping those
    /// belongs to where they run, so the composer disables Stop instead.
    static func stoppableExternalPid(sessionId: String) -> Int32? {
        sessionRecords(sessionId: sessionId)
            .first(where: { $0.busy && $0.headless })?
            .pid
    }

    /// Whether a headless claude still says it runs this session — which
    /// it does past its answer, until every background task it started
    /// has reported (`AgentSessionTailer.applyProgressTransition`).
    static func headlessRunIsRunning(sessionId: String) -> Bool {
        sessionRecords(sessionId: sessionId).contains { $0.busy && $0.headless }
    }

    /// Re-verification at signal time: the pid must still be a live
    /// agent process whose heartbeat names this session — a bare pid
    /// number can be recycled between the button render and the click.
    /// STRICT, unlike the busy check: this one leads to a `kill`, so
    /// "can't tell" must mean "don't".
    static func pidStillOwnsSession(pid: Int32, sessionId: String) -> Bool {
        guard pid > 0, !sessionId.isEmpty else { return false }
        let path = sessionsDirs.map { ($0 as NSString).appendingPathComponent("\(pid).json") }
            .first { FileManager.default.fileExists(atPath: $0) } ?? ""
        guard let data = FileManager.default.contents(atPath: path),
              let rec = (try? JSONSerialization.jsonObject(with: data))
                as? [String: Any],
              rec["sessionId"] as? String == sessionId
        else { return false }
        return pidMatchesRecord(pid: pid, record: rec, strict: true)
    }

    /// JSON `pid` field → Int32 (0 when absent or malformed).
    static func pidValue(_ raw: Any?) -> Int32 {
        switch raw {
        case let n as Int:    return Int32(clamping: n)
        case let n as Int32:  return n
        case let d as Double: return Int32(clamping: Int(d))
        case let s as String: return Int32(s) ?? 0
        default:              return 0
        }
    }

    /// `kill(pid, 0)` probe. EPERM means "exists but not ours" — alive.
    static func pidAlive(_ raw: Any?) -> Bool {
        pidAlive(pidValue(raw))
    }

    static func pidAlive(_ pid: Int32) -> Bool {
        if pid <= 0 { return false }
        if kill(pid, 0) == 0 { return true }
        return errno == EPERM
    }

    /// Does live pid `pid` still belong to the claude that WROTE this
    /// heartbeat? The question a bare `kill(pid, 0)` cannot answer:
    /// after a crash the record lingers and its pid number can be
    /// recycled by an unrelated process.
    ///
    /// The primary evidence is the process's own START TIME, not its
    /// name. A recycled pid necessarily belongs to a process that
    /// started AFTER the record was written, so "started no later
    /// than this record's `startedAt`" settles it — and unlike a name
    /// it cannot be spoofed by how claude presents itself.
    ///
    /// That matters here specifically: claude's binary is version-NAMED
    /// (`~/.local/share/claude/versions/<version>`) and it rewrites its
    /// process title, so `p_comm` on a live claude reads as the bare
    /// version string. A name check would therefore reject every
    /// running claude and read as idle. Path matching is kept only as
    /// the fallback for records with no `startedAt` (it still
    /// recognises both install shapes: the `…/claude/versions/…` path
    /// and the npm `node` shim).
    ///
    /// `strict` picks the direction to fail in: the busy check passes
    /// false (unverifiable → assume busy, never un-live a running
    /// session), while anything that leads to a `kill` passes true.
    static func pidMatchesRecord(pid: Int32, record: [String: Any],
                                 strict: Bool) -> Bool {
        guard pid > 0, pidAlive(pid) else { return false }
        if let recordStart = recordStartedAtSeconds(record),
           let procStart = processStartTime(pid) {
            // Slack absorbs the ordinary gap between exec and the
            // record being written — the process starts, then
            // registers its session.
            return procStart <= recordStart + 120
        }
        if let path = executablePath(pid)?.lowercased() {
            return path.contains("/claude") || path.hasSuffix("/node")
        }
        return !strict
    }

    /// `startedAt` (ms since epoch) → seconds, when the record has one.
    private static func recordStartedAtSeconds(_ rec: [String: Any]) -> Double? {
        let raw: Double?
        switch rec["startedAt"] {
        case let n as Double: raw = n
        case let n as Int:    raw = Double(n)
        case let s as String: raw = Double(s)
        default:              raw = nil
        }
        guard let ms = raw, ms > 0 else { return nil }
        return ms / 1000.0
    }

    /// Wall-clock start time of `pid` (`kinfo_proc.kp_proc.p_starttime`),
    /// or nil when the process is gone or unreadable.
    private static func processStartTime(_ pid: Int32) -> Double? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let rc = mib.withUnsafeMutableBufferPointer { mibPtr in
            sysctl(mibPtr.baseAddress, UInt32(mibPtr.count), &info, &size, nil, 0)
        }
        guard rc == 0, size > 0 else { return nil }
        let started = info.kp_proc.p_starttime
        return Double(started.tv_sec) + Double(started.tv_usec) / 1_000_000.0
    }

    /// Real executable path (`proc_pidpath`) — immune to the process
    /// title rewriting that makes `p_comm` useless for claude.
    private static func executablePath(_ pid: Int32) -> String? {
        var buf = [CChar](repeating: 0, count: 4096)
        let n = proc_pidpath(pid, &buf, UInt32(buf.count))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }
}

// MARK: - Codex and Kimi Code writers

/// Whether the process writing a codex or kimi session is still alive —
/// what the heartbeat files are to `ClaudeSessionStatusStore`, read from
/// what each CLI actually leaves behind while it runs. Neither answers
/// "a turn is running": that is the turn markers' job (`AgentSessionTailer
/// .turnMarker`). These answer "is anyone still there to finish it".
enum ExternalWriterProbe {

    /// Codex keeps `<codex home>/thread-writer-locks/<thread id>.lock`
    /// locked for as long as a codex process — `codex exec`, the TUI's
    /// app-server daemon, another app's app-server — has the thread open
    /// for writing, idle time included; the kernel releases it when that
    /// process dies. So a held lock means "a live codex has this thread".
    ///
    /// The lock is only ever TESTED (`lockIsHeld`), never taken, not even
    /// for an instant: codex fails a writer that finds the lock busy, and
    /// cleans up locks it finds stale itself.
    static func codexThreadLocked(threadId: String, sessionRoot: URL) -> Bool {
        guard !threadId.isEmpty, !threadId.contains("/") else { return false }
        let lock = sessionRoot.deletingLastPathComponent()
            .appendingPathComponent("thread-writer-locks", isDirectory: true)
            .appendingPathComponent(threadId + ".lock")
        return lockIsHeld(at: lock)
    }

    /// Whether another process holds a lock on the file at `url` — a CLI's
    /// own sign that it has something open — TESTED with `F_GETLK` and
    /// never taken. The test asks about a WRITE lock, which conflicts with
    /// a shared lock as well as an exclusive one, and on macOS it sees a
    /// `flock` as well as a POSIX lock. `F_GETLK` needs no write access, so
    /// the file opens read-only — a missing one is never made — and closing
    /// it releases nothing: this process holds no lock on it.
    static func lockIsHeld(at url: URL) -> Bool {
        // Non-blocking: a FIFO at this path would otherwise hold the open
        // — and the probe's queue — until something wrote to it.
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var probe = flock()
        probe.l_type = Int16(F_WRLCK)
        probe.l_whence = Int16(SEEK_SET)
        probe.l_start = 0
        probe.l_len = 0
        guard fcntl(fd, F_GETLK, &probe) == 0 else { return false }
        return probe.l_type != Int16(F_UNLCK)
    }

    /// Whether a `kimi` process runs in `directory` — a REAL path, the way
    /// kimi records a session's `cwd` and a process reports its own. Kimi
    /// writes no lock and does not hold the wire open between records,
    /// but its process runs where the session does. Two kimi sessions in
    /// one folder read as each other's writer; that is the price of the
    /// only signal kimi leaves.
    static func kimiRunning(inDirectory directory: String) -> Bool {
        guard !directory.isEmpty else { return false }
        let count = proc_listallpids(nil, 0)
        guard count > 0 else { return false }
        // Room for processes started between the two calls.
        var pids = [pid_t](repeating: 0, count: Int(count) + 64)
        let listed = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress,
                             Int32($0.count * MemoryLayout<pid_t>.size))
        }
        guard listed > 0 else { return false }
        var path = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(Int(listed)) where pid > 0 {
            guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { continue }
            let executable = String(cString: path)
            guard (executable as NSString).lastPathComponent == "kimi" else { continue }
            if workingDirectory(of: pid) == directory { return true }
        }
        return false
    }

    /// A process's current directory (`PROC_PIDVNODEPATHINFO`), or nil
    /// when it has gone or cannot be read.
    private static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size
        else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { raw in
            guard let base = raw.bindMemory(to: CChar.self).baseAddress
            else { return nil }
            return String(cString: base)
        }
    }
}
