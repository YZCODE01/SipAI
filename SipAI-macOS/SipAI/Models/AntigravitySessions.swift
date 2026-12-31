// AntigravitySessions.swift
// Scanner + history reader for the Antigravity CLI's (`agy`) conversations,
// beside `AgentSessionScanner` (~/.claude/projects), `CodexSessionScanner`
// (~/.codex/sessions) and `KimiSessionScanner` (~/.kimi-code).
//
// `SipAI-macOS/Verification/AntigravityCode/run.sh` compiles this file
// against records in the store's own shapes. Re-run it after an Antigravity
// CLI upgrade: the transcript is a file agy writes for itself, in a format
// it does not document.
//
// Store layout — every file follows HOME (agy has no home variable of its
// own; its sign-in is in the Keychain and not read here):
//
//   ~/.gemini/antigravity-cli/
//   ├── conversation_summaries.db      SQLite, one row per conversation:
//   │                                  title, workspace_uris (the folder),
//   │                                  last_user_input_time, status, parent
//   ├── conversations/<id>.db          the conversation itself (protobuf)
//   └── brain/<id>/.system_generated/logs/
//       ├── transcript.jsonl           long fields cut, tool arguments
//       │                              JSON-encoded a second time
//       └── transcript_full.jsonl      the same records whole: what is read
//
// agy appends a transcript record when a step ENDS — the user's message at
// the turn's start, a tool call with its result once the tool is done, an
// answer once it is complete — so a turn is followed at that granularity,
// never word by word. The `logs/chunks/` folders hold the same bytes cut
// into pieces that can end mid-record; they are never read.
//
// History items reuse `AgentSessionHistoryItem`, so these transcripts draw
// through the same rows as the other agents'.

import Foundation
import SQLite3

// MARK: - Locations

enum AntigravityStore {
    /// The data folder's name under `~/.gemini` — the one `agy acp` uses
    /// unless told otherwise, and the `app_data_dir` its index records for
    /// the conversations it keeps there.
    static let appDataName = "antigravity-cli"

    /// agy resolves its files under HOME, so the store is read where the
    /// process environment's HOME says, as the child SipAI spawns sees it.
    /// Read fresh: the variable is what moves the store.
    static var home: URL {
        let env = ProcessInfo.processInfo.environment["HOME"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if let env, env.hasPrefix("/") {
            return URL(fileURLWithPath: env, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }

    static var dataFolder: URL {
        home.appendingPathComponent(".gemini", isDirectory: true)
            .appendingPathComponent(appDataName, isDirectory: true)
    }

    static var summariesDatabase: URL {
        dataFolder.appendingPathComponent("conversation_summaries.db")
    }

    /// True when agy has kept any conversation on this Mac.
    static var storeExists: Bool {
        FileManager.default.fileExists(atPath: summariesDatabase.path)
    }

    /// A conversation id is joined into paths: a plain component only.
    static func isConversationId(_ id: String) -> Bool {
        !id.isEmpty && !id.hasPrefix(".") && id.count <= 128
            && id.unicodeScalars.allSatisfy {
                CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_"
            }
    }

    /// `brain/<id>/.system_generated/logs/transcript_full.jsonl` — the file
    /// every reader here parses, and the URL an `AgentSession` carries.
    static func transcriptFile(forId id: String) -> URL? {
        guard isConversationId(id) else { return nil }
        return dataFolder
            .appendingPathComponent("brain", isDirectory: true)
            .appendingPathComponent(id, isDirectory: true)
            .appendingPathComponent(".system_generated/logs/transcript_full.jsonl")
    }

    /// The conversation a transcript file belongs to: the `brain/<id>`
    /// folder it sits in. Nil for a file that is not one of agy's.
    static func conversationId(ofTranscript url: URL) -> String? {
        let logs = url.deletingLastPathComponent()
        let generated = logs.deletingLastPathComponent()
        let conversation = generated.deletingLastPathComponent()
        guard logs.lastPathComponent == "logs", generated.lastPathComponent == ".system_generated",
              conversation.deletingLastPathComponent().lastPathComponent == "brain",
              isConversationId(conversation.lastPathComponent) else { return nil }
        return conversation.lastPathComponent
    }
}

// MARK: - Deleting a conversation

extension AntigravityStore {
    /// Every path that holds one conversation: its database and the files
    /// SQLite keeps beside it, its folder (the transcript, and the plans and
    /// logs agy kept for it), its title and its lock file. agy's own delete
    /// removes the same files and also the conversation's row in its index;
    /// SipAI leaves the index — a database agy has open and writes during
    /// every turn — and agy's own lists leave out a row whose conversation
    /// is gone (`session/list` and its terminal's `/resume` show it no more,
    /// and `-c` starts a new one).
    static func conversationFiles(forId id: String) -> [URL] {
        guard isConversationId(id) else { return [] }
        let database = dataFolder.appendingPathComponent("conversations/\(id).db")
        return [
            database,
            URL(fileURLWithPath: database.path + "-wal"),
            URL(fileURLWithPath: database.path + "-shm"),
            dataFolder.appendingPathComponent("brain/\(id)", isDirectory: true),
            dataFolder.appendingPathComponent("annotations/\(id).pbtxt"),
            dataFolder.appendingPathComponent("presence/\(id).lock"),
        ]
    }

    /// Whether agy still keeps the conversation: its database is there. One
    /// deleted here or in agy's own terminal leaves its row in agy's index
    /// and no file.
    static func conversationExists(id: String) -> Bool {
        guard isConversationId(id) else { return false }
        return FileManager.default.fileExists(
            atPath: dataFolder.appendingPathComponent("conversations/\(id).db").path)
    }

    /// Whether another agy has the conversation open: its terminal holds
    /// `presence/<id>.lock` from its first message until it exits, idle
    /// included, and a headless run for the run; `agy acp` takes none.
    /// Tested, never taken — agy's terminal warns that a conversation is
    /// open elsewhere when it finds the lock held.
    static func isOpenElsewhere(id: String) -> Bool {
        guard isConversationId(id) else { return false }
        return ExternalWriterProbe.lockIsHeld(at: dataFolder.appendingPathComponent("presence/\(id).lock"))
    }

    /// Whether Delete must wait for `session`: an Antigravity CLI
    /// conversation another agy has open (`isOpenElsewhere`). Asked when
    /// Delete is chosen and again when it is confirmed — agy's terminal may
    /// open the conversation while the confirmation is up, and the remover
    /// then removes nothing.
    static func deleteMustWait(for session: AgentSession) -> Bool {
        session.agentKey == "agy" && isOpenElsewhere(id: session.id)
    }

    /// The first of `sessions` Delete must wait for — what a group's and a
    /// task's Delete all ask, when chosen and again when confirmed. One such
    /// conversation keeps the whole delete from starting: removed with the
    /// rest, it would be the one left, its row back on the list with
    /// nothing said.
    static func firstDeleteMustWait(in sessions: [AgentSession]) -> AgentSession? {
        sessions.first(where: deleteMustWait(for:))
    }

    /// Removes the conversation's files (`conversationFiles`). Nothing is
    /// removed while another agy has it open — the files would go from
    /// under a process still writing them — nor for an id that is no plain
    /// name. False when nothing was removed for either reason.
    @discardableResult
    static func removeConversation(id: String) -> Bool {
        guard isConversationId(id), !isOpenElsewhere(id: id) else { return false }
        for url in conversationFiles(forId: id) {
            try? FileManager.default.removeItem(at: url)
        }
        return true
    }
}

// MARK: - The conversation index

/// One row of agy's conversation index, the columns SipAI reads.
struct AntigravitySummary: Equatable {
    let id: String
    let title: String
    /// The conversation's folder: the first `file://` URL of
    /// `workspace_uris`. Nil when it records none.
    let workspace: URL?
    let lastModified: Date?
    let lastUserInput: Date?
    let status: String
    /// The data folder the row's files live in; empty in a row that
    /// does not say.
    let appDataDir: String
    /// A conversation another conversation started (agy's subagents).
    let isSubagent: Bool
}

/// agy's index is its own live database, written during every turn. It is
/// read from a COPY in a private temporary folder, never in place: opening
/// the live file would take SQLite's locks beside agy's and, because agy
/// keeps it in WAL mode, a share of the index file agy maps while it runs.
/// A copy is taken again only when the database or its write-ahead log
/// changed since the last one.
enum AntigravitySummaries {
    private struct Stamp: Equatable {
        let size: UInt64
        let mtime: Date
    }
    private struct Snapshot {
        let path: String
        let database: Stamp
        let log: Stamp?
        let rows: [AntigravitySummary]
    }
    private static var last: Snapshot?
    private static let lock = NSLock()

    /// Every row of the index, or nil when there is none. A copy that will
    /// not read — agy wrote through every try, or the copy caught half a
    /// change — leaves the last good reading standing rather than no
    /// conversations at all.
    static func read(database: URL = AntigravityStore.summariesDatabase) -> [AntigravitySummary]? {
        let logURL = URL(fileURLWithPath: database.path + "-wal")
        lock.lock()
        let cached = last?.path == database.path ? last : nil
        lock.unlock()
        for _ in 0..<3 {
            guard let before = stamp(database) else { return nil }
            let beforeLog = stamp(logURL)
            if let cached, cached.database == before, cached.log == beforeLog {
                return cached.rows
            }
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("sipai-agy-index-\(UUID().uuidString)", isDirectory: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            guard (try? FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true)) != nil else { break }
            let copy = folder.appendingPathComponent("index.db")
            guard (try? FileManager.default.copyItem(at: database, to: copy)) != nil else { continue }
            if beforeLog != nil {
                let logCopy = URL(fileURLWithPath: copy.path + "-wal")
                guard (try? FileManager.default.copyItem(at: logURL, to: logCopy)) != nil else { continue }
            }
            // A copy taken while agy wrote may hold half a change: taken
            // again unless neither file moved under it.
            guard stamp(database) == before, stamp(logURL) == beforeLog,
                  let rows = rows(inCopy: copy) else { continue }
            lock.lock()
            last = Snapshot(path: database.path, database: before, log: beforeLog, rows: rows)
            lock.unlock()
            return rows
        }
        return cached?.rows
    }

    /// Whether agy is running a turn on the conversation right now, as its
    /// index says — the only place it says so: its transcript has no record
    /// for a turn's end. The row reads RUNNING about a second into a turn
    /// and IDLE about a second after it, on every route (once an `agy acp`
    /// process has exited, empty). Nil when the index cannot be read or
    /// holds no row for the conversation yet. Blocking: a copy is read.
    static func conversationRunning(id: String, database: URL = AntigravityStore.summariesDatabase)
    -> Bool? {
        guard let row = read(database: database)?.first(where: { $0.id == id }) else { return nil }
        return row.status == runningStatus
    }

    /// agy's spelling of a turn under way in the index's `status` column.
    static let runningStatus = "CASCADE_RUN_STATUS_RUNNING"

    private static func stamp(_ url: URL) -> Stamp? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attributes[.size] as? NSNumber)?.uint64Value,
              let mtime = attributes[.modificationDate] as? Date else { return nil }
        return Stamp(size: size, mtime: mtime)
    }

    /// The rows of a copy SipAI owns. Opened for writing because a database
    /// in WAL mode is read through an index file SQLite makes beside it;
    /// nothing is written to the conversation data. Columns are read by
    /// name, so a column agy adds changes nothing and one it drops reads as
    /// empty; a table without conversation ids reads as none.
    static func rows(inCopy url: URL) -> [AntigravitySummary]? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK,
              let db else {
            sqlite3_close_v2(db)
            return nil
        }
        defer { sqlite3_close_v2(db) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT * FROM conversation_summaries", -1,
                                 &statement, nil) == SQLITE_OK,
              let statement else { return nil }
        defer { sqlite3_finalize(statement) }

        var column: [String: Int32] = [:]
        for index in 0..<sqlite3_column_count(statement) {
            if let name = sqlite3_column_name(statement, index) {
                column[String(cString: name)] = index
            }
        }
        guard column["conversation_id"] != nil else { return nil }

        func text(_ name: String) -> String {
            guard let index = column[name],
                  let raw = sqlite3_column_text(statement, index) else { return "" }
            return String(cString: raw)
        }
        func number(_ name: String) -> Double? {
            guard let index = column[name],
                  sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
            return sqlite3_column_double(statement, index)
        }
        func date(_ name: String) -> Date? {
            guard let index = column[name] else { return nil }
            switch sqlite3_column_type(statement, index) {
            case SQLITE_INTEGER, SQLITE_FLOAT:
                let raw = sqlite3_column_double(statement, index)
                guard raw > 0 else { return nil }
                return Date(timeIntervalSince1970: raw > 1_000_000_000_000 ? raw / 1000 : raw)
            case SQLITE_TEXT:
                // agy writes the year 1 for a time it has not got — a
                // conversation nobody has sent into yet — which is no time.
                return AntigravitySummaries.date(text(name)).flatMap {
                    $0.timeIntervalSince1970 > 0 ? $0 : nil
                }
            default:
                return nil
            }
        }

        var rows: [AntigravitySummary] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            let id = text("conversation_id")
            guard AntigravityStore.isConversationId(id) else { continue }
            rows.append(AntigravitySummary(
                id: id,
                title: text("title").trimmingCharacters(in: .whitespacesAndNewlines),
                workspace: workspace(fromURIs: text("workspace_uris")),
                lastModified: date("last_modified_time"),
                lastUserInput: date("last_user_input_time"),
                status: text("status"),
                appDataDir: text("app_data_dir"),
                isSubagent: !text("parent_conversation_id").isEmpty || (number("nesting_depth") ?? 0) > 0))
        }
        return rows
    }

    /// The first `file://` folder of a `workspace_uris` value — a JSON list
    /// of URLs (`["file:///Users/me/project"]`).
    static func workspace(fromURIs raw: String) -> URL? {
        guard let data = raw.data(using: .utf8),
              let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        for entry in list {
            guard let text = entry as? String, let url = URL(string: text),
                  url.isFileURL, url.path.hasPrefix("/") else { continue }
            return URL(fileURLWithPath: url.path, isDirectory: true)
        }
        return nil
    }

    /// SQLite's date-time text, `YYYY-MM-DD HH:MM:SS.ffffff+00:00`, with a
    /// fraction of any length or none and an offset of `±HH:MM` or `Z`.
    static func date(_ text: String) -> Date? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 19 else { return nil }
        let base = String(trimmed.prefix(19)).replacingOccurrences(of: " ", with: "T")
        var rest = trimmed.dropFirst(19)
        var fraction = 0.0
        if rest.first == "." {
            let digits = rest.dropFirst().prefix { $0.isASCII && $0.isNumber }
            fraction = Double("0." + digits) ?? 0
            rest = rest.dropFirst(1 + digits.count)
        }
        let zone = rest.isEmpty ? "Z" : String(rest)
        guard let whole = isoParser.date(from: base + zone) else { return nil }
        return whole.addingTimeInterval(fraction)
    }

    private static let isoParser: ISO8601DateFormatter = {
        let parser = ISO8601DateFormatter()
        parser.formatOptions = [.withInternetDateTime]
        return parser
    }()
}

// MARK: - Scan

enum AntigravitySessionScanner {

    /// Every conversation agy's index lists for its own data folder, newest
    /// first, tagged `agentKey == "agy"`.
    static func scan(limit: Int? = nil) -> [AgentSession] {
        guard AntigravityStore.storeExists, let rows = AntigravitySummaries.read() else { return [] }
        let fm = FileManager.default
        var sessions: [AgentSession] = []
        for row in rows {
            // A row of another data folder keeps its files there, where
            // neither this reader nor `agy acp` as SipAI starts it looks.
            guard row.appDataDir.isEmpty || row.appDataDir == AntigravityStore.appDataName,
                  let transcript = AntigravityStore.transcriptFile(forId: row.id) else { continue }
            let attributes = try? fm.attributesOfItem(atPath: transcript.path)
            let size = (attributes?[.size] as? NSNumber)?.uint64Value ?? 0
            let mtime = attributes?[.modificationDate] as? Date
            // Judged on BYTES, never on what the parse found: a reader that
            // falls behind the format must not hide every conversation.
            let emptyShell = size == 0

            let first = emptyShell ? nil : firstUserWords(of: transcript)
            let taskName = first.flatMap { AgentSessionScanner.extractScheduledTaskName(from: $0) }
            // A conversation rooted in a temp folder is a probe — unless a
            // scheduled task ran it there, which is judged on the first
            // message's marker, so only after reading it.
            if taskName == nil, AgentSessionScanner.isScratchLocation(row.workspace) { continue }

            let derived = first.flatMap { AgentSessionScanner.title(fromPrompt: $0) }
            let modified = [mtime, row.lastModified].compactMap { $0 }.max() ?? .distantPast
            let lastUser = AgentSessionScanner.cachedLastUserMessageDate(
                of: transcript, size: size, mtime: mtime ?? .distantPast,
                read: { lastUserMessageDate(of: $0) }) ?? row.lastUserInput
            var session = AgentSession(
                id: row.id,
                fileURL: transcript,
                title: row.title.isEmpty ? (derived ?? neutralTitle(for: row.workspace)) : row.title,
                modifiedAt: modified,
                lastUserMessageAt: lastUser,
                projectPath: row.workspace,
                scheduledTaskName: taskName,
                agentKey: "agy")
            if taskName != nil {
                session.origin = .scheduled
            } else if row.isSubagent {
                session.origin = .subagent
            }
            session.titleIsFallback = row.title.isEmpty && derived == nil
            session.isEmptyShell = emptyShell
            sessions.append(session)
        }
        sessions.sort { $0.activityAt > $1.activityAt }
        if let limit, limit < sessions.count { return Array(sessions.prefix(limit)) }
        return sessions
    }

    /// The transcript of a conversation, once agy has written it — the id is
    /// known before the file is (`AgentRunner.awaitSessionFile`).
    static func locateTranscript(id: String) -> URL? {
        guard let url = AntigravityStore.transcriptFile(forId: id),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    private static func neutralTitle(for folder: URL?) -> String {
        if let name = folder?.lastPathComponent, !name.isEmpty,
           name != FileManager.default.homeDirectoryForCurrentUser.lastPathComponent {
            return "\(name) session"
        }
        return String(
            localized: "New Antigravity session",
            comment: "Fallback title for an Antigravity CLI conversation with no name and no message")
    }

    // MARK: - Reads over the transcript

    /// The words of the conversation's first message as they are drawn,
    /// wrappers off and the skills it loaded not among them — what it is
    /// named after and where a scheduled run's marker sits. Read from
    /// the file's head, a small window first: the opening message is its
    /// first record. Once found it is kept for the file — agy only ever
    /// appends to it — so a scan pays one read per conversation, not one
    /// per conversation per scan.
    static func firstUserWords(of transcript: URL) -> String? {
        let size = AgentSessionScanner.contentSize(of: transcript) ?? 0
        firstWordsLock.lock()
        let known = firstWordsCache[transcript.path]
        firstWordsLock.unlock()
        if let known, known.size <= size { return known.words }
        for budget in [16 * 1024, 512 * 1024] {
            guard let head = AgentSessionScanner.head(of: transcript, count: budget) else { return nil }
            for line in String(decoding: head, as: UTF8.self)
                .split(separator: "\n", omittingEmptySubsequences: true) {
                guard let record = AntigravityRecord(line: line), record.isUserInput else { continue }
                let words = AntigravityRecord.message(fromInput: record.content).words
                guard !words.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                firstWordsLock.lock()
                firstWordsCache[transcript.path] = (size, words)
                firstWordsLock.unlock()
                return words
            }
            if UInt64(head.count) < UInt64(budget) { break }
        }
        return nil
    }

    /// Scans run on detached tasks and two can overlap.
    private static var firstWordsCache: [String: (size: UInt64, words: String)] = [:]
    private static let firstWordsLock = NSLock()

    /// When the user last sent a message — the value the sidebar prints and
    /// sorts on. A record agy writes for itself (a background task's report,
    /// its notice to the model) is not the user sending anything.
    static func lastUserMessageDate(of transcript: URL) -> Date? {
        newest(in: transcript) { record in
            guard record.isUserInput,
                  !AntigravityRecord.userWords(fromInput: record.content)
                      .trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { return nil }
            return record.createdAt
        }
    }

    /// The newest model request's context footprint as agy counts it — its
    /// input, the cached part and the reply, the figure agy itself sends
    /// over ACP while the turn runs (`usage_update`'s `used`), so a turn
    /// watched live and reopened read alike — and the model that made it,
    /// which agy names on some records and not on others.
    static func lastContextUsage(of transcript: URL) -> (tokens: Int, model: String?) {
        newest(in: transcript) { record -> (tokens: Int, model: String?)? in
            guard record.type == "PLANNER_RESPONSE",
                  let input = record.inputTokens else { return nil }
            return (input + (record.cacheReadTokens ?? 0) + (record.outputTokens ?? 0), record.model)
        } ?? (0, nil)
    }

    /// The newest record `pick` answers for, read from the file's end in an
    /// escalating window: one tool-heavy turn can push the record past a
    /// small tail, and only a file that comes up empty pays for more.
    private static func newest<T>(in transcript: URL, _ pick: (AntigravityRecord) -> T?) -> T? {
        let size = AgentSessionScanner.contentSize(of: transcript)
        for budget in [256 * 1024, 4 * 1024 * 1024] {
            guard let text = AgentSessionScanner.boundedTail(of: transcript, budget: budget) else { return nil }
            for line in text.split(separator: "\n", omittingEmptySubsequences: true).reversed() {
                if let record = AntigravityRecord(line: line), let found = pick(record) { return found }
            }
            if let size, size <= UInt64(budget) { break }
        }
        return nil
    }

    // MARK: - History

    /// The conversation's rows in order, through `AntigravityTranscriptDecoder`
    /// — the same decoder a turn being followed is read with. A bounded tail,
    /// lossy-decoded: a file being written can lose at most an edge line.
    /// `maxTurns` keeps the newest turns, counted by the user's messages.
    ///
    /// A branch's transcript holds only the steps run in it: what it
    /// inherits (`inherited`, its parents' steps above the cut) is read
    /// first, against the same budget on its own (`splicing`).
    static func readHistory(of transcript: URL, maxTurns: Int = 50,
                            byteBudget: Int? = nil,
                            includeThinking: Bool = false,
                            inherited: [AntigravityInherited] = []) -> [AgentSessionHistoryItem] {
        let budget = byteBudget ?? (8 * 1024 * 1024)
        let own = AgentSessionScanner.boundedTail(of: transcript, budget: budget)
        guard own != nil || !inherited.isEmpty else { return [] }
        let text = inherited.isEmpty
            ? own ?? "" : splicing(inherited, before: own ?? "", budget: budget)
        var decoder = AntigravityTranscriptDecoder(includeThinking: includeThinking)
        var items: [AgentSessionHistoryItem] = []
        text.enumerateLines { line, _ in
            items.append(contentsOf: decoder.items(forLine: line))
        }
        let userIndices = items.indices.filter { index in
            if case .userText = items[index].kind {
                return !items[index].isSystemNotice
            }
            return false
        }
        guard userIndices.count > maxTurns else { return items }
        return Array(items[userIndices[userIndices.count - maxTurns]...])
    }

    /// A branch's lines in order: what each ancestor holds below its bound,
    /// farthest first, then its own (`own`). What it inherits has the budget
    /// to itself, as its own steps had — one for the whole chain, the
    /// nearest ancestor served first, so what is left out is the oldest and
    /// the steps nearest the cut stay.
    static func splicing(_ inherited: [AntigravityInherited], before own: String,
                         budget: Int) -> String {
        var remaining = budget
        var parts: [String] = []
        for part in inherited.reversed() where remaining > 0 {
            let prefix = inheritedPrefix(of: part.transcript, belowStep: part.belowStep,
                                         budget: remaining)
            remaining -= prefix.keptBytes
            parts.insert(prefix.lines.joined(separator: "\n"), at: 0)
        }
        return (parts.filter { !$0.isEmpty } + [own]).joined(separator: "\n")
    }

    /// What a branch takes from one ancestor: its records below `belowStep`,
    /// read from the file's start up to the bound with only the newest
    /// `budget` bytes of them kept — the oldest go first, so the steps
    /// nearest the cut stay however long the ancestor is — and how many
    /// bytes lie below the bound in all (`bytes`). Read from the file's head
    /// under a cap instead, a long ancestor would lose the very steps
    /// nearest the cut, and the branch would be drawn with a hole above its
    /// own steps.
    static func inheritedPrefix(of transcript: URL, belowStep: Int, budget: Int)
    -> (lines: [String], keptBytes: Int, bytes: UInt64) {
        var kept: [String] = []
        var first = 0
        var keptBytes = 0
        var bytes: UInt64 = 0
        forEachLine(of: transcript) { data in
            let line = String(decoding: data, as: UTF8.self)
            guard let step = AntigravityRecord(line: line)?.stepIndex else { return true }
            guard step < belowStep else { return false }
            let size = line.utf8.count + 1
            bytes += UInt64(size)
            guard budget > 0 else { return true }
            kept.append(line)
            keptBytes += size
            while keptBytes > budget, first < kept.count {
                keptBytes -= kept[first].utf8.count + 1
                // Let go of at once: an ancestor read up to its cut can be
                // far longer than the budget.
                kept[first] = ""
                first += 1
            }
            return true
        }
        return (Array(kept[first...]), keptBytes, bytes)
    }

    /// How many bytes of its ancestors' records a branch's history covers:
    /// what "Show earlier" and the find bar's scope note judge the inherited
    /// part against, beside the branch's own file. Judged on its own file
    /// alone, a branch whose long inherited part the read cut short would
    /// pass for the whole conversation.
    static func inheritedExtent(_ inherited: [AntigravityInherited]) -> UInt64 {
        inherited.reduce(0) { total, part in
            total + inheritedPrefix(of: part.transcript, belowStep: part.belowStep, budget: 0).bytes
        }
    }

    /// Every line of a transcript in order, read in chunks with none kept;
    /// `take` answers false to stop. The newline search is Foundation's
    /// own, over what each chunk added: a line longer than a chunk is not
    /// walked again for every chunk it spans.
    static func forEachLine(of transcript: URL, _ take: (Data) -> Bool) {
        guard let reader = SessionFileReader.open(transcript) else { return }
        defer { reader.close() }
        let newline = Data([0x0A])
        var pending = Data()
        // How much of `pending`, from its start, is known to hold no newline.
        var searched = 0
        while true {
            let chunk = reader.read(upToCount: 1 << 20)
            if chunk.isEmpty { break }
            pending.append(chunk)
            var start = 0
            while let found = pending.range(of: newline, in: max(start, searched)..<pending.count) {
                if !take(pending.subdata(in: start..<found.lowerBound)) { return }
                start = found.upperBound
                searched = start
            }
            searched = pending.count - start
            pending.removeSubrange(0..<start)
        }
        if !pending.isEmpty { _ = take(pending) }
    }

    /// The handle of the newest message of the user's in `transcript` that
    /// reads `text` as the reader draws it — or, for a message of attached
    /// files alone, whose words are "", that names `files`: its record's
    /// step, the row's `recordUuid`. nil where none does. What a Chat only
    /// turn is kept under for its reopened look.
    static func resolveUserRecord(matchingUserText text: String, attachedFiles files: [String] = [],
                                  in transcript: URL) -> String? {
        let wanted = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty || !files.isEmpty else { return nil }
        for item in readHistory(of: transcript, maxTurns: 10).reversed() where !item.isSystemNotice {
            guard case .userText(let words) = item.kind, let handle = item.recordUuid else { continue }
            let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
            if wanted.isEmpty ? said.isEmpty && item.attachedFiles == files : said == wanted { return handle }
        }
        return nil
    }
}

/// A part of a branch's conversation kept in an ancestor's transcript: its
/// steps below `belowStep`. agy copies a branch's inherited steps into the
/// branch's own store but not into its transcript, which holds only the
/// steps run in it (`AntigravitySessionFork`).
struct AntigravityInherited: Equatable {
    let transcript: URL
    let belowStep: Int
}

// MARK: - Transcript records

/// One line of agy's transcript: `{step_index, source, type, status,
/// created_at, content, thinking?, tool_calls?, error?, model?,
/// input_tokens?, cache_read_tokens?, output_tokens?}`. Types read:
/// `USER_INPUT` (the user's message, wrapped), `PLANNER_RESPONSE` (the
/// model's step: words, a thought, tool calls), `GENERIC` (a tool's result,
/// in call order), `SYSTEM_MESSAGE` (what agy tells the model itself).
struct AntigravityRecord {
    let stepIndex: Int?
    let type: String
    let source: String
    let status: String
    let createdAt: Date?
    let content: String
    let thinking: String
    let toolCalls: [(name: String, args: [String: Any])]
    let error: String
    let model: String?
    let inputTokens: Int?
    let cacheReadTokens: Int?
    let outputTokens: Int?

    init?<S: StringProtocol>(line: S) {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        // Cheap pre-filter; correctness comes from the parse below.
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        else { return nil }
        self.init(object: object)
    }

    init?(object: [String: Any]) {
        guard let type = object["type"] as? String else { return nil }
        self.init(object: object, type: type)
    }

    private init(object: [String: Any], type: String) {
        func string(_ key: String) -> String { (object[key] as? String) ?? "" }
        func integer(_ key: String) -> Int? { (object[key] as? NSNumber)?.intValue }
        self.type = type
        stepIndex = integer("step_index")
        source = string("source")
        status = string("status")
        createdAt = AgentSessionScanner.isoDate(object["created_at"])
        content = string("content")
        thinking = string("thinking")
        error = string("error")
        model = (object["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        inputTokens = integer("input_tokens")
        cacheReadTokens = integer("cache_read_tokens")
        outputTokens = integer("output_tokens")
        toolCalls = (object["tool_calls"] as? [Any] ?? []).compactMap { entry in
            guard let call = entry as? [String: Any],
                  let name = call["name"] as? String, !name.isEmpty else { return nil }
            return (name, call["args"] as? [String: Any] ?? [:])
        }
    }

    var isUserInput: Bool { type == "USER_INPUT" && source != "SYSTEM" }

    /// The user's own words out of a `USER_INPUT`'s content. agy wraps them
    /// — `<USER_REQUEST>…</USER_REQUEST>` — and adds blocks of its own after
    /// them: `<ADDITIONAL_METADATA>` (the local time, what a mention or a
    /// command expanded to) and `<USER_SETTINGS_CHANGE>` (a model chosen).
    /// The request closes at the first `</USER_REQUEST>` that one of agy's
    /// blocks, or nothing, follows: the words may hold the tag themselves.
    /// Plan mode sends a message as `/plan <words>`, and agy's own replay of
    /// it shows the words: so does this.
    static func userWords(fromInput content: String) -> String {
        var words = content
        let open = "<USER_REQUEST>", close = "</USER_REQUEST>"
        let blocks = ["<ADDITIONAL_METADATA>", "<USER_SETTINGS_CHANGE>"]
        if content.hasPrefix(open) {
            var search = content.index(content.startIndex, offsetBy: open.count)..<content.endIndex
            while let found = content.range(of: close, range: search) {
                let after = content[found.upperBound...].drop { $0.isWhitespace }
                if after.isEmpty || blocks.contains(where: { after.hasPrefix($0) }) {
                    words = String(content[content.index(content.startIndex, offsetBy: open.count)..<found.lowerBound])
                    break
                }
                search = found.upperBound..<content.endIndex
            }
        } else {
            for block in blocks {
                let end = "</" + block.dropFirst()
                while let start = words.range(of: block),
                      let stop = words.range(of: end, range: start.upperBound..<words.endIndex) {
                    words.removeSubrange(start.lowerBound..<stop.upperBound)
                }
            }
        }
        words = words.trimmingCharacters(in: .newlines)
        if words == "/plan" { return "" }
        if words.hasPrefix("/plan"), let next = words.dropFirst(5).first, next.isWhitespace {
            words = String(words.dropFirst(5).drop { $0.isWhitespace })
        }
        return words
    }

    /// The skills agy loaded with a `USER_INPUT`, in the order it loaded
    /// them: its own note for each, after the request — `/<name> is a
    /// [Slash Command]:` and `<SKILL>The user requested you read and use
    /// the "<name>" skill. The path to the skill file is: …</SKILL>`. A
    /// `/name` agy does not offer gets no note: it went to the model as
    /// words, and is no load.
    static func skillLoads(fromInput content: String) -> [String] {
        let after = content.range(of: "</USER_REQUEST>").map { content[$0.upperBound...] } ?? Substring(content)
        let opening = "<SKILL>The user requested you read and use the \""
        var out: [String] = []
        var rest = after
        while let start = rest.range(of: opening) {
            rest = rest[start.upperBound...]
            guard let end = rest.range(of: "\" skill.") else { break }
            let name = String(rest[..<end.lowerBound])
            if !name.isEmpty, !name.contains("\n") { out.append(name) }
            rest = rest[end.upperBound...]
        }
        return out
    }

    /// The user's words with the run of `/name`s the message opened on
    /// taken off, where each is a skill agy loaded (`loads`) — how such a
    /// message is drawn, the skills named under it. agy records that run
    /// as it read it: one space apart, each name as the skill spells it.
    static func words(_ words: String, withoutLoads loads: [String]) -> String {
        let loaded = Set(loads.map { $0.lowercased() })
        var rest = Substring(words).drop { $0.isWhitespace }
        while rest.hasPrefix("/") {
            let token = rest.dropFirst().prefix { !$0.isWhitespace }
            guard !token.isEmpty, loaded.contains(token.lowercased()) else { break }
            rest = rest.dropFirst(token.count + 1).drop { $0.isWhitespace }
        }
        return String(rest)
    }

    /// A `USER_INPUT` as it is drawn: the user's words with the skills agy
    /// loaded named beside them, not in them (`words(_:withoutLoads:)`). A
    /// message of skills alone stays as typed, still naming them.
    static func message(fromInput content: String) -> (words: String, loads: [String]) {
        let typed = userWords(fromInput: content)
        let loads = skillLoads(fromInput: content)
        guard !loads.isEmpty else { return (typed, []) }
        let unloaded = words(typed, withoutLoads: loads)
        return (unloaded.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? typed : unloaded, loads)
    }

    /// A `SYSTEM_MESSAGE`'s sender and what it says. agy writes one as
    /// `<SYSTEM_MESSAGE>[Message] timestamp=… sender=<who> priority=… content=<what></SYSTEM_MESSAGE>`;
    /// the sender is `system` for agy's own notices and a task id
    /// (`<conversation>/task-N`) for a background task reporting back.
    static func systemMessage(_ content: String) -> (sender: String, text: String)? {
        guard let start = content.range(of: "<SYSTEM_MESSAGE>\n[Message]", options: .backwards) else {
            return nil
        }
        var body = content[start.upperBound...]
        if let end = body.range(of: "</SYSTEM_MESSAGE>", options: .backwards) {
            body = body[..<end.lowerBound]
        }
        guard let senderKey = body.range(of: " sender=") else { return nil }
        let sender = body[senderKey.upperBound...].prefix { !$0.isWhitespace }
        guard !sender.isEmpty else { return nil }
        var text = ""
        if let contentKey = body.range(of: " content=") {
            text = String(body[contentKey.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return (String(sender), text)
    }

    /// A tool result's text with agy's own header taken off: each result
    /// opens with `Created At: …` / `Completed At: …` lines (repeated) that
    /// say nothing about what the tool did.
    static func resultText(_ content: String) -> String {
        var lines = content.components(separatedBy: "\n")[...]
        while let first = lines.first,
              first.hasPrefix("Created At: ") || first.hasPrefix("Completed At: ") {
            lines = lines.dropFirst()
        }
        return lines.joined(separator: "\n")
    }

    /// The background task a result says its call went on as: `task id:
    /// <id>` and `Task Description: <what>` on lines of their own, in a
    /// result agy leaves `RUNNING`. The first of each is agy's: the
    /// description is the command's own words, which may run over lines and
    /// hold either phrase. Nil when the result names no task.
    static func backgroundTask(inResult result: String) -> (id: String, description: String?)? {
        var id: String?
        var description: String?
        for line in result.components(separatedBy: "\n") {
            if line.hasPrefix("Task Description: ") {
                guard description == nil else { continue }
                description = String(line.dropFirst("Task Description: ".count))
                    .trimmingCharacters(in: .whitespaces)
            } else if id == nil, description == nil, let found = line.range(of: "task id: ") {
                id = String(line[found.upperBound...]).trimmingCharacters(in: .whitespaces)
            }
        }
        guard let id, !id.isEmpty else { return nil }
        return (id, description.flatMap { $0.isEmpty ? nil : $0 })
    }

    /// Whether a record opens a turn: the user's message, or a background
    /// task's report, on which agy runs a turn of its own. Nothing in the
    /// transcript closes one — agy's index says when a turn is over
    /// (`AntigravitySummaries.conversationRunning`).
    static func opensTurn(_ object: [String: Any]) -> Bool {
        guard let record = AntigravityRecord(object: object) else { return false }
        switch record.type {
        case "USER_INPUT":
            return record.isUserInput
        case "SYSTEM_MESSAGE":
            guard let message = systemMessage(record.content) else { return false }
            return message.sender != "system"
        default:
            return false
        }
    }
}

// MARK: - History rows

/// One transcript line at a time into history rows: the reopen reads with
/// it, and so does anything that follows a turn while agy writes it, so a
/// turn and its reopened self are the same rows.
///
/// The transcript keeps no call ids: a tool's result is the `GENERIC`
/// record after the call, in call order, so the decoder pairs them first in,
/// first out under ids of its own (`<step>.<n>`, unique in one file). A call
/// still waiting when the next step or the next message is recorded never
/// got a result, and is let go: kept, it would take the result of a later
/// call. It also remembers what each background task was started to do —
/// the task's report names only its id.
struct AntigravityTranscriptDecoder {
    var includeThinking = false
    private var waiting: [String] = []
    private var tasks: [String: String] = [:]

    init(includeThinking: Bool = false) {
        self.includeThinking = includeThinking
    }

    mutating func items<S: StringProtocol>(forLine line: S) -> [AgentSessionHistoryItem] {
        guard let record = AntigravityRecord(line: line) else { return [] }
        switch record.type {
        case "USER_INPUT" where record.isUserInput:
            waiting.removeAll()
            // A message that loaded skills: its words, the skills named under
            // them — the live row's shape.
            let (words, loads) = AntigravityRecord.message(fromInput: record.content)
            // Inlined attachments: the names come off the raw words, before
            // the strip inside `cleanUserText`.
            let attached = AttachmentInline.names(in: words)
            let body = AgentSessionScanner.cleanUserText(words)
            guard !body.isEmpty || !attached.isEmpty else { return [] }
            var item = AgentSessionHistoryItem(kind: .userText(body))
            item.recordUuid = record.stepIndex.map(String.init)
            item.attachedFiles = attached
            item.loadedSkills = loads
            return [item]

        case "PLANNER_RESPONSE":
            waiting.removeAll()
            var out: [AgentSessionHistoryItem] = []
            let thought = record.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
            if includeThinking, !thought.isEmpty {
                out.append(AgentSessionHistoryItem(kind: .thinking(thought)))
            }
            let words = record.content.trimmingCharacters(in: .whitespacesAndNewlines)
            if !words.isEmpty {
                out.append(AgentSessionHistoryItem(kind: .assistantText(words)))
            }
            for (index, call) in record.toolCalls.enumerated() {
                let id = "\(record.stepIndex ?? -1).\(index)"
                waiting.append(id)
                out.append(AgentSessionHistoryItem(kind: .toolUse(id: id, name: call.name, input: call.args)))
            }
            return out

        case "GENERIC":
            // A result with no call before it in what was read (a window that
            // starts between the two) has nothing to pair with.
            guard !waiting.isEmpty else { return [] }
            let id = waiting.removeFirst()
            var text = AntigravityRecord.resultText(record.content)
            if record.status == "RUNNING" { noteTask(startedBy: text) }
            let failed = record.status == "ERROR"
            if failed, !record.error.isEmpty, !text.contains(record.error) {
                text = text.isEmpty ? record.error : text + "\n" + record.error
            }
            return [AgentSessionHistoryItem(kind: .toolResult(toolUseId: id, content: text, isError: failed))]

        case "CHECKPOINT":
            // agy's compaction — its `/compact`, or one it starts itself —
            // recorded with the summary it hands the model, which is agy's
            // context and not drawn. agy states no figures for the context
            // before and after.
            return [AgentSessionHistoryItem(kind: .compaction(preTokens: nil, postTokens: nil))]

        case "SYSTEM_MESSAGE":
            // agy's notices to the model itself — that background work was
            // stopped when it started again, say — are its context, not the
            // conversation, and are not drawn. A background task reporting
            // back is the agent's work, drawn in the user column under a
            // system label as part of the answer.
            guard let message = AntigravityRecord.systemMessage(record.content),
                  message.sender != "system" else { return [] }
            let text = AntigravityTaskNotice.text(
                sender: message.sender, report: message.text, description: tasks[message.sender])
            var item = AgentSessionHistoryItem(kind: .userText(text), isSystemNotice: true)
            item.belongsToAnswer = true
            return [item]

        default:
            return []
        }
    }

    /// What a background task was started to do, kept for its report.
    private mutating func noteTask(startedBy result: String) {
        guard let task = AntigravityRecord.backgroundTask(inResult: result),
              let description = task.description else { return }
        tasks[task.id] = description
    }
}

// MARK: - A background task reporting back

/// The words agy's report of a finished background task is drawn with, in
/// the sentences SipAI uses for every agent's (`ClaudeTaskNotice`). agy
/// writes the report as a message to the model — `Task id "<id>" finished
/// with result:`, then `Command exited with code N.` and the output — and
/// names the task by its id alone; what it was started to do comes from the
/// result of the call that started it, where the reader has read it. A
/// sender that is not a task is drawn as its first line, in agy's words.
enum AntigravityTaskNotice {
    static func text(sender: String, report: String, description: String?) -> String {
        guard sender.contains("/task-") else {
            let first = report.split(separator: "\n").first.map(String.init) ?? ""
            return first.isEmpty
                ? String(localized: "A background task finished.",
                         comment: "Transcript notice: a background task the agent started has finished; its name is unknown")
                : first
        }
        var exitCode: Int?
        if let found = report.range(of: "exited with code ") {
            exitCode = Int(report[found.upperBound...].prefix { $0 == "-" || $0.isNumber })
        }
        let status = (exitCode ?? 0) == 0 ? "completed" : "failed"
        return ClaudeTaskNotice.text(status: status, summary: nil, kind: nil, description: description)
    }
}
